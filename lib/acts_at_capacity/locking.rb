# frozen_string_literal: true

require_relative "locking/base"
require_relative "locking/postgres_advisory"
require_relative "locking/sqlite_immediate"
require_relative "locking/mysql_bucket"
require_relative "locking/null"

module ActsAtCapacity
  module Locking
    module_function

    def adapter(connection = default_connection)
      configured = ActsAtCapacity.configuration.lock_adapter
      case configured
      when :postgres_advisory then PostgresAdvisory.new(connection)
      when :sqlite_immediate then SqliteImmediate.new(connection)
      when :mysql_bucket then MysqlBucket.new(connection)
      when :null then Null.new(connection)
      when :auto then detect_adapter(connection)
      else
        raise ConfigurationError, "Unknown lock_adapter #{configured.inspect}"
      end
    end

    def default_connection
      ActsAtCapacity::ApplicationRecord.connection
    end

    def detect_adapter(connection)
      adapter_name = connection.adapter_name.to_s.downcase
      if adapter_name.include?("postgres") || adapter_name.include?("postgis")
        PostgresAdvisory.new(connection)
      elsif adapter_name.include?("sqlite")
        SqliteImmediate.new(connection)
      elsif adapter_name.include?("mysql") || adapter_name.include?("trilogy")
        MysqlBucket.new(connection)
      else
        Null.new(connection)
      end
    end

    def with_locks(scopes_and_dates, connection: default_connection)
      keys = Base.sorted_keys(scopes_and_dates)
      lock_adapter = adapter(connection)

      Callbacks.with_collector(connection: connection) do |collector|
        committed = false
        result = lock_adapter.with_locks(keys) do
          # Clear events from any rolled-back retry attempt (e.g., SQLite busy / MySQL deadlock).
          collector.clear!
          value = yield
          committed = true
          value
        end
        collector.clear! unless committed
        result
      end
    end
  end
end
