# Fixed home paths in generated records

Status: proposed on 2026-12-23. The inventory is of `main` at commit `e2bd6e42`. All rows are built.
This document is the inventory for task G1 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the list of records that hold the absolute path of a home, and the correction for each one.
[`../configuration.md`](../configuration.md) owns the layout of a home.

## Summary

- A home at `/srv/one/home` that is copied to `/srv/two/home` still holds the old path in its records.
- The worst effect is silent. When the old home still exists, the copy writes to the old home, and each command reports success.
- When the old home is gone, a lead makes its old folder again and writes its report there. Nobody reads that report.
- Two records connect the homes: the registry of the leads and the parent record of a lead. Only the parent record becomes a relative path.
- The generated check files find their home from their own folder.
- All other records are corrected by one step at the start of a session. The step of the Orchestrator home also corrects its local lead homes.
- Paths outside the home stay absolute.

```mermaid
flowchart LR
  C[Copied home] --> S[Start of a session]
  S --> P{Recorded path is<br/>the present path?}
  P -->|yes| N[No change]
  P -->|no| R[Replace the old path<br/>in the listed records]
  R --> B[Bootstrap and watcher]
  N --> B
```

## What was measured

The test used one Orchestrator home, one lead home, and one worker copy, all with invented data and real scripts of `main`.
The homes were first copied, and then the old homes were removed.

| Step in the copy | Old home exists | Old home is gone |
|---|---|---|
| The lead reports to its parent | Success. The line is in the **old** status file. | Success. The old folder is made again, and the line is there. |
| The lead looks for the root home | The old root home | Not found |
| `fm-home-seed.sh validate` | Success | Success, although the recorded home of the lead does not exist |
| The files `mail`, `startup-growth`, and `contributions` `.check.sh` | They name the old home and the old code | Exit 127, no such file |
| `git status` in the worker copy | Uses the old project clone | `not a git repository` |
| `git worktree repair` in the new project clone | Not tested | The worker copy operates again |
| `fm-contributions.sh arm` | Not tested | The check file has the new path |

Each statement in the next tables without a line in this table comes from the code only.

## Records to correct

A line number is a line in `bin/` at the commit above.

### Links between homes

| Record | Written by | Read by | What fails in a copy | Smallest correction |
|---|---|---|---|---|
| `data/secondmates.md`, the field `home:` of a local lead | `fm-home-seed.sh:773` | `fm-secondmate-registry-lib.sh`, and through it the start, update, send, snapshot, cleanup, and public reply scripts. `fm-wake-lib.sh:2014` walks the leads. `fm-captain-hold.sh:2869` and `fm-fleet-snapshot.sh:1366` read the field themselves. | The copied Orchestrator uses the leads of the old home. | The path stays absolute, so no reader changes. The start step of the Orchestrator home corrects it. |
| `.fm-secondmate-parent`, the field `parent_home=` | `fm-home-seed.sh:996` | `fm-secondmate-parent-lib.sh:41-60`, and through it `fm-parent-channel-lib.sh`, `fm-wake-lib.sh`, `fm-captain-hold.sh`, `fm-inactive-reconcile.sh`, `fm-teardown.sh`, `fm-pr-merge.sh`, and `fm-promote.sh` | Reports go to the old home without an error. | Write the path relative to the lead home. The library accepts a relative path and gives the absolute one. The report is refused when the parent home does not exist. |

- A relative path is correct only when the homes move together.
  The `move` command of G2 thus moves all local homes together, and it has no form for one home.
- A lead home with older code cannot read a relative path.
  `fm-home-seed.sh` thus writes the relative path only when the code of the lead home can read it, and an absolute path in all other cases.
  The start step corrects an absolute path.
- A remote route has no path of the parent home, and its `home` and `root` are paths on the other computer. Both stay as they are.

### Check files that the watcher runs

