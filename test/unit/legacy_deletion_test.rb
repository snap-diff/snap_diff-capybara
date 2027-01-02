# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"
require "fileutils"
require "timeout"
require "unit/support_load_probe_test" # single source of truth for the canonical entry-point tables

# THE 2.1 DELETION, ACTUALLY RUN.
#
# legacy_tree_is_alias_only_test.rb and core_tree_has_no_legacy_deps_test.rb
# are STATIC proxies for one claim: `git rm` the v1 surface and the gem still
# loads. This test stops proxying. It copies lib/ to a tmpdir, performs the
# deletion, applies the edits the deletion needs, and requires every canonical
# entry point in a fresh subprocess.
#
# THE GATE LINE (see GATE_SCRIPT) is why this is evidence rather than
# decoration. An earlier lane's "green" run turned out to have measured the
# INTACT tree: BUNDLE_GEMFILE pointed at the gemspec, which unshifts the real
# lib/ onto $LOAD_PATH ahead of any -I. A run that cannot tell the deleted
# tree from the intact one proves nothing, so before asserting anything about
# the surface every probe HARD-ASSERTS that the deletion is in effect -- the
# deleted names are gone AND every snap_diff file that loaded came from the
# tmpdir. The subprocess is isolated from bundler as well (see #probe), but
# that isolation is precisely the thing that silently stopped working last
# time -- the gate line is what notices when it does.
class LegacyDeletionTest < ActiveSupport::TestCase
  PROJECT_ROOT = Pathname.new(File.expand_path("../..", __dir__))

  # The 2.1 `git rm`, verbatim from the Rakefile's header comment (minus
  # test/legacy, which this test does not load).
  DELETED = %w[
    snap_diff/driver.rb
    snap_diff/drivers.rb
    snap_diff/drivers/chunky_png_driver.rb
    snap_diff/utils.rb
    capybara
    capybara_screenshot_diff
    capybara_screenshot_diff.rb
    snap_diff/legacy_shims.rb
    snap_diff/deprecation.rb
  ].freeze

  # The edits the deletion needs, as [file, exact line to remove or replace,
  # replacement or nil]. Exact-match on purpose: if one of these lines is
  # reworded, the edit must go red here rather than silently not applying and
  # leaving the probe to fail somewhere confusing.
  EDITS = [
    # The one line in the canonical entry point that 2.1 drops.
    ["snap_diff.rb", %(require "snap_diff/legacy_shims"), nil],
    # The new gem name's Bundler entry point is KEPT, repointed off the v1
    # umbrella. It matches neither gate's file glob, so this is the only
    # thing that checks its post-2.1 shape at all.
    #
    # Two lines since the minitest feature detection landed: the file loads
    # the gem unconditionally (minitest is not a runtime dependency, so
    # `Bundler.require` must not die in an RSpec-only bundle) and activates
    # the Minitest integration only when minitest is really there. The
    # conditional line goes first -- it contains the shorter one.
    ["snap_diff-capybara.rb",
      %(require "capybara_screenshot_diff/minitest" if defined?(::Minitest)),
      %(require "snap_diff/integrations/minitest" if defined?(::Minitest))],
    ["snap_diff-capybara.rb",
      %(require "capybara_screenshot_diff"),
      %(require "snap_diff"\nrequire "snap_diff/dsl")],
    # The capybara-screenshot-diff gem-name entry is a pure alias door: it
    # survives 2.1 (the gem name is still published) minus the deprecation
    # channel it used to mark.
    ["capybara-screenshot-diff.rb", %(require "snap_diff/deprecation"), nil],
    ["capybara-screenshot-diff.rb", %(SnapDiff::Deprecation.legacy_entry_point!), nil],
    # The ADR-010 canonical-entry marker: it exists only to keep the v1
    # migration notice off canonical users while this file still loads the
    # v1 umbrella. With the umbrella gone there is nothing to suppress, and
    # snap_diff/deprecation.rb is deleted above -- so both lines go.
    ["snap_diff-capybara.rb", %(require "snap_diff/deprecation"), nil],
    ["snap_diff-capybara.rb", %(SnapDiff::Deprecation.canonical_entry_point!), nil],
    # 2.1 removes the driver abstraction, chunky_png and the driver option.
    # The vips driver keeps working as the only backend, so its internal
    # mixin moves into the class and the driver: option starts raising.
    ["snap_diff/dsl.rb", %(require "snap_diff/drivers"), nil],
    ["snap_diff/comparison.rb", %(require "snap_diff/drivers"), %(require "snap_diff/drivers/vips_driver")],
    ["snap_diff/comparison.rb", %(@driver_options = options.freeze),
      %(raise ArgumentError, "driver: is removed in 2.1" if options.key?(:driver)\n      @driver_options = options.freeze)],
    ["snap_diff/comparison.rb", %(@driver = Drivers.for(@driver_options)), %(@driver = Drivers::VipsDriver.new)],
    ["snap_diff/comparison.rb", %(return options unless Drivers.resolve(options.fetch(:driver, :chunky_png)) == :vips), nil],
    ["snap_diff/config.rb", %(driver: driver,), nil],
    ["snap_diff/config.rb", %(shift_distance_limit: shift_distance_limit,), nil],
    ["snap_diff/screenshoter.rb", %(@driver = SnapDiff::Drivers.for(comparison_options)),
      %(raise ArgumentError, "driver: is removed in 2.1" if comparison_options.key?(:driver)\n      @driver = SnapDiff::Drivers::VipsDriver.new)],
    ["snap_diff/screenshot_matcher.rb", %(Removal.warn_once(:driver_setting, Removal::DRIVER_REMOVED) if options.key?(:driver)),
      %(raise ArgumentError, "driver: is removed in 2.1" if options.key?(:driver))],
    ["snap_diff/screenshot_matcher.rb", %(driver_options[:driver] = SnapDiff::Drivers.for(driver_options[:driver])), nil],
    ["snap_diff/drivers/vips_driver.rb", %(require "snap_diff/driver"), nil],
    ["snap_diff/drivers/vips_driver.rb", %(require "snap_diff/drivers"), nil],
    ["snap_diff/drivers/vips_driver.rb", %(      include SnapDiff::Driver),
      %{      module InternalDriverMethods
        PNG_EXTENSION = ".png"

        def same_dimension?(comparison)
          dimension(comparison.base_image) == dimension(comparison.new_image)
        end

        def height_for(image)
          image.height
        end

        def width_for(image)
          image.width
        end

        def image_area_size(image)
          width_for(image) * height_for(image)
        end

        def dimension(image)
          [width_for(image), height_for(image)]
        end

        def supports?(feature)
          respond_to?(feature)
        end
      end
      include InternalDriverMethods}]
  ].freeze

  ENTRY_POINTS = SupportLoadProbeTest::CANONICAL_ENTRY_POINTS

  # Runs FIRST in every probe, before a single surface assertion. Proves the
  # process is looking at the deleted tree and nothing else.
  GATE_SCRIPT = <<~'RUBY'
    tree = ENV.fetch("DELETED_TREE")
    gate = []

    # Defined in legacy_shims.rb; its presence means the deletion did not take.
    gate << "SnapDiff.start is still defined" if SnapDiff.respond_to?(:start)
    gate << "CapybaraScreenshotDiff is still defined" if defined?(CapybaraScreenshotDiff)

    deleted = $LOADED_FEATURES.grep(%r{/snap_diff/(legacy_shims|deprecation)\.rb\z})
    gate << "deleted files loaded: #{deleted.join(", ")}" unless deleted.empty?

    v1 = $LOADED_FEATURES.grep(%r{/lib/capybara(-screenshot-diff|_screenshot_diff|/screenshot)})
    gate << "v1 tree loaded: #{v1.join(", ")}" unless v1.empty?

    # The BUNDLE_GEMFILE trap: files resolving from the INTACT lib/ while the
    # tmpdir sits unused on the load path.
    #
    # Anchored on the library path, NOT a bare /snap_diff/ substring: CI checks
    # this repo out at .../snap_diff-capybara/, so a bare match flags every gem
    # under vendor/bundle (nokogiri and friends) and the gate fails everywhere
    # except a dev machine whose directory happens to be named otherwise.
    strays = $LOADED_FEATURES.grep(%r{/lib/snap_diff(/|\.rb\z)}).reject { |f| f.start_with?(tree) }
    gate << "loaded from outside the deleted tree: #{strays.join(", ")}" unless strays.empty?

    unless gate.empty?
      abort("GATE: this process is NOT running the deleted tree, so nothing below is evidence:\n- " + gate.join("\n- "))
    end
  RUBY

  test "every canonical entry point loads and keeps its surface after the 2.1 deletion" do
    in_deleted_tree do |tree|
      failures = ENTRY_POINTS.filter_map do |entry, methods|
        probe(tree, <<~RUBY)
          require #{entry.inspect}
          #{GATE_SCRIPT}
          missing = #{methods.inspect}.reject { |m| SnapDiff.respond_to?(m) }
          missing << "VERSION" unless defined?(SnapDiff::VERSION)
          abort("missing: \#{missing.join(", ")}") unless missing.empty?
        RUBY
      end

      assert_empty failures, <<~MSG
        `git rm` of the v1 surface breaks canonical entry point(s) -- 2.1 is a
        refactor, not a deletion, until these load:

        #{failures.join("\n")}
      MSG
    end
  end

  test "every canonical entry point defines its advertised constants after the 2.1 deletion" do
    in_deleted_tree do |tree|
      failures = SupportLoadProbeTest::CANONICAL_ADVERTISED_CONSTANTS.filter_map do |entry, constants|
        probe(tree, <<~RUBY)
          require #{entry.inspect}
          #{GATE_SCRIPT}
          missing = #{constants.inspect}.reject { |c| Object.const_defined?(c) }
          abort("missing: \#{missing.join(", ")}") unless missing.empty?
        RUBY
      end

      assert_empty failures, <<~MSG
        Entry point(s) lose their advertised constants once the v1 surface is deleted:

        #{failures.join("\n")}
      MSG
    end
  end

  # The gate line has to be able to FAIL, or it is a comment with an `if`
  # around it. Same probe, run against an UNTOUCHED copy of lib/: every
  # surface assertion would pass there, so only the gate can reject it.
  test "the gate line rejects an intact tree" do
    Dir.mktmpdir("snapdiff_intact") do |dir|
      tree = copy_lib_to(dir)

      failure = probe(tree, <<~RUBY)
        require "snap_diff"
        #{GATE_SCRIPT}
      RUBY

      assert failure, "the gate line passed on an INTACT tree -- it cannot distinguish the deletion"
      assert_includes failure, "SnapDiff.start is still defined"
    end
  end

  # The gate above proves the gem LOADS after the documented `git rm`. This
  # one proves the WHOLE canonical suite runs against that tree: a copy of
  # lib/, test/ and the bundle config with the Rakefile's deletion applied,
  # executed in a fresh process. Static scans catch names in test source;
  # only this catches a canonical test that depends on behaviour the deletion
  # removes (a file it loads, a constant it expects, a require path).
  #
  # Skips itself when already running inside such a tree, so the child suite
  # does not recurse.
  test "the canonical suite passes against the 2.1-deleted tree" do
    skip "already running against the 2.1-deleted tree" if ENV["SNAP_DIFF_DELETED_TREE"]

    in_deleted_project_tree do |tree|
      out, status = run_canonical_suite(tree)

      assert status.success?, <<~MSG
        The canonical suite does not survive the 2.1 deletion the Rakefile
        documents. `rake test:canonical` is supposed to be exactly what still
        passes after it:

        #{out}
      MSG
    end
  end

  private

  def in_deleted_project_tree
    Dir.mktmpdir("snapdiff_suite") do |dir|
      tree = File.realpath(dir)

      Dir.children(PROJECT_ROOT).each do |entry|
        next if %w[.bundle .git tmp coverage vendor].include?(entry)

        FileUtils.cp_r(PROJECT_ROOT.join(entry).to_s, File.join(tree, entry))
      end
      FileUtils.mkdir_p(File.join(tree, "tmp"))

      (["test/legacy"] + DELETED.map { |path| "lib/#{path}" }).each do |relative|
        target = File.join(tree, relative)
        assert File.exist?(target), "2.1 deletion set names #{relative}, which does not exist"
        FileUtils.rm_rf(target)
      end

      apply_edits(File.join(tree, "lib"))
      restore_committed_screenshot_baselines(tree)
      init_git(tree)

      yield tree
    end
  end

  def restore_committed_screenshot_baselines(tree)
    prefix = "test/fixtures/app/doc/screenshots"
    listed, = Open3.capture2("git", "-C", PROJECT_ROOT.to_s, "ls-files", prefix)
    listed.each_line(chomp: true) do |relative|
      next if relative.empty?

      content, = Open3.capture2("git", "-C", PROJECT_ROOT.to_s, "show", "HEAD:#{relative}", binmode: true)
      target = File.join(tree, relative)
      FileUtils.mkdir_p(File.dirname(target))
      File.binwrite(target, content)
    end
  end

  def init_git(tree)
    system("git", "-C", tree, "init", "-q", exception: true)
    system("git", "-C", tree, "config", "user.name", "SnapDiff Tests", exception: true)
    system("git", "-C", tree, "config", "user.email", "tests@snapdiff.invalid", exception: true)
    system("git", "-C", tree, "config", "commit.gpgsign", "false", exception: true)
    system("git", "-C", tree, "add", "-A", exception: true)
    system("git", "-C", tree, "commit", "-qm", "2.1 deletion fixture", exception: true)
  end

  def run_canonical_suite(tree)
    # Run the copied manifest under the parent bundle's lock and install path.
    # Without them Bundler tries to resolve the copied gems.rb, and in CI the
    # git-source gems in the copied vendor tree are not valid checkouts.
    require "bundler"
    gemfile = File.expand_path(ENV.fetch("BUNDLE_GEMFILE", "gems.rb"), PROJECT_ROOT)
    tree_gemfile = File.join(tree, Pathname.new(gemfile).relative_path_from(PROJECT_ROOT))
    FileUtils.mkdir_p(File.dirname(tree_gemfile))
    FileUtils.cp(gemfile, tree_gemfile)
    lockfile = Bundler.default_lockfile
    if File.exist?(lockfile)
      FileUtils.cp(lockfile, File.join(File.dirname(tree_gemfile), File.basename(lockfile)))
    end
    script = <<~RUBY
      tree = ENV.fetch("SNAP_DIFF_DELETED_TREE_DIR")
      tree_lib = File.join(tree, "lib")
      $LOAD_PATH.unshift(tree_lib, File.join(tree, "test"))
      Dir.chdir(tree)

      files = Dir["test/unit/**/*_test.rb"] + Dir["test/integration/**/*_test.rb"]
      files.reject! { |file| file.end_with?("test/unit/legacy_deletion_test.rb") }
      files.sort.each { |file| require File.expand_path(file) }

      strays = $LOADED_FEATURES.grep(%r{/lib/snap_diff(/|.rb\z)}).reject { |file| file.start_with?(tree_lib) }
      unless strays.empty?
        $stderr.puts "GATE: loaded from outside the deleted tree: \#{strays.join(", ")}"
        exit! 1
      end
    RUBY

    env = {
      "BUNDLE_GEMFILE" => tree_gemfile,
      "SNAP_DIFF_DELETED_TREE" => "1",
      "SNAP_DIFF_DELETED_TREE_DIR" => tree,
      "COVERAGE" => nil
    }
    if (path = Bundler.settings.path) && !path.use_system_gems?
      env["BUNDLE_PATH"] = File.expand_path(path.base_path, Bundler.root)
    end
    stdin, output, wait_thr = Open3.popen2e(
      env, RbConfig.ruby, "-e", script, chdir: tree, pgroup: true
    )
    stdin.close
    reader = Thread.new do
      output.read
    rescue IOError
      ""
    end
    reader.report_on_exception = false

    begin
      Timeout.timeout(300) do
        captured = reader.value
        [captured, wait_thr.value]
      end
    rescue Timeout::Error
      kill_process_group(wait_thr.pid)
      wait_thr.join(10)
      raise
    ensure
      output.close unless output.closed?
    end
  end

  def kill_process_group(pid)
    Process.kill("TERM", -pid)
    wait_thr = Process.detach(pid)
    wait_thr.join(2)
    Process.kill("KILL", -pid)
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end

  def apply_edits(lib_dir)
    EDITS.each do |file, line, replacement|
      target = Pathname.new(File.join(lib_dir, file))
      source = target.read

      assert_includes source, line, "2.1 edit for #{file} no longer matches the file"
      target.write(source.sub(line + "\n", replacement ? replacement + "\n" : ""))
    end
  end

  # $LOADED_FEATURES holds resolved real paths, and Dir.mktmpdir hands back
  # the symlinked /var form on macOS -- so the gate's "outside the tree"
  # check compared /private/var/... against /var/... and rejected the very
  # tree it had just built. Resolve once, here.
  def copy_lib_to(dir)
    FileUtils.cp_r(PROJECT_ROOT.join("lib").to_s, File.join(dir, "lib"))
    File.realpath(File.join(dir, "lib"))
  end

  # Yields the path to a lib/ with the 2.1 deletion applied.
  def in_deleted_tree
    Dir.mktmpdir("snapdiff_deleted") do |dir|
      tree = copy_lib_to(dir)

      DELETED.each do |path|
        target = File.join(tree, path)
        assert File.exist?(target), "2.1 deletion set names #{path}, which does not exist"
        FileUtils.rm_rf(target)
      end

      apply_edits(tree)

      yield tree
    end
  end

  # A fresh process with ONLY +tree+ on the load path.
  #
  # `chdir: tree` is the load-bearing half, and NOT a detail. PROBE_ENV is not
  # sufficient on its own: with the cwd still inside the project, RubyGems
  # auto-discovers gems.rb, puts
  # `-rbundler/setup` BACK into RUBYOPT, and the gemspec unshifts the real
  # lib/ ahead of the -I dir -- measured, this exact scrub with cwd at the
  # project root loads 24 files from the intact tree. Running from the
  # tmpdir means there is no gems.rb to find. Both defenses are here because
  # the gate line inside the script is the only one that says so out loud
  # when they stop working.
  def probe(tree, script)
    preamble = <<~RUBY
      $LOAD_PATH.unshift(#{tree.inspect})
      #{SupportLoadProbeTest::CUCUMBER_RUNTIME_STUB}
    RUBY
    env = PROBE_ENV.merge("DELETED_TREE" => tree)
    out, status = Open3.capture2e(env, RbConfig.ruby, "-e", preamble + script, chdir: tree)

    "#{script.lines.first.strip} -> #{out}" unless status.success?
  end
end
