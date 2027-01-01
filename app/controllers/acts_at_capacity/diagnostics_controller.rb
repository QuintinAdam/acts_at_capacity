# frozen_string_literal: true

module ActsAtCapacity
  class DiagnosticsController < ApplicationController
    def show
      now = Time.current
      @rules_count = Rule.count
      @exceptions_count = Exception.count
      @confirmed_count = Reservation.where(status: "confirmed").count
      @active_holds_count = Reservation.active_holds_at(now).count
      @expired_holds_count = Reservation.expired_holds_at(now).count
      @forced_count = Reservation.where(forced: true).count
      @ledger_count = LedgerEntry.count

      @active_holds = Reservation.active_holds_at(now).order(expires_at: :asc).limit(25)
      @forced_overrides = Reservation.where(forced: true).order(created_at: :desc).limit(25)
      @holders = discover_holders
      @over_days = detect_over_days(now)
    end

    private

    def discover_holders
      pairs = Rule.distinct.pluck(:holder_type, :holder_id) +
              Exception.distinct.pluck(:holder_type, :holder_id) +
              Reservation.distinct.pluck(:holder_type, :holder_id)
      pairs.uniq.sort.first(50)
    end

    def detect_over_days(now)
      return [] unless defined?(ActsAtCapacity::Limits::Manager)

      grouped = Reservation.active_at(now)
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
      return nil unless klass.is_a?(Class) && klass < ActiveRecord::Base

      klass.find_by(id: holder_id)
    end
  end
end
