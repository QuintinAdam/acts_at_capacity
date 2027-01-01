# frozen_string_literal: true

module ActsAtCapacity
  module Callbacks
    ThresholdEvent = Data.define(:holder_type, :holder_id, :tenant_id, :date, :slot, :cap, :used, :remaining, :threshold,
                                 :reservation_id) do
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

      def flush!
        queued = @events.dup
        @events.clear
        queued.each { |kind, event| Callbacks.dispatch(kind, event) }
      end

      def clear!
        @events.clear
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

    def with_collector
      outer = Thread.current[queue_key]
      return yield(outer) if outer

      collector = Collector.new
      Thread.current[queue_key] = collector
      committed = false
      begin
        result = yield(collector)
        committed = true
        result
      ensure
        Thread.current[queue_key] = nil
        if committed
          collector.flush!
        else
          collector.clear!
        end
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
