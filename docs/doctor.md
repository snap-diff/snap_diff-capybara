# Setup Doctor

`snap_diff doctor` checks that your environment and configuration are ready for
screenshot comparisons, and tells you how to fix what is missing.

```bash
bundle exec snap_diff doctor
```

Example output:

```text
snap_diff doctor

[ok] ruby: Ruby 3.3.1 (requires 3.2+)
[ok] image backend: libvips 8.15.2 via ruby-vips
[ok] git: git version 2.43.0; repository /path/to/app
[ok] screenshot path: /path/to/app/doc/screenshots exists and is writable
[ok] configuration: driver=:auto, tolerance=nil, save_path="doc/screenshots", record=:once
[warn] baselines: no baselines under doc/screenshots yet
       fix: Record your first run, then commit the baselines: `git add doc/screenshots && git commit -m "chore: add screenshot baselines"`.

No blocking problems found (1 warning(s)).
```

## What it checks

| Check | Passes when | Blocking |
| --- | --- | --- |
| `ruby` | Ruby satisfies the gemspec requirement (`>= 3.2`) | yes |
| `image backend` | The configured image backend can be loaded (`ruby-vips` + libvips 8.9+ by default) | yes |
| `git` | `git` is on `PATH` and the project root is inside a git repository | yes |
| `screenshot path` | The configured `save_path` exists and is writable, or can be created under a writable parent | yes |
| `configuration` | `save_path`, `tolerance`, driver, and comparison options are valid | yes |
| `baselines` | Committed baseline files exist under the current `save_path` | no (warning) |

Warnings point at incomplete setup or deprecated options (for example, a
`chunky_png`-only setup, which is removed in 2.1) and do not fail the command.

## Options

```text
-r, --require PATH   Require a Ruby file before checking (repeatable), e.g.
                     the test helper that configures SnapDiff
-h, --help           Show the help text
```

By default, the doctor runs with the gem's default configuration. If your
application configures `SnapDiff` in a test helper, load it so the doctor sees
your settings:

```bash
bundle exec snap_diff doctor --require ./test/test_helper
```

## Exit codes

| Exit code | Meaning |
| --- | --- |
| `0` | No check failed (warnings may be present) |
| `1` | At least one blocking check failed |
| `2` | Usage error or `--require` failed to load |

`--require` load failures (missing file, syntax error, or an exception raised while loading)
are reported concisely and exit with status `2`.

The doctor is read-only: it only inspects the environment and your repository
and never takes or compares screenshots.

## Programmatic use

```ruby
require "snap_diff/doctor"

doctor = SnapDiff::Doctor.new
checks = doctor.run
checks.each do |check|
  puts "[#{check.status}] #{check.name}: #{check.summary}"
  puts "  fix: #{check.fix}" if check.fix
end
exit doctor.exit_code
```
