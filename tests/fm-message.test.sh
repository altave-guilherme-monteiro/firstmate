#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$ROOT/bin/fm-classify-lib.sh"

SCRIPT="$ROOT/bin/fm-message.sh"
TMP_ROOT=$(fm_test_tmproot fm-message-tests)
ID=worker-a
HEAD_X=0123456789abcdef0123456789abcdef01234567
unset FM_WATCH_FAST_WAKE
fm_git_identity

new_home() {
  local home
  home=$(mktemp -d "$TMP_ROOT/home.XXXXXX")
  mkdir -p "$home/state" "$home/data/$ID" "$home/config"
  write_contract "$home" pr back-end@v1
  fm_write_meta "$home/state/$ID.meta" kind=scout mode=direct-PR
  printf '%s' "$home"
}

write_contract() {
  local home=$1 delivery=$2 type=$3
  jq -n --arg worker "$ID" --arg delivery "$delivery" --arg type "$type" '{
    schema: "fm-contract.v1", version: 3, worker: $worker, type: $type,
    task: {goal: "g", source: "brief.md", not_this: "n"},
    success: {TEST_A: "a check"}, delivery: $delivery
  }' > "$home/data/$ID/contract.json"
}

ship_home() {
  local mode=$1 home
  home=$(new_home)
  fm_git_worktree "$home/project" "$home/copy" "fm/$ID"
  fm_write_meta "$home/state/$ID.meta" kind=ship "mode=$mode" \
    "worktree=$home/copy" "project=$home/project"
  printf '%s' "$home"
}

copy_head() { git -C "$1/copy" rev-parse HEAD; }

commit_in_copy() {
  git -C "$1/copy" commit -q --allow-empty -m "$2"
}

draft() {
  local file
  file=$(mktemp "$TMP_ROOT/draft.XXXXXX")
  jq -n "$@" > "$file"
  printf '%s' "$file"
}

question_draft() {
  draft --arg key "${1:-branch}" '{type: "question", summary: "Which branch?", key: $key,
    question: "Which one?", options: ["main", "release"], recommendation: "main", waits: "the build"}'
}

blocked_draft() {
  draft --arg key "${1:-access}" '{type: "blocked", summary: "Access is refused", key: $key,
    needs: "read access", tried: ["the read returns 403"]}'
}

wait_draft() {
  draft --arg key "${1:-test-run}" --arg on "${2:-session-job}" --arg until "${3:-2030-01-02T03:04Z}" \
    '{type: "wait", summary: "The test run continues", key: $key, on: $on, until: $until, clears: "the run ends"}'
}

result_draft() {
  draft --arg state "${1:-pass}" --arg head "${2:-$HEAD_X}" '{type: "result", summary: "PR https://example.com/pull/1",
    delivery: "https://example.com/pull/1", head: (if $head == "null" then null else $head end),
    success: {TEST_A: ({state: $state, proof: "p"} + (if $state == "fail" then {why: "w"} else {} end))},
    skills_used: [], open: []}'
}

proof_draft() {
  draft --arg head "$HEAD_X" '{type: "proof", summary: "One criterion fails", of: "worker-b", head: $head,
    verdict: "fail", success: {TEST_A: {state: "fail", proof: "p", why: "w"}}}'
}

send() {
  local home=$1 file=$2
  FM_HOME="$home" bash "$SCRIPT" "$ID" "$file" 2>&1
}

status_lines() {
  cat "$1/state/$ID.status" 2>/dev/null
}

snapshot() {
  (cd "$1" && find . -path ./project -prune -o -path ./copy -prune -o -type f -print0 \
    | LC_ALL=C sort -z | xargs -0 cksum)
}

assert_sent() {
  local home=$1 file=$2 verb_and_tags=$3 note=$4 output
  output=$(send "$home" "$file") || fail "refused: $output"
  printf '%s\n' "$output" | head -1 | grep -q '^sent: ' || fail "no sent line: $output"
  status_lines "$home" | tail -1 | grep -Eq "^$verb_and_tags \[at=[0-9]+\]: $note\$" \
    || fail "status line: $(status_lines "$home" | tail -1)"
}

assert_refused() {
  local label=$1 home=$2 file=$3 expected=$4 before after output status
  before=$(snapshot "$home")
  output=$(send "$home" "$file")
  status=$?
  after=$(snapshot "$home")
  [ "$status" -eq 1 ] || fail "$label: status $status, want 1: $output"
  printf '%s\n' "$output" | head -1 | grep -q '^refused: ' || fail "$label: first line: $output"
  assert_contains "$output" "$expected" "$label gives the field and the reason"
  assert_contains "$output" "correct: " "$label says how to correct"
  [ "$before" = "$after" ] || fail "$label changed a file"
}

