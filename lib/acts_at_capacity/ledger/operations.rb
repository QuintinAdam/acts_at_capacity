# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    module Operations
      module Support
        MAX_LOCK_RETRIES = 5

        module_function

        def reload_for_update(reservation)
          adapter_name = reservation.class.connection.adapter_name.to_s.downcase
          adapter_name.include?("sqlite") ? reservation.reload : reservation.reload(lock: true)
        end

        def with_fresh_chain_locks(reservation, extra_targets_builder: nil)
          attempts = 0
          loop do
            snapshot = attempts.zero? ? reservation : reservation.reload
            chain = reservation_chain(snapshot)
            targets = lock_targets_for_nodes(chain)
            targets += extra_targets_builder.call(chain) if extra_targets_builder
            expected_keys = Locking::Base.sorted_keys(targets).to_set

            stale = false
            result = Locking.with_locks(targets) do
              reloaded = reload_for_update(snapshot)
              fresh_chain = reservation_chain(reloaded)
              fresh_targets = lock_targets_for_nodes(fresh_chain)
              fresh_targets += extra_targets_builder.call(fresh_chain) if extra_targets_builder
              fresh_keys = Locking::Base.sorted_keys(fresh_targets).to_set

              if fresh_keys.subset?(expected_keys)
                yield(reloaded, fresh_chain)
              else
                stale = true
                nil
              end
            end
            return result unless stale

            attempts += 1
            if attempts > MAX_LOCK_RETRIES
              raise LockTimeoutError.new(reason: "Reservation changed concurrently too many times; retry operation")
            end
          end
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
          seen = Set[reservation.id]
          while current.parent_reservation_id
            parent = current.parent_reservation
            break if parent.nil? || seen.include?(parent.id)

            seen << parent.id
            chain << parent
            current = parent
          end
          chain
        end

        def lock_targets_for_nodes(chain)
          chain.flat_map do |node|
            scope = node.scope
            scope.whole_day? ? [[scope, node.date]] : [[scope, node.date], [scope.to_whole_day, node.date]]
          end
        end

        def lock_targets_for_chain(reservation)
          lock_targets_for_nodes(reservation_chain(reservation))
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

          klass = reservation.holder_type.safe_constantize
          record = klass&.find_by(id: reservation.holder_id)
          if record.nil?
            raise ConfigurationError,
                  "Cannot resolve capacity holder #{reservation.holder_type}:#{reservation.holder_id} " \
                  "for reservation #{reservation.id}"
          end

          if Tenancy.mode == :column && record.respond_to?(:tenant_id) &&
             record.tenant_id.to_s != reservation.tenant_id.to_s
            raise ConfigurationError,
                  "Resolved holder #{reservation.holder_type}:#{reservation.holder_id} tenant mismatch " \
                  "(expected #{reservation.tenant_id.inspect}, got #{record.tenant_id.inspect})"
          end

          record
        end

        def check_adjustment_caps!(chain, holders, delta:, now:)
          chain.each_with_index do |node, idx|
            Claimer::RuleChecks.check_caps!(
              holders[idx], date: node.date, slot: node.slot_symbol, weight: delta,
                            now: now, tenant_id: node.tenant_id
            )
          end
        end

        def build_chain_snapshots(chain, holders, date:, slot:, now:)
          chain.each_with_index.flat_map do |node, idx|
            Claimer::Events.capture_snapshots([holders[idx]], target_date: date, slot: slot,
                                                              now: now, tenant_id: node.tenant_id)
          end
        end

        def build_reschedule_snapshots(chain, holders, target_date:, target_slot:, same_date:, now:)
          chain_ids = chain.map(&:id)
          chain.each_with_index.flat_map do |node, idx|
            holder_reschedule_snapshots(holders[idx], node, target_date: target_date, target_slot: target_slot,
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

        def apply_weight_adjustment!(chain, delta:, force:, force_reason:, actor:, reason:, now:)
          entry_reason = force ? (force_reason || reason) : reason
          chain.each_with_index do |node, idx|
            target = idx.zero? ? node : reload_for_update(node)
            target.update!(
              weight: target.weight + delta,
              forced: target.forced || force,
              force_reason: force ? force_reason : target.force_reason
            )
            record_entry(target, delta: delta, event_type: "adjusted",
                                 forced: force, actor: actor, reason: entry_reason, now: now)
          end
        end

        def apply_reschedule!(chain, target_date:, target_slot:, force:, force_reason:, actor:, reason:, now:)
          entry_reason = force ? (force_reason || reason) : reason
          chain.each_with_index do |node, idx|
            target = idx.zero? ? node : reload_for_update(node)
            old_date = target.date
            old_slot = target.slot
            weight = target.weight

            target.update!(
              date: target_date, slot: target_slot,
              forced: target.forced || force, force_reason: force ? force_reason : target.force_reason
            )
            record_entry(target, date: old_date, slot: old_slot, delta: -weight,
                                 event_type: "rescheduled_out", forced: force, actor: actor,
                                 reason: entry_reason, now: now)
            record_entry(target, date: target_date, slot: target_slot, delta: weight,
                                 event_type: "rescheduled_in", forced: force, actor: actor,
                                 reason: entry_reason, now: now)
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
                         forced: false, actor: nil, reason: nil, now: Time.current)
          LedgerEntry.create!(
            tenant_id: reservation.tenant_id, reservation_id: reservation.id,
            holder_type: reservation.holder_type, holder_id: reservation.holder_id,
            date: date || reservation.date, slot: slot.nil? ? reservation.slot : slot,
            delta: delta, event_type: event_type, forced: forced,
            actor: actor, reason: reason, metadata: {}, created_at: now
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

        Support.with_fresh_chain_locks(reservation) do |res, chain|
          return res if res.confirmed?
          raise InvalidStateError.new(reason: "Cannot confirm a released reservation") if res.released?
          raise HoldExpiredError.new(date: res.date, slot: res.slot_symbol) if res.expired? || res.hold_expired?(now)

          chain.each do |node|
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
        Support.record_entry(node, delta: 0, event_type: "confirmed", actor: actor, reason: reason, now: now)
      end

      def release!(reservation, actor: nil, reason: nil, now: Time.current)
        normalized_actor = Claimer::HolderContext.normalize_actor(actor)

        Support.with_fresh_chain_locks(reservation) do |res, chain|
          return res if res.released?
          raise InvalidStateError.new(reason: "Cannot release an expired reservation") if res.expired?

          chain.each do |node|
            target = node.equal?(res) ? node : Support.reload_for_update(node)
            next unless target.held? || target.confirmed?

            target.update!(status: "released", released_at: now)
            Support.record_entry(target, delta: -target.weight, event_type: "released",
                                         actor: normalized_actor, reason: reason, now: now)
          end
          res
        end
      end

      def extend!(reservation, ttl:, now: Time.current)
        Claimer.validate_ttl!(ttl)

        Support.with_fresh_chain_locks(reservation) do |res, chain|
          raise HoldExpiredError.new(date: res.date, slot: res.slot_symbol) if res.expired? || res.hold_expired?(now)
          unless res.held?
            raise InvalidStateError.new(reason: "Only active holds can be extended (status: #{res.status})")
          end

          new_expiry = now + ttl
          chain.each do |node|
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

        Support.with_fresh_chain_locks(reservation) do |res, chain|
          perform_adjust_weight(res, chain: chain, new_weight: new_weight, actor: normalized_actor,
                                     reason: reason, force: force, force_reason: force_reason, now: now)
        end
      end

      def perform_adjust_weight(res, chain:, new_weight:, actor:, reason:, force:, force_reason:, now:)
        Support.ensure_active!(res, now)
        delta = new_weight - res.weight
        return res if delta.zero?

        holders = chain.map { |node| Support.resolve_holder(node) }
        Support.check_adjustment_caps!(chain, holders, delta: delta, now: now) if delta.positive? && !force

        snapshots = Support.build_chain_snapshots(chain, holders, date: res.date, slot: res.slot_symbol, now: now)
        Support.apply_weight_adjustment!(chain, delta: delta, force: force, force_reason: force_reason,
                                                actor: actor, reason: reason, now: now)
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
        extra_builder = lambda do |chain|
          resolved_slot = to_slot == :__keep__ ? chain.first.slot_symbol : Scope.display_slot(to_slot)
          holders = chain.map { |node| Support.resolve_holder(node) }
          Support.lock_targets_for_holders(chain, holders, date: target_date, slot: resolved_slot)
        end

        Support.with_fresh_chain_locks(reservation, extra_targets_builder: extra_builder) do |res, chain|
          resolved_slot = to_slot == :__keep__ ? res.slot_symbol : Scope.display_slot(to_slot)
          perform_reschedule(res, chain: chain, target_date: target_date, target_slot: resolved_slot,
                                  actor: Claimer::HolderContext.normalize_actor(actor),
                                  reason: reason, force: force, force_reason: force_reason, now: now)
        end
      end

      def perform_reschedule(res, chain:, target_date:, target_slot:, actor:, reason:, force:, force_reason:, now:)
        Support.ensure_active!(res, now)
        normalized_slot = Scope.normalize_slot(target_slot)
        return res if res.date == target_date && res.slot == normalized_slot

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
                                         force: force, force_reason: force_reason, actor: actor,
                                         reason: reason, now: now)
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
