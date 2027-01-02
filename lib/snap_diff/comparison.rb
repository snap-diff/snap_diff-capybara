# frozen_string_literal: true

require "pathname"
require "fileutils"

require "snap_diff/comparison_result"
# SnapDiff.reject_removed_options! lives there; required directly so this
# unit keeps working when it is loaded ahead of the entry point.
require "snap_diff/compat"
require "snap_diff/drivers/vips_driver"
require "snap_diff/image_preprocessor"
require "snap_diff/reporters/default"

module SnapDiff
  # Handles comparison of two images with a focus on performance and accuracy.
  #
  # This class implements a multi-layered optimization strategy for image comparison:
  #
  # 1. Early File-based Checks (Fastest):
  #    - Verifies both images exist (raises ArgumentError if not)
  #    - Compares file sizes (different sizes → different images)
  #    - Performs byte-by-byte comparison for identical files (exact match)
  #
  # 2. Quick Comparison (Fast):
  #    - Compares image dimensions (different dimensions → different images)
  #    - Performs pixel-by-pixel comparison if dimensions match
  #
  # 3. Detailed Analysis (Slower):
  #    - Only performed if quick comparison finds differences
  #    - Handles anti-aliasing, color tolerance, and shift detection
  #    - Respects skip_area and other comparison parameters
  #
  # This layered approach ensures optimal performance by:
  # - Using the fastest possible method for early rejection
  # - Only performing expensive operations when absolutely necessary
  # - Maintaining high accuracy for complex comparisons
  class Comparison
    # Holds the two images (and their paths/options/driver) being compared
    # (ADR-008 step 5: ex-Capybara::Screenshot::Diff::Comparison struct).
    Images = Struct.new(:new_image, :base_image, :options, :driver, :new_image_path, :base_image_path) do
      def skip_area
        options[:skip_area]
      end
    end

    TOLERABLE_OPTIONS = [:tolerance, :color_distance_limit, :area_size_limit].freeze

    # Everything that can make two pixel-different images compare equal.
    # The quick path skips driver analysis, so it is off-limits while any of
    # these is configured: a skip_area mask or perceptual threshold changes
    # the verdict just as much as a tolerance does.
    QUICK_PATH_BLOCKING_OPTIONS = (TOLERABLE_OPTIONS + [:skip_area, :perceptual_threshold]).freeze

    # The documented libvips tolerance default: 0.1% of the pixels may
    # differ (docs/configuration.md). libvips is the only backend since 2.1,
    # so it is applied to the FINAL options in #initialize for every
    # comparison that arrives without one. nil means nobody set one;
    # `tolerance: 0` is how a caller asks for a pixel-perfect comparison.
    VIPS_DEFAULT_TOLERANCE = 0.001

    # Every key anything downstream of here actually reads -- capture
    # options included, because ScreenshotMatcher hands the same hash to the
    # screenshoter and only carves :crop / :stability_time_limit / :wait out
    # of the copy it passes on.
    #
    # Written out rather than derived from Config#default_options: that hash
    # is what the gem merges in, so deriving from it would make the check
    # agree with itself and validate nothing about the keys a USER adds.
    #
    # 2.1 RAISES on anything outside this list (2.0 warned): a typo such as
    # `tolerence:` must not buy a green suite that compared nothing.
    # `driver` stays here because :vips / :auto / nil are accepted and
    # ignored; SnapDiff.reject_removed_options! runs first and raises for
    # every other value.
    KNOWN_OPTIONS = %i[
      area_size_limit
      capybara_screenshot_options
      color_distance_limit
      crop
      delayed
      driver
      median_filter_window_size
      perceptual_threshold
      screenshot_format
      skip_area
      stability_time_limit
      tolerance
      wait
    ].freeze

    attr_reader :driver, :driver_options
    attr_reader :image_path, :base_image_path
    attr_reader :difference, :error_message

    def initialize(image_path, base_image_path, options = {})
      @image_path = Pathname.new(image_path)
      @base_image_path = Pathname.new(base_image_path)

      # BEFORE ensure_files_exist!: an options error must be reported as an
      # options error, even when the files are missing too.
      SnapDiff.reject_removed_options!(options)
      # THE no-silent-no-op check (ADR-010). Every option hash in the gem
      # reaches this constructor, so a key nothing reads is caught here
      # whichever entry point produced it. Frozen-but-unvalidated is how a
      # misspelt `tolerence:` bought a green suite that compared nothing.
      reject_unknown_options!(options)

      ensure_files_exist!

      @driver_options = options.freeze
      # One backend since 2.1, constructed rather than looked up: the driver
      # is stateless, so nothing is gained by threading one instance through
      # the options hash the way the registry used to.
      @driver = Drivers::VipsDriver.new
      @driver_options = with_default_tolerance(@driver_options)
      # Values, not key presence: config.default_options carries every
      # threshold key on EVERY comparison, nil unless configured (a vips
      # backend gets the 0.001 tolerance floor in with_default_tolerance).
      # Mask and perceptual options change equality too, so they block the
      # quick path as well. Checking keys made this always false for normal
      # entry points and silently defeated the quick path documented above.
      quick_path_blockers = @driver_options.slice(*QUICK_PATH_BLOCKING_OPTIONS).values
      @quick_path_eligible = quick_path_blockers.all? { |value| value.nil? || (value.respond_to?(:empty?) && value.empty?) }
    end

    # Performs a quick comparison of two image files.
    #
    # This method is optimized for speed and will return as soon as a difference is found.
    # It's used for fast rejection before performing more expensive comparisons.
    #
    # @return [Boolean]
    #   - `true` if images are exactly identical (byte-for-byte match)
    #   - `false` if images are different or if a quick difference is detected
    #
    # @note This method will raise ArgumentError if either image file is missing.
    def quick_equal?
      return true if images_exist? && identical_files?

      result, difference = find_difference(quick_mode: true)
      self.difference = difference
      result
    end

    def ensure_files_exist!
      raise ArgumentError, "There is no original (base) screenshot located at #{@base_image_path}" unless @base_image_path.exist?
      raise ArgumentError, "There is no new screenshot located at #{@image_path}" unless @image_path.exist?
    end

    # Determines if the images are different according to the comparison rules.
    #
    # This method performs a full comparison if not already done, including any
    # configured tolerances for color differences and shift distances.
    #
    # @return [Boolean]
    #   - `true` if the images are different beyond configured tolerances
    #   - `false` if the images are considered identical
    #
    # @see #processed
    # @see #analyze_difference
    def different?
      processed.difference.different?
    end

    def dimensions_changed?
      difference.failed_by&.[](:different_dimensions)
    end

    def reporter
      @reporter ||= build_reporter
    end

    def processed?
      !!difference
    end

    def processed
      self.difference = find_difference(quick_mode: false) unless processed?
      @error_message ||= reporter.generate
      self
    end

    private

    # Resolved against the options as they arrive here -- config defaults
    # and any per-comparison override already merged. An explicitly supplied
    # tolerance (0 included) always wins.
    def with_default_tolerance(options)
      return options unless options[:tolerance].nil?

      options.merge(tolerance: VIPS_DEFAULT_TOLERANCE).freeze
    end

    def reject_unknown_options!(options)
      unknown = options.keys - KNOWN_OPTIONS
      return if unknown.empty?

      raise ArgumentError,
        "unknown screenshot option(s) #{unknown.map(&:inspect).join(", ")} -- 2.1 raises on " \
        "unrecognised option keys instead of silently ignoring them. " \
        "Known options: #{KNOWN_OPTIONS.map(&:inspect).join(", ")}. See docs/configuration.md."
    end

    def quick_path_eligible?
      @quick_path_eligible
    end

    def load_images_and_build_comparison(base_path, new_path, options)
      base_img, new_img = driver.load_images(base_path, new_path)
      Images.new(new_img, base_img, options, driver, new_path, base_path)
    end

    def image_preprocessor
      @image_preprocessor ||= ImagePreprocessor.new(driver, driver_options)
    end

    def find_difference(quick_mode: false)
      # A missing input is a failed comparison, in the same shape the
      # caller asked for: quick mode expects an [equal, result] pair.
      unless images_exist?
        missing = build_null_difference(missing_image: true)
        return quick_mode ? [false, missing] : missing
      end

      # Step 1 of the layered strategy documented on this class: byte-identical
      # files cannot have different pixels. quick_equal? has always checked
      # this; the full path did not, and paid a decode of BOTH PNGs (11ms at
      # 1440x900, 25ms at 2880x1800) to reach the same "no difference" answer
      # on every screenshot that matches its baseline byte for byte.
      return build_null_difference if !quick_mode && identical_files?

      # Create comparison with preprocessed images
      comparison = load_comparison(base_image_path, image_path, driver_options)

      analyze_difference(comparison, quick_mode: quick_mode)
    end

    # Analyzes the comparison and determines if images are different.
    #
    # @param comparison [Comparison::Images] The comparison object containing images to analyze.
    # @param quick_mode [Boolean] When true, performs minimal checks and returns early.
    #   In quick mode, returns [is_equal, difference] where:
    #   - is_equal is true if images are considered equal
    #   - difference is a ComparisonResult object or nil
    #   When false, returns a ComparisonResult object directly.
    # @return [Array, ComparisonResult] Result format depends on quick_mode parameter.
    def analyze_difference(comparison, quick_mode: true)
      # Handle dimension differences
      unless driver.same_dimension?(comparison)
        result = ComparisonResult.build_null(comparison, comparison.base_image_path, comparison.new_image_path, {different_dimensions: true})
        return quick_mode ? [false, result] : result
      end

      # Handle identical pixels
      if driver.same_pixels?(comparison)
        result = ComparisonResult.build_null(comparison, comparison.base_image_path, comparison.new_image_path)
        return quick_mode ? [true, result] : result
      end

      # Handle early return for non-tolerable options
      if quick_mode && quick_path_eligible?
        return [false, nil]
      end

      # Process difference region
      region = driver.find_difference_region(comparison)

      # Only create a proper difference object if we've completed the comparison
      quick_mode ? [!region.different?, region] : region
    end

    def difference=(new_difference)
      @error_message = nil
      @reporter = nil
      @difference = new_difference
    end

    def build_reporter
      current_difference = difference || build_null_difference
      Reporters::Default.new(current_difference)
    end

    # Loads and preprocesses images for detailed comparison.
    #
    # This method is responsible for:
    # 1. Loading both images using the configured driver
    # 2. Applying any necessary preprocessing (cropping, normalization)
    # 3. Creating a Comparison::Images object that holds the image data
    #
    # @param base_path [String,Pathname] Path to the baseline/reference image
    # @param new_path [String,Pathname] Path to the new/candidate image
    # @param options [Hash] Comparison options including:
    #   - :crop [Array<Integer>] Optional crop area [x, y, width, height]
    #   - :skip_area [Array<Array>] Areas to exclude from comparison
    #   - :tolerance [Numeric] Color tolerance threshold
    # @return [Comparison::Images] Prepared comparison object ready for analysis
    # @raise [ArgumentError] If image files are invalid or unreadable
    def load_comparison(base_path, new_path, options)
      comparison = load_images_and_build_comparison(base_path, new_path, options)
      image_preprocessor.process_comparison(comparison)
    end

    def build_null_difference(failed_by = nil)
      comparison = Images.new(nil, nil, driver_options, driver, image_path, base_image_path).freeze
      ComparisonResult.build_null(comparison, base_image_path, image_path, failed_by)
    end

    # Check if both images exist
    def images_exist?
      base_image_path.exist? && image_path.exist?
    end

    # Are the two screenshots the same bytes? Sizes first: a stat each rules
    # out most pairs without reading either file.
    def identical_files?
      base_image_path.size == image_path.size && files_identical?(base_image_path, image_path)
    end

    # Check if files are identical by content
    def files_identical?(file1, file2)
      FileUtils.compare_file(file1, file2)
    rescue SystemCallError, IOError
      false
    end
  end
end
