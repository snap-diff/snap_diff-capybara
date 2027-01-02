# frozen_string_literal: true

module SnapDiffBenchmark
  module Scenarios
    # What a screenshot assertion spends its time on: deciding whether the
    # captured image differs from the baseline. Measured for a typical
    # 800x600 page and a 2880x1800 retina-sized one.
    #
    # `quick_equal?` is the comparison alone. `different?` is the full path
    # a failing assertion takes: it computes the difference region AND calls
    # the default reporter, which writes the annotated diff, annotated base
    # and heatmap images.
    module Comparison
      VIPS = {}.freeze

      def self.run(harness, fixtures)
        typical_pair(harness, fixtures)
        large_pair(harness, fixtures)
      end

      def self.typical_pair(harness, fixtures)
        typical = fixtures[:typical]
        reencoded = fixtures[:typical_reencoded]
        changed = fixtures[:typical_changed]
        skip_area = SnapDiff::Region.new(*Fixtures::SMALL_SKIP_AREA)

        harness.measure("vips 800x600 identical bytes (fast path)", expect: false) do
          compare(typical, typical).different?
        end

        harness.measure("vips 800x600 identical pixels, re-encoded", expect: false) do
          compare(reencoded, typical).different?
        end

        harness.measure("vips 800x600 small change, quick_equal? (comparison only)", expect: false) do
          compare(changed, typical).quick_equal?
        end

        harness.measure("vips 800x600 small change, different? (full, annotates)", expect: true) do
          compare(changed, typical).different?
        end

        harness.measure("vips 800x600 small change masked by skip_area", expect: false) do
          compare(changed, typical, skip_area: [skip_area]).different?
        end

        harness.measure("vips 800x600 ~30% change, different?", expect: true) do
          compare(fixtures[:typical_block_changed], typical).different?
        end

        # The 8x8 change is inside the area and color limits, so the
        # comparison must tolerate it and report no difference.
        harness.measure("vips 800x600 small change within tolerance options (tolerated)", expect: false) do
          compare(changed, typical, color_distance_limit: 16, tolerance: 0.01, area_size_limit: 5).different?
        end

        harness.measure("vips 800x600 dimensions changed", expect: true) do
          compare(fixtures[:typical_resized], typical).different?
        end
      end

      def self.large_pair(harness, fixtures)
        large = fixtures[:large]
        reencoded = fixtures[:large_reencoded]
        changed = fixtures[:large_changed]
        skip_area = SnapDiff::Region.new(*Fixtures::LARGE_SKIP_AREA)

        harness.measure("vips 2880x1800 identical bytes (fast path)", expect: false) do
          compare(large, large).different?
        end

        harness.measure("vips 2880x1800 identical pixels, re-encoded", expect: false) do
          compare(reencoded, large).different?
        end

        harness.measure("vips 2880x1800 small change, quick_equal? (comparison only)", expect: false) do
          compare(changed, large).quick_equal?
        end

        harness.measure("vips 2880x1800 small change, different? (full, annotates)", expect: true) do
          compare(changed, large).different?
        end

        harness.measure("vips 2880x1800 small change masked by skip_area", expect: false) do
          compare(changed, large, skip_area: [skip_area]).different?
        end
      end

      def self.compare(new_image, base_image, options = {})
        SnapDiff::Comparison.new(new_image, base_image, VIPS.merge(options))
      end
    end
  end
end
