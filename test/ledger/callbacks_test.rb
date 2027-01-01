# frozen_string_literal: true

require "test_helper"

class CallbacksTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Callback Hub", time_zone: "UTC")
    @date = Date.new(2027, 9, 8)
    travel_to Time.utc(2027, 9, 1, 9, 0, 0)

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

  test "fires threshold_reached and sold_out events strictly after commit" do
    threshold_events = []
    sold_out_events = []
    tx_state_during_callback = []

    ActsAtCapacity.configuration.on_threshold_reached do |ev|
      tx_state_during_callback << ActiveRecord::Base.connection.transaction_open?
      threshold_events << ev
    end
    ActsAtCapacity.configuration.on_sold_out do |ev|
      tx_state_during_callback << ActiveRecord::Base.connection.transaction_open?
      sold_out_events << ev
    end

    # 0 -> 7 (70% < 80% threshold)
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 7)

    assert_empty threshold_events
    assert_empty sold_out_events

    # 7 -> 8 (crosses 80% threshold)
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 1)

    assert_equal 1, threshold_events.size
    assert_equal 8, threshold_events.first.used
    assert_equal 2, threshold_events.first.remaining
    assert_empty sold_out_events

    # 8 -> 10 (already above threshold, crosses sold out)
    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 2)

    assert_equal 1, threshold_events.size
    assert_equal 1, sold_out_events.size
    assert_equal 10, sold_out_events.first.used
    assert_equal [false, false], tx_state_during_callback
  end

  test "integer low_capacity_threshold triggers on remaining count crossing" do
    @location.acts_at_capacity_config[:low_capacity_threshold] = 3
    events = []
    ActsAtCapacity.configuration.on_threshold_reached { |ev| events << ev }

    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 6) # remaining 4

    assert_empty events

    ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 1) # remaining 3

    assert_equal 1, events.size
    assert_equal 3, events.first.remaining
  end

  test "rolled back transactions never emit staged callbacks" do
    events = []
    ActsAtCapacity.configuration.on_sold_out { |ev| events << ev }
    ActsAtCapacity.configuration.on_threshold_reached { |ev| events << ev }

    scope = ActsAtCapacity::Scope.for(@location)
    ActsAtCapacity::Locking.with_locks([[scope, @date]]) do
      ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 10)
      raise ActiveRecord::Rollback
    end

    assert_equal 0, ActsAtCapacity::Reservation.count
    assert_empty events
  end

  test "exception inside claim suppresses staged callbacks" do
    events = []
    ActsAtCapacity.configuration.on_sold_out { |ev| events << ev }
    ActsAtCapacity.configuration.on_threshold_reached { |ev| events << ev }

    scope = ActsAtCapacity::Scope.for(@location)
    assert_raises(RuntimeError) do
      ActsAtCapacity::Locking.with_locks([[scope, @date]]) do
        ActsAtCapacity::Ledger::Claimer.claim!(@location, date: @date, weight: 10)
        raise "boom"
      end
    end

    assert_equal 0, ActsAtCapacity::Reservation.count
    assert_empty events
  end
end
