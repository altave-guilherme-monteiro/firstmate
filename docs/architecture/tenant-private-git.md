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

As built, the `.git` file of the copy stays read-only in the session, and a live case proves this.
**Proved**: a `.git` file that names a folder of the session makes a Git call outside run a command of the session.
The design [Git outside on a session copy](#git-outside-on-a-session-copy) replaces this file, outside, with a stub folder.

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

The [order of cleanup](#order-of-cleanup) has the steps.
The check for landed work must not run before the collect, because the branch can be old then.
When the collect or the examination fails, cleanup keeps the store and the copy.
The session then stays stopped, and a relaunch starts it again.
Cleanup removes each nested `.git` before the slot goes back, so a hostile nested repository does not reach the next task.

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
The code refuses each start in the limit until the build is reviewed.

A session writes the files of its copy, also `.gitattributes`, `.gitmodules`, and repositories with their own config and hooks.
Git runs a command that a config names.
The rule: Git outside the limit reads no config that a session wrote, and it runs no program that is a file of a session.
A call that reads the files of the copy runs in the limit.

Fixed settings and flags do not give this.
**Proved**: with them, a clean, process, or smudge filter, a merge driver, `remote.<name>.uploadpack`, and a filter from `include.path` still ran.
The limit alone does not give it.
**Proved**: in the limit, a clean filter that prints the committed text made a changed file look clean.

### The stub

Outside, `.git` of a session copy is a stub folder: mode 555, with one file in it.
The launcher saves the real `.git` file in `state/tenant-git/<id>/gitfile`, and then it puts the folder in its place.
In the limit, the launcher mounts the private record of the copy over the folder.
The `commondir` of that record holds the absolute path of the shared folder.
A Git call outside in the copy then fails, from each program, script, shell, daemon, and editor.
The stub stays when the session ends and when the launcher is killed.
The copy of a lead home in the limit gets a stub in the same way.

The proofs use `bwrap` 0.9.0, Git 2.43, `treehouse` 3.1.8, and the record and mount list of the launcher.

| Claim | Result |
| --- | --- |
| In the limit: `status`, `commit`, a new branch, a switch back, `rebase`, `stash`, and `gc` | Pass |
| In the limit: `worktree list` and `worktree add`; `worktree prune -n` | Pass; the dry run does not list the record of the task |
| A move of `.git` in the limit | Refused |
| From outside, during a session: a rename of a file or of a folder onto `.git` | Refused, and the mount stays |
| `git worktree repair` outside | Refused: `.git` is not a file |
| `status` outside, in the copy | Status 128 |
| `treehouse status` and `get` with a stubbed slot | Pass; `get` gives a different slot, and the stub stays |
| `treehouse return --force` of a stubbed slot | Refused, and the stub stays |
| The same return after the real `.git` file is back | Pass |

The session writes only its private record, and it cannot reach the folder below the mount.
A program outside that moves the complete stub folder away, or deletes it with its content, is not covered.
No script does this during a session.
The function checks the stub before each call, and the launcher checks it when the session ends.
The stub is correct when it is a folder with mode 555 and only the file that the launcher wrote.
When it is not, cleanup and relaunch stop and report.

The refused return is intended: a slot with the files of a session does not go back to the pool.
A test returns a stubbed slot and checks that nothing changed.

### No search in a parent folder

The stub folder is not a repository, so Git searches above it.
The root of each tenant pool therefore holds a stub `.git` file, and it is necessary.
**Proved**: with it, `status` in the copy stopped at that file, and `treehouse` `get`, `status`, and `return` worked.
**Proved**: without a `.git` entry and without that file, Git went to a repository above the pool.

### One function

`fm_tenant_git` is the only permitted way to run Git on a session copy.
It takes the path of the shared record from the task record, never from the copy, and it gives it with `--git-dir`.
It clears each `GIT_*` variable of its caller, and then it sets only its own.
Its empty folder is not below a folder that a session writes.
It permits these calls, and it refuses each other call.

| Kind | Commands | Where and how |
| --- | --- | --- |
| Record only | `rev-parse`, `symbolic-ref`, `show-ref`, `for-each-ref`, `log`, `rev-list`, `merge-base`, `merge-tree`, `ls-tree`, `cat-file`, `diff` of two commits, `read-tree` without `-u`, `update-ref`, `ls-files`, `config --get`, `remote get-url`, `worktree list`, `branch --show-current`, `branch -D`, `stash list`, `fetch`, `push`, `ls-remote` | Outside, from an empty folder, without `--work-tree`. `diff` and `log` get `--no-textconv --no-ext-diff`. `fetch` and `push` get `--no-recurse-submodules` |
| Reads the files | `status`, `diff` against the files | In the limit, with the mounts of the session, all read-only: the private store at the shared path and the record of the copy over `.git`. With `--ignore-submodules=dirty` |
| Writes the files | `checkout --force --detach`, `clean -ffdx`, `read-tree -m -u` | In the limit, with a made Git folder. Only the copy is writable. `checkout` gets `--no-recurse-submodules` |

No permitted call starts Git in a nested repository or a submodule, or takes a setting from one.
A test checks this for each kind.

Without the flag and the empty folder, `fetch` can go into a submodule of the copy and run its command.
The empty folder also stops a relative program name of the project config from a file of the session.
Without `bwrap` the calls in the limit fail.

A call that writes the files uses no record and no shared Git folder.
Its made Git folder is temporary: `HEAD` as an object name, an alternates line, an empty config, and no hooks.
Thus `commondir`, `gitdir`, `config.worktree`, the shared config, and the hooks stay read-only, and no shared Git folder is writable.
**Proved**: a `checkout` in this form restored a changed program file that the project config names as a filter.
That program did not run, and the record and the shared folder did not change.
A script moves refs and the index of the record with calls of the first kind.

The cost: 50 `status` calls took 63 ms outside and 205 ms in the limit.
A filter of the user config, such as LFS, does not run in the limit, so such files can show as changed.

### Submodules and nested repositories

A session prepares its submodules in its private store, so a call that reads files needs that store.
A call in the limit reads the config of the session, and that config can reach nothing.
It can only hide the work of that session.

**Proved** with a submodule that was prepared in the limit: the call showed nothing for the clean submodule, and ` M sub` after a commit only in it.
Without the store, the same call showed nothing after that commit.
The flag `--ignore-submodules=dirty` reads the `HEAD` name of a submodule and starts no Git there.
**Proved**: an untracked nested repository showed as untracked, no command ran, and `--ignore-submodules=all` hid a commit only in a submodule.
A test prepares a submodule in the limit and commits only there: cleanup refuses.
With a clean prepared submodule, cleanup needs no `--force`.

The check of the files of a submodule runs in the limit, read-only, with the same mounts.
It makes a Git folder with the object name of the submodule `HEAD`, an alternates line, and an empty config.
It takes no copy of the index or of `info/exclude`, and `read-tree` builds the index.
**Proved**: with `assume-unchanged` and `*` in `info/exclude`, a plain check showed nothing.
This check showed the changed file and the new file, and no command ran.
The check follows no link.

"Cannot be examined" counts as unsaved work, and cleanup then refuses.
It applies to a `HEAD` that is not an object name of 40 or 64 characters, an absent object, and a repository in bare form.
It also applies to a submodule folder with files and no `.git`, and to a `.git` entry that is a link.
A test refuses the cleanup of an ordinary task and of a tenant task with a changed file and a new file in a submodule.

### A call in a nested repository

The stub protects the top folder only.
A Git call in a repository that a session made inside a live copy reads its config.
The rule: no program outside starts in a folder below the top of a session copy, and no Git call names such a folder.
The function refuses such a folder.
The test: a live copy holds a hostile nested repository and a folder in bare form, and each script that takes a copy runs against it.
No marker file appears.
A text check also refuses a Git call whose folder is a path below a copy.

A folder with `HEAD`, `objects`, and `refs` is a repository without a `.git` entry.
Each script and each agent shell therefore gets `safe.bareRepository=explicit` in its environment.
**Proved**: with it, `status` in such a folder failed and ran nothing.
A script that uses a bare repository then gives `--git-dir`.

A nested repository with a `.git` entry stays open for the shell of an agent or of a person.
[Tenant separation](tenant-separation.md#routes-to-the-other-tenant) lists this route.

### Readers of a session copy

With the stub, each present Git call in a session copy fails.
A script that hides the failure would then read "clean".
Thus each reader uses the function, and a failed call means "cannot be examined".
A test runs each reader against a stubbed copy: the result is never "clean", "no run", or "passed".

The validation state outside is "not available" for a tenant task.
`bin/fm-crew-state.sh`, `bin/fm-pipeline-spend.sh`, and `bin/fm-pipeline-trace.sh` show this text.
The spend record of the cleanup stores it with the reason.
`bin/fm-pr-check.sh` and `bin/fm-pr-lib.sh` give `gh` the repository and start it outside the copy.

### Order of cleanup

| Step | When cleanup stops at this step |
| --- | --- |
| 1. Stop the session | The session runs, and nothing changed |
| 2. Collect | The stub, the copy, and the record stay. A relaunch or a new cleanup is possible |
| 3. Examine: export report, `status`, submodules, nested repositories. Then mark the task record as examined | The same |
| 4. Remove each nested `.git` | The stub stays. A new cleanup sees the mark and continues. A relaunch removes the mark |
| 5. Mark the reset as started. In the limit, reset the files to the base and empty each submodule folder | The stub stays, the slot is not returned, and a relaunch is refused |
| 6. Put the saved `.git` file back | The same |
| 7. Return the copy | The copy has base files only, so Git outside is safe. A new cleanup returns it |
| 8. Remove `state/tenant-git/<id>/` | Only disk space stays |

Each step can run again.
Steps 4 to 6 run only after step 3 passed, or with `--force`.
Step 5 also removes ignored files, so the next task builds its caches again.
A relaunch after step 5 would see the work of the task as deleted, and therefore it is refused.
Without `--force`, cleanup of a ship task also stops when the copy is absent or a different task has the slot.
Without step 4, a nested `.git` of a submodule makes each call outside fail after step 6.

When cleanup stops, a person runs the cleanup of the task again, and it continues.
A person does not run `treehouse return` on a stubbed slot, and does not move `.git` by hand.
When a step fails again, the slot stays held, and the message names the step.

### A start that stops after it took a slot

`bin/fm-spawn.sh` returns a slot with `treehouse return --force` after some stopped starts.
The stub exists only after the launcher ran.

| Line | Case | With a stub |
| --- | --- | --- |
| 2102 | T3 Code, stopped start | The slot stays held, with a message |
| 2182 | Herdr, stopped start without a task record | The slot stays held, with a message |
| 2199 | HC, only when no launch was sent | No stub is possible; the return runs as now |

Each of the first two checks for the stub folder before the return.
The message names `fm-tenant-limit.py release`, which needs only `state/tenant-git/<id>/`.
It has no task record and collects no branch, so each commit and each changed file of the session counts as unsaved.
When it finds none, it runs steps 4 to 6, and then the person returns the slot.
Otherwise it stops, and the slot stays held.

### Lead homes

A lead in the limit writes its complete home, also `projects/<name>/.git/config`.

- The start of a task is refused when the shared Git folder of its copy is below a folder that a session writes.
- The retirement runs the present examination of the home and of its clones in the limit, read-only and without network.
  A command there reaches nothing and can only hide the work of that session.
  Thus a clean lead home retires without `--force`, and "cannot be examined" counts as unsaved.
- The update of a limited lead home moves the ref outside and changes the files with `read-tree -m -u`.
- A lead home without a limit does not change, and its copies of limited tasks use the function.

### One pool of copies for each tenant

A task copy belongs to one tenant, and a task of a different tenant never gets it.

- The pool root is `<treehouse base>/fm-tenant/<tenant>`, and for a lead home one folder below it.
- The location is the tenant record of a copy, and the task record keeps the resolved root.
- The check of the launcher refuses a tenant task whose resolved copy is not below that root.
- A task without a tenant never gets a slot of a tenant root.
- A test refuses a start, a relaunch, and a promotion with a copy of the other tenant or of a pool without tenants.

A cleanup that stops can leave a slot with a stub, and `treehouse` gives a different slot.
The slot counts against the limit of the pool until a cleanup completes, and the capacity report names it.

A returned slot of a project with submodules has empty submodule folders.
The session prepares its submodules in its private store. Not proved.

A task in the limit with a copy from a pool without tenants cannot start again.
It ends with a cleanup, and the work starts again as a new task.

Each tenant needs its own disk space.
For one tenant, the rule of the item `fm-cleanup-nested-work` for nested work is sufficient.

### Build order

The refusal of each start stays until step 6.
The code now has `fm_tenant_guard_home` and `bin/fm-tenant-git-audit.py` for calls outside; they stay until the end of step 4.

| Step | Content | Files | `bin/fm-spawn.sh` |
| --- | --- | --- | --- |
| 1 | The function and its three kinds | `bin/fm-tenant-lib.sh`, `bin/fm-tenant-limit.py` | No |
| 2 | Each reader uses the function, with the test with a stubbed copy | `bin/fm-teardown.sh`, `bin/fm-review-diff.sh`, `bin/fm-review-check.sh`, `bin/fm-control.sh`, `bin/fm-crew-state.sh`, `bin/fm-contract-check.sh`, `bin/fm-park.sh`, `bin/fm-promote.sh`, `bin/fm-pr-check.sh`, `bin/fm-pr-lib.sh`, `bin/fm-pr-health.sh`, `bin/fm-pipeline-spend.sh`, `bin/fm-pipeline-trace.sh`, `bin/fm-nm-run-lib.sh`, `bin/fm-dod-lib.sh`, `bin/fm-lead-residue-lib.sh`, `bin/fm-wake-lib.sh`, `bin/fm-message.sh`, `bin/fm-early-stop.sh`, `bin/fm-bearings-snapshot.sh`, `bin/fm-spawn.sh`; `bin/fm-proof.sh` and `bin/fm-commit-check.sh` if they run outside for such a copy | **Yes**: the reads of the copy at a relaunch and after the start |
| 3 | One pool for each tenant, the stub of its root, and `safe.bareRepository` | `bin/fm-wake-lib.sh`, `bin/fm-tenant-limit.py`, `bin/fm-spawn.sh` | **Yes**: the root for each `treehouse get`, and the environment of each agent |
| 4 | In one change: the stub folder, the check of submodules and nested repositories, the order of cleanup, and `release`. Then remove the guard and the audit | `bin/fm-tenant-limit.py`, `bin/fm-tenant-lib.sh`, `bin/fm-teardown.sh`, `bin/fm-spawn.sh`; removes `bin/fm-tenant-safe.gitconfig` and `bin/fm-tenant-git-audit.*` | **Yes**: the returns at lines 2102 and 2182 |
| 5 | Lead homes | `bin/fm-tenant-limit.py`, `bin/fm-teardown.sh`, `bin/fm-ff-lib.sh` | No |
| 6 | Remove the refusal of each start | `bin/fm-tenant-limit.py` | No |

The list of readers in step 2 comes from a search for names of variables, so the test with a stubbed copy finds the rest.
Before step 6, the item `fm-cleanup-nested-work` is done, and a real session starts, relaunches, and ends with a cleanup.

Not proved: the function as one program part, LFS, submodules in the limit, `gh` and `no-mistakes` with a login, and `treehouse` `prune`, `destroy`, and its config file.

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
| `bin/fm-tenant-lib.sh` | `fm_tenant_collect` |
| `bin/fm-teardown.sh` | The collect at cleanup |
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
| The same with the three settings in the environment | The monitor command did not run; a nested filter still runs |
| A `.git` file that names a folder of the session | A command of the session ran; with the recorded `--git-dir`, none ran |
| A snapshot, then the base branch deleted and `gc --prune=now` outside | The shared repository lost the base; the private branch stayed complete |
| The import of that branch: quarantine, connectivity, file count, move, `update-ref` | Pass; the branch is complete in the shared repository, with the base again, and no setting changed |
| In the limit: a link into the store, `chmod`, and a write on a snapshot file | Each is refused |
| A stream of 0.6 MB with three files of 200 MB, under a 400 MB memory limit | Peak 200 MB without the threshold, 5 MB with `core.bigFileThreshold=1m` |
| A tree with 100 million file names | The count stopped at the limit in under 1 second |
| A copied object file under a different name | Git read it with no error |

Not proved: the full session mounts and the export limit in `bwrap`, a `gc` that runs while the snapshot is made, LFS, a shallow or partial clone, and `treehouse`.
The build adds a failing test first for each claim, and live cases for the limit.
