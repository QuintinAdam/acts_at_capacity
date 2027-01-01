# frozen_string_literal: true

ActsAtCapacity.configure do |config|
  config.tenancy = :none
  config.lock_adapter = :auto
  config.default_time_zone = "America/Los_Angeles"
  config.default_hold_ttl = 10.minutes
  config.default_low_capacity_threshold = 0.8
  config.require_force_reason = true

  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.admin?
  end

  config.on_threshold_reached do |event|
    Rails.logger.info("[bakery_kitchen] Kitchen nearing daily tray cap: #{event.to_h}")
  end
end
