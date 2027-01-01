# frozen_string_literal: true

module ActsAtCapacity
  module Locking
    class PostgresAdvisory < Base
      def locking_read?
        false
      end

      def with_locks(sorted_keys)
        connection.transaction(requires_new: !transaction_open?) do
          apply_lock_timeout!
          acquire_advisory_locks!(sorted_keys)
          yield
        end
      rescue StandardError => e
        raise LockTimeoutError.new(reason: e.message) if lock_timeout_error?(e)

        raise
      end

      private

      def apply_lock_timeout!
        timeout = config.lock_timeout
        return if timeout.nil? || timeout.to_f <= 0

        timeout_ms = (timeout.to_f * 1000).ceil
        connection.execute("SET LOCAL lock_timeout = '#{timeout_ms}ms'")
      end

      def acquire_advisory_locks!(sorted_keys)
        sorted_keys.each do |key|
          digest = self.class.lock_key_digest(key)
          sql = ActiveRecord::Base.sanitize_sql_array(["SELECT pg_advisory_xact_lock(?::bigint)", digest])
          connection.execute(sql)
        end
      end

      def lock_timeout_error?(error)
        return true if defined?(PG::LockNotAvailable) && error.is_a?(PG::LockNotAvailable)
        return true if error.is_a?(ActiveRecord::LockWaitTimeout)
        return true if error.is_a?(ActiveRecord::StatementTimeout)

        if error.is_a?(ActiveRecord::StatementInvalid)
          return true if defined?(PG::LockNotAvailable) && error.cause.is_a?(PG::LockNotAvailable)

          return error.message.match?(/lock timeout|PG::LockNotAvailable|canceling statement due to lock timeout/i)
        end

        false
      end
    end
  end
end
