# frozen_string_literal: true

module ActsAtCapacity
  module Ledger
    Result = Data.define(:success, :reservation, :error, :reason) do
      def success?
        success == true
      end

      def failure?
        !success?
      end
    end
  end
end
