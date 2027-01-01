# frozen_string_literal: true

class FulfillmentHub < ApplicationRecord
  has_many :delivery_zones, dependent: :destroy

  acts_at_capacity(
    time_zone: :time_zone,
    usual_open_weekdays: [1, 2, 3, 4, 5, 6],
    slots: %i[am pm],
    cutoff: { 6 => "11:00", default: "14:00" },
    min_lead_time: 2.hours,
    skip_closed_days: true,
    hold_ttl: 15.minutes,
    low_capacity_threshold: 0.85
  )
end

class DeliveryZone < ApplicationRecord
  belongs_to :fulfillment_hub

  acts_at_capacity(
    parent: :fulfillment_hub,
    cascade_to_parent: true,
    extra_lead_time: 1.hour,
    extra_lead_days: 0
  )
end

class Order < ApplicationRecord
  belongs_to :delivery_zone
end
