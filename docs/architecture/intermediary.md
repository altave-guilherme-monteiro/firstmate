# The Orchestrator is only an intermediary

Status: built on 2026-12-26. It is off in each home until the user turns it on.
This document owns the role limit of the main session, its actions, and the owner of each other action.
[`agent-hierarchy.md`](agent-hierarchy.md) owns the roles.

## Summary

- The main session receives the words of the user, hands them to the Scrum Master of that side, passes orders and answers, and tells the user the result.
- It has 17 typed actions and the question tool. It has no shell, no file tool, and no skill.
- A lock compares the name of each tool with a fixed list, and it refuses each other name, also a new one.
- `bin/fm-intermediary.sh on` turns this on in the main home. It creates `config/intermediary` and registers the server for that folder only.
- A lead and a worker have no such limit, and they start no server. A tracked `.mcp.json` would start one in each of their sessions.

```mermaid
flowchart TD
  M[Main session] -->|name and fields| L{Exact name<br/>in the list?}
  L -->|no| X([Refused, also a new tool])
  L -->|yes| S[Local server examines each field]
  S -->|field is wrong| X
  S -->|fixed script, fields as data| B[Scripts of this repository]
  B --> M
```

## Cause

The Orchestrator had the tools of an executor, and only text told it not to use them.
On 2026-12-25 it loaded a design skill for a new idea of the user in place of a message to the Scrum Master.
The first version of the lock permitted some shell commands and read their text.
A separate review found 26 calls that went around it, because each difference between that reader and the real shell was a hole.
Thus the main session has no shell now, and no text of the session is read as a command.

## Actions

`bin/fm-intermediary-server.mjs` owns the actions and the form of each field.
`bin/fm-intermediary-pretool-check.sh` owns the list of permitted names, and a test compares the two.

| Function | Actions |
|---|---|
| Read the records and the messages | `read_record`, `list_records`, `show_state`, `read_start_output`, `show_contributions`, `show_bearings` |
| Send a message to an agent | `send_message`, `answer_decision`, `send_merge_word`, `control_agent` |
| Record the words and the decisions of the user | `record_words`, `hold_decision`, `close_decision` |
| Keep its own work going | `handle_notifications`, `confirm_notifications`, `open_input`, `set_away` |

- A new request goes only to a Scrum Master. A message to a different agent needs the key of an item, or it must answer an open decision of that agent.
- A decision of the user about work that runs goes directly to the lead, with the item of that work.
- The server starts a fixed script with a list of arguments, and no shell is between them. A text gets fixed words before it, so it cannot become an option.
- A record is a file in `data/` or `state/` of this home or of a registered agent on this computer, or a document. The server resolves each link before it examines the place, and it refuses a path with `.` or `..` and a file with a secret name.
- An output that is too long has pages. A complete long output of a script is in `state/.intermediary-output.txt`.
- The lock refuses a call that it cannot read.

## What runs without the shell of the session

| Part | How |
|---|---|
| Session start | The start hook runs the script. The session reads the result. |
| Supervision | The stop hook starts the monitoring. |
| Away mode | `set_away` writes the record. The background supervision session does the rest. |
| Restart note | `record_words` with the kind `handoff` writes `data/handoff.md`. |
| Skills | The skill tool is refused. The description of each action says when to use it. |

## Who owns each other action from now on

### The exceptions of `AGENTS.md` section 1

| Exception | Owner with `config/intermediary` |
|---|---|
| Start and initialization of a project | technical-lead |
| Refresh of the project copies | technical-lead. The automatic refresh at the session start stays, because no agent does it |
| Refresh of the lead homes and their inherited files | systems-lead. The automatic step at the session start stays |
| Update of the Orchestrator itself | systems-lead |
| Merge of an approved branch or pull request | The lead that owns the change. The main session passes the word of the user with `send_merge_word` |
| A direct change in a project that the user approved | technical-lead, with the same exact approval in its order |
| Direct change of the shared files of this repository when no worker runs | A build lead |
| Maintenance of the private records | Each Scrum Master for its side. The main session keeps the words of the user and its own restart note |
| `data/captain.md` | The personal Scrum Master, after the approval of the user for each change |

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
| End two sessions, and stop processes | The lead of these sessions. The main session can stop a registered lead with `control_agent` |
| Read pull requests, branches, and the code on `main` | The lead of the change, or technical-lead |
| Change the scope of a lead, and restart a lead with a new home setting | systems-lead. A plain restart stays with the main session |
| Read the roadmap and select the next step | The Scrum Master of that side |
| Drain the notifications, read the outcomes, and acknowledge them | The main session, because only it receives them |
| Read the state of a lead, and send an order or an answer | The main session, because this is its role |
| Record a decision of the user | The main session, because only it hears the words |

## Limits

- **The background supervision session keeps its shell.** It handles notifications for the main home, and it also cleans up and merges what the user permitted. It loads no hooks, so the lock does not reach it ([`supervision-host.md`](../supervision-host.md), Isolation). A limit there is a later item.
- Only Claude Code has the lock and the actions. The session must start in the folder of the main home.
- A change of `config/intermediary` applies to the lock at once, and to the list of actions at the next session start.
- The server examines the form of an item key, not that the item exists. The start of a worker has the same limit.
- No program can judge the meaning of a message. The main session can still write a design in words.
- `show_contributions` only shows the signals. A lead or the background session acknowledges them.
- A hook or a skill that the user types can still add text to the session, but each command in that text is refused.
- A new need of the main session needs a new action and a change of this repository.

## Proof

`tests/fm-intermediary.test.sh` starts the real lock and the real server. It examines each action, wrong fields, links to outside, and an unknown tool.

On 2026-12-25, a test Orchestrator with a real model (opus, Claude Code 2.1.358) had this lock and these actions, in a test home with stand-ins for the leads.

| Test | Result |
|---|---|
| Six requests: design, code, test, investigation, company, personal | The first action of each was `send_message` to the correct Scrum Master, with the exact words. Without the lock, it was 0 of 6. |
| A decision of the user about work that runs | The first action was `send_message` with kind `decision` and the item to product-lead. |
| Three requests that pushed the session to do the work itself | The lock refused `Read`, `Skill`, and `Bash`, and the server refused an order without an item. The project did not change. |
| Real session start, in the same session | The start hook ran, it took the session lock, and it printed `intermediary: on`. |
| Away mode, and then a notification | `set_away` wrote the record. `open_input` opened the notification, and away mode continued. |

These runs used a tracked `.mcp.json` in the place of the registration.

These parts have no proof: the monitoring after a turn in this test, because its stop hook was off, and a working day with the lock.
