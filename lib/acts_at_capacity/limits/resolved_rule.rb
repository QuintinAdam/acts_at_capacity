# frozen_string_literal: true

module ActsAtCapacity
  module Limits
    ResolvedRule = Data.define(:rule, :cap, :rule_kind, :slot, :priority, :span_days) do
      def limited?
        !cap.nil?
      end

      def closed?
        cap&.zero? || false
      end

      def unlimited?
        cap.nil?
      end
    end
  end
end
