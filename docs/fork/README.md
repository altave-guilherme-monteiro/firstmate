# Altave fork of Firstmate

This document is the authority for the Altave fork of Firstmate.
Where an upstream document conflicts with this document, this document applies.
Upstream is <https://github.com/kunchenguid/firstmate>.
The fork is <https://github.com/guilherme-r-monteiro/firstmate>.

Each section has a status.
**Active** means that the fork code or rules do it now.
**Planned** means that the fork accepted it, but the work is not complete.

## Identity and vocabulary - Active for text, Planned for AGENTS.md rewrite

The agent is the **Orchestrator**, not a ship officer.
All text uses an impersonal voice.
Do not use names of persons, forms of address, or nautical words in files, reports, issues, PRs, or commits.

Internal identifiers do not change, because upstream uses them and a rename makes each upstream merge conflict.
This table maps each identifier to its fork meaning.

| Identifier in code and upstream text | Fork meaning |
|---|---|
| captain, `data/captain.md`, `fm-captain-hold.sh` | the user, user preferences, a decision for the user |
| firstmate, `fm-*` | the Orchestrator |
| secondmate, `kind=secondmate`, `data/secondmates.md` | a lead |
| crewmate | a worker |
| scout | an investigation |
| ship (task kind) | a change |
| `Captain, shipshape.` | `No action needed.` |

## Writing standard - Active

All English text for persons obeys ASD-STE100 Simplified Technical English.
This includes chat replies, reports, documents, issue text, PR descriptions, and commit messages.
Code identifiers, quoted error text, logs, and quoted words of the user stay unchanged.
Technical names and technical verbs of the field are permitted (for example `Herdr`, `worktree`, `PR`, `rebase`).
The main rules:

- One instruction in each sentence.
- An instruction sentence has a maximum of 20 words. A descriptive sentence has a maximum of 25 words.
- Use the active voice and the imperative for instructions.
- Use one word for one meaning, and one meaning for one word.
- Do not use idioms, slang, or decorative words.

The official specification is available from ASD at <https://www.asd-ste100.org/>.
The fork does not copy the specification or its dictionary.

## Roles - Planned

[`../architecture/agent-hierarchy.md`](../architecture/agent-hierarchy.md) is the accepted target for roles, dispatch, and lead lifetime.
The text below describes the current leads until the build plan replaces them.

```mermaid
graph TD
  U[User] --> O[Orchestrator]
  O --> N[Client lead A]
  O --> S[Client lead B]
  O --> A[Assistant lead]
  N --> NW[Workers]
  S --> SW[Workers]
  A --> AW[Workers]
```

- The **Orchestrator** does intake, routing, the view across programmes, and maintenance of this fork.
- A **programme lead** is a technical project manager for one programme, as PMO defines it.
  It maintains the YouTrack issues, the Figma files, and the altave-systems-engineering documents of its programme.
  It dispatches and supervises workers for the work that the Orchestrator routes to it.
- The **assistant lead** manages small personal projects, personal mail, calendar, TickTick tasks, and the commitments of the user.
  It reads Altave Outlook and Teams.
  It does not need a YouTrack issue for personal work.
  In a home with `config/item-rule`, personal work needs an item of the context store.
- The current leads are Client lead A, Client lead B, and the assistant.
- The `ops` lead was retired on 2026-10-31. Its open backlog moved to the Orchestrator home, and its reports are in `data/ops-archive-2026-10-31/` of that home.

## Dispatch rules - Planned

```mermaid
graph TD
  R[Request] --> I[Orchestrator intake]
  I -->|company work without issue, or work without item| X[Stop and ask the user]
  I -->|routed| L[Lead of the programme]
  I -->|no programme| OW[Orchestrator dispatches]
  L --> LW[Lead dispatches]
  OW --> W[Worker tab in Herdr]
  LW --> W
  W --> P[PR or report]
```

- Company work needs an issue in a home without `config/item-rule`. With that file, all work needs an item, and an issue is optional. [`docs/architecture/item-rule.md`](../architecture/item-rule.md) owns this rule.
- Only the Orchestrator does intake and routing.
- A lead reports only to the Orchestrator. A lead does not send work to another lead.
- Work that a lead finds outside its programme goes back to the Orchestrator as a new item.
- The Orchestrator does not supervise the workers of a lead. It reads only the reports of the lead.
- Creating a YouTrack issue, changing a design for a client, and merging all need the approval of the user.

