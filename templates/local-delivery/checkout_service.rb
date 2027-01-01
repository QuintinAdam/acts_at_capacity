# frozen_string_literal: true

class CheckoutCapacityService
  def initialize(zone:)
    @zone = zone
  end

  def hold_for_cart!(cart:, date:, slot:, weight: 1, ttl: 15.minutes, actor: nil)
    @zone.claim_hold!(
      date: date,
      slot: slot,
      weight: weight,
      ttl: ttl,
      owner_key: "cart:#{cart.id}",
      replace_owner_holds: true,
      idempotency_key: "cart:#{cart.id}:hold:#{date}:#{slot}:#{weight}",
      actor: actor,
      metadata: { cart_id: cart.id }
    )
  end

  def confirm_for_order!(hold:, order:, actor: nil)
    hold.confirm!(reservable: order, actor: actor, reason: "payment_captured")
  end

  def release_cart_hold!(hold:, actor: nil)
    hold.release!(actor: actor, reason: "checkout_abandoned")
  end

  def reschedule_order!(reservation:, to_date:, to_slot:, actor: nil)
    reservation.reschedule!(
      to_date: to_date,
      to_slot: to_slot,
      actor: actor,
      reason: "customer_requested_reschedule"
    )
  end
end
