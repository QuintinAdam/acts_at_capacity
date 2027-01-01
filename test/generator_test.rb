# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "generators/acts_at_capacity/install/install_generator"

class GeneratorTest < ActsAtCapacity::TestCase
  test "install generator creates initializer and 5-table migration matching schema" do
    Dir.mktmpdir("aac_gen_test_") do |dest|
      generator = ActsAtCapacity::Generators::InstallGenerator.new([], {}, destination_root: dest)
      capture_io { generator.invoke_all }

      initializer_path = File.join(dest, "config/initializers/acts_at_capacity.rb")

      assert_path_exists initializer_path, "Expected initializer at #{initializer_path}"

      initializer_src = File.read(initializer_path)

      assert_includes initializer_src, "ActsAtCapacity.configure"
      assert_includes initializer_src, "config.tenancy = :none"
      assert_includes initializer_src, "config.lock_adapter = :auto"
      assert_includes initializer_src, "config.authenticate_admin = ->(controller) { controller.head(:forbidden) }"

      migrations = Dir.glob(File.join(dest, "db/migrate/*_create_acts_at_capacity_tables.rb"))

      assert_equal 1, migrations.size, "Expected exactly one generated migration"

      migration_src = File.read(migrations.first)

      assert_match(/class CreateActsAtCapacityTables < ActiveRecord::Migration\[\d+\.\d+\]/, migration_src)
      assert_includes migration_src, "postgresql_adapter? ? :jsonb : :json"

      %w[
        acts_at_capacity_rules
        acts_at_capacity_exceptions
        acts_at_capacity_reservations
        acts_at_capacity_ledger_entries
        acts_at_capacity_lock_buckets
      ].each do |table_name|
        assert_includes migration_src, "create_table :#{table_name}"
      end

      %w[
        idx_aac_rules_unique_weekday
        idx_aac_rules_unique_date
        idx_aac_rules_window_lookup
        idx_aac_rules_unique_window
        idx_aac_exceptions_unique_scope
        idx_aac_reservations_hot_usage
        idx_aac_reservations_idempotency
        idx_aac_reservations_expiry_sweep
        idx_aac_reservations_reservable
        idx_aac_reservations_parent
        idx_aac_reservations_owner_key
        idx_aac_ledger_reconcile
        idx_aac_ledger_reservation
        idx_aac_lock_buckets_key
      ].each do |index_name|
        assert_includes migration_src, index_name
      end

      # Verify InnoDB-safe string limits match test/support/schema.rb
      assert_includes migration_src, 't.string :tenant_id, limit: 64, null: false, default: ""'
      assert_includes migration_src, "t.string :holder_type, limit: 128, null: false"
      assert_includes migration_src, "t.string :holder_id, limit: 64, null: false"
      assert_includes migration_src, 't.string :slot, limit: 64, null: false, default: ""'

      # Ensure both generated Ruby files compile cleanly
      assert RubyVM::InstructionSequence.compile(initializer_src)
      assert RubyVM::InstructionSequence.compile(migration_src)
    end
  end
end
