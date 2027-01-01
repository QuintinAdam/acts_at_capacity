# frozen_string_literal: true

require "test_helper"

module ActsAtCapacity
  module Cutoffs
    class TimezoneDstTest < ActsAtCapacity::TestCase
      def setup
        super
        @location = Location.create!(name: "NYC Hub", time_zone: "America/New_York")
        @policy = Policy.new(@location, config: { time_zone: :time_zone, cutoff: "14:00" })
      end

      def test_today_differs_from_utc_near_midnight
        # 2027-01-15 03:00 UTC is still 2027-01-14 22:00 EST in New York
        now = Time.utc(2027, 1, 15, 3, 0, 0)

        assert_equal Date.new(2027, 1, 14), @policy.today(now)
        assert_not @policy.cutoff_passed?(Date.new(2027, 1, 15), now:)
      end

      def test_spring_forward_dst_transition
        # US DST springs forward on 2027-03-14 (EST -05:00 -> EDT -04:00)
        day_before = Date.new(2027, 3, 13)
        dst_day = Date.new(2027, 3, 14)

        assert_equal Time.utc(2027, 3, 13, 19, 0, 0), @policy.cutoff_at(day_before).utc
        assert_equal Time.utc(2027, 3, 14, 18, 0, 0), @policy.cutoff_at(dst_day).utc

        # Non-existent 02:30 local time resolves safely without raising
        early_policy = Policy.new(@location, config: { time_zone: :time_zone, cutoff: "02:30" })
        spring_cutoff = early_policy.cutoff_at(dst_day)

        assert_equal "America/New_York", spring_cutoff.time_zone.name
        assert_equal dst_day, spring_cutoff.to_date
        assert_equal 3, spring_cutoff.hour
        assert_equal 30, spring_cutoff.min
      end

      def test_fall_back_dst_transition
        # US DST falls back on 2027-11-07 (EDT -04:00 -> EST -05:00)
        day_before = Date.new(2027, 11, 6)
        dst_day = Date.new(2027, 11, 7)

        assert_equal Time.utc(2027, 11, 6, 18, 0, 0), @policy.cutoff_at(day_before).utc
        assert_equal Time.utc(2027, 11, 7, 19, 0, 0), @policy.cutoff_at(dst_day).utc

        # Ambiguous 01:30 local time picks the first (EDT, earlier/stricter) occurrence deterministically
        early_policy = Policy.new(@location, config: { time_zone: :time_zone, cutoff: "01:30" })
        fall_cutoff = early_policy.cutoff_at(dst_day)

        assert_equal "America/New_York", fall_cutoff.time_zone.name
        assert_equal dst_day, fall_cutoff.to_date
        assert_equal 1, fall_cutoff.hour
        assert_equal 30, fall_cutoff.min
        assert_predicate fall_cutoff, :dst?
        assert_equal Time.utc(2027, 11, 7, 5, 30, 0), fall_cutoff.utc
      end

      def test_min_lead_time_wall_clock_day_vs_elapsed_24_hours_across_spring_forward
        # 2027-03-13 14:00 EST + 1.day = 2027-03-14 14:00 EDT (23 real hours, passes 14:00 cutoff)
        # 2027-03-13 14:00 EST + 24.hours = 2027-03-14 15:00 EDT (misses 14:00 cutoff)
        dst_day = Date.new(2027, 3, 14)
        now = Time.utc(2027, 3, 13, 19, 0, 0) # 14:00 EST

        wall_policy = Policy.new(@location, config: { time_zone: :time_zone, cutoff: "14:00", min_lead_time: 1.day })
        elapsed_policy = Policy.new(@location,
                                    config: { time_zone: :time_zone, cutoff: "14:00", min_lead_time: 24.hours })

        assert_not wall_policy.cutoff_passed?(dst_day, now: now)
        assert elapsed_policy.cutoff_passed?(dst_day, now: now)
      end

      def test_parent_and_child_in_different_time_zones_pick_earlier_instant
        parent = Location.create!(name: "East Hub", time_zone: "America/New_York")
        child = Zone.create!(location: parent, name: "West Zone", time_zone: "America/Los_Angeles")
        # Both say 14:00 local; East 14:00 EDT (18:00 UTC) is 3 hours earlier than West 14:00 PDT (21:00 UTC)
        parent.acts_at_capacity_config[:cutoff] = "14:00"
        child.acts_at_capacity_config[:cutoff] = "14:00"

        date = Date.new(2027, 7, 15)
        cutoff = Policy.new(child).cutoff_at(date)

        assert_equal Time.utc(2027, 7, 15, 18, 0, 0), cutoff.utc
        assert_equal "America/Los_Angeles", cutoff.time_zone.name
        assert_equal 11, cutoff.hour
      end
    end
  end
end
