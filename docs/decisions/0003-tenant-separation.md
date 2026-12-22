# 0003 - Tenant separation

Status: proposed on 2026-12-22.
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
| 5 | Permit only `claude`, `tmux`, and `hc`. | All three use one launch command in a pane shell, and the login and tools of `claude` have a proof. | A new combination needs a proof first, and `hc` needs a live proof before use. |
| 6 | Recommend one store repository for each tenant. | One history contains both folders. | The user decides before the store is made. |
| 7 | Give no terminal tool to the session. | It can start a process outside the limit. | A Scrum Master in the limit cannot start a worker. |
