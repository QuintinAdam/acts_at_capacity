# `acts_at_capacity` — Phase 0 RFC, Architecture & API Design

> **Status:** Draft — awaiting sign-off before Phase 1 parallel build sessions begin.
> **License:** MIT
> **Target Compatibility:** Ruby `>= 3.2` (CI matrix: 3.2, 3.3, 3.4) · Rails 7.1, 7.2, 8.x · PostgreSQL, SQLite 3, MySQL 8+

---

## 1. Overview, Goals & Clean-Room Boundary

`acts_at_capacity` is a modular, production-grade Ruby gem and optional mountable Rails Engine for managing daily and time-slot capacity caps, service/delivery calendars, hierarchical exceptions, timezone-aware cutoff and lead-time rules, and race-condition-proof atomic reservations.

It fits any Rails application that accepts finite real-world bookings or orders: local boutiques, bakeries, meal-prep kitchens, catering operators, local delivery fleets, clinics, salons, equipment rentals, workshops, and fulfillment hubs.

### Design Principles
- **Two-command adoption:** `bundle add acts_at_capacity && bin/rails g acts_at_capacity:install && bin/rails db:migrate`.
- **Zero-dependency core:** Runtime dependencies are limited to `activesupport`, `activerecord`, `activemodel`, and `railties`. Optional Hotwire UI progressively enhances when `turbo-rails` / `stimulus-rails` are present. Zero hard dependency on any money gem, multi-tenancy gem (`acts_as_tenant`, `apartment`), or payment gateway.
- **Modular opt-in architecture:** Adopt the full suite via `acts_at_capacity`, or opt into specific modules (`modules: %i[limits ledger]`) without carrying unused behavior.
- **Correct under concurrency:** Every claim, hold, reschedule, and weight adjustment is serialized per canonical lock scope across PostgreSQL, SQLite, and MySQL so simultaneous checkouts can never oversell the final unit.
- **100% clean-room vocabulary:** All models, tables, errors, methods, docs, and tests use domain-agnostic terms: `holder`, `reservable`, `date`, `slot`, `weight`, `cap`, `window`, `exception`, `reservation`, `ledger_entry`, `cutoff`, and `lead_time`. No domain-specific or reference-repository identifiers appear anywhere in the gem. An automated clean-room audit runs in Phase 2B.

### Verified Local Environment
- Ruby `4.0.1` (`arm64-darwin23`) · Bundler `4.0.12`
- PostgreSQL `18` running and accepting connections (`/tmp:5432`)
- SQLite `3` available (`/usr/bin/sqlite3`)
- `ffmpeg` available for Phase 3 promo media (`/opt/homebrew/bin/ffmpeg`)
- MySQL is not installed locally; the `MysqlBucket` adapter will be implemented cleanly, unit-tested against simulated locking SQL, and exercised against a real MySQL service container in GitHub Actions CI.

---

## 2. Modular Architecture & File Layout

```text
acts_at_capacity/
├── acts_at_capacity.gemspec
├── Gemfile
├── lib/
│   ├── acts_at_capacity.rb                # Entry point, configure, global helpers (for, expire_holds!)
│   └── acts_at_capacity/
│       ├── version.rb
│       ├── configuration.rb               # Global config & hook registry
│       ├── errors.rb                      # Typed error hierarchy
│       ├── tenancy.rb                     # :none | :column | :schema resolution & lock namespacing
│       ├── scope.rb                       # Normalized holder/tenant/date/slot value object
│       ├── callbacks.rb                   # After-commit event dispatcher & pricing hook bridge
│       ├── model.rb                       # ActiveRecord concern & `acts_at_capacity` macro
│       ├── models/
│       │   ├── application_record.rb
│       │   ├── rule.rb                    # acts_at_capacity_rules
│       │   ├── exception.rb               # acts_at_capacity_exceptions
│       │   ├── reservation.rb             # acts_at_capacity_reservations
│       │   ├── ledger_entry.rb            # acts_at_capacity_ledger_entries (append-only)
│       │   └── lock_bucket.rb             # acts_at_capacity_lock_buckets (MySQL row-lock)
│       ├── limits/                        # Module 1: Core Limits & Slots
│       │   ├── resolver.rb                # Precedence engine (date > window > weekday > unlimited)
│       │   ├── rule_set.rb                # Batch-loaded rule cache with post-lock invalidation
│       │   └── manager.rb                 # set_weekday_cap!, set_date_cap!, set_window_cap!, remove_cap!
│       ├── calendar/                      # Module 2: Calendar & Hierarchical Exceptions
│       │   ├── day.rb                     # Typed Day value object (Data.define)
│       │   ├── grid.rb                    # Batch-loaded O(1)-query availability grid
│       │   └── exceptions.rb              # close_date!, open_date!, toggle_date!, clear_date_exception!
│       ├── cutoffs/                       # Module 3: Cutoffs & Lead Times
│       │   ├── policy.rb                  # Timezone-aware cutoffs, weekday overrides, lead times
│       │   └── business_days.rb           # skip_closed_days / skip_weekends / skip_holidays math
│       ├── locking/                       # Concurrency adapters
│       │   ├── base.rb                    # Canonical key sorting & deadlock prevention
│       │   ├── postgres_advisory.rb       # pg_advisory_xact_lock + optional SET LOCAL lock_timeout
│       │   ├── sqlite_immediate.rb        # BEGIN IMMEDIATE + bounded jittered retry
│       │   └── mysql_bucket.rb            # Lock-bucket SELECT ... FOR UPDATE + locking reads
│       ├── ledger/                        # Module 4: Atomic Claiming, Holds & Ledger
│       │   ├── result.rb                  # Non-bang claim result object
│       │   ├── claimer.rb                 # claim!, claim_hold!, idempotency, owner-aware holds
│       │   ├── operations.rb              # confirm!, release!, extend!, adjust_weight!, reschedule!
│       │   ├── expiry_sweep.rb            # expire_holds! batch sweep + after-commit callbacks
│       │   └── journal.rb                 # Append-only entries, reconcile, usage_at
│       ├── engine.rb                      # Optional mountable Rails Engine
│       └── railtie.rb                     # ActiveRecord/Generator hooks & rake tasks
├── app/
│   ├── controllers/acts_at_capacity/      # Calendars, rules, exceptions, diagnostics
│   ├── helpers/acts_at_capacity/
│   └── views/acts_at_capacity/            # Optional Hotwire/Turbo partials & diagnostics UI
├── config/routes.rb
├── lib/generators/acts_at_capacity/
│   └── install/                           # Migration + initializer generator
├── lib/tasks/acts_at_capacity.rake        # expire_holds, reconcile, diagnostics
├── skills/acts_at_capacity/SKILL.md       # Agent skill for consumers adopting the gem
├── docs/                                  # PLAN.md, hero/OG assets, wiki/, promo/
├── templates/                             # Starter recipes (Phase 3C)
└── spec/                                  # Unit, integration, engine & PG/SQLite stress specs
```

