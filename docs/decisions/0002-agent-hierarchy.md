# 0002 - Agent hierarchy

Status: accepted by the user on 2026-12-22.
[`../architecture/agent-hierarchy.md`](../architecture/agent-hierarchy.md) owns the design.
This record owns only the reasons.

## Context

- Leads were organized by programme, so each lead kept context and also managed execution.
- When a programme had less work, its lead stayed without a clear function.
- Most workers received their orders directly from the Orchestrator.
- Most worker rules were text, and no script examined them.
- The skills in a list were frequently not opened.
- The review pipeline used much time and frequently failed for reasons that were not in the code.

## Decisions

| # | Decision | Reason | Alternative not selected |
|---|---|---|---|
| 1 | Two Scrum Masters own context, and three leads split work by discipline. | Context stays when a programme ends. | One lead for each programme |
| 2 | The Scrum Master accepts the final proof. | It wrote the success criteria, and the lead does not judge its own work. | The lead accepts the work |
| 3 | One set of three leads serves both tenants. | A second set of leads adds sessions and names without a different function. | One set of leads for each tenant |
| 4 | Each worker starts from one contract and one type. | A script can check a contract. | One long text for each task |
| 5 | The context store is a separate Git folder of keyed notes. | It has history, one writer for each tenant, and small reads. | The personal notes of the user, or a database |
| 6 | An internal item is mandatory, and an external card is optional. | Personal and company work need the same control. | A card for all company work |
| 7 | A start check chooses the machine from an ordered list. | The machine in use must stay free. | One fixed machine |
| 8 | Early stops protect each machine. | A refused start does not help when a running task grows. | Only a limit at the start |
| 9 | The professional Scrum Master always uses the work account. | Company messages stay in the company account. | One account for all agents |
| 10 | An independent reviewer runs the system for final proof. | The proof shows the behavior and not only the code. | A review pipeline for each change |
| 11 | Hooks force the necessary skills. | A list does not cause use. | Instructions only |
| 12 | Herdr is the only workspace. | It already has terminals, machines, panels, and a phone application. | A separate hub application |

## Consequences

- One lead session can see the contexts of both tenants. This cost is accepted.
- The tenant rules of the lead charters replace the separation of leads by session.
- The old programme leads close only after their open work and context have a new owner.
- The no-mistakes pipeline stops being the default delivery path when the new checks work.
- The rule that all company work needs a card stays active until a later change removes it.
- `AGENTS.md`, the scripts, and the skills do not change with this record.
- The chain from a Scrum Master to a lead needs a proof before the old leads close.
- More permanent agents need memory, so the early stops come before more workers.
