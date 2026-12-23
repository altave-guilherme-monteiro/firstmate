# Tenant separation

Status: proposed on 2026-12-22, for task C4 of [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
[`../decisions/0004-tenant-separation.md`](../decisions/0004-tenant-separation.md) owns the reasons.
[`../configuration.md`](../configuration.md#tenant-separation-configtenants) owns the format of the private file.

## Purpose

A Scrum Master or worker session gets only the credentials and the store folder of its tenant.
The operating system applies the limit to the agent and to all its child processes.
A lead and the Orchestrator have no limit, because they serve both tenants.

## Requirements

| Identifier | Requirement | Component |
|---|---|---|
| `REQ_Tenant_StoreRead` | The session cannot read the store folder of the other tenant. | File view |
| `REQ_Tenant_CredentialRead` | The session cannot read a credential of the other tenant. | File view, environment, process view |
| `REQ_Tenant_OwnAccess` | The session can read its own folder and its own credentials. | Permitted list |
| `REQ_Tenant_UnknownRefused` | A start with an unknown tenant or without a tenant is refused before a terminal or a copy exists. | Start check |
| `REQ_Tenant_HostRefused` | A start is refused when the host, the worker runtime, or the terminal backend cannot apply the limit. | Start check |
| `REQ_Tenant_Browser` | The session cannot get to a signed-in browser. | Tool policy, network view, file view |
| `REQ_Tenant_WorkNotes` | A personal session cannot read a note that is not on its list, also not in a folder that is mainly personal. | File view |
| `REQ_Tenant_StoreRepos` | The store of each tenant is a separate Git repository, so a session has no history of the other tenant. | File view |
| `REQ_Tenant_NoWorkers` | A session in the limit starts no worker. | Start check, terminal view |
| `REQ_Tenant_Connector` | The session has only the connectors on its list. | Tool policy |
| `REQ_Tenant_Tools` | The session has only the built-in tools on the allow list. A new or renamed tool is refused by default. | Launcher shim, tool policy |
| `REQ_Tenant_Restart` | A new start of the task uses the recorded tenant. | Task record |
| `REQ_Tenant_OptIn` | Without the private file, a start does not change. | Start check |

## Structure

```mermaid
flowchart LR
  subgraph Outside[Outside the limit]
    P[Pane shell] --> L[Launcher]
    L --> X[Network relay]
    L --> R[Status relay]
    S[(Task records)]
    R --> S
  end
  subgraph Inside[Inside the limit]
    A[Agent and child processes]
    F[Permitted files]
    A --> F
  end
  L -->|starts with bwrap| A
  A -->|new terminal| L
  A -->|HTTPS| X
  A -->|status lines and busy events| R
  X --> I[Public Internet]
```

| Component | Work |
|---|---|
| `bin/fm-tenant-lib.sh` | Selects the tenant at the start, and puts the launcher in front of the agent command. |
| `bin/fm-tenant-limit.py` | Reads and checks the private file, builds the limit, and relays the terminal, the network, and the status. |
| `bin/fm-spawn.sh` | Calls the library, and writes `tenant=` to the task record. |

## File view

The session starts with an empty file system.
The launcher adds only these paths:

- The system programs, and a short list of files from `/etc`.
- The paths on the list of the tenant.
- The copy of the repository, and the Git data that the copy needs.
- The task folder, the steering inbox, the launch message, and the scripts of the Orchestrator, which are read-only.
- For a Scrum Master, its home.

The common Git folder is read-only in the limit, so a session cannot write a Git hook or configuration that Git outside runs, also not for a submodule.
Only `objects`, `refs`, `logs`, and the record of the task copy are writable.
In that record, `commondir`, `gitdir`, `config.worktree`, and `modules` are read-only, and the launcher makes an empty place for one that is absent.
`refs/replace` and `objects/info` are also read-only, so a session cannot replace a file of a commit or add an object folder of a different repository.
The session gets empty private folders for the shared `logs/` and for `logs/` of the record, so it cannot put a link where Git outside adds a line.
The launcher removes these folders when the session ends: the reflog of the session is lost, and so are stash entries older than the last one.
A commit, a new branch, a fetch, a rebase without a conflict, and a push use only the writable parts.
A Git command that needs a new file in the common folder fails.
Git locks `packed-refs` there for each removal of a reference, so these effects are known:

- A branch or a tag cannot be deleted, and `git fetch --prune` fails.
- `git rebase`, `git stash`, and `git reset` print an error about the lock and complete.
- After a conflict in `git cherry-pick` or `git rebase`, the file `CHERRY_PICK_HEAD` remains, and `git merge` refuses until the session removes it from the record of the copy.
- `git push -u` and `git config` cannot write the configuration.
- A submodule cannot be added or initialized.
- Git LFS cannot add a file, because `lfs/` is in the common folder. A fetch in a shallow copy fails, because `shallow` is there.
- `git gc` cannot write `objects/info`.

These effects come from a run with read-only folder permissions. The live cases prove the normal work in the limit.
The launch message of a session in the limit names each effect with the step to take; `fm_tenant_launch_message` in `bin/fm-tenant-lib.sh` owns the text.

A copy that has its own `.git` folder cannot commit in the limit, because that folder is the common folder.
Such a copy is therefore refused, also a Scrum Master home: at a new start of the task, at a promotion, and at the launch in the terminal.

A tenant start does not support symbolic links in the paths that the launcher gives to the session.
These are the home path, the code folder, the account folder, the paths on the list, the copy, its `.git` entry, the protected Git files, the task folder, and each start file, such as `machine-guard`.
Git reports the path of its data folder with each link resolved, and the launcher uses that path.
The start is refused when one of these paths has a link in a part of it.
The launcher opens each path one part at a time, without following a link, and mounts that open file or folder.
The first process in the limit compares each of these mounts with the device and file number of the opened file or folder, before the command runs.
When one is different, or when `bwrap` cannot mount it, the start stops.
A link inside a folder that the session sees, for example in a tool folder, is not such a path.

A new credential that is on no list is therefore not visible to a session of either tenant.
A new store folder and a new digest note in a folder that is not on the list are also not visible.

The start is refused when a private path of one tenant is equal to, contains, or is in a path of the other tenant.
The start is also refused when a path contains the home folder of the user, or is a symbolic link.

### Context store

The history of one Git repository contains the notes of both tenants.
The store thus has two repositories, one for each tenant. The user decided this on 2026-12-22.
Each repository keeps the top folder of its tenant (`work/` or `personal/`), so the keys do not change.
Each list has a `write=` line for the repository of its own tenant, and no line for the other one.
`bin/fm-context.sh` operates in the limit, because the `path=` of its configuration is the repository of the tenant.
A session of one tenant cannot read the objects, the history, or the folders of the other repository.
The start refuses a configuration where one store repository is on the lists of two tenants.

### Personal notes with work content

A personal note folder can contain notes with work content, for example a digest of work mail.
The list names what a personal session can read, and nothing else is visible.
The rules for the list are:

1. Name a note folder only when each note in it, now and later, is personal.
2. A folder with mixed notes is not named. The list names its personal notes, one `read=` line for each file.
3. A note with work content has no line.

A new note is thus refused until a line names it.
This includes a new digest note, also in a folder that has other notes on the list.
A digest in a note or folder that is on the list is visible, so the digest writer must write only to a note or folder that is not on the list.
A note that a program replaces by a rename is a different file, and its line then shows the old file. Name such a note by its folder, in a folder with only personal notes.

## Process, environment, and terminal

- The session has its own process list. It cannot see the environment, the open files, or the memory of a process outside.
- The environment is cleared. Only a fixed list of names without credentials passes.
- The session has a new terminal, so it cannot put input into the pane shell.
- The sockets of the terminal tool, the SSH agent, the desktop, and the system manager are not visible.
- When the agent stops, all its child processes stop.

## Network

The session has its own network, without an interface to the host.
A relay outside accepts only the `CONNECT` method on port 443, and plain HTTP requests are refused.
It refuses each address that is not public, and each address of the host itself.
The local debug port of a browser, a local server, and the private network are thus not available.
This also stops an SSH login to another machine of the user, where no limit applies.
Git must use HTTPS in the limit, because SSH does not pass.

## Browser and connectors

- The profile folder, the debug port, and the local sockets of the browser are not visible.
- A browser command-line tool can start, but it has no profile, no sign-in, and no route to a browser outside. The list must not name a browser profile folder.
- The relay refuses the hosts of the remote browser bridge.
- The `claude` command in the limit is a launcher shim that passes one `--tools` list: the allow list, or the tools that are in the allow list and also in the `--tools` values of the command. The session thus has only these built-in tools at most: `Agent`, `Bash`, `Edit`, `Glob`, `Grep`, `NotebookEdit`, `Read`, `Skill`, `ToolSearch`, `WebFetch`, `WebSearch`, and `Write`. A tool that is new, renamed, or not on the list is refused by default. The runtime always adds the tool `EndConversation`, which only ends the session. The deny rules do not remove it, and it has no effect outside the session. This keeps closed each tool that publishes, shares, schedules, or sends to the cloud or to another session, such as the artifact tools, the project tools, the notification tool, the cron tools, and the remote trigger.
- A managed settings file, which the session cannot change, is the second layer. It denies the browser tools and each known cloud tool by its real name. It applies to each `claude` process in the limit, also to a child process that a session starts with its own flags.
- The same file permits only the connectors that the list names with `mcp=`, by address. A new connector is thus refused.
- The office mail connector is therefore not available, and the listed personal mail and calendar connectors stay.

A child `claude` process that starts through the shim keeps the same limit. A child process that starts by its full path reads the same managed file, but its own `--tools` flag can widen its built-in tools. The deny names of the second layer then still refuse the known cloud tools. A cloud tool with a new name is thus closed for the main session and open for a child process that a hostile session starts by its full path with its own flag. The shim and the deny list must be examined again for each new Claude Code version, and the live test compares the tool list of a session with the allow list and fails for a tool outside it.

## Status

The task record folder contains records of both tenants, and scripts outside execute some of its files.
The session thus gets a private folder in its place.
The launcher copies complete status lines, turn ends, and busy events of this task to the real records.
It writes only the files of its own task.

## Supported combinations

| Part | Permitted | Refused |
|---|---|---|
| Worker runtime | `claude` | All others. Their login files, connectors, and browser tools have no proof in the limit. |
| Launch command | The template of the runtime | A raw command, because its content is unknown |
| Terminal backend | `tmux`, `hc` | `t3code`, because its server starts the agent. All others, because the detection of a running agent has no proof there. |
| Host | Linux with user namespaces and a `bwrap` that has `--ro-bind-fd` | A host without them, and a host with its own managed settings of Claude |
| Lead on another machine | - | A Scrum Master on a remote route |
| Delivery mode | All others | `local-only`, because its done writes to the task record, which is read-only in the limit. The start, a new start, and a promotion are refused. |

The `bwrap` option `--ro-bind-fd` is in upstream 0.10.0, with a backport in 0.6.3 (https://github.com/containers/bubblewrap/releases).
The start check tests that the option exists, and not the version number, because some distributions add it to an older version.
The option alone is not sufficient: such a version can read the path of the opened file again and mount a different file, with no error.
The comparison in the limit stops that start.

Real sessions prove `tmux` and `hc`.
The proof of a new start of an existing task is from `tmux` only.
`bin/fm-control.sh` refuses a new start of any task on `hc`, because `hc` has no recovery-grade agent state. No tenant task can thus be started again there, and the refusal is part of the proof.

The account of the session must be a configuration folder of its own on the `write=` list.
The default folder is refused, because it contains the sessions of all agents.

## Routes to the other tenant

| Route | State | How |
|---|---|---|
| Files of the other tenant | Closed | They are not on the list. |
| Paths in the environment, and inherited variables | Closed | The environment is cleared. |
| SSH agent and other agent sockets | Closed | The sockets are not visible. |
| `/proc` of other processes | Closed | The session has its own process list. |
| Symbolic links | Closed | A link to a path outside has no target in the session. |
| Git history of the store | Closed | See "Context store". |
| Other copies of the store, and old sessions | Closed for files | They are not on the list. |
| Terminal tool and system manager | Closed | The sockets are not visible. |
| Input into the pane shell | Closed | The session has a different terminal. |
| Browser profile, debug port, and local sockets | Closed | See "Browser and connectors". |
| SSH to another machine | Closed | The relay refuses private addresses and port 22. |
| Hard link in a permitted folder | **Open** | A process outside can link a private file into a permitted folder. |
| Scripts outside that use files of the session | **Open** | A process outside runs Git and scripts on the copy and on the Scrum Master home. A hostile session can prepare content that such a process executes. The common Git folder is read-only, so the session cannot write a Git hook or configuration there, which decreases this risk. The files of the copy stay a route, and so does the record of the copy, for example a rebase list that contains commands. |
| Links in the writable parts of the Git folder | **Open** | A link that the session puts at `index`, `FETCH_HEAD`, or `COMMIT_EDITMSG` of the record, or at a folder in `refs/` or `objects/`, makes Git outside write a file outside the repository, and the session selects a part of the text. This route is proved with real Git. Until it is closed, the code refuses each start, relaunch, and promotion in the limit, and no environment value, option, or file turns this refusal off. A [private Git record for each session](tenant-private-git.md) closes it, in its own change. |
| Branches | **Open** | `refs` is shared, so a session can move each branch, also `main` and `origin/main`. |
| The cloud side of the model account | **Open** | The login of the session can get to the cloud sessions and connectors of the same account. The tool policy refuses the tools, but not a direct request with the login. Use a separate account for each tenant. |
| A lead that sends data | **Open** | A lead sees both tenants, and its charter is the only control. |
| Public servers | **Open** | The network access stays: the relay permits each public address on port 443, so a service of the other tenant with a public address and no login is available, and a session can send data to a public server. |
| Virtual socket to Windows on a WSL host | **Open** | This socket type ignores the network view. The files and sockets for Windows programs are not visible. |
| A defect in the kernel | **Open** | The host and the session share one kernel. |

The separation is thus not complete.
It stops each direct read, and it does not stop all hostile content.

## Effect on a Scrum Master

A Scrum Master or worker in the limit starts no worker. The user decided this on 2026-12-22.
Two parts enforce it:

- The sockets of the terminal tools are not visible, so no terminal or copy can be made.
- The limit sets `FM_TENANT_LIMITED` in the environment, and `bin/fm-spawn.sh` refuses at its first line when the variable is set. The refusal is a clear message. The first part stays when a hostile session unsets the variable.

A Scrum Master thus gives the work for a worker to the Orchestrator, or it does the work in its own session.
A later start service outside the limit can remove this restriction.

## Early stop, memory group, and control

A limited worker keeps the controls of the fleet:

- **Memory group.** On `hc`, the terminal starts in the slice of the home, and the limit keeps the slice and the oom score adjustment of its launch, because the processes in the limit are children of the launch.
- **Launch mark.** The mark `FM_AGENT_LAUNCH` and the task environment pass to the agent in the limit.
- **Early stop.** The agent runs on its own terminal in the limit, not on the recorded terminal. For a task with a tenant, `bin/fm-early-stop.sh` thus accepts an agent with both marks that is below the process of the recorded terminal. The agent of a task without a tenant must still be on the recorded terminal.
- **Control.** On `hc`, `bin/fm-control.sh` looks for the mark below the foreground process of the terminal also, so `interrupt`, `exit`, and `relaunch` work.

The early stop kills the agent and its child processes, and the limit then ends with them.

## Proof

[`../../tests/fm-tenant-limit.test.sh`](../../tests/fm-tenant-limit.test.sh) proves the start checks and the limit with test data.
[`../../tests/fm-tenant-live-e2e.test.sh`](../../tests/fm-tenant-live-e2e.test.sh) starts a real `claude` worker with test data.
It does each read in the limit and without the limit.
It also lists the built-in tools of each session and compares the list with the allow list, tries to publish a test artifact in the limit, and runs a skill.
The data are two store repositories, test credentials with marker text, a test browser profile with a local test page, a mixed note folder, and a digest note with a marker.
Each real session also tries to start a worker.
[`../../tests/fm-tenant-early-stop-live.test.sh`](../../tests/fm-tenant-early-stop-live.test.sh) starts a real limited worker on `tmux` and `hc`, then checks the launch mark, the memory group, `interrupt`, `exit`, `relaunch`, and the early stop with test measurements.
