# frozen_string_literal: true

module ActsAtCapacity
  module Locking
    class PostgresAdvisory < Base
      LOCK_ERROR_PATTERN = Regexp.union(
        /lock timeout/i,
        /PG::LockNotAvailable/i,
        /deadlock detected/i,
        /canceling statement due to lock timeout/i
      )

      def locking_read?
        false
      end

      def with_locks(sorted_keys)
        nested = transaction_open?
        connection.transaction(requires_new: nested) do
          prior_timeout = apply_lock_timeout!(restore_needed: nested)
          begin
            acquire_advisory_locks!(sorted_keys)
            yield
          ensure
            restore_lock_timeout!(prior_timeout) if nested && !prior_timeout.nil?
          end
        end
      rescue StandardError => e
        raise LockTimeoutError.new(reason: e.message) if lock_timeout_error?(e)

        raise
      end

      private

      def apply_lock_timeout!(restore_needed: false)
        timeout = config.lock_timeout
        return nil if timeout.nil? || timeout.to_f <= 0

        prior = fetch_current_lock_timeout if restore_needed
        timeout_ms = (timeout.to_f * 1000).ceil
        connection.execute("SET LOCAL lock_timeout = '#{timeout_ms}ms'")
        prior
      end

      def fetch_current_lock_timeout
        return nil unless connection.respond_to?(:select_value)

        connection.select_value("SHOW lock_timeout")
      rescue StandardError
        nil
      end

      def restore_lock_timeout!(prior_timeout)
        sql = ActiveRecord::Base.sanitize_sql_array(["SELECT set_config('lock_timeout', ?, true)", prior_timeout])
        connection.execute(sql)
      rescue StandardError
        # Transaction may already be in an aborted state on rollback; PG resets on rollback.
        nil
      end

      def acquire_advisory_locks!(sorted_keys)
        # Sort by signed 64-bit digest to avoid theoretical digest-order deadlock inversion.
        sorted_keys.map { |key| self.class.lock_key_digest(key) }.uniq.sort.each do |digest|
          # Parenthesize before cast so -2**63 does not parse as -(9223372036854775808::bigint).
          sql = ActiveRecord::Base.sanitize_sql_array(["SELECT pg_advisory_xact_lock((?)::bigint)", digest])
          connection.execute(sql)
        end
      end

      def lock_timeout_error?(error)
        return true if direct_lock_error?(error)
        return false unless error.is_a?(ActiveRecord::StatementInvalid)

        cause_lock_error?(error.cause) || error.message.match?(LOCK_ERROR_PATTERN)
      end

      def direct_lock_error?(error)
        (defined?(PG::LockNotAvailable) && error.is_a?(PG::LockNotAvailable)) ||
          (defined?(PG::TRDeadlockDetected) && error.is_a?(PG::TRDeadlockDetected)) ||
          error.is_a?(ActiveRecord::LockWaitTimeout) ||
          error.is_a?(ActiveRecord::StatementTimeout) ||
          (defined?(ActiveRecord::Deadlocked) && error.is_a?(ActiveRecord::Deadlocked))
      end

      def cause_lock_error?(cause)
        (defined?(PG::LockNotAvailable) && cause.is_a?(PG::LockNotAvailable)) ||
          (defined?(PG::TRDeadlockDetected) && cause.is_a?(PG::TRDeadlockDetected))
      end
    end
  end
end
