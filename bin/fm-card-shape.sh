#!/usr/bin/env bash
# card-shape: refuse a new tracker card that lacks the mandatory template.
#
# Usage: <card JSON on stdin> | fm-card-shape.sh
#   The input is the body that creates a card: one JSON object with summary and
#   description. Exit 0 permits. Exit 2 refuses, with one line on stderr for
#   each missing part and the form that it needs. An input that cannot be read
#   is refused. bin/fm-youtrack.sh calls this before it sends a new card.
#
# The template is what AGENTS.md section 7 states, and nothing more. Text in an
# HTML comment, and the bold and code marks of Markdown, do not count.
#   summary              a title that is not only a placeholder.
#   user story           "As a <persona>, I need <capability>, so that <value>",
#                        in one paragraph, with each part filled and without a
#                        <placeholder>.
#   requirement          one line with REQ_{Product}_{Summary} and an EARS
#                        sentence with "shall", without a <placeholder>. Each
#                        such line with a <placeholder> is refused by name.
#   acceptance criteria  Gherkin scenarios. A scenario holds the lines from its
#                        VAL_{Product}_{TestCase} identifier to the next one, a
#                        heading, or a requirement that is not a step. Lines with
#                        the same identifier join. It has a Given, a When, and a
#                        Then line with text, and names the REQ_ of a requirement
#                        of the card.
#
# docs/architecture/agent-hierarchy.md "Card shape" owns the routes that this
# check does not see.
set -u

read -r -d '' FM_CARD_SHAPE_PROGRAM <<'JQ' || :
def requirement_id: "REQ_[A-Za-z0-9]+_[A-Za-z0-9_-]+";
def scenario_id: "VAL_[A-Za-z0-9]+_[A-Za-z0-9_-]+";

def text: if type == "string" then . else "" end;

def filled:
  gsub("^\\s+|[\\s.;,!:|]+$"; "")
  | test("[\\p{L}\\p{N}]")
    and (test("^(<[^>]*>|\\{[^}]*\\}|\\[[^\\]]*\\])$") | not)
    and (test("^(tbd|todo|tba|fixme|placeholder|summary|title|n/?a)$"; "i") | not);

def has_placeholder: test("(?<!\\w)<(?!br>)[A-Za-z][^<>:/]*>");

def has_story:
  [splits("\n[ \t]*\n") | gsub("\n"; " ")]
  | any(.[];
      [capture("As an?\\s+(?<persona>.+?),\\s*I need\\s+(?<capability>.+?),\\s*so that\\s+(?<value>.+)"; "i")]
      | any(.[]; [.persona, .capability, .value] | all(.[]; filled and (has_placeholder | not))));

def requirement_of_line:
  select(test("\\bshall\\s"; "i"))
  | select([capture("\\bshall\\s+(?<response>.+)"; "i").response] | any(.[]; filled))
  | select(has_placeholder | not)
  | match(requirement_id).string;

def unfilled_requirement_of_line:
  select(test("\\bshall\\s"; "i") and has_placeholder)
  | match(requirement_id).string;

def step_start: "^\\s*(?:[-+*>|]\\s*|\\[[ xX]\\]\\s*|[0-9]+[.)]\\s+)*";

def scenario_blocks:
  reduce .[] as $line ({blocks: {}, open: null};
    ([$line | match(scenario_id).string] | first) as $id
    | if $id != null then .open = $id
      elif ($line | test("^#{1,6}\\s")) then .open = null
      elif ($line | (test(step_start + "(Given|When|Then|And|But)\\b") | not) and [requirement_of_line] != []) then .open = null
      else .
      end
    | if .open != null then .blocks[.open] += [$line] else . end)
  | .blocks | to_entries | map({id: .key, lines: .value});

def has_step($word):
  any(.[];
    [capture(step_start + $word + "\\b(?<step>.*)$").step]
    | any(.[]; filled));

def scenario_problems($requirements):
  .id as $id
  | .lines
  | (("Given", "When", "Then") as $word
      | select(has_step($word) | not)
      | "\($id): needs a \($word) step with text, at the start of a line"),
    (select([.[] | match(requirement_id; "g").string] | any(.[]; IN($requirements[])) | not)
      | "\($id): needs the REQ_{Product}_{Summary} of a requirement of this card, on the line of the VAL_ identifier or after it");

([inputs] | if length == 1 then .[0] else error("not one document") end)
| (if type == "object" then . else {} end)
| (.description | text | gsub("\r"; "") | gsub("<!--.*?(-->|\\z)"; ""; "m") | gsub("\\*\\*|`"; "")) as $description
| ($description | split("\n")) as $lines
| [$lines[] | requirement_of_line] as $requirements
| ($lines | scenario_blocks) as $scenarios
| (select(.summary | text | filled | not)
    | "summary: needs a title that is not only a placeholder"),
  (select($description | has_story | not)
    | "user story: needs \"As a <persona>, I need <capability>, so that <value>\" in the description, with each part filled"),
  (select($requirements == [])
    | "requirement: needs a line with REQ_{Product}_{Summary} and an EARS sentence with \"shall\", without a <placeholder>"),
  ($lines[]
    | select(test(step_start + "(Given|When|Then|And|But)\\b") | not)
    | unfilled_requirement_of_line
    | "\(.): needs its text in place of each <placeholder>"),
  (select($scenarios == [])
    | "acceptance criteria: needs a Gherkin scenario with VAL_{Product}_{TestCase}, its Given, When, and Then lines, and the REQ_ that it traces to"),
  ($scenarios[] | scenario_problems($requirements))
JQ

refuse() {
  {
    echo "card-shape: refused. The card is not created."
    printf '%s\n' "$1" | sed 's/^/card-shape: /'
  } >&2
  exit 2
}

problems=$(jq -rn "$FM_CARD_SHAPE_PROGRAM" 2>/dev/null) || refuse "the card cannot be read"
[ -z "$problems" ] || refuse "$problems"
