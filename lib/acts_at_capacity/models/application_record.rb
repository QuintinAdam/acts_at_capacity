# frozen_string_literal: true

module ActsAtCapacity
  class ApplicationRecord < ActiveRecord::Base
    self.abstract_class = true
  end
end
