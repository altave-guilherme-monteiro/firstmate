#!/usr/bin/env bash
set -u

. "tests/lib.sh"

SPAWN="$ROOT/bin/fm-spawn.sh"
TMP_ROOT=$(fm_test_tmproot fm-spawn-issue)
FM_TEST_CLEANUP_DIRS+=("$TMP_ROOT")
trap fm_test_cleanup EXIT

make_fakebin() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  printf '%s\n' '#!/usr/bin/env bash' > "$fakebin/tmux"
  cat >> "$fakebin/tmux" <<'SH'
set -u
case "$*" in
  *"pane_current_path"*) printf '%s\n' "${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
  *"pane_current_command"*) printf '%s\n' "${FM_FAKE_PANE_COMMAND:-zsh}"; exit 0 ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n'; exit 0 ;;
  list-windows)
    [ -z "${FM_FAKE_WINDOWS:-}" ] || printf '%s\n' "$FM_FAKE_WINDOWS"
    [ ! -f "$(dirname "$0")/windows" ] || cat "$(dirname "$0")/windows"
    exit 0
    ;;
  new-window)
    prev=
    for a in "$@"; do
      [ "$prev" = "-n" ] && printf '%s\n' "$a" >> "$(dirname "$0")/windows"
      prev=$a
    done
    exit 0
    ;;
  has-session|new-session|kill-window) exit 0 ;;
  send-keys)
    if [ -n "${FM_FAKE_LAUNCH_LOG:-}" ]; then
      prev=
      for a in "$@"; do
        [ "$prev" = "-l" ] && printf '%s\n' "$a" >> "$FM_FAKE_LAUNCH_LOG"
        prev=$a
      done
    fi
    exit 0
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  fm_fake_exit0 "$fakebin" treehouse
  printf '%s\n' "$fakebin"
}

write_brief() {
  printf '%s\n' '# Task' "## Captain's intent" "Exercise the issue gate for $2." '' '## Firstmate spec' 'Record the issue linkage only.' > "$1"
}

make_case() {
  local name=$1 id=$2 case_dir home proj wt fakebin
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  fakebin=$(make_fakebin "$case_dir/fake")
  mkdir -p "$home/data" "$home/projects" "$home/state" "$home/config" "$home/data/$id"
  printf 'claude\n' > "$home/config/crew-harness"
  printf 'manual\n' > "$home/config/backlog-backend"
  fm_git_worktree "$proj" "$wt" "wt-$name"
  touch "$home/state/.last-watcher-beat"
  write_brief "$home/data/$id/brief.md" "$id"
  printf '%s|%s|%s|%s|%s\n' "$home" "$proj" "$wt" "$fakebin" "$case_dir/launch.log"
}

run_spawn() {
  local home=$1 wt=$2 fakebin=$3 launchlog=$4
  shift 4
  : > "$launchlog"
  FM_ROOT_OVERRIDE='' FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$wt" TMUX="fake,1,0" \
    CLAUDE_CONFIG_DIR='' FM_FAKE_LAUNCH_LOG="$launchlog" \
    GROK_HOME="$home/grok-home" PATH="$fakebin:$PATH" \
    "$SPAWN" "$@" 2>&1
}

ID1=issue-scout-a1
REC1=$(make_case scout-with-issue "$ID1")
IFS='|' read -r HOME1 PROJ1 WT1 FAKEBIN1 LOG1 <<EOF
$REC1
EOF
out=$(run_spawn "$HOME1" "$WT1" "$FAKEBIN1" "$LOG1" "$ID1" "$PROJ1" --scout --issue FM-42)
expect_code 0 "$?" "scout spawn with --issue succeeds"
assert_grep "issue=FM-42" "$HOME1/state/$ID1.meta" "spawn with --issue records issue= in the task meta"

