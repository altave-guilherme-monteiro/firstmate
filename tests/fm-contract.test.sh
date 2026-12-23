#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PROGRAM="$ROOT/bin/fm-contract.jq"
DOCUMENT="$ROOT/docs/architecture/worker-contract.md"
DESIGN="$ROOT/docs/architecture/proof-check.md"
EXAMPLE_NAMES='contract question blocked wait result proof answer change fix-list stop'
TMP_ROOT=$(fm_test_tmproot fm-contract-tests)
EXAMPLES="$TMP_ROOT/examples"
DESIGNED="$TMP_ROOT/designed"
mkdir -p "$EXAMPLES" "$DESIGNED"

extract_examples() {
  awk -v dir="$2" '
  /^(Valid|Invalid) `[a-z-]+`/ { name = $2; gsub(/[`:]/, "", name); file = dir "/" tolower($1) "-" name ".json"; wanted = 1; next }
  wanted && /^```json$/ { wanted = 0; inside = 1; next }
  inside && /^```$/ { inside = 0; next }
  inside { print > file }
' "$1"
}

extract_examples "$DOCUMENT" "$EXAMPLES"
extract_examples "$DESIGN" "$DESIGNED"

examines=$(awk '/^"examines": \{$/,/^\}$/' "$DESIGN")
[ -z "$examines" ] || printf '{%s}\n' "$examines" > "$DESIGNED/examines.json"

check_contract() {
  local contract=$1
  jq -n --slurpfile contract "$contract" -f "$PROGRAM" 2>&1
}

check_message() {
  local contract=$1 message=$2
  jq -n --slurpfile contract "$contract" --slurpfile message "$message" -f "$PROGRAM" 2>&1
}

variant() {
  local source=$1 target="$TMP_ROOT/$2.json" filter=$3
  shift 3
  jq "$@" "$filter" "$source" > "$target" || fail "cannot build the variant $target"
  printf '%s' "$target"
}

contract_for() {
  local base="$EXAMPLES/valid-contract.json"
  case "$1" in
    change) variant "$base" contract-version-2 '.version = 2' ;;
    proof) variant "$base" contract-reviewer '.worker = "service-schemas-review" | .type = "reviewer@v1"' ;;
    *) printf '%s' "$base" ;;
  esac
}

check_example() {
  local name=$1 file=$2
  if [ "$name" = contract ]; then
    check_contract "$file"
  else
    check_message "$(contract_for "$name")" "$file"
  fi
}

assert_valid() {
  local label=$1 output status
  shift
  output=$("$@")
  status=$?
  [ "$status" -eq 0 ] && [ -z "$output" ] || fail "$label: refused with status $status: $output"
}

assert_refused() {
  local label=$1 expected=$2 output status
  shift 2
  output=$("$@")
  status=$?
  [ "$status" -eq 1 ] || fail "$label: status $status, want 1: $output"
  [ "$(printf '%s\n' "$output" | LC_ALL=C sort)" = "$(printf '%s\n' "$expected" | LC_ALL=C sort)" ] \
    || fail "$label: got '$output' want '$expected'"
}

test_document_has_each_example() {
  local name blocks files
  for name in $EXAMPLE_NAMES; do
    [ -s "$EXAMPLES/valid-$name.json" ] || fail "the document has no valid $name example"
    [ -s "$EXAMPLES/invalid-$name.json" ] || fail "the document has no invalid $name example"
  done
  blocks=$(grep -c '^```json$' "$DOCUMENT")
  files=$(find "$EXAMPLES" -name '*.json' | wc -l)
  [ "$files" -ge 20 ] || fail "found $files examples, want 20 or more"
  [ "$files" -eq "$blocks" ] || fail "the document has $blocks JSON blocks, the test reads $files"
  pass "the test reads each example of the document"
}

test_valid_examples_pass() {
  local file name
  for file in "$EXAMPLES"/valid-*.json; do
    name=${file##*/valid-}
    name=${name%.json}
    assert_valid "valid $name" check_example "$name" "$file"
  done
  pass "each valid example passes"
}

assert_invalid_example() {
  local name=$1 expected=$2 repair=$3 file="$EXAMPLES/invalid-$1.json"
  assert_refused "invalid $name" "$expected" check_example "$name" "$file"
  assert_valid "repaired $name" check_example "$name" "$(variant "$file" "repaired-$name" "$repair")"
}

test_invalid_examples_are_refused_for_their_reason() {
  assert_invalid_example contract \
    'contract.success: needs one or more criteria
contract.type: must have the form <type>@v<number>' \
    '.success = {"TEST_A": "a check"} | .type = "back-end@v1"'
  assert_invalid_example question \
    'message.options: needs two or more texts
message.recommendation: is not one of the options' \
    '.options = ["release", "main"]'
  assert_invalid_example blocked 'message.tried: needs one or more texts' '.tried = ["a try"]'
  assert_invalid_example wait 'message.until: is necessary' '.until = "2026-12-23T05:00Z"'
  assert_invalid_example result \
    'message.success.TEST_LockBehind.proof: must be a text
message.success.TEST_PackageAccess: is absent' \
    '.success.TEST_LockBehind.proof = "p" | .success.TEST_PackageAccess = {"state": "pass", "proof": "p"}'
  assert_invalid_example proof 'message.verdict: does not agree with the criteria' '.verdict = "fail"'
  assert_invalid_example answer 'message.key: is necessary' '.key = "package-branch"'
  assert_invalid_example change 'message.changed: needs one or more field names of the contract' '.changed = ["success"]'
  assert_invalid_example fix-list 'message.failures[0].criterion: is not a criterion of the contract' \
    '.failures[0].criterion = "TEST_LockBehind"'
  assert_invalid_example stop 'message.reason: must be a text' '.reason = "r"'
  pass "each invalid example is refused for its stated reason only"
}

assert_name() {
  local label=$1 name=$2 field=$3 filter=$4 want=$5 value=$6 file output status
  file=$(variant "$EXAMPLES/valid-$name.json" name "$filter" --arg v "$value")
  output=$(check_example "$name" "$file")
  status=$?
  if [ "$want" = good ]; then
    [ "$status" -eq 0 ] || fail "$label '$value': refused: $output"
  else
    [ "$status" -eq 1 ] || fail "$label '$value': status $status, want 1: $output"
    assert_contains "$output" "$field" "$label '$value' names the field"
  fi
}

test_name_patterns() {
  local value newline=$'\n'
  for value in a 9 A.b_c-d; do
    assert_name worker contract contract.worker '.worker = $v' good "$value"
    assert_name of proof message.of '.of = $v' good "$value"
  done
  for value in '' .a -a _a 'a b' a/b "a$newline" "a${newline}b"; do
    assert_name worker contract contract.worker '.worker = $v' bad "$value"
    assert_name of proof message.of '.of = $v' bad "$value"
  done
  for value in a TEST_A-1; do
    assert_name criterion contract contract.success '.success = {($v): "a check"}' good "$value"
  done
  for value in '' 1a _a -a a.b 'a b' "a$newline"; do
    assert_name criterion contract contract.success '.success = {($v): "a check"}' bad "$value"
  done
  for value in a@v1 back-end@v12; do
    assert_name type contract contract.type '.type = $v' good "$value"
  done
  for value in back-end Back@v1 1a@v1 -a@v1 a@v0 a@v01 a@1 a@v1x "a@v1$newline"; do
    assert_name type contract contract.type '.type = $v' bad "$value"
  done
  for value in a 9 A.b_c-d "$(printf 'k%.0s' {1..64})"; do
    assert_name key question message.key '.key = $v' good "$value"
  done
  for value in '' .a -a 'a b' a/b "$(printf 'k%.0s' {1..65})" "a$newline"; do
    assert_name key question message.key '.key = $v' bad "$value"
  done
  pass "each name pattern accepts its names and refuses the others, also with a last line break"
}

test_refused_keys() {
  local value name
  for name in question blocked wait answer; do
    for value in contract-check early-stop pending-reply-1 captain-hold-a remote-reply-continuity-a; do
      assert_name key "$name" 'message.key: is a key of a script' '.key = $v' bad "$value"
    done
  done
  for value in contract-check-2 my-early-stop a-pending-reply- pending-reply captain-hold; do
    assert_name key question message.key '.key = $v' good "$value"
  done
  for value in contract-check early-stop pending-reply-1; do
    assert_name key question message.key '.key = $v' bad "$value"$'\n'
  done
  assert_change question '.key = "contract-check\n"' \
    'message.key: must have 64 characters at most from letters, digits, dot, hyphen, and underscore'
  pass "each key of a script is refused"
}

assert_change() {
  local name=$1 filter=$2 expected=$3 file
  file=$(variant "$EXAMPLES/valid-$name.json" change "$filter")
  if [ -z "$expected" ]; then
    assert_valid "$name $filter" check_example "$name" "$file"
  else
    assert_refused "$name $filter" "$expected" check_example "$name" "$file"
  fi
}

assert_each() {
  local name=$1 value=$2 reason=$3 prefix=message path
  shift 3
  [ "$name" != contract ] || prefix=contract
  for path in "$@"; do
    assert_change "$name" ".$path = $value" "$prefix.$path: $reason"
  done
}

test_each_necessary_field() {
  local name prefix field
  for name in $EXAMPLE_NAMES; do
    prefix=message
    [ "$name" != contract ] || prefix=contract
    for field in $(jq -r 'del(.item, .priority, .memory, .skills, .record, .type, .lesson) | keys[]' "$EXAMPLES/valid-$name.json"); do
      assert_change "$name" "del(.$field)" "$prefix.$field: is necessary"
    done
  done
  assert_change contract 'del(.type)' 'contract.type: is necessary'
  assert_change stop 'del(.type)' 'message.type: is not a message name'
  assert_change contract '.task = {}' 'contract.task.goal: is necessary
contract.task.source: is necessary
contract.task.not_this: is necessary'
  assert_change contract '.limits = {}' 'contract.limits.write: is necessary
contract.limits.hidden: is necessary
contract.limits.forbidden: is necessary'
  assert_change contract '.quality = {}' 'contract.quality.commit: is necessary
contract.quality.pr: is necessary
contract.quality.proof: is necessary'
  assert_change contract '.budget = {}' 'contract.budget.minutes: is necessary
contract.budget.tokens: is necessary'
  assert_change result 'del(.success.TEST_LockBehind.state)' \
    'message.success.TEST_LockBehind.state: is necessary'
  assert_change result 'del(.success.TEST_LockBehind.proof)' \
    'message.success.TEST_LockBehind.proof: is necessary'
  assert_change fix-list 'del(.failures[0].criterion)' 'message.failures[0].criterion: is necessary'
  assert_change fix-list 'del(.failures[0].see)' 'message.failures[0].see: is necessary'
  pass "each necessary field is refused when it is absent"
}

test_each_field_type() {
  assert_each contract 1 'must be a text' item machine model effort helper task.goal task.source task.not_this
  assert_each contract 1 'must be a list of texts' references tools hooks
  assert_each contract 1 'must be an object' limits quality budget
  assert_change contract '.quality = {"commit": 1, "pr": 1, "proof": 1}' 'contract.quality.commit: must be a text
contract.quality.pr: must be a text
contract.quality.proof: must be a text'
  assert_change contract '.limits = {"write": 1, "hidden": [1], "forbidden": [" "]}' \
    'contract.limits.write: must be a list of texts
contract.limits.hidden: must be a list of texts
contract.limits.forbidden: must be a list of texts'
  assert_change contract '.quality = {"commit": "c", "pr": "p", "proof": "p", "x": "x"}' \
    'contract.quality."x": is not a field'
  assert_change contract '.budget = {"minutes": 1, "tokens": 1, "x": 1}' 'contract.budget."x": is not a field'
  assert_each question 1 'must be a text' question waits
  assert_change question '.recommendation = 1' 'message.recommendation: must be a text
message.recommendation: is not one of the options'
  assert_each blocked 1 'must be a text' needs
  assert_each wait 1 'must be a text' clears
  assert_each result 1 'must be a text' delivery
  assert_each result 1 'must be a list of texts' skills_used open
  assert_change result '.record = {"a": []}' 'message.record: each value must be a text, a number, or a boolean'
  assert_each result 1 'must be an object' success
  assert_each proof 1 'must be an object' success
  assert_change result '.success.TEST_LockBehind.state = "maybe"' \
    'message.success.TEST_LockBehind.state: must be pass or fail'
  assert_change proof '.verdict = "maybe"' 'message.verdict: must be pass, fail, or not-run'
  assert_change proof '.head = "x"' 'message.head: must be a full commit or null'
  assert_each answer 1 'must be a text' choice
  assert_each change 1 'must be a text' reason
  assert_change fix-list '.failures[0].see = 1' 'message.failures[0].see: must be a text'
  assert_change fix-list '.failures[0].x = 1' 'message.failures[0]."x": is not a field'
  pass "each field with an incorrect type is refused"
}

test_each_value_and_pattern_end() {
  local value
  for value in pr branch document page; do
    assert_change contract ".delivery = \"$value\"" ''
  done
  for value in high normal low; do
    assert_change contract ".priority = \"$value\"" ''
  done
  assert_change wait '.on = "external"' ''
  for value in '"x" + .head' '.head + "0"' '.head + "\n"'; do
    assert_change result ".head = $value" 'message.head: must be a full commit'
    assert_change proof ".head = $value" 'message.head: must be a full commit or null'
  done
  assert_change wait '.until = "x" + .until' 'message.until: must be a UTC time such as 2026-12-23T05:00Z'
  for value in '\n' '\r' '\t' '\u0000' '\u000b' '\u001b' '\u007f' '\u0085' '\u2028' '\u2029'; do
    assert_change question ".summary = \"a${value}b\"" \
      'message.summary: must be one line of 200 characters at most, without control or direction characters'
  done
  assert_change question '.summary = "a é b"' ''
  assert_change contract '.task["a\nb"] = 1' 'contract.task."a\nb": is not a field'
  assert_change question '.["key: is a key of a script"] = 1' \
    'message."key: is a key of a script": is not a field'
  pass "each listed value passes, and each pattern holds at its two ends"
}

test_the_lesson_of_a_final_message() {
  local name row rows=0
  for name in result proof; do
    assert_change "$name" 'del(.lesson)' 'message.lesson: is necessary, use "none" or an object with text and evidence'
    assert_change "$name" '.lesson = "none"' ''
    assert_change "$name" '.lesson = {"text": "The registry needs a login", "evidence": "https://example.com/runs/2"}' ''
  done
  while IFS= read -r row; do
    rows=$((rows + 1))
    assert_contains "$(check_example result "$(variant "$EXAMPLES/valid-result.json" refused ".lesson = $row")")" \
      'message.lesson' "refused: $row"
  done < <(sed -n 's/^| .* | `\({ "text".*}\)` |$/\1/p' "$ROOT/docs/architecture/event-record.md")
  [ "$rows" -eq 13 ] || fail "the design has $rows refused examples, and this test expects 13"
  assert_change result '.lesson = {"text": ("a" * 201), "evidence": "a.log"}' \
    'message.lesson.text: must be one line of 200 characters at most, without control or direction characters or an email address'
  assert_change result '.lesson = {"text": "a", "evidence": ("a" * 501)}' \
    'message.lesson.evidence: must be an https URL or a path in the data folder, 500 characters at most, without space, .., or an email address'
  pass "a result and a proof need a lesson or an explicit none"
}

test_direction_characters_are_refused() {
  local value
  for value in '\u061c' '\u200e' '\u200f' '\u202a' '\u202b' '\u202c' '\u202d' '\u202e' \
    '\u2066' '\u2067' '\u2068' '\u2069'; do
    assert_change question ".summary = \"a${value}b\"" \
      'message.summary: must be one line of 200 characters at most, without control or direction characters'
  done
  assert_change question '.summary = "A verificação não está concluída: órgão, à, ç, ñ, é."' ''
  for value in '\u061b' '\u061d' '\u200d' '\u2010' '\u202f' '\u2065' '\u206a'; do
    assert_change question ".summary = \"a${value}b\"" ''
  done
  pass "each direction character is refused, and its neighbors and accented text pass"
}

test_contract_form() {
  assert_change contract '.references = ["a"] | .machine = "m" | .model = "m" | .effort = "low"
    | .tools = ["t"] | .hooks = [] | .helper = "h" | .skills = ["a", "b", "c"]
    | .limits = {"write": ["a"], "hidden": [], "forbidden": []}
    | .quality = {"commit": "c", "pr": "p", "proof": "p"}
    | .budget = {"minutes": 1, "tokens": 2} | .record = {"any name": 1, "b": true, "c": "d"}' ''
  assert_change contract '.sucess = {}' 'contract."sucess": is not a field'
  assert_change contract '.task.why = "w"' 'contract.task."why": is not a field'
  assert_change contract 'del(.task.not_this)' 'contract.task.not_this: is necessary'
  assert_change contract '.task = "t"' 'contract.task: must be an object'
  assert_change contract 'del(.schema)' 'contract.schema: is necessary'
  assert_change contract '.version = 0' 'contract.version: must be an integer from 1'
  assert_change contract '.version = 1.5' 'contract.version: must be an integer from 1'
  assert_change contract '.delivery = "mail"' 'contract.delivery: must be pr, branch, document, or page'
  assert_change contract '.priority = "urgent"' 'contract.priority: must be high, normal, or low'
  assert_change contract '.success.TEST_LockBehind = " "' 'contract.success.TEST_LockBehind: must be a text'
  assert_change contract '.memory.a = "yes"' 'contract.memory: each value must be used or not related'
  assert_change contract '.skills = ["a", "b", "c", "d"]' 'contract.skills: must be a list of three texts at most'
  assert_change contract '.tools = "t"' 'contract.tools: must be a list of texts'
  assert_change contract '.limits = {"write": [], "hidden": [], "forbidden": [], "read": []}' 'contract.limits."read": is not a field'
  assert_change contract '.budget = {"minutes": 0, "tokens": 1}' 'contract.budget.minutes: must be a positive integer'
  assert_change contract '.record.a = []' 'contract.record: each value must be a text, a number, or a boolean'
  assert_refused "a contract that is not an object" 'contract: must be an object' \
    check_contract "$(variant "$EXAMPLES/valid-contract.json" list '[.]')"
  pass "the contract form is complete, and an unknown field is refused"
}

test_message_form() {
  assert_change question '.answer = "a"' 'message."answer": is not a field'
  assert_change answer '.summary = "s"' 'message."summary": is not a field'
  assert_change question '.type = "note"' 'message.type: is not a message name'
  assert_change question '.schema = "fm-message.v2"' 'message.schema: must be fm-message.v1'
  assert_change question '.summary = "a\nb"' 'message.summary: must be one line of 200 characters at most, without control or direction characters'
  assert_change question '.summary = ("s" * 201)' 'message.summary: must be one line of 200 characters at most, without control or direction characters'
  assert_change question '.summary = ("s" * 200)' ''
  assert_change question '.seen = -1' 'message.seen: must be an integer from 0'
  assert_change question '.at = "now"' 'message.at: must be a Unix time in seconds'
  assert_change wait '.until = "2026-12-23T05:00:30Z"' ''
  assert_change wait '.until = "tomorrow"' 'message.until: must be a UTC time such as 2026-12-23T05:00Z'
  assert_change wait '.until += "\n"' 'message.until: must be a UTC time such as 2026-12-23T05:00Z'
  assert_change wait '.on = "job"' 'message.on: must be session-job or external'
  assert_change change '.changed = []' 'message.changed: needs one or more field names of the contract'
  assert_change fix-list '.failures = []' 'message.failures: needs one or more failures'
  assert_change fix-list '.failures = ["x"]' 'message.failures[0]: must be an object'
  assert_change result '.success.TEST_LockBehind.why = "w"' 'message.success.TEST_LockBehind."why": is not a field'
  assert_change result 'del(.success.TEST_PackageAccess.why)' 'message.success.TEST_PackageAccess.why: is necessary'
  assert_change result '.success.TEST_LockBehind = "pass"' 'message.success.TEST_LockBehind: must be an object'
  assert_change result '.success.TEST_Speed = .success.TEST_LockBehind' \
    'message.success.TEST_Speed: is not a criterion of the contract'
  assert_change result '.record = {"a": 1}' ''
  assert_change proof '.verdict = "pass" | .success.TEST_PackageAccess = .success.TEST_LockBehind' ''
  assert_change proof '.head = null' ''
  pass "each message has its form, and an unknown field is refused"
}

test_message_against_contract() {
  local delivery investigation reviewer
  assert_change stop '.worker = "other"' 'message.worker: must be the worker of the contract'
  assert_change stop '.contract = 2' 'message.contract: must be the version of the contract'
  assert_change result '.head = null' 'message.head: must be a full commit'
  assert_change result '.head = "0123456"' 'message.head: must be a full commit'
  for delivery in document page; do
    investigation=$(variant "$EXAMPLES/valid-contract.json" investigation ".delivery = \"$delivery\"")
    assert_refused "a $delivery with a commit" 'message.head: must be null for an investigation' \
      check_message "$investigation" "$EXAMPLES/valid-result.json"
    assert_valid "a $delivery without a commit" \
      check_message "$investigation" "$(variant "$EXAMPLES/valid-result.json" no-head '.head = null')"
  done
  reviewer=$(contract_for proof)
  assert_refused "a result of a reviewer" 'message.type: a reviewer sends a proof, not a result' \
    check_message "$reviewer" "$(variant "$EXAMPLES/valid-result.json" reviewer-result '.worker = "service-schemas-review"')"
  assert_refused "a proof of another type" 'message.type: only a reviewer sends a proof' \
    check_message "$EXAMPLES/valid-contract.json" "$(variant "$EXAMPLES/valid-proof.json" other-proof '.worker = "service-schemas-a"')"
  assert_refused "a message against an invalid contract" 'contract.type: must have the form <type>@v<number>' \
    check_message "$(variant "$EXAMPLES/valid-contract.json" bad-type '.type = "x"')" "$EXAMPLES/valid-stop.json"
  pass "a message must agree with its contract"
}

test_unreadable_contract_permits_only_blocked() {
  local none="$TMP_ROOT/none.json"
  printf 'null\n' > "$none"
  assert_valid "blocked without a contract" check_message "$none" "$EXAMPLES/valid-blocked.json"
  assert_refused "question without a contract" 'message.type: only blocked is permitted without a readable contract' \
    check_message "$none" "$EXAMPLES/valid-question.json"
  assert_refused "blocked without a contract, with bad names" \
    'message.contract: must be an integer from 1
message.worker: is not a task identifier' \
    check_message "$none" "$(variant "$EXAMPLES/valid-blocked.json" bad-names '.worker = "a\n" | .contract = 0')"
  assert_refused "no contract to examine" 'contract: must be an object' check_contract "$none"
  pass "without a readable contract only a blocked message passes"
}

test_absent_or_broken_input_is_refused() {
  local empty="$TMP_ROOT/empty.json" broken="$TMP_ROOT/broken.json" two="$TMP_ROOT/two.json"
  : > "$empty"
  printf '{' > "$broken"
  cat "$EXAMPLES/valid-stop.json" "$EXAMPLES/valid-stop.json" > "$two"
  assert_refused "empty contract" 'contract: must be an object' check_contract "$empty"
  assert_refused "empty message" 'message: must be an object' check_message "$EXAMPLES/valid-contract.json" "$empty"
  assert_refused "two messages" 'message: must be an object' check_message "$EXAMPLES/valid-contract.json" "$two"
  ! check_message "$EXAMPLES/valid-contract.json" "$broken" > /dev/null || fail "broken JSON passed"
  pass "an empty, double, or broken file is refused"
}

test_review_points() {
  local value
  for value in 2028-02-29T00:00Z 2026-12-31T23:59:59Z; do
    assert_change wait ".until = \"$value\"" ''
  done
  for value in 2026-02-30T00:00Z 2026-13-01T00:00Z 2026-00-10T00:00Z 2026-12-23T24:00Z 2026-12-23T05:60Z 2026-12-23T05:00:60Z; do
    assert_change wait ".until = \"$value\"" 'message.until: must be a UTC time such as 2026-12-23T05:00Z'
  done
  assert_change result '.success.TEST_PackageAccess.why = 1' 'message.success.TEST_PackageAccess.why: must be a text'
  assert_change result '.record = {"a": " "}' 'message.record: each value must be a text, a number, or a boolean'
  assert_change contract '.record = {"a": ""}' 'contract.record: each value must be a text, a number, or a boolean'
  for value in medium High ''; do
    assert_change contract ".priority = \"$value\"" 'contract.priority: must be high, normal, or low'
  done
  assert_change contract '.memory.a = "not related"' ''
  for value in unused related 'not used' ''; do
    assert_change contract ".memory.a = \"$value\"" 'contract.memory: each value must be used or not related'
  done
  pass "a time is real, and each listed value is exact"
}

test_reviewer_type_is_exact() {
  local other
  other=$(variant "$EXAMPLES/valid-contract.json" reviewer-x '.type = "reviewer-x@v1"')
  assert_valid "a result of reviewer-x" check_message "$other" "$EXAMPLES/valid-result.json"
  assert_refused "a proof of reviewer-x" 'message.type: only a reviewer sends a proof' \
    check_message "$other" "$(variant "$EXAMPLES/valid-proof.json" reviewer-x-proof '.worker = "service-schemas-a"')"
  pass "a type that only starts like reviewer is not a reviewer"
}

reviewer_contract() {
  variant "$EXAMPLES/valid-contract.json" contract-examines \
    '.worker = "service-schemas-review" | .type = "reviewer@v1"
      | .success = {"TEST_Price": "c", "TEST_Browser": "c"} | . + $examines[0]' \
    --slurpfile examines "$DESIGNED/examines.json"
}

check_designed() {
  check_message "$(reviewer_contract)" "$1"
}

assert_proof() {
  local contract=$1 filter=$2 expected=$3 file
  file=$(variant "$DESIGNED/valid-proof.json" proof-change "$filter")
  if [ -z "$expected" ]; then
    assert_valid "proof $filter" check_message "$contract" "$file"
  else
    assert_refused "proof $filter" "$expected" check_message "$contract" "$file"
  fi
}

test_design_examples() {
  local file="$DESIGNED/invalid-proof.json" price='message.success.TEST_Price.proof: must be the name of a run'
  local browser='message.success.TEST_Browser.proof: must be the name of a run' name
  for name in examines valid-proof invalid-proof; do
    [ -s "$DESIGNED/$name.json" ] || fail "the design has no $name example"
  done
  assert_valid "the contract with examines" check_contract "$(reviewer_contract)"
  assert_valid "the valid proof of the design" check_designed "$DESIGNED/valid-proof.json"
  assert_refused "the invalid proof of the design" "$price"$'\n'"$browser" check_designed "$file"
  assert_refused "the repaired price" "$browser" \
    check_designed "$(variant "$file" repaired-price '.success.TEST_Price.proof = "price-1"')"
  assert_refused "the repaired browser" "$price" \
    check_designed "$(variant "$file" repaired-browser '.success.TEST_Browser.proof = "browser-1"')"
  assert_valid "both repaired" check_designed "$(variant "$file" repaired-both \
    '.success.TEST_Price.proof = "price-1" | .success.TEST_Browser.proof = "browser-1"')"
  pass "the valid examples of the design pass, and the invalid proof is refused for its evidence only"
}

test_proof_agrees_with_examines() {
  local contract of='message.of: must be the examined task of the contract'
  local head='message.head: must be the examined commit of the contract' no_commit
  contract=$(reviewer_contract)
  assert_proof "$contract" '.of = "service-schemas-b"' "$of"
  assert_proof "$contract" '.of = .worker' "$of"
  assert_proof "$contract" '.head = "f" * 40' "$head"
  assert_proof "$contract" '.head = null' "$head"
  no_commit=$(variant "$contract" contract-no-commit '.examines.head = null')
  assert_proof "$no_commit" '.head = null' ''
  assert_proof "$no_commit" '.' "$head"
  pass "a proof names the examined task and commit"
}

test_examines_form() {
  local contract value
  contract=$(reviewer_contract)
  for value in back-end front-end devops design requirements; do
    assert_valid "work $value" check_contract "$(variant "$contract" work ".examines.work = \"$value\"")"
  done
  assert_valid "work without a commit" check_contract "$(variant "$contract" no-head '.examines.head = null')"
  while IFS='|' read -r value reason; do
    assert_refused "examines $value" "$reason" check_contract "$(variant "$contract" form "$value")"
  done <<'CASES'
.examines = "x"|contract.examines: must be an object
.examines = null|contract.examines: must be an object
del(.examines.task)|contract.examines.task: is necessary
del(.examines.head)|contract.examines.head: is necessary
del(.examines.work)|contract.examines.work: is necessary
.examines.task = "a/b"|contract.examines.task: is not a task identifier
.examines.head = "0123456"|contract.examines.head: must be a full commit or null
.examines.work = "test"|contract.examines.work: must be back-end, front-end, devops, design, or requirements
.examines.path = "p"|contract.examines."path": is not a field
.examines.task = .worker|contract.examines.task: must not be the task of the reviewer
.type = "back-end@v1"|contract.examines: only a reviewer examines a task
.type = "reviewer-x@v1"|contract.examines: only a reviewer examines a task
.type = "flow-reviewer@v1"|contract.examines: only a reviewer examines a task
CASES
  assert_valid "a change of examines" check_message "$(contract_for change)" \
    "$(variant "$EXAMPLES/valid-change.json" changed-examines '.changed = ["examines"]')"
  pass "only a reviewer has examines, with an examined task that is not its own"
}

test_run_names() {
  local contract value plain
  contract=$(reviewer_contract)
  plain=$(variant "$contract" contract-plain 'del(.examines)')
  for value in a 9 price-1 A.b_c-d "$(printf 'r%.0s' {1..64})"; do
    assert_proof "$contract" ".success.TEST_Price.proof = \"$value\"" ''
  done
  for value in '' . .. .a -a _a 'a b' a/b '../a' 'a\\b' 'a\n' 'a\tb' 'a\u202eb' 'á' "$(printf 'r%.0s' {1..65})"; do
    assert_proof "$contract" ".success.TEST_Price.proof = \"$value\"" \
      'message.success.TEST_Price.proof: must be the name of a run'
  done
  assert_proof "$contract" 'del(.success.TEST_Price.proof)' 'message.success.TEST_Price.proof: is necessary'
  assert_proof "$contract" '.success.TEST_Price.state = "pass" | del(.success.TEST_Price.why, .success.TEST_Price.proof)
    | .verdict = "not-run"' 'message.success.TEST_Price.proof: is necessary'
  assert_proof "$plain" '.success.TEST_Price.proof = "https://example.com/runs/1"' ''
  assert_proof "$plain" '.success.TEST_Price.proof = 1' 'message.success.TEST_Price.proof: must be a text'
  pass "with examines, each pass and each fail names a run"
}

test_not_run() {
  local contract plain
  contract=$(reviewer_contract)
  plain=$(variant "$contract" contract-plain 'del(.examines)')
  for contract in "$contract" "$plain"; do
    assert_proof "$contract" '.' ''
    assert_proof "$contract" 'del(.success.TEST_Browser.why)' 'message.success.TEST_Browser.why: is necessary'
    assert_proof "$contract" '.success.TEST_Browser.why = " "' 'message.success.TEST_Browser.why: must be a text'
    assert_proof "$contract" '.success.TEST_Browser.proof = "browser-1"' \
      'message.success.TEST_Browser."proof": is not a field'
    assert_proof "$contract" '.success.TEST_Browser.state = "skip"' \
      'message.success.TEST_Browser.state: must be pass, fail, or not-run
message.success.TEST_Browser."why": is not a field
message.success.TEST_Browser.proof: is necessary'
  done
  assert_change result '.success.TEST_PackageAccess.state = "not-run"' \
    'message.success.TEST_PackageAccess."why": is not a field
message.success.TEST_PackageAccess.state: must be pass or fail'
  pass "not-run has a reason and no proof, and a result does not have it"
}

test_verdict_agrees() {
  local contract states want verdict
  contract=$(reviewer_contract)
  while read -r want states; do
    for verdict in pass fail not-run; do
      if [ "$verdict" = "$want" ]; then
        assert_proof "$contract" "$(verdict_filter "$states" "$verdict")" ''
      else
        assert_proof "$contract" "$(verdict_filter "$states" "$verdict")" \
          'message.verdict: does not agree with the criteria'
      fi
    done
  done <<'CASES'
pass pass pass
fail fail fail
fail pass fail
fail fail not-run
fail not-run fail
not-run pass not-run
not-run not-run not-run
CASES
  pass "the verdict is fail for one failure, else not-run for one criterion that did not run"
}

test_unknown_state_gives_only_the_state_reason() {
  local contract plain
  contract=$(reviewer_contract)
  plain=$(variant "$contract" contract-plain 'del(.examines)')
  for contract in "$contract" "$plain"; do
    assert_proof "$contract" '.success = {TEST_Price: {state: "skip", proof: "r-1"},
      TEST_Browser: {state: "pass", proof: "r-1"}} | .verdict = "fail"' \
      'message.success.TEST_Price.state: must be pass, fail, or not-run'
    assert_proof "$contract" '.success = {TEST_Price: {proof: "r-1"},
      TEST_Browser: {state: "pass", proof: "r-1"}} | .verdict = "fail"' \
      'message.success.TEST_Price.state: is necessary'
  done
  pass "an unknown or absent state with the verdict fail gives only the state reason"
}

verdict_filter() {
  local price=${1% *} browser=${1#* }
  printf 'def entry($state): {state: $state} + if $state == "not-run" then {why: "w"}
    elif $state == "fail" then {proof: "r-1", why: "w"} else {proof: "r-1"} end;
    .success = {TEST_Price: entry("%s"), TEST_Browser: entry("%s")} | .verdict = "%s"' "$price" "$browser" "$2"
}

fm_test_run \
  test_the_lesson_of_a_final_message \
  test_document_has_each_example \
  test_valid_examples_pass \
  test_invalid_examples_are_refused_for_their_reason \
  test_name_patterns \
  test_refused_keys \
  test_each_necessary_field \
  test_each_field_type \
  test_each_value_and_pattern_end \
  test_direction_characters_are_refused \
  test_contract_form \
  test_message_form \
  test_message_against_contract \
  test_unreadable_contract_permits_only_blocked \
  test_absent_or_broken_input_is_refused \
  test_review_points \
  test_reviewer_type_is_exact \
  test_design_examples \
  test_proof_agrees_with_examines \
  test_examines_form \
  test_run_names \
  test_not_run \
  test_verdict_agrees \
  test_unknown_state_gives_only_the_state_reason