| Record in `state/` | Written by | Written again at the start | What fails in a copy |
|---|---|---|---|
| `x-watch.check.sh` | `fm-bootstrap.sh:1155`, text in `fm-x-lib.sh:64-72` | Yes | The watcher refuses it until the next start. |
| `contributions.check.sh` | `fm-contributions.sh:937-955` | Only when the home has a contribution, `fm-bootstrap.sh:1848` | Until the start, it examines the old home with the old code. |
| `pr-health.check.sh` | `fm-pr-health.sh:610-617` | Yes, `fm-bootstrap.sh:1853`, when enabled | The same |
| `pr-follow.check.sh` | `fm-pr-follow.sh:140-147` | Yes, `fm-bootstrap.sh:1857`, when enabled | The same |
| `mail.check.sh` | `fm-mail-check.sh:284-292` | **No** | It examines the old home each time, or it fails each time. |
| `startup-growth.check.sh` | `fm-startup-growth-check.sh:367-390` | **No** | The same |
| `tool-updates.check.sh` | `fm-tool-update-check.sh:872-878` | **No** | The same |
| `usage-warner.check.sh` | `fm-usage-warner.sh:376-382` | **No** | The same |

- The reader is `fm-watch.sh`, through `fm_custom_check_snapshot_prepare` in `fm-check-lib.sh:48`.
  It compares a hash of the file, and a copy keeps the same hash. The old path thus passes the check.
- **Smallest correction:** the text of the file finds the home from its own folder, and not from a written path.
  The watcher runs a snapshot of the file, and it makes that snapshot in the same `state/` folder, so the folder is correct.
- The path of the code is written relative to the home when the code is in the home. Other code roots stay absolute.
- A home that has an old file needs one new `arm`.
  The start step does it for each file of this table that has an old path, except `x-watch.check.sh`, which bootstrap writes at each start.
  The step reports the file by name when the `arm` does not write it again, for example because its setting is absent.
- `fm-check-register.sh` also accepts a check file that an agent wrote, with each name of the form `state/<name>.check.sh`.
  Its text is not known, and in a copy it can read and write the old home while its hash stays correct.
  The start step reports such a file by name when it has an old path, and it never changes the file.
  A person or an agent corrects the file and registers it again.

### Task records and instructions

| Record | Written by | Read by | What fails in a copy | Smallest correction |
|---|---|---|---|---|
| `state/<id>.meta`: `project=`, and for a lead `worktree=`, `project=`, and `home=` | `fm-spawn.sh:7901-8015`; recovery at `2008-2025` | About 29 scripts, for example `fm-teardown.sh`, `fm-control.sh`, `fm-watch.sh`, `fm-park.sh`, and `fm-spawn.sh` for a new start | A new start uses the old project clone, or it is refused because the folder is missing. | Start step. A relative path needs a change in each reader. |
| `data/<id>/brief.md`, `data/<id>/launch-brief.md` | `fm-brief.sh:538-546`, `812-856`, `889-939`; `fm-dod-lib.sh:227-233`; `fm-spawn.sh:4783`; `fm-promote.sh:343` | The worker | The worker writes its status to the old home and reads the old inbox. | Start step |
| `data/charter.md` of a lead | `fm-home-seed.sh:985`, a copy of the brief | `fm-spawn.sh:4562`, as the first message of the lead | The lead reports to the old home. The text has the path of the parent home, and the lead has it before its own start step. | Start step of the Orchestrator home, before the lead starts |
| `state/parent-route/` and `data/.parent-route/` in the home of a lead on a different computer: the task record, the settings, and the files of a new start | `fm-remote-secondmate-control.sh:63-64`, through `fm-spawn.sh` | The same script and `fm-control.sh` | A new start uses the old folder of that computer. | Start step, which `fm-remote-secondmate-control.sh` runs before `launch` and `relaunch` |
| `state/<id>.inbox/`, messages that are not handled | `fm-task-inbox-lib.sh` | The worker | An order can name the old home. | Start step. A signed message is only reported, because a change makes its signature incorrect. |
| `state/pending-replies/<id>`: `parent_home=`, `parent_status=` | `fm-pending-reply-lib.sh:386-414` | The same library, lines 773, 1074-1110, 1299, and 1406 | The reply in the new status file is not seen, and the request is escalated. | Start step, also for the signature that contains the path |
| Public reply registration, `work_home_path=` | `fm-public-followup.sh:341` | Lines 406-410 and 1045-1060 | The link is refused, because the path is not equal to the registry. | Start step |
| Pending close of a backlog item, `data=` | `fm-backlog-transition-lib.sh:1095` | Lines 959-980 | Refused: `foreign data directory`, or `cannot be resolved` when the old home is gone | Start step |
| Pending message to a lead, `home=` | `fm-secondmate-nudge-lib.sh:80` | `fm-bootstrap.sh:517` | Each start reports `retry target home changed`. | Start step |
| Pending notice of changed configuration | `fm-config-inherit-lib.sh:1072` | Lines 1093-1096 and 1129-1132 | Reported as mismatched | Start step |
| Wake rows with the path of a check file as key | `fm-watch.sh:5188`, `5199` | `fm-wake-lib.sh:3093` | An old row is not matched with its check. | Use the file name as key, not the path |
| `config/t3code-token` in a lead home, a symbolic link | `fm-spawn.sh:5875` | The T3 Code backend | The link points to the credential of the old home, or to nothing. | A relative link |
| Git links between a project clone and its worker copies | Git | Git | The worker copy uses the old clone, or Git does not operate. | The start step writes the two link files of this one copy, only when the old home is gone. In all other cases it changes nothing and reports the copy. |
| `origin` of a lead home that was cloned from the Orchestrator home | `fm-home-seed.sh:418` | An update that fetches `origin` | The update reads the old home, or fails. | Start step, `git remote set-url`, only when the value is the old path |

