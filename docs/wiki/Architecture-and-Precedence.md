# Architecture & Precedence

`acts_at_capacity` separates capacity **rules**, availability **exceptions**, timezone **cutoffs**, and transactional **ledger** entries into clean, composable layers.

![Cap precedence and dual enforcement diagram](https://raw.githubusercontent.com/QuintinAdam/acts_at_capacity/main/docs/diagrams/precedence.svg)

## 1. Cap Rule Precedence (Highest to Lowest)

`ActsAtCapacity::Limits::RuleSet` batch-loads all rules for a holder and date range in a single query, then resolves each `(date, slot)` using strict deterministic precedence:

1. **Specific Date Rule** (`rule_kind: "date"`) — Exact match on `(date, slot)`.
2. **Named Window Rule** (`rule_kind: "window"`) — Covering `starts_on..ends_on`. Ties break by:
   1. Highest `priority`
   2. Narrowest `span_days` (`ends_on - starts_on + 1`)
   3. Most recently created (`created_at`, then `id`)
3. **Weekday Default Rule** (`rule_kind: "weekday"`) — Match on `date.wday` (`0` = Sunday .. `6` = Saturday).
4. **Unlimited (`nil`)** — When no rule matches, capacity is unconstrained (closures and cutoffs still apply).

### Zero Cap & Dual Slot Enforcement

- Setting `cap: 0` explicitly closes the date or slot (surfaced as `:closed`).
- When claiming a **named slot** (e.g., `slot: :pm`), `acts_at_capacity` enforces **both** the slot cap (if defined) **and** the whole-day cap (`slot: ""`, if defined) under one sorted lock set.

## 2. Canonical 8-State Calendar Model

`hub.capacity_calendar(from:, to:, slot: nil)` returns an `ActsAtCapacity::Calendar::Grid` populated with immutable `Day` data objects (`Data.define`).

Each `Day#state` is evaluated in strict priority order:

| Priority | State | Meaning | `bookable?` | `closed?` |
| --- | --- | --- | --- | --- |
| 1 | `:past` | `date < today` in holder's time zone | `false` | `false` |
| 2 | `:parent_closed` | Ancestor holder is closed on `date` | `false` | `true` |
| 3 | `:closed` | Explicit `available: false` exception or `cap == 0` | `false` | `true` |
| 4 | `:usual_closed` | Weekday omitted from `usual_open_weekdays` with no opening exception | `false` | `true` |
| 5 | `:cutoff_passed` | Current time is at/after `cutoff_at`, or inside minimum lead time | `false` | `false` |
| 6 | `:full` | `cap > 0 && remaining == 0` (check `day.over?` / `day.overflow` for forced overrides) | `false` | `false` |
| 7 | `:opened` | Explicit `available: true` exception overriding a `usual_closed` weekday | `true` | `false` |
| 8 | `:open` | Bookable and within capacity | `true` | `false` |

### `Day` Attributes

Each `Day` exposes: `date`, `slot`, `state`, `cap`, `used`, `held`, `confirmed`, `remaining`, `exception`, `toggle_action` (`:close`, `:open`, `:undo`, or `nil`), `cutoff_at`, `pricing`, and `parent_day`.

Helper predicates: `bookable?`, `closed?`, `over?`, `overflow`, `utilization_ratio`, and `limited?`.

## 3. Parent/Child Hierarchy (Parent Always Wins)

Child holders declare `parent:` as a symbol association or `Proc`:

```ruby
class DeliveryZone < ApplicationRecord
  belongs_to :fulfillment_hub

  acts_at_capacity(
    parent: :fulfillment_hub,
    cascade_to_parent: true,
    extra_lead_time: 2.hours,
    extra_lead_days: 1
  )
end
```

Key invariants:

- **Parent always wins closures:** If `fulfillment_hub` is closed (via exception, `usual_open_weekdays`, or `cap == 0`), a child `DeliveryZone` reports `:parent_closed` and raises `ActsAtCapacity::ParentClosedError` on claims — even if the child has an explicit opening exception.
- **Cascading claims:** With `cascade_to_parent: true`, claiming a child creates linked reservation rows (`parent_reservation_id`) for both child and parent inside a single sorted lock acquisition. Releasing, confirming, extending, adjusting, rescheduling, or expiring the child cascades atomically to the parent chain.
- **Additive lead times:** `extra_lead_time` and `extra_lead_days` add on top of ancestor `min_lead_time` and `min_lead_days`.

## 4. Cutoffs, Time Zones & DST

Cutoff rules accept three formats:

1. **String (`"HH:MM"`):** `cutoff: "14:00"` evaluated in the holder's IANA time zone.
2. **Weekday Hash:** `cutoff: { 6 => "12:00", default: "14:00" }` (string weekday keys like `"6"` and explicit `nil` disables are also honored).
3. **Callable (`Proc`):** `cutoff: ->(date:, slot:, holder: nil) { slot == :am ? "09:00" : "14:00" }`.

Business-day lead time calculation honors `skip_closed_days: true` and `skip_weekends: false` so `earliest_available_date` naturally jumps over holidays and closed weekdays.
