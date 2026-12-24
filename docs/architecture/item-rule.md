# Item rule

Status: accepted on 2026-12-24. I1, I2, and I3 are built. The rule is off in each home until D17.
This document is the design of task D16 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the rule "no item, no work" and how a start enforces it.
[`agent-hierarchy.md`](agent-hierarchy.md#internal-tracker---planned) owns what an item and a task are.

## Summary

- Each ship and each scout names the item that it serves. A start without an item is refused.
- A card in an external tracker is optional.
- The file `config/item-rule` turns the rule on for a home. Without the file, the present card rule stays, in the code and in the text.
- The start proves that the lead named an item in the correct form. It does not read the context store.
- The user turns the rule on after the private rules agree with it. That is task D17.

```mermaid
flowchart TD
  A[Ship or scout start] --> B{config/item-rule?}
  B -->|no| C[The present card rule, unchanged]
  B -->|yes| D{Item in --item<br/>or in contract.json?}
  D -->|no| R[Refused, with the correction]
  D -->|yes| E{Correct form, and<br/>both values equal?}
  E -->|no| R
  E -->|yes| S([Continue, and record item=])
```

## The rule today

Each line was read in commit `5c87deb5`.

| Place | What it says or does | Change |
|---|---|---|
| `bin/fm-spawn.sh`, header and the check after `--yolo` | With `config/youtrack-token`, a ship start needs `--issue` or `--no-issue "<reason>"`. A scout does not. | With `config/item-rule`, the item check replaces it |
| `AGENTS.md` section 7, Intake | Each task resolves to a tracker issue. "Work never starts off-board." | Two cases: with `config/item-rule`, the item comes first and a card is optional. Without it, the present text applies. The rules for the content of a card stay in both. |
| `AGENTS.md` sections 6 and 7, design documents | The card mirrors the design document | None. It applies when a card exists. |
| `docs/fork/README.md`, Dispatch rules | "Company work without issue" stops, and a programme lead maintains the issues | The same two cases |
| `docs/fork/README.md`, Roles | The assistant lead "does not need a YouTrack issue for personal work" | Add: with `config/item-rule`, personal work needs an item |
| `docs/fork/README.md`, Fork additions | The row of the card gate | One more row, for the item rule |
| [`agent-hierarchy.md`](agent-hierarchy.md), Internal tracker | The current rules still require a card | Say that this applies to a home without `config/item-rule`, and point to this document |
| [`agent-hierarchy.md`](agent-hierarchy.md) and [`0002`](../decisions/0002-agent-hierarchy.md), decision 6 | An item is mandatory, and a card is optional | None. This design does it. The consequence in `0002` says that the card rule stays until a later change, and that is this one. |
| `operational-home-layout` skill, list of the configuration | The tracker files | One line for `config/item-rule`. The user adds it, because a guard refuses an edit of this file by a worker. |
| `bin/fm-board-report.sh` | Reports each local task without a card as a divergence | With `config/item-rule`, no such line, because a card is optional |
| Lead charters and the types `organizer` and `requirements-writer` | A card needs the approval of the user | None. The approval stays. |
| `bin/fm-brief.sh`, `docs/fork/brief-include.md` | Nothing about a card | None. The worker does not need the item. |
| `bin/fm-youtrack.sh`, `bin/fm-evidence.sh`, `bin/fm-retrospective.sh`, `bin/fm-architecture-sync.sh`, `bin/fm-card-shape.sh`, `bin/fm-team-routing.sh` | They work on a card that the caller names | None |

The private rules of the user also contain the card rule. They are not in this repository, and D17 changes them.

Each changed text keeps the card rule for a home without `config/item-rule`.
This is important for a scout, because the present code check does not cover it, and only the text does.

## What an item is

An item is a note of the context store, for a result that the user wants.
Its key is `work/items/<name>` or `personal/items/<name>`.
`<name>` starts with a letter, a digit, or `_`, and then has only letters, digits, `.`, `_`, and `-`. The complete key has 200 characters at most.
`<name>` does not contain `..` and does not end with `.md`, because the key rules of the context store forbid both.
The Scrum Master of the tenant makes the note, and the key goes to the lead in the plan.
One item can have many tasks, and each task has one item.

An entry of the local backlog is a task, not an item.
`AGENTS.md` uses "work item" and "backlog item" for such an entry. The new text always says "item of the context store" at its first use.

### Small internal work

Maintenance, a repair of the tool, and a short question also need an item.
The Scrum Master keeps one permanent item for each such group, for example `personal/items/tool-maintenance`.
A start thus needs no exception and no written reason.

## The file that turns the rule on

| `config/item-rule` | Result |
|---|---|
| Absent | The rule is off |
| A normal file, with any content or none | The rule is on |
| All other things, for example a link (also a broken one) or a folder | Each ship and scout start and each promotion is refused: `error: config/item-rule must be a normal file` |

A file that is not correct thus never turns the rule off without a message.

## How a start proves the item

**Source:** `--item <key>`, or the field `item` in `data/<task-id>/contract.json`.
With the rule on, the value of each source is examined, and two values must be equal.
**Time:** after the contract is read, and before `launch-brief.md`, the terminal, the copy, and the task record.

| Refusal | Text | Next step of the lead |
|---|---|---|
| No item | `error: this home needs an item for each start; pass --item <work or personal>/items/<name>, or put item in contract.json` | Take the key from the plan. Without one, ask the Orchestrator. |
| Incorrect form | `error: '<value>' is not an item key; the form is <work or personal>/items/<name>` | Correct the key. |
| Two values | `error: --item is <key>, but contract.json has item <key>` | Correct one of them. |

A value in a message has no control character, and 200 characters at most.

- A lead start (`--secondmate`) needs no item, because a lead is not a task.
- `--relaunch` keeps the recorded item, and refuses `--item`. A task from before the rule has no item, and its relaunch is permitted.
- In a batch, one `--item` applies to each pair.
- A promotion of a scout keeps the item of the record. With the rule on, a scout without an item is not promoted until `bin/fm-promote.sh` gets `--item <key>`. `--item` is refused when the record has a different item.
- `--issue` stays, and it records the optional card. `--no-issue` is not necessary with the rule on.

With the rule off:

- `--item` is optional. When it is there, its form is examined, it must be equal to an item in the contract, and it is recorded.
- An item that is only in `contract.json` is not examined and not recorded. `bin/fm-contract.jq` accepts each text there now, so a start that passes now also passes later.

The record gets one new line, `item=<key>`.

### What the start does not prove

The start does not prove that the note exists or that it is open.

- A technical lead cannot read the store. Only the Scrum Master of the tenant has it.
- `bin/fm-context.sh get` gives the same exit status for a note that does not exist and for a store that cannot be read. A check could thus stop all work because of a damaged store.
- A copy of the list of items in each home would be a second place for the same fact.

A wrong key is found when the Scrum Master gets the result of the task and has no note with that key.
No script makes this comparison now.
A lead that writes an invented key goes around the rule. The key stays in the task record, and also in the event record when a home has one.

The comparison of the item with the tenant of the start stays in S7 of [`start-check.md`](start-check.md#answer-1---machine-and-tenant).
S7 then uses the item of the record, and not only the field of the contract.

## Homes with a tracker

| Home | Without `config/item-rule` | With `config/item-rule` |
|---|---|---|
| With `config/youtrack-token` | A ship start needs a card or a reason, as now | A ship or scout start needs an item. A card is optional. |
| Without it | No check, as now | A ship or scout start needs an item |

When a task has a card, these rules stay in each home:

- The user approves each new card, and the card has the complete mandatory template.
- The card moves with the work, and it gets the PR and the evidence.
- The fields and values of the tracker are not changed.

`config/item-rule` goes to the list of settings that each lead home gets from the root home (`FM_INHERITABLE_CONFIG` in `bin/fm-config-inherit-lib.sh`).
One file in the root home thus turns the rule on in all of them, and its deletion turns it off again. No data changes.

## Later, in D17

The user must approve these points in the private rules. D16 does not change them and does not turn the rule on.

1. An item in the context store replaces the card as the condition to start company work.
2. Personal work also needs an item. The private rules exempt it now.
3. A card becomes optional. The user says when a card is still necessary, for example for work that a team must see.
4. The written reason in place of a card is no longer necessary.
5. The day on which `config/item-rule` is made in the root home.

The build of D16 does not need C6, because the file is absent. Two conditions come before point 5: each open company item has a key (C6), and each lead gets the key in its plan.
Until then, a home with the file would refuse correct company work.

## Choices, accepted in the review

| Question | Recommendation | Alternative |
|---|---|---|
| Does a scout also need an item? | Yes. The design says that each piece of work needs one, and a scout can become a ship. | Only a ship, as the card rule does now |
| Is there an exception with a written reason? | No. A permanent item for small work is as fast, and the record stays complete. | `--no-item "<reason>"` |
| Does the start examine the store? | Not now. S6 of the start check gives an absent store its own exit status, and a later task can use it. | A new exit status in `bin/fm-context.sh` now, for homes that have the store |
| Does the old card check go away in D16? | No. It protects each home that has no `config/item-rule` yet. | Remove it now, and leave work without a check until D17 |

## Build tasks

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| I1 | S5 | **`bin/fm-spawn.sh`**, `bin/fm-promote.sh`, `bin/fm-config-inherit-lib.sh`, `docs/configuration.md`, `tests/fm-spawn-issue.test.sh`, the promotion test, `tests/fm-secondmate-sync.test.sh` | Add `--item`, `config/item-rule`, the refusals, and the record, in the start and in the promotion | With the file, a start without an item is refused before `launch-brief.md` exists, and a start with an item and no card passes, also with a tracker. A scout without an item is not promoted. A link at `config/item-rule` refuses the start. Without the file, each present case of the card check gives the same result, and a contract with a free text as item still starts. |
| I2 | I1 | `AGENTS.md`, `docs/fork/README.md`, `docs/architecture/agent-hierarchy.md`, `docs/architecture/start-check.md` | Write the two cases in each place of the table above | The document check passes. Each text says which case applies, and a home without the file keeps the card rule for a ship and a scout. |
| I3 | I1 | `bin/fm-fleet-ledger.sh`, `bin/fm-board-report.sh`, and their tests | Use `item=` of the record when the contract has no item, and stop the report of a task without a card | A task without a contract has its item in the event. The board report is unchanged without the file. |
| I4 | D17 | **`bin/fm-spawn.sh`**, `AGENTS.md`, and the test | Remove the card check, `--no-issue`, and the text for a home without the file | A start without a card is permitted in each home |

I1 and I2 go in one PR, because a rule without its text confuses each lead.
Only one task at a time changes `bin/fm-spawn.sh`, so I1 waits for S5 and then takes its place in the order of [`start-check.md`](start-check.md#build-tasks).

## Limits

- The rule applies to a start through `bin/fm-spawn.sh`. Work that a lead does itself in its session has no check.
- An item key can name a client. It stays in the task record and in the event record, which are private. It is never in a branch, a commit, or a PR.
- A lead home with an older version of the code ignores the file until its update.
