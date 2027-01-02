[![Gem Version](https://badge.fury.io/rb/snap_diff-capybara.svg)](https://rubygems.org/gems/snap_diff-capybara)
[![Gem Downloads](https://img.shields.io/gem/dt/capybara-screenshot-diff.svg)](https://rubygems.org/gems/capybara-screenshot-diff)
[![Test](https://github.com/snap-diff/snap_diff-capybara/actions/workflows/test.yml/badge.svg)](https://github.com/snap-diff/snap_diff-capybara/actions/workflows/test.yml)
[![DeepWiki](https://img.shields.io/badge/DeepWiki-snap--diff%2Fsnap__diff--capybara-blue.svg?logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIyNCIgaGVpZ2h0PSIyNCIgdmlld0JveD0iMCAwIDI0IDI0IiBmaWxsPSJub25lIiBzdHJva2U9IndoaXRlIiBzdHJva2Utd2lkdGg9IjIiIHN0cm9rZS1saW5lY2FwPSJyb3VuZCIgc3Ryb2tlLWxpbmVqb2luPSJyb3VuZCI+PHBhdGggZD0iTTEyIDJhMTAgMTAgMCAxIDAgMCAyMCAxMCAxMCAwIDAgMCAwLTIweiIvPjxwYXRoIGQ9Ik0xMiA2djEyIi8+PHBhdGggZD0iTTYgMTJoMTIiLz48L3N2Zz4=)](https://deepwiki.com/snap-diff/snap_diff-capybara)

# Capybara::Screenshot::Diff

Stop shipping UI bugs. Take screenshots in your Capybara tests, commit baselines to git, and let CI catch visual regressions in pull requests — no cloud service, no subscription, runs entirely in your test suite.

[![SnapDiff Web UI](docs/images/snap_diff_web_ui.png)](#web-ui-for-reviewing-screenshot-changes)

**Why this gem?** Baselines live in git — review UI changes in pull requests like you review code. Runs offline, works in CI, zero vendor lock-in. Unlike Percy/Chromatic (paid SaaS), nothing to sign up for. Unlike BackstopJS, no Node required.

> **2.0 is the transitional release.** The gem's canonical namespace is now `SnapDiff`. Upgrading from 1.x is a version bump — every legacy `Capybara::Screenshot::Diff` / `CapybaraScreenshotDiff` name still resolves to the same object and keeps working. A legacy **config accessor**, an `include Capybara::Screenshot[::Diff]`, `Diff.default_options`, or a lazily shimmed legacy constant prints one migration notice per process (shimmed constants also warn once each). **The legacy integration require is not one of those doors** — `require "capybara_screenshot_diff/minitest"` plus `include CapybaraScreenshotDiff::Minitest::Assertions` is silent by design, because those names are eager aliases with no `const_missing` to hook. See [which names warn](docs/UPGRADING.md#deprecation-warnings). Silence the ones that do via `SnapDiff.silence_deprecations = true` or `SNAP_DIFF_SILENCE_DEPRECATIONS=1`.
>
> **2.1 removes what 2.0 warns about**: the legacy namespaces, the ChunkyPNG driver, `shift_distance_limit`, the `driver:` setting and the driver abstraction — libvips becomes the only backend. There is no 3.0. Writing new code? Start from [SnapDiff — the canonical API](docs/snapdiff.md), which uses canonical names only. Migrating an existing suite? See the [upgrade guide](docs/UPGRADING.md).
>
> **Two gem names, one gem — new projects should install [`snap_diff-capybara`](https://rubygems.org/gems/snap_diff-capybara).** It is the forward-looking name, matching this repository, and carries byte-identical content to [`capybara-screenshot-diff`](https://rubygems.org/gems/capybara-screenshot-diff) from 2.0.0 on. The older name is not deprecated and keeps working — if you are already on it, there is nothing you must do.
>
> **Pin the version, whichever name you use.** Use `"~> 2.0.0"` to stay on the 2.0 line: it resolves to 2.0.0 and later 2.0.x releases, so a `bundle update` cannot pull in 2.1 and its removals.
>
> **Install one name, never both** — with both in a Gemfile the gem raises `SnapDiff::DualInstallError` at require time.

## Quick Start (5 minutes)

> Already using Capybara for system tests? Add the gem and you're ready. New to system tests? See [Rails System Testing guide](https://guides.rubyonrails.org/testing.html#system-testing).

```ruby
# Gemfile
gem 'snap_diff-capybara', '~> 2.0.0'   # 2.0.0 is out; '~> 2.0.0' tracks 2.0.x
gem 'ruby-vips'                        # The image backend. Needs libvips — see Installation below
```

`'~> 2.0.0'` resolves to 2.0.0 and later 2.0.x releases, never 2.1 (a looser `'~> 2.0'`
would also admit 2.1). Swap in `gem 'capybara-screenshot-diff', '~> 2.0.0'` if you
already use that name — both publish identical content.

The gem ships no image backend of its own. Add `ruby-vips` (recommended, and the only
backend from 2.1 on) or `chunky_png` (pure Ruby, no system library, removed in 2.1) — with
neither, comparisons raise `Wrong adapter nil. Available adapters: []`.

```ruby
# test/test_helper.rb
require "snap_diff/integrations/minitest"
```

```ruby
# test/application_system_test_case.rb
require "test_helper"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [1400, 1400]

  include SnapDiff::Minitest::Assertions
end
```

```ruby
# test/system/homepage_test.rb
require "application_system_test_case"

class HomepageTest < ApplicationSystemTestCase
  test "homepage" do
    visit "/"
    assert_matches_screenshot "homepage"
  end
end
```

> **Pin the browser.** `driven_by` is not optional decoration in a pixel-diffing suite.
> Rails falls back to a *visible* browser at whatever size and pixel ratio the machine
> gives it: the same page that captures as **1400x1257** with the line above captures as
> **2800x1610** without it, and every comparison then fails with `Dimensions have changed`.
> Both `require` lines matter too — Rails does not autoload `test/`, so dropping either
> one raises `NameError: uninitialized constant`.

`SnapDiff::Minitest::Assertions` already includes `SnapDiff::DSL`, so no separate include is
needed. The legacy `require "capybara_screenshot_diff/minitest"` +
`include CapybaraScreenshotDiff::Minitest::Assertions` still work and resolve to these same
objects — 2.1 removes them, so new suites should start here. See
[SnapDiff — the canonical API](docs/snapdiff.md).

(`screenshot` still works as a shorthand, and is safe to override in your own helpers — the gem no longer calls it internally.)

Then run these steps in order:

```bash
# Step 1: Save baselines (first run always passes)
bin/rails test:system

# Step 2: Commit baselines to git
git add doc/screenshots/
git commit -m "chore: add screenshot baselines"

# Step 3: Now comparisons work — change your UI and re-run
bin/rails test:system
```

> **Run the task that actually runs system tests.** In a Rails app, `rake test`
> and `rails test` skip `test/system/` — you get `0 runs` and no baselines, which
> looks like a pass. Use `rails test:system` (or `rails test test/system`).
> Outside Rails, run whatever task loads your Capybara tests.

After Step 1, you'll see:
```text
doc/screenshots/
  homepage.png          <- your baseline (commit this)
```

Add diff artifacts to `.gitignore` — these are generated at runtime and should not be committed:
```gitignore
# Screenshot diff artifacts (generated, not committed)
*.diff.png
*.base.png
*.diff.webp
*.base.webp
snap_diff_report.html
snap_diff_manifest.json
```

If you skip Step 2 and push to CI, the build will fail — `fail_if_new` is `true` by default in CI.

For RSpec, Cucumber, or non-Rails setup, see [SnapDiff — the canonical API](docs/snapdiff.md#quick-start)
(or [Framework Setup](docs/framework-setup.md) for the same wiring in legacy names).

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

The test fails with a clear message and generates diff files:

```text
Screenshot does not match for 'homepage': ({"area_size":41520.0,"region":[8.0,8.0,1392.0,38.0]})
doc/screenshots/homepage.png
doc/screenshots/homepage.base.diff.png
doc/screenshots/homepage.diff.png
doc/screenshots/homepage.heatmap.diff.png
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
  config.window_size = [1280, 1024]            # consistent viewport
  config.perceptual_threshold = 2.0            # ignore anti-aliasing (VIPS only)
  # or: config.tolerance = 0.001               # percentage-based (default for VIPS)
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

Comparisons add ~50ms per image with VIPS. If you add `chunky_png` to your Gemfile instead, it is used as a pure-Ruby fallback (slower, no system dependency, and removed in 2.1). `stability_time_limit` adds wait time — keep it low (0.1-0.5s) or use `disable_animations` instead.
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

**Requirements:** Ruby 3.2+, Capybara 2–3. Rails 7.1+ for Rails integration; non-Rails projects supported via `SnapDiff.serve()`. For the `:vips` driver (recommended, and the only backend from 2.1 on): [libvips 8.9+](https://libvips.github.io/libvips/install.html). On macOS: `brew install vips`. On Ubuntu: `apt-get install libvips-dev`.

Check your setup with `bundle exec snap_diff doctor` — it verifies the Ruby version, image backend, git repository state, screenshot path, configuration and baselines, and prints a fix for anything missing. See [Setup Doctor](docs/doctor.md).

## Docs

- [SnapDiff — the canonical API](docs/snapdiff.md) — setup, config, object map, custom drivers & reporters, canonical names only
- [Upgrading](docs/UPGRADING.md) — 1.x → 2.0, every renamed constant, which names warn, what 2.1 removes, rollback
- [Framework Setup](docs/framework-setup.md) — Minitest, RSpec, Cucumber
- [CI & Non-Rails Integration](docs/ci-integration.md) — GitHub Actions, reusable action, static sites, baseline updates
- [Configuration Reference](docs/configuration.md) — all options explained
- [Image Processing Drivers](docs/drivers.md) — VIPS, ChunkyPNG, perceptual threshold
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
