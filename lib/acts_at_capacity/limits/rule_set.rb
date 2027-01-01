# frozen_string_literal: true

module ActsAtCapacity
  module Limits
    # Batch-loads all Rule rows for a holder (and optional date range) in a single
    # SQL query and resolves effective rules according to strict precedence:
    #   1. Specific date rule (rule_kind == "date")
    #   2. Named window rule (rule_kind == "window"): highest priority, narrowest span, newest created_at, highest id
    #   3. Weekday default rule (rule_kind == "weekday")
    #   4. Unlimited (nil)
    class RuleSet
      attr_reader :holder, :scope, :from, :to

      def self.coerce_date(value)
        return value if value.instance_of?(Date)
        return value.to_date if value.is_a?(Date) || value.is_a?(Time)
        return value.to_date if defined?(ActiveSupport::TimeWithZone) && value.is_a?(ActiveSupport::TimeWithZone)
        return Date.parse(value) if value.is_a?(String)

        raise ArgumentError, "Expected a Date, Time, or date String (got #{value.inspect})"
      end

      def initialize(holder, from: nil, to: nil, tenant_id: :__unset__)
        @holder = Scope.normalize_holder(holder)
        @scope = Scope.for(@holder, tenant_id: tenant_id)
        @from = from.nil? ? nil : self.class.coerce_date(from)
        @to = to.nil? ? nil : self.class.coerce_date(to)
        @rules = []
        @date_rules = {}
        @window_rules = {}
        @weekday_rules = {}
        load_rules!
      end

      # Shared window-rule comparator: highest priority, narrowest span, newest created_at, highest id.
      def self.window_sort_key(rule)
        created = rule.created_at || Time.at(0).utc
        [-rule.priority, rule.span_days, -created.to_r, -(rule.id || 0)]
      end

      def in_range?(date)
        target_date = self.class.coerce_date(date)
        return false if @from && target_date < @from
        return false if @to && target_date > @to

        true
      end

      def reload!
        clear_indexes!
        load_rules!
        self
      end

      def rules
        @rules.dup
      end

      def rule_for(date, slot: nil)
        target_date = self.class.coerce_date(date)
        normalized_slot = Scope.normalize_slot(slot)
        resolve_rule(target_date, normalized_slot)
      end

      def cap_for(date, slot: nil)
        rule_for(date, slot: slot)&.cap
      end

      def effective_caps_for(date, slot: nil)
        target_date = self.class.coerce_date(date)
        normalized_slot = Scope.normalize_slot(slot)
        day_rule = resolve_rule(target_date, "")
        slot_rule = normalized_slot.empty? ? nil : resolve_rule(target_date, normalized_slot)

        { slot_rule: slot_rule, day_rule: day_rule }
      end

      def closed_by_cap?(date, slot: nil)
        caps = effective_caps_for(date, slot: slot)
        caps.values.compact.any?(&:closed?)
      end

      private

      def clear_indexes!
        @rules = []
        @date_rules = {}
        @window_rules = {}
        @weekday_rules = {}
      end

      def load_rules!
        relation = Rule.for_holder(@scope)
        relation = apply_range_filter(relation)
        @rules = relation.to_a
        index_rules!(@rules)
      end

      def apply_range_filter(relation)
        return relation if @from.nil? && @to.nil?

        table = Rule.arel_table
        weekday_clause = table[:rule_kind].eq("weekday")
        date_clause = build_date_clause(table)
        window_clause = build_window_clause(table)

        relation.where(weekday_clause.or(date_clause).or(window_clause))
      end

      def build_date_clause(table)
        clause = table[:rule_kind].eq("date")
        clause = clause.and(table[:date].gteq(@from)) unless @from.nil?
        clause = clause.and(table[:date].lteq(@to)) unless @to.nil?
        clause
      end

      def build_window_clause(table)
        clause = table[:rule_kind].eq("window")
        clause = clause.and(table[:ends_on].gteq(@from)) unless @from.nil?
        clause = clause.and(table[:starts_on].lteq(@to)) unless @to.nil?
        clause
      end

      def index_rules!(loaded_rules)
        loaded_rules.each do |rule|
          resolved = wrap_rule(rule)
          case rule.rule_kind
          when "date"
            @date_rules[[rule.slot, rule.date]] = resolved
          when "window"
            (@window_rules[rule.slot] ||= []) << resolved
          when "weekday"
            @weekday_rules[[rule.slot, rule.weekday]] = resolved
          end
        end

        @window_rules.each_value do |entries|
          entries.sort_by! { |r| self.class.window_sort_key(r.rule) }
        end
      end

      def wrap_rule(rule)
        ResolvedRule.new(
          rule: rule,
          cap: rule.cap,
          rule_kind: rule.rule_kind,
          slot: rule.slot_symbol,
          priority: rule.priority,
          span_days: rule.span_days
        )
      end

      def resolve_rule(target_date, normalized_slot)
        date_match = @date_rules[[normalized_slot, target_date]]
        return date_match unless date_match.nil?

        window_match = find_window_rule(target_date, normalized_slot)
        return window_match unless window_match.nil?

        @weekday_rules[[normalized_slot, target_date.wday]]
      end

      def find_window_rule(target_date, normalized_slot)
        candidates = @window_rules[normalized_slot]
        return nil if candidates.nil?

        candidates.find { |r| target_date.between?(r.rule.starts_on, r.rule.ends_on) }
      end
    end
  end
end