### Module Dependency Graph
```text
Configuration, Errors, Tenancy, Scope
          │
          ▼
       Limits ────────────┐
          │               │
          ▼               ▼
       Cutoffs         Locking
          │               │
          ▼               ▼
      Calendar ◄────►  Ledger ──► Callbacks / Pricing Hook
          │               │
          └───────┬───────┘
                  ▼
       Model Macro & Standalone API
                  │
                  ▼
       Optional Engine / Hotwire UI
```

Each module can be adopted independently via `modules:`:
- `[:limits]` — cap rules, precedence resolution, and slot configuration only.
- `[:limits, :calendar]` — adds availability grid and hierarchical exceptions.
- `[:limits, :calendar, :cutoffs]` — adds timezone-aware cutoffs and lead-time checks.
- `[:limits, :ledger]` — adds atomic claims, holds, and ledger without calendar UI/exceptions.
- Default: `[:limits, :calendar, :cutoffs, :ledger]` (all four).

### Typed Error Hierarchy (`ActsAtCapacity::Errors`)
All errors inherit from `ActsAtCapacity::Error < StandardError` and carry structured context (`holder`, `date`, `slot`, `cap`, `used`, `remaining`, `requested_weight`, etc.):

| Error Class | When Raised |
|---|---|
| `ActsAtCapacity::Error` | Base class for all gem errors |
| `ActsAtCapacity::CapacityExceededError` | Remaining capacity `< weight` (includes slot vs. day scope) |
| `ActsAtCapacity::DayClosedError` | Date/slot is closed (`cap == 0`, explicit closure, or usual closed weekday) |
| `ActsAtCapacity::ParentClosedError` | Parent holder is closed on the requested date/slot (child cannot override) |
| `ActsAtCapacity::CutoffPassedError` | Same-day cutoff or minimum lead time has elapsed |
| `ActsAtCapacity::IdempotencyConflictError` | Same `idempotency_key` reused with mismatched parameters |
| `ActsAtCapacity::HoldExpiredError` | Attempted `confirm!` or `extend!` on an already-expired hold |
| `ActsAtCapacity::InvalidStateError` | Illegal reservation state transition (e.g., `confirm!` on released reservation) |
| `ActsAtCapacity::InvalidWeightError` | Weight is `<= 0` or non-integer |
| `ActsAtCapacity::LockTimeoutError` | Lock acquisition exceeded `lock_timeout` or SQLite retry budget |
| `ActsAtCapacity::ForceReasonRequiredError` | `force: true` called without a reason when `require_force_reason` is enabled |

---

## 3. Exact `acts_at_capacity` DSL & Public API

### 3.1 Model Macro (`ActsAtCapacity::Model`)

