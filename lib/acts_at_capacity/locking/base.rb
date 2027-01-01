# frozen_string_literal: true

require "digest"
require "json"

module ActsAtCapacity
  module Locking
    class Base
      attr_reader :connection

      def self.canonical_key(scope, date)
        JSON.generate([
                        "acts_at_capacity",
                        Tenancy.lock_namespace(explicit: scope.tenant_id),
                        scope.holder_type,
                        scope.holder_id,
                        date.to_date.iso8601,
                        scope.slot
                      ])
      end

      def self.lock_key_digest(key)
        Digest::SHA256.digest(key).unpack1("q>")
      end

      def self.lock_key_hex(key)
        Digest::SHA256.hexdigest(key)
      end

      def self.canonical_idempotency_key(scope, idempotency_key)
        JSON.generate([
                        "acts_at_capacity",
                        Tenancy.lock_namespace(explicit: scope.tenant_id),
                        "idempotency",
                        scope.holder_type,
                        scope.holder_id,
                        idempotency_key
                      ])
      end

      def self.sorted_keys(entries)
        entries.filter_map do |entry|
          case entry
          when String
            entry
          when Array
            canonical_key(entry[0], entry[1])
          else
            raise ArgumentError, "Invalid lock entry: #{entry.inspect}"
          end
        end.uniq.sort
      end

      def initialize(connection = ActsAtCapacity::ApplicationRecord.connection)
        @connection = connection
      end

      def locking_read?
        false
      end

      def with_locks(_sorted_keys)
        raise NotImplementedError, "#{self.class.name} must implement #with_locks"
      end

      protected

      def config
        ActsAtCapacity.configuration
      end

      def transaction_open?
        connection.transaction_open?
      end
    end
  end
end
