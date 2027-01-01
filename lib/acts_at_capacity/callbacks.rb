# frozen_string_literal: true

module ActsAtCapacity
  module Callbacks
    ThresholdEvent = Data.define(:holder_type, :holder_id, :tenant_id, :date, :slot, :cap, :used,
                                 :remaining, :threshold, :reservation_id) do
      def to_h
        {
          event: :threshold_reached,
          holder_type: holder_type,
          holder_id: holder_id,
          tenant_id: tenant_id.empty? ? nil : tenant_id,
          date: date,
          slot: Scope.display_slot(slot),
          cap: cap,
          used: used,
          remaining: remaining,
          threshold: threshold,
          reservation_id: reservation_id
        }
      end
    end

    SoldOutEvent = Data.define(:holder_type, :holder_id, :tenant_id, :date, :slot, :cap, :used, :reservation_id) do
      def to_h
        {
          event: :sold_out,
          holder_type: holder_type,
          holder_id: holder_id,
          tenant_id: tenant_id.empty? ? nil : tenant_id,
          date: date,
          slot: Scope.display_slot(slot),
          cap: cap,
          used: used,
          reservation_id: reservation_id
        }
      end
    end

    HoldExpiredEvent = Data.define(:holder_type, :holder_id, :tenant_id, :date, :slot, :weight, :reservation_id,
                                   :owner_key, :expired_at) do
      def to_h
        {
          event: :hold_expired,
          holder_type: holder_type,
          holder_id: holder_id,
          tenant_id: tenant_id.empty? ? nil : tenant_id,
          date: date,
          slot: Scope.display_slot(slot),
          weight: weight,
          reservation_id: reservation_id,
          owner_key: owner_key,
          expired_at: expired_at
        }
      end
    end

    ForcedOverrideEvent = Data.define(:holder_type, :holder_id, :tenant_id, :date, :slot, :weight, :cap, :used,
                                      :reservation_id, :actor, :reason) do
      def to_h
        {
          event: :forced_override,
          holder_type: holder_type,
          holder_id: holder_id,
          tenant_id: tenant_id.empty? ? nil : tenant_id,
          date: date,
          slot: Scope.display_slot(slot),
          weight: weight,
          cap: cap,
          used: used,
          reservation_id: reservation_id,
          actor: actor,
          reason: reason
        }
      end
    end

    # Collects events inside a transaction and dispatches them only after commit.
    class Collector
      def initialize
        @events = []
      end

      def record(kind, event)
        @events << [kind, event]
      end

      def empty?
        @events.empty?
      end

      def merge!(other)
        @events.concat(other.drain!)
      end

      def drain!
        queued = @events.dup
        @events.clear
        queued
      end

      def flush!
        drain!.each { |kind, event| Callbacks.dispatch(kind, event) }
      end

      def clear!
        @events.clear
      end
    end

    # Defers callback dispatch until the outermost ActiveRecord transaction commits.
    class TransactionFlush
      def initialize(collector)
        @collector = collector
      end

      def has_transactional_callbacks? # rubocop:disable Naming/PredicatePrefix
        true
      end

      def trigger_transactional_callbacks?
        true
      end

      def before_committed!; end

      def committed!(*_args, **_kwargs)
        @collector.flush!
      end

      def rolledback!(*_args, **_kwargs)
        @collector.clear!
      end
    end

    module_function

    def dispatch(kind, event)
      config = ActsAtCapacity.configuration
      handlers = case kind
                 when :threshold_reached then config.threshold_callbacks
                 when :sold_out then config.sold_out_callbacks
                 when :hold_expired then config.hold_expired_callbacks
                 when :forced_override then config.forced_override_callbacks
                 else []
                 end
      handlers.each { |handler| handler.call(event) }
    end

    def queue_key
      :acts_at_capacity_callback_collector
    end

    def current_collector
      Thread.current[queue_key]
    end

    # Runs block with a nested collector. On clean return:
    # - merges into outer collector when nested inside another with_collector
    # - defers via add_transaction_record when an outer AR transaction is still open
    # - flushes immediately otherwise
    def with_collector(connection: nil)
      outer = Thread.current[queue_key]
      collector = Collector.new
      Thread.current[queue_key] = collector
      completed = false
      begin
        result = yield(collector)
        completed = true
        result
      ensure
        Thread.current[queue_key] = outer
        finalize_collector(collector, outer:, completed:, connection:)
      end
    end

    def finalize_collector(collector, outer:, completed:, connection:)
      return collector.clear! unless completed
      return outer.merge!(collector) if outer
      return if collector.empty?

      conn = connection || ActsAtCapacity::ApplicationRecord.connection
      if conn.respond_to?(:transaction_open?) && conn.transaction_open? && conn.respond_to?(:add_transaction_record)
        conn.add_transaction_record(TransactionFlush.new(collector))
      else
        collector.flush!
      end
    end

    def record(kind, event)
      if (collector = current_collector)
        collector.record(kind, event)
      else
        dispatch(kind, event)
      end
    end
  end
end
