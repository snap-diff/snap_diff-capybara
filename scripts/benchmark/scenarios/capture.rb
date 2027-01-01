# frozen_string_literal: true

require "fileutils"

module SnapDiffBenchmark
  module Scenarios
    # The screenshot capture/save path without a browser: what the gem does
    # with a screenshot once the browser driver has handed the PNG over --
    # load it, crop it, re-save it -- and what moving the capture into the
    # snapshot directory costs. The browser capture itself is exercised by
    # `rake test:integration` and is deliberately left out so the numbers
    # here are deterministic.
    module Capture
      def self.run(harness, fixtures)
        # Screenshoter#process_screenshot asks the browser driver whether it
        # is selenium on macOS; a rack_test session answers "no" without a
        # browser being present.
        Capybara.app = ->(_env) { [200, {"content-type" => "text/plain"}, ["ok"]] }
        Capybara.current_driver = :rack_test

        output = File.join(fixtures.dir, "captured.png")
        screenshoter = SnapDiff::Screenshoter.new({}, {driver: :vips})
        cropper = SnapDiff::Screenshoter.new({crop: SnapDiff::Region.new(0, 0, 800, 500)}, {driver: :vips})
        written = ->(_) { File.size(output).positive? }

        harness.measure("process_screenshot 800x600 PNG", expect: written) do
          screenshoter.process_screenshot(fixtures[:typical], output)
        end

        harness.measure("process_screenshot 800x600 PNG with crop", expect: written) do
          cropper.process_screenshot(fixtures[:typical], output)
        end

        harness.measure("process_screenshot 2880x1800 PNG", expect: written) do
          screenshoter.process_screenshot(fixtures[:large], output)
        end

        manager = SnapDiff::SnapManager.new(File.join(fixtures.dir, "snapshots"))
        snap = manager.path_for("bench/page")
        captured_size = File.size(fixtures[:typical])

        harness.measure("provision_snap_with copies the capture into the snapshot dir",
          expect: ->(_) { File.size(snap.path) == captured_size }) do
          manager.provision_snap_with(snap, fixtures[:typical])
        end

        harness.measure("SnapManager#snapshot path computation",
          expect: ->(snap) { snap.path.to_s.end_with?("/bench/page.png") }) do
          manager.path_for("bench/page")
        end
      end
    end
  end
end
