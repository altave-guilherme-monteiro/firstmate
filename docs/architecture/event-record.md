# Event record of a finished task

Status: proposed on 2026-12-23. The event `task.finished` of build task R1 and the lesson field of R2 are active, and all other parts are planned.
This document is the design of task D11 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the form and the source of each new field, the lesson, the token count, and the link to each KPI.
[`../fleet-ledger.md`](../fleet-ledger.md) owns the event record that exists now, and it gets the new event when the build is complete.
[`worker-contract.md`](worker-contract.md) owns the messages.
[`../decisions/0007-event-record.md`](../decisions/0007-event-record.md) owns the reasons for the choices.

## Summary

- The event record gets one new event, `task.finished`. The present events do not change.
- The present record script writes the event at the cleanup of the task, immediately before `task.cleaned_up`.
  At that time the session is closed, and the task record still exists.
- The event has all fields each time. A value that is not known is `null`, and never zero or a guess.
- The tokens come from the total that Claude Code writes when its session ends.
  When that total is absent or not complete, or when a session continued in a new process, the tokens are `null`.
- The worker writes one short lesson, or `none`, in its final message. The form check refuses a message without it.
- The cleanup never refuses because of a missing value, and it never waits longer than the time limit of the read.
- No task of this design changes `bin/fm-spawn.sh`. There is no new script, no new hook, and no new dependency.

```mermaid
flowchart LR
  W[Worker] -->|final message with lesson| M[fm-message.sh]
  M --> R[(result.json)]
  H[Present hooks of the session] -->|process and path of the session file| S[(sessions list)]
  T[fm-teardown.sh] -->|present call| L[fm-fleet-ledger.sh]
  C[(contract.json)] --> L
  K[(task record)] --> L
  R --> L
  S --> L
  L -->|task.finished| E[(event record)]
```

## What exists now

| Present mechanism | Owner | Decision | Reason |
|---|---|---|---|
| Event record, with its flag, lock, and limits | `bin/fm-fleet-ledger.sh` | Join | It gets one more event. Each reader must already ignore an unknown event. |
| Call at the cleanup | `bin/fm-teardown.sh`, before `teardown_retire_status` | Keep | It already runs `cleaned_up` while the task record exists. |
| Task record: `effort=`, `tenant=`, `account=` | `bin/fm-spawn.sh`, in the block that writes the task record | Keep | The start script already checked these values. |
| Contract: `type`, `item`, `record` | `bin/fm-contract.jq` | Keep | It already has a field for the type, for the item, and for later fields of D11. |
| Final message | `bin/fm-message.sh`, `result.json` | Join | It gets the field `lesson`. |
| Refusal of a message and of an end | `check_form` in `bin/fm-message.sh`, and `bin/fm-contract-check.sh` | Keep | Both use the form check, so a new necessary field needs no other code there. |
| Verdict of a reviewer | `result.json` of the reviewer | Keep | The event copies `verdict` and `of`. |
| Hook at each prompt | `bin/fm-busy-event.sh`, from the settings that `bin/fm-spawn.sh` writes | Join | Claude Code already gives it the path of the session file on standard input, and the script ignores it. |
| Token spend of the no-mistakes pipeline | `bin/fm-pipeline-spend.sh`, `data/pipeline-spend.jsonl` | Keep | It has its own source and one record for each task. A reader can add the two. |
| Context size of a session | `fm_warm_compact_context_tokens` in `bin/fm-warm-compact-lib.sh` | Keep | It gives the size of the last request, and not the tokens of a task. |
| Trace identity | `bin/fm-trace-context-lib.sh` | Keep | It sends no measurement and has no token count. No field needs it. |
| Machine name | `bin/fm-capacity.sh` | Keep | It already uses the short host name. The event uses the same rule. |

### What is missing

| Field | Exists now | Missing |
|---|---|---|
| type, item | In the contract, when the lead writes one | In the event record |
| tenant, effort, account | In the task record, which the cleanup deletes | In the event record |
| machine | Nowhere for a task | The value and its place |
| tokens | In the session file of the runtime | The connection from a task to its sessions, and the count |
| result | In `result.json` | In the event record |
| lesson | Nowhere | The field, its writer, and its refusal |

## The event `task.finished`

Valid `task.finished`, for a change:

