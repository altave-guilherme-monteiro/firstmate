#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-classify-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-task-inbox-lib.sh"
# shellcheck source=tests/fixtures/fm-evidence-tools.sh
. "$ROOT/tests/fixtures/fm-evidence-tools.sh"

SCRIPT="$ROOT/bin/fm-message.sh"
CHECK="$ROOT/bin/fm-contract-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-message-tests)
ID=worker-a
HEAD_X=0123456789abcdef0123456789abcdef01234567
unset FM_WATCH_FAST_WAKE
fm_git_identity

FAKEBIN=$(fm_fakebin "$TMP_ROOT/fake-backend")
cat > "$FAKEBIN/tmux" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_FAKE_TMUX_LOG"
case "${1:-}" in
  display-message)
    case "$*" in *cursor_y*) printf '1\n' ;; *) printf 'fakepane\n' ;; esac ;;
  capture-pane) printf '\n\n\n' ;;
  list-windows) printf 'fm-worker-a\n' ;;
esac
exit 0
SH
chmod +x "$FAKEBIN/tmux"
PATH="$FAKEBIN:$PATH"
FM_FAKE_TMUX_LOG="$TMP_ROOT/tmux.log"
TMUX_TMPDIR="$TMP_ROOT"
export PATH FM_FAKE_TMUX_LOG TMUX_TMPDIR
unset TMUX TMUX_PANE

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
    skills_used: [], open: [], lesson: "none"}'
}

proof_draft() {
  draft --arg head "$HEAD_X" '{type: "proof", summary: "One criterion fails", of: "worker-b", head: $head,
    verdict: "fail", success: {TEST_A: {state: "fail", proof: "p", why: "w"}}, lesson: "none"}'
}

with_lesson() {
  draft --argjson lesson "$2" --slurpfile base "$1" '$base[0] + {lesson: $lesson}'
}

document_home() {
  local home
  home=$(new_home)
  write_contract "$home" document back-end@v1
  printf '%s' "$home"
}

report_draft() {
  result_draft "${1:-pass}" null
}

with_summary() {
  draft --arg summary "$2" --slurpfile base "$1" '$base[0] + {summary: $summary}'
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
    | LC_ALL=C sort -z | xargs -0 cksum 2>/dev/null)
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

  home=$(document_home)
  assert_sent "$home" "$(report_draft)" 'done' 'PR https://example.com/pull/1'
  assert_message "$home" "$home/data/$ID/result.json" '.type == "result"'

  home=$(document_home)
  assert_sent "$home" "$(report_draft fail)" 'failed' 'PR https://example.com/pull/1'
  assert_message "$home" "$home/data/$ID/result.json" '.success.TEST_A.state == "fail"'

  home=$(new_home)
  write_contract "$home" document reviewer@v1
  assert_sent "$home" "$(proof_draft)" 'done' 'One criterion fails'
  assert_message "$home" "$home/data/$ID/result.json" '.type == "proof" and .worker == "worker-a"'
  pass "each of the five types gives one file and one correct status line"
}