assert_file_is_valid() {
  local home=$1 file=$2 output
  output=$(jq -n --slurpfile contract "$home/data/$ID/contract.json" --slurpfile message "$file" \
    -f "$ROOT/bin/fm-contract.jq" 2>&1) || fail "the file is not valid: $output"
}

assert_message() {
  local home=$1 file=$2 filter=$3
  assert_file_is_valid "$home" "$file"
  jq -e "$filter" "$file" >/dev/null || fail "file content: $(cat "$file")"
  [ "$(status_lines "$home" | wc -l)" -eq 1 ] || fail "want one status line: $(status_lines "$home")"
  [ "$(find "$home/data/$ID" -type f ! -name contract.json | wc -l)" -eq 1 ] || fail "want one message file"
}

test_each_type_gives_one_file_and_one_line() {
  local home
  home=$(new_home)
  mkdir -p "$home/state/$ID.inbox/handled"
  : > "$home/state/$ID.inbox/handled/002.msg"
  : > "$home/state/$ID.inbox/003.msg"
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_message "$home" "$home/data/$ID/messages/branch.json" \
    '.schema == "fm-message.v1" and .worker == "worker-a" and .contract == 3 and .seen == 2 and .at > 0'

  home=$(new_home)
  assert_sent "$home" "$(blocked_draft)" 'blocked \[key=access\]' 'Access is refused'
  assert_message "$home" "$home/data/$ID/messages/access.json" '.type == "blocked" and .seen == 0'

  home=$(new_home)
  assert_sent "$home" "$(wait_draft)" 'paused \[key=test-run\] \[wait=job\]' \
    'The test run continues until 2030-01-02T03:04Z'
  assert_message "$home" "$home/data/$ID/messages/test-run.json" '.type == "wait"'
  status_is_job_wait "$(status_lines "$home")" || fail "the line is not a job wait"
  [ "$(status_paused_until "$(status_lines "$home")")" = "$(fm_utc_iso_to_epoch 2030-01-02T03:04Z)" ] \
    || fail "the recheck time is not in the line"

  home=$(new_home)
  assert_sent "$home" "$(wait_draft ci external 2030-01-02T03:04:05Z)" 'paused \[key=ci\]' \
    'The test run continues until 2030-01-02T03:04:05Z'
  ! status_is_job_wait "$(status_lines "$home")" || fail "an external wait is not a job wait"

  home=$(new_home)
  assert_sent "$home" "$(result_draft)" 'done' 'PR https://example.com/pull/1'
  assert_message "$home" "$home/data/$ID/result.json" '.type == "result"'

  home=$(new_home)
  assert_sent "$home" "$(result_draft fail)" 'failed' 'PR https://example.com/pull/1'
  assert_message "$home" "$home/data/$ID/result.json" '.success.TEST_A.state == "fail"'

  home=$(new_home)
  write_contract "$home" document reviewer@v1
  assert_sent "$home" "$(proof_draft)" 'done' 'One criterion fails'
  assert_message "$home" "$home/data/$ID/result.json" '.type == "proof" and .worker == "worker-a"'
  pass "each of the five types gives one file and one correct status line"
}

test_status_line_uses_the_append_command() {
  local home
  home=$(new_home)
  : > "$home/config/fleet-ledger"
  : > "$home/config/watch-fast-wake"
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_present "$home/state/.watch-doorbell" "the watcher gets no doorbell"
  assert_present "$home/state/.$ID.fleet-ledger-offset" "the fleet ledger gets no record"
  pass "the status line has its fleet record and its notification"
}

test_invalid_draft_writes_nothing() {
  local home
  home=$(new_home)
  assert_refused "one option" "$home" "$(draft '{type: "question", summary: "s", key: "k",
    question: "q", options: ["a"], recommendation: "a", waits: "w"}')" 'message.options: needs two or more texts'
  printf '{' > "$TMP_ROOT/broken.json"
  assert_refused "broken JSON" "$home" "$TMP_ROOT/broken.json" 'draft: is not one JSON object'
  assert_refused "a list" "$home" "$(draft '[]')" 'draft: is not one JSON object'
  assert_refused "no draft file" "$home" "$TMP_ROOT/absent.json" 'draft: cannot be read'
  assert_refused "a field of the script" "$home" "$(draft '{type: "blocked", seen: 9}')" \
    'draft.seen: the script adds this field'
  assert_refused "a lead message" "$home" "$(draft '{type: "answer", key: "k", choice: "c"}')" \
    'draft.type: must be question, blocked, wait, result, or proof'
  assert_refused "a key of a script" "$home" "$(question_draft early-stop)" 'message.key: is a key of a script'
  assert_refused "a key with a path" "$home" "$(question_draft ../x)" 'message.key: must have 64 characters'
  assert_refused "a time that does not exist" "$home" "$(wait_draft w external 2030-02-30T00:00Z)" \
    'message.until: must be a UTC time'
  assert_refused "an empty record text" "$home" "$(draft '{type: "result", summary: "s", delivery: "d",
    head: "'"$HEAD_X"'", success: {TEST_A: {state: "pass", proof: "p"}}, skills_used: [], open: [], record: {a: ""}}')" \
    'message.record:'
  assert_refused "a proof of a worker" "$home" "$(proof_draft)" 'message.type: only a reviewer sends a proof'
  [ ! -e "$home/state/$ID.status" ] || fail "a refusal wrote a status line"
  pass "an invalid message writes no file and no status line"
}

