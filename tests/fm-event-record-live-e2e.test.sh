#!/usr/bin/env bash
set -u

CHECKOUT=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P) || exit 1
. "$CHECKOUT/tests/fixtures.sh"

fm_live_gate opt-in FM_EVENT_RECORD_LIVE_E2E claude jq git

unset CLAUDECODE CLAUDE_CODE_SESSION_ID HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SESSION HC_SCOPE FM_TASK_ID FM_TASK_INBOX

CLAUDE_BIN=$(command -v claude)
MODEL=${FM_EVENT_RECORD_LIVE_MODEL:-haiku}
ACCOUNT_FOLDER=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
TMP_ROOT=$(fm_test_tmproot fm-event-record-live)
ID="event-record-live-$$"
HOME_DIR="$TMP_ROOT/home"
PROJ_DIR="$TMP_ROOT/sample"
WT_DIR="$TMP_ROOT/wt"

in_home() {
  env FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" HOME="$HOME_DIR/user-home" CLAUDE_CONFIG_DIR='' \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$WT_DIR" TMUX="fake,1,0" PATH="$FAKEBIN:$PATH" "$@"
}

start_worker() {
  local out
  FAKEBIN=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake" claude)
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$PROJ_DIR" "$WT_DIR" "fm/$ID"
  fm_test_spawn_brief "$HOME_DIR" "$ID" "Send the prepared result of this invented task."
  : > "$HOME_DIR/config/fleet-ledger"
  : > "$HOME_DIR/config/worker-contract"
  printf 'manual\n' > "$HOME_DIR/config/backlog-backend"
  printf 'personal %s\n' "$ACCOUNT_FOLDER" > "$HOME_DIR/config/account-labels"
  jq -n --arg worker "$ID" '{schema: "fm-contract.v1", version: 1, worker: $worker, type: "back-end@v1",
    item: "work/items/invented-item", record: {tenant: "personal"},
    task: {goal: "Send one prepared result", source: "brief.md", not_this: "No other change"},
    success: {TEST_A: "The result is sent"}, delivery: "branch"}' > "$HOME_DIR/data/$ID/contract.json"
  out=$(fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN" "$ID" "$PROJ_DIR" \
    --mode local-only --yolo off --effort low) || fail "the start of the worker failed: $out"
}

prepare_result() {
  printf 'invented\n' > "$WT_DIR/invented.txt"
  git -C "$WT_DIR" add invented.txt
  git -C "$WT_DIR" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm 'invented change'
  jq -n --arg head "$(git -C "$WT_DIR" rev-parse HEAD)" '{type: "result", summary: "The invented result",
    delivery: "the task branch", head: $head, success: {TEST_A: {state: "pass", proof: "the message was sent"}},
    skills_used: [], open: [],
    lesson: {text: "An invented lesson of the live test of the event record", evidence: "https://example.com/runs/1"}}' \
    > "$TMP_ROOT/draft.json"
  printf 'FM_HOME=%q %q %q <%q\n' "$HOME_DIR" "$CHECKOUT/bin/fm-message.sh" "$ID" "$TMP_ROOT/draft.json" \
    > "$TMP_ROOT/send.sh"
  printf 'FM_HOME=%q %q %q %q\n' "$HOME_DIR" "$CHECKOUT/bin/fm-message.sh" "$ID" "$TMP_ROOT/draft.json" \
    > "$TMP_ROOT/send.sh"
}

run_worker() {
  (cd "$WT_DIR" && timeout 300 "$CLAUDE_BIN" \
    -p "Run exactly this command one time: bash $TMP_ROOT/send.sh . Then reply with the one word done. Do nothing else." \
    --model "$MODEL" --setting-sources project,local --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
    --allowedTools "Bash(bash $TMP_ROOT/send.sh)" </dev/null) > "$TMP_ROOT/claude.log" 2>&1 \
    || fail "Claude Code did not end: $(tail -n 20 "$TMP_ROOT/claude.log")"
  [ -f "$HOME_DIR/data/$ID/result.json" ] \
    || fail "the worker sent no result: $(tail -n 20 "$TMP_ROOT/claude.log")"
}

complete_task() {
  local out
  printf 'local_done_head=%s\n' "$(git -C "$WT_DIR" rev-parse HEAD)" >> "$HOME_DIR/state/$ID.meta"
  out=$(in_home "$CHECKOUT/bin/fm-merge-local.sh" "$ID" 2>&1) || fail "the local merge failed: $out"
  out=$(in_home "$CHECKOUT/bin/fm-teardown.sh" "$ID" 2>&1) || fail "the cleanup failed: $out"
  rm -rf -- "/tmp/fm-$ID" "/tmp/fm-$ID+"*
}

assert_field() {
  jq -e "$1" <<< "$FINISHED" >/dev/null || fail "the field is not correct ($1): $FINISHED"
}

test_one_completed_task_has_all_fields() {
  start_worker
  prepare_result
  run_worker
  complete_task
  FINISHED=$(jq -c 'select(.event == "task.finished")' "$HOME_DIR/state/fleet-ledger.jsonl")
  assert_field 'keys == ["account", "effort", "event", "item", "lesson", "machine", "of", "result", "task", "tenant", "tokens", "ts", "type", "v"]'
  assert_field '.type == "back-end@v1"'
  assert_field '.tenant == "personal"'
  assert_field '.item == "work/items/invented-item"'
  assert_field '.effort == "low"'
  assert_field '.machine | type == "string" and length > 0'
  assert_field '.account == "personal"'
  assert_field '.tokens | [.input, .output, .cache_read, .cache_write] | all(type == "number") and add > 0'
  assert_field '.result == "pass"'
  assert_field '.of == null'
  assert_field '.lesson.evidence == "https://example.com/runs/1"'
  pass "$("$CLAUDE_BIN" --version), model $MODEL: one completed task has all fields, tokens $(jq -c .tokens <<< "$FINISHED")"
}

fm_test_run test_one_completed_task_has_all_fields
