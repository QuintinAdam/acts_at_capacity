# frozen_string_literal: true

module ActsAtCapacity
  module Calendar
    class Grid # rubocop:disable Metrics/ClassLength
      attr_reader :holder, :from, :to, :slot, :now, :policy

      def initialize(holder, from: nil, to: nil, slot: nil, now: Time.current, tenant_id: :__unset__,
                     include_pricing: true, lock_usage: false)
        @holder = Scope.normalize_holder(holder)
        @now = now
        @policy = Cutoffs::Policy.new(@holder)
        @from = from ? from.to_date : @policy.today(@now)
        @to = to ? to.to_date : (@from >> 3)
        @slot = Scope.display_slot(slot)
        @normalized_slot = Scope.normalize_slot(slot)
        @tenant_id = tenant_id
        @include_pricing = include_pricing
        @lock_usage = lock_usage
        @loaded = false
        reload!
      end

      def days = @days || []
      def day(date) = @days_by_date[date.to_date]
      def months = days.map { |d| d.date.beginning_of_month }.uniq
      def changes = days.reject { |d| d.exception.nil? }
      def over_days = days.select(&:over?)
      def any_bookable? = days.any?(&:bookable?)

      def reload!
        @chain = build_holder_chain
        @rules_by_scope = {}
        @exceptions_by_scope = {}
        @usage_by_scope = {}
        @days = []
        @days_by_date = {}

        if @from <= @to
          load_batch_data!
          @days = (@from..@to).map { |date| build_day_for_index(0, date, include_pricing: @include_pricing) }
          @days.each { |d| @days_by_date[d.date] = d }
        end

        @loaded = true
        self
      end

      private

      def build_holder_chain
        chain = []
        seen = Set.new
        current_holder = @holder
        current_policy = @policy

        while current_holder
          scope = Scope.for(current_holder, slot: @slot, tenant_id: @tenant_id)
          key = holder_key_for(scope)
          break if seen.include?(key)

          seen << key
          chain << { holder: current_holder, scope: scope, key: key, policy: current_policy }
          current_holder = current_policy.parent_holder
          current_policy = current_policy.parent_policy
        end

        chain
      end

      def holder_key_for(scope) = [scope.tenant_id, scope.holder_type, scope.holder_id]
      def holder_key_from_record(record) = [record.tenant_id, record.holder_type, record.holder_id]
      def slots_to_load = @slots_to_load ||= ["", @normalized_slot].uniq

      def earliest_load_date
        return @from unless @chain.any? { |entry| entry[:policy].effective_min_lead_days.positive? }

        earliest_today = @chain.map { |entry| entry[:policy].today(@now) }.min
        [@from, earliest_today].min
      end

      def load_batch_data!
        scopes = @chain.pluck(:scope)
        load_from = earliest_load_date
        load_rules!(scopes, load_from)
        load_exceptions!(scopes, load_from)
        load_usage!(scopes)
      end

      def scope_relation(model, scopes)
        scopes.map { |sc| model.for_holder(sc) }.reduce(:or)
      end

      def load_rules!(scopes, load_from)
        relation = scope_relation(ActsAtCapacity::Rule, scopes).where(slot: slots_to_load)
        filtered = relation.where(rule_kind: "weekday")
                           .or(relation.where(rule_kind: "date", date: load_from..@to))
                           .or(relation.where(rule_kind: "window")
                                       .where("starts_on <= ? AND ends_on >= ?", @to, load_from))

        filtered.to_a.each do |rule|
          hkey = holder_key_from_record(rule)
          slot_bucket = (@rules_by_scope[hkey] ||= {})
          index = (slot_bucket[rule.slot] ||= { dates: {}, windows: [], weekdays: {} })
          store_rule(index, rule)
        end
      end

      def store_rule(index, rule)
        case rule.rule_kind
        when "date" then index[:dates][rule.date] = rule
        when "window" then index[:windows] << rule
        when "weekday" then index[:weekdays][rule.weekday] = rule
        end
      end

      def load_exceptions!(scopes, load_from)
        relation = scope_relation(ActsAtCapacity::Exception, scopes)
                   .where(date: load_from..@to, slot: slots_to_load)

        relation.to_a.each do |exc|
          hkey = holder_key_from_record(exc)
          date_bucket = (@exceptions_by_scope[hkey] ||= {})
          slot_bucket = (date_bucket[exc.date] ||= {})
          slot_bucket[exc.slot] = exc
        end
      end

      def load_usage!(scopes)
        relation = scope_relation(ActsAtCapacity::Reservation, scopes)
                   .where(date: @from..@to)
                   .active_at(@now)

        if lock_rows_in_ruby?
          aggregate_locked_usage(relation)
        else
          aggregate_grouped_usage(relation)
        end
      end

      def lock_rows_in_ruby?
        return false unless @lock_usage

        adapter = ActsAtCapacity::ApplicationRecord.connection.adapter_name.downcase
        adapter.include?("postgres") || adapter.include?("mysql")
      end

      def aggregate_locked_usage(relation)
        relation.lock.pluck(:tenant_id, :holder_type, :holder_id, :date, :slot, :status, :weight).each do |row|
          record_usage([row[0], row[1], row[2]], row[3], row[4], row[5], row[6].to_i)
        end
      end

      def aggregate_grouped_usage(relation)
        counts = relation.group(:tenant_id, :holder_type, :holder_id, :date, :slot, :status).sum(:weight)
        counts.each do |(tenant_id, holder_type, holder_id, date, slot, status), total|
          record_usage([tenant_id, holder_type, holder_id], date, slot, status, total.to_i)
        end
      end

      def record_usage(hkey, date, slot, status, total)
        by_date = (@usage_by_scope[hkey] ||= {})
        bucket = (by_date[date] ||= { all: { held: 0, confirmed: 0 }, slots: {} })
        add_status_usage(bucket[:all], status, total)
        slot_bucket = (bucket[:slots][slot] ||= { held: 0, confirmed: 0 })
        add_status_usage(slot_bucket, status, total)
      end

      def add_status_usage(target, status, total)
        if status == "held"
          target[:held] += total
        elsif status == "confirmed"
          target[:confirmed] += total
        end
      end

      def build_day_for_index(index, date, include_pricing:)
        entry = @chain[index]
        parent_entry = @chain[index + 1]
        parent_day = parent_entry ? build_day_for_index(index + 1, date, include_pricing: false) : nil

        attrs = resolve_day_attributes(entry, index, date, parent_day)
        day = Day.new(**attrs)
        include_pricing ? apply_pricing(entry[:holder], day) : day
      end

      def resolve_day_attributes(entry, index, date, parent_day)
        hkey = entry[:key]
        policy = entry[:policy]
        cap = resolve_cap(hkey, date, @normalized_slot)
        whole_day_cap = @slot.nil? ? cap : resolve_cap(hkey, date, "")
        own_exc, eff_exc = resolve_exceptions(hkey, date)
        day_usage = @usage_by_scope.dig(hkey, date)
        slot_usage = usage_bucket(day_usage, @slot.nil? ? nil : @normalized_slot)
        whole_day_usage = @slot.nil? ? slot_usage : usage_bucket(day_usage, nil)
        held = slot_usage[:held]
        confirmed = slot_usage[:confirmed]
        used = held + confirmed
        remaining = effective_remaining(
          entry:, cap:, used:, whole_day_cap:, whole_day_used: whole_day_usage[:held] + whole_day_usage[:confirmed],
          parent_day:
        )
        cutoff_time = policy.cutoff_at(date, slot: @slot)
        usual_open = policy.usual_open_weekdays.include?(date.wday)
        state = evaluate_state(
          entry:, index:, date:, parent_day:, cap:, whole_day_cap:,
          remaining:, exception: eff_exc, usual_open:
        )
        toggle = resolve_toggle_action(
          state:, own_exc:, eff_exc:, cap:, whole_day_cap:, usual_open:
        )

        {
          date:, slot: @slot, state:, cap:, used:, held:, confirmed:,
          remaining:, exception: eff_exc, toggle_action: toggle,
          cutoff_at: cutoff_time, pricing: nil, parent_day:
        }
      end

      def usage_bucket(day_usage, slot_key)
        return { held: 0, confirmed: 0 } unless day_usage

        if slot_key.nil?
          day_usage[:all]
        else
          day_usage[:slots][slot_key] || { held: 0, confirmed: 0 }
        end
      end

      def effective_remaining(entry:, cap:, used:, whole_day_cap:, whole_day_used:, parent_day:)
        slot_rem = cap.nil? ? nil : [cap - used, 0].max
        day_rem = whole_day_cap.nil? ? nil : [whole_day_cap - whole_day_used, 0].max
        cascades = entry[:holder].respond_to?(:acts_at_capacity_config) &&
                   entry[:holder].acts_at_capacity_config&.dig(:cascade_to_parent)
        parent_rem = cascades && parent_day ? parent_day.remaining : nil
        [slot_rem, day_rem, parent_rem].compact.min
      end

      def evaluate_state(entry:, index:, date:, parent_day:, cap:, whole_day_cap:, remaining:, exception:, usual_open:)
        return :past if date < entry[:policy].today(@now)
        return :parent_closed if parent_blocked?(parent_day)
        return :closed if day_closed?(exception, cap, whole_day_cap)
        return :usual_closed if !usual_open && !exception&.available?
        return :cutoff_passed if date_cutoff_passed?(entry, index, date)
        return :full if remaining&.zero?

        !usual_open && exception&.available? ? :opened : :open
      end

      def parent_blocked?(parent_day)
        parent_day && (parent_day.past? || parent_day.closed? || parent_day.cap&.zero?)
      end

      def day_closed?(exception, cap, whole_day_cap)
        exception&.closed? || cap&.zero? || whole_day_cap&.zero?
      end

      def date_cutoff_passed?(entry, index, date)
        policy = entry[:policy]
        open_pred = policy.effective_min_lead_days.positive? ? ->(d) { open_for_lead_time?(index, d) } : nil
        policy.cutoff_passed?(date, slot: @slot, now: @now, open_predicate: open_pred)
      end

      def open_for_lead_time?(index, date)
        entry = @chain[index]
        parent_entry = @chain[index + 1]
        return false if parent_entry && !open_for_lead_time?(index + 1, date)

        hkey = entry[:key]
        _own_exc, eff_exc = resolve_exceptions(hkey, date)
        return false if eff_exc&.closed?

        cap = resolve_cap(hkey, date, @normalized_slot)
        whole_day_cap = @slot.nil? ? cap : resolve_cap(hkey, date, "")
        return false if cap&.zero? || whole_day_cap&.zero?
        return true if eff_exc&.available?

        entry[:policy].usual_open_weekdays.include?(date.wday)
      end

      def resolve_toggle_action(state:, own_exc:, eff_exc:, cap:, whole_day_cap:, usual_open:)
        return nil if %i[past parent_closed].include?(state)
        return :undo if own_exc
        return nil if cap&.zero? || whole_day_cap&.zero?
        return nil if eff_exc
        return :open unless usual_open

        :close
      end

      def resolve_exceptions(hkey, date)
        slot_map = @exceptions_by_scope.dig(hkey, date)
        return [nil, nil] unless slot_map

        own_exc = slot_map[@normalized_slot]
        eff_exc = @slot.nil? ? own_exc : (own_exc || slot_map[""])
        [own_exc, eff_exc]
      end

      def resolve_cap(hkey, date, normalized_slot)
        index = @rules_by_scope.dig(hkey, normalized_slot)
        return nil unless index

        rule = pick_rule(index, date)
        rule&.cap
      end

      def pick_rule(index, date)
        date_rule = index[:dates][date]
        return date_rule if date_rule

        window_rule = pick_window_rule(index[:windows], date)
        return window_rule if window_rule

        index[:weekdays][date.wday]
      end

      def pick_window_rule(windows, date)
        matching = windows.select { |r| date.between?(r.starts_on, r.ends_on) }
        return nil if matching.empty?

        matching.min_by { |rule| Limits::RuleSet.window_sort_key(rule) }
      end

      def apply_pricing(holder, day)
        resolver = ActsAtCapacity.configuration.pricing_resolver
        return day unless resolver.respond_to?(:call)

        pricing = resolver.call(holder:, date: day.date, slot: day.slot, day:)
        pricing.nil? ? day : day.with(pricing:)
      end
    end
  end
end
