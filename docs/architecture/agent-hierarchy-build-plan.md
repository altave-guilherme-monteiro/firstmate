# Agent hierarchy build plan

Status: accepted order.
Each task still needs its own dispatch.
[`agent-hierarchy.md`](agent-hierarchy.md) owns the design, and this document owns the order and the proof.
Remove a task from this document when its change is active and its owner document describes it.

## Rules for each task

- One task gives one PR or one private change.
- **Tracked** means a change in this public repository, through a PR.
- **Private** means a change only in the data, state, configuration, or context store of a home.
- Company names, client names, hosts, accounts, and internal links stay in private data.
- The proof must exist before the next dependent task starts.
- A task that closes a lead or deletes data needs the approval of the user for that action.

```mermaid
flowchart TD
  A[A. Update the fork] --> B[B. Personal Scrum Master and context store]
  A --> M[D1 and D2. Memory safety]
  B --> C[C. New leads, then close the old leads]
  M --> C
  C --> D[D. Worker types, hooks, and start check]
  D --> E[E. Quality review surface]
  E --> F[F. Herdr design and end-to-end test]
```

The letters give the main order.
D1 and D2 start immediately after A, because more permanent agents need memory protection first.

## Short version

The user approved a short version on 2026-12-22.
The leads and the worker types exist as instruction files.
Two Scrum Masters and the product, technical, and systems leads start with the existing lead tool, without the context store.
Workers get the correct skills and rules in their instructions, and nothing blocks a worker that ignores them.

| Tasks | State in the short version |
|---|---|
| C2 | Now. The [charter templates](../fork/charters/README.md) exist. |
| D4, D7, D10 | Now, only as instruction text in the [worker types](../fork/worker-types/shared.md). The enforcement comes later. |
| B3, C3, C5, C7 | Now, only the start of each Scrum Master and lead. Their proofs come later. |
| D1, D2 | Separate tasks. The short version does not change them. |
| D5 | Now, for a ship task of a Claude worker that carries the gate value. It does not wait for D4. |
| B6 to B12 | Now, by the order of the user of 2026-12-23 |
| B2, B4, B5, C1, C4, C6, C8, C9 | Later |
| D3, D6, D8, D9, D11 to D17 | Later. This includes automatic enforcement, KPIs, and machine placement. |
| E, including the quality review surface | Later |
| F and G | Later |

## A. Update the fork from upstream

On 2026-12-22 the fork was 251 commits behind upstream, and a test merge had 20 conflicted files.

| Task | Surface | Work | Proof |
|---|---|---|---|
| A1 | Tracked | List each fork addition that upstream now supplies. | A table with keep, remove, or adapt for each addition |
| A2 | Tracked | Merge upstream into a branch, and resolve the conflicts with the table from A1. | The required checks pass, and the fork table is correct |
| A3 | Private | Update all homes with the guarded update procedure. | Each home shows the same commit, and no task is lost |

## B. Personal Scrum Master and context store

