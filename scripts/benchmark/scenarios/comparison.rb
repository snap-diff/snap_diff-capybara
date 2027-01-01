# frozen_string_literal: true

module SnapDiffBenchmark
  module Scenarios
    # What a screenshot assertion spends its time on: deciding whether the
    # captured image differs from the baseline. Measured for a typical
    # 800x600 page and a 2880x1800 retina-sized one.
    #
    # `quick_equal?` is the fast reject path (no annotation images).
    # `different?` is the full path a failing assertion takes, which also
    # writes the annotated diff, base-diff and heatmap images.
    module Comparison
      VIPS = {driver: :vips}.freeze

      def self.run(harness, fixtures)
        typical_pair(harness, fixtures)
        large_pair(harness, fixtures)
        chunky_png_pair(harness, fixtures)
      end

      def self.typical_pair(harness, fixtures)
        typical = fixtures[:typical]
        reencoded = fixtures[:typical_reencoded]
        changed = fixtures[:typical_changed]
        skip_area = SnapDiff::Region.new(*Fixtures::SMALL_SKIP_AREA)

        harness.measure("vips 800x600 identical bytes (fast path)") do
          compare(typical, typical).different?
        end

        harness.measure("vips 800x600 identical pixels, re-encoded") do
          compare(reencoded, typical).different?
        end

        harness.measure("vips 800x600 small change, quick_equal? (no annotation)") do
          compare(changed, typical).quick_equal?
        end

        harness.measure("vips 800x600 small change, different? (full, annotates)") do
          compare(changed, typical).different?
        end

        harness.measure("vips 800x600 small change masked by skip_area") do
          compare(changed, typical, skip_area: [skip_area]).different?
        end

        harness.measure("vips 800x600 ~30% change, different?") do
          compare(fixtures[:typical_block_changed], typical).different?
        end

        harness.measure("vips 800x600 small change with tolerance options") do
          compare(changed, typical, color_distance_limit: 16, tolerance: 0.01, area_size_limit: 5).different?
        end

        harness.measure("vips 800x600 dimensions changed") do
          compare(fixtures[:typical_resized], typical).different?
        end
      end

      def self.large_pair(harness, fixtures)
        large = fixtures[:large]
        reencoded = fixtures[:large_reencoded]
        changed = fixtures[:large_changed]
        skip_area = SnapDiff::Region.new(*Fixtures::LARGE_SKIP_AREA)

        harness.measure("vips 2880x1800 identical bytes (fast path)") do
          compare(large, large).different?
        end

        harness.measure("vips 2880x1800 identical pixels, re-encoded") do
          compare(reencoded, large).different?
        end

        harness.measure("vips 2880x1800 small change, different? (full, annotates)") do
          compare(changed, large).different?
        end

        harness.measure("vips 2880x1800 small change masked by skip_area") do
          compare(changed, large, skip_area: [skip_area]).different?
        end
      end

      # chunky_png is the pure-Ruby driver, removed in 2.1. Measured while it
      # is still here: the numbers are the cost of the comparison loop itself
      # with no native library in front of it.
      def self.chunky_png_pair(harness, fixtures)
        return unless SnapDiff::Drivers::AVAILABLE_DRIVERS.include?(:chunky_png)

        chunky = {driver: :chunky_png}
        small_new, small_base = fixtures.small_pair

        harness.measure("chunky_png 80x80 images a vs b") do
          SnapDiff::Comparison.new(small_new, small_base, chunky).different?
        end

        harness.measure("chunky_png 800x600 small change, different?") do
          SnapDiff::Comparison.new(fixtures[:typical_changed], fixtures[:typical], chunky).different?
        end

        return unless harness.deep?

        harness.measure("chunky_png 2880x1800 identical pixels, re-encoded", iterations: 2, warmup: 1) do
          SnapDiff::Comparison.new(fixtures[:large_reencoded], fixtures[:large], chunky).different?
        end

        harness.measure("chunky_png 2880x1800 small change, different?", iterations: 1, warmup: 0) do
          SnapDiff::Comparison.new(fixtures[:large_changed], fixtures[:large], chunky).different?
        end
      end

      def self.compare(new_image, base_image, options = {})
        SnapDiff::Comparison.new(new_image, base_image, VIPS.merge(options))
      end
    end
  end
end
