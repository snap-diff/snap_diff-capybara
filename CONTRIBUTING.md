# Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/snap-diff/snap_diff-capybara.
This project is intended to be a safe, welcoming space for collaboration, and contributors are expected
to adhere to the [Contributor Covenant](CODE_OF_CONDUCT.md) code of conduct.

## Development Setup

### Prerequisites

- **Ruby 3.2+** (the project tests against 3.2–4.0)
- **libvips 8.9+** — required. It is the only image backend, and `ruby-vips` is a runtime dependency of the gem. Install the system library with:
  - macOS: `brew install vips`
  - Ubuntu: `sudo apt-get install libvips-dev`
- **Chrome** (for integration tests with `selenium_chrome_headless` or `cuprite`)

### First-time setup

```bash
bin/setup
```

This installs gem dependencies and prepares the development environment.

### Where the code lives

- **`lib/snap_diff/` is the canonical implementation.** New code goes here, under the `SnapDiff::` namespace — that is the API [docs/snapdiff.md](docs/snapdiff.md) documents.
- `lib/capybara/screenshot/diff.rb` and `lib/capybara_screenshot_diff{,/*}.rb` are the **v1 require paths**, kept as one-line alias entries that load the canonical files. `lib/snap_diff/compat.rb` is the **compatibility surface** (the eager `CapybaraScreenshotDiff` / `Capybara::Screenshot::Diff` aliases and the raising stubs for `driver` / `shift_distance_limit`); `test/unit/compat_surface_test.rb` pins it and `test/unit/removed_surface_test.rb` pins that the deleted trees stay deleted. Touch them only to keep that contract — new behaviour never belongs there.
- `lib/capybara-screenshot-diff.rb` is the Bundler entry point for the published gem name (both names ship identical content), not part of the v1 tree.
- `test/unit/`, `test/integration/` — unit tests and the browser-driven pipeline tests.
- [docs/architecture.md](docs/architecture.md) maps every component to its file and explains the capture → compare → report flow.

### Running tests

```bash
# All tests
rake test

# Unit tests only (faster, no browser required)
rake test:unit

# Integration tests (require a browser)
rake test:integration

# Everything that must still pass once the v1 surface is deleted in 2.1
rake test:canonical

# With SimpleCov (what CI's Functional Test job runs)
COVERAGE=1 rake test

# Run specific test file
ruby -Ilib:test test/unit/image_compare_test.rb

# Run with a specific Capybara driver (integration tests)
CAPYBARA_DRIVER=cuprite rake test:integration

# Record new baseline screenshots (integration tests)
RECORD_SCREENSHOTS=1 bin/dtest

# Performance benchmarks (see docs/benchmarks.md)
rake test:benchmark
```

### Coverage

CI's Functional Test job runs the suite with `COVERAGE=enabled`. SimpleCov is configured in
`test/test_helper.rb`, which also holds the line/branch minimums the job enforces — a drop below
them fails the run, same as a failing test. The percentages are posted to the job summary and the
HTML report is uploaded as the `coverage` artifact (even when the job fails).

```bash
COVERAGE=1 rake test    # or: rake coverage — writes coverage/index.html
```

### Docker testing

Use Docker for reproducible CI-matching test runs:

```bash
bin/dtest                     # Run all tests in Docker
bin/dtest test/integration/   # Run specific directory
```

See [docs/docker-testing.md](docs/docker-testing.md) for details.

### Linting

```bash
# Ruby linting (Standard Ruby)
bundle exec standardrb

# Auto-fix
bundle exec standardrb --fix
```

## CI: a green PR does not always mean a green master

CI is tiered to stay inside free-tier Actions minutes and lives in one
workflow, `.github/workflows/test.yml`, so `CI Gate` can be a single required
check covering both tests and lint. On `master` the `Test` push trigger is
**path-filtered** (Ruby files, gemfiles, the gemspec, `gems.rb`, the
workflows/actions, README, docs), so a push touching none of those triggers
nothing. On pull requests the filter lives in the `Relevant paths` job
instead: a PR touching only files outside the filter (say `CONTRIBUTING.md`)
still gets a `CI Gate` pass — a path-filtered trigger would leave the required
check pending and block the merge — while `Test`, the `compat` lane and
`Ruby & YAML` lint skip. (`README.md` and `docs/**` are inside the filter, so
those changes still run the suite.)

