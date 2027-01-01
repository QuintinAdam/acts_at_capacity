# frozen_string_literal: true

module ActsAtCapacity
  module Locking
    class MysqlBucket < Base
      def locking_read?
        true
      end

      def with_locks(sorted_keys)
        connection.transaction(requires_new: !transaction_open?) do
          acquire_bucket_locks!(sorted_keys)
          yield
        end
      rescue StandardError => e
        raise LockTimeoutError.new(reason: e.message) if lock_timeout_error?(e)

        raise
      end

      private

      def acquire_bucket_locks!(sorted_keys)
        now = Time.current.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

        sorted_keys.each do |key|
          hex = self.class.lock_key_hex(key)
          insert_sql = ActiveRecord::Base.sanitize_sql_array(
            ["INSERT IGNORE INTO acts_at_capacity_lock_buckets (lock_key, created_at) VALUES (?, ?)", hex, now]
          )
          connection.execute(insert_sql)

          select_sql = ActiveRecord::Base.sanitize_sql_array(
            ["SELECT id FROM acts_at_capacity_lock_buckets WHERE lock_key = ? FOR UPDATE", hex]
          )
          connection.select_value(select_sql)
        end
      end

      def lock_timeout_error?(error)
        return true if error.is_a?(ActiveRecord::LockWaitTimeout)
        return true if error.is_a?(ActiveRecord::StatementTimeout)
        return true if defined?(ActiveRecord::Deadlocked) && error.is_a?(ActiveRecord::Deadlocked)

        return error.message.match?(/lock wait timeout|deadlock found/i) if error.is_a?(ActiveRecord::StatementInvalid)

        false
      end
    end
  end
end
