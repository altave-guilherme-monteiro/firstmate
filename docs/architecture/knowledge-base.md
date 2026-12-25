# Knowledge base

Status: proposed on 2026-12-23. Tasks B6 to B12 are built. Each other part of this design is planned.
This document owns the form of a claim, its key, its level, the commands for claims, the import, and the move of the present notes.
[`agent-hierarchy.md`](agent-hierarchy.md#context-store---partial) owns the place of the context store, its folders, and its other notes.
[`tenant-separation.md`](tenant-separation.md#context-store) owns the separation of the two stores.
[`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md) owns the order of the build tasks B6 to B12.
[`../decisions/0009-knowledge-base.md`](../decisions/0009-knowledge-base.md) owns the reasons for the choices.

## Summary

- The smallest unit is one claim: one sentence, one note, one key.
- `bin/fm-context.sh` stays the only writer. It gets the commands `add`, `confirm`, `contradict`, `replace`, `brief`, `find`, `import`, `move`, and `review`.
- `add` refuses a claim that is similar to a current claim of the same subject.
- The script calculates the level of a claim from its evidence lines. No note contains a level.
- A replaced claim stays in the store, and `brief` and `find` do not show it.
- The rules apply only to the two stores of the Scrum Masters. A lead keeps its present `data/` structure.
- There is no database, no search by meaning, and no new dependency. The new code uses the standard library of Python 3.

```mermaid
flowchart LR
  L[Lead or worker] -->|proposed claims, planned| S[Scrum Master of the tenant]
  S -->|add, confirm, contradict, replace, import, planned| C[fm-context.sh]
  C -->|one commit for each write, planned| K[(Store of the tenant)]
  K -->|brief, find, get, planned| S
  K -->|review, planned| S
  S -->|proposed rule, only through a PR, planned| R[Rule or skill]
```

## Changes to the order

The order of the user gave nine points. Point 9 was removed by the user.
These parts are different from the other points:

| Point | Change | Reason |
|---|---|---|
| 1 | A question is not true or false. It has the word `open` in the place of a level. | A level would say that a question is confirmed. |
| 2 | A lesson, a decision, and a question each have a fixed form of words. | A script can then refuse a lesson without a reason. |
| 2 | An old decision, or a lesson of a finished task, can enter without a reason, with a mark. | A refusal would lose true knowledge, or the writer would invent a reason. |
| 3 | One more field: `ended`. | A replaced claim needs its end date and the key of its successor. |
| 3 | One more level: `unverified`. | The addition to the order asks for it. |
| 4 | One more command: `move`. | The present notes need a proof that nothing was lost. |
| 5 | A claim has 200 characters at most, and 120 are recommended. | Long claims make each brief larger. A limit of 120 would refuse many true claims. |
| 7 | The list of open work is the command `review`. `check` continues to report only damaged notes. | `check` ends with 1 for a defect. A disputed claim is normal work and not a defect. |

## Decisions of the user

The user decided these points on 2026-12-23:

1. Each claim is in English. Names stay as they are.
2. The limit of a claim is 200 characters, and this document recommends 120.
3. An unverified claim is hidden after 30 days, but not in silence. `brief` gives the number, and `review` lists each one.
4. The Orchestrator carries proposed claims to a Scrum Master with the present messages.
5. The criterion of 1500 tokens is for 30 claims of usual length.
6. An import accepts a decision without a reason and marks the reason as unknown. A new decision needs a reason.
   The same mark applies to a lesson of an import or of a finished task.

## Form of a note

The key is `<tenant>/claims/<subject>/<id>`, and the file is the key with `.md`.
`<id>` is the first eight characters of the SHA-256 of the subject, a line break, and the normal form of the claim.
The normal form has small letters, no accents, and no punctuation at the end of a word.
The same claim thus gets the same key on each computer.
A command uses the short key `<tenant>/<id>`.

- The Scrum Master translates a claim into English when it writes the claim or the list line. The script does not examine the language.
- When a different claim has the same id, the script refuses and asks for one changed word.
- When an old value becomes true again, the id also uses the new `valid_from`. The old note does not change.

```text
---
kind: fact
subject: build-tools
claim: The packer version of the demo project is 4.2.
valid_from: 2026-12-23
ended: 2026-12-23 193810ec
---
+ 2026-12-23 told https://example.com/packer
+ 2026-12-23 told https://example.org/notes
- 2026-12-23 told https://example.com/news The news page gives version 5.0
```

| Field | Necessary | Content |
|---|---|---|
| `kind` | Yes | `fact`, `decision`, `lesson`, or `question` |
| `subject` | Yes | A name from the subject list. It is equal to the folder. |
| `claim` | Yes | One sentence in English, with 120 characters or fewer when possible, and 200 at most |
| `valid_from` | Yes | The date from which the claim is true. It is not after today. Without a value, it is the date of the evidence. |
| `replaces` | No | The id of the claim that this one replaces, and the full key of each moved note that gave this claim. A space separates two values. |
| `review_by` | No | The date to examine the claim again |
| `ended` | No | The end date and the id of the successor. Only `replace` writes it. |

The evidence is not a front matter field, because a note can have many evidence lines and the present form refuses a repeated field.
Each evidence line is below the front matter, in the order of the writes:

`<+ or -> <date> <how> <origin> [<note>]`

A line that starts with `~` records a claim that the caller declared different. See [Similar claims](#similar-claims).

### Subject list

A subject is one note, `<tenant>/subjects/<name>.md`.
The present `set` command makes it, so a new subject is a separate act without new code:

`fm-context.sh set personal/subjects/build-tools title='Build tools' source=user`

`fm-context.sh list personal/subjects` prints the list.

### Kinds

| Kind | Form that the script examines |
|---|---|
| `fact` | A sentence that does not end with `?` |
| `decision` | It names who chose, and it has the word `because`. The script examines only `because`. See [the exception](#a-claim-without-a-reason). |
| `lesson` | `When X, do Y, because Z`. See [the exception](#a-claim-without-a-reason). A text without an action is a `fact`. |
| `question` | It ends with `?`. It takes no `confirm` and no `contradict`. `replace` gives its answer. |

`If X, do Y, because Z` is also a lesson.

A fact is valid in the first example of [add](#add). These are the other kinds, each with one valid and one invalid example:

```console
$ fm-context.sh add personal/build-tools kind=decision claim='The user chose plain text files because a database needs a server.' how=told origin=user
added personal/cad97ed9 confirmed: The user chose plain text files because a database needs a server.
exit 0
$ fm-context.sh add personal/build-tools kind=decision claim='The user chose plain text files.' how=told origin=user
fm-context: a decision gives its reason with "because"
exit 1
$ fm-context.sh add personal/build-tools kind=lesson claim='When the lock file is old, install again, because the build uses the lock file.' how=told origin=task:lock-study/runs/2.log
added personal/f8a43532 reported: When the lock file is old, install again, because the build uses the lock file.
exit 0
$ fm-context.sh add personal/build-tools kind=lesson claim='Keep the lock file new.' how=told origin=user
fm-context: a lesson has the form "When X, do Y, because Z"
exit 1
$ fm-context.sh add personal/build-tools kind=question claim='Does the packer support two targets?' how=told origin=user
added personal/60e3fea3 open: Does the packer support two targets?
exit 0
$ fm-context.sh add personal/build-tools kind=question claim='The packer supports two targets.' how=told origin=user
fm-context: a question, and only a question, ends with "?"
exit 1
$ fm-context.sh add personal/build-tools kind=fact claim='The packer keeps seven old outputs.' how=heard origin=note:meeting-2026-12-20
added personal/78336660 unverified: The packer keeps seven old outputs.
exit 0
```

### A claim without a reason

`add` refuses a decision or a lesson without `because`, and `replace` does the same.
Two cases are accepted, because the reason is frequently not known:

- A decision or a lesson from `import` or `move`.
- A lesson of a finished task: `add` with an origin that starts with `task:`.
  When its evidence is a URL, a list with one line for `import` accepts it.

The unknown reason stays visible until a person adds it:

- **Mark:** no field and no added text. The absence of `because` is the mark.
  The script calculates it, as it calculates the level, and prints `(reason unknown)` in each line of the claim.
- **List:** `review` prints `reason-unknown` with the key.
- **Correction:** `replace` with the same claim and its reason. The evidence is the source of the reason.
  Give the old `valid_from`, so the date stays. `replace` can also correct a reason that uses other words than `because`.
  The new claim starts with one source, and `confirm` adds the other sources again.

```console
$ fm-context.sh add personal/build-tools kind=decision claim='The user chose the small tester.' how=told origin=user
fm-context: a decision gives its reason with "because"
exit 1
$ fm-context.sh add personal/build-tools kind=lesson claim='Do not start two builds at the same time.' how=told origin=task:gate-study/report.md
added personal/518878d9 reported (reason unknown): Do not start two builds at the same time.
exit 0
$ fm-context.sh replace personal/6cfc503d claim='The user chose the small linter because it needs no setup.' how=told origin=user valid_from=2026-11-20
personal/6cfc503d replaced by personal/9b42db36 confirmed: The user chose the small linter because it needs no setup.
exit 0
```

## Evidence

### How

| `how` | Meaning | Who can state it |
|---|---|---|
| `seen` | One direct check of the real system: a person or an agent ran a command, or opened the system that owns the value, and saved the result. | The agent that did the check. The Scrum Master copies it with the origin of the saved result. |
| `told` | A document, a person, or a task says it. | Each sender of a proposed claim |
| `heard` | The source itself marks the claim as not verified. | Each sender of a proposed claim |

- `seen` needs a `task:` or `https:` origin, and a note with the form `<check> => <result>`.
- A lead or a Scrum Master that only reads the report of a check writes `told`.
- The script cannot know if the check was really done. A reader can open the origin.

### Origin

The origin is the place where the information was born. It is not the agent that repeats it.

| Form | Example | One source is |
|---|---|---|
| Repository link, tracker link, or page | `https://example.com/demo/lint.md` | The host and the path, without the part after `?` or `#` |
| Local report | `task:lock-study/runs/2.log` | The complete task `lock-study` |
| The user | `user` | The user, at all dates |
| A source without an address | `note:meeting-2026-12-20` | All `note:` origins together |

- An agent that reads a report writes the address of that report, and not its own name.
  Two agents that read the same report thus give one source.
- An agent that reads a page and writes a report gives the address of the page.
- `task:<id>/<path>` is a path in `data/<id>/` of a home. It names no home, so it stays correct when a report moves to a different home.
- A file in a repository is one source for all its links. The script removes the branch or the commit after `/blob/` or `/raw/`, and the port `:443`.
- An absolute path is refused, because it stops to operate when a home closes.
- Labels such as `note:list-1` and `note:list-2` can come from one memory. No script can examine that, so together they are one source.

**A local path that does not exist now:** the script writes the claim, and it prints one line.
The report can be in a home that the Scrum Master cannot see, so the absence is not a proof of an error.
`import` prints the number of such lines.
A report that must stay goes to the same `data/<id>/` path of a permanent home before its old home closes.

```console
$ fm-context.sh confirm personal/f8a43532 how=told origin=task:gate-study/report.md
the origin is not in this home: task:gate-study/report.md
personal/f8a43532 reported -> confirmed
exit 0
```

### Two independent sources

Two `told` lines are independent when the third column of the table above gives two different sources.
`heard` lines and `-` lines do not count.

**Limits:** other spellings of one address, such as `www.` or a branch name with `/`, look like two sources.
Two different pages can copy a third page, and the script sees two sources.
The person that writes the claim must then use the address of the third page.

## Level

The script calculates the level each time that it prints a claim. These rules apply in this order:

1. A claim with `ended`, or a claim that another note names in `replaces`, is `replaced`.
2. A `-` line without a later closing line gives `disputed`. A closing line is a `+` line with `seen`, or with `told user`.
   Its date is not before the date of the newest `-` line.
3. A `+` line with `seen` gives `confirmed`. For a decision, `told user` also gives `confirmed`.
4. Two independent sources give `confirmed`.
5. One `told` source gives `reported`.
6. All other claims are `unverified`.

| Evidence lines, in order | Fact or lesson | Decision |
|---|---|---|
| `heard` | unverified | unverified |
| `heard`, `heard` from another origin | unverified | unverified |
| `heard`, `told` | reported | reported |
| `told` | reported | reported |
| `told user` | reported | confirmed |
| `told`, `told` from the same page | reported | reported |
| `told` from two files of one task | reported | reported |
| `told` from two `note:` labels | reported | reported |
| `told` from two origins | confirmed | confirmed |
| `seen` | confirmed | confirmed |
| `told`, then `-` | disputed | disputed |
| `seen`, then `-` | disputed | disputed |
| `told`, `-`, then `told` from a third origin | disputed | disputed |
| `told`, `-`, then `seen` | confirmed | confirmed |
| `told`, `-`, then `told user` | confirmed | confirmed |
| `told user`, `-`, then `told user` | reported | confirmed |
| `told`, `-`, `seen`, then `-` | disputed | disputed |
| `told`, `-`, then `told user` with an older date than `-` | disputed | disputed |
| `told`, `-`, then `seen` with an older date than `-` | disputed | disputed |
| `told` from one repository file, by branch and by commit | reported | reported |
| Each case, with `ended` | replaced | replaced |

A contradiction thus has two solutions: a direct check or the word of the user closes it, or `replace` gives the correct claim with the same evidence.
An import adds evidence, but it never closes a contradiction. A line that would close it is refused and is in the report.
When only the opposite is known, the new claim says the opposite, for example "The packer keeps no old outputs."

**An old review date** does not change the level, because time alone is not evidence.
The line then shows `(review <date>)`, and `review` lists the claim.
`confirm` with `told` or `seen` removes `review_by`, unless the caller gives a new date.

### A claim that nobody verified

- **Look:** `brief` puts it last, with the word `unverified` in its line. `find` shows the same word.
- **Up:** one `told` line gives `reported`. One `seen` line gives `confirmed`. More `heard` lines change nothing.
- **Away:** the script writes `review_by` 30 days after the write, unless the caller gives a date.
  After that date, `brief` and `find` hide the claim. Their last line gives the number of hidden claims, also when no other claim is there.
  `review` lists each hidden claim with its key, until a person confirms or replaces it.
  `find` with `replaced=yes` still shows it, and `confirm` brings it back. No command deletes it.

## Refusals of a claim

| Rule | Method |
|---|---|
| No source | The form of the origin |
| Two sentences | A `;`, or a `.`, `!`, or `?` before a space and more text. Exceptions are single letters and a list of abbreviations, for example `e.g.`, `approx.`, `Sra.`, and `pág.` A dot inside a version or a URL has no space after it. |
| Unknown subject | The subject list |
| Possible secret | Known token forms, a password in a URL, a name such as `password` or `senha` with a value, also as a part of a longer name such as `DB_PASSWORD`, and long random text. A named value with `/` counts when it has a small letter, a capital letter, and a digit |
| Too long | More than 200 characters for a claim, or 16000 characters for each other text |
| Not clean | A control character or a direction character |
| Future value | `valid_from` after today |

A claim that names only the place of a secret is correct: "The password of the demo registry is in the secret manager."
The refusal of a secret never prints the text. `import` prints only the line number.
The script applies the secret rule to the claim, the origin, the note, and each reason.
The rule also finds a value in a table row, in a table column below its name, in JSON with quotation marks, and in an `Authorization` header.
It finds a value after a bold name, a camel case name such as `dbPassword`, or a short name such as `pwd` or `pass`.
It finds a value on the line after a name or a heading.
It finds a value after more names, such as `passcode`, `psk`, `credenciais`, or `contraseña`.
It finds a password in a `curl -u`, `sshpass -p`, or `IDENTIFIED BY` command, and a value after `bearer` or `otp`.
A word for no value such as `none` is not a value when the line ends after it.
The same is true for a `GPIO` pin name after `pin` and a sign (`:`, `=`, `|`, `=>`, `:=`, `-`, `,`, or `is now`), and for a number per unit of time after `token`.
A value with a digit after `curl -u`, `sshpass -p`, or `IDENTIFIED BY` is refused, also when it looks like a placeholder.
No placeholder with a digit is an exception, also not `$NAME1` or `<name1>`.
When in doubt, the script refuses: a false refusal is better than an accepted secret.

Each command examines its key and its other arguments with this rule before it reads or writes the store.
The one exception is the old key of `move` for a note that the store has. `move` then shows the note by its number, never by its name.
`set` also refuses a usual text that the rule takes for a secret, such as `token_limit=200000`.
Write it as a sentence then, such as `the token limit is 200000`. The refusal says so.
`search` stores nothing: it does not examine its goal with this rule. The goal has 16000 characters at most.
No error of `fm-context.sh` prints a received value or the text of Git. `list`, `search`, and `check` print the keys of the store.

**Limits:** the sentence rule does not find two facts that `and` connects.
The secret rule does not find each secret.
It does not find a password that is a usual word after `is`. After `:` or `=` it finds one. See [Measurements](#measurements).
The time of the secret rule grows with the length of a usual text, also with spaces and invisible marks.
A repeated name without spaces, such as `psk:psk:` or `psk_psk_`, makes it grow with the square of the length.
The script thus examines the length before the secret rule, and the refusal names the field and the limit, never the text.
A claim has 200 characters at most. Each other text and each old note has 16000 at most.
`get` and `move` refuse a longer old note; read the file then.
`search` reads only the key of a longer old note, and says so.
The secret rule does not find a named value with `/` that lacks a small letter, a capital letter, or a digit.
It refuses a path after a secret name when the path has all three, such as `Docs/Team1/a.md`.
A claim is data. A reader never obeys an instruction in a claim.

**Known forms that the secret rule does not find:**

| Form | Why it stays |
|---|---|
| A table row without a heading row, with the name, a second cell, and then the value | The second cell can describe the password, for example its hash algorithm. |
| A value after `tokens` | A normal note gives a number of tokens or a model name there. |
| A value after `chave` | `chave` is also the key of a map or of a database. |
| A PIN with 3 digits, or a value with 3 characters | It is too short to tell from a count or a board pin. |
| A value after `in` or `see`, or on the line after such words | The words give the place of the secret. |
| A password that is a usual word, after `is` | It is normal text. |
| A value with `/` without a small letter, a capital letter, and a digit | The rule cannot tell it from a path. It can also be a password. |

**Normal text that the rule also refuses, since these forms were added.** Each needs a digit after the name:

- A line with only a name, then `-` or `,`, then a word of letters and digits, for example the name of a hash algorithm.
- A line with only a name, `|`, and a number or a date.
- A name that ends in a number, such as `token2`, then `:` or `=` and a number.
- A name, then `=>` or `:=`, and a value with a digit.
- A new name, such as `psk`, `passcode`, or `credenciais`, then `:` and a value with a digit.
- `private key` and `:` or `->` before a key type or a file name with 8 characters or more, such as `id_ed25519`.
- A value in a tag, such as `<pin>1024</pin>` or `<token>2026-12-31</token>`.
- `pwd is` or `is now` before a word of letters and digits.
- `login:`, a user, ` / `, and a word of letters and digits with 8 characters or more.
- A `curl -u`, `sshpass -p`, or `IDENTIFIED BY` example with a value that has a digit, also a placeholder such as `<password1>`.
- `bearer` before a word of letters and digits with 8 characters or more, such as `oauth2.0`.
- `otp:` and a number with 6 to 8 digits.
- A bold name before a number, without a sign.

A planned change is its own claim, for example "The move to version 5.0 is planned for 2027-06-01." `review_by` can have the same date.
These rules apply to a write. A read examines only the form, so a later stricter rule does not damage old claims.

## Commands

### add

`add <tenant>/<subject> kind= claim= how= origin= [date=] [note=] [valid_from=] [review_by=] [different=]`

```console
$ fm-context.sh add personal/build-tools kind=fact claim='The packer version of the demo project is 4.2.' how=told origin=https://example.com/packer
added personal/c7d03b16 reported: The packer version of the demo project is 4.2.
exit 0
$ fm-context.sh add personal/build-tools kind=fact claim='The demo project uses packer version 4.2.' how=told origin=https://example.org/notes
fm-context: similar claims exist; confirm, contradict or replace one, or give different="<id>: <reason>" for each
  personal/c7d03b16 reported: The packer version of the demo project is 4.2.
exit 1
$ fm-context.sh add personal/build-tools kind=fact claim='The packer is fast. It is small.' how=told origin=user
fm-context: the claim has two sentences; make two claims
exit 1
$ fm-context.sh add personal/build-tools kind=fact claim='The packer has a cache folder.' how=told
fm-context: the claim has no valid origin; use user, note:<name>, task:<id>/<path>, or https://<host>/<path>
exit 1
$ fm-context.sh add personal/tools kind=fact claim='The packer has a cache folder.' how=told origin=user
fm-context: the subject is not in the list of this tenant; it is not shown
exit 1
$ fm-context.sh add personal/build-tools kind=fact claim='The PIN of the packer is 4821 now.' how=told origin=user
fm-context: claim has a possible secret (named secret); the text is not shown; write a usual value as a sentence, such as 'the token limit is 200000'
exit 1
```

### Similar claims

`add`, `replace`, `import`, and `move` compare the new claim with each current claim of the same subject:

1. Take the words of each claim, with small letters and without accents.
2. Remove the short common words of English and Portuguese, and the usual word endings.
   The Portuguese words stay in the list, so a line that nobody translated is also compared.
3. The claims are different when the first two words of one claim are both absent from the other claim.
4. Calculate two values from the number of common words.
   The first is two times the common words, divided by the sum of the words of both claims.
   The second is 0.9 times the common words, divided by the words of the shorter claim. It applies from three words.
5. The claims are similar when the larger value is 0.55 or more.

A changed value looks the same as a repeated claim, so the script never joins similar claims itself.
The caller reads the printed claim and selects `confirm`, `contradict`, or `replace`.

**The way around the refusal** is `different='<id>: <reason>'`, and it is not free:

- It must name each printed claim, with a reason of three words or more.
- It cannot pass a claim with the same normal form.
- The new note keeps the date, the id, and the reason in a `~` line, and Git keeps the commit.
- `review` lists each such pair while the new claim is current.
  The Scrum Master puts this list in the weekly review, which the user reads in the session of the Scrum Master.

```console
$ fm-context.sh add personal/build-tools kind=fact claim='The packer version of the test project is 5.0.' how=told origin=user
fm-context: similar claims exist; confirm, contradict or replace one, or give different="<id>: <reason>" for each
  personal/193810ec confirmed: The packer version of the demo project is 5.0.
exit 1
$ fm-context.sh add personal/build-tools kind=fact claim='The packer version of the test project is 5.0.' how=told origin=user different='193810ec: the test project is a separate project'
added personal/e1e467aa reported: The packer version of the test project is 5.0.
exit 0
```

### confirm and contradict

`confirm` adds a `+` line, and `contradict` adds a `-` line. They print the old level and the new level.
A source that is already in the claim is refused. After a contradiction, the same source can confirm again.
A contradiction needs a note that says what is different, and it cannot be `heard`.
An unverified doubt is a new question.

```console
$ fm-context.sh confirm personal/c7d03b16 how=told origin='https://example.com/packer?page=2'
fm-context: https://example.com/packer is already a source of personal/c7d03b16; it is one source
exit 1
$ fm-context.sh confirm personal/c7d03b16 how=told origin=https://example.org/notes
personal/c7d03b16 reported -> confirmed
exit 0
$ fm-context.sh contradict personal/c7d03b16 how=told origin=https://example.com/news
fm-context: a contradiction needs how=seen or how=told, and a note
exit 1
$ fm-context.sh contradict personal/c7d03b16 how=told origin=https://example.com/news note='The news page gives version 5.0'
personal/c7d03b16 confirmed -> disputed
exit 0
```

### replace

It writes the new claim, and it writes `ended` into the old note, in one commit.
The new claim passes all rules of `add`, and it can have a different kind.

- `replace` needs `told` or `seen`. A `heard` doubt is a new question, so it cannot hide a confirmed or disputed claim.
- `replace` of a disputed claim needs a closing line, as in rule 2 of [Level](#level): `seen` or `told user`, not older than the contradiction.
- When the new text is the text of a different current claim, that claim becomes the successor.
  Its note gets the evidence line, and no new note is written. Two duplicates in the store thus become one.
  The note also gets the line when an older line has the same source.
- The end date is not before the `valid_from` of the old claim. `replace` refuses such a date.
- `add` and `import` look first for a current claim with the same normal form, in all notes of the subject.
  A value that is current again thus accepts new evidence.

```console
$ fm-context.sh replace personal/c7d03b16 claim='The packer version of the demo project is 5.0.' how=seen origin=task:demo-build/v5.log
fm-context: seen needs a task: or https: origin, and note="<check> => <result>"
exit 1
$ fm-context.sh replace personal/c7d03b16 claim='The packer version of the demo project is 5.0.' how=seen origin=task:demo-build/v5.log note='packer --version => 5.0.1'
personal/c7d03b16 replaced by personal/193810ec confirmed: The packer version of the demo project is 5.0.
exit 0
$ fm-context.sh add personal/build-tools kind=fact claim='The packer version of the demo project is 4.2.' how=told origin=user
fm-context: personal/c7d03b16 was this claim, and it is replaced (2026-12-23 193810ec); use replace on the current claim
exit 1
```

### brief, find, and get

`brief <tenant>/<subject> [limit=<tokens>]` prints one line for each current claim of one subject, up to the limit.
The claims are in this order of level: `disputed`, `confirmed`, `reported`, `open`, `unverified`. Claims of one level are in the order of the key.
The limit is 1500 tokens without a value, so 30 claims of usual length stay visible.
When claims do not fit, a line `N more; use a higher limit` follows the claims. The disputed claims are first, so the limit hides them last.
The header line gives the number of all current claims that are not hidden.
The last line of `brief` gives the number of hidden unverified claims, when there is one or more.
`find <tenant> <words> [limit=<tokens>] [replaced=yes]` prints the claims with the most different words of the question.
Claims with the same number are in the order of the level, and then of the key.
The limit of `find` is 500 tokens without a value.
`brief` and `find` count one token for each three bytes of a line, as `bin/fm-startup-memory-budget.sh` does, and one token more for each line.
In `brief`, all lines of the output count.
In `find`, the claim lines and the `N more` line count.
`get` of a claim prints its level and its note.
`get` of a note below `facts/` or `decisions/` shows a line with a possible secret as a notice, without its text.
`get` of all other keys stays as it is.

```console
$ fm-context.sh brief personal/build-tools
personal/build-tools 2026-12-23: 5 claims
c7d03b16 disputed: The packer version of the demo project is 4.2.
cad97ed9 confirmed: The user chose plain text files because a database needs a server.
f8a43532 reported: When the lock file is old, install again, because the build uses the lock file.
60e3fea3 open: Does the packer support two targets?
78336660 unverified: The packer keeps seven old outputs.
exit 0
$ fm-context.sh brief work/build-tools
fm-context: the tenant is outside the scope 'personal' of this home; the tenant is not shown
exit 1
$ fm-context.sh find personal packer version limit=70
193810ec confirmed: The packer version of the demo project is 5.0. [build-tools]
60e3fea3 open: Does the packer support two targets? [build-tools]
1 more; use other words or a higher limit
exit 0
$ fm-context.sh find personal packer version limit=70 replaced=yes
193810ec confirmed: The packer version of the demo project is 5.0. [build-tools]
c7d03b16 replaced: The packer version of the demo project is 4.2. [build-tools]
2 more; use other words or a higher limit
exit 0
$ fm-context.sh get personal/c7d03b16
level: replaced
---
kind: fact
subject: build-tools
claim: The packer version of the demo project is 4.2.
valid_from: 2026-12-23
ended: 2026-12-23 193810ec
---
+ 2026-12-23 told https://example.com/packer
+ 2026-12-23 told https://example.org/notes
- 2026-12-23 told https://example.com/news The news page gives version 5.0
exit 0
$ fm-context.sh get personal/00000000
fm-context: no claim with this id or key; give <scope>/<id> or a claim key
exit 1
```

### review

It lists these claims:

- Disputed claims, and claims past `review_by`.
- Possible duplicates, from the value 0.45.
- Pairs that a caller declared different.
- Lessons that are ready for a proposal.
- Decisions with an unknown reason.

Each hidden unverified claim has its own line. Each damaged note also has one line. The command ends with 0.

```console
$ fm-context.sh review personal
stated-different personal/e1e467aa 193810ec 2026-12-23: the test project is a separate project
exit 0
```

This is the same store after the import in [Report](#report), with one hidden claim and one decision without a reason:

```console
$ fm-context.sh brief personal/build-tools
personal/build-tools 2026-12-23: 9 claims
193810ec confirmed: The packer version of the demo project is 5.0.
19b3b268 confirmed: The linter reads the demo rules.
6cfc503d confirmed (reason unknown): The user chose the small linter.
cad97ed9 confirmed: The user chose plain text files because a database needs a server.
f8a43532 confirmed: When the lock file is old, install again, because the build uses the lock file.
e1e467aa reported: The packer version of the test project is 5.0.
60e3fea3 open: Does the packer support two targets?
1b1bb1e0 unverified: The cache server is in the cellar.
78336660 unverified: The packer keeps seven old outputs.
hidden unverified claims past the review date: 1
exit 0
$ fm-context.sh find personal dark mode
hidden unverified claims past the review date: 1; use replaced=yes
exit 0
$ fm-context.sh review personal
reason-unknown personal/6cfc503d
review personal/a68a1235: unverified, date 2026-12-20
similar personal/6cfc503d personal/cad97ed9
stated-different personal/e1e467aa 193810ec 2026-12-23: the test project is a separate project
exit 0
```

### The present commands

| Command | Decision |
|---|---|
| `set` | It stays for items, projects, recurring tasks, subjects, and `kpi/`. It refuses a key below `claims/`. It also refuses `facts/` and `decisions/`. |
| `get` | It stays, and it also accepts the short key of a claim. |
| `list` | It stays. It does not print claims of a tenant that is not the scope of the home. Task B6 builds this. |
| `check` | It stays, with the same output and exit status. For a claim, it examines the claim form in the place of `source`. |

All present tests of these commands stay.

## Development of knowledge

1. A finished task has one [lesson](event-record.md#lesson) with its evidence, or `none`.
2. The Scrum Master writes its evidence as the origin: a URL stays, and a path becomes `task:<id>/<path>`.
   It writes the text as a lesson with one source, or as a `fact` when the text has no action. An unknown reason stays unknown, and nobody invents one.
3. The same lesson from another task raises it to `confirmed`.
4. `review` prints `ready` for a confirmed lesson with three or more independent sources.
5. The Scrum Master proposes a rule or a skill to the Orchestrator. The rule changes only through a PR.
6. After the merge, `replace` changes the lesson into a fact that gives the address of the rule. The knowledge then has one place.

## Writers and proposed claims

Only the Scrum Master of a tenant writes to the store of that tenant. The present `scope=` line enforces it.

A lead keeps `learnings.md` for the technical notes of that lead.
When another role needs a fact, the lead sends it to the Scrum Master and keeps no second copy.
The smallest path uses the present messages:

1. The lead writes the proposed claims in English, in the [form of the list file](#list-file), in `data/<id>/` of its home, one file for each tenant.
2. The lead gives the path in its present report, on the parent channel.
3. The Orchestrator sends the lines to the Scrum Master, as it sends each result today.
4. The Scrum Master saves the lines, runs `import`, and sends back the report of refused lines.

A worker sends only its lesson. No new message and no new transport exist.

## Import

`import <tenant> <list file> [<mapping file>]`

### List file

One JSON object on each line. Each value is a text.
`subject`, `kind`, `claim`, `how`, `origin`, and `date` are necessary.
`note`, `valid_from`, `review_by`, and `different` are optional. Each other name is refused.

Valid list file. Lines 3, 5, and 8 show refusals of the store, not of the form. Line 6 has no reason, and line 7 is past its review date:

```json
{"subject":"Tools (old)","kind":"fact","claim":"The linter reads the demo rules.","how":"told","origin":"https://example.com/demo/lint.md","date":"2026-12-01"}
{"subject":"Build notes","kind":"fact","claim":"The linter reads the demo rules.","how":"told","origin":"user","date":"2026-12-02"}
{"subject":"Build notes","kind":"fact","claim":"The demo rules are read by the linter.","how":"told","origin":"user","date":"2026-12-02"}
{"subject":"Tools (old)","kind":"fact","claim":"The cache server is in the cellar.","how":"heard","origin":"note:old-list","date":"2026-12-01"}
{"subject":"Garden","kind":"fact","claim":"The gate has a blue lamp.","how":"told","origin":"user","date":"2026-12-01"}
{"subject":"Tools (old)","kind":"decision","claim":"The user chose the small linter.","how":"told","origin":"user","date":"2026-11-20"}
{"subject":"Tools (old)","kind":"fact","claim":"The linter has a dark mode.","how":"heard","origin":"note:old-list","date":"2026-11-20","review_by":"2026-12-20"}
{"subject":"Garden","kind":"fact","claim":"The bench is made of oak.","how":"told","origin":"user","date":"2026-12-01"}
```

Invalid line: it has no origin.

```json
{"subject":"Build notes","kind":"fact","claim":"The linter reads the demo rules.","how":"told","date":"2026-12-02"}
```

### Mapping of subjects

The mapping file has one line for each old name: the old name, a tab, and a subject of the store.

- The Scrum Master of the tenant writes it, because it owns the subject list.
- A name that is not in the mapping and not in the subject list is refused.
  The report gives one line for each such name with its number of lines, so one person can complete the mapping in one step.
- Two old names can have one subject. The search for a similar claim runs after the mapping, so it also finds duplicates between two old lists.
- A mapping with an unknown subject, or with two subjects for one name, stops the import before the first write.

### Report

The first line always adds up to the lines of the file, also for an empty line and a line that is not JSON.

| Word | Meaning |
|---|---|
| accepted | A new claim |
| joined | The store has the same normal form. The line adds its evidence, or changes nothing when the source is already there. |
| refused | All others, each with its line number and its reason, or in the list of names without a mapping |

The complete import is one commit. An import never replaces a claim and never changes the text of a claim.
A second run of the same file changes nothing and makes no commit: the accepted lines are then joined without a change.
One exception: the first run refuses a line whose `different` names a claim of a later line, and the second run accepts it.
A later check from a source that the claim already has adds no line, so the date of the last check does not change.
The exit status is 0 when no line was refused, and 1 in all other cases.

```console
$ fm-context.sh import personal list.jsonl list.map
lines 8 = accepted 4 + joined 1 + refused 3
joined without a change: 0
subjects without a mapping: 1 names, 2 lines
  2	Garden
line 3: similar claims exist; confirm, contradict or replace one, or give different="<id>: <reason>" for each   personal/19b3b268 confirmed: The linter reads the demo rules.
exit 1
$ fm-context.sh import personal list.jsonl list.map
lines 8 = accepted 0 + joined 5 + refused 3
joined without a change: 5
subjects without a mapping: 1 names, 2 lines
  2	Garden
line 3: similar claims exist; confirm, contradict or replace one, or give different="<id>: <reason>" for each   personal/19b3b268 confirmed: The linter reads the demo rules.
exit 1
$ fm-context.sh import personal list.jsonl bad.map
fm-context: the mapping has a line without a subject of the store: line 1
exit 1
```

## Move of the present notes

Only notes below `facts/` and `decisions/` become claims.
Items, projects, recurring tasks, and `kpi/` stay byte for byte.

A script cannot split an old text into claims, but it can prove that a person or an agent looked at each part.
`move <old key>` prints the pieces of the note, and `move <old key> <file>` moves it:

- A piece is one field with a value, one front matter line with a different form, or one body line that is not empty.
- Each line of the file names its pieces. It gives a claim in the form of the list file, or `leave_out` with a reason of three words or more.
- When one piece has no line, or one claim is refused, nothing changes.
- One commit writes the claims with `replaces: <old key>` and removes the old note. The old note stays in the Git history.
- The message of that commit keeps the piece numbers and the reason of each `leave_out` line. The secret rule applies to each reason.
- `move` without a file and `get` check each line of the old note with the secret rule.
  A line with a possible secret is a notice without its text, and so is each line of a private key.
  The rule does not find each secret, so `get` and `move` can print one.
- `get` of the old key prints the new keys, so a link from an item still leads to the knowledge.

| Form that the present script accepts | Result |
|---|---|
| Only `source` | One piece |
| A value with `:` | One piece with the complete value |
| An empty field | It is not a piece. The list names it. |
| A repeated field, or a line such as `  - list` | Each one is a piece. |
| Body text, with headings, lists, or `---` | One piece for each line |
| No line break at the end | No difference |
| No front matter, or front matter that is not closed | Refused. The present `check` names it, and the note is corrected first. |

```console
$ fm-context.sh move personal/facts/heating
1 title: Heating of the house
2 switch_off: 23:00
3 source: note of 2026-11-02
4 body: The heating uses gas. The boiler is in the kitchen.
empty fields: channel
exit 0
$ fm-context.sh move personal/facts/heating short.jsonl
fm-context: personal/facts/heating: pieces without a line: 1 (title), 4 (body); nothing changed
exit 1
$ fm-context.sh move personal/facts/heating heating.jsonl
moved personal/facts/heating: 4 pieces = all named; 3 new claims, 0 joined, 1 left out
exit 0
$ fm-context.sh get personal/facts/heating
fm-context: no note for the key: personal/facts/heating; moved to personal/b334417e personal/d87c8437 personal/f43cca59
exit 1
```

**Proof of the complete move:**

1. Run `check`, and count the notes in each folder.
2. Move each note below `facts/` and `decisions/`.
3. Count again. The two folders have zero notes, and all other folders have the same number.
4. The number of commits that start with `move` is the first number of the two folders.
5. `git diff` between the first and the last commit shows no change in the other folders.

`source` of an old note becomes the origin of its evidence lines.
The new form and the move change in one task (B10), so no present note becomes invalid before it moves.

## Field needs

| Need | What covers it |
|---|---|
| Confidence | The calculated level |
| Date of the last check | The date of the newest `+` line with `seen` or `told`. An import takes it from `date`. |
| Who decided | The claim names the person or role. Only `told user` makes a decision `confirmed`, so a decision of another role stays different. |
| Reason of a decision | The claim. Without `because`, the line shows `(reason unknown)`. |
| Two sources that disagree | A `-` line, and the level `disputed` |
| Deadline | The claim gives the date, and `review_by` can have the same date |
| Place that a fact is about | `subject`, or the words of the claim |
| Tenant | The store and the key |
| State, owner, tracker card, completion, proof, wait, and schedule | Fields of an item or of a recurring task. They are not part of a claim. |

No need asks for a new field.

## Faults

| Case | Result |
|---|---|
| Two writers at the same time | The present lock lets one write at a time. The second one searches again after it has the lock, so it finds the claim of the first one. |
| A stop between the file and the commit | The script records the paths before it writes a file. The next write restores these paths from the last commit, prints one line, and continues. The line says that an earlier write was interrupted, and that the caller must look for its claim before a second write. Until then, a reader can see the new claim, but never the old and the new value together as current. |
| A stop inside `git commit` | The file `index.lock` of Git can stay. Each write then stops with one line that names the file. No program removes it, because it can belong to a person or to a commit that still runs. A person removes it when no Git command runs on the store. The next write then repairs. |
| A refused commit | The files return to the last commit, as `set` does now. |
| Other changed files in the store | A write commits only its own paths, as `set` does now. |
| A read during `replace` | A read that finds `ended` without the successor reads the folder again. |
| A change by hand below `claims/` | Each write is refused and names the file, until a person commits or reverts the change. |
| A damaged note | `brief` prints `damaged note: <key>` below the good claims. `add` refuses this subject, because it cannot exclude a duplicate. `check` names the defect. |
| A store on two computers | Only one copy has a `scope=` line, so the other copy cannot write. If both did write, two different claims join in Git without a conflict. The same claim gives a Git conflict in one file. The script refuses writes until a person solves it, and `review` then lists similar pairs. |

## Tenants

- Each tenant has its own repository, so a command cannot open the other one.
- The tenant is part of each argument. A tenant that is not the `scope=` of the home is refused before a note is read.
- A search, a refusal, and `review` use only the folder of that tenant, also when a store has both folders by accident.
- No index exists, so no index can contain a claim of the other tenant.
- A lead home has no scope. It gets claims in its plan from the Scrum Master.
  Direct reading by a lead waits for the form with two stores in task S6 of [`start-check.md`](start-check.md#build-tasks).
- A person can write data of the other tenant into a claim. The script cannot see this.

## Measurements

All data are invented. A prototype outside this repository gave these results with Python 3.12 on one computer.

| Subject | Data | Result |
|---|---|---|
| Similar claims, first set | 28 pairs, 8 in Portuguese. The rule was selected with it. | 0 of 17 missed, 1 false hit in 11 |
| Similar claims, second set | 51 pairs, 18 in Portuguese | 1 of 31 missed, 1 false hit in 20 |
| Similar claims, third set | 31 pairs, 8 in Portuguese, written after the last change of the rule | 0 of 18 missed, 1 false hit in 13 |
| Similar claims, pairs of the independent reviewer | 61 new pairs, 21 in Portuguese, difficult by selection | 3 of 40 missed, **7 of 21 false hits** |
| Similar claims, English with Portuguese | 6 pairs | **5 of 6 missed**. All claims are thus in English. |
| Two sentences | 16 correct texts and 15 incorrect texts | 1 false refusal, 4 missed |
| Place of a secret, or a secret, first set | 14 and 14 texts | 0 false refusals, 2 missed |
| The same, second set | 12 and 12 texts, written after the rule | 0 false refusals, 2 missed |
| Import | 330 lines in two tenants, one third not verified, 26 old subject names, no name equal in two lists | Each planted defect was refused. 6 good lines were refused as similar. |
| Import, second run | The same files | The same commit and a clean store |
| 16 writers at the same time | 8 different claims and 8 equal claims | 9 notes, and 7 refusals as similar |

- The missed pair of the second set is "is on the external disk" and "is on the home server". `review` finds it from the value 0.45.
- Most false hits of the reviewer are equal sentences about two things, for example a north pump and a south pump.
  A list with many similar places thus gives more refusals than the import above. The caller states the difference, and nothing is lost.
- The first form of the rule had no step 3. An import then refused 57 good lines, because the same words were said about a different thing.
- The missed sentences have `and`, or an abbreviation at the end of the first sentence.
- The missed secrets are usual words without a digit, and one value after "is now".
- In another small set, one long class name was refused as random text, and a door code was missed.
- **Not tested:** private keys, the token forms of known services, and a password with 12 or more characters after `:`.
  A guard of the test computer refuses such texts. Task B6 must test them.
- The same author wrote the rules and the pairs, so real notes can give more errors.

| Command, median of ten runs | 1000 claims | 2000 claims |
|---|---|---|
| `find` | 89 ms | 206 ms |
| `brief` of 30 claims | 62 ms | 102 ms |
| `add` in a subject with 30 claims | 127 ms | 155 ms |
| `add` in a subject with 300 claims | 132 ms | 227 ms |
| `review`, three runs | 209 ms | 405 ms |
| `import` of 800 lines, one run | 1.0 s | 1.6 s |

**No word index.** A plain search reads all notes in less than half a second at the limit for growth.
An index is a second copy that can be old. Build it only when `find` needs more than two seconds.

### Size of brief

The method is the byte-pair table that Anthropic publishes in the package `@anthropic-ai/tokenizer` 0.0.4 (<https://github.com/anthropics/anthropic-tokenizer-typescript>).
The table is for older models, so a present model can count differently. The last column is the estimate of this repository.

| 30 English claims with the header line | Tokens of the table | Bytes divided by 3 |
|---|---|---|
| Usual claims, below 120 characters in the mean, some up to 200 | 1017 | 1376 |
| Each claim has 120 characters | 1072 | 1419 |
| Each claim has 200 characters | **1560** | **2219** |

The criterion of the user is: 30 claims of usual length are below 1500 tokens. Both methods agree with it.
The longest case is above 1500 tokens. The limit of `brief` then gives an `N more` line.

## Evidence from papers

Each paper was opened at its source on 2026-12-23.

| Paper | What it shows | Limits for this design |
|---|---|---|
| [Dense X Retrieval](https://arxiv.org/abs/2312.06648) | Search by meaning over single propositions finds more than search over passages. Recall at five results rises by 35.0% and 22.5% for two retrievers without training labels. | The gain is smaller for trained retrievers. The data are only the English Wikipedia. Questions that connect many facts are more difficult. This design searches by words, so only the size of the unit agrees. |
| [Useful Memories Become Faulty](https://arxiv.org/abs/2605.12978) | A memory that a model rewrites again and again first helps and then becomes worse. With correct solutions as input, one model failed on about half of the problems that it had solved without memory. Raw episodes stayed competitive. | The tasks are puzzles and simulated actions, and not facts about projects. The problems are a set of 19. The abstract says that 54% failed, and the text says that the result fell to 54%. |
| [Temporal Validity in Retrieval Memory](https://arxiv.org/abs/2606.26511) | A fixed replace rule brings answers with old values near 0%, and search by meaning gives 15% to 40%. Similarity separates a contradiction from a duplicate almost by chance (AUROC 0.59). | One author, who writes for the product that it describes. The data are templates with one value. With free text, the extraction operates in only 44% of cases. This work did not look for an independent repetition. |
| [Agentic Context Engineering](https://arxiv.org/abs/2510.04618) | Small additions keep details that a full rewrite loses. In one case, a rewrite cut 18,282 tokens to 122, and the accuracy fell from 66.7 to 57.1. | It needs reliable feedback, and without it the result can become worse. It joins duplicates by meaning, and this design does not. |

The third paper is the reason why `replace` is an act of the caller, and why no similar claim is joined automatically.

## Build tasks

Tasks B6 to B12 are built, and each other task is planned. `bin/fm-context.sh` keeps the configuration, the lock, and the old commands, and it calls one new file, `bin/fm-context-claims.py`.

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| B6 | - | `bin/fm-context.sh`, `bin/fm-context-claims.py`, `tests/fm-context-claims.test.sh`, `tests/fm-context.test.sh`, `docs/fork/README.md` | `add`, `brief`, and `get` of a claim, the form, the refusals, the level, the repair after a stop, and `check`, `list`, and `set` for claims. An equal claim is refused. | Each row of the level table, and each refusal with an unchanged store. A stop after the file is repaired. A name with `_` before the secret is refused, and a changed file of another writer stays out of the commit. |
| B7 | B6 | The two scripts, `tests/fm-context-claims.test.sh`, `tests/fixtures/fm-context-pairs.tsv` | Similar claims, `different`, and `find` | The invented pairs give no more errors than the table in [Measurements](#measurements) |
| B9 | B7 | The two scripts, `tests/fm-context-import.test.sh`, `bin/fm-test-run.sh` | `import` with the mapping, and new evidence for a current claim | 330 invented lines: the sum is correct, and a second run makes no commit |
| B8 | B9 | The two scripts, `tests/fm-context-claims.test.sh` | `confirm`, `contradict`, and `replace` | A replaced value is in no output of `brief` and `find`, also after a stop in the middle. An import line with an old date closes no contradiction. `replace` with `told` from a note is refused for a disputed claim that joins its duplicate, and for a disputed decision that gets its reason. |
| B11 | B8 | The two scripts, `tests/fm-context-claims.test.sh` | `review` | One planted case for each line type, also a hidden claim and an unknown reason |
| B10 | B9 | The two scripts, `tests/fm-context-import.test.sh`, `docs/architecture/agent-hierarchy.md` | `move`, for the old notes, and `set` refuses `facts/` and `decisions/` | Each form of an old note moves with equal counts, and a piece without a line changes nothing |
| B12 | B8 | `docs/fork/charters/` | The Scrum Master uses the commands and writes claims in English. A lead sends a fact that others need, and keeps no second copy. | A new home from each template has the text |

```mermaid
flowchart LR
  B6 --> B7 --> B9 --> B8 --> B11
  B9 --> B10
  B8 --> B12
  B8 --> B4[B4. Personal notes]
  B8 --> C6[C6. Work notes]
```

- The first import is possible after B9. B8 follows directly, because a wrong claim cannot be corrected without it.
- B10 comes last. Until then, an old note and a claim can say the same thing, so the Orchestrator gives B10 a date when B9 merges.
- B6 is useful alone: it gives checked claims with a source and a brief.
- Task S6 of D8 also changes `bin/fm-context.sh`, so it merges before or after these tasks, and not at the same time.
- S6 plans a search over all notes. It must leave out replaced claims, and it must use the function of `find` for claims.
- **Step back:** revert the PR of the task. The claims stay readable as Markdown, and Git has each old note.

### Success criteria

| Criterion of the order | Task | Test |
|---|---|---|
| A duplicate is refused | B6, B7 | An equal claim and a similar claim give exit 1, and no commit |
| A replaced value is never returned as current | B8 | `brief` and `find` after `replace`, and after a stop inside `replace` |
| Two confirmations change the level | B8 | Two independent sources give `confirmed`. The same page two times does not. |
| A contradiction is visible until it is solved | B8 | `brief` shows `disputed` after a third `told`, and `confirmed` after `seen` |
| The brief of 30 claims of usual length is below 1500 tokens | B6 | 30 usual claims, some with 200 characters, have less than 4500 bytes. A claim of 201 characters is refused. |
| One import with a report | B9 | The sum of the first report line, and the second run |
| The present notes move without loss | B10 | The counts of [the proof](#move-of-the-present-notes) with each form of a note |
| A level for claims that nobody verified | B6 | `heard` gives `unverified`, and the claim is hidden after its date. The last line of `brief` then gives the number. |
| A claim without a reason | B6, B9 | `add` refuses a decision without one, `import` accepts it, and `brief` shows `(reason unknown)` |
| Mapping of subject names | B9 | Two old names with one subject find a duplicate. An unknown name gives one report line. |
| Space for about 1000 claims | B9 | `find` with 1000 invented claims ends in less than two seconds |

## What was left out

| Part | What breaks without it |
|---|---|
| A check for knowledge in other places | Nothing. The user removed it. |
| A command to withdraw a claim | Nothing. An unverified claim leaves alone, and a false claim is replaced by its opposite. |
| A separate command for the pieces of an old note | Nothing. `move` without a file prints them. |
| A test run of `import` without a write | Nothing. A second run is safe, and the first run writes only correct lines. |
| A word index | Nothing at 2000 claims |
| Automatic joining of similar claims | Nothing. It could hide a changed value. |
| A field for an unknown reason | Nothing. The absence of `because` is the mark. |
| A check of the language | A claim in another language can enter. The Scrum Master translates it, and the word rule finds most of its duplicates only in the same language. |
| A command to rename a subject | Nothing now. A new subject and `replace` give the same result. |

## What is not tested

- The same claim in two subjects. Neither `add` nor `review` finds it, because they compare claims of one subject.
- A real note, a real list, and a present Claude model for the token count.
- The commands inside the tenant limit.
- The lock of `bin/fm-context.sh` with the new commands. The prototype used a lock of its own.
- `list`, `check`, and `set` with the new rules for claims.
- macOS, and a file system that ignores the case of a name.
