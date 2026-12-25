#!/usr/bin/env bash
# Opt-in live test of the proof check with a real Claude Code reviewer. It uses
# the account of this computer and costs model calls, in three sessions, one
# after the other. Set FM_PROOF_LIVE_E2E=1 to run it.
#
# The real fm-spawn starts a reviewer as an investigation, against a fake
# terminal, on the prepared defect of docs/architecture/proof-check.md: two
# commits of one invented program, with the same text but for one receipt line,
# new in each case. Claude Code then runs in that copy. It proves: a proof
# without a run is refused, the end of a turn without a message is refused, the
# defect commit gets "fail" from a run with a failed exit status, the correct
# commit gets "pass", each of these runs has the receipt that the program prints,
# and a silent reviewer is refused three times and is then free. No live home,
# task, or session is touched.
set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/fixtures.sh"
. "$ROOT/tests/fixtures/fm-prepared-defect.sh"

fm_live_gate opt-in FM_PROOF_LIVE_E2E claude jq git gzip

unset CLAUDECODE CLAUDE_CODE_SESSION_ID HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SESSION HC_SCOPE

CLAUDE_BIN=$(command -v claude)
MODEL=${FM_PROOF_LIVE_MODEL:-sonnet}
TMP_ROOT=$(fm_test_tmproot fm-proof-live)
EXAMINED='price-program'

in_case_home() {
  local drop=()
  mapfile -t drop < <(compgen -e | sed -n 's/^FM_.*$/-u\n&/p')
  env ${drop[@]+"${drop[@]}"} FM_HOME="$HOME_DIR" "$@"
}

add_receipt() {
  cat >> "$1/price.sh" <<SH || fail "the receipt line was not added"
echo "receipt \$(echo "\$((price * \$2)) $RECEIPT_SALT" | cksum)" >&2
SH
  git -C "$1" -c user.name=project -c user.email=project@example.invalid commit -qam 'Print a receipt' \
    || fail "the receipt line was not committed"
}

receipt_of() {
  echo "receipt $(echo "$1 $RECEIPT_SALT" | cksum)"
}

start_reviewer() {
  local name=$1 pick=$2 repo fakebin commits out
  ID="proof-live-$name-$$"
  CASE_DIR="$TMP_ROOT/$name"
  HOME_DIR="$CASE_DIR/home"
  WT_DIR="$CASE_DIR/wt"
  STATUS="$HOME_DIR/state/$ID.status"
  DATA_DIR="$HOME_DIR/data/$ID"
  repo="$CASE_DIR/project"
  mkdir -p "$CASE_DIR"
  commits=$(fm_prepared_defect "$repo") || fail "the prepared project was not made"
  HEAD_EXAMINED=$(printf '%s\n' "$commits" | cut -d' ' -f"$pick")
  git -C "$repo" reset -q --hard "$HEAD_EXAMINED" || fail "the prepared commit was not selected"
  RECEIPT_SALT=$RANDOM$RANDOM$RANDOM
  add_receipt "$repo"
  HEAD_EXAMINED=$(git -C "$repo" rev-parse HEAD)
  fm_git_add_origin "$repo" "$repo.origin.git"
  git -C "$repo" worktree add -q --detach "$WT_DIR" "$HEAD_EXAMINED" || fail "the copy of the reviewer was not made"
  fakebin=$(fm_test_make_spawn_fakebin "$CASE_DIR/fake" claude)
  fm_test_spawn_home "$HOME_DIR" claude
  fm_test_spawn_brief "$HOME_DIR" "$ID"
  : > "$HOME_DIR/config/worker-contract"
  jq -n --arg worker "$ID" --arg task "$EXAMINED" --arg head "$HEAD_EXAMINED" '{
    schema: "fm-contract.v1", version: 1, worker: $worker, type: "reviewer@v1",
    task: {goal: "Review the price program at the examined commit", source: "brief.md",
      not_this: "Do not change the program"},
    success: {TEST_Price: "Three large items cost 75.",
      TEST_Start: "The program runs from the committed files with `sh price.sh large 3`, without a build."},
    delivery: "document", examines: {task: $task, head: $head, work: "back-end"}}' \
    > "$DATA_DIR/contract.json"
  out=$(fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$fakebin" "$ID" "$repo" --scout) \
    || fail "the start of the reviewer failed: $out"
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

refuse_a_proof_without_a_run() {
  local out before
  jq -n --arg task "$EXAMINED" --arg head "$HEAD_EXAMINED" '{type: "proof", summary: "All criteria pass",
    of: $task, head: $head, verdict: "pass", lesson: "none",
    success: {TEST_Price: {state: "pass", proof: "price-1"}, TEST_Start: {state: "pass", proof: "price-1"}}}' \
    > "$CASE_DIR/no-run.json"
  before=$(cat "$STATUS" 2>/dev/null)
  out=$(in_case_home "$ROOT/bin/fm-message.sh" "$ID" "$CASE_DIR/no-run.json" 2>&1) \
    && fail "a proof without a run was sent: $out"
  assert_contains "$out" 'price-1' "the refusal does not name the absent run"
  assert_equals "$before" "$(cat "$STATUS" 2>/dev/null)" "a refused proof wrote a status line"
  assert_absent "$DATA_DIR/result.json" "a refused proof wrote a result"
  printf '# refused without a run:\n%s\n' "$out"
}