### Files that are written again without a correction

These records hold the old path, but the present code writes them again before their next use.

| Record | Written by | When |
|---|---|---|
| Settings and hooks of an agent in `state/<id>.*`, for example `claude-settings.json`, `git-hooks/`, and the files of the other worker tools | `fm-spawn.sh:7005-7770` | Each start of the agent |
| `.fm-busy-stop` in a lead home | `fm-spawn.sh:7083-7088` | Each start of the lead |
| `home` in `state/home-summary.json` | `fm-fleet-snapshot.sh:1001`, `1095`, `1230` | Each refresh |
| `state/operational-inbox/`, the first message of each start | `fm-operational-input.sh` | Each start of an agent writes a new message. The old one is history. |
| The text of a finished network check in `state/.wake-queue` | `fm-startup-network.sh:365` | Each start of a session. An old row that nobody read stays before the new one. |

An agent that still runs keeps the old files and the old instructions.
Thus each agent of the home must be stopped before the copy and started after the start step.

## Records that stay absolute

| Record | Why |
|---|---|
| `worktree=` of a worker in `state/<id>.meta` | The worker copy is in a pool outside the home. |
| `.fm-slot-owner` in a pool, the field `home=` (`fm-wake-lib.sh:2165-2182`) | It is outside the home, and it is only reported. |
| Hooks in `.claude/settings.local.json` of a worker copy, and the file of `fm-commit-check.sh:125-138` | They are outside the home. Each start of a worker writes them again. |
| `remote_root`, `home`, and `root` of a remote lead | They are paths on the other computer. |
| Accounts and programs that the user wrote in `config/` | The user owns the value. The start step can only report a value that has the old path. |
| Claims of event sources in the state folder of the user account (`fm-procevent-lib.sh:833-835`) | They protect one source from two owners on one computer. A copy must claim the source again. |

## Records that a copy must not take

They describe a process, a terminal, or a file on one disk. G2 must leave them out.

| Record in `state/` | Effect when it is copied |
|---|---|
| `.lock`, `.watch.lock`, and the other locks with a process number | The copy sees an owner that does not belong to it. |
| `.<id>.herdr-presentation`, `.supervision-host`, and the terminal record of the away daemon | They name terminals and processes of the old home. |
| `<id>.pr-poll-registration` (`fm-pr-lib.sh:625-755`) | It has no path, but it has the device and the file number of its files. A copy has other numbers, so the merge check must be registered again. |

A copy whose old home still runs has two Orchestrators for the same agents.
G2 must refuse to start the copy while the session of the old home is present.

