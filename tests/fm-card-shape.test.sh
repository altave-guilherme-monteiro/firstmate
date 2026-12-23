#!/usr/bin/env bash
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-card-shape)
YT="$ROOT/bin/fm-youtrack.sh"

STORY='As a support agent, I need a search by order number, so that an answer takes one minute.'
REQUIREMENT='REQ_Demo_Search: When an agent enters an order number, the system shall show the order.'
SCENARIO='Scenario: VAL_Demo_SearchFound traces to REQ_Demo_Search
  Given an order with the number 100
  When the agent enters 100
  Then the order shows'
CARD="Purpose
$STORY

Requirements
$REQUIREMENT

Acceptance
$SCENARIO"

CASE="$TMP_ROOT/case"
mkdir -p "$CASE/config"
printf 'perm-synthetic-token\n' > "$CASE/config/youtrack-token"
printf 'https://tracker.example.invalid\n' > "$CASE/config/youtrack-url"
FAKEBIN=$(fm_fakebin "$CASE")
CURL_LOG="$CASE/curl.log"
{
  printf '#!/usr/bin/env bash\nlog=%q\n' "$CURL_LOG"
  cat <<'SH'
printf '%s\n' "${*: -1}" >> "$log"
printf 200
SH
} > "$FAKEBIN/curl"
chmod +x "$FAKEBIN/curl"

card_json() {
  jq -n --arg summary "$1" --arg description "$2" '{project: {id: "0-0"}, summary: $summary, description: $description}'
}

post() {
  : > "$CURL_LOG"
  PATH="$FAKEBIN:$PATH" FM_HOME="$CASE" FM_CONFIG_OVERRIDE="$CASE/config" "${YT_UNDER_TEST:-$YT}" post "$1" "$2" 2>&1
}

assert_refused() {
  local label=$1 body=$2 out rc needle
  shift 2
  out=$(post /api/issues "$body"); rc=$?
  expect_code 2 "$rc" "$label must be refused: $out"
  assert_contains "$out" "card-shape: refused" "$label should name the check"
  for needle in "$@"; do
    assert_contains "$out" "$needle" "$label should name what is missing: $out"
  done
  [ ! -s "$CURL_LOG" ] || fail "$label must make no network call"
}

assert_sent() {
  local label=$1 path=$2 body=$3 out rc
  out=$(post "$path" "$body"); rc=$?
  expect_code 0 "$rc" "$label must be sent: $out"
  [ -s "$CURL_LOG" ] || fail "$label should reach the tracker"
}

