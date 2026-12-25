# A private Git record for a session in the tenant limit

Item: `fm-tenant-smallest-set`.
Status: the private record and steps 1 to 6 of [the smallest set](#the-smallest-set) are built.
The code refuses each start in the limit until the set has passed its review and the [conditions](#conditions-before-the-limit-opens) are met.
[Tenant separation](tenant-separation.md) owns the tenant limit and its open routes.

## The two limits

- **No project with submodules** gets a session in the limit.
- **No Scrum Master session** runs in the limit, because its home holds project clones.

A larger design, with submodules and lead homes, stopped after its review.
Each of the two is a later step with its own design and review.

## Problem

The session and the programs outside use one Git folder.
Each part of it that the session can write is a route to a program outside, for example a link that makes Git write a different file.
The session can also move each branch.
It writes the files of its copy too, and Git runs a command that a config in those files names.

## Requirements

- The session has its own Git record, refs, and objects.
- The session reads the objects of the repository read-only, and it mounts no other part of the shared Git folder.
- Only the recorded branch of the task comes back.
- A program outside does not run Git in the private store, and it opens no file in it.
  The one exception: `status` and `diff` run in the limit, with the store read-only.
- Git outside the limit reads no config that a session wrote, and it runs no program that is a file of a session.

## The private record, as built

```mermaid
flowchart LR
  shared[Shared repository] -- hard links --> snapshot[Snapshot of the objects]
  snapshot -- read-only --> session[Session in the limit]
  store[Private store] -- writable --> session
  store -- read-only --> export[Export process in the limit]
  export -- one byte stream --> import[Import outside]
  import --> shared
```

A task has one folder, `state/tenant-git/<id>/`, with the private store and the snapshot.
The session does not write a folder above it.
The launcher makes it under a temporary name and then renames it.
The store has a copy of `config`, `hooks`, `HEAD`, the refs, and the record of the copy with `HEAD` and `index`.
In the limit, the store is at the path of the shared Git folder.

### The snapshot of the objects

The private store does not store an object that its alternate folder has, and Git outside could delete that object from the shared repository.
The launcher therefore makes a snapshot with a hard link for each object file, or a copy where a link is not possible.
Git never changes a pack or a loose object in place, so `gc` outside can delete them and the snapshot keeps them.
The launcher checks the snapshot with `git rev-list --objects`, tries a second time after a failure, and then refuses the start.
A shared repository with its own `alternates`, and a partial clone, are refused.
Cleanup removes the snapshot and runs no `chmod` on it, because a snapshot file and the shared file are one file.
The cost is at most one full repository of disk space for each task.

## How the branch comes back

A process in the limit reads the store and writes one byte stream, and a program outside reads only that stream.
A fetch outside from the store was dropped: a foreign `alternates` line in the store brought that repository into the shared one.
A copy of object files was dropped: Git read a copied file under a different name with no error.

`fm_tenant_collect <state> <id> <copy> <branch>` runs when the session ends, at cleanup after the session stops, and before `bin/fm-review-diff.sh` reads the local branch.
A lock for each task permits one collect at a time.

```mermaid
sequenceDiagram
  participant O as Script outside
  participant L as Export in the limit
  participant S as Shared repository
  O->>L: branch name, known tips
  L->>O: object name, report, pack
  O->>S: index-pack --strict into a quarantine folder
  O->>S: connectivity check and file count, in quarantine
  O->>S: move the pack
  O->>S: update-ref with the expected old value
  O->>S: set HEAD and index of the record of the copy
```

The import has these limits, and each one refuses the collect and keeps the store:

| Limit | Start value |
| --- | --- |
| Stream size | 1 GB |
| Memory of each import step | 1 GB |
| Time of each step | 10 minutes |
| `core.bigFileThreshold` | 1 MB |
| Files in the tip | 200 000 |

The branch name comes from the `branch=` line of the task record, never from the session.
A scout brings back no branch.
The collect step refuses when a different process moved the branch, when the name is the default branch, or when a different worktree has the branch.

The report names what does not come back: commits on other local refs, stash entries, a detached `HEAD` with its own commits, staged content that no file holds, and unsaved work in a nested repository.
The report comes from inside the limit, so a false report can lose only the work of that session.

## The smallest set

Steps 1 to 6 of the [build steps](#build-steps) are built, and step 7 is not.

A session reads and changes its copy, builds, tests, commits, branches, rebases, uses the stash, runs `gc`, and pushes.

### Refused at the start

- A project with submodules.
- A copy with a nested repository.
- A Scrum Master session.
- A copy that is not in the pool of its tenant.
- `local-only` delivery.

### The stub and its check

A session can write `.gitattributes` and repositories with their own config.
Fixed settings and flags do not stop each command of such a config: a filter, a merge driver, and `remote.<name>.uploadpack` still ran.

Outside, `.git` of the copy is therefore a stub folder: mode 555, with one file.
The launcher saves the real `.git` file in `state/tenant-git/<id>/gitfile`.
In the limit, it mounts the private record of the copy over the folder, with the absolute shared path in `commondir`.
The root of each tenant pool holds a stub `.git` file, so Git does not search a folder above the pool.

**Check after the stub:** before the session starts, the launcher runs a plain Git call in the copy.
The start is refused when that call does not fail.

**Proved** with real `bwrap`, Git 2.43, and `treehouse` 3.1.8:

| Claim | Result |
| --- | --- |
| In the limit: `status`, `commit`, branch changes, `rebase`, `stash`, `gc` | Pass |
| From outside, during a session: a rename onto `.git`, and `git worktree repair` | Refused, and the mount stays |
| `status` outside, in the copy | Status 128 |
| `treehouse return --force` of a stubbed slot | Refused, and the stub stays |

A program outside that moves or deletes the complete stub folder is not covered.
No script does this during a session.

### The lock

The launcher holds a lock in `state/tenant-git/<id>/` while the session runs.
Each cleanup and each stopped start takes this lock, or it changes nothing.
A closed terminal is not proof that the session ended.
The first process in the limit keeps the empty lock file open, so the lock stays while a session process lives, also after a killed launcher.
The mark "removal started" is in the same folder.

### One function

`fm_tenant_git` is the only way to run Git on a copy of a limited task.
A script that calls `fm_tenant_guard_home` gets a `git` function that finds the folder of each call.
A call on a copy of a limited task goes to `fm_tenant_git`, and each other call does not change.
The programs that the script starts with `bash` get the same function.
A program that starts Git without a shell gets only the protection of the stub.
It takes the shared record from the task record, never from the copy, and it refuses each call that is not in this table.

| Kind | Commands | Where |
| --- | --- | --- |
| Record only | `rev-parse`, `symbolic-ref`, `show-ref`, `for-each-ref`, `log`, `rev-list`, `merge-base`, `merge-tree`, `ls-tree`, `cat-file`, `read-tree` without `-u`, `update-ref`, `ls-files`, `config --get`, `remote get-url`, `worktree list`, `branch`, `stash list`, `fetch`, `push`, `ls-remote` | Outside, from an empty folder that no session writes, without `--work-tree`, with `--no-textconv --no-ext-diff` and `--no-recurse-submodules` where they apply |
| Reads the files | `status`, `diff` | In the limit, all read-only, with `--ignore-submodules=dirty` |

A `diff` between two commits reads no file of the copy, so it runs on the shared record.
No call outside writes a file of the copy.
The function clears each `GIT_*` variable, sets `GIT_TERMINAL_PROMPT=0`, checks the stub, and limits the time and the output of each call.
A failed call means "cannot be examined", never "clean", "no run", or "passed".
The validation state outside is "not available" for a tenant task: the spend record gives this reason, and the progress marks show nothing.
`gh` starts in the project clone, not in the copy.

### A call in a nested repository

The stub protects the top folder of a copy.
No script starts in a folder below it, and the function refuses such a folder.
A folder with `HEAD`, `objects`, and `refs` is also a repository.
The scripts that read copies and the shells of the Orchestrator and the leads therefore set `safe.bareRepository=explicit`.
The shell of a worker does not set it, because tests that make bare repositories fail with it.
A test run in a lead shell removes it.

A nested repository with a `.git` entry stays open for the shell of an agent or of a person.
[Tenant separation](tenant-separation.md#routes-to-the-other-tenant) lists this route.

### One pool of copies for each tenant

The pool root is `<treehouse base>/fm-tenant/<tenant>`.
A tenant task with a copy from a different root is refused, and a task without a tenant never gets a slot of a tenant root.
Each tenant needs its own disk space.

## Cleanup

1. Stop the session and take the lock.
2. Collect.
3. Examine.
4. Collect again below the lock, and set "removal started". Remove all files of the copy except the stub.
5. Put the real `.git` file back.
6. Return the slot with `treehouse return --force`, and remove `state/tenant-git/<id>/`.

Step 4 runs only after the collect is proved complete:
the collect ended with success, and the shared branch is at the tip that the report names.
When the collect cannot run, cleanup keeps the copy, also with `--force`.

Step 3 refuses work that the report names, a changed tracked file, and a file that Git does not track and does not ignore.
`--force` removes these refusals, and no other one.

Step 4 follows no link, and it handles folders without permissions.
The next task installs its dependencies again.

A cleanup that stops can run again.
After "removal started", a relaunch is refused, and an absent stub is permitted.
A person does not move `.git` by hand, and does not run `treehouse return` on a stubbed slot.

A start that stops after it took a slot keeps a stubbed slot, with a message.
The launcher command `release` then takes the lock and runs steps 4 and 5.
It has no task record and collects no branch.
Its collect is complete only when the session left no commit and no changed file, and otherwise it stops.
The person who ran `release` then returns the slot with `treehouse return --force`.

## Each Git call of the supervisor

This condition comes before the limit can open.
Each Git call of the supervisor that can run a command from a config that a worker can write is protected or proved harmless.
It includes the two `status` calls of cleanup.

| Folder of the call | How it is closed |
| --- | --- |
| Copy of a limited task | The stub and the function |
| Project clone, for a limited task | The session mounts no part of the shared Git folder; a test proves it |
| Context store of the tenant | In the limit, `.git` is a mount of its own, and its `config` and `hooks` are read-only; `bin/fm-context.sh` uses only this config and does not look into nested repositories; a test proves it |

A start is refused when a `write=` folder is a repository without its own `.git` folder, `config` file, and `hooks` folder, or with a `commondir` file.
A session changes no Git setting of its store.
No script outside starts Git in the other folders that a session writes: the task folder, the scratch folder, the inbox, and the account folder.

A person or an agent that runs Git directly in a context store does not have the protection of `bin/fm-context.sh`.
A session can add a `commondir` file or a nested repository there, and such a call can then run its config.
A call that runs in the session of the worker needs no change.

## Build steps

The refusal of each start stays until step 7.
Changes of `bin/fm-spawn.sh` merge one at a time.
`bin/fm-lead-residue-lib.sh` does not change: it reads only a lead home and its project clones, and no limited session writes them.

| Step | Content | Files in `bin/` |
| --- | --- | --- |
| 1 | The function | `fm-tenant-lib.sh`, `fm-tenant-limit.py` |
| 2 | Each reader uses it, with a test with a stubbed copy; `safe.bareRepository` | `fm-teardown.sh`, `fm-review-diff.sh`, `fm-review-check.sh`, `fm-control.sh`, `fm-crew-state.sh`, `fm-contract-check.sh`, `fm-park.sh`, `fm-promote.sh`, `fm-pr-check.sh`, `fm-pr-lib.sh`, `fm-pr-health.sh`, `fm-pipeline-spend.sh`, `fm-pipeline-trace.sh`, `fm-nm-run-lib.sh`, `fm-dod-lib.sh`, `fm-wake-lib.sh`, `fm-message.sh`, `fm-early-stop.sh`, `fm-bearings-snapshot.sh`, `fm-spawn.sh` |
| 3 | One pool for each tenant, with its stub | `fm-wake-lib.sh`, `fm-tenant-limit.py`, `fm-spawn.sh` |
| 4 | The refusals at the start | `fm-tenant-limit.py` |
| 5 | In one change: stub, check, lock, cleanup, stopped starts. The guard and the audit are removed | `fm-tenant-limit.py`, `fm-tenant-lib.sh`, `fm-teardown.sh`, `fm-spawn.sh` |
| 6 | The other calls of the supervisor | `fm-tenant-limit.py`, `fm-context.sh`, `fm-context-claims.py` |
| 7 | Remove the refusal of each start | `fm-tenant-limit.py` |

## Conditions before the limit opens

- The set passed its review.
- The removal is proved with links and with folders without permissions.
- A test shows that no session process lives after the lock is free, also after a killed launcher.
- The condition for each Git call of the supervisor is met.
- The two open points of step S7 of the [start check](start-check.md) and the two live test files for tenants pass.
- LFS and the `gh` login work in the limit, or the start refuses them.
- A real session starts, relaunches, and ends with a cleanup.

## Push, fetch, rebase, and LFS

- A normal commit, branch delete, `fetch --prune`, `push -u`, rebase, stash, and `gc` pass in the session.
- The session pushes to the remote, but the shared repository gets no upstream and no new remote refs, so a reader outside fetches first.
- LFS content stays in the private store, and the session must push it. Not proved.
- A shallow repository needs a copy of `shallow` in the store. Not proved.
- The shared repository gets no reflog of the session.
