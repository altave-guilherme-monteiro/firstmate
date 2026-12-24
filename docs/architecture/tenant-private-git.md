# A private Git record for a session in the tenant limit

Item: `fm-tenant-private-git`.
Status: the private record is built.
[Git outside on a session copy](#git-outside-on-a-session-copy) is a design.
[Tenant separation](tenant-separation.md) owns the tenant limit and its open routes.

## Problem

The session and the programs outside use one Git folder.
Each part of it that the session can write is a route to a program outside, for example a link that makes Git write a different file.
The session can also move each branch.

## Requirements

- The session has its own Git record, refs, and objects.
- The session reads the objects of the repository read-only, and it mounts no other part of the shared Git folder.
- Only the recorded branch of the task comes back.
- A program outside does not run Git in the private store, and it opens no file in it.
- A copy or a home with its own `.git` folder stays refused.

## Layout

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
No mount gives this folder to a session as a whole, because it is not below a folder that a session writes.
The data folder of the task is not a correct place, because the session writes it.

The launcher makes the folder one time, under a temporary name, and then renames it.
Thus a launcher that stops in the middle leaves no part of it under the real name.
The next start or cleanup of the task removes a folder that still has the temporary name, because its links keep disk space.
In the store it writes a copy of `config`, `hooks`, `HEAD`, the refs, and the record of the copy with `HEAD` and `index`.
It writes `objects/info/alternates`, which names the place where the limit mounts the snapshot.
After the first session starts, no program outside opens a file in the store.

In the limit, the store is at the path of the shared Git folder, so the `.git` file of the copy stays correct.
The session mounts no part of the shared Git folder itself.

### The `.git` file of the copy

The `.git` file of the copy stays read-only in the session, as it is now.
**Proved**: a `.git` file that names a folder of the session makes a Git call outside run a command of the session.
Each Git call outside in the copy of a limited task therefore also gives `--git-dir` and `--work-tree` from the task record.
A live case proves the read-only file.

### The snapshot of the objects

The private store stores nothing for an object that its alternate folder already has.
Git outside could delete such an object from the shared repository.
The alternate folder is therefore not the shared one.
The launcher makes a snapshot: the object folders of the shared repository, with a hard link for each file.
Git never changes a pack or a loose object in place, so `gc` outside can delete them and the snapshot keeps them.
The session cannot make a second name for such a file in its writable store, and it cannot write it or change its mode.
An object that the shared repository gets later is not in the snapshot, so a fetch in the session stores it in the private store.

The snapshot leaves out `tmp_*` files, because they belong to a Git command that still runs.
The launcher checks the snapshot with `git rev-list --objects` for the refs that it copied and for the `HEAD` and the index of the copy, because a `gc` can run at the same time.
A detached `HEAD` can be on a commit that no ref names.
After a failure it makes the snapshot again, and after a second failure it refuses the start.
Where a hard link is not possible, for example on a different file system, the launcher copies the file.
A shared repository that has its own `alternates` is refused at the start, as a partial clone is.

A snapshot file and the shared file are one file, so a change of its mode changes both.
Cleanup therefore only removes the snapshot, and it runs no `chmod` on it.

The cost: files that `gc` removes outside keep their disk space until the cleanup of the task.
The worst case is one full repository of disk space for each task.

Other forms were examined:

| Form | What it needs | Decision |
| --- | --- | --- |
| Keep refs, and a repack of the private store without the shared objects after each fetch | An event after each fetch, but the limit holds the complete session, so only a hook that the session can change | Dropped: a `gc` between the fetch and the repack still breaks the store |
| `extensions.preciousObjects` in the shared repository | A record of each owner, a lock, and a repair after a crash; the repository does not compact, and each user of it sees this | Dropped |
| A full copy of the objects | No change outside | Same safety, more disk and time; only where a link is not possible |
| A snapshot with hard links | One folder for each task, and no setting in the shared repository | Chosen |

### What this replaces

It replaced the earlier Git rule of the limit: the writable parts of the shared folder, the private log folders, the six steps in the launch message, and the refusal of the open route.

## How the branch comes back

Three methods were compared.

- A: a process in the limit reads the store and writes one byte stream, and a program outside reads only that stream.
- B: a program outside fetches from the store.
- C: the launcher copies object and ref files from the store.

| A hostile store holds | A: stream | B: fetch outside | C: copy of files |
| --- | --- | --- | --- |
| `config` and hooks | Git reads them only in the limit | Git outside reads the store config; hook use is not proved | The launcher reads none |
| `alternates` to a different repository | That repository is not mounted | **Proved leak**: its text came into the shared repository | The launcher must refuse them |
| Links | Resolved in the limit, where other tenants are not mounted | Followed outside | The launcher must open each path part without a follow |
| Very large data | Size, memory, time, and file limits | No size option of `git fetch` was found | The launcher must count |
| A branch name as text | No name crosses | Outside reads the ref names of the store | The launcher parses ref files of the session |
| A broken or forged object | `index-pack --strict` refuses it | `fetch.fsckObjects` can check | **Proved**: a copied file gave different content under a good name, with no error |

A bundle is a pack with a header of ref names.
A fetch from a bundle outside works, but it reads those names and has no size option.
A variant of B runs `upload-pack` in the limit; `git fetch` still has no size option, and its handling of a local path outside is not proved.

Choose A, with one line for the object name, one line for the report, and then the pack.

## The collect step

One function, `fm_tenant_collect <state> <id> <copy> <branch>`, brings the branch back.
It runs at these events, and at no other:

1. The launcher runs it when the session ends. This is the normal path.
2. Cleanup runs it after it stops the session. It also covers a launcher that was killed.
3. `bin/fm-review-diff.sh` runs it before it uses the local branch, because a review decides from that branch while the session can still run.
   With a recorded PR that it can fetch, it reads the PR and needs no collect.
   A failed collect stops the script, so an old diff cannot look like a present one.

The other scripts outside only show a state, and the state of the last collect is sufficient for that.
A local-only task stays refused in the limit, so no landing of a local branch needs a collect.

It starts its own short limit: the store read-only, the snapshot read-only, no network, no home folder, a time limit, and a memory limit.
Thus it works after the launcher was killed, after a restart of the host, and while the session runs.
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

Outside reads the two lines with a length limit and accepts only fixed forms.
The export leaves out a known tip that the store does not have.
The import uses a quarantine object folder for each check, and it moves the pack last, directly before `update-ref`.
Thus a refused collect leaves nothing in the shared repository.
The stream also brings back an object that the shared repository deleted and that the branch needs.

### Limits of the import

The size limit of the stream does not limit the memory or the index, so the import has these limits:

| Limit | Applies to | Start value |
| --- | --- | --- |
| Stream size, `--max-input-size` | `index-pack` | 1 GB |
| Memory | `index-pack`, the connectivity check, `read-tree` | 1 GB |
| Time | The export, `index-pack`, the connectivity check, the count, `read-tree` | 10 minutes |
| `core.bigFileThreshold=1m` | `index-pack` | 1 MB |
| Files in the tip, counted with `git ls-tree -r` that stops at the limit | The pack in quarantine | 200 000 |

Each value is a named setting.
A limit that is reached refuses the collect, and the store stays.

### One branch only

The branch name is the `branch=` line of the task record, which the start of a ship or the promotion of a scout writes outside.
No name comes from the session.
A scout brings back no branch.

The script outside keeps the last value that it accepted.
`update-ref` gets this value as the expected old value, so a rebase or an amend is permitted.
The collect step refuses when a different process moved the branch, when the name is the default branch, or when a different worktree has the branch.
A refusal keeps the store and names the reason.

### Cleanup

Cleanup of a limited task runs in this order:

1. Stop the session.
2. Collect. The export examines the nested repositories first.
3. Examine: the report of the collect, and the check for landed work.
4. Remove each `.git` below the top folder of the copy, without Git in that folder.
5. Return the copy and remove the folder of the task with the store and the snapshot.

The check for landed work must not run before step 2, because the branch can be old then.
When the collect or the examination fails, cleanup keeps the store and the copy.
The session then stays stopped, and a relaunch starts it again.
Cleanup of a ship task without `--force` also stops when the collect cannot run, because the copy is absent or a different task has the slot.
Step 4 keeps a hostile nested repository out of the next task of the same slot.

### Work that does not come back

The report says if the store has commits on other local refs, stash entries, a detached `HEAD` with its own commits, or staged content that no file holds.
Remote-tracking refs do not count, because a normal fetch changes them.
It also says if a nested repository or a submodule has a changed file, or a commit that no remote-tracking ref of that repository holds.
A nested repository that the export cannot examine counts in the same way.
Cleanup stops when the report has one of these.
The report comes from inside the limit, so a session can make it false; a false report can lose only the work of that session.

### The record outside

The record of the copy outside keeps its old `HEAD` and `index` while the session works.
After the branch moves, `git status` outside then shows committed work as changed.
The collect step therefore sets `HEAD` to the recorded branch and runs `git read-tree <tip>`.
`read-tree` writes only the index, so uncommitted files stay and show as changes.
The session cannot write this record.

### The moment between a collect and a read

A script that reads the branch is safe, because the branch moves only in the collect.
It reads the object name one time and uses that name.
A script that reads files of the copy can see a change at each moment, so its result is information only.
A decision to merge or to clean up uses the collected commit.

## Git outside on a session copy

This section is a design.
It is not built.
The code refuses each start in the limit until this design is built and reviewed.

A session writes the files of its copy, also `.gitattributes`, `.gitmodules`, and repositories with their own config and hooks.
Git runs a command that a config names.
A Git call outside that reads such a config runs a command of the session.

### What is built now

`fm_tenant_guard_home` in `bin/fm-tenant-lib.sh` turns off `core.fsmonitor`, adds settings for recorded copies, and refuses calls in a repository inside a copy.
`bin/fm-tenant-git-audit.py` compares each call below `bin/` with a list of accepted lines.
These settings for single calls do not close the class:

- A nested filter runs on a copy that has no record.
- The retirement of a lead uses `--ignore-submodules=none`, which runs a nested filter.
- A `.gitmodules` entry with `ignore = none` wins over `diff.ignoreSubmodules`.

### Each kind of configured command

Each row used plain Git 2.43 and a config that runs a marker command.
The settings and flags were fixed ones, with no name from the repository.

| Kind | With fixed settings and flags |
| --- | --- |
| `core.fsmonitor` | Stopped |
| `post-checkout` hook, with `core.hooksPath=/dev/null` | Stopped |
| `textconv`, with `--no-textconv` | Stopped |
| `diff.<name>.command` and `diff.external`, with `--no-ext-diff` | Stopped |
| `gpg.program` with `log.showSignature` | Stopped |
| `core.sshCommand` | Stopped |
| An `ext::` remote address, with `protocol.ext.allow=never` | Stopped |
| `.gitmodules` with `ignore = none`, against the flag `--ignore-submodules=all` | Stopped |
| `filter.<name>.clean` and `filter.<name>.process` | **Ran** |
| `filter.<name>.smudge` at a checkout | **Ran** |
| A filter from an `include.path` of the config | **Ran** |
| A filter that `info/attributes` names, with `--attr-source` of an empty tree | **Ran** |
| `merge.<name>.driver` | **Ran** |
| `remote.<name>.uploadpack` | **Ran** |

### The form that closes the class

| Form | Result |
| --- | --- |
| (a) Fixed settings and flags | Does not close it. The writer selects the names of filters and merge drivers, and Git has no switch for all of them |
| (b) The call runs in the limit, no network, copy read-only | Does not close it alone. **Proved**: a command there wrote no file outside and changed no file of the copy. **Proved**: a clean filter that prints the committed text made a changed file look clean, also in the limit |
| (c) Git reads no config that a session wrote | Closes it |

Choose (c), with (b) as the second layer for a form that (c) misses.

For (c), a call on the copy uses the record of the copy, which a session cannot write.
A check of a repository inside the copy uses a Git folder that the wrapper makes: `HEAD`, the index, `info/exclude`, an alternates line, and an empty config.
**Proved**: this showed a changed file and a new file of a submodule that had a filter, a monitor command, and `ignore = none`, and no command ran.

### The wrapper

One program with the name `git` is first in `PATH` of each script in a home that has tenants.
Each shell form, each program in Python, and `treehouse` then use it.
**Proved** for `treehouse`, with a program in `PATH` that records each call.

A session folder is a folder below the pool root of a tenant, or the home of a limited lead.
The location decides, so a copy without a record stays covered.
For other folders the wrapper passes the call without a change.

For a session folder the wrapper does this:

1. It gives `--git-dir` of the record and `--work-tree`, so Git does not search for a repository in the copy.
2. It refuses a call in a repository inside the copy, `git submodule`, and `--recurse-submodules`.
3. It runs Git in `bwrap` with no network, no home folder, and no user config.
   The copy and the record are read-only, except for `checkout`, `reset`, `read-tree`, and `clean`.
4. It gives the fixed settings and flags of the table above.
5. For `status`, it adds a line for each submodule with a changed or a new file, with the Git folder of (c).
6. It runs `fetch`, `push`, and `ls-remote` outside with the record only, without the copy.

Without `bwrap` the call fails.

The cost: 50 `status` calls took 63 ms without the limit and 205 ms in it.
The list of writing calls and their writable mounts needs care at each change.
A filter of the user config, such as LFS, does not run in the limit, so such files can show as changed.

### The test

- A hostile copy has each kind of the table, in the top folder and in a repository inside it.
  Each script that takes a copy runs against it.
  No marker file appears.
- A program behind the wrapper records each Git call, and the test fails a call on the copy that was not in the limit.
- A text check refuses each way around `PATH` in each file below `bin/`: an absolute path to Git, `command -p`, `env -i`, and a new value of `PATH`.

The other forms, such as `fm_run_timed git`, `time git`, `eval`, a quoted name, and a list in Python, use `PATH`, so the wrapper covers them.
`rtk git` is not proved.
The text check replaces the list of accepted lines.
It is a check of the text, as the documentation check is, and not a test of behavior.

### Programs that run Git

| Program | Can it meet the copy of a session that runs | Rule |
| --- | --- | --- |
| `treehouse` | Yes. In a slot with a holder or a process, `status` and `get` read names only. In a free slot, it also runs `status`, `checkout`, `read-tree`, and `clean` | The wrapper. A slot with a nested `.git` is refused |
| `gh` and `gh-axi` | Yes: `bin/fm-pr-check.sh` and `bin/fm-pr-lib.sh` start them in the copy | Give `--repo` and start them outside the copy |
| `no-mistakes` | Yes: `bin/fm-crew-state.sh` and `bin/fm-pipeline-spend.sh` start it in the copy, and `bin/fm-pipeline-trace.sh` starts it in the folder of its caller. Its daemon does not get the wrapper | Do not start it in a session copy. Outside then shows no validation state for that task |
| Python | Only the launcher reads a copy | The wrapper |
| A shell prompt or an editor in the terminal of the copy | Yes, after the session ends. Not examined | The terminal leaves the copy before the start |

A free slot loses each nested `.git` at cleanup, and again before a start.
A slot that keeps one is not given: `treehouse lease` holds it until a person removes the folder.
`treehouse prune --yes`, `treehouse destroy`, and the `treehouse` config file of a repository are not examined.
A process that started before the wrapper was in `PATH` must start again.

### One pool of copies for each tenant

A task copy belongs to one tenant, and a task of a different tenant never gets it.

- The pool root is `<treehouse base>/fm-tenant/<tenant>`, and for a lead home one folder below it.
- The location is the tenant record of a copy.
- The check of the launcher refuses a tenant task whose copy is not below the root of its tenant.
- A task without a tenant never gets a slot of a tenant root.
- A test refuses a start, a relaunch, and a promotion with a copy of the other tenant or of the pool without tenants.

Each tenant then needs its own disk space for its copies.
Files of a nested folder can stay in a slot, but only for the same tenant.
For one tenant, the rule of the item `fm-cleanup-nested-work` for nested work is sufficient.

### Unsaved work in submodules

No check becomes weaker.
A copy without a tenant has the checks of today.
In a session folder, step 5 of the wrapper gives each check, also the check of `treehouse`, the submodule work without a nested command.
A test refuses the cleanup of an ordinary task and of a tenant task with a changed file and with a new file in a submodule.

### Changes for `bin/fm-spawn.sh`

A different item owns this file.

- Give the tenant pool root to each `treehouse get`, also to the line that the script types in the terminal.
- Before `get`, remove each nested `.git` in the free slots of that pool, below the project lock.
- In `describe_stale_submodule_pins`, run no `status` in a submodule of a tenant copy.
- Move the terminal out of the copy before the start in the limit.

### Conditions before the limit opens

1. The wrapper and its test are built and reviewed.
2. One pool for each tenant is built, with its test.
3. The changes in `bin/fm-spawn.sh` are made.
4. The item `fm-cleanup-nested-work` is done.
5. No script starts `gh` or `no-mistakes` in a session copy.
6. The shell prompt and editor case is closed.
7. The `treehouse` commands and config file that are not examined are examined.
8. A real session starts in the limit and ends with a cleanup.

Not proved: a writing call in the limit, LFS, and the wrapper together with a different `git` wrapper in `PATH`.

## Push, fetch, rebase, and LFS

These run in the session, so they do not differ between A, B, and C.

- A normal commit, branch delete, tag delete, `fetch --prune`, `push -u`, rebase, stash, and `gc` pass in the session.
- The session pushes to the remote as before, but the shared repository gets no upstream and no new remote refs, so a reader outside fetches first.
- LFS content stays in the private store; the stream carries only the pointer files, and the session must push the content. Not proved, because `git-lfs` is not on this host.
- A shallow repository needs a copy of `shallow` in the store. Not proved.
- A partial clone is refused at the start. Not proved.
- The shared repository gets no reflog of the session.

## Scripts that change

| Script | Change |
| --- | --- |
| `bin/fm-tenant-limit.py` | The mounts, the store, the snapshot, the export process |
| `bin/fm-tenant-lib.sh` | `fm_tenant_collect`, the environment, and the Git call with the recorded folders |
| `bin/fm-wake-lib.sh` | It loads the guard for a home with tenants or a private record |
| `bin/fm-update.sh`, `bin/fm-fleet-sync.sh`, `bin/fm-stow-cascade.sh`, `bin/fm-architecture-sync.sh`, `bin/fm-pipeline-trace.sh` | They load the guard |
| `bin/fm-tenant-git-audit.py`, `bin/fm-tenant-git-audit.accepted` | The audit of the calls outside and its list |
| `bin/fm-teardown.sh` | The order of cleanup above |
| `bin/fm-review-diff.sh` | Collect before it reads |
| `bin/fm-pipeline-spend.sh` | The start of the spend window is the start of the private record |

## Proofs and limits

The proofs use real Git 2.43 in a scratch repository.
A moved folder and read-only permissions stand for the mounts, except for the last snapshot row, which uses `bwrap` 0.9.0.

| Claim | Result |
| --- | --- |
| Normal work runs with a private store and read-only shared objects | Pass, and the shared folder did not change |
| A fetch from a store with a foreign `alternates` line | The foreign text came into the shared repository |
| `index-pack --strict` on a good stream, then `update-ref` | Pass, also for an amended commit with the expected old value |
| A moved branch, a size over the limit, a commit without its tree, a tree entry `.git` | Each is refused |
| A quarantine folder | A refused stream left no file in the shared repository |
| The record outside after the branch moved | Wrong before `read-tree`, correct after it |
| A nested repository and a plain `git status` outside | The command of the session ran |
| The same with the three settings in the environment | No command ran |
| A `.git` file that names a folder of the session | A command of the session ran; with the recorded `--git-dir`, none ran |
| A snapshot, then the base branch deleted and `gc --prune=now` outside | The shared repository lost the base; the private branch stayed complete |
| The import of that branch: quarantine, connectivity, file count, move, `update-ref` | Pass; the branch is complete in the shared repository, with the base again, and no setting changed |
| In the limit: a link into the store, `chmod`, and a write on a snapshot file | Each is refused |
| A stream of 0.6 MB with three files of 200 MB, under a 400 MB memory limit | Peak 200 MB without the threshold, 5 MB with `core.bigFileThreshold=1m` |
| A tree with 100 million file names | The count stopped at the limit in under 1 second |
| A copied object file under a different name | Git read it with no error |

Not proved: the full session mounts and the export limit in `bwrap`, a `gc` that runs while the snapshot is made, LFS, a shallow or partial clone, and `treehouse`.
The build adds a failing test first for each claim, and live cases for the limit.
