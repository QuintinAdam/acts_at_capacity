---
name: acts_at_capacity
description: Integrate and operate the acts_at_capacity Rails gem for daily/slot capacity caps, availability calendars, hierarchical parent-wins exceptions, timezone-aware cutoffs/lead times, and race-condition-proof atomic reservations with holds and an append-only ledger.
---

# `acts_at_capacity` Integration Guide

Use this skill when adding, configuring, debugging, or extending `acts_at_capacity` in a Ruby on Rails application.

## 1. Two-Command Install

```bash
bundle add acts_at_capacity
bin/rails g acts_at_capacity:install && bin/rails db:migrate
```

This creates:
- `config/initializers/acts_at_capacity.rb`
- `db/migrate/TIMESTAMP_create_acts_at_capacity_tables.rb` (5 tables: `acts_at_capacity_rules`, `acts_at_capacity_exceptions`, `acts_at_capacity_reservations`, `acts_at_capacity_ledger_entries`, `acts_at_capacity_lock_buckets`)

## 2. Attaching to a Model or Standalone Holder

### ActiveRecord Macro

```ruby
class Hub < ApplicationRecord
  acts_at_capacity(
    time_zone: :time_zone,                   # Symbol, IANA String, or Proc
    usual_open_weekdays: [1, 2, 3, 4, 5, 6], # 0 = Sunday .. 6 = Saturday
    slots: %i[am pm],                        # Optional named slots (Array or Proc)
    cutoff: "14:00",                         # String "HH:MM", Hash { 6 => "12:00", default: "14:00" }, or Proc
    min_lead_time: nil,                      # Duration, e.g., 4.hours
    min_lead_days: 0,                        # Integer calendar/business days
    skip_closed_days: true,
    skip_weekends: false,
    hold_ttl: 15.minutes,
    low_capacity_threshold: 0.8,
    modules: %i[limits calendar cutoffs ledger]
  )
end

class Zone < ApplicationRecord
  belongs_to :hub

  acts_at_capacity(
    parent: :hub,             # Symbol association or Proc returning parent holder
    cascade_to_parent: true,  # Atomically checks & claims parent cap under sorted locks
    extra_lead_time: 2.hours, # Added on top of parent's min_lead_time
    extra_lead_days: 1        # Added on top of parent's min_lead_days
  )
end
```

### Standalone Proxy (No Model Change Required)

```ruby
holder = ActsAtCapacity.for(warehouse)
global = ActsAtCapacity.for(:global)

holder.set_weekday_cap!(1..5, 40)
global.claim_capacity!(date: Date.tomorrow, weight: 1)
```

## 3. Module Selection

Opt into only the modules you need via `modules:`:

| `modules:` | Included Capabilities |
|---|---|
| `[:limits]` | Cap rules (`set_weekday_cap!`, `set_date_cap!`, `set_window_cap!`, `remove_cap!`), precedence resolution, `capacity_cap_for`, `capacity_rule_for`, `capacity_rules` |
| `[:limits, :calendar]` | Adds batch-loaded `capacity_calendar`, `close_date!`, `open_date!`, `toggle_date!`, `clear_date_exception!`, `capacity_exceptions` |
| `[:limits, :calendar, :cutoffs]` | Adds timezone-aware `cutoff_at`, `cutoff_passed?`, `earliest_available_date` |
| `[:limits, :ledger]` | Adds atomic `claim_capacity!`, `claim_capacity`, `claim_hold!`, `capacity_ledger`, `capacity_reservations`, `capacity_ledger_entries` |
| Default (all 4) | `[:limits, :calendar, :cutoffs, :ledger]` |

## 4. Cap Precedence Rules (Highest to Lowest)

1. **Date rule** (`rule_kind: "date"` matching `date` and `slot`)
2. **Window rule** (`rule_kind: "window"` covering `date` and matching `slot`; highest `priority` wins, ties break by narrowest span, then most recently created)
3. **Weekday rule** (`rule_kind: "weekday"` matching `date.wday` and `slot`)
4. **Unlimited** (`nil` when no rule matches)

A cap of **`0`** explicitly closes the date or slot (`:closed`). Claiming a named slot enforces **both** the slot cap (if configured) and the whole-day cap (`slot: ""`, if configured) under a single sorted lock set.

## 5. Calendar States & Hierarchy (Parent Always Wins)

Canonical `Day#state` values evaluated in strict order:
1. `:past` — `date < today` in holder's time zone
2. `:parent_closed` — parent holder is closed on that date (child can **never** reopen a parent-closed day)
3. `:closed` — explicit `available: false` exception or `cap == 0`
4. `:usual_closed` — weekday excluded from `usual_open_weekdays` with no explicit opening exception
5. `:cutoff_passed` — `now >= cutoff_at` or inside minimum lead time
6. `:full` — `cap > 0 && remaining == 0` (`over?` is `true` if `used > cap`, with `overflow == used - cap`)
7. `:opened` — explicit `available: true` exception overriding a `usual_closed` weekday
8. `:open` — bookable and within capacity

