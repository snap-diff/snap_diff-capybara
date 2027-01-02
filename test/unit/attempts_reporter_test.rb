# frozen_string_literal: true

require "test_helper"
require "snap_diff"
# Not on any entry point's require path: stable_screenshoter pulls it in
# lazily, at the moment a capture actually goes unstable.
require "snap_diff/attempts_reporter"
require "zlib"

module SnapDiff
  # Guard #2 from the v2 core-redesign acceptance contract (D8).
  #
  # The stability-failure path — unstable page -> UnstableImage raised ->
  # annotated diff artifacts on disk — had zero direct coverage: no test file
  # mentioned AttemptsReporter at all. These tests pin today's behavior
  # (raise from inside capture) before the redesign turns the failure into
  # data raised later at verify time.
  class AttemptsReporterTest < ActiveSupport::TestCase
    setup do
      @manager = SnapDiff::SnapManager.new(SnapDiff.config.root / "attempts_reporter_test")
      @manager.create_output_directory_for
    end

    teardown do
      @manager.cleanup!
    end

    # The suggested mask is pasted straight into a test file, so it must be
    # integers -- and it must COVER the region that moved. Float edges appear on
    # some drivers/platforms: CI produced [62.0,50.0,218.0,68.0] where macOS gave
    # integers, and the message's own regex silently failed to match. Truncating
    # would shave the right/bottom edge and leave the moving pixels exposed,
    # which is worse than suggesting nothing at all.
    # A chain: A touches B, B touches C, A does NOT touch C. First-overlap-wins
    # would leave two areas, each seen in fewer pairs than the chain as a whole,
    # so one animation reads as churn and no mask is offered.
    test "#cluster merges every transitively overlapping region into one area" do
      snap = attempt_snapshot("transitive_cluster", %i[a b])
      reporter = AttemptsReporter.new(snap, default_comparison_options, {wait: 2, stability_time_limit: 0.1})

      a = SnapDiff::Region.new(0, 0, 20, 10)    # 0..20
      c = SnapDiff::Region.new(30, 0, 20, 10)   # 30..50 -- does NOT touch a
      b = SnapDiff::Region.new(15, 0, 20, 10)   # 15..35 -- bridges them

      areas = reporter.send(:cluster, [a, c, b])

      assert_equal 1, areas.size, "the bridge should merge all three: #{areas.map { |x| x.region.to_edge_coordinates }.inspect}"
      assert_equal 3, areas.first.pairs, "a merged area keeps every pair it was seen in"
      edges = areas.first.region.to_edge_coordinates
      assert_operator edges[0], :<=, 0
      assert_operator edges[2], :>=, 50
    end

    test "#mask_coordinates yields integers that round OUTWARD to cover the region" do
      snap = attempt_snapshot("mask_rounding", %i[a b])
      reporter = AttemptsReporter.new(snap, default_comparison_options, {wait: 2, stability_time_limit: 0.1})
      # Region.new is (left, top, WIDTH, HEIGHT); edges land at
      # [62.4, 50.2, 279.5, 119.1], all four fractional.
      region = SnapDiff::Region.new(62.4, 50.2, 217.1, 68.9)

      coords = reporter.send(:mask_coordinates, region)

      assert_equal [62, 50, 280, 120], coords
      assert(coords.all?(Integer), "a pasted mask must not contain floats: #{coords.inspect}")
      assert_operator coords[0], :<=, region.left, "left edge must not shave the region"
      assert_operator coords[1], :<=, region.top, "top edge must not shave the region"
      assert_operator coords[2], :>=, region.right, "right edge must not shave the region"
      assert_operator coords[3], :>=, region.bottom, "bottom edge must not shave the region"
    end

    # A one-pixel-wide change (a ticker digit, a caret) yields left == right,
    # because Region carries WIDTH and `from_edge_coordinates` computes it as
    # `right - left`. Emitting those edges verbatim suggests a mask of width 0:
    # it masks NOTHING, the page still will not settle, and the user is told to
    # paste a fix that cannot work. That is the same "under-covers but looks
    # like it worked" failure the outward rounding above exists to prevent --
    # this is its degenerate case, which floor/ceil alone cannot reach.
    # Observed on CI: [216,52,216,65].
    test "#mask_coordinates never yields a mask that covers nothing" do
      snap = attempt_snapshot("mask_degenerate", %i[a b])
      reporter = AttemptsReporter.new(snap, default_comparison_options, {wait: 2, stability_time_limit: 0.1})
      # One column at x=216, thirteen rows tall: width 0 in Region terms.
      region = SnapDiff::Region.new(216, 52, 0, 13)

      left, top, right, bottom = reporter.send(:mask_coordinates, region)

      assert_operator right, :>, left, "a mask with right == left covers no pixels"
      assert_operator bottom, :>, top, "a mask with bottom == top covers no pixels"
      assert_equal [216, 52, 217, 65], [left, top, right, bottom]
      assert_operator SnapDiff::Region.from_edge_coordinates(left, top, right, bottom).width, :>=, 1
    end

    test "#generate returns the timeout message listing every attempt artifact" do
      snap = attempt_snapshot("unstable_message", %i[a b])

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2, stability_time_limit: 0.1}).generate

      assert_match(/Could not get stable screenshot for 'unstable_message' within 2s \(2 attempts\)/, message)
      snap.find_attempts_paths.each do |attempt_path|
        assert_includes message, attempt_path.to_s
      end
    end

    test "#generate overwrites later attempts with annotated diffs" do
      snap = attempt_snapshot("unstable_annotated", %i[a b])
      newest_attempt = Pathname.new(snap.find_attempts_paths.max)
      original_bytes = newest_attempt.binread

      AttemptsReporter.new(snap, default_comparison_options, {wait: 2, stability_time_limit: 0.1}).generate

      assert_predicate newest_attempt, :exist?
      assert_not_equal original_bytes, newest_attempt.binread,
        "each attempt after the first should be replaced by its annotated diff for debugging"
    end

    # End to end through StableScreenshoter: a page that never stabilizes
    # (every attempt differs from the previous one) times out, raises
    # UnstableImage from inside capture, and leaves annotated attempts behind.
    test "StableScreenshoter raises UnstableImage with annotated attempts when the page never stabilizes" do
      alternating_screenshoter = Class.new(SnapDiff::Screenshoter) do
        def take_screenshot(screenshot_path)
          @flip = !@flip
          FileUtils.mkdir_p(screenshot_path.dirname)
          FileUtils.cp(TEST_IMAGES_DIR / "#{@flip ? "a" : "b"}.png", screenshot_path)
        end
      end

      snap = @manager.snapshot("unstable_end_to_end")

      error = nil
      SnapDiff.config.stub(:screenshoter, alternating_screenshoter) do
        error = assert_raises(SnapDiff::UnstableImage) do
          StableScreenshoter
            .new({stability_time_limit: 0.05, wait: 0.2}, default_comparison_options)
            .take_comparison_screenshot(snap)
        end
      end

      assert_match(/Could not get stable screenshot for 'unstable_end_to_end' within 0.2s/, error.message)

      attempts = snap.find_attempts_paths
      assert_operator attempts.size, :>=, 2, "the unstable run must leave its attempt artifacts for debugging"
      # Attempts after the first are overwritten with annotated diffs.
      annotated_attempt = Pathname.new(attempts.max)
      assert_not_equal (TEST_IMAGES_DIR / "a.png").binread, annotated_attempt.binread
      assert_not_equal (TEST_IMAGES_DIR / "b.png").binread, annotated_attempt.binread
    end

    # --- #271: name the region that would not settle -----------------
    #
    # The whole point of the message. A bare list of attempt paths made the
    # user open N images and eyeball them; faced with that, `sleep 2` wins
    # and the suite gets slower because diagnosis was hard.

    test "#generate names the one area that changed in every attempt and suggests masking it" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = painted_attempt_snapshot("ticker", [
        {[10, 10, 40, 30] => "#ff0000"},
        {[10, 10, 40, 30] => "#00ff00"},
        {[10, 10, 40, 30] => "#0000ff"},
        {[10, 10, 40, 30] => "#ffff00"}
      ])

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/Could not get stable screenshot for 'ticker' within 2s \(4 attempts\)/, message)
      assert_match(/changed in 3 of 3 pairs/, message)
      assert_match(/Always the same area/, message)

      region = message[/The page kept changing in 1 area.*?\n\s*(\[[-\d.,]+\])/m, 1]
      assert region, "the message must print the measured region:\n#{message}"
      # THE requirement: the suggested command covers the region actually
      # measured. The printed coordinates are rounded outwards to integers
      # (a pasted mask must cover every changed pixel).
      edges = region.scan(/-?\d+(?:\.\d+)?/).map(&:to_f)
      mask = [edges[0].floor, edges[1].floor, edges[2].ceil, edges[3].ceil].join(",")
      assert_includes message, %(skip_area: [#{mask}])
      assert_includes message, %(assert_matches_screenshot "ticker", skip_area: [#{mask}])
    end

    test "#generate reports areas that move around as churn and does NOT suggest skip_area" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = painted_attempt_snapshot("churn", [
        {},
        {[5, 5, 20, 20] => "#ff0000"},
        {[5, 5, 20, 20] => "#ff0000", [50, 50, 70, 70] => "#00ff00"},
        {[5, 5, 20, 20] => "#ff0000", [50, 50, 70, 70] => "#00ff00", [5, 50, 20, 70] => "#0000ff"}
      ])

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/The page kept changing in 3 areas, over 3 attempt pairs/, message)
      assert_match(/Different areas at different times/, message)
      assert_match(/skip_area masks a fixed area and will not help here/, message)
      assert_no_match(/skip_area: \[/, message,
        "a region that only changed once is not an animation -- masking it would hide a real render")
    end

    test "#generate reports each area with its share of the image, in the #264 vocabulary" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = painted_attempt_snapshot("vocabulary", [
        {[0, 0, 40, 40] => "#ff0000"},
        {[0, 0, 40, 40] => "#00ff00"}
      ])

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/\(left,top,right,bottom edges\)/, message)
      assert_match(/of the 80x80 image/, message)
      assert_match(/%/, message)
    end

    # Images of different sizes are never annotated, so there is no annotated
    # baseline to move: the move used to raise Errno::ENOENT, which replaced
    # the real diagnostic (a dimension change between attempts) with an error
    # about the report itself.
    test "#generate reports a dimension change between attempts instead of raising ENOENT" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = sized_attempt_snapshot("resized", [[80, 80], [80, 60]])

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/Could not get stable screenshot for 'resized' within 2s \(2 attempts\)/, message)
      assert_match(/Dimensions have changed between attempts: 80x60 => 80x80/, message)
      assert_match(/\(resized\.attempt_01\.png => resized\.attempt_00\.png\)/, message)
      snap.find_attempts_paths.each do |attempt_path|
        assert_includes message, attempt_path.to_s
      end
    end

    # The resize is the newest pair, so it is seen before the pixel pair that
    # actually produced a region. A dimension-change result has no region of
    # its own to measure, and its canvas must not become the one every other
    # pair's share is computed against.
    test "#generate measures a region on the canvas of the pair that produced it" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = painted_attempts_snapshot("mixed_sizes", [
        [80, 80, {[10, 10, 30, 30] => "#ff0000"}],
        [80, 80, {[10, 10, 30, 30] => "#00ff00"}],
        [100, 100, {[10, 10, 30, 30] => "#0000ff"}]
      ])

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/The page kept changing in 1 area, over 2 attempt pairs/, message)
      assert_match(/of the 80x80 image, changed in 1 of 2 pairs/, message)
      assert_no_match(/100x100 image/, message)
      assert_match(/Dimensions have changed between attempts: 100x100 => 80x80/, message)
      # The resize is not a pair the measured area changed in, so "every pair"
      # -- and the mask that follows from it -- would be a false promise.
      assert_no_match(/Always the same area/, message)
      assert_no_match(/skip_area: \[/, message)
    end

    # Two resizes apart: each measured pair has its own canvas, and a share of
    # the image has to be taken against the one its coordinates came from.
    test "#generate reports each canvas's areas against that canvas's size" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = painted_attempts_snapshot("two_canvases", [
        [80, 80, {[10, 10, 30, 30] => "#ff0000"}],
        [80, 80, {[10, 10, 30, 30] => "#00ff00"}],
        [100, 100, {[10, 10, 30, 30] => "#0000ff"}],
        [100, 100, {[10, 10, 30, 30] => "#ffff00"}]
      ])

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/The page kept changing in 2 areas, over 3 attempt pairs/, message)
      assert_match(/of the 80x80 image, changed in 1 of 3 pairs/, message)
      assert_match(/of the 100x100 image, changed in 1 of 3 pairs/, message)
      assert_match(/Dimensions have changed between attempts: 100x100 => 80x80/, message)
    end

    # A capture that is gone by the time its pair is compared is the reason
    # the comparison failed, and the report is the only place that can say so.
    test "#generate names the comparison that failed on a vanished capture" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = attempt_snapshot("vanished_capture", %i[a b])
      reporter_class = Class.new(AttemptsReporter) do
        def build_comparison_for(attempt_path, previous_attempt_path)
          comparison = super
          FileUtils.rm_f(previous_attempt_path)
          comparison
        end
      end

      message = reporter_class.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/Cannot compare, missing: baseline .*vanished_capture\.attempt_01\.png/, message)
      assert_match(/\(vanished_capture\.attempt_01\.png => vanished_capture\.attempt_00\.png\)/, message)
    end

    test "#generate notes an attempt that is missing when its pair comes up" do
      skip "VIPS not present. Skipping VIPS driver tests." unless defined?(Vips)
      snap = @manager.snapshot("missing_attempt")
      attempt_path = snap.next_attempt_path!
      FileUtils.mkdir_p(attempt_path.dirname)
      write_painted_png(attempt_path, {}, 80, 80)
      vanished_path = snap.next_attempt_path!
      File.symlink(vanished_path.sub_ext(".gone.png").to_s, vanished_path)

      message = AttemptsReporter.new(snap, default_comparison_options, {wait: 2}).generate

      assert_match(/Skipped a pair: missing_attempt\.attempt_01\.png is missing/, message)
    end

    private

    # Writes an 80x80 white PNG with the given rectangles painted on, using
    # only the stdlib -- the test images must not depend on a comparison
    # driver that 2.1 removes.
    def write_painted_png(path, rectangles, width = 80, height = 80)
      pixels = Array.new(height) { Array.new(width) { [255, 255, 255] } }
      rectangles.each do |(left, top, right, bottom), color|
        rgb = color.delete("#").scan(/../).map { |hex| hex.to_i(16) }
        (top...bottom).each do |y|
          (left...right).each do |x|
            pixels[y][x] = rgb
          end
        end
      end

      raw = +""
      pixels.each do |row|
        raw << "\x00"
        row.each { |px| raw << px.pack("C3") }
      end

      chunk = ->(type, data) {
        [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
      }
      png = "\x89PNG\r\n\x1a\n".b
      png << chunk.call("IHDR", [width, height, 8, 2, 0, 0, 0].pack("NNCCCCC"))
      png << chunk.call("IDAT", Zlib::Deflate.deflate(raw))
      png << chunk.call("IEND", "")
      File.binwrite(path, png)
    end

    # Builds a snapshot with one attempt file per fixture, oldest first.
    def attempt_snapshot(name, fixtures)
      @manager.snapshot(name).tap do |snap|
        fixtures.each do |fixture|
          attempt_path = snap.next_attempt_path!
          FileUtils.mkdir_p(attempt_path.dirname)
          FileUtils.cp(fixture_image_path_from(fixture), attempt_path)
        end
      end
    end

    # Builds a snapshot whose attempts are plain white images of the given
    # [width, height] sizes, oldest first.
    def sized_attempt_snapshot(name, sizes)
      @manager.snapshot(name).tap do |snap|
        sizes.each do |width, height|
          attempt_path = snap.next_attempt_path!
          FileUtils.mkdir_p(attempt_path.dirname)
          write_painted_png(attempt_path, {}, width, height)
        end
      end
    end

    # Builds a snapshot whose attempts are 80x80 white images with the given
    # rectangles painted on. One entry per attempt, oldest first; rectangles
    # are {[left, top, right, bottom] => "#rrggbb"}.
    def painted_attempt_snapshot(name, rectangles_per_attempt)
      painted_attempts_snapshot(name, rectangles_per_attempt.map { |rectangles| [80, 80, rectangles] })
    end

    # The same, with a canvas size per attempt: [width, height, rectangles].
    def painted_attempts_snapshot(name, specs)
      @manager.snapshot(name).tap do |snap|
        specs.each do |width, height, rectangles|
          attempt_path = snap.next_attempt_path!
          FileUtils.mkdir_p(attempt_path.dirname)
          write_painted_png(attempt_path, rectangles, width, height)
        end
      end
    end
  end
end
