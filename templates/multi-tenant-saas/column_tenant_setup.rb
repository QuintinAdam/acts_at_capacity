# frozen_string_literal: true

# Shared-schema multi-tenancy (:column mode)
# Every rule, exception, reservation, ledger entry, and lock key is automatically
# scoped to Current.account.id. Raises ConfigurationError if nil/blank.

ActsAtCapacity.configure do |config|
  config.tenancy = :column
  config.current_tenant = -> { Current.account&.id }
  config.lock_adapter = :auto
  config.default_hold_ttl = 15.minutes
  config.require_force_reason = true

  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.platform_admin?
  end
end

# Example usage inside a request or job:
#
# Current.set(account: account) do
#   fleet = RentalFleet.find(fleet_id)
#   fleet.claim_capacity!(date: Date.tomorrow, weight: 1, idempotency_key: "booking:#{booking.id}")
# end
#
# Per-tenant expiry sweep in a recurring background job:
#
# Account.find_each do |account|
#   Current.set(account: account) do
#     ActsAtCapacity.expire_holds!(batch_size: 500, tenant_id: account.id)
#   end
# end
