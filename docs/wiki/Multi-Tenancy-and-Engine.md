# Multi-Tenancy & Engine

`acts_at_capacity` isolates both SQL rows **and** advisory/bucket lock namespaces across tenants, and includes an optional mountable Rails Engine with Hotwire/Turbo progressive enhancement.

## 1. Multi-Tenancy Modes

Configure `config.tenancy` in `config/initializers/acts_at_capacity.rb`:

| Mode | `tenant_id` Column | Lock Namespace | Required Config |
| --- | --- | --- | --- |
| `:none` (default) | `""` | `"default"` | None |
| `:column` | String ID from `current_tenant` | `"tenant:<id>"` | `config.current_tenant = -> { Current.tenant&.id }` |
| `:schema` | `""` | `"schema:<search_path>"` | `config.tenant_key = -> { ActiveRecord::Base.connection.schema_search_path }` (optional fallback) |

### Column Tenancy Example

```ruby
ActsAtCapacity.configure do |config|
  config.tenancy = :column
  config.current_tenant = -> { Current.account&.id }
end
```

If `tenancy` is `:column` and `current_tenant` resolves to `nil` or blank, `ActsAtCapacity::Tenancy.current_tenant_id` fails loudly with `ConfigurationError` instead of silently leaking across tenants.

### Schema Tenancy Example

```ruby
ActsAtCapacity.configure do |config|
  config.tenancy = :schema
  config.tenant_key = -> { Apartment::Tenant.current }
end
```

Even when each tenant lives in its own PostgreSQL schema, `pg_advisory_xact_lock` is **database-wide**. Mixing `tenant_key` (or `schema_search_path`) into `lock_namespace` guarantees tenant A and tenant B never contend on the same lock ID.

## 2. Optional Mountable Rails Engine

Mount the Engine inside `config/routes.rb`:

```ruby
mount ActsAtCapacity::Engine => "/capacity"
```

### Exposed Routes

| Route | Purpose |
| --- | --- |
| `GET /capacity` | Diagnostics dashboard (rules, exceptions, confirmed, active holds, expired pending, forced overrides, ledger count) |
| `GET /capacity/calendars/:holder_key` | Interactive multi-month availability calendar |
| `POST /capacity/exceptions/toggle` | Toggle a date open/closed/undo |
| `POST /capacity/rules/date` | Upsert a specific date cap rule |
| `POST /capacity/rules/weekday` | Upsert a weekday cap rule |

### Fail-Closed Authentication (Mandatory)

**All Engine routes return `403 Forbidden` by default** until you explicitly configure `config.authenticate_admin`:

```ruby
ActsAtCapacity.configure do |config|
  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.admin?
  end
end
```

## 3. Reusable Hotwire / Turbo Calendar Partial

Embed the interactive admin calendar inside your own host application views:

```erb
<%= render "acts_at_capacity/calendars/calendar",
           holder: @hub,
           month: Date.current.beginning_of_month,
           slot: @slot %>
```

The partial wraps the grid in `<turbo-frame id="aac_calendar_frame">` and progressively enhances toggles via Turbo Streams while falling back gracefully to standard HTML redirects if Hotwire is not installed.

## 4. Operational Rake Tasks

```bash
# Expire elapsed checkout holds in batches
bin/rails acts_at_capacity:expire_holds BATCH_SIZE=500

# Verify zero drift between reservations and the append-only ledger
bin/rails acts_at_capacity:reconcile \
  HOLDER_TYPE=FulfillmentHub HOLDER_ID=1 \
  FROM=2027-01-01 TO=2027-01-31

# Print table-wide health counts
bin/rails acts_at_capacity:diagnostics
```
