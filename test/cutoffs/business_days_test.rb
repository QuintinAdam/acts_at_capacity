# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Cutoffs
    class BusinessDaysTest < ActsAtCapacity::TestCase
      def test_zero_or_negative_days_returns_from
        from = Date.new(2027, 2, 1)

        assert_equal from, BusinessDays.advance(from:, days: 0, open_predicate: ->(_d) { false })
        assert_equal from, BusinessDays.advance(from:, days: -3, open_predicate: ->(_d) { false })
      end

      def test_advances_skipping_weekends
        friday = Date.new(2027, 2, 5)
        result = BusinessDays.advance(
          from: friday,
          days: 2,
          open_predicate: ->(_d) { true },
          skip_weekends: true
        )

        assert_equal Date.new(2027, 2, 9), result # skips Sat/Sun -> Mon (1), Tue (2)
      end

      def test_advances_skipping_closed_days
        monday = Date.new(2027, 2, 1)
        closed = Set.new([Date.new(2027, 2, 2), Date.new(2027, 2, 4)])
        result = BusinessDays.advance(
          from: monday,
          days: 3,
          open_predicate: ->(d) { closed.exclude?(d) },
          skip_closed_days: true,
          skip_weekends: false
        )
        # Wed (1), Fri (2), Sat (3)
        assert_equal Date.new(2027, 2, 6), result
      end

      def test_respects_skip_closed_days_false
        monday = Date.new(2027, 2, 1)
        result = BusinessDays.advance(
          from: monday,
          days: 3,
          open_predicate: ->(_d) { false },
          skip_closed_days: false,
          skip_weekends: false
        )

        assert_equal Date.new(2027, 2, 4), result
      end

      def test_returns_nil_when_max_lookahead_exceeded
        from = Date.new(2027, 2, 1)
        result = BusinessDays.advance(
          from:,
          days: 1,
          open_predicate: ->(_d) { false },
          skip_closed_days: true
        )

        assert_nil result
      end
    end
  end
end