test_a_final_message_needs_a_lesson() {
  local home lesson
  home=$(document_home)
  assert_refused "a result without lesson" "$home" \
    "$(draft --slurpfile base "$(report_draft)" '$base[0] | del(.lesson)')" 'message.lesson: is necessary, use "none" or an object with text and evidence'
  assert_refused "a lesson without evidence" "$home" \
    "$(with_lesson "$(report_draft)" '{"text": "The registry is slow"}')" 'message.lesson.evidence: is necessary'
  lesson='{"text": "The install step needs a login", "evidence": "logs/build.log"}'
  assert_refused "evidence that does not exist" "$home" "$(with_lesson "$(report_draft)" "$lesson")" \
    'message.lesson.evidence: the path is not a file in the data folder of the task'
  mkdir "$home/data/$ID/logs"
  local path
  : > "$home/outside.log"
  ln -s "$home/outside.log" "$home/data/$ID/outside.log"
  ln -s "$home" "$home/data/$ID/up"
  for path in . logs/ outside.log up/outside.log; do
    assert_refused "evidence that is no file of the task: $path" "$home" \
      "$(with_lesson "$(report_draft)" "$(jq -cn --arg path "$path" '{text: "a", evidence: $path}')")" \
      'message.lesson.evidence: the path is not a file in the data folder of the task'
  done
  : > "$home/data/$ID/logs/build.log"
  ln -s logs/build.log "$home/data/$ID/inside.log"
  assert_sent "$home" "$(with_lesson "$(report_draft)" '{"text": "a", "evidence": "inside.log"}')" \
    'done' 'PR https://example.com/pull/1'
  home=$(document_home)
  mkdir "$home/data/$ID/logs"
  : > "$home/data/$ID/logs/build.log"
  assert_sent "$home" "$(with_lesson "$(report_draft)" "$lesson")" 'done' 'PR https://example.com/pull/1'
  assert_file_is_valid "$home" "$home/data/$ID/result.json"
  jq -e '.lesson.evidence == "logs/build.log"' "$home/data/$ID/result.json" >/dev/null || fail "the lesson is not recorded"

  home=$(new_home)
  write_contract "$home" document reviewer@v1
  assert_refused "a proof with absent evidence" "$home" "$(with_lesson "$(proof_draft)" "$lesson")" \
    'message.lesson.evidence: the path is not a file in the data folder of the task'
  assert_sent "$home" "$(with_lesson "$(proof_draft)" '{"text": "a", "evidence": "https://example.com/runs/2"}')" \
    'done' 'One criterion fails'
  pass "a final message needs a lesson, and its evidence path must exist"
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

test_status_line_rings_without_the_fleet_ledger() {
  local home
  home=$(new_home)
  : > "$home/config/watch-fast-wake"
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_present "$home/state/.watch-doorbell" "the watcher gets no doorbell"
  pass "the status line has its notification without the fleet ledger"
}

test_summary_cannot_change_the_reading() {
  local home summary
  home=$(document_home)
  assert_refused "a job tag in an external wait" "$home" \
    "$(with_summary "$(wait_draft ci external)" '[wait=job] CI')" 'message.summary: '
  assert_refused "a second time in a wait" "$home" \
    "$(with_summary "$(wait_draft ci external 2030-01-01T00:00:00Z)" 'CI until 2099-01-01T00:00Z ok')" \
    'message.summary: '
  for summary in '[key=x] report' '[key=a b] report'; do
    assert_refused "a key in a result: $summary" "$home" "$(with_summary "$(report_draft)" "$summary")" \
      'message.summary: '
    assert_refused "a key in a failed result: $summary" "$home" \
      "$(with_summary "$(report_draft fail)" "$summary")" 'message.summary: '
  done
  assert_sent "$home" "$(with_summary "$(blocked_draft)" '[key=x] refused')" 'blocked \[key=access\]' \
    '\[key=x\] refused'
  pass "a summary that the present readers read as a tag or a time is refused"
}

test_unsafe_target_writes_nothing() {
  local home
  home=$(new_home)
  mkdir -p "$home/other" "$home/data/$ID/messages"
  ln -s "$home/other" "$home/data/$ID/messages/branch.json"
  assert_refused "a message link to a folder" "$home" "$(question_draft)" 'is a folder'

  home=$(document_home)
  mkdir "$home/data/$ID/result.json"
  assert_refused "a result folder" "$home" "$(report_draft)" 'is a folder'

  home=$(new_home)
  mkdir "$home/other"
  ln -s "$home/other" "$home/data/$ID/messages"
  assert_refused "a link at the messages folder" "$home" "$(question_draft)" 'is a link'

  home=$(new_home)
  printf '%s\n' 'needs-decision [key=branch]: q' 'resolved [key=branch]: a' > "$home/other.status"
  ln -s "$home/other.status" "$home/state/$ID.status"
  assert_refused "a link at the status file" "$home" "$(question_draft)" 'is a link'

  home=$(new_home)
  mkdir "$home/state/$ID.status"
  assert_refused "a status folder" "$home" "$(question_draft)" 'is not a readable file'

  home=$(new_home)
  printf '%s\n' 'needs-decision [key=branch]: q' 'resolved [key=branch]: a' > "$home/state/$ID.status"
  chmod 200 "$home/state/$ID.status"
  assert_refused "a status file that is not readable" "$home" "$(question_draft)" 'is not a readable file'
  chmod 600 "$home/state/$ID.status"
  [ "$(status_lines "$home" | wc -l)" -eq 2 ] || fail "a line was added to an unreadable status file"
  pass "an unsafe target is refused before the first write"
}

test_failed_write_shows_the_result_first() {
  local home output status
  home=$(new_home)
  chmod 500 "$home/data/$ID"
  output=$(send "$home" "$(question_draft)")
  status=$?
  chmod 700 "$home/data/$ID"
  [ "$status" -eq 1 ] || fail "status $status: $output"
  printf '%s\n' "$output" | head -1 | grep -q '^failed: the message file is not written' \
    || fail "first line: $output"
  assert_not_contains "$output" "$home" "the failure shows a path"
  [ ! -e "$home/state/$ID.status" ] || fail "a status line was written"
  pass "a failed message write shows the result on the first line"
}

test_staging_file_is_removed() {
  local home fake step output
  for step in 'exit 1' 'kill -TERM "$PPID"; exit 1'; do
    home=$(new_home)
    fake=$(mktemp -d "$TMP_ROOT/fake.XXXXXX")
    printf '#!/usr/bin/env bash\n%s\n' "$step" > "$fake/perl"
    chmod +x "$fake/perl"
    output=$(PATH="$fake:$PATH" send "$home" "$(question_draft)") && fail "$step: sent: $output"
    [ -d "$home/data/$ID/messages" ] || fail "$step: the send stopped before the write: $output"
    [ -z "$(find "$home/data/$ID" -name '.staging.*')" ] || fail "$step: a staging file stays"
  done
  pass "a failed rename and a stop signal leave no staging file"
}

test_head_is_the_commit_of_the_copy() {
  local home first
  home=$(ship_home no-mistakes)
  commit_in_copy "$home" work
  assert_refused "a failing result with a different commit" "$home" "$(result_draft fail)" \
    'message.head: is not the commit of the copy'
  first=$(copy_head "$home")
  assert_sent "$home" "$(result_draft fail "$first")" 'failed' 'PR https://example.com/pull/1'

  home=$(ship_home no-mistakes)
  fm_write_meta "$home/state/$ID.meta" kind=ship mode=no-mistakes
  assert_refused "no copy in the record" "$home" \
    "$(result_draft pass "$(git -C "$ROOT" rev-parse HEAD)")" 'the commit of the copy is not readable'
  fm_write_meta "$home/state/$ID.meta" kind=ship mode=no-mistakes "worktree=$home/absent"
  assert_refused "a copy that is absent" "$home" "$(result_draft fail)" 'the commit of the copy is not readable'
  pass "each result of a change names the commit of its copy"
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
  assert_refused "a message name that does not exist" "$home" "$(draft '{type: "order", key: "k"}')" \
    'draft.type: must be question, blocked, wait, result, proof, answer, change, fix-list, or stop'
  assert_refused "a key of a script" "$home" "$(question_draft early-stop)" 'message.key: is a key of a script'
  assert_refused "a key with a path" "$home" "$(question_draft ../x)" 'message.key: must have 64 characters'
  assert_refused "a time that does not exist" "$home" "$(wait_draft w external 2030-02-30T00:00Z)" \
    'message.until: must be a UTC time'
  assert_refused "an empty record text" "$home" "$(draft '{type: "result", summary: "s", delivery: "d",
    head: "'"$HEAD_X"'", success: {TEST_A: {state: "pass", proof: "p"}}, skills_used: [], open: [], record: {a: ""}, lesson: "none"}')" \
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
  assert_contains "$output" 'task: ../x is not a task identifier' "the refusal names the reason"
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
  file=$(draft --arg name $'a\xe2\x80\xa8b\033'"$long" '{type: "blocked", summary: "s", key: "k",
    needs: "n", tried: ["t"]} + {($name): 1}')
  output=$(send "$home" "$file")
  [ $? -eq 1 ] || fail "an unknown field passed: $output"
  [ "$(printf '%s\n' "$output" | LC_ALL=C.UTF-8 awk '{ if (length($0) > n) n = length($0) } END { print n }')" -le 303 ] \
    || fail "a refusal line is too long"
  assert_not_contains "$output" $'\xe2\x80\xa8' "a raw line separator is in the refusal"
  assert_not_contains "$output" $'\033' "a raw control character is in the refusal"
  assert_contains "$output" '\u2028' "the line separator is escaped"
  pass "a refusal line is short and has no unusual line character"
}

