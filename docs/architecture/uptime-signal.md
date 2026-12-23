# Uptime signal and daily KPI note

Status: proposed on 2026-12-23. U1, U2, and U3 are built, and U4 is planned.
This document is the design of task D13 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the signal, the rule for "down", the alarm, and the daily note.
[`agent-hierarchy.md`](agent-hierarchy.md#observability-and-kpis---partial) owns the list of KPIs.
[`event-record.md`](event-record.md#kpis) owns how the event record gives a KPI.

## Summary

- The present liveness probe already examines each registered permanent agent each minute. The design saves its answer.
- The probe cannot see the Orchestrator, because the watcher ends with it. The present monitor of the machine examines the Orchestrator.
- An agent is down when its last good signal is two minutes old and the measurement continues.
- An agent that cannot be reached gives one alarm for each failure. A planned stop gives none.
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
| `absent` | The computer answered, and the process is not present. This includes a lead on a runtime that the watcher cannot start again, such as `cursor` or `agy`. |
| `unreachable` | The other computer did not answer (SSH exit 255). |
| `unclear` | The probe answered, but it cannot decide. |
| `planned` | The value is `absent` or `unreachable`, and a planned stop is active. A suspended agent also gets this value. |

| Part | Writer | Time |
|---|---|---|
| Agents below the Orchestrator | `secondmate_liveness_tick` in `bin/fm-watch.sh`, after each probe | Each 60 s, plus one poll of 15 s |
| A lead that the watcher started again | The same function writes a second line, `up`, when `fm_secondmate_liveness_relaunch` succeeds | At that moment |
| Orchestrator | The monitor in `bin/fm-capacity.sh`, at each sixth measurement | Each 60 s |
| Memory, processor, and disk | The same monitor, as a line of the kind `machine` | Each 60 s |

- The monitor is a separate process, so it can continue when the Orchestrator stops.
  It exists only with `config/machine-guard`. Without that file, the state of the Orchestrator is `unknown`.
- `tests/fm-machine-guard.test.sh` proves that the monitor continues after its terminal closes and after its session process is killed.
  When the complete computer or its Linux system stops, the monitor stops too. The state is then `unknown`, and no alarm comes.
- The readers are `bin/fm-uptime.sh show`, the alarm, and the daily note.
- `show` prints one line for the Orchestrator and for each registered agent: name, state, and start time of the state.
  A registered agent without a line is `unknown`.
- A record without an endpoint gives no line.
- An agent without a registration is not permanent, so it has no signal. A retired lead is an example.

### When an agent is down

The count starts at the last `up` or `planned` line. When the files have no such line, it starts at the oldest line.
A gap is a time of more than 120 s between two lines, because nobody measured in it.
The count starts again at the first line after a gap in these two cases:

- The line before the gap is `up` or `planned`.
- The line after the gap is `unreachable`. The network can be late after a sleep of the computer.

| State | Condition |
|---|---|
| `up` | The newest line is `up`. |
| `pending` | The newest line is `absent` or `unreachable`, and the count is below 120 s. |
| `down` | The newest line is `absent` or `unreachable`, and the count is 120 s or more. |
| `planned` | The newest line is `planned`. |
| `unknown` | The newest line is `unclear`, or it is more than 120 s old, or there is no line. |

The reader calculates the state from the files of the last eight days.
A stopped agent thus shows as down in two minutes and does not wait for a new probe.
`pending` says that the agent was not present at the last probe, but that a restart can still be in progress.

The watcher ends at each wake, and the Orchestrator starts it again.
When a long turn leaves no watcher for more than two minutes, the state is `unknown` and not `down`.
The two minutes are thus valid only while a watcher runs.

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
| Restart, planned or automatic | The new `up` comes before 120 s. After an automatic start, the watcher writes it immediately. | `pending`, then `up`, and no new alarm |
| Slow or failed restart | No `up` in 120 s | `down` |
| Planned stop | `bin/fm-uptime.sh planned <name> <minutes>` before the stop | `planned`, no alarm, and no automatic start |
| End of a planned stop | One of the four conditions below | The normal rule applies again. |
| Retirement | The record of the agent does not exist. | No line |

- Today, the watcher starts a stopped lead again in about one minute, also after an ordered stop.
  The mark of the planned stop thus also stops the automatic start in `secondmate_liveness_tick`.
- The mark is one file, `state/uptime/planned-<name>`. It ends at the first of these conditions:
  - Its time ends. The limit is 7 days.
  - An `up` comes after a `planned` line. The agent runs again, so a later failure is not planned.
  - No `planned` line comes in the first 10 minutes. The stop did not occur, or the agent stopped and started between two probes.
  - The command `planned <name> off` runs.
- While the mark is active, a present process still gives `up`, and an unreachable computer gives `planned`.
  A planned stop of the other computer thus gives no alarm.
- The mark has no effect on the check at the start of a session. That check starts each absent lead, as today.

## The alarm

| Failure | Alarm | Target |
|---|---|---|
| Process `absent` below the Orchestrator | The present wakes of the automatic start: started again, failed, or paused. There is no new alarm. One failure can thus give three wakes for failed starts and one for the pause. | Orchestrator |
| Agent `unreachable` and `down` | One new `check: uptime` wake. It names all agents that became unreachable in the same pass. | Orchestrator |
| Orchestrator `down` | One call of the channels in `config/wedge-alarm`. | User |

- The rule of one alarm is only for the last two rows. Main owns the wakes of the automatic start.
- A lead on a runtime that the watcher cannot start again has no such wake. Only `show` and the note have its failure.
- The writer makes the file `state/uptime/alarm-<name>` after it queues the wake for a lead.
  For the Orchestrator, it makes the file before it calls the user. A full disk thus cannot repeat the call each minute, but a call that fails is not sent again.
  While the file exists, it gives no second alarm.
- The first `up` removes the file. Only then can a new failure give an alarm.
- The recovery gives no wake. `show` and the note have it.
- The alarm comes at the first measurement after the state becomes `down`. This is 90 s later at most in normal conditions.
- [`../wedge-alarm.md`](../wedge-alarm.md) owns the channels.
  Linux has no default channel. The user selected a desktop notification on the laptop.
  The Orchestrator writes the one `command:` line for it when the build is on main. Without the line, only `show` and the note have the failure.
- The Orchestrator decides what the user must know, as for each other wake.

## The daily note

`bin/fm-kpi-note.sh` writes the note of the day before.
It is on only in a home with `config/uptime` and the line `scope=kpi` in `config/context-store`, so a home without a store gets no wake.

- **Time:** the first liveness pass of the watcher after 00:10 local time starts it in the background.
  When the computer is off at that time, the first pass after the start does it.
- **Missed days:** it writes one note for each missed day, for seven days at most.
- **Again:** a second run writes the same note again. The file `state/uptime/last-note` holds the last completed day.
  A failed run is tried again after 30 minutes, and the first failure of a day gives one wake.
- **Collection:** `bin/fm-kpi-note.sh count <date>` prints the numbers of one home as JSON.
  The script runs it for the root home and for each registered local home. For a home on the other computer, it uses `bin/fm-on.sh`.
- **Write:** one call of `bin/fm-context.sh set kpi/<date>`, with one field for each KPI.
- **Private data:** `count` prints only numbers, machine names, agent names, worker types, account labels, and skill names.
  No item, task name, or other text leaves a home. The context store is private.
  Agent names, account labels, and skill names are free text of a home. A name of a client in them also goes into the note, so do not use one.
- **Cleanup:** the script removes files of the signal that are more than eight days old.

### The fields

All 12 KPIs of the list are always in the note.
A KPI without a value is `unknown`, with the reason. Zero means that somebody counted and found none.
Each value also has the number of homes and of records that gave no value.

| KPI | Record | Value for the day | `unknown` until |
|---|---|---|---|
| Uptime of the permanent agents | `state/uptime/` | For each agent, the part of the measured time with `up`. The minutes `absent`, `unreachable`, `planned`, and not measured are separate. | - |
| Memory, processor, and disk of each machine | The `machine` lines | Lowest memory, highest load, and lowest disk | The machine has `config/machine-guard` |
| Early stops and refused starts | Event record | Two counts. Each `task.start_refused` event counts. | Refused starts: S8 of D8, and the first such event of the home |
| Time from order to result | Event record | Median of the tasks with a first result on that day | - |
| Results accepted at the first proof | `task.finished` of the reviewer | Accepted and total | P3 of D10 and R1 |
| Number of reviews for each item | `task.finished` | Average | R1 |
| Time that work waits for the user | `bin/fm-captain-hold.sh list --json` | Number of decisions that opened on that day or before and are still open, and the oldest age at the end of the day | The day ended more than 24 hours ago, because the list does not have the answered decisions |
| Time from PR open to merge | Event record | Median of the merges | - |
| Tokens for each accepted item | `task.finished` | Average of input, output, cache reads, and cache writes of the items accepted on that day. An item with one unknown count is not in the average. | R3 |
| Part of the work tasks that use the work account | `task.finished` | Count of each account label | R1 |
| Skills opened for each worker type | `skills_used` in `result.json` | Count of each skill for each type | R1, for the type |
| Corrections from the user | Item | - | An item has a field for corrections. No design has that field now. |

- A home without `config/fleet-ledger`, or without an event before the end of the day, has no numbers of the event record. The note counts it as a home without a value.
- The note uses only events before the end of its day, so a later run gives the same values from the event record.
  A known value stays when a later run finds it, or a part of it, `unknown`.
  It also stays when more homes give no value in the later run.
- No event shows that a home can record refused starts. A home without such an event thus gives no value, and not zero.
- An item with a review on that day is accepted when the last review of each examined task is `pass`.
  A task of that item that still runs has no `task.finished`, so its tokens are not in the sum.
- A line of the signal is valid until the next line, for 120 s at most. The remaining time is not measured.
- `planned` and time that is not measured do not change the part with `up`.
- An item counts in the note of each day on which one of its reviews ends, with all its reviews until the end of that day.
  An item with reviews on two days thus counts in both notes, so do not add the notes of different days.
  The numbers of an item come only from the home of its tasks.
- Only a home with `config/uptime` measures agents, and only one with `config/machine-guard` measures its machine.
  Each other lead home thus counts as a home without a value for these two KPIs, also when the note is complete.
- The final message of a reviewer has no field for skills. The note gives the number of these reviews without a source.
- When the event record of a home has its first event during the day, each KPI from that record says it. The values are then for a part of the day.
- When all open decisions have no date, the value is `unknown`, and not zero.
- The `machine` lines have one of six measurements, so a shorter low value can be absent.
- When two homes give the same machine, the note uses it one time.

## Build tasks

U1, U2, and U3 are built. U4 is planned. No task changes `bin/fm-spawn.sh`.

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| U1 | - | `bin/fm-uptime.sh`, `bin/fm-secondmate-liveness-lib.sh`, `bin/fm-watch.sh`, `bin/fm-test-run.sh`, `tests/fm-uptime.test.sh`, `tests/fm-secondmate-liveness.test.sh`, `docs/configuration.md`, `docs/scripts.md`, `bin/fm-teardown.sh` | Write the lines of the leads. Add `show`, `planned`, and the alarm for an unreachable agent. | A stopped agent shows as `down` 120 s after its last `up`. An unreachable one also gives one wake only, and a second one only after an `up`. A restart below 120 s, a planned stop, and a gap give no `down`. A successful automatic start gives an `absent` line and then an `up` line in one pass of the real watcher. A planned stop is not started again. The mark ends at the first `up` after a `planned` line, and after 10 minutes without one. Without `config/uptime`, the watcher writes nothing. |
| U2 | U1 | `bin/fm-capacity.sh`, `bin/fm-uptime.sh`, `bin/fm-supervise-daemon.sh` for the title, `docs/configuration.md`, `tests/fm-uptime.test.sh`, `tests/fm-machine-guard.test.sh`, `docs/wedge-alarm.md` | Write the lines of the Orchestrator and of the machine. The lock states `free` and `stale` give `absent`. A lock with a number that a different program now uses also gives `absent`: the state is then `unknown`, and `FM_LOCK_INSPECT_LIVE_HARNESS` is `false`. Send the alarm of the Orchestrator to the user. A user who closes the Orchestrator without a mark gets this alarm, and the text of the alarm says it. | The monitor continues after a real terminal of a laboratory session closes and after its session process is killed. `show` gives `down` 120 s later, and the recorder of the channel gets one call. A lock with the number of a different program gives the same result. |
| U3 | U1, R1 of D11 | `bin/fm-kpi-note.sh`, `bin/fm-kpi-note.jq`, `bin/fm-watch.sh`, `bin/fm-test-run.sh`, `tests/fm-kpi-note.test.sh`, `tests/fm-uptime.test.sh`, `docs/configuration.md`, `docs/scripts.md` | Write the daily note. Tell the user in `docs/configuration.md` that agent names, account labels, and skill names go into the note. | With invented records, the note has all 12 KPIs with the calculated values. With empty homes, it has the same 12 fields, all `unknown`. An unreachable home is counted. A second run changes no value. |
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
