# Start check

Status: proposed on 2026-12-23. The tasks S1 and S3 to S10 are built.
This document is the design of task D8 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns what each of the five answers examines, the result without a value, the order, and the record of a start.
[`agent-hierarchy.md`](agent-hierarchy.md#start-check) owns the five questions.
[`tenant-separation.md`](tenant-separation.md) owns the limit of a tenant.
[`worker-types.md`](worker-types.md) owns the check of skills, built-in tools, and connectors.
[`worker-contract.md`](worker-contract.md) owns the contract of a task.
[`../decisions/0008-start-check.md`](../decisions/0008-start-check.md) owns the reasons for the choices.

## Summary

- Most of the check exists. `bin/fm-spawn.sh` already refuses a start for the tenant, for a named account, for the machine, and for a full project.
- Three parts are missing: the login of an account without a name, the programs that a task needs, and the memory search.
- The design adds no new script, no new hook, and no dependency.
  It connects the present checks in `bin/fm-spawn.sh`, and it writes one line into the task record.
- An answer has the state `yes`, `no`, `unknown`, or `off`.
  Only `no` refuses a start. `unknown` and `off` permit it, and the record gives the reason.
- The file `config/start-check` turns the check on for one home. Without the file, each start is as it is today.

```mermaid
flowchart TD
  S[fm-spawn.sh] --> A1{1 Tenant}
  A1 --> A2{2 Login and tools}
  A2 --> A3{3 Memory search}
  A3 --> A4{4 and 5 Free memory and free place}
  A4 -->|no answer is no| R[Terminal, copy, and record with start_check]
  A1 -->|no| X[Exit 1: refused]
  A2 -->|no| X
  A3 -->|no| X
  A4 -->|no| Y[Exit 75: deferred, the item stays queued]
```

The numbers are those of the hierarchy. Answers 4 and 5 are last, because they hold locks.

## What exists now

Each line was read in `main` at commit `a48a269e`.

| Answer | Present check | Owner | Decision | Reason |
|---|---|---|---|---|
| 1 | A start without `--tenant`, or with an unknown tenant, is refused when `config/tenants` exists | `select_tenant` in `bin/fm-tenant-limit.py` | Keep | It is the permission of this machine. |
| 1 | Runtime, terminal backend, account, and the limit program of the host | `validate_launch` and `probe_host` in `bin/fm-tenant-limit.py` | Keep | A tenant without a possible limit is refused before the terminal. |
| 2 | Sign-in of an account that the home names | `fm_worker_account_select` and `fm_worker_account_check` in `bin/fm-worker-account-lib.sh` | Join | An account without a name has no check. A time limit gives an incorrect text. |
| 2 | The program of the runtime | `resolve_*_binary` and related lines in `bin/fm-spawn.sh` | Join | Some runtimes have it. `claude`, `codex`, `opencode`, `grok`, and `gemini` do not have it. |
| 2 | Programs for the Orchestrator | `bin/fm-bootstrap.sh` | Keep | It reports at the start of a session. It does not know a task. |
| 2 | Skills, built-in tools, and connectors | Tasks T3 and T4 of D4, planned | Keep | D8 does not examine them again. |
| 3 | - | - | Add | `bin/fm-context.sh` has `get`, `set`, `list`, and `check`, but no search. |
| 4 | Free memory now, against the warning level | `fm_machine_admit` in `bin/fm-resource-limits-lib.sh` | Keep | It does not calculate the memory after the start. |
| 4 | Free memory after the start, with a budget of lanes | `--spawn-gate` in `bin/fm-capacity.sh`, with `auto` and `admit-spawns` | Keep | It has the reserve and counts young workers. |
| 4 | The memory slice of a home on the `hc` backend | `fm_resource_limits_admit` in `bin/fm-resource-limits-lib.sh` | Keep | It protects one home, not the machine. |
| 5 | Free place of the project | `fm_project_capacity_lookup` and `fm_project_capacity_occupants`, called by `bin/fm-spawn.sh` | Keep | It gives the full answer for the project. |
| 5 | Free place of the home | `--spawn-gate`, with a fixed number or `max-lanes` | Keep | It gives the full answer for the home. |
| 5 | Maximum number of workers in the away mode | `spawn_refuse_if_away_spend_cap` in `bin/fm-spawn.sh` | Keep | It is a limit of the user for one absence. |

Nothing is replaced. No rule of this table gets a second copy in the start check.

[`agent-hierarchy.md`](agent-hierarchy.md#start-check) says that the lane number is only a report.
That is correct without `admit-spawns`. With that line in `config/lane-capacity`, the number refuses a start.

### What is missing

These facts come from tests of `main` in a temporary home, without a login and without a model call.
The terminal and the programs `claude` and `treehouse` were replaced, and E19 to E22 used fixed measurements.

| # | Test | Result |
|---|---|---|
| E5 | The program `claude` does not exist on the machine, and the home names no account | The start is accepted. Terminal, copy, and task record exist. |
| E6 | `claude auth status` says "not signed in", and the home names no account | The start is accepted, as in E5. |
| E7 | The same, but the home names the account | Refused in 0.3 s. No terminal and no record exist. |
| E8 | The account has a name, and the sign-in check does not answer in its time limit | Refused with "is not signed in", which nobody knows |
| E9 | The task has no `brief.md`, and the sign-in check needs 3 s | Refused after 3.4 s, because the file is examined later |
| E10 | The delivery mode of the brief is different | Refused, but a new `launch-brief.md` stays |
| E11 | The machine is exactly at its warning level, and two starts follow each other | Both starts are accepted. |
| E19 | A protected machine has 5000 MB free, a warning level of 4096 MB, and a worker estimate of 2 GB | The lane budget accepts, because it keeps only 2 GB. |
| E20 | The same, and one worker started 10 s before | The lane budget defers the start. |
| E21 | The same without the young worker, and with `min-avail-gb 4` | The lane budget defers the start. |
| E22 | A fixed number of lanes and 4100 MB free | Accepted, because a fixed number alone has no memory rule |

E5 and E6 are the important defects: the lead sees a worker that started, but no work can happen.
E19 to E21 stay as they are. [Answer 4](#answer-4---free-memory-after-the-start) gives the reason.

## The states of an answer

| State | Meaning | Effect |
|---|---|---|
| `yes` | The value was examined, and it is sufficient. | Permit |
| `no` | The value was examined, and it is not sufficient. | Refuse with exit 1, or defer with exit 75 |
| `unknown` | The check is on, but it did not get a value. | Permit, with a line to the lead and in the record |
| `off` | The home did not configure this part. | Permit, with the reason in the record |

- Exit 1 normally means that the lead must change something. Exit 75 means that the same start can succeed later. Both exist now.
  A present exception: a start that finds the project locked by another start also ends with 1.
- `off` and `unknown` are not the same. `off` is a decision of the home, and `unknown` is a missing measurement.
- [`agent-hierarchy.md`](agent-hierarchy.md#start-check) says "until all answers are yes".
  This design is less strict for `unknown` and `off`, because one runtime without a sign-in command would stop each start on it.
  The [first open question](#open-questions) asks for a decision on this difference.

### Result without a value

| Answer | Why there is no value | Result | Reason |
|---|---|---|---|
| 1 Tenant | `config/tenants` cannot be read, or the host has no limit program | Refuse, as now | A start could open the files of the other tenant. |
| 1 Tenant | `config/tenants` does not exist | `off` | The home did not separate its tenants, and that is the state today. |
| 2 Login, named account | The command does not answer | Refuse, as now, with a correct text | The user selected the account. Another account can have a different cost. |
| 2 Login, other account | No stored login is found, the command does not answer, or the runtime has no known command | `unknown` | The terminal can have a different environment, for example with an API key. |
| 2 Tools | A program is present, but its service cannot be examined | `unknown` for that program | A service can start later. |
| 3 Memory search | The store does not answer or is damaged | `unknown` | The search improves the quality. It protects no tenant and no machine. |
| 3 Memory search | There is no store, or the task has no contract | `off` | The store does not exist now. |
| 3 Memory search | The store has no top folder of the tenant, or the tenant is not `work` or `personal` | `off` | The store belongs to the other tenant. |
| 4 Free memory | The measurement is absent or old, with `config/machine-guard` | Defer, as now | A full machine stops the work of all other sessions. |
| 4 Free memory | `auto` with `admit-spawns`, but no `config/machine-guard` | `unknown` | The budget operates, but it does not tell the start if it had a memory value. |
| 4 Free memory | The same without a memory value and without `max-lanes` | Defer, as now | The budget then has no open place. |
| 4 Free memory | The same without a memory value, but with `max-lanes` | Permit, as now, with `unknown` | Only the number of lanes was examined. |
| 4 Free memory | The use of the memory slice cannot be read (`hc`) | Permit, as now, with `unknown` | `fm_resource_limits_admit` accepts it now. |
| 4 Free memory | No `auto` with `admit-spawns` | `off` | Nothing calculates the memory after the start. The machine guard still operates. |
| 5 Free place | `config/lane-capacity` cannot be read, or it has `admit-spawns` and is not correct | Refuse, as now | The limits of the user are not known. |
| 5 Free place | A task record cannot be read | Refuse, as now | The number of workers is not known, and the limit protects a real machine. |
| 5 Free place | No limit is configured | `off` | No limit means that each start has a place. |

## Answer 1 - Machine and tenant

**Examined:** the section of the tenant in `config/tenants` of this home on this machine.
The section is the permission. A machine that must not work for a tenant has no section for it.
The present code also examines that each path exists, and that the host can make the limit.
**Source:** `--tenant`, `config/tenants`, and a test of the limit program.
**Time:** after the arguments, before the project and before each measurement.

One comparison is new.
When the task has an item, the first folder of the item (`work` or `personal`) must be the tenant.
The item comes from `item=` of the start, or from the contract when the start has none ([`item-rule.md`](item-rule.md)).
Without it, a lead can start a work item with the files of the personal tenant, and no present check sees it.
The comparison needs `config/start-check` and `config/tenants`, and it needs no context store.

| Refusal | Text | Next step of the lead |
|---|---|---|
| No tenant, present | `error: tenant limit: config/tenants is present, so --tenant is necessary (…)` | Give the tenant of the item. |
| Not permitted, present | `error: tenant limit: unknown tenant: work (known: personal)` | Select a different machine, or ask the Orchestrator. Do not copy the section. |
| Different item, new | `error: item work/items/a belongs to tenant work, but this start has --tenant personal` | Correct the argument or the contract. |

### What the tenant correction adds

A correction of the tenant limit is in review, and it is not in `main`.
Two of its refusals are part of this answer, because they run in `select`, before the terminal:

- A path of `config/tenants` with a symbolic link is refused.
- A host whose `bwrap` does not have the option `--ro-bind-fd` is refused.

The correction also examines links in the Git data of the copy.
That check is not part of the start check, because the copy does not exist at that time. It stays in `run`.
The start check calls `select` and does not repeat a rule, so the merge order of the two changes is not important.

## Answer 2 - Login and tools

### Login

**Examined:** a login is stored for the account that the worker will use.
**Source:** the status command of the runtime, with the time limit of 30 s that exists now.
**Time:** a named account is examined before the tenant, as now. The other account is examined after the programs.

The check does not know if the service accepts the login. E2 shows it: a login that expired in 2001 still gives "signed in".
It starts no login, makes no model call, and sends its output to no log.

Both cases use the present check with a clean environment. Only the effect is different:

| Account | Result of the command | Answer |
|---|---|---|
| Named | Signed in | `yes` |
| Named | Not signed in, or no answer | `no`, as now |
| Without a name | Signed in | `yes`: the default account folder has a stored login |
| Without a name | Not signed in, or no answer | `unknown`, with a line to the lead |

A negative result of an account without a name cannot refuse a start.
The terminal gets the environment of its server, and not of the start script, so a key that only the terminal has is not visible.
E3 shows that such a key is sufficient for `claude`.
A home that wants a refusal in this case names its account. The refusal exists then (E7).

**Next step of the lead for `unknown`:** look at the terminal after the start.
When the login page is open, report the necessary login and stop the worker.

| Runtime | Local command | What is known | First version |
|---|---|---|---|
| `claude` | `claude auth status` | Tested without a network: exit 1 without a login, exit 0 with a login or an API key. It writes its normal state file into the account folder. | Examine |
| `codex` | `codex login status` | [Verified in this repository](../verification/runtime-backends.md#worker-account-pin-sign-in-check). It ignores a key in the environment. Not tested here. | Examine |
| `pi`, `pi-signed` | `pi auth check --no-refresh` | Verified in the same record for `pi`. It needs a provider name. Not tested here. | Examine with a known provider, or else `unknown` |
| `hermes`, `muse` | A gateway check, and a file or key check | Both are in `bin/fm-spawn.sh` now | Keep the present check |
| `grok` | `bin/fm-vendor-auth-probe.sh grok` | It asks for the model list, thus it can use the network. Not tested here. | `unknown` |
| `cursor`, `devin`, `commandcode` | `cursor-agent status`, `devin auth status`, `commandcode status` | The commands are in the verification records, but the result without a login is not recorded. Not tested here. | `unknown` |
| `kiro` | `kiro-cli whoami` | It is in the [documentation of the program](https://kiro.dev/docs/reference/cli-commands/), without an exit status. Not tested here. | `unknown` |
| `rovo` | `rovo auth status` | A stored token can be renewed without a message, so the check can change a login. | `unknown`, and never call it |
| `opencode`, `kimi`, `omp`, `agy`, `gemini`, `polytoken`, `cortex`, `abacusai` | None found | Not tested | `unknown` |

A runtime moves from `unknown` to "examine" when a test of the real program shows both results.
That is one line and one test, and it is not part of D8.

### Tools

**Examined:** each necessary program is on the machine. For `gh`, a login is also stored.
**Source:** two lists, joined.

1. The start knows some programs without a new input: the program of the runtime, `no-mistakes` for the mode `no-mistakes`,
   and `gh` when that mode or `direct-PR` publishes to `github.com`.
2. The brief can have one line `Start needs: docker node`, which `bin/fm-brief.sh --needs` writes.

A brief without the line is valid, and the record shows the list that was examined.
The lead sees a missing name there, and no old brief is refused.

**Method:** `command -v` for each name.
With a tenant, `validate_program` must also find the program in the limit.
For `gh`, the check is `gh config get -h github.com user`, with the output discarded.
It shows that an account is stored, and its output is never a secret.
Without a stored account, the answer is `unknown`, because the terminal can have a token in its environment.

- `gh auth status` is not used: without a network, it gave exit 1 also with a stored login.
- `gh auth token` is not used: it prints the credential, and newer versions can [renew a token](https://cli.github.com/manual/gh_auth_token).

**Limits:** the terminal can have a different `PATH`, account folder, or key than the start script.
An absent program still refuses, as the start does now for some runtimes. The correction is the `PATH` of the start script.
The check does not see a stopped service, for example the service of `docker`.
A login of `gh` in the key store of the system was not tested.

| Refusal | Text | Next step of the lead |
|---|---|---|
| Named account, present | `error: config/claude-account pins Claude workers to the … account, which is not signed in (…)` | Report the necessary login. Never remove the file. |
| Named account, no answer, new text | `error: the sign-in check of the … account did not answer in 30 s` | Start again one time. Then report it. |
| Program, new | `error: this start needs docker, and this machine does not have it` | Select a different machine, or correct the line `Start needs:`. |

## Answer 3 - Memory search

### The first six results

One new command gives the results: `bin/fm-context.sh search <folder> <text>`.
The folder is the tenant, and the text is `task.goal` of the contract.
Without `config/tenants`, the start takes the first folder of the item, only when it is `work` or `personal`.
Without a tenant and without an item, the answer of the start is `off`.
With a tenant that is not `work` or `personal`, the answer is also `off`, and `why` names this.
A search of the start that does not end in 10 seconds is `unknown`.

1. Take each different word of the text with four or more letters or digits, in lower case.
   Each other character ends a word, also a letter outside `a-z`.
2. For each note below the folder, count how many of these words are in its key or in its text. A word counts one time.
   A part of a longer word also counts: `pack` is in `package`.
3. Remove each note with the count zero.
4. Sort by the count, and then by the key. Take the first six.

The command does not follow links, so a link to the other folder gives no key.
The same store and the same text always give the same list, so the lead and the start get the same six keys.
A prototype gave the same list two times, and it needed 11 ms for 510 notes.
Fewer than six results are normal. Zero results is the answer `yes` with an empty list.

### The answer of the lead

The lead runs the command before the start and reads the notes.
It then writes each key into the field `memory` of `data/<id>/contract.json`. This field and its values exist now:

```json
{
  "memory": {
    "work/items/service-schemas": "used",
    "work/facts/schemas-package": "not related"
  }
}
```

The start runs the same search again and compares the keys. More keys than six are permitted.

| Refusal | Text | Next step of the lead |
|---|---|---|
| A result has no answer, new | `error: the memory search gives 2 results without an answer in contract.json: work/facts/lock-file work/facts/build-1` | Read the notes, add the answers, and start again. |

A note that changes between the two searches can add a new key. The refusal names it, and the lead answers one more key.

### Limits of knowledge

The start can examine that the lead wrote an answer for each key.
It cannot know these facts:

- The lead read the note.
- The answer `not related` is correct.
- The search found the important note. A note with other words for the same thing is not found.

### Until the store exists

The store is task B2, and the contract at the start is task K7.
Without `config/context-store`, or without a contract, the answer is `off`, and no search runs.
A lead home that works for two tenants needs two stores.
The [second open question](#open-questions) is decided: `config/context-store` has one line for each tenant, `path.work=` and `path.personal=`.
`path=` stays the store of each tenant that has no line of its own.
A command that names a tenant uses the store of that tenant.

`search` takes notes and current claims from the store of the tenant:

- A claim matches as in `find`, so a replaced claim gives no key, and only a whole word counts.
- A claim gives a key only for the tenant of the `scope=` line, because `get` and `list` show no claim of the other tenant.
`search` ends with its own exit status when the store has no top folder of the tenant. The answer is then `off`.
Zero results in a store that has the folder is the answer `yes`.

## Answer 4 - Free memory after the start

**Examined now:** the free memory is not below the warning level (`config/machine-guard`).
**Examined after the start:** `free memory - reserve for young workers - estimate of one worker >= floor`.
**Source:** `--machine-gate` and `--spawn-gate` of `bin/fm-capacity.sh`, the second with `auto` and `admit-spawns`.
The floor is `min-avail-gb`, or else 10% of the memory and at least 2 GB.
**Time:** last, because it holds a lock until the task record exists.

Both checks exist, and the start check changes neither.
The answer is `yes` only when both operate. The machine gate then proves that a memory value exists, at most 60 s old.
In a rare case, the lane budget has no new value and accepts with `max-lanes`. The answer is then also `yes`.

### Why the floor stays below the warning level

E19 shows that one start can bring a protected machine below its warning level of 4 GB.
A floor at the warning level prevents this, but a protected machine then needs 6 GB of free memory for each start.
A machine with 6 GB in total then never starts a worker, and one with 8 GB starts one only when 6 GB are free.
The estimate becomes smaller only after five workers, so the delay does not end alone.
The present floor does not have this problem on a protected machine:

| Total | Available | Workers | Machine gate | Lane budget |
|---|---|---|---|---|
| 6144 MB | 5800 MB | 0 | Accepted | Accepted |
| 8192 MB | 5900 MB | 0 | Accepted | Accepted |
| 7907 MB | 4666 MB | 0 | Accepted | Accepted |
| 7907 MB | 4096 MB, the warning level | 0 | Accepted | Accepted |
| 7907 MB | 4666 MB | 1, started 10 s before | Accepted | Deferred |
| 7907 MB | 4666 MB | 1, started 200 s before | Accepted | Accepted |

For the memory, the first worker thus starts when the machine gate accepts, and the delay after a start ends.
The machine gate then refuses the next start below the warning level, and the early stop protects the machine.
A home that wants the higher floor writes `min-avail-gb 4` (E21).

This is true for a machine with 20 GB or less, and with the first estimate of 2 GB.
A larger machine keeps 10% of its memory, and a larger measured estimate needs more free memory.
The budget can also defer a first worker for the processor or the disk.
A machine that is not protected has a warning level of 2 GB.
Its budget can thus defer a first worker that the machine gate accepts.
A test with 4096 MB in total and 3000 MB free showed it, and `min-avail-gb 0.5` corrected it.
This is present behavior of an optional setting, and D8 does not change it.

### The estimate

| Question | Answer |
|---|---|
| Where does the number come from? | 2 GB before five workers were measured. Then the value that 90% of the last 30 workers of this machine did not exceed. |
| Is it a measurement? | No, it is an estimate. A worker that runs a large test uses more. |
| What did this host show? | 12 agent processes used 217 MB each on average, and 268 MB at most. Tests and other child processes are not in this number. |
| What happens with many starts at the same time? | One lock for the machine permits one start at a time. A worker younger than 180 s reserves its full estimate (E20). |
| What stops a worker that uses more? | The machine guard, with its early stop. The start check does not do this. |

A worker that starts slowly can use its memory after more than 180 s. The next start then sees too much free memory.
The warning level and the early stop protect the machine in this case.

A fixed number of lanes has no rule for young workers, and without `min-avail-gb` it has no memory rule (E22).
With a fixed number, the answer is thus `off`.

| Refusal | Text | Next step of the lead |
|---|---|---|
| Below the level now, present | `deferred: this machine has 3900 MB of available memory, under the warning level of 4096 MB (config/machine-guard)` | Leave the item in the queue. Start it again when a worker ends. |

### Other reasons of the same gates

The machine gate, the slice, and the lane budget also defer a start for the disk, the processor, the battery, and other reasons.
The answer comes from the gate, and the text of the gate gives the exact reason:

| Gate | Answer |
|---|---|
| Machine gate (memory, disk, old measurement) and slice | `memory` |
| Lane budget, with each of its reasons | `place`, because its result is the number of open places |
| Project limit and away limit | `place` |

## Answer 5 - Free place

**Examined:** the project and the home have fewer workers than their limits. This answer exists completely.
**Source:** `config/project-capacity`, `config/lane-capacity` with `admit-spawns`, and the limit of the away record.
**Time:** the away limit at the beginning, the project before the machine gate, and the lane budget after it, as now.

| Refusal | Text | Next step of the lead |
|---|---|---|
| Project, present | `deferred: project … admits 1 worker(s) at once on this machine (…) and 1 already hold a place (…)` | Leave the item in the queue. |
| Home, present | `deferred: lane capacity of this home (…) does not admit another lane: memory: 4.56 GB available, 2 GB kept, 1 starting, a lane needs 2 GB` | Leave the item in the queue, or select a different machine. |

The start check changes nothing here. It only writes the answer into the record.

## Order of the checks

| Step | Check | Cost | Now |
|---|---|---|---|
| 1 | Arguments, away limit | Very small | The same |
| 2 | `brief.md` exists | Very small | After the sign-in check and the capacity (E9) |
| 3 | Named account, with its login | 0.1 s to 0.6 s for `claude`, at most 30 s | The same |
| 4 | Tenant | One short program | The same |
| 5 | Program of the runtime, tools, login of an account without a name | As step 3 | Partly |
| 6 | Memory search | Some ms | Absent |
| 7 | Project place, slice, machine, lane budget | Locks, and at most 5 s for the first measurement | The same |
| 8 | Brief content, delivery mode, publication, backlog item | Small | The same |
| 9 | Write `launch-brief.md`, after the check of the backlog item and of `backlog-close` | A file | Before a part of step 8 (E10) |
| 10 | Terminal, copy, record, launch | Not free to undo | The same |

Step 8 stays after step 7. It is cheap, but a move of those lines changes a large part of the script for a gain of some milliseconds.

### Refusals that still leave something

| Present refusal | What it leaves | Decision |
|---|---|---|
| The machine gate | Its measurement file, and the process that measures | It stays. This is intended. |
| Delivery mode, publication, or backlog item | `launch-brief.md` | S1 writes the file after the last refusal. |
| The check for the commit rules of PR 31 | A terminal and a copy, when its file is invalid | The check needs no copy. S1 moves it before the terminal, if the PR is merged. |
| Trust of the runtime, or the installation of hooks | A terminal and a copy | It stays. The step needs the copy. The present text names the terminal. |
| Overlap of the copy with a private path, in `run` of the tenant limit | A terminal, a copy, and a record | It stays. The path is not known before. |

PR 36 examines the line `Skill gate:` before the terminal. That agrees with this order.

## Record of a start

### Permitted start

The start writes one line into `state/<id>.meta`: `start_check=` and this JSON value on one line.

```json
{
  "schema": "fm-start-check.v1",
  "at": 1798028743,
  "answers": {
    "tenant": { "state": "yes" },
    "login": { "state": "yes" },
    "tools": { "state": "yes", "programs": ["claude", "gh", "no-mistakes"] },
    "search": { "state": "off", "why": "this home has no context store" },
    "memory": { "state": "unknown", "why": "the lane budget had no machine guard" },
    "place": { "state": "yes" }
  }
}
```

| Field | What breaks without it |
|---|---|
| `schema` | A later reader cannot know a changed form. |
| `at` | D9 cannot see that the result is old. |
| `state` | An answer that was not examined looks the same as a good answer. |
| `why` | The lead cannot correct an `unknown` or an `off`. |
| `programs` | A program that the lead did not name is not visible. |

- `why` is necessary for `unknown` and `off`, and it is absent for `yes`.
- The first version has no memory numbers. An accepted gate prints none, and D9 can add them when it uses them.
- The record repeats no value that the task record has: tenant, account, runtime, and project stay in their present lines.
- The record contains no login name, no path, and no credential.
- The start also prints one line for each `unknown`, for example `start check: login unknown: no local sign-in command is known for kimi`.
- A new start of the same task keeps the line, because `preserve_relaunch_meta` keeps each unknown name. A test showed it.
- The start does not write the contract, because the contract belongs to the lead. K7 can later copy `machine` and `record.tenant`.

### Refused start

A refused start has no task record, so its place is the event ledger of the home.
The start already has one function that runs at each exit. That function writes one event when an answer is `no`:

```json
{
  "v": 1,
  "ts": 1798028743,
  "event": "task.start_refused",
  "task": "service-schemas-a",
  "answer": "memory",
  "exit": 75,
  "why": "deferred: this machine has 3900 MB of available memory, under the warning level of 4096 MB (config/machine-guard)"
}
```

- `answer` is one of the six names of the record. `exit` separates a refusal (1) from a delay (75).
- `why` is the first line of the refusal, with 300 characters at most. It is necessary, because one gate has many reasons.
  For the answer `login`, it is the fixed text `the named account is not signed in` or `the sign-in check did not answer`, or `unknown`.
  For the answer `tenant`, it is the fixed text `the tenant limit refused the start`.
  For the answer `search`, it is the fixed text `the memory search has results without an answer`, because the refusal names notes.
  A refusal of these two answers can name an account folder, and that name can contain an email address.
  Each other reason can contain a private path, as the status texts of the same private file can.
- The event exists only with `config/start-check` and `config/fleet-ledger`. It then also counts the present refusals of the six answers.
- A refusal outside the six answers has no event, for example a wrong delivery mode or an absent backlog item.
- `--check` writes no event. Without this rule, D9 adds one refusal for each machine that it examines.
- Present readers ignore an unknown event.
- A lead that tries again writes a second event. D11 counts different pairs of `task` and `answer`, or all attempts.
- S8 owns the event `task.start_refused`, its fields, and its text in [`fleet-ledger.md`](../fleet-ledger.md). D11 owns the event of a finished task.

### The same check for D9

`bin/fm-spawn.sh … --check` runs steps 1 to 8, prints the value of `start_check=`, and ends before step 9.
With a refusal, it prints the present text and ends with the same exit status.
The machine gate can still write its measurement and start its process.
D9 can run it on each machine of its list, and it needs no second set of rules.
D9 must copy the brief to that machine first, because step 2 and step 8 read it.
`bin/fm-place.sh` does this only for a machine that is permitted for the tenant, and it removes the copy after the check.
It uses `--check=machine`, which does not ask for the backlog item, because the item is still in the backlog of the first home.
The result is not a reservation. The later start runs the checks again under the locks.
The value of `start_check=` is the only line on standard output. Each other line goes to standard error.
`--check` refuses `--relaunch`, `--secondmate`, and a home without `config/start-check`, because these run no check.

## Present starts and the step back

| Situation | Result |
|---|---|
| A home without `config/start-check` | Each start is as it is today. S1 changes only the order. |
| A brief without `Start needs:` | It is valid. The start examines only the programs that it knows. |
| A task without a contract | The answers `tenant` and `search` do not use the contract. |
| A running worker | No change. The check runs only for a start. |
| A new start of a present task | The new check does not run again. The present checks of `relaunch` stay: account with its login, tenant, and early stop. The worker must not lose its place because the machine is full. |
| A persistent lead | No change. The check is only for a worker. |

**No lock:** each refusal names a correction that the lead can do, or it is a delay that ends without an action.
A missing command, a damaged store, or an unknown runtime never refuses a start.
**Step back for a home:** delete `config/start-check`. The next start is as before, and an old `start_check=` line has no effect.
**Full return:** revert the PR of the task. No data must change.

## Build tasks

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| S1 | - | **`bin/fm-spawn.sh`**, `tests/fm-start-check.test.sh`, `bin/fm-test-run.sh` | Examine `brief.md` before the sign-in check, and write `launch-brief.md` after the last refusal | A refused delivery mode leaves no `launch-brief.md` |
| S3 | - | `bin/fm-worker-account-lib.sh`, `tests/fm-worker-account.test.sh` | Give three results: signed in, not signed in, and no answer. Add a function for an account without a name, and no start calls it yet. `fm_worker_account_select` keeps its sign-in check for its two callers, `bin/fm-spawn.sh` and `bin/fm-control.sh`. | A command that does not answer never gives the text "not signed in", and `relaunch` still refuses before the old agent stops |
| S4 | S1, S3 | **`bin/fm-spawn.sh`**, `docs/configuration.md`, `docs/architecture/agent-hierarchy.md`, `tests/fm-start-check.test.sh` | Add `config/start-check`, the runtime program, the login, and the record | A start without the program `claude` is refused, and a permitted start has all six names |
| S5 | S4 | **`bin/fm-spawn.sh`**, `bin/fm-brief.sh`, `bin/fm-tenant-limit.py`, `tests/fm-start-check.test.sh`, `tests/fm-brief.test.sh`, `tests/fm-tenant-limit.test.sh` | Add `--needs` and the list of programs | A start with an absent program is refused, and the text names it |
| S6 | Decision on question 2 | `bin/fm-context.sh`, `docs/configuration.md`, `tests/fm-context.test.sh` | Add `search`, and the form for two stores in `config/context-store`. Leave out each [replaced claim](knowledge-base.md#level). | Two runs give the same six keys. A link to the other folder gives no key, and an absent folder gives its own exit status. |
| S7 | S4, S6, K7 | **`bin/fm-spawn.sh`**, `tests/fm-start-check.test.sh` | Compare the results with `memory`, and `item` with the tenant | A result without an answer refuses the start, and a damaged store does not |
| S8 | S4 | **`bin/fm-spawn.sh`**, `bin/fm-fleet-ledger.sh`, `docs/fleet-ledger.md`, `tests/fm-fleet-ledger.test.sh` | Write the event of a refused start | Each refused answer writes one event with its name, and a permitted start writes none |
| S9 | S5 | **`bin/fm-spawn.sh`**, `tests/fm-start-check.test.sh` | Add `--check` | The output is the same as the record. No terminal, copy, event, or file of the task exists. |
| S10 | S5 | **`bin/fm-spawn.sh`**, `tests/fm-start-check.test.sh` | Add the check of the `gh` account | A start without a stored account is permitted, and the record says `unknown` |

```mermaid
flowchart LR
  S1 --> S4
  S3 --> S4
  S4 --> S5 --> S9
  S5 --> S10
  S4 --> S8
  S4 --> S7
  S6 --> S7
  K7 --> S7
  S9 --> D9
```

- There is no S2. It was a higher floor of the lane budget, and [answer 4](#why-the-floor-stays-below-the-warning-level) gives the reason against it.
- S1, S4, S5, S7, S8, S9, and S10 change `bin/fm-spawn.sh`, so they merge one at a time.
  PR 31, PR 36, the tasks T4, T5, T6, and T8 of D4, and the tasks K5 and K7 of D3 also change it.
- S8 and the tasks R1 and R3 of D11 change `bin/fm-fleet-ledger.sh` and `docs/fleet-ledger.md`, so these three also merge one at a time.
- S3 and S6 change other scripts. S3 can start immediately, and S6 can start after the decision on question 2.
- S1 is useful without the other tasks.

### Test for each refusal

`tests/fm-start-check.test.sh` uses a temporary home, a program that replaces `claude`, and a fixed measurement file.
It needs no login, no network, and no model call.

| Answer | Refusal | Test | State |
|---|---|---|---|
| 1 | Tenant not permitted | `tests/fm-tenant-limit.test.sh` | Exists |
| 1 | Item of the other tenant | S7 | New |
| 2 | No login of a named account | `tests/fm-worker-account.test.sh` | Exists |
| 2 | Program of the runtime absent | S4 | New |
| 2 | Other program absent | S5 | New |
| 3 | Result without an answer | S7, with a temporary store | New |
| 4 | Too little memory now | `tests/fm-machine-guard.test.sh` | Exists |
| 4 | Too little memory after the start | `tests/fm-capacity-auto.test.sh` | Exists |
| 5 | No free place | `tests/fm-project-capacity.test.sh` | Exists |
| All | One permitted start with all six names | S4 | New |

The step that turns the check on needs one home and one real start. It is a private setting and not a task of this repository.

## Open questions

| # | Question | Options | Recommendation |
|---|---|---|---|
| 1 | Does `unknown` permit a start? | a. Permit it with a report. b. Refuse it. c. Let the home select it. | a. Most runtimes have no tested command, so b stops all their starts. c adds a setting before a home needs it. |
| 2 | How does a lead home with two tenants name two stores? | a. One line for each tenant in `config/context-store`. b. One store path in each section of `config/tenants`. c. One lead home for each tenant. | Decided: a. The file already owns the store. b mixes the search with the limit. c doubles the number of leads. |
| 3 | Is D8 complete before the memory search is active? | a. D8 is complete after S5 and S8, and S7 follows K7. b. D8 waits for S7. | a. D9 needs the other answers, and K7 waits for C1. The plan row then names S7 as open. |
| 4 | Is a section in `config/tenants` sufficient as the permission of a machine? | a. Yes. b. Add a line with the machine name to each section. | a. Each section has absolute paths that must exist, so a copied file normally fails. D9 can add b if one file goes to many machines. |

## Success criteria of this design

| # | Criterion | Proof in this document |
|---|---|---|
| 1 | Value, source, time, text, and next step for each answer | [Answer 1](#answer-1---machine-and-tenant), [answer 2](#answer-2---login-and-tools), [answer 3](#answer-3---memory-search), [answer 4](#answer-4---free-memory-after-the-start), and [answer 5](#answer-5---free-place) |
| 2 | Present refusals, without a second rule | [What exists now](#what-exists-now) |
| 3 | A defined result without a value | [Result without a value](#result-without-a-value) |
| 4 | An exact memory search and its limits | [Answer 3](#answer-3---memory-search) |
| 5 | A record for D9 and D11 | [Record of a start](#record-of-a-start) |
| 6 | Small tasks and one test for each refusal | [Build tasks](#build-tasks) and [Test for each refusal](#test-for-each-refusal) |

## What is not tested

- The sign-in commands of all runtimes except `claude` 2.1.357. `codex`, `pi`, and `opencode` are not on the test machine.
- `claude auth status` with the login of a cloud provider.
- A login of `gh` in the key store of the system, and `gh` versions after 2.63.2.
- `bwrap`, which is not on the test machine. The tenant facts come from the code and from its tests.
- The environment of a terminal on the `hc` backend.
- The free memory with many real workers that start at the same time. The lock and the reserve come from the code, and E20 used one written record.
- macOS and native Windows.
