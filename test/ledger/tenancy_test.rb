# frozen_string_literal: true

require "test_helper"

class TenancyTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Shared Hub", time_zone: "UTC")
    @date = Date.new(2027, 11, 10)
    @current_tenant = "tenant_a"
    travel_to Time.utc(2027, 11, 1, 9, 0, 0)

    ActsAtCapacity.configure do |config|
      config.tenancy = :column
      config.current_tenant = -> { @current_tenant }
    end
  end

  def set_cap(cap, tenant:)
    ActsAtCapacity::Rule.create!(
      tenant_id: tenant,
      holder_type: "Location",
      holder_id: @location.id.to_s,
      rule_kind: "weekday",
      weekday: @date.wday,
      slot: "",
      cap: cap
    )
  end

  test "column tenancy isolates caps, reservations, idempotency, and journals per tenant" do
    set_cap(3, tenant: "tenant_a")
    set_cap(5, tenant: "tenant_b")

    @current_tenant = "tenant_a"
    res_a = ActsAtCapacity::Ledger::Claimer.claim!(
      @location, date: @date, weight: 3, idempotency_key: "same-key"
    )

    assert_equal "tenant_a", res_a.tenant_id
    assert_raises(ActsAtCapacity::CapacityExceededError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 1)
    end

    @current_tenant = "tenant_b"
    res_b = ActsAtCapacity::Ledger::Claimer.claim!(
      @location, date: @date, weight: 5, idempotency_key: "same-key"
    )

    assert_equal "tenant_b", res_b.tenant_id
    assert_not_equal res_a.id, res_b.id

    journal_b = ActsAtCapacity::Ledger::Journal.new(@location)

    assert_equal 5, journal_b.usage_at(date: @date)
    assert journal_b.reconcile[:balanced]

    @current_tenant = "tenant_a"
    journal_a = ActsAtCapacity::Ledger::Journal.new(@location)

    assert_equal 3, journal_a.usage_at(date: @date)
    assert journal_a.reconcile[:balanced]
  end

  test "canonical lock keys are namespaced per tenant" do
    scope_a = ActsAtCapacity::Scope.for(@location, slot: :am, tenant_id: "tenant_a")
    scope_b = ActsAtCapacity::Scope.for(@location, slot: :am, tenant_id: "tenant_b")

    key_a = ActsAtCapacity::Locking::Base.canonical_key(scope_a, @date)
    key_b = ActsAtCapacity::Locking::Base.canonical_key(scope_b, @date)

    assert_includes key_a, "tenant:tenant_a"
    assert_includes key_b, "tenant:tenant_b"
    assert_not_equal key_a, key_b
  end

  test "schema tenancy namespaces lock keys with tenant_key" do
    ActsAtCapacity.configure do |config|
      config.tenancy = :schema
      config.tenant_key = -> { "acme_schema" }
    end

    scope = ActsAtCapacity::Scope.for(@location, slot: :pm)
    key = ActsAtCapacity::Locking::Base.canonical_key(scope, @date)

    assert_equal "", scope.tenant_id
    assert_includes key, "schema:acme_schema"
  end

  test "expiry_sweep respects explicit tenant_id filter" do
    @current_tenant = "tenant_a"
    ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 1, ttl: 1.minute)

    @current_tenant = "tenant_b"
    ActsAtCapacity::Ledger::Claimer.claim_hold!(@location, date: @date, weight: 1, ttl: 1.minute)

    travel 2.minutes

    assert_equal 1, ActsAtCapacity::Ledger::ExpirySweep.call(tenant_id: "tenant_a")
    assert_equal 1, ActsAtCapacity::Reservation.where(tenant_id: "tenant_a", status: "expired").count
    assert_equal 1, ActsAtCapacity::Reservation.where(tenant_id: "tenant_b", status: "held").count
  end
end
