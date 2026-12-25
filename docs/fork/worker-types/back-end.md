### Worker type: back-end

Work: services and contracts.
Model and effort: sonnet, low.

#### Skills

Open first: `ponytail` (external), engineering standard (external).
Open last: `ponytail-review` (external).
Gate value for `bin/fm-brief.sh --skill-gate`: `first=ponytail end=ponytail-review`.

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
