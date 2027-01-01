# Getting Started

This guide walks you from zero to race-condition-proof reservations in under five minutes.

## 1. Install

```bash
bundle add acts_at_capacity
bin/rails g acts_at_capacity:install && bin/rails db:migrate
```

The generator creates:

- `config/initializers/acts_at_capacity.rb`
- `db/migrate/TIMESTAMP_create_acts_at_capacity_tables.rb`

### The 5 Tables

| Table | Purpose |
| --- | --- |
| `acts_at_capacity_rules` | Weekday, specific-date, and named-window capacity caps |
| `acts_at_capacity_exceptions` | Explicit open (`available: true`) and close (`available: false`) overrides |
| `acts_at_capacity_reservations` | Active holds, confirmed reservations, released records, and expired holds |
| `acts_at_capacity_ledger_entries` | Strictly append-only journal of positive and negative weight deltas |
| `acts_at_capacity_lock_buckets` | Row-locked anchor rows used by the MySQL / Trilogy lock adapter |

All unique indexes use non-null `""` defaults for `tenant_id` and `slot`, and store `holder_id` as a `string` so integer IDs, UUIDs, ULIDs, and `:global` holders all work identically across PostgreSQL, SQLite, and MySQL.

## 2. Attach `acts_at_capacity` to a Model

```ruby
class FulfillmentHub < ApplicationRecord
  has_many :delivery_zones

  acts_at_capacity(
    time_zone: :time_zone,                   # Symbol, IANA String, or Proc
    usual_open_weekdays: [1, 2, 3, 4, 5, 6], # 0 = Sun .. 6 = Sat
    slots: %i[am pm],                        # Optional named time slots
    cutoff: "14:00",                         # String, Hash, or Proc
    min_lead_time: 2.hours,                  # ActiveSupport::Duration
    min_lead_days: 0,                        # Integer days
    skip_closed_days: true,
    skip_weekends: false,
    hold_ttl: 15.minutes,
    low_capacity_threshold: 0.8,
    modules: %i[limits calendar cutoffs ledger]
  )
end
```

### Opt-In Modules

You can enable only the subset you need via `modules:`:

| `modules:` | Capabilities Included |
| --- | --- |
| `[:limits]` | `set_weekday_cap!`, `set_date_cap!`, `set_window_cap!`, `remove_cap!`, `capacity_cap_for`, `capacity_rule_for`, `capacity_rules` |
| `[:limits, :calendar]` | Adds `capacity_calendar`, `close_date!`, `open_date!`, `toggle_date!`, `clear_date_exception!`, `capacity_exceptions` |
| `[:limits, :calendar, :cutoffs]` | Adds `cutoff_at`, `cutoff_passed?`, `earliest_available_date` |
| `[:limits, :ledger]` | Adds `claim_capacity!`, `claim_capacity`, `claim_hold!`, `capacity_ledger`, `capacity_reservations`, `capacity_ledger_entries` |
| Default (all 4) | `[:limits, :calendar, :cutoffs, :ledger]` |

### Standalone Proxy (Zero Model Changes)

```ruby
proxy = ActsAtCapacity.for(bakery_kitchen)
global = ActsAtCapacity.for(:global)

proxy.set_weekday_cap!(1..5, 40)
global.claim_capacity!(date: Date.tomorrow, weight: 1)
```

## 3. Configure Rules & Claim Capacity

```ruby
hub = FulfillmentHub.create!(name: "Central Hub", time_zone: "America/New_York")

hub.set_weekday_cap!(1..5, 50)
hub.set_date_cap!(Date.tomorrow, 20, slot: :am)
hub.close_date!(Date.new(2027, 12, 25), reason: "Holiday closure", actor: "admin:1")

# Claim immediately
reservation = hub.claim_capacity!(
  date: Date.tomorrow,
  slot: :am,
  weight: 2,
  idempotency_key: "order:1042:confirm"
)

# Or create a temporary checkout hold
hold = hub.claim_hold!(date: Date.tomorrow, slot: :am, weight: 1, ttl: 15.minutes, owner_key: "cart:77")
hold.confirm!
```

## 4. Next Steps

- Understand precedence and calendar states in [Architecture & Precedence](Architecture-and-Precedence).
- Explore locking guarantees and stress benchmarks in [Concurrency & Locking](Concurrency-and-Locking).
- Wire up multi-tenancy and the optional Engine in [Multi-Tenancy & Engine](Multi-Tenancy-and-Engine).
