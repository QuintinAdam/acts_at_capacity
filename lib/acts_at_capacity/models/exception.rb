# frozen_string_literal: true

module ActsAtCapacity
  class Exception < ApplicationRecord
    self.table_name = "acts_at_capacity_exceptions"

    validates :holder_type, :holder_id, :date, presence: true
    validates :holder_type, :actor, length: { maximum: 128 }, allow_nil: true
    validates :holder_id, :slot, :tenant_id, length: { maximum: 64 }, allow_nil: true
    validates :available, inclusion: { in: [true, false] }
    validates :reason, length: { maximum: 255 }, allow_nil: true
    validates :date, uniqueness: { scope: %i[tenant_id holder_type holder_id slot] }

    scope :for_holder, lambda { |scope|
      where(tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id)
    }
    scope :for_slot, ->(slot) { where(slot: Scope.normalize_slot(slot)) }
    scope :opened, -> { where(available: true) }
    scope :closed, -> { where(available: false) }
    scope :in_range, ->(from, to) { where(date: from..to) }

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

    def closed?
      !available
    end

    private

    def normalize_strings
      self.tenant_id = Tenancy.normalize_id(tenant_id)
      self.slot = Scope.normalize_slot(slot)
    end
  end
end
