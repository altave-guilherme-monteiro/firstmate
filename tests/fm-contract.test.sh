#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PROGRAM="$ROOT/bin/fm-contract.jq"
DOCUMENT="$ROOT/docs/architecture/worker-contract.md"
EXAMPLE_NAMES='contract question blocked wait result proof answer change fix-list stop'
TMP_ROOT=$(fm_test_tmproot fm-contract-tests)
EXAMPLES="$TMP_ROOT/examples"
mkdir -p "$EXAMPLES"

awk -v dir="$EXAMPLES" '
  /^(Valid|Invalid) `[a-z-]+`/ { name = $2; gsub(/[`:]/, "", name); file = dir "/" tolower($1) "-" name ".json"; wanted = 1; next }
  wanted && /^```json$/ { wanted = 0; inside = 1; next }
  inside && /^```$/ { inside = 0; next }
  inside { print > file }
' "$DOCUMENT"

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

test_contract_form() {
  assert_change contract '.references = ["a"] | .machine = "m" | .model = "m" | .effort = "low"
    | .tools = ["t"] | .hooks = [] | .helper = "h" | .skills = ["a", "b", "c"]
    | .limits = {"write": ["a"], "hidden": [], "forbidden": []}
    | .quality = {"commit": "c", "pr": "p", "proof": "p"}
    | .budget = {"minutes": 1, "tokens": 2} | .record = {"any name": 1, "b": true, "c": "d"}' ''
  assert_change contract '.sucess = {}' 'contract.sucess: is not a field'
  assert_change contract '.task.why = "w"' 'contract.task.why: is not a field'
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
  assert_change contract '.limits = {"write": [], "hidden": [], "forbidden": [], "read": []}' 'contract.limits.read: is not a field'
  assert_change contract '.budget = {"minutes": 0, "tokens": 1}' 'contract.budget.minutes: must be a positive integer'
  assert_change contract '.record.a = []' 'contract.record: each value must be a text, a number, or a boolean'
  assert_refused "a contract that is not an object" 'contract: must be an object' \
    check_contract "$(variant "$EXAMPLES/valid-contract.json" list '[.]')"
  pass "the contract form is complete, and an unknown field is refused"
}

test_message_form() {
  assert_change question '.answer = "a"' 'message.answer: is not a field'
  assert_change answer '.summary = "s"' 'message.summary: is not a field'
  assert_change question '.type = "note"' 'message.type: is not a message name'
  assert_change question '.schema = "fm-message.v2"' 'message.schema: must be fm-message.v1'
  assert_change question '.summary = "a\nb"' 'message.summary: must be one line with 200 characters at most'
  assert_change question '.summary = ("s" * 201)' 'message.summary: must be one line with 200 characters at most'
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
  assert_change result '.success.TEST_LockBehind.why = "w"' 'message.success.TEST_LockBehind.why: is not a field'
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
  local investigation reviewer
  assert_change stop '.worker = "other"' 'message.worker: must be the worker of the contract'
  assert_change stop '.contract = 2' 'message.contract: must be the version of the contract'
  assert_change result '.head = null' 'message.head: must be a full commit'
  assert_change result '.head = "0123456"' 'message.head: must be a full commit'
  investigation=$(variant "$EXAMPLES/valid-contract.json" investigation '.delivery = "document"')
  assert_refused "an investigation with a commit" 'message.head: must be null for an investigation' \
    check_message "$investigation" "$EXAMPLES/valid-result.json"
  assert_valid "an investigation without a commit" \
    check_message "$investigation" "$(variant "$EXAMPLES/valid-result.json" no-head '.head = null')"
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

fm_test_run \
  test_document_has_each_example \
  test_valid_examples_pass \
  test_invalid_examples_are_refused_for_their_reason \
  test_name_patterns \
  test_refused_keys \
  test_contract_form \
  test_message_form \
  test_message_against_contract \
  test_unreadable_contract_permits_only_blocked \
  test_absent_or_broken_input_is_refused
