# frozen_string_literal: true

require "test_helper"
require "snap_diff"
require "snap_diff/screenshot_assertion"

# LEGACY SURFACE (test/legacy/, see the Rakefile): the per-screenshot
# `shift_distance_limit` and `driver:` options are removed in 2.1 along with
# the chunky_png driver and the driver abstraction.
class DSLRemovedOptionsTest < ActiveSupport::TestCase
  include SnapDiff::DSL
  include DSLStub

  def before_setup
    @original_root = SnapDiff.config.root
    @new_root = Dir.mktmpdir
    SnapDiff.config.root = Pathname.new(@new_root)
    super
  end

  def after_teardown
    super
    SnapDiff.config.root = @original_root
    FileUtils.remove_entry(@new_root) if @new_root
  end

  test "#assert_image_not_changed includes shift distance in error message when specified" do
    message = assert_image_not_changed(
      ["my_test.rb:42"],
      "name",
      make_comparison(:a, :c, destination: "screenshot.png", shift_distance_limit: 1, driver: :chunky_png)
    )
    value = (RUBY_VERSION >= "2.4") ? 5.0 : 5
    assert_equal <<~MSG.chomp, message
      Screenshot does not match for 'name': the change spans 629 of 6400 px (9.83% of the 80x80 image)
        changed region: [11,3,48,20] (left,top,right,bottom edges)
        max color distance: #{value}
        max shift distance: 15 px
        judged against: shift_distance_limit 1
        baseline:           doc/screenshots/screenshot.base.png
        actual:             doc/screenshots/screenshot.png
        baseline annotated: doc/screenshots/screenshot.base.diff.png
        actual annotated:   doc/screenshots/screenshot.diff.png
      my_test.rb:42
    MSG
  end

  # ADR-010: the per-screenshot `driver:` key is REMOVED in 2.1, so a user
  # who passes it has to hear about it -- and the DSL is how most of them
  # pass it. The message, once-per-process and silencing contracts are
  # proven in a subprocess by removed_in_2_1_deprecation_test; what THIS
  # example guards is the seam that test cannot reach, because the DSL
  # resolves `:driver` to a driver instance before Comparison ever sees the
  # hash. Asserting the routing, not the output: SnapDiff::Removal is
  # suppressed suite-wide (test_helper) and cannot be un-suppressed.
  test "#capture_screenshot routes a user's driver: option to the removal channel" do
    assert_includes removal_subjects_for(driver: :vips), :driver_setting
  end

  test "#capture_screenshot does not announce the driver removal when the user did not ask for one" do
    assert_not_includes removal_subjects_for, :driver_setting
  end

  private

  # Every removal subject the channel is asked to announce while the DSL
  # captures one screenshot with +options+.
  def removal_subjects_for(**options)
    subjects = []
    recorder = ->(subject, _message) { subjects << subject }

    SnapDiff::Vcs.stub(:checkout_vcs, true) do
      SnapDiff::Removal.stub(:warn_once, recorder) do
        # :c, like the other capture examples -- ScreenshoterStub copies the
        # like-named fixture, so the name has to be one that exists.
        capture_screenshot(:c, **options)
      end
    end

    subjects
  end

  # Pins the user-facing error-message shape produced by #validate.
  def assert_image_not_changed(backtrace, name, comparison)
    assertion = SnapDiff::ScreenshotAssertion.new(name)
    assertion.caller = backtrace
    assertion.compare = comparison
    assertion.validate
  end
end
