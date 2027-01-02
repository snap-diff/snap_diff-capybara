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
  QUICK_START_DOC = PROJECT_ROOT.join("docs/snapdiff.md")

  REQUIRE_CALL_PATTERN = /(?<!\w)require\b\s*\(?\s*((?:(?:"[^"]*"|'[^']*')\s*)+)/
  STRING_LITERAL_PATTERN = /"([^"]*)"|'([^']*)'/
  NONEXISTENT_CONTEXT = /LoadError|no such file|does not exist|doesn't exist|not a file/i

  # The only snap_diff/ require path the docs deliberately show as missing.
  # Any other missing path is a broken doc even if it sits next to this note.
  DOCUMENTED_NONEXISTENT = {
    "snap_diff/minitest" => "documented as a LoadError; integrations live under snap_diff/integrations/"
  }.freeze

  # Every supported setup path the docs are expected to keep showing.
  DOCUMENTED_PATHS = %w[
    snap_diff
    snap_diff/dsl
    snap_diff/integrations/minitest
    snap_diff/integrations/rspec
    snap_diff/integrations/cucumber
    snap_diff/reporting
    snap_diff/static
  ].freeze

  test 'every require "snap_diff/..." shown in the docs resolves to a file under lib/' do
    if ENV["SNAP_DIFF_DELETED_TREE"]
      skip "the 2.1 deletion simulation removes lib files without rewriting the docs"
    end

    occurrences = doc_files(PROJECT_ROOT).flat_map do |file|
      documented_requires(file.read).map { |occurrence| occurrence.merge(file: file) }
    end

    refute_empty occurrences, "no snap_diff require paths found in the docs -- the check would pass vacuously"

    paths = occurrences.map { |occurrence| occurrence[:path] }.uniq
    DOCUMENTED_PATHS.each do |path|
      assert_includes paths, path, "the docs no longer show require \"#{path}\""
    end

    DOCUMENTED_NONEXISTENT.each do |path, reason|
      matches = occurrences.select { |occurrence| occurrence[:path] == path }
      refute_empty matches, "stale allowlist entry for #{path}: no longer shown in the docs"
      assert matches.all? { |occurrence| documented_nonexistent?(occurrence) },
        "#{path} is no longer documented as nonexistent (#{reason})"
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

    assert_equal ["snap_diff/does_not_exist"], missing_requires(markdown)
  end

  test "the documented-require check does not exempt a broken require near the documented LoadError note" do
    markdown = <<~MD
      require "snap_diff/does_not_exist"
      `require "snap_diff/minitest"` raises `LoadError` — there is no such file.
    MD

    assert_equal ["snap_diff/does_not_exist"], missing_requires(markdown)
  end

  test "the documented-require check requires the LoadError note itself" do
    assert_equal ["snap_diff/minitest"], missing_requires(%(require "snap_diff/minitest"\n))
  end

  test "the documented-require check catches requires split across lines" do
    split_path = <<~MD
      require "snap_diff/integrations/
      does_not_exist"
    MD
    split_keyword = <<~MD
      require
        "snap_diff/does_not_exist"
    MD

    assert_equal ["snap_diff/integrations/\ndoes_not_exist"], missing_requires(split_path)
    assert_equal ["snap_diff/does_not_exist"], missing_requires(split_keyword)
    assert_equal ["snap_diff/integrations/mini test"], missing_requires(%(require "snap_diff/integrations/mini test"\n))
  end

  test "the documented-require scan finds nested guides under docs/" do
    Dir.mktmpdir do |dir|
      root = Pathname.new(dir)
      root.join("docs/nested").mkpath
      root.join("README.md").write("")
      root.join("docs/nested/guide.md").write(%(require "snap_diff/does_not_exist"\n))

      assert_includes doc_files(root).map { |file| file.basename.to_s }, "guide.md"
      occurrences = doc_files(root).flat_map { |file| documented_requires(file.read) }
      assert_equal ["snap_diff/does_not_exist"], occurrences.map { |occurrence| occurrence[:path] }
    end
  end

  test "quick-start snippets name the require paths the probes exercise" do
    assert_includes quick_start_requires("Minitest"), "snap_diff/integrations/minitest"
    assert_includes quick_start_requires("RSpec"), "snap_diff/integrations/rspec"
    assert_includes quick_start_requires("Cucumber"), "snap_diff/integrations/cucumber"
    assert_includes quick_start_requires("Static"), "snap_diff/static"
    assert_includes quick_start_requires("Frameworks other"), "snap_diff/dsl"
    assert_includes quick_start_requires("Frameworks other"), "snap_diff/reporting"
  end

  test "Rails/Minitest quick start: documented require, mixin, and assertion work" do
    require_path = quick_start_require("Minitest", "snap_diff/integrations/minitest")
    script = <<~'RUBY'.sub("__REQUIRE_PATH__", require_path)
      require "tmpdir"
      require "pathname"
      require "__REQUIRE_PATH__"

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
        SnapDiff.config.record = :once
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
    run_probe(script)
  end

  test "RSpec quick start: documented require, matcher, and assertion work" do
    require_path = quick_start_require("RSpec", "snap_diff/integrations/rspec")
    script = <<~'RUBY'.sub("__REQUIRE_PATH__", require_path)
      require "tmpdir"
      require "pathname"
      require "stringio"
      require "capybara"
      require "rspec/core"
      require "__REQUIRE_PATH__"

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
        SnapDiff.config.record = :once
        SnapDiff.config.screenshoter = ScreenshoterStub

        output = StringIO.new
        status = RSpec::Core::Runner.run(["test/fixtures/quickstart/rspec_smoke_spec.rb"], output, output)
        raise "rspec failed:\n#{output.string}" unless status == 0
        raise "unexpected rspec output:\n#{output.string}" unless output.string.include?("1 example, 0 failures")
      end

      puts "PROBE OK"
    RUBY
    output = run_probe(script)
    assert_match(/0 verified, 0 changed, 1 new/, output, "the RSpec quick-start matcher did not record a screenshot assertion")
  end

  # The cucumber gem is not in the development bundle (gems.rb comments it
  # out), and the integration file cannot be required outside a Cucumber run:
  # it calls World/Before/After/AfterAll at load time. Stub just that load-time
  # DSL surface, then require the documented path and run the registered hooks
  # around a real assertion.
  test "Cucumber quick start: documented require, World DSL, and assertion work" do
    require_path = quick_start_require("Cucumber", "snap_diff/integrations/cucumber")
    script = <<~'RUBY'.sub("__REQUIRE_PATH__", require_path)
      require "tmpdir"
      require "pathname"
      require "stringio"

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

      require "__REQUIRE_PATH__"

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
        SnapDiff.config.record = :once
        SnapDiff.config.screenshoter = ScreenshoterStub

        world = CucumberProbe::WORLD.new
        CucumberProbe::HOOKS[:before].first.call
        world.assert_matches_screenshot("a")
        statuses = SnapDiff.session.assertions.map(&:status)
        raise "unexpected assertion statuses: #{statuses.inspect}" unless statuses == [:new]
        raise "screenshot was not captured" unless SnapDiff::SnapManager.snapshot("a").path.exist?
        CucumberProbe::HOOKS[:after].first.call(scenario)

        stderr = StringIO.new
        original_stderr = $stderr
        $stderr = stderr
        begin
          CucumberProbe::HOOKS[:after_all].first.call
        ensure
          $stderr = original_stderr
        end
        raise "finalization reported errors: #{stderr.string}" unless stderr.string.empty?
      end

      puts "PROBE OK"
    RUBY
    run_probe(script)
  end

  test "non-Rails Capybara quick start: documented generic requires, DSL, and lifecycle work" do
    requires = quick_start_requires("Frameworks other")
    assert_includes requires, "snap_diff/dsl"
    assert_includes requires, "snap_diff/reporting"
    script = <<~'RUBY'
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

      Capybara.app = ->(_env) { [200, {"content-type" => "text/html"}, ["<html><body>ok</body></html>"]] }

      Dir.mktmpdir do |dir|
        SnapDiff.config.root = dir
        SnapDiff.config.save_path = "doc/screenshots"
        SnapDiff.config.add_os_path = false
        SnapDiff.config.add_driver_path = false
        SnapDiff.config.record = :once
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
        SnapDiff::Reporting.finalize!
      end

      puts "PROBE OK"
    RUBY
    run_probe(script)
  end

  test "static sites quick start: snap_diff/static loads its own dependencies and SnapDiff.serve works" do
    require_path = quick_start_require("Static", "snap_diff/static")
    script = <<~'RUBY'.sub("__REQUIRE_PATH__", require_path)
      require "tmpdir"
      require "pathname"
      require "__REQUIRE_PATH__"

      SnapDiff.silence_deprecations = true
      TEST_IMAGES_DIR = Pathname.new(File.expand_path("test/fixtures/images")).freeze
      require "support/screenshoter_stub"

      unless SnapDiff.respond_to?(:serve)
        raise "SnapDiff.serve is not defined"
      end
      unless defined?(SnapDiff::DSL) && SnapDiff::DSL.instance_methods.include?(:assert_matches_screenshot)
        raise "snap_diff/static did not load SnapDiff::DSL"
      end
      unless defined?(SnapDiff::Reporting) && SnapDiff::Reporting.respond_to?(:finalize!)
        raise "snap_diff/static did not load SnapDiff::Reporting"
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
          SnapDiff.config.record = :once
          SnapDiff.config.screenshoter = ScreenshoterStub

          subject = Class.new { include SnapDiff::DSL }.new
          subject.assert_matches_screenshot("a")
          statuses = SnapDiff.session.assertions.map(&:status)
          raise "unexpected assertion statuses: #{statuses.inspect}" unless statuses == [:new]
          raise "screenshot was not captured" unless SnapDiff::SnapManager.snapshot("a").path.exist?
          SnapDiff.reset
          SnapDiff::Reporting.finalize!
        end
      end

      puts "PROBE OK"
    RUBY
    run_probe(script)
  end

  private

  def doc_files(root)
    files = [root.join("README.md")]
    files.concat(Dir[root.join("docs/**/*.md")].map { |path| Pathname.new(path) })
    files.select(&:file?).sort
  end

  def documented_requires(text)
    lines = text.lines
    matches = []
    text.to_enum(:scan, REQUIRE_CALL_PATTERN).each do
      match = Regexp.last_match
      path = match[1].scan(STRING_LITERAL_PATTERN).map { |double, single| double || single }.join
      next unless path == "snap_diff" || path.start_with?("snap_diff/")

      start_line = text[0...match.begin(0)].count("\n") + 1
      end_line = text[0...match.end(0)].count("\n") + 1
      context = lines[(start_line - 1), (end_line - start_line + 2)].join
      matches << {path: path, line: start_line, context: context}
    end
    matches
  end

  def missing_requires(text)
    documented_requires(text)
      .reject { |occurrence| resolved_or_documented_missing?(occurrence) }
      .map { |occurrence| occurrence[:path] }
  end

  def resolved_or_documented_missing?(occurrence)
    lib_file(occurrence[:path]).file? || documented_nonexistent?(occurrence)
  end

  def documented_nonexistent?(occurrence)
    path = occurrence[:path]
    return false unless DOCUMENTED_NONEXISTENT.key?(path)

    context = occurrence[:context]
    NONEXISTENT_CONTEXT.match?(context) && context.include?(path)
  end

  def lib_file(path)
    if path == "snap_diff"
      PROJECT_ROOT.join("lib/snap_diff.rb")
    else
      PROJECT_ROOT.join("lib/#{path}.rb")
    end
  end

  def quick_start_requires(keyword)
    lines = QUICK_START_DOC.read.lines
    heading_index = markdown_heading_index(lines, keyword)
    raise "no quick-start section for #{keyword} in #{QUICK_START_DOC}" unless heading_index

    section = []
    in_fence = false
    lines[(heading_index + 1)..].each do |line|
      if line.start_with?("```")
        in_fence = !in_fence
        section << line
        next
      end
      break if !in_fence && line.match?(/^\#{1,3}\s+/)
      section << line
    end
    documented_requires(section.join).map { |occurrence| occurrence[:path] }
  end

  def markdown_heading_index(lines, keyword)
    in_fence = false
    lines.each_with_index do |line, index|
      if line.start_with?("```")
        in_fence = !in_fence
        next
      end
      next if in_fence
      return index if line.match?(/^\#{1,3}\s+.*#{Regexp.escape(keyword)}/i)
    end
    nil
  end

  def quick_start_require(keyword, expected_path)
    requires = quick_start_requires(keyword)
    assert_includes requires, expected_path,
      "the #{keyword} quick-start snippet no longer requires #{expected_path}"
    expected_path
  end

  def run_probe(script)
    output, status = Open3.capture2e(
      RbConfig.ruby, "-Ilib", "-Itest", "-e", script,
      chdir: PROJECT_ROOT.to_s
    )
    assert status.success?, "quick-start probe failed (exit #{status.exitstatus}):\n#{output}"
    assert_includes output, "PROBE OK"
    output
  end
end
