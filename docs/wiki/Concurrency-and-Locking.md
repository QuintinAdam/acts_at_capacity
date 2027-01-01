# Concurrency & Locking

`acts_at_capacity` is engineered so competing checkouts, background expiry sweeps, and admin reschedules never oversell or deadlock.

![Atomic claim and sorted lock flow diagram](https://raw.githubusercontent.com/QuintinAdam/acts_at_capacity/main/docs/diagrams/concurrency-flow.svg)

## 1. Cross-DB Lock Adapters

Set `config.lock_adapter = :auto` (default) to automatically select the right locking primitive for your database connection:

| Adapter | Config Symbol | Mechanism |
| --- | --- | --- |
| `PostgresAdvisory` | `:postgres_advisory` | Transaction-scoped `pg_advisory_xact_lock(bigint)` keyed from a SHA-256 digest of the canonical lock key |
| `SqliteImmediate` | `:sqlite_immediate` | WAL mode + `BEGIN IMMEDIATE` transaction + intra-process mutex + jittered retry backoff (`sqlite_busy_retries`, `sqlite_base_backoff`) |
| `MysqlBucket` | `:mysql_bucket` | Upserts and locks rows in `acts_at_capacity_lock_buckets` with `SELECT ... FOR UPDATE` (CI-tested against MySQL 8) |
| `Null` | `:null` | No-op adapter for single-threaded or non-relational testing only |

### Canonical Lock Keys & Deadlock Prevention

Every multi-scope operation (slot + whole-day, parent + child cascade, or reschedule source + destination) collects all `[scope, date]` targets and passes them to `ActsAtCapacity::Locking.with_locks`. Keys include `Tenancy.lock_namespace`, are deduplicated, and are **lexicographically sorted** before lock acquisition — eliminating AB-BA deadlocks mathematically.

> **PostgreSQL Isolation Level:** Keep PostgreSQL at its default `READ COMMITTED`. `pg_advisory_xact_lock` relies on reading freshly committed rows immediately after acquiring the lock; wrapping claims inside `REPEATABLE READ` or `SERIALIZABLE` can hide concurrent commits or trigger serialization failures.

## 2. Two-Phase Checkout Holds

Hold inventory while an external payment intent runs:

```ruby
hold = hub.claim_hold!(
  date: Date.tomorrow,
  slot: :pm,
  weight: 2,
  ttl: 15.minutes,
  owner_key: "cart:#{cart.id}",
  replace_owner_holds: true, # releases prior active holds for same owner/date/slot
  idempotency_key: "hold:#{cart.id}:#{attempt_id}"
)

# Extend while customer completes 3DS verification
hold.extend!(ttl: 10.minutes)

# Convert to confirmed reservation
hold.confirm!(reservable: order, actor: current_user)
```

If payment fails or is abandoned, call `hold.release!(reason: "payment_failed")`.

### Idempotency Guarantees

Passing `idempotency_key` deduplicates retries scoped to `(tenant_id, holder_type, holder_id)`:

- Identical `(date, slot, weight, status)` returns the existing reservation safely.
- Different parameters with the same key raise `ActsAtCapacity::IdempotencyConflictError`.

## 3. Hold Expiry Sweep

Active queries automatically ignore holds whose `expires_at <= now`. To reclaim rows, write compensating `expired` ledger entries, and fire `on_hold_expired` callbacks:

```ruby
ActsAtCapacity.expire_holds!(batch_size: 500)
```

On PostgreSQL, `ExpirySweep` uses `FOR UPDATE SKIP LOCKED` so multiple worker processes can sweep concurrently without blocking each other.

## 4. Append-Only Ledger & Drift Reconciliation

Every state transition appends an immutable row to `acts_at_capacity_ledger_entries` (`claimed`, `held`, `confirmed`, `released`, `expired`, `adjusted`, `rescheduled_out`, `rescheduled_in`, `forced_override`):

```ruby
# Sum active deltas as of a historical timestamp
hub.capacity_ledger.usage_at(date: Date.tomorrow, slot: :pm, at: 1.hour.ago)

# Compare active reservation weights against summed ledger deltas
report = hub.capacity_ledger.reconcile(from: 30.days.ago.to_date, to: Date.current)
# => { balanced: true, checked_scopes: 30, pending_expiry_weight: 0, discrepancies: [] }
```

## 5. After-Commit Callbacks

Callbacks queued via `config.on_threshold_reached`, `config.on_sold_out`, `config.on_hold_expired`, and `config.on_forced_override` are buffered in a thread-local collector and **only dispatched after the transaction commits**. Rolled-back claims never fire phantom webhooks or emails.

## 6. Verified Benchmarks

| Metric | Result |
| --- | --- |
| Unit tests (SQLite 3) | **174 runs / 957 assertions** (`0` failures) |
| Unit tests (PostgreSQL 18.7) | **174 runs / 956 assertions** (`0` failures, `1` SQLite-only skip) |
| Concurrency stress suite | **10 scenarios / 135 assertions** (`0` failures, `0` oversells, `0` deadlocks, `0` ledger drift) |
| 50 threads racing for 5 slots (PG 18.7) | **63.12ms** — 5 confirmed, 45 rejected (`CapacityExceededError`) |
| 50 threads racing for 5 slots (SQLite 3.55.0 WAL) | **36.38ms** — 5 confirmed, 45 rejected (`CapacityExceededError`) |
| RuboCop | **82 files inspected, 0 offenses** |
| Clean-room audit | `CLEAN_ROOM_AUDIT_PASSED` |

> Local verified stress benchmarks cover **PostgreSQL 18.7** and **SQLite 3.55.0 WAL**. The `MysqlBucket` adapter is **CI-tested against MySQL 8**.
