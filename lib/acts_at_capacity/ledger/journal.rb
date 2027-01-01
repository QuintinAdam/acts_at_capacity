# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    class Journal
      attr_reader :holder, :scope

      def initialize(holder, tenant_id: :__unset__)
        @holder = Scope.normalize_holder(holder)
        @scope = Scope.for(@holder, tenant_id: tenant_id)
      end

      def entries(from: nil, to: nil, slot: :__all__)
        rel = LedgerEntry.for_holder(scope)
        rel = apply_date_range(rel, from: from, to: to)
        rel = rel.for_slot(slot) unless slot == :__all__
        rel.order(:created_at, :id)
      end

      def usage_at(date:, slot: nil, at: Time.current)
        rel = LedgerEntry.for_holder(scope)
                         .where(date: date.to_date)
                         .where(created_at: ..at)
        rel = rel.for_slot(slot) unless slot.nil?
        rel.sum(:delta)
      end

      def reconcile(from: nil, to: nil, now: Time.current)
        ledger_sums, reservation_sums, pending_expiry_sums = with_consistent_snapshot do
          [
            apply_date_range(LedgerEntry.for_holder(scope), from: from, to: to)
              .group(:date, :slot)
              .sum(:delta),
            apply_date_range(Reservation.for_holder(scope).active_at(now), from: from, to: to)
              .group(:date, :slot)
              .sum(:weight),
            apply_date_range(Reservation.for_holder(scope).expired_holds_at(now), from: from, to: to)
              .group(:date, :slot)
              .sum(:weight)
          ]
        end

        all_keys = (ledger_sums.keys | reservation_sums.keys | pending_expiry_sums.keys).sort_by { |d, s| [d, s] }
        discrepancies = build_discrepancies(all_keys, ledger_sums, reservation_sums, pending_expiry_sums)

        {
          balanced: discrepancies.empty?,
          checked_scopes: all_keys.size,
          pending_expiry_weight: pending_expiry_sums.values.sum,
          discrepancies: discrepancies
        }
      end

      private

      def with_consistent_snapshot(&)
        conn = ActsAtCapacity::ApplicationRecord.connection
        return yield if conn.transaction_open?

        adapter = conn.adapter_name.to_s.downcase
        if adapter.include?("postgres") || adapter.include?("mysql") || adapter.include?("trilogy")
          conn.transaction(isolation: :repeatable_read, &)
        else
          conn.transaction(&)
        end
      end

      def apply_date_range(rel, from:, to:)
        rel = rel.where(date: from.to_date..) if from
        rel = rel.where(date: ..to.to_date) if to
        rel
      end

      def build_discrepancies(keys, ledger_sums, reservation_sums, pending_expiry_sums)
        keys.filter_map do |date, slot|
          ledger_sum = ledger_sums.fetch([date, slot], 0)
          reservation_sum = reservation_sums.fetch([date, slot], 0)
          pending_expiry = pending_expiry_sums.fetch([date, slot], 0)
          expected_ledger = reservation_sum + pending_expiry
          next if ledger_sum == expected_ledger

          {
            date: date,
            slot: Scope.display_slot(slot),
            ledger_sum: ledger_sum,
            reservation_sum: reservation_sum,
            pending_expiry_weight: pending_expiry,
            difference: expected_ledger - ledger_sum
          }
        end
      end
    end
  end
end
