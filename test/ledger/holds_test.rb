# frozen_string_literal: true

require "test_helper"

class HoldsTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Hold Hub", time_zone: "UTC")
    @zone = Zone.create!(location: @location, name: "South Zone")
    @date = Date.new(2027, 5, 5)
    travel_to Time.utc(2027, 5, 1, 10, 0, 0)

    scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "weekday",
      weekday: @date.wday,
      slot: "",
      cap: 5
    )
  end

  test "claim_hold! creates held reservation with default ttl and ledger entry" do
    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 2)

    assert_predicate hold, :held?
    assert_equal 15.minutes.from_now, hold.expires_at
    assert_equal "held", hold.ledger_entries.sole.event_type
    assert_equal 2, hold.ledger_entries.sole.delta
  end

  test "claim_hold! respects explicit ttl" do
    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 1, ttl: 5.minutes)

    assert_equal 5.minutes.from_now, hold.expires_at
  end

  test "expired holds no longer count against live capacity" do
    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 5, ttl: 5.minutes)
    assert_raises(ActsAtCapacity::CapacityExceededError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 1)
    end

    travel 6.minutes
    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 5)

    assert_predicate res, :confirmed?
    assert_predicate hold.reload, :hold_expired?
  end

  test "replace_owner_holds replaces active holds for the same owner" do
    first_hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(
      @location, date: @date, weight: 4, owner_key: "cart:1"
    )
    ActsAtCapacity::Ledger::Claimer.claim_hold!(
      @location, date: @date, weight: 1, owner_key: "cart:2"
    )

    # Without replace_owner_holds, cart:1 blocks itself
    assert_raises(ActsAtCapacity::CapacityExceededError) do
      ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 3, owner_key: "cart:1")
    end

    # With replace_owner_holds, cart:1 releases its own hold first
    replacement = ActsAtCapacity::Ledger::Claimer.claim_hold!(
      @location, date: @date, weight: 3, owner_key: "cart:1", replace_owner_holds: true
    )

    assert_predicate first_hold.reload, :released?
    assert_equal "replaced_by_owner", first_hold.ledger_entries.find_by(event_type: "released").reason
    assert_predicate replacement, :held?
    assert_equal 3, replacement.weight
  end

  test "expiry_sweep expires only past-due holds, logs entries, and fires after_commit callbacks" do
    events = []
    ActsAtCapacity.configuration.on_hold_expired { |ev| events << ev }

    expired_hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(
      @zone, date: @date, weight: 2, ttl: 5.minutes, owner_key: "owner:old"
    )
    active_hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(
      @location, date: @date, weight: 1, ttl: 30.minutes, owner_key: "owner:fresh"
    )

    travel 10.minutes
    count = ActsAtCapacity.expire_holds!(batch_size: 1)

    assert_equal 2, count # child + cascaded parent
    assert_predicate expired_hold.reload, :expired?
    assert_predicate expired_hold.parent_reservation.reload, :expired?
    assert_predicate active_hold.reload, :held?

    assert_equal 2, events.size
    assert_equal "owner:old", events.first.owner_key
    assert_equal 1,
                 ActsAtCapacity::LedgerEntry.where(reservation_id: expired_hold.id, event_type: "expired",
                                                   delta: -2).count
  end

  test "expiry_sweep honors holder and tenant filters" do
    other = Location.create!(name: "Other", time_zone: "UTC")
    ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 1, ttl: 1.minute)
    ActsAtCapacity::Ledger::Claimer.claim_hold!(other, date: @date, weight: 1, ttl: 1.minute)

    travel 2.minutes

    assert_equal 1, ActsAtCapacity::Ledger::ExpirySweep.call(holder: @location)
    assert_equal 1, ActsAtCapacity::Reservation.expired_holds_at(Time.current).count
  end
end
