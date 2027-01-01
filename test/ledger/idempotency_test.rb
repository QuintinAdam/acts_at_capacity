# frozen_string_literal: true

require "test_helper"

class IdempotencyTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Idem Hub", time_zone: "UTC")
    @date = Date.new(2027, 7, 14)
    travel_to Time.utc(2027, 7, 1, 8, 0, 0)

    scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "weekday",
      weekday: @date.wday,
      slot: "",
      cap: 10
    )
  end

  test "duplicate idempotency_key with matching parameters returns existing reservation" do
    first = ActsAtCapacity::Ledger::Claimer.claim!(
      @location, date: @date, slot: :am, weight: 2, idempotency_key: "order:101"
    )
    second = ActsAtCapacity::Ledger::Claimer.claim!(
      @location, date: @date, slot: :am, weight: 2, idempotency_key: "order:101"
    )

    assert_equal first.id, second.id
    assert_equal 1, ActsAtCapacity::Reservation.count
    assert_equal 1, ActsAtCapacity::LedgerEntry.count
  end

  test "reused idempotency_key with mismatched parameters raises IdempotencyConflictError" do
    ActsAtCapacity::Ledger::Claimer.claim!(
      @location, date: @date, slot: :am, weight: 2, idempotency_key: "order:102"
    )

    assert_raises(ActsAtCapacity::IdempotencyConflictError) do
      ActsAtCapacity::Ledger::Claimer.claim!(
        @location, date: @date, slot: :am, weight: 3, idempotency_key: "order:102"
      )
    end

    assert_raises(ActsAtCapacity::IdempotencyConflictError) do
      ActsAtCapacity::Ledger::Claimer.claim!(
        @location, date: @date, slot: :pm, weight: 2, idempotency_key: "order:102"
      )
    end

    assert_raises(ActsAtCapacity::IdempotencyConflictError) do
      ActsAtCapacity::Ledger::Claimer.claim!(
        @location, date: @date + 1, slot: :am, weight: 2, idempotency_key: "order:102"
      )
    end

    result = ActsAtCapacity::Ledger::Claimer.claim(
      @location, date: @date, slot: :am, weight: 2, status: "held", idempotency_key: "order:102"
    )

    assert_equal :idempotency_conflict, result.reason
  end

  test "idempotency returns existing reservation even when scope is now full" do
    first = ActsAtCapacity::Ledger::Claimer.claim!(
      @location, date: @date, weight: 10, idempotency_key: "order:full"
    )
    retry_res = ActsAtCapacity::Ledger::Claimer.claim!(
      @location, date: @date, weight: 10, idempotency_key: "order:full"
    )

    assert_equal first.id, retry_res.id
  end
end
