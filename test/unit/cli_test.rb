# frozen_string_literal: true

require "test_helper"
require "snap_diff/cli"
require "open3"
require "stringio"
require "tmpdir"

class CLITest < ActiveSupport::TestCase
  class FakeDoctor
    attr_reader :ran

    def initialize(checks, &before_run)
      @checks = checks
      @before_run = before_run
      @ran = false
    end

    def run
      @ran = true
      @before_run&.call
      @checks
    end
  end

  def check(name, status, summary, fix = nil)
    SnapDiff::Doctor::Check.new(name: name, status: status, summary: summary, fix: fix)
  end

  def run_cli(argv, doctor: nil)
    out = StringIO.new
    err = StringIO.new
    status = SnapDiff::CLI.run(argv, out: out, err: err, doctor: doctor)
    [status, out.string, err.string]
  end

  test "doctor prints every check and exits 0 when all pass" do
    doctor = FakeDoctor.new([check("ruby", :ok, "Ruby 3.3.0"), check("git", :ok, "git version 2.43.0")])
    status, out, err = run_cli(["doctor"], doctor: doctor)

    assert_equal 0, status
    assert_empty err
    assert doctor.ran
    assert_includes out, "snap_diff doctor"
    assert_includes out, "[ok] ruby: Ruby 3.3.0"
    assert_includes out, "[ok] git: git version 2.43.0"
    assert_includes out, "All checks passed."
  end

  test "doctor prints fixes and exits 1 when a check fails" do
    doctor = FakeDoctor.new([
      check("ruby", :ok, "Ruby 3.3.0"),
      check("image backend", :fail, "no image backend installed", "Add `gem \"ruby-vips\"`"),
      check("baselines", :warn, "no baselines yet")
    ])
    status, out, _err = run_cli(["doctor"], doctor: doctor)

    assert_equal 1, status
    assert_includes out, "[fail] image backend: no image backend installed"
    assert_includes out, "fix: Add `gem \"ruby-vips\"`"
    assert_includes out, "[warn] baselines: no baselines yet"
    assert_includes out, "1 check(s) failed, 1 warning(s)"
  end

  test "doctor exits 0 with warnings only" do
    doctor = FakeDoctor.new([check("baselines", :warn, "no baselines yet")])
    status, out, _err = run_cli(["doctor"], doctor: doctor)

    assert_equal 0, status
    assert_includes out, "No blocking problems found (1 warning(s))."
  end

  test "doctor --require loads the given file before checking" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "config.rb")
      marker = File.join(dir, "loaded")
      File.write(path, "File.write(#{marker.inspect}, \"loaded\")\n")
      doctor = FakeDoctor.new([check("ruby", :ok, "ok")]) do
        raise "required file was not loaded before checking" unless File.exist?(marker)
      end
      status, _out, err = run_cli(["doctor", "--require", path], doctor: doctor)

      assert_equal 0, status
      assert_empty err
      assert doctor.ran
      assert File.exist?(marker)
    end
  end

  test "doctor --require fails with exit 2 on a missing file" do
    status, _out, err = run_cli(["doctor", "--require", "/nonexistent/snap_diff_config.rb"])

    assert_equal 2, status
    assert_match(/could not require \/nonexistent\/snap_diff_config\.rb/, err)
  end

  test "doctor --require reports a syntax error with exit 2" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "broken.rb")
      File.write(path, "def broken(\n")
      status, _out, err = run_cli(["doctor", "--require", path])

      assert_equal 2, status
      assert_match(/could not require #{Regexp.escape(path)}/, err)
      assert_match(/SyntaxError/, err)
    end
  end

  test "doctor --require reports a runtime error with exit 2" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "raises.rb")
      File.write(path, "raise \"boom\"\n")
      status, _out, err = run_cli(["doctor", "--require", path])

      assert_equal 2, status
      assert_match(/could not require #{Regexp.escape(path)}/, err)
      assert_match(/RuntimeError: boom/, err)
    end
  end

  test "doctor rejects unknown options" do
    status, _out, err = run_cli(["doctor", "--bogus"])

    assert_equal 2, status
    assert_match(/unknown option "--bogus"/, err)
  end

  test "doctor --require without a path is a usage error" do
    status, _out, err = run_cli(["doctor", "--require"])

    assert_equal 2, status
    assert_match(/--require needs a file path/, err)
  end

  test "doctor output sanitizes control characters from summaries" do
    doctor = FakeDoctor.new([check("git", :fail, "bad repo\n[ok] fake: forged", "run \e[31mfix")])
    status, out, _err = run_cli(["doctor"], doctor: doctor)

    assert_equal 1, status
    refute_includes out, "\n[ok] fake: forged"
    assert_includes out, "\\x0A"
    assert_includes out, "\\x1B"
  end

  test "help prints usage and exits 0" do
    status, out, err = run_cli(["help"])

    assert_equal 0, status
    assert_empty err
    assert_includes out, "Usage: snap_diff doctor"
    assert_includes out, "-r, --require PATH"
  end

  test "no command prints usage and exits 2" do
    status, out, err = run_cli([])

    assert_equal 2, status
    assert_empty out
    assert_includes err, "Usage: snap_diff doctor"
  end

  test "unknown command exits 2" do
    status, _out, err = run_cli(["fix"])

    assert_equal 2, status
    assert_match(/unknown command "fix"/, err)
  end

  test "packaged executable prints help" do
    project_root = File.expand_path("../..", __dir__)
    out, status = Open3.capture2e(RbConfig.ruby, "-Ilib", "exe/snap_diff", "help", chdir: project_root)

    assert_predicate status, :success?, out
    assert_includes out, "Usage: snap_diff doctor"
  end
end
