# frozen_string_literal: true

module ActsAtCapacity
  module Locking
    class MysqlBucket < Base
      MAX_DEADLOCK_RETRIES = 3

      def locking_read?
        true
      end

      def with_locks(sorted_keys)
        attempts = 0
        begin
          connection.transaction(requires_new: transaction_open?) do
            acquire_bucket_locks!(sorted_keys)
            yield
          end
        rescue StandardError => e
          if deadlock_error?(e) && attempts < MAX_DEADLOCK_RETRIES && !transaction_open?
            attempts += 1
            sleep(0.005 * attempts * (0.5 + (rand * 0.5)))
            retry
          end
          raise LockTimeoutError.new(reason: e.message) if lock_timeout_error?(e)

          raise
        end
      end

      private

      def acquire_bucket_locks!(sorted_keys)
        now = Time.current.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

        # Sort by hex digest to match idx_aac_lock_buckets_key order and avoid gap-lock deadlocks.
        sorted_keys.map { |key| self.class.lock_key_hex(key) }.uniq.sort.each do |hex|
          # ON DUPLICATE KEY UPDATE acquires an X-lock directly without InnoDB S->X lock upgrade.
          insert_sql = ActiveRecord::Base.sanitize_sql_array(
            [
              "INSERT INTO acts_at_capacity_lock_buckets (lock_key, created_at) VALUES (?, ?) " \
              "ON DUPLICATE KEY UPDATE id = id",
              hex, now
            ]
          )
          connection.execute(insert_sql)

          select_sql = ActiveRecord::Base.sanitize_sql_array(
            ["SELECT id FROM acts_at_capacity_lock_buckets WHERE lock_key = ? FOR UPDATE", hex]
          )
          connection.select_value(select_sql)
        end
      end

      def deadlock_error?(error)
        return true if defined?(ActiveRecord::Deadlocked) && error.is_a?(ActiveRecord::Deadlocked)

        error.is_a?(ActiveRecord::StatementInvalid) && error.message.match?(/deadlock found/i)
      end

      def lock_timeout_error?(error)
        return true if error.is_a?(ActiveRecord::LockWaitTimeout)
        return true if error.is_a?(ActiveRecord::StatementTimeout)
        return true if deadlock_error?(error)

        return error.message.match?(/lock wait timeout/i) if error.is_a?(ActiveRecord::StatementInvalid)

        false
      end
    end
  end
end