```json
{
  "v": 1,
  "ts": 1798030000,
  "event": "task.finished",
  "task": "service-schemas-a",
  "type": "back-end@v1",
  "tenant": "work",
  "item": "work/items/service-schemas",
  "effort": "low",
  "machine": "laptop",
  "account": "work",
  "tokens": { "input": 110, "output": 57319, "cache_read": 9835911, "cache_write": 219503 },
  "result": "pass",
  "of": null,
  "lesson": {
    "text": "The registry needs a login before the build, or the install step waits without an error",
    "evidence": "https://example.com/runs/2"
  }
}
```

Valid `task.finished`, for a task without a contract, a tenant, a label, or a final message:

```json
{
  "v": 1,
  "ts": 1798030100,
  "event": "task.finished",
  "task": "fix-login",
  "type": null,
  "tenant": null,
  "item": null,
  "effort": null,
  "machine": "laptop",
  "account": null,
  "tokens": null,
  "result": null,
  "of": null,
  "lesson": null
}
```

Invalid `task.finished`: an unknown token count is shown as zero, and the account is a path.

```json
{
  "v": 1,
  "ts": 1798030100,
  "event": "task.finished",
  "task": "fix-login",
  "type": null,
  "tenant": null,
  "item": null,
  "effort": null,
  "machine": "laptop",
  "account": "/home/me/.claude-work",
  "tokens": { "input": 0, "output": 0, "cache_read": 0, "cache_write": 0 },
  "result": null,
  "of": null,
  "lesson": null
}
```

### Fields

The writer of each field is a new function in `bin/fm-fleet-ledger.sh`, which the command `cleaned_up` calls.
The time of the write is thus the same for all fields: the cleanup of the task.
The column "Source" names who wrote the value before that time.

