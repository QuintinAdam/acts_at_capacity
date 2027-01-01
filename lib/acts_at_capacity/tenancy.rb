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
        normalized = normalize_id(explicit)
        if mode == :column && normalized.empty?
          raise ConfigurationError, "tenancy is :column but explicit tenant_id is blank/nil"
        end

        return normalized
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
        raw = detect_schema_key if raw.nil? || raw.to_s.strip.empty?
        ns = canonicalize_schema_name(raw)
        ns.empty? ? "schema:default" : "schema:#{ns}"
      end
    end

    def detect_schema_key
      return "" unless ActsAtCapacity::ApplicationRecord.connected?

      conn = ActsAtCapacity::ApplicationRecord.connection
      if conn.respond_to?(:schema_search_path)
        conn.schema_search_path.to_s
      elsif conn.respond_to?(:current_database)
        conn.current_database.to_s
      else
        ""
      end
    end

    def canonicalize_schema_name(raw)
      first = raw.to_s.split(",").first.to_s.strip
      first.delete_prefix('"').delete_suffix('"').delete_prefix("`").delete_suffix("`").strip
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