## Lead lifetime - Planned

- A lead starts when the Orchestrator routes work to it.
- A lead stops when its queue is empty and its workers are complete. Its home keeps all state.
- A lead is retired when PMO closes its programme. Retirement refuses while work is not complete.

## Runtime - Active

- The workspace is the Herdr app (Herdr.app on herdr-core), not the `herdr` terminal program.
- The runtime backend is therefore `hc` (`docs/hc-backend.md`). Each home sets `config/backend` to `hc`. tmux is not used for new work.
- Each task is an hc terminal with `herdr.space` and `herdr.tab` labels, so it shows as a tab in the Herdr.app space of its home.
- A tab takes its name from the terminal title.
- Upstream hc refuses leads. The fork removes that refusal, so a lead runs as an hc terminal and its workers show in the space of the lead home. Remove this fork change when upstream supports leads on hc.

## Resource allowances - Active

Linux control groups (systemd user slices) enforce the allowances.
The allowances cascade: a child cannot use more than its parent.

```mermaid
graph TD
  F[fm.slice total allowance] --> FO[fm-main slice of the Orchestrator home]
  F --> FN[fm-lead_client_a slice]
  F --> FS[fm-lead_client_b slice]
  F --> FA[fm-lead_assistant slice]
  FN --> FNW[one scope for each lead or worker terminal]
```

- Each home sets its allowance in `config/resource-limits`: `memory_high`, `memory_max`, and `cpu_quota`.
- The main home also sets the total allowance on `fm.slice` with the `total_` keys.
- With `permanent_memory` in the main home, the leads are in `fm-permanent.slice`, and the home slices of the workers are below `fm-workers.slice`.
- With that key, each session start also moves the session process of its home into `fm-permanent.slice`.
- `docs/configuration.md` "Resource limits" owns the file format.
- On the `hc` backend, each lead terminal and each worker terminal starts in a scope under the slice of its home.
- A dispatch refuses when the slice of the home has under 1 GB of free memory.
- `bin/fm-capacity.sh` shows the slice and its free memory on its first line (`slice=` and `slice_free_mb=`) and in its `Slice:` line.
- A terminal that leaves the hc core unit for a scope is no longer under the `hc-hold-` drop-in limits, so the total allowance must be on `fm.slice`.
- No tracked panel script exists. To show each slice in the `resources` tab, use this command:

```bash
systemctl --user list-units --plain --no-legend 'fm-*.slice' | awk '{print $1}' | while read -r u; do
  systemctl --user show "$u" -p Id -p MemoryCurrent -p MemoryHigh -p MemoryMax -p CPUQuotaPerSecUSec | paste -sd ' '
done
```

## Brief additions - Active

`docs/fork/brief-include.md` contains the standing worker instructions of the fork: the code graph, the security scan, the library documentation, the rule that workers do not run services on this machine, and the PR review loop.
Each home links `config/brief-include.md` to that file.
Upstream `bin/fm-brief.sh` appends the file to each change and investigation brief.

## Fork additions - Active

