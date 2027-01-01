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
        date: date,
        slot: slot,
        notice: "Updated availability exception for #{date}."
      )
    rescue ActionController::ParameterMissing, ArgumentError, ActsAtCapacity::Error => e
      render plain: e.message, status: :unprocessable_content
    end
  end
end
