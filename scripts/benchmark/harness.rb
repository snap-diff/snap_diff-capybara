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
    def measure(name, iterations: @iterations, warmup: @warmup, &work)
      raise ArgumentError, "measure called outside a group" unless @current_group

      warmup.times(&work)
      samples = Array.new(iterations) do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        work.call
        Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      end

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

    def write_json(path, meta = {})
      write_file(path, JSON.pretty_generate(to_h(meta)) + "\n")
    end

    def write_markdown(path, meta = {})
      write_file(path, markdown(meta))
    end

    private

    def write_file(path, content)
      path = File.expand_path(path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      @out.puts "\nWrote #{path}"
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
