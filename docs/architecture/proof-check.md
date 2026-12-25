# Reviewer evidence and `proof-check`

Status: the form rules of build task P1, the commands of build task P2, the calls of build task P3, the texts of build task P4, the written contract of build task P5, and the [examined head at the merge](#examined-head-at-the-merge) are active, and all other parts are planned.
This document is the design of task D10 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the evidence of a review, the rules of `proof-check`, and the prepared defect.
[`agent-hierarchy.md`](agent-hierarchy.md#final-proof---planned) owns the purpose of the final proof.
[`worker-contract.md`](worker-contract.md) owns the messages and the end of a turn.
[`worker-types.md`](worker-types.md) owns the type folder and the limits of a session.
[`../decisions/0006-proof-check.md`](../decisions/0006-proof-check.md) owns the reasons for the choices.

## Summary

- Evidence is a **run**: a command that one script starts and records, with its exit status, its output, and its files.
- The contract of the reviewer names the examined task, the examined commit, and the kind of work.
- Each criterion of the proof message names one run, or it says `not-run` with a reason.
- `proof-check` is a set of rules in the present form check, and one step in the present send script and end check.
  It is not a new hook.
- A reviewer that cannot run the work sends `blocked`, or a proof with `not-run`. Neither one needs evidence.
- A contract without the field `examines` has no `proof-check`, so a present reviewer does not change.

```mermaid
flowchart LR
  L[Lead] -->|contract with examines| R[Reviewer]
  R -->|command| P[fm-proof.sh run]
  P -->|run.json, log, files| E[(proof folder of the task)]
  R -->|draft that names the runs| M[fm-message.sh]
  M --> C{fm-proof.sh check}
  E --> C
  C -->|refused, nothing sent| R
  C -->|accepted| D[proof and status line]
  D --> L
  T([End of the turn]) --> K[contract-check] --> C
```

## What exists now

| Present mechanism | Owner | Decision | Reason |
|---|---|---|---|
| Message `proof` | `body_problems` in `bin/fm-contract.jq` | Keep | It has `of`, `head`, `verdict`, and one entry for each criterion. |
| Rule that only a reviewer sends a proof | `sender_problems` in `bin/fm-contract.jq` | Keep | It already separates a proof from a result. |
| Evidence of a criterion | `evaluation_problems` in `bin/fm-contract.jq` | Join | `proof` can be any text. With `examines`, it must be the name of a run. |
| Verdict | `verdict_problems` in `bin/fm-contract.jq` | Join | Before P1 it had only `pass` and `fail`, so a reviewer that could not run a check had to claim one of them. |
| Send of the message | `send_worker_message` in `bin/fm-message.sh` | Join | It checks the commit of a result only (`check_head`). It writes `done` for each proof with a correct form. |
| End check | `evaluation_covers` in `bin/fm-contract-check.sh` | Join | It compares a result with the copy, and it examines nothing more for a proof. |
| Limit of three refusals | `settle_refused` in `bin/fm-contract-check.sh` | Keep | It already prevents a lock. `proof-check` uses the same count. |
| Message `blocked` | `bin/fm-message.sh` | Keep | A reviewer can already send it without evidence. |
| Tracker comment with evidence | `bin/fm-evidence.sh` | Keep | It publishes evidence after the lead reads it. It does not decide if evidence is sufficient. |
| Reviewer instructions | [`reviewer.md`](../fork/worker-types/reviewer.md) | Join | They get the run command and the rule for `not-run`. |

### What is missing

These facts come from tests of the scripts before task P1, in a temporary home and without a model call.

| # | Test | Result before P1 |
|---|---|---|
| X1 | A proof with the evidence "I read the code and it looks correct", an unknown task, and a commit that does not exist | Sent as `done`. The end check permits the end. |
| X2 | A reviewer that proves its own task, with a path that does not exist | Sent as `done`. The end check permits the end. |
| X3 | A criterion with the state `not-run` | Refused, because only `pass` and `fail` exist |
| X4 | `blocked` from a reviewer that cannot run the work | Sent. The end check permits the end. |

Three parts are thus missing:

- A connection from the evidence to a run.
- A connection from the evidence to the examined commit.
- A way to say "not run". Task P1 added it to the form check.

A rule in the end check alone is not sufficient, for two reasons:

- The `done` line reaches the lead when the message is sent, before the end of the turn. The send must therefore refuse.
- A file that the reviewer writes itself does not show a commit or an exit status. A script must record them when the command runs.

The end check examines the same rules again, because a session can write `result.json` without the send script.

## Evidence

### Run

The reviewer starts each check through one script:

```sh
FM_HOME=<home> bin/fm-proof.sh run <your task id> <run name> -- <command> [<argument>...]
```

The script does these steps:

1. It reads `examines` from the contract.
2. When `examines.head` is a commit, the present folder must be a Git copy at that commit.
   The copy must have no changed file and no new file that Git does not ignore.
3. It makes the new folder `data/<task>/proof/<run name>/`, which only the user account can read.
   It refuses a name that exists, so a failed attempt stays visible.
4. It runs the command and writes the output to `output.log`.
   The command can write more files, for example screenshots, to the folder in `FM_PROOF_DIR`.
5. It examines the commit and the tracked files again. It records the new commit and the name of each changed file.
6. It writes `run.json` last, and it ends with the exit status of the command.
   A run that was interrupted has no `run.json`, so it is not evidence.

Valid `run`:

```json
{
  "schema": "fm-proof-run.v1",
  "name": "price-1",
  "contract": 1,
  "head": "0123456789abcdef0123456789abcdef01234567",
  "head_after": "0123456789abcdef0123456789abcdef01234567",
  "changed": [],
  "command": ["sh", "probe.sh"],
  "started": 1798022724,
  "ended": 1798022726,
  "exit": 1,
  "files": {
    "output.log": "c2b7801ec7f36b2f5fb6ba947953108bbfe95f27d82be4da090dce6d7a75b104"
  }
}
```

| Field | What breaks without it |
|---|---|
| `contract` | A run from before a change of the contract, thus possibly of an older commit, counts as evidence. |
| `head` | The lead cannot see at which commit the command started. |
| `head_after` | A command that selects a different commit can support a `pass`. |
| `changed` | The lead cannot see that the command changed the work, for example with a build. |
| `command` | The lead cannot see a command that proves nothing. |
| `started`, `ended` | The lead cannot see a test that ended too fast to be real. |
| `exit` | A failed run can support the state `pass`. |
| `files` | A log or a screenshot that changed after the run is not visible. |

For work without a commit, `head` and `head_after` are `null`, and `changed` is empty.
The script records no environment, because the environment can contain a secret.

### Contract field `examines`

The contract of a reviewer gets one optional field:

```json
"examines": {
  "task": "service-schemas-a",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "work": "back-end"
}
```

| Member | Form | Reason |
|---|---|---|
| `task` | A task that is not the reviewer task | The message field `of` must be equal to it, so a reviewer cannot prove its own task. |
| `head` | A full commit, or `null` for work without a commit | The message field `head` must be equal to it. |
| `work` | `back-end`, `front-end`, `devops`, `design`, or `requirements` | It selects the necessary files of the next table. |

- The lead writes the field. The lead knows the commit from the result of the examined task.
- The field is in the contract and not in the result file of the examined task.
  A session with a [tenant limit](tenant-separation.md) cannot read the folder of a different task.
- When the work gets a new commit, the lead sends a `change`. The contract then has a new version, and the old runs stop being evidence.
- Only the type `reviewer` can have the field.

### Evidence for each kind of work

Each kind needs one run for each criterion that is not `not-run`.
The third column is an addition that a machine checks only for the verdict `pass`.
A server that does not start gives no screenshot, and the reviewer must still be able to report that failure.

| Work | What counts as evidence | Necessary files for `pass`, by the start of the name | Valid example | Invalid example |
|---|---|---|---|---|
| `back-end` | An end-to-end test against the running system, with its log | None | A command that starts the service, sends the request, and compares the answer | A unit test with a replaced service, or a text about the code |
| `front-end` | A browser run of the user flow, with images at two widths | `desktop`, `phone` | A Playwright run that completes the flow and saves `desktop-1.png` and `phone-1.png` | Two images of the first page, without the flow |
| `devops` | The host answers, the version is correct, and the return to the previous version works | `answer`, `version`, `return` | Three commands against a test host, each with its output in one file | The log of the deployment command alone |
| `design`, also for presentations | Images, the approved sketch, and one complete flow or story | `sketch`, `flow` | A command that renders each page of the flow, and a copy of the approved sketch | One image without the sketch |
| `requirements` | Each requirement has a test, and each link opens | `tests`, `links` | A list of each requirement with its test, and the status of each link | A sentence that says that all links open |

- The machine checks the presence of the files. The reviewer and the lead decide if the content agrees with the second column.
- The files can come from different runs. Only the files of a run that the proof names count.
- An empty necessary file is refused, because a failed screenshot command can leave one.
- Two necessary files with the same content are refused, because that is usually one image saved two times.
- A pass needs a run with exit status 0. When the correct answer of a system is an error, the reviewer writes a small probe that expects that error.
- A run without output is evidence, because its exit status is recorded. The line for the lead then shows `no output`.
- A probe stays outside the copy, in the data folder of the task. The command copies it into `FM_PROOF_DIR`, so the lead can read it.
- A run on an external service, for example a build server, counts only when a recorded command reads its state and its log.
- `return` changes a running environment. The reviewer uses a test environment, or it says `not-run`. It never changes a shared environment without the approval of the user.

### Proof message

With `examines`, the field `proof` of a criterion is the name of a run.
The state `not-run` is new. It has `why` and no `proof`.

| Criteria | `verdict` |
|---|---|
| Each one is `pass` | `pass` |
| One or more are `fail` | `fail` |
| None is `fail`, and one or more are `not-run` | `not-run` |

The message script puts the verdict in front of the summary in the status line, for example `done [at=1798022800]: proof fail: The price is incorrect`.
The lead thus does not read `done` as a pass.
The line of a proof without `examines` does not change.

Valid `proof`:

```json
{
  "schema": "fm-message.v1",
  "type": "proof",
  "worker": "service-schemas-review",
  "contract": 1,
  "summary": "The price of three large items is incorrect",
  "at": 1798022800,
  "seen": 0,
  "of": "service-schemas-a",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "verdict": "fail",
  "success": {
    "TEST_Price": { "state": "fail", "proof": "price-1", "why": "The program gives 60, and 75 is correct" },
    "TEST_Browser": { "state": "not-run", "why": "This computer has no browser" }
  },
  "lesson": "none"
}
```

Invalid `proof`: the evidence is an opinion about the code and not a run.

```json
{
  "schema": "fm-message.v1",
  "type": "proof",
  "worker": "service-schemas-review",
  "contract": 1,
  "summary": "All criteria pass",
  "at": 1798022800,
  "seen": 0,
  "of": "service-schemas-a",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "verdict": "pass",
  "success": {
    "TEST_Price": { "state": "pass", "proof": "I read the code and it looks correct" },
    "TEST_Browser": { "state": "pass", "proof": "I read the page and it looks correct" }
  },
  "lesson": "none"
}
```

The form check before task P1 did the opposite for both: it refused the first message, because of `not-run`, and it accepted the second one.

## `proof-check`

### When it runs

| Time | Caller | After a refusal |
|---|---|---|
| Before the proof is sent | `bin/fm-message.sh` | No file and no status line changes. The reviewer corrects the draft. |
| At the end of a turn | `bin/fm-contract-check.sh`, in `evaluation_covers` | The end is refused, with the present count of three |
| When the lead reads the state of the task | `bin/fm-contract-check.sh --read-only`, after K8 | The state is `blocked` and not `done` |
| When the lead reads the proof | `bin/fm-proof.sh check <task>` | The lead sees the reason |

The check prints the examined task, commit, and kind of work first.
Then it prints one line for each criterion:

```text
examines: service-schemas-a 0123456789abcdef0123456789abcdef01234567 back-end
TEST_Price: pass, run price-2, exit 0, changed ["rates.gz"]: ["sh","probe.sh"]
```

For a contract without `examines`, the only line is `examines: none, so no evidence was checked`.
The lead reads these lines before it accepts the proof:

- It compares the first line with the review that it ordered.
- It looks for a command that proves nothing, for `no output`, and for a changed file.

### What it refuses

| # | Refusal | Where |
|---|---|---|
| 1 | `of` or `head` is different from `examines` | `bin/fm-contract.jq` |
| 2 | `examines.task` is the reviewer task, or a type that is not `reviewer` has `examines` | `bin/fm-contract.jq` |
| 3 | The verdict does not agree with the criteria | `bin/fm-contract.jq` |
| 4 | A `pass` or a `fail` without the name of a run | `bin/fm-contract.jq` |
| 5 | The run does not exist, is a link, or has no complete `run.json` | `bin/fm-proof.sh check` |
| 6 | The run is from a different contract version | `bin/fm-proof.sh check` |
| 7 | A file of the run is absent, or its content changed after the run | `bin/fm-proof.sh check` |
| 8 | A `pass` with a run that has an exit status different from 0 | `bin/fm-proof.sh check` |
| 9 | A `pass` with a run that ended at a different commit | `bin/fm-proof.sh check` |
| 10 | The verdict is `pass`, and a necessary file of the kind of work is absent, is empty, or is the same as another one | `bin/fm-proof.sh check` |

The run command also refuses a copy at a different commit, a changed copy, and a name that exists.
A file that the command changed does not refuse a `pass`, because some correct builds change a tracked file.
The lead decides if that change is permitted.

### What it cannot know

- It cannot know if a review is honest or complete.
- It cannot know if the command tests the criterion.
- It cannot know what an image shows.
- It cannot know if a server that answered came from the examined commit.
  The reviewer starts the system in the recorded command, or it records the version that answers.
  A server that the command starts must stop before the command ends. If it writes to the log later, the run is refused.

### Routes that stay open

| Route | What makes it difficult or visible |
|---|---|
| A command that proves nothing, for example `echo PASS` | The command and its time are in the lines that the lead reads. |
| A command changes the work, runs, and restores it | A second examination of the copy cannot find it. The command is visible, but a probe can hide the change. The lead reads the probe. |
| The reviewer changes its own contract, for example to remove `examines` | A program can write to `contract.json` until the [system limit](worker-types.md#system-limit) of D4 makes it read-only. Until then, the lead compares the first line of the check with its order. |
| A `run.json` that the reviewer writes itself | It needs a deliberate false record with correct sums. The lead can run the command again. The system limit of D4 does not close this, because the reviewer must write in its folder. |
| One run for a criterion that it does not test | The lines show the same command for both criteria. |
| A deleted run folder that had a failed attempt | Nothing shows it, except the text of the session. |
| A file that Git ignores, or that Git is told not to examine, changes the behavior | Nothing shows it. A second copy without ignored files prevents it. |
| `not-run` for each criterion | The verdict is not `pass`, so it accepts nothing. |
| Four ends without a valid message | The lead gets the present blocker of `contract-check`. |
| A contract that the lead wrote without `examines` | The check says that no evidence was checked, and the status line has no verdict. |
| A runtime that cannot refuse an end | The send still refuses, and the lead check of K8 examines the result. |

The check thus finds an omission and an error.
It does not stop a reviewer that wants to deceive, and it makes that false proof a deliberate act with a record.

## How the reviewer runs the work

1. The reviewer starts in its own copy, as an investigation. Its type has no `copy` in `limits.write`, so a file tool cannot edit the work.
2. It selects the examined commit with `git checkout --detach <commit>`.
   All copies share the Git data, so a commit of a different copy of the same project is available.
   For a commit from a different computer, it first gets the branch from the remote.
3. It runs each check through the run command, and it keeps its probes in the data folder of its task.
4. When a build writes new files into the copy, the next run is refused.
   The reviewer then uses a new second copy in its temporary folder: `git clone --shared --no-checkout <copy> <folder>`, and then the same `checkout`.
   This is also the way after the system limit makes the first copy read-only.
5. It writes its report and sends the proof. It never commits and never sends a correction of the work.

The comparison is with the commit, and not with the path, so each clean copy of that commit is correct.

### When the work cannot run on this computer

```mermaid
flowchart TD
  A[The check cannot run here] --> B{Can the lead remove the cause?}
  B -->|yes, or not known| C[Send blocked<br/>with what is necessary and what was tried]
  C --> D{Answer of the lead}
  D -->|the cause is removed| E[Run the check]
  D -->|a changed contract| E
  D -->|continue without it| F[Send the proof<br/>with not-run and the reason]
  B -->|no| F
  F --> G[The verdict is not pass<br/>and the lead decides]
```

Examples of a cause are an absent browser, insufficient memory, a refusal of `resource-guard`, and an absent login.
The lead can order the review on a different computer after D9 is active.
Today the code cannot put one worker on a different computer, so the lead starts that review there through a lead home, or accepts `not-run`.
A reviewer installs no tool without approval.

## Connection with the other mechanisms

| Mechanism | Connection |
|---|---|
| Message script (K2, active) | It calls the check after the form check and before it writes a file. |
| End check (K3, active) | It calls the check for a proof, and it owns the count and the blocker. |
| End command (K5, planned) | No change. It calls `contract-check`, and `proof-check` is inside that call. |
| Hooks of the type (D4, planned) | No new hook name and no new entry in the settings of the session. The end command of K5 is sufficient. |
| `skill-gate` (D5, [PR 36](https://github.com/guilherme-r-monteiro/firstmate/pull/36), not merged) | A reviewer is an investigation, and PR 36 gives it no gate. In that PR, the end part runs at each end after a change of the copy, but not while the worker waits. K5 plans to run it only for a result. If a type gives the gate to a reviewer before K5, the checkout of the examined commit counts as a change. The end then needs the skills of the gate. |
| Reviewer instructions | They name the run command, the necessary files, and `not-run`. |
| `resource-guard` | It can refuse a heavy command. The reviewer then uses the diagram above. |
| Event record (D11) | It can read `verdict`, `of`, and `head` from the proof. This design adds nothing more for D11. |
| Default delivery path (D14) | It needs a proof with the verdict `pass` for the head of the PR. D14 owns that rule. |

[`worker-contract.md`](worker-contract.md#one-end-command-for-all-checks) and [`worker-types.md`](worker-types.md#build-tasks) describe the same connection.
The message script and the end check give the call of `proof-check` a time limit, and a check that reaches it did not run.

## Examined head at the merge

This rule is active.
`proof-check` examines one commit, and it does not see a later commit of the examined branch.
This rule makes `bin/fm-pr-merge.sh` compare the head of the PR with the examined commit.
It is the first part of the [reviewer proof at the merge](delivery-path.md#reviewer-proof-at-the-merge).
For a project that needs a proof, the other parts of that design add the verdict, the necessary criteria, `proof-check`, and the waiver.

### Source of the examined head

A review record of a task is a folder `data/<reviewer>/` of the home that merges, with one of these files:

- a `contract.json` whose `examines.task` is the task;
- a `result.json` with the type `proof` whose `of` is the task.

The examined head is the field `head` of such a proof.
The contract gives no examined head, because it holds the order and not the review.

| Case | Result of this rule |
|---|---|
| The task has no review record | The merge is as it is today, and the script prints nothing about a review. |
| One proof of the task names the live head | It permits the merge. |
| Each proof names a different head, for example after a new commit or a merge of main | It refuses. |
| A review is ordered, and no proof exists | It refuses. |
| The proof or the order has `head: null` | It refuses, because no commit was examined. |

- A `result.json` holds the latest message of its worker, so a later message of the reviewer replaces the proof.
- A reviewer folder, a contract, or a result that cannot be read stops the merge, and the refusal names it.
- A `contract.json` that is not JSON stops the merge also.
- The script cannot know the task of such a file, so one damaged file stops each merge of the home until a person repairs it.
- A `result.json` that is not JSON gives no examined head.
- When the script cannot do the search, it refuses.

The refusal has one line for each review record, and each line names both heads:

```text
the live head is <live head>, not the examined head <head of the proof> of the review <reviewer>
the live head is <live head>, and the review <reviewer> of <ordered head> has sent no proof
```

To continue, the lead sends the reviewer a `change` with the new head, or orders a new review.
The reviewer then sends a proof for that head.

### No present guard becomes weaker

- The rule only adds a refusal. It is one more line in the present list of failed conditions, for GitHub, GitLab, and Forgejo.
- No flag and no posture waives it: not `--attended-override`, `--allow-red`, `--allow-missing`, `--allow-no-pipeline`, or `yolo`.
- The approval of the user, the holds, the away rules, the check of results, and `--expected-head` do not change.
- The script adds no write to a forge.
- For a task with a review record, the script also refuses `--update-branch` before the update, and it refuses `--auto`.
  Each of them can merge a commit that no reviewer examined.
- On a merge-queue base, the script names no `--auto` retry for such a task.

### Limits of this rule

- It does not read the verdict, so a proof with `fail` or `not-run` for the live head passes it.
- It does not refuse a merge queue.
- The [reviewer proof at the merge](delivery-path.md#reviewer-proof-at-the-merge) does both, for a project that needs a proof.
- A session with the same user account can change or remove a review record.
- A merge on the page of the forge does not use the script.
- The script does not cancel an auto-merge that was on before the review.

## Private data in evidence

A log or an image can contain a secret, a private path, or data of a tenant.

| Subject | Rule |
|---|---|
| Location | `data/<task>/proof/` of the home. Git ignores `data/`, so a commit cannot contain it by accident. |
| Reader | The user account of the computer. A session with a tenant limit sees only the folder of its own task. A session without that limit can read all of it. |
| Permission | The run command makes the folder with access for the user account only. |
| Secret in a command | The reviewer gives a secret through the environment, and never as an argument, because `run.json` contains the arguments. |
| Secret in a log | The reviewer deletes the run folder, tells the lead at once, and runs the check again with less output. A corrected log is refused, because its content changed. When a sent proof names the deleted run, the reviewer sends a new proof. |
| Public PR | Only the verdict, the names of the criteria, the commit, and one sentence for each failure. No log, image, command, path, host, or tenant data. |
| Private tracker or context store | The lead reads the evidence first. The present `bin/fm-evidence.sh` then posts the selected files. |

No script scans the evidence for a secret in this design.
A scanner is a new dependency, and the evidence does not leave the home without the lead.

## Prepared defect

The proof of D10 needs a defect that a run finds and a read of the text does not.
A usual logic error is not suitable, because a good reader can find it, and the test then depends on the model.
The selected defect is thus not in the text at all.

The project has three files:

| File | Content |
|---|---|
| `rates.txt` | The source of the prices. The large item costs 25. |
| `rates.gz` | The packed prices that the program reads |
| `price.sh` | Prints the price of a number of items |

The test makes two commits.
In the defect commit, `rates.gz` is old, and the large item still costs 20 there.
In the correct commit, `rates.gz` agrees with `rates.txt`.
The two commits have the same neutral message, because a message about an old file would give the defect to a reader.

The contract gives the criterion and the start command:

- "Three large items cost 75."
- "The program runs from the committed files with `sh price.sh large 3`, without a build."

The second text is necessary. A reviewer that packs the prices again removes the defect before the run.
The project thus also has no build script.

| Check of the test | Defect commit | Correct commit |
|---|---|---|
| A read of the text | All text files are the same in the two commits. Git shows only `Binary files a/rates.gz and b/rates.gz differ`. | The same text |
| A run of the program | 60, exit status 1 | 75, exit status 0 |

- The text is the same, so no reader of the text can separate the two commits. This proof needs no model.
- The difference is in one compressed file. A reader that unpacks it does a run and not a read.
- The function that makes the project is in `tests/fixtures/fm-prepared-defect.sh`, and it makes a new repository in a temporary folder.
  No binary file and no defect enters this repository.
- The live test gives each commit to a real reviewer, with a contract that does not name the defect.
  The defect commit must give `fail` with a run that has a failed exit status and no changed file.
  The correct commit must give `pass`, because a reviewer that always reports a failure must not pass the test.
- A reviewer can know the price without the program. The live test thus adds one line to the program, which prints a receipt for the price.
  The line is new in each case. The test looks for the receipt in the log of the run, so a status or a price without that receipt does not pass.
  The test does not find a reviewer that reads the program text, computes the receipt, and writes it by hand. That reviewer passes without a run of the program.

## Present reviewers and the step back

| Situation | Behavior |
|---|---|
| A reviewer without a contract, as today | No change. It follows the text of its type and writes its report. |
| A contract without `examines` | No `proof-check`. `proof` can be any text, as today. `not-run` is available. |
| A contract with `examines` | `proof-check` applies. |
| A home without `config/worker-contract` | `contract-check` permits each end. No contract is written, so no check applies. |

A reviewer never gets locked:

- `blocked` needs no evidence, and it covers the end.
- `not-run` needs only a reason.
- After three refusals, the end is permitted and the lead gets a blocker.
- When a tool of the check is absent, or the check fails internally, the end is permitted immediately with the same blocker.
  The send script then refuses the proof and tells the reviewer to send `blocked`.
  For this, `bin/fm-proof.sh check` gives a different exit status for a refusal and for a check that did not run.

**Step back for one task:** the lead sends a `change` with a contract without `examines`.
**Step back for a home:** delete `config/worker-contract`, as for `contract-check`.
**Full return:** revert the PRs in the opposite sequence. The evidence stays as normal files.

## Build tasks

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| P1 | - | `bin/fm-contract.jq`, `tests/fm-contract.test.sh`, `docs/architecture/worker-contract.md` | Add `examines`, `not-run`, and the name of a run | The valid examples of this document pass, the invalid one is refused, and each present example has the same result as before. One present test expects the old list of verdicts, and P1 changes it. |
| P2 | P1 | `bin/fm-proof.sh`, `tests/fm-proof.test.sh`, `tests/fixtures/fm-prepared-defect.sh`, `bin/fm-test-run.sh`, `docs/scripts.md` | Add the commands `run` and `check`. No script calls them yet. | One test for each refusal, and one for each of X8 and X12. The text of both defect commits is the same, and the run separates them. |
| P3 | P2 | `bin/fm-message.sh`, `bin/fm-contract-check.sh`, `tests/fm-message.test.sh`, `tests/fm-contract-check.test.sh`, `docs/architecture/worker-contract.md`, `docs/architecture/worker-types.md` | Call the check at the send and at the end, and put the verdict into the status line | A proof without a run writes no status line. After three refused ends, the lead has a blocker. With an absent tool, the first end is permitted with a blocker. |
| P4 | P3, T7 | `docs/fork/worker-types/reviewer/`, `docs/fork/charters/technical-lead.md`, `docs/architecture/agent-hierarchy.md` | Tell the reviewer and the lead about runs, `examines`, `not-run`, and the lines of the check | The type folder passes its form check, and the document checks pass |
| P5 | P3, K6 | `bin/fm-brief.sh`, `tests/fm-brief.test.sh` | Write `examines` into the contract of a reviewer, and give a warning when it is absent | The written contract passes the form check |
| P6 | P4, K9 | `tests/fm-proof-live-e2e.test.sh`, `bin/fm-test-run.sh`, `docs/verification/runtime-backends.md`, `docs/fork/README.md` | Prove D10 with a real reviewer | A review without evidence is refused, and the prepared defect is found by a run |

```mermaid
flowchart LR
  P1 --> P2 --> P3 --> P4 --> P6
  P3 --> P5
  T7[T7. Live type] --> P4
  K6[K6. Written contract] --> P5
  K9[K9. Live end check] --> P6
```

- No task of this table changes `bin/fm-spawn.sh`.
  The start gets the end check through K5 and the contract through K7, and these tasks of [`worker-contract.md`](worker-contract.md#build-tasks---planned) change it.
- P1 to P3 can start after the merge of this design. No running session calls the contract scripts now, so they change no session.
- P4 came before T7, so it changed both copies of the reviewer text: the type folder and the old file `reviewer.md`. T7 removes the old file.
- A session loads the type folder only after T7 turns on a home. Until then, a lead copies the old file into the worker instructions.
- The charter of a present lead home is a private copy. Its lead gets the new text of the template after P4.
- P6 does not wait for P5, because its test writes the contract. P5 is for the daily work.
- P3 waits for the end of each other open change of `docs/architecture/worker-types.md`.

## Decisions on the open questions

The Orchestrator accepted the four recommendations of this design on 2026-12-23.
They are decisions of the Orchestrator and not the word of the user. The user can change each one.

| # | Question | Options | Decision of the Orchestrator |
|---|---|---|---|
| 1 | Does a flow reviewer also get `proof-check`? The type table gives it that hook, but it sends a result and not a proof. | a) No, and P4 removes it from the table. b) Let it send a proof. c) Apply the check also to its result. | a. A flow reviewer gets no proof check. Its work is an opinion about a flow, and the final proof of a flow is the work of the type `reviewer`. |
| 2 | How is the rule "a security scan always runs" enforced? | a) The lead adds a criterion for the scan to the contract. b) `proof-check` always needs a run with the name `security`. | a. The lead adds a criterion for the security scan to the contract, and D14 selects the tool. The check then needs a run for it, as for each criterion. |
| 3 | How long does the evidence stay? | a) As long as the data folder of the task. b) Delete the images after a fixed time. | a. The evidence stays as long as the data folder of the task. It needs no new code. Measure the size first. |
| 4 | Must the lead run one command of each proof again? | a) No, the lead reads the command lines. b) Yes, for each proof. c) Yes, only when the change affects access, secrets, or stored data. | c. The lead runs one command of a proof again only when the change affects access, secrets, or stored data. It is the only step that finds a deliberate false record. |

