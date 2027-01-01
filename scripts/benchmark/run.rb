# frozen_string_literal: true

require "bundler/setup"
require "fileutils"
require "optparse"
require "time"

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)

require "snap_diff"
require "snap_diff/screenshoter"
require "snap_diff/snap_manager"
require "snap_diff/reporters/html"
require "snap_diff/vcs"
require "snap_diff/drivers/vips_driver"
require "snap_diff/drivers/chunky_png_driver" if SnapDiff::Drivers::AVAILABLE_DRIVERS.include?(:chunky_png)

# chunky_png is measured while it is still available; its 2.1 removal notice
# is expected here and would only clutter the result table.
SnapDiff.silence_deprecations = true

require_relative "harness"
require_relative "fixtures"
require_relative "scenarios/comparison"
require_relative "scenarios/capture"
require_relative "scenarios/baseline_lookup"
require_relative "scenarios/reporting"

module SnapDiffBenchmark
  WORK_DIR = File.expand_path("../../tmp/benchmark/work", __dir__)

  GROUPS = {
    "comparison" => [Scenarios::Comparison, "image comparison (typical 800x600 + large 2880x1800)"],
    "capture" => [Scenarios::Capture, "capture/save (post-browser screenshot pipeline)"],
    "lookup" => [Scenarios::BaselineLookup, "baseline lookup (snapshot paths + git checkout)"],
    "reporting" => [Scenarios::Reporting, "report generation (terminal message + HTML report)"]
  }.freeze

  def self.parse(argv)
    options = {json: "tmp/benchmark/results.json", markdown: "tmp/benchmark/results.md"}
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: ruby scripts/benchmark/run.rb [options]"
      opts.separator ""
      opts.on("--deep", "More iterations plus the slow, heavier scenarios") { options[:deep] = true }
      opts.on("--iterations N", Integer, "Timed runs per scenario (default 3, deep 7)") { |n| options[:iterations] = n }
      opts.on("--warmup N", Integer, "Untimed runs before measuring (default 1, deep 2)") { |n| options[:warmup] = n }
      opts.on("--only LIST", "Comma-separated groups: #{GROUPS.keys.join(", ")}") { |list| options[:only] = list.split(",").map(&:strip) }
      opts.on("--json PATH", "Write JSON results to PATH (default tmp/benchmark/results.json)") { |path| options[:json] = path }
      opts.on("--markdown PATH", "Write a Markdown summary to PATH (default tmp/benchmark/results.md)") { |path| options[:markdown] = path }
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

    FileUtils.rm_rf(WORK_DIR)
    fixtures = Fixtures.new(WORK_DIR).prepare!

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

    headings = meta(harness)
    harness.write_json(options[:json], headings)
    harness.write_markdown(options[:markdown], headings)
  rescue OptionParser::ParseError => e
    warn "benchmark: #{e.message}"
    warn "Usage: ruby scripts/benchmark/run.rb [options] (see --help)"
    exit 1
  end
end

SnapDiffBenchmark.run(ARGV) if $PROGRAM_NAME == __FILE__
