# frozen_string_literal: true

require "open3"
require_relative "test_helper"

module ActsAtCapacity
  class CleanRoomAuditTest < TestCase
    def test_clean_room_audit_script_passes
      script_path = File.expand_path("../script/clean_room_audit.sh", __dir__)

      assert_path_exists script_path
      assert_predicate File.stat(script_path), :executable?

      stdout, stderr, status = Open3.capture3(script_path)

      assert_predicate status, :success?, "Clean-room audit failed:\n#{stderr}"
      assert_includes stdout, "CLEAN_ROOM_AUDIT_PASSED"
    end
  end
end
