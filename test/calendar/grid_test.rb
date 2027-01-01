# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Calendar
    class GridTest < ActsAtCapacity::TestCase
      def setup
        super
        @location = Location.create!(name: "Central Hub", time_zone: "UTC")
        @scope = Scope.for(@location)
        @now = Time.utc(2027, 2, 1, 10, 0, 0) # Monday
      end

      def create_rule(kind:, cap:, slot: "", weekday: nil, date: nil, starts_on: nil, ends_on: nil, priority: 0,
                      name: nil)
        ActsAtCapacity::Rule.create!(
          tenant_id: @scope.tenant_id,
          holder_type: @scope.holder_type,
          holder_id: @scope.holder_id,
          rule_kind: kind,
          cap:,
          slot:,
          weekday:,
          date:,
          starts_on:,
          ends_on:,
          priority:,
          name: name || (kind == "window" ? "win_#{starts_on}_#{ends_on}_#{priority}" : nil)
        )
      end

      def create_reservation(date:, weight:, status: "confirmed", slot: "", expires_at: nil)
        ActsAtCapacity::Reservation.create!(
          tenant_id: @scope.tenant_id,
          holder_type: @scope.holder_type,
          holder_id: @scope.holder_id,
          date:,
          slot:,
          weight:,
          status:,
          expires_at:
        )
      end

      def test_all_canonical_states_in_strict_order
        # Past day
        past = Date.new(2027, 1, 31)
        # Monday today (before 14:00 cutoff) -> open
        today = Date.new(2027, 2, 1)
        # Tuesday closed via explicit exception
        tuesday = Date.new(2027, 2, 2)
        # Wednesday closed via cap == 0
        wednesday = Date.new(2027, 2, 3)
        # Thursday full (over capacity)
        thursday = Date.new(2027, 2, 4)
        # Friday open
        friday = Date.new(2027, 2, 5)
        # Sunday usually closed
        sunday = Date.new(2027, 2, 7)
        # Next Sunday explicitly opened
        next_sunday = Date.new(2027, 2, 14)

        (1..6).each { |wday| create_rule(kind: "weekday", weekday: wday, cap: 10) }
        create_rule(kind: "date", date: wednesday, cap: 0)
        Exceptions.close_date!(@location, tuesday, reason: "Maintenance")
        Exceptions.open_date!(@location, next_sunday, reason: "Special shift")

        create_reservation(date: thursday, weight: 8, status: "confirmed")
        create_reservation(date: thursday, weight: 4, status: "held", expires_at: @now + 10.minutes)
        # Expired hold must NOT count toward used
        create_reservation(date: friday, weight: 10, status: "held", expires_at: @now - 1.minute)
        create_reservation(date: friday, weight: 3, status: "confirmed")
        create_reservation(date: friday, weight: 2, status: "held", expires_at: @now + 5.minutes)

        grid = Grid.new(@location, from: past, to: next_sunday, now: @now)

        assert_equal :past, grid.day(past).state
        assert_nil grid.day(past).toggle_action

        assert_equal :open, grid.day(today).state
        assert_equal :close, grid.day(today).toggle_action

        assert_equal :closed, grid.day(tuesday).state
        assert_equal :undo, grid.day(tuesday).toggle_action

        assert_equal :closed, grid.day(wednesday).state
        assert_equal 0, grid.day(wednesday).cap
        assert_nil grid.day(wednesday).toggle_action

        thurs_day = grid.day(thursday)

        assert_equal :full, thurs_day.state
        assert_equal 12, thurs_day.used
        assert_equal 8, thurs_day.confirmed
        assert_equal 4, thurs_day.held
        assert_equal 0, thurs_day.remaining
        assert_predicate thurs_day, :over?
        assert_equal 2, thurs_day.overflow

        fri_day = grid.day(friday)

        assert_equal :open, fri_day.state
        assert_equal 5, fri_day.used
        assert_equal 5, fri_day.remaining

        assert_equal :usual_closed, grid.day(sunday).state
        assert_equal :open, grid.day(sunday).toggle_action

        assert_equal :opened, grid.day(next_sunday).state
        assert_predicate grid.day(next_sunday), :bookable?
        assert_equal :undo, grid.day(next_sunday).toggle_action

        assert_equal [Date.new(2027, 1, 1), Date.new(2027, 2, 1)], grid.months
        assert_equal [tuesday, next_sunday], grid.changes.map(&:date)
        assert_equal [thursday], grid.over_days.map(&:date)
        assert_predicate grid, :any_bookable?
      end

      def test_cutoff_passed_state_after_closing_and_usual_closed
        tuesday = Date.new(2027, 2, 2)
        wednesday = Date.new(2027, 2, 3)
        now_after_cutoff = Time.utc(2027, 2, 2, 15, 0, 0) # Tuesday 15:00 > 14:00 cutoff

        (1..6).each { |wday| create_rule(kind: "weekday", weekday: wday, cap: 10) }
        grid = Grid.new(@location, from: tuesday, to: wednesday, now: now_after_cutoff)

        assert_equal :cutoff_passed, grid.day(tuesday).state
        assert_not grid.day(tuesday).bookable?
        assert_equal :open, grid.day(wednesday).state

        # Explicit closure takes precedence over cutoff_passed
        Exceptions.close_date!(@location, tuesday, reason: "Holiday")
        grid.reload!

        assert_equal :closed, grid.day(tuesday).state
      end

      def test_rule_precedence_date_over_window_over_weekday
        monday = Date.new(2027, 2, 8)
        tuesday = Date.new(2027, 2, 9)
        wednesday = Date.new(2027, 2, 10)

        create_rule(kind: "weekday", weekday: 1, cap: 10)
        create_rule(kind: "weekday", weekday: 2, cap: 10)
        create_rule(kind: "weekday", weekday: 3, cap: 10)
        # Wide window
        create_rule(kind: "window", name: "wide_p5", starts_on: Date.new(2027, 2, 1), ends_on: Date.new(2027, 2, 28),
                    cap: 20, priority: 5)
        # Narrower window with same priority wins over wide window
        create_rule(kind: "window", name: "narrow_p5", starts_on: monday, ends_on: wednesday, cap: 30, priority: 5)
        # Higher priority window wins over narrower window
        create_rule(kind: "window", name: "wide_p10", starts_on: Date.new(2027, 2, 1), ends_on: Date.new(2027, 2, 28),
                    cap: 40, priority: 10)
        # Specific date cap always wins
        create_rule(kind: "date", date: tuesday, cap: 55)

        grid = Grid.new(@location, from: monday, to: wednesday, now: @now)

        assert_equal 40, grid.day(monday).cap
        assert_equal 55, grid.day(tuesday).cap
        assert_equal 40, grid.day(wednesday).cap
      end

      def test_whole_day_sums_all_slots_and_slot_view_filters_by_slot
        date = Date.new(2027, 2, 3)
        create_rule(kind: "weekday", weekday: 3, cap: 20, slot: "")
        create_rule(kind: "weekday", weekday: 3, cap: 8, slot: "am")
        create_rule(kind: "weekday", weekday: 3, cap: 8, slot: "pm")

        create_reservation(date:, weight: 3, slot: "")
        create_reservation(date:, weight: 5, slot: "am")
        create_reservation(date:, weight: 4, slot: "pm")

        day_grid = Grid.new(@location, from: date, to: date, now: @now)

        assert_equal 12, day_grid.day(date).used
        assert_equal 8, day_grid.day(date).remaining

        am_grid = Grid.new(@location, from: date, to: date, slot: :am, now: @now)

        assert_equal :am, am_grid.day(date).slot
        assert_equal 5, am_grid.day(date).used
        assert_equal 3, am_grid.day(date).remaining
        assert_equal 8, am_grid.day(date).cap
      end

      def test_pricing_resolver_hook
        date = Date.new(2027, 2, 3)
        ActsAtCapacity.configure do |config|
          config.pricing_resolver = lambda { |holder:, date:, slot:, day:|
            { holder_name: holder.name, date:, slot:, state: day.state, fee: 1500 }
          }
        end

        with_pricing = Grid.new(@location, from: date, to: date, now: @now).day(date)

        assert_equal({ holder_name: "Central Hub", date:, slot: nil, state: :open, fee: 1500 }, with_pricing.pricing)

        without_pricing = Grid.new(@location, from: date, to: date, now: @now, include_pricing: false).day(date)

        assert_nil without_pricing.pricing
      end

      def test_batch_query_count_is_constant_over_90_plus_days
        (1..6).each { |wday| create_rule(kind: "weekday", weekday: wday, cap: 20) }
        Exceptions.close_date!(@location, Date.new(2027, 3, 15), reason: "Holiday")
        create_reservation(date: Date.new(2027, 2, 10), weight: 5)
        create_reservation(date: Date.new(2027, 4, 20), weight: 3)

        small_range_queries = count_queries do
          grid = Grid.new(@location, from: Date.new(2027, 2, 1), to: Date.new(2027, 2, 7), now: @now)

          assert_equal 7, grid.days.size
        end

        large_range_queries = count_queries do
          grid = Grid.new(@location, from: Date.new(2027, 2, 1), to: Date.new(2027, 5, 31), now: @now)

          assert_equal 120, grid.days.size
          assert_equal 1, grid.changes.size
        end

        assert_operator small_range_queries, :<=, 3
        assert_equal small_range_queries, large_range_queries
      end

      def test_lock_usage_option_works_across_adapters
        date = Date.new(2027, 2, 3)
        create_rule(kind: "weekday", weekday: 3, cap: 10)
        create_reservation(date:, weight: 4, status: "confirmed")

        ActiveRecord::Base.transaction do
          grid = Grid.new(@location, from: date, to: date, now: @now, lock_usage: true)

          assert_equal 4, grid.day(date).used
          assert_equal 6, grid.day(date).remaining
        end
      end

      def test_empty_date_range_returns_no_days
        grid = Grid.new(@location, from: Date.new(2027, 2, 10), to: Date.new(2027, 2, 5), now: @now)

        assert_equal [], grid.days
        assert_equal [], grid.months
        assert_equal [], grid.changes
        assert_equal [], grid.over_days
        assert_not grid.any_bookable?
      end
    end
  end
end
