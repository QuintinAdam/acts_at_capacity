# frozen_string_literal: true

module ActsAtCapacity
  module Tenancy
    module_function

    def mode
      ActsAtCapacity.configuration.tenancy
    end

    # Returns the string tenant_id stored in DB columns ("" for :none and :schema).
    def current_tenant_id(explicit: :__unset__)
      if explicit != :__unset__
        return normalize_id(explicit)
      end

      case mode
      when :none, :schema
        ""
      when :column
        raw = resolve_callable(ActsAtCapacity.configuration.current_tenant)
        if raw.nil? || raw.to_s.strip.empty?
          raise ConfigurationError, "tenancy is :column but current_tenant resolved to blank/nil"
        end

        normalize_id(raw)
      end
    end

    # Returns the namespace string mixed into canonical lock keys so different
    # column tenants or schema tenants never share advisory/bucket locks.
    def lock_namespace(explicit: :__unset__)
      case mode
      when :none
        "default"
      when :column
        "tenant:#{current_tenant_id(explicit:)}"
      when :schema
        raw = resolve_callable(ActsAtCapacity.configuration.tenant_key)
        if raw.nil? || raw.to_s.strip.empty?
          raw = ActiveRecord::Base.connection.schema_search_path.to_s if ActiveRecord::Base.connected?
        end
        ns = raw.to_s.strip
        ns.empty? ? "schema:default" : "schema:#{ns}"
      end
    end

    def normalize_id(value)
      return "" if value.nil?

      str = value.respond_to?(:id) ? value.id.to_s : value.to_s
      str.strip
    end

    def resolve_callable(callable)
      return callable.call if callable.respond_to?(:call)

      callable
    end
  end
end