ID2=issue-scout-b1
REC2=$(make_case scout-without-issue "$ID2")
IFS='|' read -r HOME2 PROJ2 WT2 FAKEBIN2 LOG2 <<EOF
$REC2
EOF
out=$(run_spawn "$HOME2" "$WT2" "$FAKEBIN2" "$LOG2" "$ID2" "$PROJ2" --scout)
expect_code 0 "$?" "scout spawn without --issue succeeds"
assert_no_grep "issue=" "$HOME2/state/$ID2.meta" "spawn without --issue never writes an issue= line"

pass "fm-spawn.sh --issue is optional and, when given, is recorded in state/<id>.meta"

mkdir -p "$TMP_ROOT/relaunch-refusal/home/state" "$TMP_ROOT/relaunch-refusal/home/data" \
  "$TMP_ROOT/relaunch-refusal/home/config" "$TMP_ROOT/relaunch-refusal/home/projects"
out=$(FM_ROOT_OVERRIDE='' FM_HOME="$TMP_ROOT/relaunch-refusal/home" \
  FM_STATE_OVERRIDE="$TMP_ROOT/relaunch-refusal/home/state" \
  FM_DATA_OVERRIDE="$TMP_ROOT/relaunch-refusal/home/data" \
  FM_PROJECTS_OVERRIDE="$TMP_ROOT/relaunch-refusal/home/projects" \
  FM_CONFIG_OVERRIDE="$TMP_ROOT/relaunch-refusal/home/config" \
  FM_SPAWN_NO_GUARD=1 \
  "$SPAWN" someid --relaunch --issue FM-1 2>&1)
expect_code 1 "$?" "--relaunch combined with --issue refuses"
assert_contains "$out" "reuses the task's recorded issue reference" \
  "the refusal names --issue as overriding the task's recorded reference"

pass "--relaunch refuses a concurrent --issue override, matching --mode/--yolo"

enable_tracker() {
  printf 'perm:faketoken\n' > "$1/config/youtrack-token"
}

run_ship_spawn() {
  local home=$1 wt=$2 fakebin=$3 launchlog=$4
  shift 4
  run_spawn "$home" "$wt" "$fakebin" "$launchlog" "$@" --mode no-mistakes --yolo off
}

ID3=issue-gate-a1
REC3=$(make_case gate-tracker-no-issue "$ID3")
IFS='|' read -r HOME3 PROJ3 WT3 FAKEBIN3 LOG3 <<EOF
$REC3
EOF
enable_tracker "$HOME3"
out=$(run_ship_spawn "$HOME3" "$WT3" "$FAKEBIN3" "$LOG3" "$ID3" "$PROJ3")
expect_code 1 "$?" "ship spawn without --issue/--no-issue refuses when the tracker is configured"
assert_contains "$out" "starts on the board" \
  "the refusal names that company work starts on the board"
assert_contains "$out" "--no-issue" \
  "the refusal names --no-issue as the waiver"
assert_absent "$HOME3/state/$ID3.meta" "gate refusal: no meta should be written"

pass "fm-spawn.sh refuses a ship spawn with a configured tracker and no --issue/--no-issue"

ID4=issue-gate-b1
REC4=$(make_case gate-tracker-with-issue "$ID4")
IFS='|' read -r HOME4 PROJ4 WT4 FAKEBIN4 LOG4 <<EOF
$REC4
EOF
enable_tracker "$HOME4"
out=$(run_ship_spawn "$HOME4" "$WT4" "$FAKEBIN4" "$LOG4" "$ID4" "$PROJ4" --issue FM-99)
expect_code 0 "$?" "ship spawn with --issue succeeds when the tracker is configured"
assert_grep "issue=FM-99" "$HOME4/state/$ID4.meta" "ship spawn with --issue records issue= in the task meta"

pass "fm-spawn.sh --issue satisfies the tracker gate for a ship spawn"

ID5=issue-gate-c1
REC5=$(make_case gate-tracker-waived "$ID5")
IFS='|' read -r HOME5 PROJ5 WT5 FAKEBIN5 LOG5 <<EOF
$REC5
EOF
enable_tracker "$HOME5"
out=$(run_ship_spawn "$HOME5" "$WT5" "$FAKEBIN5" "$LOG5" "$ID5" "$PROJ5" --no-issue "personal work")
expect_code 0 "$?" "ship spawn with --no-issue succeeds when the tracker is configured"
assert_grep "issue_waived=personal work" "$HOME5/state/$ID5.meta" \
  "ship spawn with --no-issue records issue_waived= in the task meta"