```ruby
class Location < ApplicationRecord
  acts_at_capacity(
    time_zone: :time_zone,                          # Symbol (method/column), String (IANA), or Proc
    usual_open_weekdays: [1, 2, 3, 4, 5, 6],        # 0 = Sunday .. 6 = Saturday
    slots: %i[am pm],                               # Optional named time-window/slot list (or Proc)
    cutoff: "14:00",                                # String "HH:MM", Hash { 6 => "12:00", default: "14:00" }, or Proc
    min_lead_time: nil,                             # ActiveSupport::Duration (e.g., 4.hours)
    min_lead_days: 0,                               # Integer calendar/business days
    skip_closed_days: true,                         # Skip closed dates when advancing lead-time days
    skip_weekends: false,                           # Skip Sat/Sun when advancing lead-time days
    hold_ttl: 15.minutes,                           # Default TTL for claim_hold!
    low_capacity_threshold: 0.8,                    # Float ratio (0.0..1.0) or Integer remaining count
    modules: %i[limits calendar cutoffs ledger]     # Opt-in module selection
  )
end

class Zone < ApplicationRecord
  belongs_to :location

  acts_at_capacity(
    parent: :location,                              # Symbol association or Proc returning parent holder
    cascade_to_parent: true,                        # Atomically check & claim parent cap on claim!/claim_hold!
    extra_lead_time: 2.hours,                       # Added on top of parent's min_lead_time
    extra_lead_days: 1                              # Added on top of parent's min_lead_days
  )
end
```

### 3.2 Standalone Holder API (No Model Modification Required)

```ruby
# Attach to any ActiveRecord model or plain global key
holder = ActsAtCapacity.for(kitchen)
global = ActsAtCapacity.for(:global)

holder.set_weekday_cap!(1..5, 40)
global.claim_capacity!(date: Date.tomorrow, weight: 1)
```

### 3.3 Limits API (`ActsAtCapacity::Limits`)

**Precedence order (highest to lowest):**
1. **Specific Date Cap** (`rule_kind: "date"`, matching `date` and `slot`)
2. **Named Window Cap** (`rule_kind: "window"`, covering `date`, matching `slot` — highest `priority` wins; ties break by narrowest span `(ends_on - starts_on)`, then most recently created)
3. **Weekday Default Cap** (`rule_kind: "weekday"`, matching `date.wday` and `slot`)
4. **Unlimited** (`nil` — no rule matched)

A cap of **`0`** explicitly closes the date or slot. When a slot cap is claimed, the engine enforces **both** the slot cap (if set) and the whole-day cap (`slot: ""`, if set) under a single ordered lock set.

```ruby
location.set_weekday_cap!(1..5, 50)                                  # Mon-Fri cap = 50
location.set_weekday_cap!(0, 0)                                      # Sun closed (cap = 0)
location.set_weekday_cap!(1..5, 20, slot: :am)                       # AM slot cap = 20
location.set_date_cap!(Date.new(2027, 2, 14), 120)                   # Specific date override
location.set_date_cap!(Date.new(2027, 12, 25), 0)                    # Explicit closure via cap = 0
location.set_window_cap!(
  name: "peak_week",
  starts_on: Date.new(2027, 2, 8),
  ends_on: Date.new(2027, 2, 14),
  cap: 90,
  priority: 10,
  slot: nil
)
location.remove_cap!(date: Date.new(2027, 2, 14))                    # Or weekday:, window:, slot:

location.capacity_cap_for(date, slot: nil)                           # => Integer or nil
location.capacity_rule_for(date, slot: nil)                          # => ActsAtCapacity::Rule or nil
```

### 3.4 Calendar & Hierarchical Exceptions API (`ActsAtCapacity::Calendar`)

Batch-loads rules, exceptions, and aggregated usage for the requested range in **O(1) queries** (zero N+1 even across a 13-month lookahead).

```ruby
calendar = location.capacity_calendar(
  from: Date.current,
  to: 3.months.from_now.to_date,
  slot: nil,
  now: Time.current
)

calendar.days              # => Array<ActsAtCapacity::Calendar::Day>
calendar.day(date)         # => ActsAtCapacity::Calendar::Day
calendar.months            # => Array<Date> (first of each month covered)
calendar.changes           # => Days with explicit exceptions, soonest first
calendar.over_days         # => Days where used > cap
calendar.any_bookable?     # => Boolean
```

#### `ActsAtCapacity::Calendar::Day` (`Data.define`)
| Field / Method | Type | Description |
|---|---|---|
| `date` | `Date` | Calendar date in holder's time zone |
| `slot` | `Symbol, nil` | `nil` for whole-day view, or slot name |
| `state` | `Symbol` | Canonical state (one of the 8 states below) |
| `cap` | `Integer, nil` | Effective cap (`nil` = unlimited, `0` = closed) |
| `used` | `Integer` | `confirmed + active held` (excluding expired holds) |
| `held` | `Integer` | Active unexpired holds |
| `confirmed` | `Integer` | Confirmed reservations |
| `remaining` | `Integer, nil` | `[cap - used, 0].max` when limited, `nil` when unlimited |
| `bookable?` | `Boolean` | `true` only for `:open` and `:opened` |
| `over?` | `Boolean` | `!cap.nil? && used > cap` |
| `overflow` | `Integer` | `cap.nil? ? 0 : [used - cap, 0].max` |
| `utilization_ratio` | `Float, nil` | `used.to_f / cap` when `cap.to_i.positive?`, else `nil` |
| `exception` | `Exception, nil` | Explicit exception record affecting this day/slot |
| `toggle_action` | `Symbol, nil` | Next UI click action: `:close`, `:open`, `:undo`, or `nil` |
| `cutoff_at` | `Time, nil` | Computed cutoff timestamp in holder's time zone |
| `pricing` | `Object, nil` | Output from pluggable `pricing_resolver` hook |
| `parent_day` | `Day, nil` | Parent holder's resolved `Day` when hierarchical |

