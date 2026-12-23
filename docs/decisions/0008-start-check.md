# 0008 - Start check in the present start script

Status: proposed on 2026-12-23. The build is planned.
[`../architecture/start-check.md`](../architecture/start-check.md) owns the design, the experiments, and the open questions.
This record owns only the reasons.

## Context

- The hierarchy has five questions before each start. The start script already answers most of them.
- A start without a login or without the program of the runtime is accepted today, and the worker cannot work.
- Many tasks change the same start script, so each change must be small.

## Decision 1 - The checks stay in `bin/fm-spawn.sh` and in their present helpers

| Option | Advantages | Disadvantages |
|---|---|---|
| **Join the present checks and record the result, selected** | No rule exists two times. The locks between a check and the record stay correct. | More tasks change the largest script. |
| A new script that the start calls first | It is easy to read and to test. | It must repeat the capacity rules, or run them two times. A place can disappear between the check and the start. |
| A hook of the runtime | It works in the session. | The session, the terminal, and the copy already exist. |

## Decision 2 - An answer has four states, and only `no` refuses

| Option | Advantages | Disadvantages |
|---|---|---|
| **`yes`, `no`, `unknown`, and `off`, selected** | A missing measurement is visible, and it stops no work. | A lead can ignore the report. |
| Refuse each answer that is not `yes` | It is the strict reading of the hierarchy. | Most runtimes have no tested sign-in command. The store does not exist. Each start would be refused. |
| Permit, and record only `yes` | Less data | An answer that was not examined is not visible. |

The present refusals without a value stay: tenant, named account, machine measurement, and number of workers.
There, a wrong start can open private files, use a wrong account, or stop the whole machine.

## Decision 3 - The section in `config/tenants` is the permission of the machine

| Option | Advantages | Disadvantages |
|---|---|---|
| **The present section, selected** | One owner. A machine without the section already refuses. | A copied file can give a permission, if all its paths exist. |
| A tenant line in `config/machine-guard` | The file already belongs to the machine. | Two files can disagree. Older code refuses the complete file because of an unknown line. |
| A central list of machines | D9 could read it. | It is not on each machine, and D9 owns the list. |

## Decision 4 - The sign-in check refuses only a named account

| Option | Advantages | Disadvantages |
|---|---|---|
| **The present check with a clean environment, and a negative result without a name is `unknown`, selected** | No start that works today is refused. One method for both cases. | An account without a name and without a login still starts. The lead sees a report. |
| The environment of the start script, with a refusal | It finds a missing login. | The terminal gets the environment of its server. A key that only the terminal has gives a false refusal. |
| Read the environment of the terminal server | It is nearer to the worker. | One method for each terminal backend, and the script reads secrets. |
| A small request to the model | It proves that the service accepts the login. | It uses tokens at each start. |

## Decision 5 - The start knows the usual programs, and the brief adds others

| Option | Advantages | Disadvantages |
|---|---|---|
| **A fixed list from the delivery mode, and an optional line in the brief, selected** | The usual case needs no input, and an old brief stays valid. | A lead can forget a special program. The record shows the list. |
| A necessary line in each brief | The lead must think about it. | Each present brief is refused. A lead learns to write `none`. |
| A field in the contract | One place for the task | The contract at the start waits for other tasks. |
| A field in the worker type | It is the same for each task of a type. | The necessary programs change with the project, not with the type. |

## Decision 6 - The search is a count of words

| Option | Advantages | Disadvantages |
|---|---|---|
| **A count of words in the notes, selected** | The lead and the start get the same six keys. No dependency. | It does not find other words for the same thing. |
| A search by meaning, with a model | It finds more. | It has a cost and a dependency, and two runs can give different keys. The start could then refuse a correct answer. |
| The lead selects six notes itself | No search command | The start has nothing to compare. |

## Decision 7 - The lane budget stays as it is

| Option | Advantages | Disadvantages |
|---|---|---|
| **The present `auto` budget and its present floor, selected** | It has the estimate, the young workers, and the lock. For the memory, a protected machine with 20 GB or less can start its first worker with the first estimate. | One start can bring the machine below its warning level. The machine gate then stops the next one. |
| The warning level as the smallest floor | The machine stays above its warning level. | A protected machine needs 6 GB of free memory, so a machine with 6 GB in total never starts a worker. |
| The same, with an exception for the first worker | It corrects the small machine. | One more rule in two gates, for a level that the machine gate already protects |
| A new reserve line in `config/machine-guard` | It works without the lane budget. | A second estimate. Older code refuses the file. |

## Decision 8 - The result is one line in the task record, and a refusal is one event

| Option | Advantages | Disadvantages |
|---|---|---|
| **A line in the task record and an event in the ledger, selected** | Both places exist. A new start keeps the line. | Without the ledger, a refused start is not counted. |
| A new file for each start | It could have more data. | A new file to remove, and a refused start leaves something. |
| The field `record` of the contract | One file for the task | The contract belongs to the lead, and many tasks have no contract. |

## Consequences

- A home without `config/start-check` does not change.
- The check is complete only when the home also configures its tenants, its machine guard, and its lane budget.
- D9 uses `--check` of the same script, and it writes no second set of rules.
- The event `task.start_refused` belongs to D8, and the event of a finished task belongs to D11.
- D4 stays the only owner of skills, built-in tools, and connectors.
