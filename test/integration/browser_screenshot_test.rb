# frozen_string_literal: true

require "system_test_case"

class BrowserScreenshotTest < SystemTestCase
  def self.pristine_index_baseline
    @pristine_index_baseline ||= begin
      path = File.expand_path(
        "../fixtures/app/doc/screenshots/#{SnapDiff::Os.name}/#{Capybara.javascript_driver}/index.png", __dir__
      )
      raise "Missing committed index baseline for browser screenshot tests: #{path}" unless File.file?(path)

      File.binread(path)
    end
  end

  setup do
    File.binwrite(SnapDiff::SnapManager.path_for("index").path, self.class.pristine_index_baseline)

    SnapDiff.config.blur_active_element = true
    @original_tolerance = SnapDiff.config.tolerance
    # Was branched on the driver (0.035 vips / 0.13 chunky_png); 2.1 left
    # one backend, so only the vips figure survives.
    SnapDiff.config.tolerance = 0.035
  end

  teardown do
    SnapDiff.config.blur_active_element = nil
    SnapDiff.config.tolerance = @original_tolerance
  end

  # Every screenshot is verified by the gem's own teardown check (super), as
  # in any app using it, so a test needs no explicit assertion to fail on a
  # difference. Only afterwards are the captures rolled back to the committed
  # baselines, unless the run keeps them for debugging. A recording run
  # fails on nothing: it keeps every capture as the new baseline.
  def before_teardown
    assertions = SnapDiff.session.assertions.dup
    SnapDiff.reset if ENV["RECORD_SCREENSHOTS"]
    super
  ensure
    assertions&.each(&method(:rollback_comparison_runtime_files)) unless persist_comparisons?
  end

  def test_screenshot_without_changes
    visit "/"
    assert_matches_screenshot "index"
  end

  def test_screenshot_with_changes
    if ENV["RECORD_SCREENSHOTS"]
      skip "we record screenshots only in"
    end
    visit "/"

    fill_in "First Field:", with: "Some changes in the field"
    find_field("First Field:", with: "Some changes in the field")

    assert_matches_screenshot("index", tolerance: 0)

    assert_screenshot_error_for("index")
  end

  def test_window_size_should_resize_browser_window_in_setup
    assert_equal SCREEN_SIZE, window_size
  end

  def test_screenshot_with_hide_caret_enabled
    SnapDiff.config.hide_caret = true
    visit "/"

    fill_in "First Field:", with: "Test Input With Hide Caret"

    assert_matches_screenshot("index-hide_caret-enabled")
  ensure
    SnapDiff.config.hide_caret = nil
  end

  def test_screenshot_with_hide_caret_disabled
    SnapDiff.config.hide_caret = false

    visit "/"
    fill_in "First Field:", with: "Test Input Without Hide Caret"

    # Hide caret is flaky issue, let's give more tries to take stable screenshot
    assert_matches_screenshot "index-hide_caret-disabled", wait: Capybara.default_max_wait_time * 5
  ensure
    SnapDiff.config.hide_caret = nil
  end

  def test_screenshot_with_blur_active_element_enabled
    SnapDiff.config.blur_active_element = true
    visit "/"
    fill_in "First Field:", with: "Test Input With Hide Caret"
    # After fill_in, which may click on some drivers.
    execute_script("window.clicks = 0; document.getElementById('first-field').addEventListener('click', () => window.clicks++)")

    assert_matches_screenshot "index-blur_active_element-enabled"

    assert_equal "first-field", evaluate_script("document.activeElement.id"), "focus is given back after the screenshot"
    assert_equal 0, evaluate_script("window.clicks"), "giving focus back must not click the input"
  ensure
    SnapDiff.config.blur_active_element = nil
  end

  def test_screenshot_with_blur_active_element_disabled
    SnapDiff.config.blur_active_element = false
    visit "/"
    fill_in "First Field:", with: "Test Input Without Hide Caret"

    assert_matches_screenshot "index-blur_active_element-disabled"
  ensure
    SnapDiff.config.blur_active_element = nil
  end

  def test_screenshot_selected_element
    visit "/"

    assert_matches_screenshot "cropped_screenshot", crop: [0, 100, 100, 200]
  end

  test "skip_area accepts passing multiple coordinates as one array" do
    if ENV["RECORD_SCREENSHOTS"]
      skip "we record screenshots only in"
    end

    visit "/"
    fill_in "First Field:", with: "Changed"
    fill_in "Second Field:", with: "Changed"

    assert_matches_screenshot("index", skip_area: [8, 100, 218, 140, 8, 140, 218, 180])
  end

  test "compare crops only when other part is not working" do
    visit "/index-without-img.html"

    assert_matches_screenshot("index-without-img-cropped", crop: "form", color_distance_limit: 40)
  end

  test "crop accepts css selector" do
    visit "/index-without-img.html"

    if ENV["RECORD_SCREENSHOTS"]
      skip "we record screenshots only in"
    end

    assert_matches_screenshot("index-without-img-crop-by-selector", crop: "form")
  end

  test "skip_area accepts css selector" do
    visit "/"

    assert_matches_screenshot("index_with_skip_area_as_array_of_css", skip_area: ["form"])
    assert_matches_screenshot("index_with_skip_area_as_array_of_css_and_p", skip_area: [[90, 950, 180, 1000], "form"])
  end

  test "skip_area accepts css selector and ignores changes" do
    if ENV["RECORD_SCREENSHOTS"]
      skip "we record screenshots only in"
    end

    visit "/"

    fill_in "First Field:", with: "Changed"
    fill_in "Second Field:", with: "Changed"

    assert_matches_screenshot("index", skip_area: "form")
  end

  test "cropped screenshot" do
    visit "/index.html"

    assert_matches_screenshot("index-cropped", skip_area: "#first-field", crop: "form")
  end

  test "skip_area converts coordinates to be relative to cropped region" do
    if ENV["RECORD_SCREENSHOTS"]
      skip "we record screenshots only in"
    end

    visit "/index.html"
    fill_in "First Field:", with: "New Change"
    fill_in "Second Field:", with: "New Change"

    assert_matches_screenshot("index-cropped", skip_area: "#first-field", crop: "form", tolerance: 0.001)

    assert_screenshot_error_for("index-cropped")
  end

  test "skip_area by css selectors" do
    if ENV["RECORD_SCREENSHOTS"]
      skip "we record screenshots only in"
    end

    visit "/"
    fill_in "First Field:", with: "Test Input With Hide Caret"

    assert_matches_screenshot("index", skip_area: "form")
  end

  test "crop and skip_area by css selectors" do
    if ENV["RECORD_SCREENSHOTS"]
      skip "we record screenshots only in"
    end

    visit "/index-without-img.html"
    fill_in "First Field:", with: "Test Input With Hide Caret"

    assert_matches_screenshot("index-without-img-crop-with-skip-area", skip_area: "input", crop: "form")
  end

  test "bounds_for_css for multiple elements returns all areas" do
    visit "/"

    label_bounds = SnapDiff::BrowserHelpers.bounds_for_css("label")

    assert_equal 2, label_bounds.size
  end

  # A REAL browser session on purpose (issue #272). Every other test of this
  # code path stubs the browser, and a stub answers instantly whether or not
  # the selector matches -- which is exactly why a 5-second wait per
  # unmatched `skip_area` selector went unnoticed for years. `skip_area` is a
  # mask: a selector that matches nothing has nothing to mask, and that
  # answer is available immediately.
  test "bounds_for_css does not wait for selectors that match nothing" do
    visit "/"

    # Budget: TWO unmatched selectors, so an implicit wait costs 2x this and
    # the real work costs milliseconds. Derived from the live setting rather
    # than hardcoded, so lowering the suite's wait cannot quietly turn the
    # assertion into one that passes while broken.
    budget = page.config.default_max_wait_time

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    SnapDiff::BrowserHelpers.bounds_for_css("picture", "video")
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_operator elapsed, :<, budget,
      "two unmatched skip_area selectors took #{elapsed.round(2)}s -- Capybara's implicit wait is back"

    # ... and a selector that DOES match still resolves.
    assert_equal 1, SnapDiff::BrowserHelpers.bounds_for_css("img").size
  end

  # The other half of the #272 trade, against a REAL browser (#277b). The
  # implicit wait was accidentally giving late-loading elements time to
  # appear; without it an unmatched selector yields an empty mask and says
  # nothing. Per screenshot the gem cannot tell a typo from a legitimately
  # image-less page -- but across a whole run it can, and this is the seam
  # where the answer is known per selector.
  test "resolving selectors feeds the run-level never-matched tally" do
    visit "/"

    SnapDiff::BrowserHelpers.bounds_for_css("img", "picture")

    summary = SnapDiff::Reporting.never_matched_selectors_summary

    assert_includes summary, "picture"
    refute_includes summary, "img", "a selector that matched was accused of never matching"
  end

  test "rect_for for multiple elements returns first visible element" do
    visit "/index.html"

    label_bound = rect_for("label")

    assert_equal 4, label_bound.size
  end

  test "animated example" do
    optional_test

    visit "/index-with-anim.html"

    assert_raises SnapDiff::UnstableImage, "Could not get stable screenshot within 0.5s:" do
      # We need to run several times,
      # because quick_equal could produce incorrect result,
      # because of the same size screenshots
      10.times do
        assert_matches_screenshot "index-with-anim", stability_time_limit: 0.33, wait: 0.5, tolerance: nil
      end
    end
  ensure
    SnapDiff::SnapManager.snapshot("index-with-anim").delete!
  end

  # #271, on a real browser rendering a really unstable page.
  #
  # A live ticker in a fixed box is the shape users actually hit -- a clock,
  # a counter, a spinner -- and it is the shape `skip_area` can fix. The
  # message has to (a) name the region, and (b) hand over a command that
  # WORKS, which is the half this project has got wrong before: it shipped
  # `RECORD_SCREENSHOTS=1` in its own error message for years while nothing
  # read it. So this test does not check the prose; it follows the advice.
  test "a page that never settles is told WHERE it kept changing, and the suggested skip_area works" do
    visit "/index-with-ticker.html"

    error = assert_raises SnapDiff::UnstableImage do
      assert_matches_screenshot "index-with-ticker", stability_time_limit: 0.1, wait: 1.2, tolerance: nil
    end

    puts "\n--- #271 stability failure message ---\n#{error.message}\n---\n" if ENV["DEBUG"]

    assert_match(/Could not get stable screenshot for 'index-with-ticker' within 1.2s \(\d+ attempts\)/, error.message)
    assert_match(/The page kept changing in 1 area/, error.message)
    assert_match(/left,top,right,bottom edges/, error.message)
    assert_match(/Always the same area/, error.message)

    suggested = error.message[/skip_area: (\[[\d,]+\])/, 1]
    assert suggested, "the message must suggest a mask built from the measured region:\n#{error.message}"

    # THE round trip: the coordinates the message printed, pasted back in,
    # make the same page stable. Nothing here is derived from the fixture's
    # CSS -- only from what the failing run measured.
    assert_matches_screenshot "index-with-ticker",
      stability_time_limit: 0.1, wait: 1.2, tolerance: nil,
      skip_area: JSON.parse(suggested)
  ensure
    SnapDiff::SnapManager.snapshot("index-with-ticker").delete!
  end

  def test_await_all_images_are_loaded
    visit "/index.html"
    assert_raises ::Minitest::Assertion do
      SnapDiff::BrowserHelpers.stub(:pending_image_to_load, "http://127.0.0.1:62815/image.png") do
        assert_matches_screenshot :index
      end
    end
  end

  private

  def rect_for(css_selector)
    SnapDiff::BrowserHelpers.all_visible_regions_for(css_selector).first
  end

  def window_size
    if page.driver.respond_to?(:window_size)
      return page.driver.window_size(page.driver.current_window_handle)
    end

    page.driver.browser.manage.window.size.to_a
  end

  # For a difference the test provokes on purpose: asserts it, then rolls it
  # back and takes it out of the session, so the teardown check doesn't fail
  # the test for it.
  def assert_screenshot_error_for(screenshot_name)
    assertions = SnapDiff.session.failed_assertions

    if assertions&.length != 1
      details = SnapDiff.session.assertions.map { |a|
        [a.name, a.status, a.record_mode, a.validated?, a.compare&.difference&.different?]
      }
      flunk "expecting to have just one difference; assertions=#{details.inspect}"
    end
    assert_equal screenshot_name, assertions[0].name, "#{screenshot_name} screenshot should have difference for changed page"

    rollback_comparison_runtime_files(assertions[0]) unless persist_comparisons?
    SnapDiff.session.assertions.delete(assertions[0])
  end
end
