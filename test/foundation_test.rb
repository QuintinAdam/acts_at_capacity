# frozen_string_literal: true

require "test_helper"

class FoundationTest < ActsAtCapacity::TestCase
  test "all five tables and models persist cleanly" do
    loc = Location.create!(name: "Central Hub", time_zone: "America/New_York")
    scope = ActsAtCapacity::Scope.for(loc)

    rule = ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "weekday",
      weekday: 1,
      cap: 25
    )

    assert_equal "", rule.slot
    assert_nil rule.slot_symbol

    exc = ActsAtCapacity::Exception.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      date: Date.new(2027, 3, 1),
      available: false,
      reason: "Maintenance"
    )

    assert_predicate exc, :closed?

    res = ActsAtCapacity::Reservation.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      date: Date.new(2027, 3, 2),
      slot: :am,
      weight: 2,
      status: "held",
      expires_at: 15.minutes.from_now
    )

    assert_equal :am, res.slot_symbol
    assert_predicate res, :held?

    entry = ActsAtCapacity::LedgerEntry.create!(
      tenant_id: scope.tenant_id,
      reservation: res,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      date: res.date,
      slot: res.slot,
      delta: 2,
      event_type: "held"
    )

    assert_predicate entry, :persisted?

    bucket = ActsAtCapacity::LockBucket.create!(
      lock_key: "a" * 64,
      created_at: Time.current
    )

    assert_predicate bucket, :persisted?
  end

  test "ledger entries are strictly append-only and reject updates and destroys" do
    entry = ActsAtCapacity::LedgerEntry.create!(
      holder_type: "Global",
      holder_id: "global",
      date: Date.new(2027, 3, 2),
      delta: 1,
      event_type: "claimed"
    )

    assert_predicate entry, :readonly?
    assert_raises(ActiveRecord::ReadOnlyRecord) { entry.update!(delta: 99) }
    assert_raises(ActiveRecord::ReadOnlyRecord) { entry.destroy! }
  end

  test "tenancy modes resolve tenant_id and lock namespaces accurately" do
    assert_equal "", ActsAtCapacity::Tenancy.current_tenant_id
    assert_equal "default", ActsAtCapacity::Tenancy.lock_namespace

    ActsAtCapacity.configure do |c|
      c.tenancy = :column
      c.current_tenant = -> {}
    end
    assert_raises(ActsAtCapacity::ConfigurationError) { ActsAtCapacity::Tenancy.current_tenant_id }

    ActsAtCapacity.configure do |c|
      c.current_tenant = -> { "acme_co" }
    end

    assert_equal "acme_co", ActsAtCapacity::Tenancy.current_tenant_id
    assert_equal "tenant:acme_co", ActsAtCapacity::Tenancy.lock_namespace

    ActsAtCapacity.configure do |c|
      c.tenancy = :schema
      c.tenant_key = -> { "org_42" }
    end

    assert_equal "", ActsAtCapacity::Tenancy.current_tenant_id
    assert_equal "schema:org_42", ActsAtCapacity::Tenancy.lock_namespace
  end

  test "typed error hierarchy inherits from ActsAtCapacity::Error" do
    err = ActsAtCapacity::CapacityExceededError.new(
      holder: "Location#1",
      date: Date.new(2027, 4, 1),
      slot: :pm,
      cap: 5,
      used: 4,
      remaining: 1,
      requested_weight: 2
    )

    assert_kind_of ActsAtCapacity::Error, err
    assert_includes err.message, "requested 2"
    assert_equal :pm, err.to_h[:slot]
  end

  test "rule validation enforces kind-specific fields and uniqueness" do
    invalid_weekday = ActsAtCapacity::Rule.new(
      holder_type: "Global",
      holder_id: "global",
      rule_kind: "weekday",
      weekday: 1,
      date: Date.new(2027, 4, 1),
      cap: 5
    )

    assert_not invalid_weekday.valid?

    invalid_window = ActsAtCapacity::Rule.new(
      holder_type: "Global",
      holder_id: "global",
      rule_kind: "window",
      starts_on: Date.new(2027, 4, 10),
      ends_on: Date.new(2027, 4, 5),
      cap: 5
    )

    assert_not invalid_window.valid?
  end

  test "callbacks collector dispatches only on commit and clears on rollback" do
    received = []
    ActsAtCapacity.configure do |c|
      c.on_sold_out { |ev| received << ev }
    end

    event = ActsAtCapacity::Callbacks::SoldOutEvent.new(
      holder_type: "Global",
      holder_id: "global",
      tenant_id: "",
      date: Date.new(2027, 4, 1),
      slot: "",
      cap: 5,
      used: 5,
      reservation_id: 1
    )

    assert_raises(RuntimeError) do
      ActsAtCapacity::Callbacks.with_collector do
        ActsAtCapacity::Callbacks.record(:sold_out, event)

        assert_empty received
        raise "boom"
      end
    end
    assert_empty received

    ActsAtCapacity::Callbacks.with_collector do
      ActsAtCapacity::Callbacks.record(:sold_out, event)

      assert_empty received
    end
    assert_equal 1, received.size
  end
end
