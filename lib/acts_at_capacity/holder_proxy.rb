# frozen_string_literal: true

module ActsAtCapacity
  # Shared delegation helpers for ActiveRecord models (via ActsAtCapacity::Model)
  # and standalone wrappers (via ActsAtCapacity::HolderProxy).
  module HolderAPI
    module ServiceDispatch
      module_function

      def constant_for(qualified_name)
        parts = qualified_name.split("::")
        parts.reduce(Object) do |mod, part|
          raise ConfigurationError, "#{qualified_name} is not loaded" unless mod.const_defined?(part, false)

          mod.const_get(part, false)
        end
      end

      def call_holder_method(qualified_name, method_name, holder, *, **)
        service = constant_for(qualified_name)
        if service.respond_to?(method_name)
          service.public_send(method_name, holder, *, **)
        else
          service.new(holder).public_send(method_name, *, **)
        end
      end
    end

    module CoreMethods
      def acts_at_capacity_config
        target = capacity_target_holder
        return target.acts_at_capacity_config unless target.equal?(self)

        {}
      end

      def capacity_parent
        target = capacity_target_holder
        return target.capacity_parent if !target.equal?(self) && target.respond_to?(:capacity_parent)

        nil
      end

      def capacity_time_zone(visited = Set.new)
        target = capacity_target_holder
        if !target.equal?(self) && target.respond_to?(:capacity_time_zone)
          return target.capacity_time_zone if target.method(:capacity_time_zone).arity.zero?

          return target.capacity_time_zone(visited)
        end

        ActsAtCapacity.configuration.default_time_zone
      end

      def capacity_slots
        target = capacity_target_holder
        return target.capacity_slots if !target.equal?(self) && target.respond_to?(:capacity_slots)

        []
      end

      def capacity_scope(slot: nil)
        Scope.for(capacity_target_holder, slot: slot)
      end

      def capacity_pricing(date, slot: nil, day: nil)
        resolver = ActsAtCapacity.configuration.pricing_resolver
        return nil unless resolver.respond_to?(:call)

        resolver.call(holder: capacity_target_holder, date: date, slot: slot, day: day)
      end

      private

      def capacity_target_holder
        self
      end
    end

    module LimitsMethods
      def capacity_rules
        ActsAtCapacity::Rule.for_holder(capacity_scope)
      end

      def set_weekday_cap!(weekdays, cap, slot: nil, metadata: {})
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Limits::Manager",
          :set_weekday_cap!,
          capacity_target_holder,
          weekdays,
          cap,
          slot: slot,
          metadata: metadata
        )
      end

      def set_date_cap!(date, cap, slot: nil, metadata: {})
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Limits::Manager",
          :set_date_cap!,
          capacity_target_holder,
          date,
          cap,
          slot: slot,
          metadata: metadata
        )
      end

      def set_window_cap!(name:, starts_on:, ends_on:, cap:, priority: 0, slot: nil, metadata: {})
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Limits::Manager",
          :set_window_cap!,
          capacity_target_holder,
          name: name,
          starts_on: starts_on,
          ends_on: ends_on,
          cap: cap,
          priority: priority,
          slot: slot,
          metadata: metadata
        )
      end

      def remove_cap!(date: nil, weekday: nil, window: nil, slot: nil)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Limits::Manager",
          :remove_cap!,
          capacity_target_holder,
          date: date,
          weekday: weekday,
          window: window,
          slot: slot
        )
      end

      def capacity_cap_for(date, slot: nil)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Limits::Resolver",
          :cap_for,
          capacity_target_holder,
          date,
          slot: slot
        )
      end

      def capacity_rule_for(date, slot: nil)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Limits::Resolver",
          :rule_for,
          capacity_target_holder,
          date,
          slot: slot
        )
      end
    end

    module CalendarMethods
      def capacity_exceptions
        ActsAtCapacity::Exception.for_holder(capacity_scope)
      end

      def capacity_calendar(from: nil, to: nil, slot: nil, now: Time.current,
                            include_pricing: true, lock_usage: false)
        grid_class = ServiceDispatch.constant_for("ActsAtCapacity::Calendar::Grid")
        holder = capacity_target_holder
        resolved_from, resolved_to = resolve_calendar_bounds(holder, from:, to:, now:)
        if grid_class.respond_to?(:build)
          grid_class.build(holder, from: resolved_from, to: resolved_to, slot: slot, now: now)
        else
          grid_class.new(holder, from: resolved_from, to: resolved_to, slot: slot, now: now,
                                 include_pricing: include_pricing, lock_usage: lock_usage)
        end
      end

      def resolve_calendar_bounds(holder, from:, to:, now:)
        start_date = if from
                       from.to_date
                     else
                       policy_class = ServiceDispatch.constant_for("ActsAtCapacity::Cutoffs::Policy")
                       policy_class.new(holder).today(now)
                     end
        end_date = to ? to.to_date : (start_date >> 3)
        [start_date, end_date]
      end

      def close_date!(date, slot: nil, reason: nil, actor: nil, metadata: {})
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Calendar::Exceptions",
          :close_date!,
          capacity_target_holder,
          date,
          slot: slot,
          reason: reason,
          actor: actor,
          metadata: metadata
        )
      end

      def open_date!(date, slot: nil, reason: nil, actor: nil, metadata: {})
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Calendar::Exceptions",
          :open_date!,
          capacity_target_holder,
          date,
          slot: slot,
          reason: reason,
          actor: actor,
          metadata: metadata
        )
      end

      def toggle_date!(date, slot: nil, reason: nil, actor: nil, metadata: {}, now: Time.current)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Calendar::Exceptions",
          :toggle_date!,
          capacity_target_holder,
          date,
          slot: slot,
          reason: reason,
          actor: actor,
          metadata: metadata,
          now: now
        )
      end

      def clear_date_exception!(date, slot: nil)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Calendar::Exceptions",
          :clear_date_exception!,
          capacity_target_holder,
          date,
          slot: slot
        )
      end
    end

    module CutoffsMethods
      def cutoff_at(date, slot: nil)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Cutoffs::Policy",
          :cutoff_at,
          capacity_target_holder,
          date,
          slot: slot
        )
      end

      def cutoff_passed?(date, slot: nil, now: Time.current, closed_dates: nil, open_predicate: nil)
        policy = ServiceDispatch.constant_for("ActsAtCapacity::Cutoffs::Policy").new(capacity_target_holder)
        kwargs = { slot: slot, now: now }
        kwargs[:closed_dates] = closed_dates unless closed_dates.nil?
        kwargs[:open_predicate] = open_predicate unless open_predicate.nil?
        policy.cutoff_passed?(date, **kwargs)
      end

      def earliest_available_date(from: nil, slot: nil, now: Time.current, max_days: 365, bookable_predicate: nil)
        holder = capacity_target_holder
        policy = ServiceDispatch.constant_for("ActsAtCapacity::Cutoffs::Policy").new(holder)
        start_date = (from || policy.today(now)).to_date
        scan_end = start_date + max_days
        grid = ServiceDispatch.constant_for("ActsAtCapacity::Calendar::Grid").new(
          holder, from: start_date, to: scan_end, slot: slot, now: now, include_pricing: false
        )
        grid.days.find do |day|
          day.bookable? && (!bookable_predicate || bookable_predicate.call(day.date))
        end&.date
      end
    end

    module LedgerMethods
      def capacity_reservations
        ActsAtCapacity::Reservation.for_holder(capacity_scope)
      end

      def capacity_ledger_entries
        ActsAtCapacity::LedgerEntry.for_holder(capacity_scope)
      end

      def claim_capacity!(date:, weight: 1, slot: nil, **)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Ledger::Claimer",
          :claim!,
          capacity_target_holder,
          date: date,
          weight: weight,
          slot: slot,
          **
        )
      end

      def claim_capacity(date:, weight: 1, slot: nil, **)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Ledger::Claimer",
          :claim,
          capacity_target_holder,
          date: date,
          weight: weight,
          slot: slot,
          **
        )
      end

      def claim_hold!(date:, weight: 1, slot: nil, **)
        ServiceDispatch.call_holder_method(
          "ActsAtCapacity::Ledger::Claimer",
          :claim_hold!,
          capacity_target_holder,
          date: date,
          weight: weight,
          slot: slot,
          **
        )
      end

      def capacity_ledger
        journal_class = ServiceDispatch.constant_for("ActsAtCapacity::Ledger::Journal")
        journal_class.new(capacity_target_holder)
      end
    end
  end

  # Standalone proxy wrapping any ActiveRecord record or GlobalHolder so callers
  # can use the full acts_at_capacity DSL without modifying the model class.
  class HolderProxy
    include HolderAPI::CoreMethods
    include HolderAPI::LimitsMethods
    include HolderAPI::CalendarMethods
    include HolderAPI::CutoffsMethods
    include HolderAPI::LedgerMethods

    attr_reader :holder

    def initialize(holder)
      @holder = holder.is_a?(HolderProxy) ? holder.holder : Scope.normalize_holder(holder)
    end

    def ==(other)
      other.is_a?(HolderProxy) &&
        acts_at_capacity_holder_type == other.acts_at_capacity_holder_type &&
        acts_at_capacity_holder_id == other.acts_at_capacity_holder_id
    end
    alias eql? ==

    def hash
      [HolderProxy, acts_at_capacity_holder_type, acts_at_capacity_holder_id].hash
    end

    def acts_at_capacity_holder_type
      Scope.extract_holder_identity(@holder).first
    end

    def acts_at_capacity_holder_id
      Scope.extract_holder_identity(@holder).last
    end

    def to_s
      "HolderProxy(#{acts_at_capacity_holder_type}:#{acts_at_capacity_holder_id})"
    end

    private

    def capacity_target_holder
      @holder
    end
  end
end
