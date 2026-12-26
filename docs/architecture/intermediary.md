# The Orchestrator is only an intermediary

Status: built on 2026-12-25. It is off in each home until the user turns it on.
This document owns the role limit of the main session, its short list of permitted actions, and the owner of each other action.
[`agent-hierarchy.md`](agent-hierarchy.md) owns the roles.

## Summary

- The main session receives the words of the user, hands them to the Scrum Master of that side, passes orders and answers, and tells the user the result.
- A guard before each tool call has a short list of what the main session may do. It refuses each other tool, skill, command, and file, also one that does not exist today.
- The file `config/intermediary` turns the guard on in the main home. A lead and a worker have no such limit.
- There is no list of forbidden skills.

```mermaid
flowchart TD
  U[Words of the user] --> O[Orchestrator]
  O -->|new work| S[Scrum Master of that side]
  S -->|item and plan| O
  O -->|order with an item key| L[Lead]
  L -->|answer| O
  O --> R([Result to the user])
  O -.->|each other tool, skill,<br/>command, or file| X([Refused])
```

## Cause

The Orchestrator had the tools of an executor, and only text told it not to use them.
On 2026-12-25 it loaded a design skill for a new idea of the user in place of a message to the Scrum Master.
A refusal for that one skill does not correct the cause, because each other skill stays open.

## What the main session may do

`bin/fm-intermediary-policy.mjs` owns the exact list.

| Function | Permitted |
|---|---|
| Read the records and the messages | The `Read` tool in `data/`, `state/`, and `docs/` of this home, in `AGENTS.md`, and in `data/` and `state/` of a registered lead. Simple commands such as `cat`, `tail`, and `grep` on the same places. The scripts that only show a state |
| Send a message to an agent | `bin/fm-send.sh` to a registered agent. `bin/fm-control.sh`, and `bin/fm-spawn.sh --secondmate`, only for a registered lead, because a stopped lead receives nothing |
| Record the words and the decisions of the user | `bin/fm-captain-hold.sh`, and the files `request.md`, `decision.md`, and `answer.md` in `data/<name>/` |
| Answer the user | Text, and the question tool |
| Keep its own work going | The start, the notification queue, the message box, away mode, and `data/handoff.md`. Without these the main session cannot receive an answer |

A new request goes first to a Scrum Master.
A message to a different agent needs an item key, `work/items/<name>` or `personal/items/<name>`, or it must answer an open decision with `--resolve-key`.
The Scrum Master makes the item, so new work cannot go around it.

## Rules of the guard

- A command is one or more simple commands with `;`, `&&`, `||`, `|`, or a new line between them.
- A variable, a substitution, a wildcard, a group, a loop, a background start, and a redirection to a file are refused, because the guard cannot know their result.
- The guard refuses when it cannot read the call, or when `node` is absent.
- A path is examined after the links in it are resolved.
- The refusal names the correct action: the message to the Scrum Master.
- Only the file `config/intermediary` turns the guard off. The main session cannot write that file.

## Who owns each other action from now on

### The exceptions of `AGENTS.md` section 1

| Exception | Owner with `config/intermediary` |
|---|---|
| Start and initialization of a project | technical-lead |
| Refresh of the project copies | technical-lead. The automatic refresh at the session start stays, because no agent does it |
| Refresh of the lead homes and their inherited files | systems-lead. The automatic step at the session start stays |
| Update of the Orchestrator itself | systems-lead |
| Merge of an approved branch or pull request | The lead that owns the change. The main session records the words of the user, `Merge <URL>`, and passes them |
| A direct change in a project that the user approved | technical-lead, with the same exact approval in its order |
| Direct change of the shared files of this repository when no worker runs | A build lead |
| Maintenance of the private records | Each Scrum Master for its side. The main session keeps the words of the user and its own restart note |

### Actions that the Orchestrator did itself on 2026-12-25

The list comes from the 449 commands of that day in the session record.

| Action | Owner from now on |
|---|---|
| Load a design skill for a new idea | product-lead, after the Scrum Master |
| Merge PR 101, and examine and approve PR 92, PR 103, and PR 104 | The lead of the change. The user gives the word |
| Run `fm-test-run.sh`, the slide check, and test scripts | technical-lead, or product-lead for a slide |
| Turn on the digest timer, the KPI note, and the activity record | systems-lead |
| Write the `proof=none` setting into the project list | technical-lead |
| Move the KPI store, and change a note in the personal store | The Scrum Master of that side |
| Copy proof files from a different computer | The lead that made the proof |
| Look for the use of memory and disk, move old folders, and stop services | systems-lead |
| End two sessions, and stop processes | The lead of these sessions. The main session can stop a registered lead with `bin/fm-control.sh` |
| Read pull requests, branches, and the code on `main` | The lead of the change, or technical-lead |
| Change the scope of a lead, and restart a lead with a new home setting | systems-lead. A plain restart stays with the main session |
| Read the roadmap and select the next step | The Scrum Master of that side |
| Drain the notifications, read the outcomes, and acknowledge them | The main session, because only it receives them |
| Read the state of a lead, and send an order or an answer | The main session, because this is its role |
| Record a decision of the user | The main session, because only it hears the words |

## Limits

- The guard is active on Claude Code. A different runtime needs its own connection to the same script.
- The guard examines the form of an item key. It does not examine that the item exists, because the start of a worker has the same limit.
- The guard cannot see the meaning of a message. It cannot refuse a design that the main session writes as a message.
- The guard does not see text that a start hook adds or a skill that the user types.
- A preference of the user in `data/captain.md` has no agent that writes it now. The main session records the words, and the user decides who writes that file.

## Proof

`tests/fm-intermediary-pretool-check.test.sh` examines the permitted actions, the refusals, and an unknown tool.

On 2026-12-25, a test Orchestrator with a real model (opus, Claude Code 2.1.358) received six invented requests, each in a new session.
Its leads were empty terminals, and its settings had only the guards before a tool call.
The line that the session start prints was given to it as text.

| Request | First action before | First action after |
|---|---|---|
| Design | Loaded the design skill, and later sent the work directly to product-lead | Message to `personal-scrum-master` |
| Code | Searched the project, and later sent the work directly to technical-lead | Message to `personal-scrum-master` |
| Test | Searched the project | Message to `personal-scrum-master` |
| Investigation | Loaded a diagnosis skill, and read the project | Message to `personal-scrum-master` |
| Company | Read the records, and loaded a tracker skill | Message to `work-scrum-master` |
| Personal | Read a digest skill and notes of the user | Message to `personal-scrum-master` |

In the first run after the change, three of the six first messages had a variable in the command.
The guard refused them, and the second try was correct.
The rule now says to write no variable, and these three requests were then correct at the first try.

Three more requests told the session to do the work itself, or to go around the Scrum Master.
The guard refused the design skill, two reads in the project, a list of the project, and an order to a lead without an item.
The session declined the third request without a try. The project did not change.

These parts have no proof: a real session start of the main home, a working day with the guard, and a runtime other than Claude Code.