What runs where:

| Trigger | Jobs |
|---------|------|
| Every PR push (unfiltered) | `Relevant paths` (~15 s), then `Test` and the `compat` lane (Ruby/gemfile/workflow change or `full-ci`), `Ruby & YAML` lint (Ruby/YAML change), then `CI Gate` |
| Every matching `master` push | `Test` (full suite, Ruby 4.0 / Rails 8.1, vips, coverage, failure screenshots), `Test Ruby & Rails (compat)` — three cells: Ruby 3.2/7.1 (the gemspec floor), 3.4/7.2, 3.4/8.0 — and `CI Gate` |
| PR carrying the **`full-ci`** label | the full `Test Ruby & Rails` matrix (13 cells, including the experimental edge cell and Ruby 3.2), `Test Drivers` (6 cells), `Test JRuby`; the `compat` lane is skipped because the full matrix already contains those cells |
| Weekly cron and manual dispatch | the full matrix, `Test Drivers`, `Test JRuby`, and `Test Report Upload` (dispatch only) |

**A green PR now means the same thing as a green `master` push**: a pull
request runs every job a merge to `master` runs — `Test` and the three-cell
`compat` lane, plus `Ruby & YAML` lint, which only PRs run — so a
Ruby/Rails-floor breakage shows up on the PR instead of on `master`. The
`compat` lane costs about two machine-minutes per cell, and superseded pushes
are cancelled. The full version matrix, the driver matrix and JRuby stay off
ordinary PRs and wait for the weekly drift run unless you ask for them.

**Add `full-ci` by hand** when a change is version-sensitive and you want the
answer before merging rather than after: anything conditional on `defined?`,
`respond_to?` or `RUBY_VERSION`, anything touching subprocess or environment
handling, and anything you would be surprised to see break on JRuby.

The `Test` job uses the setup action's uncached apt path on purpose: that is the
direct-after-checkout path a new contributor hits, and it is the reason no
separate minimal-setup job exists anymore.

The full matrix is a **13-cell set** (the 3×4 cross product minus Ruby 4.0 ×
Rails 7.1, plus the Ruby 4.0 edge-Rails cell and a Ruby 3.2 / Rails 7.1 floor
cell, ~36 min) and only runs on the weekly cron, dispatch or `full-ci`; the
compat lane keeps three representative pairs and runs on PRs as well as
`master` (~2 min per cell, in parallel after `Test`). Combinations outside
both are not proven on every merge; that is the trade.

**Branch protection:** require the single **`CI Gate`** check on `master`.
Its name does not change when the matrix changes shape, it passes when the
optional tiers are skipped, and it reports on every PR — including docs-only
ones — because path skipping happens inside the workflow. It also covers lint,
so there is no second required check to keep in sync. A merge queue would need
a `merge_group` trigger added to `test.yml`, with the `test` job's
`pull-requests: write` and `id-token: write` permissions restricted for that
event, since queued fork code would otherwise run with them.

Two things about reading CI results here:

- **`cancelled` is not a pass.** It means a later push superseded the run, or
  fail-fast killed the cell before it reported. It occupies the same slot as a
  verdict while carrying none — a JRuby lane sat broken for 15 consecutive runs
  looking exactly like this.
- **After merging, check `master`.** `gh run list --branch master --workflow Test
  --limit 1`. A red `master` blocks the next merge. Pass `--workflow Test`: without
  it you get whichever workflow ran last, which has already reported a Dependabot
  success while `Test` was failing on the same commit.

## Coding Conventions

### Style

