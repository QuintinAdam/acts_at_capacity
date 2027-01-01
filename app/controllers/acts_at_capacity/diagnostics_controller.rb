# frozen_string_literal: true

module ActsAtCapacity
  class DiagnosticsController < ApplicationController
    def show
      now = Time.current
      tenant_id = Tenancy.current_tenant_id

      rules_scope = Rule.where(tenant_id: tenant_id)
      exceptions_scope = Exception.where(tenant_id: tenant_id)
      reservations_scope = Reservation.where(tenant_id: tenant_id)
      ledger_scope = LedgerEntry.where(tenant_id: tenant_id)

      @rules_count = rules_scope.count
      @exceptions_count = exceptions_scope.count
      @confirmed_count = reservations_scope.where(status: "confirmed").count
      @active_holds_count = reservations_scope.active_holds_at(now).count
      @expired_holds_count = reservations_scope.expired_holds_at(now).count
      @forced_count = reservations_scope.where(forced: true).count
      @ledger_count = ledger_scope.count

      @active_holds = reservations_scope.active_holds_at(now).order(expires_at: :asc).limit(25)
      @forced_overrides = reservations_scope.where(forced: true).order(created_at: :desc).limit(25)
      @holders = discover_holders(rules_scope, exceptions_scope, reservations_scope)
      @over_days = detect_over_days(reservations_scope, now)
    end

    private

    def discover_holders(rules_scope, exceptions_scope, reservations_scope)
      pairs = rules_scope.distinct.pluck(:holder_type, :holder_id) +
              exceptions_scope.distinct.pluck(:holder_type, :holder_id) +
              reservations_scope.distinct.pluck(:holder_type, :holder_id)
      pairs.uniq.sort.first(50)
    end

    def detect_over_days(reservations_scope, now)
      return [] unless defined?(ActsAtCapacity::Limits::Resolver)

      grouped = reservations_scope.active_at(now)
                                  .where(date: Date.current..)
                                  .group(:holder_type, :holder_id, :date, :slot)
                                  .sum(:weight)

      grouped.filter_map do |(h_type, h_id, date, slot), used|
        holder = resolve_diagnostic_holder(h_type, h_id)
        next unless holder

        cap = ActsAtCapacity.for(holder).capacity_cap_for(date, slot: Scope.display_slot(slot))
        next if cap.nil? || used <= cap

        { holder_type: h_type, holder_id: h_id, date: date, slot: Scope.display_slot(slot), cap: cap, used: used,
          overflow: used - cap }
      end
    end

    def resolve_diagnostic_holder(holder_type, holder_id)
      return holder_id == "global" ? GlobalHolder.instance : GlobalHolder.new(key: holder_id) if holder_type == "Global"

      klass = holder_type.safe_constantize
      return nil unless authorized_holder_class?(klass)

      record = klass.find_by(id: holder_id)
      return nil if record && Tenancy.mode == :column && record.respond_to?(:tenant_id) &&
                    record.tenant_id.to_s != Tenancy.current_tenant_id

      record
    end
  end
end
