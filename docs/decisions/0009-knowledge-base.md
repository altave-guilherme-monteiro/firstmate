# 0009 - Knowledge base of single claims

Status: proposed on 2026-12-23. The build is planned.
[`../architecture/knowledge-base.md`](../architecture/knowledge-base.md) owns the design, the measurements, and the open questions.
This record owns only the reasons.

## Context

- The user wants each piece of context in one place, always current, and saved only in the correct form.
- The context store exists as a script with free fields. It accepts a duplicate, a text with many facts, and an old value.
- The Scrum Masters are the only writers. The leads keep their present notes.
- Lists from different authors name the same subject in different ways, and a part of their lines is not verified.

## Decision 1 - One claim is one note

| Option | Advantages | Disadvantages |
|---|---|---|
| **One claim for each note, selected** | One key, one level, and one history for each claim. Two writers rarely change the same file. | Many small files |
| One note for each subject, with many claims | Fewer files, and one read gives a subject | Each write changes a shared file. A model can rewrite many claims at one time. |
| A database file | Fast search | Git cannot show or join its changes, and Obsidian cannot open it. |

## Decision 2 - The key is calculated from the claim

| Option | Advantages | Disadvantages |
|---|---|---|
| **Eight characters of a hash, selected** | The same claim has the same key on each computer. A second import finds it. The key is short. | The key tells nothing to a person. |
| A name that the writer selects | A person can read it. | Two writers select two names for one claim. It costs more tokens in each line. |
| A number in sequence | Very short | Two computers give one number to two claims. |

## Decision 3 - The evidence is a list of lines, and the level is calculated

| Option | Advantages | Disadvantages |
|---|---|---|
| **Lines below the front matter, with a calculated level, selected** | The raw evidence stays. An agent cannot write a level. A better rule applies to all old claims. | Each print calculates the level again. |
| A level field | Simple to read | An agent can write it, and it can disagree with the evidence. |
| Only the last source, as now | No new form | Nothing shows a second source or a contradiction. |

## Decision 4 - A source is the place where the information was born

| Option | Advantages | Disadvantages |
|---|---|---|
| **The address of the origin, selected** | Two agents with one report give one source. A script can compare addresses. | Two pages can copy a third one, and the script does not see it. |
| The name of the agent | Easy to fill | Two agents that read one report look like two sources. |
| A judgement of the Scrum Master | It can see copied pages. | No script can repeat it. |

## Decision 5 - A direct check or the user closes a contradiction

| Option | Advantages | Disadvantages |
|---|---|---|
| **A later `seen` or `told user` line, selected** | No new command. The contradiction and its solution stay visible in the note. | A fact without a system needs the user. |
| The larger number of sources | It needs no person. | Many copies of an old value win against one correct check. |
| A command that closes it | It is explicit. | One more command, and it can close without evidence. |

## Decision 6 - Common words find a similar claim, and the caller decides

| Option | Advantages | Disadvantages |
|---|---|---|
| **A fixed count of common words with a refusal, selected** | The same result each time, no dependency, and a measured error | It does not find other words or another language. |
| A search by meaning | It finds more. | A dependency and a second copy of the data. It cannot separate a duplicate from a changed value ([arXiv 2606.26511](https://arxiv.org/abs/2606.26511)). |
| Only equal text | No false refusal | Each new wording becomes a second place. |
| Join similar claims automatically | No work for the caller | It hides a changed value. |

## Decision 7 - The caller can declare a claim different, and this is visible

| Option | Advantages | Disadvantages |
|---|---|---|
| **A reason for each named claim, kept in the note and listed by `review`, selected** | Two real facts with similar words are possible. The user sees each use in the weekly review. | A bad reason is found only later. |
| No way around | It is strict. | The writer changes words until the check accepts them, and nobody sees it. |
| A general `force` option | Short | It names no claim and no reason. |

## Decision 8 - An unverified claim leaves the view after its date

| Option | Advantages | Disadvantages |
|---|---|---|
| **A level below `reported`, with an automatic review date, selected** | Nothing is lost, and a reader sees the doubt. The brief stays short. | A true claim can leave the view. `brief` prints the number. |
| Refuse unverified claims | The store has only sources. | The import loses a large part of its lines. |
| Keep them visible without a limit | No date | Old doubts fill each brief. |

## Decision 9 - No word index

| Option | Advantages | Disadvantages |
|---|---|---|
| **Read all notes, selected** | No second copy. 374 ms for 2000 claims. | The time grows with the number of notes. |
| SQLite FTS5 of the Python standard library | Fast for many notes | A second copy that can be old. It is not necessary at the measured size. |

## Decision 10 - A person names each piece of an old note

| Option | Advantages | Disadvantages |
|---|---|---|
| **A list with a line for each piece, selected** | The script proves that no piece was forgotten. | Work for each old note |
| Copy the full text into one claim | No work | The text is not one claim. |
| Let a model split the notes without a check | Fast | Nobody sees a lost part. |

## Decision 11 - Bash keeps the entry, and one Python file has the rules

| Option | Advantages | Disadvantages |
|---|---|---|
| **`bin/fm-context.sh` with one Python file, selected** | One command and one lock for the caller. Python handles accents. Other scripts here use Python also. | Two languages in one tool |
| Only Bash and `awk` | One language | The words of Portuguese need tables for accents, and versions of `awk` are different. |
| A new Python tool | One language | Two writers of one store |

## Consequences

- The Scrum Master must decide at each refusal. This is the cost of one place for each fact.
- Items, projects, recurring tasks, and `kpi/` do not change.
- Claims in two languages are not compared well, so one language is recommended.
- A confirmed lesson changes a rule only through a PR.
- The notes of a lead can still repeat a claim, because no check reads them. The user accepted this.
