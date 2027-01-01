# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Cutoffs
    class PolicyTest < ActsAtCapacity::TestCase
      def setup
        super
        @location = Location.create!(name: "West Hub", time_zone: "UTC")
        @zone = Zone.create!(location: @location, name: "Harbor Zone")
      end

      def test_string_cutoff_and_today_in_holder_time_zone
        policy = Policy.new(@location, config: { time_zone: "America/New_York", cutoff: "14:00" })
        date = Date.new(2027, 1, 15)

        cutoff = policy.cutoff_at(date)

        assert_equal "America/New_York", policy.time_zone.name
        assert_equal 14, cutoff.hour
        assert_equal 0, cutoff.min
        assert_equal Time.utc(2027, 1, 15, 19, 0, 0), cutoff.utc

        before = Time.utc(2027, 1, 15, 18, 59, 59)
        at_cutoff = Time.utc(2027, 1, 15, 19, 0, 0)

        assert_not policy.cutoff_passed?(date, now: before)
        assert policy.cutoff_passed?(date, now: at_cutoff)
        assert policy.cutoff_passed?(date - 1, now: before)
      end

      def test_hash_weekday_cutoff_overrides
        policy = Policy.new(
          @location,
          config: { time_zone: "UTC", cutoff: { 6 => "12:00", default: "14:00" } }
        )

        friday = Date.new(2027, 2, 5)
        saturday = Date.new(2027, 2, 6)

        assert_equal 14, policy.cutoff_at(friday).hour
        assert_equal 12, policy.cutoff_at(saturday).hour
      end

      def test_proc_cutoff_receives_date_slot_and_holder
        cutoff_proc = lambda { |date:, slot:, holder:|
          assert_equal @location, holder
          return "10:00" if slot == :am
          return "16:00" if slot == :pm

          Time.utc(date.year, date.month, date.day, 13, 30, 0)
        }
        policy = Policy.new(@location, config: { time_zone: "UTC", cutoff: cutoff_proc })
        date = Date.new(2027, 2, 10)

        assert_equal 10, policy.cutoff_at(date, slot: :am).hour
        assert_equal 16, policy.cutoff_at(date, slot: :pm).hour
        assert_equal 13, policy.cutoff_at(date).hour
        assert_equal 30, policy.cutoff_at(date).min
      end

      def test_parent_child_stricter_cutoff_and_additive_lead_times
        @location.acts_at_capacity_config.merge!(
          cutoff: "14:00",
          min_lead_time: 2.hours,
          min_lead_days: 1
        )
        @zone.acts_at_capacity_config.merge!(
          cutoff: "16:00",
          min_lead_time: 1.hour,
          extra_lead_time: 3.hours,
          min_lead_days: 1,
          extra_lead_days: 2
        )

        child_policy = Policy.new(@zone)
        date = Date.new(2027, 2, 10)

        # Parent 14:00 is stricter than child 16:00
        assert_equal 14, child_policy.cutoff_at(date).hour
        assert_equal 6.hours, child_policy.effective_min_lead_time
        assert_equal 4, child_policy.effective_min_lead_days

        # Child with stricter cutoff wins over parent
        @zone.acts_at_capacity_config[:cutoff] = "11:00"

        assert_equal 11, Policy.new(@zone).cutoff_at(date).hour
      end

      def test_min_lead_time_anchor_with_and_without_cutoff
        monday = Date.new(2027, 2, 1)
        tuesday = Date.new(2027, 2, 2)
        wednesday = Date.new(2027, 2, 3)

        with_cutoff = Policy.new(@location, config: { time_zone: "UTC", cutoff: "14:00", min_lead_time: 36.hours })
        now = Time.utc(2027, 2, 1, 10, 0, 0) # now + 36h = Tue 22:00

        assert with_cutoff.cutoff_passed?(monday, now:)
        assert with_cutoff.cutoff_passed?(tuesday, now:)
        assert_not with_cutoff.cutoff_passed?(wednesday, now:)

        without_cutoff = Policy.new(@location, config: { time_zone: "UTC", cutoff: nil, min_lead_time: 6.hours })
        evening = Time.utc(2027, 2, 1, 20, 0, 0) # now + 6h = Tue 02:00

        assert without_cutoff.cutoff_passed?(monday, now: evening)
        assert_not without_cutoff.cutoff_passed?(tuesday, now: evening)
      end

      def test_min_lead_days_with_closed_dates_and_earliest_available_date
        policy = Policy.new(
          @location,
          config: {
            time_zone: "UTC",
            cutoff: "14:00",
            min_lead_days: 2,
            skip_closed_days: true,
            skip_weekends: false,
            usual_open_weekdays: [1, 2, 3, 4, 5, 6]
          }
        )

        # Friday 2027-02-05 -> +1 Sat 06, skip Sun 07, +2 Mon 08
        now = Time.utc(2027, 2, 5, 10, 0, 0)

        assert policy.cutoff_passed?(Date.new(2027, 2, 6), now:)
        assert policy.cutoff_passed?(Date.new(2027, 2, 7), now:)
        assert_not policy.cutoff_passed?(Date.new(2027, 2, 8), now:)

        # If Sat 06 is also closed, earliest becomes Tue 09
        closed = Set.new([Date.new(2027, 2, 6)])

        assert policy.cutoff_passed?(Date.new(2027, 2, 8), now:, closed_dates: closed)
        assert_not policy.cutoff_passed?(Date.new(2027, 2, 9), now:, closed_dates: closed)

        earliest = policy.earliest_available_date(
          now:,
          bookable_predicate: ->(d) { d != Date.new(2027, 2, 8) }
        )

        assert_equal Date.new(2027, 2, 9), earliest
      end

      def test_time_zone_proc_and_invalid_values
        proc_policy = Policy.new(@location, config: { time_zone: lambda { |h|
          h.name.include?("West") ? "America/Los_Angeles" : "UTC"
        } })

        assert_equal "America/Los_Angeles", proc_policy.time_zone.name

        assert_raises(ConfigurationError) do
          Policy.new(@location, config: { time_zone: "Mars/Olympus_Mons" }).time_zone
        end

        assert_raises(ConfigurationError) do
          Policy.new(@location, config: { cutoff: "25:00" }).cutoff_at(Date.new(2027, 2, 1))
        end
      end
    end
  end
end