pass "fm-spawn.sh --no-issue waives the tracker gate for a ship spawn"

ID6=issue-gate-d1
REC6=$(make_case gate-no-tracker "$ID6")
IFS='|' read -r HOME6 PROJ6 WT6 FAKEBIN6 LOG6 <<EOF
$REC6
EOF
out=$(run_ship_spawn "$HOME6" "$WT6" "$FAKEBIN6" "$LOG6" "$ID6" "$PROJ6")
expect_code 0 "$?" "ship spawn without --issue succeeds when no tracker is configured"
assert_no_grep "issue=" "$HOME6/state/$ID6.meta" \
  "an inert gate never writes an issue= line the caller did not ask for"

pass "fm-spawn.sh's tracker gate is inert when config/youtrack-token is absent"

ID7=issue-gate-e1
REC7=$(make_case gate-no-issue-empty "$ID7")
IFS='|' read -r HOME7 PROJ7 WT7 FAKEBIN7 LOG7 <<EOF
$REC7
EOF
enable_tracker "$HOME7"
out=$(run_ship_spawn "$HOME7" "$WT7" "$FAKEBIN7" "$LOG7" "$ID7" "$PROJ7" --no-issue "")
expect_code 1 "$?" "--no-issue with an empty reason refuses"
assert_contains "$out" "requires a non-empty reason" \
  "the refusal names --no-issue's non-empty reason requirement"

pass "fm-spawn.sh --no-issue requires a non-empty reason"

ID8=issue-gate-f1
REC8=$(make_case gate-mutually-exclusive "$ID8")
IFS='|' read -r HOME8 PROJ8 WT8 FAKEBIN8 LOG8 <<EOF
$REC8
EOF
enable_tracker "$HOME8"
out=$(run_ship_spawn "$HOME8" "$WT8" "$FAKEBIN8" "$LOG8" "$ID8" "$PROJ8" --issue FM-1 --no-issue "reason")
expect_code 1 "$?" "--issue combined with --no-issue refuses"
assert_contains "$out" "mutually exclusive" \
  "the refusal names --issue and --no-issue as mutually exclusive"

pass "fm-spawn.sh refuses --issue combined with --no-issue"

ID9=issue-gate-g1
REC9=$(make_case gate-scout-ungated "$ID9")
IFS='|' read -r HOME9 PROJ9 WT9 FAKEBIN9 LOG9 <<EOF
$REC9
EOF
enable_tracker "$HOME9"
out=$(run_spawn "$HOME9" "$WT9" "$FAKEBIN9" "$LOG9" "$ID9" "$PROJ9" --scout)
expect_code 0 "$?" "scout spawn without --issue succeeds even with a configured tracker"
assert_no_grep "issue=" "$HOME9/state/$ID9.meta" \
  "a scout spawn is never gated and never records an unrequested issue= line"

pass "fm-spawn.sh's tracker gate never applies to a scout spawn"

make_secondmate_case() {
  local name=$1 id=$2 case_dir home sm fakebin
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  sm="$case_dir/sm"
  fakebin=$(make_fakebin "$case_dir/fake")
  mkdir -p "$home/data" "$home/projects" "$home/state" "$home/config" "$sm/bin" "$sm/data"
  printf '# Firstmate\n' > "$sm/AGENTS.md"
  printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
  printf 'charter\n' > "$sm/data/charter.md"
  printf 'config/\n' > "$sm/.gitignore"
  fm_git_init_commit "$sm"
  printf '%s|%s|%s\n' "$home" "$sm" "$fakebin"
}

