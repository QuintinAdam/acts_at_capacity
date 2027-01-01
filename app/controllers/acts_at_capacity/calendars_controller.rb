# frozen_string_literal: true

module ActsAtCapacity
  class CalendarsController < ApplicationController
    def show
      @holder = resolve_holder_from_params
      @holder_key = encode_holder_key(@holder)
      @month = parse_month_param(params[:month])
      @months_count = parse_months_param(params[:months])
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

    private

    def parse_months_param(raw)
      return 1 if raw.blank?

      Integer(raw).clamp(1, 12)
    rescue ArgumentError, TypeError
      1
    end
  end
end
