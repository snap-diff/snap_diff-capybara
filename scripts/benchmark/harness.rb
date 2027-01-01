# frozen_string_literal: true

require "fileutils"
require "json"

module SnapDiffBenchmark
  # One benchmarked workload: `iterations` timed runs after `warmup`
  # unmeasured ones. Samples are wall-clock seconds per iteration.
  Result = Struct.new(:group, :name, :samples, keyword_init: true) do
    def iterations = samples.size
    def min = samples.min
    def max = samples.max
    def mean = samples.sum / samples.size
    def median = percentile(50)
    def ops_per_second = 1.0 / median

    def median_ms = median * 1000

    def to_h
      {
        "group" => group,
        "name" => name,
        "iterations" => iterations,
        "median_ms" => median_ms.round(3),
        "min_ms" => (min * 1000).round(3),
        "mean_ms" => (mean * 1000).round(3),
        "max_ms" => (max * 1000).round(3),
        "ops_per_second" => ops_per_second.round(2)
      }
    end

    private

    # Linear interpolation between the two nearest ranks, the same
    # definition the statistics textbooks use for a small sample.
    def percentile(percent)
      sorted = samples.sort
      rank = (percent / 100.0) * (sorted.size - 1)
      lower = sorted[rank.floor]
      upper = sorted[rank.ceil]
      lower + (upper - lower) * (rank - rank.floor)
    end
  end

  # Collects timed scenarios, prints one line per scenario as it lands and
  # renders the whole run as JSON or Markdown.
  class Harness
    # Marks a scenario that makes no promise about its return value, so
    # `expect: nil` can mean "the work must return nil".
    NO_EXPECTATION = Object.new.freeze

    attr_reader :results, :iterations, :warmup

    def initialize(iterations:, warmup:, deep: false, out: $stdout)
      @iterations = iterations
      @warmup = warmup
      @deep = deep
      @out = out
      @results = []
      @current_group = nil
    end

    def deep? = @deep

    # Names the scenarios measured inside the block.
    def group(title)
      @current_group = title
      @out.puts "\n== #{title}"
      yield
    ensure
      @current_group = nil
    end

    # Runs `work` `warmup` times untimed, then `iterations` times timed.
    # A scenario may pass its own counts when one iteration is expensive.
    #
    # `expect:` is an equality value or a lambda checked against what the
    # last run returned. A scenario whose fixture, option or setup silently
    # changed would otherwise benchmark a fast path it never meant to and
    # report a meaningless number.
    def measure(name, expect: NO_EXPECTATION, iterations: @iterations, warmup: @warmup, &work)
      raise ArgumentError, "measure called outside a group" unless @current_group

      value = nil
      warmup.times { value = work.call }
      samples = Array.new(iterations) do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        value = work.call
        Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      end

      verify(name, value, expect)

      result = Result.new(group: @current_group, name: name, samples: samples)
      @results << result
      @out.puts row(result)
      result
    end

    def slowest(count = 5)
      results.sort_by { |result| -result.median }.first(count)
    end

    def to_h(meta = {})
      {"meta" => meta, "results" => results.map(&:to_h)}
    end

    # Publishes both result files together: the contents are rendered from
    # the same results, and neither file appears under its final name until
    # both are fully written.
    def write_results(json_path:, markdown_path:, meta: {})
      json_path = File.expand_path(json_path)
      markdown_path = File.expand_path(markdown_path)
      [json_path, markdown_path].each { |path| FileUtils.mkdir_p(File.dirname(path)) }

      json_tmp = "#{json_path}.tmp"
      markdown_tmp = "#{markdown_path}.tmp"
      File.write(json_tmp, JSON.pretty_generate(to_h(meta)) + "\n")
      File.write(markdown_tmp, markdown(meta))
      File.rename(json_tmp, json_path)
      File.rename(markdown_tmp, markdown_path)

      @out.puts "\nWrote #{json_path}"
      @out.puts "Wrote #{markdown_path}"
    end

    private

    def verify(name, value, expect)
      return if expect.equal?(NO_EXPECTATION)

      ok = expect.respond_to?(:call) ? expect.call(value) : expect == value
      raise "#{name}: the scenario did not behave as assumed (got #{value.inspect})" unless ok
    end

    def row(result)
      format("  %-62s %9.2f ms  min %8.2f  max %9.2f  %9.1f ops/s",
        result.name, result.median_ms, result.min * 1000, result.max * 1000, result.ops_per_second)
    end

    def markdown(meta)
      lines = ["# Benchmark results", ""]
      meta.each { |key, value| lines << "- **#{key}**: #{value}" }
      lines << ""
      lines << "| Scenario | Median (ms) | Min (ms) | Mean (ms) | ops/s | Iterations |"
      lines << "| --- | ---: | ---: | ---: | ---: | ---: |"
      results.group_by(&:group).each do |group, group_results|
        lines << "| **#{group}** | | | | | |"
        group_results.each do |result|
          lines << format("| %s | %.2f | %.2f | %.2f | %.1f | %d |",
            result.name, result.median_ms, result.min * 1000, result.mean * 1000,
            result.ops_per_second, result.iterations)
        end
      end
      lines.join("\n") + "\n"
    end
  end
end
