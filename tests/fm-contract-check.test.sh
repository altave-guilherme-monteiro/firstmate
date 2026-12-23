#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091,SC2016,SC2153
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$ROOT/bin/fm-classify-lib.sh"
. "$ROOT/bin/fm-task-inbox-lib.sh"
# shellcheck source=tests/fixtures/fm-evidence-tools.sh
. "$ROOT/tests/fixtures/fm-evidence-tools.sh"

SCRIPT="$ROOT/bin/fm-contract-check.sh"
MESSAGE="$ROOT/bin/fm-message.sh"
TMP_ROOT=$(fm_test_tmproot fm-contract-check-tests)
ID=worker-a
FUTURE=2030-01-02T03:04Z
PAST=2001-01-02T03:04Z
unset FM_WATCH_FAST_WAKE
fm_git_identity

new_home() {
  local delivery=${1:-document} type=${2:-back-end@v1} home
  home=$(mktemp -d "$TMP_ROOT/home.XXXXXX")
  mkdir -p "$home/state" "$home/data/$ID" "$home/config"
  : > "$home/config/worker-contract"
  write_contract "$home" 1 "$delivery" "$type"
  fm_write_meta "$home/state/$ID.meta" kind=scout mode=direct-PR
  printf '%s' "$home"
}

write_contract() {
  local home=$1 version=$2 delivery=${3:-document} type=${4:-back-end@v1}
  jq -n --arg worker "$ID" --argjson version "$version" --arg delivery "$delivery" --arg type "$type" '{
    schema: "fm-contract.v1", version: $version, worker: $worker, type: $type,
    task: {goal: "g", source: "brief.md", not_this: "n"},
    success: {TEST_A: "a check"}, delivery: $delivery
  }' > "$home/data/$ID/contract.json"
}

ship_home() {
  local home
  home=$(new_home pr)
  fm_git_worktree "$home/project" "$home/copy" "fm/$ID"
  git -C "$home/copy" commit -q --allow-empty -m work
  git -C "$home/copy" push -q origin "fm/$ID"
  fm_write_meta "$home/state/$ID.meta" kind=ship mode=direct-PR \
    "worktree=$home/copy" "project=$home/project"
  printf '%s' "$home"
}

send() {
  local home=$1 file output
  shift
  file=$(mktemp "$TMP_ROOT/draft.XXXXXX")
  jq -n "$@" > "$file"
  output=$(FM_HOME="$home" bash "$MESSAGE" "$ID" "$file" 2>&1) || fail "the message is not sent: $output"
}

send_question() {
  send "$1" --arg key "${2:-branch}" '{type: "question", summary: "Which branch?", key: $key,
    question: "Which one?", options: ["main", "release"], recommendation: "main", waits: "the build"}'
}

send_blocked() {
  send "$1" '{type: "blocked", summary: "Access is refused", key: "access",
    needs: "read access", tried: ["the read returns 403"]}'
}

send_wait() {
  send "$1" --arg on "$2" --arg until "${3:-$FUTURE}" \
    '{type: "wait", summary: "The test run continues", key: "test-run", on: $on, until: $until, clears: "the run ends"}'
}

send_result() {
  send "$1" --arg head "${2:-}" '{type: "result", summary: "The report is ready", delivery: "report.md",
    head: (if $head == "" then null else $head end), success: {TEST_A: {state: "pass", proof: "p"}},
    skills_used: [], open: [], lesson: "none"}'
}

send_proof() {
  send "$1" '{type: "proof", summary: "One criterion fails", of: "worker-b", head: null,
    verdict: "fail", success: {TEST_A: {state: "fail", proof: "p", why: "w"}}, lesson: "none"}'
}

inbox_record() {
  fm_task_inbox_write "$1/state" "$ID" "$2" >/dev/null || fail "no inbox record"
}

