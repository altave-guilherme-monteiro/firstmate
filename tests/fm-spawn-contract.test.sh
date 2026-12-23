#!/usr/bin/env bash
set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/fixtures.sh"
. "$ROOT/bin/fm-dod-lib.sh"

TMP_ROOT=$(cd "$(fm_test_tmproot fm-spawn-contract)" && pwd -P)

new_case() {
  ID=$1
  CASE="$TMP_ROOT/$ID"
  HOME_DIR="$CASE/home"
  WT="$CASE/wt"
  BRIEF="$HOME_DIR/data/$ID/brief.md"
  CONTRACT="$HOME_DIR/data/$ID/contract.json"
  LAUNCH_BRIEF="$HOME_DIR/data/$ID/launch-brief.md"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$CASE/project" "$WT" "wt-$ID"
  : > "$CASE/launch.log"
  fm_test_spawn_brief "$HOME_DIR" "$ID"
}

contract_json() {
  jq -n --arg worker "$ID" --arg delivery "$1" '{schema: "fm-contract.v1", version: 1, worker: $worker,
    type: "back-end@v1", task: {goal: "g", source: "brief.md", not_this: "n"},
    success: {TEST_A: "a check"}, delivery: $delivery}'
}

start() {
  local -a flags=(--scout)
  [ "$1" = scout ] || flags=(--mode "$1" --yolo off)
  FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$ID" "$CASE/project" "${flags[@]}"
}

shown_contract() {
  sed -n $'/^```json$/,/^```$/p' "$LAUNCH_BRIEF" | sed '1d;$d'
}

expect_refused() {
  local kind=$1 needle=$2 out rc
  out=$(start "$kind"); rc=$?
  expect_code 1 "$rc" "$ID: the start must be refused: $out"
  assert_contains "$out" "$needle" "$ID: the refusal gives no reason: $out"
  assert_absent "$HOME_DIR/state/$ID.meta" "$ID: a refused start wrote a task record"
  assert_absent "$LAUNCH_BRIEF" "$ID: a refused start wrote launch instructions"
  [ ! -s "$CASE/launch.log" ] || fail "$ID: a refused start started a worker"
}

test_a_valid_contract_is_shown_at_the_start() {
  local kind delivery out rc
  for kind in no-mistakes:pr direct-PR:pr local-only:branch scout:document; do
    delivery=${kind#*:}
    kind=${kind%:*}
    new_case "valid-$kind"
    contract_json "$delivery" > "$CONTRACT"
    out=$(start "$kind"); rc=$?
    expect_code 0 "$rc" "$kind: a valid contract must start: $out"
    assert_grep "$CONTRACT" "$LAUNCH_BRIEF" "$kind: the launch instructions do not name the contract"
    [ "$(shown_contract)" = "$(cat "$CONTRACT")" ] || fail "$kind: the launch instructions do not show the contract"
    assert_grep 'contract=1' "$HOME_DIR/state/$ID.meta" "$kind: the task record does not say that a contract exists"
  done
  pass "fm-spawn.sh: a valid contract is in the launch instructions"
}

test_a_start_without_a_contract_is_unchanged() {
  local out rc expected
  new_case no-contract
  out=$(start direct-PR); rc=$?
  expect_code 0 "$rc" "a start without a contract must succeed: $out"
  expected="$CASE/expected.md"
  { fm_brief_worker_role "$HOME_DIR/state" "$ID" "$ROOT" && printf '\n' && cat "$BRIEF"; } > "$expected"
  cmp "$expected" "$LAUNCH_BRIEF" || fail "the launch instructions changed without a contract"
  pass "fm-spawn.sh: a start without a contract is unchanged"
}

test_a_delivery_that_disagrees_is_refused() {
  local kind delivery
  for kind in direct-PR:branch local-only:pr no-mistakes:document scout:pr; do
    delivery=${kind#*:}
    kind=${kind%:*}
    new_case "disagrees-$kind"
    contract_json "$delivery" > "$CONTRACT"
    expect_refused "$kind" "contract.delivery"
  done
  pass "fm-spawn.sh: a delivery that disagrees with the delivery mode is refused"
}

test_an_invalid_contract_is_refused() {
  new_case not-json
  printf '{' > "$CONTRACT"
  expect_refused direct-PR "$CONTRACT"
  new_case empty-file
  : > "$CONTRACT"
  expect_refused direct-PR "contract: must be an object"
  new_case no-success
  contract_json pr | jq '.success = {}' > "$CONTRACT"
  expect_refused direct-PR "contract.success"
  new_case other-worker
  contract_json pr | jq '.worker = "other-task"' > "$CONTRACT"
  expect_refused direct-PR "contract.worker"
  new_case a-link
  contract_json pr > "$CASE/elsewhere.json"
  ln -s "$CASE/elsewhere.json" "$CONTRACT"
  expect_refused direct-PR "must be a regular file"
  new_case a-folder
  mkdir "$CONTRACT"
  expect_refused direct-PR "must be a regular file"
  pass "fm-spawn.sh: an invalid contract is refused before any launch file"
}

test_a_contract_that_the_start_would_read_differently_is_refused() {
  new_case nul-byte
  { contract_json pr; printf '\0'; } > "$CONTRACT"
  expect_refused direct-PR "has a NUL byte"
  new_case key-twice
  contract_json pr | sed 's/"delivery": "pr"/"delivery": "branch", "delivery": "pr"/' > "$CONTRACT"
  expect_refused direct-PR "a key is given two times"
  pass "fm-spawn.sh: a NUL byte or a key that is given two times is refused"
}

test_a_devops_contract_without_hosts_leaves_no_launch_file() {
  new_case devops-none
  contract_json pr | jq '.type = "devops@v1"' > "$CONTRACT"
  expect_refused direct-PR "named-host: refused."
  pass "fm-spawn.sh: the host refusal comes before the launch instructions"
}

test_a_valid_contract_is_shown_at_the_start
test_a_start_without_a_contract_is_unchanged
test_a_delivery_that_disagrees_is_refused
test_an_invalid_contract_is_refused
test_a_contract_that_the_start_would_read_differently_is_refused
test_a_devops_contract_without_hosts_leaves_no_launch_file