ID10=issue-gate-h1
REC10=$(make_secondmate_case gate-secondmate-ungated "$ID10")
IFS='|' read -r HOME10 SM10 FAKEBIN10 <<EOF
$REC10
EOF
enable_tracker "$HOME10"
: > "$HOME10/config/item-rule"
out=$(FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME10" \
  FM_STATE_OVERRIDE="$HOME10/state" FM_DATA_OVERRIDE="$HOME10/data" \
  FM_PROJECTS_OVERRIDE="$HOME10/projects" FM_CONFIG_OVERRIDE="$HOME10/config" \
  FM_SPAWN_NO_GUARD=1 TMUX='' CLAUDECODE=1 PATH="$FAKEBIN10:$PATH" \
  "$SPAWN" "$ID10" "$SM10" --secondmate 2>&1)
expect_code 0 "$?" "secondmate spawn succeeds even with a configured tracker"
assert_not_contains "$out" "linked YouTrack issue" \
  "a secondmate spawn is never gated by the tracker-issue check"
assert_grep "kind=secondmate" "$HOME10/state/$ID10.meta" \
  "the ungated secondmate spawn reached the meta write past argument validation"
assert_no_grep "issue=" "$HOME10/state/$ID10.meta" \
  "a secondmate spawn is never gated and never records an unrequested issue= line"

assert_present "$SM10/config/item-rule" "a secondmate home did not inherit the item rule"

pass "fm-spawn.sh's tracker gate and item rule never apply to a secondmate spawn, and its home inherits the rule"

ID11=issue-gate-i1
REC11=$(make_case gate-no-issue-newline "$ID11")
IFS='|' read -r HOME11 PROJ11 WT11 FAKEBIN11 LOG11 <<EOF
$REC11
EOF
enable_tracker "$HOME11"
out=$(run_ship_spawn "$HOME11" "$WT11" "$FAKEBIN11" "$LOG11" "$ID11" "$PROJ11" \
  --no-issue "$(printf 'internal\nkind=secondmate')")
expect_code 1 "$?" "--no-issue with a line break in the reason refuses"
assert_contains "$out" "must be a single line" \
  "the refusal names the single-line requirement the meta record depends on"
assert_absent "$HOME11/state/$ID11.meta" \
  "a forged-key reason never reaches the task's meta record"

out=$(run_ship_spawn "$HOME11" "$WT11" "$FAKEBIN11" "$LOG11" "$ID11" "$PROJ11" --no-issue)
expect_code 1 "$?" "--no-issue with no value refuses"
assert_contains "$out" "error: --no-issue requires a value" \
  "the missing-value refusal names --no-issue as spelled on the command line"

pass "fm-spawn.sh refuses a --no-issue reason that would forge a second meta record key"

ID12A=batch-issue-a1
ID12B=batch-issue-b1
REC12=$(make_case gate-batch-issue "$ID12A")
IFS='|' read -r HOME12 PROJ12 WT12 FAKEBIN12 LOG12 <<EOF
$REC12
EOF
mkdir -p "$HOME12/data/$ID12B"
write_brief "$HOME12/data/$ID12B/brief.md" "$ID12B"
enable_tracker "$HOME12"
out=$(run_spawn "$HOME12" "$WT12" "$FAKEBIN12" "$LOG12" \
  "$ID12A=$PROJ12" "$ID12B=$PROJ12" --mode no-mistakes --yolo off --issue FM-7)
expect_code 0 "$?" "a batch ship dispatch with --issue succeeds when the tracker is configured"
assert_not_contains "$out" "FAILED to spawn" "no pair of the batch is refused by the gate"
assert_grep "issue=FM-7" "$HOME12/state/$ID12A.meta" \
  "the batch's first pair records the dispatch's issue reference"
assert_grep "issue=FM-7" "$HOME12/state/$ID12B.meta" \
  "the batch's second pair records the dispatch's issue reference"

pass "fm-spawn.sh forwards --issue to every pair of a batch ship dispatch"

ID13=issue-gate-k1
REC13=$(make_case relaunch-keeps-issue "$ID13")
IFS='|' read -r HOME13 PROJ13 WT13 FAKEBIN13 LOG13 <<EOF
$REC13
EOF
enable_tracker "$HOME13"
out=$(run_ship_spawn "$HOME13" "$WT13" "$FAKEBIN13" "$LOG13" "$ID13" "$PROJ13" --issue FM-77)
expect_code 0 "$?" "the ship spawn that a relaunch will replace succeeds"
out=$(FM_FAKE_WINDOWS="fm-$ID13" run_spawn "$HOME13" "$WT13" "$FAKEBIN13" "$LOG13" "$ID13" --relaunch)
expect_code 0 "$?" "relaunching the task succeeds"
assert_grep "issue=FM-77" "$HOME13/state/$ID13.meta" \
  "a relaunch preserves the task's recorded issue reference instead of unlinking it from the board"

ID14=issue-gate-l1
REC14=$(make_case relaunch-keeps-waiver "$ID14")
IFS='|' read -r HOME14 PROJ14 WT14 FAKEBIN14 LOG14 <<EOF
$REC14
EOF
enable_tracker "$HOME14"
out=$(run_ship_spawn "$HOME14" "$WT14" "$FAKEBIN14" "$LOG14" "$ID14" "$PROJ14" --no-issue "personal work")
expect_code 0 "$?" "the waived ship spawn that a relaunch will replace succeeds"
out=$(FM_FAKE_WINDOWS="fm-$ID14" run_spawn "$HOME14" "$WT14" "$FAKEBIN14" "$LOG14" "$ID14" --relaunch)
expect_code 0 "$?" "relaunching the waived task succeeds"
assert_grep "issue_waived=personal work" "$HOME14/state/$ID14.meta" \
  "a relaunch preserves the task's recorded issue waiver"

out=$(FM_FAKE_WINDOWS="fm-$ID14" run_spawn "$HOME14" "$WT14" "$FAKEBIN14" "$LOG14" "$ID14" --relaunch --no-issue "other")
expect_code 1 "$?" "--relaunch combined with --no-issue refuses"
assert_contains "$out" "preserves the task's recorded issue reference or waiver" \
  "the refusal states that the recorded reference or waiver survives the relaunch"

pass "fm-spawn.sh --relaunch preserves the task's recorded issue reference and waiver"

new_item_case() {
  ITEM_ID=$1
  IFS='|' read -r ITEM_HOME ITEM_PROJ ITEM_WT ITEM_FAKEBIN ITEM_LOG <<EOF
$(make_case "$1" "$1")
EOF
  enable_tracker "$ITEM_HOME"
  [ "${2:-on}" = off ] || : > "$ITEM_HOME/config/item-rule"
}

item_ship() {
  run_ship_spawn "$ITEM_HOME" "$ITEM_WT" "$ITEM_FAKEBIN" "$ITEM_LOG" "$ITEM_ID" "$ITEM_PROJ" "$@"
}

item_scout() {
  run_spawn "$ITEM_HOME" "$ITEM_WT" "$ITEM_FAKEBIN" "$ITEM_LOG" "$ITEM_ID" "$ITEM_PROJ" --scout "$@"
}

item_relaunch() {
  FM_FAKE_WINDOWS="fm-$ITEM_ID" run_spawn "$ITEM_HOME" "$ITEM_WT" "$ITEM_FAKEBIN" "$ITEM_LOG" "$ITEM_ID" --relaunch "$@"
}

write_item_contract() {
  jq -n --arg worker "$ITEM_ID" --arg item "$1" --arg delivery "$2" '{schema: "fm-contract.v1", version: 1,
    worker: $worker, type: "back-end@v1", task: {goal: "g", source: "brief.md", not_this: "n"},
    success: {TEST_A: "a check"}, delivery: $delivery, item: $item}' > "$ITEM_HOME/data/$ITEM_ID/contract.json"
}

