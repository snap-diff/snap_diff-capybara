# frozen_string_literal: true

require "test_helper"

# LEGACY SURFACE (test/legacy/, see the Rakefile): the detected-drivers list
# is part of the driver abstraction 2.1 removes.
class DiffDriversTest < ActiveSupport::TestCase
  test "detects available diff drivers" do
    # NOTE for tests we are loading both drivers, so we expect that all of them are available
    expected_drivers = defined?(Vips) ? %i[vips chunky_png] : %i[chunky_png]

    assert_equal expected_drivers, SnapDiff::Drivers::AVAILABLE_DRIVERS
  end
end
