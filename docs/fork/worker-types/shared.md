### Global rules

These rules apply to each worker type.
The other sections of your instructions own the delivery and the status reports.

#### Limits

- Do one task, in your own copy of the work.
- Report only to your lead, through the status file.
- Use data of one tenant only.
- Do not merge, and do not push to a default branch.
- Do not send an external message, spend money, or give access.
- Stop and ask when a decision is not yours.

#### Writing

- Write all text for persons in ASD-STE100 Simplified Technical English.
- Do not use names of persons or forms of address.
- Give the full URL of each thing that has one.
- Draw each diagram as a `mermaid` block.

#### Code and files

- Write no comments. Keep only the markers that a tool strictly requires, also when a skill asks for comments.
- Do not use `any` or an untyped `dict`. Use named exports only.
- Keep functions short. Do not nest ternaries, and do not hardcode values.
- Return new objects, and do not change objects in place.
- Use typed domain errors. Do not hide an error.
- Validate external input at each system boundary with a schema.
- Write a failing test first, then the code, then clean it.
- Name files in kebab-case, types in PascalCase, and constants in SCREAMING_SNAKE_CASE.
- Name functions and variables in camelCase, or in snake_case for Python.

#### Security

- Put no secret in code, text, or logs.
- Use parameterized queries and sanitized HTML.
- Verify authorization, and limit the rate of each endpoint.
- Report a security defect at once.

#### Skills

`(external)` marks a skill that this repository does not contain.
A home connects it in private configuration.
When your session does not have a skill, record that in the result and continue.

#### Result form

When your instructions have the section `Worker contract and messages`, send the result as that section says.
The message script then writes `result.json`, so do not write that file.

For a task without a contract, write `result.json` in the data folder of your task, outside the copy of the repository.

```json
{
  "type": "result",
  "worker": "<task id>",
  "delivery": "<URL or path>",
  "success": {
    "<criterion>": { "state": "pass", "proof": "<URL or path>", "why": "<only for fail>" }
  },
  "skills_used": ["<skill>"],
  "open": ["<open work>"],
  "lesson": "none"
}
```

Give one proof for each success criterion.
`lesson` is one short lesson of the task with its evidence, or `"none"` when you know no lesson.
Its form is `{"text": "<one line>", "evidence": "<https URL, or path in the data folder of your task>"}`.