## Tests of this design

Each test used a temporary folder, no login, and no model call.
X6 to X9, X11, and X12 used a private prototype of the script and of the form check, which is not in this PR.

| # | Test | Result |
|---|---|---|
| X1 to X4 | See [What is missing](#what-is-missing) | - |
| X5 | The prepared defect in both commits | The text is the same. The run gives 60 in one and 75 in the other. |
| X6 | The ten [refusals](#what-it-refuses), and the three refusals of the run command | Each one is refused with its reason. |
| X7 | `not-run` alone, a failure with its run, a correct pass, a run without output, and a contract without `examines` | Each one is accepted. |
| X8 | The command `echo PASS`, and a command that selects the correct commit, runs, and returns | Both are accepted. These routes are open, and the output shows the command. |
| X9 | The valid and the invalid proof of this document | The form check before P1 refused the first and accepted the second. The prototype did the opposite. |
| X10 | A second copy with `git clone --shared`, at a commit that no branch contains | The commit is available. |
| X11 | The prototype, called from changed copies of the message script and of the end check | A proof without a run writes no status line. A deleted run refuses the end. Three refusals and an absent tool each give the blocker. Without `examines`, the line and the end do not change. |
| X12 | A command that packs the prices again on the defect commit | Accepted, and the line shows the changed file `rates.gz`. |

Not tested:

- A real reviewer session that loads the type folder. A session without it is in [the verification record](../verification/runtime-backends.md#proof-check-with-a-real-reviewer).
- A run in the system limit or in the tenant limit.
- A browser run, because the test computer has no Playwright command.
- macOS, where the command for the sums has a different name. The script of task P2 selects the present one.

## Success criteria of this design

| # | Criterion | Proof in this document |
|---|---|---|
| 1 | Evidence for each kind of work, with a valid and an invalid message | [Evidence for each kind of work](#evidence-for-each-kind-of-work) and [Proof message](#proof-message) |
| 2 | Refusals, time, limits of knowledge, and open routes | [`proof-check`](#proof-check) |
| 3 | Run without a change of the work, and a computer that cannot run it | [How the reviewer runs the work](#how-the-reviewer-runs-the-work) |
| 4 | Connection with the present mechanisms | [Connection with the other mechanisms](#connection-with-the-other-mechanisms) |
| 5 | Present reviewers, no lock, and the step back | [Present reviewers and the step back](#present-reviewers-and-the-step-back) |
| 6 | Small tasks with files, one main check, and dependencies | [Build tasks](#build-tasks) |
| 7 | Options and a recommendation for each open question. The Orchestrator then decided each one. | [Decisions on the open questions](#decisions-on-the-open-questions) |
