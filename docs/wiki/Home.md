# acts_at_capacity Wiki

> **Atomic capacity caps, calendars, cutoffs, and checkout holds for Rails — zero oversells.**

Welcome to the official documentation wiki for [`acts_at_capacity`](https://github.com/QuintinAdam/acts_at_capacity). Every page here is synced automatically from `docs/wiki/` on every push to `main`.

## Navigation

| Page | What You Will Learn |
| --- | --- |
| [Getting Started](Getting-Started) | Two-command install, schema overview, module opt-in, first rules, and first atomic claim |
| [Architecture & Precedence](Architecture-and-Precedence) | Cap rule precedence (`date > window > weekday`), 8 canonical calendar states, parent-wins hierarchy, and cutoffs |
| [Concurrency & Locking](Concurrency-and-Locking) | Cross-DB locking adapters, sorted lock ordering, checkout holds, idempotency, ledger reconciliation, and verified benchmarks |
| [Multi-Tenancy & Engine](Multi-Tenancy-and-Engine) | `:none` / `:column` / `:schema` tenancy, fail-closed Engine authentication, Hotwire calendar partial, and Rake tasks |
| [Agent Integration Guide](Agent-Integration-Guide) | Using the embedded `skills/acts_at_capacity/SKILL.md` with coding agents and maintaining strict invariants |

## At a Glance

- **Runtime dependencies:** Only `activemodel`, `activerecord`, `activesupport`, and `railties` (`>= 7.1`).
- **Ruby compatibility:** `>= 3.2.0` (CI matrix: `3.2`, `3.3`, `3.4`).
- **Rails compatibility:** `>= 7.1` (CI matrix: `7.1`, `7.2`, `8.0`, `8.1`).
- **Database adapters:** PostgreSQL (`pg_advisory_xact_lock`), SQLite 3 WAL (`BEGIN IMMEDIATE`), MySQL 8 / Trilogy (`acts_at_capacity_lock_buckets`).
- **Verified hardening results:** `174 runs / 957 assertions` (SQLite 3), `174 runs / 956 assertions` (PostgreSQL 18.7), `10 scenarios / 135 assertions` concurrency stress suite (`0` oversells, `0` deadlocks, `0` drift), RuboCop `82 files inspected, 0 offenses`, `CLEAN_ROOM_AUDIT_PASSED`.
- **Interactive Guide Hub:** [quintinadam.github.io/acts_at_capacity/guide/](https://quintinadam.github.io/acts_at_capacity/guide/)