## The start step

One new script, `bin/fm-home-paths.sh`, corrects the records of its own home.

- `state/.home-path` holds the path that the records use. The first run writes it and changes nothing else.
  Each home must thus run the step one time before it is copied. Without that run, the step cannot know the old path.
- The start of a session runs the script after it holds the session lock, and before bootstrap.
- When the recorded path is the present path, the script ends. This is the usual case, and it costs one file read.
- When it is different, the script replaces the old paths only in the records of the tables above.
- In a lead home, it also replaces the path of the parent home. That old path is in `state/.home-path` as a second line.
- A record that it cannot read, write, or correct is reported by name.
  The script then does not write `state/.home-path`, so the next start tries again.
- It does not change history: finished status lines, reports, and logs keep the old path.

### The lead homes

`fm-spawn.sh` gives `data/charter.md` to a lead as its first message, before the lead can run its own start step.
The step of the Orchestrator home thus corrects the lead homes first:

1. For each local lead in the registry, it calculates the folder at the same relative position from the new Orchestrator home.
2. When `.fm-secondmate-home` in that folder has the name of the lead, the old and the new folder become one pair.
3. When the name is different or the folder is absent, the step reports the lead by name and does not change its registry line.
4. It writes all pairs to `state/.home-path-pairs`. An interrupted run uses this file again and does not calculate the pairs again.
5. It corrects each lead home of a pair, and then the records and the registry of the Orchestrator home.
6. It writes `state/.home-path` in each corrected home, and it makes the file with the pairs empty last. The step never removes a file.

The step writes the name of each reported lead to `state/.home-path-reported`, one name on each line.
Bootstrap and the watcher read this file and do not start a local lead that is in it.
They also start no local lead when the path is different and the step did not run yet, or refused the run.
The update of the lead homes, the push of the settings, each local start or relaunch of a lead through `fm-spawn.sh`, and each local handoff of work through `fm-backlog-handoff.sh` use the same rule.
Bootstrap, the watcher, and `fm-control.sh relaunch` keep their own check, because they stop the recorded agent before that start.
In those cases a lead home gets no new commit and no settings, because its record can still name the old lead home.
A home that was copied before its first start with this version has no recorded path, so the step cannot know that it moved.
Each run that finds a different path writes the file again, and a run without a reported lead makes it empty.

### Git links of a copy

A worker copy, and a lead home that is a linked copy, have two link files.
One is `.git` in the copy, and one is `gitdir` in the Git data of its clone.
The rules are:

- The step never writes in a home that still exists at its old path.
- It corrects the two link files of a copy only when the old home is gone.
- When the old home is there, or its folder cannot be examined, the step changes no link and reports the copy.
  A person then moves the old home away and starts again, or ends the use of the copy.
- The step does not use `git worktree repair`, because that command also changes the other copies that the Git data names.
- A pool copy without a task record does not change.

### A home behind a symbolic link

The step refuses a home whose `FM_HOME` goes through a symbolic link, and it does not record the path.
Such a home operates as before, but after a move its records are not corrected.
Use the real path in `FM_HOME` before the move.

### The replacement

- The step replaces only a complete path. No path character is directly before or after it.
  A path character is a letter, a digit, or one of `.`, `_`, `-`, `~`, `+`, `@`, and `%`.
  Before the path, `/` is also a path character. After it, a `.` at the end of a sentence is permitted.
- It replaces all pairs in one pass, with the longest old path first, so it does not change a new path again.
- It changes a JSON record as JSON values, and not as text.
- It refuses the run with a clear text when an old path of a pair is the same as, above, or below a new path of a pair.
- It also refuses a home whose path has a character that is not a path character or `/`, because some records hold such a path in a quoted form.
- It writes each file through a temporary file in the same folder. A second run changes nothing.

| Old path | New path | Text | Result |
|---|---|---|---|
| `/srv/one/home` | `/srv/two/home` | `/srv/one/home2` | No change |
| `/srv/home` | `/new` | `/mnt/srv/home/copy` | No change |
| `/srv/home` | `/backup/srv/home` | `/srv/home/a`, two runs | `/backup/srv/home/a` |
| `/srv/home` | `/srv/home/main` | `/srv/home/a` | The run is refused |
| `/srv/home/main` | `/srv/home` | `/srv/home/main/main/a` | The run is refused |