lead_text() {
  local dir="$1/state/$ID.inbox"
  inbox_record "$1" "$2"
  mv "$dir"/*.msg "$dir/handled/"
}

status_add() {
  printf '%s\n' "$2" >> "$1/state/$ID.status"
}

status_lines() {
  cat "$1/state/$ID.status" 2>/dev/null
}

blocker_count() {
  status_lines "$1" | grep -c '^blocked \[key=contract-check\]'
}

open_blocker() {
  status_open_decisions "$1/state/$ID.status" | grep '^contract-check'
}

check() {
  local home=$1
  shift
  OUTPUT=$(FM_HOME="$home" bash "$SCRIPT" "$@" "$ID" 2>&1)
  STATUS_CODE=$?
}

snapshot() {
  (cd "$1" && find . -path ./project -prune -o -path ./copy -prune -o -print0 \
    | LC_ALL=C sort -z | xargs -0 ls -ld --time-style=full-iso 2>/dev/null)
}

assert_permit() {
  local label=$1 home=$2 type=$3
  shift 3
  check "$home" "$@"
  [ "$STATUS_CODE" -eq 0 ] || fail "$label: status $STATUS_CODE: $OUTPUT"
  [ "$(printf '%s\n' "$OUTPUT" | grep '^permit: ')" = "permit: $type" ] \
    || fail "$label: want permit: $type, got: $OUTPUT"
}

assert_refuse() {
  local label=$1 home=$2 missing=$3
  shift 3
  check "$home" "$@"
  [ "$STATUS_CODE" -eq 1 ] || fail "$label: status $STATUS_CODE, want 1: $OUTPUT"
  printf '%s\n' "$OUTPUT" | head -1 | grep -q '^refused: ' || fail "$label: first line: $OUTPUT"
  assert_contains "$OUTPUT" "$missing" "$label gives the missing condition"
}

test_result_and_proof() {
  local home
  home=$(new_home)
  send_result "$home"
  assert_permit "a result" "$home" result
  status_add "$home" 'working: more work'
  assert_refuse "a newer worker line" "$home" 'newest line'

  home=$(new_home)
  send_result "$home"
  status_add "$home" 'resolved [key=other]: noted'
  status_add "$home" 'captain-held [key=other]: moved'
  status_add "$home" 'blocked [key=early-stop] [at=1]: stopped'
  status_add "$home" 'blocked [key=contract-check] [at=1]: no message'
  assert_permit "lines of a supervisor and of scripts after a result" "$home" result

  home=$(new_home)
  send_result "$home"
  lead_text "$home" 'one more thing'
  assert_refuse "an old result after a record" "$home" 'inbox'

  home=$(new_home)
  send_result "$home"
  write_contract "$home" 2
  assert_refuse "a result of an old contract version" "$home" 'message.contract'

  home=$(new_home document reviewer@v1)
  send_proof "$home"
  assert_permit "a proof" "$home" proof
  lead_text "$home" 'again'
  assert_refuse "a proof before a record" "$home" 'inbox'
  pass "a result and a proof cover the end only while their conditions are true"
}

message_at() {
  jq -r '.at' "$1"
}

test_only_the_line_of_the_message_covers() {
  local home at
  home=$(new_home)
  send_result "$home"
  status_add "$home" 'done: other text'
  assert_refuse "a newer done line that the script did not write" "$home" 'newest line'

  home=$(new_home)
  send_result "$home"
  at=$(message_at "$home/data/$ID/result.json")
  status_add "$home" "working [at=$at]: The report is ready"
  assert_refuse "the text of the result with a different verb" "$home" 'newest line'

  home=$(new_home)
  send_question "$home"
  at=$(message_at "$home/data/$ID/messages/branch.json")
  status_add "$home" "blocked [key=branch] [at=$at]: Which branch?"
  assert_refuse "the text of the question with a different verb" "$home" 'not open'
  pass "only the line of the message itself covers the end"
}

test_a_covered_end_starts_the_count_again() {
  local home
  home=$(new_home)
  assert_refuse "first end" "$home" 'no message'
  assert_refuse "second end" "$home" 'no message'
  send_question "$home"
  assert_permit "a valid message" "$home" question
  status_add "$home" 'resolved [key=branch]: a'
  for _ in 1 2 3; do assert_refuse "after a covered end, without a record" "$home" 'not open'; done
  assert_permit "the limit" "$home" uncovered
  pass "a covered end alone sets the count to 0"
}

test_a_blocker_that_is_not_written_is_tried_again() {
  local home
  home=$(new_home)
  : > "$home/state/$ID.status"
  chmod 400 "$home/state/$ID.status"
  for _ in 1 2 3; do assert_refuse "before the limit" "$home" 'no message'; done
  assert_permit "the limit with a status file that cannot be written" "$home" uncovered
  chmod 600 "$home/state/$ID.status"
  [ "$(blocker_count "$home")" -eq 0 ] || fail "a line in a file that cannot be written"
  assert_permit "the next end" "$home" uncovered
  assert_permit "the end after that" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "want one blocker: $(status_lines "$home")"
  pass "a blocker line that is not written is tried again"
}

test_result_of_a_change_needs_a_clean_copy() {
  local home
  home=$(ship_home)
  send_result "$home" "$(git -C "$home/copy" rev-parse HEAD)"
  assert_permit "a result of a change" "$home" result
  : > "$home/copy/new-file"
  assert_refuse "an uncommitted file" "$home" 'uncommitted file'
  rm "$home/copy/new-file"
  git -C "$home/copy" commit -q --allow-empty -m more
  assert_refuse "a new commit" "$home" 'is not the commit of the copy'
  fm_write_meta "$home/state/$ID.meta" kind=ship mode=direct-PR
  assert_refuse "no copy in the record" "$home" 'not readable'
  pass "a result of a change needs its commit and a clean copy"
}

test_question_and_blocker() {
  local home kind verb key
  for kind in question blocked; do
    case "$kind" in
      question) verb=needs-decision key=branch ;;
      blocked) verb=blocked key=access ;;
    esac
    home=$(new_home)
    "send_$kind" "$home"
    assert_permit "$kind" "$home" "$kind"
    status_add "$home" 'working: a different task step'
    assert_permit "$kind, then an other line" "$home" "$kind"
    status_add "$home" "resolved [key=$key]: answered"
    assert_refuse "$kind after an answer" "$home" 'not open'

    home=$(new_home)
    "send_$kind" "$home"
    lead_text "$home" 'a normal text'
    assert_refuse "$kind after a record" "$home" 'inbox'

    home=$(new_home)
    "send_$kind" "$home"
    status_add "$home" 'done: a later result'
    assert_refuse "$kind before a later result" "$home" 'not open'

    home=$(new_home)
    "send_$kind" "$home"
    status_add "$home" "$verb [key=$key]: a line without the script"
    assert_refuse "$kind with a newer line of the key" "$home" 'not open'
  done
  home=$(new_home)
  send_question "$home" default
  status_add "$home" 'resolved: answered'
  assert_refuse "a line without a key closes the key default" "$home" 'not open'
  pass "a question and a blocker cover the end only while their key is open"
}

test_waits() {
  local home on
  for on in session-job external; do
    home=$(new_home)
    send_wait "$home" "$on"
    assert_permit "$on" "$home" wait
    status_add "$home" 'resolved [key=other]: noted'
    assert_permit "$on, then an answer to an other key" "$home" wait
    status_add "$home" 'working: the wait is over'
    assert_refuse "$on that is not the present wait" "$home" 'not the present declared wait'

    home=$(new_home)
    send_wait "$home" "$on" "$PAST"
    assert_refuse "$on with a past time" "$home" 'in the past'

    home=$(new_home)
    send_wait "$home" "$on"
    lead_text "$home" 'stop the wait'
    assert_refuse "$on after a record" "$home" 'inbox'
  done
  home=$(new_home)
  send_wait "$home" session-job
  assert_refuse "a job wait without a job" "$home" 'no job' --no-running-job
  home=$(new_home)
  send_wait "$home" external
  assert_permit "an external wait without a job" "$home" wait --no-running-job
  pass "a wait covers the end until its time, and a job wait needs its job"
}

test_sequences() {
  local home
  home=$(new_home)
  send_result "$home"
  lead_text "$home" 'fix list'
  assert_refuse "result, fix list" "$home" 'inbox'

  home=$(new_home)
  send_question "$home"
  lead_text "$home" 'a normal text'
  send_result "$home"
  lead_text "$home" 'fix list'
  assert_refuse "question, text, result, fix list" "$home" 'inbox'

  home=$(new_home)
  send_question "$home"
  lead_text "$home" 'stop'
  assert_refuse "question, stop" "$home" 'inbox'

  home=$(new_home)
  send_question "$home"
  lead_text "$home" 'a normal text'
  send_question "$home"
  assert_permit "question, text, same question" "$home" question

  home=$(new_home)
  send_question "$home"
  write_contract "$home" 2
  lead_text "$home" 'the contract changed'
  send_question "$home"
  assert_permit "question, change, same question" "$home" question

  home=$(new_home)
  send_question "$home"
  status_add "$home" 'captain-held [key=branch]: moved to the user'
  assert_permit "question, transfer" "$home" question
  status_add "$home" 'resolved [key=branch]: use main'
  lead_text "$home" 'use main'
  assert_refuse "question, transfer, answer" "$home" 'inbox'
  send_question "$home" branch-2
  assert_permit "question, transfer, answer, new question" "$home" question

  home=$(new_home)
  assert_refuse "first end" "$home" 'no message'
  assert_refuse "second end" "$home" 'no message'
  assert_refuse "third end" "$home" 'no message'
  [ "$(blocker_count "$home")" -eq 0 ] || fail "a blocker before the limit"
  assert_permit "fourth end" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "want one blocker: $(status_lines "$home")"
  status_lines "$home" | grep -q '^blocked \[key=contract-check\] \[at=[0-9]*\]: .*no message' \
    || fail "the blocker does not give the missing condition: $(status_lines "$home")"
  pass "each sequence of the design gives its decision"
}

test_count_and_blocker() {
  local home
  home=$(new_home)
  : > "$home/config/watch-fast-wake"
  for _ in 1 2 3; do assert_refuse "before the limit" "$home" 'no message'; done
  assert_permit "at the limit" "$home" uncovered
  assert_present "$home/state/.watch-doorbell" "the blocker rings no doorbell"
  assert_permit "after the limit" "$home" uncovered
  assert_permit "after the limit again" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "the blocker is not written one time only"
  inbox_record "$home" 'a new record'
  assert_refuse "after a new record" "$home" 'no message'
  lead_text "$home" 'read'
  send_question "$home"
  assert_permit "a valid message" "$home" question
  status_lines "$home" | tail -1 | grep -q '^resolved \[key=contract-check\]' \
    || fail "the blocker is not closed: $(status_lines "$home")"
  [ -z "$(open_blocker "$home")" ] || fail "the blocker is open"
  assert_permit "a valid message again" "$home" question
  [ "$(status_lines "$home" | grep -c '^resolved \[key=contract-check\]')" -eq 1 ] \
    || fail "the blocker is closed two times"
  status_add "$home" 'resolved [key=branch]: a'
  for _ in 1 2 3; do assert_refuse "the count starts again" "$home" 'not open'; done
  assert_permit "the limit again" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 2 ] || fail "want a new blocker"
  pass "three refusals give one blocker, and a record or a valid message starts the count again"
}

test_damaged_count() {
  local home count
  for count in 'x' '' '99 0' '3' '-1 0' '4 999999999999' '4 3'; do
    home=$(new_home)
    printf '%s\n' "$count" > "$home/state/$ID.contract-refusals"
    for _ in 1 2 3; do assert_refuse "damaged '$count'" "$home" 'no message'; done
    assert_permit "damaged '$count' gets the limit" "$home" uncovered
    [ "$(blocker_count "$home")" -eq 1 ] || fail "damaged '$count': want one blocker"
  done

  pass "a damaged count does not lock the worker and does not permit each end"
}

test_a_long_inbox_number_has_a_limit() {
  local home
  home=$(new_home)
  mkdir -p "$home/state/$ID.inbox/handled"
  : > "$home/state/$ID.inbox/handled/1798009244123.msg"
  for _ in 1 2 3; do assert_refuse "a long inbox number" "$home" 'no message'; done
  assert_permit "a long inbox number gets the limit" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "a long inbox number: want one blocker"
  pass "a long inbox number does not refuse each end"
}

test_a_count_that_is_a_pipe_does_not_wait() {
  local home
  home=$(new_home)
  mkfifo "$home/state/$ID.contract-refusals"
  OUTPUT=$(FM_HOME="$home" timeout 20 bash "$SCRIPT" "$ID" 2>&1)
  [ $? -eq 1 ] || fail "a count that is a pipe: the call waits or does not refuse: $OUTPUT"
  [ "$(cat "$home/state/$ID.contract-refusals")" = '1 0' ] || fail "the pipe is not replaced"
  pass "a count that is not a regular file is damaged, and the call does not wait"
}

test_a_count_that_cannot_be_read_or_written() {
  local home
  home=$(new_home)
  printf '3 0\n' > "$home/state/$ID.contract-refusals"
  chmod 000 "$home/state/$ID.contract-refusals"
  assert_refuse "an unreadable count" "$home" 'no message'
  [ "$(cat "$home/state/$ID.contract-refusals")" = '1 0' ] || fail "the count is not written again"

  home=$(new_home)
  mkdir "$home/state/$ID.contract-refusals"
  assert_permit "a count that cannot be written" "$home" uncovered
  assert_permit "a count that cannot be written, again" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "want one blocker: $(status_lines "$home")"
  [ -z "$(ls -A "$home/state/$ID.contract-refusals")" ] || fail "a file is in the folder"
  pass "a count that cannot be read is written again, and one that cannot be written permits the end"
}

test_read_only_writes_nothing() {
  local home before
  home=$(new_home)
  before=$(snapshot "$home")
  for _ in 1 2 3 4; do assert_refuse "read only" "$home" 'no message' --read-only; done
  [ "$before" = "$(snapshot "$home")" ] || fail "read only wrote a file"

  for _ in 1 2 3 4; do check "$home"; done
  send_result "$home"
  before=$(snapshot "$home")
  assert_permit "read only with a valid result" "$home" result --read-only
  [ "$before" = "$(snapshot "$home")" ] || fail "read only closed a blocker or set the count"

  home=$(new_home)
  printf '{' > "$home/data/$ID/contract.json"
  before=$(snapshot "$home")
  assert_refuse "read only without a readable contract" "$home" 'contract' --read-only
  [ "$before" = "$(snapshot "$home")" ] || fail "read only opened a blocker"
  pass "read only decides and writes nothing"
}

test_no_contract_or_no_setting() {
  local home before case_name
  for case_name in contract setting; do
    home=$(new_home)
    case "$case_name" in
      contract) rm "$home/data/$ID/contract.json" ;;
      setting) rm "$home/config/worker-contract" ;;
    esac
    before=$(snapshot "$home")
    for _ in 1 2 3 4 5; do assert_permit "no $case_name" "$home" off; done
    [ "$before" = "$(snapshot "$home")" ] || fail "no $case_name: a file changed"
  done
  pass "without a contract or the setting the end is permitted and nothing is written"
}

test_contract_that_is_not_readable() {
  local home case_name
  for case_name in broken form owner link; do
    home=$(new_home)
    case "$case_name" in
      broken) printf '{' > "$home/data/$ID/contract.json" ;;
      form) write_contract "$home" 1 document no-version ;;
      owner) sed -i.bak 's/"worker-a"/"other"/' "$home/data/$ID/contract.json" ;;
      link) rm "$home/data/$ID/contract.json"; ln -s absent "$home/data/$ID/contract.json" ;;
    esac
    assert_permit "$case_name" "$home" uncovered
    assert_contains "$OUTPUT" 'contract' "$case_name: the reason is visible"
    send_blocked "$home"
    assert_permit "$case_name after a blocked message" "$home" uncovered
    [ "$(blocker_count "$home")" -eq 1 ] || fail "$case_name: want one blocker: $(status_lines "$home")"
  done
  rm "$home/data/$ID/contract.json" "$home/data/$ID/messages"/*.json
  write_contract "$home" 1
  send_question "$home"
  assert_permit "a corrected contract" "$home" question
  [ -z "$(open_blocker "$home")" ] || fail "the blocker is not closed"
  pass "a contract that is not readable permits the end and opens one blocker"
}

test_worker_cannot_send_without_jq() {
  local home tools tool
  tools=$(mktemp -d "$TMP_ROOT/tools.XXXXXX")
  for tool in /usr/bin/* /bin/*; do
    [ "${tool##*/}" = jq ] || [ -e "$tools/${tool##*/}" ] || ln -s "$tool" "$tools/${tool##*/}"
  done
  home=$(new_home)
  PATH="$tools" assert_permit "no jq" "$home" uncovered
  assert_contains "$OUTPUT" 'jq' "the reason names jq"
  PATH="$tools" assert_permit "no jq again" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "want one blocker: $(status_lines "$home")"
  PATH="$tools" assert_refuse "no jq, read only" "$home" 'jq' --read-only
  pass "without jq the end is permitted and the lead gets one blocker"
}

