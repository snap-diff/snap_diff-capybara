# frozen_string_literal: true

require "bundler/setup"
require "fileutils"
require "optparse"
require "time"

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)

begin
  require "vips"
rescue LoadError
  abort "snap_diff benchmarks need libvips. Add `gem \"ruby-vips\"` to your bundle and install libvips " \
    "(macOS: brew install vips, Debian/Ubuntu: apt-get install libvips-dev)."
end

require "snap_diff"
require "snap_diff/screenshoter"
require "snap_diff/snap_manager"
require "snap_diff/reporters/html"
require "snap_diff/vcs"
require "snap_diff/drivers/vips_driver"
require "snap_diff/drivers/chunky_png_driver" if SnapDiff::Drivers::AVAILABLE_DRIVERS.include?(:chunky_png)

# chunky_png is measured while it is still available; its 2.1 removal notice
# is expected here and would only clutter the result table.
SnapDiff.silence_deprecations = true if SnapDiff.respond_to?(:silence_deprecations=)

require_relative "harness"
require_relative "fixtures"
require_relative "scenarios/comparison"
require_relative "scenarios/capture"
require_relative "scenarios/baseline_lookup"
require_relative "scenarios/reporting"

module SnapDiffBenchmark
  TMP_DIR = File.expand_path("../../tmp/benchmark", __dir__)

  GROUPS = {
    "comparison" => [Scenarios::Comparison, "image comparison (typical 800x600 + large 2880x1800)"],
    "capture" => [Scenarios::Capture, "capture/save (post-browser screenshot pipeline)"],
    "lookup" => [Scenarios::BaselineLookup, "baseline lookup (snapshot paths + git checkout)"],
    "reporting" => [Scenarios::Reporting, "report generation (terminal message + HTML report)"]
  }.freeze

  def self.parse(argv)
    options = {}
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: ruby scripts/benchmark/run.rb [options]"
      opts.separator ""
      opts.on("--deep", "More iterations plus the slow, heavier scenarios") { options[:deep] = true }
      opts.on("--iterations N", Integer, "Timed runs per scenario (default 3, deep 7)") { |n| options[:iterations] = n }
      opts.on("--warmup N", Integer, "Untimed runs before measuring (default 1, deep 2)") { |n| options[:warmup] = n }
      opts.on("--only LIST", "Comma-separated groups: #{GROUPS.keys.join(", ")}") { |list| options[:only] = list.split(",").map(&:strip) }
      opts.on("--json PATH", "Write JSON results to PATH (default <run dir>/results.json)") { |path| options[:json] = path }
      opts.on("--markdown PATH", "Write a Markdown summary to PATH (default <run dir>/results.md)") { |path| options[:markdown] = path }
      opts.on("--no-files", "Print results only, write no result files") { options[:no_files] = true }
      opts.on("-h", "--help", "Show this help") do
        puts opts
        exit
      end
    end

    parser.parse!(argv)
    options[:iterations] ||= options[:deep] ? 7 : 3
    options[:warmup] ||= options[:deep] ? 2 : 1
    options[:iterations] = [options[:iterations], 1].max
    options[:warmup] = [options[:warmup], 0].max

    unknown = Array(options[:only]) - GROUPS.keys
    raise OptionParser::InvalidArgument, "unknown group(s): #{unknown.join(", ")}" if unknown.any?

    options
  end

  def self.meta(harness)
    {
      "gem" => "capybara-screenshot-diff #{SnapDiff::VERSION}",
      "ruby" => RUBY_DESCRIPTION,
      "yjit" => defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?,
      "platform" => "#{RUBY_PLATFORM} #{RbConfig::CONFIG["host_os"]} #{RbConfig::CONFIG["host_cpu"]}",
      "libvips" => Vips.version_string,
      "chunky_png" => defined?(ChunkyPNG) ? ChunkyPNG::VERSION : "not installed",
      "mode" => harness.deep? ? "deep" : "default",
      "iterations" => harness.iterations,
      "warmup" => harness.warmup,
      "generated_at" => Time.now.utc.iso8601
    }
  end

  def self.run(argv)
    options = parse(argv)
    harness = Harness.new(iterations: options[:iterations], warmup: options[:warmup], deep: options[:deep])

    # Every run works in its own freshly created directory. Nothing another
    # run wrote is read, replaced or deleted, so concurrent runs cannot
    # disturb each other and no recursive delete ever targets a shared path.
    run_dir = File.join(TMP_DIR, "runs", "#{Time.now.utc.strftime("%Y%m%dT%H%M%S")}-#{Process.pid}")
    work_dir = File.join(run_dir, "work")
    FileUtils.mkdir_p(work_dir)

    fixtures = Fixtures.new(work_dir, cold_roots: harness.iterations + harness.warmup).prepare!

    puts "snap_diff benchmark: #{harness.deep? ? "deep" : "default"} mode, " \
      "#{harness.iterations} timed iteration(s) after #{harness.warmup} warmup, " \
      "vips #{Vips.version_string}, #{RUBY_DESCRIPTION}"

    GROUPS.each do |key, (scenario, title)|
      next if options[:only] && !options[:only].include?(key)
      harness.group(title) { scenario.run(harness, fixtures) }
    end

    puts "\nSlowest scenarios (median):"
    harness.slowest.each { |result| puts format("  %9.2f ms  %s", result.median_ms, result.name) }

    return if options[:no_files]

    harness.write_results(
      json_path: options[:json] || File.join(run_dir, "results.json"),
      markdown_path: options[:markdown] || File.join(run_dir, "results.md"),
      meta: meta(harness)
    )
  rescue OptionParser::ParseError => e
    warn "benchmark: #{e.message}"
    warn "Usage: ruby scripts/benchmark/run.rb [options] (see --help)"
    exit 1
  end
end

SnapDiffBenchmark.run(ARGV) if $PROGRAM_NAME == __FILE__
