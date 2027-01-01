# frozen_string_literal: true

module ActsAtCapacity
  module Cutoffs
    module BusinessDays
      DEFAULT_MAX_LOOKAHEAD = 1095

      module_function

      # Advances +days+ open days strictly after +from+.
      # Returns +from+ immediately when +days <= 0+.
      # Returns +nil+ if +max_lookahead+ calendar days are exhausted without finding enough open days.
      def advance(
        from:,
        days:,
        open_predicate: nil,
        skip_closed_days: true,
        skip_weekends: false,
        max_lookahead: DEFAULT_MAX_LOOKAHEAD
      )
        raise ArgumentError, "days must be an Integer (got #{days.inspect})" unless days.is_a?(Integer)
        unless max_lookahead.is_a?(Integer) && max_lookahead.positive?
          raise ArgumentError, "max_lookahead must be a positive Integer (got #{max_lookahead.inspect})"
        end

        start_date = from.to_date
        remaining = days
        return start_date if remaining <= 0

        cursor = start_date
        counted = 0
        steps = 0

        while steps < max_lookahead
          cursor += 1
          steps += 1
          next unless open_day?(cursor, open_predicate:, skip_closed_days:, skip_weekends:)

          counted += 1
          return cursor if counted >= remaining
        end

        nil
      end

      def open_day?(date, open_predicate: nil, skip_closed_days: true, skip_weekends: false)
        return false if skip_weekends && (date.saturday? || date.sunday?)
        return false if skip_closed_days && open_predicate && !open_predicate.call(date)

        true
      end
    end
  end
end
