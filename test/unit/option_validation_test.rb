# frozen_string_literal: true

require "test_helper"

# NO SILENT NO-OPS (ADR-010).
#
# The per-screenshot options hash was frozen but never validated, so any key
# the gem does not read -- a typo, a v1 option that no longer exists, an
# option meant for a different gem -- configured nothing and said nothing.
# A tolerance you believe is set and is not is worse than no tolerance at
# all: the suite stays green and stops testing.
#
# 2.0 warned once per unknown key; 2.1 raises ArgumentError. Guarded at
# SnapDiff::Comparison, the one funnel EVERY option hash reaches -- the DSL
# (screenshot -> ScreenshotMatcher -> Comparison) and the file-to-file
# SnapDiff.compare both end up there, so a second entry point cannot be
# added past this check by accident.
class OptionValidationTest < ActiveSupport::TestCase
  PROJECT_ROOT = File.expand_path("../..", __dir__)
  IMAGE_A = File.join(PROJECT_ROOT, "test/fixtures/images/a.png")
  IMAGE_B = File.join(PROJECT_ROOT, "test/fixtures/images/b.png")
  MISSING = File.join(PROJECT_ROOT, "test/fixtures/images/does-not-exist.png")

  test "an unrecognised option raises, naming the key" do
    error = assert_raises(ArgumentError) do
      SnapDiff.compare(IMAGE_A, IMAGE_B, tolerence: 0.5)
    end

    assert_match(/tolerence/, error.message)
    assert_match(/unknown/i, error.message)
    assert_match(/docs\/configuration\.md/, error.message)
  end

  test "each unrecognised key is named" do
    error = assert_raises(ArgumentError) do
      SnapDiff.compare(IMAGE_A, IMAGE_B, tolerence: 0.5, colour_distance_limit: 3)
    end

    assert_match(/tolerence/, error.message)
    assert_match(/colour_distance_limit/, error.message)
  end

  # The v1 option people most often still have in a setup file. It is not a
  # "typo" at all -- it was real once -- which is exactly why an unknown-key
  # check has to cover the general case rather than a blocklist.
  test "a per-screenshot option through the DSL funnel is validated too" do
    error = assert_raises(ArgumentError) do
      SnapDiff::Comparison.new(
        IMAGE_A, IMAGE_B,
        SnapDiff.config.default_options.merge(shift_distance_limits: 3)
      )
    end

    assert_match(/shift_distance_limits/, error.message)
  end

  # The half that decides whether anyone will listen: config.default_options
  # merges a dozen keys into EVERY comparison, and the matcher adds more on
  # its way through. If any of those tripped the check, raising would be
  # unconditional and every user would be broken at once.
  test "a fully-specified real comparison raises nothing" do
    comparison = SnapDiff::Comparison.new(
      IMAGE_A, IMAGE_B,
      SnapDiff.config.default_options.merge(
        tolerance: 0.01,
        color_distance_limit: 8,
        area_size_limit: 100,
        perceptual_threshold: 2,
        median_filter_window_size: 3,
        skip_area: nil,
        crop: nil,
        delayed: false,
        screenshot_format: "png",
        capybara_screenshot_options: {}
      )
    )

    assert comparison
  end

  # A removed option is reported even when the files are missing: the option
  # check runs before ensure_files_exist!, so a bad option is not hidden
  # behind a file error.
  test "a removed option is reported before a missing file" do
    error = assert_raises(ArgumentError) do
      SnapDiff::Comparison.new(MISSING, MISSING, shift_distance_limit: 5)
    end

    assert_match(/shift_distance_limit/, error.message)
    refute_match(/no (original|new) screenshot/i, error.message)
  end

  test "an unknown option is reported before a missing file" do
    error = assert_raises(ArgumentError) do
      SnapDiff::Comparison.new(MISSING, MISSING, tolerence: 0.5)
    end

    assert_match(/tolerence/, error.message)
  end

  # `driver: :vips` / `:auto` / nil are accepted and ignored; anything else
  # raises. `driver` therefore has to stay in KNOWN_OPTIONS.
  test "driver values that name the surviving backend are not unknown options" do
    assert SnapDiff::Comparison.new(IMAGE_A, IMAGE_B, driver: :vips)
    assert SnapDiff::Comparison.new(IMAGE_A, IMAGE_B, driver: :auto)
    assert SnapDiff::Comparison.new(IMAGE_A, IMAGE_B, driver: nil)
  end

  test "a driver value that is not vips, auto or nil raises" do
    assert_raises(ArgumentError) { SnapDiff::Comparison.new(IMAGE_A, IMAGE_B, driver: :chunky_png) }
    assert_raises(ArgumentError) { SnapDiff::Comparison.new(IMAGE_A, IMAGE_B, driver: :custom_driver) }
  end
end