| Task | Surface | Needs | Work | Proof |
|---|---|---|---|---|
| B2 | Private | - | Create the private store repository with both tenant folders. | A check of all notes passes, and Obsidian opens the folder |
| B3 | Private | B2 | Change the assistant lead into the personal Scrum Master with a new charter. Remove its access to work mail and work messages. | One real request becomes an item and returns with a result. The session cannot read work mail. |
| B6 | Tracked | - | Add checked claims to `bin/fm-context.sh`: `add`, `brief`, `get`, and the level. [`knowledge-base.md`](knowledge-base.md#build-tasks) owns the design and the files of B6 to B12. | Each refusal leaves the store unchanged, and each row of the level table is correct |
| B7 | Tracked | B6 | Refuse similar claims, and add `find`. | The invented pairs give no more errors than the design states |
| B9 | Tracked | B7 | Add `import` with the mapping of subject names. | The report adds up to the lines of the list, and a second run makes no commit |
| B8 | Tracked | B9 | Add `confirm`, `contradict`, and `replace`. | No output shows a replaced value as current |
| B11 | Tracked | B8 | Add `review`. | One planted case for each line type is listed |
| B10 | Tracked | B9 | Add `move` for the present facts and decisions. | The counts before and after agree for each form of a note |
| B12 | Tracked | B8 | Tell the Scrum Masters and the leads in their charter templates how to use the claims. | A new home from each template has the text |
| B4 | Private | B3, B8, B9 | Move the personal context into keyed notes. | Ten selected facts are found by key, and each has a source |
| B5 | Private | B3 | Start the daily and weekly recurring tasks. | Five daily digests in sequence arrive on time |

## C. New leads and old leads

| Task | Surface | Needs | Work | Proof |
|---|---|---|---|---|
| C1 | Tracked | B3 | Prove the work chain from a Scrum Master to a lead. Use the preferred mechanism first. | One item goes down and returns after a restart of each agent in the chain |
| C2 | Tracked | C1 | Add charter templates for the Scrum Master and the three leads. | A new home starts from each template, and its checks pass |
| C3 | Private | C2, D2 | Start the technical, product, and systems leads, and use them for the personal tenant. | Each lead completes one real task |
| C4 | Tracked | - | Give a Scrum Master or worker session only the credentials and the store folder of its tenant. | A real worker session fails to read the store folder and each credential of the other tenant |
| C5 | Private | C2, C4, D2 | The user logs in to the work account. Start the professional Scrum Master with that account. | The task record shows the work account, and a test message is sent only after approval |
| C6 | Private | C5, B8, B9 | Move the work context into keyed notes. | Each open item of the old leads has one key and one owner |
| C7 | Private | C3, C6 | Use the same three leads for the work tenant. | Each lead completes one real work task |
| C8 | Private | C7 | Copy the reports, learnings, complete backlog, and open decisions of each old lead to their new location. | A comparison of the lists before and after shows no missing entry |
| C9 | Private | C8 | Close each old lead after the user approves it. | The guarded retirement passes, and the comparison from C8 is still correct |

The current retirement guard examines active tasks and open replies.
It does not prove that reports, learnings, and queued work have a new location, so C8 is mandatory.

C5 also needs the consent of the administrators for the office connector.
C3 and the personal test path do not wait for that consent.

## D. Worker types, hooks, and start check

| Task | Surface | Needs | Work | Proof |
|---|---|---|---|---|
| D1 | Tracked | A2 | Measure memory, processor, and disk on each machine, and refuse starts at the warning level. Add `resource-guard`. | A test with controlled memory use causes a refusal. A lost measurement also causes a refusal. |
| D2 | Tracked | D1 | Add the early stop, and give the permanent agents a protected allowance. | A test worker stops with all its files unchanged, and the permanent agents continue at the total limit |
| D3 | Tracked | C1, only for K5 to K9 | Add the contract schema, the message script, and `contract-check`. [`worker-contract.md`](worker-contract.md) owns the design and the split. | A worker cannot stop without a valid message |
| D4 | Tracked | D3 | Add type folders and a start that loads only the selected skills, tools, and hooks. [`worker-types.md`](worker-types.md) owns the design and the split. | A real session shows only the permitted skills and refuses a forbidden write |
| D5 | Tracked | D4 | Add `skill-gate`, and use it for Ponytail and `product-design`. | A real session is refused before the skill opens and at the end without a review |
| D6 | Private | D5 | Compare decks that are made with and without a private presentation skill. Closed on 2026-12-23: the skill is not installed. | The user selected the deck without the skill in two blind comparisons |
| D7 | Tracked | D6 | Add `slide-check` and the images-only review. [`slide-check.md`](slide-check.md) owns the design and the split, and [`0011`](../decisions/0011-slide-check.md) owns the reasons. | The check finds each defect in a prepared deck |
| D8 | Tracked | D1, D4 | Add the start check for tenant, login, tools, memory search, and capacity. [`start-check.md`](start-check.md) owns the design and the split, and [`0008`](../decisions/0008-start-check.md) owns the reasons. | One test for each refusal, and one permitted start |
| D9 | Tracked | D8 | Start one worker on another machine, with the ordered list. | The same task runs on two machines, and the record gives the reason for each choice |
| D10 | Tracked | D4 | Add the reviewer type and `proof-check`. [`proof-check.md`](proof-check.md) owns the design and the split. | A review without evidence is refused, and a prepared defect is found by a run |
| D11 | Tracked | D10 | Add type, tenant, item, effort, machine, account, tokens, and result to the event record. Each finished task saves one short lesson with a link to its evidence, or states that there is none. A lesson never changes a rule by itself; a rule changes only through a PR. [`event-record.md`](event-record.md) owns the design and the split. | One completed task has all fields |
| D12 | Tracked | D4 | Add `commit-check`, `named-host`, and `card-shape`. [`named-host-and-card-shape.md`](named-host-and-card-shape.md) owns the design of the last two. | One test for each refusal, and one permitted case |
| D13 | Tracked | C2, D11 | Add the uptime signal and the daily KPI note. [`uptime-signal.md`](uptime-signal.md) owns the design and the split. | A stopped permanent agent shows as down in two minutes, and the note has all available KPIs |

### Rules that change after the proofs

These changes are not part of the PR that adds this plan.

| Task | Surface | Needs | Work | Proof |
|---|---|---|---|---|
| D14 | Tracked | D5, D10, D12 | Remove no-mistakes as the default delivery path from `AGENTS.md`, the scripts, and the brief additions. The new default is `direct-PR` with `commit-check`, a security scan, and reviewer proof. [`delivery-path.md`](delivery-path.md) owns the design and the split, and [`../decisions/0010-delivery-path.md`](../decisions/0010-delivery-path.md) owns the reasons. | An unregistered project gets `direct-PR`, and existing runs are complete |
| D15 | Private | D14 | Change the delivery setting of each registered project. | The registry has no project with the old path |
| D16 | Tracked | C6 | Replace "no card, no work" with "no item, no work" in `AGENTS.md` and `bin/fm-spawn.sh`. [`item-rule.md`](item-rule.md) owns the design and the split. | A start without an item is refused, and a start without a card is permitted |
| D17 | Private | D16 | The user approves the related changes in the private user rules. | The private rules and the tracked rules agree |

## E. Quality review surface

| Task | Surface | Needs | Work | Proof |
|---|---|---|---|---|
| E1 | Tracked | D4, D11 | Add a read-only inventory of skills, hooks, and rules. | The inventory agrees with the files, and it finds duplicates and unused skills |
| E2 | Tracked | E1 | Add the use count for each type and the date of the last quality review. | The count agrees with ten manually examined sessions |
| E3 | Private | E2 | Do the first review with the user. A rule or a skill whose value is in doubt is kept only when the same task gives a better result with it than without it (small number of real, finished tasks; safety rules are not removed). | Each entry has a decision: keep, improve, force, or remove |

E1 gives a text report first.
Task F gives it a panel in Herdr.

## F. Herdr design and end-to-end test

This part is the first complete test of the new process.
The personal Scrum Master owns the item, the product lead owns the design, and the technical lead owns the build.

| Task | Surface | Needs | Work | Proof |
|---|---|---|---|---|
| F1 | Private | C3, D5 | List the current panels, their real data, their states, and the ideas that were not completed. | The user confirms the list |
| F2 | Private | F1 | Design the spaces, tabs, Work, Decisions, Health, and Quality views in the current Herdr visual identity. | The user approves rendered images at computer and phone widths |
| F3 | Private | F2, D10, D13, E2 | Build the approved views in small worker tasks. | The reviewer uses each view with real data and gives screenshots |
| F4 | Private | F3 | Test the phone application with the permanent agents. | The user answers one decision and reads one result on the phone |
| F5 | Private | F3 | Compare the complete run with the KPIs. | One note gives time, tokens, reviews, corrections, early stops, and skills used |

The Herdr application configuration is outside this repository.
Move a part of it to this repository only when it contains no private data and other homes can use it.

## Move the permanent agents

This work starts after D9 and one week of stable workers on the selected machine.

| Task | Surface | Work | Proof |
|---|---|---|---|
| G1 | Tracked | Remove fixed home paths from the generated records. | A copied home starts below a different path. [`home-paths.md`](home-paths.md) has the parts and the proof. |
| G2 | Tracked | Add `sync`, `update`, `move`, and `copy`. | A move and a return lose no item, message, or task. [`home-move.md`](home-move.md) owns the design and the limits. |
| G3 | Private | Move the permanent agents after the approval of the user. | The user continues the same conversation from another machine |

## Actions that only the user can do

- Log in to the work model account and the office connector.
- Ask the administrators for consent.
- Log in to the forge on each permitted machine.
- Give two or three presentations as the style reference.
- Approve the retirement of each old lead.
- Approve the Herdr design.
