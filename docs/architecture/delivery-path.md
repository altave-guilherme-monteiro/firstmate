# Default delivery path

Status: draft. The design is not complete and has no independent review.
Each part is planned, and no rule changes with this document.
This document is the design of task D14 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
[`../decisions/0010-delivery-path.md`](../decisions/0010-delivery-path.md) owns the reasons.
[`proof-check.md`](proof-check.md) owns the evidence of a review.

## Summary

- An unregistered project, or a home without a registry, gets `direct-PR` with a reviewer proof and `yolo` off.
- The registry token `proof=required` gives the same rule to a registered `direct-PR` project.
- `bin/fm-pr-merge.sh` refuses the merge until a proof with the verdict `pass` exists for the exact live head.
- The proof must have the criteria `project-checks` and `security-scan`.
- A registered mode does not change, and the pipeline stays available.

## Present behavior

| Claim | Place on main | Tested |
|---|---|---|
| An absent registry and an unregistered project give `no-mistakes off`. | `bin/fm-project-mode.sh` | Yes |
| An entry without a mode, and an entry with an unknown mode, also give `no-mistakes`. | `bin/fm-project-mode.sh` | Yes |
| A GitHub PR with no reported check and no required check merges. | `github_verify_mergeable` in `bin/fm-pr-merge.sh`, `github_checks_not_green` in `bin/fm-pr-lib.sh` | Yes |
| A merge does not ask if a pipeline run is active. Without CI, the merge continues during the run. | `bin/fm-pr-merge.sh` | Yes |
| GitLab without a pipeline and Forgejo without a status refuse. | `gitlab_verify_mergeable`, `forgejo_verify_mergeable` | No, read only |

## Places that select or need the pipeline

This table is not complete. The tests and some documents are not in it yet.

| Place | Decision |
|---|---|
| `bin/fm-project-mode.sh`: absent registry and unregistered project | Change to `direct-PR`, and add `--proof` |
| `bin/fm-project-mode.sh`: entry without a mode, unknown mode | Keep `no-mistakes`, so that a present entry or an error does not lose a check |
| `bin/fm-teardown.sh` and `bin/fm-dod-lib.sh`: an empty recorded mode means `no-mistakes` | Keep. It protects old task records. |
| `bin/fm-spawn.sh`: `delivery_rigor_rank` and the notice | Keep. The notice uses the result of `bin/fm-project-mode.sh`. |
| `bin/fm-home-seed.sh`, `bin/fm-remote-home-provision.sh`: pipeline initialization | Keep. They act only on the mode `no-mistakes`. |
| `bin/fm-bootstrap.sh`: `COMMON_TOOLS` | Keep until D15 is complete |
| `bin/fm-crew-state.sh`, `bin/fm-nm-run-lib.sh`, `bin/fm-watch.sh`, `bin/fm-gate-refuse-lib.sh`, `bin/fm-pipeline-spend.sh` | Keep. They support an active run. |
| `AGENTS.md` sections 1 and 7 | Change the default and the review rule, with no longer text |
| `project-management` skill: "Delivery posture" and "Create a project" | Change the default of a new project to `direct-PR proof=required` |
| `ship-landing` skill | Change. It gets the review steps. |
| `firstmate-self-repo`, `stow`, and `updatefirstmate` skills | Change the text that names the pipeline as the usual path |
| `validation-supervision` and `ask-user-authority` skills | Keep |
| `docs/fork/brief-include.md`: "No-mistakes rebase gate" | Remove from each brief, and move to `fm_nm_driving_block` in `bin/fm-dod-lib.sh` |
| `.no-mistakes.yaml`, `.github/workflows/no-mistakes-required.yml` | Keep. The workflow runs only in the upstream repository. |

## The path

```mermaid
flowchart TD
  C[Worker commits] --> K{commit-check}
  K -->|refused| C
  K --> P[Worker pushes and opens the PR]
  P --> G[Lead registers the PR]
  G --> R[Reviewer examines the exact head]
  R -->|fail| C
  R -->|not-run| L[Lead removes the cause,<br/>or asks the user]
  R -->|pass| A{Approval, or yolo on}
  A --> M{fm-pr-merge.sh}
  M -->|head changed| R
  M -->|all checks pass| D([Merged])
```

- `commit-check` depends on [PR 31](https://github.com/guilherme-r-monteiro/firstmate/pull/31).
- `skill-gate` depends on [PR 36](https://github.com/guilherme-r-monteiro/firstmate/pull/36).
- The recorded approval depends on [PR 46](https://github.com/guilherme-r-monteiro/firstmate/pull/46).

## Reviewer proof at the merge

- The script reads the proofs of the home that name the task and the live head. The newest one must have the verdict `pass`.
- It then runs `bin/fm-proof.sh check`, which D10 P2 supplies.
- A new commit, or a merge of main into the branch, gives a new head. The old proof does not count.
- The script refuses `--update-branch` and `--auto` for such a task, because both can merge a commit that nobody examined.
- `yolo` does not replace the proof, and the proof does not replace the approval or a green check.
- Only the user can waive the proof, with recorded words, as for a red check in PR 46. Away mode refuses that waiver.

## Security scan

The recommendation is Semgrep, started by the reviewer as the run for `security-scan`, with the merge base as `--baseline-commit` and with `--error` and `--metrics=off`.
[Its reference](https://docs.semgrep.dev/cli-reference.md) says that a baseline stops the run outside a Git folder.
Gitleaks is the second option: it finds only secrets.
CodeQL is the third option: [its license](https://github.com/github/codeql-cli-binaries/blob/main/LICENSE.md) limits automated use on code that is not open source.
On a computer without the tool, the criterion is `not-run`, so the merge is refused.
No scanner was run for this draft, and the time and memory are not measured.

## Two real cases

| Case | Rule |
|---|---|
| A merge happened before the validation ended. | The proof exists only after its runs end, so the merge gate refuses. For the mode `no-mistakes`, no rule prevents it. |
| A comparison with a copy of main without Git history almost excused a failure. | A `pass` needs exit status 0 at the exact commit. A comparison cannot change a `fail`. Only the user can waive it. |

## Way back

- One task: select `no-mistakes` in the brief and at the start.
- One project: register `[no-mistakes]`, or `[direct-PR]` without the token.
- All projects: revert the PR that changes the default.

## Work that is left

Complete the inventory, the failure rule of each step, the `AGENTS.md` text, the other modes, the build tasks, and the open questions.
