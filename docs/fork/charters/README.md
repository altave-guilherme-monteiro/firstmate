# Lead charters

These files are the charter templates of the fork leads.
[`../../architecture/agent-hierarchy.md`](../../architecture/agent-hierarchy.md) owns the roles.
[`../worker-types/`](../worker-types/) holds the worker types that a lead copies into worker instructions.
Nothing enforces a charter or a worker type yet, except the [skill gate](../../architecture/agent-hierarchy.md#skill-gate---partial) of a task that carries its value.

| Template | `ROLE` | Model and effort |
|---|---|---|
| [Scrum Master](scrum-master.md) | `scrum-master` | sonnet, medium |
| [Product lead](product-lead.md) | `product-lead` | opus, medium |
| [Technical lead](technical-lead.md) | `technical-lead` | opus, medium |
| [Systems lead](systems-lead.md) | `systems-lead` | opus, medium |

## Create a lead

One set of three leads serves both tenants, so the lead templates need no tenant.
The lead names are `product-lead`, `technical-lead`, and `systems-lead`.
Each tenant has its own Scrum Master, so only `scrum-master.md` keeps `{TENANT}`.
Run these commands from the Orchestrator home.
Set the values with one of the next two blocks.

For a lead, replace the name and the scope:

```bash
ID=technical-lead
CHARTER="$(cat "docs/fork/charters/$ID.md")"
SCOPE="Code, test, and deployment work of both tenants"
SUMMARY="The $ID of both tenants"
```

For a Scrum Master, replace the tenant:

```bash
TENANT=work
ID="$TENANT-scrum-master"
CHARTER="$(sed "s/{TENANT}/$TENANT/g" docs/fork/charters/scrum-master.md)"
SCOPE="Plans, boards, and recurring tasks of the $TENANT tenant"
SUMMARY="The Scrum Master of the $TENANT tenant"
```

Then create the home.
Replace the project list, or use `--no-projects` when there is no project clone.

```bash
FM_SECONDMATE_CHARTER="$CHARTER" FM_SECONDMATE_SCOPE="$SCOPE" \
  bin/fm-brief.sh "$ID" --secondmate <project>...
FM_SECONDMATE_CHARTER="$SUMMARY" \
  bin/fm-home-seed.sh "$ID" - <project>...
```

The second command keeps the line of the lead registry short.
Without its variable, that line contains the full charter.
The `secondmate-provisioning` skill owns the launch of the lead.

`config/secondmate-harness` of the home sets the model and effort of a lead.
To give one lead the values of the table, add a `mate <id>:` line, after the approval of the user.