| Addition | Files |
|---|---|
| YouTrack issue gate on change spawns (`--issue`, `--no-issue`) | `bin/fm-spawn.sh` |
| "No item, no work" for ship and scout starts and for promotions, opt-in with `config/item-rule` | `bin/fm-item-rule-lib.sh`, `bin/fm-spawn.sh`, `bin/fm-promote.sh`, `bin/fm-config-inherit-lib.sh`, `docs/architecture/item-rule.md` |
| The main session as only an intermediary, without a shell, opt-in with `config/intermediary` | `bin/fm-intermediary-pretool-check.sh`, `bin/fm-intermediary-server.mjs`, `bin/fm-intermediary.sh`, `.claude/settings.json`, `bin/fm-session-start.sh`, `AGENTS.md`, `docs/architecture/intermediary.md` |
| YouTrack board report at session start | `bin/fm-startup-network.sh`, `bin/fm-youtrack.sh` |
| Evidence posted to the issue | `bin/fm-evidence.sh` |
| Card template check before a new card (`card-shape`) | `bin/fm-card-shape.sh`, `bin/fm-youtrack.sh` |
| Team routing of new issues | `bin/fm-team-routing.sh` |
| Architecture and decision documents mirrored to issues | `bin/fm-architecture-sync.sh` |
| Code graph | `bin/fm-graphify-setup.sh`, `.agents/skills/codebase-graph/` |
| Trace context to otel-cli | `bin/` otel-cli consumer |
| User preference files change only by explicit instruction | `AGENTS.md`, `.agents/skills/stow/` |
| Brief additions | `docs/fork/brief-include.md` |
| Context store script | `bin/fm-context.sh`, `bin/fm-context-claims.py`, `docs/configuration.md` |
| Tenant separation, opt-in with `config/tenants` | `bin/fm-tenant-lib.sh`, `bin/fm-tenant-limit.py`, `bin/fm-spawn.sh`, `bin/fm-config-inherit-lib.sh`, `docs/configuration.md` |
| Lead charter templates and worker types | `docs/fork/charters/`, `docs/fork/worker-types/` |
| Affected-only pull request CI for each behaviour test lane (`--affected`, `--ci-scope`) | `bin/fm-test-run.sh`, `.github/workflows/ci.yml`, `docs/fm-test-portable-shards.md` |
| Leads on the hc backend | `bin/fm-backend.sh`, `docs/hc-backend.md`, `docs/configuration.md` |
| Resource allowances for each home | `bin/fm-resource-limits-lib.sh`, `bin/backends/hc.sh`, `bin/fm-spawn.sh`, `bin/fm-capacity.sh` |
| Typed holds and the Decisions panel read API | `bin/fm-captain-hold.sh`, `bin/fm-hold-spec-lib.sh`, the watcher, the fleet snapshot, and cleanup scripts |
| `commit-check` hook for ship workers, opt-in with `config/commit-check` | `bin/fm-commit-check.sh`, `bin/fm-git-strip-ai-trailers.sh`, `bin/fm-spawn.sh`, `docs/configuration.md` |
| Machine warning levels, early stop, and `resource-guard`, opt-in with `config/machine-guard` | `bin/fm-capacity.sh`, `bin/fm-early-stop.sh`, `bin/fm-resource-limits-lib.sh`, `bin/fm-resource-guard.sh`, `bin/fm-spawn.sh`, `bin/fm-watch.sh`, `docs/configuration.md` |
| Signed steering records, opt-in with `config/steer-signing` | `bin/fm-task-inbox-lib.sh`, `bin/fm-verify-steer.sh`, `bin/fm-brief.sh`, `docs/configuration.md` |
| `skill-gate` for Claude ship workers, opt-in with a `Skill gate:` task line | `bin/fm-skill-gate.sh`, `bin/fm-spawn.sh`, `bin/fm-brief.sh`, `docs/architecture/agent-hierarchy.md` |
| `named-host`, opt-in with `limits.hosts` in the task contract | `bin/fm-named-host.sh`, `bin/fm-named-host.mjs`, `bin/fm-spawn.sh`, `bin/fm-contract.jq` |
| Worker contract and `contract-check`, opt-in with `config/worker-contract` | `bin/fm-contract.jq`, `bin/fm-message.sh`, `bin/fm-contract-check.sh`, `bin/fm-worker-stop.sh`, `bin/fm-spawn.sh`, `bin/fm-brief.sh`, `docs/architecture/worker-contract.md` |
| `proof-check`, for a reviewer contract with `examines` | `bin/fm-proof.sh`, `bin/fm-contract.jq`, `bin/fm-message.sh`, `bin/fm-contract-check.sh`, `docs/architecture/proof-check.md` |
| `direct-PR` with a reviewer proof as the default delivery path, and the registry token `proof=` | `bin/fm-project-mode.sh`, `bin/fm-pr-merge.sh`, `bin/fm-home-seed.sh`, `docs/fork/worker-types/reviewer/`, `docs/architecture/delivery-path.md` |
| Event record fields of a completed task, such as tenant, account, tokens, and lesson, opt-in with `config/fleet-ledger` | `bin/fm-fleet-ledger.sh`, `bin/fm-busy-event.sh`, `bin/fm-tenant-limit.py`, `bin/fm-message.sh`, `docs/fleet-ledger.md`, `docs/architecture/event-record.md` |

## Upstream rule - Active

- Merge upstream into a branch, not into `main`.
- Keep upstream structure. Put fork behavior in fork files or in small, marked changes.
- When upstream gives the same behavior, remove the fork version.
- Record each fork addition in the table above in the same PR.
- Merge to `main` only through a PR and the approval of the user.
