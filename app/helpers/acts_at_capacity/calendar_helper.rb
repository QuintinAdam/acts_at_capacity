# frozen_string_literal: true

module ActsAtCapacity
  module CalendarHelper
    STATE_LABELS = {
      open: "OPEN",
      opened: "OPENED",
      full: "FULL",
      closed: "CLOSED",
      usual_closed: "OFF",
      parent_closed: "PARENT CLOSED",
      cutoff_passed: "CUTOFF",
      past: "PAST"
    }.freeze

    TOGGLE_LABELS = {
      close: "Close",
      open: "Open",
      undo: "Undo"
    }.freeze

    def aac_day_state_class(day)
      classes = ["aac-day", "aac-state-#{day.state}"]
      classes << "aac-day-over" if day.respond_to?(:over?) && day.over?
      classes << "aac-day-bookable" if day.respond_to?(:bookable?) && day.bookable?
      classes.join(" ")
    end

    def aac_state_label(state)
      STATE_LABELS.fetch(state.to_sym, state.to_s.upcase)
    end

    def aac_toggle_label(action)
      TOGGLE_LABELS.fetch(action.to_sym, action.to_s.capitalize)
    end

    def aac_utilization_percent(day)
      return 0 if day.cap.nil? || day.cap <= 0

      [(day.used.to_f / day.cap * 100).round, 100].min
    end

    def aac_holder_key(holder_type, holder_id = nil)
      return "global" if holder_type == "Global" && (holder_id.nil? || holder_id == "global")
      return "#{holder_type}:#{holder_id}" if holder_id

      scope = Scope.for(holder_type)
      return "global" if scope.holder_type == "Global" && scope.holder_id == "global"

      "#{scope.holder_type}:#{scope.holder_id}"
    end

    def aac_month_weeks(month_start)
      grid_start = month_start.beginning_of_week(:sunday)
      grid_end = month_start.end_of_month.end_of_week(:sunday)
      (grid_start..grid_end).to_a.each_slice(7).to_a
    end

    def aac_weekday_headers
      Date::ABBR_DAYNAMES
    end

    def aac_route_proxy
      if respond_to?(:toggle_exception_path) && respond_to?(:upsert_date_rule_path) && respond_to?(:calendar_path)
        self
      elsif respond_to?(:acts_at_capacity)
        acts_at_capacity
      else
        ActsAtCapacity::Engine.routes.url_helpers
      end
    end

    def aac_month_range_label(months_to_render)
      return months_to_render.first.strftime("%B %Y") if months_to_render.size <= 1

      first = months_to_render.first
      last = months_to_render.last
      if first.year == last.year
        "#{first.strftime("%b")} – #{last.strftime("%b %Y")}"
      else
        "#{first.strftime("%b %Y")} – #{last.strftime("%b %Y")}"
      end
    end
  end
end
