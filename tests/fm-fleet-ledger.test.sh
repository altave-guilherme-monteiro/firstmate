#!/usr/bin/env bash
# tests/fm-fleet-ledger.test.sh - the opt-in fleet activity ledger, driven
# through the real producers: bin/fm-spawn.sh (fake tmux, real git worktree),
# the real watcher through bin/fm-watch-checkpoint.sh, bin/fm-pr-check.sh,
# bin/fm-merge-local.sh, the shared PR merge outcome in bin/fm-merge-outcome-lib.sh, and
# bin/fm-teardown.sh. docs/fleet-ledger.md owns the record contract.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-fleet-ledger)

make_fakebin() {  # <dir>
  local fakebin
  fakebin=$(fm_fakebin "$1")
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
window_file="$(dirname "$0")/.spawn-window"
case "$*" in
  *"#{pane_current_path}"*) printf '%s\n' "${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n' ;;
  list-windows) [ ! -s "$window_file" ] || cat "$window_file" ;;
  new-window)
    name=
    previous=
    for arg in "$@"; do
      [ "$previous" = -n ] && name=$arg
      previous=$arg
    done
    printf '%s\n' "$name" > "$window_file"
    ;;
  kill-window) : > "$window_file" ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  fm_fake_exit0 "$fakebin" treehouse no-mistakes
  printf '%s\n' "$fakebin"
}

# Sets HOME_DIR PROJ_DIR WT_DIR FAKEBIN TASK for one isolated case.
make_case() {  # <name> <on|off>
  local dir="$TMP_ROOT/$1"
  HOME_DIR="$dir/home"
  PROJ_DIR="$dir/sample"
  TASK="$1-t1"
  WT_DIR="$dir/wt"
  mkdir -p "$HOME_DIR/data/$TASK" "$HOME_DIR/projects" "$HOME_DIR/state" "$HOME_DIR/config" "$HOME_DIR/user-home"
  printf 'claude\n' > "$HOME_DIR/config/crew-harness"
  printf '%s\n' "$$" > "$HOME_DIR/state/.lock"
  touch "$HOME_DIR/state/.last-watcher-beat"
  [ "$2" = off ] || : > "$HOME_DIR/config/fleet-ledger"
  fm_git_worktree "$PROJ_DIR" "$WT_DIR" "fm/$TASK"
  cat > "$HOME_DIR/data/$TASK/brief.md" <<EOF
# Task
## Captain's intent
Exercise the fleet ledger for $TASK.

## Firstmate spec
Nothing to build.
EOF
  FAKEBIN=$(make_fakebin "$dir")
}

in_home() {  # <command...>: run one real script against the case home
  env -u FM_TRACE_CONTEXT FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    HOME="$HOME_DIR/user-home" CLAUDE_CONFIG_DIR='' \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$WT_DIR" TMUX="fake,1,0" \
    PATH="$FAKEBIN:$PATH" "$@"
}

# Spawn, write status lines, poll once, land locally, clean up.
run_lifecycle() {
  local out
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off 2>&1) \
    || fail "spawn failed: $out"
  {
    printf 'working [at=1790000000]: setup done\n'
    printf 'needs-decision [key=pick-one]: choose "a"\\b or c\n'
    printf 'resolved: [key=pick-one]  chose a\n'
    printf 'partial line without its newline'
  } >> "$HOME_DIR/state/$TASK.status"
  out=$(in_home env FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 \
    "$ROOT/bin/fm-watch-checkpoint.sh" --seconds 2 2>&1)
  case "$out" in *"checkpoint:"*|*"signal:"*) ;; *) fail "watcher checkpoint did not run: $out" ;; esac
  LEDGER_AFTER_POLL=$(cat "$HOME_DIR/state/fleet-ledger.jsonl" 2>/dev/null || true)
  printf ' finished\ndone: ready in branch\n' >> "$HOME_DIR/state/$TASK.status"
  printf 'landed\n' > "$WT_DIR/landed.txt"
  git -C "$WT_DIR" add landed.txt
  git -C "$WT_DIR" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' \
    commit -qm 'landed'
  printf 'local_done_head=%s\n' "$(git -C "$WT_DIR" rev-parse HEAD)" >> "$HOME_DIR/state/$TASK.meta"
  out=$(in_home "$ROOT/bin/fm-merge-local.sh" "$TASK" 2>&1) || fail "local merge failed: $out"
  printf 'p1\t/absent/projects/a/b.jsonl\n' > "$HOME_DIR/state/$TASK.sessions"
  out=$(in_home "$ROOT/bin/fm-teardown.sh" "$TASK" 2>&1) || fail "teardown failed: $out"
  [ ! -e "$HOME_DIR/state/$TASK.sessions" ] || fail "cleanup left the list of sessions behind"
}

ledger_rows() {  # <jq filter>: print one compact row per ledger record
  jq -c "$1" "$HOME_DIR/state/fleet-ledger.jsonl"
}

short_host() {
  local name
  name=$(hostname)
  printf '%s' "${name%%.*}"
}

finished_case() {
  local dir="$TMP_ROOT/finished-$1"
  HOME_DIR="$dir/home"
  WT_DIR="$dir/wt"
  TASK="finished-$1"
  mkdir -p "$HOME_DIR/state" "$HOME_DIR/config" "$HOME_DIR/data/$TASK" "$HOME_DIR/projects"
  : > "$HOME_DIR/config/fleet-ledger"
  FAKEBIN=$(fm_fakebin "$dir")
  task_record kind=ship
}

task_record() {
  printf '%s\n' "$@" > "$HOME_DIR/state/$TASK.meta"
}

account_labels() {
  printf '%s\n' "$@" > "$HOME_DIR/config/account-labels"
}

