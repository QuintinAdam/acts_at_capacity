# frozen_string_literal: true

module ActsAtCapacity
  module RakeHelpers
    module_function

    def resolve_tenant_arg
      ENV["TENANT_ID"].presence || :__unset__
    end

    def scoped_model(model, tenant_filter)
      tenant_filter.nil? ? model.all : model.where(tenant_id: tenant_filter)
    end
  end
end

namespace :acts_at_capacity do # rubocop:disable Metrics/BlockLength
  desc "Expire active holds whose expires_at has elapsed"
  task expire_holds: :environment do
    raw_batch = ENV.fetch("BATCH_SIZE", "500")
    batch_size = Integer(raw_batch)
    abort "BATCH_SIZE must be a positive integer (got #{raw_batch.inspect})" unless batch_size.positive?

    expired = ActsAtCapacity.expire_holds!(batch_size: batch_size,
                                           tenant_id: ActsAtCapacity::RakeHelpers.resolve_tenant_arg)
    puts "Expired #{expired} hold(s)."
  rescue ArgumentError, TypeError => e
    abort "Invalid expire_holds parameter: #{e.message}"
  end

  desc "Reconcile reservation totals against the append-only ledger for a holder"
  task reconcile: :environment do
    holder_type = ENV["HOLDER_TYPE"].presence
    holder_id = ENV["HOLDER_ID"].presence
    if holder_type.present? ^ holder_id.present?
      abort "Provide both HOLDER_TYPE and HOLDER_ID (or omit both for :global)"
    end

    from = ENV["FROM"] ? Date.parse(ENV["FROM"]) : 30.days.ago.to_date
    to = ENV["TO"] ? Date.parse(ENV["TO"]) : Date.current

    holder = if holder_type && holder_id
               klass = holder_type.safe_constantize
               unless klass.is_a?(Class) && klass < ActiveRecord::Base &&
                      klass.respond_to?(:acts_at_capacity_options) &&
                      klass.acts_at_capacity_options.present?
                 abort "Unsupported HOLDER_TYPE: #{holder_type} (must declare acts_at_capacity)"
               end

               klass.find(holder_id)
             else
               :global
             end

    journal = ActsAtCapacity::Ledger::Journal.new(holder, tenant_id: ActsAtCapacity::RakeHelpers.resolve_tenant_arg)
    result = journal.reconcile(from: from, to: to)
    puts "Reconciliation (#{from}..#{to}) for #{ActsAtCapacity.for(holder)}: #{result.inspect}"
    abort "Ledger discrepancies detected!" unless result[:balanced]
  rescue ArgumentError => e
    abort "Invalid reconcile parameter: #{e.message}"
  end

  desc "Print summary diagnostics for acts_at_capacity tables"
  task diagnostics: :environment do
    now = Time.current
    tenant_arg = ActsAtCapacity::RakeHelpers.resolve_tenant_arg
    tenant_filter = if tenant_arg != :__unset__
                      ActsAtCapacity::Tenancy.normalize_id(tenant_arg)
                    elsif ActsAtCapacity::Tenancy.mode == :column
                      ActsAtCapacity::Tenancy.current_tenant_id
                    end
    reservations = ActsAtCapacity::RakeHelpers.scoped_model(ActsAtCapacity::Reservation, tenant_filter)
    tenancy_label = tenant_filter ? "#{ActsAtCapacity::Tenancy.mode} (tenant=#{tenant_filter})" : ActsAtCapacity::Tenancy.mode

    puts <<~REPORT
      acts_at_capacity diagnostics (#{now.utc.iso8601})
      ------------------------------------------------
      tenancy:               #{tenancy_label}
      lock_adapter:          #{ActsAtCapacity.configuration.lock_adapter}
      rules:                 #{ActsAtCapacity::RakeHelpers.scoped_model(ActsAtCapacity::Rule, tenant_filter).count}
      exceptions:            #{ActsAtCapacity::RakeHelpers.scoped_model(ActsAtCapacity::Exception, tenant_filter).count}
      confirmed:             #{reservations.where(status: "confirmed").count}
      active_holds:          #{reservations.active_holds_at(now).count}
      expired_holds_pending: #{reservations.expired_holds_at(now).count}
      forced_overrides:      #{reservations.where(forced: true).count}
      ledger_entries:        #{ActsAtCapacity::RakeHelpers.scoped_model(ActsAtCapacity::LedgerEntry, tenant_filter).count}
    REPORT
  end
end # rubocop:enable Metrics/BlockLength
