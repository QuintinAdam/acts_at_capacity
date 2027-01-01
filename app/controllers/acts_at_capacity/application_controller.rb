# frozen_string_literal: true

module ActsAtCapacity
  class ApplicationController < ActionController::Base
    protect_from_forgery with: :exception
    layout "acts_at_capacity/application"

    before_action :authenticate_admin!

    helper CalendarHelper

    private

    def authenticate_admin!
      handler = ActsAtCapacity.configuration.authenticate_admin
      return head(:forbidden) unless handler.respond_to?(:call)

      result = handler.call(self)
      head(:forbidden) if !performed? && result == false
    end

    def resolve_holder_from_params
      holder_type, holder_id = extract_holder_params
      if holder_type.blank? || holder_type == "Global"
        key = holder_id.presence || "global"
        return key == "global" ? GlobalHolder.instance : GlobalHolder.new(key: key)
      end

      klass = holder_type.safe_constantize
      unless authorized_holder_class?(klass)
        raise ActionController::BadRequest, "Unsupported holder_type: #{holder_type}"
      end

      record = klass.find(holder_id)
      verify_tenant_ownership!(record)
      record
    end

    def authorized_holder_class?(klass)
      klass.is_a?(Class) &&
        klass < ActiveRecord::Base &&
        klass.respond_to?(:acts_at_capacity_options)
    end

    def verify_tenant_ownership!(record)
      return unless Tenancy.mode == :column && record.respond_to?(:tenant_id)

      expected = Tenancy.current_tenant_id
      return if record.tenant_id.to_s == expected

      raise ActiveRecord::RecordNotFound, "Holder does not belong to current tenant"
    end

    def extract_holder_params
      if params[:holder_type].present?
        [params[:holder_type].to_s, params[:holder_id].to_s]
      elsif params[:holder_key].present?
        parse_holder_key(params[:holder_key].to_s)
      else
        %w[Global global]
      end
    end

    def parse_holder_key(raw_key)
      return %w[Global global] if raw_key == "global"

      if raw_key.include?(":")
        raw_key.split(":", 2)
      else
        ["Global", raw_key]
      end
    end

    def encode_holder_key(holder)
      scope = Scope.for(holder)
      return "global" if scope.holder_type == "Global" && scope.holder_id == "global"

      "#{scope.holder_type}:#{scope.holder_id}"
    end

    def current_capacity_actor
      return current_user.try(:email) || current_user.try(:id)&.to_s if respond_to?(:current_user, true) && current_user

      nil
    end

    def parse_month_param(raw)
      return Date.current.beginning_of_month if raw.blank?

      parsed = raw.match?(/\A\d{4}-\d{2}\z/) ? Date.strptime(raw, "%Y-%m") : Date.iso8601(raw)
      parsed.beginning_of_month
    rescue ArgumentError
      Date.current.beginning_of_month
    end

    def respond_with_calendar_update(holder:, date:, slot:, notice:)
      month = date.beginning_of_month
      holder_key = encode_holder_key(holder)
      if turbo_stream_request?
        calendar = load_calendar_grid(holder, from: month, to: month.end_of_month, slot: slot)
        html = render_to_string(
          partial: "acts_at_capacity/calendars/calendar",
          locals: { holder: holder, holder_key: holder_key, calendar: calendar, month: month, slot: slot }
        )
        stream = view_context.content_tag(
          "turbo-stream",
          view_context.content_tag("template", html),
          action: "replace",
          target: "aac_calendar_frame"
        )
        render body: stream.to_s, content_type: "text/vnd.turbo-stream.html", layout: false
      else
        redirect_to calendar_path(holder_key, month: month.strftime("%Y-%m"), slot: slot), notice: notice
      end
    end

    def turbo_stream_request?
      request.format.symbol == :turbo_stream || request.headers["Accept"].to_s.include?("text/vnd.turbo-stream.html")
    end

    def load_calendar_grid(holder, from:, to:, slot:)
      ActsAtCapacity.for(holder).capacity_calendar(from: from, to: to, slot: slot)
    end
  end
end
