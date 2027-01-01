# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Limits
    class ResolverTest < ActsAtCapacity::TestCase
      setup do
        @location = Location.create!(name: "North Hub", time_zone: "UTC")
        @other_location = Location.create!(name: "South Hub", time_zone: "UTC")
      end

      test "returns nil when no rules exist (unlimited)" do
        date = Date.new(2027, 5, 3) # Monday

        assert_nil Resolver.rule_for(@location, date)
        assert_nil Resolver.cap_for(@location, date)
        assert_not RuleSet.new(@location).closed_by_cap?(date)
      end

      test "resolves full precedence order: date > window > weekday > unlimited" do
        monday = Date.new(2027, 2, 8)
        tuesday = Date.new(2027, 2, 9)
        sunday = Date.new(2027, 2, 14)
        later_monday = Date.new(2027, 2, 22)

        Manager.set_weekday_cap!(@location, 1..5, 40)
        window = Manager.set_window_cap!(
          @location,
          name: "peak_week",
          starts_on: Date.new(2027, 2, 8),
          ends_on: Date.new(2027, 2, 14),
          cap: 80,
          priority: 5
        )
        specific = Manager.set_date_cap!(@location, monday, 120)

        rule_set = RuleSet.new(@location, from: Date.new(2027, 2, 1), to: Date.new(2027, 2, 28))

        monday_resolved = rule_set.rule_for(monday)

        assert_equal 120, monday_resolved.cap
        assert_equal "date", monday_resolved.rule_kind
        assert_equal specific.id, monday_resolved.rule.id
        assert_equal 1, monday_resolved.span_days

        tuesday_resolved = rule_set.rule_for(tuesday)

        assert_equal 80, tuesday_resolved.cap
        assert_equal "window", tuesday_resolved.rule_kind
        assert_equal window.id, tuesday_resolved.rule.id
        assert_equal 7, tuesday_resolved.span_days

        sunday_resolved = rule_set.rule_for(sunday)

        assert_equal 80, sunday_resolved.cap
        assert_equal "window", sunday_resolved.rule_kind

        later_monday_resolved = rule_set.rule_for(later_monday)

        assert_equal 40, later_monday_resolved.cap
        assert_equal "weekday", later_monday_resolved.rule_kind

        later_sunday_resolved = rule_set.rule_for(Date.new(2027, 2, 28))

        assert_nil later_sunday_resolved
      end

      test "window tie-breaking: highest priority wins, then narrowest span, then newest id" do
        target = Date.new(2027, 6, 15)

        Manager.set_window_cap!(
          @location,
          name: "wide_low",
          starts_on: Date.new(2027, 6, 1),
          ends_on: Date.new(2027, 6, 30),
          cap: 100,
          priority: 1
        )
        Manager.set_window_cap!(
          @location,
          name: "narrow_low",
          starts_on: Date.new(2027, 6, 14),
          ends_on: Date.new(2027, 6, 16),
          cap: 60,
          priority: 1
        )

        assert_equal 60, Resolver.cap_for(@location, target)

        Manager.set_window_cap!(
          @location,
          name: "equal_span_newer",
          starts_on: Date.new(2027, 6, 14),
          ends_on: Date.new(2027, 6, 16),
          cap: 45,
          priority: 1
        )

        assert_equal 45, Resolver.cap_for(@location, target)

        Manager.set_window_cap!(
          @location,
          name: "wide_high_priority",
          starts_on: Date.new(2027, 6, 1),
          ends_on: Date.new(2027, 6, 30),
          cap: 25,
          priority: 10
        )
        resolved = Resolver.rule_for(@location, target)

        assert_equal 25, resolved.cap
        assert_equal 10, resolved.priority
        assert_equal 30, resolved.span_days
      end

      test "cap of zero explicitly closes date instead of treating as unlimited" do
        target = Date.new(2027, 12, 25)
        Manager.set_weekday_cap!(@location, target.wday, 50)
        Manager.set_date_cap!(@location, target, 0)

        resolved = Resolver.rule_for(@location, target)

        assert_equal 0, resolved.cap
        assert_predicate resolved, :closed?
        assert_predicate resolved, :limited?
        assert_not resolved.unlimited?
        assert_equal 0, Resolver.cap_for(@location, target)
        assert RuleSet.new(@location).closed_by_cap?(target)
      end

      test "resolved rule helper predicates" do
        limited = ResolvedRule.new(rule: nil, cap: 10, rule_kind: "weekday", slot: nil, priority: 0, span_days: Float::INFINITY)

        assert_predicate limited, :limited?
        assert_not limited.closed?
        assert_not limited.unlimited?

        closed = ResolvedRule.new(rule: nil, cap: 0, rule_kind: "date", slot: :am, priority: 0, span_days: 1)

        assert_predicate closed, :limited?
        assert_predicate closed, :closed?
        assert_not closed.unlimited?

        unlimited = ResolvedRule.new(rule: nil, cap: nil, rule_kind: nil, slot: nil, priority: 0, span_days: Float::INFINITY)

        assert_not unlimited.limited?
        assert_not unlimited.closed?
        assert_predicate unlimited, :unlimited?
      end

      test "batch loads rules in a single SQL query and resolves full year with zero extra queries" do
        Manager.set_weekday_cap!(@location, 1..5, 30)
        Manager.set_weekday_cap!(@location, 0, 0)
        Manager.set_window_cap!(
          @location,
          name: "summer",
          starts_on: Date.new(2027, 7, 1),
          ends_on: Date.new(2027, 8, 31),
          cap: 50
        )
        Manager.set_date_cap!(@location, Date.new(2027, 7, 4), 0)

        start_date = Date.new(2027, 1, 1)
        end_date = Date.new(2027, 12, 31)

        rule_set = nil
        queries = count_queries do
          rule_set = RuleSet.new(@location, from: start_date, to: end_date)
        end

        assert_equal 1, queries

        lookup_queries = count_queries do
          (start_date..end_date).each do |day|
            rule_set.cap_for(day)
            Resolver.cap_for(@location, day, rule_set: rule_set)
            Resolver.rule_for(@location, day, rule_set: rule_set)
            Resolver.effective_caps_for(@location, day, rule_set: rule_set)
          end
        end

        assert_equal 0, lookup_queries
        assert_equal 0, rule_set.cap_for(Date.new(2027, 7, 4))
        assert_equal 50, rule_set.cap_for(Date.new(2027, 7, 5))
      end

      test "range filtering includes weekdays and overlapping dates/windows only" do
        Manager.set_weekday_cap!(@location, 1, 10)
        Manager.set_date_cap!(@location, Date.new(2027, 3, 5), 20)
        Manager.set_date_cap!(@location, Date.new(2027, 4, 1), 30)
        Manager.set_window_cap!(
          @location,
          name: "overlap_start",
          starts_on: Date.new(2027, 2, 25),
          ends_on: Date.new(2027, 3, 2),
          cap: 15
        )
        Manager.set_window_cap!(
          @location,
          name: "outside_window",
          starts_on: Date.new(2027, 5, 1),
          ends_on: Date.new(2027, 5, 10),
          cap: 99
        )

        subset = RuleSet.new(@location, from: Date.new(2027, 3, 1), to: Date.new(2027, 3, 31))

        assert_equal 3, subset.rules.size
        assert_equal 15, subset.cap_for(Date.new(2027, 3, 2))
        assert_equal 20, subset.cap_for(Date.new(2027, 3, 5))
        assert_equal 10, subset.cap_for(Date.new(2027, 3, 8)) # Monday

        all_rules = RuleSet.new(@location)

        assert_equal 5, all_rules.rules.size
      end

      test "reload! refreshes cached rules after external database changes" do
        target = Date.new(2027, 9, 6) # Monday
        Manager.set_weekday_cap!(@location, 1, 20)

        rule_set = RuleSet.new(@location, from: target, to: target)

        assert_equal 20, rule_set.cap_for(target)

        Manager.set_date_cap!(@location, target, 5)

        assert_equal 20, rule_set.cap_for(target)

        rule_set.reload!

        assert_equal 5, rule_set.cap_for(target)
      end

      test "isolates rules across holders and tenants" do
        target = Date.new(2027, 10, 4) # Monday
        Manager.set_weekday_cap!(@location, 1, 15)
        Manager.set_weekday_cap!(@other_location, 1, 90)
        Manager.set_weekday_cap!(:global, 1, 500)

        assert_equal 15, Resolver.cap_for(@location, target)
        assert_equal 90, Resolver.cap_for(@other_location, target)
        assert_equal 500, Resolver.cap_for(:global, target)

        ActsAtCapacity.configure do |c|
          c.tenancy = :column
          c.current_tenant = -> { "tenant_a" }
        end
        Manager.set_weekday_cap!(@location, 1, 11)
        Manager.set_weekday_cap!(@location, 1, 22, tenant_id: "tenant_b")

        assert_equal 11, Resolver.cap_for(@location, target)
        assert_equal 22, Resolver.cap_for(@location, target, tenant_id: "tenant_b")
      end

      test "coerces Date, Time, TimeWithZone, and String dates" do
        target = Date.new(2027, 8, 10)
        Manager.set_date_cap!(@location, target, 33)

        rule_set = RuleSet.new(@location, from: "2027-08-01", to: "2027-08-31")

        assert_equal 33, rule_set.cap_for(target)
        assert_equal 33, rule_set.cap_for(Time.utc(2027, 8, 10, 14, 30))
        assert_equal 33, rule_set.cap_for(Time.zone.local(2027, 8, 10, 9, 0))
        assert_equal 33, rule_set.cap_for("2027-08-10")
        assert_raises(ArgumentError) { rule_set.cap_for(12_345) }
      end
    end
  end
end
