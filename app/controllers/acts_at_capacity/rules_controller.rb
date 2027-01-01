# frozen_string_literal: true

module ActsAtCapacity
  class RulesController < ApplicationController
    def upsert_date
      holder = resolve_holder_from_params
      date = Date.iso8601(params.require(:date))
      cap = parse_cap!(params.require(:cap))
      slot = params[:slot].presence&.to_sym

      ActsAtCapacity.for(holder).set_date_cap!(date, cap, slot: slot)

      respond_with_calendar_update(
        holder: holder,
        date: params[:month].present? ? parse_month_param(params[:month]) : date,
        slot: slot,
        months: params[:months],
        notice: "Saved date cap (#{cap}) for #{date}."
      )
    rescue ActionController::ParameterMissing, ArgumentError, TypeError,
           ActiveRecord::RecordInvalid, ActsAtCapacity::Error => e
      # Numeric 422 keeps compatibility with Rack < 3.1 (Rails 7.1).
      render plain: e.message, status: 422 # rubocop:disable Rails/HttpStatus
    end

    def upsert_weekday
      holder = resolve_holder_from_params
      weekday = Integer(params.require(:weekday))
      raise ArgumentError, "weekday must be between 0 (Sunday) and 6 (Saturday)" unless (0..6).cover?(weekday)

      cap = parse_cap!(params.require(:cap))
      slot = params[:slot].presence&.to_sym
      month = parse_month_param(params[:month])

      ActsAtCapacity.for(holder).set_weekday_cap!(weekday, cap, slot: slot)

      respond_with_calendar_update(
        holder: holder,
        date: month,
        slot: slot,
        months: params[:months],
        notice: "Saved weekday cap (#{cap}) for #{Date::DAYNAMES[weekday]}."
      )
    rescue ActionController::ParameterMissing, ArgumentError, TypeError,
           ActiveRecord::RecordInvalid, ActsAtCapacity::Error => e
      # Numeric 422 keeps compatibility with Rack < 3.1 (Rails 7.1).
      render plain: e.message, status: 422 # rubocop:disable Rails/HttpStatus
    end

    private

    def parse_cap!(raw)
      cap = Integer(raw)
      raise ArgumentError, "cap must be >= 0" if cap.negative?
      raise ArgumentError, "cap must be <= 2_147_483_647" if cap > 2_147_483_647

      cap
    end
  end
end
