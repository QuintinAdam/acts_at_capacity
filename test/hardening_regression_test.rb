# frozen_string_literal: true

require "test_helper"

class HardeningRegressionTest < ActsAtCapacity::TestCase
  class CycleNode < ActiveRecord::Base
    self.table_name = "locations"
    attr_accessor :linked_parent

    include ActsAtCapacity::Model

    acts_at_capacity(parent: :linked_parent, time_zone: nil, cutoff: "14:00")
  end

  class BaseHolder < ActiveRecord::Base
    self.table_name = "locations"
    include ActsAtCapacity::Model

    acts_at_capacity(time_zone: "America/New_York", cutoff: "13:00", modules: %i[limits calendar cutoffs ledger])
  end

  class SubHolder < BaseHolder
    acts_at_capacity(min_lead_days: 1)
  end

  def setup
    super
    @location = Location.create!(name: "Reg Hub", time_zone: "UTC")
    @zone = Zone.create!(location: @location, name: "Reg Zone")
    @date = Date.new(2027, 7, 14) # Wednesday
    travel_to Time.utc(2027, 7, 1, 9, 0, 0)
  end

  test "multi-node parent cycle raises ConfigurationError instead of SystemStackError" do
    a = CycleNode.create!(name: "A", time_zone: "UTC")
    b = CycleNode.create!(name: "B", time_zone: "UTC")
    a.linked_parent = b
    b.linked_parent = a

    assert_raises(ActsAtCapacity::ConfigurationError) { ActsAtCapacity::Cutoffs::Policy.new(a).cutoff_at(@date) }
    assert_raises(ActsAtCapacity::ConfigurationError) { a.capacity_time_zone }
    assert_raises(ActsAtCapacity::ConfigurationError) { ActsAtCapacity::Calendar::Grid.new(a, from: @date, to: @date) }
  end

  test "ActsAtCapacity.for rejects nil and blank string or symbol keys" do
    assert_raises(ArgumentError) { ActsAtCapacity.for(nil) }
    assert_raises(ArgumentError) { ActsAtCapacity.for("") }
    assert_raises(ArgumentError) { ActsAtCapacity.for("   ") }
    assert_raises(ArgumentError) { ActsAtCapacity.for(:"") }
    assert_equal "Global", ActsAtCapacity.for(:global).acts_at_capacity_holder_type
  end

  test "Grid, Claimer, and earliest_available_date agree on min_lead_days with parent closure and cap 0" do
    @location.acts_at_capacity_config[:min_lead_days] = 0
    @location.acts_at_capacity_config[:usual_open_weekdays] = [1, 2, 3, 4, 5, 6]
    @zone.acts_at_capacity_config[:min_lead_days] = 2
    @zone.acts_at_capacity_config[:usual_open_weekdays] = [1, 2, 3, 4, 5, 6]
    @zone.acts_at_capacity_config[:cutoff] = "14:00"

    # Now is Thu 2027-07-01 09:00 UTC.
    # Fri Jul 2 is closed on parent; Sat Jul 3 has cap 0 on child; Sun Jul 4 is usual_closed.
    # Therefore 2 open days after Thu Jul 1 are Mon Jul 5 (+1) and Tue Jul 6 (+2).
    now = Time.utc(2027, 7, 1, 9, 0, 0)
    ActsAtCapacity::Calendar::Exceptions.close_date!(@location, Date.new(2027, 7, 2), reason: "Holiday")
    ActsAtCapacity::Limits::Manager.set_date_cap!(@zone, Date.new(2027, 7, 3), 0)

    grid = ActsAtCapacity::Calendar::Grid.new(@zone, from: Date.new(2027, 7, 1), to: Date.new(2027, 7, 8), now: now)

    assert_equal :cutoff_passed, grid.day(Date.new(2027, 7, 5)).state
    assert_equal :open, grid.day(Date.new(2027, 7, 6)).state
    assert_equal Date.new(2027, 7, 6), ActsAtCapacity.for(@zone).earliest_available_date(now: now)
    assert_raises(ActsAtCapacity::CutoffPassedError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@zone, date: Date.new(2027, 7, 5), now: now)
    end
    res = ActsAtCapacity::Ledger::Claimer.claim!(@zone, date: Date.new(2027, 7, 6), now: now)

    assert_predicate res, :confirmed?
  end

  test "Policy handles ActiveSupport::TimeZone, string weekday keys, nil overrides, and clamps negative lead time" do
    @location.acts_at_capacity_config[:min_lead_time] = 4.hours
    @zone.acts_at_capacity_config[:extra_lead_time] = -10.hours

    policy = ActsAtCapacity::Cutoffs::Policy.new(@zone)

    assert_equal 0.seconds, policy.effective_min_lead_time

    tz_policy = ActsAtCapacity::Cutoffs::Policy.new(
      @location,
      config: { time_zone: ActiveSupport::TimeZone["America/New_York"], cutoff: { "6" => nil, default: "14:00" } }
    )

    assert_equal "America/New_York", tz_policy.time_zone.name
    assert_nil tz_policy.cutoff_at(Date.new(2027, 7, 3)) # Saturday disabled via string key "6" => nil
    assert_equal 14, tz_policy.cutoff_at(Date.new(2027, 7, 5)).hour
  end

  test "Policy inherits parent skip_weekends when parent contributes min_lead_days" do
    @location.acts_at_capacity_config.merge!(min_lead_days: 2, skip_weekends: true,
                                             usual_open_weekdays: (0..6).to_a)
    @zone.acts_at_capacity_config.merge!(min_lead_days: 0, skip_weekends: false,
                                         usual_open_weekdays: (0..6).to_a)

    # Fri Jul 2 -> skipping Sat/Sun means +1 Mon Jul 5, +2 Tue Jul 6
    now = Time.utc(2027, 7, 2, 9, 0, 0)
    policy = ActsAtCapacity::Cutoffs::Policy.new(@zone)

    assert_predicate policy, :effective_skip_weekends?
    assert policy.cutoff_passed?(Date.new(2027, 7, 5), now: now)
    assert_not policy.cutoff_passed?(Date.new(2027, 7, 6), now: now)
  end

  test "Grid blocks child when parent date is past across timezones and reflects parent full & whole-day full" do
    tokyo_parent = Location.create!(name: "Tokyo Hub", time_zone: "Asia/Tokyo")
    la_child = Zone.create!(location: tokyo_parent, name: "LA Zone", time_zone: "America/Los_Angeles")
    tokyo_parent.acts_at_capacity_config[:cutoff] = nil
    la_child.acts_at_capacity_config[:cutoff] = nil

    # 2027-07-02 02:00 UTC => Jul 2 11:00 JST (Jul 1 is PAST), Jul 1 19:00 PDT (still Jul 1 in LA)
    now = Time.utc(2027, 7, 2, 2, 0, 0)
    grid = ActsAtCapacity::Calendar::Grid.new(la_child, from: Date.new(2027, 7, 1), to: Date.new(2027, 7, 2), now: now)

    assert_equal :parent_closed, grid.day(Date.new(2027, 7, 1)).state
    assert ActsAtCapacity::Cutoffs::Policy.new(la_child).cutoff_passed?(Date.new(2027, 7, 1), now: now)

    # Parent full with cascade_to_parent clamps child remaining to 0 (:full)
    ActsAtCapacity::Limits::Manager.set_date_cap!(tokyo_parent, Date.new(2027, 7, 5), 3)
    ActsAtCapacity::Limits::Manager.set_date_cap!(la_child, Date.new(2027, 7, 5), 10)
    ActsAtCapacity::Ledger::Claimer.claim!(tokyo_parent, date: Date.new(2027, 7, 5), weight: 3, now: now)

    full_grid = ActsAtCapacity::Calendar::Grid.new(la_child, from: Date.new(2027, 7, 5), to: Date.new(2027, 7, 5),
                                                             now: now)

    assert_equal :full, full_grid.day(Date.new(2027, 7, 5)).state
    assert_equal 0, full_grid.day(Date.new(2027, 7, 5)).remaining

    # Whole-day exhaustion reflects on slot view
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, Date.new(2027, 7, 6), 4)
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, Date.new(2027, 7, 6), 4, slot: :am)
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, Date.new(2027, 7, 6), 4, slot: :pm)
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: Date.new(2027, 7, 6), slot: :pm, weight: 4, now: now)

    am_grid = ActsAtCapacity::Calendar::Grid.new(@location, from: Date.new(2027, 7, 6), to: Date.new(2027, 7, 6),
                                                            slot: :am, now: now)

    assert_equal :full, am_grid.day(Date.new(2027, 7, 6)).state
    assert_equal 0, am_grid.day(Date.new(2027, 7, 6)).remaining
  end

  test "open_date! rejects opening a cap-zero date" do
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, @date, 0)
    assert_raises(ActsAtCapacity::DayClosedError) do
      ActsAtCapacity::Calendar::Exceptions.open_date!(@location, @date, reason: "Try override")
    end
  end

  test "RuleSet and Grid break window ties by created_at before id" do
    scope = ActsAtCapacity::Scope.for(@location)
    older_time = Time.utc(2027, 1, 1, 0, 0, 0)
    newer_time = Time.utc(2027, 2, 1, 0, 0, 0)

    # First row (smaller id) has NEWER created_at; second row (larger id) has OLDER created_at.
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
      rule_kind: "window", name: "newer_ts_lower_id", starts_on: @date, ends_on: @date + 5,
      priority: 5, cap: 77, created_at: newer_time
    )
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
      rule_kind: "window", name: "older_ts_higher_id", starts_on: @date, ends_on: @date + 5,
      priority: 5, cap: 11, created_at: older_time
    )

    rs = ActsAtCapacity::Limits::RuleSet.new(@location, from: @date, to: @date)
    grid = ActsAtCapacity::Calendar::Grid.new(@location, from: @date, to: @date)

    assert_equal 77, rs.cap_for(@date)
    assert_equal 77, grid.day(@date).cap
  end

  test "Rule enforces window name presence, uniqueness, and Hash metadata" do
    scope = ActsAtCapacity::Scope.for(@location)
    missing_name = ActsAtCapacity::Rule.new(
      tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
      rule_kind: "window", starts_on: @date, ends_on: @date + 2, cap: 5
    )

    assert_not missing_name.valid?

    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
      rule_kind: "window", name: "promo", starts_on: @date, ends_on: @date + 2, cap: 5
    )
    dup = ActsAtCapacity::Rule.new(
      tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
      rule_kind: "window", name: "promo", starts_on: @date, ends_on: @date + 3, cap: 9
    )

    assert_not dup.valid?

    bad_meta = ActsAtCapacity::Rule.new(
      tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
      rule_kind: "date", date: @date, cap: 5, metadata: "not-a-hash"
    )

    assert_not bad_meta.valid?
  end

  test "subclass inherits parent acts_at_capacity options" do
    assert_equal "America/New_York", SubHolder.acts_at_capacity_options[:time_zone]
    assert_equal "13:00", SubHolder.acts_at_capacity_options[:cutoff]
    assert_equal 1, SubHolder.acts_at_capacity_options[:min_lead_days]
  end

  test "Configuration validates invalid values and rejects both callable and block" do
    cfg = ActsAtCapacity.configuration
    assert_raises(ActsAtCapacity::ConfigurationError) { cfg.tenancy = nil }
    assert_raises(ActsAtCapacity::ConfigurationError) { cfg.lock_adapter = nil }
    assert_raises(ActsAtCapacity::ConfigurationError) { cfg.default_time_zone = "Mars/Phobos" }
    assert_raises(ActsAtCapacity::ConfigurationError) { cfg.default_hold_ttl = 0 }
    assert_raises(ActsAtCapacity::ConfigurationError) { cfg.default_low_capacity_threshold = 2.5 }
    assert_raises(ActsAtCapacity::ConfigurationError) { cfg.on_sold_out(->(_ev) {}) { |_ev| nil } }
  end

  test "BusinessDays validates integer days and positive integer max_lookahead" do
    assert_raises(ArgumentError) do
      ActsAtCapacity::Cutoffs::BusinessDays.advance(from: @date, days: 1.5)
    end
    assert_raises(ArgumentError) do
      ActsAtCapacity::Cutoffs::BusinessDays.advance(from: @date, days: 2, max_lookahead: Float::INFINITY)
    end
  end

  test "blank idempotency keys normalize to nil and replay succeeds after lifecycle transitions" do
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, @date, 10)
    r1 = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 1, idempotency_key: "")
    r2 = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 1, idempotency_key: "   ")

    assert_nil r1.idempotency_key
    assert_nil r2.idempotency_key
    assert_not_equal r1.id, r2.id

    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 2, idempotency_key: "k-life")
    hold.confirm!
    hold.adjust_weight!(new_weight: 3)
    replay = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 2, idempotency_key: "k-life")

    assert_equal hold.id, replay.id
    assert_raises(ActsAtCapacity::IdempotencyConflictError) do
      ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 4, idempotency_key: "k-life")
    end
  end

  test "ttl validation rejects zero, negative, infinite, and non-duration values" do
    [0, -5, Float::INFINITY, "15", Time.current].each do |bad_ttl|
      assert_raises(ArgumentError) { ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, ttl: bad_ttl) }
      assert_raises(ActsAtCapacity::ConfigurationError) { ActsAtCapacity.configuration.default_hold_ttl = bad_ttl }
    end

    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, ttl: 5.minutes)

    [0, -5, Float::INFINITY, "15"].each do |bad_ttl|
      assert_raises(ArgumentError) { hold.extend!(ttl: bad_ttl) }
    end
  end

  test "idempotency uniqueness rescue rolls back orphaned parent rows cleanly" do
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, @date, 10)
    ActsAtCapacity::Limits::Manager.set_date_cap!(@zone, @date, 10)
    existing = ActsAtCapacity::Ledger::Claimer.claim!(
      @zone, date: @date, weight: 2, idempotency_key: "dup-rollback-key"
    )
    baseline_res_count = ActsAtCapacity::Reservation.count
    baseline_ledger_count = ActsAtCapacity::LedgerEntry.count

    # Simulate pre-check race returning nil so create_chain! hits uniqueness error on the child node.
    claimer_singleton = ActsAtCapacity::Ledger::Claimer.singleton_class
    original_find = ActsAtCapacity::Ledger::Claimer.method(:find_idempotent)
    calls = 0
    claimer_singleton.remove_method(:find_idempotent)
    claimer_singleton.define_method(:find_idempotent) do |*args|
      calls += 1
      calls == 1 ? nil : original_find.call(*args)
    end
    begin
      replay = ActsAtCapacity::Ledger::Claimer.claim!(
        @zone, date: @date, weight: 2, idempotency_key: "dup-rollback-key"
      )

      assert_equal existing.id, replay.id
      assert_equal baseline_res_count, ActsAtCapacity::Reservation.count
      assert_equal baseline_ledger_count, ActsAtCapacity::LedgerEntry.count
    ensure
      claimer_singleton.remove_method(:find_idempotent)
      claimer_singleton.define_method(:find_idempotent, original_find)
    end
  end

  test "Operations resolve_holder fails closed when holder is deleted" do
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, @date, 10)
    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 2)
    @location.destroy!

    assert_raises(ActsAtCapacity::ConfigurationError) { res.adjust_weight!(new_weight: 5) }
    assert_raises(ActsAtCapacity::ConfigurationError) { res.reschedule!(to_date: @date + 1) }
  end

  test "Journal reconcile accounts for unswept expired holds and LedgerEntry honors now" do
    t0 = Time.utc(2027, 7, 1, 9, 0, 0)
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, @date, 10)
    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 3, ttl: 5.minutes, now: t0)

    assert_equal t0, hold.ledger_entries.sole.created_at

    # Past expiry but before ExpirySweep runs
    report = ActsAtCapacity::Ledger::Journal.new(@location).reconcile(now: t0 + 10.minutes)

    assert report[:balanced], "Expected balanced with unswept hold: #{report.inspect}"
    assert_equal 3, report[:pending_expiry_weight]
  end

  test "ExpirySweep validates batch_size and does not expire extended parent hold" do
    assert_raises(ArgumentError) { ActsAtCapacity.expire_holds!(batch_size: 0) }

    child_hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@zone, date: @date, weight: 1, ttl: 5.minutes)
    parent_hold = child_hold.parent_reservation
    parent_hold.update!(expires_at: 30.minutes.from_now)

    travel 10.minutes
    expired_count = ActsAtCapacity.expire_holds!(batch_size: 5)

    assert_equal 1, expired_count
    assert_predicate child_hold.reload, :expired?
    assert_predicate parent_hold.reload, :held?
  end

  test "Callbacks defer until outermost transaction commit and isolate inner rollback" do
    events = []
    ActsAtCapacity.configuration.on_sold_out { |ev| events << ev }
    ActsAtCapacity::Limits::Manager.set_date_cap!(@location, @date, 2)

    # Outer AR transaction rollback suppresses staged callback
    ActiveRecord::Base.transaction do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 2)

      assert_empty events
      raise ActiveRecord::Rollback
    end

    assert_empty events
    assert_equal 0, ActsAtCapacity::Reservation.count

    # Outer AR transaction commit fires staged callback strictly after commit
    tx_open_during_cb = nil
    ActsAtCapacity.configuration.clear_callbacks!
    ActsAtCapacity.configuration.on_sold_out do |_ev|
      tx_open_during_cb = ActiveRecord::Base.connection.transaction_open?
      events << :committed
    end

    ActiveRecord::Base.transaction do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 2)

      assert_empty events
    end

    assert_equal [:committed], events
    assert_not tx_open_during_cb

    # Inner savepoint rollback does not wipe earlier outer collector events
    events.clear
    ActsAtCapacity.configuration.clear_callbacks!
    ActsAtCapacity.configuration.on_sold_out { |ev| events << ev }
    ActsAtCapacity::Callbacks.with_collector do
      ActsAtCapacity::Callbacks.record(:sold_out, :outer_event)
      ActsAtCapacity::Locking.with_locks([[ActsAtCapacity::Scope.for(@location), @date + 1]]) do
        ActsAtCapacity::Callbacks.record(:sold_out, :inner_event)
        raise ActiveRecord::Rollback
      end
    end

    assert_equal [:outer_event], events
  end

  test "Tenancy lock_namespace canonicalizes schema_search_path and rejects blank explicit tenant in column mode" do
    ActsAtCapacity.configure do |c|
      c.tenancy = :schema
      c.tenant_key = -> { '"tenant_a", public' }
    end

    assert_equal "schema:tenant_a", ActsAtCapacity::Tenancy.lock_namespace

    ActsAtCapacity.configure do |c|
      c.tenancy = :column
      c.current_tenant = -> { "t1" }
    end

    assert_raises(ActsAtCapacity::ConfigurationError) { ActsAtCapacity::Tenancy.current_tenant_id(explicit: "") }
  end

  test "PostgresAdvisory restores prior lock_timeout when nested inside a transaction" do
    executed = []
    fake_conn = Object.new
    fake_conn.define_singleton_method(:transaction_open?) { true }
    fake_conn.define_singleton_method(:transaction) do |requires_new: false, &blk|
      executed << [:tx, requires_new]
      blk.call
    end
    fake_conn.define_singleton_method(:select_value) { |_sql| "15s" }
    fake_conn.define_singleton_method(:execute) { |sql| executed << sql }

    ActsAtCapacity.configuration.lock_timeout = 2.seconds
    ActsAtCapacity::Locking::PostgresAdvisory.new(fake_conn).with_locks(["k1"]) { :ok }

    assert_equal [:tx, true], executed[0]
    assert_equal "SET LOCAL lock_timeout = '2000ms'", executed[1]
    assert_match(/set_config\('lock_timeout', '15s', true\)/, executed.last)
  end

  test "Null lock adapter opens savepoint when inside an open transaction" do
    seen = nil
    fake_conn = Object.new
    fake_conn.define_singleton_method(:transaction_open?) { true }
    fake_conn.define_singleton_method(:transaction) do |requires_new: false, &blk|
      seen = requires_new
      blk.call
    end

    ActsAtCapacity::Locking::Null.new(fake_conn).with_locks(["k1"]) { :ok }

    assert seen
  end
end
