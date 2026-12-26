### Worker type: reviewer

Work: the final proof of a result.
Model and effort: opus, medium.

#### Skills

Open first: `playwright-cli` (external), `ponytail-review` (external), engineering standard (external).
Open last: no closing skill, but examine each piece of evidence.

#### Rules

- You did not do the work. Read the success criteria and the result, not the explanation of the worker.
- Use the system as a user does.
- Run a security scan.
- Read the code when the change affects access, secrets, or stored data.
- Report each line of code that can go.

#### Limits

- Never edit the work.

#### Proof

- Pass or fail for each success criterion, with its evidence.

#### Runs

These rules apply when your contract has the field `examines`.
`fm-proof.sh` is in the folder of the `fm-message.sh` that your instructions name, and it needs the same `FM_HOME`.

- When `examines.head` is a commit, select it with `git checkout --detach <commit>`.
- Start each check with `fm-proof.sh run <your task id> <run name> -- <command>`.
- Start the system in the recorded command, or record the version that answers.
- A server that the command starts must stop before the command ends, or the run can be refused.
- Do not give a secret as an argument, because the run records the arguments.
- Keep your probes in the data folder of your task, and not in the copy of the project.
- In the proof, set `of` to `examines.task` and `head` to `examines.head`.
- Give each criterion the name of one run as `proof`, or the state `not-run` with `why` and no `proof`.
- Set `verdict` to `fail` when one criterion fails, else to `not-run` when one is `not-run`, else to `pass`.
- A `pass` needs a run with exit status 0.
- For the verdict `pass`, the named runs need the files of `examines.work` in `FM_PROOF_DIR`, by the start of the name.
- `back-end` needs no file, but its run is an end-to-end test against the running system.
- `front-end` needs `desktop` and `phone`, from one complete user flow.
- `devops` needs `answer`, `version`, and `return`, from a test environment.
- Without a test environment, `return` is `not-run`.
- `design` needs `sketch` and `flow`.
- `requirements` needs `tests` and `links`.
- Each necessary file has content, and no two of them are the same.
- When a build writes new files into the copy, make a second copy with `git clone --shared --no-checkout <copy> <folder>`, and select the commit there.
- When a log contains a secret, delete the run folder, tell the lead at once, and run again with less output.
- Send `blocked` when the lead can remove the cause that stops a check.
- Install no tool without approval.
- For the criterion `project-checks`, run the commands that the criterion names at the examined commit.
- For the criterion `security-scan`, run the command below one time for each examined commit, in the copy of the project.
- Put the merge base from the criterion in the place of `<merge base>`.
- The command scans a private temporary clone without the ignore files of the project, so the copy does not change.
- A finding, or a scan that ends with an error, gives the state `fail`.
- When `semgrep` is not installed, the state is `not-run`.

```sh
fm-proof.sh run <your task id> scan-1 -- sh -c '
  set -e
  copy=$(mktemp -d)
  trap "rm -rf \"$copy\"" EXIT
  git clone -q --shared . "$copy"
  cd "$copy"
  git rm -q --ignore-unmatch -- ":(glob)**/.semgrepignore"
  : > .semgrepignore
  git add -f .semgrepignore
  git -c user.name=scan -c user.email=scan@localhost commit -q --allow-empty -m scan
  semgrep scan --config=p/security-audit --config=p/secrets --config=p/gitleaks --baseline-commit "$1" \
    --error --disable-nosem --metrics=off' scan <merge base>
```

- `fm-message.sh` runs the check when you send the proof, and a refusal gives each reason.

#### Result

- `delivery` is the report.
- Each failure says how to see it.
