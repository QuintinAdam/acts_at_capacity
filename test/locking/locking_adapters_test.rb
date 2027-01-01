# frozen_string_literal: true

require "test_helper"

class LockingAdaptersTest < ActsAtCapacity::TestCase
  def setup
    super
    @location = Location.create!(name: "Hub A", time_zone: "UTC")
    @date = Date.new(2027, 3, 10)
    @scope_am = ActsAtCapacity::Scope.for(@location, slot: :am)
    @scope_day = ActsAtCapacity::Scope.for(@location, slot: nil)
  end

  test "canonical_key includes namespace, holder, iso8601 date, and slot" do
    key_am = ActsAtCapacity::Locking::Base.canonical_key(@scope_am, @date)
    key_day = ActsAtCapacity::Locking::Base.canonical_key(@scope_day, @date)

    assert_equal JSON.generate(["acts_at_capacity", "default", "Location", @location.id.to_s, "2027-03-10", "am"]),
                 key_am
    assert_equal JSON.generate(["acts_at_capacity", "default", "Location", @location.id.to_s, "2027-03-10", ""]),
                 key_day
  end

  test "lock_key_digest returns deterministic signed 64-bit integer" do
    key = ActsAtCapacity::Locking::Base.canonical_key(@scope_am, @date)
    digest = ActsAtCapacity::Locking::Base.lock_key_digest(key)

    assert_kind_of Integer, digest
    assert digest >= -(2**63) && digest < (2**63)
    assert_equal digest, ActsAtCapacity::Locking::Base.lock_key_digest(key)
  end

  test "lock_key_hex returns 64-character sha256 hex digest" do
    key = ActsAtCapacity::Locking::Base.canonical_key(@scope_am, @date)
    hex = ActsAtCapacity::Locking::Base.lock_key_hex(key)

    assert_equal 64, hex.length
    assert_match(/\A[0-9a-f]{64}\z/, hex)
  end

  test "sorted_keys deduplicates and sorts lexicographically" do
    keys = ActsAtCapacity::Locking::Base.sorted_keys([
                                                       [@scope_am, @date],
                                                       [@scope_day, @date],
                                                       [@scope_am, @date],
                                                       [@scope_day, @date + 1]
                                                     ])

    assert_equal 3, keys.size
    assert_equal keys.sort, keys
    assert_equal JSON.generate(["acts_at_capacity", "default", "Location", @location.id.to_s, "2027-03-10", ""]),
                 keys.first
  end

  test "auto adapter selection matches current connection" do
    adapter = ActsAtCapacity::Locking.adapter
    if postgresql?
      assert_instance_of ActsAtCapacity::Locking::PostgresAdvisory, adapter
      assert_not_predicate adapter, :locking_read?
    elsif sqlite?
      assert_instance_of ActsAtCapacity::Locking::SqliteImmediate, adapter
      assert_not_predicate adapter, :locking_read?
    end
  end

  test "explicit adapter overrides select requested class" do
    ActsAtCapacity.configuration.lock_adapter = :postgres_advisory

    assert_instance_of ActsAtCapacity::Locking::PostgresAdvisory, ActsAtCapacity::Locking.adapter

    ActsAtCapacity.configuration.lock_adapter = :sqlite_immediate

    assert_instance_of ActsAtCapacity::Locking::SqliteImmediate, ActsAtCapacity::Locking.adapter

    ActsAtCapacity.configuration.lock_adapter = :mysql_bucket
    mysql_adapter = ActsAtCapacity::Locking.adapter

    assert_instance_of ActsAtCapacity::Locking::MysqlBucket, mysql_adapter
    assert_predicate mysql_adapter, :locking_read?

    ActsAtCapacity.configuration.lock_adapter = :null

    assert_instance_of ActsAtCapacity::Locking::Null, ActsAtCapacity::Locking.adapter
  end

  test "postgres advisory adapter emits sorted pg_advisory_xact_lock and lock_timeout" do
    executed = []
    fake_conn = Object.new
    fake_conn.define_singleton_method(:transaction_open?) { false }
    fake_conn.define_singleton_method(:transaction) do |requires_new: false, &blk|
      executed << [:tx, requires_new]
      blk.call
    end
    fake_conn.define_singleton_method(:execute) { |sql| executed << sql }

    ActsAtCapacity.configuration.lock_timeout = 2.5
    adapter = ActsAtCapacity::Locking::PostgresAdvisory.new(fake_conn)
    sorted = ActsAtCapacity::Locking::Base.sorted_keys([[@scope_am, @date], [@scope_day, @date]])

    result = adapter.with_locks(sorted) { :ok }

    assert_equal :ok, result
    assert_equal [:tx, false], executed[0]
    assert_equal "SET LOCAL lock_timeout = '2500ms'", executed[1]
    assert_match(/SELECT pg_advisory_xact_lock\(\(-?\d+\)::bigint\)/, executed[2])
    assert_match(/SELECT pg_advisory_xact_lock\(\(-?\d+\)::bigint\)/, executed[3])

    # When already inside a transaction, requires_new must be true (savepoint)
    nested_executed = []
    nested_conn = Object.new
    nested_conn.define_singleton_method(:transaction_open?) { true }
    nested_conn.define_singleton_method(:transaction) do |requires_new: false, &blk|
      nested_executed << [:tx, requires_new]
      blk.call
    end
    nested_conn.define_singleton_method(:execute) { |sql| nested_executed << sql }
    ActsAtCapacity::Locking::PostgresAdvisory.new(nested_conn).with_locks(sorted) { :nested_ok }

    assert_equal [:tx, true], nested_executed[0]
  end

  test "postgres advisory adapter translates lock timeout into LockTimeoutError" do
    fake_conn = Object.new
    fake_conn.define_singleton_method(:transaction_open?) { false }
    fake_conn.define_singleton_method(:transaction) { |**_kwargs, &blk| blk.call }
    fake_conn.define_singleton_method(:execute) do |_sql|
      raise ActiveRecord::LockWaitTimeout, "canceling statement due to lock timeout"
    end

    adapter = ActsAtCapacity::Locking::PostgresAdvisory.new(fake_conn)
    assert_raises(ActsAtCapacity::LockTimeoutError) do
      adapter.with_locks(["k1"]) { :never }
    end
  end

  test "mysql bucket adapter inserts ignore and selects for update in sorted order" do
    sqls = []
    fake_conn = Object.new
    fake_conn.define_singleton_method(:transaction_open?) { false }
    fake_conn.define_singleton_method(:transaction) { |**_kwargs, &blk| blk.call }
    fake_conn.define_singleton_method(:execute) { |sql| sqls << sql }
    fake_conn.define_singleton_method(:select_value) do |sql|
      sqls << sql
      1
    end

    adapter = ActsAtCapacity::Locking::MysqlBucket.new(fake_conn)
    sorted = ActsAtCapacity::Locking::Base.sorted_keys([[@scope_am, @date], [@scope_day, @date]])
    hexes = sorted.map { |k| ActsAtCapacity::Locking::Base.lock_key_hex(k) }

    assert_equal :done, adapter.with_locks(sorted) { :done }
    assert_equal 4, sqls.size
    sorted_hexes = hexes.sort

    assert_match(/INSERT INTO acts_at_capacity_lock_buckets/, sqls[0])
    assert_includes sqls[0], "ON DUPLICATE KEY UPDATE id = id"
    assert_includes sqls[0], sorted_hexes[0]
    assert_match(/SELECT id FROM acts_at_capacity_lock_buckets WHERE lock_key = '#{sorted_hexes[0]}' FOR UPDATE/,
                 sqls[1])
    assert_match(/INSERT INTO acts_at_capacity_lock_buckets/, sqls[2])
    assert_includes sqls[2], sorted_hexes[1]
    assert_match(/SELECT id FROM acts_at_capacity_lock_buckets WHERE lock_key = '#{sorted_hexes[1]}' FOR UPDATE/,
                 sqls[3])
  end

  test "sqlite immediate retries busy errors and raises LockTimeoutError when exhausted" do
    attempts = 0
    ActsAtCapacity.configuration.sqlite_busy_retries = 2
    ActsAtCapacity.configuration.sqlite_base_backoff = 0.001

    fake_conn = Object.new
    fake_conn.define_singleton_method(:transaction_open?) { false }
    fake_conn.define_singleton_method(:execute) { |_sql| nil }

    adapter = ActsAtCapacity::Locking::SqliteImmediate.new(fake_conn)
    value = adapter.with_locks(["k1"]) do
      attempts += 1
      raise ActiveRecord::StatementInvalid, "SQLite3::BusyException: database is locked" if attempts < 3

      :recovered
    end

    assert_equal :recovered, value
    assert_equal 3, attempts

    assert_raises(ActsAtCapacity::LockTimeoutError) do
      adapter.with_locks(["k1"]) do
        raise ActiveRecord::StatementInvalid, "SQLite3::BusyException: database is locked"
      end
    end
  end

  test "sqlite immediate opens BEGIN IMMEDIATE transaction when run on sqlite" do
    skip "SQLite-only check" unless sqlite?

    sqls = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_n, _s, _f, _i, payload|
      sqls << payload[:sql]
    end

    begin
      ActsAtCapacity::Locking.with_locks([[@scope_am, @date]]) do
        ActsAtCapacity::Rule.count
      end
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert(sqls.any? { |s| s.match?(/BEGIN\s+immediate/i) }, "Expected BEGIN IMMEDIATE in #{sqls.inspect}")
  end

  test "with_locks works with real database adapter and commits changes" do
    res = ActsAtCapacity::Locking.with_locks([[@scope_am, @date], [@scope_day, @date]]) do
      ActsAtCapacity::Reservation.create!(
        holder_type: "Location",
        holder_id: @location.id.to_s,
        date: @date,
        slot: "am",
        weight: 2,
        status: "confirmed"
      )
    end

    assert_predicate res, :persisted?
    assert_equal 1, ActsAtCapacity::Reservation.count
  end

  test "with_locks allows nested calls without deadlocking sqlite mutex" do
    result = ActsAtCapacity::Locking.with_locks([[@scope_am, @date]]) do
      ActsAtCapacity::Locking.with_locks([[@scope_day, @date]]) do
        :nested_ok
      end
    end

    assert_equal :nested_ok, result
  end

  test "null adapter runs block inside transaction" do
    ActsAtCapacity.configuration.lock_adapter = :null
    result = ActsAtCapacity::Locking.with_locks([[@scope_am, @date]]) { :null_ok }

    assert_equal :null_ok, result
  end

  test "with_locks raises ArgumentError on invalid lock entry" do
    assert_raises(ArgumentError) do
      ActsAtCapacity::Locking::Base.sorted_keys([123])
    end
  end
end
