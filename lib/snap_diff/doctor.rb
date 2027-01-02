# frozen_string_literal: true

require "open3"
require "pathname"

require "snap_diff/config"

module SnapDiff
  # Setup diagnostics behind `snap_diff doctor`. Each check reports a status
  # (:ok, :warn, :fail), a one-line summary, and, when something is wrong, a
  # concrete fix. A failure sets the process exit status to 1; warnings only
  # point at deprecated or incomplete setup.
  #
  # Every external dependency is injectable (shell, available drivers, Ruby
  # and libvips versions) so the checks can be exercised without touching the
  # real environment.
  class Doctor
    REQUIRED_RUBY = "3.2"
    MINIMUM_LIBVIPS = "8.9"

    Check = Struct.new(:name, :status, :summary, :fix, keyword_init: true) do
      def ok?
        status == :ok
      end

      def fail?
        status == :fail
      end
    end

    # Thin wrapper around git so tests can substitute command outcomes.
    class Shell
      # Same scrub as Vcs::GIT_ENV: GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE
      # override `-C`, so a suite started from a git hook would make the
      # doctor inspect a different repository or index.
      GIT_ENV = {"GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_INDEX_FILE" => nil}.freeze

      Result = Struct.new(:stdout, :stderr, :success, keyword_init: true) do
        def success?
          success
        end
      end

      def run(*command, chdir: nil)
        options = chdir ? {chdir: chdir.to_s} : {}
        stdout, stderr, status = Open3.capture3(GIT_ENV, *command, **options)
        Result.new(stdout: stdout, stderr: stderr, success: status.success?)
      rescue SystemCallError => e
        Result.new(stdout: "", stderr: e.message, success: false)
      end
    end

    # Replace control characters so newlines or terminal escapes in a
    # repository path cannot forge additional diagnostic lines.
    def self.sanitize(text)
      text.to_s.gsub(/[[:cntrl:]]/) { |char| format("\\x%02X", char.ord) }
    end

    def initialize(config: SnapDiff.config, root: nil, shell: Shell.new,
      available_drivers: nil, ruby_version: RUBY_VERSION, vips_version: nil)
      @config = config
      @root = Pathname(root || config.root).expand_path
      @shell = shell
      @available_drivers = available_drivers
      @ruby_version = ruby_version
      @vips_version = vips_version
    end

    def run
      @checks = [
        check_ruby,
        check_image_backend,
        check_git,
        check_screenshot_path,
        check_configuration,
        check_baselines
      ]
    end

    def checks
      @checks ||= run
    end

    def exit_code
      checks.any?(&:fail?) ? 1 : 0
    end

    private

    def check(name, status, summary, fix = nil)
      Check.new(
        name: name,
        status: status,
        summary: self.class.sanitize(summary),
        fix: fix && self.class.sanitize(fix)
      )
    end

    def check_ruby
      requirement = Gem::Requirement.new(">= #{REQUIRED_RUBY}")
      version = Gem::Version.new(@ruby_version)
      summary = "Ruby #{@ruby_version} (requires #{REQUIRED_RUBY}+)"

      if requirement.satisfied_by?(version)
        check("ruby", :ok, summary)
      else
        check("ruby", :fail, summary,
          "Upgrade Ruby to #{REQUIRED_RUBY} or newer, or pin a gem release that supports #{@ruby_version}.")
      end
    end

    def check_image_backend
      available = detected_drivers
      configured = configured_driver

      if configured == :auto
        return check_vips if available.include?(:vips)
        return check_chunky_png_only if driver_abstraction? && available.include?(:chunky_png)

        return check_no_backend
      end

      unless configured.is_a?(Symbol)
        return check("image backend", :fail,
          "configured driver #{configured.inspect} is not a valid driver (expected a Symbol)",
          "Set `SnapDiff.config.driver` to a symbol such as :vips, or remove the setting to auto-detect.")
      end

      case configured
      when :vips
        unless available.include?(:vips)
          return check("image backend", :fail,
            "configured driver :vips is not available (installed: #{available.inspect})",
            fix_for_driver(:vips, available))
        end

        check_vips
      when :chunky_png
        unless driver_abstraction?
          return check("image backend", :fail,
            "driver :chunky_png was removed in 2.1",
            fix_for_driver(:chunky_png, available))
        end

        unless available.include?(:chunky_png)
          return check("image backend", :fail,
            "configured driver :chunky_png is not available (installed: #{available.inspect})",
            fix_for_driver(:chunky_png, available))
        end

        check("image backend", :warn,
          "driver :chunky_png is selected; it is deprecated and removed in 2.1",
          fix_for_driver(:chunky_png, available))
      else
        registered = driver_abstraction? && SnapDiff::Drivers.registry.key?(configured)
        return check("image backend", :ok, "custom driver #{configured.inspect} is registered") if registered

        detail = driver_abstraction? ? ", registered: #{SnapDiff::Drivers.registry.keys.inspect}" : ""
        check("image backend", :fail,
          "configured driver #{configured.inspect} is not available (installed: #{available.inspect}#{detail})",
          fix_for_driver(configured, available))
      end
    end

    # The 2.1 deletion removes the driver abstraction (snap_diff/drivers.rb),
    # leaving libvips as the only backend. Require it lazily so the doctor
    # loads on both lines and only consults the registry when the constant
    # the registry reads from is actually initialized.
    def driver_abstraction?
      return @driver_abstraction unless @driver_abstraction.nil?

      @driver_abstraction = begin
        require_driver_abstraction
        defined?(SnapDiff::Drivers) &&
          SnapDiff::Drivers.const_defined?(:AVAILABLE_DRIVERS)
      end
    end

    def require_driver_abstraction
      require "snap_diff/drivers"
    rescue LoadError => e
      raise unless missing_file?(e, "snap_diff/drivers")
    end

    def missing_file?(error, feature)
      return error.path == feature if error.respond_to?(:path) && error.path

      error.message.to_s.include?(feature)
    end

    def driver_configurable?
      @config.respond_to?(:driver)
    end

    def configured_driver
      driver_configurable? ? @config.driver : :auto
    end

    def check_vips
      version = detect_vips_version
      if version.nil? || version.empty?
        return check("image backend", :ok, "ruby-vips is loadable (libvips version unknown)")
      end

      if Gem::Version.new(version) < Gem::Version.new(MINIMUM_LIBVIPS)
        return check("image backend", :fail,
          "libvips #{version} is older than required #{MINIMUM_LIBVIPS}",
          "Upgrade libvips: `brew upgrade vips` on macOS, or `apt-get install --only-upgrade libvips-dev` on Debian/Ubuntu.")
      end

      check("image backend", :ok, "libvips #{version} via ruby-vips")
    end

    def check_chunky_png_only
      check("image backend", :warn,
        "only chunky_png is available; libvips (ruby-vips) was not found and chunky_png is removed in 2.1",
        "Add `gem \"ruby-vips\"` to your Gemfile and install libvips: `brew install vips` on macOS, `apt-get install libvips-dev` on Debian/Ubuntu.")
    end

    def check_no_backend
      check("image backend", :fail,
        "no image backend installed (need ruby-vips and libvips)",
        "Add `gem \"ruby-vips\"` to your Gemfile and install libvips: `brew install vips` on macOS, `apt-get install libvips-dev` on Debian/Ubuntu.")
    end

    def fix_for_driver(driver, available)
      case driver
      when :vips
        "Add `gem \"ruby-vips\"` to your Gemfile and install libvips: `brew install vips` on macOS, `apt-get install libvips-dev` on Debian/Ubuntu."
      when :chunky_png
        if driver_abstraction?
          available.include?(:vips) ? "Remove the `driver: :chunky_png` setting to use libvips." : "Add `gem \"chunky_png\"` to your Gemfile, or switch to libvips with `gem \"ruby-vips\"`."
        else
          "Remove the `driver:` setting and install libvips: `gem \"ruby-vips\"`, `brew install vips` on macOS, `apt-get install libvips-dev` on Debian/Ubuntu."
        end
      else
        "Remove the `driver:` setting, use an installed driver, or register the custom driver before running the doctor."
      end
    end

    def detect_vips_version
      return @vips_version unless @vips_version.nil?
      return Vips.version_string if defined?(Vips) && Vips.respond_to?(:version_string)

      nil
    end

    def detected_drivers
      @detected_drivers ||= Array(
        @available_drivers.nil? ? default_available_drivers : @available_drivers
      )
    end

    def default_available_drivers
      return SnapDiff::Drivers::AVAILABLE_DRIVERS if driver_abstraction?

      vips_available? ? [:vips] : []
    end

    def vips_available?
      return @vips_available unless @vips_available.nil?

      @vips_available = begin
        require "vips"
        true
      rescue LoadError => e
        raise unless missing_file?(e, "vips")
        false
      end
    end

    def check_git
      version = @shell.run("git", "--version")
      unless version.success
        return check("git", :fail, "git was not found on PATH",
          "Install Git (https://git-scm.com/downloads), then commit your screenshot baselines.")
      end

      repo_root = git_repo_root
      unless repo_root
        return check("git", :fail,
          "#{version.stdout.strip} found, but #{@root} is not inside a git repository",
          "Run `git init` in your project root and commit your baselines; snap_diff reads baselines from git HEAD.")
      end

      check("git", :ok, "#{version.stdout.strip}; repository #{repo_root}")
    end

    def check_screenshot_path
      path = screenshot_area
      if path.nil?
        return check("screenshot path", :fail, "save_path is not set",
          "Set `SnapDiff.config.save_path` to a directory, for example \"doc/screenshots\".")
      end

      if path.file?
        return check("screenshot path", :fail, "#{path} is a file, not a directory",
          "Move the file out of the way or change `SnapDiff.config.save_path` to a directory path.")
      end

      if path.directory?
        if writable_and_searchable?(path)
          return check("screenshot path", :ok, "#{path} exists and is writable")
        end

        return check("screenshot path", :fail, "#{path} is not writable or searchable",
          "Fix the permissions (`chmod u+rwx #{path}`) or point `SnapDiff.config.save_path` at a writable directory.")
      end

      ancestor = path.ascend.find(&:exist?)
      if ancestor&.directory? && writable_and_searchable?(ancestor)
        return check("screenshot path", :ok,
          "#{path} does not exist yet; it will be created on the first capture (#{ancestor} is writable)")
      end

      check("screenshot path", :fail, "cannot create #{path}: #{ancestor ? "#{ancestor} is not a writable directory" : "no existing parent directory"}",
        "Create the directory yourself (`mkdir -p #{path}`) or point `SnapDiff.config.save_path` at a writable location.")
    end

    def writable_and_searchable?(path)
      File.writable?(path) && File.executable?(path)
    end

    def check_configuration
      driver = configured_driver
      raw_tolerance = @config.tolerance
      save_path = @config.save_path.to_s
      record = @config.record

      if save_path.strip.empty?
        state = @config.save_path.nil? ? "not set" : "empty"
        driver_part = driver_configurable? ? "driver=#{driver.inspect}, " : ""
        return check("configuration", :fail,
          "save_path is #{state} (#{driver_part}tolerance=#{raw_tolerance.inspect})",
          "Set `SnapDiff.config.save_path` to a directory, for example \"doc/screenshots\".")
      end

      if !raw_tolerance.nil? && !(raw_tolerance.is_a?(Numeric) && raw_tolerance >= 0 && raw_tolerance <= 1)
        return check("configuration", :fail,
          "tolerance #{raw_tolerance.inspect} is outside the valid 0..1 range",
          "Set `SnapDiff.config.tolerance` to a ratio between 0.0 and 1.0 (for example 0.001).")
      end

      %i[area_size_limit color_distance_limit perceptual_threshold].each do |option|
        value = @config.public_send(option)
        next if value.nil?
        next if value.is_a?(Numeric) && value >= 0

        return check("configuration", :fail,
          "#{option} must be a non-negative number (got #{value.inspect})",
          "Set `SnapDiff.config.#{option}` to a non-negative number, or nil to use the default.")
      end

      if @config.perceptual_threshold && @config.color_distance_limit
        if effective_backend == :chunky_png
          return check("configuration", :warn,
            "both perceptual_threshold and color_distance_limit are set; chunky_png ignores perceptual_threshold",
            "Remove `perceptual_threshold` or switch to libvips, which uses it.")
        end

        return check("configuration", :warn,
          "both perceptual_threshold and color_distance_limit are set; libvips ignores color_distance_limit",
          "Remove `color_distance_limit` if you want perceptual_threshold to be the only color comparison.")
      end

      tolerance = raw_tolerance.nil? ? effective_tolerance : raw_tolerance
      summary = []
      summary << "driver=#{driver.inspect}" if driver_configurable?
      summary << "tolerance=#{tolerance.inspect}"
      summary << "save_path=#{save_path.inspect}"
      summary << "record=#{record.inspect}"
      check("configuration", :ok, summary.join(", "))
    end

    def effective_backend
      configured = configured_driver
      return configured unless configured == :auto

      available = detected_drivers
      available.include?(:vips) ? :vips : available.first
    end

    def effective_tolerance
      return @config.tolerance unless defined?(Capybara)

      @config.default_options[:tolerance]
    rescue NoMethodError
      @config.tolerance
    end

    def check_baselines
      repo_root = git_repo_root
      unless repo_root
        return check("baselines", :warn, "cannot check baselines: #{@root} is not inside a git repository",
          "Run `git init` in your project root and commit your screenshot baselines.")
      end

      area = screenshot_area
      if area.nil?
        return check("baselines", :warn, "cannot check baselines: save_path is not set",
          "Set `SnapDiff.config.save_path` to a directory, for example \"doc/screenshots\".")
      end

      rel = relative_to_repo(area, repo_root)
      unless rel
        return check("baselines", :warn,
          "screenshot path #{area} is outside the git repository #{repo_root}",
          "Move the screenshot path inside the repository so baselines can be committed.")
      end

      committed = committed_files(repo_root, rel)
      extension = @config.screenshot_format.to_s.downcase
      baselines = committed.select { |file| baseline_file?(file, extension) }

      if baselines.any?
        return check("baselines", :ok, "#{baselines.size} committed baseline file(s) under #{display_path(rel)}")
      end

      local = local_screenshots(area, extension)
      if local.any?
        return check("baselines", :warn,
          "#{local.size} screenshot file(s) under #{display_path(area)} but none committed",
          "Commit your baselines: `git add #{display_path(rel)} && git commit -m \"chore: add screenshot baselines\"`.")
      end

      check("baselines", :warn, "no baselines under #{display_path(area)} yet",
        "Record your first run, then commit the baselines: `git add #{display_path(rel)} && git commit -m \"chore: add screenshot baselines\"`.")
    end

    def screenshot_area
      save_path = @config.save_path
      return nil if save_path.nil? || save_path.to_s.strip.empty?

      @config.screenshot_area_abs
    rescue TypeError
      nil
    end

    def git_repo_root
      return @git_repo_root if defined?(@git_repo_root)

      result = @shell.run("git", "-C", @root.to_s, "rev-parse", "--show-toplevel")
      @git_repo_root = result.success? ? result.stdout.strip : nil
    end

    # Files in HEAD, not the index: comparisons read baselines from HEAD, so
    # a staged-but-uncommitted baseline is not usable yet.
    def committed_files(repo_root, rel)
      result = @shell.run("git", "-C", repo_root.to_s, "ls-tree", "-r", "--name-only", "HEAD", "--", rel.to_s)
      return [] unless result.success?

      result.stdout.lines.map(&:strip).reject(&:empty?)
    end

    def relative_to_repo(path, repo_root)
      path_s = canonical_path(path).to_s
      root_s = canonical_path(repo_root).to_s
      return nil unless path_s == root_s || path_s.start_with?("#{root_s}/")

      Pathname(path_s).relative_path_from(Pathname(root_s))
    end

    def canonical_path(path)
      path = Pathname(path)
      return path.realpath if path.exist?

      suffix = []
      current = path
      until current.exist? || current.root?
        suffix.unshift(current.basename)
        current = current.parent
      end
      base = current.exist? ? current.realpath : current
      suffix.empty? ? base : base.join(*suffix)
    rescue SystemCallError
      path
    end

    def display_path(path)
      relative = Pathname(path).absolute? ? Pathname(path).relative_path_from(@root) : path
      relative.to_s
    rescue ArgumentError
      path.to_s
    end

    def screenshot_file?(file, extension)
      file.end_with?(".#{extension}")
    end

    def baseline_file?(file, extension)
      return false unless screenshot_file?(file, extension)

      !file.match?(/\.(?:base|diff|heatmap\.diff|attempt_\d+)\.#{Regexp.escape(extension)}\z/)
    end

    def local_screenshots(area, extension)
      return [] unless area.directory?

      Dir.glob(File.join(area.to_s, "**", "*.#{extension}"))
        .select { |file| baseline_file?(file, extension) }
    end
  end
end
