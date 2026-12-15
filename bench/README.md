# Performance baseline

## Comparing implementations

The [paired benchmark](paired/protocol.md) has two separate questions.

| Suite | What runs | What it measures |
| --- | --- | --- |
| Preset (default) | The preset through `signal`, `computed` and `effect` | Synchronous writes, tracked reads, recomputation and disposal with matching observable behavior |
| System (`--system`) | A [downstream fixed signal](paired/fixed_signal.dart) importing only `system.dart` | Fixed subscriptions, delivery and removal against DartNative's `addListener` and `removeListener` |

Each suite gets its own event audit, timing schedule and same-code control.
Never combine the two sets of results. A signal constructor or subscription
method from a benchmark stays outside the package API.

### Daily check

Use Python 3.9+ and a new directory per recording. Preview the workload
without starting Dart, compiling, or writing output.

```sh
python3 -B bench/paired/run.py jit --plan
```

Pick **one** comparison. Daily runs use four mixed starts for the peer and
four for a same-code control. On POSIX hosts the runner sets a 60-second
alarm covering preparation, auditing and sampling. A timeout leaves an
incomplete recording with no verdict. Daily results show nanoseconds per
transaction for each side, both same-code controls and the number of blocks
with similar load. They are descriptive.

```sh
# Preset against DartNative in the same JIT isolate
python3 -B bench/paired/run.py jit build/daily-jit

# Preset against a separate AOT executable
python3 -B bench/paired/run.py aot build/daily-aot --peers jolt

# Downstream fixed subscriptions against DartNative
python3 -B bench/paired/run.py jit build/daily-system --system
```

The preset defaults to ten cases including both fork orders, object identity
and eight unobserved writes followed by a read. Use `--cases one,diamond` to
focus a daily run. The system suite has seven cases. No run automatically
expands into a longer comparison.

Set `DN_SDK` to a prepared DartNative 1.13.x SDK for JIT. Its test runner
needs local loopback. Generated copies expand Dart 3.13 concise constructors
for the Dart 3.12 host. For AOT set `DART` if the Dart 3.13+ SDK is outside
your path. Package resolution is offline, so cache the selected
[dependencies](paired/prepare.py) first. The default AOT peer is void_signals.

### Full evidence

Only `--full` enables fresh and mixed starts, full segments and a statistical
decision. The 28-case preset comparison with one peer takes 1,456 timed
launches including controls. It can take hours. Preview the full plan first.

```sh
python3 -B bench/paired/run.py jit --full --plan
python3 -B bench/paired/run.py aot --full --peers void jolt beacon preact signals --plan
```

For a recording, replace `--plan` with a new output directory immediately
after `jit` or `aot`. The runner snapshots the current library, checks delivery
traces before timing and writes raw samples, `summary.csv` and `starts.csv`.
To revisit an existing recording without running Dart, use
`python3 -B bench/paired/analyze.py <recording>`. The console shows the peer
first, then the working copy. In the CSV, `nsA` is the working copy and `nsB`
is the peer. Keep individual inconclusive cases and regressions visible.
Only macOS arm64 supplies the load counters required for a decision.

## Quick local baseline

Run the small suite in JIT mode:

```sh
dart run bench/baseline.dart
```

Run the same suite in AOT mode:

```sh
dart compile exe bench/baseline.dart -o /tmp/alien-signals-baseline
/tmp/alien-signals-baseline
```

The suite covers a 10 × 10 propagation graph, switching computed dependencies
(including a write to the inactive source), 32 writes in a batch, and creating,
updating, then disposing a signal/computed/effect graph. It checks the resulting
values and effect counts after measurement. Effects are disposed between cases;
the creation case disposes each graph inside the measured operation.

`benchmark_harness` warms up each case for at least 100 ms and measures it for
about 2 seconds. The four-case suite usually takes 10–20 seconds. Its default
`exercise()` calls `run()` **10 times**, so the reported `us` is **microseconds per
10 operations**, not per operation. Divide by 10 for the mean cost of one run.
For the batch case, one run contains 32 writes and one effect flush.

Compare the same Dart version, runtime mode, machine, and power settings. Run
each revision several times with other heavy work paused and compare medians;
small differences can be noise. Keep JIT and AOT results separate. The values
and effect counters add a small, consistent cost to keep results observable.

The creation case measures lifecycle time under repeated allocation, including
garbage collection and cleanup. It does **not** report allocated bytes or isolate
allocation time. Byte allocation needs a separate VM allocation profile; process
RSS also includes the VM and retained heap and is not a byte-allocation metric.

The existing width/depth matrix is still available separately:

```sh
dart run bench/propagate.dart
```

Application-style workloads (dashboard, scrolling viewport, todo list, form
validation, page navigation, and store selectors) model how apps use the API,
including mounting and disposing components. They report microseconds per
transaction:

```sh
dart run bench/application_workloads.dart
dart compile exe bench/application_workloads.dart -o /tmp/alien-signals-apps
/tmp/alien-signals-apps
```

AOT timings on Apple silicon depend on code layout: identical machine code can
differ by about 5% after unrelated code moves. Before trusting a small AOT
difference, compare instructions per operation or rebuild with unrelated code
added and check that the difference holds. These harnesses run for a fixed
time, so a faster build does more work; for instruction counts, call a
benchmark's `run()` a fixed number of times and divide the
`instructions retired` total from `/usr/bin/time -l` (macOS) by that count.
