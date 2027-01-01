# frozen_string_literal: true

module ActsAtCapacity
  # Value object representing the global (holder-less) capacity bucket.
  GlobalHolder = Data.define(:key) do
    def self.instance
      @instance ||= new(key: "global")
    end

    def acts_at_capacity_holder_type = "Global"
    def acts_at_capacity_holder_id = key.to_s
    def acts_at_capacity_config = {}
    def capacity_parent = nil
    def capacity_time_zone = ActsAtCapacity.configuration.default_time_zone
    def to_s = "Global(#{key})"
  end

  # Normalizes holder, tenant_id, and slot between Ruby values (nil/Symbol/String)
  # and cross-DB-portable non-null DB strings ("" for nil/blank).
  Scope = Data.define(:tenant_id, :holder_type, :holder_id, :slot) do
    def self.for(holder, slot: nil, tenant_id: :__unset__)
      resolved_holder = normalize_holder(holder)
      resolved_tenant = Tenancy.current_tenant_id(explicit: tenant_id)
      h_type, h_id = extract_holder_identity(resolved_holder)
      new(
        tenant_id: resolved_tenant,
        holder_type: h_type,
        holder_id: h_id,
        slot: normalize_slot(slot)
      )
    end

    def self.normalize_holder(holder)
      return GlobalHolder.instance if holder == :global
      return holder if holder.is_a?(GlobalHolder)

      raise ArgumentError, "Capacity holder cannot be nil (pass :global for the global bucket)" if holder.nil?

      if holder.is_a?(Symbol) || holder.is_a?(String)
        key = holder.to_s.strip
        raise ArgumentError, "Global holder key cannot be blank (got #{holder.inspect})" if key.empty?

        return GlobalHolder.new(key: key)
      end

      holder
    end

    def self.extract_holder_identity(holder)
      if holder.respond_to?(:acts_at_capacity_holder_type) && holder.respond_to?(:acts_at_capacity_holder_id)
        [holder.acts_at_capacity_holder_type.to_s, holder.acts_at_capacity_holder_id.to_s]
      elsif holder.respond_to?(:id) && holder.class.respond_to?(:base_class)
        id = holder.id
        raise ArgumentError, "Holder #{holder.class.name} must be persisted (id is nil)" if id.nil?

        [holder.class.base_class.name, id.to_s]
      elsif holder.respond_to?(:id)
        id = holder.id
        raise ArgumentError, "Holder #{holder.class.name} must be persisted (id is nil)" if id.nil?

        [holder.class.name, id.to_s]
      else
        raise ArgumentError, "Unsupported capacity holder: #{holder.inspect}"
      end
    end

    def self.normalize_slot(slot)
      return "" if slot.nil?

      slot.to_s.strip
    end

    def self.display_slot(raw_slot)
      str = raw_slot.to_s.strip
      str.empty? ? nil : str.to_sym
    end

    def slot_symbol
      self.class.display_slot(slot)
    end

    def whole_day?
      slot.empty?
    end

    def to_whole_day
      whole_day? ? self : with(slot: "")
    end

    def to_query_hash
      {
        tenant_id: tenant_id,
        holder_type: holder_type,
        holder_id: holder_id,
        slot: slot
      }
    end

    def holder_query_hash
      {
        tenant_id: tenant_id,
        holder_type: holder_type,
        holder_id: holder_id
      }
    end
  end
end
