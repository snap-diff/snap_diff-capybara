# frozen_string_literal: true

require "snap_diff/doctor"

module SnapDiff
  # Command-line entry point for the packaged `snap_diff` executable.
  module CLI
    USAGE = <<~USAGE
      Usage: snap_diff doctor [options]

      Checks the snap_diff setup: Ruby version, image backend (ruby-vips/libvips),
      git availability and repository state, screenshot save path, configuration,
      and whether baselines exist.

      Options:
        -r, --require PATH   Require a Ruby file before checking (repeatable), e.g.
                             the test helper that configures SnapDiff
        -h, --help           Show this help

      Exit status: 0 when no check fails, 1 when any check fails, 2 for usage errors.
    USAGE

    def self.run(argv, out: $stdout, err: $stderr, doctor: nil)
      args = argv.dup
      command = args.shift

      case command
      when "doctor"
        run_doctor(args, out: out, err: err, doctor: doctor)
      when "-h", "--help", "help"
        out.puts USAGE
        0
      when nil
        err.puts USAGE
        2
      else
        err.puts "snap_diff: unknown command #{command.inspect}"
        err.puts
        err.puts USAGE
        2
      end
    end

    def self.run_doctor(args, out:, err:, doctor: nil)
      requires = []
      while (arg = args.shift)
        case arg
        when "-h", "--help"
          out.puts USAGE
          return 0
        when "-r", "--require"
          path = args.shift
          if path.nil?
            err.puts "snap_diff doctor: #{arg} needs a file path"
            return 2
          end
          requires << path
        when /\A--require=(.+)\z/, /\A-r(.+)\z/
          requires << $1
        else
          err.puts "snap_diff doctor: unknown option #{arg.inspect}"
          return 2
        end
      end

      requires.each do |path|
        require File.expand_path(path)
      rescue StandardError, ScriptError => e
        err.puts "snap_diff doctor: could not require #{path} (#{e.class}: #{e.message})"
        return 2
      end

      checks = (doctor || Doctor.new).run
      print_checks(checks, out)
      checks.any?(&:fail?) ? 1 : 0
    end

    def self.print_checks(checks, out)
      out.puts "snap_diff doctor"
      out.puts
      checks.each do |check|
        out.puts "[#{check.status}] #{check.name}: #{Doctor.sanitize(check.summary)}"
        out.puts "       fix: #{Doctor.sanitize(check.fix)}" if check.fix
      end

      failed = checks.count(&:fail?)
      warned = checks.count { |check| check.status == :warn }
      out.puts
      if failed.zero?
        out.puts(warned.zero? ? "All checks passed." : "No blocking problems found (#{warned} warning(s)).")
      else
        out.puts "#{failed} check(s) failed, #{warned} warning(s). Fix the items marked [fail] above."
      end
    end
  end
end
