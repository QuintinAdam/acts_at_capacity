# Contributing to `acts_at_capacity`

Thank you for helping make atomic capacity management safer and simpler for Rails teams. Whether you are fixing a subtle DST cutoff edge case, extending database adapter coverage, or sharpening a recipe template, contributions are welcome.

## Development Setup

### Prerequisites

- Ruby `>= 3.2.0` (tested on `3.2`, `3.3`, and `3.4`)
- Bundler
- SQLite 3 (works out of the box for local development)
- Optional: PostgreSQL 17+ / 18+ (for `pg_advisory_xact_lock` and concurrency stress tests)
- Optional: MySQL 8+ (for `MysqlBucket` row-lock testing; also covered in CI)

### Installing Dependencies

```bash
git clone https://github.com/QuintinAdam/acts_at_capacity.git
cd acts_at_capacity
bundle install
```

## Running the Test Suite

### Unit Tests (SQLite 3 default)

```bash
bundle exec rake test
```

### Unit Tests (PostgreSQL)

```bash
DB=postgresql PG_DATABASE=acts_at_capacity_test PG_HOST=127.0.0.1 bundle exec rake test
```

### Unit Tests (MySQL 8)

```bash
DB=mysql2 MYSQL_DATABASE=acts_at_capacity_test MYSQL_HOST=127.0.0.1 MYSQL_USER=root bundle exec rake test
```

### Concurrency Stress Suite

The stress suite spawns competing threads racing for scarce slots, verifies zero oversells, zero deadlocks, and zero ledger drift:

```bash
# SQLite 3 WAL mode
bundle exec rake test:stress

# PostgreSQL
DB=postgresql PG_DATABASE=acts_at_capacity_test PG_HOST=127.0.0.1 bundle exec rake test:stress
```

### Linting & Clean-Room Audit

Every pull request must pass both RuboCop and the clean-room audit with zero violations:

```bash
bundle exec rubocop
./script/clean_room_audit.sh
```

## Architectural Conventions

1. **Zero-dependency core:** Only rely on `activemodel`, `activerecord`, `activesupport`, and `railties` (`>= 7.1`). Do not add runtime gem dependencies without discussing in an issue first.
2. **Database portability:** Unique indexes use non-null `""` defaults for `tenant_id` and `slot` (never SQL `NULL`). Holder IDs are stored as `string` columns to support integer, UUID, ULID, and `:global` holders uniformly.
3. **Deadlock-free lock ordering:** Any multi-scope or cascading operation must pass all `[scope, date]` targets through `ActsAtCapacity::Locking.with_locks`, which deduplicates and sorts canonical keys before acquisition.
4. **After-commit callbacks:** Always enqueue lifecycle notifications via `ActsAtCapacity::Callbacks.record` inside a lock block so rolled-back transactions never fire phantom alerts.
5. **Fail-closed Engine routes:** Never weaken `authenticate_admin` defaults or bypass CSRF protection in Engine controllers.
6. **Clean-room generic domains:** All examples, tests, docs, wiki pages, and templates must use generic scheduling domains (`FulfillmentHub`, `BakeryKitchen`, `ClinicRoom`, `DeliveryZone`, `RentalFleet`). Run `./script/clean_room_audit.sh` to verify.
7. **Immutable ledger entries:** Never add update or delete paths to `ActsAtCapacity::LedgerEntry`. Model changes as compensating delta rows (`released`, `expired`, `adjusted`, `rescheduled_out`, `rescheduled_in`).

## Submitting a Pull Request

1. Fork the repository and create a branch from `main`.
2. Add focused Minitest unit tests (and a stress scenario if touching locking or ledger code).
3. Run:
   ```bash
   bundle exec rake test
   bundle exec rake test:stress
   bundle exec rubocop
   ./script/clean_room_audit.sh
   ```
4. If you changed public APIs, configuration options, or workflows, update `README.md`, `docs/wiki/`, and `skills/acts_at_capacity/SKILL.md` in the same PR.
5. Fill out the pull request template checklist.

## Code of Conduct

All contributors are expected to uphold our [Contributor Covenant Code of Conduct](CODE_OF_CONDUCT.md).
