# frozen_string_literal: true

module ActsAtCapacity
  module Locking
    class Null < Base
      def locking_read?
        false
      end

      def with_locks(_sorted_keys, &)
        connection.transaction(requires_new: !transaction_open?, &)
      end
    end
  end
end
