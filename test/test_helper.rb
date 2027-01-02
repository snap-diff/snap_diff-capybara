# frozen_string_literal: true

if ENV["COVERAGE"]
  require "simplecov"
  SimpleCov.start "test_frameworks" do
    enable_coverage :branch
    minimum_coverage line: 90, branch: 68

    add_filter("gemfiles")
    add_filter("test")
  end
end

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "pathname"
TEST_IMAGES_DIR = Pathname.new(File.expand_path("fixtures/images", __dir__))

# The child environment for a subprocess probe that chdirs OUT of the project
# to exercise a load path it built itself. Such a probe must not inherit this
# repo's development bundle, and dropping these four is the whole of it:
#
# - BUNDLER_SETUP is the one that bit us. RubyGems ends rubygems.rb with
#   `require ENV["BUNDLER_SETUP"] if ENV["BUNDLER_SETUP"] && !defined?(Bundler)`,
#   so ANY child re-enters bundler/setup before it reaches `-e`. That resolves
#   BUNDLE_GEMFILE -- which .github/workflows/test.yml sets to the RELATIVE
#   `gemfiles/<gemfile>` -- against the child's cwd, i.e. the tmpdir, and the
#   child dies with Bundler::GemfileNotFound before running a line of the probe.
#   Bundler >= 2.6 rewrites BUNDLE_GEMFILE to an absolute path during setup and
#   the 2.5 that ships with ruby 3.3 does not, so this was green everywhere but
#   the 3.3 cells -- and invisible under `bundle exec`, which expands it too.
# - RUBYOPT carries `-r<abs>/bundler/setup`, the same door.
# - RUBYLIB and BUNDLE_GEMFILE inject the development load path directly.
#
# Scrubbing is not sufficient on its own -- the probe must ALSO chdir out of
# the project, or RubyGems finds gems.rb and puts all of it back. Probes that
# stay inside the project root (`chdir: PROJECT_ROOT`) genuinely want the
# bundle and must NOT use this.
PROBE_ENV = {
  "BUNDLER_SETUP" => nil,
  "BUNDLE_GEMFILE" => nil,
  "RUBYLIB" => nil,
  "RUBYOPT" => nil
}.freeze

require "support/setup_rails_app"
require "minitest/autorun"

require "capybara/minitest"
require "support/setup_capybara"

require "snap_diff/integrations/minitest"

# The 2.0-only test scaffolding -- suppressing the migration notice and the
# removal warnings for the suites that exercise removed APIs on purpose --
# lives with the tree those suites live in. test/legacy is deleted in 2.1, so
# the canonical suite never reaches any of it.
require "legacy/support" if File.exist?(File.expand_path("legacy/support.rb", __dir__))

# v2 step 8: the suite exercises only canonical SnapDiff:: names, so any
# legacy-shim deprecation warning during a test run is a bug in the
# referencing test -- fail loud at the resolution site instead of letting
# it scroll by on stderr. Tests that exercise the legacy surface on purpose
# opt out per test: namespace_forwarding_test silences deprecations in its
# own setup; the deprecation-machinery tests set `expected = true` around
# the warnings they capture and assert on. A plain module flag (not a
# thread-local) so warnings emitted from threads a test spawns are covered
# too; tests run serially, so there is no cross-test race.
module SnapDiffDeprecationGuard
  singleton_class.attr_accessor :expected

  def warn(message, ...)
    if message.to_s.include?("[snap_diff deprecation]") && !SnapDiffDeprecationGuard.expected
      raise "old-namespace constant resolved inside the test suite: #{message}"
    end

    super
  end
end
Warning.extend(SnapDiffDeprecationGuard)

require "support/stub_test_methods"
require "support/setup_capybara_drivers"
require "support/test_helpers"

SnapDiff.config.root = Rails.root
SnapDiff.config.save_path = "./doc/screenshots"

# libvips is the only backend 2.1 supports. On the 2.0 line it is optional so
# the vips-gated tests skip themselves, but CI and `rake test:canonical` must
# have it installed.
begin
  require "vips"
rescue LoadError
  # tested by the vips-gated tests skipping
end
if !defined?(Vips) && (!ENV["CI"].to_s.empty? || ENV["SNAP_DIFF_REQUIRE_VIPS"] == "1")
  abort("[snap_diff] libvips is required for CI and `rake test:canonical`: install system libvips and the ruby-vips gem")
end

class ActiveSupport::TestCase
  include TestHelpers::Assertions
  include TestHelpers::DriverSetup
  include TestHelpers::TestData

  # Set up fixtures and test helpers
  self.file_fixture_path = Pathname.new(File.expand_path("fixtures", __dir__))

  # Snapshot ALL global config state before each test, restore after.
  # Prevents one test from poisoning another via leaked config changes.
  # Since ADR-008 step 1 the single storage is the SnapDiff.config instance
  # (the legacy Capybara::Screenshot / ::Diff accessors delegate to it), so
  # snapshotting its instance variables covers both surfaces.
  setup do
    config = SnapDiff.config
    @_global_snapshots = config.instance_variables.map { |iv|
      [iv, config.instance_variable_get(iv)]
    }
    @_orig_cwd = Dir.pwd
    @_orig_capybara_app = Capybara.app

    SnapDiff.config.record = :once
    SnapDiff.config.blur_active_element = false
    SnapDiff.config.hide_caret = false
    SnapDiff.config.disable_animations = false
  end

  teardown do
    # Restore all global config state
    @_global_snapshots&.each do |iv, val|
      SnapDiff.config.instance_variable_set(iv, val)
    end
    Dir.chdir(@_orig_cwd) if @_orig_cwd && Dir.pwd != @_orig_cwd
    Capybara.app = @_orig_capybara_app if @_orig_capybara_app
    SnapDiff::SnapManager.cleanup! unless persist_comparisons?
    # Process-global, like the reporter list: without this the whole suite's
    # baseline-less screenshots pile up and get listed in one enormous line
    # at the end of `rake test`.
    SnapDiff::Reporting.reset_run_totals!
  end

  def persist_comparisons?
    ENV["DEBUG"] || ENV["DISABLE_ROLLBACK_COMPARISON_RUNTIME_FILES"] || ENV["RECORD_SCREENSHOTS"]
  end

  def optional_test
    unless ENV["DISABLE_SKIP_TESTS"]
      skip "This is optional test! To enable provide DISABLE_SKIP_TESTS=1"
    end
  end

  private

  def fixture_image_path_from(original_new_image, ext = "png")
    file_fixture("images/#{original_new_image}.#{ext}")
  end

  def assert_same_images(expected_image_name, image_path)
    expected_image_path = file_fixture("comparisons/#{expected_image_name}")
    assert_predicate(SnapDiff::Comparison.new(image_path, expected_image_path, default_comparison_options), :quick_equal?)
  end

  def assert_stored_screenshot(filename)
    assert_includes(
      SnapDiff::SnapManager.screenshots,
      filename,
      "Screenshot #{filename} not found in #{SnapDiff::SnapManager.instance.root}"
    )
  end
end
