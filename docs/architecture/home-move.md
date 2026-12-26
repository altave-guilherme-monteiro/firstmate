# Move of the permanent agents

Status: built on 2026-12-25 for a test home. A move of the real homes is task G3 and needs the approval of the user.
This document owns the design of task G2 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
The header of [`bin/fm-home-move.sh`](../../bin/fm-home-move.sh) owns the commands and the exit status.
[`home-paths.md`](home-paths.md) owns the correction of the recorded paths after a move.

## Summary

- One script copies the Orchestrator home, its local lead homes, and its context store to a folder on another machine.
- Only one copy can operate. Each other copy has a lock file, and a session or a worker does not start there.
- A move locks the old homes before it copies, and it opens the new homes only after a complete comparison.
- A return is the same command from the other machine.

```mermaid
flowchart TD
  A[move on the old machine] --> B{Is an agent or a<br/>worker still there?}
  B -->|yes| R([Refused, nothing changed])
  B -->|no| C[Lock the old homes]
  C --> D[Copy to the locked new homes]
  D --> E{Are both sides equal?}
  E -->|no| S([Stop: both sides stay locked])
  E -->|yes| F[Open the new homes]
  F --> G([The user starts the Orchestrator there])
```

## Commands

| Command | The agents can run | The result |
|---|---|---|
| `sync` | Yes | A locked reserve copy. A file that changes during the copy can be old in it. |
| `update` | Yes | The locked copy gets the same code, skills, and hooks. Its records stay. |
| `copy` | No | A locked copy that is equal to the homes. The homes here stay in use. |
| `move` | No | The same copy, open for use. The homes here are locked. |
| `cancel` | No | A move that did not finish is ended, and the homes here open again. |

- `sync` each hour needs a timer of the user. The script starts no timer.
- The script starts no agent, because the user must log in on the new machine first.
  The session start of the Orchestrator there corrects the paths and starts its local leads.
- `update` refuses when a lead home has a different commit than the Orchestrator home. `bin/fm-update.sh` corrects that first.

## What moves

- Each local lead home and the context store keep their position relative to the Orchestrator home.
  An Orchestrator in `/home/one/firstmate` with a lead in `/home/one/leads/a` becomes `/home/two/firstmate` and `/home/two/leads/a`.
- A context store inside a home moves as a part of that home. A lead home inside another home is refused.
- A lead on a different computer does not move. The script gives its name, because the new machine needs its connection.

These items do not move:

| Item | Reason |
|---|---|
| `.env`, `.env.local`, `config/*token*`, and `config/*.env` | Credentials do not move. The script prints the name of each one, and the user writes it again. |
| Locks, terminal records, the output of old watchers, and `<id>.pr-poll-registration` | They describe a process or a file on one disk. |
| Copies of workers | They are outside the home. `copy` and `move` thus refuse while a worker has a record. |

## Safety rules

- The lock is `state/.home-locked`. `bin/fm-lock.sh` and `bin/fm-spawn.sh` refuse in a home that has it.
- The script writes only into an absent folder, an empty folder, or a locked copy of the same homes.
  `state/.home-id` identifies the homes. The first command makes it, and each copy takes it.
- `copy` and `move` keep each file that they replace or remove on the other side in `<home>.replaced/<time>/`.
  A change that a person made in a locked home is thus not lost. The user removes these folders.
- A context store outside the homes has no lock. `sync` thus also keeps the files that it replaces or removes there, in `<store>.replaced/<time>/`.
- The comparison reads each byte of both sides. Its list must be empty.
- When a move stops before the end, both sides are locked. The same command continues, and `cancel` opens the old homes again.
- After a completed move, `cancel` refuses, because the other side can be in use. The return is a `move` from there.

## Limits

- The script does not know the tenants of a machine. Before a move, the user must approve that machine for each tenant whose data moves.
- A worker must finish, or its lead must close it, before a move.
- The user must correct `config/context-store`, `config/tenants`, and the account folders when the new machine has a different user folder.
- A lead home from the pool of `treehouse` has no entry in the pool of the new machine.
- The old folders in the pool of worker copies stay on the old machine, and the script does not name them.
- Timers and programs outside the homes do not move.
- The command runs on the machine that has the open homes, and that machine must have an SSH name for the other one.
  A return thus needs a connection in the opposite direction.

## Proof

`tests/fm-home-move.test.sh` moves a test home with a lead and a context store, changes it there, and moves it back.
The lists of the records are equal after each move, and the changes of the other side are in the first home.

On 2026-12-25, a test home moved from a laptop to a computer with WSL 2 through a real SSH connection.
Both sides had the same 2,176 files with the same content.
The start step there corrected the paths and the Git link of the lead home.

These parts have no proof, and they belong to G3: a return through a real connection, a real model, Herdr, and a real home.