test_worker_cannot_send_to_the_status_file() {
  local home
  home=$(new_home)
  : > "$home/other.status"
  ln -s "$home/other.status" "$home/state/$ID.status"
  assert_permit "a status link" "$home" uncovered
  assert_contains "$OUTPUT" 'status file' "the reason names the status file"
  [ ! -s "$home/other.status" ] || fail "a line went through the link"

  home=$(new_home)
  mkdir "$home/state/$ID.status"
  assert_permit "a status folder" "$home" uncovered

  home=$(new_home)
  : > "$home/state/$ID.status"
  chmod 200 "$home/state/$ID.status"
  assert_permit "a status file that is not readable" "$home" uncovered
  assert_permit "a status file that is not readable, again" "$home" uncovered
  chmod 600 "$home/state/$ID.status"
  [ "$(blocker_count "$home")" -eq 1 ] || fail "the lead sees no single line: $(status_lines "$home")"
  pass "a status file that the worker cannot use permits the end"
}

test_internal_error_permits_and_shows_itself() {
  local home code before
  code=$(mktemp -d "$TMP_ROOT/code.XXXXXX")
  cp -R "$ROOT/bin" "$code/bin"
  printf '\nfm_task_inbox_next_seq() { exit 7; }\n' >> "$code/bin/fm-task-inbox-lib.sh"
  home=$(new_home)
  SCRIPT="$code/bin/fm-contract-check.sh" assert_permit "an internal error" "$home" uncovered
  SCRIPT="$code/bin/fm-contract-check.sh" assert_permit "the error again" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "want one blocker: $(status_lines "$home")"
  assert_contains "$(status_lines "$home")" 'internal error' "the lead sees the error"
  before=$(snapshot "$home")
  SCRIPT="$code/bin/fm-contract-check.sh" assert_refuse "read only error" "$home" 'internal error' --read-only
  [ "$before" = "$(snapshot "$home")" ] || fail "read only wrote a file"
  send_result "$home"
  assert_permit "after the repair" "$home" result
  [ -z "$(open_blocker "$home")" ] || fail "the blocker is not closed"
  pass "an internal error permits the end and shows itself to the lead"
}

