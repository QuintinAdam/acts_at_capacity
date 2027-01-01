<p align="center">
  <img src="docs/hero-banner.png" alt="acts_at_capacity — Atomic capacity caps, calendars, cutoffs, and checkout holds for Rails — zero oversells." width="100%">
</p>

<h1 align="center">
  <img src="docs/assets/logo.svg" alt="acts_at_capacity logo" width="28" height="28">
  acts_at_capacity
</h1>

<p align="center">
  <strong><em>Atomic capacity caps, calendars, cutoffs, and checkout holds for Rails — zero oversells.</em></strong>
</p>

<p align="center">
  <a href="https://github.com/QuintinAdam/acts_at_capacity/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/QuintinAdam/acts_at_capacity/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/QuintinAdam/acts_at_capacity/actions/workflows/codeql.yml"><img alt="CodeQL" src="https://github.com/QuintinAdam/acts_at_capacity/actions/workflows/codeql.yml/badge.svg"></a>
  <a href="https://github.com/QuintinAdam/acts_at_capacity/actions/workflows/pages.yml"><img alt="Pages" src="https://github.com/QuintinAdam/acts_at_capacity/actions/workflows/pages.yml/badge.svg"></a>
  <a href="https://securityscorecards.dev/viewer/?uri=github.com/QuintinAdam/acts_at_capacity"><img alt="OpenSSF Scorecard" src="https://api.securityscorecards.dev/projects/github.com/QuintinAdam/acts_at_capacity/badge"></a>
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-F59E0B?style=flat-square">
  <img alt="Ruby >= 3.2" src="https://img.shields.io/badge/ruby-%3E%3D%203.2-E11D48?style=flat-square">
  <img alt="Rails >= 7.1" src="https://img.shields.io/badge/rails-%3E%3D%207.1-10B981?style=flat-square">
</p>

<p align="center">
  A modular, zero-extra-dependency Ruby gem and optional mountable Rails Engine for daily and time-slot capacity limits, multi-month availability calendars, parent/child exception hierarchies, timezone- and DST-aware cutoffs, and race-condition-proof reservations backed by TTL checkout holds and an append-only ledger.
</p>

<p align="center">
  <a href="https://quintinadam.github.io/acts_at_capacity/guide/"><strong>Interactive Guide Hub</strong></a> ·
  <a href="docs/wiki/Home.md"><strong>Wiki</strong></a> ·
  <a href="#two-command-install">Install</a> ·
  <a href="#quickstart">Quickstart</a> ·
  <a href="#verified-benchmarks">Benchmarks</a> ·
  <a href="#starter-recipes">Recipes</a> ·
  <a href="#agent-skill">Agent Skill</a>
</p>

---

## Live Dispatch Preview

<p align="center">
  <img src="docs/promo/preview.gif" alt="acts_at_capacity live preview — concurrent claims, Hotwire calendar toggling, and ledger reconciliation" width="100%">
</p>

<p align="center">
  <sub><b>Dispatch Walkthrough</b> · <a href="docs/promo/demo.mp4">Watch full demo video (MP4)</a></sub>
</p>

## Interface Gallery

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/hotwire-calendar.png" alt="Hotwire/Turbo Calendar Partial" width="100%"><br>
      <sub><b>Hotwire Calendar Partial</b> · Single-click date toggle with Turbo Streams</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/diagnostics-dashboard.png" alt="Engine Diagnostics Dashboard" width="100%"><br>
      <sub><b>Diagnostics Dashboard</b> · Live holds, overrides &amp; ledger health</sub>
    </td>
  </tr>
</table>

---

## Why `acts_at_capacity` Exists

Most Rails teams start with `if orders.where(scheduled_on: date).count < hub.daily_limit` and ship it. It works right up until a holiday rush puts 50 checkout requests on the same second: two transactions read `used = 4`, both insert row #5, and operations wakes up to an oversold schedule.

`acts_at_capacity` solves the entire capacity lifecycle as one cohesive, database-portable primitive:

