# Benchmarks

The benchmark harness measures the four things a screenshot assertion does:
capture/save the screenshot, look up the baseline, compare the images and
report the result. It is a measurement tool, not a gate: run it before and
after a performance change to see what actually moved.

## Requirements

- `ruby-vips` and libvips. The harness is vips-based: it generates its
  fixture images with libvips and aborts with install instructions when
  they are missing. The `chunky_png` scenarios run only when that driver is
  installed.
- No browser: the browser capture itself is left to `rake test:integration`
  so the harness stays deterministic.

## Running

```bash
# Default run: 3 timed iterations after 1 warmup, ~7 seconds
bundle exec rake test:benchmark

# Deeper run: 7 iterations, 2 warmups, plus the slow chunky_png large-image cases
bundle exec rake 'test:benchmark[deep]'

# The script directly, for the options the rake task does not expose
bundle exec ruby scripts/benchmark/run.rb --help
bundle exec ruby scripts/benchmark/run.rb --only comparison --iterations 5
bundle exec ruby scripts/benchmark/run.rb --only lookup,reporting --no-files
```

A run prints one line per scenario and the slowest five at the end. Each
run works in its own directory, so concurrent runs do not collide and
nothing from an earlier run is read or deleted:

```text
tmp/benchmark/runs/<UTC timestamp>-<pid>/
  results.json   machine-readable results
  results.md     the same table as Markdown
  work/          generated fixtures, annotated images and the HTML report
```

`--json PATH` and `--markdown PATH` write the two result files somewhere
else; they are published together, after both are fully written. Everything
under `tmp/` is scratch.

Options: `--deep`, `--iterations N`, `--warmup N`, `--only LIST`
(`comparison`, `capture`, `lookup`, `reporting`), `--json PATH`,
`--markdown PATH`, `--no-files`.

Every scenario checks its own outcome — the expected equal/different answer,
that a capture was written, that the checkout succeeded, that the HTML
report links all its images — and aborts if a fixture or option change
sent it down a different path. A scenario that silently measured the wrong
thing would otherwise report a beautiful, meaningless number.

## What is measured

Inputs are generated deterministically into the run's `work/` directory
from the committed 800x600 app screenshot fixture
(`test/fixtures/app/doc/screenshots/linux/cuprite/index.png`): a typical
800x600 page and a 2880x1800 retina-sized one, each as identical,
re-encoded (same pixels, different bytes), one small change, a ~30% block
change, a dimension change and a change covered by a `skip_area`.
Nothing is downloaded and nothing depends on the clock, so every run
compares the same pixels.

- **image comparison** — `SnapDiff::Comparison`: identical files, equal
  pixels after re-encoding, a small and a large change, a change masked by
  `skip_area`, a change within tolerance options, a dimension change, at
  800x600 and 2880x1800. `quick_equal?` is the comparison alone.
  `different?` is the full path a failing assertion takes: it computes the
  difference region **and** calls the default reporter, which writes the
  annotated diff, annotated base and heatmap images.
- **capture/save** — `SnapDiff::Screenshoter#process_screenshot` (load the
  captured PNG, optional crop, save it with the driver), provisioning the
  capture into the snapshot directory, and snapshot path computation.
- **baseline lookup** — the one-off `git rev-parse` that finds the
  repository (one fresh, never-queried directory per call, so every sample
  is a cache miss), the per-screenshot `git show HEAD:<path>` that checks
  a committed baseline out (`SnapManager#checkout_file`), and path
  computation.
- **report generation** — `Reporters::Default#generate` (the terminal
  failure message, which also writes the annotated base, annotated diff
  and heatmap images) and the HTML report's `record` + `finalize`, with
  linked and with embedded images. The equal comparison has its own pair
  of files so its cleanup cannot delete the images the report links.

`chunky_png` scenarios run while the driver is still available; it is
removed in 2.1.

## Baseline numbers (2027-01-01)

Apple silicon (`arm64-darwin25`), ruby 4.1.0 +YJIT, libvips 8.19.0,
capybara-screenshot-diff 2.0.0.beta4. Default run (median of 3 timed
iterations after 1 warmup):

