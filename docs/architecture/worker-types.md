# Worker types

Status: proposed on 2026-12-23. The parts of the tasks T1 to T4 are active, and the other parts are planned.
This document is the design of task D4 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the form of a type folder, the start of a worker with a type, and the refusal of a write.
[`agent-hierarchy.md`](agent-hierarchy.md#worker-types---partial) owns the list of the types.
[`worker-contract.md`](worker-contract.md) owns the contract and the end of a turn.
[`../decisions/0005-worker-types.md`](../decisions/0005-worker-types.md) owns the reasons for the choices.

## Summary

- A type is a folder with two files: `type.json` for the start script, and `instructions.md` for the worker.
- The start script builds one private folder for the session, with only the selected skills, the rules, and the settings.
- The runtime then loads that folder, and it does not load the settings of the user.
- Before the terminal exists, the start script reads the list of skills and tools back from the runtime, without a model call.
- The start is refused when a hook or a deny rule of the user would disappear without a decision.
- The file tools refuse a write outside the permitted folders. A shell command can still write there, until the system limit is on.
- A task without a type starts as it does today, and one file turns the design off.

```mermaid
flowchart LR
  T[Type folder<br/>public] --> B[Build of the<br/>session folder]
  H[Home configuration<br/>private] --> B
  P[Skills of the repository] --> B
  B --> R{List from the runtime<br/>agrees with the type?}
  R -->|no| X([Refuse the start,<br/>and name the difference])
  R -->|yes| W([Start the worker])
  W -->|file tool writes<br/>outside the list| N([Refused by the runtime])
```

## What exists now - Planned changes

| Present mechanism | Owner | Decision | Reason |
|---|---|---|---|
| Instruction files of the types | [`../fork/worker-types/`](../fork/worker-types/shared.md) | Join | A file becomes `instructions.md` in the folder of its type, and the model, effort, and skill lines go to `type.json`. Three types [stay as text](#types-that-stay-as-text) at first. |
| Global rules | [`shared.md`](../fork/worker-types/shared.md) | Keep | The start script reads the file, so a lead does not copy it. |
| Session settings in the `--settings` option | `bin/fm-spawn.sh` | Join | The option takes one value. A worker with a type gets one settings file, as a lead has today. |
| Hooks in `.claude/settings.local.json` of the copy | `bin/fm-spawn.sh` | Replace, only for a task with a type | The worker can change that file, and a change is active immediately. |
| `activity` and `resource-guard` hooks | `bin/fm-spawn.sh` | Join | The same entries go into the settings file. |
| `skill-gate` (D5) | [PR 36](https://github.com/guilherme-r-monteiro/firstmate/pull/36), not merged | Join | The type supplies the value of the gate. See [Hooks](#hooks). |
| `commit-check` (D12) | [PR 31](https://github.com/guilherme-r-monteiro/firstmate/pull/31), not merged | Keep | It is a Git hook and not a session hook, and it is already outside the copy. |
| Excluded tools | `config/crew-exclude-tools` | Keep | It removes a tool from each worker of a home. A type gives the list of permitted tools, and the exclusion wins. |
| Brief additions of a home | `config/brief-include.md` | Keep | They are standing instructions for each task. They are not the rules of one type. |
| Plugins, skills, hooks, and rules of the user | Settings of the user | Replace, only for a task with a type | The session does not load them. The home names the necessary ones. |
| `secret-scan` and `product-design-gate` | Settings of the user | Join | They are private hooks. The home gives them to the session, and the start [refuses](#hooks-and-deny-rules-of-the-user) when one is absent. `skill-gate` does not replace `product-design-gate`, because it does not see a write through a connector. |
| Tenant limit | [`tenant-separation.md`](tenant-separation.md) | Join | It already gives a tenant session a file view. The system limit for writes uses the same program. |

## Type folder

The folder is `docs/fork/worker-types/<type>/`.

| File | Content | Owner of the file | Reader |
|---|---|---|---|
| `type.json` | What the start script needs | The fork, through a PR | `bin/fm-worker-type.sh` |
| `instructions.md` | Work, rules, limits, proof, and result form of the type | The fork, through a PR | The worker |
| `../shared.md` | The global rules, one time for all types | The fork, through a PR | The worker |

- The folder contains no skill. A public skill stays in `.agents/skills/`, and `type.json` names it.
- The folder contains no command and no path. A hook is a name from a fixed list, and the start script owns its command.
- The start script reads the folder from its own code root, never from the copy of the worker.
  A worker on this repository can thus not change its own type.

### Fields of `type.json`

| Field | Necessary | Form | What breaks without it |
|---|---|---|---|
| `schema` | Yes | `fm-worker-type.v1` | A later form cannot be distinguished. |
| `name` | Yes | The name of the folder | A copied folder keeps the old name in the contract. |
| `version` | Yes | An integer from 1. Each change of the folder adds 1. | The contract field `type` has no version. |
| `model`, `effort` | Yes | A text, and `low`, `medium`, `high`, or `xhigh` | The session gets the default of the runtime, because it does not load the user settings. |
| `delivery` | Yes | One or more of `pr`, `branch`, `document`, and `page` | A researcher can start as a change. |
| `skills` | Yes | A list. See the next table. | The session has no skill list. |
| `tools` | Yes | Names of built-in tools of Claude Code | Each tool stays, also a new one. |
| `hooks` | Yes | `skill-gate` and `commit-check`. A later task adds its own name. | The start does not know which check the type needs. |
| `limits.write` | Yes | `task`, and optionally `copy` | A reviewer can change the work. |
| `limits.forbidden` | Yes | A list of texts | The contract field `limits.forbidden` has no source. No machine enforces these texts. |

| Field of a skill | Form |
|---|---|
| `name` | The name of the skill |
| `from` | `repo` for `.agents/skills/<name>`, or `home` for an external skill |
| `open` | `first`, `ui`, or `end` for `skill-gate`, and `any` for a skill that no check forces |
| `required` | `true` refuses a start without the skill. `false` starts and reports. |

- An unknown field is refused, so a typing error does not disappear.
- Three skills at most have a value different from `end`. They become the field `skills` of the contract.
- `task` is the data folder of the task. Each type needs it for its result.
- `Agent` is not permitted in `tools`, so a type has no helper in the first version. See [Types that stay as text](#types-that-stay-as-text).
- `quality`, `budget`, and `limits.hidden` of the contract are not in the type.
  `instructions.md` owns the proof, the budget waits for measurements, and the tenant owns the hidden data.

Valid `type.json`, for the folder `back-end`:

```json
{
  "schema": "fm-worker-type.v1",
  "name": "back-end",
  "version": 1,
  "model": "sonnet",
  "effort": "low",
  "delivery": ["pr", "branch"],
  "skills": [
    { "name": "ponytail", "from": "home", "open": "first", "required": false },
    { "name": "engineering-standard", "from": "home", "open": "any", "required": false },
    { "name": "ponytail-review", "from": "home", "open": "end", "required": false }
  ],
  "tools": ["Bash", "Edit", "Read", "Skill", "WebFetch", "WebSearch", "Write"],
  "hooks": ["skill-gate", "commit-check"],
  "limits": {
    "write": ["copy", "task"],
    "forbidden": ["Change a user interface", "Change a shared database or a running environment"]
  }
}
```

A skill of the repository has `from: repo`, for example in the type `systems-architect`:

```json
{ "name": "codebase-graph", "from": "repo", "open": "first", "required": true }
```

The complete valid folder `back-end` also has this `instructions.md`:

```markdown
### Worker type: back-end

Work: services and contracts.

#### Rules

- Keep the layer boundaries of the project.
- A contract change needs its document in the same PR.
- Run the format, lint, and fast test commands of the project before each commit.
- After three failed fixes of one fault, stop and report `blocked` with the evidence.
- Check each review finding against the code before you fix it. Report a wrong finding, with the reason.
- Do not weaken, skip, or delete a test or a check to make a change pass. Ask first.

#### Limits

- Change no user interface.
- Do not change a shared database or a running environment.

#### Proof

- An end-to-end test in a running environment, with its log.
- The check results of the project.

#### Result

- `delivery` is the PR.
```

Invalid `type.json`, for the folder `reviewer`:

```json
{
  "schema": "fm-worker-type.v1",
  "name": "reviewer",
  "version": "1",
  "model": "opus",
  "effort": "medium",
  "delivery": ["document"],
  "skills": [
    { "name": "playwright-cli", "from": "/home/me/skills/playwright-cli", "open": "first", "required": false }
  ],
  "tools": ["Agent", "Bash", "Read", "Skill"],
  "hooks": ["./check.sh"],
  "limits": { "write": [], "forbidden": ["Edit the work"] },
  "plugin": "ponytail"
}
```

It is refused for six reasons:

1. `version` is a text.
2. `from` is a private path in a public file.
3. `tools` names `Agent`.
4. `hooks` contains a command.
5. `limits.write` has no `task`, so the reviewer cannot write its result.
6. `plugin` is not a field.

### Types that stay as text

The first version has no helper and no connector.
A type that needs one of them stays a text that the lead copies, as today:

| Type | Needs |
|---|---|
| `figma-designer` | The Figma connector |
| `researcher` | A helper, when its external skill `deep-research` gives work to helpers |
| `organizer` | The connectors of its sources, for example mail and calendar |

A later version needs these parts first:

- **Helper:** a deny rule for each helper that is not selected, and a comparison of the `agents` list before the terminal exists.
  `Explore` has no file tool that writes, but it has the shell, and it wrote a file in the copy (X19). It is thus not a read-only helper.
- **Connector:** a name in the type, its address in the home, and a comparison of the connector list.

## Private configuration of a home

`config/worker-types.json` is local and not in Git.
It has two functions: it turns the design on, and it connects the external parts.
A lead home does not inherit it.

| Public, in the type folder | Private, in the home |
|---|---|
| The name of an external skill, and when it must open | The folder of that skill |
| The global rules of the fork | The additional rules of the user |
| The names of the hooks | The additional hooks and deny rules of a typed worker, and the list of the hooks of the user that a worker does not need |

Only the user turns this design on, in each home.
The user does this when they write `config/worker-types.json`.
No start, worker, or update writes this file.

Valid `config/worker-types.json`:

```json
{
  "schema": "fm-worker-home.v1",
  "skills": {
    "ponytail": "/home/me/skills/ponytail",
    "ponytail-review": "/home/me/skills/ponytail-review",
    "engineering-standard": "/home/me/skills/engineering-standard"
  },
  "rules": ["/home/me/rules/worker-rules.md"],
  "claude": {
    "hooks": {
      "PreToolUse": [
        { "matcher": "Write|Edit|Bash", "hooks": [{ "type": "command", "command": "/home/me/hooks/secret-scan.sh" }] }
      ]
    },
    "pluginHooks": {
      "guard@example-plugins": {
        "PreToolUse": [
          { "matcher": "Write", "hooks": [{ "type": "command", "command": "${CLAUDE_PLUGIN_ROOT}/hooks/scan.sh" }] }
        ]
      }
    },
    "permissions": { "deny": ["Bash(git push --force *)"] }
  },
  "dropped": {
    "hooks": {
      "Stop": [
        { "matcher": "*", "hooks": [{ "type": "http", "url": "http://localhost:9000/sound" }] }
      ]
    },
    "preToolUse": ["sound-notice"],
    "plugins": ["guard@example-plugins", "notes@example-plugins", "status@skills-dir"]
  }
}
```

Invalid `config/worker-types.json`: a path is relative, and `claude` contains a key that can lift a limit.

```json
{
  "schema": "fm-worker-home.v1",
  "skills": { "ponytail": "skills/ponytail" },
  "claude": { "permissions": { "allow": ["Bash"], "deny": [] } }
}
```

- `claude` permits only `hooks`, `pluginHooks`, and `permissions.deny`. These can add a refusal, and they cannot remove one.
- `dropped` contains each hook or plugin of the user that a worker does not get.
  `dropped.preToolUse` selects each hook of the user that runs before a tool and that a worker does not get.
  A different dropped hook has its event and its complete content, so a reader of the file sees what is dropped.
  `dropped.env` lists by name each key of an `env` block that the home accepts as absent.
  No entry drops a deny rule.
- The file contains no secret. The login stays in the account folder, and the present account settings select it.
- A user with a login in the user settings, for example in `apiKeyHelper` or `env`, cannot use a type at first. See [Limits of this design](#limits-of-this-design).

### Hooks and deny rules of the user

A typed session loses no deny rule and no ask rule of the user, and no hook of the user that runs before a tool without a decision.
Before the terminal exists, the start reads each source that a worker loads today and that a session with a type does not load:

| Source | What the start reads |
|---|---|
| The user settings of the selected account | Hooks, deny rules, and enabled plugins |
| `.claude/settings.local.json` of the main checkout, which a linked copy also loads (X27) | Hooks, deny rules, and enabled plugins |
| Each folder with `.claude-plugin/plugin.json` below `skills/` of the account folder (X27) | The plugin, as `<name>@skills-dir` |
| Each plugin folder below `plugins/synced/` of the account folder | The plugin, as `<name>@synced` |

Two entries go into the session without a decision of the home:

| Entry | What the session gets |
|---|---|
| Each deny rule of the user settings and of the local settings | The rule, also when the home file does not name it |
| Each ask rule of these two files | The rule, as an ask rule |
| Each `PreToolUse` hook of these two files, and of each plugin that is on | The hook, unless `dropped.preToolUse` selects it |

A rule of the user settings such as `Read(/x)` names a path below the account folder.
A rule of the local settings such as `Read(/x)` names a path below the copy.
The session settings are in a different folder, so the start writes each such rule with its absolute path, `Read(//<folder>/x)`.
This applies to the tools `Read`, `Edit`, `Write`, `MultiEdit`, `NotebookEdit`, `Glob`, and `Grep`.
Each other rule keeps its text.

An ask rule holds also when the worker runs without permission prompts.
Claude Code 2.1.357 did not run a matched command with `--dangerously-skip-permissions` and with `--permission-mode auto`.
A worker in a terminal waits at the prompt until a person answers it.

A hook gets its name from the program of its command, never from an argument, a quoted value, or an assignment:

| Hook | Name |
|---|---|
| A command whose program is a script file | The file name without folder and extension: `secret-scan` for `/home/me/hooks/secret-scan.sh` |
| A shell or interpreter before a script file | The file name of the script: `secret-scan` for `bash /home/me/hooks/secret-scan.sh` |
| A different program | The program name: `guard` for `guard --mode bash` |
| A command without a clear program, and each hook that is not a command | Its place: the source, the event, and the two positions, for example `user:PreToolUse[0][0]` |
| A hook of a plugin | The plugin and the name above: `guard@example-plugins:scan` |

A program is not clear when the command starts with a shell word such as `cd` or `command`, or with an assignment that has a quote or a substitution.
The sources are `user`, `local`, and the name of a plugin.

Each entry of `dropped.preToolUse` must select exactly one hook.
An entry is a name or a place, and each hook has a place.
When a name fits two hooks, the start and the relaunch are refused, and the error gives the place of each one.
The start prints the names of the hooks that run and of the hooks that it removes, and writes them to the status file.
It also prints each entry that fits no hook.
No output and no status line has the text of a hook command.

The start compares each other entry with the home file:

| Entry | Unit of the comparison | The home file must contain |
|---|---|---|
| A hook of a different event, also without a command | Event, matcher, and the complete entry of one hook, with sorted keys | The same unit in `claude.hooks` or in `dropped.hooks` |
| A plugin that a settings file does not turn off | Its name with its source | The name in `dropped.plugins`, because a plugin can contain a hook |
| Each key of an `env` block of these two settings files | The name of the key | The name in `dropped.env`, which accepts that the session does not get the key |

The session gets no value of an `env` block, and the start prints no value.

The start is **refused** for each entry without a decision.
A refusal never prints a secret of the user. It therefore prints no complete entry:

| Entry | What the error prints |
|---|---|
| A hook | The event, the matcher, the type, and the names of the header fields without values |
| The address of an HTTP hook | The scheme and the host, without the user, the path, and the query |
| The command of a command hook | Only the name of the hook, when it has one |
| A key of an `env` block | The name, without the value |

The home copies a complete entry from its source file:

```text
error: config/worker-types.json has no decision for 1 entry of the user settings
  Stop hook  {"matcher":"*","type":"http","url":"http://localhost:9000"}
    include in claude.hooks.Stop, or drop in dropped.hooks.Stop
  This output shows no complete entry. Copy a complete entry from its source file.
  The home decides. A worker does not change this file.
  To continue this task without a type: bin/fm-control.sh <task> relaunch --worker-type none
```

- For a first start, the last line says to start without `--worker-type`.
- A new hook of the user for a different event refuses the next start until the home decides. A plugin update alone does not, because the name has no version.
- A hook in `claude.hooks` runs for each project of the home. A hook from the local settings runs for its project only.
- A source that is damaged or not readable also refuses the start and the relaunch, before a terminal exists.
  This includes a file without read rights, a folder without search rights, and a damaged hook file of a plugin that is on.
- An absent settings file has no entries: the user has no rule and no hook there, so the start continues.
- The start reads only these entries. It never writes one of these sources.

#### Hooks of a plugin

A session with a type loads no plugin of the user, so each plugin needs its name in `dropped.plugins`.
Its `PreToolUse` hooks stay in the session, unless `dropped.preToolUse` selects them.
The home keeps a hook of a different event with an entry in `claude.pluginHooks`, below the name of the plugin with its source.
The error prints both lines:

```text
error: config/worker-types.json has no decision for 1 entry of the user settings
  plugin guard@example-plugins
    drop, in dropped.plugins:  "guard@example-plugins"
    To keep its hook, add it also in claude.pluginHooks["guard@example-plugins"].PostToolUse, with the complete entry of its hook file:  {"matcher":"Write","type":"command","command":"log"}
```

- The start reads the hooks from `hooks/hooks.json` and from `plugin.json`, where they are inline or in a named file.
- The home file keeps the variable `${CLAUDE_PLUGIN_ROOT}`, because the folder of a plugin contains its version and changes with an update.
- At each start, `claude plugin list --json` gives the present folder of the plugin (X28).
  The start writes that folder in the place of the variable, only into `settings.json` of the session.
  It also gives the variable to the process of the hook, because Claude Code does not do so for a hook from the settings (X29).
- An entry in `claude.hooks` with the variable or with a folder of the plugin cache is refused, because it would name one version.
- An entry with a different plugin variable, for example `${CLAUDE_PLUGIN_DATA}`, is refused, because the session has no value for it.

The start is **refused** when the plugin is absent or off, or when its folder is absent.
It is also refused when a file that the entry names is absent.
The error names the hook and the entry to change:

```text
error: the hook PreToolUse of guard@example-plugins cannot run: hooks/scan.sh is absent in version 2.0.0
  Change this entry of config/worker-types.json, in claude.pluginHooks["guard@example-plugins"].PreToolUse:
    {"matcher":"Write","type":"command","command":"${CLAUDE_PLUGIN_ROOT}/hooks/scan.sh"}
  The home decides. A worker does not change this file.
  To continue this task without a type: bin/fm-control.sh <task> relaunch --worker-type none
```

## Start of a worker with a type

`bin/fm-spawn.sh --worker-type <type>` selects the type.
The task record keeps `worker_type=<type>@v<number>`, and a new start of the task uses it.
When the task has a contract, the type comes from its field `type`, and a different option is refused.
Only the value `worker@v1` and an absent field give no type, and each other value needs a type folder.

The start refuses `--worker-type` in these cases, because the limits would not reach the session:

- The terminal backend is `t3code`. Its server starts the agent, and it does not use the start options.
- The launch command is a raw command, because its content is unknown.

These two facts come from the code of `bin/fm-spawn.sh` and were not run.

`bin/fm-worker-type.sh build` writes `state/<id>.worker-type/`:

| Part | Content | Option for Claude Code |
|---|---|---|
| `plugin/` | A copy of each selected skill folder | `--plugin-dir` |
| `rules.md` | `shared.md`, `instructions.md`, the rules of the home, the missing skills, and the project skills that are off | `--append-system-prompt-file` |
| `settings.json` | Session keys, hooks, and limits | `--settings` |
| `skills.txt` | The skills that the runtime reported | Read by `skill-gate` |
| `kept-hooks.json` | The `PreToolUse` hooks of the user, the home, and the plugins, without the hooks of the start script | Read by the tenant limit |

The start adds three options: `--setting-sources project`, `--tools=<list>`, and `--strict-mcp-config`, which loads no connector.

`settings.json` contains:

| Key | Value | What breaks without it |
|---|---|---|
| `feedbackDrafts`, `attribution` | As today | The present behavior changes. |
| `skipDangerousModePermissionPrompt` | `true` | The session waits at a warning, and its first answer is "No, exit". The key was in the user settings. |
| `disableAllHooks` | `false` | A settings file of the project can turn all hooks off. |
| `disableBundledSkills` | `true` | Sixteen skills of Claude Code stay in the list. |
| `skillOverrides` | `off` for each skill that is not selected | The skills of the project stay in the list. |
| `autoMemoryEnabled` | `false` | Notes of the account can enter the session. |
| `hooks` | The [hooks](#hooks) | No check runs. |
| `permissions` | The [write limits](#refusal-of-a-write) | No write is refused. |

### Rules of the project

`--setting-sources project` keeps the `CLAUDE.md` of the project, and also its settings and hooks.
Without `project`, the worker does not get the rules of the project.
The project cannot lift a limit of the start, because the `--settings` value has priority and refusals add up.

- The skills of the project are off, also when the rules of the project require one.
- `rules.md` therefore names each one with its path, and the worker can read its file.

### Check before the terminal exists

The check has two parts, because the first part reads a copy of the settings.

**Part 1, the lists.** The start runs `claude -p /cost` in the copy, with the options of the start and these differences:

- `--settings` names a copy of `settings.json` with `disableAllHooks: true`.
  Without this, the hooks of the start and of the project run before the worker exists.
  A slow hook can then use the complete time limit.
- `--no-session-persistence` prevents a saved conversation in the account folder.
- The command gets the account and the task environment of the launch.

This command makes no model call, and it took 0.3 seconds in the test.
Its first message gives the version, the skills, the tools, and the connectors.

**Part 2, the settings.** `jq` reads the real `settings.json` again.
It compares each key, each deny rule, and each hook with the expected value, and it refuses an unknown key.
This is necessary because an incorrect key name gives correct lists and no warning.

| Result | Action |
|---|---|
| The lists agree | Start |
| An additional skill | Turn it off in `skillOverrides`, and ask one more time. Then refuse if it stays. |
| A selected skill is absent | Refuse, and name the skill |
| An additional tool or connector | Refuse, and name it |
| The version is older than 2.1.314 | Refuse, because the write limit does not exist there |
| The settings do not agree in part 2 | Refuse, and name the key |
| No answer in 30 seconds | Refuse, and say that the runtime did not answer |

- For a new start of a task, the build and the check are complete before the old agent stops. After a refusal, the old agent continues.
  `bin/fm-control.sh` does this step, because the old agent stops before `bin/fm-spawn.sh` runs.
- This check is necessary. Claude Code ignored a damaged settings file and an absent plugin folder without an error.
- The list does not contain a skill with `user-invocable: false`.
  The start thus reads that key from the selected skills, and it does not expect them in the list.
  It also reads the skill folders of the project, and it turns off each one that is not selected.

### Missing skill

| Skill | Start | Report |
|---|---|---|
| `required: false`, and the home has no line for it | Continues | A `working:` status line and a line in `rules.md` name the skill. `skill-gate` does not require it. |
| `required: true` | Refused before a terminal exists | The error names the skill and the line that the home needs. |
| A line of the home names a folder without `SKILL.md` | Refused | The error names the line. |

The worker also records the missing skill in its result, as `shared.md` says today.
The report uses this form:

```text
working [at=<epoch>]: type back-end@v1 starts without these external skills: engineering-standard
```

### Hooks

One function writes all hooks into `settings.json`.

| Hook | Source | When |
|---|---|---|
| `activity` | Start script | Always |
| `resource-guard` | Start script | When the machine has `config/machine-guard` |
| `skill-gate` (D5) | Type | When `hooks` names it. The value comes from the `open` fields. |
| `commit-check` (D12) | `config/commit-check` | As D12 does it, for each change. When the type names it, the start reports a project without a section. Before the merge of PR 31, the start reports that the check does not exist. |
| Hooks of the user | Home | Always |
| `contract-check` (K5) | Start script | After K5. It replaces the end command in the same settings file. |

D4 takes over the gate of D5 with three changes:

1. The start writes the value `first=… ui=… end=…` from the type. A brief that also has the line `Skill gate:` is refused with a type.
2. The gate installs into `settings.json` of the session folder. Its form is the same, so the install function stays.
3. The gate reads `skills.txt`. Today it asks the runtime without the options of the start, so its list would be incorrect.

A task without a type keeps its line `Skill gate:` and its present behavior.

## Refusal of a write

Two layers refuse a write.

| Layer | What it refuses | Mechanism | State |
|---|---|---|---|
| Tool limit | A write of a file tool outside the permitted folders | Settings of Claude Code | Always on with a type |
| System limit | A direct write of each process outside the permitted folders | The program of the tenant limit, with `bwrap` | Later, and only on a host with `bwrap` |

### Tool limit

`permissions.blockWritesOutsideWorkingDirectories` refuses `Write`, `Edit`, and `NotebookEdit` outside the working folders.
It is active in each permission mode, also when the start skips the permission questions.
The working folders are the copy and the four present folders of a task.
These folders are the launch messages of the home, the steering inbox of the task, its data folder, and `.agents/skills` of the code root.
A deny rule then closes a part of them:

| Path | Rule | Reason |
|---|---|---|
| `.agents/skills` of the code root | `Edit` denied | It is a working folder only for reading. |
| `state/operational-inbox` | `Edit` denied | All tasks of the home share it, and it also has messages to the lead. The worker only reads its launch message. |
| `brief.md`, `launch-brief.md`, and `contract.json` of the task | `Edit` denied | The lead and the start script own them. |
| The copy, when `limits.write` has no `copy` | `Edit` denied | A reviewer does not change the work. |

- The steering inbox of the task gets no deny rule.
  A deny rule also refuses `mv`, and the worker needs `mv` to confirm a message.
  The worker can thus change or add a message in its own inbox, and this route stays open.
- The worker writes its status line with a shell command, so the tool limit does not stop it.

### No lock

- The refusal names the path and the permitted folders, so the worker can select a correct path.
- `rules.md` says what to do when the work needs a different folder: send `blocked`, with the path and the reason.
- The file tools cannot write to the temporary folder of the task. `rules.md` names the scratchpad folder of the session for temporary files, which stays writable.
- The status file and the inbox stay available in both layers, so the worker can always report.
- A refused write does not stop the turn and does not start a count.

### Routes around the refusal

| Route | Tool limit | System limit |
|---|---|---|
| A shell command writes outside the working folders | **Open** | Closed for a direct write |
| A program or a script writes to a path with a deny rule | **Open**. Only simple commands, such as `>`, `tee`, `cp`, and `mv`, are refused there. | Closed for `.agents/skills`, the launch messages, the instructions, and the contract |
| A file tool or a shell command changes a message in the steering inbox of the task | **Open** | **Open**, because the worker must confirm its messages |
| A file tool changes a launch message of a different task | Closed | Closed |
| A program changes a launch message of a different task | **Open** | Closed |
| A connector writes with its own process | Closed, because the first version loads no connector | Closed |
| A symbolic link in the copy | Closed for the file tools | Closed |
| The worker writes a settings file of the project with a file tool | Closed | Closed |
| The worker writes a settings file of the project with a shell command | Open, but it can only add a hook. It cannot remove a hook of the start or lift the write limit. | The same |
| The worker changes `settings.json` of its session | Open on the disk, without effect on the session. The next start writes the file again. | Closed |
| The worker changes a script that a hook runs | **Open** | Closed |
| The worker adds a skill to the project or to the session folder | **Open**. An interactive session loads it immediately. | Closed for the session folder, open for the project |
| The worker starts a second `claude` process | **Open**. That process has its own options. | Closed for writes, open for skills |
| Git data of the repository, which all copies share | **Open** | **Open** for the objects, the refs, and the logs, because a commit needs them. Closed for the settings and the hooks. |
| A shell command changes a part of the account folder that is not in the writable list | **Open** | Closed |
| A process asks a local service or a socket to write for it | **Open** | **Open**. See [Open routes of the system limit](#open-routes-of-the-system-limit). |
| A write to a service in the network | **Open** | **Open** |

The tool limit thus stops an error, and not a worker that wants to go around it.
The system limit stops a direct write, and a worker can still go around it through a service.
The proof of D4 uses the tool limit.

### System limit

The tenant limit already makes all files invisible or read-only, except a list.
A session with a tenant thus has this layer, after the list also obeys `limits.write`.
For a session without a tenant, the same program gets a mode that changes only the writes.

The limit stops a direct write of a process of the session.
It does not stop a write that a different process does for the worker.
This section comes from reading, and the mode with `bwrap` is **not tested**.

#### File view

- The complete file system is visible and read-only.
- `/tmp` and `/run` are new and empty, so the sockets there are not visible.
  The target of `/etc/resolv.conf` is visible again, read-only, so that name resolution continues.
- The network and the process list stay as they are.
- The session gets a user namespace of its own.
- The environment stays, with two changes: the terminal variables are removed, and the cache variables are set.
- The start reads the path of the terminal socket from the terminal variables, and it mounts over that socket.
  It refuses the mode when it cannot find the socket.
- The terminal relay of the tenant limit stays, so the session cannot push input into the terminal.
- The process list stays, so the launcher takes over each process that loses its parent, and it stops all of them when the session ends.

| Path | Rule in the mode |
|---|---|
| The copy | Writable only when `limits.write` has `copy` |
| The Git data | Read-only, except the parts of [Git data](#git-data) |
| The steering inbox of the task | Writable |
| The data folder of the task | Writable. `brief.md`, `launch-brief.md`, and `contract.json` are read-only. |
| The temporary folder of the task | Writable. It also holds the [state of the skill gate](#state-of-the-skill-gate). |
| The account folder | Read-only, except the parts of [Account folder](#account-folder) |
| Each folder of the field of the home | Writable |
| The status file, the busy record, the `turn-ended` mark, and the list of sessions | Written in the private state folder. The relay copies them to the home. |
| The task record, the session folder, the Git hooks of the task, and the launch messages | Visible and read-only |
| Each other path | Read-only |

#### Git data

The mode uses the same Git rule as the tenant limit.
The common Git folder is read-only, and only the parts that a commit needs are writable.

| Part | Rule |
|---|---|
| `objects/`, `refs/`, and `logs/` | Writable |
| `packed-refs` | Writable only if a test shows that a commit needs it |
| The worktree record of the copy | Writable. `config.worktree`, `commondir`, and `gitdir` in it are read-only. |
| `modules/`, in the common folder and in the worktree record | Read-only, with the hooks and the settings of each submodule |
| Each other part, for example `config` and `hooks/` | Read-only |

- An absent part cannot be made. An absent `modules/` in the worktree record gets an empty read-only place.
- The mode needs a linked copy, which has its own worktree record. The start refuses a different copy.
- Without `copy` in `limits.write`, each Git folder is read-only.
- A commit in a submodule fails.
- `git push -u` and a new branch from a remote branch print "could not write config file".
  The exit is 0, but the branch has no upstream setting.

#### State folder

The mode uses the private state folder and the relay of the tenant limit.
A writable `state/` folder of the home would let a worker change the records of each task.
A writable status file is not sufficient, because the busy record and its lock need writes in their folder.
The records of the other tasks are not visible.
The task record is mounted read-only into the private state folder.
The start can replace that record during a session, and the mounted copy then stays old.
This is permitted, because a worker reads only fields that do not change.
The list of sessions needs its relay of the [event record](event-record.md) on the base of the build.

#### Account folder

The mode needs a separate account folder.
The default account writes `~/.claude.json` with a rename in the home folder of the user, which is read-only.
The start refuses the default account, as the tenant limit does.

The account folder is read-only, and only the parts of this list are writable.
This rule is necessary and not optional.
Without it, a worker changes the settings, hooks, skills, and rules of each later session.
A list of writable parts keeps each new part of Claude Code closed.

| Writable part | Why | Form |
|---|---|---|
| `projects/` | The saved conversation and the project memory | The folder of the account |
| `shell-snapshots/` | Each shell command first runs its snapshot | A private empty folder of the session |
| `session-env/` | A shell command reads its environment from it | A private empty folder of the session |
| `.claude.json` | Claude Code writes it | The file of the account |
| `.credentials.json` | Claude Code renews the login | The file of the account |

- Without a private folder, a worker puts a command into the snapshot of a different session, which runs outside the limit.
- Thus `settings.json`, `settings.local.json`, `CLAUDE.md`, `skills/`, `plugins/`, `agents/`, `commands/`, `hooks/`, `rules/`, and `output-styles/` are read-only.
- An absent part that is not in the list cannot be made, because the folder is read-only.
- An absent writable part gets an empty place before the mount. A folder is empty, and a JSON file has the content `{}`.
  The start makes the place, and it stays in the account folder.
  A test does a second start with the same account folder, and that start must pass.
- A part that is a link refuses the mode, as in the tenant limit.
- The build task first proves with the real program how it writes the two files.
  A file that it replaces with a rename cannot be a single writable part, and the design then needs a change.
  A renewal of the login that is not saved can end the login for each session of the account.
- A test with the real program proves that a session works and saves its conversation with this list.

#### State of the skill gate

Today the gate keeps its state in the session folder, which is read-only in the mode.
A gate that cannot write its state then permits each edit, and no status line says it.

- In the mode, the state of the gate is in the temporary folder of the task.
- A gate that cannot write or read its state refuses, and it never permits.
- A live case proves that, with the mode on, an edit before the skill is refused.

#### Caches and delivery

- The home folder of the user is read-only, so a build or a test cannot write its usual cache there.
  The mode sets `XDG_CACHE_HOME`, `GOCACHE`, `npm_config_cache`, and `UV_CACHE_DIR` to folders in the temporary folder of the task.
- `GOCACHE` does not hold the downloaded Go modules, and the mode sets no folder for Cargo.
- A build that needs a different folder gets it from the field of the home.
- The empty `/run` and `/tmp` hide the agents for SSH and for signatures, and the key store of the desktop.
  A commit with a signature, a push with an SSH agent, or a `gh` login in the key store then fails.
  The start examines these three, and it refuses the mode when the task needs one of them.
- A `no-mistakes` push writes to a local repository outside the list.
  The first version refuses the mode for a `no-mistakes` task.

#### Field of the home and runtimes

`config/worker-types.json` turns the mode on with `"systemLimit": {"write": []}`.
`write` is a list of more writable folders, each with an absolute path.
An absent key turns the mode off.
The start refuses a relative path, an unknown key, and a value that is not a list.

The first version of the mode works only with Claude Code, because the account folder and the hooks depend on the runtime.
A host without `bwrap` refuses the start, as the tenant limit does.
The first version permits only the `tmux` backend.
A `bwrap` with special rights (setuid) can make no user namespace, and `/proc/<pid>/root` of an outside process can then be open.
The start refuses such a `bwrap`, and it refuses the mode when the session gets no user namespace of its own.
These checks run before a terminal exists, and before `bin/fm-control.sh` stops the old agent for a relaunch.
For a reviewer, the copy is read-only, so a build runs in a second copy in the temporary folder of the task.

#### Open routes of the system limit

The system limit does **not** stop these routes.
A review test proved the connection to a socket on a read-only mount and the signal to an outside process.
Each other row comes from reading.

| Route | What a worker can still do through it |
|---|---|
| A service on this computer that listens on TCP, for example a database, a development server, or a container service | Send each request that the service permits. A container service or a remote shell service can start a process outside the limit, which writes each file of the user. |
| A login service on this computer, for example SSH, with a key that the worker can read | Open a shell outside the limit |
| A Unix socket outside `/tmp` and `/run`, for example below the home folder of the user. A read-only mount does not refuse a connection. | Ask that service to act outside the limit |
| An abstract Unix socket, because the network stays | The same |
| A terminal server that the terminal variables do not name, or that listens on TCP | Open a shell outside the limit |
| A process of the same user, because the process list stays | Send a signal to it, for example to stop the monitor, a different worker, or the launcher, so that the processes of the session continue |
| A service in the network, with a login that the worker can read | Push, publish, or change a remote record with the rights of the user |
| A message in the steering inbox of the task | Change or add a message in its own inbox |
| The account file `.claude.json`, which is writable | Add a connector or a trust entry that a later session without a type loads |
| The login file `.credentials.json`, which is writable | Damage or remove the login of the account |
| The project memory and the saved conversations below `projects/` of the account folder | Put text there that a later session loads |
| The refs and the logs that all copies share | Move or delete the branch of a different copy |
| Files of the copy that a different process runs later outside the limit: build files, project settings with a hook, shell and editor files, and ignored files that stay when the copy is used again | Put a command there |
| The state of the skill gate, which the session writes | Change it, so that the gate permits an edit |
| A new link below `projects/` of the account folder, and a new `contract.json` in a task that had none | A later session writes through the link, or a relaunch takes its type from the file. The end of the session names each one in a `blocked` line, and only a person removes it. |

#### What the tests cannot cover

| Point | Reason | Decision |
|---|---|---|
| A Windows program cannot start, because `/run` is empty | The CI has no WSL | Not tested. Examine it one time by hand before a home turns the mode on. |
| The `hc` backend and its terminal socket | The CI has no `hc` | The first version permits only `tmux` |
| A `bwrap` with special rights | It depends on the host | The start refuses it |

## Other worker runtimes

Only Claude Code was tested. The other runtimes are not installed on the test host.
Each statement in this table comes from the documentation, read on 2026-12-23, and was **not tested**.

| Runtime | What the documentation says about skills and tools | What it says about writes | Source |
|---|---|---|---|
| Codex | A setting turns off one skill at a time. Repository skills load from `.agents/skills`. | A sandbox mode limits the writes of commands, with `bwrap` on Linux. | [Skills](https://learn.chatgpt.com/docs/build-skills.md), [sandbox](https://learn.chatgpt.com/docs/agent-approvals-security.md) |
| OpenCode | A permission rule hides a skill and refuses its load. | A permission rule refuses an edit. | [Skills](https://opencode.ai/docs/skills/), [permissions](https://opencode.ai/docs/permissions/) |
| Pi | `--no-skills`, `--skill`, `--tools`, and `--no-extensions` give an exact list. | No built-in sandbox | [Options](https://github.com/badlogic/pi-mono/blob/main/packages/coding-agent/docs/cli.md), [security](https://github.com/badlogic/pi-mono/blob/main/packages/coding-agent/docs/security.md) |
| omp | A setting gives a list of permitted skills. `--tools` gives the tools. | Not found | [Skills](https://github.com/can1357/oh-my-pi/blob/main/docs/skills.md) |
| Gemini | Settings turn off a skill and a tool. | A policy refuses a tool call. A container sandbox exists. | [Settings](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/configuration.md), [policy](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/policy-engine.md) |
| Grok | Settings add skill folders. No exact list was found. | A sandbox profile limits the process and its child processes. | [Sandbox](https://docs.grok.com/build/features/sandbox), [skills](https://docs.grok.com/build/features/skills-plugins-marketplaces) |
| Devin | Not found | `--sandbox` limits the writes with `bwrap`. | [Sandbox](https://docs.devin.ai/cli/sandbox) |
| Kimi | An agent file excludes tools. | A hook can refuse a call. | [Agents](https://github.com/MoonshotAI/kimi-cli/blob/main/docs/en/customization/agents.md), [hooks](https://github.com/MoonshotAI/kimi-cli/blob/main/docs/en/customization/hooks.md) |
| Command Code | A setting selects the skills. | A permission rule and a hook can refuse a call. | [Skills](https://commandcode.ai/docs/skills), [permissions](https://commandcode.ai/docs/permissions) |
| Cortex | `--disallowed-tools` removes a tool. | Not clear. One page says that a sandbox for commands exists, and also that local code is not in a sandbox. | [Options](https://docs.snowflake.com/en/user-guide/cortex-code/cli-reference), [security](https://docs.snowflake.com/en/user-guide/cortex-code/security) |
| Hermes | `--toolsets` selects groups of tools. | Not found | [Options](https://hermesagent.com/docs/reference/cli-commands) |
| Cursor, Antigravity, muse, Rovo, Kiro, Polytoken, Abacus AI | Not examined sufficiently for a statement | Not examined sufficiently | - |

What happens for each runtime that is not Claude Code:

- The start puts `rules.md` at the end of the launch instructions, so the worker gets the rules of its type.
- The start applies no skill list, no tool list, and no tool limit.
- The start gives a warning, writes `worker_type_limits=text` to the task record, and names the runtime in a status line.
- A type without `copy` in `limits.write` is refused there. A reviewer that can edit gives no independent proof.
- The first version of the system limit does not cover these runtimes, because the account folder and the hooks depend on the runtime.
- A runtime gets its own limits in its own later task, with a live test.

## Session without the settings of the user

| What the user settings gave | How a session with a type gets it |
|---|---|
| Global rules in the user file `CLAUDE.md` | `shared.md`, and the files in `rules` of the home |
| External skills and plugins | `skills` of the home. The start copies only the skill folder, so the other skills and the hooks of a plugin do not load. |
| Hooks, for example `secret-scan` and `product-design-gate` | `claude.hooks` of the home. One without a decision refuses the start. |
| Deny rules | `claude.permissions.deny` of the home. One without a decision refuses the start. |
| Connectors, for example for library documentation | None in the first version. The brief additions already say to record that and to continue. |
| Model and effort | `type.json`. An option of the start has priority, and the record keeps the difference. |
| Acceptance of the warning for skipped permission questions | `settings.json` of the session |
| Login | No change. The account folder keeps it. |

- The rules are in the system prompt, so they stay after the session makes its context smaller.
- A resumed conversation keeps the system prompt of its first start. A changed type thus reaches a resumed worker only later.
- The start [compares](#hooks-and-deny-rules-of-the-user) the hooks, the deny rules, and the plugins. The other rows need a decision of the home.

## Tenant limit and the type

Two `--tools` options add up. This was tested.
The tenant launcher puts its own `--tools` list in front of the options of the start.
Together, the session would thus have each tool of both lists, and the type could open a tool that the tenant limit closes.

- The tenant launcher must therefore give one list: the tools that are in both.
- The session folder must be visible in the limit, and read-only.
- The skills are copies and not links, because the target of a link is not visible in the limit.
- A link in a skill folder whose target is outside that folder refuses the start, and the refusal names the link.
- The session folder holds copies, so the limit also refuses a skill folder or a rule file of the home that is in a private path of a different tenant.
- A hook before a tool that cannot run in the limit would be a guard that is off without a message. The limit therefore accepts only a closed form of the hooks in `kept-hooks.json`, and refuses the start for each other form.
- The accepted form is one absolute program path with plain arguments: letters, digits, and `_ . , : @ % + = / -`, with spaces between the words.
  The program and each absolute path in an argument must exist in the limit.
- For a shell, an interpreter, or a wrapper, such as `bash`, `python3`, `node`, `env`, `timeout`, and `nice`, the first argument must be the absolute path of a file. The same rule applies again when that file is also such a program.
- An argument that is the relative path of a file in the copy also refuses the start.
- Each other form refuses the start: a quote, a pipe, a redirect, a variable, a substitution, `-c`, a program without an absolute path, and a hook that is not a command.
  A hook of a plugin has such a form, because the start gives it the plugin folder with `export` or `env`.
- The refusal names the event and the position of the hook, and never its text. It is at the start of the session in its terminal, not before the terminal exists.
- The home removes such a hook with `dropped.preToolUse`, or puts the folder of the path on a `tool=` line.
- The limit does not examine a relative path of a file that is not in the copy, a relative path that joins an option (`-fname`), a path inside a script, or the interpreter in the first line of a script.
  It knows the shells, interpreters, and wrappers by their names only.
- The limit does these four things. Until the start script also permits the pair and a review passes, the start refuses a type together with a tenant.
- T8 does not permit the pair. It only makes the mounts of the tenant limit obey `limits.write`.

## Present tasks and the step back

| Situation | Behavior |
|---|---|
| The home has no `config/worker-types.json` | `--worker-type` is refused, and each other start is as it is today. This is the default. |
| The start has no `--worker-type`, and the contract gives none | The start is as it is today, with the user settings and the hooks in the copy. |
| A lead copies the type text into the brief | It works as it does today, because the old files stay unchanged until T7. |
| A lead with an old charter | It continues to read the old files until T7. |
| A task that runs when the design is turned on | No change until it ends. |
| A new start of a task with an older version of its type | It uses the present version and records it. It is not refused. |
| A lead or the Orchestrator | No change. A type is only for a worker. |

**Step back for one task:** `bin/fm-control.sh <task> relaunch --worker-type none`. The record loses the type.
The option is also permitted when the contract has a type, and the status file reports it.
**Step back for a home:** delete `config/worker-types.json`.
Each later start is as it was before, and a task with a recorded type starts without it and reports that.
A running session keeps its limits until its next start.
**Step back for the system limit:** delete the `systemLimit` key. The next start has no system limit.
**Full return:** revert the PR of the start script. Before T7, the old files are still there. The type folders stay readable as normal text.

## Build tasks

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| T1 | - | `bin/fm-worker-type.jq`, `tests/fm-worker-type.test.sh`, `bin/fm-test-run.sh`, `docs/scripts.md` | The form of `type.json` and of `config/worker-types.json` | The valid examples of this document pass, and the invalid ones are refused with each reason |
| T2 | T1, PR 36 | `docs/fork/worker-types/back-end/`, `docs/fork/worker-types/reviewer/`, `docs/documentation-audiences.json`, `tests/fm-worker-type.test.sh` | Add the folders of two types. Change no old file. | Each folder passes the form check, and it agrees with its old file |
| T3 | T2 | `bin/fm-worker-type.sh`, `tests/fm-worker-type.test.sh`, `docs/scripts.md` | Build the session folder, compare the [sources of the user](#hooks-and-deny-rules-of-the-user), do the check before the terminal, and print a type as text. No script calls it yet. | A missing skill, an additional skill, an absent user hook, and a damaged settings file each give the correct result. After a plugin update, a kept hook runs from the new folder, and the start is refused when its file is absent. |
| T4 | T3 | **`bin/fm-spawn.sh`**, `bin/fm-control.sh`, `bin/fm-teardown.sh`, `docs/configuration.md`, `tests/fm-spawn-worker-type.test.sh`, `tests/fm-control-relaunch.test.sh`, `bin/fm-test-run.sh` | Add `--worker-type` to the start and to `relaunch`, with the record and the cleanup. In `relaunch`, do the build and the check before the old agent stops. Refuse a type with a tenant, with `backend=t3code`, and with a raw launch command. | A start without a type gives the same launch command as before |
| T5 | T4, PR 36 | **`bin/fm-spawn.sh`**, `bin/fm-brief.sh`, `bin/fm-skill-gate.sh`, `bin/fm-worker-type.sh`, `tests/fm-skill-gate.test.sh` | Take over `skill-gate` | A worker with a type is refused before the skill opens, without a line in the brief |
| T6 | T4 | **`bin/fm-spawn.sh`**, `bin/fm-tenant-lib.sh`, `bin/fm-tenant-limit.py`, `tests/fm-tenant-limit.test.sh` | Use only the tools that are in both lists, and show the session folder | A type with an additional tool does not open that tool in the limit |
| T7 | T5 | `tests/fm-worker-type-live-e2e.test.sh`, `bin/fm-test-run.sh`, `docs/verification/runtime-backends.md`, `docs/fork/charters/`, `docs/fork/worker-types/`, `docs/documentation-audiences.json`, `docs/fork/README.md` | Prove D4 with a real worker, turn on the first home, and remove the two old files | A real session shows only the permitted skills and refuses a forbidden write |
| T8 | T6 | **`bin/fm-spawn.sh`**, `bin/fm-tenant-limit.py`, `bin/fm-worker-type.jq`, `bin/fm-worker-type.sh`, `bin/fm-control.sh`, `bin/fm-skill-gate.sh`, `tests/fm-tenant-limit.test.sh`, `tests/fm-worker-type.test.sh`, `tests/fm-control-relaunch.test.sh`, `tests/fm-skill-gate.test.sh`, `docs/configuration.md` | Add the system limit for writes | A shell command cannot write directly outside the list, the worker can commit and report, and an edit before the skill is refused |

```mermaid
flowchart LR
  T1 --> T2 --> T3 --> T4
  G[PR 36] --> T2
  G --> T5
  T4 --> T5
  T4 --> T6
  T5 --> T7
  T6 --> T8
```

- T4, T5, T6, and T8 change `bin/fm-spawn.sh`, so they run in sequence. K5 and K7 of [`worker-contract.md`](worker-contract.md#build-tasks---planned) also change it.
- T7 completes D4. T8 is an additional protection, and it needs the package `bubblewrap` on the host.
- T1 can start immediately after the merge of this design. T2 waits for PR 36, because that PR changes `back-end.md`.
- T1 to T3 change no start and no present file of a type.
- PR 31 is not necessary for a task. Only the report about its missing section needs it.
- T7 puts its test copy outside the temporary folder of Claude Code, because no `CLAUDE.md` loads there.
- When K5 merges, its end command replaces the end entry in the settings file. When K7 merges, it supplies the type.
- D7 uses `required: true`, and D8 uses the check before the terminal.
- D10 adds no hook name, because [`proof-check`](proof-check.md#connection-with-the-other-mechanisms) is a part of `contract-check`.
- D11 reads `worker_type=` from the record.

### Two copies of a type until T7

From T2 to T7, `back-end` and `reviewer` exist two times: as the old file and as the folder.

- A test in T2 compares both. The sections "Rules", "Limits", "Proof", and "Result" must have the same text.
  The model, the effort, the skill names, and the gate value must agree with `type.json`.
- A change of only one copy thus fails that test.
- In T7, the worker of that task removes the two old files, only after these two steps:
  1. The charter templates tell a lead to use `--worker-type`, or `bin/fm-worker-type.sh text <type>` when the home has the design off.
  2. The Orchestrator puts the same text into the charter of each present lead home.
- The other types and `shared.md` keep their files. Each other type gets its folder in its own later change, with the same two steps.

## Experiments

All results are from 2026-12-23, on Linux, with Claude Code 2.1.357.
Each session used a temporary home, a temporary configuration, a test value as key, and a local test server in the place of the model.
The server returned prepared tool calls, so no request went to a real model and no login was used.
`FX` is the temporary folder.
Most sessions used `claude -p`. The rows with "interactive" used a terminal session.

| # | Options | Result |
|---|---|---|
| X1 | None | The session had the skill, the `CLAUDE.md`, and the hook of the user and of the project, and sixteen bundled skills. |
| X2 | `--setting-sources ""` | Nothing of the user or the project. The bundled skills stayed. |
| X3 | `--setting-sources project` | Skill, `CLAUDE.md`, and hook of the project only. The bundled skills stayed. |
| X4 | `--safe-mode` | The same list as X2. |
| X5 | `--setting-sources project --settings '{"disableBundledSkills":true,"skillOverrides":{"project-skill":"off"},"disableAllHooks":false}' --plugin-dir FX/type --tools Bash,Read,Edit,Write,Skill,Agent --strict-mcp-config --append-system-prompt-file FX/rules.md` | The two selected skills, the rules file, and the project `CLAUDE.md`. `doctor` and `plugin-authoring` stayed, and `skillOverrides` then removed them. Only the named tools. |
| X6 | X5 with `blockWritesOutsideWorkingDirectories` and one deny rule | Writes to the copy and a named folder passed. Writes to a different folder, the denied folder, the session settings, and the user settings were refused. |
| X7 | X6, with shell commands | `>`, `tee`, `cp`, and `python3` wrote outside the working folders. In the denied folder, `>`, `tee`, and `cp` were refused, and `python3` was not. |
| X8 | X6, with a symbolic link in the copy | The write through the link was refused. |
| X9 | X6, a file tool writes a settings file of the copy | Refused, with the reason that a settings file can lift the block |
| X10 | X6, `python3` writes `.claude/settings.json` of the copy with a wider list, `disableAllHooks`, and a new hook | With `project`, the new hook ran. The hook of the start continued, and the outside write stayed refused. |
| X11 | X10 with `.claude/settings.local.json` and without the source `local` | No effect |
| X12 | X6, a shell command replaces the `--settings` file with `{}`, also interactive | No effect on the running session: the hook ran, and the write was refused |
| X13 | Interactive, a program adds a skill to the project and to the plugin folder | Both skills opened immediately. In a session with `-p`, they did not. |
| X14 | Interactive, without and with `skipDangerousModePermissionPrompt` in the `--settings` file | Without it, the session stopped at the warning. With it, the session worked, and X5 and X6 gave the same result. |
| X15 | A damaged `--settings` file, an incorrect value, and an absent `--plugin-dir` | No error in each case, and a session without the limits |
| X16 | `claude -p /cost --output-format stream-json --verbose` with the options of X5 | Lists of skills, tools, and connectors, and the version, in 253 ms. No turn and no cost. The server address was not reachable. |
| X17 | A skill with `user-invocable: false` | It is not in the start list, but the model gets it and can open it. `skillOverrides` with `off` refuses it. |
| X18 | `--strict-mcp-config` with one connector of the start, and a `.mcp.json` in the project | The connector of the project did not load |
| X19 | A deny rule `Agent(general-purpose)`, and a tool list with `Agent`, `Write`, and `Bash` | Only that helper was refused. `Explore` had no `Write`, but it wrote a file in the copy with the shell. The helper `claude` wrote in the copy with `Write`. A write of a helper with a file tool outside the copy was refused. |
| X20 | `--tools=Bash,Read,Edit --tools=Read,Write` | The session had all four tools |
| X21 | A deny rule on an inbox folder | `mv` of a message in that folder was refused |
| X22 | `--append-system-prompt` and `--append-system-prompt-file` together | Both texts arrived |
| X23 | A read-only file system from `unshare`, with the copy, the task folder, and the account folder writable | `python3`, the shell, and the file tool were refused outside. A commit in the copy passed. |
| X24 | X23 with a read-only account folder | The session worked, but it could not save its conversation |
| X25 | X16 with hooks for the start and the end of a session, without and with `disableAllHooks: true` and `--no-session-persistence` | Without: three hooks ran, one of them from the project, and one conversation was saved. With: no hook, no conversation, and the same lists. |
| X26 | A deny rule on `operational-inbox` and `launch-brief.md` | Both writes were refused. The worker could read the launch messages and write `result.json`. |
| X27 | A linked copy. The local settings of the main checkout had a hook and a deny rule. A plugin below `skills/` of the user had a hook. Without options, and then with the options of X5. | Without: both hooks ran, and the deny rule refused the command. With: neither hook ran, and the command passed. |
| X28 | `claude plugin list --json`, before and after an update of a plugin, and for a plugin below `skills/` of the user | The list gave the present folder in each case. The old version folder was still on the disk after the update. |
| X29 | A plugin hook in the `--settings` file, in four forms. They are the variable, the folder, the folder with the variable for the process, and an absent folder | With the variable alone or an absent folder, the hook did not refuse the write, and the worker saw no error. With the folder, it refused the write, but its process had no variable. With both, the process also had the variable. |

- `--tools Bash,Read start` reads the instructions as a tool name. The start must use the form `--tools=<list>`.
- X23 used `unshare`, because `bwrap` is not installed on the test host. The mode with `bwrap` is **not tested**.
- Synchronized [skills](https://code.claude.com/docs/en/skills) and [plugins](https://code.claude.com/docs/en/plugins/loading#synced-plugins) do not load without the source `user`, says the documentation. This is **not tested**, because it needs a login.
  The start thus reads the folder of synchronized plugins from the disk, and that part is also **not tested**.
- The start sets no key against them, because `syncClaudeAiSkills: false` can move files of the shared account folder.
- `autoMemoryEnabled` comes from the [settings reference](https://code.claude.com/docs/en/settings-reference) and is **not tested** alone.
- [`bin/fm-live-lab.sh`](../../bin/fm-live-lab.sh) already starts sessions without the user settings and with a normal login. This design did not repeat that test.
- The documentation of [write limits](https://code.claude.com/docs/en/permissions#working-directories) and of [settings](https://code.claude.com/docs/en/settings) agrees with X6 to X12.

## Success criteria of this design

| # | Criterion | Proof in this document |
|---|---|---|
| 1 | Exact form, a valid and an invalid example, and the owner of each file | [Type folder](#type-folder) and [Private configuration of a home](#private-configuration-of-a-home) |
| 2 | Load of only the selected parts, for each runtime | [Start of a worker with a type](#start-of-a-worker-with-a-type) and [Other worker runtimes](#other-worker-runtimes) |
| 3 | Refusal of a write, and each open route | [Refusal of a write](#refusal-of-a-write) |
| 4 | Global rules, external skills, and private configuration | [Session without the settings of the user](#session-without-the-settings-of-the-user) |
| 5 | Present tasks and a step back | [Present tasks and the step back](#present-tasks-and-the-step-back) |
| 6 | Small tasks with files, check, and dependencies | [Build tasks](#build-tasks) |
| 7 | Options for each open question. The Orchestrator then accepted each recommendation. | [Decisions on the open questions](#decisions-on-the-open-questions) |

## Decisions on the open questions

The Orchestrator accepted all five recommendations of this design on 2026-12-23.
They are decisions of the Orchestrator, and not the word of the user.

| # | Question | Options | Decision of the Orchestrator |
|---|---|---|---|
| 1 | Does D4 wait for the start of the contract (K7)? K5 to K9 wait for C1. | a) No. Use `--worker-type` now, and let the contract supply the type later. b) Yes. | a. D4 does not wait for K7. The option is one line in the record, and K7 then only compares it. |
| 2 | Does a missing external skill refuse the start? | a) Only with `required: true`. b) Always. c) Never. | a. All present types start with `false`, because a home without the skill must still work. |
| 3 | Can a type start on a runtime that has no limits? | a) Yes, with a warning and a record, but not a type that cannot write the copy. b) No. | a. The choice of runtimes stays, and the lead sees which limits are absent. |
| 4 | Is D4 complete with the tool limit, or only with the system limit? | a) With the tool limit, and T8 comes later. b) Only with both. | a. The system limit needs a package on each host. The tool limit stops the usual error now. |
| 5 | Which home turns it on first? | a) One lead home for one week, then the others. b) All homes together. | a. It is the lead home of the agentic workflow build, as for the contract. It turns it on only after the Orchestrator gives the word. |

## Limits of this design

- The proof of a skill list is from the start of the session. A later change by the worker is possible (X13).
- A type is no protection for the shell before task T8. A shell command can write outside the folders and use the network.
- With T8, the limit stops only a direct write. [Open routes of the system limit](#open-routes-of-the-system-limit) names each route that stays open.
- A private rule file or skill that the home does not name is absent without a report, when no type names it.
- An update can change or add a hook of a plugin, and only the names at the start show it. A hook of a different event than `PreToolUse` is not reported.
- A hook of the user that needs a value of the `env` block does not get it. The home accepts this for each key in `dropped.env`.
- A place changes when the order of the hooks changes. The start prints the name of the hook that it finds at a place.
- A hook name comes from the first program. A second command in the same hook has no name of its own.
- The session settings file has the commands of the kept hooks. Only the user of this computer can read it.
- Managed settings are not in the comparison, because Claude Code loads them in each session.
- The comparison does not include the sandbox settings of the user. They do not reach the session, and no report says so.
- A skill that uses files outside its own folder does not work, because the start copies only that folder.
- A login or an approval rule that exists only in the user settings does not reach the session, for example `apiKeyHelper`, `env`, and `autoMode`.
- `limits.forbidden` is text for the worker. No machine enforces it.
- Skills in subfolders of the project can load later, when the worker opens a file there. This was not tested.
- Each new version of Claude Code can change an option. T7 adds a live test, and the check before the terminal finds a changed list.
