# Default delivery path

Status: accepted. The tasks G1 to G5 are built.
Two parts are open: the proof of the scan command with Semgrep (task G3), and a merge of a real project (task G6).
Until a reviewer computer has Semgrep, `security-scan` is `not-run`, so each `direct-PR` merge that needs a proof needs the waiver of the user.
The tables of the present behavior and of the places show the state before the build.
This document is the design of task D14 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
It owns the default delivery path, the reviewer-proof rule at the merge, and the selection of the security scan.
[`../decisions/0010-delivery-path.md`](../decisions/0010-delivery-path.md) owns the reasons.
[`proof-check.md`](proof-check.md) owns the evidence of a review, and this design adds no second check of it.

## Summary

- An unregistered project, or a home without a registry, gets `direct-PR` with a reviewer proof and `yolo` off.
- A registered project without a recorded proof setting has the same rule for each `direct-PR` task, in each home.
- Only the user removes the rule for a project, with the registry token `proof=none`. The token `proof=required` records the rule.
- `bin/fm-pr-merge.sh` refuses the merge until a proof with the verdict `pass` exists for the exact head of the PR.
- That proof must have the criteria `project-checks` and `security-scan`.
- The user approval, the check of red results, and `yolo` do not become weaker.
- A registered mode does not change, and the no-mistakes pipeline stays available.
- No build task of D14 changes `bin/fm-spawn.sh`.

## Dependencies

