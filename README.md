[![Gem Version](https://badge.fury.io/rb/snap_diff-capybara.svg)](https://rubygems.org/gems/snap_diff-capybara)
[![Gem Downloads](https://img.shields.io/gem/dt/capybara-screenshot-diff.svg)](https://rubygems.org/gems/capybara-screenshot-diff)
[![Test](https://github.com/snap-diff/snap_diff-capybara/actions/workflows/test.yml/badge.svg)](https://github.com/snap-diff/snap_diff-capybara/actions/workflows/test.yml)
[![DeepWiki](https://img.shields.io/badge/DeepWiki-snap--diff%2Fsnap__diff--capybara-blue.svg?logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIyNCIgaGVpZ2h0PSIyNCIgdmlld0JveD0iMCAwIDI0IDI0IiBmaWxsPSJub25lIiBzdHJva2U9IndoaXRlIiBzdHJva2Utd2lkdGg9IjIiIHN0cm9rZS1saW5lY2FwPSJyb3VuZCIgc3Ryb2tlLWxpbmVqb2luPSJyb3VuZCI+PHBhdGggZD0iTTEyIDJhMTAgMTAgMCAxIDAgMCAyMCAxMCAxMCAwIDAgMCAwLTIweiIvPjxwYXRoIGQ9Ik0xMiA2djEyIi8+PHBhdGggZD0iTTYgMTJoMTIiLz48L3N2Zz4=)](https://deepwiki.com/snap-diff/snap_diff-capybara)

# SnapDiff

Stop shipping UI bugs. Take screenshots in your Capybara tests, commit baselines to git, and let CI catch visual regressions in pull requests — no cloud service, no subscription, runs entirely in your test suite.

[![SnapDiff Web UI](docs/images/snap_diff_web_ui.png)](#web-ui-for-reviewing-screenshot-changes)

**Why this gem?** Baselines live in git — review UI changes in pull requests like you review code. Runs offline, works in CI, zero vendor lock-in. Unlike Percy/Chromatic (paid SaaS), nothing to sign up for. Unlike BackstopJS, no Node required.

> **2.1 removed the v1 implementation and the driver abstraction.** Everything lives under `SnapDiff` now. The ChunkyPNG driver, the `driver:` setting and `shift_distance_limit` are gone; libvips is the only backend, and `ruby-vips` is a runtime dependency of the gem. The old `Capybara::Screenshot::Diff` / `CapybaraScreenshotDiff` names and the v1 require paths still load as same-object aliases of `SnapDiff`, and the removed `driver` / `shift_distance_limit` setters raise an `ArgumentError` naming the replacement instead of disappearing silently. 2.0 was the transitional release where everything that died warned. Coming from 1.x or 2.0? The [upgrade guide](docs/UPGRADING.md) has the change list.
>
> The gem is published under two names — [`snap_diff-capybara`](https://rubygems.org/gems/snap_diff-capybara) (matching this repository) and [`capybara-screenshot-diff`](https://rubygems.org/gems/capybara-screenshot-diff) — with identical content and versions. Install either; don't install both.

## Install

Add the gem and its image backend to your Gemfile:

```ruby
# Gemfile
gem "snap_diff-capybara", "~> 2.0.0"   # 2.0.0 is out; ~> 2.0.0 tracks 2.0.x
# ruby-vips is a runtime dependency since 2.1; libvips itself is a system package (below)
```

`"~> 2.0.0"` resolves to 2.0.0 and later 2.0.x releases, never 2.1 (a looser `"~> 2.0"`
would also admit 2.1). Swap in `gem "capybara-screenshot-diff", "~> 2.0.0"` if you already
use that name — both publish identical content.

**Backend prerequisite:** `ruby-vips` is a thin wrapper and needs libvips installed first:

```bash
# macOS
brew install vips
# Debian / Ubuntu
sudo apt-get install libvips-dev
```

Then run `bundle install`. Without the system library and gem, comparisons fail with
`Wrong adapter nil. Available adapters: []` or a `ruby-vips` load error — see
[Troubleshooting](#troubleshooting).

> **Browser driver:** browser-based setups use Selenium. Rails system tests already have
> `selenium-webdriver`; outside Rails, add `gem "selenium-webdriver"` to the Gemfile (see the
> RSpec, Cucumber and Non-Rails Capybara examples).

## Choose your setup

Each example is a complete minimal setup: the exact `require`, assertion mixin or matcher,
pinned browser dimensions, and the test command.

| Your setup | Example | Run tests with |
|------------|---------|----------------|
| Rails + Minitest | [Rails / Minitest](docs/snapdiff.md#minitest) | `bin/rails test:system` |
| RSpec | [RSpec](docs/snapdiff.md#rspec) | `bundle exec rspec` |
| Cucumber | [Cucumber](docs/snapdiff.md#cucumber) | `bundle exec cucumber` |
| Non-Rails Capybara | [Non-Rails Capybara](docs/snapdiff.md#non-rails-capybara) | `bundle exec ruby -Itest test/homepage_test.rb` |

## Quick Start (5 minutes)

The Rails + Minitest setup, end to end. Already using Capybara for system tests? Add the gem
and you're ready. New to system tests? See
[Rails System Testing guide](https://guides.rubyonrails.org/testing.html#system-testing).

**1. Load the Minitest integration** in `test/test_helper.rb`:

```ruby
require "snap_diff/integrations/minitest"
```

**2. Include the assertions and pin the browser** in `test/application_system_test_case.rb`:

```ruby
require "test_helper"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [1400, 1400]

  include SnapDiff::Minitest::Assertions   # also includes SnapDiff::DSL
end
```

**3. Write a test** in `test/system/homepage_test.rb`:

```ruby
require "application_system_test_case"

class HomepageTest < ApplicationSystemTestCase
  test "homepage" do
    visit "/"
    assert_matches_screenshot "homepage"
  end
end
```

> **Both `require` lines and the pinned dimensions matter.** `driven_by` is not decoration in
> a pixel-diffing suite: without it Rails uses a visible browser at whatever size and pixel
> ratio the machine gives it, so the same page that captures as 1400x1257 now captures as
> 2800x1610 and fails with `Dimensions have changed`. Rails does not autoload `test/`, so
> dropping either `require` raises `NameError: uninitialized constant`.

`SnapDiff::Minitest::Assertions` already includes `SnapDiff::DSL`, so no separate include is
needed. (`screenshot` still works as a shorthand, and is safe to override in your own helpers
— the gem no longer calls it internally.)

### First run: record, commit, compare

Baselines are read from **git** (`git show HEAD:<path>`), not from your working directory. A
screenshot with no *committed* baseline is therefore recorded, not compared — the first run
always passes.

**1. Record baselines** with the task that runs system tests:

```bash
bin/rails test:system
```

The first run names every capture as a new, uncompared screenshot:

```text
[snap_diff] No committed baseline for doc/screenshots/homepage.png -- nothing was compared. Commit it to enable comparison.
[snap_diff] 0 verified, 0 changed, 1 new (not verified). NOTHING WAS VERIFIED -- no screenshot was compared to a committed baseline.
```

**2. Verify and commit the baselines:**

```bash
git status                                     # doc/screenshots/homepage.png is untracked
git add doc/screenshots/homepage.png
git commit -m "chore: add screenshot baselines"
```

Before staging, `git status` lists the new PNGs; check that the `[snap_diff]` summary's
**new** count matches the screenshots you expect. If the summary is all zeros (`0 verified,
0 changed, 0 new`) and git is clean, no system test ran — see
[Troubleshooting](#troubleshooting).

> **If `git add` refuses the path,** your repository ignores `/doc/` or `doc/screenshots/`.
> Either force-add the baselines (`git add -f doc/screenshots/homepage.png`) or point
> `SnapDiff.config.save_path` at a path your `.gitignore` does not exclude.

> **Recording baselines on CI:** a fresh CI checkout has no committed baselines, and new
> screenshots fail there by default (`fail_if_new`). Bootstrap from a local run and commit the
> PNGs, or run one dedicated job with `SNAP_DIFF_ACCEPT_SCREENSHOTS=1` to record them, then
> commit the result. Do not leave `record: :all` in committed config — the gem refuses it
> under CI.

**3. Compare.** With the baseline committed, the next run compares against it:

```text
[snap_diff] 1 verified, 0 changed, 0 new (not verified).
```

**4. Handle a change.** Change the page and re-run. The test fails and reports what moved:

```text
Screenshot does not match for 'homepage': the change spans 41520 of 1960000 px (2.12% of the 1400x1400 image)
  changed region: [8,8,1392,38] (left,top,right,bottom edges)
  difference level: 0.0212 (2.12% of the image area)
  judged against: tolerance 0.001
  baseline:           doc/screenshots/homepage.base.png
  actual:             doc/screenshots/homepage.png
  baseline annotated: doc/screenshots/homepage.base.diff.png
  actual annotated:   doc/screenshots/homepage.diff.png
  heatmap:            doc/screenshots/homepage.heatmap.diff.png
  test/system/homepage_test.rb:8
```

The run also rewrites `doc/screenshots/homepage.png` with the new capture. Review
`homepage.diff.png`, then commit the updated baseline if the change is intentional (see
[Accepting an intentional change](#accepting-an-intentional-change)), or fix the page if it
is a regression.

Add generated diff artifacts to `.gitignore` so only baselines are committed:

```gitignore
# Screenshot diff artifacts (generated, not committed)
*.diff.png
*.base.png
*.diff.webp
*.base.webp
snap_diff_report.html
snap_diff_manifest.json
```

If you skip committing the baselines and push to CI, the build fails — new screenshots fail
by default on CI (`fail_if_new`).

### For Non-Rails Projects (Hugo, Jekyll, Static Sites)

```ruby
require "snap_diff/static"
SnapDiff.serve("_site")  # or "public", "build", "dist"
```

Then commit baselines to git just like Rails. [Full setup](docs/ci-integration.md#non-rails-projects-hugo-jekyll-static-sites).

## How a screenshot assertion works

Baselines are read from **git**, not from your working directory. That one fact explains most
of the behaviour below — including why a screenshot with no *committed* baseline is recorded
rather than compared.

![How one assert_matches_screenshot works: the test captures the page, the baseline is looked up with git show HEAD, and the screenshot is then either recorded without comparison when no baseline is committed, or compared pixel by pixel when one is. Both paths end at the HTML report and summary line.](docs/images/snap_diff_assertion_flow.png)

## What Happens When a Screenshot Changes

The test fails with the message shown in [Handle a change](#4-handle-a-change) and writes
the diff artifacts next to the baseline:

```text
Screenshot does not match for 'homepage': the change spans 41520 of 1960000 px (2.12% of the 1400x1400 image)
  changed region: [8,8,1392,38] (left,top,right,bottom edges)
  ...
```

Open `doc/screenshots/homepage.diff.png` to see exactly what changed. If the change is intentional, see [Accepting an intentional change](#accepting-an-intentional-change).

A failing run leaves five files behind — the rewritten baseline plus four artifacts:

| File | Description |
|------|-------------|
| `homepage.png` | Baseline path — **rewritten** with the new capture (`git status` shows it modified) |
| `homepage.base.png` | The committed baseline, checked out of `HEAD` for the comparison |
| `homepage.diff.png` | The new capture, with changed regions highlighted |
| `homepage.base.diff.png` | The old baseline, with the same regions highlighted |
| `homepage.heatmap.diff.png` | Heatmap of pixel differences |

Only `homepage.png` is committed; the `.gitignore` above keeps the other four out.

## Accepting an intentional change

**Baselines are read from git, not from your working directory.** Every comparison runs
`git show HEAD:<path>` for the baseline, so a screenshot that is committed is the one you
are compared against — no matter what the file on disk says.

That makes the obvious move the wrong one: **deleting the baseline file does nothing.** The
gem fetches the committed copy from `HEAD` and the test fails exactly as before.

Accepting a change is therefore a **commit**, not a file operation. The run writes its new
capture to the baseline path, so `git status` shows the baseline as modified — review it and
commit it:

```bash
git status                     # doc/screenshots/homepage.png is modified
git diff --stat doc/screenshots/

# Look at homepage.diff.png. If the change is what you wanted:
git add doc/screenshots/homepage.png
git commit -m "chore: update homepage baseline"

bin/rails test:system          # now green — HEAD holds the new baseline
```

> **Staging is not enough.** `git add` alone does not move `HEAD`, so a staged-but-uncommitted
> baseline is still compared against the old committed one. You cannot get a green local run
> until you commit. That is by design: the baseline under review in a pull request is exactly
> the baseline the suite uses.

Reviewing the change is what the pull request is for — the updated `.png` shows up as an image
diff next to the code that caused it.

### Accepting many at once

One failure at a time is fine for one screenshot. After a redesign that changed forty, re-record
them in a single run:

```bash
SNAP_DIFF_ACCEPT_SCREENSHOTS=1 bin/rails test:system
# [snap_diff] 212 verified, 40 changed (40 re-recorded), 0 new (not verified).

git status                     # forty modified baselines, and nothing else
git add doc/screenshots/
git commit -m "chore: re-record baselines after the checkout redesign"
```

The variable puts the run in the `:all` **record mode**: every screenshot is still compared to its
committed baseline, but one that differs becomes the new baseline instead of failing the test. The
report lists what changed and `git status` is the review surface — look at the images before you
commit. To do the same on CI, set the variable on a dedicated job; see
[CI integration](docs/ci-integration.md#update-baselines-in-ci). The other modes are `:once` (the
default off CI) and `:none` (the default under CI; a missing baseline always fails); see
[Record modes](docs/configuration.md#record-modes--accepting-changes).

## Troubleshooting

Organized by the error you actually see.

### `Wrong adapter nil. Available adapters: []`

**Symptom:** comparisons fail with this, or loading fails with
``Required ruby-vips gem is missing. Add `gem "ruby-vips"` to Gemfile`` or a libvips
shared-library error.

**Fix:** install both halves of the image backend. Add `gem "ruby-vips"` to the Gemfile and
install libvips (`brew install vips` on macOS, `sudo apt-get install libvips-dev` on
Debian/Ubuntu), then `bundle install`. The gem ships no image library of its own;
`ruby-vips` without the libvips system package fails at load time too.

### `NameError: uninitialized constant SnapDiff::Minitest::Assertions` (or `LoadError` for `snap_diff/minitest`)

**Symptom:** the suite fails to load with a missing constant or missing file.

**Fix:** the integration require is missing or at the wrong path. It lives one level down:
`require "snap_diff/integrations/minitest"` (or `/rspec`, `/cucumber`) in
`test/test_helper.rb`, and `test/application_system_test_case.rb` must start with
`require "test_helper"` before it includes `SnapDiff::Minitest::Assertions` — Rails does not
autoload `test/`. In a test file, `NameError: uninitialized constant
ApplicationSystemTestCase` means `require "application_system_test_case"` is missing.

### `0 runs, 0 assertions, 0 failures` with `rails test` / `rake test`

**Symptom:** the suite looks green, but no screenshots were captured and `doc/screenshots/`
has no baselines.

**Fix:** in a Rails app, `rake test` and `rails test` skip `test/system/`. Run
`bin/rails test:system` (or `bin/rails test test/system`). Outside Rails, run the task that
loads your Capybara tests. Confirm the end-of-run `[snap_diff]` line reports non-zero counts
and `git status` shows the baselines.

### `Dimensions have changed: 1400x1257 => 1400x1400`

**Symptom:** every comparison fails with a dimension mismatch (committed baseline size `=>`
current capture size).

**Fix:** pin the browser dimensions. In Rails system tests use
`driven_by :selenium, using: :headless_chrome, screen_size: [1400, 1400]`; elsewhere set
`SnapDiff.config.window_size = [1400, 1400]`. Re-record and commit the baselines after
pinning — captures taken at the old size cannot match.

### `No existing screenshot found for doc/screenshots/homepage.png!`

**Symptom:** on CI (or with `record: :none`) a new screenshot fails with this error; locally
you may instead see `[snap_diff] No committed baseline for ... -- nothing was compared`.

**Fix:** baselines are read from git, and new screenshots fail by default on CI
(`fail_if_new`). Record them locally with `bin/rails test:system`, then
`git add doc/screenshots/ && git commit`. If `git add` refuses the path because `/doc/` or
`doc/screenshots/` is ignored, use `git add -f doc/screenshots/...` or move `save_path`. To
record during a CI job, run it with `SNAP_DIFF_ACCEPT_SCREENSHOTS=1`, review the images, and
commit them. Staging alone does nothing: it is the commit that moves `HEAD`.

## Web UI for Reviewing Screenshot Changes

Add one line to get an interactive dashboard for reviewing all screenshot differences:

```ruby
# test/test_helper.rb
require 'snap_diff/reporters/html'
```

After tests run, open `doc/screenshots/snap_diff_report.html`:

![SnapDiff Web UI — annotated diff showing changed regions highlighted in red](docs/images/snap_diff_annotated.png)

See [Web UI & Custom Reporters](docs/reporters.md) for full feature details and [CI Integration](docs/ci-integration.md) for GitHub Actions setup.

## AI-Assisted Triage (optional)

AI tells you *which* failures to look at first. One line enables offline
CLIP triage — every failed comparison is classified as `flaky` /
`intentional` / `real_bug`, logged per diff, quoted in the failure message,
and badged in the HTML report (all via one shared in-memory store — no
files). Advisory by
default; pass `fail_on: %w[real_bug]` to keep the suite green on flaky and
intentional diffs and fail only on what AI calls a real bug:

```ruby
# Gemfile
gem "informers"   # offline CLIP via ONNX, no API key

# test/test_helper.rb
require "snap_diff/reporters/ai_simple"
SnapDiff::Reporting.register(SnapDiff::Reporters::AISimple.new)
```

Plug in your own backend (a local VLM, a decision API) with
`SnapDiff::AI.register(:name) { ... }` — see [AI triage](docs/ai.md).

## Compare Any Two Images

Works without a browser — PDFs, generated images, CI artifacts:

```ruby
require "snap_diff"

result = SnapDiff.compare("baseline.png", "current.png")
result.different?    # => true if visually different
result.quick_equal?  # => true if byte-identical
```

## Next Steps

- **Crop to element:** `screenshot "form", crop: "#main-form"`
- **Ignore regions:** `screenshot "dashboard", skip_area: [".timestamp"]`
- **Disable animations:** `SnapDiff.config.disable_animations = true`
- **Set window size:** `SnapDiff.config.window_size = [1280, 1024]`

## Handling Flaky Tests

Defaults work for most Rails apps — `blur_active_element`, `hide_caret`, and `fail_if_new` (in CI) are enabled automatically.

If screenshots differ between CI and local, set a comparison threshold:

```ruby
SnapDiff.configure do |config|
  config.window_size = [1280, 1024]        # consistent viewport
  config.perceptual_threshold = 2.0        # ignore anti-aliasing
  # or: config.tolerance = 0.001           # percentage-based (the default)
end
```

See [Choosing the Right Method](docs/configuration.md#choosing-the-right-color-comparison-method) for detailed comparison options.

## FAQ

<details>
<summary><strong>The test passed on first run. Did it work?</strong></summary>

Yes. First run saves baselines and always passes. Run tests again to compare against committed baselines.
</details>

<details>
<summary><strong>How do I update baselines after intentional UI changes?</strong></summary>

**Not by deleting the file** — baselines are read from git (`git show HEAD:<path>`), so `rm` has no effect on what you are compared against. Commit the new capture instead: `git add doc/screenshots/homepage.png && git commit`. See [Accepting an intentional change](#accepting-an-intentional-change).
</details>

<details>
<summary><strong>CSS animations make my screenshots flaky</strong></summary>

Enable `SnapDiff.config.disable_animations = true` to freeze CSS animations/transitions before each capture. Or use `stability_time_limit: 1` to wait for animations to finish.
</details>

<details>
<summary><strong>CI screenshots differ from local</strong></summary>

Set `window_size` for consistent dimensions and use `perceptual_threshold: 2.0` to ignore anti-aliasing differences across environments.
</details>

<details>
<summary><strong>Will this slow down my tests?</strong></summary>

Comparisons add ~50ms per image. `stability_time_limit` adds wait time — keep it low (0.1-0.5s) or use `disable_animations` instead.
</details>

<details>
<summary><strong>Debug mode</strong></summary>

You do not need a flag to keep the diff images — a failing run leaves `.diff.png`,
`.base.diff.png`, `.heatmap.diff.png` and `.base.png` on disk and nothing in the gem
deletes them (`SnapManager#cleanup!` is this repository's own test-harness call, not
something your suite runs).

Nor do you need a flag to see report problems: if the HTML reporter cannot render a
screenshot, it prints `[snap_diff] HTML report: could not render '<name>' (<error>)` and
still lists the screenshot in `snap_diff_report.html`, marked "could not render".
</details>

## Installation

**Requirements:** Ruby 3.2+. Rails 7.1+ for Rails integration; non-Rails projects supported via `SnapDiff.serve()`. Comparison runs on [libvips](https://libvips.github.io/libvips/install.html) (8.9+), a system package: `brew install vips` on macOS, `apt-get install libvips-dev` on Ubuntu. The `ruby-vips` binding is a runtime dependency of this gem since 2.1, so Bundler installs it for you.

Check your setup with `bundle exec snap_diff doctor` — it verifies the Ruby version, image backend, git repository state, screenshot path, configuration and baselines, and prints a fix for anything missing. See [Setup Doctor](docs/doctor.md).

## Docs

- [SnapDiff — the canonical API](docs/snapdiff.md) — setup, config, object map, custom reporters
- [Framework Setup](docs/framework-setup.md) — Minitest, RSpec, Cucumber
- [CI & Non-Rails Integration](docs/ci-integration.md) — GitHub Actions, reusable action, static sites, baseline updates
- [Configuration Reference](docs/configuration.md) — all options explained
- [Image Processing](docs/drivers.md) — libvips, perceptual threshold, tolerance
- [Screenshot Organization](docs/organization.md) — groups, sections, cropping, multi-browser
- [Web UI & Custom Reporters](docs/reporters.md) — interactive report, custom reporters
- [AI-Assisted Triage](docs/ai.md) — optional flaky/intentional/real_bug classification, pluggable backends
- [Benchmarks](docs/benchmarks.md) — measuring the capture, baseline-lookup, comparison and reporting paths
- [Setup Doctor](docs/doctor.md) — `snap_diff doctor` checks and exit codes

## Development

After checking out the repo, run `bin/setup` then `rake test`. See [Docker Testing](https://github.com/snap-diff/snap_diff-capybara/blob/master/docs/docker-testing.md) for reproducible CI-matching test runs. To measure performance before changing it, run `rake test:benchmark` — see [Benchmarks](docs/benchmarks.md).

## Contributing

See [CONTRIBUTING.md](https://github.com/snap-diff/snap_diff-capybara/blob/master/CONTRIBUTING.md)

## License

The gem is available as open source under the terms of the [MIT License](http://opensource.org/licenses/MIT).
