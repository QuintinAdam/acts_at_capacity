# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Limits
    class ManagerTest < ActsAtCapacity::TestCase
      setup do
        @location = Location.create!(name: "Central Hub", time_zone: "UTC")
      end

      test "set_weekday_cap! supports single integer, range, array, and atomic upserts" do
        single = Manager.set_weekday_cap!(@location, 0, 0, metadata: { note: "Closed Sunday" })

        assert_instance_of Rule, single
        assert_equal 0, single.weekday
        assert_equal 0, single.cap
        assert_equal({ "note" => "Closed Sunday" }, single.metadata)

        created = Manager.set_weekday_cap!(@location, 1..5, 40)

        assert_equal 5, created.size
        assert_equal [1, 2, 3, 4, 5], created.map(&:weekday)
        assert(created.all? { |r| r.cap == 40 })

        updated = Manager.set_weekday_cap!(@location, [1, 3, 5], 60)

        assert_equal 3, updated.size
        assert_equal 6, Rule.count
        assert_equal 60, Resolver.cap_for(@location, Date.new(2027, 2, 8)) # Monday
        assert_equal 40, Resolver.cap_for(@location, Date.new(2027, 2, 9)) # Tuesday
      end

      test "set_weekday_cap! validates weekdays and rolls back invalid batches" do
        assert_raises(ArgumentError) { Manager.set_weekday_cap!(@location, 7, 10) }
        assert_raises(ArgumentError) { Manager.set_weekday_cap!(@location, -1, 10) }
        assert_raises(ArgumentError) { Manager.set_weekday_cap!(@location, [], 10) }
        assert_raises(ArgumentError) { Manager.set_weekday_cap!(@location, [1, 2, 9], 10) }
        assert_equal 0, Rule.count
      end

      test "set_date_cap! accepts Date, Time, and String and upserts" do
        first = Manager.set_date_cap!(@location, "2027-02-14", 90, metadata: { reason: "peak" })

        assert_instance_of Rule, first
        assert_equal Date.new(2027, 2, 14), first.date
        assert_equal 90, first.cap

        second = Manager.set_date_cap!(@location, Time.utc(2027, 2, 14, 18, 0), 120)

        assert_equal first.id, second.id
        assert_equal 120, second.cap
        assert_equal 1, Rule.count

        third = Manager.set_date_cap!(@location, Date.new(2027, 2, 14), 0)

        assert_equal first.id, third.id
        assert_equal 0, third.cap
      end

      test "set_window_cap! creates and updates by name within the same scope and slot" do
        created = Manager.set_window_cap!(
          @location,
          name: "holiday_rush",
          starts_on: "2027-12-15",
          ends_on: "2027-12-24",
          cap: 80,
          priority: 5,
          metadata: { tag: "q4" }
        )

        assert_instance_of Rule, created
        assert_equal "window", created.rule_kind
        assert_equal "holiday_rush", created.name
        assert_equal 5, created.priority

        updated = Manager.set_window_cap!(
          @location,
          name: "holiday_rush",
          starts_on: Date.new(2027, 12, 10),
          ends_on: Date.new(2027, 12, 24),
          cap: 110,
          priority: 8
        )

        assert_equal created.id, updated.id
        assert_equal Date.new(2027, 12, 10), updated.starts_on
        assert_equal 110, updated.cap
        assert_equal 8, updated.priority
        assert_equal 1, Rule.count

        slot_window = Manager.set_window_cap!(
          @location,
          name: "holiday_rush",
          starts_on: Date.new(2027, 12, 10),
          ends_on: Date.new(2027, 12, 24),
          cap: 40,
          slot: :am
        )

        assert_not_equal created.id, slot_window.id
        assert_equal 2, Rule.count
      end

      test "set_window_cap! validates name, dates, and priority" do
        assert_raises(ArgumentError) do
          Manager.set_window_cap!(
            @location,
            name: "   ",
            starts_on: Date.new(2027, 3, 1),
            ends_on: Date.new(2027, 3, 5),
            cap: 10
          )
        end

        assert_raises(ArgumentError) do
          Manager.set_window_cap!(
            @location,
            name: "bad_dates",
            starts_on: Date.new(2027, 3, 10),
            ends_on: Date.new(2027, 3, 5),
            cap: 10
          )
        end

        assert_raises(ArgumentError) do
          Manager.set_window_cap!(
            @location,
            name: "bad_priority",
            starts_on: Date.new(2027, 3, 1),
            ends_on: Date.new(2027, 3, 5),
            cap: 10,
            priority: 1.5
          )
        end
      end

      test "remove_cap! deletes matching rules and returns count deleted" do
        Manager.set_weekday_cap!(@location, 1..5, 25)
        Manager.set_weekday_cap!(@location, 1, 10, slot: :am)
        Manager.set_date_cap!(@location, Date.new(2027, 4, 1), 50)
        Manager.set_window_cap!(
          @location,
          name: "spring",
          starts_on: Date.new(2027, 4, 1),
          ends_on: Date.new(2027, 4, 30),
          cap: 35
        )

        assert_equal 1, Manager.remove_cap!(@location, weekday: 1)
        assert_equal 10, Resolver.cap_for(@location, Date.new(2027, 4, 5), slot: :am)
        assert_equal 2, Manager.remove_cap!(@location, weekday: [2, 3])
        assert_equal 1, Manager.remove_cap!(@location, date: "2027-04-01")
        assert_equal 1, Manager.remove_cap!(@location, window: "spring")
        assert_equal 0, Manager.remove_cap!(@location, window: "nonexistent")
        assert_equal 1, Manager.remove_cap!(@location, weekday: 1, slot: :am)

        assert_raises(ArgumentError) { Manager.remove_cap!(@location) }
        assert_raises(ArgumentError) { Manager.remove_cap!(@location, weekday: 1, date: Date.current) }
      end

      test "validate_cap! accepts non-negative integers and rejects invalid values" do
        assert_equal 0, Manager.validate_cap!(0)
        assert_equal 42, Manager.validate_cap!(42)

        [-1, 3.5, "10", nil, true, false, :unlimited].each do |invalid|
          assert_raises(ArgumentError) { Manager.validate_cap!(invalid) }
        end
      end

      test "respects explicit tenant_id and column tenancy mode" do
        ActsAtCapacity.configure do |c|
          c.tenancy = :column
          c.current_tenant = -> { "alpha" }
        end

        Manager.set_date_cap!(@location, Date.new(2027, 5, 1), 10)
        Manager.set_date_cap!(@location, Date.new(2027, 5, 1), 20, tenant_id: "beta")

        assert_equal 10, Resolver.cap_for(@location, Date.new(2027, 5, 1))
        assert_equal 20, Resolver.cap_for(@location, Date.new(2027, 5, 1), tenant_id: "beta")

        assert_equal 1, Manager.remove_cap!(@location, date: Date.new(2027, 5, 1))
        assert_nil Resolver.cap_for(@location, Date.new(2027, 5, 1))
        assert_equal 20, Resolver.cap_for(@location, Date.new(2027, 5, 1), tenant_id: "beta")
      end
    end
  end
end
