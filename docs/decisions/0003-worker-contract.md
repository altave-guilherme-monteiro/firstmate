# 0003 - Worker contract and its check

Status: proposed on 2026-12-23. The build is planned.
[`../architecture/worker-contract.md`](../architecture/worker-contract.md) owns the design.
This record owns only the reasons.
The Orchestrator decided the four open questions of the design, and [the design](../architecture/worker-contract.md#decisions-on-the-open-questions) gives each decision with its options.

## Context

- Worker instructions are one long text, and only the line `Delivery contract:` and two lines near it are for a machine.
- A worker can end without a result. The end hook of today always permits the end.
- The status lines, the steering inbox, and `result.json` already carry most of the communication.
- A worker session can lose its context, and the early stop can end it at each moment.

## Decision 1 - The contract is a separate JSON file

| Option | Advantages | Disadvantages |
|---|---|---|
| **A separate JSON file, selected** | One tool reads it. A change replaces it with one rename. It has a version. A lost session reads a small file. | The task has two files, so `task.source` must name the instructions. |
| A block in the instructions | One file for each task | Each script must first find the block. A promotion and the home additions append text to that file, so an old and a new block can both exist. |
| A separate YAML file, as in the first design | Easy to read | It needs a new parser on each machine. |

## Decision 2 - The check uses `jq`

| Option | Advantages | Disadvantages |
|---|---|---|
| **One `jq` program, selected** | The scripts already use `jq`. It can compare the names of a result with the names of the contract, and it can give its own text for each error. | The form is code and not a standard schema. |
| JSON Schema with a schema tool | A standard form | It is a new dependency on each machine. It cannot compare two files, so `jq` stays necessary. |
| Checks in shell only | No tool | JSON has no safe reader in shell. |

## Decision 3 - Messages use the present channels

A worker message is a file and a status line, and a lead message is an inbox record.
A separate message queue was not selected.
It would need its own numbers, confirmation, and monitor, and the lead would read two lists of open questions.

## Decision 4 - Three refusals, then a blocker

| Option | Result |
|---|---|
| **Three refusals, then permit with a blocker for the lead, selected** | The worker is never locked, and the lead always knows. |
| No limit | A worker that cannot satisfy the check uses tokens without an end. |
| One refusal | A small error in the form becomes work for the lead. |

Three is also the limit of `bin/fm-turnend-guard.sh`.

## Decision 5 - One end command

The runtime starts the hooks of one event in parallel.
Separate hooks for `contract-check` and `skill-gate` would give two counts, two texts, and a false idle record.
One command calls the checks in sequence and writes the record one time.

## Decision 6 - A result with a failure is `failed`

A `done` line can start the watch for a merge.
A worker must still be able to report a criterion that does not pass.
The event `failed` stops the worker and tells the lead, and it starts no merge.

## Decision 7 - In `local-only`, the review comes before the result

The first accepted `done` records one commit, and the approval and the local merge use that commit.

| Option | Result |
|---|---|
| **Review through a question, and no fix list after the record, selected** | The recorded commit stays the approved one. No present script changes, and corrections before the record stay in one task. |
| Each fix list needs a new task | It also keeps the record, but each small correction costs a new start. |
| A fix list deletes the record | Corrections stay in one task, but an approval can then exist for a commit that is not the final one. |
| The message script does not call the present check | It does not help, because the state report calls the same check and writes the same record. |

## Consequences

- The `yaml` example of the first design is replaced, and `success` has a text for each name.
- "Wait" becomes a message, because a worker can end while a job runs.
- Only Claude refuses an end at first. Each other runtime has the check of the lead until a live test proves its hook.
- An unnecessary refusal costs at most three short continuations for each inbox record.
- The home setting `config/worker-contract` turns the design on and off without a new start.
