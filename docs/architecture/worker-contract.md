# Worker contract and `contract-check`

Status: the form check, the worker messages, the lead messages, the decision of `contract-check`, and the calls of `proof-check` are active, and all other parts are planned.
`bin/fm-contract.jq` checks the forms, and `bin/fm-message.sh` and `bin/fm-contract-check.sh` call it.
No worker instructions name the message script yet, and no end of a turn and no supervisor calls the check yet.
This document owns the exact form of the contract and of the messages, and the rules of `contract-check`.
[`agent-hierarchy.md`](agent-hierarchy.md) owns the roles and the purpose of each field.
[`../decisions/0003-worker-contract.md`](../decisions/0003-worker-contract.md) owns the reasons for the choices.
This document is the design of task D3 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).

## Summary

- The contract is one JSON file, `data/<id>/contract.json`. The instructions of the worker stay in `brief.md`.
- A worker message is one JSON file and one line in the present status file.
- A lead message is one record in the present steering inbox.
- `bin/fm-message.sh` sends all messages, and it refuses an incorrect form.
- `contract-check` examines each normal end of a turn, and it refuses an end that no valid message covers.
- After three refusals, `contract-check` permits the end and opens a blocker for the lead.
- A task without a contract file works as it does today.

```mermaid
flowchart LR
  L[Lead] -->|contract.json and brief.md| S[fm-spawn.sh]
  S --> W[Worker]
  W -->|draft| M[fm-message.sh]
  M -->|message file| D[(data folder of the task)]
  M -->|one line| T[(status file)]
  T --> L
  L -->|answer, change, fix list, stop| M
  M -->|record| I[(steering inbox)]
  I --> W
  W -->|turn is complete| C{contract-check}
  C -->|reads| D
  C -->|reads| T
  C -->|reads| I
```

## What exists now - Planned changes

| Present mechanism | Owner | Decision | Reason |
|---|---|---|---|
| Status lines | `bin/fm-classify-lib.sh` | Join | Each supervisor already reads them. The message script writes the line, and the line stays the event. |
| Keys of open questions and blockers | `bin/fm-classify-lib.sh` | Keep | The key of a message is the key of its status line. A second list of open questions is not necessary. |
| Steering inbox | `bin/fm-task-inbox-lib.sh` | Join | It has numbers, a confirmation, and a second notification. A lead message becomes the body of a record. |
| `result.json` | [`shared.md`](../fork/worker-types/shared.md) | Join | The path stays. The form gets the fields that a check needs. |
| Line `Delivery contract:` | `bin/fm-dod-lib.sh` | Keep | It owns the delivery mode, the forge, and the consent. The contract does not repeat them. |
| Check of a ready report | `fm_dod_accept_ship_done` in `bin/fm-dod-lib.sh` | Join | The message script calls it before it writes a `done` line. |
| Worker command at the end of a turn | `bin/fm-spawn.sh` | Replace, only for a task with a contract | Today it always permits the end. It also records idle, and a refused end must not record idle. |
| Supervision check at the end of a turn | `bin/fm-turnend-guard.sh` | Keep | It protects a supervisor session, and it does nothing in a worker copy. |

## Form check

`bin/fm-contract.jq` checks the form of a contract, and of a message against its contract.
It needs only `jq`.

```sh
jq -n --slurpfile contract <contract file> -f bin/fm-contract.jq
jq -n --slurpfile contract <contract file> --slurpfile message <message file> -f bin/fm-contract.jq
```

A correct input gives the exit status 0 and no output.
A refusal gives the exit status 1, and one line `<field>: <reason>` on standard error for each problem.
An input that is not JSON gives a different exit status.
When the contract is not readable, the caller gives a contract file that contains `null`, and only a `blocked` message can pass.
A contract is not readable when it is absent, is not JSON, has an incorrect form, or names a different worker.
The worker cannot correct these causes, so it must be able to tell the lead.

## Contract

The contract is `data/<id>/contract.json`, or `data/.start-records/<id>/contract.json` for a task in the tenant limit.
`task.source` names the instructions, so the long text has one owner.
The start script puts the contract into the launch instructions, so the worker sees it at the start.

