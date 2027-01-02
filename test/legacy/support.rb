# frozen_string_literal: true

# 2.0-only test scaffolding for the legacy surface: these suites exercise the
# APIs 2.1 removes on purpose, so they silence the announcement channels the
# test_helper Warning guard would otherwise raise on. Deleted with the rest of
# test/legacy in the 2.1 cleanup -- the canonical suite never reaches any of
# this.
SnapDiff::Deprecation.suppress_migration_notice!
SnapDiff::Removal.suppress!

module LegacyTestSupport
  # SCREENSHOT_DRIVER picks the 2.0 backend from CI. Only the 2.0 line has a
  # driver setting to apply it to; the 2.1 tree deletes this file and
  # libvips is the only backend.
  def self.select_env_driver
    SnapDiff.config.driver = ENV.fetch("SCREENSHOT_DRIVER", "chunky_png").to_sym
  end
end