## Build rows

All rows are built. [`../verification/supervision.md`](../verification/supervision.md#start-of-a-copied-home-2026-12-25) has the proof of H4.

| Row | Needs | Files | Work | Test |
|---|---|---|---|---|
| H1 | - | `bin/fm-home-seed.sh`, `bin/fm-secondmate-parent-lib.sh`, `bin/fm-wake-lib.sh`, `bin/fm-parent-channel-lib.sh`, `tests/fm-home-paths.test.sh`, `bin/fm-test-run.sh` | Write the parent record of a lead as a relative path, and read both forms. Refuse a report when the parent home does not exist. | Copy an Orchestrator home and a lead home below a different path, and keep the old ones. A report of the copied lead is in the new status file, and the old home has no changed file. With no parent home, the report fails, and no folder is made. An absolute record still operates. |
| H2 | - | `bin/fm-mail-check.sh`, `bin/fm-startup-growth-check.sh`, `bin/fm-tool-update-check.sh`, `bin/fm-usage-warner.sh`, `bin/fm-contributions.sh`, `bin/fm-pr-health.sh`, `bin/fm-pr-follow.sh`, `bin/fm-x-lib.sh`, `bin/fm-check-lib.sh`, `bin/fm-bootstrap.sh`, `bin/fm-watch.sh`, `bin/fm-wake-lib.sh`, `tests/fm-check-home.test.sh`, and the present test file of each check | The check files find the home from their own folder. The wake key is the file name. | In a copied home, the watcher runs each check, and a stand-in script receives the new `FM_HOME`. The test runs with and without the old home. |
| H3 | H1, H2 | `bin/fm-home-paths.sh`, `bin/fm-session-start.sh`, `bin/fm-secondmate-liveness-lib.sh`, `bin/fm-remote-secondmate-control.sh`, `bin/fm-spawn.sh` for the relative link, `tests/fm-home-paths.test.sh`, `tests/fm-session-start.test.sh`, `docs/scripts.md`, `docs/configuration.md`, `.agents/skills/operational-home-layout/SKILL.md` | The start step for the registry, the local lead homes, and all records of the table of tasks and instructions, with a new `arm` for each old generated check file | For each record, the test makes it with its real script, copies the home, and runs the start step. No listed record has the old path. The text that `fm-spawn.sh` gives to a lead has no old path. A lead home with `state/parent-route/` is also corrected. A lead that is absent, and a check file that an agent wrote, are reported by name and stay unchanged. Bootstrap does not start the reported lead. Each row of the table of replacements is a case. A second run changes no byte, and an interrupted run is completed. |
| H4 | H3 | `docs/verification/supervision.md`, `docs/architecture/agent-hierarchy-build-plan.md` | Prove the row G1 in a laboratory home | A copied home with one lead and one worker starts below a different path. An order to the lead gets its reply in the copy, and the old home has no changed file. |

- H4 proves a local lead. G3 proves a lead on a different computer.
- The old folder in the pool of worker copies stays on the old machine, and the script of G2 does not name it. The pool uses the path of the project clone as its key, so a copy gets a new folder and does not use the old one.
- H1 and H2 both change `bin/fm-wake-lib.sh`, but in different functions, so they can be built at the same time.
- One test must guard against a new fixed path: it makes the records with the real scripts and searches the complete home for its own path.
  Each found file must be in one of the tables of this document.

**Step back:** remove the call from `bin/fm-session-start.sh`. Both forms of the links stay readable.

## Not examined

- Orca, Herdr, Rex, and T3 Code were not run. Their records come from the code.
- A sandboxed tenant start, a copy to a different computer, and a real agent in a copied home were not tested.
- The memory and trust records of the worker tools are in the user account and use the folder as their key.
  A moved home starts there without its old conversations. G3 must decide what to do with them.
- Event sources with a file in their command, for example a review page, were found but not listed one by one.
