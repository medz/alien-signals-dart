# Paired signal measurements

## Comparable work

The **preset** suite uses the working copy through its ordinary
`signal`, `computed` and `effect` functions. Peers use their public equivalents.
Time one complete synchronous transaction through the return of the final
setter or explicit read. Only compare graphs that produce the same initial
delivery, ordered values, computed evaluation counts at each write boundary
and post-disposal behavior for the input stream. Equality policies, nested
writes or detached lifetimes that produce different behavior are outside the
comparison. An effect tracks reads and runs initially on **both** sides.

The **system** suite is a separate downstream example on the DartNative JIT
host. [FixedSignal](fixed_signal.dart) imports only the public graph engine.
It links one watcher per callback, commits the integer before propagation and
unlinks by callback identity. Both sides run [the same body](listeners.dart)
using `.value`, `addListener` and `removeListener`. Registration is silent.
Callbacks only read the source. This example makes no claim about reentrant
writes, edits during delivery, computed tracking or effect ownership.
Delivery covers 1, 8 and 256 subscribers and repeated values. Attach cases
include creating 1, 8 or 64 callbacks, adding them, notifying once, removing
them and writing again. Never rank these results against tracked effects.

The JIT host runs DartNative and the candidate together. The independent AOT
default is void_signals 1.0.0. Other peers are jolt 3.2.2, state_beacon_core
3.1.5, preact_signals 7.0.0 and signals_core 7.0.0. Report each separately.
The last two share an implementation. Each comparison uses one creation API.

state_beacon_core normally batches work asynchronously. For this synchronous
test only, install a manual scheduler. Flush after setting up effects and
after each observed write, including that cost inside the transaction.
No flushing is necessary for the unobserved writes marked in graphs.dart.
These results describe the cost of the synchronous contract.

## Before timing

* Freeze all candidate Dart sources in the output directory before building
  either side. The 3.12 test host needs constructor syntax expanded in generated
  copies. The independent 3.14 AOT build uses the original library files.
* Read the workload templates, shared Dart code and sizes once per run. Hash
  that snapshot and use it for every audit and timed build.
* Emit direct calls from graphs.dart. There is no dynamic adapter around reads,
  writes or computed callbacks. In a separate build compare initial events,
  128 transactions, observer IDs, values, getter counts at each setter return
  and 64 post-stop transactions. Each page stops its effects, releases owned
  computeds as required and writes the shared theme after detaching. The
  deferred case has no subscription. It consumes one explicit read after
  eight writes. Attach cases also check their final write inside the transaction.
  These self-contained cases have no extra post-stop writes.
* Verify each cumulative callback count and sum against a closed form after
  setup and each segment. Omit instrumentation from timed calls except for
  consuming values and counting callbacks. Fail the run on any discrepancy.
* `sizes.json` and `listener_sizes.json` fix the counts per segment. The
  original pilots targeted roughly 10 ms in multiples of 64 transactions.
  The downstream demo reuses the fixed-subscription counts. Use equal counts
  for every peer. Keep sizes, the seed (419037), the schedule, the source
  hashes and the tool versions. No data-dependent stopping. Pilot and daily
  runs stay outside the full results.

## Daily schedule

The default preset covers one and eight effects, an eight-level chain,
a dynamic branch, a 32-row sum, a diamond, both fork orders, object selection
and deferred reads. The separate system suite defaults to all seven cases.
One peer and its same-code control each run four mixed starts. A random
sequence, its reverse, a rotation and its reverse give each case an early and
late position. Cross both import orders with both source assignments in JIT.
Use four warm-up and four recorded blocks per start. Each segment uses about
one eighth of the full count, rounded up to a multiple of 64. All selected
graphs still pass the event audit before any timed work.

The POSIX alarm covers setup and sampling together for 60 seconds. The runner
renames `raw.jsonl.partial` to `raw.jsonl` only after cancelling the alarm.
Replay ignores interrupted recordings. Keep every block of a complete run.
Daily results are descriptive and never trigger an automatic retry, a larger
suite or a ranking.

## Full schedule

One timed worker at a time. Two replicas on each side. Run A B B A B A A B
or its complement per block. The two sets of positions have identical sums and
sums of squares. Rotate each replica into each position once per four blocks.
Balance setup and first run across starts. Discard exactly four warm-up blocks.
Retain all eight subsequent blocks, including pauses. Inputs advance
continuously, with the same prefix for each replica at each block boundary.

* Fresh uses 24 independent starts per scenario. For JIT each start runs both
  libraries in one new official test VM and isolate. AOT compiles only the
  selected graph entry into each separate executable. Two child processes per
  executable block on standard input between turns.
* Mixed uses 56 starts for the preset or 14 for the seven system cases.
  All scenarios share a program.
  A Williams design with reversed sequences places each scenario twice at
  each position and each ordered pair twice in adjacent positions. Both JIT
  import orders occur equally often. Also reverse the library assigned to
  each JIT source file and the corresponding slot IDs in half of the starts.
  Analyze fresh and mixed separately. Compiling other value types into the
  same program can change AOT specialization even on an integer-only graph.
* Shuffle the real comparisons and the same-code control within each launch
  group. JIT A/A uses independent copies of the current library. AOT A/A runs
  exactly the same executable on both sides. Never run other benchmark suites
  concurrently. Do not stop background jobs, force GC, or change power policy.

## Decision rule fixed before the full runs

Report candidate time divided by reference time minus one. A negative value
means less time. Sum each side's four equal-length segments within each block.
Take the median log ratio within a start, then the median across starts.
Use the order-statistic interval for the median with at least 95% coverage
under independent starts. Report exact two-sided paired sign tests with Holm
correction over all selected graphs per comparison and mode. The unit is a fresh
start, even if there are millions of operations. Intervals are pointwise.

A direction needs all of the following in each mode.

* Corrected p below .05, interval excludes zero and no corrected A/A signal.
* Absolute log effect exceeds log(1.02) and the empirical 95th percentile
  of absolute log effects for A/A and the two within-library replica splits.
* Thread CPU time, both import-order and file-assignment halves in JIT
  (the same start-index splits in AOT), early and late sample blocks,
  and the load-matched subset agree on direction. At least half the starts
  must have two or more matched blocks. Without these counters report only
  descriptive results.

For matching, use per-side block totals. Require thread CPU / elapsed at least
90% on both sides, difference at most 3 percentage points, ratio of cycles
per process CPU second within a factor 1.05, and system busy fraction within
10 percentage points. Keep all blocks in the primary analysis. Matching can
exclude GC costs, so show its coverage and flag disagreements. Report a robust
lead or regression only if both fresh and mixed runs pass in that direction.
Keep individual regressions visible. No overall score or cross-VM extrapolation.