test_refusal_text() {
  local home long file
  home=$(new_home)
  assert_refuse "no message" "$home" 'no message'
  assert_contains "$OUTPUT" "contract: $home/data/$ID/contract.json" "the refusal gives the contract"
  assert_contains "$OUTPUT" "send: FM_HOME=$home $MESSAGE $ID <draft.json>" "the refusal gives the command"

  send_question "$home"
  long=$(printf 'n%.0s' {1..2000})
  file="$home/data/$ID/messages/branch.json"
  jq --arg name $'a\xe2\x80\xa8b\033'"$long" '. + {($name): 1}' "$file" > "$file.new"
  mv "$file.new" "$file"
  assert_refuse "a long and unusual field name" "$home" '\u2028'
  assert_not_contains "$OUTPUT" $'\xe2\x80\xa8' "a raw line separator is in the refusal"
  assert_not_contains "$OUTPUT" $'\033' "a raw control character is in the refusal"
  [ "${#OUTPUT}" -lt 1500 ] || fail "the refusal is too long: ${#OUTPUT}"
  pass "a refusal is short, printable, and sufficient to continue"
}

test_usage() {
  local output status home
  home=$(new_home)
  output=$(FM_HOME="$home" bash "$SCRIPT" '../x' 2>&1)
  status=$?
  [ "$status" -eq 2 ] || fail "a path as task id: status $status: $output"
  output=$(FM_HOME="$home" bash "$SCRIPT" --unknown "$ID" 2>&1)
  status=$?
  [ "$status" -eq 2 ] || fail "an unknown option: status $status: $output"
  output=$(bash "$SCRIPT" --help) || fail "help failed"
  assert_contains "$output" '--read-only' "the help states the interface"
  assert_not_contains "$output" 'shellcheck' "the help shows no lint directive"
  pass "a usage error exits 2, and the help states the interface"
}

