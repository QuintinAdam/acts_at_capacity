# frozen_string_literal: true

class KitchenOrderService
  def initialize(kitchen:)
    @kitchen = kitchen
  end

  def configure_holiday_window!(name:, starts_on:, ends_on:, cap:, priority: 10)
    @kitchen.set_window_cap!(
      name: name,
      starts_on: starts_on,
      ends_on: ends_on,
      cap: cap,
      priority: priority
    )
  end

  def place_order(order:, date:, tray_count:, slot: :morning, actor: nil)
    @kitchen.claim_capacity(
      date: date,
      slot: slot,
      weight: tray_count,
      reservable: order,
      idempotency_key: "prep_order:#{order.id}",
      actor: actor
    )
  end

  def adjust_trays!(reservation:, new_tray_count:, actor:, reason:)
    reservation.adjust_weight!(
      new_weight: new_tray_count,
      actor: actor,
      reason: reason
    )
  end

  def next_open_date(slot: :morning)
    @kitchen.earliest_available_date(slot: slot)
  end
end