| Scenario | Median (ms) |
| --- | ---: |
| **image comparison** | |
| vips 800x600 identical bytes (fast path) | 0.17 |
| vips 800x600 identical pixels, re-encoded | 8.58 |
| vips 800x600 small change, `quick_equal?` (comparison only) | 5.10 |
| vips 800x600 small change, `different?` (full, annotates) | 36.26 |
| vips 800x600 small change masked by `skip_area` | 6.35 |
| vips 800x600 ~30% change, `different?` | 38.71 |
| vips 800x600 small change within tolerance options (tolerated) | 13.16 |
| vips 800x600 dimensions changed | 0.50 |
| vips 2880x1800 identical bytes (fast path) | 0.24 |
| vips 2880x1800 identical pixels, re-encoded | 50.47 |
| vips 2880x1800 small change, `quick_equal?` (comparison only) | 31.65 |
| vips 2880x1800 small change, `different?` (full, annotates) | 236.73 |
| vips 2880x1800 small change masked by `skip_area` | 37.37 |
| chunky_png 80x80 images a vs b | 6.23 |
| chunky_png 800x600 small change, `different?` | 135.88 |
| **capture/save** | |
| process_screenshot 800x600 PNG | 9.08 |
| process_screenshot 800x600 PNG with crop | 8.11 |
| process_screenshot 2880x1800 PNG | 68.70 |
| provision_snap_with copies the capture into the snapshot dir | 0.15 |
| SnapManager path computation | 0.00 |
| **baseline lookup** | |
| Vcs.git_root_for: uncached lookup for a new directory (git spawn) | 22.64 |
| checkout_file: `git show HEAD` of a committed baseline | 26.67 |
| SnapManager#path_for: baseline and capture paths, no I/O | 0.00 |
| **report generation** | |
| Default reporter: changed 800x600 (annotations + message) | 27.12 |
| Default reporter: changed 2880x1800 (annotations + message) | 204.50 |
| Default reporter: unchanged 800x600 (cleanup only) | 0.01 |
| HTML report: record + finalize, 5 assertions (linked images) | 1.93 |
| HTML report: record + finalize, 5 assertions (embedded images) | 6.47 |

`rake 'test:benchmark[deep]'` adds two chunky_png large-image scenarios on
top of the same table: 2880x1800 identical pixels 264.93 ms, 2880x1800
small change 1435.31 ms.

Run-to-run variance on a laptop is 10–20% (a second run of the same
default suite on this machine put the 800x600 full failure at 41.5 ms and
the 2880x1800 one at 289 ms); the deep mode's higher iteration count
narrows it. Compare two runs on the same machine, not across machines.

## Hotspots

1. **Writing annotation images dominates a failing comparison.** The
   reporter's `generate` — three PNG writes for the annotated base,
   annotated diff and heatmap — measured 27.1 ms on its own at 800x600 and
   204.5 ms at 2880x1800. The full failing comparison (`different?`, which
   computes the region and then calls that reporter) was 36.3 ms and
   236.7 ms; the comparison alone (`quick_equal?`) was 5.1 ms and 31.7 ms.
   So roughly three quarters to five sixths of a failing screenshot
   assertion is image annotation for humans, not the diff. (These are
   separate measurements, not a strict sum: `different?` also includes
   region detection.)
2. **Saving a capture is the capture-path cost, and it scales with the
   page.** Decoding the PNG is under 1 ms; re-encoding it is ~8–9 ms at
   800x600 and ~69–95 ms at 2880x1800. Copying the capture into the
   snapshot directory and computing snapshot paths are negligible.
3. **Baseline lookup is a process spawn per screenshot.** `git show
   HEAD:<path>` costs ~25–30 ms each time; the one-off `git rev-parse`
   costs ~20–35 ms once per directory per process. At 200 screenshots that
   is ~5 s of git processes in a run — consistent across runs, but only
   significant at suite scale.
4. **HTML report generation is cheap.** `record` + `finalize` is ~2 ms for
   five assertions with linked images and ~6–9 ms with embedded images.
   The expensive images it points at were already written by the failure
   path.
5. **The layered fast paths work.** Byte-identical files answer in
   0.1–0.3 ms, a dimension change in ~0.5 ms, and a change hidden by
   `skip_area` costs about as much as an equal comparison (~6–9 ms at
   800x600).
6. **chunky_png is ~3.5–4× slower than vips at 800x600** (136 ms vs
   36 ms) **and ~5× at 2880x1800** (1.44 s vs 0.29 s in the deep run),
   which supports removing it in 2.1.

## Recommended next steps

Ranked by measured impact. Nothing below is implemented; measure each
change with this harness before and after.

1. **Failure annotation images** — the largest measured share of a failing
   assertion (~27–30 ms at 800x600, ~205–227 ms at 2880x1800). Worth
   exploring: writing the heatmap only when it is actually linked,
   encoding diff artifacts faster (lower compression, or the configured
   format), or deferring annotation to when a report is produced. Re-run
   `--only comparison,reporting`.
2. **Capture PNG encode at large sizes** (~69–95 ms per 2880x1800
   capture) — a faster PNG compression level or format trade-off for the
   stored capture, weighed against file size.
3. **Per-screenshot `git show` baseline lookup** (~25–30 ms each) — batch
   or cache the checkout if a suite-scale measurement confirms the 200×
   estimate.
4. **Keep the 2.1 plan for chunky_png**, which the numbers back.
5. Re-run this harness after any of the above and keep the default mode
   as the quick regression check.
