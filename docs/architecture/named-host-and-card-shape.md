# `named-host` and `card-shape`

This page is the design of two checks of task D12 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
`card-shape` is accepted and built.
`named-host` is proposed and not built.

## Purpose

Two rules of a worker type must not depend on the memory of an agent.
A tracker card has the mandatory template, and a task reaches only the hosts that its contract names.
Both checks are opt-in: a home without a tracker, and a task without a host list, do not change.

## `card-shape`

| Question | Design |
|---|---|
| Where does it run? | In `bin/fm-youtrack.sh`, before the network call of a request that creates a card. It is not a session hook, so each caller of the client gets it. |
| What is the template? | Only what `AGENTS.md` section 7 states. The header of `bin/fm-card-shape.sh` owns the exact checks. |
| What does a refusal look like? | Exit status 2, one line for each missing part with the necessary form, and no network call. |
| What happens when it cannot run? | The card is refused. |

It does not see a request through another program, a tracker tool of a session, or the web page.
A card that gets its text in a second request is not examined.
Some layouts of a good card stay refused, for example an identifier as a heading with its sentence on the next line, a `Given` in a `Background`, or two `REQ_` names on one line.

## `named-host`

### Source of the hosts

The task contract gets the optional list `limits.hosts`.
Each entry is one host name or address, without a pattern.
It is the one optional member of `limits`: `write`, `hidden`, and `forbidden` stay necessary, so each present contract stays valid.
[`worker-contract.md`](worker-contract.md) owns the form of the contract.

| Task | Start |
|---|---|
| A contract with the list | A Claude worker or scout gets the hook with this list. An empty list permits no host. |
| A contract with the list, another runtime | One warning line, and no hook |
| Type `devops` without the list | Refused |
| No contract, or another type without the list | No change |
| A contract or a list that cannot be read | Refused |

A `devops` task without a remote host writes the empty list `[]`.
A task without a contract has no known type, so the refusal does not apply to it.
The list is fixed at each start.
A changed contract applies at the next start of the task.

### Match

The check takes the host out of the argument, and compares its text with each entry.
It removes the user, the port, the `ssh://`, `scp://`, `sftp://`, or `rsync://` scheme, and the brackets of an IPv6 address where the program permits them.
No name is resolved.
Capital letters, a full stop at the end, and an address in place of a name thus do not match.

### Hook

The start adds a `PreToolUse` hook for the shell tools to the settings of the worker.
The hook uses the shell lexer of `bin/fm-arm-command-policy.mjs`.

- It examines `ssh`, `scp`, `sftp`, and remote `rsync`, also behind another command, in a second command of the line, and in a nested shell.
- A jump host and a `HostName` option must be named.
- It refuses a route that can add a host: a proxy or local command, a forward, another transport program, and a configuration file other than `/dev/null`.
- It refuses a host that it cannot read, such as a variable.
- A refusal has exit status 2 and names the host and the list.
- When the hook cannot run, it refuses each shell command.

### Limits

The hook reads the text of a command. It is not a network limit.
The hook is in a settings file in the copy of the work, and nothing prevents a change of that file by the worker.
A script file, an alias, a program that opens its own connection, a `git` address, and a configuration file of the user that changes a name all pass.

## Proof

`tests/fm-card-shape.test.sh` has cases for each refusal and for usual layouts of a card, with a test program in place of the tracker.
`named-host` needs the same for hosts, with test names only.
No test connects to a host or to a tracker.
