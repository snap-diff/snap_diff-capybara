# frozen_string_literal: true

require "fileutils"

module SnapDiffBenchmark
  module Scenarios
    # How a baseline is found: where the snapshot paths land, the one-off
    # `git rev-parse` that locates the repository, and the per-screenshot
    # `git show HEAD:<path>` that checks the committed baseline out.
    module BaselineLookup
      # A baseline that is committed in this repository.
      COMMITTED_BASELINE = "test/fixtures/app/doc/screenshots/linux/cuprite/index.png"

      def self.run(harness, fixtures)
        repo = File.expand_path("../../..", __dir__)
        committed_baseline = File.join(repo, COMMITTED_BASELINE)

        # One directory per call: `Vcs.git_root_for` caches its answer per
        # directory, so a reused directory would silently measure the cache.
        iterations = harness.iterations
        warmup = harness.warmup
        roots = Array.new(iterations + warmup) { |index| fixtures.cold_root(index) }
        root_index = 0

        harness.measure("Vcs.git_root_for: uncached lookup for a new directory (git spawn)",
          iterations: iterations, warmup: warmup,
          expect: ->(root) { root.is_a?(String) && File.directory?(root) }) do
          root = roots.fetch(root_index)
          root_index += 1
          SnapDiff::Vcs.git_root_for(root)
        end

        unless File.exist?(committed_baseline)
          raise "#{COMMITTED_BASELINE} is not in this checkout: the baseline lookup benchmark needs a committed baseline"
        end

        manager = SnapDiff::SnapManager.new(repo)
        checkout_path = Pathname.new(File.join(fixtures.dir, "checkout", "baseline.png"))
        FileUtils.mkdir_p(checkout_path.dirname)

        # Absolute path on purpose: `Vcs.checkout_vcs` expands it against
        # the working directory, so a relative path breaks when the harness
        # is run from anywhere but the repository root.
        harness.measure("checkout_file: git show HEAD of a committed baseline",
          expect: true, iterations: iterations, warmup: warmup) do
          manager.checkout_file(committed_baseline, checkout_path)
        end

        harness.measure("SnapManager#path_for: baseline and capture paths, no I/O",
          expect: ->(snap) { snap.path.to_s.end_with?("/docs/screenshots/index.png") }) do
          manager.path_for("docs/screenshots/index")
        end
      end
    end
  end
end
