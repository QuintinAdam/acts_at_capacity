# frozen_string_literal: true

require "test_helper"

class JournalReconcileTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Journal Hub", time_zone: "UTC")
    @date = Date.new(2027, 10, 13)
    travel_to Time.utc(2027, 10, 1, 10, 0, 0)

    scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "weekday",
      weekday: @date.wday,
      slot: "",
      cap: 20
    )
    @journal = ActsAtCapacity::Ledger::Journal.new(@location)
  end

  test "entries returns ordered append-only ledger records with filters" do
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :am, weight: 2)
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :pm, weight: 3)
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date + 1, slot: :am, weight: 1)

    assert_equal 3, @journal.entries.count
    assert_equal 2, @journal.entries(from: @date, to: @date).count
    assert_equal 2, @journal.entries(slot: :am).count
    assert_equal 1, @journal.entries(from: @date, to: @date, slot: :pm).count
  end

  test "usage_at reconstructs point-in-time usage across slots and whole day" do
    t1 = Time.utc(2027, 10, 1, 10, 0, 0)
    travel_to t1
    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :am, weight: 4)

    t2 = t1 + 1.hour
    travel_to t2
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :pm, weight: 3)

    t3 = t2 + 1.hour
    travel_to t3
    res.release!(reason: "cancelled")

    assert_equal 4, @journal.usage_at(date: @date, slot: :am, at: t1 + 1.second)
    assert_equal 4, @journal.usage_at(date: @date, at: t1 + 1.second)
    assert_equal 7, @journal.usage_at(date: @date, at: t2 + 1.second)
    assert_equal 0, @journal.usage_at(date: @date, slot: :am, at: t3 + 1.second)
    assert_equal 3, @journal.usage_at(date: @date, at: t3 + 1.second)
  end

  test "reconcile reports balanced when active reservations match ledger sums" do
    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :am, weight: 5)
    res.adjust_weight!(new_weight: 3)
    res.reschedule!(to_date: @date + 1, to_slot: :pm)

    report = @journal.reconcile(from: @date, to: @date + 2)

    assert report[:balanced]
    assert_equal 2, report[:checked_scopes]
    assert_empty report[:discrepancies]
  end

  test "reconcile detects discrepancies when ledger drifts from active reservations" do
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, slot: :am, weight: 5)
    scope = ActsAtCapacity::Scope.for(@location, slot: :am)
    ActsAtCapacity::LedgerEntry.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      date: @date,
      slot: "am",
      delta: 2,
      event_type: "adjusted",
      reason: "manual_drift"
    )

    report = @journal.reconcile

    assert_not report[:balanced]
    assert_equal 1, report[:discrepancies].size
    diff = report[:discrepancies].first

    assert_equal @date, diff[:date]
    assert_equal :am, diff[:slot]
    assert_equal 7, diff[:ledger_sum]
    assert_equal 5, diff[:reservation_sum]
    assert_equal(-2, diff[:difference])
  end
end
