# Clinic Bookings Recipe (`ClinicRoom`)

An appointment-scheduling pattern featuring:

- Hourly / block time slots (`:slot_09`, `:slot_11`, `:slot_14`, `:slot_16`)
- Dynamic `Proc` cutoffs ensuring bookings close 2 hours before the selected block
- Audited emergency override (`force: true` with mandatory `force_reason`)
- Clean reschedule and cancellation ledger history

## Files

- [`initializer.rb`](initializer.rb) — Configuration enforcing `require_force_reason` and fail-closed Engine access
- [`models.rb`](models.rb) — `ClinicRoom` and `Appointment` models
- [`booking_service.rb`](booking_service.rb) — `ClinicBookingService` for book, emergency override, reschedule, and cancel

## Quick Usage

```ruby
room = ClinicRoom.create!(name: "Suite B", time_zone: "America/New_York")
room.set_weekday_cap!(1..5, 12) # max 12 appointments/day across all blocks
room.set_weekday_cap!(1..5, 3, slot: :slot_09)

service = ClinicBookingService.new(room: room)
res = service.book!(appointment: appointment, date: Date.tomorrow, slot: :slot_09, actor: receptionist)
service.reschedule!(reservation: res, to_date: Date.tomorrow + 1, to_slot: :slot_14, actor: receptionist)
```
