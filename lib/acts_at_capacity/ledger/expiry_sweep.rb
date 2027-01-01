# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    module ExpirySweep
      module_function

      def call(batch_size: 500, now: Time.current, holder: nil, tenant_id: :__unset__)
        size = validate_batch_size!(batch_size)
        total_expired = 0
        base_scope = build_base_scope(now: now, holder: holder, tenant_id: tenant_id)

        loop do
          fetched_count, batch_count = if postgresql?
                                         sweep_postgres_batch(base_scope, batch_size: size, now: now)
                                       else
                                         sweep_locked_batch(base_scope, batch_size: size, now: now)
                                       end
          total_expired += batch_count
          break if fetched_count < size
        end

        total_expired
      end

      def validate_batch_size!(batch_size)
        size = Integer(batch_size)
        raise ArgumentError, "batch_size must be a positive integer (got #{batch_size.inspect})" unless size.positive?

        size
      rescue TypeError, ArgumentError
        raise ArgumentError, "batch_size must be a positive integer (got #{batch_size.inspect})"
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
        ActsAtCapacity::ApplicationRecord.connection.adapter_name.to_s.downcase.include?("postgres")
      end

      def sweep_postgres_batch(base_scope, batch_size:, now:)
        conn = ActsAtCapacity::ApplicationRecord.connection
        fetched_count = 0
        expired_count = 0

        Callbacks.with_collector(connection: conn) do |collector|
          committed = false
          conn.transaction(requires_new: conn.transaction_open?) do
            rows = base_scope.order(:expires_at, :id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").to_a
            fetched_count = rows.size
            expired_count = expire_rows(rows, now: now, already_locked: true, skip_locked: true)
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
          expired_count = expire_rows(rows, now: now, already_locked: true)
        end

        [candidates.size, expired_count]
      end

      def lock_targets_for(reservations)
        targets = []
        reservations.each do |res|
          Operations.lock_targets_for_chain(res).each { |t| targets << t }
          collect_descendant_targets(res, targets)
        end
        targets
      end

      def collect_descendant_targets(reservation, targets)
        reservation.child_reservations.each do |child|
          scope = child.scope
          targets << [scope, child.date]
          targets << [scope.to_whole_day, child.date] unless scope.whole_day?
          collect_descendant_targets(child, targets)
        end
      end

      def expire_rows(rows, now:, already_locked: false, skip_locked: false)
        count = 0
        visited = Set.new
        rows.each do |row|
          count += expire_connected(row, now: now, visited: visited, already_locked: already_locked,
                                         skip_locked: skip_locked)
        end
        count
      end

      # Expires a held reservation along with any linked expired ancestors or descendants
      # so parent-child chains never end up half-expired (orphaning held children).
      # Uses SKIP LOCKED for linked nodes on PostgreSQL to prevent AB-BA deadlocks
      # when concurrent workers pick parent and child rows in opposite orders.
      def expire_connected(reservation, now:, visited:, already_locked:, skip_locked: false)
        return 0 if visited.include?(reservation.id)

        queue = [[reservation, already_locked]]
        count = 0

        while (node, node_locked = queue.shift)
          next if visited.include?(node.id)

          visited << node.id
          current = lock_sweep_node(node, node_locked:, skip_locked:)
          next unless sweepable_hold?(current, now)

          expire_single!(current, now: now)
          count += 1
          enqueue_linked_nodes(queue, current)
        end

        count
      end

      def lock_sweep_node(node, node_locked:, skip_locked:)
        return node if node_locked
        return Reservation.where(id: node.id).lock("FOR UPDATE SKIP LOCKED").first if skip_locked

        Operations::Support.reload_for_update(node)
      end

      def sweepable_hold?(current, now)
        current&.held? && current.expires_at.present? && current.expires_at <= now
      end

      def enqueue_linked_nodes(queue, current)
        queue << [current.parent_reservation, false] if current.parent_reservation_id && current.parent_reservation
        current.child_reservations.each { |child| queue << [child, false] }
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
          metadata: {},
          created_at: now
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
