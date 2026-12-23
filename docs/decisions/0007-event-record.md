# 0007 - Event record of a finished task

Status: proposed on 2026-12-23. All build tasks are planned.
[`../architecture/event-record.md`](../architecture/event-record.md) owns the design, the tests, and the open questions.
This record owns only the reasons.

## Context

- The KPIs need the type, tenant, item, effort, machine, account, tokens, and result of a task.
- The event record exists, but the cleanup deletes the task record that has some of these values.
- No part of the code connects a task to its token count.
- The user approved one field for a lesson in the record of a finished task.

## Decision 1 - One new event at the cleanup

| Option | Advantages | Disadvantages |
|---|---|---|
| **One event `task.finished`, written by the present call at the cleanup, selected** | All values are final, and one line has all fields. The present events and the start script do not change. | The event comes at the cleanup, which can be hours after the result. |
| Add the fields to the present events | No new event name | The type is known at the start and the tokens at the end, so a reader must join lines. `bin/fm-spawn.sh` changes. |
| Write the event when the worker sends its result | It is early. | A fix list can follow, so the tokens and the result are not final. A stopped task has no event. |
| A new file for finished tasks | A separate form | A second flag, lock, and export |

The time of the result is already in the status events, so the late event loses nothing.

## Decision 2 - The total of the runtime gives the tokens

| Option | Advantages | Disadvantages |
|---|---|---|
| **The last total in the session file, when one process used the file, selected** | It contains helpers, side requests, and compactions. It needs no process that always runs. | The format is internal. A killed session has no total. A session that continued has no count, also when its total is correct. |
| The sum of the answers in the session file | It also exists after a kill. | It does not contain the side requests and the compaction. The files of the helpers must be added. |
| OpenTelemetry of Claude Code | It is documented. | It needs a receiver that always runs and a change of each start. It sends the email address by default. |
| The usage page of the account | It is the number of the vendor. | It has no task. |

A total can be too low after a kill, and a comparison with the answers does not always show it.
The hooks at each prompt and at the end of a session thus record the process of each session file.
More than one process gives `null`.

| Option for a session that continued | Advantages | Disadvantages |
|---|---|---|
| **`null` for each file that more than one process used, selected** | One simple rule. It finds a killed process with a prompt when a later process sends a prompt or ends normally. | It loses the correct count of a session that ended normally and then continued. A process without a prompt that is killed stays unknown. |
| Examine at the first prompt of a new process if the last answer has a later total | It keeps those counts. | The prompt hook must read the session file, and a second state is necessary. |
| Compare the start time of the total with the first answer | It needs no list of processes. | It does not find a kill after an earlier normal end. |

An unknown format gives `null`, so a change of the format removes the number and does not make it false.
R5 is the live test that finds such a change.

## Decision 3 - The present hook connects the task and its sessions

| Option | Advantages | Disadvantages |
|---|---|---|
| **The present hooks at each prompt and at the end of a session write the process and the path of its session file, selected** | The path is documented and exact. It stays correct after a new start and after a change of the account. | One addition to a script that runs at each prompt and at each end |
| Find the sessions by the folder and the time | No addition to a hook | A folder is used again by later tasks. No record has the exact time of the first start. |
| `claude_session_id=` in the task record | It exists. | `bin/fm-spawn.sh` writes it for one terminal backend only, and it keeps only the last session. |
| Give each session its identifier at the start | Exact | `bin/fm-spawn.sh` changes, and `/clear` makes a new identifier. |

## Decision 4 - A label for the account

| Option | Result |
|---|---|
| **A label from a private file, selected** | The KPI can see the work account, and the record has no path and no email address. |
| The path of the account | It can contain a name, and the export copies it. |
| A hash of the path | It is private, but no reader can see which one is the work account. |
| The tenant in the place of the account | It hides the case that the KPI looks for: work on the incorrect account. |

## Decision 5 - The form check asks for the lesson

| Option | Result |
|---|---|
| **A necessary field in the final message, selected** | The worker still has its context. The present refusals and their limit apply. |
| A refusal at the cleanup | The session is closed, so nobody can answer. A cleanup that waits keeps a machine occupied. |
| An optional field | A forgotten lesson looks the same as no lesson. |
| A separate message | One more message, and an additional way to forget it |

No running session uses the message script now, so a necessary field stops no worker.

## Decision 6 - Unknown is `null`

A zero looks like a cheap task, and a missing member looks like an old record.
The event thus always has each member, and `null` has one meaning: the value is not known, or it does not apply.
A part of a token count is also not shown, because a reader would add it as a total.

## Consequences

- D11 adds one event, one small private file for the labels, and one list for each running task.
- The first events have many `null` values, until the leads write contracts.
- The token count is only for Claude, and a new version of Claude Code can remove it.
- The refused starts get their source from task S8 of D8, and not from D11.
- The cleanup reads only normal files, and all reads together have a time limit.
- A lesson with an email address is refused.
- A lesson stays a claim. A rule changes only through a PR.
