# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# The `rake test:benchmark` task once pointed at a script that had been
# deleted, so running it failed with LoadError. Guard the wiring and the
# harness's own bookkeeping: the numbers it reports are only useful if the
# task runs, the options are validated and the statistics are right.
class BenchmarkHarnessTest < ActiveSupport::TestCase
  PROJECT_ROOT = File.expand_path("../..", __dir__)
  SCRIPT = File.join(PROJECT_ROOT, "scripts/benchmark/run.rb")
  HARNESS = File.join(PROJECT_ROOT, "scripts/benchmark/harness.rb")
  RAKEFILE = File.join(PROJECT_ROOT, "Rakefile")

  test "the test:benchmark rake task points at an existing script" do
    task = File.read(RAKEFILE).match(/task "test:benchmark".*?ruby "scripts\/benchmark\/([^ "]+)/m)
    assert task, "Rakefile has no test:benchmark task running a scripts/benchmark script"
    assert_path_exists File.join(PROJECT_ROOT, "scripts/benchmark", task[1])
  end

  test "the benchmark harness entry point loads and prints its usage" do
    output, status = Open3.capture2e(RbConfig.ruby, SCRIPT, "--help")
    assert_predicate status, :success?, output
    assert_includes output, "Usage: ruby scripts/benchmark/run.rb"
  end

  test "an unknown --only group fails with a usage message" do
    output, status = Open3.capture2e(RbConfig.ruby, SCRIPT, "--only", "bogus")
    refute_predicate status, :success?, output
    assert_includes output, "unknown group(s): bogus"
    assert_includes output, "Usage: ruby scripts/benchmark/run.rb"
  end

  test "result statistics are the median, mean, min and max of the samples" do
    output, status = harness_probe(<<~RUBY)
      result = SnapDiffBenchmark::Result.new(group: "g", name: "n", samples: [0.1, 0.4, 0.2])
      puts [result.median, result.mean, result.min, result.max].map { |value| format("%.3f", value) }.join(",")
    RUBY
    assert_predicate status, :success?, output
    assert_equal "0.200,0.233,0.100,0.400", output.lines.last.strip
  end

  test "a scenario whose work does not match its expectation raises" do
    output, status = harness_probe(<<~RUBY)
      harness = SnapDiffBenchmark::Harness.new(iterations: 1, warmup: 0, out: StringIO.new)
      harness.group("g") do
        harness.measure("expected to differ", expect: proc { |value| value == true }) { false }
      end
    RUBY
    refute_predicate status, :success?, output
    assert_includes output, "expected to differ: the scenario did not behave as assumed"
  end

  test "a matching expectation collects the result" do
    output, status = harness_probe(<<~RUBY)
      harness = SnapDiffBenchmark::Harness.new(iterations: 2, warmup: 1, out: StringIO.new)
      harness.group("g") { harness.measure("equal", expect: true) { true } }
      puts "results:\#{harness.results.size} iterations:\#{harness.results.first.iterations}"
    RUBY
    assert_predicate status, :success?, output
    assert_includes output, "results:1 iterations:2"
  end

  private

  def harness_probe(script)
    Open3.capture2e(RbConfig.ruby, "-rstringio", "-r", HARNESS, "-e", script)
  end
end
