# frozen_string_literal: true

require "fileutils"
require "vips"

module SnapDiffBenchmark
  # Deterministic image inputs for the benchmark run, generated once into a
  # scratch directory from the committed 800x600 app screenshot fixture.
  # Nothing is downloaded and nothing varies between runs, so every run
  # measures the same pixels.
  class Fixtures
    SOURCE = File.expand_path("../../test/fixtures/app/doc/screenshots/linux/cuprite/index.png", __dir__)
    TYPICAL = [800, 600].freeze
    LARGE = [2880, 1800].freeze

    # A small change at (400, 300), covered by SMALL_SKIP_AREA so a masked
    # comparison can be measured on the same pair.
    SMALL_DIFF_BOX = [400, 300, 8, 8].freeze
    SMALL_SKIP_AREA = [380, 280, 60, 60].freeze
    # A change covering ~30% of the page.
    BLOCK_DIFF_BOX = [100, 100, 500, 300].freeze
    LARGE_DIFF_BOX = [1410, 890, 16, 16].freeze
    LARGE_SKIP_AREA = [1400, 880, 36, 36].freeze

    attr_reader :dir, :cold_roots

    # `cold_roots` is how many never-queried directories the baseline lookup
    # benchmark needs: one per measured and warmup call.
    def initialize(dir, cold_roots:)
      @dir = dir
      @cold_roots = cold_roots
      @paths = {}
    end

    def prepare!
      raise "#{SOURCE} is missing: the benchmark needs the committed app screenshot fixture" unless File.exist?(SOURCE)

      FileUtils.mkdir_p(dir)
      write(:typical, typical, compression: 6)
      write(:typical_reencoded, typical, compression: 0)
      write(:typical_changed, painted(typical, SMALL_DIFF_BOX, [255, 0, 0, 255]))
      write(:typical_block_changed, painted(typical, BLOCK_DIFF_BOX, [0, 255, 0, 255]))
      write(:typical_resized, typical.crop(0, 0, TYPICAL[0], TYPICAL[1] - 20))
      # An equal pair with its own file names, so the reporter's cleanup of
      # this no-difference comparison cannot delete the changed pairs'
      # annotation images.
      write(:equal, typical, compression: 6)
      write(:equal_base, typical, compression: 6)
      write(:large, large, compression: 6)
      write(:large_reencoded, large, compression: 0)
      write(:large_changed, painted(large, LARGE_DIFF_BOX, [255, 0, 255, 255]))

      raise "fixture generation did not produce distinct encodings" if File.size(self[:typical]) == File.size(self[:typical_reencoded]) &&
        FileUtils.compare_file(self[:typical], self[:typical_reencoded])

      cold_roots.times { |i| FileUtils.mkdir_p(cold_root(i)) }
      self
    end

    def [](key) = @paths.fetch(key)

    # A directory `Vcs.git_root_for` has never been asked about, so the
    # lookup is guaranteed to be a cache miss.
    def cold_root(index) = File.join(dir, "cold_roots", index.to_s)

    # The small 80x80 comparison pair the gem's own comparison tests use.
    def small_pair
      base = File.expand_path("../../test/fixtures/images", __dir__)
      [File.join(base, "a.png"), File.join(base, "b.png")]
    end

    private

    def typical
      @typical ||= begin
        image = Vips::Image.new_from_file(SOURCE).colourspace(:srgb)
        image = image.bandjoin(255) if image.bands == 3
        image
      end
    end

    def large
      @large ||= typical.resize(LARGE[0].to_f / TYPICAL[0], vscale: LARGE[1].to_f / TYPICAL[1])
    end

    # `rectangle` is [x, y, width, height]; the fill colour has one band per
    # band of the image, as libvips requires.
    def painted(image, rectangle, colour)
      image.draw_rect(colour, rectangle[0], rectangle[1], rectangle[2], rectangle[3], fill: true)
    end

    def write(key, image, **options)
      path = File.join(dir, "#{key}.png")
      image.write_to_file(path, **options)
      @paths[key] = path
    end
  end
end
