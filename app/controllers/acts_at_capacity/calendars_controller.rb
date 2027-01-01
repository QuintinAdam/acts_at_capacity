# frozen_string_literal: true

module ActsAtCapacity
  class CalendarsController < ApplicationController
    def show
      @holder = resolve_holder_from_params
      @holder_key = encode_holder_key(@holder)
      @month = parse_month_param(params[:month])
      @months_count = params[:months].present? ? Integer(params[:months]).clamp(1, 12) : 1
      @slot = params[:slot].presence&.to_sym
      @from = @month
      @to = (@month >> (@months_count - 1)).end_of_month
      @calendar = load_calendar_grid(@holder, from: @from, to: @to, slot: @slot)
      @slots = @holder.respond_to?(:capacity_slots) ? @holder.capacity_slots : []
    rescue ActsAtCapacity::ConfigurationError => e
      @calendar = nil
      @calendar_error = e.message
      @slots = []
    end
  end
end