test_left_out_keys_of_the_newest_worker_line() {
  local file
  file=$(mktemp "$TMP_ROOT/status.XXXXXX")
  printf '%s\n' 'done: ready' 'blocked [key=early-stop] [at=1]: a' 'blocked [key=contract-check]: b' > "$file"
  [ "$(last_crew_status_line "$file")" = 'blocked [key=contract-check]: b' ] \
    || fail "without the argument the result changed"
  [ "$(last_crew_status_line "$file" 'early-stop|contract-check')" = 'done: ready' ] \
    || fail "the keys are not left out"
  printf '%s\n' 'working: the note names [key=early-stop]' >> "$file"
  [ "$(last_crew_status_line "$file" 'early-stop|contract-check')" = 'working: the note names [key=early-stop]' ] \
    || fail "a note is read as a key"
  pass "the optional argument leaves out the lines of its keys only"
}

reviewer_home() {
  local home contract
  home=$(new_home document reviewer@v1)
  contract="$home/data/$ID/contract.json"
  jq '.examines = {task: "worker-b", head: null, work: "back-end"}' "$contract" > "$contract.next" \
    && mv "$contract.next" "$contract"
  printf '%s' "$home"
}

proven_home() {
  local home
  home=$(reviewer_home)
  FM_HOME="$home" bash "$ROOT/bin/fm-proof.sh" run "$ID" price-1 -- true >/dev/null 2>&1
  send "$home" '{type: "proof", summary: "The price was examined", of: "worker-b", head: null,
    verdict: "pass", success: {TEST_A: {state: "pass", proof: "price-1"}}, lesson: "none"}'
  printf '%s' "$home"
}

