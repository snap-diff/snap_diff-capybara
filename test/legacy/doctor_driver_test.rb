# frozen_string_literal: true

require "test_helper"
require "snap_diff/doctor"
require "fileutils"
require "open3"
require "tmpdir"

# 2.0-only doctor coverage: these cases drive the driver setting and the
# driver registry, both of which the 2.1 deletion removes. They die with the
# 2.0 line; the canonical doctor tests cover the libvips-only setup.
class LegacyDoctorDriverTest < ActiveSupport::TestCase
  class FakeShell
    attr_reader :commands

    def initialize(&responder)
      @responder = responder
      @commands = []
    end

    def run(*command, chdir: nil)
      @commands << command
      reply = @responder.call(command)
      SnapDiff::Doctor::Shell::Result.new(
        stdout: reply[:stdout].to_s,
        stderr: reply[:stderr].to_s,
        success: reply.fetch(:success, true)
      )
    end
  end

  setup do
    @tmp = Pathname(Dir.mktmpdir("snap-diff-doctor-legacy"))
    @root = @tmp.realpath
    @repo_root = @root
    @tracked = ["doc/screenshots/homepage.png"]
    SnapDiff.config.root = @root
    SnapDiff.config.save_path = "doc/screenshots"
    FileUtils.mkdir_p(@root.join("doc/screenshots"))
  end

  teardown do
    FileUtils.rm_rf(@tmp)
  end

  def fake_shell
    FakeShell.new do |command|
      if command == ["git", "--version"]
        {stdout: "git version 2.43.0\n"}
      elsif command.include?("rev-parse")
        {stdout: "#{@repo_root}\n"}
      elsif command.include?("ls-tree")
        path = command.last.to_s
        {stdout: @tracked.select { |file| file == path || file.start_with?("#{path}/") }.join("\n")}
      else
        {success: false, stderr: "unexpected command #{command.inspect}"}
      end
    end
  end

  def build_doctor(available: [:vips], vips_version: "8.15.2", ruby_version: RUBY_VERSION, shell: fake_shell, root: @root)
    SnapDiff::Doctor.new(
      config: SnapDiff.config,
      root: root,
      shell: shell,
      available_drivers: available,
      ruby_version: ruby_version,
      vips_version: vips_version
    )
  end

  def check(checks, name)
    checks.find { |item| item.name == name }
  end

  test "image backend warns when only chunky_png is available" do
    result = check(build_doctor(available: [:chunky_png]).run, "image backend")

    assert_equal :warn, result.status
    assert_match(/chunky_png/, result.summary)
    assert_match(/ruby-vips/, result.fix)
  end

  test "image backend warns when driver chunky_png is explicitly configured" do
    SnapDiff.config.driver = :chunky_png
    result = check(build_doctor(available: [:vips, :chunky_png]).run, "image backend")

    assert_equal :warn, result.status
    assert_match(/removed in 2\.1/, result.summary)
    assert_match(/Remove the `driver: :chunky_png` setting/, result.fix)
  end

  test "registered built-in drivers do not mask availability or deprecation checks" do
    added = []
    %i[chunky_png vips].each do |driver|
      next if SnapDiff::Drivers.registry.key?(driver)

      SnapDiff::Drivers.registry[driver] = Class.new
      added << driver
    end

    SnapDiff.config.driver = :chunky_png
    chunky = check(build_doctor(available: [:vips, :chunky_png]).run, "image backend")
    assert_equal :warn, chunky.status

    SnapDiff.config.driver = :vips
    missing = check(build_doctor(available: [:chunky_png]).run, "image backend")
    assert_equal :fail, missing.status
  ensure
    added.each { |driver| SnapDiff::Drivers.registry.delete(driver) }
  end

  test "image backend fails when the configured driver is not loadable" do
    SnapDiff.config.driver = :vips
    result = check(build_doctor(available: [:chunky_png]).run, "image backend")

    assert_equal :fail, result.status
    assert_match(/configured driver :vips is not available/, result.summary)
    assert_match(/ruby-vips/, result.fix)
  end

  test "image backend accepts a custom driver registered in Drivers.registry" do
    SnapDiff::Drivers.registry[:my_driver] = Class.new
    SnapDiff.config.driver = :my_driver
    result = check(build_doctor(available: [:vips]).run, "image backend")

    assert_equal :ok, result.status
    assert_match(/custom driver :my_driver is registered/, result.summary)
  ensure
    SnapDiff::Drivers.registry.delete(:my_driver)
  end

  test "image backend rejects a non-Symbol configured driver" do
    SnapDiff.config.driver = "vips"
    result = check(build_doctor(available: [:vips]).run, "image backend")

    assert_equal :fail, result.status
    assert_match(/not a valid driver/, result.summary)
    assert_match(/expected a Symbol/, result.summary)
  end

  test "configuration warns that chunky_png ignores perceptual_threshold" do
    SnapDiff.config.driver = :chunky_png
    SnapDiff.config.perceptual_threshold = 2.0
    SnapDiff.config.color_distance_limit = 5
    result = check(build_doctor(available: [:chunky_png]).run, "configuration")

    assert_equal :warn, result.status
    assert_match(/chunky_png ignores perceptual_threshold/, result.summary)
    assert_match(/Remove `perceptual_threshold`/, result.fix)
  end
end
