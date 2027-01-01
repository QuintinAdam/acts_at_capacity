# frozen_string_literal: true

module ActsAtCapacity
  class DiagnosticsController < ApplicationController
    def show
      now = Time.current
      @lock_adapter = ActsAtCapacity.configuration.lock_adapter
      @tenancy_mode = Tenancy.mode
      tenant_id = Tenancy.current_tenant_id
      assign_diagnostic_metrics(tenant_id, now)
    rescue ActsAtCapacity::ConfigurationError => e
      assign_empty_diagnostics(e.message)
    end

    private

    def assign_diagnostic_metrics(tenant_id, now)
      rules_scope = Rule.where(tenant_id: tenant_id)
      exceptions_scope = Exception.where(tenant_id: tenant_id)
      reservations_scope = Reservation.where(tenant_id: tenant_id)

      @rules_count = rules_scope.count
      @exceptions_count = exceptions_scope.count
      @confirmed_count = reservations_scope.where(status: "confirmed").count
      @active_holds_count = reservations_scope.active_holds_at(now).count
      @expired_holds_count = reservations_scope.expired_holds_at(now).count
      @forced_count = reservations_scope.where(forced: true).count
      @ledger_count = LedgerEntry.where(tenant_id: tenant_id).count
      @active_holds = reservations_scope.active_holds_at(now).order(expires_at: :asc).limit(25)
      @forced_overrides = reservations_scope.where(forced: true).order(created_at: :desc).limit(25)
      @holders = discover_holders(rules_scope, exceptions_scope, reservations_scope)
      @over_days = detect_over_days(reservations_scope, now, tenant_id: tenant_id)
    end

    def assign_empty_diagnostics(message)
      @config_error = message
      @rules_count = @exceptions_count = @confirmed_count = 0
      @active_holds_count = @expired_holds_count = @forced_count = @ledger_count = 0
      @active_holds = @forced_overrides = @holders = @over_days = []
    end

    def discover_holders(rules_scope, exceptions_scope, reservations_scope)
      pairs = rules_scope.distinct.pluck(:holder_type, :holder_id) +
              exceptions_scope.distinct.pluck(:holder_type, :holder_id) +
              reservations_scope.distinct.pluck(:holder_type, :holder_id)
      pairs.uniq.sort.first(50)
    end

    def detect_over_days(reservations_scope, now, tenant_id:)
      return [] unless defined?(ActsAtCapacity::Limits::RuleSet)

      grouped = reservations_scope.active_at(now).where(date: Date.current..)
                                  .group(:holder_type, :holder_id, :date, :slot).sum(:weight)
      return [] if grouped.empty?

      context = {
        holders_map: preload_diagnostic_holders(grouped.keys.map { |k| k[0, 2] }.uniq, tenant_id:),
        date_bounds: compute_date_bounds(grouped),
        rule_sets: {},
        tenant_id: tenant_id
      }

      grouped.filter_map do |(h_type, h_id, date, slot), used|
        build_over_day_row(h_type, h_id, date, slot, used, context)
      end
    end

    def compute_date_bounds(grouped)
      grouped.keys.each_with_object({}) do |(h_type, h_id, date, _slot), bounds|
        key = [h_type, h_id]
        min_d, max_d = bounds[key]
        bounds[key] = [min_d ? [min_d, date].min : date, max_d ? [max_d, date].max : date]
      end
    end

    def build_over_day_row(h_type, h_id, date, slot, used, context)
      key = [h_type, h_id]
      holder = context[:holders_map][key]
      return nil unless holder

      from_d, to_d = context[:date_bounds][key]
      rule_set = (context[:rule_sets][key] ||= Limits::RuleSet.new(
        holder, from: from_d, to: to_d, tenant_id: context[:tenant_id]
      ))
      cap = rule_set.cap_for(date, slot: Scope.display_slot(slot))
      return nil if cap.nil? || used <= cap

      { holder_type: h_type, holder_id: h_id, date: date, slot: Scope.display_slot(slot),
        cap: cap, used: used, overflow: used - cap }
    end

    def preload_diagnostic_holders(pairs, tenant_id:)
      result = {}
      pairs.group_by(&:first).each do |holder_type, group|
        if holder_type == "Global"
          group.each do |pair|
            h_id = pair.last
            result[[holder_type, h_id]] = h_id == "global" ? GlobalHolder.instance : GlobalHolder.new(key: h_id)
          end
          next
        end

        klass = holder_type.safe_constantize
        next unless authorized_holder_class?(klass)

        klass.where(id: group.map(&:last)).find_each do |record|
          next if Tenancy.mode == :column && record.respond_to?(:tenant_id) && record.tenant_id.to_s != tenant_id

          result[[holder_type, record.id.to_s]] = record
        end
      end
      result
    end
  end
end
