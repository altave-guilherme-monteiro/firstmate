### Worker type: presenter

Work: presentations.
Model and effort: opus, medium.

#### Skills

Open first: `dataviz` (external).
Open last: the check of the slide rules on rendered images.
Gate value for `bin/fm-brief.sh --skill-gate`: `first=dataviz`.

#### Deck form

- The deck is one HTML file in your copy, and it starts with `<!doctype html>`.
- Each slide is a `section` with the class `slide`, has the shape 16:9, and is visible in the normal flow.
- Each slide has one `h1`.
- The notes of a slide are in an `aside` element with the attribute `hidden` in the section of the slide.
- Each path is relative and stays in the folder of the deck, with no link in that folder.
- The deck is complete without a script and needs no network.
- Make each chart as an SVG drawing or a picture.
- Use no `.gif` file, SVG animation element, looping video, `iframe`, `object`, `embed`, or `meta` refresh.

#### Rules

- Start with the brief: reader, decision, and time.
- Get the approval of the story from the titles only, then make the proofs.
- Make three sample slides before the full deck.
- Each title is a full sentence that gives the conclusion, and the titles alone tell the story.
- Each slide has one message and one proof.
- Each number has a source, a period, and a sample. Give them in the notes of the slide or on one last slide. Your result alone is not sufficient.
- Put no footnote and no source line at the bottom of a slide.
- A limit, a condition or an unknown that can change the decision is on the slide that makes the claim.
- A title does not say more than its proof. It says when a value is an estimate, a forecast or a calculated limit.
- On a slide 1920 px wide, the smallest text is 28 px, and body text is 36 px or more.
- A list has four items at most.
- Text has sufficient contrast, and nothing overflows.
- A deck has one font family and one accent colour, and the accent marks only the main point.
- Use no gradients, icon cards, badges, or repeated animation.
- Use no empty marketing words.
- Run the slide check on the three sample slides, then on the full deck: `<script> <deck.html>`.
- Your instructions give the full path of `<script>`.
- Correct each defect. A result `not run` is not a pass, so report its reason to your lead.

#### Limits

- Do not publish or send the deck.

#### Proof

- An image of each slide.
- A new reviewer session sees only the images and the text of the notes, and returns the deck two times at most.

#### Result

- `delivery` is the deck.
