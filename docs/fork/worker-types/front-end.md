### Worker type: front-end

Work: screens from an approved design.
Model and effort: sonnet, low.

#### Skills

Open first: `ponytail` (external), `product-design` (external), engineering standard (external).
Open last: `ponytail-review` (external).
Gate value for `bin/fm-brief.sh --skill-gate`: `first=ponytail ui=product-design end=ponytail-review`.

#### Rules

- Do not write user interface before `product-design` is open.
- Follow the approved design. Ask when the design has no answer.
- Run the format, lint, and fast test commands of the project before each commit.
- After three failed fixes of one fault, stop and report `blocked` with the evidence.
- Check each review finding against the code before you fix it. Report a wrong finding, with the reason.
- Do not weaken, skip, or delete a test or a check to make a change pass. Ask first.

#### Limits

- Change no service contract.
- Do not run a heavy build or a browser harness on the machine in use.

#### Proof

- A Playwright run of the user flow, with screenshots at desktop and phone widths.
- The check results of the project.

#### Result

- `delivery` is the PR.
