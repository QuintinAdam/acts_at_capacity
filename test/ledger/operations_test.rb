# frozen_string_literal: true

require "test_helper"

class OperationsTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Ops Hub", time_zone: "UTC")
    @zone = Zone.create!(location: @location, name: "East Zone")
    @booking = Booking.create!(location: @location, reference: "BK-OPS", quantity: 3)
    @date = Date.new(2027, 6, 9) # Wednesday
    travel_to Time.utc(2027, 6, 1, 9, 0, 0)

    add_cap(@location, @date.wday, 10)
    add_cap(@zone, @date.wday, 10)
  end

  def add_cap(holder, wday, cap, slot: nil)
    scope = ActsAtCapacity::Scope.for(holder, slot: slot)
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "weekday",
      weekday: wday,
      slot: scope.slot,
      cap: cap
    )
  end

  test "confirm! transitions held to confirmed idempotently and cascades to parent" do
    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@zone, date: @date, weight: 3)

    hold.confirm!(reservable: @booking, actor: "admin:1", reason: "paid")

    assert_predicate hold.reload, :confirmed?
    assert_nil hold.expires_at
    assert_not_nil hold.confirmed_at
    assert_equal "Booking", hold.reservable_type
    assert_predicate hold.parent_reservation.reload, :confirmed?

    entry = hold.ledger_entries.find_by(event_type: "confirmed")

    assert_equal 0, entry.delta
    assert_equal "paid", entry.reason

    # Idempotent retry
    hold.confirm!(reservable: @booking)

    assert_equal 1, hold.ledger_entries.where(event_type: "confirmed").count
  end

  test "confirm! rejects released and expired holds" do
    released = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 1)
    released.release!(reason: "cancelled")
    assert_raises(ActsAtCapacity::InvalidStateError) { released.confirm! }

    expiring = ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 1, ttl: 2.minutes)
    travel 3.minutes
    assert_raises(ActsAtCapacity::HoldExpiredError) { expiring.confirm! }
  end

  test "release! frees capacity idempotently and cascades to parent" do
    res = ActsAtCapacity::Ledger::Claimer.claim!(@zone, date: @date, weight: 4)
    res.release!(actor: "user:9", reason: "changed_mind")

    assert_predicate res.reload, :released?
    assert_not_nil res.released_at
    assert_predicate res.parent_reservation.reload, :released?
    assert_equal(-4, res.ledger_entries.find_by(event_type: "released").delta)

    # Idempotent
    res.release!

    assert_equal 1, res.ledger_entries.where(event_type: "released").count
  end

  test "extend! updates expires_at for active hold and rejects expired or confirmed" do
    hold = ActsAtCapacity::Ledger::Claimer.claim_hold!(@zone, date: @date, weight: 2, ttl: 5.minutes)
    hold.extend!(ttl: 20.minutes)

    assert_equal 20.minutes.from_now, hold.reload.expires_at
    assert_equal 20.minutes.from_now, hold.parent_reservation.reload.expires_at

    travel 25.minutes
    assert_raises(ActsAtCapacity::HoldExpiredError) { hold.extend!(ttl: 10.minutes) }

    confirmed = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date + 1, weight: 1)
    assert_raises(ActsAtCapacity::InvalidStateError) { confirmed.extend!(ttl: 10.minutes) }
  end

  test "adjust_weight! increases and decreases weight within cap and logs deltas" do
    res = ActsAtCapacity::Ledger::Claimer.claim!(@zone, date: @date, weight: 6)

    assert_raises(ActsAtCapacity::CapacityExceededError) do
      res.adjust_weight!(new_weight: 11)
    end

    res.adjust_weight!(new_weight: 9, actor: "staff:2", reason: "add_items")

    assert_equal 9, res.reload.weight
    assert_equal 9, res.parent_reservation.reload.weight
    assert_equal 3, res.ledger_entries.find_by(event_type: "adjusted").delta

    res.adjust_weight!(new_weight: 4, reason: "remove_items")

    assert_equal 4, res.reload.weight
    assert_equal(-5, res.ledger_entries.where(event_type: "adjusted").order(:id).last.delta)
  end

  test "adjust_weight! supports forced override with reason" do
    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 8)
    assert_raises(ActsAtCapacity::ForceReasonRequiredError) do
      res.adjust_weight!(new_weight: 12, force: true)
    end

    res.adjust_weight!(new_weight: 12, force: true, force_reason: "VIP", actor: "admin:1")

    assert_equal 12, res.reload.weight
    assert res.forced
  end

  test "reschedule! moves reservation across dates and slots atomically" do
    target_date = @date + 1
    add_cap(@location, target_date.wday, 5)
    add_cap(@zone, target_date.wday, 5)

    res = ActsAtCapacity::Ledger::Claimer.claim!(@zone, date: @date, slot: :am, weight: 3)

    # Reschedule same day :am -> :pm (should NOT double count against whole-day cap)
    res.reschedule!(to_date: @date, to_slot: :pm, actor: "user:1")

    assert_equal :pm, res.reload.slot_symbol
    assert_equal :pm, res.parent_reservation.reload.slot_symbol

    # Reschedule to next day within cap
    res.reschedule!(to_date: target_date, to_slot: :am, actor: "user:1", reason: "requested")

    assert_equal target_date, res.reload.date
    assert_equal :am, res.slot_symbol

    out_entries = res.ledger_entries.where(event_type: "rescheduled_out").order(:id)
    in_entries = res.ledger_entries.where(event_type: "rescheduled_in").order(:id)

    assert_equal 2, out_entries.count
    assert_equal 2, in_entries.count
    assert_equal(-3, out_entries.last.delta)
    assert_equal 3, in_entries.last.delta
  end

  test "reschedule! enforces target capacity and closures unless forced" do
    target_date = @date + 1
    add_cap(@location, target_date.wday, 2)

    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 3)
    assert_raises(ActsAtCapacity::CapacityExceededError) do
      res.reschedule!(to_date: target_date)
    end
    assert_equal @date, res.reload.date

    res.reschedule!(to_date: target_date, force: true, force_reason: "Escalation", actor: "admin:1")

    assert_equal target_date, res.reload.date
    assert res.forced
  end
end
