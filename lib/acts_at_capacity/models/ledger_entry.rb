# frozen_string_literal: true

module ActsAtCapacity
  # Strictly append-only audit journal entry. Persisted records cannot be updated or destroyed.
  class LedgerEntry < ApplicationRecord
    self.table_name = "acts_at_capacity_ledger_entries"

    EVENT_TYPES = %w[
      held
      claimed
      confirmed
      released
      expired
      adjusted
      rescheduled_out
      rescheduled_in
      forced_override
    ].freeze

    belongs_to :reservation,
               class_name: "ActsAtCapacity::Reservation",
               optional: true,
               inverse_of: :ledger_entries

    validates :holder_type, :holder_id, :date, :event_type, presence: true
    validates :holder_type, :actor, length: { maximum: 128 }, allow_nil: true
    validates :holder_id, :slot, :tenant_id, length: { maximum: 64 }, allow_nil: true
    validates :event_type, inclusion: { in: EVENT_TYPES }
    validates :delta, numericality: { only_integer: true }

    scope :for_holder, lambda { |scope|
      where(tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id)
    }
    scope :for_slot, ->(slot) { where(slot: Scope.normalize_slot(slot)) }
    scope :in_range, ->(from, to) { where(date: from..to) }

    before_validation :normalize_strings
    before_update :reject_mutation!
    before_destroy :reject_mutation!

    def readonly?
      !new_record? || super
    end

    def slot_symbol
      Scope.display_slot(slot)
    end

    def slot=(value)
      super(Scope.normalize_slot(value))
    end

    def tenant_id=(value)
      super(Tenancy.normalize_id(value))
    end

    private

    def normalize_strings
      self.tenant_id = Tenancy.normalize_id(tenant_id)
      self.slot = Scope.normalize_slot(slot)
    end

    def reject_mutation!
      raise ActiveRecord::ReadOnlyRecord, "ActsAtCapacity::LedgerEntry is append-only and immutable"
    end
  end
end
