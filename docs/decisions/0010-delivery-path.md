# 0010 - Reviewer proof and `direct-PR` as the default delivery path

Status: accepted. The design gives the state of the build.
[`../architecture/delivery-path.md`](../architecture/delivery-path.md) owns the design, the tests, and the open questions.
This record owns only the reasons.

## Context

- [`0002-agent-hierarchy.md`](0002-agent-hierarchy.md) says that the pipeline stops being the default when the new checks work.
- Without the pipeline, a GitHub PR in a repository without CI merges with no check.
- D10 makes a proof of a review, but no script reads that proof at a merge.

## Decision 1 - The merge script refuses without a proof for the exact head

| Option | Advantages | Disadvantages |
|---|---|---|
| **A rule in `bin/fm-pr-merge.sh`, selected** | Each task merge already uses the script, and the script already reads and fixes the live head. | A merge on the web page of the forge is not stopped. |
| A status of the commit at the forge | The web page can also refuse. | The result becomes public. The same account can write the status. Each forge needs its own code. |
| Only an instruction for the lead | No code | A lead can forget it. One of the two real cases was a merge that came too early. |

## Decision 2 - The script finds the newest proof itself

| Option | Advantages | Disadvantages |
|---|---|---|
| **Select each reviewer by its contract or its result, and read the newest proof, selected** | A newer `fail` counts, and a damaged newer result refuses. No new record is necessary. | The reviewer must be a task of the same home. |
| The lead names the reviewer task | Less code | The lead can name an old `pass` when a newer `fail` exists. |
| A line in the task record | Fast to read | A second record can disagree with the proof. |

The script uses `bin/fm-proof.sh check` of D10 for the evidence. It has no evidence rule of its own.

## Decision 3 - The registry says which project needs a proof

| Option | Advantages | Disadvantages |
|---|---|---|
| **Each `direct-PR` task, unless the entry records `proof=none`, selected** | One rule in each home. An absent or lost setting never removes the proof. `bin/fm-spawn.sh` does not change. | Each project that is registered `direct-PR` changes on the day of the update, or the user records `proof=none` before it. |
| Unregistered projects, and the token `proof=required`; selected first | No registered project changes without a decision. | The review of 2026-12-25 found two silent losses of the proof: a new lead home, and a project that is registered while its PR is open. |
| A new delivery mode | The name shows the rule | Each script that reads a mode must change, also `bin/fm-spawn.sh`. |
| A value in the brief and the task record | A running task keeps its rule | Three scripts change, also `bin/fm-spawn.sh`. |

## Decision 4 - An entry without a mode keeps `no-mistakes`

| Option | Advantages | Disadvantages |
|---|---|---|
| **Keep it until D15, selected** | A present project and a typing error do not lose a check. | Two defaults exist for some time. |
| Change it with the default | One default | A registered project changes, and nobody decided it. |

## Decision 5 - Semgrep in the review

| Option | Advantages | Disadvantages |
|---|---|---|
| **Semgrep, run by the reviewer, selected** | It finds insecure code and secrets. The brief additions already name it. | Its rules come from the network. Bash support is experimental. By default it ignores test folders, see question 7 of the design. |
| Gitleaks | Small, with one purpose | Secrets only |
| CodeQL | Deep analysis | Its license limits automated use on private code. |
| A scan in the commit hook | The earliest result | Each commit waits, and `--no-verify` skips it. |

A computer without the tool gives `not-run` and not `pass`, because a scan that did not run is not a clean result.

## Decision 6 - Only the user waives a proof, with one exact answer

| Option | Advantages | Disadvantages |
|---|---|---|
| **An exact answer that names the PR and the head, selected** | It uses the reader of PR 46. A negative sentence cannot count, and a later commit needs a new waiver. | The user must select or write the exact text. |
| An answer that contains a word | Easy to write | "Do not merge without reviewer proof" also counts. |
| No waiver | The strongest rule | A lost tool stops an urgent correction. |

## Consequences

- Each merge on the default path needs a second session, thus more time and more tokens.
- A new commit after the review needs a new review.
- The rule for the mode `no-mistakes` does not change, also not its gap without CI.
- The default changes last, after the parts of D5, D10, and D12 that it needs.
