# Lead charters

These files are the charter templates of the fork leads.
[`../../architecture/agent-hierarchy.md`](../../architecture/agent-hierarchy.md) owns the roles.
[`../worker-types/`](../worker-types/) holds the worker types that a lead copies into worker instructions.
Nothing enforces a charter or a worker type yet.

| Template | `ROLE` | Model and effort |
|---|---|---|
| [Scrum Master](scrum-master.md) | `scrum-master` | sonnet, medium |
| [Product lead](product-lead.md) | `product-lead` | opus, medium |
| [Technical lead](technical-lead.md) | `technical-lead` | opus, medium |
| [Systems lead](systems-lead.md) | `systems-lead` | opus, medium |

## Create a lead

Each template serves both tenants, and `{TENANT}` marks the place of the tenant.
Run these commands from the Orchestrator home.
Replace the values of the first three lines, the scope, and the project list.
Use `--no-projects` in place of the project list when the lead has no project clone.

```bash
ID=work-technical
ROLE=technical-lead
TENANT=work
FM_SECONDMATE_CHARTER="$(sed "s/{TENANT}/$TENANT/g" "docs/fork/charters/$ROLE.md")" \
FM_SECONDMATE_SCOPE="Code, test, and deployment work of the $TENANT tenant" \
  bin/fm-brief.sh "$ID" --secondmate <project>...
FM_SECONDMATE_CHARTER="The $ROLE of the $TENANT tenant" \
  bin/fm-home-seed.sh "$ID" - <project>...
```

The second command keeps the line of the lead registry short.
Without its variable, that line contains the full charter.
The `secondmate-provisioning` skill owns the launch of the lead.

`config/secondmate-harness` of the home sets the model and effort of a lead.
To give one lead the values of the table, add a `mate <id>:` line, after the approval of the user.
