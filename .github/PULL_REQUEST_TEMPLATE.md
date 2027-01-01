## Summary

<!-- Briefly describe what changed and why. -->

## Type of Change

- [ ] Bug fix
- [ ] Feature / API enhancement
- [ ] Locking / concurrency / database adapter change
- [ ] Engine UI / Hotwire partial update
- [ ] Documentation / Wiki / Guide / Template update
- [ ] CI / security / release workflow update

## Safety & Architecture Checklist

- [ ] No extra runtime gem dependencies added beyond `activemodel`, `activerecord`, `activesupport`, `railties`
- [ ] Multi-scope / cascading operations route through `ActsAtCapacity::Locking.with_locks` in sorted canonical order
- [ ] `acts_at_capacity_ledger_entries` remains strictly append-only (compensating deltas only)
- [ ] Engine routes preserve fail-closed `authenticate_admin` (`403 Forbidden` default)
- [ ] Non-null `""` normalization preserved for `tenant_id` and `slot`
- [ ] Clean-room generic domain vocabulary used across code, tests, docs, and templates

## Verification

- [ ] `bundle exec rake test` passed (SQLite 3)
- [ ] PostgreSQL / MySQL tests run if touching queries, schema, or locking
- [ ] `bundle exec rake test:stress` passed (if touching locking, ledger, or expiry sweep)
- [ ] `bundle exec rubocop` passed (`0` offenses)
- [ ] `./script/clean_room_audit.sh` printed `CLEAN_ROOM_AUDIT_PASSED`
- [ ] Updated `README.md` / `docs/wiki/` / `skills/acts_at_capacity/SKILL.md` (if public API changed)
- [ ] Screenshots attached (for Engine UI changes)
