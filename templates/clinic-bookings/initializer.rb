# frozen_string_literal: true

ActsAtCapacity.configure do |config|
  config.tenancy = :none
  config.lock_adapter = :auto
  config.default_time_zone = "America/New_York"
  config.default_hold_ttl = 10.minutes
  config.default_low_capacity_threshold = 2
  config.require_force_reason = true

  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.admin?
  end

  config.on_forced_override do |event|
    Rails.logger.warn("[clinic_bookings] Forced override recorded: #{event.to_h}")
  end
end
