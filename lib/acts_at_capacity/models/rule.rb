# frozen_string_literal: true

module ActsAtCapacity
  class Rule < ApplicationRecord
    self.table_name = "acts_at_capacity_rules"

    RULE_KINDS = %w[weekday date window].freeze

    validates :holder_type, :holder_id, :rule_kind, presence: true
    validates :rule_kind, inclusion: { in: RULE_KINDS }
    validates :cap, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
    validates :priority, numericality: { only_integer: true }
    validates :weekday, inclusion: { in: 0..6 }, allow_nil: true
    validates :weekday,
              uniqueness: { scope: %i[tenant_id holder_type holder_id slot] },
              if: -> { rule_kind == "weekday" }
    validates :date,
              uniqueness: { scope: %i[tenant_id holder_type holder_id slot] },
              if: -> { rule_kind == "date" }
    validate :validate_kind_fields

    scope :for_holder, lambda { |scope|
      where(tenant_id: scope.tenant_id, holder_type: scope.holder_type, holder_id: scope.holder_id)
    }
    scope :for_slot, ->(slot) { where(slot: Scope.normalize_slot(slot)) }
    scope :weekday_rules, -> { where(rule_kind: "weekday") }
    scope :date_rules, -> { where(rule_kind: "date") }
    scope :window_rules, -> { where(rule_kind: "window") }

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

    def covers_date?(target_date)
      case rule_kind
      when "weekday" then weekday == target_date.wday
      when "date" then date == target_date
      when "window" then target_date.between?(starts_on, ends_on)
      else false
      end
    end

    def span_days
      return 1 if rule_kind == "date"
      return (ends_on - starts_on).to_i + 1 if rule_kind == "window" && starts_on && ends_on

      Float::INFINITY
    end

    private

    def normalize_strings
      self.tenant_id = Tenancy.normalize_id(tenant_id)
      self.slot = Scope.normalize_slot(slot)
    end

    def validate_kind_fields
      case rule_kind
      when "weekday" then validate_weekday_fields
      when "date" then validate_date_fields
      when "window" then validate_window_fields
      end
    end

    def validate_weekday_fields
      errors.add(:weekday, "must be present for weekday rules") if weekday.nil?
      errors.add(:date, "must be blank for weekday rules") unless date.nil?
      errors.add(:starts_on, "must be blank for weekday rules") unless starts_on.nil?
      errors.add(:ends_on, "must be blank for weekday rules") unless ends_on.nil?
    end

    def validate_date_fields
      errors.add(:date, "must be present for date rules") if date.nil?
      errors.add(:weekday, "must be blank for date rules") unless weekday.nil?
      errors.add(:starts_on, "must be blank for date rules") unless starts_on.nil?
      errors.add(:ends_on, "must be blank for date rules") unless ends_on.nil?
    end

    def validate_window_fields
      errors.add(:starts_on, "must be present for window rules") if starts_on.nil?
      errors.add(:ends_on, "must be present for window rules") if ends_on.nil?
      errors.add(:weekday, "must be blank for window rules") unless weekday.nil?
      errors.add(:date, "must be blank for window rules") unless date.nil?
      return unless starts_on && ends_on && ends_on < starts_on

      errors.add(:ends_on, "must be on or after starts_on")
    end
  end
end
