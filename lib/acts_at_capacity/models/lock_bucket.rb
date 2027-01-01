# frozen_string_literal: true

module ActsAtCapacity
  # Row-lock bucket used exclusively by the MySQL locking adapter.
  class LockBucket < ApplicationRecord
    self.table_name = "acts_at_capacity_lock_buckets"

    validates :lock_key, presence: true, uniqueness: true
  end
end
