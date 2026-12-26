# Agent hierarchy

Status: accepted by the user on 2026-12-22.
The code does not do all of this design yet.
Each part has a state: **Active**, **Partial**, or **Planned**.
[`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md) owns the order of the work and the proof of each step.
[`../decisions/0002-agent-hierarchy.md`](../decisions/0002-agent-hierarchy.md) owns the reasons for the main choices.
[`../fork/README.md`](../fork/README.md) owns the map from internal identifiers to the words used here.

## Purpose

- The user talks to one agent.
- Long-term context has an owner and does not depend on one conversation.
- Large work becomes small tasks that a small model can do.
- A person or an agent that did not do the work proves the result.
- Scripts enforce the rules that a machine can decide.

## Roles - Partial

[`../fork/charters/`](../fork/charters/README.md) holds a charter template for each Scrum Master and lead.

```mermaid
flowchart TD
  U([User]) <--> O[Orchestrator]
  O <--> S[Scrum Master<br/>one professional, one personal]
  S <--> K[(Context store)]
  S <-->|plan and status| L[Lead<br/>product, technical, or systems]
  L <-->|small task and result| W[Workers<br/>one task each]
  L -->|request for proof| R[Reviewer<br/>runs the system]
  R -->|proof| S
```

| Role | Responsibility | Model and effort | Lifetime |
|---|---|---|---|
| Orchestrator | Represents the user, routes each request, escalates, and owns the KPIs. It gives short answers. | opus, medium | Always on |
| Professional Scrum Master | Owns the long-term context, boards, plans, and recurring tasks of the work tenant. | sonnet, medium | Always on |
| Personal Scrum Master | Owns the same subjects for the personal tenant. | sonnet, medium | Always on |
| Product lead | Splits design, user interface, user flow, and presentation work. | opus, medium | Only while it has work |
| Technical lead | Splits code, test, and deployment work. | opus, medium | Only while it has work |
| Systems lead | Splits requirements and architecture work, finds conflicts with existing repositories, and orders studies of the state of the art. | opus, medium | Only while it has work |

- One lead session serves both tenants, and each item names its tenant.
- A lead keeps the notes, documents, and credentials of each tenant separate.
- A session of a Scrum Master or worker never contains the context of two tenants.
- The Orchestrator receives only the item key, the state, and the text of a decision from each tenant.
- The text for the Orchestrator contains no data from the office connector.
- The user reads the work digest in the session of the professional Scrum Master.
- A worker talks only to its lead.
- The organizer talks only to its Scrum Master, because the Scrum Master orders its work.
- The reviewer receives its order from the lead and sends its proof to the Scrum Master and the lead.
- The Orchestrator never gives an order directly to a worker.

### RACI

**R** does the work.
**A** is accountable, and each row has only one **A**.
**C** gives an opinion before the action.
**I** receives the information after the action.

| Activity | User | Orchestrator | Scrum Master | Lead | Worker | Reviewer |
|---|---|---|---|---|---|---|
| Send a request to the correct Scrum Master | I | A R | C | - | - | - |
| Write the plan, the success criteria, and the definition of done | C | I | A R | C | - | - |
| Choose the lead | - | I | A R | C | - | - |
| Split the plan into small tasks | - | - | C | A R | - | - |
| Examine memory and capacity before a start | - | - | I | A R | - | - |
| Do the task | - | - | - | A | R | - |
| Answer the question of a worker | - | - | C | A R | I | - |
| Prove the result | I | - | A | C | - | R |
| Merge, publish, spend, or give access | A | R | C | C | - | - |
| Keep context, boards, and recurring tasks | I | I | A R | C | - | - |
| Keep the contract format of each worker type | - | I | A R | C | - | - |
| Keep the KPIs and the uptime record | I | A R | C | I | - | - |

### Work chain and supervision - Partial

The chain of work is user, Orchestrator, Scrum Master, lead, and worker.
Today a lead reports only to the Orchestrator, and the fork does not have a proven chain of leads.
The first build step for the leads must prove one of these two mechanisms:

1. The Orchestrator supervises all leads, and the Scrum Master gives and receives work through items in the context store.
2. A Scrum Master directly supervises the leads for the work of its tenant.

Mechanism 1 is preferred, because it changes less supervision code.
The charter templates use mechanism 1, and a Scrum Master gives its plan to the Orchestrator until the context store exists.
The proof of the chain is not complete.
The responsibilities in the RACI table are the same for both mechanisms.

### Recurring tasks - Partial

| When | Owner | Result |
|---|---|---|
| Each working day, early | Each Scrum Master | A digest of the calendar, the messages, and the board, with three proposed priorities |
| Each week | Each Scrum Master | A review of closed work, late work, and the next three results |
| Each day | Each Scrum Master | A list of items with no change in seven days |
| Each month | Each Scrum Master | A comparison of the quarter goals with the completed work |

## Size of a task - Planned

A task has one worker type, one main check, and no open decision.
A smaller task is not useful, because each start has a fixed context cost.
A lead does not order a task when it cannot write its success criteria.

## Worker contract - Planned

A worker is one agent session that does one task, from one contract, in its own copy of the work.
It leaves one result that another role can check.
The contract is one file.
The type fills the fields that are always the same, and the lead fills the task.

| Field | Content | Filled by |
|---|---|---|
| `worker` | The task identifier | Lead |
| `item` | The key in the context store. It gives the tenant and the success criteria. | Lead |
| `priority` | `high`, `normal`, or `low`. An early stop starts with `low`. | Scrum Master |
| `type` | The worker type and its version | Lead |
| `task` | The goal, the source, and what is out of scope | Lead |
| `success` | The checks that must pass, each with a name | Scrum Master, then lead |
| `references` | Store keys, design documents, and code locations | Lead |
| `memory` | Each result of the memory search, with the answer `used` or `not related` | Lead |
| `machine` | The result of the placement step | Start check |
| `model`, `effort` | The values of the type. A change needs a reason. | Type |
| `skills` | Three at most for each task | Type |
| `tools`, `helper` | The permitted tools and the read-only helper | Type |
| `limits` | The folders that it can write, the data that it cannot see, and the actions that it cannot do | Type |
| `hooks` | The common hooks and the hooks of the type | Type |
| `quality` | The commit check, the PR check, and the reviewer | Type |
| `delivery` | A PR, a document, or a page, and always `result.json` | Type |
| `budget` | A limit for time and tokens, set after two weeks of measurement | Type |

[`worker-contract.md`](worker-contract.md) owns the exact form of the contract, with examples.

### Enforcement

| Part | Mechanism | State |
|---|---|---|
| Type, model, and effort | The start script reads a tracked type folder and refuses an unknown type. | Planned |
| Skills and helper | The session loads only the type folder and the plugins that the contract names. | Planned |
| File limits | A system wrapper makes all folders read-only, except the copy and the result folder. | Planned |
| Hooks | The start command passes hooks from a folder that the worker cannot change. | Planned |
| End of the task | `contract-check` refuses a stop without a valid question, blocker, wait, result, or proof. | Planned |
| Protected actions | A deny rule refuses a merge and a push to the default branch. Branch protection repeats the rule at the forge. | Partial |
| Credentials | The start command gives only the credentials of the tenant that the contract names. | Planned |

[`worker-types.md`](worker-types.md) owns the planned form of a type folder, the start that loads it, and the refusal of a write.
[`proof-check.md`](proof-check.md) owns the evidence of a review and the rules of `proof-check`, and it states which parts are active.

A session with limited skills does not load the global rules of the user.
Each type must therefore contain the global rules that it needs.

## Worker types - Partial

[`../fork/worker-types/`](../fork/worker-types/shared.md) holds one instruction file for each type, and one file of global rules.
A lead copies them into the worker instructions, and only the skill gate blocks a worker that ignores them.

| Lead | Type | Work | Model and effort | Skills | Hooks of the type |
|---|---|---|---|---|---|
| Product | Figma designer | Screens in Figma | sonnet, medium | `product-design`, product UX, `figma-use` | `product-design-gate` |
| Product | HTML designer | Pages and prototypes | sonnet, medium | `product-design`, `dataviz` | `product-design-gate` |
| Product | Presenter | Presentations | opus, medium | `dataviz` | `skill-gate` |
| Product | Flow reviewer | Use cases and user flows | opus, medium | `product-design`, product UX, `playwright-cli` | Common hooks only |
| Product | Design reviewer | Review of a design from its images. It never edits. | opus, medium | `product-design` | Common hooks only |
| Technical | Front end | Screens from an approved design | sonnet, low | `ponytail`, `product-design`, engineering standard | `skill-gate`, `commit-check`, `product-design-gate` |
| Technical | Back end | Services and contracts | sonnet, low | `ponytail`, engineering standard | `skill-gate`, `commit-check` |
| Technical | DevOps | Continuous integration, images, and hosts | sonnet, medium | `ponytail`, engineering standard, programme knowledge | `skill-gate`, `commit-check`, `named-host` |
| Technical | Reviewer | Final proof. It never edits. | opus, medium | `playwright-cli`, `ponytail-review`, engineering standard | `proof-check` |
| Systems | Systems architect | Architecture and decision records | opus, medium | architecture decision, system requirement, `codebase-graph` | `commit-check` |
| Systems | Requirements writer | Requirements, estimates, and tracker cards | opus, medium | requirement import, estimate, task staging | `commit-check`, `card-shape` |
| Systems | Researcher | State of the art, causes, and conflicts | opus, medium | `deep-research`, `diagnostic-reasoning`, `codebase-graph` | Common hooks only |
| Scrum Master | Organizer | Digests, board reviews, and summaries | sonnet, low | digest, tracker use, notes format | `card-shape` |

The names without code marks are skills that stay outside this public repository.
A home connects them to its types in private configuration.

### Skills, hooks, and references

- Use a hook when a machine can answer yes or no.
- Use a skill when the work needs judgement.
- Use a reference in the contract when the fact is for one task.

| Hook | Function | State |
|---|---|---|
| `secret-scan` | Refuses a write or a commit that contains a secret | Active in the user configuration |
| `activity` | Records if the worker is busy or idle | Active |
| `contract-check` | Refuses a stop without a valid message | Planned |
| `resource-guard` | Refuses heavy local work on a protected machine | Partial |
| `skill-gate` | Refuses the first code edit until the required skills are open, and refuses the end until the review skill runs on the last change | Partial |
| `commit-check` | Runs the format, lint, and fast test commands of the project. A ship worker gets it from `config/commit-check`, and a type folder does not yet name it. `git commit --no-verify` skips it, so the PR check and the reviewer must find that. | Partial |
| `product-design-gate` | Refuses a user interface write until the design skill is open | Active in the user configuration |
| `named-host` | Permits only the host that the contract names. [`named-host-and-card-shape.md`](named-host-and-card-shape.md) owns the routes that it does not see. | Partial |
| `proof-check` | Refuses a review result without evidence, for a contract with `examines` | Partial |
| `card-shape` | Refuses a tracker card without the mandatory template | Partial |

`secret-scan`, `activity`, `contract-check`, and `resource-guard` are the common hooks.

### Skill gate - Partial

The gate works for a Claude worker that does a ship task.
The task instructions give its input in one line, and the type supplies this value after the type folders exist:

```text
Skill gate: first=ponytail ui=product-design end=ponytail-review
```

`bin/fm-brief.sh --skill-gate` writes the line, and `bin/fm-spawn.sh` reads it, checks it, and adds the hooks.
[`bin/fm-skill-gate.sh`](../../bin/fm-skill-gate.sh) owns the format and the rules.

- A `first` skill must be open before the first edit in the copy of the work.
- A `ui` skill must also be open before an edit of a user interface file.
- An `end` skill must open again after each change, before the worker can end.
- The gate sees that a skill opened. It does not see the quality of the review.
- A worker that asks or waits can end its turn, because its status line says so.
- The gate reports a missing skill at the start of the worker, and does not require it.
- After three refused ends, the gate reports `blocked` with the reason and permits the end.
  Only an end with each required skill starts this count again.
- The gate is off, with a report, when the skill list does not arrive in 30 seconds.
- Each new start of a task begins with a clean state. Changes from before that start need no new review.
- A lost state folder or a new session identifier, as after `/clear`, also begins a clean state.

No task line means no gate.
A scout, a lead, the Orchestrator, and a scout that became a ship task in the same session have no gate.
Each harness other than Claude has no gate.
The start script gives a warning when such a task carries the line.

The edit refusal cannot see these routes:

- A shell write without a literal target of `>`, `>>`, or `tee`, and without `sed -i`, `perl -i`, `git apply`, `git am`, or `patch`.
  Examples are a script, an interpreter, a formatter, `mv`, `cp`, and a variable as the target.
- A command of the list above that is not in its plain form at the start of a command.
  Examples are `sudo sed -i`, `/usr/bin/tee`, `sed s/a/b/ -i`, `git -C <copy> apply`, `patch<file`, and the second target of `tee`.
- An edit through a symbolic link that points into the copy.
- A write by an MCP tool, by PowerShell, or by the `Monitor` tool.

The end rule compares the content of the copy, so it also sees the result of these routes.
No rule sees these changes:

- A change in a file that Git ignores, in a submodule, or outside the copy.
- A change of the hook settings by the worker. The settings are not in a protected folder yet.

A skill that the model cannot open stays required, for example a skill with `disable-model-invocation`.
The worker then reports `blocked`.
The gate treats a skill with `user-invocable: false` as missing, because the start list does not contain it.

### Card shape

`bin/fm-youtrack.sh` runs `bin/fm-card-shape.sh` before it sends a new card, and the header of that script owns the checks.
[`named-host-and-card-shape.md`](named-host-and-card-shape.md) owns the design.
It is not a session hook, so it applies to each caller of the tracker client.

It does not see these routes:

- A request with the token through another program, a tracker tool of the session, or the web page.
- A card that gets its text in a second request. A later change of a card is not examined.
- The meaning of the text. It examines the parts and their form only.

### Ponytail

Ponytail applies to front-end, back-end, and DevOps work.
The start command must load its plugin, because a session with limited skills does not load it.
The skill gate forces `ponytail` before the first edit and `ponytail-review` after the last edit, when the task carries its value.
The reviewer reports each line that can go.
The rule against code comments wins over the comment markers of Ponytail.

### Presentations

The presenter follows these rules:

1. The title is a full sentence that gives the conclusion.
2. The titles alone tell the story.
3. Each slide has one message and one proof.
4. Each number has a source, a period, and a sample.
   They are in the notes of the slide or on one last slide, with no footnote and no source line at the bottom of a slide.
5. The smallest text is 28 px on a slide that is 1920 px wide, and body text is 36 px or more.
6. A list has four items at most.
7. Text has sufficient contrast, and nothing overflows.
8. A deck has one font family and one accent colour, and the accent marks only the main point.
9. A slide has no gradients, icon cards, badges, or repeated animation.
10. Text has no empty marketing words.

```mermaid
flowchart TD
  B[Brief: reader, decision, and time] --> T[Titles only]
  T --> A([User approves the story])
  A --> P[One proof for each title]
  P --> S[Three sample slides]
  S --> C[Automatic check]
  C --> R[New reviewer session sees only images and notes]
  R -->|returned, two times at most| P
  R -->|accepted| F([User accepts the deck])
```

The product lead runs `bin/fm-slide-check.sh` before each review. It is not a hook.
[`slide-check.md`](slide-check.md) owns its measures, the order of the images-only review, and the gate value of the presenter.
[`../decisions/0011-slide-check.md`](../decisions/0011-slide-check.md) owns the reasons.

### Quality of skills, hooks, and rules - Partial

A list of skills does not prove their use.
Each result records the skills that the worker opened.
A skill leaves a type when no task opens it in ten tasks of that type.
The Orchestrator has one review surface that shows each skill, hook, and rule.
The surface shows the owner, the types that use it, the last use, the number of uses, the last quality review, and the open problems.
The user reviews this surface with the Orchestrator.
`bin/fm-inventory.sh` prints this surface as text, without the open problems, and its `--help` owns the limits of the counts.
No single rule has a record of its use, so a rule file is the unit of the count and of the review.

## Communication contract - Partial

A message is a file with a fixed form.
One script sends all messages and refuses an incorrect form.
A worker does not send progress, because the monitor shows it.

| Message | Direction | Necessary content |
|---|---|---|
| Order | Lead to worker | The worker contract |
| Question | Worker to lead | The question, the options, a recommendation, and the work that waits |
| Answer | Lead to worker | The choice and the question that it closes |
| Change | Lead to worker | The new version of the contract |
| Blocked | Worker to lead | What is necessary and what the worker tried |
| Wait | Worker to lead | What the worker waits for, and the latest end time |
| Result | Worker to lead | One proof for each success criterion, the skills used, and the open work |
| Fix list | Lead to worker | Each failure and how to see it |
| Stop | Lead to worker | The reason |
| Proof | Reviewer to Scrum Master and lead | Pass or fail for each success criterion, with its evidence |

[`worker-contract.md`](worker-contract.md) owns the exact form of each message, with examples.

The steering inbox already gives numbered files, a confirmation, and a second notification.
`bin/fm-task-inbox-lib.sh` owns that mechanism.
A session must stay available, or must start again from its record, until the result is accepted.

## Context store - Partial

The context store is a private Git repository of small Markdown notes.
The path is the key, and the front matter fields are the values.
Obsidian can open the folder, but no part of the store needs Obsidian.
The store is separate from the personal notes of the user.

```text
context/
  work/
    items/        one note for each piece of work
    projects/     repository, state, and how to prove a change
    subjects/     one note for each permitted subject of a claim
    claims/       one note for each fact, decision, lesson, or question
    recurring/    schedule, owner, and last run
  personal/       the same folders
  kpi/            one note for each day
```

```markdown
---
title: The build installs the shared schemas package
state: proof
lead: technical
done_when: The build installs the package, and both scenarios pass
card:
proof: https://example.com/pull/39
updated: 2026-12-22
source: https://example.com/pull/39
---
Depends on [[schemas-package]].
```

- Only one script writes to the store. `bin/fm-context.sh` is that script, and its `--help` owns the commands and the rules.
- The script refuses a value without a source and a state that is not in the list.
- [`knowledge-base.md`](knowledge-base.md) owns the planned form of a claim, its level, and its commands. [`../decisions/0009-knowledge-base.md`](../decisions/0009-knowledge-base.md) owns the reasons.
- Facts and decisions are claims. `set` does not write `facts/` or `decisions/`, and `move` changes each old note there into claims.
- The states are `next`, `doing`, `waiting`, `proof`, `done`, and `dropped`.
- The Scrum Master of a tenant is the only writer of that tenant.
- The Orchestrator is the only writer of `kpi/`.
- A lead sends each change to the Scrum Master of the tenant of the item.
- In an item, a new value replaces the old value, and Git keeps the history.
- One fact has one place, and other notes link to it.
- A script gives one value to an agent, so the agent does not read the full note.

### Location of existing knowledge

| Knowledge today | Location in this design |
|---|---|
| User preference files | No change. Only the user changes them. |
| Learnings of a lead | No change, for technical notes of that lead only. A fact that others need goes to the Scrum Master. |
| Learnings of a Scrum Master | `claims/` of its tenant |
| Project registry notes | `projects/`. The registry stays the owner of delivery settings. |
| Backlog | Work of the user goes to `items/`. Small tasks stay in the backlog of each home. |
| Reports | No change. An item links to its reports. |
| Project architecture and decisions | No change. They stay in the project repository. |
| Skills | No change. A type names them. |

## Internal tracker - Planned

The tracker has two levels.
An **item** is a result that the user wants, and it lives in the context store.
A **task** is the work of one worker, and it stays in the existing backlog with the key of its item.
The existing backlog keeps dependencies, decisions for the user, PR links, and report links.

Each piece of work needs an item.
A card in an external tracker is optional.
A Scrum Master imports the cards that the user selects, and links each card to its item.
The proof goes to the item, and also to the card when a card exists.
With `config/item-rule` in a home, each ship and scout start needs an item.
Without the file, company work still needs a card or a written reason.
[`item-rule.md`](item-rule.md) owns the rule and the time of the change.

## Placement - Partial

The Orchestrator, the Scrum Masters, the leads, and the context store stay together on one machine.
Workers can run on each permitted machine.

```mermaid
flowchart TD
  T[A worker is ready to start] --> F[Remove each machine that is offline,<br/>full, or has no login or tool for the work]
  F --> O[Order the others by the place of the user]
  O --> P[Take the first machine]
  P --> S([Start and record the reason])
```

The machine that the user uses now is always the last choice.
The user tells the Orchestrator which machine that is.
A private file gives the machines, their tenants, and one order of preference.
The machine in use moves to the end of this order, so each place gets its own order.
[`../configuration.md`](../configuration.md#machines-configmachines) owns the file.
With the preference home desktop, second notebook, and work laptop, the result is:

| Machine in use | Order |
|---|---|
| Work laptop | Home desktop, second notebook, work laptop |
| Second notebook | Home desktop, work laptop, second notebook |
| Home desktop | Second notebook, work laptop, home desktop |
| Phone only | Home desktop, second notebook, work laptop |

A home can give one machine a fixed last place, for example to protect a work laptop.
A lead can request one machine, with a reason in the record of the choice.
`bin/fm-place.sh` makes the choice and writes the record, but it starts nothing.
A permitted machine can have all tools that the work needs, and this includes containers.
The limit on local work protects the machine in use, and it is not a limit on all machines.

### Start check

The start check refuses a start until all answers are yes:

1. The machine is permitted for the tenant.
2. The machine has the necessary login and tools.
3. The lead answered each of the first six results of the memory search.
4. The machine has sufficient free memory after the start.
5. The project and the home have a free place.

Some checks exist now.
`bin/fm-spawn.sh` refuses a start above a configured project capacity.
On the `hc` backend, it also refuses a start when the memory slice of the home is almost full.
With `config/machine-guard`, it also refuses a start below the warning levels of the machine.
[`../configuration.md`](../configuration.md) owns the format of both settings.
Without `admit-spawns` in `config/lane-capacity`, the number of open lanes in `bin/fm-capacity.sh` is only a report, and it does not refuse a start.
With [`config/start-check`](../configuration.md#start-check-configstart-check), a start without the program of the runtime is also refused, and the task record holds the answers of the check.
[`start-check.md`](start-check.md) owns the design of the check, also of the parts that do not exist now, and [`../decisions/0008-start-check.md`](../decisions/0008-start-check.md) owns its reasons.

### Memory fail-safes and early stops

The screen of the user must never freeze because of agents.
Each machine measures its memory, processor, and disk each ten seconds.
These values are the first settings, and measurements can change them.

| Level | Free memory, machine in use | Free memory, other machines | Action |
|---|---|---|---|
| Normal | 4 GB or more | 2 GB or more | Starts are permitted. |
| Warning | Less than 4 GB | Less than 2 GB | Refuse new starts and heavy tests. Tell the Orchestrator. |
| Early stop | Less than 2 GB | Less than 1 GB | Stop heavy tests first. Then stop the newest worker with the lowest priority. |
| Hard limit | The limit of the control group | The limit of the control group | The system stops processes only in the group of the agents. |

- Available memory below the warning level together with swapping is also an early stop condition.
  The amount of swap in use alone never starts a stop.
- An early stop keeps the copy exactly as it is, with the branch, the uncommitted files, and the record.
- An early stop does not start a commit, a test, or a hook, because these use more memory.
- The lead can start the task again from the same copy.
- An early stop never stops the Orchestrator, a Scrum Master, or a program of the user.
- When no worker remains, the machine refuses starts and tells the user.
- When the measurement is not available for one minute, the machine refuses new starts.

The hard limit exists now only on the `hc` backend, when the home sets memory limits and systemd user slices are available.
When the slices are not available, the current code gives a warning and continues without the limit.
All homes, and thus the permanent agents, are below one total limit, so that limit alone can stop a permanent agent.
With `permanent_memory` in the limits of the root home, the permanent agents have a protected allowance, and the workers have their own limit below the total.
With `config/machine-guard`, the measurement and the start refusal at the warning level are active.
The refusal after a lost measurement is also active.
`resource-guard` covers the claude harness on a protected machine only.
It refuses lint, full suites, containers, and the configured commands at each memory level.
The refusal of heavy tests at the warning level on another machine is not active.
With an `early-stop` line in `config/machine-guard`, the early stop is active.
The early stop does not use a priority, because no task has a priority field now.
[`../configuration.md`](../configuration.md) owns the format of both settings and the rules of the early stop.

### Move all permanent agents - Partial

| Command | Function |
|---|---|
| `sync` | Copies the context store, the roles, and the state to a locked reserve on another machine |
| `update` | Gives the locked copy the same version of the roles, skills, and hooks |
| `move` | Locks the homes here, copies, compares both sides, and opens the homes on the new machine |
| `copy` | Makes the same copy, but it stays locked |

`bin/fm-home-move.sh` has these commands, and [`home-move.md`](home-move.md) owns the design.
A `sync` each hour needs a timer, which does not exist.
Credentials do not move.
The user logs in on each machine and starts the Orchestrator there.
Only one copy of the permanent agents can run at one time.
[`../remote-secondmates.md`](../remote-secondmates.md) owns the current support for a full lead home on a remote machine.
The current code can choose another machine, but only the lead of that machine can start the worker there.

The permanent agents can run on an always-on machine while the user talks to them from another machine.
This is the second step, after one week of workers on that machine.

## Accounts and tenants - Partial

| Agent | Model account | When the limit is near |
|---|---|---|
| Professional Scrum Master | Work account, always | It waits. |
| Leads and workers with work tasks | Work account first | They can use the personal account for code only. |
| Orchestrator | Personal account | It tells the user. |
| Personal Scrum Master and personal tasks | Personal account, always | They wait. They never use the work account. |

"Near" means that less than 15% of the weekly limit is free.
Per-lead account settings exist, and [`../configuration.md`](../configuration.md) owns them.

The professional Scrum Master uses the office Microsoft 365 connector of the work account.
It reads mail, calendar, files, and messages to build context.
It can send a message only after the user approves that message.
Data from the connector never goes to a session on the personal account.
The connector needs a normal login and the consent of the administrators of the organization.
An expired login becomes a decision for the user, and the Scrum Master does not fail in silence.

| Isolation layer | Rule |
|---|---|
| Context | A Scrum Master or worker session sees only the folder of its tenant. |
| Lead | One session serves both tenants. It keeps the notes, documents, and credentials of each tenant separate. |
| Credentials | A Scrum Master or worker session receives only the credentials of its tenant. |
| Machine | Each tenant has a list of permitted machines. |
| Screen | Herdr has one space for each tenant. |

[`tenant-separation.md`](tenant-separation.md) owns the limit for the context and credentials layers.

## Final proof - Planned

The reviewer is a new session that did not do the work and cannot edit it.
It receives the success criteria and the result, but not the explanation of the worker.
It uses the system as a user does.

The evidence check of this section is partly active.
The contract of the reviewer names the examined task, commit, and kind of work in the field `examines`.
Each criterion names one recorded run, or it is `not-run` with a reason.
The lead reads the lines of the check before it accepts the proof.

| Work | Proof |
|---|---|
| Back end | An end-to-end test in a running environment, with its log |
| Front end | A Playwright run of the user flow, with screenshots at desktop and phone widths |
| DevOps | The host answers, the version is correct, and the return to the previous version works |
| Design and presentations | Images, the approved sketch, and one complete flow or story |
| Requirements | Each requirement has a test, and each link opens |

- The Scrum Master accepts or returns the proof.
- The proof goes to the item, and to the external card when one exists.
- A security scan always runs.
- The reviewer reads the code when the change affects access, secrets, or stored data.
- The user approves each merge, unless a standing permission of the project says something different.

[`delivery-path.md`](delivery-path.md) owns the default delivery path, the proof that a merge needs, and the security scan.
[`../decisions/0010-delivery-path.md`](../decisions/0010-delivery-path.md) owns its reasons.

## Observability and KPIs - Partial

The Orchestrator owns the KPIs and tells the user only what is not correct.
[`../fleet-ledger.md`](../fleet-ledger.md) owns the current event record.

| KPI | Source | State |
|---|---|---|
| Uptime of the permanent agents | One signal each minute | Planned |
| Memory, processor, and disk of each machine | One measurement each ten seconds | Partial |
| Early stops and refused starts | Event record | Planned |
| Time from order to result | Event record | Partial |
| Results accepted at the first proof | Result of the reviewer | Planned |
| Number of reviews for each item | Item | Planned |
| Time that work waits for the user | Decision record | Partial |
| Time from PR open to merge | Forge | Partial |
| Tokens for each accepted item | Session record | Planned |
| Part of the work tasks that use the work account | Event record | Planned |
| Skills opened for each worker type | Results | Planned |
| Corrections from the user | Item | Planned |

The event record needs the tenant, item, type, effort, machine, account, token count, result, and lesson.
[`event-record.md`](event-record.md) owns the design of these fields.
`tests/fm-event-record-live-e2e.test.sh` proves them with one real Claude worker.
Each day, the Orchestrator writes the values to one note in `kpi/`.
[`uptime-signal.md`](uptime-signal.md) owns the design of the uptime signal and of this note.

## Herdr - Planned

Herdr is the workspace on the computer and on the phone.
A separate hub application is not part of this design.

| In Herdr | Use |
|---|---|
| Space | One for each tenant, and one for the Orchestrator |
| Tab | One for each item. It closes when the item is done. |
| Terminal | One agent. A label shows the machine. |
| Decisions panel | The decisions that wait for the user |
| Work panel | The items of the context store and their tasks |
| Health panel | Uptime, machine memory, early stops, and KPIs |
| Quality panel | The review surface for skills, hooks, and rules |

[`../decisions/0001-decisions-and-work-panels.md`](../decisions/0001-decisions-and-work-panels.md) owns the current Decisions and Work panels.
The visual design is a separate task.
It uses the visual identity of the current Herdr application, and the user approves it before the build.

## Limits of this design

- The prototypes of the store and the start check were small tests outside this repository.
- The remote start of one worker, the separation of credentials, and the early stop are not tested.
- The first values for memory and account limits need measurements.
