# Benchmarks

The benchmark harness measures the four things a screenshot assertion does:
capture/save the screenshot, look up the baseline, compare the images and
report the result. It is a measurement tool, not a gate: run it before and
after a performance change to see what actually moved.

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

A run prints one line per scenario and the slowest five at the end, and
writes the same numbers to `tmp/benchmark/results.json` (machine readable)
and `tmp/benchmark/results.md` (Markdown table). Both are scratch files
under `tmp/`.

Options: `--deep`, `--iterations N`, `--warmup N`, `--only LIST`
(`comparison`, `capture`, `lookup`, `reporting`), `--json PATH`,
`--markdown PATH`, `--no-files`.

## What is measured

Inputs are generated deterministically into `tmp/benchmark/work` from the
committed 800x600 app screenshot fixture (`test/fixtures/app/doc/screenshots/linux/cuprite/index.png`):
a typical 800x600 page and a 2880x1800 retina-sized one, each as identical,
re-encoded (same pixels, different bytes), one small change, a ~30% block
change, a dimension change and a change covered by a `skip_area`. Nothing
is downloaded and nothing depends on the clock, so every run compares the
same pixels.

- **image comparison** — `SnapDiff::Comparison`: identical files, equal
  pixels after re-encoding, a small and a large change, a change masked by
  `skip_area`, tolerance options, and a dimension change, at 800x600 and
  2880x1800. `quick_equal?` is the comparison alone; `different?` is the
  full path a failing assertion takes, which also writes the annotated
  diff images.
- **capture/save** — `SnapDiff::Screenshoter#process_screenshot` (load the
  captured PNG, optional crop, save it with the driver), provisioning the
  capture into the snapshot directory, and snapshot path computation. The
  browser capture itself is not timed here; it is exercised by
  `rake test:integration` and would make the harness non-deterministic.
- **baseline lookup** — the one-off `git rev-parse` that finds the
  repository (cold, uncached), the per-screenshot `git show HEAD:<path>`
  that checks a committed baseline out (`SnapManager#checkout_file`), and
  path computation.
- **report generation** — `Reporters::Default#generate` (the terminal
  failure message, which also writes the annotated base, annotated diff
  and heatmap images) and the HTML report's `record` + `finalize`, with
  linked and with embedded images.

`chunky_png` scenarios run while the driver is still available; it is
removed in 2.1.

## Baseline numbers (2027-01-01)

Apple silicon (`arm64-darwin25`), ruby 4.1.0 +YJIT, libvips 8.19.0,
capybara-screenshot-diff 2.0.0.beta4. Default run (median of 3 timed
iterations after 1 warmup):

| Scenario | Median (ms) |
| --- | ---: |
| **image comparison** | |
| vips 800x600 identical bytes (fast path) | 0.11 |
| vips 800x600 identical pixels, re-encoded | 9.14 |
| vips 800x600 small change, `quick_equal?` (no annotation) | 7.52 |
| vips 800x600 small change, `different?` (full, annotates) | 59.41 |
| vips 800x600 small change masked by `skip_area` | 10.41 |
| vips 800x600 ~30% change, `different?` | 60.81 |
| vips 800x600 small change with tolerance options | 18.66 |
| vips 800x600 dimensions changed | 1.02 |
| vips 2880x1800 identical bytes (fast path) | 0.32 |
| vips 2880x1800 identical pixels, re-encoded | 37.87 |
| vips 2880x1800 small change, `different?` (full, annotates) | 326.45 |
| vips 2880x1800 small change masked by `skip_area` | 62.61 |
| chunky_png 80x80 images a vs b | 9.38 |
| chunky_png 800x600 small change, `different?` | 180.50 |
| **capture/save** | |
| process_screenshot 800x600 PNG | 11.94 |
| process_screenshot 800x600 PNG with crop | 10.34 |
| process_screenshot 2880x1800 PNG | 92.43 |
| provision_snap_with copies the capture into the snapshot dir | 0.18 |
| SnapManager path computation | 0.00 |
| **baseline lookup** | |
| Vcs.git_root_for: first lookup in a process (git spawn) | 29.74 |
| checkout_file: `git show HEAD` of a committed baseline | 31.93 |
| SnapManager#path_for: baseline and capture paths, no I/O | 0.00 |
| **report generation** | |
| Default reporter: changed 800x600 (annotations + message) | 36.44 |
| Default reporter: changed 2880x1800 (annotations + message) | 227.44 |
| Default reporter: unchanged 800x600 (cleanup only) | 0.01 |
| HTML report: record + finalize, 5 assertions (linked images) | 2.58 |
| HTML report: record + finalize, 5 assertions (embedded images) | 8.76 |

