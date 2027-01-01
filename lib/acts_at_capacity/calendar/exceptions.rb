# frozen_string_literal: true

module ActsAtCapacity
  module Calendar
    module Exceptions
      module_function

      def close_date!(holder, date, slot: nil, reason: nil, actor: nil, metadata: {}, tenant_id: :__unset__)
        upsert_exception!(
          holder,
          date.to_date,
          slot:,
          available: false,
          reason:,
          actor:,
          metadata:,
          tenant_id:
        )
      end

      def open_date!(holder, date, slot: nil, reason: nil, actor: nil, metadata: {}, tenant_id: :__unset__)
        target_date = date.to_date
        normalized_holder = Scope.normalize_holder(holder)
        ensure_parent_open!(normalized_holder, target_date, slot:, tenant_id:)
        ensure_not_zero_cap!(normalized_holder, target_date, slot:, tenant_id:)

        upsert_exception!(
          normalized_holder,
          target_date,
          slot:,
          available: true,
          reason:,
          actor:,
          metadata:,
          tenant_id:
        )
      end

      def toggle_date!(holder, date, slot: nil, reason: nil, actor: nil, metadata: {}, tenant_id: :__unset__,
                       now: Time.current)
        target_date = date.to_date
        grid = Grid.new(
          holder,
          from: target_date,
          to: target_date,
          slot:,
          now:,
          tenant_id:,
          include_pricing: false
        )
        day = grid.day(target_date)
        return nil unless day

        case day.toggle_action
        when :close
          close_date!(holder, target_date, slot:, reason:, actor:, metadata:, tenant_id:)
        when :open
          open_date!(holder, target_date, slot:, reason:, actor:, metadata:, tenant_id:)
        when :undo
          clear_date_exception!(holder, target_date, slot:, tenant_id:)
        end
      end

      def clear_date_exception!(holder, date, slot: nil, tenant_id: :__unset__)
        scope = Scope.for(holder, slot:, tenant_id:)
        record = ActsAtCapacity::Exception.find_by(scope.to_query_hash.merge(date: date.to_date))
        return nil unless record

        record.destroy!
      end

      def upsert_exception!(holder, date, slot:, available:, reason:, actor:, metadata:, tenant_id:)
        scope = Scope.for(holder, slot:, tenant_id:)
        retried = false
        begin
          ActsAtCapacity::Exception.transaction(requires_new: true) do
            record = ActsAtCapacity::Exception.find_or_initialize_by(scope.to_query_hash.merge(date:))
            record.assign_attributes(
              available:,
              reason:,
              actor: normalize_actor(actor),
              metadata: metadata || {}
            )
            record.save!
            record
          end
        rescue ActiveRecord::RecordNotUnique
          raise if retried

          retried = true
          retry
        end
      end

      def ensure_not_zero_cap!(holder, date, slot:, tenant_id:)
        return unless defined?(ActsAtCapacity::Limits::RuleSet)

        rule_set = Limits::RuleSet.new(holder, from: date, to: date, tenant_id:)
        return unless rule_set.closed_by_cap?(date, slot:)

        raise DayClosedError.new(
          holder:,
          date:,
          slot: Scope.display_slot(slot),
          reason: "cap is 0; raise the cap rule before opening this date"
        )
      end

      def ensure_parent_open!(holder, date, slot:, tenant_id:)
        policy = Cutoffs::Policy.new(holder)
        parent = policy.parent_holder
        return unless parent

        parent_policy = policy.parent_policy
        check_now = [Time.current, parent_policy.time_zone.local(date.year, date.month, date.day, 0, 0, 0)].min
        parent_day = Grid.new(
          parent,
          from: date,
          to: date,
          slot:,
          now: check_now,
          tenant_id:,
          include_pricing: false
        ).day(date)

        return unless parent_day && (parent_day.closed? || parent_day.cap&.zero?)

        raise ParentClosedError.new(
          holder:,
          date:,
          slot: Scope.display_slot(slot),
          reason: parent_day.state.to_s
        )
      end

      def normalize_actor(actor)
        return nil if actor.nil?
        return actor.to_s if actor.is_a?(String) || actor.is_a?(Symbol)
        return "#{actor.class.name}:#{actor.id}" if actor.respond_to?(:id)

        actor.to_s
      end
    end
  end
end
