# frozen_string_literal: true

require "fileutils"
require "snap_diff/reporters/html"
require "snap_diff/screenshot_assertion"

module SnapDiffBenchmark
  module Scenarios
    # What a failing run pays to tell the user what happened: the terminal
    # failure message with its annotated diff images, and the HTML report
    # written at the end of the run.
    module Reporting
      def self.run(harness, fixtures)
        typical = fixtures[:typical]
        large = fixtures[:large]
        report_dir = File.join(fixtures.dir, "report")
        report_path = File.join(report_dir, "snap_diff_report.html")

        changed_typical = processed(fixtures[:typical_changed], typical)
        changed_block = processed(fixtures[:typical_block_changed], typical)
        changed_large = processed(fixtures[:large_changed], large)
        unchanged = processed(typical, typical)

        assertions = [
          assertion("typical_page", changed_typical),
          assertion("block_change_page", changed_block),
          assertion("large_page", changed_large),
          assertion("unchanged_page", unchanged),
          SnapDiff::ScreenshotAssertion.new("new_page", path: typical)
        ]

        harness.measure("Default reporter: changed 800x600 (annotations + message)") do
          SnapDiff::Reporters::Default.new(changed_typical.difference).generate
        end

        harness.measure("Default reporter: changed 2880x1800 (annotations + message)") do
          SnapDiff::Reporters::Default.new(changed_large.difference).generate
        end

        harness.measure("Default reporter: unchanged 800x600 (cleanup only)") do
          SnapDiff::Reporters::Default.new(unchanged.difference).generate
        end

        harness.measure("HTML report: record + finalize, 5 assertions (linked images)") do
          report = SnapDiff::Reporters::HTML.new(output_path: report_path, embed_images: false)
          report.record(assertions)
          report.finalize
        end

        harness.measure("HTML report: record + finalize, 5 assertions (embedded images)") do
          report = SnapDiff::Reporters::HTML.new(output_path: report_path, embed_images: true)
          report.record(assertions)
          report.finalize
        end
      end

      def self.processed(new_image, base_image)
        SnapDiff::Comparison.new(new_image, base_image, {driver: :vips}).processed
      end

      def self.assertion(name, compare)
        SnapDiff::ScreenshotAssertion.new(name).tap { |assertion| assertion.compare = compare }
      end
    end
  end
end
