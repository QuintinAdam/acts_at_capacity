# frozen_string_literal: true

module ActsAtCapacity
  module Locking
    class SqliteImmediate < Base
      @mutex_registry_lock = Mutex.new
      @mutexes = {}

      def self.mutex_for(path)
        @mutex_registry_lock.synchronize { @mutexes[path] ||= Mutex.new }
      end

      def locking_read?
        false
      end

      def with_locks(_sorted_keys, &block)
        with_intra_process_mutex do
          with_busy_retry do
            execute_transaction(&block)
          end
        end
      end

      private

      def with_intra_process_mutex
        return yield unless config.sqlite_intra_process_mutex

        path = database_path
        held = (Thread.current[:acts_at_capacity_sqlite_mutexes] ||= {})
        return yield if held[path]

        mutex = self.class.mutex_for(path)
        mutex.synchronize do
          held[path] = true
          begin
            yield
          ensure
            held.delete(path)
          end
        end
      end

      def with_busy_retry
        attempts = 0
        max_retries = [config.sqlite_busy_retries.to_i, 0].max
        base_backoff = [config.sqlite_base_backoff.to_f, 0.001].max
        started_inside_tx = transaction_open?

        begin
          yield
        rescue StandardError => e
          raise unless busy_error?(e)

          # A savepoint inside an outer DEFERRED transaction cannot upgrade to IMMEDIATE;
          # retrying would spin without releasing the outer snapshot.
          raise LockTimeoutError.new(reason: e.message) if started_inside_tx

          attempts += 1
          raise LockTimeoutError.new(reason: e.message) if attempts > max_retries

          sleep_duration = backoff_duration(base_backoff, attempts)
          sleep(sleep_duration)
          retry
        end
      end

      def execute_transaction(&)
        return connection.transaction(requires_new: true, &) if transaction_open?

        if immediate_transaction_supported?
          connection.transaction(requires_new: false) do
            materialize_transaction!
            yield
          end
        else
          execute_raw_immediate(&)
        end
      end

      def immediate_transaction_supported?
        connection.respond_to?(:internal_begin_transaction, true)
      end

      def materialize_transaction!
        return unless connection.respond_to?(:transaction_manager)

        current_tx = connection.transaction_manager.current_transaction
        current_tx.materialize! if current_tx.respond_to?(:materialize!)
      end

      def execute_raw_immediate
        connection.execute("BEGIN IMMEDIATE")
        result = yield
        connection.execute("COMMIT")
        result
      rescue ActiveRecord::Rollback
        safe_rollback
        nil
      rescue StandardError
        safe_rollback
        raise
      end

      def safe_rollback
        connection.execute("ROLLBACK")
      rescue StandardError
        nil
      end

      def busy_error?(error)
        return true if defined?(SQLite3::BusyException) && error.is_a?(SQLite3::BusyException)
        return true if error.is_a?(ActiveRecord::StatementTimeout)
        return true if error.is_a?(ActiveRecord::LockWaitTimeout)

        if error.is_a?(ActiveRecord::StatementInvalid)
          return true if defined?(SQLite3::BusyException) && error.cause.is_a?(SQLite3::BusyException)

          return error.message.match?(/database is locked|SQLite3::BusyException/i)
        end

        false
      end

      def backoff_duration(base, attempt)
        capped_exp = [attempt - 1, 6].min
        delay = [base * (2**capped_exp), 0.25].min
        delay * (0.5 + (rand * 0.5))
      end

      def database_path
        if connection.respond_to?(:pool) && connection.pool.respond_to?(:db_config)
          raw = connection.pool.db_config.database.to_s
          return "memory:#{connection.pool.object_id}" if raw == ":memory:" || raw.empty?

          File.expand_path(raw)
        else
          "default"
        end
      end
    end
  end
end