test_a_complete_card_is_sent() {
  assert_sent "a complete card" /api/issues "$(card_json 'Search an order by number' "$CARD")"
  assert_sent "a card with a query" '/api/issues?fields=idReadable' "$(card_json 'Search an order by number' "$CARD")"
  assert_sent "a card with marks of Markdown" /api/issues "$(card_json 'Search' "**As an** agent, **I need** a search,
**so that** I answer.

| \`REQ_Demo_Search\` | The system shall show the order. |

\`\`\`gherkin
@VAL_Demo_Found @REQ_Demo_Search
Scenario Outline: an order shows
  Given an order with the number <number>
  When the agent enters <number>
  Then the order shows
\`\`\`")"
  pass "a complete card is sent to the tracker"
}

test_a_summary_that_is_only_a_placeholder_is_refused() {
  local summary
  for summary in '' '   ' TBD 'todo.' '<title>' '{Summary}' '[summary]' '...'; do
    assert_refused "the summary '$summary'" "$(card_json "$summary" "$CARD")" "summary:"
  done
  assert_refused "an absent summary" "$(jq -n --arg d "$CARD" '{description: $d}')" "summary:"
  pass "a summary that is only a placeholder is refused"
}

test_the_story_is_necessary() {
  local story
  for story in '' 'Search by order number.' 'As a <persona>, I need <capability>, so that <value>.' \
    'As a support agent, I need a search.' 'As a support agent, I need TBD, so that an answer is fast.'; do
    assert_refused "the story '$story'" "$(card_json Search "${CARD/"$STORY"/"$story"}")" \
      'user story:' '"As a <persona>, I need <capability>, so that <value>"'
  done
  pass "a card without a filled user story is refused"
}

test_the_requirement_is_necessary() {
  local requirement
  for requirement in '' 'REQ_Demo_Search: the search works.' 'The system shall show the order.' \
    'REQ_{Product}_{Summary}: the system shall show the order.' 'REQ_Demo_Search: the system shall <response>.'; do
    assert_refused "the requirement '$requirement'" "$(card_json Search "${CARD/"$REQUIREMENT"/"$requirement"}")" \
      'requirement:' 'REQ_{Product}_{Summary}' '"shall"'
  done
  pass "a card without an EARS requirement with its identifier is refused"
}

test_the_scenario_is_necessary() {
  local step
  assert_refused "a card without scenarios" "$(card_json Search "${CARD/"$SCENARIO"/}")" \
    'acceptance criteria:' 'VAL_{Product}_{TestCase}'
  assert_refused "a scenario without an identifier" "$(card_json Search "${CARD/VAL_Demo_SearchFound/}")" \
    'acceptance criteria:'
  for step in Given When Then; do
    assert_refused "a scenario without $step" "$(card_json Search "$(printf '%s\n' "$CARD" | grep -v "^  $step ")")" \
      "VAL_Demo_SearchFound:" "$step"
  done
  assert_refused "a step without text" "$(card_json Search "${CARD/the order shows/<result>}")" "VAL_Demo_SearchFound:" Then
  pass "a card without an executable Gherkin scenario is refused"
}

test_each_scenario_names_a_requirement_of_the_card() {
  assert_refused "a scenario without a requirement" "$(card_json Search "${CARD/ traces to REQ_Demo_Search/}")" \
    "VAL_Demo_SearchFound:" "REQ_"
  assert_refused "a scenario with another requirement" \
    "$(card_json Search "${CARD/traces to REQ_Demo_Search/traces to REQ_Demo_Other}")" "VAL_Demo_SearchFound:"
  assert_refused "a second scenario without a requirement" "$(card_json Search "$CARD

Scenario: VAL_Demo_SearchAbsent
  Given no order with the number 200
  When the agent enters 200
  Then a message shows")" "VAL_Demo_SearchAbsent:"
  pass "each scenario names a requirement of the card"
}

test_one_refusal_names_each_missing_part() {
  assert_refused "a card with a title only" '{"summary":"Search"}' 'user story:' 'requirement:' 'acceptance criteria:'
  assert_refused "a list as a card" '[1]' 'summary:' 'user story:'
  pass "one refusal names each missing part"
}

test_other_posts_are_unchanged() {
  assert_sent "a comment" /api/issues/DEMO-1/comments '{"text":"note"}'
  assert_sent "a field change" '/api/issues/DEMO-1?fields=id' '{"summary":"x"}'
  pass "a post that creates no card is not examined"
}

test_each_form_of_the_create_path_is_examined() {
  local path out rc
  for path in /api/issues/ '/api/issues?fields=id' //api//issues; do
    out=$(post "$path" '{}'); rc=$?
    expect_code 2 "$rc" "$path creates a card and must be examined: $out"
    [ ! -s "$CURL_LOG" ] || fail "$path must make no network call"
  done
  pass "each form of the create path is examined"
}

test_a_check_that_cannot_run_refuses() {
  local out rc code="$TMP_ROOT/code/bin"
  mkdir -p "$code"
  cp "$YT" "$code/"
  out=$(YT_UNDER_TEST="$code/fm-youtrack.sh" post /api/issues "$(card_json Search "$CARD")"); rc=$?
  expect_code 2 "$rc" "without the check file a card must be refused: $out"
  [ ! -s "$CURL_LOG" ] || fail "without the check file there must be no network call"
  pass "a check that cannot run refuses the card"
}

test_a_complete_card_is_sent
test_a_summary_that_is_only_a_placeholder_is_refused
test_the_story_is_necessary
test_the_requirement_is_necessary
test_the_scenario_is_necessary
test_each_scenario_names_a_requirement_of_the_card
test_one_refusal_names_each_missing_part
test_other_posts_are_unchanged
test_each_form_of_the_create_path_is_examined
test_a_check_that_cannot_run_refuses
