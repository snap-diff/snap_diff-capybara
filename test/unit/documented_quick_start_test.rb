# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# Guards the quick-start instructions in README.md and docs/snapdiff.md (and
# the rest of docs/) against drift:
#
# 1. Every `require "snap_diff/..."` a doc shows must resolve to a real file
#    under lib/.
# 2. Each of the four documented setup paths -- Rails/Minitest, RSpec,
#    Cucumber, and non-Rails Capybara -- is exercised in a clean Ruby process
#    that requires only the documented entry point, checks the documented
#    mixin/matcher is exposed, and drives one screenshot assertion with the
#    browser stubbed out.
#
# The probes deliberately avoid the test process: this suite's test_helper
# already requires the Minitest integration, so an in-process `require` could
# not prove the documented require path itself resolves. Fixture images and a
# stub screenshoter keep them browser-free and fast.
class DocumentedQuickStartTest < ActiveSupport::TestCase
  PROJECT_ROOT = Pathname.new(__dir__).join("../..").expand_path

  DOC_FILES = [PROJECT_ROOT.join("README.md"), *Dir[PROJECT_ROOT.join("docs/*.md")].map { |path| Pathname.new(path) }]
    .sort.freeze

  REQUIRE_PATTERN = /(?<!\w)require\b\s*\(?\s*["'](snap_diff(?:\/[^"']*)?)["']/
  NONEXISTENT_CONTEXT = /LoadError|no such file|does not exist|doesn't exist|not a file/i

  # Every supported setup path the docs are expected to keep showing.
  DOCUMENTED_PATHS = %w[
    snap_diff
    snap_diff/integrations/minitest
    snap_diff/integrations/rspec
    snap_diff/integrations/cucumber
    snap_diff/static
  ].freeze

  test 'every require "snap_diff/..." shown in the docs resolves to a file under lib/' do
    occurrences = DOC_FILES.flat_map do |file|
      documented_requires(file.read).map { |occurrence| occurrence.merge(file: file) }
    end

    refute_empty occurrences, "no snap_diff require paths found in the docs -- the check would pass vacuously"

    paths = occurrences.map { |occurrence| occurrence[:path] }.uniq
    DOCUMENTED_PATHS.each do |path|
      assert_includes paths, path, "the docs no longer show require \"#{path}\""
    end

    missing = occurrences.reject { |occurrence| resolved_or_documented_missing?(occurrence) }

    assert_empty missing.map { |occurrence|
      "#{occurrence[:file].relative_path_from(PROJECT_ROOT)}:#{occurrence[:line]}: " \
        "require \"#{occurrence[:path]}\" has no lib/#{occurrence[:path]}.rb"
    }, "the docs show a require path that does not exist under lib/"
  end

  test "the documented-require check catches a missing file and ignores a documented non-existent one" do
    markdown = <<~MD
      ```ruby
      require "snap_diff/reporters/html"
      require "snap_diff/does_not_exist"
      ```
      `require "snap_diff/minitest"` raises `LoadError` — there is no such file.
    MD

    missing = documented_requires(markdown).reject { |occurrence| resolved_or_documented_missing?(occurrence) }

    assert_equal ["snap_diff/does_not_exist"], missing.map { |occurrence| occurrence[:path] }
  end

  test "Rails/Minitest quick start: documented require, mixin, and assertion work" do
    run_probe(<<~'RUBY')
      require "tmpdir"
      require "pathname"
      require "snap_diff/integrations/minitest"

      SnapDiff.silence_deprecations = true
      TEST_IMAGES_DIR = Pathname.new(File.expand_path("test/fixtures/images")).freeze
      require "support/screenshoter_stub"

      unless SnapDiff::Minitest::Assertions.ancestors.include?(SnapDiff::DSL)
        raise "SnapDiff::Minitest::Assertions does not include SnapDiff::DSL"
      end
      unless SnapDiff::Minitest::Assertions.instance_methods.include?(:assert_matches_screenshot)
        raise "SnapDiff::Minitest::Assertions lacks assert_matches_screenshot"
      end

      Capybara.app = ->(_env) { [200, {"content-type" => "text/html"}, ["<html><body>ok</body></html>"]] }

      Dir.mktmpdir do |dir|
        SnapDiff.config.root = dir
        SnapDiff.config.save_path = "doc/screenshots"
        SnapDiff.config.add_os_path = false
        SnapDiff.config.add_driver_path = false
        SnapDiff.config.screenshoter = ScreenshoterStub

        test_class = Class.new(Minitest::Test) do
          include SnapDiff::Minitest::Assertions

          define_method(:test_homepage) do
            assert_matches_screenshot "a"
            @statuses = SnapDiff.session.assertions.map(&:status)
            @captured = SnapDiff::SnapManager.snapshot("a").path.exist?
          end
        end

        instance = test_class.new(:test_homepage)
        result = instance.run

        raise "test did not pass: #{result.failures.map(&:message).join("\n")}" unless result.passed?
        raise "expected one Minitest assertion, got #{result.assertions}" unless result.assertions == 1
        statuses = instance.instance_variable_get(:@statuses)
        raise "unexpected assertion statuses: #{statuses.inspect}" unless statuses == [:new]
        raise "screenshot was not captured" unless instance.instance_variable_get(:@captured)
      end

      puts "PROBE OK"
    RUBY
  end

  test "RSpec quick start: documented require, matcher, and assertion work" do
    run_probe(<<~'RUBY')
      require "tmpdir"
      require "pathname"
      require "stringio"
      require "capybara"
      require "rspec/core"
      require "snap_diff/integrations/rspec"

      SnapDiff.silence_deprecations = true
      TEST_IMAGES_DIR = Pathname.new(File.expand_path("test/fixtures/images")).freeze
      require "support/screenshoter_stub"

      unless RSpec::Matchers.instance_methods.include?(:match_screenshot)
        raise "match_screenshot matcher is not registered"
      end

      Capybara.app = ->(_env) { [200, {"content-type" => "text/html"}, ["<html><body>ok</body></html>"]] }

      Dir.mktmpdir do |dir|
        SnapDiff.config.root = dir
        SnapDiff.config.save_path = "doc/screenshots"
        SnapDiff.config.add_os_path = false
        SnapDiff.config.add_driver_path = false
        SnapDiff.config.screenshoter = ScreenshoterStub

        output = StringIO.new
        status = RSpec::Core::Runner.run(["test/fixtures/quickstart/rspec_smoke_spec.rb"], output, output)
        raise "rspec failed:\n#{output.string}" unless status == 0
        raise "unexpected rspec output:\n#{output.string}" unless output.string.include?("1 example, 0 failures")
      end

      puts "PROBE OK"
    RUBY
  end

  # The cucumber gem is not in the development bundle (gems.rb comments it
  # out), and the integration file cannot be required outside a Cucumber run:
  # it calls World/Before/After/AfterAll at load time. Stub just that load-time
  # DSL surface, then require the documented path and run the registered hooks
  # around a real assertion.
  test "Cucumber quick start: documented require, World DSL, and assertion work" do
    run_probe(<<~'RUBY')
      require "tmpdir"
      require "pathname"

      module CucumberProbe
        WORLD = Class.new
        HOOKS = {before: [], after: [], after_all: []}
      end

      def World(*modules, &block)
        CucumberProbe::WORLD.include(*modules)
        CucumberProbe::WORLD.class_eval(&block) if block
      end

      def Before(*_args, &block)
        CucumberProbe::HOOKS[:before] << block
      end

      def After(*_args, &block)
        CucumberProbe::HOOKS[:after] << block
      end

      def AfterAll(*_args, &block)
        CucumberProbe::HOOKS[:after_all] << block
      end

      require "snap_diff/integrations/cucumber"

      SnapDiff.silence_deprecations = true
      TEST_IMAGES_DIR = Pathname.new(File.expand_path("test/fixtures/images")).freeze
      require "support/screenshoter_stub"

      unless CucumberProbe::WORLD.ancestors.include?(SnapDiff::DSL)
        raise "SnapDiff::DSL was not added to the Cucumber World"
      end
      unless CucumberProbe::WORLD.instance_methods.include?(:assert_matches_screenshot)
        raise "the Cucumber World does not expose assert_matches_screenshot"
      end
      unless CucumberProbe::HOOKS.values.all? { |hooks| hooks.size == 1 }
        raise "expected one Before, After, and AfterAll hook, got #{CucumberProbe::HOOKS.inspect}"
      end

      Capybara.app = ->(_env) { [200, {"content-type" => "text/html"}, ["<html><body>ok</body></html>"]] }
      scenario = Object.new
      def scenario.failed? = false

      Dir.mktmpdir do |dir|
        SnapDiff.config.root = dir
        SnapDiff.config.save_path = "doc/screenshots"
        SnapDiff.config.add_os_path = false
        SnapDiff.config.add_driver_path = false
        SnapDiff.config.screenshoter = ScreenshoterStub

        world = CucumberProbe::WORLD.new
        CucumberProbe::HOOKS[:before].first.call
        world.assert_matches_screenshot("a")
        statuses = SnapDiff.session.assertions.map(&:status)
        raise "unexpected assertion statuses: #{statuses.inspect}" unless statuses == [:new]
        CucumberProbe::HOOKS[:after].first.call(scenario)
      end

      CucumberProbe::HOOKS[:after_all].first.call
      puts "PROBE OK"
    RUBY
  end

  test "non-Rails Capybara quick start: documented requires, SnapDiff.serve, and assertion work" do
    run_probe(<<~'RUBY')
      require "tmpdir"
      require "pathname"
      require "snap_diff/dsl"
      require "snap_diff/reporting"

      SnapDiff.silence_deprecations = true
      TEST_IMAGES_DIR = Pathname.new(File.expand_path("test/fixtures/images")).freeze
      require "support/screenshoter_stub"

      unless SnapDiff::DSL.instance_methods.include?(:assert_matches_screenshot)
        raise "SnapDiff::DSL lacks assert_matches_screenshot"
      end
      unless SnapDiff::Reporting.respond_to?(:register)
        raise "SnapDiff::Reporting lacks register"
      end

      require "snap_diff/static"
      unless SnapDiff.respond_to?(:serve)
        raise "SnapDiff.serve is not defined"
      end

      Dir.mktmpdir do |site|
        File.write(File.join(site, "index.html"), "<html><body>ok</body></html>")
        Dir.mktmpdir do |dir|
          SnapDiff.serve(site, root: dir)
          raise "Capybara.app is #{Capybara.app.class}" unless Capybara.app.is_a?(Rack::Files)
          raise "root is #{SnapDiff.config.root}" unless SnapDiff.config.root == Pathname(dir).expand_path

          SnapDiff.config.save_path = "doc/screenshots"
          SnapDiff.config.add_os_path = false
          SnapDiff.config.add_driver_path = false
          SnapDiff.config.screenshoter = ScreenshoterStub

          subject = Class.new { include SnapDiff::DSL }.new
          SnapDiff::BrowserHelpers.resize_window_if_needed
          subject.assert_matches_screenshot("a")
          statuses = SnapDiff.session.assertions.map(&:status)
          raise "unexpected assertion statuses: #{statuses.inspect}" unless statuses == [:new]
          SnapDiff.session.verify
          unless SnapDiff.pending_screenshots_message.nil?
            raise "unexpected pending message: #{SnapDiff.pending_screenshots_message}"
          end
          SnapDiff.reset
          raise "SnapDiff.reset did not clear the session" unless SnapDiff.session.assertions.empty?
        end
      end

      SnapDiff::Reporting.finalize!
      puts "PROBE OK"
    RUBY
  end

  private

  def documented_requires(text)
    lines = text.lines
    lines.each_with_index.flat_map do |line, index|
      line.scan(REQUIRE_PATTERN).map do |(path)|
        context = lines[index, 2].join
        {path: path, line: index + 1, context: context}
      end
    end
  end

  def resolved_or_documented_missing?(occurrence)
    lib_file(occurrence[:path]).file? || NONEXISTENT_CONTEXT.match?(occurrence[:context])
  end

  def lib_file(path)
    if path == "snap_diff"
      PROJECT_ROOT.join("lib/snap_diff.rb")
    else
      PROJECT_ROOT.join("lib/#{path}.rb")
    end
  end

  def run_probe(script)
    output, status = Open3.capture2e(
      RbConfig.ruby, "-Ilib", "-Itest", "-e", script,
      chdir: PROJECT_ROOT.to_s
    )
    assert status.success?, "quick-start probe failed (exit #{status.exitstatus}):\n#{output}"
    assert_includes output, "PROBE OK"
  end
end
