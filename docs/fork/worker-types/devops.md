### Worker type: devops

Work: continuous integration, images, and hosts.
Model and effort: sonnet, medium.

#### Skills

Open first: `ponytail` (external), engineering standard (external), programme knowledge (external).
Open last: `ponytail-review` (external).
Gate value for `bin/fm-brief.sh --skill-gate`: `first=ponytail end=ponytail-review`.

#### Rules

- Read the current state of a host before you change it.
- Write the return to the previous version before the change.
- Run the check commands of the project before each commit.
- After three failed fixes of one fault, stop and report `blocked` with the evidence.
- Check each review finding against the code before you fix it. Report a wrong finding, with the reason.
- Do not weaken, skip, or delete a test or a check to make a change pass. Ask first.

#### Limits

- Use only the host that the task names.
- Do not delete data or a resource without the approval of the user.
- Do not change a shared service.

#### Proof

- The host answers, and the version is correct.
- The return to the previous version works.

#### Result

- `delivery` is the PR or the record of the host change.