test_a_final_message_without_lesson_refuses_the_end() {
  local home
  home=$(new_home)
  send_result "$home"
  jq 'del(.lesson)' "$home/data/$ID/result.json" > "$home/result.json" \
    && cp "$home/result.json" "$home/data/$ID/result.json"
  assert_refuse "a result without lesson" "$home" 'message.lesson: is necessary, use '
  assert_contains "$OUTPUT" 'or an object with text and evidence' "the refusal does not say what to use"
  pass "the end is refused for a final message without lesson"
}

test_the_line_with_the_verdict_covers() {
  local home line
  home=$(proven_home)
  assert_contains "$(status_lines "$home")" ']: proof pass: The price was examined' "the line of the send"
  assert_permit "an accepted proof" "$home" proof
  assert_permit "an accepted proof, read only" "$home" proof --read-only
  line=$(status_lines "$home")
  printf '%s\n' "${line/proof pass: /}" > "$home/state/$ID.status"
  assert_refuse "a line without the verdict" "$home" 'newest line'
  pass "the end check expects the line with the verdict"
}

test_refused_evidence_refuses_three_ends() {
  local home
  home=$(proven_home)
  rm -r "$home/data/$ID/proof"
  assert_refuse "a deleted run" "$home" 'TEST_A: refused: run price-1: does not exist'
  assert_refuse "a deleted run, second end" "$home" 'does not exist'
  assert_refuse "a deleted run, third end" "$home" 'does not exist'
  [ "$(blocker_count "$home")" -eq 0 ] || fail "a blocker before the limit"
  assert_permit "a deleted run, fourth end" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "want one blocker: $(status_lines "$home")"
  pass "refused evidence refuses three ends, and then the lead has a blocker"
}

