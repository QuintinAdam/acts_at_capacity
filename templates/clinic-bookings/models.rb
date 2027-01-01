# frozen_string_literal: true

class ClinicRoom < ApplicationRecord
  SLOT_CUTOFFS = {
    slot_09: "07:00",
    slot_11: "09:00",
    slot_14: "12:00",
    slot_16: "14:00"
  }.freeze

  has_many :appointments, dependent: :restrict_with_exception

  acts_at_capacity(
    time_zone: :time_zone,
    usual_open_weekdays: [1, 2, 3, 4, 5],
    slots: SLOT_CUTOFFS.keys,
    cutoff: ->(date:, slot:, holder: nil) { SLOT_CUTOFFS.fetch(slot&.to_sym, "14:00") },
    min_lead_time: 1.hour,
    skip_weekends: true,
    skip_closed_days: true,
    hold_ttl: 10.minutes
  )
end

class Appointment < ApplicationRecord
  belongs_to :clinic_room
end
