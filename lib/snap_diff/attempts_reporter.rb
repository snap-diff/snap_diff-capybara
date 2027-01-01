# frozen_string_literal: true

require "fileutils"
require "json"

require "snap_diff/comparison"
require "snap_diff/region"

module SnapDiff
  # The message a user reads when a page would not hold still.
  #
  # It used to be a bare list of attempt paths (#271). That made diagnosis a
  # matter of opening N PNGs and eyeballing them, and faced with that versus
  # `sleep 2`, sleep wins -- so the suite got SLOWER as a consequence of the
  # diagnosis being hard. The information needed was already here and thrown
  # away: every consecutive pair of attempts is compared, and that comparison
  # knows the region that changed.
  #
  # So name it, and hand over the escape hatch that removes the need to sleep.
  class AttemptsReporter
    # One place on the page that changed between attempts, and how many of
    # the attempt pairs it showed up in. `pairs == total` means it changed
    # EVERY time -- an animation, and `skip_area` is the fix. Fewer means the
    # page was still rendering there, and masking would hide a real change.
    # `dimensions` is the canvas its coordinates were measured on: two
    # captures of different sizes share no coordinate space.
    Area = Struct.new(:region, :pairs, :dimensions)

    def initialize(snapshot, comparison_options, stability_options = {})
      @snapshot = snapshot
      @comparison_options = comparison_options
      @wait = stability_options[:wait]
    end

    def generate
      # Sorted: `attempt_%02i` sorts lexically in capture order, and the
      # reader wants oldest-first regardless of what the glob hands back.
      attempts_screenshot_paths = @snapshot.find_attempts_paths.sort

      areas, notes, skipped_pairs = annotate_attempts(attempts_screenshot_paths)

      [
        "Could not get stable screenshot for '#{@snapshot.full_name}' within #{@wait}s " \
          "(#{attempts_screenshot_paths.size} attempts).",
        *diagnosis_lines(areas, skipped_pairs),
        *notes,
        *attempts_screenshot_paths
      ].join("\n")
    end

    def build_comparison_for(attempt_path, previous_attempt_path)
      Comparison.new(attempt_path, previous_attempt_path, @comparison_options)
    end

    private

    # Annotates each attempt with its diff against the next one -- and keeps
    # the regions, which is the whole point of #271.
    #
    # @return [Array(Array<Area>, Array<String>, Integer)] the clustered
    #   changed areas, the notes pairs that could not be measured add to the
    #   report, and how many pairs could not be measured.
    def annotate_attempts(attempts_screenshot_paths)
      measured = []
      notes = []
      skipped_pairs = 0
      previous_file = nil

      attempts_screenshot_paths.reverse_each do |file_name|
        if previous_file
          if File.exist?(previous_file)
            attempts_comparison = build_comparison_for(file_name, previous_file)

            if attempts_comparison.different?
              if attempts_comparison.dimensions_changed?
                notes << dimension_change_line(attempts_comparison, previous_file, file_name)
                skipped_pairs += 1
              elsif attempts_comparison.difference.failed_by
                notes << failed_comparison_line(attempts_comparison, previous_file, file_name)
                skipped_pairs += 1
              else
                move_annotated_base_image(attempts_comparison, previous_file)
                region = attempts_comparison.difference.region
                measured << [region, dimensions_of(attempts_comparison)] if region
              end
            else
              warn "[snap_diff] Some attempts was stable, but mistakenly marked as not: " \
                     "#{previous_file} and #{file_name} are equal"
            end

            FileUtils.rm(attempts_comparison.reporter.annotated_image_path, force: true)
          else
            notes << "  Skipped a pair: #{File.basename(previous_file)} is missing"
            skipped_pairs += 1
          end
        end

        previous_file = file_name
      end

      [cluster_by_canvas(measured), notes, skipped_pairs]
    end

    # Worst offender first: the area that changed in the most pairs is the
    # one to act on, and a stable order keeps the message diffable. Clustered
    # per canvas: coordinates taken from an 80x80 capture say nothing about
    # where they sit on a 100x100 one, and a share of the wrong image is worse
    # than no area line at all.
    def cluster_by_canvas(measured)
      measured
        .group_by { |_region, dimensions| dimensions }
        .flat_map do |dimensions, pairs|
          cluster(pairs.map(&:first)).each { |area| area.dimensions = dimensions }
        end
        .sort_by { |area| [-area.pairs, -area.region.size] }
    end

    # Images of different sizes are never annotated (Reporters::Default
    # returns before annotate_and_save_images), so the annotated baseline
    # this move consumes may not exist; neither does it for a comparison that
    # failed on a vanished capture. Move it only when it is there -- a move
    # that raises would replace the real diagnostic with an error about the
    # report itself.
    def move_annotated_base_image(comparison, previous_file)
      annotated_base_image_path = comparison.reporter.annotated_base_image_path
      FileUtils.mv(annotated_base_image_path, previous_file, force: true) if File.exist?(annotated_base_image_path)
    end

    def dimensions_of(comparison)
      images = comparison.difference.comparison
      comparison.driver.dimension(images.base_image) if images&.base_image
    end

    # Groups the per-pair regions into the places on the page they occupy: a
    # region that overlaps one we have already seen is the same place, moved
    # or resized, so the place grows to cover both.
    #
    # Merge every area the incoming region touches, not just the first.
    # A grew to overlap C only after absorbing B, so first-overlap-wins would
    # leave A and C as separate areas -- each then present in fewer pairs than
    # the whole, so a single animation reads as churn and no mask is offered.
    # Safe in the sense that it never invents a mask, but it withholds the one
    # suggestion this message exists to make.
    def cluster(regions)
      regions.each_with_object([]) do |region, areas|
        touching = areas.select { |area| area.region.intersect?(region) }
        if touching.empty?
          areas << Area.new(region, 1)
        else
          merged = touching.reduce(region) { |acc, area| union(acc, area.region) }
          pairs = touching.sum(&:pairs) + 1
          areas.reject! { |area| touching.include?(area) }
          areas << Area.new(merged, pairs)
        end
      end
    end

    def union(one, other)
      Region.from_edge_coordinates(
        [one.left, other.left].min,
        [one.top, other.top].min,
        [one.right, other.right].max,
        [one.bottom, other.bottom].max
      )
    end

    def diagnosis_lines(areas, skipped_pairs)
      return [] if areas.empty?

      total_pairs = areas.sum(&:pairs) + skipped_pairs
      lines = [
        "  The page kept changing in #{count(areas.size, "area")}, over #{count(total_pairs, "attempt pair")}:",
        *areas.map { |area| "    #{area_line(area, total_pairs)}" }
      ]
      # An area that changed in EVERY pair is animating. One that did not is
      # the page still rendering -- masking it would hide a real change. Both
      # verdicts assume every pair could have shown the area; a pair that was
      # never measured (a resize, a vanished capture) could not, and masking
      # would not settle it either. Keep the measurements, withhold the advice.
      return lines if skipped_pairs.positive?

      animating, settling = areas.partition { |area| area.pairs == total_pairs }

      [
        *lines,
        *animating_lines(animating),
        *settling_lines(settling, animating)
      ]
    end

    # A pair that changed dimensions is not one page that would not settle: the
    # two captures are of different-sized pages, so there is no region to mask
    # and nothing to annotate. Name the pair and the sizes, in the "WxH => WxH"
    # Reporters::Default uses.
    def dimension_change_line(comparison, previous_file, file_name)
      "  Dimensions have changed between attempts: #{comparison.reporter.dimension_change} " \
        "(#{File.basename(previous_file)} => #{File.basename(file_name)})"
    end

    # A comparison that failed without measuring a region -- a capture that
    # vanished before it was read -- still knows which input is gone. Its own
    # reporter says so; without that line the message would list attempt
    # paths with no explanation.
    def failed_comparison_line(comparison, previous_file, file_name)
      "  #{comparison.error_message.to_s.lines.first.to_s.chomp} " \
        "(#{File.basename(previous_file)} => #{File.basename(file_name)})"
    end

    def area_line(area, total_pairs)
      width, height = area.dimensions
      share = area.region.size.to_f / (width * height)

      "#{area.region.to_edge_coordinates.to_json} (left,top,right,bottom edges) " \
        "-- #{Reporters::Default.percent(share)} of the #{width}x#{height} image, " \
        "changed in #{area.pairs} of #{total_pairs} pairs"
    end

    # The escape hatch. Every coordinate here came off the comparison that
    # just ran -- never a placeholder, and never a knob nothing reads.
    def animating_lines(animating)
      return [] if animating.empty?

      skip_area = animating.map { |area| mask_coordinates(area.region) }
      skip_area = skip_area.first if skip_area.size == 1

      [
        "  Always the same area, in every pair: that is an animation, clock, carousel or live counter.",
        "  Exclude it and the page is stable without waiting:",
        "    assert_matches_screenshot #{@snapshot.full_name.to_s.inspect}, skip_area: #{skip_area.to_json}"
      ]
    end

    # A mask must COVER the region that moved, and it has to be pasteable.
    # Edge coordinates arrive as floats on some drivers/platforms, so round
    # OUTWARD -- floor the near edges, ceil the far ones. Truncating instead
    # would shave the right/bottom edge and leave the moving pixels exposed,
    # which is worse than suggesting nothing.
    # Round OUTWARD so the mask covers the region rather than shaving it, and
    # never emit an edge pair that collapses: Region carries WIDTH, and
    # `from_edge_coordinates` derives it as `right - left`, so a one-pixel-wide
    # change (a ticker digit, a caret) arrives here as left == right and would
    # be suggested as a mask of width 0 -- one that masks nothing, leaves the
    # page unstable, and tells the user to paste a fix that cannot work.
    def mask_coordinates(region)
      left, top, right, bottom = region.to_edge_coordinates
      left, top = left.floor, top.floor

      [left, top, [right.ceil, left + 1].max, [bottom.ceil, top + 1].max]
    end

    def settling_lines(settling, animating)
      return [] if settling.empty?

      subject = animating.empty? ? "D" : "The other #{count(settling.size, "area")}: d"

      [
        "  #{subject}ifferent areas at different times -- the page is still rendering, not animating in one place.",
        "  skip_area masks a fixed area and will not help here: settle the page first (a readiness",
        "  block on the assertion -- see docs/configuration.md) or raise wait:."
      ]
    end

    def count(number, noun)
      "#{number} #{noun}#{"s" unless number == 1}"
    end
  end
end