- **Zero oversells under contention** — Sorted, deduplicated cross-DB lock acquisition (`pg_advisory_xact_lock`, SQLite WAL `BEGIN IMMEDIATE` + intra-process mutex, MySQL row-locked `acts_at_capacity_lock_buckets`).
- **Two-phase checkout holds** — Reserve scarce slots with `claim_hold!(ttl: 15.minutes)` while payment runs; confirm on success, release on cancel, or sweep expired holds in batches.
- **Append-only audit ledger** — Every claim, hold, confirmation, release, expiry, weight change, reschedule, and forced override appends an immutable `LedgerEntry` with drift detection (`reconcile`).
- **Strict precedence & parent-wins hierarchy** — Date rules beat window rules beat weekday rules; a parent `FulfillmentHub` closing automatically blocks every child `DeliveryZone` beneath it.
- **Timezone- & DST-aware cutoffs** — Per-weekday cutoff times, dynamic `Proc` rules, minimum lead times, and business-day skipping that respects closed exceptions.
- **Modular opt-in** — Attach only the modules you need (`%i[limits calendar cutoffs ledger]`), or wrap any record or `:global` scope with `ActsAtCapacity.for(...)` without altering model classes.
- **Optional fail-closed Engine** — Mountable Hotwire/Turbo diagnostics dashboard and reusable calendar partial locked behind `403 Forbidden` until you configure `authenticate_admin`.

---

## Two-Command Install

```bash
bundle add acts_at_capacity
bin/rails g acts_at_capacity:install && bin/rails db:migrate
```

The install generator creates:

1. `config/initializers/acts_at_capacity.rb`
2. `db/migrate/TIMESTAMP_create_acts_at_capacity_tables.rb` with 5 portable tables:
   - `acts_at_capacity_rules` — weekday, date, and named-window caps
   - `acts_at_capacity_exceptions` — explicit open/close overrides with reason & actor
   - `acts_at_capacity_reservations` — held/confirmed/released/expired reservations
   - `acts_at_capacity_ledger_entries` — strictly append-only delta journal
   - `acts_at_capacity_lock_buckets` — portable row-lock anchors for MySQL / Trilogy

**Runtime dependencies:** only `activemodel`, `activerecord`, `activesupport`, and `railties` (`>= 7.1`). Zero Redis, zero Lua scripts, zero external queues required.

---

## Quickstart

### 1. Attach to Models (or Wrap Standalone Holders)

```ruby
class FulfillmentHub < ApplicationRecord
  has_many :delivery_zones

  acts_at_capacity(
    time_zone: :time_zone,                   # Symbol, IANA String, or Proc
    usual_open_weekdays: [1, 2, 3, 4, 5, 6], # 0 = Sun .. 6 = Sat
    slots: %i[am pm],                        # Optional named time slots
    cutoff: { 6 => "12:00", default: "14:00" },
    min_lead_time: 2.hours,
    min_lead_days: 0,
    skip_closed_days: true,
    hold_ttl: 15.minutes,
    low_capacity_threshold: 0.8
  )
end

class DeliveryZone < ApplicationRecord
  belongs_to :fulfillment_hub

  acts_at_capacity(
    parent: :fulfillment_hub, # Parent-wins closures
    cascade_to_parent: true,  # Atomically checks & claims parent cap under sorted locks
    extra_lead_time: 2.hours, # Stacked on top of parent min_lead_time
    extra_lead_days: 1        # Stacked on top of parent min_lead_days
  )
end
```

Prefer not to touch your model classes? Use `ActsAtCapacity.for`:

```ruby
fleet = ActsAtCapacity.for(rental_fleet)
global = ActsAtCapacity.for(:global)

fleet.set_weekday_cap!(1..5, 25)
global.claim_capacity!(date: Date.tomorrow, weight: 1)
```

### 2. Configure Caps & Exceptions

```ruby
hub = FulfillmentHub.find(1)

# Weekday defaults (0 = Sunday .. 6 = Saturday)
hub.set_weekday_cap!(1..5, 50)
hub.set_weekday_cap!(6, 30)

# Named peak window (highest priority wins; ties break by narrowest span, then newest ID)
hub.set_window_cap!(
  name: "peak_season",
  starts_on: Date.new(2027, 11, 20),
  ends_on: Date.new(2027, 12, 31),
  cap: 120,
  priority: 10
)

# Specific date & slot caps (cap: 0 explicitly closes the date or slot)
hub.set_date_cap!(Date.new(2027, 12, 24), 40)
hub.set_date_cap!(Date.new(2027, 12, 24), 15, slot: :am)

# Calendar exceptions
hub.close_date!(Date.new(2027, 12, 25), reason: "Holiday closure", actor: current_admin)
hub.open_date!(Date.new(2027, 12, 26), reason: "Extended weekend dispatch", actor: current_admin)
hub.toggle_date!(Date.new(2027, 12, 27), actor: current_admin)
```

### 3. Reserve Atomically & Manage Checkout Holds