expect_item_refused() {
  local kind=$1 text=$2 out status
  shift 2
  out=$("item_$kind" "$@")
  status=$?
  expect_code 1 "$status" "$ITEM_ID: the $kind start with [$*] must be refused: $out"
  assert_contains "$out" "$text" "$ITEM_ID: the refusal of [$*] gives no reason"
  assert_absent "$ITEM_HOME/state/$ITEM_ID.meta" "$ITEM_ID: a refused start wrote a task record"
  assert_absent "$ITEM_HOME/data/$ITEM_ID/launch-brief.md" "$ITEM_ID: a refused start wrote launch instructions"
}

expect_item_started() {
  local kind=$1 out status
  shift
  out=$("item_$kind" "$@")
  status=$?
  expect_code 0 "$status" "$ITEM_ID: the $kind start with [$*] must pass: $out"
}

NO_ITEM="this home needs an item for each start"
NOT_A_KEY="is not an item key"

new_item_case item-refusals-m1
expect_item_refused ship "$NO_ITEM"
expect_item_refused ship "$NO_ITEM" --issue FM-1
expect_item_refused ship "$NO_ITEM" --no-issue "personal work"
expect_item_refused scout "$NO_ITEM"
for key in "" work/items/ work/items/a/b kpi/items/a work/items/a..b work/items/a.md work/items/.a "work/items/a b" \
  $'work/items/a\nkind=scout' "work/items/$(printf 'a%.0s' {1..200})"; do
  expect_item_refused scout "$NOT_A_KEY" --item "$key"
