# frozen_string_literal: true

module ActsAtCapacity
  module Calendar
    Day = Data.define(
      :date,
      :slot,
      :state,
      :cap,
      :used,
      :held,
      :confirmed,
      :remaining,
      :exception,
      :toggle_action,
      :cutoff_at,
      :pricing,
      :parent_day
    ) do
      def bookable?
        Day::BOOKABLE_STATES.include?(state)
      end

      def closed?
        Day::CLOSED_STATES.include?(state)
      end

      def past?
        state == :past
      end

      def over?
        !cap.nil? && used > cap
      end

      def overflow
        cap.nil? ? 0 : [used - cap, 0].max
      end

      def utilization_ratio
        cap&.positive? ? used.to_f / cap : nil
      end

      def limited?
        !cap.nil?
      end
    end

    Day::STATES = %i[past parent_closed closed usual_closed cutoff_passed full opened open].freeze
    Day::CLOSED_STATES = %i[closed usual_closed parent_closed].freeze
    Day::BOOKABLE_STATES = %i[open opened].freeze
  end
end
