# frozen_string_literal: true

require "test_helper"
require "open3"
require "unit/config_default_timing_test" # single source of truth for the probe scripts

# LEGACY SURFACE (test/legacy/, see the Rakefile).
#
# The v1 half of config_default_timing_test.rb. Two claims, both about the
# old entry points and the old accessor view, both deleted in 2.1:
#
# 1. every legacy entry point produces the SAME require-time defaults and
#    the same freezing/liveness behaviour as the canonical ones -- proved by
#    re-running the canonical file's probe scripts verbatim under a v1
#    PROBE_ENTRY, so the two files can never drift;
# 2. every mapped setting reads identically through SnapDiff.config and
#    through its legacy mattr_accessor. Together with (1) that is exactly
#    what the old `check_both` asserted: the value is right via config, and
#    the two surfaces cannot fork.
class LegacyConfigDefaultTimingTest < ActiveSupport::TestCase
  ENTRY_POINTS = %w[
    capybara_screenshot_diff
    capybara_screenshot_diff/minitest
    capybara/screenshot/diff
  ].freeze

  def run_probe(script, env)
    out, status = Open3.capture2e(env, RbConfig.ruby, "-Ilib", "-e", script)

    assert status.success?, "probe failed:\n#{out}"
  end

  # Probe B: fail_if_new precedence (removed API, 2.0-only).
  CI_PRECEDENCE_SCRIPT = ConfigDefaultTimingTest::CHECK_HELPER + <<~RUBY
    require ENV.fetch("PROBE_ENTRY")
    check("CI=1 at require", true, SnapDiff.config.fail_if_new)

    ENV.delete("CI")
    check("CI unset after require is seen", false, SnapDiff.config.fail_if_new)

    ENV["CI"] = "1"
    SnapDiff.config.fail_if_new = false
    check("explicit false outranks CI=1", false, SnapDiff.config.fail_if_new)

    ENV.delete("CI")
    SnapDiff.config.fail_if_new = true
    check("explicit true outranks CI unset", true, SnapDiff.config.fail_if_new)

    ENV["CI"] = "1"
    SnapDiff.config.fail_if_new = nil
    check("nil hands it back to the environment", true, SnapDiff.config.fail_if_new)
  RUBY

  BOTH_SURFACES_SCRIPT = ConfigDefaultTimingTest::CHECK_HELPER + <<~'RUBY'
    require ENV.fetch("PROBE_ENTRY")

    SnapDiff::LegacyShims::CONFIG_MAPPING.each do |name, (mod, mattr)|
      check("SnapDiff.config.#{name} vs #{mod}.#{mattr}", mod.public_send(mattr), SnapDiff.config.public_send(name))
    end
  RUBY

  ENTRY_POINTS.each do |entry|
    test "#{entry}: defaults snapshot matches; pwd frozen at require, wait and fail_if_new live" do
      run_probe(ConfigDefaultTimingTest::SNAPSHOT_SCRIPT, {"PROBE_ENTRY" => entry, "CI" => nil})
    end

    test "#{entry}: an explicit fail_if_new outranks ENV['CI'], which is otherwise read live" do
      run_probe(CI_PRECEDENCE_SCRIPT, {"PROBE_ENTRY" => entry, "CI" => "1"})
    end

    test "#{entry}: Rails.root defined before require wins; reassigning it after require is not seen" do
      run_probe(ConfigDefaultTimingTest::RAILS_ROOT_SCRIPT, {"PROBE_ENTRY" => entry, "CI" => nil})
    end

    test "#{entry}: every mapped setting reads the same through config and its mattr_accessor" do
      run_probe(BOTH_SURFACES_SCRIPT, {"PROBE_ENTRY" => entry, "CI" => nil})
    end
  end
end
