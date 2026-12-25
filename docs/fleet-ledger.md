# Fleet activity ledger

The fleet activity ledger is an opt-in, append-only file that outside tools can read to follow what a firstmate home is doing: which tasks were dispatched, what their workers reported, when a PR became ready for review, when their work merged, how each task ended, and when it was cleaned up.
It is the stable, documented hook for firstmate status; this page is its contract.

## Turning it on and off

Create the presence flag `config/fleet-ledger` in a firstmate home to turn the ledger on, and delete it to turn the ledger off.
The flag is local, gitignored, per home, and not inherited by second mate homes, so each home that should publish a ledger needs its own flag.
While the flag is absent, each producer performs one file-existence test and nothing else: no process starts and nothing is written.

## The file

The ledger is `state/fleet-ledger.jsonl` in that home, in JSON Lines format: one JSON object per line, each ending in a newline.
Records are only ever appended, in the order they are written.

Every record carries these members:

| Member  | Meaning                                                   |
| ------- | --------------------------------------------------------- |
| `v`     | Record format version, currently `1`                      |
| `ts`    | Unix time in seconds when the record was written          |
| `event` | One of the seven event names below                        |
| `task`  | The firstmate task id the record is about                 |

Readers must ignore members and events they do not recognize, so later versions can add them without breaking existing readers.

## Events

