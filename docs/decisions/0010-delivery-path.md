# 0010 - Default delivery path

Status: draft. It has no independent review.
[`../architecture/delivery-path.md`](../architecture/delivery-path.md) owns the design.
This record owns only the reasons.

| Choice | Selected | Not selected |
|---|---|---|
| Place of the proof rule | The present merge script, because each task PR goes through it | A commit status at the forge: the same account can write it |
| How the script finds the proof | It reads the newest proof for the task and the head | A named reviewer task: a caller can select an old `pass` |
| Which projects need the proof | Unregistered projects, and entries with `proof=required` | Each `direct-PR` project: a registered project would change |
| Entry without a mode | It keeps `no-mistakes` until D15 | The new default: a registered project would change without a decision |
| Security scan | Semgrep in the review | Gitleaks: secrets only. CodeQL: license limits. |
