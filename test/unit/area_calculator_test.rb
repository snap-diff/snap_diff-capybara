# frozen_string_literal: true

require "test_helper"
require "snap_diff/area_calculator"

class AreaCalculatorTest < ActiveSupport::TestCase
  class CalculateSkipAreaTest < self
    test "#calculate_skip_area returns empty array when no skip areas overlap with crop area" do
      skip_area = [[0, 0, 100, 100], [200, 200, 100, 100]]
      crop_area = [100, 100, 100, 100]
      calculator = SnapDiff::AreaCalculator.new(crop_area, skip_area)

      result = calculator.calculate_skip_area

      assert_empty result
    end

    test "#calculate_skip_area returns intersecting regions when skip areas overlap with crop area" do
      skip_area = [SnapDiff::Region.new(50, 50, 150, 150)]
      crop_area = SnapDiff::Region.new(0, 0, 200, 200)
      calculator = SnapDiff::AreaCalculator.new(crop_area, skip_area)

      result = calculator.calculate_skip_area

      assert_equal [SnapDiff::Region.new(50, 50, 150, 150)], result
    end
  end

  class InitializationTest < self
    test "#initialize handles Region objects for skip areas correctly" do
      skip_area = [SnapDiff::Region.new(0, 0, 100, 100)]
      crop_area = SnapDiff::Region.new(0, 0, 200, 200)

      calculator = SnapDiff::AreaCalculator.new(crop_area, skip_area)

      assert_equal [SnapDiff::Region.new(0, 0, 100, 100)], calculator.calculate_skip_area
    end

    test "#initialize converts array coordinates to Region objects" do
      skip_area = [[0, 0, 100, 100]]
      crop_area = [0, 0, 200, 200]

      calculator = SnapDiff::AreaCalculator.new(crop_area, skip_area)
      result = calculator.calculate_skip_area

      assert_equal 1, result.size
      assert_kind_of SnapDiff::Region, result.first
      assert_equal [0, 0, 100, 100],
        [result.first.left, result.first.top, result.first.right, result.first.bottom]
    end
  end

  class EdgeCaseTest < self
    test "#calculate_skip_area returns empty array when skip_areas is empty" do
      calculator = SnapDiff::AreaCalculator.new([0, 0, 100, 100], [])

      result = calculator.calculate_skip_area

      assert_empty result
    end

    test "#calculate_skip_area returns nil when skip_areas is not provided (nil)" do
      calculator = SnapDiff::AreaCalculator.new([0, 0, 100, 100], nil)

      result = calculator.calculate_skip_area

      assert_nil result
    end

    test "#calculate_crop raises a clear error when the crop selector matches nothing" do
      calculator = SnapDiff::AreaCalculator.new("#missing-crop", nil)

      SnapDiff::BrowserHelpers.stub(:bounds_for_css, []) do
        error = assert_raises(SnapDiff::Error) { calculator.calculate_crop }

        assert_match(/"#missing-crop"/, error.message)
        assert_match(/matched no visible element/, error.message)
      end
    end

    test "#calculate_crop keeps the selector after an unmatched lookup so a retry still applies it" do
      calculator = SnapDiff::AreaCalculator.new("#late-crop", nil)
      attempts = 0
      lookup = lambda do |_selector|
        attempts += 1
        (attempts == 1) ? [] : [[0, 0, 100, 100]]
      end

      SnapDiff::BrowserHelpers.stub(:bounds_for_css, lookup) do
        assert_raises(SnapDiff::Error) { calculator.calculate_crop }
        region = calculator.calculate_crop

        assert_kind_of SnapDiff::Region, region
        assert_equal [0, 0, 100, 100], region.to_edge_coordinates
      end
      assert_equal 2, attempts
    end
  end
end
