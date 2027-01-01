# frozen_string_literal: true

require "test_helper"

# LEGACY SURFACE (test/legacy/, see the Rakefile): fail_on_difference is
# removed in 2.1. A difference fails; record: :all accepts it instead.
class FailOnDifferenceTest < ActiveSupport::TestCase
  include SnapDiff::Minitest::Assertions

  class SampleMiniTestCase < ActiveSupport::TestCase
    include SnapDiff::Minitest::Assertions

    def _test_sample_screenshot_error
      mock = ::Minitest::Mock.new
      mock.expect(:different?, true)
      mock.expect(:different?, true)
      mock.expect(:different?, true)
      3.times { mock.expect(:difference, TestDoubles::TestDifference.new(true)) }
      mock.expect(:dimensions_changed?, false)
      mock.expect(:base_image_path, Pathname.new("screenshot.base.png"))
      mock.expect(:error_message, "expected error message")

      assertion = SnapDiff::ScreenshotAssertion.new("sample_screenshot")
      assertion.caller = ["my_test.rb:42"]
      assertion.compare = mock
      SnapDiff.session.add_assertion(assertion)

      assert true
    end
  end

  test "does not fail when fail_on_difference is false and screenshots differ" do
    SnapDiff.config.stub(:fail_on_difference, false) do
      test_case = SampleMiniTestCase.new(:_test_sample_screenshot_error)
      without_reporters { test_case.run }
      assert_equal 0, test_case.failures.size
    end
  end

  private

  def without_reporters
    original = SnapDiff::Reporting.mutex.synchronize do
      SnapDiff::Reporting.reporters.dup.tap { SnapDiff::Reporting.reporters.clear }
    end
    yield
  ensure
    SnapDiff::Reporting.mutex.synchronize { SnapDiff::Reporting.reporters.replace(original) } if original
  end
end
