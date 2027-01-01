# frozen_string_literal: true

module ActsAtCapacity
  module Limits
    # Stateless convenience wrapper over RuleSet. Pass an existing `rule_set:`
    # to avoid issuing a query per lookup inside batch operations.
    module Resolver
      class << self
        def cap_for(holder, date, slot: nil, rule_set: nil, tenant_id: :__unset__)
          resolved_set = fetch_rule_set(holder, date, rule_set: rule_set, tenant_id: tenant_id)
          resolved_set.cap_for(date, slot: slot)
        end

        def rule_for(holder, date, slot: nil, rule_set: nil, tenant_id: :__unset__)
          resolved_set = fetch_rule_set(holder, date, rule_set: rule_set, tenant_id: tenant_id)
          resolved_set.rule_for(date, slot: slot)
        end

        def effective_caps_for(holder, date, slot: nil, rule_set: nil, tenant_id: :__unset__)
          resolved_set = fetch_rule_set(holder, date, rule_set: rule_set, tenant_id: tenant_id)
          resolved_set.effective_caps_for(date, slot: slot)
        end

        private

        def fetch_rule_set(holder, date, rule_set:, tenant_id:)
          return rule_set unless rule_set.nil?

          target_date = RuleSet.coerce_date(date)
          RuleSet.new(holder, from: target_date, to: target_date, tenant_id: tenant_id)
        end
      end
    end
  end
end
