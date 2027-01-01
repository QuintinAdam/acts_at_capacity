# Changelog

All notable changes to `acts_at_capacity` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2027-01-01

Initial public launch of `acts_at_capacity` — atomic capacity caps, availability calendars, timezone-aware cutoffs, TTL checkout holds, and an append-only ledger for Rails `>= 7.1`.

### Added

- **Core DSL & Standalone Proxy**
  - `ActsAtCapacity::Model` macro (`acts_at_capacity`) with modular opt-in via `modules: %i[limits calendar cutoffs ledger]`.
  - `ActsAtCapacity.for(holder)` (`ActsAtCapacity::HolderProxy`) supporting any persisted ActiveRecord record or `:global` / named symbol scopes without modifying model classes.
  - Two-command install generator (`bin/rails g acts_at_capacity:install`) generating `config/initializers/acts_at_capacity.rb` and the 5-table migration (`acts_at_capacity_rules`, `acts_at_capacity_exceptions`, `acts_at_capacity_reservations`, `acts_at_capacity_ledger_entries`, `acts_at_capacity_lock_buckets`).
- **Limits Module (`ActsAtCapacity::Limits`)**
  - `set_weekday_cap!`, `set_date_cap!`, `set_window_cap!`, `remove_cap!`, `capacity_cap_for`, and `capacity_rule_for`.
  - Batch-loaded `RuleSet` with strict precedence: `date` > `window` (highest `priority`, narrowest span, newest ID) > `weekday` > unlimited (`nil`).
  - Zero cap (`cap: 0`) treated as explicit closure; slot claims enforce both slot cap and whole-day cap under sorted locks.
- **Calendar & Hierarchy Module (`ActsAtCapacity::Calendar`)**
  - Batch-loaded `Grid` returning immutable `Day` data objects with canonical 8-state resolution: `:past`, `:parent_closed`, `:closed`, `:usual_closed`, `:cutoff_passed`, `:full`, `:opened`, `:open`.
  - `close_date!`, `open_date!`, `toggle_date!`, and `clear_date_exception!`.
  - Hierarchical parent-wins closure enforcement and optional `cascade_to_parent: true` atomic claims with `extra_lead_time` / `extra_lead_days` accumulation.
- **Cutoffs & Lead Time Module (`ActsAtCapacity::Cutoffs`)**
  - Timezone- and DST-aware `cutoff_at`, `cutoff_passed?`, and `earliest_available_date`.
  - Support for `"HH:MM"` strings, weekday hashes (`{ 6 => "12:00", default: "14:00" }`), and dynamic `Proc` rules.
  - Business-day skipping via `skip_closed_days` and `skip_weekends`.
- **Cross-DB Atomic Locking (`ActsAtCapacity::Locking`)**
  - Auto-detected lock adapters: `PostgresAdvisory` (`pg_advisory_xact_lock`), `SqliteImmediate` (WAL + `BEGIN IMMEDIATE` + intra-process mutex + jittered busy retries), `MysqlBucket` (row-locked `acts_at_capacity_lock_buckets`), and `Null`.
  - Canonical SHA-256 lock keys mixed with `Tenancy.lock_namespace`, deduplicated and sorted to prevent deadlocks across cascading parent/child and reschedule operations.
  - Note: Local verified concurrency stress benchmarks cover **PostgreSQL 18.7** and **SQLite 3.55.0 WAL**; the `MysqlBucket` adapter is **CI-tested against MySQL 8**.
- **Reservations, Holds & Append-Only Ledger (`ActsAtCapacity::Ledger`)**
  - `claim_capacity!`, non-bang `claim_capacity` (returns `Result`), and `claim_hold!` with configurable `hold_ttl`.
  - Post-claim lifecycle: `confirm!`, `release!`, `extend!`, `adjust_weight!`, and `reschedule!`.
  - Idempotency keys (`idempotency_key` + `IdempotencyConflictError`), owner hold replacement (`owner_key` + `replace_owner_holds: true`), and audited overrides (`force: true` + `force_reason`).
  - `ActsAtCapacity.expire_holds!` (`FOR UPDATE SKIP LOCKED` on PostgreSQL, locked batches elsewhere).
  - Append-only `LedgerEntry` journal and `capacity_ledger.reconcile(from:, to:)` drift detector.
  - After-commit callbacks: `on_threshold_reached`, `on_sold_out`, `on_hold_expired`, and `on_forced_override`.
- **Multi-Tenancy & Mountable Rails Engine**
  - `:none`, `:column` (`current_tenant`), and `:schema` (`tenant_key` / `schema_search_path`) tenancy modes.
  - Optional `ActsAtCapacity::Engine` with diagnostics dashboard, Hotwire/Turbo calendar partial (`acts_at_capacity/calendars/calendar`), and fail-closed `403 Forbidden` `authenticate_admin` default.
  - Rake tasks: `acts_at_capacity:expire_holds`, `acts_at_capacity:reconcile`, and `acts_at_capacity:diagnostics`.
- **Launch Assets, Docs & Starter Recipes**
  - Standalone interactive Guide Hub (`docs/guide/index.html`), 7-page Wiki (`docs/wiki/`), embedded agent skill (`skills/acts_at_capacity/SKILL.md`), and 4 runnable starter templates (`templates/`).

### Verified Release Metrics (`v0.1.0`)

- Unit tests: **147 runs / 825 assertions** (SQLite 3, 0 failures) · **147 runs / 824 assertions** (PostgreSQL 18.7, 0 failures, 1 SQLite-only skip)
- Concurrency stress tests: **7 scenarios / 103 assertions** (0 failures, 0 oversells, 0 deadlocks, 0 ledger drift)
- 50 threads racing for 5 slots: PostgreSQL 18.7 **~97–197ms** (latest **197.21ms**), SQLite 3.55.0 WAL **~53–70ms** (latest **69.89ms**) — exactly 5 confirmed, 45 rejected with `CapacityExceededError`
- RuboCop: **81 files inspected, 0 offenses**
- Clean-room audit: `CLEAN_ROOM_AUDIT_PASSED`