test_refusal_lines_escape_direction_characters() {
  local home file output name label code
  local marks=$'\u061c\u200e\u200f\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069'
  home=$(new_home)
  name="n$marks"
  for label in field criterion task; do
    case "$label" in
      field)
        file=$(draft --arg name "$name" '{type: "blocked", summary: "s", key: "k",
          needs: "n", tried: ["t"]} + {($name): 1}')
        output=$(send "$home" "$file")
        ;;
      criterion)
        file=$(draft --arg name "$name" '{type: "result", summary: "s", delivery: "report.md", head: null,
          success: ({TEST_A: {state: "pass", proof: "p"}} + {($name): {state: "pass", proof: "p"}}),
          skills_used: [], open: [], lesson: "none"}')
        output=$(send "$home" "$file")
        ;;
      task)
        output=$(FM_HOME="$home" bash "$SCRIPT" "$name/b" "$file" 2>&1)
        ;;
    esac
    [ $? -eq 1 ] || fail "$label: the draft passed: $output"
    for code in 061c 200e 200f 202a 202b 202c 202d 202e 2066 2067 2068 2069; do
      assert_contains "$output" "\\u$code" "$label: U+$code is not escaped"
      assert_not_contains "$output" "$(printf '%b' "\\u$code")" "$label: a raw U+$code is in the refusal"
    done
  done
  pass "a refusal line escapes each direction character"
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
  home=$(document_home)
  file=$(report_draft)
  : > "$home/state/$ID.status"
  chmod 400 "$home/state/$ID.status"
  send "$home" "$file" > "$TMP_ROOT/stop.out" && fail "the send passed without a status line"
  head -1 "$TMP_ROOT/stop.out" | grep -q '^failed: ' || fail "no failed line: $(cat "$TMP_ROOT/stop.out")"
  assert_present "$home/data/$ID/result.json" "the file is written first"
  chmod 600 "$home/state/$ID.status"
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
  assert_contains "$(send "$home" "$(result_draft pass "$first")")" 'correct: send a blocked message' \
    "the old commit gets the advice to send blocked"
  assert_sent "$home" "$(blocked_draft)" 'blocked \[key=access\]' 'Access is refused'
  pass "a passing local-only result for a different commit is refused, and blocked is accepted"
}

