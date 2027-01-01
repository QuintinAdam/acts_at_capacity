# frozen_string_literal: true

ActsAtCapacity.configure do |config|
  config.tenancy = :none
  config.lock_adapter = :auto
  config.default_time_zone = "America/Chicago"
  config.default_hold_ttl = 15.minutes
  config.default_low_capacity_threshold = 0.85
  config.require_force_reason = true

  # Fail-closed Engine authentication (403 Forbidden until explicitly allowed)
  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.admin?
  end

  config.on_threshold_reached do |event|
    Rails.logger.info("[acts_at_capacity] Low capacity: #{event.to_h}")
  end

  config.on_sold_out do |event|
    Rails.logger.warn("[acts_at_capacity] Sold out: #{event.to_h}")
  end

  config.on_hold_expired do |event|
    Rails.logger.info("[acts_at_capacity] Hold expired: #{event.to_h}")
  end
end
