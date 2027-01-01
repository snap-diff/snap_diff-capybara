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
      # `new_page` has no baseline, so its assertion never compares anything.
      EXPECTED_STATUSES = [:changed, :changed, :changed, :passed, :new].freeze

      def self.run(harness, fixtures)
        typical = fixtures[:typical]
        large = fixtures[:large]
        report_dir = File.join(fixtures.dir, "report")
        report_path = File.join(report_dir, "snap_diff_report.html")

        changed_typical = processed(fixtures[:typical_changed], typical)
        changed_block = processed(fixtures[:typical_block_changed], typical)
        changed_large = processed(fixtures[:large_changed], large)
        unchanged = processed(fixtures[:equal], fixtures[:equal_base])

        assertions = [
          assertion("typical_page", changed_typical),
          assertion("block_change_page", changed_block),
          assertion("large_page", changed_large),
          assertion("unchanged_page", unchanged),
          SnapDiff::ScreenshotAssertion.new("new_page", path: typical)
        ]
        assert_statuses(assertions)

        harness.measure("Default reporter: changed 800x600 (annotations + message)",
          expect: ->(message) { message.is_a?(String) }) do
          SnapDiff::Reporters::Default.new(changed_typical.difference).generate
        end

        harness.measure("Default reporter: changed 2880x1800 (annotations + message)",
          expect: ->(message) { message.is_a?(String) }) do
          SnapDiff::Reporters::Default.new(changed_large.difference).generate
        end

        # Runs before the HTML report on purpose: the cleanup of this
        # no-difference comparison must not delete the annotation images the
        # report links, which is why it has its own equal pair of files.
        harness.measure("Default reporter: unchanged 800x600 (cleanup only)", expect: nil) do
          SnapDiff::Reporters::Default.new(unchanged.difference).generate
        end

        assert_annotations_present([changed_typical, changed_block, changed_large])

        harness.measure("HTML report: record + finalize, 5 assertions (linked images)",
          expect: ->(report) { complete_report?(report) }) do
          report = SnapDiff::Reporters::HTML.new(output_path: report_path, embed_images: false)
          report.record(assertions)
          report.finalize
          report
        end

        harness.measure("HTML report: record + finalize, 5 assertions (embedded images)",
          expect: ->(report) { complete_report?(report) }) do
          report = SnapDiff::Reporters::HTML.new(output_path: report_path, embed_images: true)
          report.record(assertions)
          report.finalize
          report
        end
      end

      def self.processed(new_image, base_image)
        SnapDiff::Comparison.new(new_image, base_image, {driver: :vips}).processed
      end

      def self.assertion(name, compare)
        SnapDiff::ScreenshotAssertion.new(name).tap { |assertion| assertion.compare = compare }
      end

      def self.assert_statuses(assertions)
        statuses = assertions.map(&:status)
        return if statuses == EXPECTED_STATUSES

        raise "report benchmark fixtures changed the scenario: expected #{EXPECTED_STATUSES.inspect}, got #{statuses.inspect}"
      end

      # Every annotation image the report would link has to exist when the
      # report is written, or the HTML numbers would describe a report with
      # images missing.
      def self.assert_annotations_present(comparisons)
        missing = comparisons.flat_map { |compare|
          reporter = compare.reporter
          [reporter.annotated_base_image_path, reporter.annotated_image_path, reporter.heatmap_diff_path]
        }.reject(&:exist?)
        raise "annotation images missing before the HTML report benchmark: #{missing.join(", ")}" if missing.any?
      end

      # A changed entry carries every image the HTML report links; without
      # them a report is a list of names and the measurement is not the
      # report a user gets.
      def self.complete_report?(report)
        changed = report.entries.select { |entry| entry[:status] == "changed" }
        changed.size == 3 &&
          changed.all? { |entry| entry[:original] && entry[:base_diff] && entry[:diff] && entry[:heatmap] } &&
          report.new_count == 1
      end
    end
  end
end
