# frozen_string_literal: true

require "pathname"

# This file is the LEAF of the config require graph (ADR-008 step 1): it must
# never require anything that leads back to an entry point.

# Referenced by Config#initialize (screenshoter/manager defaults), which
# runs at the eager Config.new at the bottom of this file, so they must be
# real, already-loaded classes first. Neither requires back here.
require "snap_diff/screenshoter"
require "snap_diff/snap_manager"

module SnapDiff
  # Every setting the gem has, behind one object:
  # <tt>SnapDiff.config.<em>attr</em></tt>. Since 2.1 deleted the v1
  # namespaces this is not just the single storage but the single surface --
  # {SnapDiff.configure} is the one config entry point (ADR-008).
  #
  # The v1 +Capybara::Screenshot+ / +Capybara::Screenshot::Diff+ accessors
  # survive as thin delegators generated from {SETTINGS} by
  # snap_diff/compat.rb -- one storage, two views, so a write through either
  # surface is visible through the other structurally, not by
  # synchronization.
  #
  # Default timing contract (pinned by config_default_timing_test.rb):
  # every stored default below is evaluated ONCE, in #initialize, which runs
  # at require time of this file (the eager +Config.new+ at the bottom) --
  # the same load moment the old +mattr_accessor+ default blocks evaluated
  # at. In particular +root+ (from +Rails.root+ / pwd) must never become a
  # lazy read-time default, memoized or not.
  #
  # Two values are deliberately LIVE and are not storage at all:
  # +default_options[:wait]+ stays a method-body read of
  # +Capybara.default_max_wait_time+ in +#default_options+, and
  # +fail_if_new+ falls back to <tt>ENV["CI"]</tt> in its reader whenever
  # nothing explicit was set -- see {#fail_if_new} for why freezing that
  # sniff into storage let the environment outrank the user.
  class Config
    # Every setting this object stores, in the order the two legacy holders
    # used to declare them.
    #
    # +screenshot_enabled+ is the one name that differs from its legacy
    # spelling. The two v1 holders each carried an independent +enabled+
    # setting (see {#active?}, which still reads both) under their own
    # module, and a flat Config cannot expose two attributes both called
    # +enabled+ -- so the capture-side one became +screenshot_enabled+ and
    # the comparison-side one kept the bare name, being the one most
    # existing configuration touches directly.
    SETTINGS = %i[
      add_driver_path
      add_os_path
      blur_active_element
      screenshot_enabled
      hide_caret
      disable_animations
      root
      stability_time_limit
      window_size
      save_path
      use_lfs
      screenshot_format
      capybara_screenshot_options
      delayed
      area_size_limit
      record
      fail_if_new
      pending_if_new
      fail_on_difference
      color_distance_limit
      enabled
      skip_area
      tolerance
      perceptual_threshold
      screenshoter
      manager
    ].freeze

    # The record modes, in the order they escalate: do nothing new, refuse
    # to record, record everything. See {#record}.
    RECORD_MODES = %i[once none all].freeze

    # @api private
    #
    # Shared by {#record=} and the per-screenshot `record:` option, which is
    # resolved in {SnapDiff::ScreenshotMatcher}. A misspelt mode must not
    # read back as "nobody said" and silently mean today's behaviour --
    # that is the exact silent no-op ADR-010 exists to stop.
    def self.validate_record_mode!(mode)
      return mode if mode.nil? || RECORD_MODES.include?(mode)

      raise ArgumentError,
        "unknown record mode #{mode.inspect} -- one of #{RECORD_MODES.map(&:inspect).join(", ")} (or nil)"
    end

    # Are we on CI? Read live, and an empty CI is not CI: `CI: ""` is how a
    # job opts out (docs/ci-integration.md), so every reader must agree.
    def self.ci?
      !ENV["CI"].to_s.empty?
    end

    # The per-run spelling of <tt>record = :all</tt>; see {#record}.
    def self.accept_screenshots?
      %w[1 true].include?(ENV["SNAP_DIFF_ACCEPT_SCREENSHOTS"].to_s.downcase)
    end

    # record and fail_if_new are excluded from the generated READER (both
    # fall back rather than returning storage); the hand-written writers
    # below validate the mode or carry the precedence rule. Generating them
    # here too would print Ruby's "method redefined" warning on every load.
    attr_accessor(*(SETTINGS - %i[root record fail_if_new pending_if_new fail_on_difference]))
    attr_reader :root, :pending_if_new, :fail_on_difference

    def initialize
      # Every setting gets its ivar up front (nil-defaulted ones included)
      # so the full set always exists -- test_helper's per-test isolation
      # snapshots/restores config by instance variable, and an ivar that
      # only appears on first write would escape that snapshot and leak
      # between tests.
      SETTINGS.each { |key| instance_variable_set(:"@#{key}", nil) }
      # Capybara::Screenshot side.
      @blur_active_element = true
      @hide_caret = true
      # Raw Rails.root (no coercion), matching the old mattr_reader default;
      # only the writer below coerces.
      @root = (defined?(Rails) && defined?(Rails.root) && Rails.root) || Pathname(".").expand_path
      @save_path = "doc/screenshots"
      @screenshot_format = "png"
      @capybara_screenshot_options = {}
      # Capybara::Screenshot::Diff side.
      @delayed = true
      # No stored default for fail_if_new on purpose -- see the reader.
      @pending_if_new = false
      @fail_on_difference = true
      @enabled = true
      @screenshoter = SnapDiff::Screenshoter
      @manager = SnapDiff::SnapManager
    end

    def root=(path)
      @root = Pathname(path).expand_path
    end

    # An explicit setting outranks the environment. nil means nobody said,
    # and only then does the CI sniff answer -- read live, so a CI variable
    # that appears at any point is honoured, not just one that happened to
    # be exported before the gem was required. Assigning nil hands the
    # setting back to the environment.
    #
    # This is a precedence rule, not a change of default: failing only under
    # CI stays (a locally recorded baseline is often worthless across OS).
    # Storing the sniff instead, as this did, made the two indistinguishable
    # -- `fail_if_new = false` and "CI was absent at require time" were the
    # same false, so the environment could win. Same fix as insta#924
    # ("normally, CLI flags take precedence over environment variables") and
    # the inverse of jest#12288.
    def fail_if_new
      @fail_if_new.nil? ? Config.ci? : @fail_if_new
    end

    attr_writer :fail_if_new

    attr_writer :pending_if_new

    attr_writer :fail_on_difference

    # THE ACCEPT WORKFLOW (#259). What to do about a screenshot whose
    # baseline is missing -- or, for +:all+, about every screenshot that
    # differs. VCR-shaped: modes in config, because there is no runner to hang a
    # CLI flag on.
    #
    # +:once+:: (default) record a screenshot that has no committed
    #           baseline; compare against the baseline when there is one.
    # +:none+:: strict. A missing baseline always fails.
    # +:all+::  +:once+ that accepts instead of fails. Every baseline is
    #           compared; a screenshot that differs is kept as the new
    #           baseline and never raises -- the bulk-accept verb, for the
    #           redesign that changed forty screenshots at once. Written in
    #           code, it is refused under CI; the variable below is how a
    #           CI job records (see {SnapDiff::ScreenshotMatcher}).
    #
    # PRECEDENCE: the per-screenshot +record:+ option outranks everything.
    # Then <tt>SNAP_DIFF_ACCEPT_SCREENSHOTS=1</tt> selects +:all+ for this one
    # run: the bulk-accept verb is a per-run decision, so the run's own
    # intent beats a mode written into test_helper.rb, which lasts forever.
    # Then an explicit +record =+, then +fail_if_new+ -- so a setup with no
    # variable behaves EXACTLY as it did before this setting existed, CI
    # sniff and all. +:none+ is the mode spelling of
    # <tt>fail_if_new = true</tt> and +:once+ of <tt>= false</tt>, which is
    # why the fallback can express today's behaviour without a special case
    # anywhere downstream: the matcher branches on the mode alone.
    #
    # The missing-baseline DEFAULT is deliberately unchanged -- failing only
    # under CI is what Jest, AVA, Vitest, testthat and jest-image-snapshot
    # all chose, and a locally recorded screenshot baseline is often
    # worthless across OS. +:none+ makes strictness an explicit choice
    # instead; that is the whole point of having the mode.
    def record
      return :all if Config.accept_screenshots?

      @record || (fail_if_new ? :none : :once)
    end

    def record=(mode)
      @record = Config.validate_record_mode!(mode)
    end

    # --- Derived config (ADR-008 step 7b) -------------------------------
    # Read-only values computed from the storage above. They used to live
    # on the legacy modules; those now one-line forward here.

    # ex +Capybara::Screenshot.active?+. The two +enabled+ settings are
    # independent (see {SETTINGS}): the Screenshot-side one wins whenever it
    # was set at all, and only a nil there falls through to the Diff-side
    # one.
    def active?
      screenshot_enabled || (screenshot_enabled.nil? && enabled)
    end

    # ex +Capybara::Screenshot.screenshot_area+: the save_path, optionally
    # segmented per OS and per Capybara driver.
    def screenshot_area
      parts = [save_path]
      parts << Os.name if add_os_path
      parts << Capybara.current_driver.to_s if add_driver_path
      File.join(*parts)
    end

    # ex +Capybara::Screenshot.screenshot_area_abs+.
    def screenshot_area_abs
      root / screenshot_area
    end

    # The capture/compare defaults handed to {SnapDiff::Comparison}. Every
    # value is a stored setting: the libvips tolerance floor is NOT here,
    # because it belongs to the backend a comparison ends up using (see
    # {Comparison::VIPS_DEFAULT_TOLERANCE}).
    def default_options
      {
        area_size_limit: area_size_limit,
        color_distance_limit: color_distance_limit,
        screenshot_format: screenshot_format,
        capybara_screenshot_options: capybara_screenshot_options,
        perceptual_threshold: perceptual_threshold,
        skip_area: skip_area,
        stability_time_limit: stability_time_limit,
        tolerance: tolerance,
        # Deliberately LIVE (pinned by config_default_timing_test.rb):
        # read at call time, never frozen into storage.
        wait: Capybara.default_max_wait_time
      }
    end
  end

  # Instantiated eagerly so the require-time defaults above are evaluated
  # NOW, at load, not at the first SnapDiff.config call.
  @config = Config.new

  # The single consolidated settings object -- and the single storage.
  # See {SnapDiff::Config}.
  def self.config
    @config
  end
end
