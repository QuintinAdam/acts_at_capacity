# frozen_string_literal: true

class ClinicBookingService
  def initialize(room:)
    @room = room
  end

  def book!(appointment:, date:, slot:, actor:)
    @room.claim_capacity!(
      date: date,
      slot: slot,
      weight: 1,
      reservable: appointment,
      idempotency_key: "appointment:#{appointment.id}:book",
      actor: actor
    )
  end

  def emergency_override!(appointment:, date:, slot:, actor:, reason:)
    @room.claim_capacity!(
      date: date,
      slot: slot,
      weight: 1,
      reservable: appointment,
      force: true,
      force_reason: reason,
      actor: actor
    )
  end

  def reschedule!(reservation:, to_date:, to_slot:, actor:, reason: "patient_rescheduled")
    reservation.reschedule!(
      to_date: to_date,
      to_slot: to_slot,
      actor: actor,
      reason: reason
    )
  end

  def cancel!(reservation:, actor:, reason: "patient_cancelled")
    reservation.release!(actor: actor, reason: reason)
  end
end
