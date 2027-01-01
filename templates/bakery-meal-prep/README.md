# Bakery & Meal-Prep Recipe (`BakeryKitchen`)

A production-kitchen pattern featuring:

- Weighted batch reservations (`weight:` equals total boxes or trays consumed from oven capacity)
- Multi-day lead time skipping closed days (e.g., Sunday prep shutdowns)
- Named seasonal window caps that override weekday defaults cleanly
- Safe non-bang `claim_capacity` calls returning structured `Result` objects

## Files

- [`initializer.rb`](initializer.rb) — Configuration tuned for high-volume batch production
- [`models.rb`](models.rb) — `BakeryKitchen` and `PrepBatchOrder` models
- [`order_service.rb`](order_service.rb) — `KitchenOrderService` with seasonal windows and weighted claims

## Quick Usage

```ruby
kitchen = BakeryKitchen.create!(name: "Eastside Kitchen", time_zone: "America/Los_Angeles")
kitchen.set_weekday_cap!(1..6, 120) # 120 trays/day

service = KitchenOrderService.new(kitchen: kitchen)
service.configure_holiday_window!(
  name: "winter_rush",
  starts_on: Date.new(2027, 12, 15),
  ends_on: Date.new(2027, 12, 24),
  cap: 200
)

result = service.place_order(order: order, date: Date.tomorrow + 2, tray_count: 6)
```
