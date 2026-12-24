# Firstmate portable test shards

`bin/fm-test-run.sh` owns portable lane composition and execution.
`bin/fm-test-isolation-proof.sh` owns the proven-isolated candidate set.
`tests/fm-test-ci-timings.tsv` holds the committed per-script CI duration hints the packer reads.

## Verification inputs

Balance hints come from successful Ubuntu CI samples, not from local runs.
The concurrent isolation proof in [fm-test-isolation-proof.md](fm-test-isolation-proof.md) establishes concurrency safety, not serial CI duration.
Local timings are not interchangeable with CI timings: platform and machine load can affect each script differently and change their relative weights.

The committed table records the median successful `duration_ms` per `tests/*.test.sh` across green main CI runs [47097184207](https://github.com/kunchenguid/firstmate/actions/runs/47097184207), [47088910373](https://github.com/kunchenguid/firstmate/actions/runs/47088910373), [47083511760](https://github.com/kunchenguid/firstmate/actions/runs/47083511760), [46952505319](https://github.com/kunchenguid/firstmate/actions/runs/46952505319), [46917905059](https://github.com/kunchenguid/firstmate/actions/runs/46917905059), [46836205214](https://github.com/kunchenguid/firstmate/actions/runs/46836205214), and [46804713521](https://github.com/kunchenguid/firstmate/actions/runs/46804713521), refreshed 2026-12-03.
Each script contributes one successful sample per run.
Any entry that is not one of those medians is named in the file's own header, together with the refresh it waits for.
Failed or cancelled scripts are ignored, so a timeout does not become a packing weight.
The median is a packing weight, not an upper bound on future durations.
A passing coverage guard does not establish a healthy job duration; refresh the table from uploaded timing artifacts when a member grows or the lane gains scripts.

The native-Windows-only `tests/fm-pi-windows-shell-invocation.test.sh` is skipped by the portable CI shards, and the table records that Ubuntu skip duration.
Measure a real Windows duration through the focused Git Bash runner rather than a portable skip.

A timed-out shard may upload no artifact, so a complete green run is what keeps the slowest scripts measured in the shard that needs them most.

The new `tests/fm-ask-freshness.test.sh` serial hint is provisionally 1000 ms, above the slowest of five successful local macOS arm64 `bin/fm-test-run.sh` samples (613-635 ms) on 2026-11-13, until the next CI refresh replaces it with an Ubuntu timing-artifact median.
The 2026-12-02 `tests/fm-abacusai-harness.test.sh` serial hint of 15000 ms is provisional pending a Linux CI measurement, lowered so the suite packs into the existing 19 serial shards; local runs took about 35000 ms on Linux arm64 and up to 46979 ms on macOS arm64.
The 2026-11-30 `tests/fm-abacusai-signals-live-e2e.test.sh` hint of 345 ms is the slowest of three skipped opt-in runs (328-345 ms) on a macOS arm64 host.
Replace both with Ubuntu timing-artifact maxima at the next CI refresh; this is not whole-shard CI timing evidence.
The 2026-10-31 serial hints for the nine fork-only suites (`fm-architecture-sync`, `fm-board-report`, `fm-evidence`, `fm-graphify-setup`, `fm-otel-cli-lib`, `fm-retrospective`, `fm-spawn-issue`, `fm-team-routing`, `fm-youtrack`) are the Ubuntu durations of fork CI run [41163757060](https://github.com/guilherme-r-monteiro/firstmate/actions/runs/41163757060) plus 20 percent, until a fork CI refresh replaces them.

## Parallel lanes

The two parallel lanes use longest-processing-time assignment over the committed hints.
CI runs each lane with `--jobs 2`, so wall time tracks the longest member rather than the sequential sum.
[`tests/fm-pi-primary-types.test.sh`](../tests/fm-pi-primary-types.test.sh) owns its typecheck dependencies independently of the lane's installed Pi runtime; both parallel jobs install the Pi package and fail on that gate skip so a packed move cannot silently skip it.
Read the derived packing estimates with `bin/fm-test-run.sh --check-coverage`; its header and `--help` own the output fields and the selection-specific `--list-scheduled` weight rules.
The largest individual hint sets a lower bound on the estimated duration of any split, regardless of how evenly the remaining work is assigned.
The CI cap follows the three-tier timeout policy in [Timeouts](#timeouts) below.

[`tests/fm-test-run.test.sh`](../tests/fm-test-run.test.sh), in `test_portable_parallel_lanes_stay_duration_balanced`, requires every parallel member to have a hint and the lane sums to differ by no more than five percent of the larger sum.
Its scheduling regressions also check stored parallel lane order and preserve committed-weight scheduling for other selections.
These checks do not detect a script outgrowing an existing hint or establish measured job headroom.
Refresh `tests/fm-test-ci-timings.tsv` whenever the parallel set gains scripts or a member grows materially.

## Portable serial remainder

`portable-serial` includes every `tests/*.test.sh` that is neither proven-isolated nor `real-herdr-gated`.
It keeps watcher, lock, AFK, real tmux, daemon, secondmate lifecycle, bootstrap, the `live-harness-optin` family, GUI-backend, and other unproven work serial.
Membership is derived rather than enumerated, so a newly added test lands here by default.

## Portable serial CI shards

`portable-serial-<k>of<n>` splits the remainder across `n` separate CI runners.
Each shard is still strictly serial in itself, and separate runners mean no two of these stateful scripts ever share a machine, so the split needs no concurrency isolation proof.

`bin/fm-test-run.sh` owns `n` (currently 19) and refuses any lane whose `of<n>` disagrees with it.
`.github/workflows/ci.yml` derives the same `n` from `strategy.job-total` rather than a literal, so changing the shard count in either file without the other fails the lane loudly instead of leaving part of the required suite unrun.

Assignment is longest-processing-time bin packing over the committed duration hints.
A script with no hint gets the conservative `PORTABLE_SERIAL_DEFAULT_WEIGHT_MS` default.
Hints only affect balance: the coverage guard keeps the partition complete and disjoint whatever they say, so a stale hint costs a slower shard rather than lost coverage.
The packing target is 15 minutes (`serial_budget_ms=900000`).
`--check-coverage` refuses a modeled multi-script shard above that target; an indivisible suite may occupy a shard alone when its own hint is already above 15 minutes.
`bin/fm-test-run.sh --check-coverage` reports the unmeasured share as `serial_unhinted=` and refuses past `PORTABLE_SERIAL_MAX_UNHINTED_PERCENT`.

`bin/fm-test-run.sh` owns the per-shard packing, so its `--check-coverage` output is the current account of lane size and coverage rather than a copied inventory.
[`tests/fm-test-run.test.sh`](../tests/fm-test-run.test.sh), in `test_portable_serial_packing_budget_boundary`, verifies acceptance exactly at the budget, a singleton overflow, and refusal of a multi-script overflow through the executable runner.
`tests/fm-ci-workflow.test.sh` compares the parsed CI matrix to the executable runner lanes, and the runner rejects parallel `--jobs` on a serial lane even when that shard has only one member.

## Coverage guard

`bin/fm-test-run.sh --check-coverage` verifies that both parallel lanes partition the proven-isolated set.
It also verifies that the parallel lanes, portable serial lane, and real-Herdr family are disjoint and cover every `tests/*.test.sh` script.
It separately verifies that the portable serial CI shards are non-empty, disjoint, and together equal the portable serial lane.
Its hint-coverage and modeled-budget checks are described in [Portable serial CI shards](#portable-serial-ci-shards); neither replaces inspection of actual CI timing artifacts.

## Timing artifacts

Portable shards, each portable serial shard, and the Herdr lane upload runner-generated timing JSON.
`bin/fm-test-run.sh --aggregate-json` creates the combined summary artifact.
The timing-aggregate job then runs `bin/fm-ci-budget-warn.sh`, which emits a GitHub warning annotation (never a failure) when any lane or lint partition's measured command time is at or above 20 minutes.
`.github/workflows/ci.yml` owns the exact artifact names and aggregation wiring.

## Lint partitions and end-to-end latency

`bin/fm-lint.sh` owns four canonical CI partitions.
Each partition attempts full source-aware ShellCheck analysis and runs workflow validation and backend-purity checks.
Pull requests pass `--changed` so only the canonical-set files changed since the merge-base are analyzed, still with `--external-sources` and full dataflow.
A change to lint definition files (`bin/fm-lint.sh`, `bin/fm-lint-workflows.sh`, the pinned installers, or `bin/fm-timeout-lib.sh`), including a delete or rename of any of those paths, upgrades that PR to the full canonical set.
A change to a file that another canonical script sources, found from `# shellcheck source=` directives rather than a hand list, also upgrades to the full set so an unchanged consumer cannot hide a new ShellCheck finding from the PR and then fail the full gate on main.
A delete or rename of that helper counts, including the old path of a rename.
Main pushes keep the full canonical gate.
CI caches the pinned ShellCheck and actionlint binaries and skips the download when the pin is already present.
`FM_LINT_JOBS=1` stays in force because a second concurrent ShellCheck process does not fit the hosted runner's memory envelope.

CI requires its per-root bounds, so an unenforceable deadline or address-space limit refuses lint rather than running uncapped; the script header owns the envelope, per-root execution contract, and memory fallback.
Its `--list-files` interface exposes partition membership; `tests/fm-lint.test.sh` verifies complete/disjoint executed roots, `--changed` source-aware analysis, definition-file upgrades, and fallback reporting.
The workflow uploads each partition's quiet telemetry plus its per-root lifecycle sidecar to distinguish analysis cost, memory use, and host contention.

The packing target is a complete green run under fifteen minutes including start delay.
The pause rechecks run as two scripts over the case bodies in `tests/fm-watch-triage-pause.test.sh`: that script runs the first part, and `tests/fm-watch-triage-pause-recheck.test.sh` runs the second.
Their hints are estimates from the case times of one green run, until a refresh measures them.
The remote secondmate lifecycle runs as three scripts, `provision`, `control`, and `rex`, over one body in `tests/remote-secondmate-lifecycle-cases.sh`; each script seeds and launches its own remote route, so the cost of that setup repeats three times.
The hints of those three scripts are estimates from the case times of one green run, until a refresh measures them.
Job timeouts remain hang tripwires under the policy in [Timeouts](#timeouts) below; they are not the desired healthy duration.
The layout uses nineteen serial jobs, two parallel jobs with `--jobs 2`, four lint partitions, Herdr, herdr-core, plus short checks and macOS.
The workflow retains per-PR supersession and keeps only the newest of close main pushes' runs, without changing the compliance workflow's event semantics.

## Affected-only pull request runs

This section is a fork addition; [`docs/fork/README.md`](fork/README.md) lists it.
A pull request runs only the test suites that its changed files reach.
A push to `main` always runs the full suite.
`bin/fm-test-run.sh` owns the rule: `--affected` keeps only the selected scripts that the `--changed` path-to-suite map reaches from the diff against `--base`.
`--ci-scope` prints `full` with the reason, or `affected` with the suite count, and runs nothing.

The selection stays full in these cases:

- The diff touches `bin/fm-test-run.sh`, `bin/fm-test-isolation-proof.sh`, a file under `.github/workflows/`, or a test helper.
  A test helper is a `.sh`, `.mjs`, or `.py` file under `tests/` that is not itself a test.
- The diff touches a path that has no test mapping.
- The diff deletes a file in `bin/`.
- Git cannot read the diff.
- The diff reaches more than `AFFECTED_FULL_THRESHOLD` scripts, which covers the shared libraries that many suites source.
- The base ref does not exist, or it has no common history with the head.

A moved file counts as a deleted file and a new file, so a move into `docs/` does not hide a changed script.

The `Test scope` job in `.github/workflows/ci.yml` reads `--ci-scope` once, before the test lanes start.
On a pull request with the exact answer `affected 0`, the test lanes, the macOS job, and the timing aggregate do not start.
Each other answer, also an empty or unreadable one, starts them all.
A scope job that failed or was cancelled makes the `Full suite` verdict fail.

When the lanes start, each lane job in `.github/workflows/ci.yml` runs a `Select affected tests` step first.
The step runs on pull requests only and skips every later step of the job when the lane has no affected script.
A lane job that starts and has no work still reports success under its usual check name.
A lane job that does not start has the result `skipped`, and GitHub shows it under its unexpanded name.
The macOS job does its work only when the scope is full or the diff changes a `.sh` file.

These checks run on every pull request, whatever the diff touches: lint, the coverage guard, and the repo invariants.
The coverage guard still proves that the lanes cover every `tests/*.test.sh` script, because `--check-coverage` ignores `--affected`.
The rule changes which suites run and never what a suite checks.
`tests/fm-test-run.test.sh` holds the selection rule in `test_affected_narrows_and_keeps_full_for_shared_paths`.
`tests/fm-ci-workflow.test.sh` holds the scope job.

## Local entry points

[CONTRIBUTING.md](../CONTRIBUTING.md) owns the local test policy and common entry points.
`bin/fm-test-run.sh --help` owns exact lane names, selection flags, and bounded `--jobs` mechanics.

## Timeouts

CI job timeouts follow one three-tier policy, so the workflow reads as a policy rather than as a collection of per-job numbers.
Every tier is a hang tripwire with headroom above the healthy duration, never a packing estimate or a runtime target.
A lane that reaches its tier bound needs investigation and a distribution or runtime fix, not a larger timeout to fit the same work.

| Tier | Jobs | Bound | Rationale |
|---|---|---|---|
| Fast | test scope, coverage guard, repo invariants, timing aggregate, Full suite verdict | 5 minutes | Seconds-long local work, so the tripwire only catches a hung runner. |
| Normal | lint partitions, portable parallel shards, portable serial shards, live tenant limit cases, macOS stock Bash | 30 minutes, one value shared by every job in the tier | One shared hang tripwire keeps every ordinary test and lint lane on the same policy instead of allowing per-lane packing estimates or one-off caps to set the bound. |
| Heavy | Herdr | family-run step 20 minutes under a 75-minute job-level last-resort backstop | Healthy runs finish in about 7-10 minutes, so the step tripwire fails a wedged suite while the `always()` cleanup and timing upload still run, and the job cap only catches a hang outside that step. |

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) holds the executable values and names each job's tier beside its `timeout-minutes`.
[`tests/fm-ci-workflow.test.sh`](../tests/fm-ci-workflow.test.sh) holds the policy against the parsed workflow: every job belongs to exactly one tier, the workflow carries exactly three distinct job-level values, the fast tier stays within 5-10 minutes, the normal jobs share one 30-minute budget, and the Herdr family-run step is the 20-minute tripwire below its job backstop with an `always()` teardown after it.
A passing coverage guard does not establish a healthy job duration; refresh the healthy figures above from the lanes' uploaded timing artifacts.