| Field | Necessary | Form | Owner |
|---|---|---|---|
| `schema` | Yes | `fm-contract.v1` | `bin/fm-brief.sh` |
| `version` | Yes | An integer from 1. Each change adds 1. | `bin/fm-brief.sh`, then `bin/fm-message.sh` |
| `worker` | Yes | The task identifier | Lead |
| `type` | Yes | `<type>@v<number>` | Lead |
| `task` | Yes | `goal`, `source`, and `not_this`, each a text | Lead |
| `success` | Yes | One or more names, each with the text of its check | Scrum Master, then lead |
| `delivery` | Yes | `pr`, `branch`, `document`, or `page` | Type |
| `item` | No | A key of the context store | Lead |
| `priority` | No | `high`, `normal`, or `low` | Scrum Master |
| `references` | No | A list of texts | Lead |
| `memory` | No | Each key has the value `used` or `not related` | Lead |
| `machine` | No | A text | Start check |
| `model`, `effort` | No | A text | Type |
| `skills` | No | A list with three names at most | Type |
| `tools`, `hooks` | No | A list of texts | Type |
| `helper` | No | A text | Type |
| `limits` | No | `write`, `hidden`, and `forbidden`, each a list of texts. Optional: `hosts`, a list of host names or addresses. | Type |
| `quality` | No | `commit`, `pr`, and `proof`, each a text | Type |
| `budget` | No | `minutes` and `tokens`, each a positive integer | Type |
| `record` | No | Names with a text, a number, or a boolean | Start check |
| `examines` | No | `task`, `head`, and `work`. Only the type `reviewer` can have it. | Lead |