contract_file() {
  jq -cn --arg worker "$TASK" "{schema: \"fm-contract.v1\", version: 2, worker: \$worker, type: \"back-end@v1\",
    item: \"work/items/a\", record: {tenant: \"work\"}} | ${1:-.}" > "$HOME_DIR/data/$TASK/contract.json"
}

result_file() {
  jq -cn --arg worker "$TASK" "{type: \"result\", worker: \$worker, contract: 2,
    success: {A: {state: \"pass\"}}} | ${1:-.}" > "$HOME_DIR/data/$TASK/result.json"
}

clean_up() {
  local status=0
  CLEANUP_OUT=$(in_home "$ROOT/bin/fm-fleet-ledger.sh" cleaned_up "$TASK" 2>&1) || status=$?
  [ "$status" -eq "${1:-0}" ] || fail "cleaned_up exited $status: $CLEANUP_OUT"
  assert_equals '"task.cleaned_up"' "$(ledger_rows 'select(.event == "task.cleaned_up") | .event')" \
    "the cleanup was not recorded"
}

finished() {
  ledger_rows "select(.event == \"task.finished\") | $1"
}

test_task_finished_records_each_field() {
  finished_case fields
  task_record kind=ship effort=high tenant=home account=/srv/claude-work
  account_labels 'work /srv/claude-work' 'personal ordinary'
  contract_file
  result_file '.lesson = {text: "A login is necessary before the build", evidence: "https://example.com/runs/2"}'
  clean_up
  assert_equals "{\"v\":1,\"event\":\"task.finished\",\"task\":\"$TASK\",\"type\":\"back-end@v1\",\"tenant\":\"home\",\"item\":\"work/items/a\",\"effort\":\"high\",\"machine\":\"$(short_host)\",\"account\":\"work\",\"tokens\":null,\"result\":\"pass\",\"of\":null,\"lesson\":{\"text\":\"A login is necessary before the build\",\"evidence\":\"https://example.com/runs/2\"}}" \
    "$(finished 'del(.ts)')" "the event"
  assert_equals $'"task.finished"\n"task.cleaned_up"' "$(ledger_rows .event)" "the order of the events"
  pass "task.finished records each field of a task with a contract"
}

test_task_finished_is_null_without_sources() {
  finished_case bare
  clean_up
  assert_equals '[null,null,null,null,null,null,null,null,null]' \
    "$(finished '[.type, .tenant, .item, .effort, .account, .tokens, .result, .of, .lesson]')" "a task without sources"
  assert_equals "\"$(short_host)\"" "$(finished .machine)" "the machine"
  pass "task.finished has null for each value that has no source"
}

test_task_finished_prefers_the_task_record() {
  finished_case record
  task_record kind=scout worker_type=reviewer@v2 effort=low effort=default account=ordinary
  account_labels 'personal ordinary'
  contract_file
  result_file '.type = "proof" | del(.success) | .verdict = "fail" | .of = "service-a" | .lesson = "none"'
  clean_up
  assert_equals '["reviewer@v2","work",null,"personal","fail","service-a","none"]' \
    "$(finished '[.type, .tenant, .effort, .account, .result, .of, .lesson]')" "a proof of a reviewer"
  pass "task.finished takes the task record before the contract, and reads a proof"
}

test_task_finished_takes_the_item_of_the_record_without_one_in_the_contract() {
  local name record filter expected
  while IFS='~' read -r name record filter expected; do
    finished_case "$name"
    task_record kind=ship "item=$record"
    [ "$filter" = no-contract ] || contract_file "$filter"
    clean_up
    assert_equals "$expected" "$(finished .item)" "$name"
  done <<'CASES'
item-record-only~personal/items/b~no-contract~"personal/items/b"
item-not-in-contract~personal/items/b~del(.item)~"personal/items/b"
item-other-contract~personal/items/b~.worker = "other"~"personal/items/b"
item-in-contract~personal/items/b~.~"work/items/a"
item-incorrect-record~ask someone@example.com~no-contract~null
CASES
  pass "task.finished takes the item of the task record when the contract has none"
}

test_task_finished_takes_a_result_only_from_a_current_message_of_the_task() {
  local name filter expected
  while IFS='~' read -r name filter expected; do
    finished_case "$name"
    contract_file
    result_file "$filter | .lesson = \"none\""
    clean_up
    assert_equals "$expected" "$(finished '[.result, .lesson]')" "$name"
  done <<'CASES'
one-fail~.success.B = {state: "fail"}~["fail","none"]
one-not-run~.success.B = {state: "not-run"}~["not-run","none"]
damaged-text~.success.B = "fail"~["not-run","none"]
damaged-null~.success.B = null~["not-run","none"]
damaged-list~.success.B = []~["not-run","none"]
no-criterion~.success = {}~[null,"none"]
shared-form~del(.contract)~["pass","none"]
old-contract~.contract = 1~[null,null]
other-task~.worker = "other"~[null,null]
question~.type = "question"~[null,null]
CASES
  pass "task.finished takes the result only from a current final message of the task"
}

test_task_finished_refuses_incorrect_values() {
  finished_case incorrect
  task_record kind=ship 'effort=two words' 'tenant=a b' account=/srv/claude-work
  account_labels 'work /srv/claude-work' 'other /srv/claude-work'
  contract_file '.item = "ask someone@example.com" | .type = "Back"'
  result_file '.lesson = {text: "A lesson without evidence"}'
  clean_up
  assert_equals '[null,null,null,null,null,null,"pass"]' \
    "$(finished '[.type, .tenant, .item, .effort, .account, .lesson, .result]')" "incorrect values"
  finished_case other-contract
  contract_file '.worker = "other"'
  clean_up
  assert_equals '[null,null,null]' "$(finished '[.type, .tenant, .item]')" "the contract of a different task"
  finished_case incorrect-record
  contract_file '.record = "work"'
  clean_up
  assert_equals '["back-end@v1",null]' "$(finished '[.type, .tenant]')" "a record that is not an object"
  finished_case large
  contract_file '.references = ["x" * 200000]'
  result_file
  clean_up
  assert_equals '["back-end@v1","pass"]' "$(finished '[.type, .result]')" "a large contract"
  pass "task.finished has null for an incorrect value and for the contract of a different task"
}

test_a_damaged_source_does_not_stop_the_cleanup() {
  finished_case damaged
  task_record kind=ship account=ordinary
  account_labels 'broken' 'bad_name ordinary' 'here relative/path' 'personal ordinary'
  printf '{\n' > "$HOME_DIR/data/$TASK/contract.json"
  printf '[1\n' > "$HOME_DIR/data/$TASK/result.json"
  clean_up
  assert_equals '[null,null,null,"personal"]' "$(finished '[.type, .result, .lesson, .account]')" "damaged sources"
  assert_contains "$CLEANUP_OUT" "config/account-labels line 1" "an incorrect label line gave no warning"
  assert_contains "$CLEANUP_OUT" "config/account-labels line 3" "a relative account gave no warning"
  pass "a damaged contract, message, or label line does not stop the cleanup"
}

test_a_pipe_or_a_link_is_not_read() {
  local started
  finished_case pipe
  contract_file
  mv "$HOME_DIR/data/$TASK/contract.json" "$HOME_DIR/contract-elsewhere.json"
  ln -s "$HOME_DIR/contract-elsewhere.json" "$HOME_DIR/data/$TASK/contract.json"
  mkfifo "$HOME_DIR/data/$TASK/result.json"
  started=$SECONDS
  clean_up
  [ "$((SECONDS - started))" -lt 10 ] || fail "a named pipe held the cleanup"
  assert_equals '[null,null,null]' "$(finished '[.type, .result, .lesson]')" "a link and a named pipe"
  pass "a named pipe and a link are not read"
}

test_a_read_that_does_not_end_stops_at_the_limit() {
  local started
  finished_case slow
  contract_file
  result_file
  printf '%s\n' '#!/usr/bin/env bash' 'exec sleep 60' > "$FAKEBIN/head"
  chmod +x "$FAKEBIN/head"
  started=$SECONDS
  clean_up
  [ "$((SECONDS - started))" -lt 30 ] || fail "the reads passed the limit"
  assert_equals '[null,null,null]' "$(finished '[.type, .result, .lesson]')" "stopped reads"
  pass "all reads of the sources together stop at the limit"
}

dispatch_task() {
  in_home "$ROOT/bin/fm-fleet-ledger.sh" dispatched "$TASK" ship sample claude '' || fail "dispatched failed"
}

test_a_result_from_before_the_last_start_is_not_used() {
  local fields='[.result, .of, .lesson, .type]'
  finished_case reused
  contract_file
  result_file '.lesson = "none"'
  touch -t 202001010000 "$HOME_DIR/data/$TASK/result.json"
  dispatch_task
  clean_up
  assert_equals '["not-run",null,null,"back-end@v1"]' "$(finished "$fields")" "a message of an earlier run"
  finished_case current
  contract_file
  dispatch_task
  result_file '.lesson = "none"'
  touch -t 203001010000 "$HOME_DIR/data/$TASK/result.json"
  clean_up
  assert_equals '["pass",null,"none","back-end@v1"]' "$(finished "$fields")" "a message of this run"
  pass "task.finished gives not-run for a message from before the last start of the task"
}

test_zero_bytes_in_the_record_do_not_hide_the_last_start() {
  finished_case zeros
  result_file '.lesson = "none"'
  touch -t 202001010000 "$HOME_DIR/data/$TASK/result.json"
  dispatch_task
  printf '\0\0' >> "$HOME_DIR/state/fleet-ledger.jsonl"
  in_home "$ROOT/bin/fm-fleet-ledger.sh" cleaned_up "$TASK" || fail "cleaned_up failed"
  assert_equals '["task.finished","not-run"]
["task.cleaned_up",null]' \
    "$(tail -n 2 "$HOME_DIR/state/fleet-ledger.jsonl" | jq -c '[.event, .result]')" "the events after zero bytes"
  pass "zero bytes in the record do not hide the last start, and the next event starts on its own line"
}

test_an_event_after_a_torn_line_starts_on_its_own_line() {
  finished_case torn
  printf '{"v":1,"torn' > "$HOME_DIR/state/fleet-ledger.jsonl"
  in_home "$ROOT/bin/fm-fleet-ledger.sh" cleaned_up "$TASK" || fail "cleaned_up failed"
  assert_equals $'task.finished\ntask.cleaned_up' \
    "$(tail -n +2 "$HOME_DIR/state/fleet-ledger.jsonl" | jq -r .event)" "the events after a torn line"
  pass "an event after a torn line starts on its own line"
}

refused() {
  in_home "$ROOT/bin/fm-fleet-ledger.sh" start_refused "$TASK" "$@"
}

refused_case() {
  local name=$1 ledger=$2 check=$3
  make_case "$name" "$ledger"
  [ "$check" = off ] || : > "$HOME_DIR/config/start-check"
}

assert_usage_error() {
  local status=0
  refused "$@" 2>/dev/null || status=$?
  [ "$status" -eq 2 ] || fail "'$*' must be a usage error, got $status"
}

test_a_refused_start_writes_one_event() {
  refused_case refused on on
  refused memory 75 "deferred: little memory
a second line" || fail "start_refused failed"
  [ "$(ledger_rows '[.event, .task, .answer, .exit, .why]')" = \
    "[\"task.start_refused\",\"$TASK\",\"memory\",75,\"deferred: little memory\"]" ] ||
    fail "one event with the first line was expected: $(ledger_rows .)"
  : > "$HOME_DIR/state/fleet-ledger.jsonl"
  refused tools 1 "$(printf 'x%.0s' $(seq 400))" || fail "start_refused failed"
  [ "$(ledger_rows '.why | length')" = 300 ] || fail "the reason must have 300 characters at most"
  pass "a refused start writes one event with the answer, the exit, and the first line"
}

test_a_refused_login_has_only_a_fixed_text() {
  refused_case refused-login on on
  local why
  for why in not-signed-in no-answer 'error: /accounts/person@example.com gave no answer within 30 s'; do
    refused login 1 "$why" || fail "start_refused failed for $why"
  done
  [ "$(ledger_rows .why)" = '"the named account is not signed in"
"the sign-in check did not answer"
"unknown"' ] || fail "a login event must have the text of its named result: $(ledger_rows .)"
  pass "a refused login writes no account name, and an unknown result stays unknown"
}

test_a_refused_tenant_writes_no_account_folder() {
  refused_case refused-tenant on on
  refused tenant 1 'error: tenant limit: tenant work: the account folder /accounts/person@example.com is on no write= line' ||
    fail "start_refused failed"
  [ "$(ledger_rows .why)" = '"the tenant limit refused the start"' ] ||
    fail "a tenant event must have a fixed text: $(ledger_rows .)"
  pass "a refused tenant writes no account folder"
}

test_a_refused_start_writes_nothing_when_off_or_incorrect() {
  refused_case refused-off off on
  refused tools 1 why || fail "start_refused without the ledger must succeed"
  [ ! -e "$HOME_DIR/state/fleet-ledger.jsonl" ] || fail "no flag, no event"
  refused_case refused-unchecked on off
  refused tools 1 why || fail "start_refused without the start check must succeed"
  [ ! -e "$HOME_DIR/state/fleet-ledger.jsonl" ] || fail "no start check, no event"
  : > "$HOME_DIR/config/start-check"
  assert_usage_error delivery 1 why
  assert_usage_error tools 2 why
  assert_usage_error tools 1 ''
  [ ! -e "$HOME_DIR/state/fleet-ledger.jsonl" ] || fail "a usage error writes no event"
  pass "a refused start writes no event when off or incorrect"
}

test_a_lead_gets_no_task_finished() {
  finished_case lead
  task_record kind=secondmate
  clean_up
  assert_equals '"task.cleaned_up"' "$(ledger_rows .event)" "a lead"
  pass "a lead gets no task.finished"
}

test_a_failed_finished_event_does_not_stop_the_cleanup() {
  finished_case failed
  printf '%s\n' '#!/usr/bin/env bash' \
    "case \"\$*\" in *'--arg event task.finished'*) exit 1 ;; esac" \
    "exec '$(command -v jq)' \"\$@\"" > "$FAKEBIN/jq"
  chmod +x "$FAKEBIN/jq"
  clean_up 1
  assert_contains "$CLEANUP_OUT" "could not record task.finished" "the failure gave no warning"
  assert_equals '"task.cleaned_up"' "$(ledger_rows .event)" "the events"
  pass "a task.finished that cannot be written does not stop task.cleaned_up"
}

answer_line() {
  printf '{"type":"assistant","message":{"id":"%s","usage":{"input_tokens":%s,"output_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s}}}\n' "$@"
}

total_line() {
  printf '{"type":"cost-state","modelUsage":{"main":{"inputTokens":%s,"outputTokens":%s,"cacheReadInputTokens":%s,"cacheCreationInputTokens":%s}}}\n' "$@"
}

empty_total_line() {
  printf '{"type":"cost-state","modelUsage":{}}\n'
}

compaction_line() {
  printf '{"type":"system","subtype":"compact_boundary"}\n'
}

session_path() {
  printf '%s/user-home/.claude/projects/-work/%s.jsonl' "$HOME_DIR" "$1"
}

session_file() {
  local path
  path=$(session_path "$1")
  mkdir -p "${path%/*}"
  cat > "$path"
}

complete_session() {
  { answer_line m1 1 2 3 4; total_line 1 2 3 4; } | session_file "$1"
}

list_session() {
  printf '%s\t%s\n' "$1" "$(session_path "$2")" >> "$HOME_DIR/state/$TASK.sessions"
}

token_case() {
  finished_case "tokens-$1"
  task_record kind=ship harness=claude
  dispatch_task
}

listed_case() {
  token_case "$1"
  complete_session s1
  list_session p1 s1
}

expect_tokens() {
  clean_up
  assert_equals "$1" "$(finished .tokens)" "$2"
}

test_task_finished_sums_the_tokens_of_the_sessions() {
  token_case sum
  { answer_line m1 10 20 30 40; answer_line m1 10 20 30 40
    printf '%s\n' '{"type":"cost-state","modelUsage":{"main":{"inputTokens":6,"outputTokens":15,"cacheReadInputTokens":30,"cacheCreationInputTokens":40},"small":{"inputTokens":4,"outputTokens":5,"cacheReadInputTokens":0,"cacheCreationInputTokens":0}}}'
  } | session_file s1
  { answer_line m2 1 2 3 4; total_line 1 2 3 4; } | session_file s2
  empty_total_line | session_file unused
  list_session p1 s1
  list_session p1 s1
  list_session p2 s2
  list_session p1 unused
  expect_tokens '{"input":11,"output":22,"cache_read":33,"cache_write":44}' \
    "two sessions, a repeated answer line, and an unused session"
  pass "task.finished gives the sum of the totals of the sessions"
}

test_task_finished_has_null_tokens_for_each_condition() {
  listed_case baseline
  expect_tokens '{"input":1,"output":2,"cache_read":3,"cache_write":4}' "the case without a defect"

  finished_case tokens-not-started
  task_record kind=ship harness=claude
  complete_session s1
  list_session p1 s1
  expect_tokens null "no task.dispatched event"

  listed_case cleaned
  in_home "$ROOT/bin/fm-fleet-ledger.sh" cleaned_up "$TASK" || fail "the first cleanup failed"
  in_home "$ROOT/bin/fm-fleet-ledger.sh" cleaned_up "$TASK" || fail "the second cleanup failed"
  assert_equals null "$(finished .tokens | tail -n 1)" "no task.dispatched event after the last cleanup"

  finished_case tokens-event-runtime
  task_record kind=ship harness=claude
  in_home "$ROOT/bin/fm-fleet-ledger.sh" dispatched "$TASK" ship sample codex '' || fail "dispatched failed"
  complete_session s1
  list_session p1 s1
  expect_tokens null "the runtime of the start event"

  listed_case record-runtime
  task_record kind=ship harness=codex
  expect_tokens null "the runtime of the task record"

  token_case no-list
  expect_tokens null "no list of sessions"
  token_case empty-list
  : > "$HOME_DIR/state/$TASK.sessions"
  expect_tokens null "an empty list of sessions"
  token_case zero-sum
  empty_total_line | session_file s1
  list_session p1 s1
  expect_tokens null "a sum of zero"

  listed_case absent-file
  list_session p1 gone
  expect_tokens null "an absent session file"

  listed_case no-total
  answer_line m2 1 1 1 1 | session_file s2
  list_session p2 s2
  expect_tokens null "a session without a total"
  listed_case late-answer
  { total_line 1 2 3 4; answer_line m2 1 1 1 1; } | session_file s1
  expect_tokens null "an answer after the last total"
  listed_case late-compaction
  { total_line 1 2 3 4; compaction_line; } | session_file s1
  expect_tokens null "a compaction after the last total"
  listed_case empty-after-answer
  { answer_line m2 0 0 0 0; empty_total_line; } | session_file s2
  list_session p2 s2
  expect_tokens null "an empty total with an answer"
  listed_case empty-after-compaction
  { compaction_line; empty_total_line; } | session_file s2
  list_session p2 s2
  expect_tokens null "an empty total with a compaction"

  listed_case below
  { answer_line m1 5 2 3 4; total_line 4 2 3 4; } | session_file s1
  expect_tokens null "a total below the answers"

  listed_case two-processes
  list_session p2 s1
  expect_tokens null "two processes for one session"
  token_case unknown-process
  complete_session s1
  list_session unknown s1
  expect_tokens null "an unknown process"

  listed_case damaged-line
  printf 'not json\n' >> "$(session_path s1)"
  expect_tokens null "a damaged session line"
  listed_case unknown-total
  printf '%s\n' '{"type":"cost-state","modelUsage":{"main":{"in":3}}}' >> "$(session_path s1)"
  expect_tokens null "a total of an unknown form"
  listed_case bad-list-line
  printf 'p1\trelative/projects/a/b.jsonl\n' >> "$HOME_DIR/state/$TASK.sessions"
  expect_tokens null "an incorrect list line"
  pass "task.finished has null tokens for each condition"
}

test_task_finished_counts_only_normal_files_inside_the_limit() {
  local started
  listed_case normal-files
  expect_tokens '{"input":1,"output":2,"cache_read":3,"cache_write":4}' "normal files"
  listed_case linked-list
  mv "$HOME_DIR/state/$TASK.sessions" "$HOME_DIR/elsewhere"
  ln -s "$HOME_DIR/elsewhere" "$HOME_DIR/state/$TASK.sessions"
  expect_tokens null "a linked list"
  listed_case linked-session
  mv "$(session_path s1)" "$HOME_DIR/elsewhere"
  ln -s "$HOME_DIR/elsewhere" "$(session_path s1)"
  expect_tokens null "a linked session file"
  listed_case pipe-session
  rm "$(session_path s1)"
  mkfifo "$(session_path s1)"
  expect_tokens null "a named pipe as a session file"
  listed_case slow-count
  printf '%s\n' '#!/usr/bin/env bash' \
    "case \"\$*\" in *compact_boundary*) exec sleep 60 ;; esac" \
    "exec '$(command -v jq)' \"\$@\"" > "$FAKEBIN/jq"
  chmod +x "$FAKEBIN/jq"
  started=$SECONDS
  expect_tokens null "a count that does not end"
  [ "$((SECONDS - started))" -lt 30 ] || fail "the count passed the limit"
  pass "task.finished counts only normal files, inside the limit of the reads"
}

test_task_finished_refuses_a_linked_parent_folder() {
  local folder
  for folder in user-home/.claude/projects/-work user-home/.claude; do
    listed_case "linked-${folder##*/}"
    mv "$HOME_DIR/$folder" "$HOME_DIR/elsewhere"
    ln -s "$HOME_DIR/elsewhere" "$HOME_DIR/$folder"
    expect_tokens null "a linked folder: $folder"
  done
  pass "task.finished refuses a link in each parent folder of a session file"
}

test_task_finished_has_null_tokens_for_a_list_above_the_limit() {
  local i long
  listed_case lines-at-limit
  for ((i = 1; i < 1000; i++)); do list_session p1 s1; done
  expect_tokens '{"input":1,"output":2,"cache_read":3,"cache_write":4}' "a list at the line limit"
  listed_case lines-above-limit
  for ((i = 1; i < 1001; i++)); do list_session p1 s1; done
  expect_tokens null "a list above the line limit"
  long=$(printf '1%.0s' $(seq 262144))
  token_case bytes-above-limit
  complete_session s1
  list_session "$long" s1
  expect_tokens null "a list above the byte limit"
  pass "task.finished has null tokens for a list above the limit"
}

hook_command() {
  printf "printf '{\"transcript_path\":\"%%s\"}' '%s' | '%s' apply '%s' '%s' idle --gen '%s' --source claude-hook --event %s" \
    "$(session_path "$2")" "$ROOT/bin/fm-busy-event.sh" "$HOME_DIR/state" "$TASK" "$GEN" "$1"
}

worker_process() {
  local commands='' event
  for event in "$@"; do
    commands+="$(hook_command "${event%:*}" "${event#*:}"); "
  done
  [ -e "$HOME_DIR/claude" ] || ln -s "$(command -v bash)" "$HOME_DIR/claude"
  in_home "$HOME_DIR/claude" -c "$commands :" || fail "a hook of the worker failed"
}

hooked_case() {
  token_case "$1"
  GEN=$("$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" "$TASK") || fail "arm failed"
}

test_a_session_that_a_second_process_continued_has_no_tokens() {
  hooked_case not-continued
  { answer_line m1 1 2 3 4; compaction_line; total_line 9 9 9 9; } | session_file s1
  worker_process user-prompt-submit:s1 session-end:s1
  expect_tokens '{"input":9,"output":9,"cache_read":9,"cache_write":9}' "one process, compacted, ended"

  hooked_case killed-continued
  { answer_line m1 1 2 3 4; answer_line m2 1 2 3 4; compaction_line; total_line 9 9 9 9; } | session_file s1
  worker_process user-prompt-submit:s1
  worker_process user-prompt-submit:s1 session-end:s1
  expect_tokens null "killed, continued, compacted, ended"

  hooked_case ended-killed
  { total_line 9 9 9 9; answer_line m1 1 2 3 4; compaction_line; total_line 9 9 9 9; } | session_file s1
  worker_process user-prompt-submit:s1 session-end:s1
  worker_process user-prompt-submit:s1
  worker_process user-prompt-submit:s1 session-end:s1
  expect_tokens null "ended, continued, killed, continued, compacted, ended"

  hooked_case only-compact
  { answer_line m1 1 2 3 4; compaction_line; total_line 9 9 9 9; } | session_file s1
  worker_process user-prompt-submit:s1
  worker_process session-end:s1
  expect_tokens null "killed, then one process with only a compaction, ended"
  pass "a session that a second process continued has no tokens"
}

test_the_sessions_of_one_process_keep_their_tokens() {
  hooked_case one-process
  complete_session s1
  worker_process user-prompt-submit:s1 user-prompt-submit:s1 session-end:s1 session-end:never-prompted
  assert_equals 1 "$(wc -l < "$HOME_DIR/state/$TASK.sessions" | tr -d ' ')" "the lines of the list"
  expect_tokens '{"input":1,"output":2,"cache_read":3,"cache_write":4}' "one process and a session without a prompt"
  pass "the sessions of one process keep their tokens"
}

test_task_finished_takes_the_account_from_the_sessions() {
  local other
  listed_case account-ordinary
  account_labels 'personal ordinary' 'work /srv/claude-work'
  task_record kind=ship harness=claude account=/srv/claude-work
  clean_up
  assert_equals '"personal"' "$(finished .account)" "a session of the default folder"

  token_case account-folder
  account_labels 'personal ordinary' "work $HOME_DIR/claude-work"
  other="$HOME_DIR/claude-work/projects/-work/s2.jsonl"
  mkdir -p "${other%/*}"
  total_line 1 2 3 4 > "$other"
  printf 'p1\t%s\n' "$other" >> "$HOME_DIR/state/$TASK.sessions"
  clean_up
  assert_equals '"work"' "$(finished .account)" "a session of a labelled folder"

  token_case account-empty-list
  account_labels 'personal ordinary'
  task_record kind=ship harness=claude account=ordinary
  : > "$HOME_DIR/state/$TASK.sessions"
  clean_up
  assert_equals '"personal"' "$(finished .account)" "a list without a session"

  listed_case account-two
  account_labels 'personal ordinary' "work $HOME_DIR/claude-work"
  printf 'p1\t%s/claude-work/projects/-work/s2.jsonl\n' "$HOME_DIR" >> "$HOME_DIR/state/$TASK.sessions"
  clean_up
  assert_equals null "$(finished .account)" "sessions of two accounts"

  listed_case account-unlabelled
  account_labels 'personal ordinary'
  task_record kind=ship harness=claude account=ordinary
  printf 'p1\t/srv/other/projects/-work/s2.jsonl\n' >> "$HOME_DIR/state/$TASK.sessions"
  clean_up
  assert_equals null "$(finished .account)" "an account without a label"
  pass "task.finished takes the account from the sessions"
}

test_flag_on_records_the_task_lifecycle() {
  local rows
  make_case on-lifecycle on
  run_lifecycle

  jq -e -s 'all(.[]; .v == 1 and (.ts | type) == "number" and (.task | type) == "string")' \
    "$HOME_DIR/state/fleet-ledger.jsonl" >/dev/null \
    || fail "every record must carry v, ts, event, and task: $(cat "$HOME_DIR/state/fleet-ledger.jsonl")"
  rows=$(ledger_rows '[.event, .task] + (del(.v, .ts, .event, .task) | to_entries | map(.value))')
  assert_equals "$(cat <<EOF
["task.dispatched","$TASK","ship","sample","claude",null]
["task.status","$TASK","working",null," setup done"]
["task.status","$TASK","needs-decision","pick-one"," choose \"a\"\\\\b or c"]
["task.status","$TASK","resolved","pick-one"," [key=pick-one]  chose a"]
["task.status","$TASK",null,null,"partial line without its newline finished"]
["task.status","$TASK","done",null," ready in branch"]
["task.merged","$TASK","local"]
["task.finished","$TASK",null,null,null,null,"$(short_host)",null,null,null,null,null]
["task.cleaned_up","$TASK"]
EOF
)" "$rows" "ledger rows"
  assert_not_contains "$LEDGER_AFTER_POLL" "partial line" "the poll recorded a line before its newline arrived"
  assert_contains "$LEDGER_AFTER_POLL" '"state":"needs-decision"' "the watcher poll did not record the status lines"
  assert_absent "$HOME_DIR/state/.$TASK.fleet-ledger-offset" "cleanup left the task's ledger offset behind"
  pass "flag on: dispatch, polled status lines, the local merge after its task's pending lines, and cleanup are recorded in order"
}

test_flag_on_records_a_pr_merge_once() {
  local pr_url=https://github.com/acme/sample/pull/7 rows
  make_case on-pr on
  mkdir -p "$HOME_DIR/state"
  printf 'done: PR %s checks green\n' "$pr_url" > "$HOME_DIR/state/$TASK.status"
  (
    # shellcheck source=bin/fm-merge-outcome-lib.sh
    . "$ROOT/bin/fm-merge-outcome-lib.sh"
    FM_CONFIG_OVERRIDE="$HOME_DIR/config" fm_merge_outcome_report "$HOME_DIR" "$HOME_DIR/state" "$TASK" "$pr_url" self \
      || fail "the merge outcome was not recorded"
    FM_CONFIG_OVERRIDE="$HOME_DIR/config" fm_merge_outcome_report "$HOME_DIR" "$HOME_DIR/state" "$TASK" "$pr_url" poll \
      || fail "the repeated merge outcome failed"
  ) || exit 1
  rows=$(ledger_rows '[.event, .state, .via, .pr]')
  assert_equals "$(cat <<EOF
["task.status","done",null,null]
["task.merged",null,"pr","$pr_url"]
EOF
)" "$rows" "PR merge rows"
  pass "flag on: a PR merge is recorded once, after the task's pending status lines"
}

test_flag_on_records_a_pr_registration() {
  local pr_url=https://github.com/acme/sample/pull/9 rows out
  make_case on-pr-ready on
  # An unreadable forge answer: no draft refusal and no recorded head.
  printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKEBIN/gh"
  chmod +x "$FAKEBIN/gh"
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode direct-PR --yolo off 2>&1) \
    || fail "spawn failed: $out"
  printf 'done: PR %s\n' "$pr_url" >> "$HOME_DIR/state/$TASK.status"
  out=$(in_home "$ROOT/bin/fm-pr-check.sh" "$TASK" "$pr_url" 2>&1) || fail "PR registration failed: $out"
  out=$(in_home env FM_PR_CHECK_MERGE=1 "$ROOT/bin/fm-pr-check.sh" "$TASK" "$pr_url" 2>&1) \
    || fail "merge-time PR re-record failed: $out"
  rows=$(ledger_rows '[.event, .state, .pr]')
  assert_equals "$(cat <<EOF
["task.dispatched",null,null]
["task.status","done",null]
["task.pr_ready",null,"$pr_url"]
EOF
)" "$rows" "PR registration rows"
  pass "flag on: registering a PR records task.pr_ready with its full URL after the task's pending status lines, and the merge-time re-record adds nothing"
}

