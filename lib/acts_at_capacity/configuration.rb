# frozen_string_literal: true

module ActsAtCapacity
  class Configuration
    VALID_TENANCIES = %i[none column schema].freeze
    VALID_LOCK_ADAPTERS = %i[auto postgres_advisory sqlite_immediate mysql_bucket null].freeze

    attr_accessor :current_tenant,
                  :tenant_key,
                  :lock_timeout,
                  :default_time_zone,
                  :default_hold_ttl,
                  :default_low_capacity_threshold,
                  :require_force_reason,
                  :pricing_resolver,
                  :authenticate_admin,
                  :sqlite_busy_retries,
                  :sqlite_base_backoff,
                  :sqlite_intra_process_mutex

    attr_reader :tenancy,
                :lock_adapter,
                :threshold_callbacks,
                :sold_out_callbacks,
                :hold_expired_callbacks,
                :forced_override_callbacks

    def initialize
      @tenancy = :none
      @current_tenant = -> {}
      @tenant_key = -> {}
      @lock_adapter = :auto
      @lock_timeout = 5.seconds
      @default_time_zone = "UTC"
      @default_hold_ttl = 15.minutes
      @default_low_capacity_threshold = 0.8
      @require_force_reason = true
      @pricing_resolver = ->(holder:, date:, slot:, day:) {} # rubocop:disable Lint/UnusedBlockArgument
      @authenticate_admin = ->(controller) { controller.head(:forbidden) }
      @sqlite_busy_retries = 40
      @sqlite_base_backoff = 0.005
      @sqlite_intra_process_mutex = true

      @threshold_callbacks = []
      @sold_out_callbacks = []
      @hold_expired_callbacks = []
      @forced_override_callbacks = []
    end

    def tenancy=(value)
      sym = value.to_sym
      unless VALID_TENANCIES.include?(sym)
        raise ConfigurationError, "Invalid tenancy #{value.inspect}; expected one of #{VALID_TENANCIES.inspect}"
      end

      @tenancy = sym
    end

    def lock_adapter=(value)
      sym = value.to_sym
      unless VALID_LOCK_ADAPTERS.include?(sym)
        raise ConfigurationError, "Invalid lock_adapter #{value.inspect}; expected one of #{VALID_LOCK_ADAPTERS.inspect}"
      end

      @lock_adapter = sym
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
      @threshold_callbacks.clear
      @sold_out_callbacks.clear
      @hold_expired_callbacks.clear
      @forced_override_callbacks.clear
    end

    private

    def register_callback(list, callable, block)
      handler = block || callable
      raise ConfigurationError, "Callback handler must respond to #call" unless handler.respond_to?(:call)

      list << handler
    end
  end
end
