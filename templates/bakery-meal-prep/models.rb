# frozen_string_literal: true

class BakeryKitchen < ApplicationRecord
  has_many :prep_batch_orders, dependent: :restrict_with_exception

  acts_at_capacity(
    time_zone: :time_zone,
    usual_open_weekdays: [1, 2, 3, 4, 5, 6],
    slots: %i[morning afternoon],
    cutoff: "16:00",
    min_lead_days: 2,
    skip_closed_days: true,
    skip_weekends: false,
    hold_ttl: 10.minutes,
    low_capacity_threshold: 0.8
  )
end

class PrepBatchOrder < ApplicationRecord
  belongs_to :bakery_kitchen
end
