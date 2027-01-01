# frozen_string_literal: true

class Location < ActiveRecord::Base
  has_many :zones, dependent: :destroy
  has_many :bookings, dependent: :destroy

  def acts_at_capacity_config
    @acts_at_capacity_config ||= {
      time_zone: :time_zone,
      usual_open_weekdays: [1, 2, 3, 4, 5, 6],
      slots: %i[am pm],
      cutoff: "14:00",
      min_lead_time: nil,
      min_lead_days: 0,
      skip_closed_days: true,
      skip_weekends: false,
      hold_ttl: 15.minutes,
      low_capacity_threshold: 0.8,
      parent: nil,
      cascade_to_parent: false,
      extra_lead_time: nil,
      extra_lead_days: 0,
      modules: %i[limits calendar cutoffs ledger]
    }
  end

  def capacity_parent
    nil
  end

  def capacity_time_zone
    time_zone.presence || ActsAtCapacity.configuration.default_time_zone
  end
end

class Zone < ActiveRecord::Base
  belongs_to :location

  def acts_at_capacity_config
    @acts_at_capacity_config ||= {
      time_zone: :time_zone,
      usual_open_weekdays: [1, 2, 3, 4, 5, 6],
      slots: %i[am pm],
      cutoff: nil,
      min_lead_time: nil,
      min_lead_days: 0,
      skip_closed_days: true,
      skip_weekends: false,
      hold_ttl: 15.minutes,
      low_capacity_threshold: 0.8,
      parent: :location,
      cascade_to_parent: true,
      extra_lead_time: nil,
      extra_lead_days: 0,
      modules: %i[limits calendar cutoffs ledger]
    }
  end

  def capacity_parent
    location
  end

  def capacity_time_zone
    time_zone.presence || location&.capacity_time_zone || ActsAtCapacity.configuration.default_time_zone
  end
end

class Booking < ActiveRecord::Base
  belongs_to :location
end
