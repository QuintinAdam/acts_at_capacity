# frozen_string_literal: true

require "test_helper"
require "rack/test"
require "tmpdir"
require "rails"
require "action_controller/railtie"
require "action_view/railtie"

# Load engine & railtie after Rails::Engine / Rails::Railtie are defined.
load File.expand_path("../lib/acts_at_capacity/engine.rb", __dir__)
load File.expand_path("../lib/acts_at_capacity/railtie.rb", __dir__)

module EngineTestApp
  class Application < Rails::Application
    tmp_root = Dir.mktmpdir("aac_engine_test_app_")
    at_exit { FileUtils.remove_entry(tmp_root) if File.directory?(tmp_root) }
    config.root = tmp_root
    config.eager_load = false
    config.secret_key_base = "acts_at_capacity_engine_test_secret_key_base_0123456789"
    config.hosts.clear if config.respond_to?(:hosts)
    config.logger = Logger.new(nil)
    config.active_support.deprecation = :log
    config.action_controller.allow_forgery_protection = false
  end
end

EngineTestApp::Application.initialize! unless EngineTestApp::Application.initialized?
EngineTestApp::Application.routes.draw do
  mount ActsAtCapacity::Engine => "/capacity"
end

class EngineTest < ActsAtCapacity::TestCase
  include Rack::Test::Methods

  FakeDay = Data.define(:date, :state, :cap, :used, :toggle_action, :over?, :overflow, :bookable?)

  class FakeCalendarGrid
    def self.build(_holder, from:, to:, slot: nil, now: nil) # rubocop:disable Lint/UnusedMethodArgument
      new(from, to)
    end

    def initialize(from, to)
      @from = from
      @to = to
      @days = (from..to).map do |d|
        FakeDay.new(
          date: d,
          state: d.day == 10 ? :full : :open,
          cap: 10,
          used: d.day == 10 ? 12 : 3,
          toggle_action: d.day == 10 ? :undo : :close,
          over?: d.day == 10,
          overflow: d.day == 10 ? 2 : 0,
          bookable?: d.day != 10
        )
      end.index_by(&:date)
    end

    def months
      [@from.beginning_of_month]
    end

    def day(date)
      @days[date]
    end
  end

  class FakeExceptionsService
    cattr_accessor :calls, default: []

    def self.toggle_date!(holder, date, slot: nil, reason: nil, actor: nil)
      calls << [holder, date, slot, reason, actor]
    end
  end

  class FakeLimitsService
    cattr_accessor :calls, default: []

    def self.set_date_cap!(holder, date, cap, slot: nil, metadata: {})
      calls << [:date, holder, date, cap, slot, metadata]
    end

    def self.set_weekday_cap!(holder, weekday, cap, slot: nil, metadata: {})
      calls << [:weekday, holder, weekday, cap, slot, metadata]
    end

    def self.cap_for(_holder, _date, slot: nil) # rubocop:disable Lint/UnusedMethodArgument
      10
    end
  end

  def app
    EngineTestApp::Application
  end

  def setup
    super
    FakeExceptionsService.calls = []
    FakeLimitsService.calls = []
  end

  def authorize_admin!
    ActsAtCapacity.configure do |c|
      c.authenticate_admin = ->(_controller) {}
    end
  end

  def with_engine_services
    defined_consts = []
    [
      [:Calendar, :Grid, FakeCalendarGrid],
      [:Calendar, :Exceptions, FakeExceptionsService],
      [:Limits, :Manager, FakeLimitsService]
    ].each do |ns_name, const_name, target|
      ns = if ActsAtCapacity.const_defined?(ns_name, false)
             ActsAtCapacity.const_get(ns_name, false)
           else
             mod = Module.new
             ActsAtCapacity.const_set(ns_name, mod)
             defined_consts << [ActsAtCapacity, ns_name]
             mod
           end
      next if ns.const_defined?(const_name, false)

      ns.const_set(const_name, target)
      defined_consts << [ns, const_name]
    end

    yield
  ensure
    defined_consts.reverse_each { |mod, name| mod.send(:remove_const, name) if mod.const_defined?(name, false) }
  end

  test "engine is fail-closed with 403 Forbidden by default on every route" do
    get "/capacity/"

    assert_equal 403, last_response.status

    get "/capacity/diagnostics"

    assert_equal 403, last_response.status

    get "/capacity/calendars/global"

    assert_equal 403, last_response.status

    post "/capacity/exceptions/toggle", holder_key: "global", date: "2027-05-10"

    assert_equal 403, last_response.status

    post "/capacity/rules/date", holder_key: "global", date: "2027-05-10", cap: 5

    assert_equal 403, last_response.status

    post "/capacity/rules/weekday", holder_key: "global", weekday: 1, cap: 20

    assert_equal 403, last_response.status
  end

  test "diagnostics renders summary metrics, holders, holds, and forced overrides" do
    authorize_admin!
    loc = Location.create!(name: "Central Hub")
    ActsAtCapacity::Rule.create!(holder_type: "Location", holder_id: loc.id.to_s, rule_kind: "weekday", weekday: 1,
                                 cap: 10)
    ActsAtCapacity::Reservation.create!(
      holder_type: "Location",
      holder_id: loc.id.to_s,
      date: Date.tomorrow,
      weight: 2,
      status: "held",
      expires_at: 20.minutes.from_now
    )
    ActsAtCapacity::Reservation.create!(
      holder_type: "Location",
      holder_id: loc.id.to_s,
      date: Date.tomorrow,
      weight: 1,
      status: "confirmed",
      forced: true,
      force_reason: "Escalated support request"
    )

    get "/capacity/diagnostics"

    assert_equal 200, last_response.status
    assert_includes last_response.body, "Capacity Diagnostics"
    assert_includes last_response.body, "Location:#{loc.id}"
    assert_includes last_response.body, "Escalated support request"
  end

  test "calendar renders turbo frame grid with day metrics and over badge" do
    authorize_admin!
    travel_to Time.utc(2027, 5, 1, 8, 0, 0) do
      global = ActsAtCapacity.for(:global)
      global.set_weekday_cap!(0..6, 10)
      ActsAtCapacity::Reservation.create!(
        holder_type: "Global",
        holder_id: "global",
        date: Date.new(2027, 5, 10),
        weight: 12,
        status: "confirmed"
      )

      get "/capacity/calendars/global", month: "2027-05"

      assert_equal 200, last_response.status
      assert_includes last_response.body, 'turbo-frame id="aac_calendar_frame"'
      assert_includes last_response.body, "May 2027"
      assert_includes last_response.body, "aac-state-open"
      assert_includes last_response.body, "aac-state-full"
      assert_includes last_response.body, "+2 OVER"
      assert_includes last_response.body, 'data-controller="capacity"'
    end
  end

  test "exception toggle supports HTML redirect and turbo_stream replace" do
    authorize_admin!
    travel_to Time.utc(2027, 5, 1, 8, 0, 0) do
      post "/capacity/exceptions/toggle", holder_key: "global", date: "2027-05-10", slot: "am"

      assert_equal 302, last_response.status
      assert_includes last_response.headers["Location"], "/capacity/calendars/global"
      assert_equal 1, ActsAtCapacity::Exception.where(holder_type: "Global", holder_id: "global",
                                                      date: Date.new(2027, 5, 10), slot: "am").count

      header "Accept", "text/vnd.turbo-stream.html"
      post "/capacity/exceptions/toggle", holder_key: "global", date: "2027-05-12"

      assert_equal 200, last_response.status
      assert_includes last_response.content_type, "text/vnd.turbo-stream.html"
      assert_includes last_response.body, '<turbo-stream action="replace" target="aac_calendar_frame">'
      assert_equal 1, ActsAtCapacity::Exception.where(holder_type: "Global", holder_id: "global",
                                                      date: Date.new(2027, 5, 12), slot: "").count
    end
  end

  test "rules upsert date and weekday validate input and delegate cleanly" do
    authorize_admin!
    post "/capacity/rules/date", holder_key: "global", date: "2027-05-15", cap: 30

    assert_equal 302, last_response.status
    assert_equal 30, ActsAtCapacity.for(:global).capacity_cap_for(Date.new(2027, 5, 15))

    post "/capacity/rules/weekday", holder_key: "global", weekday: 3, cap: 40, month: "2027-05"

    assert_equal 302, last_response.status
    assert_equal 40, ActsAtCapacity.for(:global).capacity_cap_for(Date.new(2027, 5, 12))

    post "/capacity/rules/date", holder_key: "global", date: "2027-05-15", cap: -5

    assert_equal 422, last_response.status

    post "/capacity/rules/weekday", holder_key: "global", weekday: 9, cap: 10

    assert_equal 422, last_response.status
  end

  test "calendar rejects non-ActiveRecord holder_type cleanly" do
    authorize_admin!
    get "/capacity/calendars/String:123"

    assert_equal 400, last_response.status
  end

  test "calendar rejects ActiveRecord models without ActsAtCapacity::Model" do
    authorize_admin!
    loc = Location.create!(name: "Non-Model Test")
    booking = Booking.create!(location: loc, reference: "BK-1", quantity: 1)
    get "/capacity/calendars/Booking:#{booking.id}"

    assert_equal 400, last_response.status
  end

  test "authenticate_admin returning false fails closed with 403" do
    ActsAtCapacity.configure do |c|
      c.authenticate_admin = ->(_controller) { false }
    end
    get "/capacity/diagnostics"

    assert_equal 403, last_response.status
  end

  test "diagnostics scopes counts and records to current tenant in column mode" do
    authorize_admin!
    ActsAtCapacity.configure do |c|
      c.tenancy = :column
      c.current_tenant = -> { "tenant_a" }
    end

    ActsAtCapacity::Reservation.create!(
      tenant_id: "tenant_a",
      holder_type: "Global",
      holder_id: "global",
      date: Date.tomorrow,
      weight: 1,
      status: "confirmed",
      forced: true,
      force_reason: "Tenant A visible override"
    )
    ActsAtCapacity::Reservation.create!(
      tenant_id: "tenant_b",
      holder_type: "Global",
      holder_id: "global",
      date: Date.tomorrow,
      weight: 1,
      status: "confirmed",
      forced: true,
      force_reason: "Tenant B hidden override"
    )

    get "/capacity/diagnostics"

    assert_equal 200, last_response.status
    assert_includes last_response.body, "Tenant A visible override"
    assert_not_includes last_response.body, "Tenant B hidden override"
  end
end
