# Uptime signal and daily KPI note

Status: proposed on 2026-12-23. Each part of the build is planned, and no script does it now.
This document is the design of task D13 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the signal, the rule for "down", the alarm, and the daily note.
[`agent-hierarchy.md`](agent-hierarchy.md#observability-and-kpis---partial) owns the list of KPIs.
[`event-record.md`](event-record.md#kpis) owns how the event record gives a KPI.

## Summary

- The present liveness probe already examines each registered permanent agent each minute. The design saves its answer.
- The probe cannot see the Orchestrator, because the watcher ends with it. The present monitor of the machine examines the Orchestrator.
- An agent is down when its last good signal is two minutes old and the measurement continues.
- Each failure gives one alarm. A planned stop gives none.
- One new script, `bin/fm-uptime.sh`, owns the signal. A second one, `bin/fm-kpi-note.sh`, writes the note.
- The file `config/uptime` in the root home turns both on. Without the file, nothing changes.
- There is no new service, no new timer, and no dependency.

```mermaid
flowchart LR
  W[Watcher of the Orchestrator] -->|probe each minute| L[Permanent agents<br/>on each computer]
  M[Monitor of the machine] -->|session lock each minute| O[Orchestrator]
  W --> R[(state/uptime)]
  M --> R
  R --> S[fm-uptime.sh show]
  R --> N[fm-kpi-note.sh]
  E[(Event record<br/>of each home)] --> N
  N --> K[(kpi/ note)]
```

## Which present record shows that an agent runs

Each line was read in `main` at commit `e2bd6e42`.

| Record | What it proves | Decision |
|---|---|---|
| Watcher beacon, `state/.last-watcher-beat` | A watcher works in that home. An idle home has no watcher, so a healthy idle agent has an old beacon. | Not used |
| Home summary, `state/home-summary.json` | A watcher or a session wrote it. It has the same defect. | Not used |
| Liveness probe, `bin/fm-secondmate-liveness-lib.sh` | The process of the agent is present at its recorded endpoint, on this or on a different computer | Used for each agent below the Orchestrator |
| Session lock, `fm_session_lock_inspect` in `bin/fm-session-lock-lib.sh` | The process that holds the session of a home is present | Used for the Orchestrator |

The signal proves that the process is present. It does not prove that the agent answers.
The present check of old wakes in `bin/fm-watch.sh` stays the owner of an agent that is present but does no work.

## The signal

Each measurement adds one line to `state/uptime/<date>.tsv` in the root home: time, kind, name, and value.
The date is the local date. The time of a line is the start of its probe.

| Value | Meaning |
|---|---|
| `up` | The process is present. |
| `absent` | The computer answered, and the process is not present. |
| `unreachable` | The other computer did not answer (SSH exit 255). |
| `unclear` | The probe answered, but it cannot decide. |
| `planned` | The process is not present, and a planned stop is active. A suspended agent also gets this value. |

| Part | Writer | Time |
|---|---|---|
| Agents below the Orchestrator | `secondmate_liveness_tick` in `bin/fm-watch.sh`, after each probe | Each 60 s, plus one poll of 15 s |
| Orchestrator | The monitor in `bin/fm-capacity.sh`, at each sixth measurement | Each 60 s |
| Memory, processor, and disk | The same monitor, as a line of the kind `machine` | Each 60 s |

- The monitor is a separate process, so it can continue when the Orchestrator stops.
  It exists only with `config/machine-guard`. Without that file, the state of the Orchestrator is `unknown`.
- The code starts the monitor in its own session, but no test proves that it continues after each way to close the terminal.
  U2 must prove this first. If the monitor stops too, the state is `unknown` and no alarm comes.
- The readers are `bin/fm-uptime.sh show`, the alarm, and the daily note.
- `show` prints one line for the Orchestrator and for each registered agent: name, state, and start time of the state.
  A registered agent without a line is `unknown`.
- An agent without a registration is not permanent, so it has no signal. A retired lead is an example.

### When an agent is down

The count starts at the last `up`.
When the next line is more than 120 s after that `up`, the count starts at that next line, because nobody measured before it.

| State | Condition |
|---|---|
| `up` | The newest line is `up`, or the count is below 120 s. |
| `down` | The newest line is `absent` or `unreachable`, and the count is 120 s or more. |
| `planned` | The newest line is `planned`. |
| `unknown` | The newest line is `unclear`, or it is more than 120 s old. |

The reader calculates the state, so a stopped agent shows as down in two minutes and does not wait for a new probe.
A computer that sleeps gives no false failure, because the count starts again after the gap.

## The agent on the other computer

- The probe uses the present SSH connection. An off computer or a stopped network gives `unreachable` after 15 s at most.
  A connection that breaks during the probe gives it after about 45 s.
- After 120 s without an `up`, the agent is down with the reason `unreachable`.
- The Orchestrator cannot know if the agent still works there. The text thus says "cannot be reached from this computer" and does not say "stopped".
- An unreachable agent is never started on a different computer. [`../remote-secondmates.md`](../remote-secondmates.md) owns that rule.
- The probes run one after the other. With three or more agents on an unreachable computer, a line can be late, and the state can be `unknown` for a short time.
- When the computer of the Orchestrator stops, nobody measures. The time becomes `unknown` in the note, and no alarm is possible.
  An observer on the always-on computer is not part of D13.

## Planned stop, restart, and failure

| Case | How the signal knows it | Result |
|---|---|---|
| Restart, planned or automatic | The new `up` comes before 120 s. | No `down` and no alarm |
| Slow or failed restart | No `up` in 120 s | `down` |
| Planned stop | `bin/fm-uptime.sh planned <name> <minutes>` before the stop | `planned`, no alarm, and no automatic start |
| End of a planned stop | The time ends, or `planned <name> off` | The normal rule applies again. |
| Retirement | The record of the agent does not exist. | No line |

- Today, the watcher starts a stopped lead again in about one minute, also after an ordered stop.
  The mark of the planned stop thus also stops the automatic start in `secondmate_liveness_tick`.
- The mark is one file with an end time, `state/uptime/planned-<name>`. The limit is 7 days, so a forgotten mark does not hide a failure.
- While the mark is active, a present process still gives `up`.
- The mark has no effect on the check at the start of a session. That check starts each absent lead, as today.

## The alarm

| Failure | Alarm | Target |
|---|---|---|
| Process `absent` below the Orchestrator | The present wakes of the automatic start: started again, failed, or paused. There is no new alarm. | Orchestrator |
| Agent `unreachable` and `down` | One new `check: uptime` wake. It names all agents that became unreachable in the same pass. | Orchestrator |
| Orchestrator `down` | One call of the channels in `config/wedge-alarm`. | User |

- The writer makes the file `state/uptime/alarm-<name>` after the alarm is queued or sent. While the file exists, it gives no second alarm.
- The first `up` removes the file. Only then can a new failure give an alarm.
- The recovery gives no wake. `show` and the note have it.
- The alarm comes at the first measurement after the state becomes `down`. This is 90 s later at most in normal conditions.
- [`../wedge-alarm.md`](../wedge-alarm.md) owns the channels.
  Linux has no default channel, so the user must give one `command:` line. Without it, only `show` and the note have the failure.
- The Orchestrator decides what the user must know, as for each other wake.

## The daily note

`bin/fm-kpi-note.sh` writes the note of the day before.

- **Time:** the first liveness pass of the watcher after 00:10 local time starts it in the background.
  When the computer is off at that time, the first pass after the start does it.
- **Missed days:** it writes one note for each missed day, for seven days at most.
- **Again:** a second run replaces the same note. The file `state/uptime/last-note` holds the last completed day.
  A failed run is tried again after 30 minutes, and the first failure of a day gives one wake.
- **Collection:** `bin/fm-kpi-note.sh count <date>` prints the numbers of one home as JSON.
  The script runs it for the root home and for each registered local home. For a home on the other computer, it uses `bin/fm-on.sh`.
- **Write:** one call of `bin/fm-context.sh set kpi/<date>`, with one field for each KPI. The root home needs `scope=kpi`.
- **Private data:** `count` prints only numbers, machine names, agent names, and worker types.
  No item, task name, client name, or text leaves a home. The context store is private.
- **Cleanup:** the script removes files of the signal that are more than eight days old.

### The fields

All 12 KPIs of the list are always in the note.
A KPI without a value is `unknown`, with the reason. Zero means that somebody counted and found none.
Each value also has the number of homes and of records that gave no value.

| KPI | Record | Value for the day | `unknown` until |
|---|---|---|---|
| Uptime of the permanent agents | `state/uptime/` | For each agent, the part of the measured time with `up`. The minutes `absent`, `unreachable`, `planned`, and not measured are separate. | - |
| Memory, processor, and disk of each machine | The `machine` lines | Lowest memory, highest load, and lowest disk | The machine has `config/machine-guard` |
| Early stops and refused starts | Event record | Two counts | Refused starts: S8 of D8 |
| Time from order to result | Event record | Median of the tasks with a first result on that day | - |
| Results accepted at the first proof | `task.finished` of the reviewer | Accepted and total | P3 of D10 and R1 |
| Number of reviews for each item | `task.finished` | Average | R1 |
| Time that work waits for the user | `bin/fm-captain-hold.sh list --json` | Number of open decisions, and the oldest age at the time of the note | Answered decisions have no time in this list |
| Time from PR open to merge | Event record | Median of the merges | - |
| Tokens for each accepted item | `task.finished` | Average of the items accepted on that day | R3 |
| Part of the work tasks that use the work account | `task.finished` | Count of each account label | R1 |
| Skills opened for each worker type | `skills_used` in `result.json` | Count of each skill for each type | R1, for the type |
| Corrections from the user | Item | - | An item has a field for corrections. No design has that field now. |

- A home without `config/fleet-ledger` has no numbers. The note counts it as a home without a value.
- A line of the signal is valid until the next line, for 120 s at most. The remaining time is not measured.
- `planned` and time that is not measured do not change the part with `up`.
- An item counts on the day of its last review. The numbers of an item come only from the home of its tasks.
- The `machine` lines have one of six measurements, so a shorter low value can be absent.
- When two homes give the same machine, the note uses it one time.

## Build tasks

All tasks are planned. No task changes `bin/fm-spawn.sh`.

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| U1 | - | `bin/fm-uptime.sh`, `bin/fm-secondmate-liveness-lib.sh`, `bin/fm-watch.sh`, `bin/fm-test-run.sh`, `tests/fm-uptime.test.sh`, `tests/fm-secondmate-liveness.test.sh`, `docs/configuration.md`, `docs/scripts.md`, `.agents/skills/operational-home-layout/SKILL.md` | Write the lines of the leads. Add `show`, `planned`, and the alarm for an unreachable agent. | A stopped agent shows as `down` 120 s after its last `up`. An unreachable one also gives one wake only, and a second one only after an `up`. A restart below 120 s, a planned stop, and a gap give no `down`. A planned stop is not started again. Without `config/uptime`, the watcher writes nothing. |
| U2 | U1 | `bin/fm-capacity.sh`, `bin/fm-uptime.sh`, `tests/fm-uptime.test.sh`, `tests/fm-machine-guard.test.sh`, `docs/wedge-alarm.md` | Write the lines of the Orchestrator and of the machine. Send the alarm of the Orchestrator to the user. | The monitor continues after a real terminal of a laboratory session closes and after its session process is killed. `show` gives `down` 120 s later, and the recorder of the channel gets one call. |
| U3 | U1, R1 of D11 | `bin/fm-kpi-note.sh`, `bin/fm-watch.sh`, `bin/fm-test-run.sh`, `tests/fm-kpi-note.test.sh`, `docs/configuration.md`, `docs/scripts.md` | Write the daily note. | With invented records, the note has all 12 KPIs with the calculated values. With empty homes, it has the same 12 fields, all `unknown`. An unreachable home is counted. A second run changes no value. |
| U4 | U2, U3 | `docs/verification/supervision.md`, `docs/architecture/agent-hierarchy.md`, `docs/architecture/agent-hierarchy-build-plan.md` | Prove the row D13 in a laboratory home with one real agent. | The stopped agent shows as down in two minutes, and the note of that day has all 12 KPIs |

```mermaid
flowchart LR
  R1[R1 of D11] --> U3
  U1 --> U2 --> U4
  U1 --> U3 --> U4
```

- The tests use a changed clock or lines with old times, so no test waits two minutes. Only U4 waits.
- U3 reads `tokens` from the design. It does not wait for R3, because the KPI is `unknown` until then.
- U1 and U3 change `bin/fm-watch.sh`, so they merge one after the other.
- `docs/documentation-audiences.json` gets no new entry in these tasks, because they add no document.

**Step back:** delete `config/uptime`. The lines, the alarms, and the note stop.

## What was left out

| Part | Why |
|---|---|
| A signal that each agent writes | An idle agent has no process that can write it, and a service would be necessary. |
| A second observer for the computer of the Orchestrator | It needs a process on the other computer and a channel to the user. The need must appear first. |
| A dashboard | `show` and the note are sufficient. |
| A target or a limit for a KPI | The Orchestrator tells the user only what is not correct. The first weeks of notes must show the normal values. |
| A new field for corrections | The owner of the item form must decide it. |

## Decision for the user

Which channel tells the user that the Orchestrator is down?
Recommendation: one `command:` line in `config/wedge-alarm` that shows a notification on the desktop.
U1 and U3 do not wait for this answer.