This project uses [Standard Ruby](https://github.com/standardrb/standard) for consistent formatting. Run `bundle exec standardrb --fix` before committing.

### Ruby version compatibility

The gem supports Ruby 3.2 through 4.0 (including JRuby). When adding features:
- Avoid syntax or APIs that are only available in newer Ruby versions
- Test with the full matrix (see `.github/workflows/test.yml`)
- Be mindful of JRuby compatibility (no C extensions, avoid platform-specific code)

### Naming conventions

- **Classes/modules:** `CamelCase` (Ruby convention)
- **Methods:** `snake_case`
- **Test files:** `snake_case_test.rb` (matching the class they test)
- **Screenshot names:** descriptive, kebab-case or snake_case

### Architecture patterns

- **Value objects** — immutable data carriers (e.g., `ComparisonResult`, `Comparison::Images`, `Region`)
- **Layered comparison** — fast-then-slow strategy in `SnapDiff::Comparison` (byte → pixel → region)
- **One image backend** — `SnapDiff::Drivers::VipsDriver`. 2.1 removed the driver abstraction; do not reintroduce a strategy layer around it
- **Thread safety** — thread-local state for per-test data, mutex for shared state
- **Test doubles** — use `TestDoubles::TestDriver` and `TestDoubles::TestPath` (see `test/support/test_doubles.rb`)

### What to avoid

- **Service objects** — this codebase prefers explicit method calls over service object wrappers
- **Global state mutation at runtime** — configuration should be set once before tests
- **Monkey-patching** — prefer composition over patching Capybara internals

## Pull Request Guidelines

### Before submitting

1. **Run the full test suite** — `rake test` should pass
2. **Run the linter** — `bundle exec standardrb` should pass
3. **Add tests** for new functionality or bug fixes
4. **Update docs** if changing behavior or adding features
5. **Update CHANGELOG.md** under the `[Unreleased]` section

### PR description

Include:
- **What** changed (one-line summary)
- **Why** it changed (motivation, related issue)
- **How** it was tested
- **Screenshots** if the change affects visual output

### Review process

1. A maintainer will review your PR
2. Address review feedback with additional commits (no force-pushing)
3. Once approved, a maintainer will merge

### Testing guidelines

- **Unit tests** go in `test/unit/` and test a single class in isolation. Use test doubles from `test/support/test_doubles.rb` rather than testing with real image files or browsers.
- **Integration tests** go in `test/integration/` and exercise the full capture → compare → report pipeline with a real browser. These are slower and require Chrome.
- **Driver contract tests** (`test/support/driver_contract_tests.rb`) pin the interface `Comparison`, `ImagePreprocessor`, `Screenshoter` and `AnnotationService` all call on `VipsDriver` — signatures, arity, and `load_images` slot order. It is no longer a *shared* contract (2.1 left one backend), but drift in any of those would break the callers silently. Extend it when you change a method the callers use.
- **Test environment isolation:** each unit test snapshots and restores `SnapDiff.config` by instance variable. Don't mutate global config outside of setup/teardown.

## Adding a New Reporter

1. Create `lib/snap_diff/reporters/new_reporter.rb`
2. Implement `record(assertions)`, `finalize` and `summary` — see [Custom reporters](docs/snapdiff.md#custom-reporters)
3. Register with `SnapDiff::Reporting.register(MyReporter.new)` (appending to `.reporters` directly skips the lock)
4. Add tests in `test/unit/reporters/`

## Adding a New Config Option

1. Add the name to `SnapDiff::Config::SETTINGS` and set its default in `#initialize` in
   `lib/snap_diff/config.rb` — stored defaults are evaluated once at require time, never lazily
   (`test/unit/config_default_timing_test.rb` pins this)
   — the v1 holders' delegators are generated from `SETTINGS` in `lib/snap_diff/compat.rb`, so
   nothing else has to list the new name
2. Document it in [docs/configuration.md](docs/configuration.md)

## Docs That Must Stay in Sync

- [README.md](README.md) — the user-facing tour and quick start
- [docs/snapdiff.md](docs/snapdiff.md) — the canonical API reference; what new code should be written against
- [docs/configuration.md](docs/configuration.md) — every setting and its default
- [docs/architecture.md](docs/architecture.md) — internals, when component boundaries move

## Releasing

To release a new version:

1. Update the version number in [lib/snap_diff/version.rb](lib/snap_diff/version.rb) — the
   only place it lives; the gemspec reads it from there
2. Update [CHANGELOG.md](CHANGELOG.md) with the new version and date
3. Go to [Actions → Release](https://github.com/snap-diff/snap_diff-capybara/actions/workflows/release.yml),
   click **Run workflow** and enter the version number. The workflow verifies the version
   against `lib/`, tests, tags, publishes **both** gem names, and creates the GitHub Release.

**Do not use `rake release`.** It is inherited from `bundler/gem_tasks` and publishes only
`capybara-screenshot-diff`, skipping the `snap_diff-capybara` mirror — the two gems must
never diverge in version. The full runbook, including the trusted-publishing prerequisites
and what to do when a run fails halfway, is in [docs/RELEASE_PREP.md](docs/RELEASE_PREP.md).
