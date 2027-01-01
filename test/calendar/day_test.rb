# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Calendar
    class DayTest < ActsAtCapacity::TestCase
      def build_day(**overrides)
        defaults = {
          date: Date.new(2027, 2, 10),
          slot: nil,
          state: :open,
          cap: 10,
          used: 3,
          held: 1,
          confirmed: 2,
          remaining: 7,
          exception: nil,
          toggle_action: :close,
          cutoff_at: nil,
          pricing: nil,
          parent_day: nil
        }
        Day.new(**defaults, **overrides)
      end

      def test_canonical_states_constant
        expected = %i[past parent_closed closed usual_closed cutoff_passed full opened open]

        assert_equal expected, Day::STATES
      end

      def test_bookable_predicate
        assert_predicate build_day(state: :open), :bookable?
        assert_predicate build_day(state: :opened), :bookable?

        %i[past parent_closed closed usual_closed cutoff_passed full].each do |state|
          assert_not build_day(state:).bookable?, "expected #{state} not to be bookable"
        end
      end

      def test_closed_predicate
        %i[closed usual_closed parent_closed].each do |state|
          assert_predicate build_day(state:), :closed?, "expected #{state} to be closed"
        end

        %i[past cutoff_passed full opened open].each do |state|
          assert_not build_day(state:).closed?, "expected #{state} not to be closed"
        end
      end

      def test_over_and_overflow_helpers
        normal = build_day(cap: 10, used: 10, remaining: 0, state: :full)

        assert_not normal.over?
        assert_equal 0, normal.overflow

        over = build_day(cap: 10, used: 14, remaining: 0, state: :full)

        assert_predicate over, :over?
        assert_equal 4, over.overflow

        unlimited = build_day(cap: nil, used: 50, remaining: nil, state: :open)

        assert_not unlimited.over?
        assert_equal 0, unlimited.overflow
      end

      def test_utilization_ratio_and_limited
        limited = build_day(cap: 20, used: 5, remaining: 15)

        assert_predicate limited, :limited?
        assert_in_delta 0.25, limited.utilization_ratio, 0.0001

        zero_cap = build_day(cap: 0, used: 0, remaining: 0, state: :closed)

        assert_predicate zero_cap, :limited?
        assert_nil zero_cap.utilization_ratio

        unlimited = build_day(cap: nil, used: 5, remaining: nil)

        assert_not unlimited.limited?
        assert_nil unlimited.utilization_ratio
      end

      def test_value_object_immutability_and_equality
        day1 = build_day(cap: 10, used: 2, remaining: 8)
        day2 = build_day(cap: 10, used: 2, remaining: 8)

        assert_equal day1, day2
        assert_predicate day1, :frozen?
        assert_equal :pm, day1.with(slot: :pm).slot
      end
    end
  end
end
