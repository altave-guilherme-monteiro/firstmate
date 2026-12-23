# 0005 - Worker types with an enforced start

Status: proposed on 2026-12-23. The build is planned.
[`../architecture/worker-types.md`](../architecture/worker-types.md) owns the design, the experiments, and the decisions on the open questions.
This record owns only the reasons.

## Context

- The worker types are text. A lead copies the text into the instructions, and most of it has no check.
- A worker session loads all skills, plugins, hooks, and rules of the user.
- The hooks of a worker are in its own copy, so the worker can change them.
- The repository is public, but the types use skills that are private.

## Decision 1 - A type is a folder with a JSON file and a text file

| Option | Advantages | Disadvantages |
|---|---|---|
| **`type.json` and `instructions.md`, selected** | The scripts already use `jq`. The text stays readable. No new dependency. | Two files for each type |
| One text file with a header, as a skill has | One file | The header is YAML, and no host has a parser for it in the scripts. |
| A plugin of Claude Code as the folder | The runtime loads it directly. | It cannot give a tool list or a write limit. It works for one runtime. A public folder would contain commands. |
| An agent file of Claude Code, with `--agent` | One file gives tools, model, and skills. | Its text [replaces the default system prompt](https://code.claude.com/docs/en/sub-agents). It works for one runtime. |

## Decision 2 - The start builds one plugin folder with copies of the selected skills

| Option | Advantages | Disadvantages |
|---|---|---|
| **A built folder with copies, selected** | The session has exactly the selected skills. It works in the tenant limit. | A changed skill needs a new start. |
| A built folder with links | No copy | The worker can change the original skill through the link. The target is not visible in the tenant limit. |
| Load each complete plugin of the user | No build step | All its other skills and hooks also load. |
| Copy the skills into the copy of the work | Simple | They are in the project files, and the worker can change them. |
| Keep the user settings and hide the other skills | No configuration of the home | The hooks and rules of the user stay. The setting that hides a skill does not apply to [an installed plugin](https://code.claude.com/docs/en/settings-reference#skilloverrides). |

## Decision 3 - The session loads the project settings, but not the user settings

Without the project source, the worker does not get the `CLAUDE.md` of the project.
A test showed that the project source can add a hook, but cannot remove a hook or lift the write limit.
The home names the private rules, skills, and hooks that a worker needs.

| Option for a user hook or deny rule that the home does not name | Result |
|---|---|
| **Refuse the start, and name it, selected** | A safety hook cannot disappear without a decision. A new user hook costs one line in the home. |
| Start, and report it | The worker already runs without the hook when the lead reads the report. |
| Copy all user hooks | The home cannot remove a hook that a worker does not need, and the list is then not selected. |

The comparison uses the complete hook entry.
A comparison of only the command would drop each hook that starts with the same program.
It also does not work for a hook without a command.
A hash would not show a reader of the file what is dropped.
The same rule applies to the local settings of the main checkout and to plugins outside the settings.
A test showed that their hooks are also lost.

The home file keeps a plugin hook with the name of the plugin and the variable for its folder.
A fixed folder would contain a version, and the hook would stop without a report some time after an update.

## Decision 4 - The runtime refuses a write first, and the system refuses it later

| Option | Advantages | Disadvantages |
|---|---|---|
| **The write limit of Claude Code, selected as the first layer** | No new code for the refusal. It works in each permission mode. | A shell command goes around it. |
| Our own hook before each tool | It could examine shell commands. | It repeats the runtime, and it cannot read what a program does. |
| The sandbox of Claude Code | It limits shell commands. | It needs `bwrap` and one more package. It does not limit the file tools, and it works for one runtime. |
| **The program of the tenant limit in a mode for writes, selected as the second layer** | It limits each process and each runtime. The program exists. | It needs `bwrap` on the host. |

The first layer gives the proof of D4 without a new package.
The second layer closes the shell route later.

## Decision 5 - The start reads the list back before the terminal exists

Claude Code ignores a damaged settings file and an absent plugin folder without an error.
A start without this check can thus give a session without limits that looks correct.
The command `claude -p /cost` gives the lists without a model call, and D5 already uses it.
It runs with all hooks off and saves no conversation. `jq` checks the real settings file separately.

## Decision 6 - One private file turns the design on

`config/worker-types.json` connects the external parts, and its absence is the step back.
A separate switch would add a state in which the design is on and the external parts are not connected.

## Decision 7 - The first version has no helper and no connector

A test showed that the helper `Explore` can write with the shell, and that a deny rule for one helper leaves the others available.
A list of permitted helpers thus needs more work, and the two first types do not need a helper or a connector.
`figma-designer`, `researcher`, and `organizer` stay as text until then.

## Decision 8 - Two types move first, and the old files stay

| Option | Result |
|---|---|
| **Add folders for `back-end` and `reviewer`, and keep the old files until T7, selected** | Present leads and their charters continue to work. A test keeps the two copies equal. |
| Move all types at once | A lead that copies the text loses the skill names, and the charters of present homes name files that do not exist. |

## Decisions on the open questions

The Orchestrator accepted all five recommendations of the design on 2026-12-23.
They are decisions of the Orchestrator, and not the word of the user.
[The design](../architecture/worker-types.md#decisions-on-the-open-questions) gives each question with its options.

1. D4 does not wait for K7.
2. A missing external skill refuses a start only with `required: true`.
3. A type can start on a runtime without limits, with a warning and a record, but not a type that cannot write the copy.
4. D4 is complete with the tool limit, and T8 comes later.
5. One lead home turns it on first, for one week, and only after the Orchestrator gives the word.

## Consequences

- A task without a type does not change.
- A home must write its necessary private hooks and rules into one file before it uses a type.
- Only Claude Code has the limits at first. Each other runtime gets the text of the type and a warning.
- A type together with a tenant is refused until both tool lists become one list.
- A type is also refused with the backend `t3code` and with a raw launch command, because the options do not reach the session.
- The gate of D5 and the check of D12 stay, and the type supplies the value of the gate.