```ruby
# Two-phase checkout hold with TTL
hold = zone.claim_hold!(
  date: Date.tomorrow,
  slot: :pm,
  weight: 2,
  ttl: 15.minutes,
  owner_key: "cart:#{cart.id}",
  replace_owner_holds: true,
  idempotency_key: "checkout:#{cart.id}:#{attempt_id}",
  actor: current_user
)

# Confirm after payment succeeds
hold.confirm!(reservable: order, actor: current_user)

# Or, while still active (before confirming / releasing):
# hold.extend!(ttl: 10.minutes)
# hold.adjust_weight!(new_weight: 3, actor: admin, reason: "Customer added item")
# hold.reschedule!(to_date: Date.tomorrow + 2, to_slot: :am, actor: current_user)
# hold.release!(reason: "payment_cancelled", actor: current_user)

# Non-bang claim returning a Result object
result = hub.claim_capacity(date: Date.tomorrow, weight: 1)
if result.success?
  result.reservation
else
  result.reason # :capacity_exceeded, :day_closed, :parent_closed, :cutoff_passed, ...
end

# Audited admin override (requires force_reason when require_force_reason is true)
hub.claim_capacity!(
  date: Date.tomorrow,
  weight: 2,
  force: true,
  force_reason: "VIP replacement dispatch",
  actor: admin
)
```

### 4. Render a Batch-Loaded Calendar & Reconcile

```ruby
grid = hub.capacity_calendar(from: Date.current, to: 3.months.from_now.to_date, slot: :pm)
grid.days.each do |day|
  # day.state => :past | :parent_closed | :closed | :usual_closed | :cutoff_passed | :full | :opened | :open
  puts "#{day.date}: #{day.state} (#{day.remaining}/#{day.cap} remaining)" if day.bookable?
end

# Periodically expire elapsed holds (FOR UPDATE SKIP LOCKED on PostgreSQL)
ActsAtCapacity.expire_holds!(batch_size: 500)

# Verify zero drift between active reservations and append-only ledger
report = hub.capacity_ledger.reconcile(from: 30.days.ago.to_date, to: Date.current)
# => { balanced: true, checked_scopes: 30, pending_expiry_weight: 0, discrepancies: [] }
```

---

## Architecture at a Glance

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/diagrams/precedence.svg" alt="Cap precedence and dual slot/whole-day enforcement diagram" width="100%"><br>
      <sub><b>Precedence &amp; Calendar States</b> · Date &gt; Window &gt; Weekday &gt; Unlimited</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/diagrams/concurrency-flow.svg" alt="Sorted lock acquisition and append-only ledger flow diagram" width="100%"><br>
      <sub><b>Atomic Claim &amp; Lock Flow</b> · Canonical sorted locks → ledger → after-commit hooks</sub>
    </td>
  </tr>
</table>

### Database Adapter Support

| Adapter | Locking Strategy | Verification Status |
| --- | --- | --- |
| **PostgreSQL** (`>= 14`) | `pg_advisory_xact_lock(bigint)` sorted per transaction | Unit + Concurrency Stress verified locally on **PostgreSQL 18.7**; CI matrix tests **PostgreSQL 17** |
| **SQLite 3** (WAL mode) | `BEGIN IMMEDIATE` + intra-process mutex + jittered busy retries | Unit + Concurrency Stress verified locally on **SQLite 3.55.0 WAL**; CI matrix tests **SQLite 3** |
| **MySQL 8 / Trilogy** | Row-locked `acts_at_capacity_lock_buckets` (`FOR UPDATE`) | CI-tested against **MySQL 8** (`MysqlBucket` adapter) |
| **Other / In-Memory** | `Null` adapter (single-threaded / testing only) | Covered by unit suite |

---

## Verified Benchmarks

Every number below comes directly from our Phase 2 verification suite — no synthetic estimates:

| Check | Scope | Result |
| --- | --- | --- |
| **Unit Suite (SQLite 3)** | Limits, calendar, cutoffs, holds, ledger, tenancy, Engine, regressions | **174 runs / 957 assertions** · `0` failures |
| **Unit Suite (PostgreSQL 18.7)** | Full suite incl. PG-native locking & expiry sweep | **174 runs / 956 assertions** · `0` failures (`1` SQLite-only skip) |
| **Concurrency Stress Suite** | 10 scenarios (thundering herd, cross-date idempotency, reschedule vs adjust, cascading expiry sweep) | **10 scenarios / 135 assertions** · `0` oversells, `0` deadlocks, `0` drift |
| **50 Threads → 5 Slots (PG 18.7)** | Contended atomic claims racing on one bucket | **63.12ms** · exactly **5 confirmed, 45 rejected** (`CapacityExceededError`) |
| **50 Threads → 5 Slots (SQLite 3.55.0 WAL)** | Contended atomic claims racing on one bucket | **36.38ms** · exactly **5 confirmed, 45 rejected** (`CapacityExceededError`) |
| **Static Analysis (RuboCop)** | Full gem & test codebase | **82 files inspected, 0 offenses** |
| **Clean-Room Audit** | `./script/clean_room_audit.sh` | `CLEAN_ROOM_AUDIT_PASSED` |

