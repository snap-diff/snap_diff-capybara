# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class ScreenshoterTest < ActiveSupport::TestCase
  include SnapDiff::DSL
  include DSLStub

  test "#take_screenshot without wait skips image loading" do
    screenshoter = SnapDiff::Screenshoter.new({wait: nil}, default_comparison_options)

    mock = ::Minitest::Mock.new
    mock.expect(:save_screenshot, true) { |path| path.include?("01_a.png") }

    SnapDiff::BrowserHelpers.stub(:session, mock) do
      screenshoter.stub(:process_screenshot, true) do
        screenshoter.take_screenshot(Pathname.new("tmp/01_a.png"))
      end
    end

    assert mock.verify
  end

  # A click would move the pointer onto the input, so it renders hovered in
  # every later screenshot, and it would fire the page's click handlers.
  test "#take_screenshot gives focus back to the blurred input without clicking it" do
    screenshoter = SnapDiff::Screenshoter.new({wait: nil}, default_comparison_options)
    input = Object.new # no #click: clicking it raises

    session = ::Minitest::Mock.new
    session.expect(:evaluate_script, input, [SnapDiff::BrowserHelpers::FIND_ACTIVE_ELEMENT_SCRIPT])
    session.expect(:save_screenshot, true) { |path| path.include?("01_a.png") }
    session.expect(:execute_script, nil, ["arguments[0].focus()", input])

    SnapDiff.config.stub(:blur_active_element, true) do
      SnapDiff::BrowserHelpers.stub(:session, session) do
        screenshoter.stub(:process_screenshot, true) do
          screenshoter.take_screenshot(Pathname.new("tmp/01_a.png"))
        end
      end
    end

    assert session.verify
  end

  test "#take_screenshot with custom screenshot options" do
    screenshoter = SnapDiff::Screenshoter.new(
      {wait: nil, capybara_screenshot_options: {full: true}},
      default_comparison_options
    )

    mock = ::Minitest::Mock.new
    mock.expect(:save_screenshot, true) { |path, options| path.include?("01_a.png") && options[:full] }

    SnapDiff::BrowserHelpers.stub(:session, mock) do
      screenshoter.stub(:process_screenshot, true) do
        screenshoter.take_screenshot(Pathname.new("tmp/01_a.png"))
      end
    end

    assert mock.verify
  end

  test "#prepare_page_for_screenshot without wait does not raise any error" do
    screenshoter = SnapDiff::Screenshoter.new({wait: nil}, default_comparison_options)

    assert_nil screenshoter.prepare_page_for_screenshot(timeout: nil) # does not raise an error
  end

  test "#resize_if_needed halves a non-square retina screenshot to the expected window size via VipsDriver" do
    skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
    screenshoter = SnapDiff::Screenshoter.new({}, default_comparison_options)
    retina_image = Vips::Image.black(2560, 1600) # 2x window size, non-square

    resized = SnapDiff.config.stub(:window_size, [1280, 1024]) do
      screenshoter.send(:resize_if_needed, retina_image)
    end

    assert_equal [1280, 800], screenshoter.driver.dimension(resized)
  end
end