assert_did_not_run() {
  local home=$1 reason=$2
  assert_permit "a check that did not run" "$home" uncovered
  assert_contains "$OUTPUT" "$reason" "the reason"
  [ "$(blocker_count "$home")" -eq 1 ] || fail "want one blocker: $(status_lines "$home")"
  assert_refuse "a check that did not run, read only" "$home" "$reason" --read-only
}

test_evidence_check_that_did_not_run() {
  local home path=$PATH slow reason='the evidence check of your proof did not run'
  home=$(proven_home)
  PATH=$(fm_test_base_path_sans "$(dirname "$(command -v jq)"):/usr/bin:/bin" sha256sum shasum)
  assert_did_not_run "$home" "$reason: not run: sha256sum or shasum: is not installed"
  send_blocked "$home"
  assert_permit "a blocked message after it" "$home" blocked
  PATH=$path
  home=$(proven_home)
  slow=$(mktemp -d "$TMP_ROOT/slow.XXXXXX")
  printf '#!/bin/sh\nexec sleep 30\n' > "$slow/sha256sum"
  chmod +x "$slow/sha256sum"
  PATH="$slow:$PATH"
  export FM_PROOF_CHECK_SECONDS=1
  assert_did_not_run "$home" "$reason"
  unset FM_PROOF_CHECK_SECONDS
  PATH=$path
  assert_permit "the check runs again" "$home" proof
  [ -z "$(open_blocker "$home")" ] || fail "the blocker is not closed"
  pass "a check that did not run permits the first end with a blocker"
}

test_a_failed_jq_call_permits_no_wrong_proof() {
  local home dir count="$TMP_ROOT/jq-calls" path=$PATH mode at calls
  home=$(proven_home)
  mv "$home/data/$ID/proof" "$home/data/$ID/proof-gone"
  dir=$(fault_tool jq)
  for mode in --read-only ''; do
    at=1
    while :; do
      printf '0\n' > "$count"
      PATH="$dir:$path"
      FAULT_COUNT="$count" FAULT_AT=$at FAULT_STATUS=1 check "$home" ${mode:+"$mode"}
      PATH=$path
      read -r calls < "$count"
      [ "$calls" -ge "$at" ] || break
      case "$OUTPUT" in
        *'permit: proof'*) fail "a failed jq call $at permitted a proof without its run: $OUTPUT" ;;
      esac
      at=$((at + 1))
    done
    [ "$at" -gt 1 ] || fail "no jq call was made to fail"
  done
  pass "a failed jq call permits no wrong proof"
}

