# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

# The `rake test:benchmark` task once pointed at a script that had been
# deleted, so running it failed with LoadError. Guard the wiring: the task
# must name a script that exists, and the entry point must load.
class BenchmarkHarnessTest < ActiveSupport::TestCase
  PROJECT_ROOT = File.expand_path("../..", __dir__)
  SCRIPT = File.join(PROJECT_ROOT, "scripts/benchmark/run.rb")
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
end
