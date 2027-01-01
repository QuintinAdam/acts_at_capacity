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
        klass.respond_to?(:acts_at_capacity_options) &&
        klass.acts_at_capacity_options.present?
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
        # Partition from the right so namespaced models like "Shop::Location:123" stay intact.
        holder_type, _sep, holder_id = raw_key.rpartition(":")
        [holder_type, holder_id]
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
      return raw.to_date.beginning_of_month if raw.is_a?(Date) || raw.is_a?(Time)
      return Date.current.beginning_of_month unless raw.is_a?(String)

      parsed = raw.match?(/\A\d{4}-\d{2}\z/) ? Date.strptime(raw, "%Y-%m") : Date.iso8601(raw)
      parsed.beginning_of_month
    rescue ArgumentError, TypeError
      Date.current.beginning_of_month
    end

    def parse_months_param(raw)
      return 1 if raw.blank?

      Integer(raw).clamp(1, 12)
    rescue ArgumentError, TypeError
      1
    end

    def respond_with_calendar_update(holder:, date:, slot:, notice:, months: 1)
      month = date.beginning_of_month
      months_count = parse_months_param(months)
      holder_key = encode_holder_key(holder)
      if turbo_stream_request?
        render_calendar_turbo_stream(holder:, holder_key:, month:, months_count:, slot:, notice:)
      else
        redirect_to calendar_path(holder_key, month: month.strftime("%Y-%m"),
                                              months: months_count > 1 ? months_count : nil,
                                              slot: slot), notice: notice
      end
    end

    def render_calendar_turbo_stream(holder:, holder_key:, month:, months_count:, slot:, notice:)
      range_end = (month >> (months_count - 1)).end_of_month
      calendar = load_calendar_grid(holder, from: month, to: range_end, slot: slot)
      html = render_to_string(
        partial: "acts_at_capacity/calendars/calendar",
        locals: { holder: holder, holder_key: holder_key, calendar: calendar,
                  month: month, months: months_count, slot: slot }
      )
      calendar_stream = turbo_stream_tag("replace", "aac_calendar_frame", html)
      flash_html = if notice.present?
                     view_context.content_tag("div", notice, class: "aac-flash aac-flash-notice", role: "status")
                   else
                     "".html_safe
                   end
      flash_stream = turbo_stream_tag("update", "aac_flash", flash_html)
      render body: "#{calendar_stream}#{flash_stream}", content_type: "text/vnd.turbo-stream.html", layout: false
    end

    def turbo_stream_tag(action, target, content)
      view_context.content_tag("turbo-stream", view_context.content_tag("template", content), action:, target:)
    end

    def turbo_stream_request?
      request.format.symbol == :turbo_stream || request.headers["Accept"].to_s.include?("text/vnd.turbo-stream.html")
    end

    def load_calendar_grid(holder, from:, to:, slot:)
      ActsAtCapacity.for(holder).capacity_calendar(from: from, to: to, slot: slot)
    end
  end
end
