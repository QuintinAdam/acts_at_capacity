# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"

require "bundler/setup"
require "minitest/autorun"
require "active_support/test_case"
require "active_support/testing/time_helpers"
require "fileutils"
require "acts_at_capacity"

require_relative "support/schema"
require_relative "support/models"

module ActsAtCapacityTestDB
  module_function

  def db_type
    ENV.fetch("DB", "sqlite3").downcase
  end

  def config
    case db_type
    when "postgresql", "postgres", "pg"
      {
        adapter: "postgresql",
        database: ENV.fetch("PG_DATABASE", "acts_at_capacity_test"),
        host: ENV.fetch("PG_HOST", "/tmp"),
        pool: Integer(ENV.fetch("DB_POOL", "64"))
      }
    when "mysql", "mysql2"
      {
        adapter: "mysql2",
        database: ENV.fetch("MYSQL_DATABASE", "acts_at_capacity_test"),
        username: ENV.fetch("MYSQL_USER", "root"),
        password: ENV.fetch("MYSQL_PASSWORD", ""),
        host: ENV.fetch("MYSQL_HOST", "127.0.0.1"),
        pool: Integer(ENV.fetch("DB_POOL", "64"))
      }
    else
      tmp_dir = File.expand_path("../tmp", __dir__)
      FileUtils.mkdir_p(tmp_dir)
      db_path = ENV.fetch("SQLITE_DB_PATH", File.join(tmp_dir, "test_#{Process.pid}.sqlite3"))
      {
        adapter: "sqlite3",
        database: db_path,
        timeout: 10_000,
        pool: Integer(ENV.fetch("DB_POOL", "64")),
        pragmas: {
          journal_mode: "WAL",
          busy_timeout: 10_000,
          foreign_keys: "ON"
        }
      }
    end
  end

  def connect!
    cfg = config
    ActiveRecord::Base.establish_connection(cfg)
    if cfg[:adapter] == "sqlite3"
      ActiveRecord::Base.connection.execute("PRAGMA journal_mode = WAL")
      ActiveRecord::Base.connection.execute("PRAGMA busy_timeout = 10000")
      ActiveRecord::Base.connection.execute("PRAGMA foreign_keys = ON")
    end
    ActsAtCapacityTestSchema.define!
  end

  def reset_tables!
    tables = %w[
      acts_at_capacity_ledger_entries
      acts_at_capacity_reservations
      acts_at_capacity_exceptions
      acts_at_capacity_rules
      acts_at_capacity_lock_buckets
      bookings
      zones
      locations
    ]
    tables.each do |table|
      ActiveRecord::Base.connection.execute("DELETE FROM #{table}")
    end
  end
end

ActsAtCapacityTestDB.connect!

module ActsAtCapacity
  class TestCase < ActiveSupport::TestCase
    include ActiveSupport::Testing::TimeHelpers

    def run
      Time.use_zone("UTC") { super }
    end

    def setup
      super
      ActsAtCapacity.reset_configuration!
      ActsAtCapacityTestDB.reset_tables!
    end

    def teardown
      ActsAtCapacity.reset_configuration!
      super
    end

    def postgresql?
      ActiveRecord::Base.connection.adapter_name.downcase.include?("postgres")
    end

    def sqlite?
      ActiveRecord::Base.connection.adapter_name.downcase.include?("sqlite")
    end

    def count_queries(&)
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        if payload[:name] == "SCHEMA" || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE|PRAGMA)/i)
          next
        end

        queries << payload[:sql]
      end
      yield
      queries.size
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end
  end
end
