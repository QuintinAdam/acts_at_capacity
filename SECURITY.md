# Security Policy

## Security Model

`acts_at_capacity` is a Rails engine and ActiveRecord library designed with explicit security defaults:

- **Fail-closed Engine authentication:** Mounted routes return `403 Forbidden` by default until `config.authenticate_admin` is explicitly configured by the host application.
- **Zero dynamic SQL interpolation:** Scopes, rules, exceptions, reservations, and ledger queries use parameterized ActiveRecord relations and canonical non-null string keys (`tenant_id`, `slot`).
- **Append-only audit trail:** `acts_at_capacity_ledger_entries` enforces `readonly?` semantics and omits `updated_at`, preserving tamper-evident history of claims, holds, releases, expirations, adjustments, reschedules, and forced overrides.
- **Required override justification:** `config.require_force_reason` defaults to `true`, raising `ActsAtCapacity::ForceReasonRequiredError` if `force: true` is invoked without a non-blank `force_reason`.
- **Cross-tenant lock isolation:** `ActsAtCapacity::Tenancy.lock_namespace` mixes the tenant identifier (or schema `search_path`) into canonical lock keys so tenants never collide on advisory or bucket locks.
- **Release supply chain:** Gem releases are published via RubyGems Trusted Publishing (OIDC) with `rubygems_mfa_required = "true"` set in the gemspec.

## Supported Versions

| Version | Supported |
| --- | --- |
| `0.1.x` | Yes |
| `< 0.1.0` | No |

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities.

Instead, report privately through **GitHub Security Advisories** (*Security → Advisories → Report a vulnerability*) on this repository. Include:

1. A clear description of the vulnerability and its potential impact (e.g., tenant boundary bypass, lock contention/oversell, Engine auth bypass, SQL injection).
2. Minimal reproduction steps, including Ruby version, Rails version, and database adapter (PostgreSQL, SQLite, or MySQL).
3. Any relevant configuration (`tenancy`, `lock_adapter`, `authenticate_admin`, isolation level).

We will acknowledge reports as promptly as possible and coordinate a fix and advisory before public disclosure.
