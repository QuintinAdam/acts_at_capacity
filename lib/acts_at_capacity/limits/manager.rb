# frozen_string_literal: true

module ActsAtCapacity
  module Limits
    # Atomic CRUD operations for weekday, specific-date, and named-window cap rules.
    module Manager
      class << self
        def set_weekday_cap!(holder, weekday_or_range, cap, slot: nil, metadata: {}, tenant_id: :__unset__)
          validate_cap!(cap)
          scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)

          if weekday_or_range.is_a?(Enumerable)
            weekdays = normalize_weekdays!(weekday_or_range)
            Rule.transaction do
              weekdays.map { |wday| upsert_weekday_rule!(scope, wday, cap, metadata) }
            end
          else
            wday = validate_weekday!(weekday_or_range)
            Rule.transaction { upsert_weekday_rule!(scope, wday, cap, metadata) }
          end
        end

        def set_date_cap!(holder, date, cap, slot: nil, metadata: {}, tenant_id: :__unset__)
          validate_cap!(cap)
          target_date = RuleSet.coerce_date(date)
          scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)

          Rule.transaction do
            upsert_rule!(
              scope.to_query_hash.merge(rule_kind: "date", date: target_date),
              cap: cap,
              metadata: normalize_metadata(metadata)
            )
          end
        end

        def set_window_cap!(
          holder,
          name:,
          starts_on:,
          ends_on:,
          cap:,
          priority: 0,
          slot: nil,
          metadata: {},
          tenant_id: :__unset__
        )
          validate_cap!(cap)
          window_name = validate_window_name!(name)
          validate_priority!(priority)
          start_date = RuleSet.coerce_date(starts_on)
          end_date = RuleSet.coerce_date(ends_on)
          validate_window_dates!(start_date, end_date)

          scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)
          Rule.transaction do
            upsert_rule!(
              scope.to_query_hash.merge(rule_kind: "window", name: window_name),
              starts_on: start_date,
              ends_on: end_date,
              priority: priority,
              cap: cap,
              metadata: normalize_metadata(metadata)
            )
          end
        end

        def remove_cap!(holder, weekday: nil, date: nil, window: nil, slot: nil, tenant_id: :__unset__)
          validate_single_selector!(weekday, date, window)
          scope = Scope.for(holder, slot: slot, tenant_id: tenant_id)
          relation = Rule.where(scope.to_query_hash)

          if !weekday.nil?
            target_weekdays = weekday.is_a?(Enumerable) ? normalize_weekdays!(weekday) : validate_weekday!(weekday)
            relation.where(rule_kind: "weekday", weekday: target_weekdays).delete_all
          elsif !date.nil?
            relation.where(rule_kind: "date", date: RuleSet.coerce_date(date)).delete_all
          else
            relation.where(rule_kind: "window", name: validate_window_name!(window)).delete_all
          end
        end

        def validate_cap!(cap)
          unless cap.is_a?(Integer) && cap >= 0
            raise ArgumentError, "Cap must be a non-negative Integer (got #{cap.inspect})"
          end

          cap
        end

        private

        def upsert_weekday_rule!(scope, weekday, cap, metadata)
          upsert_rule!(
            scope.to_query_hash.merge(rule_kind: "weekday", weekday: weekday),
            cap: cap,
            metadata: normalize_metadata(metadata)
          )
        end

        def upsert_rule!(lookup_attrs, mutable_attrs)
          retried = false
          begin
            Rule.transaction(requires_new: true) do
              record = Rule.find_or_initialize_by(lookup_attrs)
              record.assign_attributes(mutable_attrs)
              record.save!
              record
            end
          rescue ActiveRecord::RecordNotUnique
            raise if retried

            retried = true
            retry
          end
        end

        def normalize_weekdays!(weekday_or_range)
          weekdays = weekday_or_range.map { |day| validate_weekday!(day) }.uniq
          raise ArgumentError, "At least one weekday is required" if weekdays.empty?

          weekdays
        end

        def validate_weekday!(weekday)
          unless weekday.is_a?(Integer) && weekday.between?(0, 6)
            raise ArgumentError, "Weekday must be an Integer between 0 and 6 (got #{weekday.inspect})"
          end

          weekday
        end

        def validate_window_name!(name)
          str = name.to_s.strip
          raise ArgumentError, "Window name must be non-blank" if str.empty?

          str
        end

        def validate_priority!(priority)
          return if priority.is_a?(Integer)

          raise ArgumentError, "Priority must be an Integer (got #{priority.inspect})"
        end

        def validate_window_dates!(starts_on, ends_on)
          return unless ends_on < starts_on

          raise ArgumentError, "Window ends_on (#{ends_on}) must be on or after starts_on (#{starts_on})"
        end

        def validate_single_selector!(weekday, date, window)
          count = [weekday, date, window].count { |v| !v.nil? }
          return if count == 1

          raise ArgumentError, "Specify exactly one of weekday:, date:, or window:"
        end

        def normalize_metadata(metadata)
          metadata.nil? ? {} : metadata
        end
      end
    end
  end
end