## 6. Atomic Claiming, Holds, Idempotency & Ledger

```ruby
# Immediate claim (raises typed ActsAtCapacity::Error subclass on failure)
reservation = hub.claim_capacity!(
  date: Date.tomorrow,
  slot: :pm,
  weight: 3,
  reservable: order,
  idempotency_key: "order:#{order.id}:confirm",
  owner_key: "user:#{current_user.id}",
  actor: current_user
)

# Non-bang claim returning a Result object
result = hub.claim_capacity(date: Date.tomorrow, weight: 2)
if result.success?
  result.reservation
else
  result.reason # :capacity_exceeded, :day_closed, :parent_closed, :cutoff_passed, ...
end

# Checkout hold with TTL
hold = hub.claim_hold!(date: Date.tomorrow, slot: :am, weight: 1, ttl: 15.minutes, owner_key: "user:#{user.id}")
hold.confirm!(reservable: order)
hold.extend!(ttl: 10.minutes)
hold.release!(reason: "cart_abandoned")

# Post-claim lifecycle (locked + journaled)
reservation.adjust_weight!(new_weight: 2, actor: admin, reason: "Updated count")
reservation.reschedule!(to_date: Date.tomorrow + 2, to_slot: :pm, actor: user)

# Audited admin override
hub.claim_capacity!(date: Date.tomorrow, weight: 2, force: true, force_reason: "VIP replacement", actor: admin)

# Periodic hold expiry & reconciliation
ActsAtCapacity.expire_holds!(batch_size: 500)
hub.capacity_ledger.reconcile(from: 30.days.ago.to_date, to: Date.current)
```

Rake tasks:
- `bin/rails acts_at_capacity:expire_holds` (`BATCH_SIZE=500`)
- `bin/rails acts_at_capacity:reconcile` (`HOLDER_TYPE=Hub HOLDER_ID=1 FROM=2027-01-01 TO=2027-01-31`)
- `bin/rails acts_at_capacity:diagnostics`

## 7. Multi-Tenancy

Set in `config/initializers/acts_at_capacity.rb`:
- `:none` (default) — single-tenant, `tenant_id = ""`, lock namespace `"default"`.
- `:column` — shared schema; configure `config.current_tenant = -> { Current.tenant&.id }`. Must resolve to non-nil inside scoped calls.
- `:schema` — schema-per-tenant (e.g., PostgreSQL `search_path`); `tenant_id = ""`, configure `config.tenant_key = -> { current_schema }`.

## 8. Optional Mountable Engine & Authentication

```ruby
# config/routes.rb
mount ActsAtCapacity::Engine => "/capacity"
```

**Authentication is fail-closed (`403 Forbidden`) by default.** Always configure `config.authenticate_admin` before mounting:

```ruby
ActsAtCapacity.configure do |config|
  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.admin?
  end
end
```

Reusable partial for host admin pages:

```erb
<%= render "acts_at_capacity/calendars/calendar", holder: @hub, month: Date.current.beginning_of_month, slot: @slot %>
```

The partial wraps its grid in `<turbo-frame id="aac_calendar_frame">` and progressively enhances with Turbo Streams while still working via standard HTML redirects when Hotwire is absent.

## 9. Common Pitfalls

1. **Wrapping claims in `REPEATABLE READ` on PostgreSQL:** `pg_advisory_xact_lock` relies on `READ COMMITTED` (PG default) so post-lock reads see freshly committed rows.
2. **Expecting `has_many ..., as: :holder`:** `holder_id` is stored as a `string` for cross-DB UUID/ULID/global compatibility. Always use `capacity_rules`, `capacity_exceptions`, `capacity_reservations`, and `capacity_ledger_entries`.
3. **Mutating `LedgerEntry` records:** `acts_at_capacity_ledger_entries` is strictly append-only (`readonly? == true`, no `updated_at`). Always use `adjust_weight!` / `reschedule!` / `release!` on the `Reservation`.
4. **Passing `force: true` without `force_reason`:** When `require_force_reason` is `true` (default), omitting `force_reason` raises `ActsAtCapacity::ForceReasonRequiredError`.
5. **Forgetting `authenticate_admin` when mounting the Engine:** All Engine routes return `403 Forbidden` until configured.
6. **Storing `nil` for `slot` or `tenant_id` in raw SQL:** Unique indexes rely on non-null `""` defaults across PostgreSQL, SQLite, and MySQL. Use `ActsAtCapacity::Scope.normalize_slot` / `Tenancy.normalize_id` if writing custom SQL.