- A field without a source today is not necessary. The task that supplies its source makes it necessary.
- An unknown field is refused, so a typing error does not disappear. The exception is a name in `record`.
- When `limits`, `quality`, `budget`, or `examines` exists, each of its members is necessary. `limits.hosts` is the exception.
- A host has no pattern, user, or port. [`named-host`](named-host-and-card-shape.md) permits only these hosts.
- `examines` names the task, the commit, and the kind of work that the reviewer examines.
  `task` is a task identifier that is different from `worker`.
  `head` is a full commit, or `null` for work without a commit.
  `work` is `back-end`, `front-end`, `devops`, `design`, or `requirements`.
  [`proof-check.md`](proof-check.md#contract-field-examines) owns its purpose and its example.
- A text has one or more characters that are not spaces.
- `record` carries the later fields of D11. This design gives those names no meaning.
- `success` has a text for each name. The list of names in the first design did not tell the worker what to check.
- `delivery` must agree with the delivery mode. `local-only` needs `branch`, and the other change modes need `pr`.

Valid `contract`:

```json
{
  "schema": "fm-contract.v1",
  "version": 1,
  "worker": "service-schemas-a",
  "type": "back-end@v1",
  "item": "work/items/service-schemas",
  "priority": "normal",
  "task": {
    "goal": "The build installs the shared schemas package",
    "source": "brief.md",
    "not_this": "Changes to the schemas"
  },
  "success": {
    "TEST_PackageAccess": "The build installs the package from the registry",
    "TEST_LockBehind": "The build refuses an old lock file"
  },
  "delivery": "pr",
  "memory": { "reports/package-study": "used" },
  "skills": ["engineering-standard", "ponytail"],
  "record": { "tenant": "work" }
}
```

Invalid `contract`: it has no success criterion, and the type has no version.

```json
{
  "schema": "fm-contract.v1",
  "version": 1,
  "worker": "service-schemas-a",
  "type": "back-end",
  "task": {
    "goal": "The build installs the shared schemas package",
    "source": "brief.md",
    "not_this": "Changes to the schemas"
  },
  "success": {},
  "delivery": "pr"
}
```

## Messages

The [form check](#form-check) is active.
`bin/fm-message.sh` sends the messages of the worker and of the lead, and its header owns the call form.

The **order** is the contract, and it has no second form.
Each other message has these fields:

| Field | Form | Owner |
|---|---|---|
| `schema` | `fm-message.v1` | `bin/fm-message.sh` |
| `type` | The name of the message | Sender |
| `worker` | The task identifier. For `proof`, it is the task of the reviewer. | `bin/fm-message.sh` |
| `contract` | The version of the contract | `bin/fm-message.sh` |
| `summary` | One line with 200 characters at most. Only a worker message has it. | Worker |
| `at` | Unix time in seconds. Only a worker message has it. | `bin/fm-message.sh` |
| `seen` | The highest inbox number that the worker confirmed before the message, or 0. Only a worker message has it. | `bin/fm-message.sh` |

The sender owns each field that a section below adds.
The worker writes a draft with its own fields, and the script adds the others.
When the contract is not readable, the script writes 1 in `contract`, and the form check accepts each integer from 1.
`summary` has no control character, no line separator, and no direction character, because a supervisor reads it in a terminal.
The direction characters are U+061C, U+200E, U+200F, U+202A to U+202E, and U+2066 to U+2069.
They can change the order of the text in the terminal.

### Transport

| Message | Sender | File | Event |
|---|---|---|---|
| Question | Worker | `data/<id>/messages/<key>.json` | `needs-decision [key=<key>]` |
| Blocked | Worker | `data/<id>/messages/<key>.json` | `blocked [key=<key>]` |
| Wait | Worker | `data/<id>/messages/<key>.json` | `paused [key=<key>]`, with `[wait=job]` for a job of the session |
| Result, all criteria pass | Worker | `data/<id>/result.json` | `done` |
| Result, one or more criteria fail | Worker | `data/<id>/result.json` | `failed` |
| Proof | Reviewer | `data/<id>/result.json` | `done`, also for the verdict `fail` or `not-run`. With `examines`, the text starts with `proof <verdict>:`. |
| Answer | Lead | Inbox record | `resolved [key=<key>]`, through `--resolve-key` of `bin/fm-send.sh` |
| Change | Lead | `data/<id>/contract.json` and an inbox record | - |
| Fix list, stop | Lead | Inbox record | - |

- The text of the status line is `summary`. For a proof of a contract with `examines`, `proof <verdict>: ` is in front of it.
  The definition of done in the instructions continues to own the text of a ready report.
- The script writes the file first with a rename, and then it writes the status line.
  After a stop between the two writes, the worker runs the same command again.
- The status line uses the present append command of the instructions, with its fleet record and its notification.
- A new question or blocker with an open key replaces the old one, and the script writes a new status line.
  The worker thus confirms that the question is still open, also after a change of the contract.
- For a question and a blocker, the script accepts a used key only while `status_open_decisions` in `bin/fm-classify-lib.sh` gives it as open.
  A key is used when a status line opened it.
  The script refuses it after an answer, a transfer to the user, or a result, and the worker takes a new key.
  Thus each accepted question writes a line that the lead sees.
- A transfer to the user is complete at the next inbox record.
  Until then, the stored question covers the end, and the worker sends nothing.
  After that record, the worker continues, or it sends a question with a new key or an external wait.
- A wait cannot use the key of an open question or blocker. It can use each other key again.
- For each result of a change, `head` must be the commit of the copy.
  The script refuses the result when it cannot read that commit.
- The script refuses a `summary` in which the present readers read a key, a different time, or a different wait type.
- It refuses a link at the `messages` folder or at the status file, and a folder at the path of a message file.
  It also refuses a status file that it cannot read.
- After the form check of a proof of a contract with `examines`, and before it writes, the script calls [`proof-check`](proof-check.md#proof-check).
  A refusal of that check, and a check that did not run, write nothing.
- Before the script writes a `done` line, it calls `fm_dod_accept_ship_done`.
- A new result replaces the old one, because a new result answers a fix list or a change.
  The mode `local-only` has [a different rule](#corrections-in-the-local-only-mode).
- In the `no-mistakes` mode, the worker sends one result at the present hand-off and one after the pipeline.
  At the hand-off, `delivery` is the branch, and each proof is a local one.
- A change keeps the old contract as `data/<id>/contract.v<number>.json`.
- The lead can continue to send normal text. The text also gets an inbox number, so it also reopens a result.
- "Wait" is new. The communication contract had no message for a declared wait, and the status line `paused` already exists.

### Names and keys

| Name | Pattern | Other rules |
|---|---|---|
| `worker`, `of` | `^[A-Za-z0-9][A-Za-z0-9._-]*$` | - |
| A criterion | `^[A-Za-z][A-Za-z0-9_-]*$` | - |
| `type` of a contract | `^[a-z][a-z-]*@v[1-9][0-9]*$` | - |
| `key` | `^[A-Za-z0-9][A-Za-z0-9._-]*$`, with 64 characters at most | The names in the list below are refused. |
| The name of a run | `^[A-Za-z0-9][A-Za-z0-9._-]*$`, with 64 characters at most | It is a folder name, so it has no path separator and no leading dot or hyphen. |

The end of a pattern is the end of the text.
In `jq`, `$` also matches before a last line break, so the program uses `\z` and refuses a line break in each name.

A key is a file name and a status tag, so a worker cannot use the key of a script:

- `contract-check` and `early-stop`.
- Each key that starts with `pending-reply-`, `captain-hold-`, or `remote-reply-continuity-`.
  `bin/fm-classify-lib.sh` does not count these as questions of the worker.

### Corrections in the `local-only` mode

In this mode, the first accepted `done` records its commit in the task record as `local_done_head`.
The approval of the user and the local merge apply to that commit only.
`fm_dod_accept_ship_done` writes that record, and it refuses a `done` for each other commit.

- The review comes before the result. The worker sends a question with the key `review` and the options `accept` and `correct`.
  Its line reaches the lead at once, and a `paused` line does not.
- After a fix list, the worker corrects the work and sends the question again with the same key.
  After the answer `accept`, it sends the result.
- The present instructions tell the worker to write `done` when the work is ready. K6 changes that text for a task with a contract.
- After the task record has `local_done_head`, the script refuses a fix list and a change.
  It tells the lead to open a new task that starts from the recorded commit.
- A result with a failure records no commit, so a fix list can answer it.
- A worker can still get normal text and make a new commit after the record.
  The script then refuses its passing result, and it tells the worker to send `blocked` with the new commit.
  That message is valid, so the worker can end.

### Question

It adds `key`, `question`, two or more `options`, a `recommendation` that is one of them, and `waits`.
`waits` is the work that cannot continue.

Valid `question`:

```json
{
  "schema": "fm-message.v1",
  "type": "question",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "Which branch supplies the schemas package?",
  "at": 1798000000,
  "seen": 0,
  "key": "package-branch",
  "question": "The package is on two branches. Which one must the build use?",
  "options": ["main", "release"],
  "recommendation": "main",
  "waits": "The change of the build file"
}
```

Invalid `question`: it has one option, and the recommendation is not an option.

```json
{
  "schema": "fm-message.v1",
  "type": "question",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "Which branch supplies the schemas package?",
  "at": 1798000000,
  "seen": 0,
  "key": "package-branch",
  "question": "The package is on two branches. Which one must the build use?",
  "options": ["release"],
  "recommendation": "main",
  "waits": "The change of the build file"
}
```

### Blocked

It adds `key`, `needs`, and one or more entries in `tried`.

Valid `blocked`:

```json
{
  "schema": "fm-message.v1",
  "type": "blocked",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "The registry refuses the read of the package",
  "at": 1798000100,
  "seen": 0,
  "key": "registry-access",
  "needs": "Read access to the package registry",
  "tried": ["The read with the access of the task returns 403"]
}
```

Invalid `blocked`: it does not say what the worker tried.

```json
{
  "schema": "fm-message.v1",
  "type": "blocked",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "The registry refuses the read of the package",
  "at": 1798000100,
  "seen": 0,
  "key": "registry-access",
  "needs": "Read access to the package registry",
  "tried": []
}
```

### Wait

It adds `key`, `on`, `until`, and `clears`.
`on` is `session-job` for a job of the worker session, or `external` for each other wait.
`until` is a UTC time that exists, and the script also puts it in the status line for the present recheck.
`until` can have seconds.

Valid `wait`:

```json
{
  "schema": "fm-message.v1",
  "type": "wait",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "The test run continues in the background",
  "at": 1798000200,
  "seen": 0,
  "key": "test-run",
  "on": "session-job",
  "until": "2026-12-23T05:00Z",
  "clears": "The test run ends"
}
```

Invalid `wait`: it has no end time.

```json
{
  "schema": "fm-message.v1",
  "type": "wait",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "The test run continues in the background",
  "at": 1798000200,
  "seen": 0,
  "key": "test-run",
  "on": "session-job",
  "clears": "The test run ends"
}
```

### Result

It adds `delivery`, `head`, `success`, `skills_used`, `open`, `lesson`, and optionally `record`.
[`lesson`](event-record.md#lesson) is `"none"`, or one short text with its evidence.
`success` has exactly the names of the contract.
Each criterion has a `state` and a `proof`, and a failure also has `why`.
A criterion that passes has no `why`.
`head` is the full commit of the copy, or `null` for an investigation.
`head` is a commit when `delivery` of the contract is `pr` or `branch`, and `null` when it is `document` or `page`.
A result with a failure is permitted, because the lead must know it. Its event is `failed`, so no merge starts from it.

Valid `result`:

```json
{
  "schema": "fm-message.v1",
  "type": "result",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "The package is not on the main branch",
  "at": 1798000300,
  "seen": 1,
  "delivery": "https://example.com/pull/39",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "success": {
    "TEST_LockBehind": { "state": "pass", "proof": "https://example.com/runs/1" },
    "TEST_PackageAccess": { "state": "fail", "proof": "https://example.com/runs/2", "why": "The package is not on the main branch" }
  },
  "skills_used": ["ponytail", "ponytail-review"],
  "open": ["Use the main branch of the package after its merge"],
  "lesson": "none"
}
```

Invalid `result`: one criterion of the contract is absent, and the other one has no proof.

```json
{
  "schema": "fm-message.v1",
  "type": "result",
  "worker": "service-schemas-a",
  "contract": 1,
  "summary": "PR https://example.com/pull/39",
  "at": 1798000300,
  "seen": 1,
  "delivery": "https://example.com/pull/39",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "success": {
    "TEST_LockBehind": { "state": "pass", "proof": "" }
  },
  "skills_used": ["ponytail"],
  "open": [],
  "lesson": "none"
}
```

### Proof

It is the final message of a `reviewer` type, in the place of a result.
Only the type `reviewer` sends a proof, so `flow-reviewer` sends a result.
It adds `of`, `head`, `verdict`, `success` with the form of a result, and [`lesson`](event-record.md#lesson).
A criterion of a proof can also have the state `not-run`, which has `why` and no `proof`.
The names in `success` are those of the contract of the reviewer task.
`of` is the task that did the work, and `head` is the commit that the reviewer ran, or `null`.
`verdict` is `fail` when one or more criteria fail.
It is `not-run` when none fails and one or more are `not-run`.
It is `pass` only when each criterion passes.
A verdict that does not agree with the criteria is refused.
When the contract has `examines`, `of` and `head` are equal to `examines.task` and `examines.head`.
The `proof` of each criterion with `pass` or `fail` is then [the name of a run](#names-and-keys).
Without `examines`, `proof` can be any text.
With `examines`, the check [`proof-check`](proof-check.md#proof-check) (D10) also examines the runs and decides if the evidence is sufficient.

Valid `proof`:

```json
{
  "schema": "fm-message.v1",
  "type": "proof",
  "worker": "service-schemas-review",
  "contract": 1,
  "summary": "One of two criteria fails",
  "at": 1798000400,
  "seen": 0,
  "of": "service-schemas-a",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "verdict": "fail",
  "success": {
    "TEST_LockBehind": { "state": "pass", "proof": "https://example.com/runs/3" },
    "TEST_PackageAccess": { "state": "fail", "proof": "https://example.com/runs/4", "why": "The registry returns 404" }
  },
  "lesson": "none"
}
```

Invalid `proof`: the verdict does not agree with the criteria.

```json
{
  "schema": "fm-message.v1",
  "type": "proof",
  "worker": "service-schemas-review",
  "contract": 1,
  "summary": "All criteria pass",
  "at": 1798000400,
  "seen": 0,
  "of": "service-schemas-a",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "verdict": "pass",
  "success": {
    "TEST_LockBehind": { "state": "pass", "proof": "https://example.com/runs/3" },
    "TEST_PackageAccess": { "state": "fail", "proof": "https://example.com/runs/4", "why": "The registry returns 404" }
  },
  "lesson": "none"
}
```

### Answer

It adds the `key` of the question and the `choice`.
The choice can be different from the options, because the lead can find a better one.

Valid `answer`:

```json
{
  "schema": "fm-message.v1",
  "type": "answer",
  "worker": "service-schemas-a",
  "contract": 1,
  "key": "package-branch",
  "choice": "main"
}
```

Invalid `answer`: it does not name the question.

```json
{
  "schema": "fm-message.v1",
  "type": "answer",
  "worker": "service-schemas-a",
  "contract": 1,
  "choice": "main"
}
```

### Change

It adds `reason` and the names of the `changed` fields.
`contract` is the new version.
The script writes the new contract before it sends the message.
The script computes `changed` from the two contracts.
The draft of a change gives the complete new contract in `new_contract`.

Valid `change`:

```json
{
  "schema": "fm-message.v1",
  "type": "change",
  "worker": "service-schemas-a",
  "contract": 2,
  "reason": "The package moved to a different registry",
  "changed": ["task", "success"]
}
```

Invalid `change`: it names a field that a contract does not have.

```json
{
  "schema": "fm-message.v1",
  "type": "change",
  "worker": "service-schemas-a",
  "contract": 2,
  "reason": "The package moved to a different registry",
  "changed": ["criteria"]
}
```

### Fix list

It adds one or more `failures`, each with a `criterion` of the contract and the text `see`.
`see` tells the worker how to see the failure.

Valid `fix-list`:

```json
{
  "schema": "fm-message.v1",
  "type": "fix-list",
  "worker": "service-schemas-a",
  "contract": 1,
  "failures": [
    { "criterion": "TEST_LockBehind", "see": "Run the build with the lock file of the last release" }
  ]
}
```

Invalid `fix-list`: the criterion is not in the contract.

```json
{
  "schema": "fm-message.v1",
  "type": "fix-list",
  "worker": "service-schemas-a",
  "contract": 1,
  "failures": [
    { "criterion": "TEST_Speed", "see": "Run the build two times" }
  ]
}
```

### Stop

It adds `reason`.
The worker then sends a result. Each criterion that is not complete has the state `fail`.
When the lead must stop the session immediately, `bin/fm-control.sh` stays the mechanism.

Valid `stop`:

```json
{
  "schema": "fm-message.v1",
  "type": "stop",
  "worker": "service-schemas-a",
  "contract": 1,
  "reason": "A different change already installs the package"
}
```

Invalid `stop`: the reason is empty.

```json
{
  "schema": "fm-message.v1",
  "type": "stop",
  "worker": "service-schemas-a",
  "contract": 1,
  "reason": ""
}
```

## `contract-check`

The decision and the count of refusals are active.
The [end command](#one-end-command-for-all-checks) and the [lead check](#other-worker-runtimes) are planned.
`bin/fm-contract-check.sh <id>` answers one question: does a valid message cover this end?
Its header owns the call form and the result lines.
It reads local files only, so it needs no network and no model turn.
It does not run a test, and it does not read the text of the session.

```mermaid
flowchart TD
  E([A turn ends normally]) --> A{Contract file and<br/>home setting exist?}
  A -->|no| P([Permit])
  A -->|yes| V{A valid message<br/>covers this stop?}
  V -->|yes| P
  V -->|no| R{Refusals since the last<br/>inbox record less than 3?}
  R -->|yes| X([Refuse, and say what is missing])
  R -->|no| B([Open a blocker for the lead, and permit])
```

### Decision for each end

"Valid" means that the form is correct and the contract version is the present one.

| End | Permit | Refuse |
|---|---|---|
| Result or proof | The message is valid. Its `done` or `failed` line is the newest worker line. No inbox record has a higher number than `seen`. For a change, `head` is the commit of the copy, and the copy has no uncommitted file. For a proof of a contract with `examines`, `proof-check` accepts it. | A condition is false. An example is an old result after a fix list. |
| Question | The message is valid. No inbox record has a higher number than `seen`. The newest line of its key is its own line or a `captain-held` line, and no `done` or `failed` line follows. | A condition is false. Examples are an answer, a normal text, a stop message, or a later result. |
| Blocker | The same rule as for a question | The same rule as for a question |
| Wait for a job of the session | The message is valid, and its line is the present declared wait. No inbox record has a higher number than `seen`, and `until` is in the future. The runtime reports a running job, or it cannot report jobs. | `until` is in the past, or the runtime reports that no job runs. |
| External wait | The same rule, without the job report | `until` is in the past, or an inbox record has a higher number than `seen`. |
| Early stop, after D2 is active | No decision. The early stop ends the process, and no hook runs. Its script writes `blocked [key=early-stop]`. | Never |
| Interrupt or close by the user | No decision. The runtime does not ask the hook, or it ignores the answer. | Never |
| Stop by `bin/fm-control.sh` | No decision, because the lead already knows. | Never |
| Error of the model service | No decision. The runtime ignores the answer of a hook, and the present monitor reports the stopped worker. | Never |
| No message | - | Always, until the limit of refusals |

- `last_crew_status_line` in `bin/fm-classify-lib.sh` gives the newest worker line, without `resolved` and `captain-held` lines.
  The check also leaves out the keys `early-stop` and `contract-check`, because a script writes them.
- The check reads the newest line of a key itself. `status_key_closing_verb` is not sufficient.
  It continues to give `captain-held` after a later answer.
- A `done` or `failed` line closes all keys of a change or an investigation, so an old question never covers a later end.
- After an early stop, a new start gives the same contract. The old messages stay valid only by the rules above.
- After an interrupt, the next normal end has the same rules.
- A record that the worker did not read has a higher number than `seen`. The refusal then tells the worker to read the inbox.
- The end hook does not call `fm_dod_accept_ship_done`, because that check can need the forge. The message script [calls it](#transport).

### No lock and no endless loop

- The text of a refusal gives the missing condition, the path of the contract, and the exact send command.
  Thus a session that lost its context can continue from the refusal alone.
- `state/<id>.contract-refusals` holds the number of refusals and the highest inbox number.
- An end with a valid message, or a new inbox record, sets the number to 0.
- After three refusals, the check writes `blocked [key=contract-check]` with the missing condition, and it permits the end.
  Later ends are permitted without a new line, until a new inbox record arrives.
- The next valid message closes that blocker.
- The limit of the runtime is not sufficient.
  Claude Code ends a turn after eight continuations in sequence, but [its count starts again at each tool call](https://code.claude.com/docs/en/hooks#stop-input).
- When `jq` is absent, the contract is not readable, or the status file is a link or is not readable, the worker cannot correct the cause.
  The check permits the end immediately and opens the same blocker.
  It writes no line through a link, and then only the present monitor of the status file tells the lead.
- The same applies when `proof-check` did not run, for example because a tool is absent or the check reached its time limit.
  It is then not a refusal and not an acceptance.
- A damaged or unreadable count is 0, and the check writes it again.
  A count file that is not a regular file is damaged, and so is a count for a different inbox number.
  When the check cannot write the count, it permits the end and opens the same blocker.
- An internal error of the check permits the end and opens the same blocker.
- When the check cannot write the blocker line, a later end tries again.
- When the contract is not readable, the message script accepts a `blocked` message, and it refuses each other type.
- The start records `contract=1` in the task record.
  When `contract.json` is then gone, the check refuses the end with the same count, and teardown refuses without `--force`.
  In a lead home, teardown tells the parent of a `done` without a valid result, and it keeps the records until that line is written.
- A hook that reaches its time limit gives [no decision](https://code.claude.com/docs/en/hooks#timeouts), so the end is permitted.
  The hook has a limit of 30 seconds, and the lead still sees the worker as stopped.

### One end command for all checks

This part is planned.

[Claude Code runs all hooks of one event in parallel](https://code.claude.com/docs/en/hooks).
Today the end command records idle and wakes the lead.
If a second hook refuses at the same time, the record says idle while the worker continues.
`bin/fm-turnend-guard.sh` already solves this for a lead with one writer.

A task with a contract therefore has one end command, `bin/fm-worker-stop.sh`:

```mermaid
flowchart TD
  H([Turn is complete]) --> C[contract-check gives<br/>the type of the stop]
  C -->|result| S[skill-gate examines<br/>the last review]
  C -->|question, blocker, or wait| D{Is a done open?}
  D -->|no| P
  D -->|yes| S
  C -->|refused| R
  S -->|passes| P([Record idle, wake the lead, permit])
  S -->|refused| R([Record busy, one text, refuse])
```

| Check | When it runs | Rule with `contract-check` |
|---|---|---|
| `skill-gate` (D5) | Before the first edit, and at the end | Its end part runs for a result, and for each other end while a `done` line is open. A worker with a question and no open `done` must not need a review first. A `done` is open until the review passes, a `failed` line follows it, or the worker writes `working [key=done-withdrawn]: <why>`. |
| `commit-check` (D12) | Before a commit | It does not run at the end. `head` and the clean copy prove that the last work is in a commit. |
| `proof-check` (D10) | At the end of a reviewer | It is a part of `contract-check`, for a proof of a contract with `examines`. It is active. |

- The checks at the end use one count of refusals and one text, so their limits do not add up.
- The end command records idle and wakes the lead on each path that permits the end, also after an internal error.
- D5 and D12 are built separately. If D5 merges first with its own end hook, task K5 moves that call into the end command.
- If this part merges first, D5 adds its call to the end command.

### Other worker runtimes

This part is planned.

The present worker setup of each runtime decides what is possible.

| Runtime | End of a turn in a worker today | Result in this design |
|---|---|---|
| Claude | A `Stop` hook that can refuse | `contract-check` refuses |
| Codex | A notification only, because its hooks are off for a worker | The lead check only |
| OpenCode, Pi, omp, Gemini, Kiro, Devin, Command Code, Polytoken, Cortex, Hermes, Abacus AI | A hook or plugin that reports the end | The lead check only, until a live test proves a refusal |
| Grok, Kimi | A global hook that reports the end | The lead check only, until a live test proves a refusal |
| Cursor, Antigravity, muse, Rovo | No end hook for a worker | The lead check only |

The **lead check** works for each runtime.
For a task with a contract, `bin/fm-crew-state.sh` accepts `done` only when `contract-check` accepts the result.
Otherwise the state is `blocked`, with the missing condition.
It uses the same rules, but it does not count a refusal.
A runtime gets the refusal in its own later task, with a live test of that runtime.

## Present tasks and the step back - Planned

| Situation | Behavior |
|---|---|
| A task has no `contract.json` | No check runs. The start, the status lines, and the end command stay as they are today. |
| A task started before this change | The same. Its session keeps the end command from its start. |
| A home has no `config/worker-contract` | `bin/fm-brief.sh` writes no contract. This is the default, and a lead home does not inherit the file. |
| A home has `config/worker-contract` | New changes and investigations get a contract. |
| An investigation with a contract becomes a change | `bin/fm-promote.sh` writes the next version, with the new `delivery`. |
| The old form of `result.json` | It stays correct for a task without a contract. |

**Step back:** delete `config/worker-contract`.
The end command reads that file at each end, so the check stops immediately, also for tasks that run.
It then records idle and permits the end, as it does today.
Messages and contracts stay as normal files, and the status lines stay correct.
No task needs a new start.
A full return is the revert of the PR, because a task without a contract uses no new file.

## Build tasks - Planned

| Task | Files | Work | Main check | Before C1 |
|---|---|---|---|---|
| K1 | `bin/fm-contract.jq`, `tests/fm-contract.test.sh` | The forms of the contract and of all messages | Each valid example of this document passes, and each invalid one is refused | Yes |
| K2 | `bin/fm-message.sh`, `tests/fm-message.test.sh` | Send question, blocked, wait, result, and proof | A valid message gives one file and one correct status line. An invalid one, or one with a closed key, writes nothing. | Yes, after K1 |
| K3 | `bin/fm-contract-check.sh`, `bin/fm-classify-lib.sh`, `tests/fm-contract-check.test.sh` | The decision and the count of refusals | One test for each row of the decision table and for each sequence below | Yes, after K2 |
| K4 | `bin/fm-message.sh`, `tests/fm-message.test.sh` | Send answer, change, fix list, and stop through `bin/fm-send.sh` | An answer closes its question, and a fix list makes the old result insufficient. In `local-only`, a fix list and a change are refused after an accepted result. | Yes, after K3 |
| K5 | `bin/fm-worker-stop.sh`, `bin/fm-spawn.sh`, `tests/fm-busy-adapter-wiring.test.sh` | One end command, only for a task with a contract | A refused end records busy and does not wake the lead | No |
| K6 | `bin/fm-brief.sh`, `bin/fm-dod-lib.sh`, `bin/fm-promote.sh`, `docs/fork/worker-types/shared.md`, `docs/configuration.md`, `tests/fm-brief.test.sh`, `tests/fm-dod-lib.test.sh` | Write the contract, with `delivery` from the delivery mode, and add `config/worker-contract`. Tell the worker to use the message script, and in `local-only` to ask for the review before the result. | With the setting, the written contract is valid. Without it, no contract exists. | No |
| K7 | `bin/fm-spawn.sh`, `tests/fm-spawn-contract.test.sh` | Examine the contract at the start, also `delivery` against the delivery mode, and show it in the launch instructions | A start with an invalid contract is refused, and a start without a contract is unchanged | No, after K6 |
| K8 | `bin/fm-crew-state.sh`, `tests/fm-crew-state.test.sh` | The lead check | A `done` line without a valid result gives the state `blocked` | No, after K6 |
| K9 | `tests/fm-contract-check-live-e2e.test.sh`, `docs/verification/runtime-backends.md` | Prove D3 with a real Claude worker, and turn on the first home | The worker cannot stop without a valid message, and it is free after three refusals | No, last |

K1 also tests each pattern, each refused key, and a line break at the end of each name.
K2 also tests a passing `local-only` result for a commit that is not the recorded one.
The result is refused, and a `blocked` message is then accepted.
K2 and K3 both test this sequence: question, transfer to the user, answer, new question.
With the same key, K2 refuses the question and K3 refuses the end.
With a new key, the lead has an open question, and the end is permitted.
K3 tests these sequences, and each last end has the given decision:

| Sequence | Decision |
|---|---|
| Result, fix list, end | Refuse |
| Question, normal text, result, fix list, end | Refuse |
| Question, stop message, end | Refuse |
| Question, normal text, the same question again, end | Permit |
| Question, change of the contract, the same question again, end | Permit |
| Question, transfer to the user, end | Permit |
| Question, transfer to the user, answer, end | Refuse |
| Question, transfer to the user, answer, question with a new key, end | Permit |
| Four ends without a message | Refuse three times, then permit with a blocker |

```mermaid
flowchart LR
  K1 --> K2 --> K3 --> K4
  C1[C1. Proof of the work chain] --> K5
  C1 --> K6
  K3 --> K5
  K3 --> K6
  K6 --> K7
  K6 --> K8
  K4 --> K9
  K5 --> K9
  K7 --> K9
  K8 --> K9
```

- K1 to K4 start before C1, because no running session calls them and they use only the present link from worker to lead.
  K3 adds only an optional argument to `last_crew_status_line`, so its present callers do not change.
- K5 to K9 wait for C1. C1 proves who supplies `item` and `success`, and who receives a proof.
- Each task that adds a script also adds its line in `docs/scripts.md`, and K9 adds the row in the [fork table](../fork/README.md).
- D4 later moves the hooks to a folder that the worker cannot change.

## Success criteria of this design

| # | Criterion | Proof in this document |
|---|---|---|
| 1 | Exact form, with a valid and an invalid example for each | [Contract](#contract) and [Messages](#messages) |
| 2 | Owner of each field, and the files of each part | The owner columns, and [Build tasks](#build-tasks---planned) |
| 3 | Decision for each way to end | [Decision for each end](#decision-for-each-end) |
| 4 | Present tasks and a step back | [Present tasks and the step back](#present-tasks-and-the-step-back---planned) |
| 5 | Small tasks with one main check, and the start before C1 | [Build tasks](#build-tasks---planned) |
| 6 | Options and a recommendation for each open question. The Orchestrator then decided each one. | [Decisions on the open questions](#decisions-on-the-open-questions) |

## Decisions on the open questions

The Orchestrator made these four decisions on 2026-12-23, under the instruction of the user to continue the roadmap.
They are not the word of the user. The user is informed and can change each one.

| # | Question | Options | Decision of the Orchestrator |
|---|---|---|---|
| 1 | Can K1 to K4 start before C1? The build plan put all of D3 after C1. | a) Start K1 to K4 now. b) Wait for C1. | a. K5 to K9 wait for C1. K1 to K4 change no running session, and a different result of C1 changes only K5 to K9. |
| 2 | Which tasks get a contract first? | a) Changes and investigations. b) Changes only. | a. Both give a result, and one rule for both is smaller. |
| 3 | Which homes turn it on first? | a) One lead home for one week, then the others. b) All homes together. | a. The first one is the lead home of the agentic workflow build. A wrong refusal then costs one team only. |
| 4 | Can a task with a contract use a runtime that cannot refuse an end? | a) Yes, with the lead check. b) No, refuse the start. | a. The lead check still refuses a false `done`, and the choice of runtimes stays complete. |

## Limits of this design

- A worker can write its own message files and status file, so the check finds an omission and not a deliberate false message. D4 and the reviewer reduce this risk.
- The worker can also change its hook file until D4.
- An instruction that the user types directly in the worker terminal has no inbox number.
  An old result then covers the next end, unless the worker changed the copy.
- `until` has no maximum. A wait with a very late time covers each end until a new inbox record.
  The present monitor still examines the wait at its normal interval.
- `jq` keeps only the last value when a JSON object contains the same name two times.
- The check proves that a proof exists. It does not prove that the proof is true, and that is the work of the reviewer.
