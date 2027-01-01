# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Calendar
    class ExceptionsTest < ActsAtCapacity::TestCase
      def setup
        super
        @location = Location.create!(name: "South Depot", time_zone: "UTC")
        @zone = Zone.create!(location: @location, name: "Downtown Zone")
        @actor = Struct.new(:id) { def self.name = "User" }.new(42)
      end

      def test_close_and_clear_date_exception
        date = Date.new(2027, 3, 10)
        exc = Exceptions.close_date!(@location, date, reason: "Inventory", actor: @actor, metadata: { ticket: "A-1" })

        assert_not exc.available?
        assert_equal "Inventory", exc.reason
        assert_equal "User:42", exc.actor
        assert_equal({ "ticket" => "A-1" }, exc.metadata)

        # Updating same date/slot upserts cleanly
        updated = Exceptions.close_date!(@location, date, reason: "Updated reason", actor: "admin")

        assert_equal exc.id, updated.id
        assert_equal "Updated reason", updated.reason
        assert_equal "admin", updated.actor

        cleared = Exceptions.clear_date_exception!(@location, date)

        assert_equal exc.id, cleared.id
        assert_nil Exceptions.clear_date_exception!(@location, date)
      end

      def test_open_date_raises_parent_closed_error_when_parent_closed
        date = Date.new(2027, 3, 10) # Wednesday
        Exceptions.close_date!(@location, date, reason: "Holiday")

        error = assert_raises(ActsAtCapacity::ParentClosedError) do
          Exceptions.open_date!(@zone, date, reason: "Override attempt")
        end

        assert_equal date, error.date
        assert_equal @zone, error.holder
        assert_equal "closed", error.reason
      end

      def test_open_date_raises_parent_closed_error_on_parent_usual_closed_day
        sunday = Date.new(2027, 3, 14)

        assert_raises(ActsAtCapacity::ParentClosedError) do
          Exceptions.open_date!(@zone, sunday, reason: "Try Sunday")
        end
      end

      def test_open_date_raises_parent_closed_error_on_parent_zero_cap
        date = Date.new(2027, 3, 10)
        scope = Scope.for(@location)
        ActsAtCapacity::Rule.create!(
          tenant_id: scope.tenant_id,
          holder_type: scope.holder_type,
          holder_id: scope.holder_id,
          rule_kind: "date",
          date:,
          slot: "",
          cap: 0
        )

        assert_raises(ActsAtCapacity::ParentClosedError) do
          Exceptions.open_date!(@zone, date, reason: "Override zero cap")
        end
      end

      def test_toggle_date_cycles_close_undo_and_open_undo
        weekday = Date.current + 10
        weekday += 1 if weekday.sunday?
        sunday = weekday + (7 - weekday.wday)

        # Open weekday -> close -> undo
        closed = Exceptions.toggle_date!(@location, weekday, reason: "Paused")

        assert_instance_of ActsAtCapacity::Exception, closed
        assert_not closed.available?

        undone = Exceptions.toggle_date!(@location, weekday)

        assert_predicate undone, :destroyed?
        assert_equal 0, ActsAtCapacity::Exception.count

        # Usual closed Sunday -> open -> undo
        opened = Exceptions.toggle_date!(@location, sunday, reason: "Extra shift")

        assert_predicate opened, :available?

        undone_sunday = Exceptions.toggle_date!(@location, sunday)

        assert_predicate undone_sunday, :destroyed?
        assert_equal 0, ActsAtCapacity::Exception.count
      end

      def test_toggle_date_is_noop_for_past_and_parent_closed
        yesterday = Date.current - 1

        assert_nil Exceptions.toggle_date!(@location, yesterday)

        future_day = Date.current + 10
        future_day += 1 if future_day.sunday?
        Exceptions.close_date!(@location, future_day, reason: "Parent closed")

        assert_nil Exceptions.toggle_date!(@zone, future_day)
      end

      def test_slot_level_exceptions_are_independent
        date = Date.new(2027, 3, 10)
        Exceptions.close_date!(@location, date, slot: :am, reason: "AM full maintenance")

        am_day = Grid.new(@location, from: date, to: date, slot: :am, now: Time.utc(2027, 3, 1)).day(date)
        pm_day = Grid.new(@location, from: date, to: date, slot: :pm, now: Time.utc(2027, 3, 1)).day(date)

        assert_equal :closed, am_day.state
        assert_equal :open, pm_day.state

        # Parent closed :am slot blocks child from opening :am, but not :pm
        assert_raises(ActsAtCapacity::ParentClosedError) do
          Exceptions.open_date!(@zone, date, slot: :am)
        end
        assert_predicate Exceptions.open_date!(@zone, date, slot: :pm), :available?
      end
    end
  end
end
