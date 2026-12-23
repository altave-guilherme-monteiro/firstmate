# 0004 - Tenant separation

Status: proposed on 2026-12-22. The user decided points 6, 7, and 8 on the same day.
[`../architecture/tenant-separation.md`](../architecture/tenant-separation.md) owns the design.
This record owns only the reasons.

## Context

- All sessions run as one system user, so file modes and instructions do not stop a read.
- A personal session could get to a signed-in browser and to notes with work content.
- The terminal tool, a debug port, and SSH can each start work outside a limit that covers only files.
- `bwrap` is not installed on each host, but `unshare` is.

## Options for the limit

| Option | Result |
|---|---|
| A separate system user for each tenant | Strong, but it needs administrator work on each host, and shared folders need new modes. |
| Containers | They need a service and an image for each runtime. |
| `unshare` with our own mount script | It is on each host. Our code would own the read-only mounts, the change of the root, and the return to a normal user. An error there is silent. |
| Landlock | It limits files only, and the kernel of one host is too old for it. |
| Claude sandbox settings | They limit the shell tool, but not the agent process and its other tools. |
| `bwrap` | One unprivileged program does the mounts, the process list, and the network. **Selected.** |

## Decisions

| # | Decision | Reason | Consequence |
|---|---|---|---|
| 1 | Use `bwrap`, and refuse a host without it. | It is the smallest tested tool that gives all the necessary views. | A host needs the `bubblewrap` package before a limited start. |
| 2 | Use a list of permitted paths. | A forgotten path is refused and not visible by accident. | Each necessary tool folder needs a line. |
| 3 | Give the session its own network with a relay to public addresses. | A file limit does not stop a debug port or SSH to another machine. | Git needs HTTPS, and local servers are not available. |
| 4 | Name the tenant of a Scrum Master in the private file. | The automatic recovery of a lead passes no tenant option. | A lead without a name in the file has no limit. |
| 5 | Permit only `claude`, `tmux`, and `hc`. | Real sessions prove each permitted combination. | A new combination needs a proof first. `hc` has no new start of a task at all, for any task. |
| 6 | Use one store repository for each tenant. | One history contains both folders. | The user makes the second repository before the separation is turned on. |
| 7 | A session in the limit starts no worker. | The terminal tool can start a process outside the limit. | A Scrum Master in the limit gives work for a worker to the Orchestrator. `bin/fm-spawn.sh` refuses, and no terminal socket is visible. |
| 8 | Install `bubblewrap` on each host only when the separation is turned on. | The limit is opt-in, and a start without it is refused. | No host has the limit before the user turns it on. |
| 9 | Name personal notes in the list, and never a folder with work content. | A folder with mixed notes cannot be named without its work notes. | A new note, and a new digest note, is refused until a line names it. |
| 10 | Give the session an allow list of built-in tools, and keep a deny list of the known cloud tools as a second layer. | A deny list that names tools misses a new or renamed tool: the artifact tools had other names than the list had. | The launcher shim adds `--tools=`, and each new Claude Code version needs a new examination of both lists. |