test_only_a_passing_result_gets_the_blocked_advice() {
  local home
  home=$(ship_home local-only)
  commit_in_copy "$home" work
  assert_sent "$home" "$(result_draft pass "$(copy_head "$home")")" 'done' 'PR https://example.com/pull/1'
  commit_in_copy "$home" more
  assert_contains "$(send "$home" "$(result_draft fail)")" 'correct: set head to the commit of your copy' \
    "a failing result gets the advice to correct head"
  pass "only a passing result gets the advice to send a blocked message"
}

test_status_file_without_a_last_line_break() {
  local home
  home=$(new_home)
  printf 'working: old line' > "$home/state/$ID.status"
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  [ "$(status_lines "$home" | head -1)" = 'working: old line' ] || fail "the new line joined: $(status_lines "$home")"
  home=$(lead_home)
  printf 'needs-decision [key=branch]: q' > "$home/state/$ID.status"
  assert_lead_sent "$home" "$(answer_draft)" 001
  [ -z "$(status_open_decisions "$home/state/$ID.status")" ] || fail "the question is open: $(status_lines "$home")"
  pass "a status file without a last line break keeps its lines apart"
}

lead_home() {
  local home
  home=${1:-$(document_home)}
  : > "$home/config/worker-contract"
  printf 'window=fake:fm-%s\n' "$ID" >> "$home/state/$ID.meta"
  printf '%s' "$home"
}

answer_draft() {
  draft --arg key "${1:-branch}" --arg choice "${2:-main}" '{type: "answer", key: $key, choice: $choice}'
}

fix_draft() {
  draft --arg criterion "${1:-TEST_A}" '{type: "fix-list", failures: [{criterion: $criterion, see: "run the test"}]}'
}

stop_draft() {
  draft --arg reason "${1:-A different change does this}" '{type: "stop", reason: $reason}'
}

change_draft() {
  local home=$1 filter=${2:-'.task.goal = "a new goal" | .success.TEST_B = "a second check"'}
  draft --slurpfile contract "$home/data/$ID/contract.json" \
    "{type: \"change\", reason: \"the goal moved\", new_contract: (\$contract[0] | $filter)}"
}

record_count() {
  find "$1/state/$ID.inbox" -name '*.msg' 2>/dev/null | wc -l
}

