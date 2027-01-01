# frozen_string_literal: true

require "active_support/core_ext/time/zones"
require "active_support/values/time_zone"

module ActsAtCapacity
  module Cutoffs
    class Policy # rubocop:disable Metrics/ClassLength
      ALL_WEEKDAYS = (0..6).to_a.freeze
      TIME_FORMAT = /\A(\d{1,2}):(\d{2})\z/

      attr_reader :holder, :config

      def initialize(holder, config: nil, ancestors: nil)
        @holder = Scope.normalize_holder(holder)
        @explicit_config = !config.nil?
        @config = normalize_config(config)
        @ancestors = ancestors || Set[holder_identity(@holder)]
        @parent_resolved = false
        @parent_policy = nil
      end

      def parent_holder
        return @parent_holder if @parent_resolved

        @parent_resolved = true
        raw = extract_parent_holder
        if raw.nil?
          @parent_holder = nil
          return nil
        end

        candidate = Scope.normalize_holder(raw)
        candidate_key = holder_identity(candidate)
        if @ancestors.include?(candidate_key)
          raise ConfigurationError,
                "Circular capacity parent chain detected at #{candidate_key.join(":")}"
        end

        @parent_holder = candidate
      end

      def parent_policy
        return @parent_policy if @parent_policy

        parent = parent_holder
        @parent_policy = parent ? self.class.new(parent, ancestors: @ancestors | [holder_identity(parent)]) : nil
      end

      def time_zone
        @time_zone ||= resolve_time_zone
      end

      def today(now = Time.current)
        now.in_time_zone(time_zone).to_date
      end

      # Returns the effective cutoff Time in this holder's time zone (DST-safe via tz.local).
      # When a parent holder exists, the stricter (earlier instant) cutoff wins.
      def cutoff_at(date, slot: nil)
        target_date = date.to_date
        own = compute_own_cutoff(target_date, slot:)
        parent_cutoff = parent_policy&.cutoff_at(target_date, slot:)

        earliest = [own, parent_cutoff].compact.min
        earliest&.in_time_zone(time_zone)
      end

      def min_lead_time
        normalize_duration(@config[:min_lead_time])
      end

      def extra_lead_time
        normalize_duration(@config[:extra_lead_time])
      end

      def effective_min_lead_time
        parts = [min_lead_time, parent_policy&.effective_min_lead_time, extra_lead_time].compact
        return nil if parts.empty?

        [parts.sum, 0.seconds].max
      end

      def min_lead_days
        [@config[:min_lead_days].to_i, 0].max
      end

      def extra_lead_days
        [@config[:extra_lead_days].to_i, 0].max
      end

      def effective_min_lead_days
        parent_days = parent_policy ? parent_policy.effective_min_lead_days : 0
        min_lead_days + parent_days + extra_lead_days
      end

      def skip_closed_days?
        return true unless @config.key?(:skip_closed_days)

        !!@config[:skip_closed_days]
      end

      def skip_weekends?
        !!@config[:skip_weekends]
      end

      def effective_skip_weekends?
        return true if skip_weekends? && (min_lead_days + extra_lead_days).positive?
        return true if parent_policy&.effective_skip_weekends? && parent_policy.effective_min_lead_days.positive?

        skip_weekends?
      end

      def effective_skip_closed_days?
        return true if skip_closed_days?
        return true if parent_policy&.effective_skip_closed_days? && parent_policy.effective_min_lead_days.positive?

        false
      end

      def usual_open_weekdays
        raw = @config[:usual_open_weekdays]
        raw = raw.arity.zero? ? invoke_zero_arity(raw) : raw.call(@holder) if raw.respond_to?(:call)
        return ALL_WEEKDAYS if raw.nil?

        Array(raw).map(&:to_i)
      end

      # Evaluates whether cutoff or lead time has elapsed for +date+.
      #
      # Lead-time anchor rule:
      # When +effective_min_lead_time+ is positive, we compare +(now + lead_time)+
      # against +cutoff_at(date, slot:)+ if defined, or end-of-day
      # +tz.local(y, m, d, 23, 59, 59)+ in the holder's time zone when no cutoff is set.
      def cutoff_passed?(date, slot: nil, now: Time.current, closed_dates: Set.new, open_predicate: nil)
        target_date = date.to_date
        local_now = now.in_time_zone(time_zone)
        current_today = local_now.to_date
        return true if target_date < current_today
        return true if parent_policy && target_date < parent_policy.today(now)

        cutoff_time = cutoff_at(target_date, slot:)
        return true if cutoff_time && local_now >= cutoff_time
        return true if lead_time_passed?(target_date, local_now, cutoff_time)
        return true if lead_days_passed?(target_date, current_today, closed_dates:, open_predicate:)

        false
      end

      def earliest_available_date(from: nil, slot: nil, now: Time.current, max_days: 365,
                                  closed_dates: Set.new, open_predicate: nil, bookable_predicate: nil)
        start_date = (from || today(now)).to_date
        if effective_min_lead_days.positive?
          predicate = open_predicate || build_open_predicate(closed_dates)
          earliest_lead = BusinessDays.advance(
            from: today(now),
            days: effective_min_lead_days,
            open_predicate: predicate,
            skip_closed_days: effective_skip_closed_days?,
            skip_weekends: effective_skip_weekends?
          )
          return nil if earliest_lead.nil?

          start_date = [start_date, earliest_lead].max
        end

        0.upto(max_days) do |offset|
          candidate = start_date + offset
          next if cutoff_passed?(candidate, slot:, now:, closed_dates:, open_predicate:)
          next if bookable_predicate && !bookable_predicate.call(candidate)

          return candidate
        end

        nil
      end

      private

      def holder_identity(holder)
        Scope.extract_holder_identity(holder)
      rescue ArgumentError
        [holder.class.name, holder.object_id.to_s]
      end

      def normalize_config(explicit)
        raw = if explicit
                explicit
              elsif @holder.respond_to?(:acts_at_capacity_config)
                @holder.acts_at_capacity_config
              end
        raw.is_a?(Hash) ? raw.transform_keys(&:to_sym) : {}
      end

      def extract_parent_holder
        return resolve_option_value(@config[:parent]) if @explicit_config && @config.key?(:parent)

        return @holder.capacity_parent if @holder.respond_to?(:capacity_parent)

        resolve_option_value(@config[:parent])
      end

      def resolve_time_zone
        raw = raw_time_zone_value
        return parse_time_zone(raw) if raw && !raw.to_s.strip.empty?

        return parent_policy.time_zone if @explicit_config && @config.key?(:parent) && parent_policy

        if @holder.respond_to?(:capacity_time_zone)
          fallback = @holder.capacity_time_zone
          return parse_time_zone(fallback) if fallback && !fallback.to_s.strip.empty?
        end

        return parent_policy.time_zone if parent_policy

        parse_time_zone(ActsAtCapacity.configuration.default_time_zone || "UTC")
      end

      def raw_time_zone_value
        spec = @config[:time_zone]
        return nil if spec.nil?
        return spec.name if spec.is_a?(ActiveSupport::TimeZone)

        resolve_option_value(spec)
      end

      def resolve_option_value(spec)
        return nil if spec.nil?
        if spec.respond_to?(:call)
          return spec.arity.zero? ? invoke_zero_arity(spec) : spec.call(@holder)
        end
        return @holder.public_send(spec) if spec.is_a?(Symbol) && @holder.respond_to?(spec)

        if spec.is_a?(Symbol)
          raise ConfigurationError,
                "Holder #{@holder.class.name} does not respond to #{spec.inspect}"
        end

        spec
      end

      def invoke_zero_arity(proc_obj)
        @holder.is_a?(GlobalHolder) ? proc_obj.call : @holder.instance_exec(&proc_obj)
      end

      def parse_time_zone(value)
        return value if value.is_a?(ActiveSupport::TimeZone)

        zone = ActiveSupport::TimeZone[value.to_s.strip]
        return zone if zone

        raise ConfigurationError, "Unknown time zone: #{value.inspect}"
      end

      def compute_own_cutoff(date, slot:)
        spec = @config[:cutoff]
        return nil if spec.nil?

        resolve_cutoff_spec(spec, date, slot:)
      end

      def resolve_cutoff_spec(spec, date, slot:)
        case spec
        when Hash
          entry = if spec.key?(date.wday)
                    spec[date.wday]
                  elsif spec.key?(date.wday.to_s)
                    spec[date.wday.to_s]
                  elsif spec.key?(:default)
                    spec[:default]
                  else
                    spec["default"]
                  end
          entry.nil? ? nil : resolve_cutoff_spec(entry, date, slot:)
        when Proc
          coerce_cutoff_result(spec.call(date:, slot:, holder: @holder), date)
        when String
          parse_time_of_day(spec, date)
        else
          coerce_cutoff_result(spec, date)
        end
      end

      def coerce_cutoff_result(result, date)
        return nil if result.nil?
        return result.in_time_zone(time_zone) if result.respond_to?(:in_time_zone) && result.is_a?(Time)
        return parse_time_of_day(result, date) if result.is_a?(String)

        raise ConfigurationError, "Unsupported cutoff value: #{result.inspect}"
      end

      def parse_time_of_day(str, date)
        match = TIME_FORMAT.match(str.strip)
        raise ConfigurationError, "Invalid cutoff time format #{str.inspect}; expected 'HH:MM'" unless match

        hour = match[1].to_i
        minute = match[2].to_i
        unless (0..23).cover?(hour) && (0..59).cover?(minute)
          raise ConfigurationError, "Cutoff time out of range: #{str.inspect}"
        end

        time_zone.local(date.year, date.month, date.day, hour, minute)
      end

      def normalize_duration(value)
        return nil if value.nil?
        return value if value.is_a?(ActiveSupport::Duration)

        ActiveSupport::Duration.build(value.to_f)
      end

      def lead_time_passed?(target_date, local_now, cutoff_time)
        lead_time = effective_min_lead_time
        return false unless lead_time&.positive?

        anchor = cutoff_time || time_zone.local(target_date.year, target_date.month, target_date.day, 23, 59, 59)
        local_now + lead_time > anchor
      end

      def lead_days_passed?(target_date, current_today, closed_dates:, open_predicate:)
        lead_days = effective_min_lead_days
        return false unless lead_days.positive?

        predicate = open_predicate || build_open_predicate(closed_dates)
        earliest = BusinessDays.advance(
          from: current_today,
          days: lead_days,
          open_predicate: predicate,
          skip_closed_days: effective_skip_closed_days?,
          skip_weekends: effective_skip_weekends?
        )
        return true if earliest.nil?

        target_date < earliest
      end

      def build_open_predicate(closed_dates)
        closed_set = closed_dates.is_a?(Set) ? closed_dates : Set.new(closed_dates)
        open_weekdays = usual_open_weekdays
        ->(d) { closed_set.exclude?(d) && open_weekdays.include?(d.wday) }
      end
    end
  end
end