test_unknown_task_writes_nothing() {
  local home output status
  home=$(new_home)
  rm "$home/state/$ID.meta"
  assert_refused "no task record" "$home" "$(blocked_draft)" 'task: this home has no record of the task'
  output=$(FM_HOME="$home" bash "$SCRIPT" '../x' "$(blocked_draft)" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || fail "a path as task id: status $status: $output"
  assert_contains "$output" 'task: ' "the refusal names the task"
  output=$(FM_HOME="$home" bash "$SCRIPT" "$ID" 2>&1)
  status=$?
  [ "$status" -eq 2 ] || fail "usage error: status $status: $output"
  output=$(bash "$SCRIPT" --help) || fail "help failed"
  assert_contains "$output" 'run the same command' "the help says what to do after a stop"
  assert_not_contains "$output" 'set -u' "the help shows no code"
  pass "an unknown task and a usage error write nothing"
}

test_refusal_lines_are_short_and_printable() {
  local home file output long
  home=$(new_home)
  long=$(printf 'n%.0s' {1..2000})
  file=$(draft --arg name $'a\u2028b\u001b'"$long" '{type: "blocked", summary: "s", key: "k",
    needs: "n", tried: ["t"]} + {($name): 1}')
  output=$(send "$home" "$file")
  [ $? -eq 1 ] || fail "an unknown field passed: $output"
  [ "$(printf '%s\n' "$output" | LC_ALL=C.UTF-8 awk '{ if (length($0) > n) n = length($0) } END { print n }')" -le 303 ] \
    || fail "a refusal line is too long"
  assert_not_contains "$output" $'\u2028' "a raw line separator is in the refusal"
  assert_not_contains "$output" $'\u001b' "a raw control character is in the refusal"
  assert_contains "$output" '\u2028' "the line separator is escaped"
  pass "a refusal line is short and has no unusual line character"
}

test_contract_that_is_not_readable() {
  local home case_name output
  for case_name in absent broken form owner; do
    home=$(new_home)
    case "$case_name" in
      absent) rm "$home/data/$ID/contract.json" ;;
      broken) printf '{' > "$home/data/$ID/contract.json" ;;
      form) write_contract "$home" pr no-version ;;
      owner) sed -i.bak 's/"worker-a"/"other"/' "$home/data/$ID/contract.json" ;;
    esac
    assert_refused "$case_name: question" "$home" "$(question_draft)" 'contract'
    output=$(send "$home" "$(question_draft)")
    assert_not_contains "$output" "$home" "$case_name: the refusal shows no path"
    assert_contains "$output" 'blocked' "$case_name: the refusal names the message that passes"
    assert_contains "$(send "$home" "$(draft '{type: "blocked", summary: "s", key: "k"}')")" \
      'correct: correct the draft' "$case_name: an incorrect blocked draft must be corrected"
    assert_sent "$home" "$(blocked_draft)" 'blocked \[key=access\]' 'Access is refused'
    jq -e '.contract == 1' "$home/data/$ID/messages/access.json" >/dev/null \
      || fail "$case_name: the version is not 1"
  done
  pass "without a readable contract only a blocked message is sent"
}

test_used_keys() {
  local home verb_line
  for verb_line in 'resolved [key=branch]: use main' 'captain-held [key=branch]: moved' \
    'done: ready' 'failed: not ready'; do
    home=$(new_home)
    assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
    printf '%s\n' "$verb_line" >> "$home/state/$ID.status"
    assert_refused "after '$verb_line'" "$home" "$(question_draft)" 'message.key: is closed'
    assert_refused "blocked after '$verb_line'" "$home" "$(blocked_draft branch)" 'message.key: is closed'
    assert_sent "$home" "$(wait_draft branch)" 'paused \[key=branch\] \[wait=job\]' \
      'The test run continues until 2030-01-02T03:04Z'
  done
  home=$(new_home)
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  [ "$(status_lines "$home" | wc -l)" -eq 2 ] || fail "an open question writes no new line"
  assert_refused "a wait on an open question" "$home" "$(wait_draft branch)" \
    'message.key: is the key of an open question or blocker'
  assert_sent "$home" "$(wait_draft)" 'paused \[key=test-run\] \[wait=job\]' \
    'The test run continues until 2030-01-02T03:04Z'
  assert_sent "$home" "$(wait_draft)" 'paused \[key=test-run\] \[wait=job\]' \
    'The test run continues until 2030-01-02T03:04Z'
  pass "a closed key is refused for a question and a blocker, and a wait can use a key again"
}

