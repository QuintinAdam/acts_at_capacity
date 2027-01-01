# frozen_string_literal: true

require "test_helper"

class ClaimerTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Central Hub", time_zone: "UTC")
    @zone = Zone.create!(location: @location, name: "North Zone")
    @booking = Booking.create!(location: @location, reference: "BK-100", quantity: 2)
    @date = Date.new(2027, 4, 7) # Wednesday
    travel_to Time.utc(2027, 4, 1, 9, 0, 0)
  end

  def add_weekday_cap(holder, wday, cap, slot: nil)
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

  def add_date_cap(holder, date, cap, slot: nil)
    scope = ActsAtCapacity::Scope.for(holder, slot: slot)
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "date",
      date: date,
      slot: scope.slot,
      cap: cap
    )
  end

  def add_window_cap(holder, starts_on, ends_on, cap, priority: 0, slot: nil, name: nil)
    scope = ActsAtCapacity::Scope.for(holder, slot: slot)
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "window",
      name: name || "window_#{starts_on}_#{ends_on}_#{priority}",
      starts_on: starts_on,
      ends_on: ends_on,
      priority: priority,
      slot: scope.slot,
      cap: cap
    )
  end

  test "claim! creates confirmed reservation and ledger entry" do
    add_weekday_cap(@location, @date.wday, 10)

    res = ActsAtCapacity::Ledger::Claimer.claim!(
      @location,
      date: @date,
      weight: 3,
      reservable: @booking,
      actor: "user:42",
      metadata: { source: "checkout" }
    )

    assert_predicate res, :confirmed?
    assert_equal 3, res.weight
    assert_equal "Booking", res.reservable_type
    assert_equal @booking.id.to_s, res.reservable_id
    assert_equal "user:42", res.actor
    assert_equal({ "source" => "checkout" }, res.metadata)

    entry = res.ledger_entries.sole

    assert_equal "claimed", entry.event_type
    assert_equal 3, entry.delta
    assert_not entry.forced
  end

  test "claim returns Ledger::Result on success and failure" do
    add_weekday_cap(@location, @date.wday, 2)

    ok = ActsAtCapacity::Ledger::Claimer.claim(@location, date: @date, weight: 2)

    assert_predicate ok, :success?
    assert_not_predicate ok, :failure?
    assert_predicate ok.reservation, :persisted?
    assert_nil ok.error
    assert_nil ok.reason

    fail_res = ActsAtCapacity::Ledger::Claimer.claim(@location, date: @date, weight: 1)

    assert_not_predicate fail_res, :success?
    assert_predicate fail_res, :failure?
    assert_nil fail_res.reservation
    assert_instance_of ActsAtCapacity::CapacityExceededError, fail_res.error
    assert_equal :capacity_exceeded, fail_res.reason
  end

  test "claim! enforces both slot cap and whole-day cap" do
    add_weekday_cap(@location, @date.wday, 10)
    add_weekday_cap(@location, @date.wday, 6, slot: :am)
    add_weekday_cap(@location, @date.wday, 8, slot: :pm)

    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :am, weight: 5)

    # Exceeds slot cap (5 + 2 > 6)
    err = assert_raises(ActsAtCapacity::CapacityExceededError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :am, weight: 2)
    end
    assert_equal :am, err.slot
    assert_equal 6, err.cap
    assert_equal 5, err.used
    assert_equal 1, err.remaining

    # Fits PM slot cap (6 <= 8) but exceeds whole-day cap (5 + 6 > 10)
    day_err = assert_raises(ActsAtCapacity::CapacityExceededError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :pm, weight: 6)
    end
    assert_nil day_err.slot
    assert_equal 10, day_err.cap
    assert_equal 5, day_err.used
    assert_equal 5, day_err.remaining

    # Fits both PM slot and whole-day cap
    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :pm, weight: 5)

    assert_equal :pm, res.slot_symbol
  end

  test "claim! respects rule precedence date > window > weekday > unlimited" do
    add_weekday_cap(@location, @date.wday, 2)
    add_window_cap(@location, @date - 2, @date + 2, 5, priority: 1)
    add_date_cap(@location, @date, 8)

    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 7)

    assert_equal 7, res.weight

    assert_raises(ActsAtCapacity::CapacityExceededError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 2)
    end
  end

  test "claim! rejects invalid weight values" do
    [0, -1, 1.5, "2", nil].each do |bad|
      err = assert_raises(ActsAtCapacity::InvalidWeightError) do
        ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: bad)
      end
      if bad.nil?
        assert_nil err.requested_weight
      else
        assert_equal bad, err.requested_weight
      end
    end
  end

  test "claim! rejects closed day, cap 0, and usual closed weekday" do
    # Explicit closure exception
    scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Exception.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      date: @date,
      slot: "",
      available: false,
      reason: "Maintenance"
    )
    err = assert_raises(ActsAtCapacity::DayClosedError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 1)
    end
    assert_equal "Maintenance", err.reason

    # cap == 0
    other_date = @date + 1
    add_date_cap(@location, other_date, 0)
    result = ActsAtCapacity::Ledger::Claimer.claim(@location, date: other_date, weight: 1)

    assert_equal :day_closed, result.reason

    # Sunday (usual_open_weekdays excludes 0)
    sunday = Date.new(2027, 4, 11)

    assert_equal 0, sunday.wday
    result_sun = ActsAtCapacity::Ledger::Claimer.claim(@location, date: sunday, weight: 1)

    assert_equal :day_closed, result_sun.reason
  end

  test "claim! rejects cutoff passed dates" do
    travel_to Time.utc(2027, 4, 7, 15, 0, 0) # After 14:00 cutoff

    result = ActsAtCapacity::Ledger::Claimer.claim(@location, date: @date, weight: 1)

    assert_equal :cutoff_passed, result.reason
    assert_instance_of ActsAtCapacity::CutoffPassedError, result.error
  end

  test "claim! cascades to parent reservation and enforces parent closures and caps" do
    add_weekday_cap(@location, @date.wday, 5)
    add_weekday_cap(@zone, @date.wday, 10)

    child_res = ActsAtCapacity::Ledger::Claimer.claim!(
      @zone,
      date: @date,
      slot: :am,
      weight: 4,
      idempotency_key: "zone-claim-1"
    )

    assert_not_nil child_res.parent_reservation_id
    parent_res = child_res.parent_reservation

    assert_equal "Location", parent_res.holder_type
    assert_equal @location.id.to_s, parent_res.holder_id
    assert_equal 4, parent_res.weight
    assert_nil parent_res.idempotency_key

    # Parent only has 1 left even though zone has 6 left
    err = assert_raises(ActsAtCapacity::CapacityExceededError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@zone, date: @date, slot: :am, weight: 2)
    end
    assert_equal @location, err.holder

    # Parent closure blocks child
    closed_date = @date + 1
    parent_scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Exception.create!(
      tenant_id: parent_scope.tenant_id,
      holder_type: parent_scope.holder_type,
      holder_id: parent_scope.holder_id,
      date: closed_date,
      slot: "",
      available: false,
      reason: "Holiday"
    )
    res = ActsAtCapacity::Ledger::Claimer.claim(@zone, date: closed_date, weight: 1)

    assert_equal :parent_closed, res.reason
    assert_instance_of ActsAtCapacity::ParentClosedError, res.error
  end

  test "claim! supports global holder without AR model" do
    res = ActsAtCapacity::Ledger::Claimer.claim!(:global, date: @date, weight: 2)

    assert_equal "Global", res.holder_type
    assert_equal "global", res.holder_id
  end
end
