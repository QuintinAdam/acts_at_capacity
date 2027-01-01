# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    module Claimer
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
          scope = Scope.for(holder, tenant_id: "")
          [scope.holder_type, scope.holder_id]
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

        def validate_chain!(chain, target_date:, slot:, weight:, now:, tenant_id:, exclude_ids: [])
          HolderContext.ancestor_chain(chain.first).each do |ancestor|
            check_closures!(ancestor, date: target_date, slot: slot, tenant_id: tenant_id, is_parent: true)
          end
          check_closures!(chain.first, date: target_date, slot: slot, tenant_id: tenant_id)

          chain.each_with_index do |holder, idx|
            if idx.positive?
              check_closures!(holder, date: target_date, slot: slot, tenant_id: tenant_id, is_parent: true)
            end
            check_cutoff!(holder, date: target_date, slot: slot, now: now, tenant_id: tenant_id)
            check_caps!(holder, date: target_date, slot: slot, weight: weight,
                                now: now, tenant_id: tenant_id, exclude_ids: exclude_ids)
          end
        end

        def check_closures!(holder, date:, slot:, tenant_id:, is_parent: false)
          error_class = is_parent ? ParentClosedError : DayClosedError
          slot_scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)
          exc = effective_exception(slot_scope, slot_scope.to_whole_day, date)
          if exc&.closed?
            raise error_class.new(holder: holder, date: date, slot: Scope.display_slot(slot), reason: exc.reason)
          end

          raise_if_zero_cap!(error_class, holder, slot_scope, date, slot)
          return if exc&.available

          usual = HolderContext.config(holder)[:usual_open_weekdays]
          return if usual.nil? || usual.include?(date.wday)

          raise error_class.new(holder: holder, date: date, slot: Scope.display_slot(slot), reason: "usual_closed")
        end

        def raise_if_zero_cap!(error_class, holder, slot_scope, date, slot)
          slot_cap = effective_cap(holder, slot_scope, date)
          day_cap = slot_scope.whole_day? ? slot_cap : effective_cap(holder, slot_scope.to_whole_day, date)
          return unless slot_cap&.zero? || day_cap&.zero?

          raise error_class.new(holder: holder, date: date, slot: Scope.display_slot(slot), reason: "cap is 0")
        end

        def effective_exception(slot_scope, day_scope, date)
          slot_exc = ActsAtCapacity::Exception.for_holder(slot_scope).for_slot(slot_scope.slot).find_by(date: date)
          return slot_exc if slot_exc || slot_scope.whole_day?

          ActsAtCapacity::Exception.for_holder(day_scope).for_slot("").find_by(date: date)
        end

        def check_cutoff!(holder, date:, slot:, now:, tenant_id:)
          if defined?(ActsAtCapacity::Cutoffs::Policy)
            policy = build_cutoff_policy(holder, tenant_id)
            if policy
              closed_dates = closed_exception_dates(holder, date: date, slot: slot, tenant_id: tenant_id)
              if policy.cutoff_passed?(date, slot: slot, now: now, closed_dates: closed_dates)
                raise CutoffPassedError.new(holder: holder, date: date, slot: Scope.display_slot(slot))
              end

              return
            end
          end

          fallback_check_cutoff!(holder, date: date, slot: slot, now: now)
        end

        def closed_exception_dates(holder, date:, slot:, tenant_id:)
          scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)
          from = [Date.current, date - 60].min
          to = [date, Date.current + 60].max
          ActsAtCapacity::Exception.for_holder(scope)
                                   .closed
                                   .where(slot: [scope.slot, ""].uniq, date: from..to)
                                   .pluck(:date)
                                   .to_set
        end

        def build_cutoff_policy(holder, _tenant_id)
          policy = ActsAtCapacity::Cutoffs::Policy.new(holder)
          policy.respond_to?(:cutoff_passed?) ? policy : nil
        rescue ArgumentError
          nil
        end

        def fallback_check_cutoff!(holder, date:, slot:, now:)
          zone = ActiveSupport::TimeZone[HolderContext.time_zone(holder)] || Time.zone || ActiveSupport::TimeZone["UTC"]
          now_local = now.in_time_zone(zone)
          display_slot = Scope.display_slot(slot)
          if date < now_local.to_date
            raise CutoffPassedError.new(holder: holder, date: date, slot: display_slot, reason: "date_in_past")
          end

          cutoff_time = compute_cutoff_time(HolderContext.config(holder)[:cutoff], date: date, slot: slot, zone: zone)
          if cutoff_time && now_local >= cutoff_time
            raise CutoffPassedError.new(holder: holder, date: date,
                                        slot: display_slot)
          end

          check_lead_time!(holder, date: date, display_slot: display_slot, now_local: now_local,
                                   cutoff_time: cutoff_time, zone: zone)
          check_lead_days!(holder, date: date, display_slot: display_slot, today: now_local.to_date)
        end

        def check_lead_time!(holder, date:, display_slot:, now_local:, cutoff_time:, zone:)
          lead_time = total_lead_time(holder)
          return unless lead_time&.positive?

          target_time = cutoff_time || zone.local(date.year, date.month, date.day, 23, 59, 59)
          return unless target_time < now_local + lead_time

          raise CutoffPassedError.new(holder: holder, date: date, slot: display_slot, reason: "min_lead_time")
        end

        def check_lead_days!(holder, date:, display_slot:, today:)
          lead_days = total_lead_days(holder)
          return unless lead_days.positive? && date < today + lead_days

          raise CutoffPassedError.new(holder: holder, date: date, slot: display_slot, reason: "min_lead_days")
        end

        def compute_cutoff_time(spec, date:, slot:, zone:)
          return nil if spec.nil?

          raw = resolve_cutoff_spec(spec, date: date, slot: slot)
          return nil if raw.nil?
          return raw.in_time_zone(zone) if raw.is_a?(Time) || raw.is_a?(ActiveSupport::TimeWithZone)

          hour, min = raw.to_s.split(":").map(&:to_i)
          zone.local(date.year, date.month, date.day, hour, min || 0)
        end

        def resolve_cutoff_spec(spec, date:, slot:)
          case spec
          when Hash then spec[date.wday] || spec[date.wday.to_s] || spec[:default] || spec["default"]
          when Proc then spec.arity == 1 ? spec.call(date) : spec.call(date, slot)
          else spec
          end
        end

        def total_lead_time(holder)
          durations = ([holder] + HolderContext.ancestor_chain(holder)).filter_map do |node|
            cfg = HolderContext.config(node)
            cfg[:min_lead_time] || cfg[:extra_lead_time]
          end
          durations.empty? ? nil : durations.sum(0.seconds)
        end

        def total_lead_days(holder)
          ([holder] + HolderContext.ancestor_chain(holder)).sum do |node|
            cfg = HolderContext.config(node)
            cfg[:min_lead_days].to_i + cfg[:extra_lead_days].to_i
          end
        end

        def check_caps!(holder, date:, slot:, weight:, now:, tenant_id:, exclude_ids: [])
          HolderContext.target_scopes(holder, slot: slot, tenant_id: tenant_id).each do |scope|
            cap = effective_cap(holder, scope, date)
            next if cap.nil?

            used = usage_for(scope, date: date, now: now, exclude_ids: exclude_ids)
            next if used + weight <= cap

            raise CapacityExceededError.new(
              holder: holder, date: date, slot: scope.slot_symbol, cap: cap,
              used: used, remaining: [cap - used, 0].max, requested_weight: weight
            )
          end
        end

        def effective_cap(holder, scope, date)
          if defined?(ActsAtCapacity::Limits::RuleSet)
            rule_set = build_rule_set(holder, scope)
            return rule_set.cap_for(date, slot: scope.slot_symbol) if rule_set
          end

          resolve_cap_from_rules(scope, date)
        end

        def build_rule_set(holder, scope)
          rule_set = ActsAtCapacity::Limits::RuleSet.new(holder, tenant_id: scope.tenant_id)
          rule_set.respond_to?(:cap_for) ? rule_set : nil
        rescue ArgumentError
          nil
        end

        def resolve_cap_from_rules(scope, date)
          rules = Rule.for_holder(scope).for_slot(scope.slot)
          date_rule = rules.date_rules.find_by(date: date)
          return date_rule.cap if date_rule

          window_rule = rules.window_rules
                             .where("starts_on <= ? AND ends_on >= ?", date, date)
                             .to_a
                             .min_by { |rule| [-rule.priority, rule.span_days, -rule.created_at.to_f, -rule.id.to_i] }
          return window_rule.cap if window_rule

          rules.weekday_rules.find_by(weekday: date.wday)&.cap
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

        def capture_snapshots(chain, target_date:, slot:, now:, tenant_id:, exclude_ids: [])
          chain.flat_map do |holder|
            HolderContext.target_scopes(holder, slot: slot, tenant_id: tenant_id).map do |scope|
              {
                holder: holder,
                scope: scope,
                date: target_date,
                cap: RuleChecks.effective_cap(holder, scope, target_date),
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
        target_date = date.to_date
        resolved_holder = Scope.normalize_holder(holder)
        resolved_ttl = normalized_status == "held" ? resolve_ttl(resolved_holder, ttl) : nil
        chain = HolderContext.cascade_chain(resolved_holder)
        targets = HolderContext.lock_targets(chain, date: target_date, slot: slot, tenant_id: tenant_id)

        Locking.with_locks(targets) do
          perform_claim(
            chain: chain, target_date: target_date, slot: slot, weight: weight,
            status: normalized_status, ttl: resolved_ttl, reservable: reservable,
            idempotency_key: idempotency_key, owner_key: owner_key,
            replace_owner_holds: replace_owner_holds, force: force,
            force_reason: force_reason, actor: actor, metadata: metadata,
            now: now, tenant_id: tenant_id
          )
        end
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
        return if weight.is_a?(Integer) && weight.positive?

        raise InvalidWeightError.new(requested_weight: weight)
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
        return explicit_ttl if explicit_ttl.present?

        HolderContext.config(holder)[:hold_ttl] || ActsAtCapacity.configuration.default_hold_ttl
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

        unless force
          RuleChecks.validate_chain!(chain, target_date: target_date, slot: slot, weight: weight,
                                            now: now, tenant_id: tenant_id)
        end

        snapshots = Events.capture_snapshots(chain, target_date: target_date, slot: slot,
                                                    now: now, tenant_id: tenant_id)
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

      def find_idempotent(scope, idempotency_key, date, slot, weight, status)
        return nil if idempotency_key.blank?

        existing = Reservation.for_holder(scope).find_by(idempotency_key: idempotency_key)
        return nil unless existing

        norm_slot = Scope.normalize_slot(slot)
        if existing.date == date && existing.slot == norm_slot && existing.weight == weight && existing.status == status
          return existing
        end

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
              event_type: "released", actor: actor, reason: reason, metadata: {}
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
        parent_res = nil
        child_res = nil

        chain.reverse.each_with_index do |holder, rev_idx|
          is_primary = rev_idx == chain.length - 1
          res = build_node_reservation(
            holder: holder, target_date: target_date, slot: slot, weight: weight, status: status,
            ttl: ttl, res_type: res_type, res_id: res_id,
            idempotency_key: is_primary ? idempotency_key : nil, owner_key: owner_key,
            parent_reservation_id: parent_res&.id, force: force, force_reason: force_reason,
            actor: actor, metadata: metadata, now: now, tenant_id: tenant_id
          )
          create_initial_entry!(res, event_type: event_type, force: force, force_reason: force_reason,
                                     actor: actor, metadata: metadata)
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
                                 idempotency_key:, owner_key:, parent_reservation_id:, force:, force_reason:,
                                 actor:, metadata:, now:, tenant_id:)
        scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)
        Reservation.create!(
          tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id,
          date: target_date, slot: scope.slot, weight: weight, status: status,
          expires_at: status == "held" ? now + ttl : nil, confirmed_at: status == "confirmed" ? now : nil,
          idempotency_key: idempotency_key, owner_key: owner_key,
          reservable_type: res_type, reservable_id: res_id,
          parent_reservation_id: parent_reservation_id, forced: force,
          force_reason: force ? force_reason : nil, actor: actor, metadata: metadata || {}
        )
      end

      def create_initial_entry!(res, event_type:, force:, force_reason:, actor:, metadata:)
        LedgerEntry.create!(
          tenant_id: res.tenant_id, reservation_id: res.id, holder_type: res.holder_type,
          holder_id: res.holder_id, date: res.date, slot: res.slot, delta: res.weight,
          event_type: event_type, forced: force, actor: actor,
          reason: force ? force_reason : nil, metadata: metadata || {}
        )
      end
    end
  end
end