#### Canonical 8 `Day#state` Values (Evaluated in Strict Order)
1. `:past` — `date < today` (in holder's time zone)
2. `:parent_closed` — parent holder is closed on `date` (`:closed`, `:usual_closed`, or `:parent_closed`) or `parent_day.cap == 0`. **Strict parent-wins rule:** a child can close or tighten a day the parent has open, but can **never** open a day the parent closed.
3. `:closed` — explicit closure exception (`available: false`) **or** effective `cap == 0`. Distinguishes intentional closure from selling out (`cap > 0 && remaining == 0`).
4. `:usual_closed` — weekday is not in `usual_open_weekdays` and no explicit `available: true` exception exists.
5. `:cutoff_passed` — `now >= cutoff_at` or `date` falls inside minimum lead time (checked after closures so closed days always report why they are closed).
6. `:full` — `cap > 0 && remaining == 0` (note: if `used > cap`, state remains `:full` and `day.over? == true` with `day.overflow == used - cap`).
7. `:opened` — explicit opening exception (`available: true`) overriding a `usual_closed` weekday (or an exception opening a non-parent-closed day).
8. `:open` — available and within capacity.

#### Exception Mutators
```ruby
location.close_date!(date, slot: nil, reason: "Holiday", actor: current_user)
location.open_date!(date, slot: nil, reason: "Extra shift", actor: current_user)
location.toggle_date!(date, slot: nil, actor: current_user)   # Executes day.toggle_action (:close / :open / :undo)
location.clear_date_exception!(date, slot: nil)
```

### 3.5 Cutoffs & Lead Times API (`ActsAtCapacity::Cutoffs`)

```ruby
location.cutoff_at(date, slot: nil)                        # => Time (in holder's time_zone) or nil
location.cutoff_passed?(date, slot: nil, now: Time.current) # => Boolean
location.earliest_available_date(from: nil, slot: nil, now: Time.current) # => Date or nil
```

Semantics:
- All comparisons convert `now` into the holder's IANA time zone.
- Same-day cutoff (e.g., `"14:00"`): booking for `date` is rejected once `now_local >= cutoff_at(date)`.
- `min_lead_time` (duration): rejects any `date` whose target time is `< now + min_lead_time (+ child.extra_lead_time)`.
- `min_lead_days` (integer): advances from `today` by `N (+ child.extra_lead_days)` days, optionally skipping closed dates (`skip_closed_days`), weekends (`skip_weekends`), and explicit closure exceptions (`skip_holidays` / closed days).
- Child holders inherit parent cutoffs/lead times and add `extra_lead_time` / `extra_lead_days`; the stricter cutoff always wins.

### 3.6 Atomic Claiming, Holds & Ledger API (`ActsAtCapacity::Ledger`)

```ruby
# Immediate atomic claim (raises typed error on failure)
reservation = location.claim_capacity!(
  date: Date.tomorrow,
  slot: :pm,
  weight: 5,
  reservable: order,
  idempotency_key: "order:#{order.id}:confirm",
  owner_key: "customer:#{customer.id}",
  actor: current_user,
  metadata: { source: "checkout" }
)

# Non-bang variant returning ActsAtCapacity::Ledger::Result
result = location.claim_capacity(date: Date.tomorrow, weight: 2)
result.success?      # => true / false
result.reservation   # => Reservation or nil
result.error         # => ActsAtCapacity::Error instance or nil
result.reason        # => Symbol (:capacity_exceeded, :day_closed, :parent_closed, :cutoff_passed, ...)

# Audited admin override (skips cap/closed/cutoff checks; recorded in ledger with forced: true)
location.claim_capacity!(
  date: Date.tomorrow,
  weight: 2,
  force: true,
  force_reason: "VIP replacement order",
  actor: admin
)

# Temporary checkout hold with TTL
hold = location.claim_hold!(
  date: Date.tomorrow,
  slot: :am,
  weight: 1,
  ttl: 15.minutes,
  owner_key: "user:#{current_user.id}",
  idempotency_key: "cart:#{cart.id}:hold"
)
hold.confirm!(reservable: order)                           # Transitions :held -> :confirmed
hold.release!(reason: "cart_abandoned")                    # Transitions :held -> :released
hold.extend!(ttl: 10.minutes)                              # Extends expires_at atomically

# Post-claim lifecycle mutations (all locked & journaled)
reservation.adjust_weight!(new_weight: 3, actor: admin, reason: "Updated guest count")
reservation.reschedule!(to_date: Date.tomorrow + 2, to_slot: :pm, actor: customer)

# Expiry sweep (safe to run concurrently across multiple workers)
ActsAtCapacity.expire_holds!(batch_size: 500)              # Returns count expired; fires on_hold_expired after commit

# Append-only ledger & reconciliation
ledger = location.capacity_ledger
ledger.entries(from: 30.days.ago.to_date, to: Date.current)
ledger.usage_at(date: Date.tomorrow, slot: :am, at: 2.hours.ago)  # Point-in-time reconstruction
ledger.reconcile(from: 30.days.ago.to_date, to: Date.current)     # Compares cached reservations sum vs ledger deltas
```

**Owner-aware hold handling:** When `owner_key` is supplied on `claim_capacity!` / `claim_hold!`, active holds owned by the same `owner_key` are surfaced so callers can cleanly reuse or replace their own checkout hold instead of blocking themselves on the final slot.

### 3.7 Configuration, Callbacks & Pricing Hook

```ruby
# config/initializers/acts_at_capacity.rb
ActsAtCapacity.configure do |config|
  # Multi-tenancy: :none | :column | :schema
  config.tenancy = :none
  config.current_tenant = -> { nil }                       # Used when tenancy == :column
  config.tenant_key = -> { Apartment::Tenant.current }     # Optional override for lock namespace

  # Locking
  config.lock_adapter = :auto                              # :auto | :postgres_advisory | :sqlite_immediate | :mysql_bucket
  config.lock_timeout = 5.seconds                          # Applies to PG SET LOCAL lock_timeout & SQLite retry budget

  # Defaults
  config.default_time_zone = "UTC"
  config.default_hold_ttl = 15.minutes
  config.default_low_capacity_threshold = 0.8
  config.require_force_reason = true

  # Pluggable pricing / surge-date hook (no money-gem dependency)
  config.pricing_resolver = ->(holder:, date:, slot:, day:) { nil }

  # Lifecycle callbacks — ALWAYS fired strictly AFTER transaction commit
  config.on_threshold_reached { |event| CapacityAlertJob.perform_later(event.to_h) }
  config.on_sold_out          { |event| SoldOutNotifier.call(event) }
  config.on_hold_expired      { |event| CheckoutCleanupJob.perform_later(event.to_h) }
  config.on_forced_override   { |event| AuditLog.record(event.to_h) }

  # Optional Engine admin auth (FAIL-CLOSED by default)
  config.authenticate_admin = ->(controller) { controller.head(:forbidden) }
end
```

---

## 4. Exact ActiveRecord Schema Design (5 Tables)

### Cross-DB Indexing Strategy
PostgreSQL, SQLite, and MySQL differ in how they treat `NULL` inside unique indexes (`NULL != NULL` by default in Postgres/SQLite/MySQL, requiring PG15+ `NULLS NOT DISTINCT` which is not portable). To guarantee identical unique-index semantics across all three databases:
- `tenant_id` is `NOT NULL DEFAULT ''` (empty string when single-tenant or `:schema` mode; Ruby exposes `nil` when blank).
- `slot` is `NOT NULL DEFAULT ''` (empty string for whole-day scope; Ruby exposes `nil` when blank).
- `holder_id` is `string NOT NULL` (supports integer IDs, UUIDs, ULIDs, and `"global"` uniformly).
- `metadata` uses `jsonb` on PostgreSQL and `json` on SQLite/MySQL via a small migration adapter helper.

### Table 1: `acts_at_capacity_rules`
Stores weekday defaults, specific date overrides, and named holiday/seasonal windows.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| `id` | bigint / pk | no | auto | |
| `tenant_id` | string | no | `""` | `""` when un-tenanted or `:schema` |
| `holder_type` | string | no | | Model class name or `"Global"` |
| `holder_id` | string | no | | Stringified PK or `"global"` |
| `rule_kind` | string | no | | `"weekday"` \| `"date"` \| `"window"` |
| `weekday` | integer | yes | `nil` | `0..6` (required iff `rule_kind == "weekday"`) |
| `date` | date | yes | `nil` | Required iff `rule_kind == "date"` |
| `starts_on` | date | yes | `nil` | Required iff `rule_kind == "window"` |
| `ends_on` | date | yes | `nil` | Required iff `rule_kind == "window"`, `>= starts_on` |
| `name` | string | yes | `nil` | Optional name for windows (e.g., `"holiday_rush"`) |
| `priority` | integer | no | `0` | Tie-breaker for overlapping windows (higher wins) |
| `slot` | string | no | `""` | `""` for whole-day, else slot name |
| `cap` | integer | no | | `>= 0` (`0` explicitly closes date/slot) |
| `metadata` | json/jsonb | no | `{}` | Arbitrary caller metadata |
| `created_at` / `updated_at` | datetime | no | | |

**Indexes:**
- Unique (`weekday`): `(tenant_id, holder_type, holder_id, slot, weekday)` where `rule_kind = 'weekday'` (enforced via partial unique index on PG/SQLite and model validation + composite unique helper on MySQL).
- Unique (`date`): `(tenant_id, holder_type, holder_id, slot, date)` where `rule_kind = 'date'`.
- Lookup (`window`): `(tenant_id, holder_type, holder_id, slot, rule_kind, starts_on, ends_on)`.

### Table 2: `acts_at_capacity_exceptions`
Stores explicit calendar open/close overrides (independent of numeric cap rules).

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| `id` | bigint / pk | no | auto | |
| `tenant_id` | string | no | `""` | |
| `holder_type` | string | no | | |
| `holder_id` | string | no | | |
| `date` | date | no | | |
| `slot` | string | no | `""` | |
| `available` | boolean | no | | `true` = explicitly opened, `false` = explicitly closed |
| `reason` | string(255) | yes | `nil` | Optional human-readable reason |
| `actor` | string | yes | `nil` | Optional actor identifier |
| `metadata` | json/jsonb | no | `{}` | |
| `created_at` / `updated_at` | datetime | no | | |

**Indexes:**
- Unique: `(tenant_id, holder_type, holder_id, date, slot)`.

### Table 3: `acts_at_capacity_reservations`
Fast indexed current-state table for active holds and confirmed reservations.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| `id` | bigint / pk | no | auto | |
| `tenant_id` | string | no | `""` | |
| `holder_type` | string | no | | |
| `holder_id` | string | no | | |
| `date` | date | no | | |
| `slot` | string | no | `""` | |
| `weight` | integer | no | `1` | Strictly `> 0` |
| `status` | string | no | `"held"` | `"held"` \| `"confirmed"` \| `"released"` \| `"expired"` |
| `expires_at` | datetime | yes | `nil` | Required while `status == "held"` |
| `confirmed_at` | datetime | yes | `nil` | |
| `released_at` | datetime | yes | `nil` | |
| `idempotency_key` | string | yes | `nil` | Unique per `(tenant_id, idempotency_key)` when present |
| `owner_key` | string | yes | `nil` | Optional owner identifier for self-hold awareness |
| `reservable_type` | string | yes | `nil` | Polymorphic link to booking/order |
| `reservable_id` | string | yes | `nil` | Stringified PK |
| `parent_reservation_id` | bigint | yes | `nil` | Linked parent reservation when `cascade_to_parent: true` |
| `forced` | boolean | no | `false` | `true` when created via `force: true` |
| `force_reason` | text | yes | `nil` | Required when `forced && require_force_reason` |
| `actor` | string | yes | `nil` | |
| `metadata` | json/jsonb | no | `{}` | |
| `created_at` / `updated_at` | datetime | no | | |

**Indexes:**
- Hot usage index: `(tenant_id, holder_type, holder_id, date, slot, status, expires_at)`.
- Idempotency unique index: `(tenant_id, idempotency_key)` where `idempotency_key IS NOT NULL`.
- Expiry sweep index: `(status, expires_at)`.
- Reservable index: `(tenant_id, reservable_type, reservable_id)`.
- Parent cascade index: `(parent_reservation_id)`.

### Table 4: `acts_at_capacity_ledger_entries` (Append-Only Journal)
Immutable audit log and source of truth for point-in-time usage and reconciliation. **No `updated_at` column**; model enforces `readonly? == true` on persisted records and blocks `update`/`destroy`.

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| `id` | bigint / pk | no | auto | |
| `tenant_id` | string | no | `""` | |
| `reservation_id` | bigint | yes | `nil` | References `acts_at_capacity_reservations` |
| `holder_type` | string | no | | |
| `holder_id` | string | no | | |
| `date` | date | no | | |
| `slot` | string | no | `""` | |
| `delta` | integer | no | | Signed unit change (`+weight`, `-weight`, `0` on confirm) |
| `event_type` | string | no | | `"held"` \| `"claimed"` \| `"confirmed"` \| `"released"` \| `"expired"` \| `"adjusted"` \| `"rescheduled_out"` \| `"rescheduled_in"` \| `"forced_override"` |
| `forced` | boolean | no | `false` | |
| `actor` | string | yes | `nil` | |
| `reason` | text | yes | `nil` | |
| `metadata` | json/jsonb | no | `{}` | |
| `created_at` | datetime | no | | Strictly immutable |

**Indexes:**
- Lookup / reconciliation: `(tenant_id, holder_type, holder_id, date, slot, created_at)`.
- Reservation history: `(reservation_id, created_at)`.

### Table 5: `acts_at_capacity_lock_buckets`
Used exclusively by the `MysqlBucket` locking adapter (untouched on PostgreSQL and SQLite).

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| `id` | bigint / pk | no | auto | |
| `lock_key` | string | no | | Unique SHA-256 hex digest of canonical lock key |
| `created_at` | datetime | no | | |

**Indexes:**
- Unique: `(lock_key)`.

---

## 5. Concurrency Locking Strategy (PostgreSQL + SQLite + MySQL)

### 5.1 Canonical Lock Key & Deadlock Prevention
Every mutating operation computes the exact set of scopes it reads or writes:
- Whole-day claim: `[holder@date@""]`
- Slot claim: `[holder@date@slot, holder@date@""]`
- Child with `cascade_to_parent: true`: `[child@date@slot, child@date@"", parent@date@slot, parent@date@""]`
- `reschedule!` from `(old_date, old_slot)` to `(new_date, new_slot)`: union of old and new lock sets

All keys follow the canonical format:
```text
acts_at_capacity:#{tenant_namespace}:#{holder_type}:#{holder_id}:#{date.iso8601}:#{slot}
```
Keys are **deduplicated and sorted lexicographically** before acquiring any lock. Global total ordering eliminates AB-BA deadlocks across concurrent slot+day claims, parent+child cascades, and reciprocal reschedules.

### 5.2 Per-Database Adapters

| Database | Adapter | Mechanism | Isolation & Deadlock Notes |
|---|---|---|---|
| **PostgreSQL** | `PostgresAdvisory` | `SELECT pg_advisory_xact_lock(?::bigint)` using signed 64-bit SHA-256 digest (`Digest::SHA256.digest(key).unpack1("q>")`), plus optional `SET LOCAL lock_timeout = '5000ms'`. | Works even when 0 rows exist for a date. Automatically released on commit/rollback. Requires `READ COMMITTED` (the PG default) so post-lock reads see freshly committed rows. Document warning against wrapping claims inside `REPEATABLE READ` without caller-level serialization retry. |
| **SQLite 3** | `SqliteImmediate` | Opens transaction with `BEGIN IMMEDIATE` (preventing `DEFERRED` read-to-write upgrade deadlocks) + bounded jittered exponential backoff retry on `SQLite3::BusyException` / lock timeout. Optional intra-process `Mutex` prevents thread thrashing while keeping true multi-process safety via SQLite's write lock. | Guarantees strict serialization across threads and OS processes. |
| **MySQL 8+** | `MysqlBucket` | `INSERT IGNORE INTO acts_at_capacity_lock_buckets (lock_key, created_at) VALUES (...)` followed by `SELECT id FROM acts_at_capacity_lock_buckets WHERE lock_key = ? FOR UPDATE` in sorted key order, plus locking reads (`FOR UPDATE` / `FOR SHARE`) when aggregating `acts_at_capacity_reservations` usage. | Locking read on aggregation ensures MySQL's default `REPEATABLE READ` MVCC snapshot never misses a concurrently committed claim from a prior transaction. |

### 5.3 Post-Lock Cache Invalidation & After-Commit Callbacks
1. **Before lock:** Validate input types, weights, and idempotency key shape.
2. **Inside transaction, after lock:**
   - Drop all memoized rule/exception/usage caches on the active `RuleSet`/`Grid`.
   - Re-check idempotency key (returning existing reservation on exact match, raising `IdempotencyConflictError` on mismatched params).
   - Re-read effective cap, exceptions, cutoff, and current live usage (ignoring expired holds).
   - Write reservation + append-only ledger entry atomically.
   - Stage callback event payloads in a transaction-local collector.
3. **Strictly `after_commit`:**
   - Release DB locks on commit.
   - Dispatch `on_threshold_reached`, `on_sold_out`, `on_forced_override`, and `on_hold_expired` hooks **outside** the transaction so slow webhooks never hold DB locks and rolled-back transactions never emit events.

---

## 6. Multi-Tenancy Matrix

| Mode | Typical App | DB Scoping (`tenant_id`) | Unique Constraint | Advisory / Bucket Lock Namespace |
|---|---|---|---|---|
| `:none` | Single-tenant Rails app | `""` (not filtered) | `(tenant_id, ...)` with `""` | `"default"` |
| `:column` | `acts_as_tenant` or custom `current_tenant` lambda | Filtered by `tenant_id` string | Isolated per `tenant_id` | `"tenant:#{tenant_id}"` |
| `:schema` | `Apartment` / PG `search_path` | `""` (schema isolates tables) | Per-schema | `"schema:#{tenant_key.call}"` |

When `tenancy == :column`, `current_tenant` must resolve to a non-nil identifier inside scoped operations (failing fast with a descriptive error if misconfigured).

---

## 7. Optional Hotwire Calendar UI & Diagnostics Engine

Mounting is completely optional:
```ruby
# config/routes.rb
mount ActsAtCapacity::Engine => "/capacity"
```

- **Fail-closed admin authentication:** Defaults to returning `403 Forbidden` until `config.authenticate_admin` is configured in the host initializer.
- **Reusable view partial:** `<%= render "acts_at_capacity/calendars/calendar", holder: @location, months: 3 %>` — works inside host admin pages with Turbo Frames/Streams for instant one-click exception toggles (`:close` / `:open` / `:undo`) and inline cap editing.
- **Diagnostics views:** Live utilization breakdown, active unexpired holds, over-capacity days (`day.over?`), recent forced overrides, and ledger reconciliation status.
- **Zero hard asset build step:** Plain semantic HTML + minimal CSS + optional Stimulus controller so host apps using Importmap, esbuild, Vite, or Sprockets all work out of the box.

---

## 8. Multi-Session Orchestration Plan (Phases 1–3)

### Phase 1 — Parallel Build Sessions (Git Worktrees)
| Session | Scope | Deliverables |
|---|---|---|
| **1A** | Core Foundation & Limits | Gemspec, Gemfile, `Configuration`, `Errors`, `Tenancy`, `Scope`, 5-table migration generator, `Rule`/`Exception`/`Reservation`/`LedgerEntry`/`LockBucket` models, `Limits` precedence engine & slot support + RSpec unit specs |
| **1B** | Calendar, Exceptions & Cutoffs | `Calendar::Day`, batch-loaded `Grid`, hierarchical parent-wins exception inheritance, `Cutoffs::Policy`, `BusinessDays` math + RSpec specs |
| **1C** | Atomic Ledger, Holds & Locking | `Locking` adapters (`PostgresAdvisory`, `SqliteImmediate`, `MysqlBucket`), `Claimer`, `Operations` (`confirm!`, `release!`, `extend!`, `adjust_weight!`, `reschedule!`), `ExpirySweep`, `Journal` (`reconcile`, `usage_at`), `Callbacks` (`after_commit`) + RSpec specs |
| **1D** | Model Macro, Engine, UI & Skill | `ActsAtCapacity::Model`, standalone `ActsAtCapacity.for`, `Engine`, `Railtie`, install generator, Hotwire/Turbo calendar partial & diagnostics UI, rake tasks, `skills/acts_at_capacity/SKILL.md` + integration specs |

### Phase 2 — Enhance & Adversarial Verify
| Session | Scope | Deliverables |
|---|---|---|
| **2A** | Concurrency Stress Suite | Real multi-threaded stress tests on PostgreSQL 18 and SQLite 3 proving: 50 concurrent threads racing for 5 remaining slots never oversell a single unit; slot+day dual-cap race; child+parent cascade race; reciprocal `reschedule!` deadlock test; hold expiry vs. `confirm!` race; idempotency duplicate-submit race. |
| **2B** | Code Review & Clean-Room Audit | Independent review, RuboCop pass across all Ruby files, and automated grep/audit confirming zero domain-specific/reference-repo terms or identifiers anywhere in the repository. |

### Phase 3 — Production-Grade Launch Polish
| Session | Scope | Deliverables |
|---|---|---|
| **3A** | Visual Assets | Crisp SVG/PNG logo, `docs/hero-banner.png`, `docs/og-card.png`, precedence & concurrency architecture diagrams, and Hotwire calendar screenshots. |
| **3B** | Demo Video & GIF | 30s `docs/promo/demo.mp4` and `docs/promo/preview.gif` showing 2-command Rails install, 50-way race holding on the last slot, cutoff rollover, and toggling holiday exceptions. |
| **3C** | Docs, Recipes, Governance & CI | `README.md`, `docs/wiki/` + `wiki-sync.yml`, GitHub Pages guide, `templates/` (Local Delivery, Bakery/Meal-Prep, Clinic/Bookings, Multi-Tenant SaaS), `LICENSE` (MIT), `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `CHANGELOG.md`, `CITATION.cff`, YAML issue/PR templates, and `.github/workflows/` (`ci.yml` across Ruby 3.2–3.4 × Rails 7.1/8.x × PG/SQLite/MySQL, `codeql.yml`, `scorecard.yml`, `links.yml`, `release.yml`). |

---

## 9. Sign-Off Checklist (Decisions for Approval)

Please confirm or request adjustments on these five design decisions before Phase 1 starts:

1. **5-table schema** (`acts_at_capacity_rules`, `_exceptions`, `_reservations`, `_ledger_entries`, `_lock_buckets`) using non-null `""` defaults for `slot`/`tenant_id` and string `holder_id` for cross-DB unique-index portability and UUID/ULID support.
2. **Canonical 8 `Day#state` symbols** (`:open`, `:full`, `:usual_closed`, `:closed`, `:opened`, `:parent_closed`, `:cutoff_passed`, `:past`), with `cap == 0` mapping to `:closed` and `used > cap` keeping `:full` while setting `over? == true` / `overflow > 0`.
3. **Strict parent-wins hierarchy** (child can close/tighten, never open a parent-closed day) plus optional `cascade_to_parent: true` atomic dual-locking.
4. **Append-only `acts_at_capacity_ledger_entries`** (no `updated_at`, readonly guard) paired with fast indexed `acts_at_capacity_reservations` state table and `reconcile` audit helper.
5. **Per-DB locking strategy** (`pg_advisory_xact_lock` on PostgreSQL, `BEGIN IMMEDIATE` + jittered retry on SQLite, lock-bucket `SELECT ... FOR UPDATE` + locking aggregation read on MySQL) with canonical sorted keys and strictly `after_commit` callbacks.
