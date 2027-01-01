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
        cold_index = 0

        harness.measure("Vcs.git_root_for: first lookup in a process (git spawn)") do
          SnapDiff::Vcs.git_root_for(fixtures.cold_root(cold_index % Fixtures::COLD_ROOTS))
          cold_index += 1
        end

        unless File.exist?(File.join(repo, COMMITTED_BASELINE))
          raise "#{COMMITTED_BASELINE} is not in this checkout: the baseline lookup benchmark needs a committed baseline"
        end

        manager = SnapDiff::SnapManager.new(repo)
        checkout_path = Pathname.new(File.join(fixtures.dir, "checkout", "baseline.png"))
        FileUtils.mkdir_p(checkout_path.dirname)

        harness.measure("checkout_file: git show HEAD of a committed baseline") do
          raise "baseline checkout failed" unless manager.checkout_file(COMMITTED_BASELINE, checkout_path)
        end

        harness.measure("SnapManager#path_for: baseline and capture paths, no I/O") do
          manager.path_for("docs/screenshots/index")
        end
      end
    end
  end
end
