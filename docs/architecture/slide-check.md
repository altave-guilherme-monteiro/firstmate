# `slide-check` and the images-only review

Status: proposed on 2026-12-23. Each part is planned, and nothing in this document is active.
This document is the design of task D7 in [`agent-hierarchy-build-plan.md`](agent-hierarchy-build-plan.md).
[`agent-hierarchy.md`](agent-hierarchy.md#presentations) owns the ten rules, and this design changes none of them.
[`proof-check.md`](proof-check.md) owns the evidence and the message of a review.
[`worker-types.md`](worker-types.md) owns the type folder and the refusal of a start.
[`../decisions/0011-slide-check.md`](../decisions/0011-slide-check.md) owns the reasons for the choices.

## Summary

- One script measures an HTML deck in a browser. It makes the images of the slides only when it finds no defect.
- The lead runs it before each review. It is not a hook.
- The reviewer is the present type `reviewer`, with the evidence rules of D10.
- `skill-gate` refuses an edit of the deck before `dataviz` opens. No start is refused for a missing skill.

```mermaid
flowchart TD
  P[Presenter] -->|deck| C[Lead runs slide-check]
  C -->|defects| P
  C -->|not run| N[Lead removes the cause<br/>or asks]
  C -->|no defect: images| R[New reviewer session]
  R -->|proof fail, return 1 or 2| P
  R -->|proof fail, third time| U
  R -->|proof pass| U([User])
```

## Who checks each rule

**Machine** is `slide-check`. **Reviewer** is the session that sees only images and the text of the notes.

| # | Rule, in short | Machine | Reviewer | Nobody |
|---|---|---|---|---|
| 1 | The title is a sentence with the conclusion | One title exists | It is a sentence and a conclusion | - |
| 2 | The titles tell the story | - | All | - |
| 3 | One message and one proof | - | All | - |
| 4 | Each number has a source, a period, and a sample | - | They are in the notes or on the last slide, and no slide has a footnote or a source line at the bottom | [If they are true](#open-questions) |
| 5 | Text sizes | All, except text in a picture | Text in a picture | - |
| 6 | Four list items | Real lists | A list that is made from separate lines | - |
| 7 | Contrast and overflow | All, except the [routes](#what-the-check-cannot-see) | Covered text, text on text, and text in a picture | - |
| 8 | One font family and one accent | The number of each | The accent marks only the main point | Colours in a picture |
| 9 | No gradients, icon cards, badges, or repeated animation | Gradients and animation | Icon cards, badges, and gradients in a picture | Animation in a picture file that is not named `.gif` |
| 10 | No empty marketing words | - | All | - |

The check has no list of forbidden words, because such a list depends on the language.

Rule 4 permits no footnote and no source line at the bottom of a slide.
The source, the period, and the sample are in the notes of the slide or on one last slide. The result of the presenter alone is not sufficient.
The script requires no source line. A footnote or a source line at the bottom is a finding of the images-only review.

## Measures

Each size is in slide pixels: the shown size multiplied by 1920 and divided by the shown width of the slide.
The shown size includes the scale of a parent and of an SVG drawing, also for HTML text in the drawing.
Each measure includes the `section` of the slide itself.

| Report | Rule | Exact measure | Limit | Passes | Fails |
|---|---|---|---|---|---|
| `title` | 1 | Number of `h1` elements in the slide | 1 | One `h1` | No `h1` |
| `smallest` | 5 | Size of each visible text, also text from CSS `content` | 28 or more | A figure caption of 28 | 36 in a box with scale 0.7, thus 25.2 |
| `body` | 5 | Size of each text outside `footer`, `figcaption`, `th`, `td`, `small`, and `svg` | 36 or more | A paragraph of 36 | A paragraph of 32 |
| `items` | 6 | Number of `li` in the outer list, with the inner lists | 4 or less | 4 | 5 |
| `contrast` | 7 | WCAG 2 ratio of the text and its ground. The lowest of three visible points on each line counts. | 4.5 or more, not rounded | `#767676` on white, 4.54 | `#8a8a8a` on white, 3.45 |
| `ground` | 7 | The ground at one of these points is a picture or a gradient | None | Text on a solid box on a picture | Text directly on a picture |
| `outside` | 7 | Distance of a line of text outside the slide | 1 or less | A line that ends in the slide | A line that continues after the right edge |
| `spill` | 7 | Content higher than its box by more than 0.25 of the font size, or wider by more than 1. Each box counts, also when a box in it is too small. | None | A title with line height 1 | Three lines in a box for two |
| `font` | 8 | Number of first names in `font-family`, in the full deck | 1 | Arial only | Arial and Georgia |
| `accent` | 8 | Number of hue groups. A colour counts when its largest and smallest channels differ by 48 or more. A group is 15 degrees to each side. | 1 | Grey and one blue | Blue and red |
| `gradient` | 9 | Number of CSS or SVG gradients | 0 | A solid colour | `linear-gradient` |
| `animation` | 9 | Number of repeats of a CSS animation | 1 or less | An animation that runs one time | `infinite` |

Reasons:

- **Contrast.** The formula and the limit of 4.5 are from [WCAG 2.2, contrast minimum](https://www.w3.org/TR/WCAG22/#contrast-minimum).
  The ratio is [not rounded](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html).
- **No lower limit for large text.** WCAG permits 3.0 for text of 24 CSS px or more.
  On a slide that is shown 1280 px wide, a text of 28 px is only 19 px. The check thus uses 4.5 for all text.
- **Text on a picture or on a colour change.** The result is always the defect `ground`. The correction is a solid box behind the text.
- **Transparency.** The ratio includes the transparency of the text, of its parents, and of the layers behind it.
- **Overflow of 0.25.** A title with line height 1 is higher than its box. Without this tolerance, all eight correct slides gave a false report.
- **Hue values.** 48 and 15 are first settings, and real decks can change them.

## Input

### Deck form

The check reads one form: an HTML file, with its local style, font, and picture files.

- The file starts with `<!doctype html>`.
- The deck is a file in the copy of the presenter. The skill gate does not see an edit outside the copy.
- Each path is relative and stays in the folder of the deck.
- Each slide is a `section` with the class `slide`, has the shape 16:9, and is visible in the normal flow.
- The notes of a slide are in an `aside` element with the attribute `hidden` in the section of the slide.
- The deck is complete without a script. A chart is an SVG drawing or a picture.
- The deck needs no network.

| Input | Result |
|---|---|
| PPTX, PDF, a Google Slides link, or a folder of images | Not run |
| No `<!doctype html>`, no slide, or no text | Not run |
| `..`, `file:`, or an absolute path in the deck or in a style file, or a link in the folder | Not run |
| A `.gif` file, an SVG `animate`, `animateMotion`, `animateTransform`, or `set` element, or a `video` with `loop` | Not run |
| An `iframe`, `object`, or `embed` element | Not run |
| A hidden slide, or a slide with a different shape | Not run |
| A picture or a font that does not load, also from the network | Not run |
| An error in the measurement, or no report after the time limit | Not run |

### How it measures

1. The script writes a temporary copy. A content policy and the measuring program are its first elements, before all text of the deck.
   A policy in a `meta` element does [not apply to content before it](https://www.w3.org/TR/CSP3/#meta-element), so only this sequence stops each script of the deck.
2. It starts the browser without a window, with a temporary profile, a blocked network, and a time limit.
3. The program reads the final layout and writes a report into the page. The browser prints the page.
4. Without a defect, the browser starts again for each slide and saves an image of 1920 x 1080.
   The measurement and the images use the same window size, because a deck can depend on it.

It needs `bash`, `jq`, and a Chromium browser, and no new package.

### Comparison of the ways to measure

Both ways read the same two invented decks.
One has 18 planted defects: one for each of the 12 reports, and six that are difficult to see in the source.
The other has eight correct slides, with values at the limits.

| Way | Planted | Found | Missed | False, deck with defects | False, correct deck |
|---|---|---|---|---|---|
| **Final layout in the browser, selected** | 18 | 18 | 0 | 0 | 0 |
| Source text only, without a browser | 18 | 10 | 8 | 1 | 4 |

The source text missed what only the layout shows:

| Planted defect | Browser | Source text |
|---|---|---|
| No title, source line of 24, paragraph of 32, five list items, grey text of 3.45 | Found | Found |
| Text on a picture, second font, second accent, gradient, endless animation | Found | Found |
| Line after the right edge, text that a box cuts, text below its visible box | Found | Missed |
| Scale 0.7 on 36, size from `calc()`, SVG text with a scale of 0.5 | Found | Missed |
| Dark box that is not the parent, pale parent | Found | Missed |

These numbers are for the corrected prototype and decks.
The first run found 16 of 18 and gave 2 false reports.
The two missed ones were errors of the invented deck, and the two false ones were an error of the prototype.
The decks and the prototype have the same author, so real decks can give more errors.

The design differs from the prototype in these points, and **none of them is tested in a browser**:

- The policy and the program come first. The prototype put them after `<head>`, so a script before `<head>` could write a false report.
- The deck form refuses paths outside the folder, repeated animation without CSS, and embedded pages.
- The measures include the slide itself, HTML text in an SVG drawing, text from CSS `content`, and each box.
- The measurement and the images use one window size.
- The report is escaped, and a missing image gives status 3.

### What the check cannot see

These invented decks passed, although a person sees the defect:

| Route | Who finds it |
|---|---|
| A box covers the text | Reviewer |
| Two texts are on the same place | Reviewer |
| A list is made from six paragraphs | Reviewer |
| A CSS filter makes the text pale | Reviewer |

A reading of the prototype found more routes:

| Route | Who finds it |
|---|---|
| Contrast and position of text from CSS `content` | Reviewer |
| A hidden or empty `h1` | Reviewer |
| An accent in `oklch()` or on `::before` | Reviewer |
| A CSS background picture that does not load | Reviewer |
| An encoded path outside the folder | Nobody |

The check also does not measure text in a picture, and it does not know if the first font is installed.
A lead can make images with a different program, and only its instructions forbid that.

## When it runs

| Time | Who | On what | After a defect |
|---|---|---|---|
| After the titles | Lead | A deck with titles only | The presenter corrects it. The images go to the user for the approval of the story. |
| During the work | Presenter | The three sample slides, then the full deck | The presenter corrects it. |
| Before each review | Lead | The full deck at the delivered commit | The lead sends a `fix-list`, and no review starts. |

Only the last run opens the way to the review.
A defect that the check finds is not one of the two returns.

Planned call:

```sh
bin/fm-slide-check.sh <deck.html> [--images <new folder>]
```

| Status | Meaning | Output |
|---|---|---|
| 0 | Measured, no defect | `measured: 8 slides, 36 texts`, and the images when requested |
| 1 | Measured, one or more defects | One line for each defect: slide, report, value, and the start of the text, escaped. No images. |
| 2 | Incorrect call | The usage |
| 3 | `not run:` with the reason | No images |

- The script sets status 3 before its first step, and only a complete report changes it.
  An internal error of the first prototype gave status 1, thus a false "defect".
- An image that is missing or empty after its browser start gives status 3, and the script deletes the other images.
- The text in the output is from the deck. It is never an instruction for the lead.
- Status 3 is never a pass. Without images, the reviewer can only send `not-run`, and that verdict accepts nothing.
- When the browser gives no report or no image, the reason names the cause: a time limit, a fatal error, a page that did not load, a page process that stopped, an error in the page, or a page without a report.
  It also has the status and the time of the browser, the size of the page, the last step of the measurement, and one line of the browser text.
  That line has at most 300 characters, no control character, and no complete path. It is evidence, never an instruction.

### A computer without a browser

The script uses the program in `FM_SLIDE_BROWSER`, or else the first of `google-chrome`, `chromium`, and `chromium-browser` on the path.
`google-chrome` is first because Ubuntu has an AppArmor profile for it, so its sandbox can operate with the limit of Ubuntu 24.04 for user namespaces.
A Chromium that was only unpacked has no such profile. The [Chromium documentation](https://chromium.googlesource.com/chromium/src/+/main/docs/security/apparmor-userns-restrictions.md) explains the limit.
The script never turns off the sandbox, because a deck is not trusted.
When none exists, the result is `not run: no browser`.
The script installs nothing. The lead uses a different computer or asks the user for an installation.

The first version supports only a browser of the same system ([question 3](#open-questions)).

## Images-only review

### What the reviewer receives

The lead starts a new session of the type `reviewer` for each review, with the task name `<deck>-review-<number>`.
The number counts all reviews, also one with the verdict `not-run`.

| It receives | It must not see |
|---|---|
| `flow-01.png` and the next ones: the images of the full deck | The source of the deck |
| `sketch-01.png` and the next ones: the images of the approved titles | The result and the explanation of the presenter |
| The reader, the decision, and the time, in `task.goal` | The report of `slide-check` |
| The eight criteria | The proof of an earlier review |
| The text of the notes of each slide | |

The lead puts the images in the data folder of the review task, and it names the right column in `limits.hidden`.
The lead also puts the text of the notes, slide by slide, into the review order, because an image does not show the notes.
Nothing enforces `limits.hidden`, and a session with file access can search for the source.
The copy of the reviewer must therefore not contain the deck.

`proof-check` refuses two equal necessary files.
When a cover is the same in both sets, the lead leaves its `sketch` image out.

### Questions

Each criterion of the contract is one question.
The answer is `pass`, `fail`, or `not-run`.
For a `fail`, `why` starts with the slide number.

| Criterion | Question | Rules |
|---|---|---|
| `TEST_Titles` | Is each title a full sentence that gives the conclusion of its slide? | 1 |
| `TEST_Story` | Do the titles alone, in sequence, tell the approved story and lead to the decision? | 2 |
| `TEST_OneMessage` | Does each slide have one message, and one proof that supports it? | 3 |
| `TEST_Numbers` | Does each number have its source, its period, and its sample in the notes of its slide or on the last slide? Is each slide without a footnote and without a source line at the bottom? | 4 |
| `TEST_Readable` | Is each text complete, uncovered, and easy to read, also in a picture? Does each list have four items at most? | 5, 6, 7 |
| `TEST_Accent` | Does the accent mark only the main point? | 8 |
| `TEST_Plain` | Are there no icon cards, badges, or gradients, also in a picture? | 9 |
| `TEST_Words` | Is the text without empty marketing words? | 10 |

### Contract and result

The contract is the present form, with these values:

```json
"limits": {
  "write": ["task"],
  "hidden": ["The source of the deck", "The result of the presenter"],
  "forbidden": ["Search for the source of the deck"]
},
"examines": { "task": "bread-deck", "head": null, "work": "design" }
```

`examines.head` is `null`.
With a commit, the run command needs a copy at that commit, and that copy contains the source.
A new deck commit thus needs new images and a new review task.

The reviewer records the images one time, reads each one, and names that run for each criterion:

```sh
bin/fm-proof.sh run bread-deck-review-1 images-1 -- sh -c 'cp "$0"/*.png "$FM_PROOF_DIR"' <image folder>
```

The result is the present message `proof`.
A test with the scripts of [PR 54](https://github.com/guilherme-r-monteiro/firstmate/pull/54), which is not merged, gave these results:

- Accepted: a `fail` that names the run, a `pass` with both sets of images, and `not-run` without images.
- Refused: the evidence "the images look good", a `pass` without a `sketch`, and a `sketch` equal to a slide.

No real reviewer session read the images. That test is task S5.

### End after two returns

| Verdict `fail` | Action |
|---|---|
| First | Return 1: the lead sends a `fix-list` |
| Second | Return 2: the lead sends a `fix-list` |
| Third | No third return. The lead asks the user to accept the deck with the listed failures, to change the brief, or to stop. |

The lead counts the review tasks with the verdict `fail`. A `not-run` is not a return.
After the verdict `pass`, the user still accepts the deck.

## Entry of the skill in `skill-gate`

| Need | Present mechanism | State |
|---|---|---|
| No edit of the deck before `dataviz` opens | `first=dataviz` in `bin/fm-skill-gate.sh` | [PR 36](https://github.com/guilherme-r-monteiro/firstmate/pull/36), not merged. Its form check accepts this value. |
| A check at the end | None | Not necessary. The run of the lead replaces it. |

In PR 36, the gate only reports a missing skill at the start.
No start is refused for a missing skill, because no presentation skill is installed.
The gate applies only to a Claude worker with a ship task.

## Build tasks

All tasks are planned.

| Task | Needs | Files | Work | Main check |
|---|---|---|---|---|
| S1 | - | `bin/fm-slide-check.sh`, `bin/fm-slide-measure.js`, `tests/fm-slide-check.test.sh`, `tests/fixtures/slide-deck/`, `bin/fm-test-run.sh`, `docs/scripts.md` | Measure one deck and give the four statuses | The deck has the 18 defects, and three more: small HTML text in an SVG `foreignObject`, a box that is too small for a child with a large font, and small text from CSS `content`. All 21 are found, and the correct deck has no report. A deck with a script before `<head>` that replaces `btoa` still gives its defect. Without a browser, the status is 3. |
| S2 | S1 | `bin/fm-slide-check.sh`, `tests/fm-slide-check.test.sh` | Add `--images` | A deck with a defect gives no image. The correct deck gives one image of 1920 x 1080 for each slide. A failed image gives status 3. |
| S3 | S2, PR 36, PR 54 | `docs/fork/worker-types/presenter.md`, `docs/fork/charters/product-lead.md`, `docs/architecture/agent-hierarchy.md` | Tell the presenter the deck form and the gate value. Tell the lead about the check, the review, and the count. Remove `slide-check` from the hooks of the type. | A brief for a presenter with the gate value passes the check of `bin/fm-spawn.sh` |
| S4 | S3, T7 | `docs/fork/worker-types/presenter/`, `docs/documentation-audiences.json`, `tests/fm-worker-type.test.sh` | Add the type folder of the presenter with `dataviz`, and with no `required: true` | `bin/fm-worker-type.sh text presenter` prints the type, and its test passes |
| S5 | S3, P3 | `tests/fm-slide-review-live-e2e.test.sh`, `bin/fm-test-run.sh`, `docs/verification/runtime-backends.md` | Prove the review with a real reviewer | The images of a deck with one defect for each question give `fail` for each one, and the correct deck gives `pass` |

- S1 and S2 do not wait for an open PR, but their main checks need a browser ([question 3](#open-questions)).
- S1 gives the proof of D7.
- Without a browser, a test reports a skip through the present `fm_live_gate`.

## Open questions

| # | Question | Options | Recommendation |
|---|---|---|---|
| 1 | Rule 5 does not define body text. Which text can be between 28 and 36? | a) Only the elements in the row `body`. b) All text that the presenter marks as small. c) Only a figure caption. | a. The list is short and fixed. A presenter can still use `small` incorrectly, and no machine finds that. |
| 2 | Who examines if a number is true (rule 4)? A session that sees only images and notes cannot. | a) The lead opens each source before the user gets the deck. b) The user. c) Nobody. | a. The presenter already gives its sources in the result. |
| 3 | Which browser does a computer with Linux in Windows use? | a) The user installs a Chromium in Linux. b) The script also supports the browser of Windows. c) The check runs only on other computers. | a. Option b worked in the prototype, but a time limit stopped only the Linux side, and the browser continued. |
| 4 | Must the check read PPTX or PDF? | a) No. b) Yes, after a conversion with LibreOffice. | a, until a real deck shows a need. A conversion can change the layout. This is not tested. |
| 5 | Are the three sample slides also reviewed, as the diagram of the hierarchy can mean? | a) No, only the full deck. b) Yes, with a separate count of returns. | a. Three slides cannot prove the story. |
| 6 | D14 plans to need a proof for the head of the PR, and this review has no commit. | a) D14 accepts `work: design` without a commit, when the lead made the images at that head. b) The reviewer gets a copy with the source. | a. Option b breaks the rule "only images". |

## Not tested

- Each [difference from the prototype](#comparison-of-the-ways-to-measure).
- A real presenter or reviewer session.
- A Chromium in Linux, and macOS.
- A real deck, a web font, and a chart from a library.
- `outside` for a picture without text, because the check examines only text.

## Success criteria of this design

| # | Criterion | Proof in this document |
|---|---|---|
| 1 | The owner of each rule, with measure, limit, and examples | [Who checks each rule](#who-checks-each-rule) and [Measures](#measures) |
| 2 | Exact input, and two compared ways | [Input](#input) |
| 3 | Prototype with found, missed, and false defects | [Comparison of the ways to measure](#comparison-of-the-ways-to-measure) |
| 4 | Time, object, failure, and a computer without the program | [When it runs](#when-it-runs) |
| 5 | Exact images-only review with the forms of D10 | [Images-only review](#images-only-review) |
| 6 | Entry of the skill | [Entry of the skill in `skill-gate`](#entry-of-the-skill-in-skill-gate) |
| 7 | Small build tasks | [Build tasks](#build-tasks) |
