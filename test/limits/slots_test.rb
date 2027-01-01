# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Limits
    class SlotsTest < ActsAtCapacity::TestCase
      setup do
        @location = Location.create!(name: "West Hub", time_zone: "UTC")
      end

      test "effective_caps_for returns both slot rule and whole-day rule when slot is given" do
        monday = Date.new(2027, 3, 1)
        Manager.set_weekday_cap!(@location, 1, 50)
        Manager.set_weekday_cap!(@location, 1, 20, slot: :am)
        Manager.set_weekday_cap!(@location, 1, 35, slot: :pm)

        rule_set = RuleSet.new(@location, from: monday, to: monday)

        whole = rule_set.effective_caps_for(monday)

        assert_nil whole[:slot_rule]
        assert_equal 50, whole[:day_rule].cap
        assert_nil whole[:day_rule].slot

        am = rule_set.effective_caps_for(monday, slot: :am)

        assert_equal 20, am[:slot_rule].cap
        assert_equal :am, am[:slot_rule].slot
        assert_equal 50, am[:day_rule].cap

        pm = Resolver.effective_caps_for(@location, monday, slot: "pm", rule_set: rule_set)

        assert_equal 35, pm[:slot_rule].cap
        assert_equal 50, pm[:day_rule].cap

        evening = rule_set.effective_caps_for(monday, slot: :evening)

        assert_nil evening[:slot_rule]
        assert_equal 50, evening[:day_rule].cap
      end

      test "closed_by_cap? returns true if either slot rule or whole-day rule is zero" do
        monday = Date.new(2027, 3, 1)
        tuesday = Date.new(2027, 3, 2)
        wednesday = Date.new(2027, 3, 3)

        Manager.set_weekday_cap!(@location, 1, 50)
        Manager.set_weekday_cap!(@location, 1, 0, slot: :am)
        Manager.set_weekday_cap!(@location, 1, 20, slot: :pm)

        Manager.set_date_cap!(@location, tuesday, 0)
        Manager.set_date_cap!(@location, tuesday, 15, slot: :am)

        Manager.set_weekday_cap!(@location, 3, 40)

        rule_set = RuleSet.new(@location, from: monday, to: wednesday)

        assert rule_set.closed_by_cap?(monday, slot: :am)
        assert_not rule_set.closed_by_cap?(monday, slot: :pm)
        assert_not rule_set.closed_by_cap?(monday)

        assert rule_set.closed_by_cap?(tuesday)
        assert rule_set.closed_by_cap?(tuesday, slot: :am)
        assert rule_set.closed_by_cap?(tuesday, slot: :pm)

        assert_not rule_set.closed_by_cap?(wednesday)
        assert_not rule_set.closed_by_cap?(wednesday, slot: :am)
      end

      test "slot precedence resolves independently from whole-day rules" do
        target = Date.new(2027, 4, 12) # Monday

        Manager.set_weekday_cap!(@location, 1, 100)
        Manager.set_date_cap!(@location, target, 120)
        Manager.set_window_cap!(
          @location,
          name: "am_peak",
          starts_on: Date.new(2027, 4, 10),
          ends_on: Date.new(2027, 4, 15),
          cap: 15,
          slot: :am
        )

        rule_set = RuleSet.new(@location, from: target, to: target)
        caps = rule_set.effective_caps_for(target, slot: :am)

        assert_equal 15, caps[:slot_rule].cap
        assert_equal "window", caps[:slot_rule].rule_kind
        assert_equal 120, caps[:day_rule].cap
        assert_equal "date", caps[:day_rule].rule_kind
      end

      test "normalizes slot representations identically across reads and writes" do
        target = Date.new(2027, 5, 10)
        first = Manager.set_date_cap!(@location, target, 10, slot: :am)
        second = Manager.set_date_cap!(@location, target, 18, slot: " am ")

        assert_equal first.id, second.id
        assert_equal 18, Resolver.cap_for(@location, target, slot: "am")
        assert_equal 18, Resolver.cap_for(@location, target, slot: :am)
        assert_nil Resolver.cap_for(@location, target, slot: "")
        assert_nil Resolver.cap_for(@location, target, slot: nil)
      end

      test "loads mixed whole-day and slot rules in a single SQL query" do
        Manager.set_weekday_cap!(@location, 1..5, 60)
        Manager.set_weekday_cap!(@location, 1..5, 25, slot: :am)
        Manager.set_weekday_cap!(@location, 1..5, 35, slot: :pm)
        Manager.set_date_cap!(@location, Date.new(2027, 7, 15), 10, slot: :pm)

        rule_set = nil
        queries = count_queries do
          rule_set = RuleSet.new(@location, from: Date.new(2027, 7, 1), to: Date.new(2027, 7, 31))
        end

        assert_equal 1, queries

        lookup_queries = count_queries do
          assert_equal 10, rule_set.cap_for(Date.new(2027, 7, 15), slot: :pm)
          assert_equal 25, rule_set.cap_for(Date.new(2027, 7, 15), slot: :am)
          assert_equal 60, rule_set.cap_for(Date.new(2027, 7, 15))
        end

        assert_equal 0, lookup_queries
      end
    end
  end
end