test_question_after_transfer_and_answer() {
  local home
  home=$(new_home)
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  printf '%s\n' 'captain-held [key=branch]: moved to the user' 'resolved [key=branch]: use main' \
    >> "$home/state/$ID.status"
  assert_refused "the same key" "$home" "$(question_draft)" 'message.key: is closed'
  [ -z "$(status_open_decisions "$home/state/$ID.status")" ] || fail "a question is open"
  assert_sent "$home" "$(question_draft branch-2)" 'needs-decision \[key=branch-2\]' 'Which branch\?'
  status_open_decisions "$home/state/$ID.status" | grep -q $'^branch-2\tneeds-decision\t' \
    || fail "the lead has no open question"
  pass "after a transfer and an answer, only a new key gives the lead an open question"
}

test_same_command_after_a_stop_between_the_writes() {
  local home file
  home=$(new_home)
  file=$(question_draft)
  assert_sent "$home" "$file" 'needs-decision \[key=branch\]' 'Which branch\?'
  : > "$home/state/$ID.status"
  assert_sent "$home" "$file" 'needs-decision \[key=branch\]' 'Which branch\?'
  home=$(new_home)
  file=$(result_draft)
  mkdir "$home/state/$ID.status"
  send "$home" "$file" > "$TMP_ROOT/stop.out" && fail "the send passed without a status line"
  head -1 "$TMP_ROOT/stop.out" | grep -q '^failed: ' || fail "no failed line: $(cat "$TMP_ROOT/stop.out")"
  assert_present "$home/data/$ID/result.json" "the file is written first"
  rmdir "$home/state/$ID.status"
  assert_sent "$home" "$file" 'done' 'PR https://example.com/pull/1'
  pass "the same command is safe after a stop between the two writes"
}

test_done_needs_the_present_check() {
  local home
  home=$(ship_home direct-PR)
  commit_in_copy "$home" work
  assert_refused "a commit that is not pushed" "$home" "$(result_draft pass "$(copy_head "$home")")" \
    'is unreachable outside the worker copy'
  git -C "$home/copy" push -q origin "fm/$ID"
  assert_refused "a commit that is not the copy commit" "$home" "$(result_draft)" \
    'message.head: is not the commit of the copy'
  assert_sent "$home" "$(result_draft pass "$(copy_head "$home")")" 'done' 'PR https://example.com/pull/1'
  pass "a done line needs the present check of a ready report"
}

test_local_only_records_one_commit() {
  local home first second
  home=$(ship_home local-only)
  commit_in_copy "$home" work
  first=$(copy_head "$home")
  assert_sent "$home" "$(result_draft fail "$first")" 'failed' 'PR https://example.com/pull/1'
  assert_no_grep 'local_done_head=' "$home/state/$ID.meta" "a failure recorded a commit"
  assert_sent "$home" "$(result_draft pass "$first")" 'done' 'PR https://example.com/pull/1'
  assert_grep "local_done_head=$first" "$home/state/$ID.meta" "the commit is not recorded"
  commit_in_copy "$home" more
  second=$(copy_head "$home")
  assert_refused "a new commit" "$home" "$(result_draft pass "$second")" 'differs from the recorded head'
  assert_contains "$(send "$home" "$(result_draft pass "$second")")" 'correct: send a blocked message' \
    "the refusal tells the worker to send blocked"
  assert_refused "the recorded commit with a new copy commit" "$home" "$(result_draft pass "$first")" \
    'message.head: is not the commit of the copy'
  assert_sent "$home" "$(blocked_draft)" 'blocked \[key=access\]' 'Access is refused'
  pass "a passing local-only result for a different commit is refused, and blocked is accepted"
}

fm_test_run \
  test_each_type_gives_one_file_and_one_line \
  test_status_line_uses_the_append_command \
  test_invalid_draft_writes_nothing \
  test_unknown_task_writes_nothing \
  test_refusal_lines_are_short_and_printable \
  test_contract_that_is_not_readable \
  test_used_keys \
  test_question_after_transfer_and_answer \
  test_same_command_after_a_stop_between_the_writes \
  test_done_needs_the_present_check \
  test_local_only_records_one_commit
