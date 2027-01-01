# frozen_string_literal: true

require "open3"
require "pathname"

require "snap_diff/drivers"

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
      Result = Struct.new(:stdout, :stderr, :success, keyword_init: true) do
        def success?
          success
        end
      end

      def run(*command, chdir: nil)
        options = chdir ? {chdir: chdir.to_s} : {}
        stdout, stderr, status = Open3.capture3(*command, **options)
        Result.new(stdout: stdout, stderr: stderr, success: status.success?)
      rescue Errno::ENOENT => e
        Result.new(stdout: "", stderr: e.message, success: false)
      end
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
      Check.new(name: name, status: status, summary: summary, fix: fix)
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
      available = Array(@available_drivers.nil? ? Drivers::AVAILABLE_DRIVERS : @available_drivers)
      configured = @config.driver

      if configured == :auto
        return check_vips if available.include?(:vips)
        return check_chunky_png_only if available.include?(:chunky_png)

        return check_no_backend
      end

      if configured.is_a?(Symbol) && !available.include?(configured)
        return check("image backend", :fail,
          "configured driver #{configured.inspect} is not available (installed: #{available.inspect})",
          fix_for_driver(configured, available))
      end

      case configured
      when :vips then check_vips
      when :chunky_png
        check("image backend", :warn,
          "driver :chunky_png is selected; it is deprecated and removed in 2.1",
          "Remove the `driver: :chunky_png` setting and add `gem \"ruby-vips\"` to your Gemfile.")
      else
        check("image backend", :ok, "custom driver #{configured.inspect} configured")
      end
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
        available.include?(:vips) ? "Remove the `driver: :chunky_png` setting to use libvips." : "Add `gem \"chunky_png\"` to your Gemfile, or switch to libvips with `gem \"ruby-vips\"`."
      else
        "Remove the `driver:` setting or register the custom driver before running the doctor."
      end
    end

    def detect_vips_version
      return @vips_version unless @vips_version.nil?
      return Vips.version_string if defined?(Vips) && Vips.respond_to?(:version_string)

      nil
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
      path = @config.screenshot_area_abs

      if path.file?
        return check("screenshot path", :fail, "#{path} is a file, not a directory",
          "Move the file out of the way or change `SnapDiff.config.save_path` to a directory path.")
      end

      if path.directory?
        if File.writable?(path)
          return check("screenshot path", :ok, "#{path} exists and is writable")
        end

        return check("screenshot path", :fail, "#{path} is not writable",
          "Fix the permissions (`chmod u+rwx #{path}`) or point `SnapDiff.config.save_path` at a writable directory.")
      end

      ancestor = path.ascend.find(&:exist?)
      if ancestor&.directory? && File.writable?(ancestor)
        return check("screenshot path", :ok,
          "#{path} does not exist yet; it will be created on the first capture (#{ancestor} is writable)")
      end

      check("screenshot path", :fail, "cannot create #{path}: #{ancestor ? "#{ancestor} is not a writable directory" : "no existing parent directory"}",
        "Create the directory yourself (`mkdir -p #{path}`) or point `SnapDiff.config.save_path` at a writable location.")
    end

    def check_configuration
      driver = @config.driver
      tolerance = effective_tolerance
      save_path = @config.save_path.to_s
      record = @config.record

      if save_path.strip.empty?
        return check("configuration", :fail,
          "save_path is empty (driver=#{driver.inspect}, tolerance=#{tolerance.inspect})",
          "Set `SnapDiff.config.save_path` to a directory, for example \"doc/screenshots\".")
      end

      if !tolerance.nil? && !(tolerance.is_a?(Numeric) && tolerance >= 0 && tolerance <= 1)
        return check("configuration", :fail,
          "tolerance #{tolerance.inspect} is outside the valid 0..1 range",
          "Set `SnapDiff.config.tolerance` to a ratio between 0.0 and 1.0 (for example 0.001).")
      end

      if @config.perceptual_threshold && @config.color_distance_limit
        return check("configuration", :warn,
          "both perceptual_threshold and color_distance_limit are set; color_distance_limit is ignored",
          "Remove `color_distance_limit` if you want perceptual_threshold to be the only color comparison.")
      end

      check("configuration", :ok,
        "driver=#{driver.inspect}, tolerance=#{tolerance.inspect}, save_path=#{save_path.inspect}, record=#{record.inspect}")
    end

    def effective_tolerance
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

      area = @config.screenshot_area_abs
      rel = relative_to_repo(area, repo_root)
      unless rel
        return check("baselines", :warn,
          "screenshot path #{area} is outside the git repository #{repo_root}",
          "Move the screenshot path inside the repository so baselines can be committed.")
      end

      tracked = tracked_files(repo_root, rel)
      extension = @config.screenshot_format.to_s.downcase
      baselines = tracked.select { |file| baseline_file?(file, extension) }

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

    def git_repo_root
      return @git_repo_root if defined?(@git_repo_root)

      result = @shell.run("git", "-C", @root.to_s, "rev-parse", "--show-toplevel")
      @git_repo_root = result.success? ? result.stdout.strip : nil
    end

    def tracked_files(repo_root, rel)
      result = @shell.run("git", "-C", repo_root.to_s, "ls-files", "--", rel.to_s)
      return [] unless result.success?

      result.stdout.lines.map(&:strip).reject(&:empty?)
    end

    def relative_to_repo(path, repo_root)
      path_s = path.to_s
      root_s = Pathname(repo_root).to_s
      return nil unless path_s == root_s || path_s.start_with?("#{root_s}/")

      Pathname(path_s).relative_path_from(Pathname(root_s))
    end

    def display_path(path)
      relative = Pathname(path).absolute? ? Pathname(path).relative_path_from(@root) : path
      relative.to_s
    rescue ArgumentError
      path.to_s
    end

    def baseline_file?(file, extension)
      return false unless file.end_with?(".#{extension}")

      !file.match?(/\.(?:base|diff|heatmap\.diff|attempt_\d+)\.#{Regexp.escape(extension)}\z/)
    end

    def local_screenshots(area, extension)
      return [] unless area.directory?

      Dir.glob(File.join(area.to_s, "**", "*.#{extension}"))
        .select { |file| baseline_file?(file, extension) }
    end
  end
end
