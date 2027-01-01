# frozen_string_literal: true

# Schema-per-tenant multi-tenancy (:schema mode)
# PostgreSQL advisory locks are database-wide, so tenant_key ensures separate
# schemas never contend on the same lock ID. Falls back to schema_search_path
# if tenant_key returns nil/blank.

ActsAtCapacity.configure do |config|
  config.tenancy = :schema
  config.tenant_key = -> { ActiveRecord::Base.connection.schema_search_path }
  config.lock_adapter = :postgres_advisory
  config.default_hold_ttl = 15.minutes
  config.require_force_reason = true

  config.authenticate_admin = lambda do |controller|
    controller.head(:forbidden) unless controller.current_user&.platform_admin?
  end
end

# Example usage inside a schema-switched block:
#
# TenantSchema.switch(tenant.schema_name) do
#   hub = FulfillmentHub.find(hub_id)
#   hub.claim_capacity!(date: Date.tomorrow, slot: :am, weight: 2)
# end
