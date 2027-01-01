# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    module Claimer # rubocop:disable Metrics/ModuleLength
      REASON_MAP = {
        CapacityExceededError => :capacity_exceeded,
        DayClosedError => :day_closed,
        ParentClosedError => :parent_closed,
        CutoffPassedError => :cutoff_passed,
        IdempotencyConflictError => :idempotency_conflict,
        HoldExpiredError => :hold_expired,
        InvalidStateError => :invalid_state,
        InvalidWeightError => :invalid_weight,
        LockTimeoutError => :lock_timeout,
        ForceReasonRequiredError => :force_reason_required,
        ConfigurationError => :configuration_error
      }.freeze

      module HolderContext
        module_function

        def config(holder)
          holder.respond_to?(:acts_at_capacity_config) ? (holder.acts_at_capacity_config || {}) : {}
        end

        def parent(holder)
          holder.respond_to?(:capacity_parent) ? holder.capacity_parent : nil
        end

        def time_zone(holder)
          tz = holder.capacity_time_zone if holder.respond_to?(:capacity_time_zone)
          tz = resolve_time_zone_config(holder) if tz.blank?
          tz.presence || ActsAtCapacity.configuration.default_time_zone
        end

        def resolve_time_zone_config(holder)
          raw = config(holder)[:time_zone]
          return raw.call(holder) if raw.respond_to?(:call)
          return holder.public_send(raw) if raw.is_a?(Symbol) && holder.respond_to?(raw)

          raw
        end

        def cascade_chain(holder)
          chain = [holder]
          seen = Set[identity_key(holder)]
          current = holder
          while config(current)[:cascade_to_parent]
            next_parent = parent(current)
            break if next_parent.nil? || seen.include?(identity_key(next_parent))

            seen << identity_key(next_parent)
            chain << next_parent
            current = next_parent
          end
          chain
        end

        def ancestor_chain(holder)
          ancestors = []
          seen = Set[identity_key(holder)]
          current = holder
          while (next_parent = parent(current))
            break if seen.include?(identity_key(next_parent))

            seen << identity_key(next_parent)
            ancestors << next_parent
            current = next_parent
          end
          ancestors
        end

        def identity_key(holder)
          Scope.extract_holder_identity(Scope.normalize_holder(holder))
        end

        def target_scopes(holder, slot:, tenant_id:)
          primary = Scope.for(holder, slot: slot, tenant_id: tenant_id)
          primary.whole_day? ? [primary] : [primary, primary.to_whole_day]
        end

        def lock_targets(holders, date:, slot:, tenant_id:)
          holders.flat_map do |holder|
            target_scopes(holder, slot: slot, tenant_id: tenant_id).map { |scope| [scope, date] }
          end
        end

        def normalize_actor(actor)
          return nil if actor.nil?
          return actor.to_s if actor.is_a?(String) || actor.is_a?(Symbol)
          return "#{actor.class.name}:#{actor.id}" if actor.respond_to?(:id)

          actor.to_s
        end

        def extract_reservable(reservable)
          return [nil, nil] if reservable.nil? || !reservable.respond_to?(:id)

          klass = reservable.class.respond_to?(:base_class) ? reservable.class.base_class : reservable.class
          [klass.name, reservable.id.to_s]
        end
      end

      module RuleChecks
        module_function

        def validate_chain!(chain, target_date:, slot:, weight:, now:, tenant_id:, exclude_ids: [], rule_sets: {})
          ancestors = HolderContext.ancestor_chain(chain.first)
          ancestors.each do |ancestor|
            rs = rule_sets[HolderContext.identity_key(ancestor)] ||= build_rule_set(ancestor, target_date, tenant_id)
            check_closures!(ancestor, date: target_date, slot: slot, tenant_id: tenant_id,
                                      is_parent: true, rule_set: rs)
          end
          primary = chain.first
          primary_rs = rule_sets[HolderContext.identity_key(primary)] ||= build_rule_set(primary, target_date,
                                                                                         tenant_id)
          check_closures!(primary, date: target_date, slot: slot, tenant_id: tenant_id, rule_set: primary_rs)

          chain.each do |holder|
            rs = rule_sets[HolderContext.identity_key(holder)] ||= build_rule_set(holder, target_date, tenant_id)
            check_cutoff!(holder, date: target_date, slot: slot, now: now, tenant_id: tenant_id)
            check_caps!(holder, date: target_date, slot: slot, weight: weight,
                                now: now, tenant_id: tenant_id, exclude_ids: exclude_ids, rule_set: rs)
          end
        end

        def check_closures!(holder, date:, slot:, tenant_id:, is_parent: false, rule_set: nil)
          error_class = is_parent ? ParentClosedError : DayClosedError
          slot_scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)
          exc = effective_exception(slot_scope, slot_scope.to_whole_day, date)
          if exc&.closed?
            raise error_class.new(holder: holder, date: date, slot: Scope.display_slot(slot), reason: exc.reason)
          end

          rs = rule_set || build_rule_set(holder, date, tenant_id)
          raise_if_zero_cap!(error_class, holder, slot_scope, date, slot, rule_set: rs)
          return if exc&.available

          usual = Cutoffs::Policy.new(holder).usual_open_weekdays
          return if usual.include?(date.wday)

          raise error_class.new(holder: holder, date: date, slot: Scope.display_slot(slot), reason: "usual_closed")
        end

        def raise_if_zero_cap!(error_class, holder, slot_scope, date, slot, rule_set: nil)
          rs = rule_set || build_rule_set(holder, date, slot_scope.tenant_id)
          slot_cap = rs.cap_for(date, slot: slot_scope.slot_symbol)
          day_cap = slot_scope.whole_day? ? slot_cap : rs.cap_for(date, slot: nil)
          return unless slot_cap&.zero? || day_cap&.zero?

          raise error_class.new(holder: holder, date: date, slot: Scope.display_slot(slot), reason: "cap is 0")
        end

        def effective_exception(slot_scope, day_scope, date)
          slot_exc = ActsAtCapacity::Exception.for_holder(slot_scope).for_slot(slot_scope.slot).find_by(date: date)
          return slot_exc if slot_exc || slot_scope.whole_day?

          ActsAtCapacity::Exception.for_holder(day_scope).for_slot("").find_by(date: date)
        end

        def check_cutoff!(holder, date:, slot:, now:, tenant_id:)
          policy = Cutoffs::Policy.new(holder)
          open_pred = if policy.effective_min_lead_days.positive?
                        build_lead_time_open_predicate(holder, policy, date: date, slot: slot, now: now,
                                                                       tenant_id: tenant_id)
                      end
          return unless policy.cutoff_passed?(date, slot: slot, now: now, open_predicate: open_pred)

          raise CutoffPassedError.new(holder: holder, date: date, slot: Scope.display_slot(slot))
        end

        # Mirrors Calendar::Grid#open_for_lead_time? across the full ancestor chain
        # so Claimer, Grid, and earliest_available_date agree on min_lead_days.
        def build_lead_time_open_predicate(holder, policy, date:, slot:, now:, tenant_id:)
          chain = [holder] + HolderContext.ancestor_chain(holder)
          norm_slot = Scope.normalize_slot(slot)
          from = [policy.today(now), date].min
          # Buffer enough forward days for long closure streaks without hardcoding Date.current.
          to = [date, from + (policy.effective_min_lead_days * 4) + 60].max
          context = preload_lead_time_context(chain, from:, to:, slot:, norm_slot:, tenant_id:)

          lambda do |candidate|
            chain.all? { |node| node_open_for_lead_time?(node, candidate, slot:, norm_slot:, context:) }
          end
        end

        def preload_lead_time_context(chain, from:, to:, slot:, norm_slot:, tenant_id:)
          slots = ["", norm_slot].uniq
          chain.each_with_object({ rule_sets: {}, exceptions: {}, policies: {} }) do |node, ctx|
            node_scope = Scope.for(node, slot: slot, tenant_id: tenant_id)
            key = [node_scope.holder_type, node_scope.holder_id]
            ctx[:rule_sets][key] = Limits::RuleSet.new(node, from: from, to: to, tenant_id: tenant_id)
            ctx[:policies][key] = Cutoffs::Policy.new(node)
            excs = ActsAtCapacity::Exception.for_holder(node_scope).where(slot: slots, date: from..to).to_a
            ctx[:exceptions][key] = excs.each_with_object({}) { |exc, acc| (acc[exc.date] ||= {})[exc.slot] = exc }
          end
        end

        def node_open_for_lead_time?(node, candidate, slot:, norm_slot:, context:)
          key = HolderContext.identity_key(node)
          slot_map = context[:exceptions].dig(key, candidate)
          eff_exc = slot_map && (slot_map[norm_slot] || (norm_slot.empty? ? nil : slot_map[""]))
          return false if eff_exc&.closed?
          return false if context[:rule_sets][key].closed_by_cap?(candidate, slot: slot)
          return true if eff_exc&.available?

          context[:policies][key].usual_open_weekdays.include?(candidate.wday)
        end

        def check_caps!(holder, date:, slot:, weight:, now:, tenant_id:, exclude_ids: [], rule_set: nil)
          rs = rule_set || build_rule_set(holder, date, tenant_id)
          HolderContext.target_scopes(holder, slot: slot, tenant_id: tenant_id).each do |scope|
            cap = rs.cap_for(date, slot: scope.slot_symbol)
            next if cap.nil?

            used = usage_for(scope, date: date, now: now, exclude_ids: exclude_ids)
            next if used + weight <= cap

            raise CapacityExceededError.new(
              holder: holder, date: date, slot: scope.slot_symbol, cap: cap,
              used: used, remaining: [cap - used, 0].max, requested_weight: weight
            )
          end
        end

        def effective_cap(holder, scope, date, rule_set: nil)
          rs = rule_set || build_rule_set(holder, date, scope.tenant_id)
          rs.cap_for(date, slot: scope.slot_symbol)
        end

        def build_rule_set(holder, date, tenant_id)
          ActsAtCapacity::Limits::RuleSet.new(holder, from: date, to: date, tenant_id: tenant_id)
        end

        def usage_for(scope, date:, now:, exclude_ids: [])
          rel = Reservation.for_holder(scope).where(date: date).active_at(now)
          rel = rel.for_slot(scope.slot) unless scope.whole_day?
          rel = rel.where.not(id: exclude_ids) if exclude_ids.any?

          Locking.adapter.locking_read? ? rel.lock("FOR UPDATE").pluck(:weight).sum : rel.sum(:weight)
        end
      end

      module Events
        module_function

        def capture_snapshots(chain, target_date:, slot:, now:, tenant_id:, exclude_ids: [], rule_sets: {})
          chain.flat_map do |holder|
            rs = rule_sets[HolderContext.identity_key(holder)] ||= RuleChecks.build_rule_set(holder, target_date,
                                                                                             tenant_id)
            HolderContext.target_scopes(holder, slot: slot, tenant_id: tenant_id).map do |scope|
              {
                holder: holder,
                scope: scope,
                date: target_date,
                cap: RuleChecks.effective_cap(holder, scope, target_date, rule_set: rs),
                prev_used: RuleChecks.usage_for(scope, date: target_date, now: now, exclude_ids: exclude_ids),
                threshold: threshold_for(holder)
              }
            end
          end
        end

        def threshold_for(holder)
          cfg = HolderContext.config(holder)
          return cfg[:low_capacity_threshold] if cfg.key?(:low_capacity_threshold)

          ActsAtCapacity.configuration.default_low_capacity_threshold
        end

        def emit_claim_events(snapshots, weight:, reservation:, force:, force_reason:, actor:)
          if force
            emit_forced_override(snapshots.first, weight: weight, reservation: reservation,
                                                  actor: actor, reason: force_reason)
          end
          evaluate_thresholds(snapshots, weight_delta: weight, reservation: reservation)
        end

        def emit_forced_override(snapshot, weight:, reservation:, actor:, reason:)
          Callbacks.record(
            :forced_override,
            Callbacks::ForcedOverrideEvent.new(
              holder_type: reservation.holder_type, holder_id: reservation.holder_id,
              tenant_id: reservation.tenant_id, date: reservation.date, slot: reservation.slot,
              weight: weight, cap: snapshot&.dig(:cap),
              used: snapshot ? snapshot[:prev_used] + weight : weight,
              reservation_id: reservation.id, actor: actor, reason: reason
            )
          )
        end

        def evaluate_thresholds(snapshots, weight_delta:, reservation:)
          return unless weight_delta.positive?

          snapshots.each do |snap|
            evaluate_single_snapshot(snap, weight_delta: weight_delta, reservation: reservation)
          end
        end

        def evaluate_single_snapshot(snap, weight_delta:, reservation:)
          cap = snap[:cap]
          return if cap.nil? || cap <= 0

          prev_used = snap[:prev_used]
          new_used = prev_used + weight_delta
          new_remaining = [cap - new_used, 0].max
          record_threshold_event(snap, new_used, new_remaining, reservation) if threshold_crossed?(
            prev_used: prev_used, new_used: new_used, cap: cap, threshold: snap[:threshold]
          )
          return unless [cap - prev_used, 0].max.positive? && new_remaining.zero?

          scope = snap[:scope]
          Callbacks.record(
            :sold_out,
            Callbacks::SoldOutEvent.new(
              holder_type: scope.holder_type, holder_id: scope.holder_id, tenant_id: scope.tenant_id,
              date: snap[:date], slot: scope.slot, cap: cap, used: new_used, reservation_id: reservation.id
            )
          )
        end

        def record_threshold_event(snap, new_used, new_remaining, reservation)
          scope = snap[:scope]
          Callbacks.record(
            :threshold_reached,
            Callbacks::ThresholdEvent.new(
              holder_type: scope.holder_type, holder_id: scope.holder_id, tenant_id: scope.tenant_id,
              date: snap[:date], slot: scope.slot, cap: snap[:cap], used: new_used,
              remaining: new_remaining, threshold: snap[:threshold], reservation_id: reservation.id
            )
          )
        end

        def threshold_crossed?(prev_used:, new_used:, cap:, threshold:)
          return false if threshold.nil?

          if threshold.is_a?(Float)
            (prev_used.to_f / cap) < threshold && (new_used.to_f / cap) >= threshold
          elsif threshold.is_a?(Integer)
            (cap - prev_used) > threshold && (cap - new_used) <= threshold
          else
            false
          end
        end
      end

      module_function

      def claim!(holder, date:, slot: nil, weight: 1, status: "confirmed", ttl: nil,
                 reservable: nil, idempotency_key: nil, owner_key: nil,
                 replace_owner_holds: false, force: false, force_reason: nil,
                 actor: nil, metadata: {}, now: Time.current, tenant_id: :__unset__)
        validate_weight!(weight)
        validate_force_reason!(force, force_reason)
        normalized_status = normalize_status!(status)
        normalized_idem = normalize_idempotency_key(idempotency_key)
        target_date = date.to_date
        resolved_holder = Scope.normalize_holder(holder)
        resolved_ttl = normalized_status == "held" ? resolve_ttl(resolved_holder, ttl) : nil
        chain = HolderContext.cascade_chain(resolved_holder)
        primary_scope = Scope.for(chain.first, slot: slot, tenant_id: tenant_id)
        targets = HolderContext.lock_targets(chain, date: target_date, slot: slot, tenant_id: tenant_id)
        targets << Locking::Base.canonical_idempotency_key(primary_scope, normalized_idem) if normalized_idem

        Locking.with_locks(targets) do
          perform_claim(
            chain: chain, target_date: target_date, slot: slot, weight: weight,
            status: normalized_status, ttl: resolved_ttl, reservable: reservable,
            idempotency_key: normalized_idem, owner_key: owner_key,
            replace_owner_holds: replace_owner_holds, force: force,
            force_reason: force_reason, actor: actor, metadata: metadata,
            now: now, tenant_id: tenant_id
          )
        end
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
        # Resolve after the failed transaction has rolled back so partial writes cannot commit
        # and PostgreSQL never hits PG::InFailedSqlTransaction (25P02).
        raise unless normalized_idem.present? && idempotency_uniqueness_error?(e)

        existing = find_idempotent(primary_scope, normalized_idem, target_date, slot, weight, normalized_status)
        return existing if existing

        raise
      end

      def claim(holder, **)
        Result.new(success: true, reservation: claim!(holder, **), error: nil, reason: nil)
      rescue ActsAtCapacity::Error => e
        Result.new(success: false, reservation: nil, error: e, reason: reason_for(e))
      end

      def claim_hold!(holder, ttl: nil, **)
        resolved_holder = Scope.normalize_holder(holder)
        claim!(resolved_holder, **, status: "held", ttl: resolve_ttl(resolved_holder, ttl))
      end

      def reason_for(error)
        REASON_MAP.fetch(error.class) do
          error.class.name.demodulize.delete_suffix("Error").underscore.to_sym
        end
      end

      def validate_weight!(weight)
        return if weight.is_a?(Integer) && weight.positive? && weight <= 2_147_483_647

        raise InvalidWeightError.new(requested_weight: weight)
      end

      def validate_ttl!(ttl)
        valid_type = ttl.is_a?(Numeric) || ttl.is_a?(ActiveSupport::Duration)
        return if valid_type && ttl.to_f.finite? && ttl.to_f.positive?

        raise ArgumentError, "ttl must be a positive finite duration (got #{ttl.inspect})"
      end

      def normalize_idempotency_key(key)
        return nil if key.nil?

        key.to_s.strip.presence
      end

      def idempotency_fingerprint(date:, slot:, weight:, status:)
        Digest::SHA256.hexdigest(JSON.generate([date.iso8601, Scope.normalize_slot(slot), weight, status]))
      end

      def validate_force_reason!(force, force_reason)
        return unless force && ActsAtCapacity.configuration.require_force_reason
        return if force_reason.present?

        raise ForceReasonRequiredError
      end

      def normalize_status!(status)
        str = status.to_s
        return str if %w[confirmed held].include?(str)

        raise InvalidStateError.new(reason: "Unsupported initial reservation status: #{status.inspect}")
      end

      def resolve_ttl(holder, explicit_ttl)
        raw = if explicit_ttl.nil?
                HolderContext.config(holder)[:hold_ttl] || ActsAtCapacity.configuration.default_hold_ttl
              else
                explicit_ttl
              end
        validate_ttl!(raw)
        raw
      end

      def perform_claim(chain:, target_date:, slot:, weight:, status:, ttl:, reservable:,
                        idempotency_key:, owner_key:, replace_owner_holds:, force:,
                        force_reason:, actor:, metadata:, now:, tenant_id:)
        primary_scope = Scope.for(chain.first, slot: slot, tenant_id: tenant_id)
        normalized_actor = HolderContext.normalize_actor(actor)
        existing = find_idempotent(primary_scope, idempotency_key, target_date, slot, weight, status)
        return existing if existing

        if replace_owner_holds && owner_key.present?
          release_owner_holds!(primary_scope, date: target_date, owner_key: owner_key,
                                              actor: normalized_actor, now: now)
        end

        rule_sets = {}
        unless force
          RuleChecks.validate_chain!(chain, target_date: target_date, slot: slot, weight: weight,
                                            now: now, tenant_id: tenant_id, rule_sets: rule_sets)
        end

        snapshots = Events.capture_snapshots(chain, target_date: target_date, slot: slot,
                                                    now: now, tenant_id: tenant_id, rule_sets: rule_sets)
        reservation = create_chain!(
          chain: chain, target_date: target_date, slot: slot, weight: weight, status: status,
          ttl: ttl, reservable: reservable, idempotency_key: idempotency_key, owner_key: owner_key,
          force: force, force_reason: force_reason, actor: normalized_actor, metadata: metadata,
          now: now, tenant_id: tenant_id
        )
        Events.emit_claim_events(snapshots, weight: weight, reservation: reservation,
                                            force: force, force_reason: force_reason, actor: normalized_actor)
        reservation
      end

      def idempotency_uniqueness_error?(error)
        return true if error.is_a?(ActiveRecord::RecordNotUnique)

        error.is_a?(ActiveRecord::RecordInvalid) &&
          error.record.errors.of_kind?(:idempotency_key, :taken)
      end

      def find_idempotent(scope, idempotency_key, date, slot, weight, status)
        return nil if idempotency_key.blank?

        existing = Reservation.for_holder(scope).find_by(idempotency_key: idempotency_key)
        return nil unless existing

        requested_fp = idempotency_fingerprint(date: date, slot: slot, weight: weight, status: status)
        matches = if existing.idempotency_fingerprint.present?
                    existing.idempotency_fingerprint == requested_fp
                  else
                    existing.date == date && existing.slot == Scope.normalize_slot(slot) &&
                      existing.weight == weight && existing.status == status
                  end
        return existing if matches

        raise IdempotencyConflictError.new(
          date: date, slot: Scope.display_slot(slot), requested_weight: weight, existing_reservation: existing
        )
      end

      def release_owner_holds!(scope, date:, owner_key:, actor:, now:)
        holds = Reservation.for_holder(scope).for_slot(scope.slot)
                           .where(date: date, owner_key: owner_key).active_holds_at(now)
        holds.find_each { |hold| release_with_ancestors!(hold, actor: actor, reason: "replaced_by_owner", now: now) }
      end

      def release_with_ancestors!(reservation, actor:, reason:, now:)
        current = reservation
        while current
          current = Operations::Support.reload_for_update(current)
          if current.active?(now)
            current.update!(status: "released", released_at: now)
            LedgerEntry.create!(
              tenant_id: current.tenant_id, reservation_id: current.id, holder_type: current.holder_type,
              holder_id: current.holder_id, date: current.date, slot: current.slot, delta: -current.weight,
              event_type: "released", actor: actor, reason: reason, metadata: {}, created_at: now
            )
          end
          current = current.parent_reservation
        end
      end

      def create_chain!(chain:, target_date:, slot:, weight:, status:, ttl:, reservable:,
                        idempotency_key:, owner_key:, force:, force_reason:, actor:,
                        metadata:, now:, tenant_id:)
        res_type, res_id = HolderContext.extract_reservable(reservable)
        event_type = initial_event_type(status, force)
        fingerprint = if idempotency_key.present?
                        idempotency_fingerprint(date: target_date, slot: slot, weight: weight, status: status)
                      end
        parent_res = nil
        child_res = nil

        chain.reverse.each_with_index do |holder, rev_idx|
          is_primary = rev_idx == chain.length - 1
          res = build_node_reservation(
            holder: holder, target_date: target_date, slot: slot, weight: weight, status: status,
            ttl: ttl, res_type: res_type, res_id: res_id,
            idempotency_key: is_primary ? idempotency_key : nil,
            idempotency_fingerprint: is_primary ? fingerprint : nil,
            owner_key: owner_key,
            parent_reservation_id: parent_res&.id, force: force, force_reason: force_reason,
            actor: actor, metadata: metadata, now: now, tenant_id: tenant_id
          )
          create_initial_entry!(res, event_type: event_type, force: force, force_reason: force_reason,
                                     actor: actor, metadata: metadata, now: now)
          parent_res = res
          child_res = res if is_primary
        end
        child_res
      end

      def initial_event_type(status, force)
        return "forced_override" if force

        status == "held" ? "held" : "claimed"
      end

      def build_node_reservation(holder:, target_date:, slot:, weight:, status:, ttl:, res_type:, res_id:,
                                 idempotency_key:, idempotency_fingerprint:, owner_key:, parent_reservation_id:,
                                 force:, force_reason:, actor:, metadata:, now:, tenant_id:)
        scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)
        Reservation.create!(
          tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
          date: target_date, slot: scope.slot, weight: weight, status: status,
          expires_at: status == "held" ? now + ttl : nil, confirmed_at: status == "confirmed" ? now : nil,
          idempotency_key: idempotency_key, idempotency_fingerprint: idempotency_fingerprint, owner_key: owner_key,
          reservable_type: res_type, reservable_id: res_id,
          parent_reservation_id: parent_reservation_id, forced: force,
          force_reason: force ? force_reason : nil, actor: actor, metadata: metadata || {}
        )
      end

      def create_initial_entry!(res, event_type:, force:, force_reason:, actor:, metadata:, now:)
        LedgerEntry.create!(
          tenant_id: res.tenant_id, reservation_id: res.id, holder_type: res.holder_type,
          holder_id: res.holder_id, date: res.date, slot: res.slot, delta: res.weight,
          event_type: event_type, forced: force, actor: actor,
          reason: force ? force_reason : nil, metadata: metadata || {}, created_at: now
        )
      end
    end
  end
end
