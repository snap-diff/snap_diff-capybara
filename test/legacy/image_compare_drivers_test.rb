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

  test "#initialize with :auto driver raises error when no drivers available" do
    SnapDiff::Drivers.stub_const(:AVAILABLE_DRIVERS, []) do
      assert_raise(RuntimeError) do
        comparison = make_comparison(:b, driver: :auto)
        assert comparison.quick_equal?
      end
    end
  end
end
