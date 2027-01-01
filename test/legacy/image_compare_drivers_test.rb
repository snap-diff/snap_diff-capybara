# frozen_string_literal: true

require "test_helper"
require "minitest/stub_const"
require "snap_diff/drivers/chunky_png_driver"

# LEGACY SURFACE (test/legacy/, see the Rakefile): selecting a driver is
# removed in 2.1 -- chunky_png and the :auto selection die with the driver
# abstraction.
class ImageCompareDriverSelectionTest < ActiveSupport::TestCase
  include DSLStub

  test "#initialize creates instance with chunky_png driver by default" do
    snap = create_snapshot_for(:b, :b, name: "screenshot")
    comparison = SnapDiff::Comparison.new(snap.path, snap.base_path)
    assert_kind_of SnapDiff::Drivers::ChunkyPNGDriver, comparison.driver
  end

  test "#initialize creates instance with explicit chunky_png driver" do
    comparison = make_comparison(:b, driver: :chunky_png)
    assert_kind_of SnapDiff::Drivers::ChunkyPNGDriver, comparison.driver
  end

  test "#initialize with chunky_png driver respects tolerance option" do
    comp = make_comparison(:a, :b, driver: :chunky_png, tolerance: 0.02)
    assert comp.quick_equal?
    assert_not comp.different?
    assert_equal 0.02, comp.driver_options[:tolerance]
  end

  test "#initialize with :auto driver selects vips when available" do
    skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
    comparison = make_comparison(:b, driver: :auto)
    assert_kind_of SnapDiff::Drivers::VipsDriver, comparison.driver
  end

  test "#quick_equal? skips the expensive region scan when pixels differ and no tolerance options are set" do
    comparison = make_comparison(:a, :b, driver: :chunky_png)
    region_scan_calls = 0
    comparison.driver.define_singleton_method(:find_difference_region) do |*args|
      region_scan_calls += 1
      TestDoubles::TestDifference.new(true)
    end

    comparison.quick_equal?

    assert_equal 0, region_scan_calls, "find_difference_region should not run when no tolerance options are configured"
  end

  # config.default_options carries every threshold key on EVERY comparison.
  # The quick path checked key presence, so it never ran for callers whose
  # options hash included the keys, even when all were nil (the chunky_png
  # default, or default_options with no thresholds configured).
  test "#quick_equal? skips the expensive region scan when threshold keys are present but nil" do
    comparison = make_comparison(:a, :b, driver: :chunky_png, tolerance: nil, color_distance_limit: nil,
      shift_distance_limit: nil, area_size_limit: nil)
    region_scan_calls = 0
    comparison.driver.define_singleton_method(:find_difference_region) do |*args|
      region_scan_calls += 1
      TestDoubles::TestDifference.new(true)
    end

    comparison.quick_equal?

    assert_equal 0, region_scan_calls, "nil thresholds must still take the quick path"
  end

  # The quick path skips the driver's region scan, so it may not run while
  # anything that changes the verdict from raw pixels is configured. The
  # chunky_png finder honours skip_area; skipping the scan reported a masked
  # difference as unequal and kept StableScreenshoter waiting forever.
  test "#quick_equal? honours skip_area when no threshold options are set" do
    region = SnapDiff::Region.from_edge_coordinates(0, 0, 10_000, 10_000)
    comparison = make_comparison(:a, :b, driver: :chunky_png, skip_area: [region], tolerance: nil)

    assert_predicate comparison, :quick_equal?
  end

  test "#initialize with :auto driver raises error when no drivers available" do

    SnapDiff::Drivers.stub_const(:AVAILABLE_DRIVERS, []) do
      assert_raise(RuntimeError) do
        comparison = make_comparison(:b, driver: :auto)
        assert comparison.quick_equal?
      end
    end
  end
end
