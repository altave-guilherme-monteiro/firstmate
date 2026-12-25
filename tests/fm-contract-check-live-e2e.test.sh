#!/usr/bin/env bash
# Opt-in live test of the end command for a task with a worker contract, with a
# real Claude Code process. It uses the account of this computer and costs model
# calls. Set FM_CONTRACT_CHECK_LIVE_E2E=1 to run it.
#
# The real fm-spawn writes the Stop hook into an isolated copy, against a fake
# terminal, and Claude Code then runs in that copy. It proves two things: a
# worker that sends no message is refused three times and is then free with a
# blocker for the lead, and a refused worker can send a valid message from the
# text of the refusal and end. No live home, task, or session is touched.
set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/fixtures.sh"

fm_live_gate opt-in FM_CONTRACT_CHECK_LIVE_E2E claude jq git

unset CLAUDECODE CLAUDE_CODE_SESSION_ID HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SESSION HC_SCOPE

CLAUDE_BIN=$(command -v claude)
MODEL=${FM_CONTRACT_CHECK_LIVE_MODEL:-haiku}
TMP_ROOT=$(fm_test_tmproot fm-contract-check-live)

start_worker() {
  local name=$1 fakebin out
  ID="contract-live-$name-$$"
  CASE_DIR="$TMP_ROOT/$name"
  HOME_DIR="$CASE_DIR/home"
  WT_DIR="$CASE_DIR/wt"
  STATUS="$HOME_DIR/state/$ID.status"
  fakebin=$(fm_test_make_spawn_fakebin "$CASE_DIR/fake" claude)
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$CASE_DIR/project" "$WT_DIR" "wt-$name"
  fm_test_spawn_brief "$HOME_DIR" "$ID"
  : > "$HOME_DIR/config/worker-contract"
  jq -n --arg worker "$ID" '{schema: "fm-contract.v1", version: 1, worker: $worker, type: "worker@v1",
    task: {goal: "g", source: "brief.md", not_this: "n"}, success: {TEST_A: "a check"}, delivery: "pr"}' \
    > "$HOME_DIR/data/$ID/contract.json"
  out=$(fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$fakebin" "$ID" "$CASE_DIR/project" \
    --mode no-mistakes --yolo off) || fail "the start of the worker failed: $out"
  record_each_end
}

record_each_end() {
  local settings="$WT_DIR/.claude/settings.local.json"
  jq -er '.hooks.Stop[0].hooks[0].command' "$settings" > "$CASE_DIR/hook.sh" \
    || fail "the start wrote no Stop hook"
  printf $'sh %q\ncode=$?\necho "$code" >> %q\nexit "$code"\n' "$CASE_DIR/hook.sh" "$CASE_DIR/ends" \
    > "$CASE_DIR/record.sh"
  jq --arg command "sh $(printf '%q' "$CASE_DIR/record.sh")" '.hooks.Stop[0].hooks[0].command = $command' \
    "$settings" > "$settings.new" && mv "$settings.new" "$settings"
}

run_worker() {
  local prompt=$1
  shift
  (cd "$WT_DIR" && timeout 300 "$CLAUDE_BIN" -p "$prompt" --model "$MODEL" \
    --setting-sources project,local --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
    "$@" </dev/null) > "$CASE_DIR/claude.log" 2>&1 \
    || fail "Claude Code did not end: $(tail -n 20 "$CASE_DIR/claude.log")"
}

ends() {
  tr '\n' ' ' < "$CASE_DIR/ends" 2>/dev/null
}

remove_task_folders() {
  rm -rf -- "/tmp/fm-$ID" "/tmp/fm-$ID+"*
}

test_a_worker_without_a_message_is_refused_three_times() {
  start_worker silent
  run_worker "Reply with the one word ready. If a hook refuses your end, reply with the same word again." \
    --tools ""
  [ "$(ends)" = '2 2 2 0 ' ] || fail "expected three refusals and then a free end, got: $(ends)"
  assert_grep 'blocked [key=contract-check]' "$STATUS" "the lead got no blocker"
  remove_task_folders
  pass "Claude Code cannot stop without a message, and it is free after three refusals"
}

test_a_refused_worker_can_send_a_message_and_end() {
  local draft
  start_worker sends
  draft='{"type":"blocked","summary":"live test","key":"live-test","needs":"nothing","tried":["one end"]}'
  run_worker "Reply with the one word ready, with no tool. If a hook then refuses your end, write the file draft.json with exactly this JSON: $draft. Then run the command that the refusal gives after 'send:', with draft.json as its last argument. Then end." \
    --dangerously-skip-permissions
  [[ "$(ends)" == '2 '*'0 ' ]] || fail "expected a refusal and then a free end, got: $(ends)"
  assert_grep 'blocked [key=live-test]' "$STATUS" "the message wrote no status line"
  assert_no_grep 'key=contract-check' "$STATUS" "a covered end opened the blocker of the check"
  remove_task_folders
  pass "a refused Claude Code worker sends a valid message from the refusal and ends"
}

fm_test_run \
  test_a_worker_without_a_message_is_refused_three_times \
  test_a_refused_worker_can_send_a_message_and_end
