# Local Delivery Recipe (`FulfillmentHub` → `DeliveryZone`)

A complete pattern for regional fulfillment networks with:

- A parent `FulfillmentHub` holding daily and slot-level (`:am` / `:pm`) dispatch caps
- Child `DeliveryZone` records with `cascade_to_parent: true` and additive lead times
- Two-phase checkout holds with `owner_key` replacement and idempotent confirmation
- Parent-wins holiday closures (a zone can never reopen a day its hub closed)

## Files

- [`initializer.rb`](initializer.rb) — Configuration with fail-closed Engine auth and after-commit alerts
- [`models.rb`](models.rb) — `FulfillmentHub`, `DeliveryZone`, and `Order` models
- [`checkout_service.rb`](checkout_service.rb) — `CheckoutCapacityService` for hold, confirm, release, and reschedule

## Quick Usage

```ruby
hub = FulfillmentHub.create!(name: "North Hub", time_zone: "America/Chicago")
hub.set_weekday_cap!(1..5, 60)
hub.set_weekday_cap!(1..5, 30, slot: :am)
hub.set_weekday_cap!(1..5, 30, slot: :pm)

zone = DeliveryZone.create!(fulfillment_hub: hub, name: "Downtown", postal_prefix: "606")
zone.set_weekday_cap!(1..5, 20)

service = CheckoutCapacityService.new(zone: zone)
hold = service.hold_for_cart!(cart: cart, date: Date.tomorrow, slot: :pm, weight: 1)
service.confirm_for_order!(hold: hold, order: order)
```