test_the_limit_of_the_check_is_from_1_to_20() {
  local home dir value want path=$PATH
  command -v timeout >/dev/null 2>&1 || { pass "no timeout tool, so the limit is not observed"; return 0; }
  dir=$(limit_tool)
  home=$(proven_home)
  for value in 7:7 0:20 40:20 abc:20; do
    want=${value#*:}
    value=${value%:*}
    : > "$home/limit"
    PATH="$dir:$path"
    LIMIT_LOG="$home/limit" FM_PROOF_CHECK_SECONDS=$value assert_permit "the limit $value" "$home" proof
    PATH=$path
    assert_equals "$want" "$(cat "$home/limit")" "the limit for $value"
  done
  pass "the limit of the check is from 1 to 20 seconds"
}

test_a_proof_without_examines_needs_no_tool() {
  local home path=$PATH
  home=$(new_home document reviewer@v1)
  send_proof "$home"
  PATH=$(fm_test_base_path_sans "$(dirname "$(command -v jq)"):/usr/bin:/bin" sha256sum shasum)
  assert_permit "a present proof without a sum tool" "$home" proof
  PATH=$path
  pass "a proof without examines behaves as before"
}

test_a_count_above_the_limit_is_damaged() {
  local home count
  for count in 5 6 7 8 9; do
    home=$(new_home)
    printf '%s 0\n' "$count" > "$home/state/$ID.contract-refusals"
    assert_refuse "a count of $count" "$home" 'no message'
    [ "$(cat "$home/state/$ID.contract-refusals")" = '1 0' ] || fail "a count of $count is not written again"
  done
  pass "a count from 5 to 9 with a correct inbox number is damaged"
}

test_a_repaired_status_link_refuses_again() {
  local home
  home=$(new_home)
  : > "$home/other.status"
  ln -s "$home/other.status" "$home/state/$ID.status"
  assert_permit "a status link" "$home" uncovered
  rm "$home/state/$ID.status"
  for _ in 1 2 3; do assert_refuse "after the repair" "$home" 'no message'; done
  assert_permit "the limit after the repair" "$home" uncovered
  [ "$(blocker_count "$home")" -eq 1 ] || fail "the lead sees no single line: $(status_lines "$home")"
  pass "a repaired status link gives the refusals and the blocker again"
}

test_a_data_folder_that_is_not_readable_shows_itself() {
  local home folder
  for folder in data "data/$ID"; do
    home=$(new_home)
    chmod 000 "$home/$folder"
    assert_permit "$folder is not readable" "$home" uncovered
    chmod 700 "$home/$folder"
    [ "$(blocker_count "$home")" -eq 1 ] || fail "$folder: the lead got no line: $(status_lines "$home")"
  done
  pass "a data folder that is not readable permits the end and tells the lead"
}

test_an_inbox_that_is_not_readable_covers_nothing() {
  local home
  home=$(new_home)
  send_question "$home"
  inbox_record "$home" 'an answer'
  chmod 000 "$home/state/$ID.inbox"
  assert_permit "an inbox that is not readable" "$home" uncovered
  chmod 700 "$home/state/$ID.inbox"
  [ "$(blocker_count "$home")" -eq 1 ] || fail "the lead got no line: $(status_lines "$home")"
  pass "an inbox that is not readable does not permit an old message"
}

check_end() {
  local home=$1
  shift
  OUTPUT=$(FM_HOME="$home" bash "$SCRIPT" "$ID" -- "$@" 2>&1)
  STATUS_CODE=$?
}

test_a_further_check_of_a_result() {
  local home code
  home=$(new_home)
  send_result "$home"
  for code in 0 1; do
    check_end "$home" sh -c "exit $code"
    [ "$STATUS_CODE:$OUTPUT" = '0:permit: result' ] || fail "a check with status $code: $STATUS_CODE: $OUTPUT"
  done
  check_end "$home" sh -c 'echo "no review" >&2; exit 2'
  [ "$STATUS_CODE" -eq 1 ] || fail "a refusing check: status $STATUS_CODE: $OUTPUT"
  assert_contains "$OUTPUT" 'a check at the end did not pass' "the refusal names no check"
  assert_contains "$OUTPUT" 'missing: no review' "the refusal gives no condition"

  home=$(new_home)
  send_result "$home"
  check_end "$home" sh -c 'printf "%0900d then open the skill, then end.\n" 0 >&2; exit 2'
  assert_contains "$OUTPUT" 'then open the skill, then end.' "a long refusal lost its instruction"

  home=$(new_home)
  send_question "$home"
  check_end "$home" sh -c 'exit 2'
  [ "$STATUS_CODE:$OUTPUT" = '0:permit: question' ] || fail "a question ran the check: $STATUS_CODE: $OUTPUT"
  pass "a further check refuses a result with the same count, and runs for a result only"
}

test_a_further_check_that_dies_covers_nothing() {
  local home how
  for how in 'kill -KILL $$' 'kill -TERM $$' 'kill -SEGV $$' 'exit 126' 'exit 127'; do
    home=$(new_home)
    send_result "$home"
    check_end "$home" sh -c "$how"
    [ "$STATUS_CODE" -eq 0 ] || fail "a check that ends with '$how': status $STATUS_CODE: $OUTPUT"
    assert_contains "$OUTPUT" 'permit: uncovered' "a check that ended with '$how' counts as covered"
    [ -n "$(open_blocker "$home")" ] || fail "no open blocker after a check that ended with '$how'"
  done
  pass "a further check that did not finish permits the end with a blocker"
}

fm_test_run \
  test_a_count_above_the_limit_is_damaged \
  test_a_repaired_status_link_refuses_again \
  test_a_data_folder_that_is_not_readable_shows_itself \
  test_an_inbox_that_is_not_readable_covers_nothing \
  test_a_further_check_of_a_result \
  test_a_final_message_without_lesson_refuses_the_end \
  test_a_further_check_that_dies_covers_nothing \
  test_result_and_proof \
  test_only_the_line_of_the_message_covers \
  test_a_covered_end_starts_the_count_again \
  test_a_blocker_that_is_not_written_is_tried_again \
  test_result_of_a_change_needs_a_clean_copy \
  test_question_and_blocker \
  test_waits \
  test_sequences \
  test_count_and_blocker \
  test_damaged_count \
  test_a_long_inbox_number_has_a_limit \
  test_a_count_that_is_a_pipe_does_not_wait \
  test_a_count_that_cannot_be_read_or_written \
  test_read_only_writes_nothing \
  test_no_contract_or_no_setting \
  test_contract_that_is_not_readable \
  test_worker_cannot_send_without_jq \
  test_worker_cannot_send_to_the_status_file \
  test_internal_error_permits_and_shows_itself \
  test_refusal_text \
  test_usage \
  test_left_out_keys_of_the_newest_worker_line \
  test_the_line_with_the_verdict_covers \
  test_refused_evidence_refuses_three_ends \
  test_evidence_check_that_did_not_run \
  test_a_failed_jq_call_permits_no_wrong_proof \
  test_the_limit_of_the_check_is_from_1_to_20 \
  test_a_proof_without_examines_needs_no_tool