| Field | Form | Source | Written to the source | `null` means |
|---|---|---|---|---|
| `type` | `<type>@v<number>` | `worker_type=` in the task record, after T4 of D4. Without it, `type` in `contract.json`. | At the start | No type was given |
| `tenant` | A name of letters, digits, and hyphens | `tenant=` in the task record, from `fm_tenant_select` in `bin/fm-tenant-lib.sh`. Without it, `record.tenant` in `contract.json`. | At the start | Nobody said the tenant |
| `item` | One line, 200 characters at most, without an email address | `item` in `contract.json`, from the lead | Before the start | The task has no item, or the value has an incorrect form |
| `effort` | One word | `effort=` in the task record, from `bin/fm-spawn.sh` | At each start | The runtime used its own default. The start script writes `default` in that case, and the event has `null`. |
| `machine` | A short name | The host name up to the first dot, as in `bin/fm-capacity.sh` | At the cleanup | The name is absent or has an incorrect form |
| `account` | A label | The [label](#account) of the account of the task | At the cleanup | No label, or more than one account |
| `tokens` | Four integers from 0 | The [totals](#tokens) of the recorded sessions | At the end of each session | The count is absent or not complete |
| `result` | `pass`, `fail`, or `not-run` | `success` or `verdict` in `result.json`, from `bin/fm-message.sh` or from the worker | At the final message | No correct final message exists |
| `of` | A task identifier | `of` in the proof of a reviewer | At the final message | The task is not a review |
| `lesson` | An object or `none` | `lesson` in `result.json`, from the worker | At the final message | The worker said nothing about a lesson |

- `result` is the claim of the worker, or the verdict of the reviewer. It is not the acceptance of the work.
  A pass of a worker is `pass` only when each criterion is `pass`.
- `of` is not in the order for D11. Without it, no reader can connect a review to the examined task when an item has more than one task.
- The task record has priority over the contract, because the start script enforced the value there.
- A contract or a message that names a different task is not used.
  A message for an older version of the contract is also not used, because a later change can make it false.
- A `result.json` that is not newer than the last `task.dispatched` event of the task is from an earlier run of a reused task name.
  `result` is then `not-run`, and the event takes no other value from that message.
  Without a `task.dispatched` event, the message is used.
- The script examines the form of each value again. A damaged value becomes `null`, and the other fields stay.
- An `item` or a lesson with an email address also becomes `null`.
- A lead gets no `task.finished`, because it is not a task. Its record has `kind=secondmate`.
- After a new start with a different effort, the event shows the last one.
- After D9, a worker can run on another machine.
  D9 must then write `machine=` to the task record, and the event must use it first. Until then, a worker runs on the machine of its home.

### Reading the sources

A worker can write in its data folder, so a source can be a link or a named pipe.
A read of a named pipe waits without an end, and the call in `bin/fm-teardown.sh` has no time limit.
These rules apply to the contract, the message, the label file, the sessions list, and each session file:

- The script reads a source only when it is a normal file and not a link, as `capture_task` does for the status log.
- All reads together have a limit of 10 seconds, with `fm_run_timed` from `bin/fm-timeout-lib.sh`.
  Each read gets only the time that remains.
- A refused or stopped read gives `null` for the fields of that source, and the cleanup continues.
- The limit also stops a read when a program replaces the file after the check.
- The count of a file of 20 MB needs approximately 0.4 seconds, so a normal task does not reach the limit.

### Order of the events

```mermaid
sequenceDiagram
  participant T as fm-teardown.sh
  participant L as fm-fleet-ledger.sh
  participant E as Event record
  T->>T: close the terminal and the session
  T->>L: cleaned_up
  L->>L: read the record, the contract, the message, and the sessions
  L->>E: last status lines
  L->>E: task.finished
  L->>E: task.cleaned_up
  T->>T: delete the task record and the sessions list
```

- The script reads the sources before it takes the lock of the event record, so a large session file does not delay other tasks.
- When `task.finished` cannot be written, the script gives a warning, and it still tries `task.cleaned_up`.
- A cleanup that runs again can write the event again. The first one after the last `task.dispatched` counts, because the second one has less data.

## Account

The task record holds an account as a path, and a path can contain a name or an email address.
The event has a label in its place.

The home gets one optional private file, `config/account-labels`, with one line for each account:

```text
work /home/me/.claude-work
personal ordinary
```

- The first word is the label, with the form of a tenant name. The rest is the account, in the form of [`config/claude-accounts`](../configuration.md).
- The account of a session is the folder in front of `/projects/` in the path of its session file.
  This is also correct for a start without a pin, and `ordinary` is the default folder of the runtime.
- Without a recorded session, the account is `account=` in the task record.
- When the sessions have accounts with different labels, or one account has no label, the field is `null`.
- An incorrect line gives a warning and no label. It never stops the cleanup.

## Tokens

### Which runtime gives a count

| Runtime | Source | Cache | Helpers | State |
|---|---|---|---|---|
| `claude` | The last `cost-state` line of the session file `<account folder>/projects/<folder>/<session>.jsonl` | Yes, reads and writes apart | Yes | Tested with version 2.1.357 |
| `claude`, second source | `message.usage` in each answer line of that file | Yes | No. A helper has its own file in `subagents/`. | Used only to examine the total |
| `codex` | [`codex exec --json`](https://learn.chatgpt.com/docs/non-interactive-mode) documents a `usage` object. A worker session is interactive and does not use that command. | - | Not known | `null`. Not installed here, so not tested. |
| All others | None that this design proved | - | - | `null` |

[Anthropic says](https://code.claude.com/docs/en/sessions) that the format of a session file is internal and can change with each version.
The rules below thus change an unknown format into `null`, and not into a number.
[OpenTelemetry](https://code.claude.com/docs/en/monitoring-usage) is the documented source of Claude Code.
It needs a receiver that always runs, and it sends the email address of the account by default.
The decision record compares the two.

### What the total contains

These facts come from the structure and the numbers of session files. No text of a session was copied.

| Fact | Evidence |
|---|---|
| One answer has more than one line, and each line repeats the same usage. A sum of all lines is too high. | 5308 answer lines had 2655 answers, and no repeated line had a different usage. |
| The total contains the main session, the helpers, the small side requests, and the compaction. | In 48 sessions with a total, it was never below the sum of the answers. The answers missed up to 4% of it. |
| A compaction adds its own requests, and the total does not start again. | A test session with three answers and one compaction had a total of five requests. |
| A session that continues with `--resume` keeps one file, and its total also continues. | Two answers in two processes gave a total of two requests. |
| `/clear` makes a new file with a new total. | The test gave two files with one request each. |
| The total is written when the session ends, also when its terminal closes. | It was present 0.3 seconds after the hang-up signal. |
| A session that is killed has no total. | The test after `SIGKILL` had one answer and no total. |
| When a killed session continues, its new total does not contain the earlier part. | The test had two answers, and a total of one request. |
| The missing part can be invisible. A compaction adds a request without an answer line, so the total is not below the answers. | Killed, continued, compacted: four requests, and a total of three. Ended, continued, killed, continued, compacted: five requests, and a total of four. |
| A compaction does not call the prompt hook. | A session that continued, compacted, and was killed had three requests, and its old total had one. |

- `input` does not contain the cache. `cache_read` and `cache_write` are apart, because their prices are different.
- The four numbers are the sum of all models of the session.
- The tokens of the no-mistakes pipeline are not in the event. [`bin/fm-pipeline-spend.sh`](../../bin/fm-pipeline-spend.sh) owns them.

### Connection from a task to its sessions

`bin/fm-busy-event.sh` already runs at each prompt of a Claude worker, as the hook `UserPromptSubmit`.
[Claude Code gives](https://code.claude.com/docs/en/hooks) each hook the path of its session file in `transcript_path`.
The settings that `bin/fm-spawn.sh` writes also call the script when a session ends, as the hook `SessionEnd`.
The script gets one addition: at both events, it writes each new pair of process and path to `state/<id>.sessions`, one pair on each line.
The process is a checksum of `fm_pid_identity` in `bin/fm-wake-lib.sh`, which contains the start time of the process.

- It does this only for the events `user-prompt-submit` and `session-end` of the source `claude-hook`, and only while `config/fleet-ledger` exists.
- It does this after its present check that the event belongs to the present start of the task.
- It accepts only an absolute path that ends in `/projects/<folder>/<session>.jsonl`.
- At `session-end`, it writes the pair only when the session file exists.
  A session that ends without a prompt has no file, and its path would make the count of the task `null`.
- The event `session-end` gives the process that sent no prompt, for example one that only compacted the session.
- The process is the first one that `fm_harness_ancestry_pids` in `bin/fm-session-lock-lib.sh` gives.
  When it is not found, the line has `unknown` in its place.
- In a test, two prompts of one process gave the same value, and the prompt after `--resume` gave a new one.
  The search needed approximately 0.2 seconds for each prompt.
- A failure changes nothing in the present work of the script, and the hook always permits the prompt.
- A new start, a `--resume`, and a `/clear` each give their path at the next prompt. The list thus holds all of them, also after a change of the account.
- `bin/fm-teardown.sh` deletes the list with the other files of the task.

### When the tokens are `null`

The count is `null` when one of these conditions is true:

1. The task has no `task.dispatched` event after its last `task.cleaned_up` event. The record was then off at the start.
2. The runtime of that event, or of the task record, is not `claude`.
3. The list of sessions is absent or empty, or the sum of all its totals is zero.
4. A session file is absent. Claude Code deletes a file after 30 days by default.
5. A session has no total, or it has an answer or a compaction after its last total.
   An empty total without an answer and without a compaction counts as zero. Claude Code writes it for a session that nobody used after `/clear`.
6. One of the four numbers of a total is below the sum of the answers of that session, with each answer counted one time.
   This finds a changed or damaged format. It does not find each killed session that continued.
7. The list has more than one process, or `unknown`, for one session file.
8. A source is not a normal file, or the read reached its time limit.

Condition 7 finds the killed session that continued, because the new process has a new value.
This is also true when the new process has no prompt and only compacts the session:

| After a killed process with a prompt | Processes in the list | Result |
|---|---|---|
| One process compacts and ends | 2, the second from `session-end` | `null` by condition 7 |
| One process compacts and is also killed | 1, because a killed process sends no `session-end` | `null` by condition 5, because no total exists |
| The same, and a third process ends without a prompt | 2, the second from the third process | `null` by condition 7 |

It is the simple rule, and it also loses correct counts:

- A session that ended normally and then continued with `--resume` has a correct total, but its count is `null`.
- A Claude worker on the Rex backend can keep its conversation in a new start of the task.
  `relaunch_claude_resume_args` in `bin/fm-spawn.sh` then uses `--resume`, so its count is `null`.
- One such session makes the count of the complete task `null`.

A new start without `--resume` and a `/clear` make new files, so they do not lose the count.
D11 gets no second mechanism for the lost cases.

A task that the early stop killed thus has no token count. A part of a count would look like a small task.

These errors stay open:

- A session that a person starts in the copy of the task also counts.
- A task that went from Claude to a different runtime and back has only the Claude part.
- A task that had the record turned off and on again can miss a session.
- A process without a prompt is on the list only when its `session-end` call is complete.
  When a process ended normally in the tests, the total was in the file before that call. When the call is refused or stopped, the count can be too low.
- A process that continues a session with a correct total, sends no prompt, and is killed can lose its small side requests. No event records it.

## Lesson

The order of the Orchestrator, which the user approved, is:

> the record of a finished task has one field for one short lesson with a link to its evidence, or an explicit none. A lesson never changes a rule by itself. The personal Scrum Master puts it in the success criteria.

### Form

The messages `result` and `proof` get the necessary field `lesson`.

A lesson:

```json
{
  "text": "The registry needs a login before the build, or the install step waits without an error",
  "evidence": "https://example.com/runs/2"
}
```

An explicit none:

```json
"none"
```

Invalid: a lesson without evidence.

```json
{ "text": "The registry is slow" }
```

- `text` is one line of 200 characters at most, with the rules of `summary`. It has no control character and no direction character.
- `evidence` is one URL that starts with `https://` and a host, or one path in the data folder of the task.
  A path does not start with `/` and has no `..`, so it cannot contain the name of a user.
  The message script refuses a path that is not a file in that folder, also a link to a target outside it.
- `evidence` has the same line rules as `text`, 500 characters at most, and no space.
  A program can thus print it without a false line.
- `text` and `evidence` cannot contain the form of an email address, for example `name@example.com`.
  A version such as `package@1.2.3` is permitted, because its last part has no letters.
  A version such as `package@1.2.3-beta.rc` is refused, and the worker writes it in a different form.
- `none` is a decision of the worker. `null` in the event means that no worker made that decision.

The form check refuses each of these lessons:

| Rule | Refused example |
|---|---|
| Both members are necessary | `{ "text": "The registry is slow" }` |
| No other member | `{ "text": "a", "evidence": "a.log", "rule": "b" }` |
| `text` is one line | `{ "text": "a\nb", "evidence": "a.log" }` |
| `text` has no direction character | `{ "text": "a\u202eb", "evidence": "a.log" }` |
| `text` has no email address | `{ "text": "Ask name@example.com", "evidence": "a.log" }` |
| `evidence` is one line | `{ "text": "a", "evidence": "a.log\ndone:" }` |
| `evidence` has no direction character | `{ "text": "a", "evidence": "a\u202e.log" }` |
| `evidence` has no space | `{ "text": "a", "evidence": "a b.log" }` |
| `evidence` has no email address | `{ "text": "a", "evidence": "https://name@example.com/1" }` |
| `evidence` is no absolute path | `{ "text": "a", "evidence": "/tmp/a.log" }` |
| `evidence` has no `..` | `{ "text": "a", "evidence": "../a.log" }` |
| `evidence` is `https://` or a path | `{ "text": "a", "evidence": "http://example.com/1" }` |
| A URL has a host | `{ "text": "a", "evidence": "https://" }` |

A `text` of 201 characters and an `evidence` of 501 characters are also refused.

### Who writes it, and what refuses

| Subject | Rule |
|---|---|
| Writer | The worker, also a reviewer, in its final message |
| Time | When it sends `result` or `proof`, also with a failure |
| Success criteria | The personal Scrum Master puts the lesson in the success criteria of each plan. The lead copies it into the contract, for example as the criterion `LESSON`. |
| Refusal at the send | `bin/fm-message.sh` refuses a final message without the field. No file and no status line changes. |
| Refusal at the end | `bin/fm-contract-check.sh` refuses the end with the same rule, because it uses the same form check. |
| No lock | After three refusals, the present limit permits the end and tells the lead. A worker that knows no lesson writes `none`. |
| Cleanup | It never refuses. A task that was stopped, or that has no contract, gives `lesson: null`. |

A refusal at the cleanup is not correct.
The session is then closed, so nobody can write the lesson, and the cleanup would only keep a machine occupied.

### A lesson is data

A lesson is the claim of one worker, and its text can contain an incorrect or a hostile instruction.

- No script copies a lesson into instructions, a rule, a skill, a memory file, or `AGENTS.md`.
- A program that shows a lesson puts `claim of <task>:` in front of it, and it shows the text as a quoted JSON text.
- A reader opens the evidence before it uses the lesson.
- A lesson never changes a rule by itself. A rule changes only through a PR, with its review.
- The number of lessons is not a target, because a target would produce lessons without value.

## KPIs

This table has each KPI of [Observability and KPIs](agent-hierarchy.md#observability-and-kpis---partial).

| KPI | How the event record serves it | After this design |
|---|---|---|
| Early stops | Count `task.status` with the key `early-stop` and the state `blocked`. `fm_es_status` in `bin/fm-early-stop.sh` writes that line. | Has a source, also now |
| Refused starts | Count the events `task.start_refused`. The D8 design plans this event with `answer` and `exit` in its task S8. It needs `config/start-check` and `config/fleet-ledger`. A home without the first file has no number, and not zero. | Gets a source with S8 of D8. **D11 gives none.** See [open question 1](#open-questions). |
| Time from order to result | From `task.dispatched` to the first `done` or `failed` status of the task. The time before the start is not in it. | Has a source, also now |
| Part of the work tasks that use the work account | Of the `task.finished` events with the tenant `work`, the part with the account `work`. Show the events with `account: null` as a separate number. | Gets a source |
| Tokens for each accepted item | Sum `tokens` of all tasks with the same `item`. The item is accepted when the last review of each change is `pass`. Show the number of tasks with `tokens: null`. | Gets a source |
| Number of reviews for each item | Count the `task.finished` events of the type `reviewer` with the same `item` | Gets a second source |
| Results accepted at the first proof | `task.finished` of the reviewer gives `of`. The first `done` line of that reviewer gives its first verdict, after P3 of D10. | Gets a source, with P3 |
| Time from PR open to merge | `task.pr_ready` to `task.merged` is near this time. The forge stays the source. | No change |
| Skills opened for each worker type | The results stay the source. `type` is in the event, but the skills are not. | No change |
| Uptime of the permanent agents | - | D13 owns it |
| Memory, processor, and disk of each machine | - | No change |
| Time that work waits for the user | - | The decision record stays the source |
| Corrections from the user | - | The item stays the source |

- Each home has its own event record and its own flag. A reader must read the record of each lead home, and `machine` tells it the computer.
- A KPI shows an unknown value as a separate number. It never leaves it out without a word.
- D13 owns the daily note, E1 the inventory, and E2 the use count. This design gives them only `task.finished`.

## Private data

| Data | Rule |
|---|---|
| Account | Only the label. No path, name, email address, or account number goes into the event. |
| Machine | The short host name. It is private. |
| Item, lesson text, and evidence | They can name a client, a system, or a person of a tenant. |
| Tenant, type, effort, tokens, result | Not secret alone. Together with a task name, they show the work of a tenant. |
| Session file | The script reads the numbers and the message identifiers. It copies no text, and the list has only paths. |
| Email address | The form check refuses one in a lesson. The event has `null` for an `item` or a lesson that contains one. |
| Secret | A worker must not put a secret into a lesson. No script looks for one. |

**Who reads it.** The event record is in `state/` of the home, and Git ignores that folder.
Its readers are the Orchestrator, the lead of that home, and the local tools that the user selects.
The user account of the computer is the limit, as for `state/` now.
`bin/fm-record-export.py` copies the event record to the export folder, so the readers of that folder also see the new fields.

**Tenants.** The record of a lead home contains both tenants.
A session with a [tenant limit](tenant-separation.md) cannot read it.
The Orchestrator gives a Scrum Master only the lessons and the numbers of its own tenant.
An event with `tenant: null` goes to no Scrum Master.

**Public place.** No event goes to a public repository, issue, PR, or page.
A public text can contain a total without a tenant, an item, a machine, or an account.
A lesson that must change a public rule is written again in the PR, without private data.

## Present readers and the step back

| Situation | Behavior |
|---|---|
| A reader of the present events | No change. [The contract of the record](../fleet-ledger.md#the-file) tells each reader to ignore an unknown event. |
| `bin/fm-record-export.py` | No change. It copies the file and does not read the events. |
| A home without `config/fleet-ledger` | No event and no list of sessions. |
| A task without a contract, a type, or a tenant | The event has `null` for these fields. The start, the work, and the cleanup do not change. |
| A worker without the new message form | A `result.json` in the form of the [shared rules](../fork/worker-types/shared.md) gives `result`. Without `lesson`, the field is `null`. |
| A worker that already runs at the update | Its hook calls the script by its path, so its next prompt records the session. Its tokens can be `null`. |
| A worker with a tenant limit | The limit gives no standard input to the script outside. Thus the limit reads the path and the process, and it sends them with the event. Without a session, the account comes from the task record. |
| A runtime that is not Claude | `tokens` is `null`. |

**Step back for a home:** delete `config/fleet-ledger`. All events stop, as today.
**Step back for the lesson:** revert R2. The old events keep their lessons as normal data.
**Full return:** revert the PRs in the opposite sequence. No file needs a change of its form.

## Build tasks

R1 and R2 are built, and all other tasks are planned.

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| R1 | - | `bin/fm-fleet-ledger.sh`, `tests/fm-fleet-ledger.test.sh`, `docs/fleet-ledger.md`, `docs/configuration.md`, `.agents/skills/operational-home-layout/SKILL.md` | Write `task.finished` with all fields. `tokens` is `null`. Add `config/account-labels`. | A task with a contract gives each other field. A task without one gives `null`, and a damaged contract, message, or label file does not stop `task.cleaned_up`. With a named pipe as `result.json`, and with a link, the cleanup ends inside the limit, and `result` and `lesson` are `null`. |
| R2 | P3 of D10 | `bin/fm-contract.jq`, `bin/fm-message.sh`, `tests/fm-contract.test.sh`, `tests/fm-message.test.sh`, `tests/fm-contract-check.test.sh`, `docs/architecture/worker-contract.md`, `docs/architecture/proof-check.md`, `docs/fork/worker-types/shared.md`, `docs/fork/charters/scrum-master.md` | Make `lesson` necessary in `result` and `proof`. Tell the worker and the personal Scrum Master. | A final message without `lesson` writes no file and no status line. `none` and a lesson with evidence are accepted. Each [refused example](#form) is refused, and also a text of 201 and an evidence of 501 characters. |
| R3 | R1 | `bin/fm-busy-event.sh`, `bin/fm-fleet-ledger.sh`, `bin/fm-teardown.sh`, `tests/fm-busy-state.test.sh`, `tests/fm-fleet-ledger.test.sh`, `docs/fleet-ledger.md`, `.agents/skills/operational-home-layout/SKILL.md` | Record the sessions with their processes, and count the tokens | One test for each condition that gives `null`. Three cases are necessary: killed, continued, compacted, ended; ended, continued, killed, continued, compacted, ended; and killed, then one process with only `/compact`, ended. A session without a prompt, and an unused session after `/clear`, do not change the count. Two sessions give their sum, and a repeated answer line does not change it. |
| R4 | R3 | `bin/fm-tenant-limit.py`, `tests/fm-tenant-limit.test.sh` | Give the path and the process of the session file from the limit to the script outside. The relay accepts only a path in the account folder of the tenant. | A limited worker gives its sessions, and a path outside the account folder is refused |
| R5 | R2, R3 | `tests/fm-event-record-live-e2e.test.sh`, `bin/fm-test-run.sh`, `docs/verification/runtime-backends.md`, `docs/architecture/agent-hierarchy.md`, `docs/fork/README.md` | Prove D11 with one real Claude worker | One completed task has all fields |

```mermaid
flowchart LR
  R1 --> R3 --> R4
  R3 --> R5
  P3[P3. Proof check] --> R2 --> R5
```

- No task changes `bin/fm-spawn.sh`. `bin/fm-teardown.sh` gets one file name in R3.
- R1, R3, and S8 of D8 change `bin/fm-fleet-ledger.sh`, `tests/fm-fleet-ledger.test.sh`, and `docs/fleet-ledger.md`. They merge one at a time.
- R2 waits for P3, because both change the same scripts and documents.
- R5 writes a contract with a type, an item, and a tenant, and it labels the account of the test.
  It thus does not wait for the start with a type (T4) or for the written contract (K6).
- R5 passes only when no field is `null`, except `of`. A second task, a review, gives `of`.
- R5 also closes the terminal through the cleanup, because the tests of this design used only a signal and a closed terminal.
- R4 is not necessary for the proof. Without it, a worker with a tenant limit has no token count.
- K5 of D3 changes the end hook only, so it does not change the list of sessions.

## What was left out

| Part | What breaks without it |
|---|---|
| A reason for each `null` | Nothing for a KPI. The lead can read the task. |
| A token count from the answers when the total is absent | The tasks after an early stop have no count. The other way shows a part as a total. |
| Tokens for each model or in money | No KPI uses them. |
| `model` in the event | `task.dispatched` already has the requested model. |
| A sequence number or a rotation | They are limits of the present record, and D11 does not need them. |
| A search for old lessons | No reader exists yet. `jq` reads the file. |

## Open questions

The independent review recommends the same option for each question. The Orchestrator decides.

| # | Question | Options | Recommendation |
|---|---|---|---|
| 1 | Which task gives a source to the refused starts? | a) D8, which adds the start check, writes one event for each refusal. b) D11 adds it to the present refusals of `bin/fm-spawn.sh`. | a. The D8 design plans the event `task.start_refused` in S8, and D11 then does not change `bin/fm-spawn.sh`. |
| 2 | Does the professional Scrum Master also put the lesson in the success criteria? The order names only the personal one. | a) Only the personal one. The form check still asks each worker for the field. b) Both. | a. It is the exact order. The user can add the other one later. |
| 3 | Is the short host name correct for `machine`? | a) Yes, as in the capacity file. b) A label from a new private file. | a. The record is private, and a new file can be absent or old. |

## Tests of this design

Each test used a temporary folder, no login, and no model call.
A small local server gave fixed answers to a real Claude Code 2.1.357 session.

| # | Test | Result |
|---|---|---|
| X1 | A session that ends by the hang-up signal, by a closed terminal, and by `SIGKILL` | The first two have a total. The third has none. |
| X2 | `--resume` after a normal end, and after `SIGKILL` | The first total continues. The second does not contain the earlier part. Condition 7 gives `null` for both, and the first is a lost correct count. |
| X3 | A compaction, and `/clear` | One file with a total that contains the compaction, and two files |
| X4 | The hook `UserPromptSubmit` of all test sessions | It gave the path of each of the six session files. |
| X5 | A private prototype of the event with complete, absent, old, foreign, and damaged sources | Each value is correct or `null`. |
| X6 | Each JSON example of this document, against the form of the event and of the lesson | The valid ones pass, and the invalid ones are refused. |
| X7 | The present record script with a `task.finished` line in the file | It adds its events as before. |
| X8 | Killed, continued, compacted, ended. Then ended, continued, killed, continued, compacted, ended. | The totals had 300 of 400 and 400 of 500 input tokens, and condition 6 did not find them. Condition 7 gives `null` for both. |
| X9 | Ended, continued, compacted, killed, without a prompt in the second process | The old total had 100 of 300 input tokens. Condition 5 gives `null` with its rule for a compaction. |
| X10 | The process value in the prompt hook of a real session | The same value for each prompt of one process, and a new value after `--resume` |
| X11 | A named pipe and a link as `result.json` | The file check does not read them. Without the check, the time limit stops the read. |
| X12 | Each refused lesson of this document, and both lengths | All are refused. A lesson with `package@1.2.3` is accepted. |
| X13 | A killed process with a prompt, then one process with only `/compact`. It ended, or it was killed, or it was killed and a third process ended. | `session-end` gave the path and a new process value for each normal end, and nothing after a kill. The total had 200 of 300 input tokens in the first case. Each case gives `null`. |
| X14 | A session that ends without a prompt, and a session that ends after `/clear` | The first has no file. The second has an empty total, and it counts as zero. |

The numbers for repeated lines, helpers, and side requests come from the session files of one computer.
Only field names, field types, and numbers were read.

Not tested:

- The cleanup of a real task on each terminal backend, with the time until the total is written.
- A session with a tenant limit.
- A different version of Claude Code, a different runtime, and macOS.
- Helpers in the local test. The evidence for them is two real sessions.

## Success criteria of this design

| # | Criterion | Proof in this document |
|---|---|---|
| 1 | Form, source, time, and unknown value of each field | [Fields](#fields), [Account](#account), and [Tokens](#tokens) |
| 2 | Lesson, none, absent, writer, time, and refusal | [Lesson](#lesson) |
| 3 | The two texts in the build plan | Rows D11 and E3 of [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md) |
| 4 | Present readers and a task without the new parts | [Present readers and the step back](#present-readers-and-the-step-back) |
| 5 | Each KPI, and the one without a source | [KPIs](#kpis) |
| 6 | Private data, readers, and public places | [Private data](#private-data) |
| 7 | Small tasks, and a last one that proves all fields | [Build tasks](#build-tasks) |