`rake 'test:benchmark[deep]'` adds two chunky_png large-image scenarios on
top of the same table: 2880x1800 identical pixels 354.69 ms, 2880x1800
small change 1631.94 ms.

Run-to-run variance on a laptop is roughly 10–20% for the sub-millisecond
rows and for the first comparison after a fresh libvips start; the deep
mode's higher iteration count narrows it. Compare two runs on the same
machine, not across machines.

## Hotspots

1. **Writing annotation images dominates a failing comparison.** A typical
   800x600 failure costs ~50 ms, of which the comparison itself
   (`quick_equal?`) is ~8 ms and ~42 ms is `Reporters::Default#generate`
   writing the annotated base, annotated diff and heatmap PNGs. At
   2880x1800 the failure costs ~300 ms, and ~250 ms of that is the same
   three image writes (measured on its own: 227 ms). In other words ~80%
   of the cost of a failing screenshot assertion is image annotation for
   humans, not the diff.
2. **Saving a capture is the capture-path cost, and it scales with the
   page.** Decoding the PNG is under 1 ms; re-encoding it is ~10–12 ms at
   800x600 and ~76–108 ms at 2880x1800. Copying the capture into the
   snapshot directory and computing snapshot paths are negligible.
3. **Baseline lookup is a process spawn per screenshot.** `git show
   HEAD:<path>` costs ~30 ms each time; the one-off `git rev-parse` costs
   ~30 ms once per process. At 200 screenshots that is ~6 s of git
   processes in a run — consistent across runs, but only significant at
   suite scale.
4. **HTML report generation is cheap.** `record` + `finalize` is ~2 ms for
   five assertions with linked images and ~9 ms with embedded images. The
   expensive images it points at were already written by the failure path.
5. **The layered fast paths work.** Byte-identical files answer in 0.1–0.3
   ms, a dimension change in ~1 ms, and a change hidden by `skip_area`
   costs about as much as an equal comparison (~9–10 ms at 800x600).
6. **chunky_png is ~4–5× slower than vips** (170 ms vs 50 ms at 800x600;
   ~1.6 s vs 0.3 s at 2880x1800), which supports removing it in 2.1.

## Recommended next steps

Ranked by measured impact. Nothing below is implemented; measure each
change with this harness before and after.

1. **Failure annotation images** — the largest measured share of a failing
   assertion (~42 ms at 800x600, ~250 ms at 2880x1800). Worth exploring:
   writing the heatmap only when it is actually linked, encoding diff
   artifacts faster (lower compression, or the configured format), or
   deferring annotation to when a report is produced. Re-run
   `--only comparison,reporting`.
2. **Capture PNG encode at large sizes** (~76–108 ms per 2880x1800
   capture) — a faster PNG compression level or format trade-off for the
   stored capture, weighed against file size.
3. **Per-screenshot `git show` baseline lookup** (~30 ms each) — batch or
   cache the checkout if a suite-scale measurement confirms the 200×
   estimate.
4. **Keep the 2.1 plan for chunky_png**, which the numbers back.
5. Re-run this harness after any of the above and keep the default mode
   as the quick regression check.
