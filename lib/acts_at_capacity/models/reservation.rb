# frozen_string_literal: true

module ActsAtCapacity
  class Reservation < ApplicationRecord
    self.table_name = "acts_at_capacity_reservations"

    STATUSES = %w[held confirmed released expired].freeze

    belongs_to :parent_reservation,
               class_name: "ActsAtCapacity::Reservation",
               optional: true
    has_many :child_reservations,
             class_name: "ActsAtCapacity::Reservation",
             foreign_key: :parent_reservation_id,
             dependent: :nullify,
             inverse_of: :parent_reservation
    has_many :ledger_entries,
             class_name: "ActsAtCapacity::LedgerEntry",
             dependent: :nullify,
             inverse_of: :reservation

    validates :holder_type, :holder_id, :date, :status, presence: true
    validates :status, inclusion: { in: STATUSES }
    validates :weight, numericality: { only_integer: true, greater_than: 0 }
    validates :expires_at, presence: true, if: :held?
    validates :idempotency_key,
              uniqueness: { scope: %i[tenant_id holder_type holder_id] },
              allow_nil: true

    scope :for_holder, lambda { |scope|
      where(tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id)
    }
    scope :for_slot, ->(slot) { where(slot: Scope.normalize_slot(slot)) }
    scope :active_at, lambda { |now = Time.current|
      where(status: "confirmed").or(where(status: "held").where("expires_at > ?", now))
    }
    scope :active_holds_at, ->(now = Time.current) { where(status: "held").where("expires_at > ?", now) }
    scope :expired_holds_at, ->(now = Time.current) { where(status: "held").where("expires_at <= ?", now) }

    before_validation :normalize_strings

    def slot_symbol
      Scope.display_slot(slot)
    end

    def slot=(value)
      super(Scope.normalize_slot(value))
    end

    def tenant_id=(value)
      super(Tenancy.normalize_id(value))
    end

    def held? = status == "held"
    def confirmed? = status == "confirmed"
    def released? = status == "released"
    def expired? = status == "expired"

    def hold_expired?(now = Time.current)
      held? && expires_at.present? && expires_at <= now
    end

    def active?(now = Time.current)
      confirmed? || (held? && expires_at.present? && expires_at > now)
    end

    def scope
      Scope.new(tenant_id: tenant_id, holder_type: holder_type, holder_id: holder_id, slot: slot)
    end

    # Lifecycle operations delegated to ActsAtCapacity::Ledger::Operations (loaded in Phase 1C).
    def confirm!(**kwargs)
      ActsAtCapacity::Ledger::Operations.confirm!(self, **kwargs)
    end

    def release!(**kwargs)
      ActsAtCapacity::Ledger::Operations.release!(self, **kwargs)
    end

    def extend!(**kwargs)
      ActsAtCapacity::Ledger::Operations.extend!(self, **kwargs)
    end

    def adjust_weight!(**kwargs)
      ActsAtCapacity::Ledger::Operations.adjust_weight!(self, **kwargs)
    end

    def reschedule!(**kwargs)
      ActsAtCapacity::Ledger::Operations.reschedule!(self, **kwargs)
    end

    private

    def normalize_strings
      self.tenant_id = Tenancy.normalize_id(tenant_id)
      self.slot = Scope.normalize_slot(slot)
    end
  end
end
