# frozen_string_literal: true

module ActsAtCapacity
  class Configuration
    VALID_TENANCIES = %i[none column schema].freeze
    VALID_LOCK_ADAPTERS = %i[auto postgres_advisory sqlite_immediate mysql_bucket null].freeze

    attr_accessor :current_tenant,
                  :tenant_key,
                  :require_force_reason,
                  :pricing_resolver,
                  :authenticate_admin,
                  :sqlite_intra_process_mutex

    attr_reader :tenancy,
                :lock_adapter,
                :lock_timeout,
                :default_time_zone,
                :default_hold_ttl,
                :default_low_capacity_threshold,
                :sqlite_busy_retries,
                :sqlite_base_backoff

    def initialize
      @mutex = Mutex.new
      @tenancy = :none
      @current_tenant = -> {}
      @tenant_key = -> {}
      @lock_adapter = :auto
      @lock_timeout = 5.seconds
      @default_time_zone = "UTC"
      @default_hold_ttl = 15.minutes
      @default_low_capacity_threshold = 0.8
      @require_force_reason = true
      @pricing_resolver = ->(holder:, date:, slot:, day:) {}
      @authenticate_admin = ->(controller) { controller.head(:forbidden) }
      @sqlite_busy_retries = 40
      @sqlite_base_backoff = 0.005
      @sqlite_intra_process_mutex = true

      @threshold_callbacks = []
      @sold_out_callbacks = []
      @hold_expired_callbacks = []
      @forced_override_callbacks = []
    end

    def threshold_callbacks = @mutex.synchronize { @threshold_callbacks.dup.freeze }
    def sold_out_callbacks = @mutex.synchronize { @sold_out_callbacks.dup.freeze }
    def hold_expired_callbacks = @mutex.synchronize { @hold_expired_callbacks.dup.freeze }
    def forced_override_callbacks = @mutex.synchronize { @forced_override_callbacks.dup.freeze }

    def tenancy=(value)
      unless value.respond_to?(:to_sym)
        raise ConfigurationError, "Invalid tenancy #{value.inspect}; expected one of #{VALID_TENANCIES.inspect}"
      end

      sym = value.to_sym
      unless VALID_TENANCIES.include?(sym)
        raise ConfigurationError, "Invalid tenancy #{value.inspect}; expected one of #{VALID_TENANCIES.inspect}"
      end

      @tenancy = sym
    end

    def lock_adapter=(value)
      unless value.respond_to?(:to_sym)
        raise ConfigurationError,
              "Invalid lock_adapter #{value.inspect}; expected one of #{VALID_LOCK_ADAPTERS.inspect}"
      end

      sym = value.to_sym
      unless VALID_LOCK_ADAPTERS.include?(sym)
        raise ConfigurationError,
              "Invalid lock_adapter #{value.inspect}; expected one of #{VALID_LOCK_ADAPTERS.inspect}"
      end

      @lock_adapter = sym
    end

    def default_time_zone=(value)
      zone_name = value.is_a?(ActiveSupport::TimeZone) ? value.name : value.to_s.strip
      if zone_name.empty? || ActiveSupport::TimeZone[zone_name].nil?
        raise ConfigurationError, "Unknown default_time_zone: #{value.inspect}"
      end

      @default_time_zone = zone_name
    end

    def default_hold_ttl=(value)
      valid_type = value.is_a?(Numeric) || value.is_a?(ActiveSupport::Duration)
      unless valid_type && value.to_f.finite? && value.to_f.positive?
        raise ConfigurationError, "default_hold_ttl must be a positive finite duration (got #{value.inspect})"
      end

      @default_hold_ttl = value
    end

    def lock_timeout=(value)
      valid_type = value.is_a?(Numeric) || value.is_a?(ActiveSupport::Duration)
      unless value.nil? || (valid_type && value.to_f.finite? && !value.to_f.negative?)
        raise ConfigurationError, "lock_timeout must be nil or a non-negative finite duration (got #{value.inspect})"
      end

      @lock_timeout = value
    end

    def default_low_capacity_threshold=(value)
      valid = value.nil? ||
              (value.is_a?(Integer) && value >= 0) ||
              (value.is_a?(Float) && value.finite? && value.between?(0.0, 1.0))
      unless valid
        raise ConfigurationError,
              "default_low_capacity_threshold must be nil, a Float in 0.0..1.0, " \
              "or a non-negative Integer (got #{value.inspect})"
      end

      @default_low_capacity_threshold = value
    end

    def sqlite_busy_retries=(value)
      unless value.is_a?(Integer) && value >= 0
        raise ConfigurationError, "sqlite_busy_retries must be a non-negative Integer (got #{value.inspect})"
      end

      @sqlite_busy_retries = value
    end

    def sqlite_base_backoff=(value)
      unless value.is_a?(Numeric) && value.to_f.finite? && value.to_f.positive?
        raise ConfigurationError, "sqlite_base_backoff must be a positive finite number (got #{value.inspect})"
      end

      @sqlite_base_backoff = value
    end

    def on_threshold_reached(callable = nil, &block)
      register_callback(@threshold_callbacks, callable, block)
    end

    def on_sold_out(callable = nil, &block)
      register_callback(@sold_out_callbacks, callable, block)
    end

    def on_hold_expired(callable = nil, &block)
      register_callback(@hold_expired_callbacks, callable, block)
    end

    def on_forced_override(callable = nil, &block)
      register_callback(@forced_override_callbacks, callable, block)
    end

    def clear_callbacks!
      @mutex.synchronize do
        @threshold_callbacks.clear
        @sold_out_callbacks.clear
        @hold_expired_callbacks.clear
        @forced_override_callbacks.clear
      end
    end

    private

    def register_callback(list, callable, block)
      raise ConfigurationError, "Pass either a callable argument or a block, not both" if callable && block

      handler = block || callable
      raise ConfigurationError, "Callback handler must respond to #call" unless handler.respond_to?(:call)

      @mutex.synchronize { list << handler }
    end
  end
end
