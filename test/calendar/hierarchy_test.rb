# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Calendar
    class HierarchyTest < ActsAtCapacity::TestCase
      def setup
        super
        @location = Location.create!(name: "Main Hub", time_zone: "UTC")
        @zone = Zone.create!(location: @location, name: "North Zone")
        @now = Time.utc(2027, 2, 1, 9, 0, 0) # Monday
      end

      def create_rule(holder, kind:, cap:, slot: "", weekday: nil, date: nil)
        scope = Scope.for(holder)
        ActsAtCapacity::Rule.create!(
          tenant_id: scope.tenant_id,
          holder_type: scope.holder_type,
          holder_id: scope.holder_id,
          rule_kind: kind,
          cap:,
          slot:,
          weekday:,
          date:
        )
      end

      def test_child_sees_parent_closed_when_parent_explicitly_closed
        date = Date.new(2027, 2, 3) # Wednesday
        create_rule(@location, kind: "weekday", weekday: 3, cap: 50)
        create_rule(@zone, kind: "weekday", weekday: 3, cap: 15)
        Exceptions.close_date!(@location, date, reason: "Holiday")

        day = Grid.new(@zone, from: date, to: date, now: @now).day(date)

        assert_equal :parent_closed, day.state
        assert_predicate day, :closed?
        assert_not day.bookable?
        assert_nil day.toggle_action
        assert_equal :closed, day.parent_day.state
      end

      def test_child_sees_parent_closed_when_parent_cap_is_zero
        date = Date.new(2027, 2, 3)
        create_rule(@location, kind: "date", date:, cap: 0)
        create_rule(@zone, kind: "weekday", weekday: 3, cap: 10)

        day = Grid.new(@zone, from: date, to: date, now: @now).day(date)

        assert_equal :parent_closed, day.state
        assert_equal 0, day.parent_day.cap
        assert_nil day.toggle_action
      end

      def test_child_sees_parent_closed_on_parent_usual_closed_weekday
        sunday = Date.new(2027, 2, 7)
        @zone.acts_at_capacity_config[:usual_open_weekdays] = (0..6).to_a

        day = Grid.new(@zone, from: sunday, to: sunday, now: @now).day(sunday)

        assert_equal :parent_closed, day.state
        assert_equal :usual_closed, day.parent_day.state
      end

      def test_child_can_close_day_when_parent_is_open
        date = Date.new(2027, 2, 3)
        create_rule(@location, kind: "weekday", weekday: 3, cap: 50)
        create_rule(@zone, kind: "weekday", weekday: 3, cap: 10)
        Exceptions.close_date!(@zone, date, reason: "Driver unavailable")

        parent_day = Grid.new(@location, from: date, to: date, now: @now).day(date)
        child_day = Grid.new(@zone, from: date, to: date, now: @now).day(date)

        assert_equal :open, parent_day.state
        assert_equal :closed, child_day.state
        assert_equal :undo, child_day.toggle_action
      end

      def test_parent_opening_usual_closed_day_allows_child_to_open_or_be_open
        sunday = Date.new(2027, 2, 7)
        Exceptions.open_date!(@location, sunday, reason: "Weekend event")

        day = Grid.new(@zone, from: sunday, to: sunday, now: @now).day(sunday)

        assert_equal :usual_closed, day.state
        assert_equal :opened, day.parent_day.state
        assert_equal :open, day.toggle_action

        Exceptions.open_date!(@zone, sunday, reason: "Zone staffed")
        reloaded = Grid.new(@zone, from: sunday, to: sunday, now: @now).day(sunday)

        assert_equal :opened, reloaded.state
        assert_predicate reloaded, :bookable?
      end

      def test_hierarchy_grid_remains_o1_queries_over_90_days
        (1..6).each do |wday|
          create_rule(@location, kind: "weekday", weekday: wday, cap: 50)
          create_rule(@zone, kind: "weekday", weekday: wday, cap: 15)
        end

        queries = count_queries do
          grid = Grid.new(@zone, from: Date.new(2027, 2, 1), to: Date.new(2027, 5, 15), now: @now)

          assert_equal 104, grid.days.size
          assert_equal :open, grid.day(Date.new(2027, 3, 10)).state
        end

        assert_operator queries, :<=, 3
      end
    end
  end
end