# Scaffold a real brief for TASK and print its status command, filled the way a
# worker fills it.
# Optional arguments are the scaffold's state and config overrides; the
# scaffold runs from the home, so a relative config override names its config/.
worker_status_command() {  # <state> <note> [<state-dir> [<config-dir>]]
  local cmd
  rm -rf "${HOME_DIR:?}/data/$TASK"
  (cd "$HOME_DIR" && in_home env FM_STATE_OVERRIDE="${3:-$HOME_DIR/state}" \
    FM_CONFIG_OVERRIDE="${4:-$HOME_DIR/config}" \
    "$ROOT/bin/fm-brief.sh" "$TASK" sample --mode no-mistakes >/dev/null) \
    || fail "brief scaffold failed"
  # shellcheck disable=SC2016 # Match literal backticks in the generated brief.
  cmd=$(sed -n '/`echo "{state}/s/.*`\(echo .*\)`.*/\1/p' "$HOME_DIR/data/$TASK/brief.md" | head -1)
  [ -n "$cmd" ] || fail "the brief carries no status command"
  cmd=${cmd//\{state\}/$1}
  cmd=${cmd//<epoch>/1790000000}
  printf '%s\n' "${cmd//\{one short line\}/$2}"
}

# Run a filled status command as a worker would: a plain shell with no
# firstmate environment.
run_worker_command() {  # <command>
  env -i PATH="$PATH" HOME="$HOME_DIR/user-home" bash -c "$1"
}

test_worker_status_line_is_recorded_when_written() {
  local out
  make_case on-immediate on
  mkdir -p "$HOME_DIR/data"
  out=$(run_worker_command "$(worker_status_command needs-decision 'pick a lamp colour')" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals "needs-decision [at=1790000000]: pick a lamp colour" \
    "$(cat "$HOME_DIR/state/$TASK.status")" "status log"
  assert_equals '["task.status","needs-decision"," pick a lamp colour"]' \
    "$(ledger_rows '[.event, .state, .text]')" "ledger rows right after the append"
  out=$(in_home "$ROOT/bin/fm-fleet-ledger.sh" capture 2>&1) || fail "backstop capture failed: $out"
  assert_equals 1 "$(wc -l < "$HOME_DIR/state/fleet-ledger.jsonl" | tr -d ' ')" \
    "ledger records after the backstop capture"
  pass "flag on: a worker's status command records its line at once, and the watcher backstop does not record it again"
}

test_worker_status_line_is_recorded_under_a_state_override() {
  local out state_dir
  make_case on-state-override on
  state_dir="$TMP_ROOT/on-state-override/elsewhere/state"
  mkdir -p "$HOME_DIR/data" "$state_dir"
  out=$(run_worker_command "$(worker_status_command blocked 'need a token' "$state_dir")" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals "blocked [at=1790000000]: need a token" "$(cat "$state_dir/$TASK.status")" "status log"
  assert_equals '["task.status","blocked"]' \
    "$(jq -c '[.event, .state]' "$state_dir/fleet-ledger.jsonl" 2>/dev/null)" \
    "ledger rows right after the append"
  pass "flag on, state override outside the home: the worker's status command records its line at once"
}

test_worker_status_line_is_recorded_under_a_relative_config_override() {
  local out
  make_case on-relative-config on
  mkdir -p "$HOME_DIR/data"
  out=$(cd "$PROJ_DIR" && run_worker_command \
    "$(worker_status_command needs-decision 'which lamp' "$HOME_DIR/state" config)" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals '["task.status","needs-decision"]' "$(ledger_rows '[.event, .state]')" \
    "ledger rows right after the append"
  pass "flag on, relative config override: a worker running elsewhere still records its line at once"
}

test_worker_status_command_fails_when_the_append_fails() {
  local out rc=0
  make_case on-append-fails on
  mkdir -p "$HOME_DIR/data" "$HOME_DIR/state/$TASK.status"
  out=$(run_worker_command "$(worker_status_command failed 'tests broke')" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "the worker status command succeeded although its append failed: $out"
  [ ! -e "$HOME_DIR/state/fleet-ledger.jsonl" ] || fail "a failed append still wrote a ledger record"
  pass "append failing: the worker's status command exits nonzero and records nothing"
}

test_worker_status_line_lands_when_the_ledger_fails() {
  local out
  make_case on-failing on
  mkdir -p "$HOME_DIR/data" "$HOME_DIR/state/fleet-ledger.jsonl"
  out=$(run_worker_command "$(worker_status_command failed 'tests broke')" 2>&1) \
    || fail "a ledger failure changed the worker status command's result: $out"
  assert_equals "" "$out" "worker status command output"
  assert_equals "failed [at=1790000000]: tests broke" \
    "$(cat "$HOME_DIR/state/$TASK.status")" "status log"
  rmdir "$HOME_DIR/state/fleet-ledger.jsonl"
  out=$(in_home "$ROOT/bin/fm-fleet-ledger.sh" capture 2>&1) || fail "backstop capture failed: $out"
  assert_equals '["task.status","failed"]' "$(ledger_rows '[.event, .state]')" \
    "ledger rows after the backstop capture"
  pass "ledger failing: the worker's status line still lands exactly, quietly, and the backstop records it later"
}

test_worker_status_line_with_the_flag_absent() {
  local out leftovers
  make_case off-immediate off
  mkdir -p "$HOME_DIR/data"
  out=$(run_worker_command "$(worker_status_command 'done' 'ready')" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals "" "$out" "worker status command output"
  assert_equals "done [at=1790000000]: ready" "$(cat "$HOME_DIR/state/$TASK.status")" "status log"
  leftovers=$(cd "$HOME_DIR/state" && find . -name '*fleet-ledger*')
  assert_equals "" "$leftovers" "ledger files with the flag absent"
  pass "flag off: the worker's status command is a plain append and leaves no ledger file, offset, or lock"
}

test_flag_off_writes_nothing() {
  local leftovers
  make_case off-lifecycle off
  run_lifecycle
  leftovers=$(cd "$HOME_DIR/state" && find . -name '*fleet-ledger*')
  assert_equals "" "$leftovers" "ledger files with the flag absent"
  pass "flag off: the whole lifecycle leaves no ledger file, offset, or lock"
}

test_flag_on_records_the_task_lifecycle
test_flag_on_records_a_pr_merge_once
test_flag_on_records_a_pr_registration
test_worker_status_line_is_recorded_when_written
test_worker_status_line_is_recorded_under_a_state_override
test_worker_status_line_is_recorded_under_a_relative_config_override
test_worker_status_command_fails_when_the_append_fails
test_worker_status_line_lands_when_the_ledger_fails
test_worker_status_line_with_the_flag_absent
test_flag_off_writes_nothing
test_task_finished_records_each_field
test_task_finished_is_null_without_sources
test_task_finished_prefers_the_task_record
test_task_finished_takes_the_item_of_the_record_without_one_in_the_contract
test_task_finished_takes_a_result_only_from_a_current_message_of_the_task
test_task_finished_refuses_incorrect_values
test_a_damaged_source_does_not_stop_the_cleanup
test_a_pipe_or_a_link_is_not_read
test_a_read_that_does_not_end_stops_at_the_limit
test_a_result_from_before_the_last_start_is_not_used
test_zero_bytes_in_the_record_do_not_hide_the_last_start
test_an_event_after_a_torn_line_starts_on_its_own_line
test_a_refused_start_writes_one_event
test_a_refused_login_has_only_a_fixed_text
test_a_refused_tenant_writes_no_account_folder
test_a_refused_start_writes_nothing_when_off_or_incorrect
test_a_lead_gets_no_task_finished
test_a_failed_finished_event_does_not_stop_the_cleanup
test_task_finished_sums_the_tokens_of_the_sessions
test_task_finished_has_null_tokens_for_each_condition
test_task_finished_counts_only_normal_files_inside_the_limit
test_task_finished_refuses_a_linked_parent_folder
test_task_finished_has_null_tokens_for_a_list_above_the_limit
test_a_session_that_a_second_process_continued_has_no_tokens
test_the_sessions_of_one_process_keep_their_tokens
test_task_finished_takes_the_account_from_the_sessions
