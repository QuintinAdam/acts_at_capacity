# frozen_string_literal: true

require "test_helper"

class ModelTest < ActsAtCapacity::TestCase
  class MockLimitsManager
    cattr_accessor :calls, default: []

    def self.set_weekday_cap!(holder, weekdays, cap, slot: nil, metadata: {})
      calls << [:set_weekday_cap!, holder, weekdays, cap, slot, metadata]
      :weekday_saved
    end

    def self.set_date_cap!(holder, date, cap, slot: nil, metadata: {})
      calls << [:set_date_cap!, holder, date, cap, slot, metadata]
      :date_saved
    end

    def self.set_window_cap!(holder, name:, starts_on:, ends_on:, cap:, priority: 0, slot: nil, metadata: {})
      calls << [:set_window_cap!, holder, name, starts_on, ends_on, cap, priority, slot, metadata]
      :window_saved
    end

    def self.remove_cap!(holder, date: nil, weekday: nil, window: nil, slot: nil)
      calls << [:remove_cap!, holder, date, weekday, window, slot]
      1
    end

    def self.cap_for(holder, date, slot: nil)
      calls << [:cap_for, holder, date, slot]
      42
    end

    def self.rule_for(holder, date, slot: nil)
      calls << [:rule_for, holder, date, slot]
      :matched_rule
    end
  end

  class MockCalendarGrid
    cattr_accessor :calls, default: []

    def self.build(holder, from:, to:, slot: nil, now: nil)
      calls << [:build, holder, from, to, slot, now]
      :calendar_grid
    end
  end

  class MockCalendarExceptions
    cattr_accessor :calls, default: []

    def self.close_date!(holder, date, slot: nil, reason: nil, actor: nil, metadata: {})
      calls << [:close_date!, holder, date, slot, reason, actor, metadata]
      :closed
    end

    def self.open_date!(holder, date, slot: nil, reason: nil, actor: nil, metadata: {})
      calls << [:open_date!, holder, date, slot, reason, actor, metadata]
      :opened
    end

    def self.toggle_date!(holder, date, slot: nil, reason: nil, actor: nil)
      calls << [:toggle_date!, holder, date, slot, reason, actor]
      :toggled
    end

    def self.clear_date_exception!(holder, date, slot: nil)
      calls << [:clear_date_exception!, holder, date, slot]
      :cleared
    end
  end

  class MockCutoffsPolicy
    cattr_accessor :calls, default: []

    def self.cutoff_at(holder, date, slot: nil)
      calls << [:cutoff_at, holder, date, slot]
      Time.utc(date.year, date.month, date.day, 14, 0)
    end

    def self.cutoff_passed?(holder, date, slot: nil, now: nil)
      calls << [:cutoff_passed?, holder, date, slot, now]
      false
    end

    def self.earliest_available_date(holder, from: nil, slot: nil, now: nil)
      calls << [:earliest_available_date, holder, from, slot, now]
      Date.new(2027, 5, 2)
    end
  end

  class MockLedgerClaimer
    cattr_accessor :calls, default: []

    def self.claim!(holder, date:, weight: 1, slot: nil, **options)
      calls << [:claim!, holder, date, weight, slot, options]
      :claimed
    end

    def self.claim(holder, date:, weight: 1, slot: nil, **options)
      calls << [:claim, holder, date, weight, slot, options]
      :claim_result
    end

    def self.claim_hold!(holder, date:, weight: 1, slot: nil, **options)
      calls << [:claim_hold!, holder, date, weight, slot, options]
      :held
    end
  end

  class MockLedgerJournal
    attr_reader :holder

    def initialize(holder)
      @holder = holder
    end
  end

  class FullLocation < ActiveRecord::Base
    self.table_name = "locations"
    include ActsAtCapacity::Model

    acts_at_capacity(
      time_zone: :time_zone,
      usual_open_weekdays: [1, 2, 3, 4, 5],
      slots: %i[am pm],
      cutoff: "14:00",
      min_lead_time: 2.hours,
      min_lead_days: 1,
      skip_closed_days: true,
      skip_weekends: true,
      hold_ttl: 20.minutes,
      low_capacity_threshold: 0.75
    )
  end

  class ChildZone < ActiveRecord::Base
    self.table_name = "zones"
    belongs_to :location
    include ActsAtCapacity::Model

    acts_at_capacity(
      parent: :location,
      cascade_to_parent: true,
      extra_lead_time: 1.hour,
      extra_lead_days: 1,
      time_zone: :time_zone,
      slots: -> { %i[early late] }
    )
  end

  class LimitsOnlyLocation < ActiveRecord::Base
    self.table_name = "locations"
    include ActsAtCapacity::Model

    acts_at_capacity(modules: %i[limits])
  end

  class CalendarOnlyLocation < ActiveRecord::Base
    self.table_name = "locations"
    include ActsAtCapacity::Model

    acts_at_capacity(modules: %i[calendar], time_zone: "America/Chicago")
  end

  class ProcTzLocation < ActiveRecord::Base
    self.table_name = "locations"
    include ActsAtCapacity::Model

    acts_at_capacity(time_zone: -> { "Asia/Tokyo" }, modules: %i[limits])
  end

  def setup
    super
    [MockLimitsManager, MockCalendarGrid, MockCalendarExceptions,
     MockCutoffsPolicy, MockLedgerClaimer].each { |klass| klass.calls = [] }
  end

  def with_mock_services
    defined_modules = []
    pairs = [
      [:Limits, :Manager, MockLimitsManager],
      [:Calendar, :Grid, MockCalendarGrid],
      [:Calendar, :Exceptions, MockCalendarExceptions],
      [:Cutoffs, :Policy, MockCutoffsPolicy],
      [:Ledger, :Claimer, MockLedgerClaimer],
      [:Ledger, :Journal, MockLedgerJournal]
    ]

    pairs.each do |ns_name, const_name, target|
      ns = if ActsAtCapacity.const_defined?(ns_name, false)
             ActsAtCapacity.const_get(ns_name, false)
           else
             mod = Module.new
             ActsAtCapacity.const_set(ns_name, mod)
             defined_modules << [ActsAtCapacity, ns_name]
             mod
           end
      next if ns.const_defined?(const_name, false)

      ns.const_set(const_name, target)
      defined_modules << [ns, const_name]
    end

    yield
  ensure
    defined_modules.reverse_each { |mod, name| mod.send(:remove_const, name) if mod.const_defined?(name, false) }
  end

  test "macro stores normalized configuration and applies dynamic global defaults" do
    loc = FullLocation.create!(name: "Main Hub", time_zone: "America/New_York")
    cfg = loc.acts_at_capacity_config

    assert_equal [1, 2, 3, 4, 5], cfg[:usual_open_weekdays]
    assert_equal %i[am pm], loc.capacity_slots
    assert_equal "14:00", cfg[:cutoff]
    assert_equal 2.hours, cfg[:min_lead_time]
    assert_equal 1, cfg[:min_lead_days]
    assert cfg[:skip_closed_days]
    assert cfg[:skip_weekends]
    assert_equal 20.minutes, cfg[:hold_ttl]
    assert_in_delta(0.75, cfg[:low_capacity_threshold])
    assert_equal "America/New_York", loc.capacity_time_zone
    assert_nil loc.capacity_parent

    ActsAtCapacity.configure do |c|
      c.default_hold_ttl = 45.minutes
      c.default_low_capacity_threshold = 3
    end
    minimal = LimitsOnlyLocation.create!(name: "Minimal")

    assert_equal 45.minutes, minimal.acts_at_capacity_config[:hold_ttl]
    assert_equal 3, minimal.acts_at_capacity_config[:low_capacity_threshold]
  end

  test "macro resolves parent, inherited time_zone, proc time_zone, and proc slots" do
    parent_loc = Location.create!(name: "HQ", time_zone: "Europe/Berlin")
    zone = ChildZone.create!(location: parent_loc, name: "North Wing", time_zone: nil)

    assert_equal parent_loc, zone.capacity_parent
    assert_equal "Europe/Berlin", zone.capacity_time_zone
    assert_equal %i[early late], zone.capacity_slots
    assert zone.acts_at_capacity_config[:cascade_to_parent]
    assert_equal 1.hour, zone.acts_at_capacity_config[:extra_lead_time]
    assert_equal 1, zone.acts_at_capacity_config[:extra_lead_days]

    tokyo = ProcTzLocation.create!(name: "Tokyo Hub")

    assert_equal "Asia/Tokyo", tokyo.capacity_time_zone

    chicago = CalendarOnlyLocation.create!(name: "Chicago Hub")

    assert_equal "America/Chicago", chicago.capacity_time_zone
  end

  test "macro validates modules and unknown options" do
    assert_raises(ActsAtCapacity::ConfigurationError) do
      Class.new(ActiveRecord::Base) do
        self.table_name = "locations"
        include ActsAtCapacity::Model

        acts_at_capacity(modules: %i[limits unknown_mod])
      end
    end

    assert_raises(ActsAtCapacity::ConfigurationError) do
      Class.new(ActiveRecord::Base) do
        self.table_name = "locations"
        include ActsAtCapacity::Model

        acts_at_capacity(modules: [])
      end
    end

    assert_raises(ActsAtCapacity::ConfigurationError) do
      Class.new(ActiveRecord::Base) do
        self.table_name = "locations"
        include ActsAtCapacity::Model

        acts_at_capacity(not_a_real_option: true)
      end
    end
  end

  test "macro selectively defines methods only for enabled modules" do
    limits_only = LimitsOnlyLocation.create!(name: "Limits Only")

    assert_respond_to limits_only, :acts_at_capacity_config
    assert_respond_to limits_only, :capacity_parent
    assert_respond_to limits_only, :capacity_time_zone
    assert_respond_to limits_only, :capacity_slots
    assert_respond_to limits_only, :set_weekday_cap!
    assert_respond_to limits_only, :set_date_cap!
    assert_respond_to limits_only, :set_window_cap!
    assert_respond_to limits_only, :remove_cap!
    assert_respond_to limits_only, :capacity_cap_for
    assert_respond_to limits_only, :capacity_rule_for
    assert_respond_to limits_only, :capacity_rules
    assert_not_respond_to limits_only, :capacity_calendar
    assert_not_respond_to limits_only, :close_date!
    assert_not_respond_to limits_only, :cutoff_at
    assert_not_respond_to limits_only, :claim_capacity!
    assert_not_respond_to limits_only, :capacity_ledger

    cal_only = CalendarOnlyLocation.create!(name: "Calendar Only")

    assert_respond_to cal_only, :capacity_calendar
    assert_respond_to cal_only, :close_date!
    assert_respond_to cal_only, :capacity_exceptions
    assert_not_respond_to cal_only, :set_weekday_cap!
    assert_not_respond_to cal_only, :cutoff_passed?
    assert_not_respond_to cal_only, :claim_hold!
  end

  test "query helpers scope rules, exceptions, reservations, and ledger entries by holder" do
    loc_a = FullLocation.create!(name: "Hub A")
    loc_b = FullLocation.create!(name: "Hub B")
    date = Date.new(2027, 6, 1)

    ActsAtCapacity::Rule.create!(holder_type: "ModelTest::FullLocation", holder_id: loc_a.id.to_s, rule_kind: "date",
                                 date: date, cap: 10)
    ActsAtCapacity::Rule.create!(holder_type: "ModelTest::FullLocation", holder_id: loc_b.id.to_s, rule_kind: "date",
                                 date: date, cap: 20)
    ActsAtCapacity::Exception.create!(holder_type: "ModelTest::FullLocation", holder_id: loc_a.id.to_s, date: date,
                                      available: false)
    res_a = ActsAtCapacity::Reservation.create!(holder_type: "ModelTest::FullLocation", holder_id: loc_a.id.to_s,
                                                date: date, weight: 2, status: "confirmed")
    ActsAtCapacity::LedgerEntry.create!(reservation: res_a, holder_type: "ModelTest::FullLocation",
                                        holder_id: loc_a.id.to_s, date: date, delta: 2, event_type: "claimed")

    assert_equal 1, loc_a.capacity_rules.count
    assert_equal 10, loc_a.capacity_rules.first.cap
    assert_equal 1, loc_a.capacity_exceptions.count
    assert_equal 1, loc_a.capacity_reservations.count
    assert_equal 1, loc_a.capacity_ledger_entries.count
    assert_equal 0, loc_b.capacity_exceptions.count
    assert_equal 0, loc_b.capacity_reservations.count
  end

  test "capacity_pricing invokes configured pricing_resolver hook" do
    loc = FullLocation.create!(name: "Pricing Hub")
    date = Date.new(2027, 6, 15)
    ActsAtCapacity.configure do |c|
      c.pricing_resolver = lambda { |holder:, date:, slot:, day:|
        { holder_id: holder.id, date: date, slot: slot, day: day, cents: 500 }
      }
    end

    pricing = loc.capacity_pricing(date, slot: :pm, day: :sample_day)

    assert_equal({ holder_id: loc.id, date: date, slot: :pm, day: :sample_day, cents: 500 }, pricing)
  end

  test "ServiceDispatch raises ConfigurationError when target constant is missing" do
    assert_raises(ActsAtCapacity::ConfigurationError) do
      ActsAtCapacity::HolderAPI::ServiceDispatch.constant_for("ActsAtCapacity::NonExistent::Service")
    end
  end

  test "model and HolderProxy delegate all DSL methods cleanly to module services" do
    travel_to Time.utc(2027, 7, 1, 9, 0, 0) do
      loc = FullLocation.create!(name: "Delegated Hub", time_zone: "UTC")
      date = Date.new(2027, 7, 2)

      weekday_rules = loc.set_weekday_cap!(1..5, 50, slot: :am)

      assert_equal 5, weekday_rules.size
      assert_equal 25, loc.set_date_cap!(date, 25).cap
      assert_equal 80, loc.set_window_cap!(name: "peak", starts_on: date, ends_on: date + 3, cap: 80, priority: 5).cap
      assert_equal 25, loc.capacity_cap_for(date)
      assert_equal "date", loc.capacity_rule_for(date).rule_kind
      assert_equal 1, loc.remove_cap!(date: date)

      grid = loc.capacity_calendar(from: date, to: date + 10, slot: :am)

      assert_instance_of ActsAtCapacity::Calendar::Grid, grid
      assert_equal 11, grid.days.size

      assert_predicate loc.close_date!(date, reason: "Holiday", actor: "admin"), :closed?
      assert_predicate loc.open_date!(date, slot: :am), :available?
      assert_predicate loc.clear_date_exception!(date), :destroyed?
      assert_predicate loc.toggle_date!(date), :closed?

      assert_equal Time.utc(2027, 7, 2, 14, 0), loc.cutoff_at(date)
      assert_not loc.cutoff_passed?(date)
      assert_kind_of Date, loc.earliest_available_date

      # Claim on Monday July 5, 2027 (Saturday July 3 & Sunday July 4 are usual closed days)
      open_date = Date.new(2027, 7, 5)
      res = loc.claim_capacity!(date: open_date, weight: 2, slot: :am)

      assert_predicate res, :confirmed?
      result = loc.claim_capacity(date: open_date, weight: 2, slot: :am)

      assert_predicate result, :success?
      hold = loc.claim_hold!(date: open_date, weight: 1, slot: :am, ttl: 10.minutes)

      assert_predicate hold, :held?
      assert_instance_of ActsAtCapacity::Ledger::Journal, loc.capacity_ledger
      assert_equal 3, loc.capacity_ledger.entries.size

      # Standalone proxy for ActiveRecord record and global holder
      proxy = ActsAtCapacity.for(loc)

      assert_equal 5, proxy.set_weekday_cap!(1..5, 30).size
      assert_equal "ModelTest::FullLocation", proxy.acts_at_capacity_holder_type
      assert_equal loc.id.to_s, proxy.acts_at_capacity_holder_id

      global = ActsAtCapacity.for(:global)

      assert_equal "Global", global.acts_at_capacity_holder_type
      assert_equal "global", global.acts_at_capacity_holder_id
      assert_predicate global.claim_capacity!(date: open_date, weight: 1), :confirmed?
    end
  end
end
