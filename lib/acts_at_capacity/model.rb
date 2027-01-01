# frozen_string_literal: true

require "active_support/concern"
require "active_support/core_ext/class/attribute"
require_relative "holder_proxy"

module ActsAtCapacity
  # ActiveRecord concern exposing the `acts_at_capacity` class macro.
  module Model
    extend ActiveSupport::Concern

    VALID_MODULES = %i[limits calendar cutoffs ledger].freeze

    DEFAULT_OPTIONS = {
      time_zone: nil,
      usual_open_weekdays: [0, 1, 2, 3, 4, 5, 6].freeze,
      slots: [].freeze,
      cutoff: nil,
      min_lead_time: nil,
      min_lead_days: 0,
      skip_closed_days: true,
      skip_weekends: false,
      hold_ttl: nil,
      low_capacity_threshold: nil,
      parent: nil,
      cascade_to_parent: false,
      extra_lead_time: nil,
      extra_lead_days: 0,
      modules: VALID_MODULES
    }.freeze

    MODULE_MIXINS = {
      limits: HolderAPI::LimitsMethods,
      calendar: HolderAPI::CalendarMethods,
      cutoffs: HolderAPI::CutoffsMethods,
      ledger: HolderAPI::LedgerMethods
    }.freeze

    class_methods do
      def acts_at_capacity(**options)
        validate_acts_at_capacity_options!(options)
        modules = normalize_acts_at_capacity_modules(options.fetch(:modules, VALID_MODULES))
        merged = DEFAULT_OPTIONS.merge(options).merge(modules: modules).freeze

        class_attribute :acts_at_capacity_options, instance_writer: false, default: DEFAULT_OPTIONS
        self.acts_at_capacity_options = merged

        include InstanceCoreMethods

        modules.each { |mod| include MODULE_MIXINS.fetch(mod) }
      end

      private

      def validate_acts_at_capacity_options!(options)
        unknown = options.keys - DEFAULT_OPTIONS.keys
        return if unknown.empty?

        raise ConfigurationError, "Unknown acts_at_capacity option(s): #{unknown.map(&:inspect).join(", ")}"
      end

      def normalize_acts_at_capacity_modules(raw_modules)
        list = Array(raw_modules).map(&:to_sym).uniq
        invalid = list - VALID_MODULES
        if list.empty? || invalid.any?
          raise ConfigurationError,
                "Invalid acts_at_capacity modules #{raw_modules.inspect}; " \
                "expected non-empty subset of #{VALID_MODULES.inspect}"
        end

        list.freeze
      end
    end

    module InstanceCoreMethods
      include HolderAPI::CoreMethods

      def acts_at_capacity_config
        opts = self.class.acts_at_capacity_options
        cfg = ActsAtCapacity.configuration
        opts.merge(
          hold_ttl: opts[:hold_ttl] || cfg.default_hold_ttl,
          low_capacity_threshold: opts[:low_capacity_threshold] || cfg.default_low_capacity_threshold
        )
      end

      def capacity_parent
        resolve_capacity_option(self.class.acts_at_capacity_options[:parent])
      end

      def capacity_time_zone
        raw = resolve_capacity_option(self.class.acts_at_capacity_options[:time_zone])
        return raw.to_s unless raw.nil? || raw.to_s.strip.empty?

        parent_tz = capacity_parent&.capacity_time_zone if capacity_parent.respond_to?(:capacity_time_zone)
        return parent_tz unless parent_tz.nil? || parent_tz.to_s.strip.empty?

        ActsAtCapacity.configuration.default_time_zone
      end

      def capacity_slots
        raw = resolve_capacity_option(self.class.acts_at_capacity_options[:slots])
        return [] if raw.nil?

        Array(raw).map(&:to_sym)
      end

      private

      def resolve_capacity_option(value)
        case value
        when Symbol then public_send(value)
        when Proc then value.arity.zero? ? instance_exec(&value) : value.call(self)
        else value
        end
      end
    end
  end
end
