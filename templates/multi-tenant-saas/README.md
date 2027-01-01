# Multi-Tenant SaaS Recipe (`:column` & `:schema`)

Two ready-to-adapt configurations for isolating both **SQL rows** and **advisory/bucket locks** across SaaS tenants:

- [`column_tenant_setup.rb`](column_tenant_setup.rb) — Shared database schema with `Current.account` row scoping (`tenancy = :column`)
- [`schema_tenant_setup.rb`](schema_tenant_setup.rb) — PostgreSQL schema-per-tenant (`tenancy = :schema`) with isolated lock namespaces

## Choosing a Mode

| Mode | Best For | `tenant_id` Stored | Lock Namespace |
| --- | --- | --- | --- |
| `:column` | Standard multi-tenant Rails apps using `Current.account` / `acts_as_tenant` | `Current.account.id.to_s` | `"tenant:<id>"` |
| `:schema` | Schema-per-tenant PostgreSQL setups (`search_path`) | `""` | `"schema:<search_path>"` |

## Safety Checklist

1. Ensure `Current.account` is set inside both web requests **and** background jobs. Note that `ActsAtCapacity.expire_holds!` sweeps **all** tenants by default unless you pass `tenant_id:` (or `holder:`) explicitly.
2. Keep PostgreSQL at `READ COMMITTED` when calling `claim_capacity!` / `claim_hold!`.
3. Configure `config.authenticate_admin` before mounting `ActsAtCapacity::Engine`.
