# frozen_string_literal: true

require "test_helper"
require "snap_diff/reporters/html"
require "unit/support_load_probe_test" # single source of truth for the -w probe

class HTMLReporterTest < ActiveSupport::TestCase
  include DSLStub

  setup do
    @output_dir = Pathname.new(Dir.mktmpdir)
    @output_path = @output_dir / "report.html"
  end

  teardown do
    @restore_root&.call
    FileUtils.remove_entry(@output_dir)
  end

  # Requiring this file is the only thing that puts a reporter in the
  # default list -- nothing else in the suite registers one. Guards the
  # auto-registration block at the bottom of reporters/html.rb, which
  # goes through SnapDiff::Reporting.register since ADR-008 step 6.
  test "requiring the reporter auto-registers exactly one HTML reporter" do
    registered = SnapDiff::Reporting.reporters.count { |reporter| reporter.is_a?(SnapDiff::Reporters::HTML) }

    assert_equal 1, registered
  end

  test "#record with no assertions writes nothing" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([])

    assert_not @output_path.exist?
  end

  test "#record with passing assertions writes nothing" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    reporter.record([build_passing_assertion("index")])
    reporter.finalize

    assert_not @output_path.exist?
  end

  test "#record and #finalize with failing assertion generates HTML file" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    reporter.record([build_failing_assertion("index")])
    reporter.finalize

    assert @output_path.exist?
    html = @output_path.read
    assert_includes html, "<!DOCTYPE html>"
    assert_includes html, "index"
  end

  test "#record and #finalize includes summary stats" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    reporter.record([
      build_failing_assertion("page_a"),
      build_passing_assertion("page_b"),
      build_failing_assertion("page_c")
    ])
    reporter.finalize

    html = @output_path.read
    assert_includes html, "2 changed"
    assert_includes html, "1 passed"
    assert_includes html, "3 total"
  end

  # The reporter is usable on its own (record + finalize, no Reporting.count
  # behind it): its totals are what it recorded itself, never negative.
  test "#total and #passed come from what the reporter recorded, not from Reporting" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    reporter.record([build_failing_assertion("page_a"), build_passing_assertion("page_b")])

    assert_equal [2, 1, 1], [reporter.total, reporter.failed, reporter.passed]
    assert_equal 0, SnapDiff::Reporting.verified
  end

  # An entry that fails to build must not vanish, nor sink the report: it is
  # warned about, kept as "could not render", and counted as failed.
  test "#record keeps an entry it could not build, says so, and renders the rest" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    build_entry = reporter.method(:entry_for)
    reporter.define_singleton_method(:entry_for) do |assertion, status|
      raise "boom" if assertion.name == "broken"
      build_entry.call(assertion, status)
    end

    _out, err = capture_io { reporter.record([build_failing_assertion("broken"), build_failing_assertion("valid")]) }

    assert_match(/\[snap_diff\] HTML report: could not render 'broken' \(RuntimeError: boom\)/, err)
    entry = reporter.failures.find { |e| e[:name] == "broken" }
    assert_equal "RuntimeError: boom", entry[:error]
    assert_equal [2, 0], [reporter.failed, reporter.passed], "an entry the report can't vouch for is not a pass"

    reporter.finalize
    assert_includes @output_path.read, "valid"
  end

  # The error is a fact about the report, not about the screenshot: a new
  # capture whose entry fails to build is still a new one, so the report and
  # the terminal agree on what it counted (1 new, nothing changed).
  test "#record keeps the real status of an entry it could not build" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    unbuildable = SnapDiff::ScreenshotAssertion.new("unbuildable", path: Pathname("/app/unbuildable.png"))
    reporter.define_singleton_method(:resolve_image) { |_path| raise "boom" }

    capture_io { reporter.record([unbuildable]) }
    SnapDiff::Reporting.count([unbuildable])

    entry = reporter.entries.sole
    assert_equal ["new", true], [entry[:status], entry.key?(:error)]
    assert_equal [0, 0, 0, 1], [reporter.total, reporter.changed_count, reporter.passed, reporter.new_count]
    assert_equal 1, SnapDiff::Reporting.missing_baselines_count
    assert_equal 0, SnapDiff::Reporting.changed
  end

  # A dimension change fails with a frozen null ComparisonResult (no
  # region, failed_by: {different_dimensions: true}). Recording it used to
  # raise FrozenError, which #record swallowed, so the screenshot was
  # counted but silently left out of the report.
  test "#record reports a dimension change instead of skipping it" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    reporter.record([build_dimension_change_assertion("resized")])

    entry = reporter.failures.sole
    assert_equal "resized", entry[:name]
    assert_equal "80x80 => 80x60", entry[:dimensions_changed]
    assert entry[:original], "the baseline must be shown"
    assert entry[:new], "the new capture must be shown"

    reporter.finalize
    assert @output_path.exist?, "a run whose only failure is a dimension change still gets a report"
    assert_includes @output_path.read, "resized"
  end

  # A capture that vanished before the comparison has nothing to diff or
  # annotate. Without an explicit error the template infers "pass" from the
  # missing diff keys, so the entry says what went wrong instead.
  # Only the quick check ran here: the difference is known, the message is
  # not yet. Building the entry must not depend on who processed what.
  test "#record shows a vanished capture as a changed entry with an error" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    compare = make_comparison(:a, :b, destination: "gone")
    FileUtils.rm compare.image_path
    compare.quick_equal?
    assertion = SnapDiff::ScreenshotAssertion.new("gone").tap { |a| a.compare = compare }

    reporter.record([assertion])

    entry = reporter.changed_entries.sole
    assert_equal "changed", entry[:status]
    assert_match(/missing/i, entry[:error])
    assert_nil entry[:diff]
    assert_nil entry[:new], "there is no capture to show"
    assert entry[:original], "the baseline is still there to show"
  end

  # Annotated and heatmap images are only drawn for same-size images. Any
  # on disk for this name are left over from an earlier, same-size failure
  # and describe a different comparison, so the entry must not link them.
  test "#record links no annotated images for a dimension change" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    assertion = build_dimension_change_assertion("stale")
    stale = assertion.compare.reporter
    [stale.annotated_image_path, stale.annotated_base_image_path, stale.heatmap_diff_path]
      .each { |path| FileUtils.cp(assertion.compare.image_path, path) }

    reporter.record([assertion])

    entry = reporter.failures.sole
    assert_nil entry[:diff]
    assert_nil entry[:base_diff]
    assert_nil entry[:heatmap]
  end

  test "HTML reporter defaults to screenshot root path" do
    reporter = SnapDiff::Reporters::HTML.new
    expected = SnapDiff.config.root / SnapDiff.config.save_path / "snap_diff_report.html"
    assert_equal expected, reporter.output_path
  end

  test "#record uses relative paths by default" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    reporter.record([build_failing_assertion("rel")])
    reporter.finalize

    html = @output_path.read
    assert_not_includes html, "data:image"
  end

  test "#record embeds base64 images when embed_images: true" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path, embed_images: true)

    reporter.record([build_failing_assertion("embed")])
    reporter.finalize

    html = @output_path.read
    assert_includes html, "data:image/png;base64,"
  end

  test "#record from multiple threads produces correct totals" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    threads = 10
    assertions_per_thread = 5

    workers = threads.times.map do
      Thread.new do
        batch = assertions_per_thread.times.map { |i| build_passing_assertion("t#{Thread.current.object_id}_#{i}") }
        reporter.record(batch)
      end
    end
    workers.each(&:join)

    assert_equal threads * assertions_per_thread, reporter.total
  end

  test "#record and #finalize synchronize internal state" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    fake_mutex = Class.new do
      attr_reader :synchronize_calls

      def initialize
        @synchronize_calls = 0
      end

      def synchronize
        @synchronize_calls += 1
        yield
      end
    end.new

    # Using private state and a fake mutex here is intentional.
    # This test guards a tricky synchronization detail; avoid refactors unless behavior changes.
    reporter.instance_variable_set(:@mutex, fake_mutex)

    reporter.record([build_passing_assertion("sync")])
    reporter.finalize

    assert_operator fake_mutex.synchronize_calls, :>=, 1
  end

  test "#finalize returns output_path when there are failures" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_failing_assertion("fail")])
    result = reporter.finalize

    assert_instance_of Pathname, result
  end

  test "#finalize returns nil when no failures" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_passing_assertion("pass")])
    result = reporter.finalize

    assert_nil result
  end

  # The COUNTS moved to SnapDiff::Reporting (issue #269) -- see
  # test/unit/reporting_counts_test.rb. What is left here is the one thing
  # only this reporter can say: where the file it wrote went.
  test "#summary names the report it wrote" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_failing_assertion("fail")])
    reporter.finalize

    assert_equal "[snap_diff] Report: #{@output_path}", reporter.summary
  end

  test "#summary is nil when no report was written" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_passing_assertion("ok")])
    reporter.finalize

    assert_nil reporter.summary, "nothing was written, so there is no path to name"
  end

  # --- new screenshots (no committed baseline) ---------------------------
  #
  # One entry per `:new` assertion, with `status: "new"`, so the report and
  # the terminal count the same.

  test "a run with only new screenshots writes a report listing them" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    path = capture_new_screenshot(reporter, "signup")

    reporter.finalize

    assert_predicate @output_path, :exist?
    entry = report_data.sole
    assert_equal({"name" => "signup", "status" => "new",
                  "new" => path.relative_path_from(@output_dir).to_s,
                  "git_add" => "git add -- screenshots/signup.png"}, entry)
    assert_equal "[snap_diff] Report: #{@output_path}", reporter.summary
  end

  test "new screenshots are listed after the failures they were recorded behind" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_failing_assertion("index"), build_passing_assertion("ok")])
    capture_new_screenshot(reporter, "signup")

    reporter.finalize

    assert_equal [["index", "changed"], ["signup", "new"]], report_data.map { |e| [e["name"], e["status"]] }
    html = @output_path.read
    assert_includes html, "1 changed"
    assert_includes html, "1 passed"
    assert_includes html, "2 total"
    assert_includes html, "1 new"
    assert_includes html, "<title>SnapDiff Report — 1 changed, 1 new</title>"
  end

  # Copy-pasted into a shell from the report, so it must survive any path.
  test "the git add command quotes the path for the shell" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    capture_new_screenshot(reporter, "sign up")

    reporter.finalize

    assert_equal "git add -- screenshots/sign\\ up.png", report_data.sole["git_add"]
  end

  # save_path "." puts captures at the root, and a name may start with a
  # dash: without `--`, git would take the path for an option.
  test "the git add command can't mistake the path for an option" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    capture_new_screenshot(reporter, "-signup", dir: ".")

    reporter.finalize

    assert_equal "git add -- -signup.png", report_data.sole["git_add"]
  end

  # A name with no baseline is one new screenshot, however many times it
  # was captured: the same rule the summary line counts by.
  test "a new screenshot captured twice is listed once" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    capture_new_screenshot(reporter, "signup")
    capture_new_screenshot(reporter, "signup")

    reporter.finalize

    assert_equal ["signup"], report_data.map { |e| e["name"] }
  end

  test "the reporter loads without warnings under -w" do
    noise = SupportLoadProbeTest.verbose_load("snap_diff/reporters/html").lines.grep(%r{lib/snap_diff/})

    assert_empty noise
  end

  test "a screenshot outside the project root is named by its absolute path" do
    outside = Pathname.new(Dir.mktmpdir) / "elsewhere.png"
    FileUtils.cp(File.expand_path("a.png", TEST_IMAGES_DIR), outside)
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    SnapDiff.config.stub(:root, @output_dir) do
      reporter.record([SnapDiff::ScreenshotAssertion.new("elsewhere", path: outside)])
    end
    reporter.finalize

    assert_equal "git add -- #{Shellwords.escape(outside.to_s)}", report_data.sole["git_add"]
  ensure
    FileUtils.remove_entry(outside.dirname) if outside
  end

  # #260: never show a file or a command that live state doesn't back. The
  # file is gone when the screenshot is recorded: still listed -- the
  # count must match the summary -- with nothing to show and nothing to run.
  test "a new screenshot with no capture on disk is listed without image or command" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    SnapDiff.config.stub(:root, @output_dir) do
      reporter.record([SnapDiff::ScreenshotAssertion.new("deleted", path: @output_dir / "screenshots/deleted.png")])
    end
    reporter.finalize

    assert_equal [{"name" => "deleted", "status" => "new"}], report_data
  end

  test "the report shows how many were re-recorded, only when some were" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    capture_new_screenshot(reporter, "signup")
    reporter.finalize
    refute_match(/re-recorded\)/, @output_path.read)

    @output_path.delete
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_rerecorded_assertion("accepted")])
    reporter.finalize
    html = @output_path.read
    assert_includes html, "1 changed (1 re-recorded)</span>"
    assert_includes html, "<title>SnapDiff Report — 1 changed (1 re-recorded)</title>"
  end

  # A re-recorded screenshot was compared and differed: it has everything a
  # changed one has (both images, metrics, annotated files), and a status.
  test "a run with only re-recorded screenshots writes a report with their entries" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_rerecorded_assertion("accepted")])

    assert_predicate reporter.finalize, :present?
    entry = report_data.sole
    assert_equal ["accepted", "rerecorded"], entry.values_at("name", "status")
    assert entry["original"], "the baseline must be shown"
    assert entry["new"], "the capture must be shown"
    assert entry["area_size"], "the metrics are reported like any change"
    assert_empty reporter.failures, "accepted, not failed"
    assert_equal 0, reporter.failed
    assert_equal 0, reporter.passed
  end

  # One static file: relative paths locally, data URIs when embedded; nothing
  # is fetched and no script or stylesheet is loaded from anywhere.
  test "the report is a single self-sufficient file, re-recorded entries included" do
    [false, true].each do |embed|
      reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path, embed_images: embed)
      reporter.record([build_rerecorded_assertion("accepted"), build_failing_assertion("changed")])
      capture_new_screenshot(reporter, "signup")
      reporter.finalize
      html = @output_path.read

      assert_no_match(/fetch\(|XMLHttpRequest|<script[^>]*\ssrc=|<link\b|@import|url\(/, html)
      assert_no_match(/(?:src|href)="https?:/, html.gsub(%r{<a href="https://github\.com/snap-diff/snap_diff-capybara/issues">}, ""))
      assert_equal embed, html.include?("data:image/png;base64,")
      @output_path.delete
    end
  end

  test "a screenshot that matches its baseline has no entry, whatever the mode" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    passing = build_passing_assertion("same")
    passing.define_singleton_method(:record_mode) { :all }

    reporter.record([passing])

    assert_empty reporter.entries
    assert_nil reporter.finalize
  end

  test "a report with failures only lists exactly the failures" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_failing_assertion("index")])

    reporter.finalize

    assert_equal reporter.entries.map { |e| e.except(:accept).transform_keys(&:to_s) }, report_data
    assert_equal ["changed"], report_data.map { |e| e["status"] }
    html = @output_path.read
    assert_includes html, "<title>SnapDiff Report — 1 changed</title>"
    assert_includes html, "0 new"
  end

  test "#finalize can retry after write_report failure" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_failing_assertion("retry")])

    # Make write_report fail on first attempt
    FileUtils.rm_rf(@output_dir)
    File.write(@output_dir.to_s, "not a directory")

    begin
      reporter.finalize
    rescue # rubocop:disable Lint/SuppressedException
    end

    # Restore writable directory and retry
    File.delete(@output_dir.to_s)
    FileUtils.mkdir_p(@output_dir)

    result = reporter.finalize
    assert_instance_of Pathname, result
    assert @output_path.exist?
  end

  # --- snap_diff_manifest.json: what a reviewer page may accept ----------

  test "the manifest names the changed capture and the baseline it replaces" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    assertion = build_failing_assertion("index")
    git_root = SnapDiff.config.root
    SnapDiff::Vcs.stub(:git_root_for, git_root.to_s) do
      reporter.record([assertion])
      reporter.finalize
    end

    entry = manifest.fetch("entries").sole
    assert_equal 1, manifest.fetch("version")
    assert_equal %w[index changed], entry.values_at("name", "status")
    assert_equal "doc/screenshots/fail_index.png", entry["path"]
    assert_no_match(/\.base\.png\z/, entry["path"])
    assert_equal assertion.compare.image_path.to_s, (@output_dir / entry["file"]).realpath.to_s
  end

  test "the manifest path is relative to the git checkout root when the project is nested" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    path = @output_dir / "screenshots/signup.png"
    path.dirname.mkpath
    FileUtils.cp(File.expand_path("a.png", TEST_IMAGES_DIR), path)
    original_root = SnapDiff.config.root
    SnapDiff.config.root = @output_dir
    @restore_root ||= -> { SnapDiff.config.root = original_root }
    SnapDiff::Vcs.stub(:git_root_for, @output_dir.parent.to_s) do
      reporter.record([SnapDiff::ScreenshotAssertion.new("signup", path: path)])
      reporter.finalize
    end

    entry = manifest.fetch("entries").sole
    assert_equal "#{@output_dir.basename}/screenshots/signup.png", entry["path"]
  end

  test "the manifest lists a new capture with its status" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    capture_new_screenshot(reporter, "signup")
    reporter.finalize

    assert_equal [{"name" => "signup", "status" => "new", "path" => "screenshots/signup.png", "file" => "screenshots/signup.png"}],
      manifest.fetch("entries")
    assert_predicate @output_dir / "screenshots/signup.png", :exist?
  end

  test "the manifest carries file paths when images are embedded" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path, embed_images: true)
    reporter.record([build_failing_assertion("index")])
    capture_new_screenshot(reporter, "signup")
    reporter.finalize

    manifest.fetch("entries").each do |entry|
      assert_no_match(/^data:/, entry["file"])
      assert_predicate @output_dir / entry["file"], :exist?
    end
    assert_equal 2, manifest.fetch("entries").size
  end

  test "the manifest entries are sorted deterministically regardless of recording order" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    %w[zeta alpha middle].each { |name| capture_new_screenshot(reporter, name) }
    reporter.finalize

    assert_equal %w[alpha middle zeta], manifest.fetch("entries").map { |entry| entry["name"] }
  end

  test "the manifest entries carry no internal :accept metadata and it does not linger" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_failing_assertion("index")])
    capture_new_screenshot(reporter, "signup")
    reporter.finalize

    assert_equal %w[index signup], manifest.fetch("entries").map { |entry| entry["name"] }
    manifest.fetch("entries").each do |entry|
      assert_equal %w[name status path file], entry.keys
    end
    assert_empty reporter.entries.select { |entry| entry.key?(:accept) }
  end

  test "the manifest leaves out re-recorded entries and entries with no capture on disk" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_rerecorded_assertion("accepted")])
    reporter.record([SnapDiff::ScreenshotAssertion.new("gone", path: @output_dir / "screenshots/gone.png")])
    capture_new_screenshot(reporter, "kept")
    reporter.finalize

    assert_equal ["kept"], manifest.fetch("entries").map { |e| e["name"] }
  end

  test "the report data does not carry the manifest paths" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_failing_assertion("index")])
    reporter.finalize

    assert_not_includes report_data.sole.keys, "accept"
  end

  test "the manifest survives the fork-parallel dump and merge" do
    worker = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    worker.record([build_failing_assertion("index")])
    capture_new_screenshot(worker, "signup")
    state = JSON.parse(JSON.generate(worker.dump_state))

    parent = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    parent.merge_state!(state)
    parent.finalize

    assert_equal [%w[index changed], %w[signup new]], manifest.fetch("entries").map { |e| e.values_at("name", "status") }
    manifest.fetch("entries").each { |e| assert_predicate @output_dir / e["file"], :exist? }
  end

  test "no report means no manifest" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    reporter.record([build_passing_assertion("ok")])
    reporter.finalize

    assert_not (@output_dir / "snap_diff_manifest.json").exist?
  end

  test "a changed capture stays in the manifest when the report could not render it" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    assertion = build_failing_assertion("broken")
    reporter.define_singleton_method(:failure_details) { |_compare| raise "boom" }

    capture_io { reporter.record([assertion]) }
    reporter.finalize

    entry = manifest.fetch("entries").sole
    assert_equal %w[broken changed], entry.values_at("name", "status")
    assert_equal assertion.compare.image_path.to_s, (@output_dir / entry["file"]).realpath.to_s
  end

  test "a passing run removes a manifest left by an earlier run" do
    failing = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    failing.record([build_failing_assertion("index")])
    failing.finalize
    assert (@output_dir / "snap_diff_manifest.json").exist?

    passing = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    passing.record([build_passing_assertion("index")])
    assert_nil passing.finalize

    assert_not (@output_dir / "snap_diff_manifest.json").exist?
  end

  test "the manifest omits a capture deleted before the report is written" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    path = capture_new_screenshot(reporter, "vanished")
    File.delete(path)

    reporter.finalize

    assert_empty manifest.fetch("entries")
  end

  test "a report named like the manifest keeps the HTML report" do
    output = Pathname.new("#{@output_dir}/./snap_diff_manifest.json")
    reporter = SnapDiff::Reporters::HTML.new(output_path: output)
    reporter.record([build_failing_assertion("index")])
    reporter.finalize

    assert_includes output.read, "<!DOCTYPE html>"

    passing = SnapDiff::Reporters::HTML.new(output_path: output)
    passing.record([build_passing_assertion("index")])
    passing.finalize
    assert_predicate output, :exist?
  end

  test "a capture on another drive keeps an absolute report path instead of raising" do
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)
    raised = false
    foreign = Pathname.new("D:/captures/signup.png").tap do |path|
      path.define_singleton_method(:expand_path) { self }
      path.define_singleton_method(:relative_path_from) do |_base|
        raised = true
        raise ArgumentError, "different prefix"
      end
    end

    assert_equal "D:/captures/signup.png", reporter.send(:report_relative, foreign)
    assert raised, "expected the cross-drive relative_path_from to be attempted"
  end

  test "the manifest commit path resolves a symlinked project root" do
    project = @output_dir / "project"
    (project / "screenshots").mkpath
    capture = project / "screenshots/signup.png"
    FileUtils.cp(File.expand_path("a.png", TEST_IMAGES_DIR), capture)
    link = @output_dir / "link"
    File.symlink(project, link)
    original_root = SnapDiff.config.root
    SnapDiff.config.root = link
    @restore_root ||= -> { SnapDiff.config.root = original_root }
    reporter = SnapDiff::Reporters::HTML.new(output_path: @output_path)

    SnapDiff::Vcs.stub(:git_root_for, project.realpath.to_s) do
      assert_equal "screenshots/signup.png", reporter.send(:repo_path, link / "screenshots/signup.png")
    end
  end

  private

  def manifest
    JSON.parse((@output_dir / "snap_diff_manifest.json").read)
  end

  # A capture under a project rooted at @output_dir, tallied the way
  # ScreenshotMatcher tallies it. The root is pinned for the rest of the
  # test so display paths are predictable.
  def capture_new_screenshot(reporter, name, dir: "screenshots")
    path = @output_dir / dir / "#{name}.png"
    path.dirname.mkpath
    FileUtils.cp(File.expand_path("a.png", TEST_IMAGES_DIR), path)
    original_root = SnapDiff.config.root
    SnapDiff.config.root = @output_dir
    @restore_root ||= -> { SnapDiff.config.root = original_root }
    reporter.record([SnapDiff::ScreenshotAssertion.new(name, path: path)])
    path
  end

  def report_data
    json = @output_path.read[/^\s*var DATA = (.*);$/, 1]
    JSON.parse(json.gsub("<\\/", "</"))
  end

  def build_passing_assertion(name)
    compare = make_comparison(:a, :a, destination: "pass_#{name}")
    compare.processed

    SnapDiff::ScreenshotAssertion.new(name).tap { |a| a.compare = compare }
  end

  def build_failing_assertion(name)
    compare = make_comparison(:a, :b, destination: "fail_#{name}")
    compare.processed

    SnapDiff::ScreenshotAssertion.new(name).tap { |a| a.compare = compare }
  end

  def build_rerecorded_assertion(name)
    compare = make_comparison(:a, :b, destination: "rerecorded_#{name}")
    compare.processed

    SnapDiff::ScreenshotAssertion.new(name, record_mode: :all).tap { |a| a.compare = compare }
  end

  # a.png is 80x80, a_cropped.png is 80x60.
  def build_dimension_change_assertion(name)
    compare = make_comparison(:a, :a_cropped, destination: "resized_#{name}")
    compare.processed

    SnapDiff::ScreenshotAssertion.new(name).tap { |a| a.compare = compare }
  end
end
