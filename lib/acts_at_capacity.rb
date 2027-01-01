# frozen_string_literal: true

require "active_support"
require "active_support/core_ext/numeric/time"
require "active_support/core_ext/date/calculations"
require "active_support/core_ext/time/calculations"
require "active_model"
require "active_record"

require_relative "acts_at_capacity/version"
require_relative "acts_at_capacity/errors"
require_relative "acts_at_capacity/configuration"
require_relative "acts_at_capacity/tenancy"
require_relative "acts_at_capacity/scope"
require_relative "acts_at_capacity/callbacks"

require_relative "acts_at_capacity/models/application_record"
require_relative "acts_at_capacity/models/rule"
require_relative "acts_at_capacity/models/exception"
require_relative "acts_at_capacity/models/reservation"
require_relative "acts_at_capacity/models/ledger_entry"
require_relative "acts_at_capacity/models/lock_bucket"

# Optional module entry points loaded when present (Phase 1A-1D).
%w[
  acts_at_capacity/limits
  acts_at_capacity/cutoffs
  acts_at_capacity/calendar
  acts_at_capacity/locking
  acts_at_capacity/ledger
  acts_at_capacity/holder_proxy
  acts_at_capacity/model
  acts_at_capacity/railtie
  acts_at_capacity/engine
].each do |relative_path|
  full_path = File.expand_path("#{relative_path}.rb", __dir__)
  require full_path if File.exist?(full_path)
end

module ActsAtCapacity
  class << self
    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield(configuration)
      configuration
    end

    def reset_configuration!
      @configuration = Configuration.new
    end

    def for(holder)
      unless defined?(HolderProxy)
        raise ConfigurationError, "ActsAtCapacity::HolderProxy is not loaded"
      end

      HolderProxy.new(Scope.normalize_holder(holder))
    end

    def expire_holds!(**kwargs)
      unless defined?(Ledger::ExpirySweep)
        raise ConfigurationError, "ActsAtCapacity::Ledger::ExpirySweep is not loaded"
      end

      Ledger::ExpirySweep.call(**kwargs)
    end
  end
end