| Event              | Extra members                                  | Written when |
| ------------------ | ---------------------------------------------- | ------------ |
| `task.dispatched`  | `kind`, `project`, `harness`, `model`          | A new worker or second mate is launched. A relaunch of an existing task is not recorded. |
| `task.status`      | `state`, `key`, `text`                         | A complete, nonblank line in the task's status log is captured. |
| `task.pr_ready`    | `pr`                                           | Firstmate records the task's PR as ready for review. |
| `task.merged`      | `via` (`"pr"` or `"local"`), plus `pr` when `via` is `"pr"` | The task's PR merge is recorded, or its local-only branch landed. |
| `task.finished`    | [the task summary](#taskfinished-members)      | A ship or scout task is cleaned up, immediately before `task.cleaned_up`. |
| `task.cleaned_up`  | none                                           | The task's worker and local copy were removed. |
| `task.start_refused` | `answer`, `exit`, `why`                      | The start check refuses or delays a start, so the task has no record. Written only while `config/start-check` also exists. |

`task.start_refused` members: `answer` is `tenant`, `login`, `tools`, `search`, `memory`, or `place`, the name of the answer of the [start check](architecture/start-check.md#record-of-a-start); `exit` is `1` for a refusal and `75` for a delay; `why` is the first line of the refusal, with 300 characters at most.
For the answer `tenant`, `why` is `the tenant limit refused the start`, because the refusal can name an account folder.
For the answer `login`, the caller gives the name of the result of the sign-in check: `not-signed-in` or `no-answer`.
`why` is then `the named account is not signed in` or `the sign-in check did not answer`, and `unknown` for any other value.
The texts of the other four answers can contain a private path, as status texts can.
A new attempt that is refused again writes a new event.
`bin/fm-spawn.sh` writes the event for a fresh ship or scout start.
The answer `login` has an event only when a sign-in check refuses, not for an incorrect account setting.
A refusal of the `hermes` gateway check is a `login` event with `unknown`.

`task.dispatched` members: `kind` is `ship`, `scout`, or `secondmate`; `project` is the project directory name, or `null` for a remote second mate; `harness` names the agent tool; `model` is the requested model, or `null` for the tool's default.

`task.pr_ready` members: `pr` is the PR's full URL.
It is written each time firstmate records a PR for the task, so registering a replacement PR, or the same PR again, writes another record; recording the PR again as part of merging it writes none.

`task.status` members: `state` is the status line's leading word, such as `working`, `needs-decision`, `blocked`, `paused`, `done`, `failed`, or `resolved`, or `null` when the line has none.
`key` is the line's `[key=...]` decision key, or `null`.
`text` is the status line after its first colon, verbatim, capped at 2000 characters; if the line has no colon, it is the whole line.

### `task.finished` members

Every member is present, and `null` means that the value is not known.

| Member    | Value | `null` also means |
| --------- | ----- | ----------------- |
| `type`    | The worker type, `<type>@v<number>`, from the task record or else the worker contract | No type was given |
| `tenant`  | Letters, digits, and hyphens, from the task record or else the worker contract | No tenant was given |
| `item`    | The work item of the worker contract or else the task record, one line of 200 characters at most without an email address | The task has no item |
| `effort`  | The effort of the last start | The tool used its own default |
| `machine` | The host name up to the first dot | The host name has an incorrect form |
| `account` | The [label](configuration.md#account-labels-configaccount-labels) of the account of the recorded [sessions](#sessions-and-tokens), or without a recorded session of the account in the task record | No single label for all of them, or no recorded session and no pinned account |
| `tokens`  | `input`, `output`, `cache_read`, and `cache_write`, the sum of the totals of the recorded [sessions](#sessions-and-tokens) | The count is absent or not complete |
| `result`  | `pass`, `fail`, or `not-run`, from the final message `data/<task>/result.json` | No correct final message exists |
| `of`      | The examined task, when the final message is a proof | The task is not a review |
| `lesson`  | `"none"`, or an object with `text` and `evidence` | The worker said nothing, or the lesson has an incorrect form |

`result` is the claim of the worker or the verdict of the reviewer, not the acceptance of the work.
A worker's result is `pass` only when each success criterion is `pass`.
The contract and the final message are not used when they name a different task, and a final message for an older contract version is not used.
They are read only when each is a regular file and not a link, all reads share a limit of 10 seconds, at most 1 MiB of each is read, and a source that is not read gives `null`.
A final message that is not newer than the task's last `task.dispatched` record is from an earlier run of a reused task name.
The event then has `result` `not-run`, and it takes no other value from that message.
Without a `task.dispatched` record, the message is used.
A damaged source never stops the cleanup or `task.cleaned_up`.
A cleanup that runs again can write the event again, and the first one after the task's last `task.dispatched` counts.

### Sessions and tokens

At each prompt and at the end of a session, the hooks of a Claude worker write the pair of process and session file to `state/<id>.sessions`, one pair on each line with a tab between them.
The process is a checksum that contains the start time of the process, or `unknown`.
This occurs only while the flag exists, a session file that does not exist at the end is not recorded, and the cleanup deletes the list.
A session file is the file `<account folder>/projects/<folder>/<session>.jsonl` that Claude Code writes, and its account is the folder in front of `/projects/`.
`ordinary` is the folder `~/.claude`.
A worker with a [tenant limit](configuration.md#tenant-separation-configtenants) cannot write the list: the limit sends the pair to the script outside, which accepts only a path in the account folder of that worker.
The list has a limit of 1000 lines and of 262144 bytes, and the limit adds no line to a list that is above it.
Known fault: the home layout skill, `.agents/skills/operational-home-layout/SKILL.md`, does not list `state/<id>.sessions` yet.

The count of a session is the last total that Claude Code wrote to its file, and a session that was not used after `/clear` counts as zero.
`tokens` is `null` when one of these conditions is true:

- The task has no `task.dispatched` record after its last `task.cleaned_up` record.
- The runtime of that record, or of the task record, is not `claude`.
- The list is absent or empty, or the sum of all totals is zero.
- A session file is absent, and Claude Code deletes one after 30 days by default.
- A session has no total, or it has an answer or a compaction after its last total.
- A number of a total is below the sum of the answers of that session, with each answer counted one time.
- The list has more than one process, or `unknown`, for one session file.
- The list or a session file is not a regular file, or the reads reach their limit of 10 seconds.
- A session file, or a folder in its path, is a link.
- The list is above its limit.

A session that ended and then continued with `--resume` thus has no count, also when its total is correct.
[The design](architecture/event-record.md#tokens) owns the evidence for these rules and the errors that stay open.

Example:

```json
{"v":1,"ts":1790132857,"event":"task.dispatched","task":"fix-login","kind":"ship","project":"webapp","harness":"claude","model":null}
{"v":1,"ts":1790132870,"event":"task.status","task":"fix-login","state":"working","key":null,"text":" bug reproduced"}
{"v":1,"ts":1790133400,"event":"task.status","task":"fix-login","state":"done","key":null,"text":" PR https://github.com/acme/webapp/pull/7 checks green"}
{"v":1,"ts":1790133410,"event":"task.pr_ready","task":"fix-login","pr":"https://github.com/acme/webapp/pull/7"}
{"v":1,"ts":1790133900,"event":"task.merged","task":"fix-login","via":"pr","pr":"https://github.com/acme/webapp/pull/7"}
{"v":1,"ts":1790133959,"event":"task.finished","task":"fix-login","type":null,"tenant":null,"item":null,"effort":null,"machine":"laptop","account":null,"tokens":null,"result":null,"of":null,"lesson":null}
{"v":1,"ts":1790133960,"event":"task.cleaned_up","task":"fix-login"}
```

## Limits

- A worker using the current status command in its instructions records its line immediately after appending it, while the ledger is enabled.
  The supervision monitor's regular poll is the backstop: it records any line the immediate write missed, and does not record again a line that write already recorded.
  These lines still trail the status log by up to one poll interval, or until the monitor next runs when none is running:
  - lines firstmate itself writes to a task's status log, such as a recorded answer, a failed launch, a relayed pending reply, or a second mate's report line;
  - lines from workers whose instructions predate this, or that append without running the instruction's full command;
  - lines a remote second mate reports, which reach this home through firstmate's relay;
  - lines written while the immediate record fails, for example when the ledger file cannot be written.
  Recording `task.pr_ready`, `task.merged`, or `task.cleaned_up` first records that task's pending status lines.
- Captured status lines are delivered at least once unless a write fails or a crash loses unflushed records: an interrupted capture can repeat records, so a reader that must not double-count should tolerate duplicates.
- A status record can appear just before its task's `task.dispatched` record when the worker writes a status line in the moment between its launch and that record.
- When a home turns the ledger on, status lines already in a live task's log are recorded on that task's next capture (which may be a worker status command, PR registration, merge, cleanup, or monitor poll); tasks dispatched or cleaned up while the flag was absent have no record of that.
- There is no sequence number and no gap detection.
- Writes are plain appends with no forced flush to disk, so a machine crash can lose the newest records.
- A write that stops early, for example on a full disk, can leave a part of a line.
  The next record starts on its own line, so a reader can skip the line that is not JSON.
- The file is never rotated and grows until truncated.
  To truncate it, stop reading, then empty it with `: > state/fleet-ledger.jsonl`; later records append to the empty file.
- The ledger copies status text verbatim from the home's `state/` directory and adds no scrubbing, and it copies a lesson that a worker wrote, so give its readers exactly the trust you give `state/`.

## Not included

These are possible follow-ups, deliberately left out of this version:

- session start, away-mode, and quiet-mode events;
- relaunch events;
- whether a worker is currently working or idle, and when a turn ends; see the [runtime backend event sources](architecture.md#runtime-session-backends) for native activity observations;
- sequence numbers and gap detection;
- rotation and continuity across rotated files;
- backfill or replay of events from before the ledger was turned on;
- secret scrubbing beyond what status lines already contain, and privacy guarantees stronger than those of `state/`.

`bin/fm-fleet-ledger.sh`'s header owns the writer mechanics and lists every producer.
