# frozen_string_literal: true

require "bundler/gem_tasks"
require "rake/testtask"

task default: :test

# THE 2.1 SPLIT.
#
# test/legacy/ holds every test whose SUBJECT is the v1 compatibility surface
# -- the old Capybara::Screenshot / CapybaraScreenshotDiff namespaces, their
# deprecation warnings, and the gates that keep lib/capybara* alias-only.
# Those tests guard the v1 contract for the whole 2.x line, so they stay and
# stay green; in 2.1 they are deleted by the same commit that deletes what
# they test:
#
#   git rm -r lib/capybara lib/capybara_screenshot_diff \
#             lib/capybara_screenshot_diff.rb \
#             lib/snap_diff/legacy_shims.rb lib/snap_diff/deprecation.rb \
#             test/legacy
#
# `lib/capybara-screenshot-diff.rb` is NOT deleted: it is the Bundler entry
# for that published gem name and stays, repointed at snap_diff-capybara
# (the deletion edits it the same way it edits snap_diff-capybara.rb).
# A directory rather than a list in this file: there is nothing to keep in
# sync, and the deletion is one `git rm -r`. The canonical gate simulates it
# for real in test/unit/legacy_deletion_test.rb.
#
# `rake test`           -- everything, today's gate.
# `rake test:canonical` -- exactly what must still pass once test/legacy and
#                          the v1 trees are gone. THE 2.1 GATE.
# `rake test:unit`      -- unit-sized tests; test/legacy is unit-sized too
#                          (legacy/ marks lifetime, not kind), so it is in.
LEGACY_SURFACE_TESTS = "test/legacy/**/*_test.rb"

Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.libs << "lib"
  t.test_files = FileList["test/**/*_test.rb"]
end

desc "Run every test that must survive the 2.1 deletion of the v1 surface"
Rake::TestTask.new("test:canonical") do |t|
  t.libs << "test"
  t.libs << "lib"
  t.test_files = FileList["test/**/*_test.rb"].exclude(LEGACY_SURFACE_TESTS)
end
# The canonical gate is the 2.1 suite, and 2.1 requires libvips. `rake test`
# still runs the optional-backend 2.0 suite, where skips are expected without
# libvips; `test:canonical` must not quietly go green with those coverage
# skips.
task "test:canonical" => "test:canonical:require_vips"
task "test:canonical:require_vips" do
  ENV["SNAP_DIFF_REQUIRE_VIPS"] = "1"
end

Rake::TestTask.new("test:unit") do |t|
  t.libs << "test"
  t.libs << "lib"
  t.test_files = FileList["test/unit/**/*_test.rb", LEGACY_SURFACE_TESTS]
end

Rake::TestTask.new("test:integration") do |t|
  t.libs << "test"
  t.libs << "lib"
  t.test_files = FileList["test/integration/**/*_test.rb"]
end

desc "Run all tests with coverage"
task :coverage do
  ENV["COVERAGE"] = "true"
  Rake::Task["test"].invoke
end

desc "Generate sample HTML report. Use bin/rake 'report:sample[embed]' for base64 images"
task "report:sample", [:embed] do |_t, args|
  embed_arg = args[:embed] ? "--embed" : ""
  ruby "scripts/generate_sample_report.rb #{embed_arg}"
end

desc "Remove screenshot diff artifacts (keeps baselines)"
task "snap_diff:clean" do
  patterns = ["**/*.diff.png", "**/*.base.png", "**/*.base.diff.png", "**/*.heatmap.diff.png",
    "**/*.diff.webp", "**/*.base.webp", "**/*.base.diff.webp", "**/*.heatmap.diff.webp",
    "**/snap_diff_report.html", "**/snap_diff_manifest.json"]
  removed = patterns.flat_map { |p| Dir.glob("tmp/#{p}") + Dir.glob("doc/screenshots/#{p}") }.uniq
  removed.each { |f| FileUtils.rm_f(f) }
  puts "Removed #{removed.size} diff artifacts"
end

task "clobber" do
  puts "Cleanup tmp/"
  FileUtils.rm_rf(Dir["./tmp/*"])
end

desc "Benchmark screenshot capture/save, baseline lookup, image comparison and report generation"
task "test:benchmark", [:mode] do |_task, args|
  # `rake test:benchmark` runs the default (fast) suite; `rake
  # 'test:benchmark[deep]'` adds iterations and the slower scenarios. Any
  # other argument is a flag for the script, which prints its usage on error.
  mode = args[:mode].to_s
  flags = mode.empty? ? [] : ["--#{mode}"]
  ruby "scripts/benchmark/run.rb", *flags
end
