# frozen_string_literal: true

require "test_helper"

class OverridesTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Override Hub", time_zone: "UTC")
    @date = Date.new(2027, 8, 11)
    travel_to Time.utc(2027, 8, 1, 9, 0, 0)

    scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Rule.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      rule_kind: "weekday",
      weekday: @date.wday,
      slot: "",
      cap: 2
    )
  end

  test "force: true requires force_reason when require_force_reason is enabled" do
    assert_raises(ActsAtCapacity::ForceReasonRequiredError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 5, force: true)
    end

    assert_raises(ActsAtCapacity::ForceReasonRequiredError) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 5, force: true, force_reason: "   ")
    end

    res = ActsAtCapacity::Ledger::Claimer.claim(@location, date: @date, weight: 5, force: true)

    assert_equal :force_reason_required, res.reason
  end

  test "force: true bypasses cap, closure, and cutoff checks and logs forced_override" do
    events = []
    ActsAtCapacity.configuration.on_forced_override { |ev| events << ev }

    closed_date = @date + 1
    scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Exception.create!(
      tenant_id: scope.tenant_id,
      holder_type: scope.holder_type,
      holder_id: scope.holder_id,
      date: closed_date,
      slot: "",
      available: false,
      reason: "Holiday"
    )

    travel_to Time.utc(closed_date.year, closed_date.month, closed_date.day, 20, 0, 0)
    res = ActsAtCapacity::Ledger::Claimer.claim!(
      @location,
      date: closed_date,
      weight: 5,
      force: true,
      force_reason: "Executive approval",
      actor: "admin:7"
    )

    assert res.forced
    assert_equal "Executive approval", res.force_reason
    entry = res.ledger_entries.sole

    assert_equal "forced_override", entry.event_type
    assert entry.forced
    assert_equal "Executive approval", entry.reason
    assert_equal "admin:7", entry.actor

    assert_equal 1, events.size
    assert_equal "Executive approval", events.first.reason
  end

  test "force: true allows blank reason when require_force_reason is disabled" do
    ActsAtCapacity.configuration.require_force_reason = false
    res = ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 5, force: true)

    assert res.forced
  end
end
