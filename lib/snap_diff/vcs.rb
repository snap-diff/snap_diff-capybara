# frozen_string_literal: true

require "open3"
require_relative "os"
require_relative "errors"

module SnapDiff
  module Vcs
    # `-C <dir>` sets the working directory, but GIT_DIR/GIT_WORK_TREE OVERRIDE
    # it -- so a suite launched from a git hook (which exports both) reads the
    # WRONG repository. Every baseline lookup then fails, and because
    # `fail_if_new` is false locally, screenshots are recorded as new and the
    # tests PASS. Scrubbing them makes `-C` mean what this code already assumes.
    GIT_ENV = {"GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_INDEX_FILE" => nil}.freeze

    @git_roots = {}
    @git_roots_lock = Mutex.new
    @checkout_locks = Array.new(16) { Mutex.new }

    def self.checkout_vcs(root, screenshot_path, checkout_path)
      root_path = root.to_s
      git_root = git_root_for(root_path)
      return false unless git_root

      vcs_file_path = Pathname.new(screenshot_path).expand_path.relative_path_from(Pathname.new(git_root)).to_s
      checkout_lock_for(checkout_path).synchronize do
        checkout_from_vcs(root_path, vcs_file_path, checkout_path)
      end
    end

    # Per destination path, not global: two different screenshots may check
    # out in parallel, while one destination must not be published/deleted
    # by two callers at once.
    def self.checkout_lock_for(checkout_path)
      @checkout_locks[checkout_path.to_s.hash % @checkout_locks.size]
    end
    private_class_method :checkout_lock_for

    def self.checkout_from_vcs(root_path, vcs_file_path, checkout_path)
      if SnapDiff.config.use_lfs
        # Unique per call: two threads checking out the same baseline must
        # not share (or delete) each other's temp files, and the destination
        # is only published after a successful smudge so a failed checkout
        # can never remove a baseline another thread just wrote.
        token = "#{Process.pid}-#{Thread.current.object_id}"
        show_path = "#{checkout_path}.show-#{token}.tmp"
        smudge_path = "#{checkout_path}.smudge-#{token}.tmp"
        shown = system(GIT_ENV, "git", "-C", root_path, "show", "HEAD:#{vcs_file_path}", out: show_path, err: File::NULL)
        unless shown
          File.delete(show_path) if File.exist?(show_path)
          # A stale checkout file from an earlier interrupted run must not be
          # mistaken for a baseline by ScreenshotMatcher#need_to_compare?.
          checkout_path.delete if checkout_path.exist?
          return false
        end

        smudged = system(GIT_ENV, "git", "-C", root_path, "lfs", "smudge", in: show_path, out: smudge_path, err: File::NULL)
        File.delete(show_path) if File.exist?(show_path)
        unless smudged
          # Swallowing this left the baseline missing while reporting a
          # successful checkout; the caller then recorded the screenshot as
          # new and passed green. Name git lfs instead of misclassifying.
          File.delete(smudge_path) if File.exist?(smudge_path)
          raise SnapDiff::Error, "`git lfs smudge` failed to check out the committed baseline #{vcs_file_path} " \
            "into #{checkout_path} -- install git-lfs and run `git lfs install`, or disable use_lfs."
        end

        File.rename(smudge_path, checkout_path)
        return true
      end

      success = system(GIT_ENV, "git", "-C", root_path, "show", "HEAD:#{vcs_file_path}", out: checkout_path.to_s, err: File::NULL)
      unless success
        checkout_path.delete if checkout_path.exist?
        return false
      end

      true
    end
    private_class_method :checkout_from_vcs

    # `git rev-parse --show-toplevel` costs a process spawn (~6ms) and used to
    # run once per screenshot -- 200 screenshots, 200 spawns, all answering the
    # same question. The repository a directory belongs to does not change
    # while the suite runs, so remember it per directory. `false` (not a repo)
    # is remembered too: that is the every-assertion answer for anyone whose
    # screenshots live outside a git checkout.
    #
    # Synchronized because the lookup itself is what must not be duplicated:
    # MRI releases the GVL for the whole of `Open3.capture3`, so eight threads
    # asking about one root all miss `key?` before any of them writes -- eight
    # spawns, the exact cost this cache exists to remove. Threads are the
    # default parallel mode on JRuby, which has no GVL to make the Hash write
    # safe either. Holding the lock across the spawn is deliberate: callers
    # almost always share one root, so the other threads wait once and then
    # read the cache, which is the outcome we want.
    def self.git_root_for(root_path)
      @git_roots_lock.synchronize do
        next @git_roots[root_path] if @git_roots.key?(root_path)

        git_root, _, status = Open3.capture3(GIT_ENV, "git", "-C", root_path, "rev-parse", "--show-toplevel")
        @git_roots[root_path] = status.success? && git_root.chomp
      end
    end
  end
end
