#!/usr/bin/env bash
# card-shape: refuse a new tracker card that lacks the mandatory template.
#
# Usage: <card JSON on stdin> | fm-card-shape.sh
#   The input is the body that creates a card: a JSON object with summary and
#   description. Exit 0 permits. Exit 2 refuses, with one line on stderr for
#   each missing part and the form that it needs. A card that cannot be read is
#   refused. bin/fm-youtrack.sh calls this before it sends a new card.
#
# The template is what AGENTS.md section 7 states, and nothing more. Bold and
# code marks of Markdown do not count.
#   summary              a title that is not only a placeholder.
#   user story           "As a <persona>, I need <capability>, so that <value>",
#                        in one paragraph, with each part filled.
#   requirement          one line with REQ_{Product}_{Summary} and an EARS
#                        sentence with "shall".
#   acceptance criteria  Gherkin scenarios. A scenario starts at the line with
#                        its VAL_{Product}_{TestCase} identifier and ends before
#                        the next one, a requirement, or a heading. It has a
#                        Given, a When, and a Then line with text, and names the
#                        REQ_ of a requirement of the card.
#
# docs/architecture/agent-hierarchy.md "Card shape" owns the routes that this
# check does not see.
set -u

FM_CARD_SHAPE_PROGRAM='
def requirement_id: "REQ_[A-Za-z0-9]+_[A-Za-z0-9_-]+";
def scenario_id: "VAL_[A-Za-z0-9]+_[A-Za-z0-9_-]+";

def text: if type == "string" then . else "" end;

def filled:
  gsub("^\\s+|[\\s.;,!:|]+$"; "")
  | test("[\\p{L}\\p{N}]")
    and (test("^(<[^>]*>|\\{[^}]*\\}|\\[[^\\]]*\\])$") | not)
    and (test("^(tbd|todo|tba|fixme|placeholder|summary|title|n/?a)$"; "i") | not);

def has_story:
  [splits("\n[ \t]*\n") | gsub("\n"; " ")]
  | any(.[];
      [capture("As an?\\s+(?<persona>.+?),\\s*I need\\s+(?<capability>.+?),\\s*so that\\s+(?<value>.+)"; "i")]
      | any(.[]; [.persona, .capability, .value] | all(.[]; filled)));

def requirement_of_line:
  select(test("\\bshall\\s"; "i"))
  | select([capture("\\bshall\\s+(?<response>.+)"; "i").response] | any(.[]; filled))
  | match(requirement_id).string;

def scenario_blocks:
  reduce .[] as $line ({blocks: [], open: false};
    ([$line | match(scenario_id).string] | first) as $id
    | if $id != null then
        if .open and .blocks[-1].id == $id then .blocks[-1].lines += [$line]
        else .blocks += [{id: $id, lines: [$line]}] | .open = true
        end
      elif ($line | test("^#{1,6}\\s") or ([requirement_of_line] != [])) then .open = false
      elif .open then .blocks[-1].lines += [$line]
      else .
      end)
  | .blocks;

def has_step($word):
  any(.[];
    [capture("^\\s*(?:[-+>|]\\s*|[0-9]+\\.\\s+)?" + $word + "\\b(?<step>.*)$").step]
    | any(.[]; filled));

def scenario_problems($requirements):
  .id as $id
  | .lines
  | (("Given", "When", "Then") as $word
      | select(has_step($word) | not)
      | "\($id): needs a \($word) step with text, at the start of a line"),
    (select([.[] | match(requirement_id; "g").string] | any(.[]; IN($requirements[])) | not)
      | "\($id): needs the REQ_{Product}_{Summary} of a requirement of this card, on the line of the VAL_ identifier or after it");

(if type == "object" then . else {} end)
| (.description | text | gsub("\r"; "") | gsub("\\*\\*|`"; "")) as $description
| ($description | split("\n")) as $lines
| [$lines[] | requirement_of_line] as $requirements
| ($lines | scenario_blocks) as $scenarios
| (select(.summary | text | filled | not)
    | "summary: needs a title that is not only a placeholder"),
  (select($description | has_story | not)
    | "user story: needs \"As a <persona>, I need <capability>, so that <value>\" in the description, with each part filled"),
  (select($requirements == [])
    | "requirement: needs a line with REQ_{Product}_{Summary} and an EARS sentence with \"shall\""),
  (select($scenarios == [])
    | "acceptance criteria: needs a Gherkin scenario with VAL_{Product}_{TestCase}, its Given, When, and Then lines, and the REQ_ that it traces to"),
  ($scenarios[] | scenario_problems($requirements))
'

refuse() {
  {
    echo "card-shape: refused. The card is not created."
    printf '%s\n' "$1" | sed 's/^/card-shape: /'
  } >&2
  exit 2
}

problems=$(jq -r "$FM_CARD_SHAPE_PROGRAM" 2>/dev/null) || refuse "the card cannot be read"
[ -z "$problems" ] || refuse "$problems"
