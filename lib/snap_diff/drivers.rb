# frozen_string_literal: true

require "snap_diff/removal"

module SnapDiff
  # utils.rb requires THIS file at its top. Requiring it back at load time
  # made Ruby shout "circular require considered harmful" under $VERBOSE --
  # which Rake::TestTask sets by default, i.e. every standard Rails/Minitest
  # suite. Autoload breaks the cycle without narrowing the surface: nothing
  # here touches Utils until a method runs, and requiring this file still
  # leaves SnapDiff::Utils resolvable exactly as the eager require did.
  autoload :Utils, "snap_diff/utils"

  # Compare two images and determine if they are equal, different, or within some comparison
  # range considering color values and difference area size.
  module Drivers
    @registry = {}
    @registry_mutex = Mutex.new

    def self.for(driver_options = {})
      driver_option = driver_options.is_a?(Hash) ? driver_options.fetch(:driver, :chunky_png) : driver_options
      return driver_option unless driver_option.is_a?(Symbol)

      Utils.find_driver_class_for(driver_option).new
    end

    # The one mapping from a configured name to the backend that actually
    # runs: `:auto` is the first available driver. Anything that needs to
    # know which backend a comparison uses -- the documented libvips
    # tolerance default, for one -- asks HERE, because the configured name
    # and the backend doing the work are not the same thing.
    def self.resolve(driver)
      (driver == :auto) ? AVAILABLE_DRIVERS.first : driver
    end

    # @api private
    #
    # The registry itself, unannounced: driver name => driver class, filled
    # lazily by Utils.find_driver_class_for and mutated in place. The gem's
    # own reads go through HERE rather than through .loaded, so the removal
    # warning below stays a signal about USER code -- a gem that warns at
    # itself teaches people to ignore its warnings.
    def self.registry
      @registry
    end

    # @api private
    #
    # Resolve (and cache) the class for +driver+. The check-and-fill is one
    # critical section: the first comparison of a process can arrive from
    # several threads at once (MRI releases the GVL for the +require+, and
    # JRuby defaults to parallel threads), and an unguarded `hash[key] ||=`
    # runs the block twice instead of caching once.
    def self.fetch_class(driver)
      @registry_mutex.synchronize do
        cached = @registry[driver]
        next cached if cached

        resolved = yield
        # A legacy registration written through the exposed hash while the
        # block ran must win over the built-in resolution, not be overwritten.
        @registry[driver] ||= resolved
      end
    end

    # Canonical driver-class cache (ADR-008 step 5b, ex
    # Capybara::Screenshot::Diff::LOADED_DRIVERS): driver name => driver
    # class. Mutated in place -- including by user registration through the
    # legacy constant, which legacy_shims pins as an EAGER same-object alias
    # of this hash (a lazy copy would silently drop such registrations).
    #
    # THE documented custom-driver registration point (docs/snapdiff.md), so
    # a custom-driver author has to hear that 2.1 takes it away.
    def self.loaded
      Removal.warn_once(
        :drivers_loaded,
        "`SnapDiff::Drivers.loaded` is REMOVED in 2.1 together with the rest of the driver " \
        "abstraction (`SnapDiff::Driver`, `SnapDiff::Drivers.available`, `driver: :auto`): " \
        "libvips becomes the only backend and custom drivers are no longer supported. " \
        "See docs/drivers.md."
      )
      registry
    end

    # Which image drivers this process can actually load, in preference
    # order. Tries the gem first and falls back to `require`, cleaning up
    # the half-defined constant a failed native load leaves behind.
    def self.detect_available
      result = []
      begin
        result << :vips if defined?(Vips) || require("vips")
      rescue LoadError
        # vips not present
        Object.send(:remove_const, :Vips) if defined?(Vips)
      end
      begin
        result << :chunky_png if defined?(ChunkyPNG) || require("chunky_png")
      rescue LoadError
        # chunky_png not present
        Object.send(:remove_const, :ChunkyPNG) if defined?(ChunkyPNG)
      end
      result
    end

    # Canonical home of the detected-drivers list (2.1 readiness: it used
    # to live only on Capybara::Screenshot::Diff::AVAILABLE_DRIVERS, so
    # `require "snap_diff/drivers"` alone left .available raising
    # NameError). Detection runs HERE, at this file's load, and the legacy
    # constant is now an eager same-object alias of this one.
    AVAILABLE_DRIVERS = detect_available.freeze

    # The driver classes are documented names (the legacy
    # `...::Drivers::VipsDriver` path is a same-object alias of this one), so
    # naming one has to work without a prior require. Autoload rather than
    # require: naming one must not cost every process the vips/chunky_png
    # load, and Utils.find_driver_class_for still requires them explicitly.
    #
    # Gated on AVAILABLE_DRIVERS, which is why these sit BELOW it. Declaring
    # them unconditionally made `const_defined?(:VipsDriver)` true on a box
    # without ruby-vips (neither driver gem is a runtime dependency), so the
    # documented v1 pattern `Diff.driver = :vips if defined?(...VipsDriver)`
    # took the branch and then blew up on const_get. v1.12.0 loaded
    # vips_driver.rb only from find_driver_class_for, so `defined?` was nil
    # there -- this keeps that.
    autoload :ChunkyPNGDriver, "snap_diff/drivers/chunky_png_driver" if AVAILABLE_DRIVERS.include?(:chunky_png)
    autoload :VipsDriver, "snap_diff/drivers/vips_driver" if AVAILABLE_DRIVERS.include?(:vips)

    # Canonical read API for the list above. Reads the constant live rather
    # than caching, because the constant is the published stubbing point
    # (image_compare_test stubs it to [] to exercise the no-drivers error
    # path).
    #
    # Detection only exists because there is a choice of backend to detect;
    # 2.1 removes the choice, so it warns. The gem's own callers read
    # AVAILABLE_DRIVERS directly -- same value, same stubbing point, no
    # warning at itself.
    def self.available
      Removal.warn_once(
        :drivers_available,
        "`SnapDiff::Drivers.available` is REMOVED in 2.1: with libvips the only backend there " \
        "is nothing left to detect. Require the `ruby-vips` gem instead of branching on this " \
        "list. See docs/drivers.md."
      )
      AVAILABLE_DRIVERS
    end
  end
end
