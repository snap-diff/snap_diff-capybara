# frozen_string_literal: true

# 2.0-only test scaffolding for the legacy surface: these suites exercise the
# APIs 2.1 removes on purpose, so they silence the announcement channels the
# test_helper Warning guard would otherwise raise on. Deleted with the rest of
# test/legacy in the 2.1 cleanup -- the canonical suite never reaches any of
# this.
SnapDiff::Deprecation.suppress_migration_notice!
SnapDiff::Removal.suppress!
