# frozen_string_literal: true

module ActsAtCapacity
  class Error < StandardError
    attr_reader :holder, :date, :slot, :cap, :used, :remaining,
                :requested_weight, :reason, :existing_reservation

    def initialize(
      message = nil,
      holder: nil,
      date: nil,
      slot: nil,
      cap: nil,
      used: nil,
      remaining: nil,
      requested_weight: nil,
      reason: nil,
      existing_reservation: nil
    )
      @holder = holder
      @date = date
      @slot = slot
      @cap = cap
      @used = used
      @remaining = remaining
      @requested_weight = requested_weight
      @reason = reason
      @existing_reservation = existing_reservation
      super(message || default_message)
    end

    def to_h
      {
        error: self.class.name,
        message: message,
        holder: holder,
        date: date,
        slot: slot,
        cap: cap,
        used: used,
        remaining: remaining,
        requested_weight: requested_weight,
        reason: reason
      }.compact
    end

    private

    def default_message
      self.class.name
    end
  end

  class ConfigurationError < Error; end

  class CapacityExceededError < Error
    private

    def default_message
      scope_label = slot ? "slot #{slot.inspect} on #{date}" : date.to_s
      "Capacity exceeded for #{scope_label}: requested #{requested_weight}, " \
        "remaining #{remaining} (cap #{cap}, used #{used})"
    end
  end

  class DayClosedError < Error
    private

    def default_message
      scope_label = slot ? "slot #{slot.inspect} on #{date}" : date.to_s
      "#{scope_label} is closed for reservations#{" (#{reason})" if reason}"
    end
  end

  class ParentClosedError < Error
    private

    def default_message
      scope_label = slot ? "slot #{slot.inspect} on #{date}" : date.to_s
      "Parent holder is closed for #{scope_label}; child holder cannot open or reserve it"
    end
  end

  class CutoffPassedError < Error
    private

    def default_message
      scope_label = slot ? "slot #{slot.inspect} on #{date}" : date.to_s
      "Cutoff or minimum lead time has passed for #{scope_label}"
    end
  end

  class IdempotencyConflictError < Error
    private

    def default_message
      "Idempotency key was already used with different reservation parameters"
    end
  end

  class HoldExpiredError < Error
    private

    def default_message
      "Hold has expired and can no longer be confirmed or extended"
    end
  end

  class InvalidStateError < Error
    private

    def default_message
      reason || "Invalid reservation state transition"
    end
  end

  class InvalidWeightError < Error
    private

    def default_message
      "Weight must be a positive integer (got #{requested_weight.inspect})"
    end
  end

  class LockTimeoutError < Error
    private

    def default_message
      reason || "Timed out acquiring capacity lock"
    end
  end

  class ForceReasonRequiredError < Error
    private

    def default_message
      "force: true requires a non-blank force_reason when require_force_reason is enabled"
    end
  end
end
