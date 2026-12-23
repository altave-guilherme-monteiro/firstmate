# Fixed home paths in generated records

Status: proposed on 2026-12-23. The inventory is of `main` at commit `e2bd6e42`, and all build rows are planned.
This document is the inventory for task G1 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the list of records that hold the absolute path of a home, and the correction for each one.
[`../configuration.md`](../configuration.md) owns the layout of a home.

## Summary

- A home at `/srv/one/home` that is copied to `/srv/two/home` still holds the old path in its records.
- The worst effect is silent. When the old home still exists, the copy writes to the old home, and each command reports success.
- When the old home is gone, a lead makes its old folder again and writes its report there. Nobody reads that report.
- Two records connect the homes: the registry of the leads and the parent record of a lead. They become relative paths.
- The check files find their home from their own folder.
- All other records of a home are corrected by one step at the start of a session.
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
| `data/secondmates.md`, the field `home:` of a local lead | `fm-home-seed.sh:773` | `fm-secondmate-registry-lib.sh`, and through it the start, update, send, snapshot, cleanup, and public reply scripts. `fm-wake-lib.sh:2014` walks the leads. | The copied Orchestrator uses the leads of the old home. | Write the path relative to the Orchestrator home, for example `../lead-a`. The registry library gives the absolute path to its readers. |
| `.fm-secondmate-parent`, the field `parent_home=` | `fm-home-seed.sh:996` | `fm-secondmate-parent-lib.sh:41-60`, and through it `fm-parent-channel-lib.sh`, `fm-wake-lib.sh`, `fm-captain-hold.sh`, `fm-inactive-reconcile.sh`, `fm-teardown.sh`, `fm-pr-merge.sh`, and `fm-promote.sh` | Reports go to the old home without an error. | Write the path relative to the lead home. The library accepts a relative path and gives the absolute one. The report is refused when the parent home does not exist. |

- A relative path is correct only when the homes move together.
  When one home moves alone, the `move` command of G2 must write the two records again.
- A remote route has no path of the parent home, and its `home` and `root` are paths on the other computer. Both stay as they are.

### Check files that the watcher runs

| Record in `state/` | Written by | Written again at the start | What fails in a copy |
|---|---|---|---|
| `x-watch.check.sh` | `fm-bootstrap.sh:1155`, text in `fm-x-lib.sh:64-72` | Yes | The watcher refuses it until the next start. |
| `contributions.check.sh` | `fm-contributions.sh:937-955` | Yes, `fm-bootstrap.sh:1848` | Until the start, it examines the old home with the old code. |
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
- A home that has an old file needs one new `arm`. The start step does it.

### Task records and instructions

| Record | Written by | Read by | What fails in a copy | Smallest correction |
|---|---|---|---|---|
| `state/<id>.meta`: `project=`, and for a lead `worktree=`, `project=`, and `home=` | `fm-spawn.sh:7901-8015`; recovery at `2008-2025` | About 29 scripts, for example `fm-teardown.sh`, `fm-control.sh`, `fm-watch.sh`, `fm-park.sh`, and `fm-spawn.sh` for a new start | A new start uses the old project clone, or it is refused because the folder is missing. | Start step. A relative path needs a change in each reader. |
| `data/<id>/brief.md`, `data/<id>/launch-brief.md` | `fm-brief.sh:538-546`, `812-856`, `889-939`; `fm-dod-lib.sh:227-233`; `fm-spawn.sh:4783`; `fm-promote.sh:343` | The worker | The worker writes its status to the old home and reads the old inbox. | Start step |
| `data/charter.md` of a lead | `fm-home-seed.sh:985`, a copy of the brief | The lead | The same. Its text has the path of the parent home. | Start step, with the path of the parent home |
| `state/pending-replies/<id>`: `parent_home=`, `parent_status=` | `fm-pending-reply-lib.sh:386-414` | The same library, lines 773, 1074-1110, 1299, and 1406 | The reply in the new status file is not seen, and the request is escalated. | Start step, also for the signature that contains the path |
| Public reply registration, `work_home_path=` | `fm-public-followup.sh:341` | Lines 406-410 and 1045-1060 | The link is refused, because the path is not equal to the registry. | Start step |
| Pending close of a backlog item, `data=` | `fm-backlog-transition-lib.sh:1095` | Lines 959-980 | Refused: `foreign data directory`, or `cannot be resolved` when the old home is gone | Start step |
| Pending message to a lead, `home=` | `fm-secondmate-nudge-lib.sh:80` | `fm-bootstrap.sh:517` | Each start reports `retry target home changed`. | Start step |
| Pending notice of changed configuration | `fm-config-inherit-lib.sh:1072` | Lines 1093-1096 and 1129-1132 | Reported as mismatched | Start step |
| Wake rows with the path of a check file as key | `fm-watch.sh:5188`, `5199` | `fm-wake-lib.sh:3093` | An old row is not matched with its check. | Use the file name as key, not the path |
| `config/t3code-token` in a lead home, a symbolic link | `fm-spawn.sh:5875` | The T3 Code backend | The link points to the credential of the old home, or to nothing. | A relative link |
| Git links between a project clone and its worker copies | Git | Git | The worker copy uses the old clone, or Git does not operate. | `git worktree repair <copy>` in the start step |
| `origin` of a lead home that was cloned from the Orchestrator home | `fm-home-seed.sh:418` | An update that fetches `origin` | The update reads the old home, or fails. | Start step, `git remote set-url`, only when the value is the old path |