| Part | Source | State |
|---|---|---|
| `commit-check` | [PR 31](https://github.com/guilherme-r-monteiro/firstmate/pull/31), task D12 | On main |
| `skill-gate` | [PR 36](https://github.com/guilherme-r-monteiro/firstmate/pull/36), task D5 | On main |
| Recorded approval `Merge <full address>` | [PR 46](https://github.com/guilherme-r-monteiro/firstmate/pull/46) | On main |
| `bin/fm-proof.sh check` | [PR 54](https://github.com/guilherme-r-monteiro/firstmate/pull/54), task D10 P2 | On main |
| Refusal of a bad proof at the send | Task D10 P3 | On main |
| Reviewer text, and `examines` in the contract | Tasks D10 P4 and P5 | On main |

## Present behavior

"Test" means a test in a temporary home, without a login, a model call, or a real forge.
"Read" means that only the code was read.

| # | Claim | Place on main | Proof |
|---|---|---|---|
| B1 | An absent registry and an unregistered project give `no-mistakes off`. | `bin/fm-project-mode.sh` | Test |
| B2 | An entry without a mode, and an entry with an unknown mode, also give `no-mistakes`. | `bin/fm-project-mode.sh` | Test |
| B3 | A GitHub PR without a reported check and without a required check merges. | `github_verify_mergeable` in `bin/fm-pr-merge.sh`, `github_checks_not_green` in `bin/fm-pr-lib.sh` | Test |
| B4 | A GitHub PR with an unfinished check does not merge. | The same | Test |
| B5 | The merge does not ask if a pipeline run is active. Without CI, a PR merges during its run. | `bin/fm-pr-merge.sh` | Test |
| B6 | GitLab without a pipeline and Forgejo without a status refuse. | `gitlab_verify_mergeable`, `forgejo_verify_mergeable` | Read |
| B7 | Each start needs an explicit mode, and the task record keeps it. | `bin/fm-spawn.sh`, `bin/fm-brief.sh` | Read |
| B8 | An unknown registry token after the mode is ignored without a warning. | `bin/fm-project-mode.sh` | Test |

B8 has a consequence: a home with old code reads `proof=required` and enforces nothing.
Thus the rule applies in a home only after that home has the new code.

## Places that select or need the pipeline

### Change or remove

| Place | Section or function | Decision |
|---|---|---|
| `bin/fm-project-mode.sh` | Absent registry, and unregistered project | Change the answer to `direct-PR off`, and add the query `--proof` |
| `bin/fm-pr-merge.sh` | After the live check of the head | Add the proof rule |
| `bin/fm-home-seed.sh` | The registry line of an unregistered project in a new lead home | Write `[direct-PR proof=required]`, because a line without a mode means `no-mistakes` |
| `AGENTS.md` | Sections 1 and 7 | Change six sentences, see [the text](#text-of-agentsmd) |
| `.agents/skills/project-management/SKILL.md` | "Delivery posture", "Create a project" | Change the default of a new remote project from `no-mistakes-prod-only` to `direct-PR proof=required` |
| `.agents/skills/ship-landing/SKILL.md` | The ready signal | Add the order of the review, and the approval after it |
| `.agents/skills/firstmate-self-repo/SKILL.md` | "usually no-mistakes" | Remove these words |
| `.agents/skills/stow/SKILL.md` | The route of general knowledge | Name the registered path, not the pipeline |
| `.agents/skills/updatefirstmate/SKILL.md` | First paragraph | The same |
| `docs/fork/brief-include.md` | "No-mistakes rebase gate" | Remove it from each brief, and put it in `fm_nm_driving_block` of `bin/fm-dod-lib.sh` |
| `docs/fork/README.md` | "Brief additions", "Fork additions" | Remove the rebase gate from the list, and add a row for D14 |
| `docs/configuration.md`, `docs/architecture.md`, `docs/scripts.md` | Registry and delivery modes | Describe the new default, the token, and the refusal |
| `tests/fm-project-mode.test.sh`, `tests/fm-secondmate-safety.test.sh`, `tests/fm-task-delivery.test.sh` | Cases of an absent registry or an unregistered project | Change the expected answer. The first file has no such case yet, so add it. |

### Keep

| Place | Reason |
|---|---|
| `bin/fm-project-mode.sh`: entry without a mode, and unknown mode | The project is registered. A silent change, or a typing error, must not remove a check. |
| `bin/fm-spawn.sh`: `delivery_rigor_rank` and its notice | It compares with the answer of `bin/fm-project-mode.sh`. An unregistered `direct-PR` task then gives no notice. |
| `bin/fm-brief.sh`, `bin/fm-promote.sh`: explicit mode | They have no default. |
| `bin/fm-teardown.sh`, `bin/fm-pr-check.sh`, `fm_dod_should_gate_ship_done` in `bin/fm-dod-lib.sh`: an empty recorded mode means `no-mistakes` | It protects old task records. |
| `fm_dod_block`, `fm_nm_driving_block`, and `fm_dod_nm_custody_returned` in `bin/fm-dod-lib.sh` | They act only for the mode `no-mistakes`. |
| `bin/fm-home-seed.sh`, `bin/fm-remote-home-seed.sh`, `bin/fm-remote-home-provision.sh` | They initialize the pipeline only for a project with that mode. |
| `bin/fm-bootstrap.sh`: `COMMON_TOOLS` and the version check | Registered projects use the pipeline until D15, see [question 3](#open-questions). |
| `bin/fm-crew-state.sh`, `bin/fm-nm-run-lib.sh`, `bin/fm-watch.sh`, `bin/fm-watch-arm.sh`, `bin/fm-classify-lib.sh`, `bin/fm-gate-refuse-lib.sh` | They supervise an active run. |
| `bin/fm-pipeline-spend.sh`, `bin/fm-pipeline-trace.sh`, `bin/fm-rex-marks.sh`, `bin/fm-tool-update-check.sh`, `bin/fm-lab-home.sh` | They support the pipeline, and they do not select it. |
| Skills `validation-supervision`, `ask-user-authority`, `stuck-crewmate-recovery`, `secondmate-provisioning`, `bootstrap-diagnostics`, `operational-home-layout`, `agent-skill-trigger-index`, `firstmate-coding-guidelines` | They apply to an active run or to a project with that mode. |
| `docs/fork/brief-include.md`: "PR review loop" | It does not use the pipeline. It ends before the lead orders the reviewer. |
| `docs/fork/charters/` | They say that a project keeps its registered settings. |
| Hooks in `.claude/settings.json` | None of them selects a delivery mode. |
| `config/parked-gate-wake`, `config/ready-after-green`, `config/pipeline-spend` | They act only for the pipeline. |
| `.no-mistakes.yaml`, `.github/workflows/no-mistakes-required.yml`, `CONTRIBUTING.md`, `VISION.md` | They are the contract of the upstream repository. The job runs only there. |
| Other tests that name `no-mistakes` | They use an explicit mode, or they test the pipeline. The build task runs each test that calls a changed script. |

## The new default path

```mermaid
flowchart TD
  C[Worker commits] --> K{commit-check}
  K -->|refused| C
  K --> E{skill-gate at the end}
  E -->|review skill not opened| C
  E --> P[Worker pushes and opens the PR]
  P --> G[Lead registers the PR]
  G --> R[Reviewer examines the exact head]
  R -->|fail| C
  R -->|not-run| L[Lead removes the cause,<br/>or asks the user]
  L --> R
  R -->|pass| A{User approval,<br/>or yolo on}
  A --> M{fm-pr-merge.sh}
  M -->|new head| R
  M -->|red check| C
  M -->|all rules pass| D([Merged])
```

| # | Step | Who | Check that proves it | It fails | It cannot run |
|---|---|---|---|---|---|
| 1 | Write the success criteria, with `project-checks` and `security-scan` | Lead | Contract form check, D10 P5 | The contract is refused | Without a contract, step 8 refuses |
| 2 | Commit | Worker | `commit-check` | The commit is refused | An invalid file refuses the start. Without a section for the project, no check runs here, and step 6 finds the problem. |
| 3 | End the work | Worker | `skill-gate`, for the runtime `claude` | The end is refused. After three refusals, the worker is `blocked`. | On a different runtime it does not run. Step 6 does not depend on it. |
| 4 | Push, and open the PR | Worker | The definition of done of `direct-PR` | The worker reports `blocked` | The same |
| 5 | Register the PR | Lead | `bin/fm-pr-check.sh`: the pushed head is the head of the copy | The registration is refused, and the worker pushes | The lead tries again when the forge answers |
| 6 | Examine the exact head | Reviewer, a new session | `bin/fm-proof.sh run` and `check` | The verdict is `fail`. The worker gets a fix list. | The verdict is `not-run`, or the reviewer is `blocked`. No merge. |
| 7 | Approve the merge | User, or `yolo` on | The recorded answer of PR 46 | No merge | No merge |
| 8 | Merge | Lead | `bin/fm-pr-merge.sh`: live head, checks, proof, approval | It refuses, and it names the reason | A proof or a forge that cannot be read also refuses |
| 9 | Confirm the merge | Lead | The present read-back of `bin/fm-pr-merge.sh` | It reports no merge | The present rule applies |

What breaks if a step is left out:

- Without step 2, a simple format error uses a full review. Without step 3, a needed skill can stay unused.
- Without step 5, the reviewer can examine a commit that is only in the copy of the worker.
- Without step 6, a `direct-PR` project without CI has no check at all, see B3.
- Without step 7, a pass becomes a merge permission, and the user loses the decision.
- Without step 8, steps 1 to 6 are only text. A lead can forget them.

### Criterion `project-checks`

The reviewer runs the format, lint, and fast test commands of the project at the exact head.
When `config/commit-check` has a section for the project, the reviewer uses `bin/fm-commit-check.sh`, so the home has one list of commands:

```sh
bin/fm-commit-check.sh write <check file> <config folder> <project> <machine config folder> <copy>
FM_HOME=<home> bin/fm-proof.sh run <task> checks-1 -- bin/fm-commit-check.sh run <check file>
```

A test of the two branches together gave exit status 0 for a good commit.
It gave exit status 1 for a bad commit that did not pass through the hook.
This criterion thus finds a commit from `--no-verify`, `git merge`, or `git cherry-pick`.
Without a section, the lead writes the commands into the criterion.
When the project has CI, one more run reads the result of CI at that head.

## Reviewer proof at the merge

### Which task needs the proof

The merge script reads the mode from the task record, and it asks `bin/fm-project-mode.sh --proof <project>`.

| Project | Answer of `--proof` | Rule for a `direct-PR` task |
|---|---|---|
| No registry, or not registered | `required` | Proof |
| `[direct-PR proof=required]` | `required` | Proof |
| `[no-mistakes-prod-only proof=required]` | `required` | Proof. A `no-mistakes` task of this project does not change. |
| `[direct-PR]`, or another entry without the token | `required` | Proof. The mode of the entry does not matter, because the script asks only for a `direct-PR` task. |
| `[direct-PR proof=none]`, `[no-mistakes-prod-only proof=none]` | `none` | No proof. The user recorded this decision. |
| Token with `no-mistakes`, `local-only`, `forge=gerrit`, or `forge=external`, or with a different value | Refused, exit 3 | No merge, also with a valid proof or a waiver. The registry line needs a correction. |

An invalid token does not stop a `no-mistakes` task at the merge, because the script asks only for a `direct-PR` task.
An unknown token, for example `prof=none`, does not remove the rule, and `bin/fm-project-mode.sh` prints a warning for it.
The token `verify:<command>` is a note of the user, and it gives no warning.

Example lines of the registry:

```text
- shop [direct-PR proof=required] - Web shop (added 2026-12-23)
- billing [no-mistakes-prod-only proof=required] - Billing service (added 2026-12-23)
```

### The rule

For such a task, the script does these steps after it reads the live head and before the merge command:

1. It selects a `data/*/result.json` when the contract beside it **or** the readable result names this task and the live head.
   The contract names them in `examines`, and a proof names them in `of` and `head`.
   A selected result refuses the merge when it is not one readable JSON object, or when its `at` is not a number.
   It also refuses when its `worker` is not the name of its folder.
   A damaged result of a different task does not stop the merge.
2. From the results with the type `proof`, this task in `of`, and the live head in `head`, it takes the newest one by `at`.
   When two have the same time, both must pass.
   An older proof with a different verdict does not stop the merge, and the script prints its reviewer and its verdict.
   A selected result with the type `blocked` refuses the merge, unless a proof is newer.
3. The verdict must be `pass`.
4. The criteria `project-checks` and `security-scan` must exist.
5. `bin/fm-proof.sh check <reviewer task>` must end with 0, and its line `examines:` must name the task and the head.

A step that does not pass, or that cannot run, refuses the merge.
Step 5 is the check of D10. D14 adds only the connection between a proof and a merge.
The merge command already contains the head that was read, so a push at the last moment also refuses.
A selected reviewer without a result does not stop the merge, so the lead waits for each review that is open.

### New commit, or merge of main

- Each new commit gives a new head, and the old proof does not count. This also applies to a merge of main into the branch.
- The lead sends the reviewer a `change` with the new head. The old runs stop being evidence, as D10 says.
- The script refuses `--update-branch`, `--auto`, and the delayed GitLab merge for such a task, also with a waiver.
  Each of them can merge a commit that no reviewer examined.
- A merge queue has the same risk, and the present script accepts a PR that entered a queue without `--auto`.
  Task G2 thus reads the queue rule of the base with the present `github_read_queue_method` before the merge command, and refuses.
  The prototype does not have this refusal.
- Thus the worker merges main first, when the forge needs it, and then the lead orders the review.
- The lead asks for the approval only after the pass, and gives the present `--expected-head` option to the merge script.

### Authority

| Rule | After the change |
|---|---|
| User approval with `yolo` off | The same. The answer is exactly `Merge <full address>`, as PR 46 requires. |
| `yolo` on | It replaces the approval, as now. It does not replace the proof. |
| Red check, or a required check that is absent | The same refusal. A proof does not change it. |
| Destructive, irreversible, or security-sensitive merge | It still goes to the user. |
| Proof that is absent | Only the user can waive it, for one PR |

The waiver is `--allow-no-proof --instruction <hold>`.
The recorded answer of that hold must be exactly `Merge <full address> without reviewer proof at <head>`.
The head is necessary: in a test, a waiver without it also merged a later commit that nobody examined.
It uses the present reader of PR 46, `fm-captain-hold.sh released <hold> --approves`, which compares the exact text. Thus no new reader is necessary.
A search for one word is not sufficient: "Do not merge without reviewer proof" contains the same words.
The waiver is not permitted in away mode. It does not waive a red check, and it does not replace the approval.
It also covers a proof of that head with the verdict `fail` or `not-run`, so the lead tells the user that verdict before the answer.
It does not waive the rule of the [examined head](proof-check.md#examined-head-at-the-merge): a review of a different head still stops the merge.

### Repository without CI

| Forge | Now | With a necessary proof |
|---|---|---|
| GitHub, no check reported | It merges, see B3 | `project-checks` replaces CI. Without that proof, no merge. |
| GitHub, a required check that did not report | Refused | Refused |
| GitLab without a pipeline | Refused, with a present waiver | Refused, and the waiver of GitLab does not waive the proof |
| Forgejo without a status | Refused | Refused |

### Test of the rule

A private prototype on the code of D10 P3 and PR 46 passed 68 cases, with a forge command that only records its calls.
In the prototype, an entry without the token needed no proof. `tests/fm-pr-merge.test.sh` tests the present rule.

| Group | Cases | Result |
|---|---|---|
| Valid pass, also beside an open review or a damaged result of a different task | 9 | One merge call each |
| Absent, old, failed, incomplete, changed, or mixed proof, or a different task | 13 | No merge call |
| Older pass and a newer damaged result: cut, empty, not readable, two objects, or a text in `at` | 6 | No merge call |
| Registered `direct-PR` without the token, and mode `no-mistakes`, also with an invalid token | 3 | One merge call each, as now |
| Valid token without a proof, and invalid token with or without a proof or a waiver | 6 | No merge call |
| Unknown token | 1 | One merge call, and a warning |
| Contract that is damaged, absent, not readable, or without `examines` | 6 | No merge call |
| Open review alone, result with a different `worker`, broken link, no criteria, damaged older result, or one `not-run` at the same time | 7 | No merge call |
| Older pass, and a newer reviewer with a damaged contract and a damaged result | 1 | One merge call, see the limits |
| Red check, absent or incorrect approval, `--update-branch`, `--auto` | 5 | No merge call |
| Waiver: exact, incorrect, negative, in away mode, with a red check, for a different head, with `--auto` or `--update-branch`, and with or without the approval | 11 | A merge call only with the exact answer |

A test of the clone in question 7, without Semgrep, left the examined copy without a change: `changed` in the run was empty.
The commit in the clone is necessary, because a tracked `.semgrepignore` that is only emptied is an unstaged change, and a baseline then stops the scan.

The first run of the prototype refused two valid passes. The cause was the test: its contract did not have two necessary fields.
GitLab and Forgejo were not in this test.

### Limits

- A merge through the web page of the forge does not use the script. Only a rule of the forge can stop it.
- A session with the same user account can write a false proof. The rule prevents errors, not an attack from the same account.
- The reviewer must be a task of the home that merges, because the script reads only that home.
- When the contract and the result of a reviewer are both damaged, nothing names the reviewer. An older pass can then count.
- A home without `config/worker-contract` gets no contract from the brief. Its lead writes the contract of the reviewer by hand, or the user waives the proof.
- The script sees that a scan criterion has a good run. The lead reads the command of the run in the line of the check.

## Security scan

| | Semgrep, selected | Gitleaks | CodeQL |
|---|---|---|---|
| Finds | Insecure code, and secrets | Secrets | Insecure code |
| Only the change | `--baseline-commit` | `--log-opts` with a range of commits | Not examined |
| Stops with a finding | Only with `--error` | Yes, exit status 1 | Not examined |
| Cost | No price for the program (LGPL-2.1). The rules have [their own license](https://semgrep.dev/legal/rules-license), for internal use only. | No price (MIT) | [Its license](https://github.com/github/codeql-cli-binaries/blob/main/LICENSE.md) limits automated analysis of code that is not open source. |
| Network | It gets the rules from the registry. With `--metrics=off` it sends no metrics. | Not examined | Not examined |
| Weak point | [Bash support is experimental](https://docs.semgrep.dev/supported-languages.md) | It does not find insecure code | Private projects |

Sources: [Semgrep reference](https://docs.semgrep.dev/cli-reference.md), [Semgrep metrics](https://docs.semgrep.dev/metrics.md), [Gitleaks](https://github.com/gitleaks/gitleaks).

The selection is Semgrep, because the brief additions already name it, and because it has both groups of rules.

- **Who and when:** the reviewer runs it one time for each examined head, as the run of the criterion `security-scan`.
- **On what:** the files at the head that the tool selects. Only findings that are not in the merge base count.
- **Command:**

```sh
FM_HOME=<home> bin/fm-proof.sh run <task> scan-1 -- \
  semgrep scan --config=p/security-audit --config=p/secrets --config=p/gitleaks \
  --baseline-commit <merge base> --error --disable-nosem --metrics=off
```

- **Comment `nosem`:** by default, it hides the finding of its line, so a worker can hide a finding. `--disable-nosem` stops that.
- **Time and memory:** not measured. No scanner was available for this design. Task G3 measures them on the largest project, and it sets `--jobs` and `--max-memory`.
- **Finding:** the criterion is `fail`. For a false finding, the lead adds `--exclude-rule` for that rule to the criterion, so the exception is visible in the command.
- **Secret:** the output of the run can contain it. It stays in the private data folder, and the lead does not copy it to the PR. The secret must be changed.
- **Computer without the tool:** the criterion is `not-run`, thus the verdict is not `pass`, and no merge occurs.
  The lead selects a computer with the tool, or asks the user to approve the installation or the waiver.
  Task S5 of [`start-check.md`](start-check.md) can refuse the reviewer before its start.
- **Worker:** the present scan of the worker stays a recommendation. It finds a problem earlier, and a computer without the tool does not stop the worker.

### What the scan does not examine

These limits come from the [reference](https://docs.semgrep.dev/cli-reference.md) and from the [text about ignored files](https://docs.semgrep.dev/ignoring-files-folders-code.md). The tool was not run.

| Not examined | Consequence |
|---|---|
| `test/`, `tests/`, `testsuite/`, `*_test.go`, `vendor/`, `build/`, `dist/`, and more, when the project has no `.semgrepignore` | **With the command above, a secret in a test folder gives no finding, and the criterion can pass.** |
| Each path in a `.semgrepignore` of the project, [also in a subfolder](https://docs.semgrep.dev/semgrepignore-v2-reference.md) | A worker can change this file in the same PR |
| Files above 1000000 bytes, binary files, and unknown file types | A secret in such a file gives no finding |
| A file for which one rule needs more than 5 seconds | That rule can miss a finding in the file |
| Commits between the base and the head | A secret that one commit adds and a later commit removes stays in the history, and the scan does not find it |

A secret in a test folder must be found. [Question 7](#open-questions) has the options, because no option is proved without the tool.
G5 waits for that proof.

If the scan is left out, a secret or insecure code can reach main without a check in a project without CI.

## Contract of the reviewer

The form is the form of D10. D14 adds only the two names of criteria.

```json
{
  "schema": "fm-contract.v1",
  "version": 1,
  "worker": "shop-price-review",
  "type": "reviewer@v1",
  "task": {
    "goal": "Prove the price change",
    "source": "Request of the user",
    "not_this": "No change of the code"
  },
  "success": {
    "price": "An order with three large items has the correct price",
    "project-checks": "The commands of commit-check pass at the examined commit",
    "security-scan": "Semgrep has no finding that is not in the merge base"
  },
  "delivery": "document",
  "examines": {
    "task": "shop-price",
    "head": "0123456789abcdef0123456789abcdef01234567",
    "work": "back-end"
  }
}
```

The proof of this contract, as the merge script reads it:

```json
{
  "schema": "fm-message.v1",
  "type": "proof",
  "worker": "shop-price-review",
  "contract": 1,
  "summary": "The price, the checks, and the scan pass",
  "at": 1798022800,
  "seen": 0,
  "of": "shop-price",
  "head": "0123456789abcdef0123456789abcdef01234567",
  "verdict": "pass",
  "success": {
    "price": { "state": "pass", "proof": "price-1" },
    "project-checks": { "state": "pass", "proof": "checks-1" },
    "security-scan": { "state": "pass", "proof": "scan-1" }
  },
  "lesson": "none"
}
```

## Other modes after the change

| Setting | After the change |
|---|---|
| `no-mistakes` | The same. The pipeline owns review, tests, push, PR, and CI. |
| `no-mistakes-prod-only` | The same two paths. Internal work is `direct-PR`, and other work is `no-mistakes`. The `direct-PR` work needs a proof, unless the entry has `proof=none`. |
| `local-only` | The same. It has no PR, so the merge script does not run, and `bin/fm-merge-local.sh` keeps its rules. |
| `forge=external` | The same. A person merges in the review tool, and the lead always sends the address to the user. |
| `forge=gerrit` | The same. The script refuses to submit. |
| `forge=forgejo` | The proof rule applies to a `direct-PR` task, unless the entry has `proof=none`. |

## Two real cases

| Case | Which rule prevents it |
|---|---|
| A merge occurred before the validation ended. | On the new path, step 6: a proof exists only after its runs end, and step 8 refuses without it. For the mode `no-mistakes`, **no rule** prevents it when the repository has no CI, see B5 and [question 4](#open-questions). |
| A comparison with main almost excused a failure, because the copy of main had no Git history. | D10: a `pass` needs exit status 0 at the examined commit, thus a comparison never changes a `fail` to a `pass`. The lead must remove a known failure from the criterion before the run. No rule prevents an incorrect decision of the lead at that point. |

The second case has one more effect on the scan: a baseline in a folder without Git stops Semgrep, as its reference says. It does not give a clean result.

## Present work and the way back

**Active run:** its task record has the mode `no-mistakes`. The proof rule does not read that task, and each pipeline script stays.
**Registered project:** its line gives the mode, and D14 changes no line.
Each `direct-PR` task of a line without a proof setting needs a proof after the update, so the user decides before the update which lines get `proof=none`.
**Active `direct-PR` task without a recorded `proof=none`:** it needs a proof after the update.
The lead of each home lists these tasks before the update, and merges them first or orders a review.

| Return for | Action |
|---|---|
| One task | Select `no-mistakes` in the brief and at the start |
| One PR | The waiver of the user |
| One project | Register `[no-mistakes]`, or `[direct-PR proof=none]` after the decision of the user |
| All unregistered projects | Revert the PR of G5 |
| The complete rule | Revert G5, and then remove each token, and then revert G2 and G1 |

No data must change for a return.

## Text of `AGENTS.md`

Task G5 made these changes. The numbers are bytes, with the line end.

| Section | Now | Proposed | Now | Proposed |
|---|---|---|---|---|
| 1 | Ship shared tracked changes through this repo's no-mistakes pipeline and PR path, with the same merge authority as any other project. | Ship shared tracked changes through this repo's registered delivery path and a PR, with the same merge authority as any other project. | 134 | 135 |
| 7 | An unregistered project or absent registry resolves to `no-mistakes` with yolo off, and the registration gap goes to the user. | An unregistered project or absent registry resolves to `direct-PR` with reviewer proof, yolo off; the registration gap goes to the user. | 127 | 137 |
| 7 | When no-mistakes is selected, no-mistakes alone owns review, fixes, tests, documentation, push, PR, and CI; otherwise follow the faster path without adding an independent reviewer. | When no-mistakes is selected, it alone owns review, fixes, tests, documentation, push, PR, and CI; otherwise add no reviewer except the proof that the project requires. | 181 | 169 |
| 7 | Never hold work outside no-mistakes for a manual clean verdict, stack serial manual reviews, or infer authority for one from security, architecture, or risk alone. | Beyond that proof, never hold work for a manual clean verdict, stack serial manual reviews, or infer authority for one from security, architecture, or risk alone. | 164 | 163 |
| 7 | A separate review or audit is allowed only when the user explicitly requests that deliverable or the authorized task is a knowledge-only review; one named question remains scoped to that question. | Another review or audit is allowed only when the user explicitly requests that deliverable or the authorized task is a knowledge-only review; one named question remains scoped to that question. | 197 | 194 |
| 7 | **direct-PR** has the worker push and open a PR without the no-mistakes pipeline, then waits for the configured merge authority. | **direct-PR** has the worker push and open a PR, then waits for any required reviewer proof and the configured merge authority. | 131 | 130 |
| Total | | | 934 | 928 |

## Build tasks

Each task is one PR. The file in bold also changes in PR 46, so G2 comes after it.

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| G1 | - | `bin/fm-project-mode.sh`, `tests/fm-project-mode.test.sh`, `docs/configuration.md` | Add the token `proof=required`, the query `--proof`, and a warning for an unknown token. An unregistered project still answers `none`. | Each line of the token table gives its answer, and `prof=required` gives a warning |
| G2 | G1, PR 46, D10 P2 | **`bin/fm-pr-merge.sh`**, `tests/fm-pr-merge.test.sh`, `docs/architecture.md`, `docs/configuration.md` | Add the proof rule, the refusals, and the waiver, for GitHub, GitLab, and Forgejo | A PR with a pass for its head merges, also beside a damaged result of a different task (I07). A PR with an old proof does not merge. An older pass does not merge when the newer result is cut after the head (H03) or before it (H04), is not readable (H05), is empty (I05), or has a text in `at` (H15). A newer `fail` counts when its contract is damaged, absent, not readable, or without `examines` (K01, K02, K03, K05). `--auto` refuses also with a waiver (K12). A base with a merge queue refuses before the merge command. |
| G3 | D10 P4 | `docs/fork/worker-types/reviewer/`, `docs/fork/charters/technical-lead.md` | Add the two criteria and their commands. Measure the scan. | Four prepared secrets each make the criterion fail: in a source file, in `tests/`, on a line with `nosem`, and in a folder below a `.semgrepignore` that names it. The scan without a network, with an incorrect rule name, and with an absent baseline each gives a status that is not 0. |
| G4 | - | `docs/fork/brief-include.md`, `bin/fm-dod-lib.sh`, `docs/fork/README.md`, `tests/fm-dod-lib.test.sh`, `tests/fm-brief.test.sh` | Move the rebase gate to the text of the pipeline. Correct the comment of `fm_dod_should_gate_ship_done`, which calls the empty mode "the unregistered-project default". | A `direct-PR` brief does not have the text, and a `no-mistakes` brief has it one time |
| G5 | G2, G3, D10 P5, PR 36, and Semgrep on each reviewer computer | `bin/fm-project-mode.sh`, `AGENTS.md`, the five skills of the table above, `docs/configuration.md`, `docs/scripts.md`, `docs/fork/README.md`, `docs/architecture/agent-hierarchy.md`, and the three tests of the table above | Change the default and the text | An unregistered project gives `direct-PR off` and `required`, and a project with a mode does not change |
| G6 | G5 | `docs/verification/runtime-backends.md`, `docs/architecture/agent-hierarchy-build-plan.md` | Prove D14 with a real unregistered project, and with one pipeline run that was active before the update | The unregistered project merges with a pass, and the run ends as before |

```mermaid
flowchart LR
  G1 --> G2 --> G5 --> G6
  P46[PR 46] --> G2
  P2[D10 P2] --> G2
  P4[D10 P4] --> G3 --> G5
  P5[D10 P5] --> G5
  P36[PR 36] --> G5
  G4
```

- No task of D14 changes `bin/fm-spawn.sh`, because the merge script reads the registry.
- PR 36 and tasks K5 and K7 of [`worker-contract.md`](worker-contract.md) do change it, and they merge one at a time.
- After G5, one comment in `bin/fm-spawn.sh` is false: it says that an unregistered project resolves to `no-mistakes`.
  The next task that changes this file for a different reason corrects it.
- The default changes last. Before G5, a home without contracts could not make a proof, and each merge would need the waiver.
- G5 is one PR, because a default in the script and a different default in the instructions would disagree.
- The table shows the first plan. After the review of 2026-12-25, an entry without a proof setting also needs the proof.

A test of the changed default ran beside main, in two exports without a Git history.
One result was different: `tests/fm-secondmate-safety.test.sh` expects the old answer.
`tests/fm-task-delivery.test.sh`, `tests/fm-spawn-manual-pr-text.test.sh`, and `tests/fm-claude-trust.test.sh` cannot complete in such an export, thus G5 must run them in a normal copy.

## Open questions

| # | Question | Options | Recommendation |
|---|---|---|---|
| 1 | What does an unknown mode in the registry give? | a. `no-mistakes`, as now. b. A refusal. | a until D15, and then b. A refusal now can stop a present home. |
| 2 | Must the approval name the head? | a. No, and the lead gives `--expected-head`. b. The answer is `Merge <address> at <head>`. | a for the approval, because a new head needs a new proof. The waiver removes the proof, so it does name the head. The remaining risk: an old approval stays valid for a new head with a new pass. |
| 3 | When does the start of a home stop to require the program `no-mistakes`? | a. After D15, and only when no registered project uses it. b. With G5. c. Never. | a. b can stop a registered project. |
| 4 | Must the merge refuse during an active pipeline run? | a. No change. b. A separate small task that reads the run state before the merge. | b. The first real case can occur again until D15. It is not a part of D14. |
| 5 | What does a repository with a merge queue do? | a. The script merges no such PR, also with a waiver, and the user merges it on the page of the forge. b. The proof rule accepts the queue. | a. A waived PR thus cannot use the queue through the script. The queue makes a commit that nobody examined. No present project was examined for a queue. |
| 6 | Who installs Semgrep on the reviewer computers? | a. The user approves one installation for each computer before G5. b. The scan runs on one selected computer. | b first, because it needs one installation. |
| 7 | How does the scan examine `tests/`? | a. The run makes a private temporary clone at the same head, removes each `.semgrepignore` there, commits an empty one in the root, and scans it. b. Each project gets an empty `.semgrepignore`. c. The run writes that file into the examined copy. d. A second tool, Gitleaks, searches the commits for secrets. | a, and G3 proves it with the prepared secret. The project and the examined copy do not change, and a file of the worker has no effect. b changes each project, and a worker can change the file. c makes the copy different from the examined commit, so it spoils the evidence of D10. d needs a second installation, but it also searches the history. |

## Success criteria of this design

| # | Criterion | Proof in this document |
|---|---|---|
| 1 | Each place that selects or needs the pipeline | [Places that select or need the pipeline](#places-that-select-or-need-the-pipeline) |
| 2 | Each step, with its check and its failure | [The new default path](#the-new-default-path) |
| 3 | The exact rule of the reviewer proof | [Reviewer proof at the merge](#reviewer-proof-at-the-merge) |
| 4 | The security scan | [Security scan](#security-scan) |
| 5 | Merge authority, and a repository without CI | [Authority](#authority), [repository without CI](#repository-without-ci) |
| 6 | Present work, and the way back | [Present work and the way back](#present-work-and-the-way-back) |
| 7 | Small build tasks | [Build tasks](#build-tasks) |