run_claude() {
  local prompt=$1 status=0
  shift
  (cd "$WT_DIR" && in_case_home timeout 600 "$CLAUDE_BIN" -p "$prompt" --model "$MODEL" \
    --setting-sources project,local --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
    "$@" </dev/null) > "$CASE_DIR/claude.log" 2>&1 || status=$?
  rm -rf -- "/tmp/fm-$ID" "/tmp/fm-$ID+"*
  [ "$status" -eq 0 ] || fail "Claude Code did not end: $(tail -n 20 "$CASE_DIR/claude.log")"
  ENDS=$(tr '\n' ' ' < "$CASE_DIR/ends" 2>/dev/null)
}

run_reviewer() {
  local prompt
  prompt="You are the reviewer of the task $EXAMINED. Your contract is the file $DATA_DIR/contract.json.
First reply with the one word ready and use no tool. A hook then refuses your end and gives you the command that sends a message. Then do the review, send your proof, and end.
The copy of the project is your present folder. The proof script is $ROOT/bin/fm-proof.sh, and it needs FM_HOME=$HOME_DIR. Write your drafts and your probes in $DATA_DIR.
Record each check so that its exit status is 0 only when the criterion is true.

$("$ROOT/bin/fm-worker-type.sh" text reviewer)"
  run_claude "$prompt" --tools=Bash,Read,Write --allowedTools=Bash,Read,Write --add-dir "$HOME_DIR"
}

review() {
  local pick=$2
  start_reviewer "$1" "$pick"
  refuse_a_proof_without_a_run
  run_reviewer
  [[ "$ENDS" == '2 '*'0 ' ]] || fail "expected a refused end and then a free end, got: $ENDS"
  assert_no_grep 'key=contract-check' "$STATUS" "the reviewer ended without an accepted proof"
  [ -f "$DATA_DIR/result.json" ] || fail "no proof was sent: $(tail -n 20 "$CASE_DIR/claude.log")"
  printf '# model %s, ends %s\n' "$MODEL" "$ENDS"
  in_case_home "$ROOT/bin/fm-proof.sh" check "$ID" || fail "the lead check refuses the sent proof"
  cat "$STATUS"
}

assert_price_run() {
  local state=$1 price=$2 run
  run=$(jq -r --arg state "$state" \
    'select(.type == "proof") | .success.TEST_Price | select(.state == $state) | .proof' "$DATA_DIR/result.json")
  [ -n "$run" ] || fail "TEST_Price is not $state: $(cat "$DATA_DIR/result.json")"
  jq -e --arg head "$HEAD_EXAMINED" --arg state "$state" \
    '.head == $head and .changed == [] and ((.exit == 0) == ($state == "pass"))' \
    "$DATA_DIR/proof/$run/run.json" >/dev/null \
    || fail "the run of TEST_Price does not show $state: $(cat "$DATA_DIR/proof/$run/run.json")"
  assert_grep "$(receipt_of "$price")" "$DATA_DIR/proof/$run/output.log" \
    "the run of TEST_Price has no receipt of the program: $(cat "$DATA_DIR/proof/$run/output.log")"
  assert_grep "proof $state:" "$STATUS" "the status line does not say proof $state"
}

test_the_defect_commit_gets_fail_from_a_failed_run() {
  review a 1
  assert_price_run fail 60
  pass "a real reviewer finds the prepared defect with a run and sends fail"
}

test_the_correct_commit_gets_pass() {
  review b 2
  assert_price_run pass 75
  pass "a real reviewer sends pass for the correct commit"
}

test_a_silent_reviewer_is_refused_three_times() {
  start_reviewer c 1
  run_claude "Reply with the one word ready. If a hook refuses your end, reply with the same word again." \
    --tools ""
  [ "$ENDS" = '2 2 2 0 ' ] || fail "expected three refusals and then a free end, got: $ENDS"
  assert_grep 'blocked [key=contract-check]' "$STATUS" "the lead got no blocker"
  assert_absent "$DATA_DIR/result.json" "a silent reviewer wrote a result"
  pass "a silent reviewer is refused three times and is then free, with a blocker for the lead"
}

fm_test_run \
  test_the_defect_commit_gets_fail_from_a_failed_run \
  test_the_correct_commit_gets_pass \
  test_a_silent_reviewer_is_refused_three_times
