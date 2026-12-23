# 0006 - Evidence of a review and `proof-check`

Status: proposed on 2026-12-23. The first three build tasks are active, and the other tasks are planned.
[`../architecture/proof-check.md`](../architecture/proof-check.md) owns the design, the tests, and the decisions on the open questions.
This record owns only the reasons.

## Context

- The contract has a `proof` message, a form check, and an end check.
- A test showed that all three accept a proof with the evidence "I read the code and it looks correct".
- The message has no way to say that a check did not run.
- A machine can examine a file. It cannot examine the honesty of a review.

## Decision 1 - The rules join the present checks

| Option | Advantages | Disadvantages |
|---|---|---|
| **Rules in the form check, the send script, and the end check, selected** | One count of refusals, one blocker, and one step back. The send refuses in each worker runtime. | The present scripts get a new call. |
| A separate end hook | The present scripts do not change. | The runtime starts the hooks of one event in parallel. Two counts and a false idle record are possible. The `done` line already reached the lead. |
| Rules only in the end check | The smallest change | The `done` line already reached the lead, and only one runtime can refuse an end. |

## Decision 2 - A script records each run

| Option | Advantages | Disadvantages |
|---|---|---|
| **The reviewer starts each check through `bin/fm-proof.sh run`, selected** | The commit, the command, the time, and the exit status come from a script. An unrecorded opinion is not evidence. | One new script. The reviewer can still write a false record. |
| The reviewer names a file, and the check examines its presence and its age | No new script | Nothing connects the file to a commit, and a failed test can support a pass. |
| The check runs the commands again | The strongest proof | A test can take many minutes, and the end check has 30 seconds. It also runs commands outside the control of the reviewer. |
| Only links to an external build server | A different computer makes the evidence. | The fork has no build server now. The check would need the network. |

### A command that changes the work

| Option | Result |
|---|---|
| **Examine the copy again after the command, refuse a `pass` at a different commit, and show a changed file, selected** | An accidental change is visible, and a correct build that changes a tracked file still counts. |
| Refuse each change | Some correct builds change a tracked file, and their review would never pass. |
| Examine only before the command | A build can remove a defect, and the record does not show it. |

A command that restores the work before it ends stays invisible for the script.

### A run without output

| Option | Result |
|---|---|
| **Accept it, and show `no output`, selected** | It removes one rule. The exit status is always recorded, so a silent success and a silent failure are evidence. |
| Refuse it, and tell the reviewer to print the result | It adds a rule and an instruction, and a reviewer can satisfy it with any text. |

## Decision 3 - The contract names the examined commit

| Option | Advantages | Disadvantages |
|---|---|---|
| **Field `examines` in the contract, selected** | The form check compares it without another file. A new commit gives a new contract version, and old runs stop being evidence. | The lead fills one more field. |
| Read the result of the examined task | No new field | A session with a tenant limit cannot read it. A later result of that task makes a completed review invalid. |
| Trust the field `head` of the message | No work | A reviewer can examine the default branch by accident, and nobody sees it. |

A program can change the contract until the system limit of D4 is on.
The check therefore prints the examined commit, and the lead compares it with the order.

The field is optional.
Its absence is the present behavior, so no separate setting is necessary.

## Decision 4 - `not-run` is a state

| Option | Result |
|---|---|
| **State and verdict `not-run`, selected** | The proof says the truth, and it accepts nothing. |
| Only the message `blocked` | It works while the lead can help. After the lead says "continue", the reviewer has no correct final message. |
| Use `fail` | The worker gets a correction for a defect that nobody saw, and the KPI of the first proof is incorrect. |

## Decision 5 - The prepared defect is outside the text

A logic error makes the test depend on the quality of the reader.
An old compressed file gives two commits with the same text and a different behavior.
The test thus proves without a model that a read cannot find the defect.
The contract of the test says that the program runs without a build, because a build removes the defect.

## Decisions of the Orchestrator on the open questions

The Orchestrator accepted the four recommendations of the design on 2026-12-23.
They are decisions of the Orchestrator and not the word of the user.

| Decision | Reason |
|---|---|
| A flow reviewer gets no proof check. | Its work is an opinion about a flow. |
| The lead adds a criterion for the security scan to the contract, and D14 selects the tool. | No scan tool is selected, so a fixed run name would block each pass on many computers. |
| The evidence stays as long as the data folder of the task. | It needs no new code. |
| The lead runs one command of a proof again only when the change affects access, secrets, or stored data. | It finds a deliberate false record, and the limit keeps the cost small. |

## Consequences

- D10 adds one script and no hook.
- A review costs one more command for each check, and a change of the contract needs new runs.
- A deliberate false record stays possible, and the lead sees the command of each run.
- Evidence stays private in the home. A public PR gets only the verdict and a short text.
- The first three build tasks do not wait for D4.
