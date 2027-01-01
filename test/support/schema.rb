# frozen_string_literal: true

module ActsAtCapacityTestSchema
  module_function

  def json_column_type(connection)
    connection.adapter_name.downcase.include?("postgres") ? :jsonb : :json
  end

  def define!(connection = ActiveRecord::Base.connection)
    json_type = json_column_type(connection)

    ActiveRecord::Schema.define do
      suppress_messages do
        %i[bookings zones locations].each do |table_name|
          drop_table table_name, if_exists: true, force: :cascade
        end

        create_table :locations, force: true do |t|
          t.string :name, null: false
          t.string :time_zone, null: false, default: "UTC"
          t.string :tenant_id
          t.timestamps
        end

        create_table :zones, force: true do |t|
          t.references :location, null: false, foreign_key: true
          t.string :name, null: false
          t.string :time_zone
          t.string :tenant_id
          t.timestamps
        end

        create_table :bookings, force: true do |t|
          t.references :location, null: false, foreign_key: true
          t.string :reference, null: false
          t.integer :quantity, null: false, default: 1
          t.date :scheduled_on
          t.timestamps
        end

        create_table :acts_at_capacity_rules, force: true do |t|
          t.string :tenant_id, limit: 64, null: false, default: ""
          t.string :holder_type, limit: 128, null: false
          t.string :holder_id, limit: 64, null: false
          t.string :rule_kind, limit: 16, null: false
          t.integer :weekday
          t.date :date
          t.date :starts_on
          t.date :ends_on
          t.string :name, limit: 128
          t.integer :priority, null: false, default: 0
          t.string :slot, limit: 64, null: false, default: ""
          t.integer :cap, null: false
          t.public_send(json_type, :metadata, null: false, default: {})
          t.timestamps
        end
        add_index :acts_at_capacity_rules,
                  %i[tenant_id holder_type holder_id slot weekday],
                  unique: true,
                  name: "idx_aac_rules_unique_weekday"
        add_index :acts_at_capacity_rules,
                  %i[tenant_id holder_type holder_id slot date],
                  unique: true,
                  name: "idx_aac_rules_unique_date"
        add_index :acts_at_capacity_rules,
                  %i[tenant_id holder_type holder_id slot rule_kind starts_on ends_on],
                  name: "idx_aac_rules_window_lookup"
        add_index :acts_at_capacity_rules,
                  %i[tenant_id holder_type holder_id slot name],
                  unique: true,
                  name: "idx_aac_rules_unique_window"

        create_table :acts_at_capacity_exceptions, force: true do |t|
          t.string :tenant_id, limit: 64, null: false, default: ""
          t.string :holder_type, limit: 128, null: false
          t.string :holder_id, limit: 64, null: false
          t.date :date, null: false
          t.string :slot, limit: 64, null: false, default: ""
          t.boolean :available, null: false
          t.string :reason, limit: 255
          t.string :actor, limit: 128
          t.public_send(json_type, :metadata, null: false, default: {})
          t.timestamps
        end
        add_index :acts_at_capacity_exceptions,
                  %i[tenant_id holder_type holder_id date slot],
                  unique: true,
                  name: "idx_aac_exceptions_unique_scope"

        create_table :acts_at_capacity_reservations, force: true do |t|
          t.string :tenant_id, limit: 64, null: false, default: ""
          t.string :holder_type, limit: 128, null: false
          t.string :holder_id, limit: 64, null: false
          t.date :date, null: false
          t.string :slot, limit: 64, null: false, default: ""
          t.integer :weight, null: false, default: 1
          t.string :status, limit: 16, null: false, default: "held"
          t.datetime :expires_at
          t.datetime :confirmed_at
          t.datetime :released_at
          t.string :idempotency_key, limit: 128
          t.string :idempotency_fingerprint, limit: 64
          t.string :owner_key, limit: 128
          t.string :reservable_type, limit: 128
          t.string :reservable_id, limit: 64
          t.bigint :parent_reservation_id
          t.boolean :forced, null: false, default: false
          t.text :force_reason
          t.string :actor, limit: 128
          t.public_send(json_type, :metadata, null: false, default: {})
          t.timestamps
        end
        add_index :acts_at_capacity_reservations,
                  %i[tenant_id holder_type holder_id date slot status expires_at],
                  name: "idx_aac_reservations_hot_usage"
        add_index :acts_at_capacity_reservations,
                  %i[tenant_id holder_type holder_id idempotency_key],
                  unique: true,
                  name: "idx_aac_reservations_idempotency"
        add_index :acts_at_capacity_reservations,
                  %i[status expires_at],
                  name: "idx_aac_reservations_expiry_sweep"
        add_index :acts_at_capacity_reservations,
                  %i[tenant_id reservable_type reservable_id],
                  name: "idx_aac_reservations_reservable"
        add_index :acts_at_capacity_reservations,
                  :parent_reservation_id,
                  name: "idx_aac_reservations_parent"
        add_index :acts_at_capacity_reservations,
                  %i[tenant_id holder_type holder_id owner_key status expires_at],
                  name: "idx_aac_reservations_owner_key"

        create_table :acts_at_capacity_ledger_entries, force: true do |t|
          t.string :tenant_id, limit: 64, null: false, default: ""
          t.bigint :reservation_id
          t.string :holder_type, limit: 128, null: false
          t.string :holder_id, limit: 64, null: false
          t.date :date, null: false
          t.string :slot, limit: 64, null: false, default: ""
          t.integer :delta, null: false
          t.string :event_type, limit: 32, null: false
          t.boolean :forced, null: false, default: false
          t.string :actor, limit: 128
          t.text :reason
          t.public_send(json_type, :metadata, null: false, default: {})
          t.datetime :created_at, null: false
        end
        add_index :acts_at_capacity_ledger_entries,
                  %i[tenant_id holder_type holder_id date slot created_at],
                  name: "idx_aac_ledger_reconcile"
        add_index :acts_at_capacity_ledger_entries,
                  %i[reservation_id created_at],
                  name: "idx_aac_ledger_reservation"

        create_table :acts_at_capacity_lock_buckets, force: true do |t|
          t.string :lock_key, limit: 64, null: false
          t.datetime :created_at, null: false
        end
        add_index :acts_at_capacity_lock_buckets,
                  :lock_key,
                  unique: true,
                  name: "idx_aac_lock_buckets_key"
      end
    end
  end
end
