# frozen_string_literal: true

module ActsAtCapacity
  class ExceptionsController < ApplicationController
    def toggle
      holder = resolve_holder_from_params
      date = Date.iso8601(params.require(:date))
      slot = params[:slot].presence&.to_sym
      reason = params[:reason].presence

      ActsAtCapacity.for(holder).toggle_date!(
        date,
        slot: slot,
        reason: reason,
        actor: current_capacity_actor
      )

      respond_with_calendar_update(
        holder: holder,
        date: params[:month].present? ? parse_month_param(params[:month]) : date,
        slot: slot,
        months: params[:months],
        notice: "Updated availability exception for #{date}."
      )
    rescue ActionController::ParameterMissing, ArgumentError, TypeError, ActsAtCapacity::Error => e
      # Numeric 422 keeps compatibility with Rack < 3.1 (Rails 7.1).
      render plain: e.message, status: 422 # rubocop:disable Rails/HttpStatus
    end
  end
end