### Files that are written again without a correction

These records hold the old path, but the present code writes them again before their next use.

| Record | Written by | When |
|---|---|---|
| Settings and hooks of an agent in `state/<id>.*`, for example `claude-settings.json`, `git-hooks/`, and the files of the other worker tools | `fm-spawn.sh:7005-7770` | Each start of the agent |
| `.fm-busy-stop` in a lead home | `fm-spawn.sh:7083-7088` | Each start of the lead |
| `home` in `state/home-summary.json` | `fm-fleet-snapshot.sh:1001`, `1095`, `1230` | Each refresh |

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
- The start of a session runs the script after it holds the session lock, and before bootstrap.
  No other step can thus read an old path first.
- When the recorded path is the present path, the script ends. This is the usual case, and it costs one file read.
- When it is different, the script replaces the old path only in the records of the tables above.
  The old path must be followed by `/`, a quotation mark, a space, or the end of the line, so `/srv/one/home2` does not change.
- It writes each file through a temporary file in the same folder, and it writes `state/.home-path` last.
  An interrupted run thus starts again, and a second run changes nothing.
- In a lead home, it also replaces the path of the parent home. That old path is in `state/.home-path` as a second line.
- A record that it cannot read or write is reported by name.
  The script then does not write `state/.home-path`, so the next start tries again.
- It does not change history: finished status lines, reports, and logs keep the old path.

## Build rows

All rows are planned.

| Row | Needs | Files | Work | Test |
|---|---|---|---|---|
| H1 | - | `bin/fm-home-seed.sh`, `bin/fm-secondmate-registry-lib.sh`, `bin/fm-secondmate-parent-lib.sh`, `bin/fm-wake-lib.sh`, `bin/fm-parent-channel-lib.sh`, `tests/fm-home-paths.test.sh`, `bin/fm-test-run.sh` | Write the two links between homes as relative paths, and read both forms. Refuse a report when the parent home does not exist. | Copy an Orchestrator home and a lead home below a different path, and keep the old ones. A report of the copied lead is in the new status file, and the old home has no changed file. With no parent home, the report fails, and no folder is made. An absolute record still operates. |
| H2 | - | `bin/fm-mail-check.sh`, `bin/fm-startup-growth-check.sh`, `bin/fm-tool-update-check.sh`, `bin/fm-usage-warner.sh`, `bin/fm-contributions.sh`, `bin/fm-pr-health.sh`, `bin/fm-pr-follow.sh`, `bin/fm-x-lib.sh`, `bin/fm-watch.sh`, `bin/fm-wake-lib.sh`, and the present test file of each check | The check files find the home from their own folder. The wake key is the file name. | In a copied home, the watcher runs each check, and a stand-in script receives the new `FM_HOME`. The test runs with and without the old home. |
| H3 | H1, H2 | `bin/fm-home-paths.sh`, `bin/fm-session-start.sh`, `bin/fm-spawn.sh` for the relative link, `tests/fm-home-paths.test.sh`, `docs/scripts.md`, `docs/configuration.md`, `.agents/skills/operational-home-layout/SKILL.md` | The start step for all records of the table of tasks and instructions, with a new `arm` for each old check file | For each record, the test makes it with its real script, copies the home, and runs the start step. No listed record has the old path. A second run changes no byte. An interrupted run is completed. `/srv/one/home2` stays. |
| H4 | H3 | `docs/verification/supervision.md`, `docs/architecture/agent-hierarchy-build-plan.md` | Prove the row G1 in a laboratory home | A copied home with one lead and one worker starts below a different path. An order to the lead gets its reply in the copy, and the old home has no changed file. |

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
