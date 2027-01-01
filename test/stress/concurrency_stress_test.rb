# frozen_string_literal: true

require "test_helper"

class ConcurrencyStressTest < ActsAtCapacity::TestCase
  def setup
    super
    @db_label = ActiveRecord::Base.connection.adapter_name
    @date_a = Date.new(2028, 6, 5) # Monday
    @date_b = Date.new(2028, 6, 6) # Tuesday
    @location = Location.create!(name: "Stress Hub", time_zone: "UTC")
    @proxy = ActsAtCapacity.for(@location)
  end

  def run_synchronized(count)
    ready = Queue.new
    go_mutex = Mutex.new
    go_cv = ConditionVariable.new
    go = false
    results = Array.new(count)
    errors = Array.new(count)

    threads = Array.new(count) do |idx|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << idx
          go_mutex.synchronize { go_cv.wait(go_mutex) until go }
          results[idx] = yield(idx)
        rescue StandardError => e
          errors[idx] = e
        end
      end
    end

    count.times { ready.pop }
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
    go_mutex.synchronize do
      go = true
      go_cv.broadcast
    end
    threads.each(&:join)
    elapsed_ms = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) - started_at

    [results, errors, elapsed_ms]
  end

  def log_benchmark(scenario, elapsed_ms, detail)
    puts format("[STRESS][%<db>s] %<scenario>s: %<ms>.2fms (%<detail>s)",
                db: @db_label, scenario: scenario, ms: elapsed_ms, detail: detail)
  end

  def assert_balanced(holder, label: holder.class.name)
    reconcile = ActsAtCapacity.for(holder).capacity_ledger.reconcile

    assert reconcile[:balanced],
           "Ledger unbalanced for #{label}: #{reconcile[:discrepancies].inspect}"
  end

  def active_confirmed_weight(holder, date, slot: nil)
    scope = ActsAtCapacity::Scope.for(holder, slot: slot)
    rel = ActsAtCapacity::Reservation.for_holder(scope).where(date: date, status: "confirmed")
    rel = rel.for_slot(scope.slot) unless slot.nil?
    rel.sum(:weight)
  end

  # Scenario 1: 50 threads racing for 5 slots
  test "1. 50 threads racing for 5 slots yields exact cap and balanced ledger" do
    @proxy.set_date_cap!(@date_a, 5)

    results, errors, elapsed_ms = run_synchronized(50) do |idx|
      @proxy.claim_capacity!(date: @date_a, weight: 1, actor: "thread:#{idx}")
    end

    succeeded = results.compact
    failed = errors.compact
    exceeded, other_errors = failed.partition { |e| e.is_a?(ActsAtCapacity::CapacityExceededError) }

    log_benchmark("50-for-5 race", elapsed_ms,
                  "ok=#{succeeded.size} exceeded=#{exceeded.size} other=#{other_errors.size}")

    assert_empty other_errors, "Unexpected errors: #{other_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_equal 5, succeeded.size
    assert_equal 45, exceeded.size
    assert_equal 5, active_confirmed_weight(@location, @date_a)
    assert_equal 0, @proxy.capacity_calendar(from: @date_a, to: @date_a).day(@date_a).remaining
    assert_balanced(@location, label: "Location")
  end

  # Scenario 2: Weighted race (cap = 10, 30 threads claiming weights cycling [1, 2, 3])
  test "2. weighted race with cap 10 and 30 threads never oversells" do
    @proxy.set_date_cap!(@date_a, 10)
    weights = [1, 2, 3]

    results, errors, elapsed_ms = run_synchronized(30) do |idx|
      @proxy.claim_capacity!(date: @date_a, weight: weights[idx % weights.size], actor: "thread:#{idx}")
    end

    succeeded = results.compact
    failed = errors.compact
    other_errors = failed.grep_v(ActsAtCapacity::CapacityExceededError)
    total_weight = active_confirmed_weight(@location, @date_a)

    log_benchmark("weighted race (cap=10)", elapsed_ms,
                  "ok=#{succeeded.size} failed=#{failed.size} weight=#{total_weight}/10")

    assert_empty other_errors, "Unexpected errors: #{other_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_operator total_weight, :<=, 10
    assert_operator total_weight, :>=, 8
    assert_equal succeeded.sum(&:weight), total_weight
    assert_equal 30, succeeded.size + failed.size
    assert_balanced(@location, label: "Location")
  end

  # Scenario 3: Slot + Whole-Day dual-cap race
  test "3. slot and whole-day dual-cap race enforces both caps simultaneously" do
    @proxy.set_date_cap!(@date_a, 8)
    @proxy.set_date_cap!(@date_a, 6, slot: :am)
    @proxy.set_date_cap!(@date_a, 6, slot: :pm)

    results, errors, elapsed_ms = run_synchronized(40) do |idx|
      slot = idx.even? ? :am : :pm
      @proxy.claim_capacity!(date: @date_a, slot: slot, weight: 1, actor: "thread:#{idx}")
    end

    succeeded = results.compact
    failed = errors.compact
    other_errors = failed.grep_v(ActsAtCapacity::CapacityExceededError)
    am_used = active_confirmed_weight(@location, @date_a, slot: :am)
    pm_used = active_confirmed_weight(@location, @date_a, slot: :pm)

    log_benchmark("dual-cap slot+day", elapsed_ms,
                  "ok=#{succeeded.size} am=#{am_used}/6 pm=#{pm_used}/6 total=#{am_used + pm_used}/8")

    assert_empty other_errors, "Unexpected errors: #{other_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_operator am_used, :<=, 6
    assert_operator pm_used, :<=, 6
    assert_equal 8, am_used + pm_used
    assert_equal 40, succeeded.size + failed.size
    assert_balanced(@location, label: "Location")
  end

  # Scenario 4: Hierarchical Child + Parent cascade race
  test "4. hierarchical child and parent cascade race respects all three caps" do
    zone_a = Zone.create!(location: @location, name: "Zone A")
    zone_b = Zone.create!(location: @location, name: "Zone B")
    proxy_a = ActsAtCapacity.for(zone_a)
    proxy_b = ActsAtCapacity.for(zone_b)

    @proxy.set_date_cap!(@date_a, 6)
    proxy_a.set_date_cap!(@date_a, 5)
    proxy_b.set_date_cap!(@date_a, 5)

    results, errors, elapsed_ms = run_synchronized(40) do |idx|
      target = idx.even? ? proxy_a : proxy_b
      target.claim_capacity!(date: @date_a, weight: 1, actor: "thread:#{idx}")
    end

    succeeded = results.compact
    failed = errors.compact
    other_errors = failed.grep_v(ActsAtCapacity::CapacityExceededError)
    zone_a_used = active_confirmed_weight(zone_a, @date_a)
    zone_b_used = active_confirmed_weight(zone_b, @date_a)
    location_used = active_confirmed_weight(@location, @date_a)

    log_benchmark("cascade child+parent", elapsed_ms,
                  "zone_a=#{zone_a_used}/5 zone_b=#{zone_b_used}/5 location=#{location_used}/6")

    assert_empty other_errors, "Unexpected errors: #{other_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_operator zone_a_used, :<=, 5
    assert_operator zone_b_used, :<=, 5
    assert_equal 6, location_used
    assert_equal location_used, zone_a_used + zone_b_used
    assert_equal 40, succeeded.size + failed.size

    succeeded.each do |child_res|
      assert_not_nil child_res.parent_reservation_id, "Expected parent_reservation_id on child #{child_res.id}"
      parent_res = ActsAtCapacity::Reservation.find(child_res.parent_reservation_id)

      assert_equal "Location", parent_res.holder_type
      assert_equal @location.id.to_s, parent_res.holder_id
      assert_predicate parent_res, :confirmed?
    end

    assert_balanced(@location, label: "Location")
    assert_balanced(zone_a, label: "Zone A")
    assert_balanced(zone_b, label: "Zone B")
  end

  # Scenario 5: Reciprocal reschedule! deadlock stress
  test "5. reciprocal reschedule between Day A and Day B has zero deadlocks and conserves weight" do
    @proxy.set_date_cap!(@date_a, 25)
    @proxy.set_date_cap!(@date_b, 25)

    res_a = Array.new(20) { |i| @proxy.claim_capacity!(date: @date_a, weight: 1, actor: "seed:a:#{i}") }
    res_b = Array.new(20) { |i| @proxy.claim_capacity!(date: @date_b, weight: 1, actor: "seed:b:#{i}") }
    jobs = res_a.map { |r| [r, @date_b] } + res_b.map { |r| [r, @date_a] }

    results, errors, elapsed_ms = run_synchronized(jobs.size) do |idx|
      reservation, target_date = jobs[idx]
      reservation.reschedule!(to_date: target_date, actor: "rescheduler:#{idx}")
    end

    failed = errors.compact
    other_errors = failed.grep_v(ActsAtCapacity::CapacityExceededError)
    weight_a = active_confirmed_weight(@location, @date_a)
    weight_b = active_confirmed_weight(@location, @date_b)

    log_benchmark("reciprocal reschedule", elapsed_ms,
                  "ok=#{results.compact.size} exceeded=#{failed.size} A=#{weight_a} B=#{weight_b}")

    assert_empty other_errors, "Unexpected errors (deadlocks?): #{other_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_operator weight_a, :<=, 25
    assert_operator weight_b, :<=, 25
    assert_equal 40, weight_a + weight_b
    assert_balanced(@location, label: "Location")
  end

  # Scenario 6: Hold expiry vs. confirm! race
  test "6. hold expiry vs confirm enforces strict mutual exclusion and zero double debits" do
    @proxy.set_date_cap!(@date_a, 20)
    base_time = Time.current.change(usec: 0)
    hold_ttl = 10.seconds
    expires_at = base_time + hold_ttl

    holds = Array.new(10) do |i|
      @proxy.claim_hold!(date: @date_a, weight: 1, ttl: hold_ttl, now: base_time, actor: "seed:hold:#{i}")
    end

    # Confirm threads operate slightly before expiry cutoff; sweep threads operate slightly past expiry.
    # Both genuinely compete to transition each row out of "held".
    confirm_time = expires_at - 1.second
    sweep_time = expires_at + 1.second

    total_threads = holds.size + 4
    results, errors, elapsed_ms = run_synchronized(total_threads) do |idx|
      if idx < holds.size
        begin
          [:confirmed, holds[idx].confirm!(now: confirm_time, actor: "confirm:#{idx}")]
        rescue ActsAtCapacity::HoldExpiredError
          [:hold_expired, holds[idx].id]
        end
      else
        [:swept, ActsAtCapacity.expire_holds!(batch_size: 2, now: sweep_time)]
      end
    end

    unexpected_errors = errors.compact
    confirmed_count = 0
    expired_count = 0

    holds.each do |hold|
      reloaded = hold.reload
      states = [reloaded.confirmed?, reloaded.expired?]

      assert_equal 1, states.count(true),
                   "Hold #{reloaded.id} violated mutual exclusion: status=#{reloaded.status}"
      confirmed_count += 1 if reloaded.confirmed?
      expired_count += 1 if reloaded.expired?

      entries = reloaded.ledger_entries.to_a
      debit_entries = entries.select { |e| e.delta.negative? }
      if reloaded.confirmed?
        assert_empty debit_entries,
                     "Confirmed hold #{reloaded.id} has unexpected debit ledger entries: #{debit_entries.inspect}"
      else
        assert_equal 1, debit_entries.size,
                     "Expired hold #{reloaded.id} expected 1 debit entry, got #{debit_entries.size}"
        assert_equal(-reloaded.weight, debit_entries.first.delta)
      end
    end

    swept_calls = results.compact.count { |r| r[0] == :swept }
    log_benchmark("hold expiry vs confirm", elapsed_ms,
                  "confirmed=#{confirmed_count} expired=#{expired_count} swept_calls=#{swept_calls}")

    assert_empty unexpected_errors,
                 "Unexpected errors: #{unexpected_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_equal holds.size, confirmed_count + expired_count
    assert_balanced(@location, label: "Location")
  end

  # Scenario 7: Idempotency storm (25 threads, identical idempotency_key)
  test "7. idempotency storm with 25 threads creates exactly one reservation and one ledger debit" do
    @proxy.set_date_cap!(@date_a, 5)
    key = "storm-idem-key-001"

    results, errors, elapsed_ms = run_synchronized(25) do |idx|
      @proxy.claim_capacity!(date: @date_a, weight: 2, idempotency_key: key, actor: "thread:#{idx}")
    end

    unexpected_errors = errors.compact
    returned_ids = results.compact.map(&:id).uniq
    reservations = ActsAtCapacity::Reservation.where(idempotency_key: key).to_a
    total_delta = ActsAtCapacity::LedgerEntry.where(
      holder_type: "Location",
      holder_id: @location.id.to_s,
      date: @date_a
    ).sum(:delta)

    log_benchmark("idempotency storm (25x)", elapsed_ms,
                  "returned_unique_ids=#{returned_ids.size} rows=#{reservations.size} delta=#{total_delta}")

    assert_empty unexpected_errors,
                 "Unexpected errors: #{unexpected_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_equal 25, results.compact.size
    assert_equal 1, returned_ids.size
    assert_equal 1, reservations.size
    assert_equal reservations.first.id, returned_ids.first
    assert_equal 2, total_delta
    assert_balanced(@location, label: "Location")
  end

  # Scenario 8: Cross-date idempotency storm (same key racing on Date A vs Date B)
  test "8. cross-date idempotency storm never raises unhandled RecordNotUnique or RecordInvalid" do
    @proxy.set_date_cap!(@date_a, 10)
    @proxy.set_date_cap!(@date_b, 10)
    key = "storm-cross-date-idem"

    results, errors, elapsed_ms = run_synchronized(20) do |idx|
      target = idx.even? ? @date_a : @date_b
      @proxy.claim_capacity!(date: target, weight: 1, idempotency_key: key, actor: "thread:#{idx}")
    end

    succeeded = results.compact
    failed = errors.compact
    conflicts, other_errors = failed.partition { |e| e.is_a?(ActsAtCapacity::IdempotencyConflictError) }
    reservations = ActsAtCapacity::Reservation.where(idempotency_key: key).to_a

    log_benchmark("cross-date idempotency", elapsed_ms,
                  "ok=#{succeeded.size} conflicts=#{conflicts.size} " \
                  "rows=#{reservations.size} other=#{other_errors.size}")

    assert_empty other_errors, "Unexpected errors: #{other_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_equal 1, reservations.size
    assert_equal 1, succeeded.map(&:id).uniq.size
    assert_equal 20, succeeded.size + conflicts.size
    assert_balanced(@location, label: "Location")
  end

  # Scenario 9: Concurrent reschedule! + adjust_weight! on the same reservation
  test "9. concurrent reschedule and adjust_weight never bypass target cap" do
    @proxy.set_date_cap!(@date_a, 10)
    @proxy.set_date_cap!(@date_b, 5)
    res = @proxy.claim_capacity!(date: @date_a, weight: 2, actor: "seed")

    # Add existing weight of 3 on date_b so only 2 units remain on date_b (total cap = 5).
    @proxy.claim_capacity!(date: @date_b, weight: 3, actor: "blocker")

    _results, errors, elapsed_ms = run_synchronized(16) do |idx|
      if idx.even?
        res.reschedule!(to_date: @date_b, actor: "move:#{idx}")
      else
        res.adjust_weight!(new_weight: 4, actor: "grow:#{idx}")
      end
    end

    other_errors = errors.compact.reject do |e|
      e.is_a?(ActsAtCapacity::CapacityExceededError) || e.is_a?(ActsAtCapacity::LockTimeoutError)
    end
    weight_a = active_confirmed_weight(@location, @date_a)
    weight_b = active_confirmed_weight(@location, @date_b)

    log_benchmark("reschedule vs adjust_weight", elapsed_ms,
                  "A=#{weight_a}/10 B=#{weight_b}/5 other=#{other_errors.size}")

    assert_empty other_errors, "Unexpected errors: #{other_errors.map { |e| "#{e.class}: #{e.message}" }}"
    assert_operator weight_a, :<=, 10
    assert_operator weight_b, :<=, 5
    assert_balanced(@location, label: "Location")
  end

  # Scenario 10: Concurrent ExpirySweep(batch_size: 1) on cascading parent+child holds
  test "10. concurrent ExpirySweep on cascading parent-child holds leaves zero orphaned children" do
    zone = Zone.create!(location: @location, name: "Cascade Sweep Zone")
    zone_proxy = ActsAtCapacity.for(zone)
    @proxy.set_date_cap!(@date_a, 20)
    zone_proxy.set_date_cap!(@date_a, 20)

    base_time = Time.current.change(usec: 0)
    holds = Array.new(8) do |i|
      zone_proxy.claim_hold!(date: @date_a, weight: 1, ttl: 5.seconds, now: base_time, actor: "seed:#{i}")
    end
    sweep_time = base_time + 10.seconds

    results, errors, elapsed_ms = run_synchronized(6) do |_idx|
      ActsAtCapacity.expire_holds!(batch_size: 1, now: sweep_time)
    end

    total_reported = results.compact.sum
    log_benchmark("cascading expiry sweep", elapsed_ms,
                  "reported=#{total_reported} expected=#{holds.size * 2}")

    assert_empty errors.compact, "Unexpected errors: #{errors.compact.map { |e| "#{e.class}: #{e.message}" }}"
    assert_equal holds.size * 2, total_reported
    holds.each do |hold|
      assert_predicate hold.reload, :expired?
      assert_predicate hold.parent_reservation.reload, :expired?
    end
    assert_balanced(@location, label: "Location")
    assert_balanced(zone, label: "Zone")
  end
end