> **Note on MySQL 8:** The `MysqlBucket` row-locking adapter is CI-tested against MySQL 8 on every push; local verified stress benchmarks above were captured on PostgreSQL 18.7 and SQLite 3.55.0 WAL.

---

## Optional Mountable Engine & Multi-Tenancy

```ruby
# config/initializers/acts_at_capacity.rb
ActsAtCapacity.configure do |config|
  config.tenancy = :column # :none | :column | :schema
  config.current_tenant = -> { Current.account&.id }
  config.lock_adapter = :auto # :auto | :postgres_advisory | :sqlite_immediate | :mysql_bucket | :null
  config.default_hold_ttl = 15.minutes
  config.require_force_reason = true

  # Fail-closed by default (returns 403 Forbidden until configured)
  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.admin?
  end

  config.on_sold_out do |event|
    OperationsAlertJob.perform_later(event.to_h)
  end
end
```

```ruby
# config/routes.rb
mount ActsAtCapacity::Engine => "/capacity"
```

Drop the reusable Hotwire/Turbo calendar partial into any host admin view:

```erb
<%= render "acts_at_capacity/calendars/calendar",
           holder: @hub,
           month: Date.current.beginning_of_month,
           months: 1,
           slot: @slot %>
```

Built-in Rake tasks:

```bash
bin/rails acts_at_capacity:expire_holds BATCH_SIZE=500
bin/rails acts_at_capacity:reconcile HOLDER_TYPE=FulfillmentHub HOLDER_ID=1 FROM=2027-01-01 TO=2027-01-31
bin/rails acts_at_capacity:diagnostics
```

---

## Starter Recipes

Copy-paste, production-structured templates live in [`templates/`](templates/):

| Recipe | Domain Pattern | Highlights |
| --- | --- | --- |
| [`templates/local-delivery/`](templates/local-delivery/) | `FulfillmentHub` → `DeliveryZone` | Parent-wins closures, `cascade_to_parent`, AM/PM slots, checkout holds |
| [`templates/bakery-meal-prep/`](templates/bakery-meal-prep/) | `BakeryKitchen` | Batch production caps, weekday cutoffs, dynamic holiday windows |
| [`templates/clinic-bookings/`](templates/clinic-bookings/) | `ClinicRoom` | Multi-slot appointments, lead times, idempotent booking & reschedule |
| [`templates/multi-tenant-saas/`](templates/multi-tenant-saas/) | `:column` & `:schema` SaaS | Cross-tenant lock namespacing, `Current` integration, Engine auth |

---

## Agent Skill

`acts_at_capacity` ships with an embedded agent skill at [`skills/acts_at_capacity/SKILL.md`](skills/acts_at_capacity/SKILL.md) packaged directly inside the gem so AI coding assistants (Claude Code, Codex, Cursor, etc.) immediately follow the exact DSL, locking invariants, tenancy rules, and fail-closed Engine conventions.

See the **[Agent Integration Guide Wiki](docs/wiki/Agent-Integration-Guide.md)** for setup details.

---

## Documentation

- **[Interactive Guide & Recipe Hub](https://quintinadam.github.io/acts_at_capacity/guide/)** (`docs/guide/index.html`) — Dark/light theme toggle, interactive recipe switcher, quickstart, and verified benchmark tables.
- **[Wiki Home](docs/wiki/Home.md)** — Deep-dive guides synced automatically to the GitHub Wiki:
  - [Getting Started](docs/wiki/Getting-Started.md)
  - [Architecture & Precedence](docs/wiki/Architecture-and-Precedence.md)
  - [Concurrency & Locking](docs/wiki/Concurrency-and-Locking.md)
  - [Multi-Tenancy & Engine](docs/wiki/Multi-Tenancy-and-Engine.md)
  - [Agent Integration Guide](docs/wiki/Agent-Integration-Guide.md)

## Contributing & Security

- Read [CONTRIBUTING.md](CONTRIBUTING.md) for local setup, test commands, and architectural conventions.
- Uphold our [Code of Conduct](CODE_OF_CONDUCT.md) (Contributor Covenant 2.1).
- Report security issues privately via [SECURITY.md](SECURITY.md) / GitHub Security Advisories.
- Cite this project using [CITATION.cff](CITATION.cff).

## License

MIT License — Copyright (c) 2027 Quintin Adam. See [LICENSE](LICENSE).
