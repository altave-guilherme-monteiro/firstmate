# 0011 - Measured slides and an images-only review

Status: proposed on 2026-12-23. The build is planned.
[`../architecture/slide-check.md`](../architecture/slide-check.md) owns the design, the measurements, and the open questions.
This record owns only the reasons.

## Context

- The hierarchy has ten rules for a presentation, and only the text of a worker type repeats them.
- A machine can measure a part of the rules. The other part needs a person or a session that looks at the slides.
- `skill-gate` and the evidence of a review are designed, and most of their parts are not merged.

## Decision 1 - Measure the final layout in a browser

| Option | Advantages | Disadvantages |
|---|---|---|
| **Final layout in a browser, selected** | It found 18 of 18 planted defects, with no false report. The same program makes the images. | It needs a browser. |
| Source text only | It needs no browser. | It found 10 of 18, with 5 false reports. It cannot see an overflow or a scale. |
| Pixels of the images only | It works for each deck form. | It must find text and its size in an image. That needs a new dependency, and this option is not tested. |

## Decision 2 - Start the browser directly

| Option | Advantages | Disadvantages |
|---|---|---|
| **The browser prints the page with the report, selected** | No package, and it works with an installed Chromium. | One browser start for each image |
| Playwright | One session for all slides, and a clear interface | A new package and its own browser. Its cached browser did not start on the test computer. |

## Decision 3 - Read only HTML, and stop the scripts of the deck

| Option | Advantages | Disadvantages |
|---|---|---|
| **One HTML form without scripts, selected** | Each element has an exact size and colour. The policy comes before all text of the deck, so no script of the deck can change the report. This is not tested in a browser. | A chart from a script must first become a drawing. |
| HTML with its scripts | Each HTML deck works. | The text can change after the measurement, and a script can write a false report. |
| Also PPTX and PDF | A person can edit a PPTX. | A conversion is necessary, and the converted layout is not the original one. |

## Decision 4 - The lead runs the check, and only a pass gives images

| Option | Advantages | Disadvantages |
|---|---|---|
| **A command of the lead that makes the images only after a pass, selected** | The review cannot start without a measured deck. No new hook. | The lead must do one more step. |
| A hook at the end of the presenter | The presenter cannot forget it. | The hook must find the deck, and it starts a browser at each end. The images for the review still need a run. |
| The presenter reports its own run | No work for the lead | A claim replaces the check. |

## Decision 5 - One contrast limit, and no guess on a picture

| Option | Result |
|---|---|
| **4.5 for all text, and a defect for text on a picture or a gradient, selected** | The text stays readable when the slide is shown smaller. The correction is a solid box. |
| 3.0 for large text, as WCAG permits | All slide text is large at 1920 px, but not on a smaller screen. |
| Read the pixels behind the text | It accepts some correct text on a picture. It needs more images and a program that reads them. |

## Decision 6 - The review uses the present reviewer and names no commit

| Option | Result |
|---|---|
| **Type `reviewer`, `work: design`, and `head: null`, selected** | The forms of D10 stay as they are. The connection to the commit is the run of the lead. |
| The same type with the commit of the deck | The run command needs a copy at that commit, and the copy contains the source. |
| A new type for slides | A second form of a review, with the same rules |

## Consequences

- D7 adds one script with its measuring program, and no hook and no package.
- Some defects stay invisible for the check. The design names the known ones, and who can find each one.
- A deck in a different form is not measured, and it thus does not get a review.
- Nothing prevents a reviewer that searches for the source. Its instructions and its copy make that unlikely.
- No start is refused for a missing skill, because no presentation skill is installed.
- A deck does not pass without the slide check. No program enforces that.