confirm_records() {
  mv "$1/state/$ID.inbox"/*.msg "$1/state/$ID.inbox/handled/"
}

record_file() {
  local record="$1/state/$ID.inbox/$2.msg" file
  [ -f "$record" ] || record="$1/state/$ID.inbox/handled/$2.msg"
  file=$(mktemp "$TMP_ROOT/record.XXXXXX")
  fm_task_inbox_body "$record" > "$file" || fail "no inbox record $2"
  printf '%s' "$file"
}

assert_record() {
  local home=$1 number=$2 filter=$3 file
  file=$(record_file "$home" "$number")
  assert_file_is_valid "$home" "$file"
  jq -e "$filter" "$file" >/dev/null || fail "record content: $(cat "$file")"
}

assert_lead_sent() {
  local home=$1 file=$2 number=$3 output
  output=$(send "$home" "$file") || fail "not sent: $output"
  printf '%s\n' "$output" | head -1 | grep -q "^sent: inbox record $number" || fail "no sent line: $output"
}

assert_end() {
  local label=$1 home=$2 want=$3 output status=0
  output=$(FM_HOME="$home" bash "$CHECK" "$ID" 2>&1) || status=$?
  [ "$status" -eq "$want" ] || fail "$label: the end check gives $status, want $want: $output"
}

normal_text() {
  FM_HOME="$1" bash "$ROOT/bin/fm-send.sh" "$ID" "$2" >/dev/null 2>&1 || fail "the text is not sent"
}

test_answer_closes_its_question() {
  local home file
  home=$(lead_home)
  : > "$FM_FAKE_TMUX_LOG"
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_end "an open question" "$home" 0
  file=$(answer_draft)
  assert_lead_sent "$home" "$file" 001
  [ "$(command -v tmux)" = "$FAKEBIN/tmux" ] && [ -s "$FM_FAKE_TMUX_LOG" ] || fail "the notification did not use the false backend"
  assert_record "$home" 001 '. == {schema: "fm-message.v1", type: "answer", worker: "worker-a", contract: 3, key: "branch", choice: "main"}'
  [ -z "$(status_open_decisions "$home/state/$ID.status")" ] || fail "the question is open"
  [ "$(grep -c '^resolved \[key=branch\]' "$home/state/$ID.status")" -eq 1 ] || fail "want one resolved line"
  assert_end "after the answer" "$home" 1
  assert_lead_sent "$home" "$file" 001
  [ "$(record_count "$home")" -eq 1 ] || fail "the same command made a second record"
  assert_refused "a different answer after the close" "$home" "$(answer_draft branch release)" 'message.key: is not open'
  pass "an answer closes its question and is recorded one time"
}

test_answer_needs_an_open_question() {
  local home line
  home=$(lead_home)
  assert_refused "no question" "$home" "$(answer_draft)" 'message.key: is not open'
  printf '%s\n' 'paused [key=test-run]: a wait' 'blocked [key=contract-check]: no message' >> "$home/state/$ID.status"
  assert_refused "a wait" "$home" "$(answer_draft test-run)" 'message.key: is not open'
  assert_refused "a key of a script" "$home" "$(answer_draft contract-check)" 'message.key: is a key of a script'
  for line in 'captain-held [key=branch]: moved' 'done: ready'; do
    home=$(lead_home)
    assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
    printf '%s\n' "$line" >> "$home/state/$ID.status"
    assert_refused "after '$line'" "$home" "$(answer_draft)" 'message.key: is not open'
  done
  home=$(lead_home)
  assert_sent "$home" "$(blocked_draft)" 'blocked \[key=access\]' 'Access is refused'
  assert_lead_sent "$home" "$(answer_draft access 'access is given')" 001
  [ -z "$(status_open_decisions "$home/state/$ID.status")" ] || fail "the blocker is open"
  pass "an answer is accepted only for an open question or blocker"
}

test_lead_message_that_is_not_valid_writes_nothing() {
  local home output status
  home=$(lead_home)
  assert_refused "an unknown criterion" "$home" "$(fix_draft TEST_Z)" 'is not a criterion of the contract'
  assert_refused "no failure" "$home" "$(draft '{type: "fix-list", failures: []}')" 'message.failures: needs one or more'
  assert_refused "an empty reason" "$home" "$(draft '{type: "stop", reason: ""}')" 'message.reason: must be a text'
  assert_refused "a summary" "$home" "$(draft '{type: "stop", reason: "r", summary: "s"}')" '"summary": is not a field'
  assert_refused "a version" "$home" "$(draft '{type: "stop", reason: "r", contract: 3}')" \
    'draft.contract: the script adds this field'
  output=$(FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" bash "$SCRIPT" "$ID" "$(stop_draft)" 2>&1)
  status=$?
  [ "$status" -eq 1 ] || fail "a lead message without FM_HOME: status $status: $output"
  assert_contains "$output" 'FM_HOME: a lead message needs it' "a lead message needs an explicit home"
  : > "$home/other.status"
  ln -sf "$home/other.status" "$home/state/$ID.status"
  assert_refused "a stop with a link at the status file" "$home" "$(stop_draft)" 'status file: is a link'
  rm "$home/state/$ID.status" "$home/data/$ID/contract.json"
  output=$(send "$home" "$(stop_draft)") && fail "sent without a contract: $output"
  assert_contains "$output" 'correct: correct the contract file' "the lead gets the advice for the contract"
  [ "$(record_count "$home")" -eq 0 ] || fail "a refusal wrote a record"
  pass "a lead message that is not valid writes nothing"
}

test_fix_list_makes_the_old_result_insufficient() {
  local home file
  home=$(lead_home)
  assert_sent "$home" "$(report_draft)" 'done' 'PR https://example.com/pull/1'
  assert_end "a result" "$home" 0
  file=$(fix_draft)
  assert_lead_sent "$home" "$file" 001
  assert_record "$home" 001 '.type == "fix-list" and .contract == 3 and .failures[0].criterion == "TEST_A"'
  assert_end "result, fix list, end" "$home" 1
  assert_lead_sent "$home" "$file" 001
  [ "$(record_count "$home")" -eq 1 ] || fail "the same command made a second record"
  confirm_records "$home"
  assert_sent "$home" "$(report_draft)" 'done' 'PR https://example.com/pull/1'
  assert_end "a new result" "$home" 0
  assert_lead_sent "$home" "$file" 002
  assert_end "the same fix list after a new result" "$home" 1
  pass "a fix list makes the old result insufficient, also a second time"
}

test_design_sequences() {
  local home
  home=$(lead_home)
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  normal_text "$home" 'continue with main'
  confirm_records "$home"
  assert_sent "$home" "$(report_draft)" 'done' 'PR https://example.com/pull/1'
  assert_lead_sent "$home" "$(fix_draft)" 002
  assert_end "question, text, result, fix list, end" "$home" 1

  home=$(lead_home)
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_lead_sent "$home" "$(stop_draft)" 001
  assert_record "$home" 001 '.type == "stop" and .reason == "A different change does this"'
  assert_end "question, stop, end" "$home" 1

  home=$(lead_home)
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_lead_sent "$home" "$(change_draft "$home")" 001
  assert_end "question, change, end" "$home" 1
  confirm_records "$home"
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  assert_end "question, change, the same question again, end" "$home" 0
  pass "the sequences of the design with a fix list, a stop, and a change hold"
}

test_change_keeps_the_old_contract() {
  local home file old
  home=$(lead_home)
  old=$(cat "$home/data/$ID/contract.json")
  file=$(change_draft "$home" '.task.goal = "a new goal" | .priority = "high" | del(.success.TEST_A) | .success.TEST_B = "b"')
  assert_lead_sent "$home" "$file" 001
  [ "$(cat "$home/data/$ID/contract.v3.json")" = "$old" ] || fail "the old contract is not kept"
  jq -e '.version == 4 and .task.goal == "a new goal" and .success == {TEST_B: "b"}' \
    "$home/data/$ID/contract.json" >/dev/null || fail "new contract: $(cat "$home/data/$ID/contract.json")"
  assert_record "$home" 001 '.contract == 4 and (.changed | sort) == ["priority", "success", "task"] and .reason == "the goal moved"'
  assert_lead_sent "$home" "$file" 001
  confirm_records "$home"
  assert_lead_sent "$home" "$file" 001
  [ "$(record_count "$home")" -eq 1 ] || fail "the same command made a second record"
  jq -e '.version == 4' "$home/data/$ID/contract.json" >/dev/null || fail "the version increased two times"
  [ "$(cat "$home/data/$ID/contract.v3.json")" = "$old" ] || fail "the old contract is lost"
  [ ! -e "$home/data/$ID/contract.v4.json" ] || fail "a second old contract exists"
  assert_lead_sent "$home" "$(draft --slurpfile first "$file" '$first[0] + {reason: "a corrected reason"}')" 002
  assert_record "$home" 002 '.contract == 4 and .reason == "a corrected reason" and (.changed | length) == 3'
  pass "a change keeps the old contract, and the same command changes nothing more"
}

test_change_that_is_not_valid_writes_nothing() {
  local home
  home=$(lead_home)
  assert_refused "no new contract" "$home" "$(draft '{type: "change", reason: "r"}')" 'draft.new_contract: '
  assert_refused "a changed list of the lead" "$home" "$(draft '{type: "change", reason: "r", changed: ["task"]}')" \
    'draft.changed: the script adds this field'
  assert_refused "the same contract" "$home" "$(change_draft "$home" '.')" 'does not differ'
  assert_refused "a form that is not correct" "$home" "$(change_draft "$home" '.success = {}')" \
    'contract.success: needs one or more criteria'
  assert_refused "a different worker" "$home" "$(change_draft "$home" '.worker = "other"')" \
    'contract.worker: is not the task'
  assert_refused "an empty reason" "$home" "$(draft --slurpfile contract "$home/data/$ID/contract.json" \
    '{type: "change", reason: "", new_contract: ($contract[0] | .priority = "low")}')" 'message.reason: must be a text'
  printf '{}\n' > "$home/data/$ID/contract.v3.json"
  assert_refused "a different old contract" "$home" "$(change_draft "$home")" 'contract.v3.json: '
  rm "$home/data/$ID/contract.v3.json"
  mkdir "$home/data/$ID/contract.v3.json"
  assert_refused "a folder at the old contract" "$home" "$(change_draft "$home")" 'is a folder'
  rmdir "$home/data/$ID/contract.v3.json"
  mv "$home/data/$ID/contract.json" "$home/real.json"
  ln -s "$home/real.json" "$home/data/$ID/contract.json"
  assert_refused "a link at the contract" "$home" "$(change_draft "$home")" 'is a link'
  [ "$(record_count "$home")" -eq 0 ] || fail "a refusal wrote a record"
  pass "a change that is not valid writes nothing"
}

test_lead_message_needs_a_plain_version() {
  local home version output
  for version in 3.0 1e2; do
    home=$(lead_home)
    sed -i.bak "s/\"version\": 3,/\"version\": $version,/" "$home/data/$ID/contract.json"
    rm "$home/data/$ID/contract.json.bak"
    assert_refused "a change of version $version" "$home" "$(change_draft "$home")" 'contract.version: must be a plain integer'
    output=$(send "$home" "$(change_draft "$home")")
    assert_not_contains "$output" 'arithmetic' "version $version: a raw shell error is shown"
  done
  pass "a contract version that is not a plain integer is refused for a lead message"
}

test_change_after_a_stop_between_the_writes() {
  local home file old output status
  home=$(lead_home)
  old=$(cat "$home/data/$ID/contract.json")
  file=$(change_draft "$home")
  cp "$home/data/$ID/contract.json" "$home/data/$ID/contract.v3.json"
  assert_lead_sent "$home" "$file" 001
  [ "$(cat "$home/data/$ID/contract.v3.json")" = "$old" ] || fail "the old contract is lost"

  home=$(lead_home)
  old=$(cat "$home/data/$ID/contract.json")
  file=$(change_draft "$home")
  : > "$home/state/$ID.inbox"
  output=$(send "$home" "$file")
  status=$?
  [ "$status" -eq 1 ] || fail "status $status: $output"
  printf '%s\n' "$output" | head -1 | grep -q '^failed: no inbox record holds the message' || fail "first line: $output"
  assert_contains "$output" 'contract version 4 is written' "the lead learns what is recorded"
  assert_contains "$output" 'run the same command again' "the lead learns what to run"
  assert_contains "$(send "$home" "$file")" 'contract version 4 is written' "a second failure says the same"
  assert_contains "$output" 'Run this change again before each other lead message' "the lead learns the sequence"
  rm "$home/state/$ID.inbox"
  assert_lead_sent "$home" "$file" 001
  jq -e '.version == 4' "$home/data/$ID/contract.json" >/dev/null || fail "the version increased two times"
  [ "$(cat "$home/data/$ID/contract.v3.json")" = "$old" ] || fail "the old contract is lost"
  assert_record "$home" 001 '(.changed | sort) == ["success", "task"]'
  pass "the same command repairs a change after each stop between two writes"
}

test_answer_that_is_recorded_and_not_closed() {
  local home file output status command
  home=$(lead_home)
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  file=$(answer_draft)
  chmod 400 "$home/state/$ID.status"
  output=$(send "$home" "$file")
  status=$?
  chmod 600 "$home/state/$ID.status"
  [ "$status" -eq 1 ] || fail "status $status: $output"
  printf '%s\n' "$output" | head -1 | grep -q '^failed: inbox record 001 holds the message' || fail "first line: $output"
  output=$(send "$home" "$file") && fail "an open question after a recorded answer passed: $output"
  [ "$(record_count "$home")" -eq 1 ] || fail "the same command made a second record"
  command=$(printf '%s\n' "$output" | sed -n 's/^close: //p')
  bash -c "$command" || fail "the close command failed: $output"
  [ -z "$(status_open_decisions "$home/state/$ID.status")" ] || fail "the question is open"
  assert_lead_sent "$home" "$file" 001
  pass "a recorded answer with an open question gets the close command and no second record"
}

test_answer_that_is_not_recorded() {
  local home output status
  home=$(lead_home)
  assert_sent "$home" "$(question_draft)" 'needs-decision \[key=branch\]' 'Which branch\?'
  : > "$home/state/$ID.inbox"
  output=$(send "$home" "$(answer_draft)")
  status=$?
  [ "$status" -eq 1 ] || fail "status $status: $output"
  printf '%s\n' "$output" | head -1 | grep -q '^failed: no inbox record holds the message' || fail "first line: $output"
  [ -n "$(status_open_decisions "$home/state/$ID.status")" ] || fail "the question is closed"
  pass "an answer without a record stays open and says what to run"
}

test_local_only_refuses_a_fix_list_and_a_change() {
  local home head
  home=$(ship_home local-only)
  write_contract "$home" branch back-end@v1
  home=$(lead_home "$home")
  commit_in_copy "$home" work
  head=$(copy_head "$home")
  assert_lead_sent "$home" "$(fix_draft)" 001
  confirm_records "$home"
  assert_sent "$home" "$(result_draft pass "$head")" 'done' 'PR https://example.com/pull/1'
  assert_refused "a fix list after the record" "$home" "$(fix_draft)" "starts from the commit $head"
  assert_refused "a change after the record" "$home" "$(change_draft "$home")" "starts from the commit $head"
  assert_lead_sent "$home" "$(stop_draft)" 002
  pass "in local-only, a fix list and a change are refused after an accepted result"
}

reviewer_home() {
  local home contract
  home=$(new_home)
  write_contract "$home" document reviewer@v1
  contract="$home/data/$ID/contract.json"
  jq '.success.TEST_B = "another check" | .examines = {task: "worker-b", head: null, work: "back-end"}' \
    "$contract" > "$contract.next" && mv "$contract.next" "$contract"
  printf '%s' "$home"
}

record_run() {
  local home=$1 name=$2
  shift 2
  FM_HOME="$home" bash "$ROOT/bin/fm-proof.sh" run "$ID" "$name" -- "$@" >/dev/null 2>&1
}

evidence_draft() {
  draft --arg state "$1" --arg run "$2" '
    def entry: if $state == "not-run" then {state: $state, why: "w"}
      else {state: $state, proof: $run} + (if $state == "fail" then {why: "w"} else {} end) end;
    {type: "proof", summary: "The price was examined", of: "worker-b", head: null,
     verdict: $state, success: {TEST_A: entry, TEST_B: entry}, lesson: "none"}'
}

test_proof_puts_the_verdict_into_the_status_line() {
  local home state
  for state in pass fail not-run; do
    home=$(reviewer_home)
    record_run "$home" price-1 true
    assert_sent "$home" "$(evidence_draft "$state" price-1)" 'done' "proof $state: The price was examined"
    assert_file_is_valid "$home" "$home/data/$ID/result.json"
    jq -e '.summary == "The price was examined"' "$home/data/$ID/result.json" >/dev/null \
      || fail "the summary of the file changed"
  done
  pass "an examined proof puts the verdict into the status line"
}

test_refused_evidence_writes_nothing() {
  local home file output
  home=$(reviewer_home)
  file=$(evidence_draft pass gone-1)
  assert_refused 'a proof without a run' "$home" "$file" 'TEST_A: refused: run gone-1: does not exist'
  output=$(send "$home" "$file")
  assert_contains "$output" 'TEST_B: refused: run gone-1: does not exist' "the worker sees each reason"
  [ ! -e "$home/state/$ID.status" ] || fail "a refused proof wrote a status line"
  [ ! -e "$home/data/$ID/result.json" ] || fail "a refused proof wrote a file"
  pass "a refused proof writes no file and no status line"
}

test_evidence_check_that_did_not_run() {
  local home file slow path=$PATH tools
  home=$(reviewer_home)
  record_run "$home" price-1 true
  file=$(evidence_draft pass price-1)
  tools="$FAKEBIN:$(dirname "$(command -v jq)"):/usr/bin:/bin"
  PATH=$(fm_test_base_path_sans "$tools" sha256sum shasum)
  assert_refused 'no sum tool' "$home" "$file" 'not run: sha256sum or shasum: is not installed'
  assert_contains "$(send "$home" "$file")" 'send a blocked message' "the worker learns what to send"
  assert_sent "$home" "$(blocked_draft)" 'blocked \[key=access\]' 'Access is refused'
  home=$(new_home)
  write_contract "$home" document reviewer@v1
  assert_sent "$home" "$(proof_draft)" 'done' 'One criterion fails'
  PATH=$path
  slow=$(fm_fakebin "$TMP_ROOT/slow-sum")
  printf '#!/bin/sh\nexec sleep 30\n' > "$slow/sha256sum"
  chmod +x "$slow/sha256sum"
  home=$(reviewer_home)
  record_run "$home" price-1 true
  PATH="$slow:$PATH"
  FM_PROOF_CHECK_SECONDS=1 assert_refused 'a check over its limit' "$home" "$file" \
    'evidence: the check did not run, with status 124'
  PATH=$path
  pass "a check that did not run refuses the send and names the blocked message"
}

test_a_failed_jq_call_sends_no_wrong_proof() {
  local home file before output dir count="$TMP_ROOT/jq-calls" path=$PATH at=1 calls code
  home=$(reviewer_home)
  file=$(evidence_draft pass gone-1)
  before=$(snapshot "$home")
  dir=$(fault_tool jq)
  while :; do
    printf '0\n' > "$count"
    PATH="$dir:$path"
    output=$(FAULT_COUNT="$count" FAULT_AT=$at FAULT_STATUS=1 send "$home" "$file")
    code=$?
    PATH=$path
    read -r calls < "$count"
    [ "$calls" -ge "$at" ] || break
    [ "$code" -ne 0 ] && [ "$before" = "$(snapshot "$home")" ] \
      || fail "a failed jq call $at accepted a proof without its run: $output"
    at=$((at + 1))
  done
  [ "$at" -gt 1 ] || fail "no jq call was made to fail"
  pass "a failed jq call sends no wrong proof"
}

test_the_limit_of_the_check_is_from_1_to_20() {
  local home dir value want path=$PATH
  command -v timeout >/dev/null 2>&1 || { pass "no timeout tool, so the limit is not observed"; return 0; }
  dir=$(limit_tool)
  for value in 7:7 20:20 0:20 0.0:20 21:20 40:20 05:20 abc:20 -5:20; do
    want=${value#*:}
    value=${value%:*}
    home=$(reviewer_home)
    record_run "$home" price-1 true
    PATH="$dir:$path"
    LIMIT_LOG="$home/limit" FM_PROOF_CHECK_SECONDS=$value \
      assert_sent "$home" "$(evidence_draft pass price-1)" 'done' 'proof pass: The price was examined'
    PATH=$path
    assert_equals "$want" "$(cat "$home/limit")" "the limit for $value"
  done
  pass "the limit of the check is from 1 to 20 seconds"
}

fm_test_run \
  test_a_final_message_needs_a_lesson \
  test_each_type_gives_one_file_and_one_line \
  test_status_line_uses_the_append_command \
  test_status_line_rings_without_the_fleet_ledger \
  test_summary_cannot_change_the_reading \
  test_unsafe_target_writes_nothing \
  test_failed_write_shows_the_result_first \
  test_staging_file_is_removed \
  test_head_is_the_commit_of_the_copy \
  test_invalid_draft_writes_nothing \
  test_unknown_task_writes_nothing \
  test_refusal_lines_are_short_and_printable \
  test_refusal_lines_escape_direction_characters \
  test_contract_that_is_not_readable \
  test_used_keys \
  test_question_after_transfer_and_answer \
  test_same_command_after_a_stop_between_the_writes \
  test_done_needs_the_present_check \
  test_local_only_records_one_commit \
  test_only_a_passing_result_gets_the_blocked_advice \
  test_status_file_without_a_last_line_break \
  test_answer_closes_its_question \
  test_answer_needs_an_open_question \
  test_lead_message_that_is_not_valid_writes_nothing \
  test_fix_list_makes_the_old_result_insufficient \
  test_design_sequences \
  test_change_keeps_the_old_contract \
  test_change_that_is_not_valid_writes_nothing \
  test_lead_message_needs_a_plain_version \
  test_change_after_a_stop_between_the_writes \
  test_answer_that_is_recorded_and_not_closed \
  test_answer_that_is_not_recorded \
  test_local_only_refuses_a_fix_list_and_a_change \
  test_proof_puts_the_verdict_into_the_status_line \
  test_refused_evidence_writes_nothing \
  test_evidence_check_that_did_not_run \
  test_a_failed_jq_call_sends_no_wrong_proof \
  test_the_limit_of_the_check_is_from_1_to_20
