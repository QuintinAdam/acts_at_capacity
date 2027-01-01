# frozen_string_literal: true

namespace :acts_at_capacity do # rubocop:disable Metrics/BlockLength
  desc "Expire active holds whose expires_at has elapsed"
  task expire_holds: :environment do
    batch_size = Integer(ENV.fetch("BATCH_SIZE", "500"))
    expired = ActsAtCapacity.expire_holds!(batch_size: batch_size)
    puts "Expired #{expired} hold(s)."
  end

  desc "Reconcile reservation totals against the append-only ledger for a holder"
  task reconcile: :environment do
    holder_type = ENV.fetch("HOLDER_TYPE", nil)
    holder_id = ENV.fetch("HOLDER_ID", nil)
    from = ENV["FROM"] ? Date.parse(ENV["FROM"]) : 30.days.ago.to_date
    to = ENV["TO"] ? Date.parse(ENV["TO"]) : Date.current

    holder = if holder_type.present? && holder_id.present?
               klass = holder_type.safe_constantize
               unless klass.is_a?(Class) && klass < ActiveRecord::Base &&
                      klass.respond_to?(:acts_at_capacity_options)
                 abort "Unsupported HOLDER_TYPE: #{holder_type} (must declare acts_at_capacity)"
               end

               klass.find(holder_id)
             else
               :global
             end

    proxy = ActsAtCapacity.for(holder)
    result = proxy.capacity_ledger.reconcile(from: from, to: to)
    puts "Reconciliation (#{from}..#{to}) for #{proxy}: #{result.inspect}"
  end

  desc "Print summary diagnostics for acts_at_capacity tables"
  task diagnostics: :environment do
    now = Time.current
    rules_count = ActsAtCapacity::Rule.count
    exceptions_count = ActsAtCapacity::Exception.count
    confirmed_count = ActsAtCapacity::Reservation.where(status: "confirmed").count
    active_holds_count = ActsAtCapacity::Reservation.active_holds_at(now).count
    expired_pending_count = ActsAtCapacity::Reservation.expired_holds_at(now).count
    forced_count = ActsAtCapacity::Reservation.where(forced: true).count
    ledger_count = ActsAtCapacity::LedgerEntry.count

    puts <<~REPORT
      acts_at_capacity diagnostics (#{now.utc.iso8601})
      ------------------------------------------------
      rules:                 #{rules_count}
      exceptions:            #{exceptions_count}
      confirmed:             #{confirmed_count}
      active_holds:          #{active_holds_count}
      expired_holds_pending: #{expired_pending_count}
      forced_overrides:      #{forced_count}
      ledger_entries:        #{ledger_count}
    REPORT
  end
end # rubocop:enable Metrics/BlockLength
