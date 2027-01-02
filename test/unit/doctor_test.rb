# frozen_string_literal: true

require "test_helper"
require "snap_diff/doctor"
require "fileutils"
require "open3"
require "tmpdir"

class DoctorTest < ActiveSupport::TestCase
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
    @tmp = Pathname(Dir.mktmpdir("snap-diff-doctor"))
    @root = @tmp.realpath
    @repo_root = @root
    @tracked = ["doc/screenshots/homepage.png"]
    @git_present = true
    @git_repo = true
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
        @git_present ? {stdout: "git version 2.43.0\n"} : {success: false, stderr: "git: command not found"}
      elsif command.include?("rev-parse")
        @git_repo ? {stdout: "#{@repo_root}\n"} : {success: false, stderr: "fatal: not a git repository"}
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

  test "runs every check in order and passes on a healthy setup" do
    doctor = build_doctor
    checks = doctor.run

    assert_equal ["ruby", "image backend", "git", "screenshot path", "configuration", "baselines"],
      checks.map(&:name)
    assert_empty checks.reject(&:ok?)
    assert_equal 0, doctor.exit_code
  end

  test "exit code is 0 when no check fails and 1 when one fails" do
    assert_equal 0, build_doctor.tap(&:run).exit_code

    doctor = build_doctor(ruby_version: "3.1.4")
    doctor.run
    assert_equal 1, doctor.exit_code
  end

  test "ruby check fails below the gemspec requirement" do
    result = check(build_doctor(ruby_version: "3.1.4").run, "ruby")

    assert_equal :fail, result.status
    assert_match(/requires 3\.2\+/, result.summary)
    assert_match(/Upgrade Ruby/, result.fix)
  end

  test "ruby check passes at the minimum version" do
    result = check(build_doctor(ruby_version: "3.2.0").run, "ruby")

    assert_equal :ok, result.status
  end

  test "image backend fails with install instructions when nothing is available" do
    result = check(build_doctor(available: []).run, "image backend")

    assert_equal :fail, result.status
    assert_match(/no image backend installed/, result.summary)
    assert_match(/ruby-vips/, result.fix)
    assert_match(/brew install vips/, result.fix)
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

  test "image backend reports the libvips version" do
    result = check(build_doctor(available: [:vips], vips_version: "8.19.0").run, "image backend")

    assert_equal :ok, result.status
    assert_equal "libvips 8.19.0 via ruby-vips", result.summary
  end

  test "image backend fails when libvips is older than the requirement" do
    result = check(build_doctor(available: [:vips], vips_version: "8.8.0").run, "image backend")

    assert_equal :fail, result.status
    assert_match(/older than required 8\.9/, result.summary)
    assert_match(/Upgrade libvips/, result.fix)
  end

  test "image backend accepts an unknown libvips version without failing" do
    result = check(build_doctor(available: [:vips], vips_version: "").run, "image backend")

    assert_equal :ok, result.status
    assert_match(/libvips version unknown/, result.summary)
  end

  test "git check fails when git is not installed" do
    @git_present = false
    result = check(build_doctor.run, "git")

    assert_equal :fail, result.status
    assert_match(/git was not found/, result.summary)
    assert_match(/Install Git/, result.fix)
  end

  test "git check fails outside a git repository" do
    @git_repo = false
    result = check(build_doctor.run, "git")

    assert_equal :fail, result.status
    assert_match(/not inside a git repository/, result.summary)
    assert_match(/git init/, result.fix)
  end

  test "git check reports the repository root" do
    result = check(build_doctor.run, "git")

    assert_equal :ok, result.status
    assert_includes result.summary, @repo_root.to_s
  end

  test "screenshot path is ok when the directory is writable" do
    result = check(build_doctor.run, "screenshot path")

    assert_equal :ok, result.status
    assert_match(/exists and is writable/, result.summary)
  end

  test "screenshot path is ok when it will be created under a writable parent" do
    SnapDiff.config.save_path = "doc/new_screenshots"
    result = check(build_doctor.run, "screenshot path")

    assert_equal :ok, result.status
    assert_match(/will be created on the first capture/, result.summary)
  end

  test "screenshot path fails when it is a file" do
    SnapDiff.config.save_path = "doc/screenshots/homepage.png"
    FileUtils.mkdir_p(@root.join("doc"))
    @root.join("doc/screenshots/homepage.png").write("not a directory")

    result = check(build_doctor.run, "screenshot path")

    assert_equal :fail, result.status
    assert_match(/is a file, not a directory/, result.summary)
    assert_match(/save_path/, result.fix)
  end

  test "screenshot path fails when no writable parent directory exists" do
    @root.join("doc").rmtree
    @root.join("doc").write("file in the way")

    result = check(build_doctor.run, "screenshot path")

    assert_equal :fail, result.status
    assert_match(/is not a writable directory/, result.summary)
    assert_match(/mkdir -p/, result.fix)
  end

  test "screenshot path fails when the directory is writable but not searchable" do
    dir = @root.join("doc/screenshots")
    File.chmod(0o600, dir)

    result = check(build_doctor.run, "screenshot path")

    assert_equal :fail, result.status
    assert_match(/not writable or searchable/, result.summary)
  ensure
    File.chmod(0o755, dir) if dir&.exist?
  end

  test "screenshot path fails cleanly when save_path is nil" do
    SnapDiff.config.save_path = nil

    checks = build_doctor.run
    result = check(checks, "screenshot path")

    assert_equal :fail, result.status
    assert_match(/save_path is not set/, result.summary)
    assert_match(/save_path is not set/, check(checks, "configuration").summary)
    assert_equal :warn, check(checks, "baselines").status
  end

  test "configuration reports driver, tolerance, save path and record mode" do
    SnapDiff.config.tolerance = 0.002
    SnapDiff.config.record = :once
    result = check(build_doctor.run, "configuration")

    assert_equal :ok, result.status
    assert_includes result.summary, "driver=:auto"
    assert_includes result.summary, "tolerance=0.002"
    assert_includes result.summary, "save_path=\"doc/screenshots\""
    assert_includes result.summary, "record=:once"
  end

  test "configuration fails when tolerance is outside 0..1" do
    SnapDiff.config.tolerance = 1.5
    result = check(build_doctor.run, "configuration")

    assert_equal :fail, result.status
    assert_match(/tolerance 1\.5 is outside/, result.summary)
    assert_match(/between 0\.0 and 1\.0/, result.fix)
  end

  test "configuration rejects false tolerance" do
    SnapDiff.config.tolerance = false
    result = check(build_doctor.run, "configuration")

    assert_equal :fail, result.status
    assert_match(/tolerance false is outside/, result.summary)
  end

  test "configuration fails when a comparison option is invalid" do
    SnapDiff.config.area_size_limit = -1
    result = check(build_doctor.run, "configuration")

    assert_equal :fail, result.status
    assert_match(/area_size_limit must be a non-negative number/, result.summary)
    assert_match(/SnapDiff\.config\.area_size_limit/, result.fix)
  end

  test "configuration rejects non-numeric comparison options" do
    SnapDiff.config.color_distance_limit = "5"
    result = check(build_doctor.run, "configuration")

    assert_equal :fail, result.status
    assert_match(/color_distance_limit must be a non-negative number/, result.summary)
  end

  test "configuration fails when save_path is empty" do
    SnapDiff.config.save_path = ""
    result = check(build_doctor.run, "configuration")

    assert_equal :fail, result.status
    assert_match(/save_path is empty/, result.summary)
  end

  test "configuration warns that libvips ignores color_distance_limit" do
    SnapDiff.config.driver = :vips
    SnapDiff.config.perceptual_threshold = 2.0
    SnapDiff.config.color_distance_limit = 5
    result = check(build_doctor(available: [:vips]).run, "configuration")

    assert_equal :warn, result.status
    assert_match(/libvips ignores color_distance_limit/, result.summary)
    assert_match(/Remove `color_distance_limit`/, result.fix)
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

  test "baselines are ok when committed files exist under the screenshot path" do
    @tracked = ["doc/screenshots/homepage.png", "doc/screenshots/about.png"]
    shell = fake_shell
    result = check(build_doctor(shell: shell).run, "baselines")

    assert_equal :ok, result.status
    assert_match(/2 committed baseline file/, result.summary)
    assert_includes shell.commands,
      ["git", "-C", @repo_root.to_s, "ls-tree", "-r", "--name-only", "HEAD", "--", "doc/screenshots"]
  end

  test "baselines count committed screenshots whose names end in artifact suffixes" do
    @tracked = ["doc/screenshots/homepage.base.png", "doc/screenshots/homepage.diff.png"]
    result = check(build_doctor.run, "baselines")

    assert_equal :ok, result.status
    assert_match(/2 committed baseline file/, result.summary)
  end

  test "baselines ignore local generated artifact files" do
    @tracked = []
    @root.join("doc/screenshots/homepage.base.png").write("x")
    result = check(build_doctor.run, "baselines")

    assert_equal :warn, result.status
    assert_match(/no baselines under/, result.summary)
  end

  test "baselines warn when screenshots exist locally but are not committed" do
    @tracked = []
    @root.join("doc/screenshots/homepage.png").write("x")
    result = check(build_doctor.run, "baselines")

    assert_equal :warn, result.status
    assert_match(/1 screenshot file\(s\).*but none committed/, result.summary)
    assert_match(/git add doc\/screenshots/, result.fix)
  end

  test "baselines warn when none have been recorded yet" do
    @tracked = []
    result = check(build_doctor.run, "baselines")

    assert_equal :warn, result.status
    assert_match(/no baselines under doc\/screenshots yet/, result.summary)
    assert_match(/git add doc\/screenshots/, result.fix)
  end

  test "baselines warn when screenshots live outside the repository" do
    SnapDiff.config.save_path = "../outside"
    result = check(build_doctor.run, "baselines")

    assert_equal :warn, result.status
    assert_match(/outside the git repository/, result.summary)
  end

  test "baselines match the repository through a symlinked project root" do
    link = @tmp.dirname.join("snap-diff-doctor-link-#{Process.pid}-#{rand(10_000)}")
    File.symlink(@root, link)
    SnapDiff.config.root = link

    result = check(build_doctor(root: link).run, "baselines")

    assert_equal :ok, result.status
    assert_match(/1 committed baseline file/, result.summary)
  ensure
    File.unlink(link) if link&.symlink?
  end

  test "baselines warn when git is unavailable" do
    @git_repo = false
    result = check(build_doctor.run, "baselines")

    assert_equal :warn, result.status
    assert_match(/cannot check baselines/, result.summary)
  end

  test "shell scrubs git repository environment overrides" do
    captured = nil
    status = Object.new
    status.define_singleton_method(:success?) { true }

    Open3.stub(:capture3, ->(*args, **_) {
      captured = args
      ["ok", "", status]
    }) do
      result = SnapDiff::Doctor::Shell.new.run("git", "--version")

      assert result.success?
    end

    assert_equal SnapDiff::Doctor::Shell::GIT_ENV, captured.first
  end

  test "shell converts execution errors into unsuccessful results" do
    Open3.stub(:capture3, ->(*, **) { raise Errno::EACCES, "git" }) do
      result = SnapDiff::Doctor::Shell.new.run("git", "--version")

      refute result.success?
    end
  end

  test "diagnostics sanitize control characters in repository paths" do
    @repo_root = "/tmp/repo\n\e[31m"
    result = check(build_doctor.run, "git")

    refute_includes result.summary, "\n"
    refute_includes result.summary, "\e"
    assert_includes result.summary, "\\x0A"
    assert_includes result.summary, "\\x1B"
  end

  test "programmatic doctor usage works without requiring snap_diff first" do
    project_root = File.expand_path("../..", __dir__)
    out, status = Open3.capture2e(
      RbConfig.ruby, "-Ilib", "-e",
      'require "snap_diff/doctor"; puts SnapDiff::Doctor.new.run.map(&:name).join(",")',
      chdir: project_root
    )

    assert_predicate status, :success?, out
    assert_includes out, "ruby,image backend,git"
  end
end
