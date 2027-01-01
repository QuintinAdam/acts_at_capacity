# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    module ExpirySweep
      module_function

      def call(batch_size: 500, now: Time.current, holder: nil, tenant_id: :__unset__)
        total_expired = 0
        base_scope = build_base_scope(now: now, holder: holder, tenant_id: tenant_id)

        loop do
          fetched_count, batch_count = if postgresql?
                                         sweep_postgres_batch(base_scope, batch_size: batch_size, now: now)
                                       else
                                         sweep_locked_batch(base_scope, batch_size: batch_size, now: now)
                                       end
          total_expired += batch_count
          break if fetched_count < batch_size
        end

        total_expired
      end

      def build_base_scope(now:, holder:, tenant_id:)
        rel = Reservation.expired_holds_at(now)
        if holder
          scope = Scope.for(holder, tenant_id: tenant_id)
          rel.for_holder(scope)
        elsif tenant_id != :__unset__
          rel.where(tenant_id: Tenancy.normalize_id(tenant_id))
        else
          rel
        end
      end

      def postgresql?
        ActiveRecord::Base.connection.adapter_name.to_s.downcase.include?("postgres")
      end

      def sweep_postgres_batch(base_scope, batch_size:, now:)
        fetched_count = 0
        expired_count = 0

        Callbacks.with_collector do |collector|
          committed = false
          ActiveRecord::Base.connection.transaction do
            rows = base_scope.order(:expires_at, :id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").to_a
            fetched_count = rows.size
            expired_count = expire_rows(rows, now: now)
            committed = true
          end
          collector.clear! unless committed
        end

        [fetched_count, expired_count]
      end

      def sweep_locked_batch(base_scope, batch_size:, now:)
        candidates = base_scope.order(:expires_at, :id).limit(batch_size).to_a
        return [0, 0] if candidates.empty?

        targets = lock_targets_for(candidates)
        expired_count = 0

        Locking.with_locks(targets) do
          rows = Reservation.where(id: candidates.map(&:id)).expired_holds_at(now).to_a
          expired_count = expire_rows(rows, now: now)
        end

        [candidates.size, expired_count]
      end

      def lock_targets_for(reservations)
        targets = []
        reservations.each do |res|
          Operations.lock_targets_for_chain(res).each { |t| targets << t }
        end
        targets
      end

      def expire_rows(rows, now:)
        count = 0
        rows.each do |row|
          count += expire_with_ancestors(row, now: now)
        end
        count
      end

      def expire_with_ancestors(reservation, now:)
        count = 0
        current = reservation

        while current
          current = current.id == reservation.id ? current.reload : Operations::Support.reload_for_update(current)
          if current.held? && (current.id == reservation.id ? current.expires_at <= now : true)
            expire_single!(current, now: now)
            count += 1
          end
          break unless current.parent_reservation_id

          current = current.parent_reservation
        end

        count
      end

      def expire_single!(reservation, now:)
        reservation.update!(status: "expired")
        LedgerEntry.create!(
          tenant_id: reservation.tenant_id,
          reservation_id: reservation.id,
          holder_type: reservation.holder_type,
          holder_id: reservation.holder_id,
          date: reservation.date,
          slot: reservation.slot,
          delta: -reservation.weight,
          event_type: "expired",
          reason: "hold_expired",
          metadata: {}
        )
        Callbacks.record(
          :hold_expired,
          Callbacks::HoldExpiredEvent.new(
            holder_type: reservation.holder_type,
            holder_id: reservation.holder_id,
            tenant_id: reservation.tenant_id,
            date: reservation.date,
            slot: reservation.slot,
            weight: reservation.weight,
            reservation_id: reservation.id,
            owner_key: reservation.owner_key,
            expired_at: now
          )
        )
      end
    end
  end
end