done
pass "with config/item-rule, a start without a correct item is refused before its launch instructions"

expect_item_started ship --item work/items/a
assert_grep "item=work/items/a" "$ITEM_HOME/state/$ITEM_ID.meta" "the start did not record its item"
assert_no_regex '^issue' "$ITEM_HOME/state/$ITEM_ID.meta" "a start without a card recorded one"
expect_item_started relaunch
assert_grep "item=work/items/a" "$ITEM_HOME/state/$ITEM_ID.meta" "a relaunch lost the item"
out=$(item_relaunch --item work/items/b)
expect_code 1 "$?" "a relaunch with --item must be refused"
assert_contains "$out" "reuses the task's recorded item" "the refusal of --item at a relaunch gives no reason"
sed -i '/^item=/d' "$ITEM_HOME/state/$ITEM_ID.meta"
expect_item_started relaunch
pass "with config/item-rule, an item without a card starts, and a relaunch keeps the record"

new_item_case item-contract-n1
write_item_contract "free text" document
expect_item_refused scout "$NOT_A_KEY"
write_item_contract personal/items/a document
expect_item_refused scout "contract.json has item personal/items/a" --item work/items/a
expect_item_started scout
assert_grep "item=personal/items/a" "$ITEM_HOME/state/$ITEM_ID.meta" "the item of the contract was not recorded"
pass "with config/item-rule, the item can come from the contract, and two values must be equal"

new_item_case item-link-o1 off
ln -s /nonexistent "$ITEM_HOME/config/item-rule"
expect_item_refused scout "config/item-rule must be a normal file" --item work/items/a
pass "a link at config/item-rule refuses the start"

new_item_case item-off-p1 off
expect_item_refused ship "starts on the board" --item work/items/a
expect_item_refused scout "$NOT_A_KEY" --item work/other/a
write_item_contract "free text" document
expect_item_started scout
assert_no_grep "item=" "$ITEM_HOME/state/$ITEM_ID.meta" "an unexamined item was recorded"
pass "without config/item-rule, the card check stays and a contract with a free text starts"

new_item_case item-off-given-q1 off
expect_item_started ship --issue FM-7 --item work/items/a
assert_grep "item=work/items/a" "$ITEM_HOME/state/$ITEM_ID.meta" "a given item was not recorded without the rule"
pass "without config/item-rule, a given item is recorded"

new_item_case item-batch-r1
out=$(run_ship_spawn "$ITEM_HOME" "$ITEM_WT" "$ITEM_FAKEBIN" "$ITEM_LOG" "$ITEM_ID=$ITEM_PROJ" --item work/items/a)
expect_code 0 "$?" "a batch with an item must pass: $out"
assert_grep "item=work/items/a" "$ITEM_HOME/state/$ITEM_ID.meta" "the batch did not give its item to the start"
pass "with config/item-rule, the item of a batch applies to its starts"
