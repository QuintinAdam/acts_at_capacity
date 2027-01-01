# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    module Operations
      module Support
        module_function

        def reload_for_update(reservation)
          adapter_name = reservation.class.connection.adapter_name.to_s.downcase
          adapter_name.include?("sqlite") ? reservation.reload : reservation.reload(lock: true)
        end

        def ensure_active!(reservation, now)
          if reservation.expired? || reservation.hold_expired?(now)
            raise HoldExpiredError.new(date: reservation.date, slot: reservation.slot_symbol)
          end
          return if reservation.active?(now)

          raise InvalidStateError.new(reason: "Reservation is no longer active (status: #{reservation.status})")
        end

        def reservation_chain(reservation)
          chain = [reservation]
          current = reservation
          while current.parent_reservation_id
            parent = current.parent_reservation
            break unless parent

            chain << parent
            current = parent
          end
          chain
        end

        def lock_targets_for_chain(reservation)
          reservation_chain(reservation).flat_map do |node|
            scope = node.scope
            scope.whole_day? ? [[scope, node.date]] : [[scope, node.date], [scope.to_whole_day, node.date]]
          end
        end

        def lock_targets_for_holders(chain, holders, date:, slot:)
          chain.each_with_index.flat_map do |node, idx|
            holder = holders[idx]
            if holder
              Claimer::HolderContext.lock_targets([holder], date: date, slot: slot, tenant_id: node.tenant_id)
            else
              scope = Scope.new(tenant_id: node.tenant_id, holder_type: node.holder_type,
                                holder_id: node.holder_id, slot: Scope.normalize_slot(slot))
              scope.whole_day? ? [[scope, date]] : [[scope, date], [scope.to_whole_day, date]]
            end
          end
        end

        def resolve_holder(reservation)
          return GlobalHolder.new(key: reservation.holder_id) if reservation.holder_type == "Global"

          reservation.holder_type.safe_constantize&.find_by(id: reservation.holder_id)
        end

        def check_adjustment_caps!(chain, holders, delta:, now:)
          chain.each_with_index do |node, idx|
            holder = holders[idx]
            next unless holder

            Claimer::RuleChecks.check_caps!(
              holder, date: node.date, slot: node.slot_symbol, weight: delta,
                      now: now, tenant_id: node.tenant_id
            )
          end
        end

        def build_chain_snapshots(chain, holders, date:, slot:, now:)
          chain.each_with_index.flat_map do |node, idx|
            holder = holders[idx]
            next [] unless holder

            Claimer::Events.capture_snapshots([holder], target_date: date, slot: slot,
                                                        now: now, tenant_id: node.tenant_id)
          end
        end

        def build_reschedule_snapshots(chain, holders, target_date:, target_slot:, same_date:, now:)
          chain_ids = chain.map(&:id)
          chain.each_with_index.flat_map do |node, idx|
            holder = holders[idx]
            next [] unless holder

            holder_reschedule_snapshots(holder, node, target_date: target_date, target_slot: target_slot,
                                                      same_date: same_date, chain_ids: chain_ids, now: now)
          end
        end

        def holder_reschedule_snapshots(holder, node, target_date:, target_slot:, same_date:, chain_ids:, now:)
          Claimer::HolderContext.target_scopes(holder, slot: target_slot, tenant_id: node.tenant_id).filter_map do |sc|
            next if same_date && sc.whole_day?

            {
              holder: holder,
              scope: sc,
              date: target_date,
              cap: Claimer::RuleChecks.effective_cap(holder, sc, target_date),
              prev_used: Claimer::RuleChecks.usage_for(sc, date: target_date, now: now,
                                                           exclude_ids: same_date ? chain_ids : []),
              threshold: Claimer::Events.threshold_for(holder)
            }
          end
        end

        def apply_weight_adjustment!(chain, delta:, force:, force_reason:, actor:, reason:)
          entry_reason = force ? (force_reason || reason) : reason
          chain.each do |node|
            node.update!(
              weight: node.weight + delta,
              forced: node.forced || force,
              force_reason: force ? force_reason : node.force_reason
            )
            record_entry(node, delta: delta, event_type: "adjusted",
                               forced: force, actor: actor, reason: entry_reason)
          end
        end

        def apply_reschedule!(chain, target_date:, target_slot:, force:, force_reason:, actor:, reason:)
          entry_reason = force ? (force_reason || reason) : reason
          chain.each do |node|
            old_date = node.date
            old_slot = node.slot
            weight = node.weight

            node.update!(
              date: target_date, slot: target_slot,
              forced: node.forced || force, force_reason: force ? force_reason : node.force_reason
            )
            record_entry(node, date: old_date, slot: old_slot, delta: -weight,
                               event_type: "rescheduled_out", forced: force, actor: actor, reason: entry_reason)
            record_entry(node, date: target_date, slot: target_slot, delta: weight,
                               event_type: "rescheduled_in", forced: force, actor: actor, reason: entry_reason)
          end
        end

        def emit_forced_event(snapshot, reservation, weight:, delta:, actor:, reason:)
          Callbacks.record(
            :forced_override,
            Callbacks::ForcedOverrideEvent.new(
              holder_type: reservation.holder_type, holder_id: reservation.holder_id,
              tenant_id: reservation.tenant_id, date: reservation.date, slot: reservation.slot,
              weight: weight, cap: snapshot&.dig(:cap),
              used: snapshot ? snapshot[:prev_used] + delta : weight,
              reservation_id: reservation.id, actor: actor, reason: reason
            )
          )
        end

        def record_entry(reservation, delta:, event_type:, date: nil, slot: nil,
                         forced: false, actor: nil, reason: nil)
          LedgerEntry.create!(
            tenant_id: reservation.tenant_id, reservation_id: reservation.id,
            holder_type: reservation.holder_type, holder_id: reservation.holder_id,
            date: date || reservation.date, slot: slot.nil? ? reservation.slot : slot,
            delta: delta, event_type: event_type, forced: forced,
            actor: actor, reason: reason, metadata: {}
          )
        end
      end

      module_function

      def lock_targets_for_chain(reservation)
        Support.lock_targets_for_chain(reservation)
      end

      def confirm!(reservation, reservable: nil, actor: nil, reason: nil, now: Time.current)
        normalized_actor = Claimer::HolderContext.normalize_actor(actor)
        res_type, res_id = Claimer::HolderContext.extract_reservable(reservable)

        Locking.with_locks(Support.lock_targets_for_chain(reservation)) do
          res = Support.reload_for_update(reservation)
          return res if res.confirmed?
          raise InvalidStateError.new(reason: "Cannot confirm a released reservation") if res.released?
          raise HoldExpiredError.new(date: res.date, slot: res.slot_symbol) if res.expired? || res.hold_expired?(now)

          Support.reservation_chain(res).each do |node|
            target = node.equal?(res) ? node : Support.reload_for_update(node)
            confirm_node!(target, res_type: res_type, res_id: res_id, actor: normalized_actor, reason: reason, now: now)
          end
          res
        end
      end

      def confirm_node!(node, res_type:, res_id:, actor:, reason:, now:)
        return if node.confirmed?
        raise InvalidStateError.new(reason: "Cannot confirm a released reservation") if node.released?
        raise HoldExpiredError.new(date: node.date, slot: node.slot_symbol) if node.expired? || node.hold_expired?(now)

        attrs = { status: "confirmed", expires_at: nil, confirmed_at: now }
        if res_type
          attrs[:reservable_type] = res_type
          attrs[:reservable_id] = res_id
        end
        node.update!(attrs)
        Support.record_entry(node, delta: 0, event_type: "confirmed", actor: actor, reason: reason)
      end

      def release!(reservation, actor: nil, reason: nil, now: Time.current)
        normalized_actor = Claimer::HolderContext.normalize_actor(actor)

        Locking.with_locks(Support.lock_targets_for_chain(reservation)) do
          res = Support.reload_for_update(reservation)
          return res if res.released?
          raise InvalidStateError.new(reason: "Cannot release an expired reservation") if res.expired?

          Support.reservation_chain(res).each do |node|
            target = node.equal?(res) ? node : Support.reload_for_update(node)
            next unless target.held? || target.confirmed?

            target.update!(status: "released", released_at: now)
            Support.record_entry(target, delta: -target.weight, event_type: "released",
                                         actor: normalized_actor, reason: reason)
          end
          res
        end
      end

      def extend!(reservation, ttl:, now: Time.current)
        raise ArgumentError, "ttl must be positive" unless ttl&.to_f&.positive?

        Locking.with_locks(Support.lock_targets_for_chain(reservation)) do
          res = Support.reload_for_update(reservation)
          raise HoldExpiredError.new(date: res.date, slot: res.slot_symbol) if res.expired? || res.hold_expired?(now)
          unless res.held?
            raise InvalidStateError.new(reason: "Only active holds can be extended (status: #{res.status})")
          end

          new_expiry = now + ttl
          Support.reservation_chain(res).each do |node|
            target = node.equal?(res) ? node : Support.reload_for_update(node)
            target.update!(expires_at: new_expiry) if target.held?
          end
          res
        end
      end

      def adjust_weight!(reservation, new_weight:, actor: nil, reason: nil,
                         force: false, force_reason: nil, now: Time.current)
        Claimer.validate_weight!(new_weight)
        Claimer.validate_force_reason!(force, force_reason)
        normalized_actor = Claimer::HolderContext.normalize_actor(actor)

        Locking.with_locks(Support.lock_targets_for_chain(reservation)) do
          perform_adjust_weight(Support.reload_for_update(reservation), new_weight: new_weight, actor: normalized_actor,
                                                                        reason: reason, force: force,
                                                                        force_reason: force_reason, now: now)
        end
      end

      def perform_adjust_weight(res, new_weight:, actor:, reason:, force:, force_reason:, now:)
        Support.ensure_active!(res, now)
        delta = new_weight - res.weight
        return res if delta.zero?

        chain = Support.reservation_chain(res)
        holders = chain.map { |node| Support.resolve_holder(node) }
        Support.check_adjustment_caps!(chain, holders, delta: delta, now: now) if delta.positive? && !force

        snapshots = Support.build_chain_snapshots(chain, holders, date: res.date, slot: res.slot_symbol, now: now)
        Support.apply_weight_adjustment!(chain, delta: delta, force: force, force_reason: force_reason,
                                                actor: actor, reason: reason)
        if force
          Support.emit_forced_event(snapshots.first, res, weight: new_weight, delta: delta,
                                                          actor: actor, reason: force_reason)
        end
        Claimer::Events.evaluate_thresholds(snapshots, weight_delta: delta, reservation: res)
        res
      end

      def reschedule!(reservation, to_date:, to_slot: :__keep__, actor: nil, reason: nil,
                      force: false, force_reason: nil, now: Time.current)
        Claimer.validate_force_reason!(force, force_reason)
        target_date = to_date.to_date
        target_slot = to_slot == :__keep__ ? reservation.slot_symbol : Scope.display_slot(to_slot)
        chain = Support.reservation_chain(reservation)
        holders = chain.map { |node| Support.resolve_holder(node) }
        targets = Support.lock_targets_for_chain(reservation) +
                  Support.lock_targets_for_holders(chain, holders, date: target_date, slot: target_slot)

        Locking.with_locks(targets) do
          perform_reschedule(Support.reload_for_update(reservation), target_date: target_date, target_slot: target_slot,
                                                                     actor: Claimer::HolderContext.normalize_actor(actor),
                                                                     reason: reason, force: force,
                                                                     force_reason: force_reason, now: now)
        end
      end

      def perform_reschedule(res, target_date:, target_slot:, actor:, reason:, force:, force_reason:, now:)
        Support.ensure_active!(res, now)
        normalized_slot = Scope.normalize_slot(target_slot)
        return res if res.date == target_date && res.slot == normalized_slot

        chain = Support.reservation_chain(res)
        holders = chain.map { |node| Support.resolve_holder(node) }
        same_date = res.date == target_date
        unless force
          Claimer::RuleChecks.validate_chain!(holders, target_date: target_date, slot: target_slot,
                                                       weight: res.weight, now: now, tenant_id: res.tenant_id,
                                                       exclude_ids: same_date ? chain.map(&:id) : [])
        end

        snapshots = Support.build_reschedule_snapshots(chain, holders, target_date: target_date,
                                                                       target_slot: target_slot,
                                                                       same_date: same_date, now: now)
        Support.apply_reschedule!(chain, target_date: target_date, target_slot: normalized_slot,
                                         force: force, force_reason: force_reason, actor: actor, reason: reason)
        if force
          Support.emit_forced_event(snapshots.first, res, weight: res.weight, delta: res.weight,
                                                          actor: actor, reason: force_reason)
        end
        Claimer::Events.evaluate_thresholds(snapshots, weight_delta: res.weight, reservation: res)
        res
      end
    end
  end
end
