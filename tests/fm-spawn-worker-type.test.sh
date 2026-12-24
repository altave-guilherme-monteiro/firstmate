#!/usr/bin/env bash
# shellcheck disable=SC1091
set -u

. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/fm-fake-claude-lists.sh"

TMP_ROOT=$(cd "$(fm_test_tmproot fm-spawn-worker-type)" && pwd -P)

new_case() {
  local name
  ID=$1
  CASE="$TMP_ROOT/$ID"
  HOME_DIR="$CASE/home"
  PROJECT="$CASE/project"
  WT="$CASE/wt"
  META="$HOME_DIR/state/$ID.meta"
  SESSION="$HOME_DIR/state/$ID.worker-type"
  LAUNCH_BRIEF="$HOME_DIR/data/$ID/launch-brief.md"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$PROJECT" "$WT" "wt-$ID"
  mkdir -p "$CASE/asked" "$CASE/skills"
  fm_test_fake_claude_lists "$FAKEBIN/claude"
  printf '[]\n' > "$CASE/asked/plugins.json"
  for name in ponytail ponytail-review playwright-cli; do
    mkdir -p "$CASE/skills/$name"
    printf -- '---\nname: %s\n---\ntext\n' "$name" > "$CASE/skills/$name/SKILL.md"
  done
  jq -n --arg skills "$CASE/skills" '{schema: "fm-worker-home.v1",
    skills: (["ponytail", "ponytail-review", "playwright-cli"] | map({key: ., value: "\($skills)/\(.)"}) | from_entries)}' \
    > "$HOME_DIR/config/worker-types.json"
  : > "$CASE/launch.log"
  fm_test_spawn_brief "$HOME_DIR" "$ID"
}

start() {
  FAKE="$CASE/asked" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$ID" "$PROJECT" "$@" --mode direct-PR --yolo off
}

contract_of_type() {
  jq -n --arg worker "$ID" --arg type "$1" '{schema: "fm-contract.v1", version: 1, worker: $worker,
    type: $type, task: {goal: "g", source: "brief.md", not_this: "n"},
    success: {TEST_A: "a check"}, delivery: "pr"}' > "$HOME_DIR/data/$ID/contract.json"
}

assert_started() {
  local out rc
  out=$(start "$@"); rc=$?
  expect_code 0 "$rc" "$ID: the start must succeed: $out"
  assert_present "$FAKEBIN/.spawn-window" "$ID: the fake terminal does not record a start"
}

assert_type() {
  assert_grep "worker_type=$1" "$META" "$ID: the task record has no worker type"
}

assert_no_type() {
  assert_no_grep "worker_type" "$META" "$ID: the task record has a worker type"
  assert_no_grep "--setting-sources" "$CASE/launch.log" "$ID: the launch command has the options of a type"
  assert_absent "$SESSION" "$ID: a session folder exists"
}

refused() {
  local needle=$1 out rc
  shift
  out=$(start "$@"); rc=$?
  expect_code 1 "$rc" "$ID: the start must be refused: $out"
  assert_contains "$out" "$needle" "$ID: the refusal gives no reason"
  assert_absent "$FAKEBIN/.spawn-window" "$ID: a refused start made a terminal"
  assert_absent "$META" "$ID: a refused start wrote a task record"
}

test_a_start_without_a_type_is_unchanged() {
  new_case plain
  assert_started
  assert_no_type
  assert_present "$WT/.claude/settings.local.json" "the hooks of the copy are absent"
  assert_absent "$CASE/asked/calls" "a start without a type asked the runtime"
  pass "a start without a type is unchanged"
}

test_a_start_with_a_type_gets_its_session() {
  new_case typed
  assert_started --worker-type back-end
  assert_type back-end@v1
  assert_grep "--setting-sources" "$CASE/launch.log" "the setting sources are absent"
  assert_grep "$SESSION/plugin" "$CASE/launch.log" "the plugin folder is absent"
  assert_grep "$SESSION/settings.json" "$CASE/launch.log" "the session settings are absent"
  assert_grep "$SESSION/rules.md" "$CASE/launch.log" "the rules are absent"
  [ "$(grep -o -- '--settings' "$CASE/launch.log" | wc -l)" = 1 ] || fail "the launch command has two settings"
  [ "$(jq '.hooks | has("UserPromptSubmit") and has("Stop")' "$SESSION/settings.json")" = true ] \
    || fail "the hooks of the start are not in the session settings"
  assert_grep "$ID.turn-ended" "$SESSION/settings.json" "the turn-end command is not in the session settings"
  assert_absent "$WT/.claude/settings.local.json" "the copy holds hooks that the session does not load"
  [ "$(head -n 1 "$CASE/asked/dirs")" = "$PROJECT" ] || fail "the first examination did not use the project folder"
  [ "$(tail -n 1 "$CASE/asked/dirs")" = "$WT" ] || fail "the build did not use the copy"
  [ -z "$(git -C "$PROJECT" status --porcelain --ignored)" ] || fail "the start wrote into the project folder"
  pass "a start with a type gets the session of the type"
}

test_a_start_that_cannot_use_a_type_makes_no_terminal() {
  new_case no-home-file
  rm "$HOME_DIR/config/worker-types.json"
  refused "does not use worker types" --worker-type back-end
  new_case unknown-type
  refused "unknown type" --worker-type nothing
  new_case bad-skill
  jq '.skills.ponytail = "/absent"' "$HOME_DIR/config/worker-types.json" > "$CASE/changed.json"
  cp "$CASE/changed.json" "$HOME_DIR/config/worker-types.json"
  refused "without SKILL.md" --worker-type back-end
  new_case raw-command
  refused "raw launch command" 'claude --flag' --worker-type back-end
  new_case t3-terminal
  refused "t3code" --backend t3code --worker-type back-end
  new_case gate-line
  printf '\nSkill gate: first=ponytail\n' >> "$HOME_DIR/data/$ID/brief.md"
  refused "Skill gate:" --worker-type back-end
  new_case damaged-user
  mkdir -p "$HOME_DIR/user-home/.claude"
  printf '{' > "$HOME_DIR/user-home/.claude/settings.json"
  refused "a source of the user is damaged or not readable" --worker-type back-end
  new_case a-lead
  refused "only for a worker" --secondmate --worker-type back-end
  pass "a start that cannot use a type is refused before a terminal exists"
}

test_the_contract_gives_the_type() {
  new_case contract-gives
  contract_of_type back-end@v1
  assert_started
  assert_type back-end@v1
  assert_grep "fm-worker-stop.sh" "$SESSION/settings.json" "the end check of the contract is not in the session settings"
  new_case contract-and-option
  contract_of_type back-end@v1
  assert_started --worker-type back-end
  assert_type back-end@v1
  new_case contract-general
  contract_of_type worker@v1
  assert_started --worker-type back-end
  assert_type back-end@v1
  new_case contract-general-alone
  contract_of_type worker@v1
  assert_started
  assert_no_type
  new_case contract-text-type
  contract_of_type researcher@v1
  refused "the type researcher, which has no type folder"
  new_case contract-without-home-file
  rm "$HOME_DIR/config/worker-types.json"
  contract_of_type back-end@v1
  assert_started
  assert_no_type
  new_case contract-differs
  contract_of_type back-end@v1
  refused "the contract of this task has the type back-end" --worker-type reviewer
  new_case contract-step-back
  contract_of_type back-end@v1
  assert_started --worker-type none
  assert_no_type
  [ "$(grep -c 'because of --worker-type none' "$HOME_DIR/state/$ID.status")" = 1 ] \
    || fail "the step back is not reported one time"
  pass "the contract gives the type, and a different option is refused"
}

run_session_hook() {
  printf '{"hook_event_name":"%s","session_id":"s1"}' "$1" \
    | sh -c "$(jq -r --arg event "$1" '.hooks[$event][-1].hooks[0].command' "$SESSION/settings.json")" 2>&1
}

change_and_commit() {
  sleep 1
  printf '%s\n' "$1" > "$WT/a.py"
  git -C "$WT" add a.py
  git -C "$WT" commit -qm "$1"
}

send_message() {
  local out
  printf '%s\n' "$1" > "$CASE/draft.json"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" "$ROOT/bin/fm-message.sh" "$ID" "$CASE/draft.json" 2>&1) \
    || fail "$ID: the message was not sent: $out"
}

assert_end_without_review() {
  local out
  send_message "$2"
  change_and_commit "after the $1"
  out=$(run_session_hook Stop) || fail "$ID: a $1 must not need a review: $out"
}

test_a_typed_worker_with_a_contract_needs_a_review_only_for_a_result() {
  local out rc
  new_case stops
  fm_git_identity
  contract_of_type back-end@v1
  : > "$HOME_DIR/config/worker-contract"
  assert_started
  run_session_hook SessionStart > /dev/null
  change_and_commit start
  assert_end_without_review question \
    '{"type":"question","summary":"ask","key":"k1","question":"q?","options":["a","b"],"recommendation":"a","waits":"w"}'
  assert_end_without_review blocker \
    '{"type":"blocked","summary":"no access","key":"k2","needs":"n","tried":["t"]}'
  assert_end_without_review wait \
    '{"type":"wait","summary":"the job runs","key":"k3","on":"external","until":"2099-01-01T00:00Z","clears":"the job ends"}'
  assert_no_grep "key=skill-gate" "$HOME_DIR/state/$ID.status" "$ID: the gate reported a limit"
  jq -n --arg worker "$ID" --arg head "$(git -C "$WT" rev-parse HEAD)" --argjson at "$(date +%s)" \
    '{schema: "fm-message.v1", type: "result", worker: $worker, contract: 1, summary: "s", at: $at, seen: 0,
      delivery: "https://github.com/o/r/pull/1", head: $head, success: {TEST_A: {state: "pass", proof: "p"}},
      skills_used: [], open: [], lesson: "none"}' > "$HOME_DIR/data/$ID/result.json"
  printf 'done [at=%s]: s\n' "$(date +%s)" >> "$HOME_DIR/state/$ID.status"
  out=$(run_session_hook Stop); rc=$?
  expect_code 2 "$rc" "$ID: a result must need a review: $out"
  assert_contains "$out" "skill-gate:" "$ID: the refusal is not from the skill gate"
  pass "a typed worker with a contract needs a review only for a result"
}

report_done() {
  change_and_commit "$1"
  jq -n --arg worker "$ID" --arg head "$(git -C "$WT" rev-parse HEAD)" --argjson at "$(date +%s)" \
    '{schema: "fm-message.v1", type: "result", worker: $worker, contract: 1, summary: "s", at: $at, seen: 0,
      delivery: "https://github.com/o/r/pull/1", head: $head, success: {TEST_A: {state: "pass", proof: "p"}},
      skills_used: [], open: [], lesson: "none"}' > "$HOME_DIR/data/$ID/result.json"
  printf 'done [at=%s]: s\n' "$(date +%s)" >> "$HOME_DIR/state/$ID.status"
}

test_a_done_stays_open_after_a_later_message() {
  local name message out rc
  for name in question blocker wait; do
    case $name in
      question) message='{"type":"question","summary":"ask","key":"k1","question":"q?","options":["a","b"],"recommendation":"a","waits":"w"}' ;;
      blocker) message='{"type":"blocked","summary":"no access","key":"k2","needs":"n","tried":["t"]}' ;;
      wait) message='{"type":"wait","summary":"the job runs","key":"k3","on":"external","until":"2099-01-01T00:00Z","clears":"the job ends"}' ;;
    esac
    new_case "done-$name"
    fm_git_identity
    contract_of_type back-end@v1
    : > "$HOME_DIR/config/worker-contract"
    assert_started
    run_session_hook SessionStart > /dev/null
    report_done work
    send_message "$message"
    out=$(run_session_hook Stop); rc=$?
    expect_code 2 "$rc" "$ID: a $name after a done must need a review: $out"
    assert_contains "$out" done-withdrawn "$ID: the refusal does not say how to take the done back"
    printf 'working [key=done-withdrawn] [at=%s]: not done\n' "$(date +%s)" >> "$HOME_DIR/state/$ID.status"
    send_message "$message"
    out=$(run_session_hook Stop) || fail "$ID: a $name must end after the done is taken back: $out"
  done
  pass "a done stays open after a question, a blocker, or a wait"
}

test_a_different_runtime_gets_the_rules_as_text() {
  local out rc
  new_case other-runtime
  out=$(start codex --worker-type back-end); rc=$?
  expect_code 0 "$rc" "a start on a different runtime must succeed: $out"
  assert_type back-end@v1
  assert_grep "worker_type_limits=text" "$META" "the record does not say that no limit applies"
  assert_grep "### Worker type: back-end" "$LAUNCH_BRIEF" "the launch instructions have no rules"
  assert_grep "codex" "$HOME_DIR/state/$ID.status" "the status does not name the runtime"
  assert_absent "$CASE/asked/calls" "a different runtime asked Claude Code"
  assert_absent "$SESSION" "a different runtime has a session folder"
  new_case other-runtime-reviewer
  refused "must not write the copy" codex --worker-type reviewer
  pass "a different runtime gets the rules as text"
}

test_a_start_with_the_system_limit_runs_in_it() {
  new_case limited
  jq '.systemLimit = {write: []}' "$HOME_DIR/config/worker-types.json" > "$CASE/changed.json"
  cp "$CASE/changed.json" "$HOME_DIR/config/worker-types.json"
  mkdir "$CASE/account"
  ln -s "$(type -P true)" "$FAKEBIN/bwrap"
  refused "system limit: the session needs an account folder of its own" --worker-type reviewer
  FM_TEST_CLAUDE_CONFIG_DIR="$CASE/account" refused "Git rule" --worker-type back-end
  FM_TEST_CLAUDE_CONFIG_DIR="$CASE/account" assert_started --worker-type reviewer
  assert_grep "fm-tenant-limit.py' run-writes" "$CASE/launch.log" "the session does not start in the limit"
  assert_grep "'--copy' 'read'" "$CASE/launch.log" "the limit does not get the mode of the type"
  assert_grep "--visible '$HOME_DIR/state/$ID.worker-type'" "$CASE/launch.log" "the session folder is not visible"
  assert_grep "--visible '$META'" "$CASE/launch.log" "the task record is not visible"
  assert_grep "cannot renew its login, so relaunch" "$HOME_DIR/state/$ID.status" "the lead does not get the login limit"
  pass "a start with the system limit runs in it, or is refused before a terminal exists"
}

test_a_start_without_the_home_file_gets_no_write_limit() {
  new_case unconfigured
  rm "$HOME_DIR/config/worker-types.json"
  contract_of_type reviewer@v1
  mkdir "$CASE/account"
  ln -s "$(type -P true)" "$FAKEBIN/bwrap"
  FM_TEST_CLAUDE_CONFIG_DIR="$CASE/account" assert_started
  assert_no_type
  assert_no_grep "fm-tenant-limit" "$CASE/launch.log" "a home without config/worker-types.json got the write limit"
  pass "a start without config/worker-types.json gets no write limit"
}

test_cleanup_removes_the_files_of_the_type() {
  local out rc
  new_case cleanup
  assert_started
  mkdir -p "$SESSION/plugin" "$SESSION.new"
  : > "$HOME_DIR/state/$ID.worker-type.hooks.json"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" HOME="$HOME_DIR/user-home" CLAUDE_CONFIG_DIR='' \
    TMUX="${TMUX:-fake,1,0}" FM_FAKE_PANE_PATH="$WT" PATH="$FAKEBIN:$PATH" "$ROOT/bin/fm-teardown.sh" "$ID" 2>&1); rc=$?
  expect_code 0 "$rc" "the cleanup must succeed: $out"
  assert_absent "$SESSION" "the session folder stayed"
  assert_absent "$SESSION.new" "the unfinished session folder stayed"
  assert_absent "$HOME_DIR/state/$ID.worker-type.hooks.json" "the hooks file stayed"
  pass "cleanup removes the files of the type"
}

of_type() {
  jq -r ".$2" "$ROOT/docs/fork/worker-types/$1/type.json"
}

assert_profile() {
  local model=$1 effort=$2
  assert_grep "model=$model" "$META" "$ID: the task record has another model"
  assert_grep "effort=$effort" "$META" "$ID: the task record has another effort"
  assert_grep "--model '$model'" "$CASE/launch.log" "$ID: the launch command has another model"
  assert_grep "--effort '$effort'" "$CASE/launch.log" "$ID: the launch command has another effort"
  [ "$(grep -o -- '--model' "$CASE/launch.log" | wc -l)" = 1 ] || fail "$ID: the launch command has two models"
}

assert_no_profile() {
  assert_grep "model=default" "$META" "$ID: the task record has a model"
  assert_grep "effort=default" "$META" "$ID: the task record has an effort"
  assert_no_grep "--model" "$CASE/launch.log" "$ID: the launch command has a model"
  assert_no_grep "--effort" "$CASE/launch.log" "$ID: the launch command has an effort"
}

test_a_type_gives_the_model_and_the_effort() {
  local type
  for type in back-end reviewer; do
    new_case "profile-$type"
    assert_started --worker-type "$type"
    assert_profile "$(of_type "$type" model)" "$(of_type "$type" effort)"
  done
  new_case profile-options
  assert_started --worker-type back-end --model haiku --effort high
  assert_profile haiku high
  new_case profile-one-option
  assert_started --worker-type back-end --model haiku
  assert_profile haiku "$(of_type back-end effort)"
  new_case profile-contract
  contract_of_type reviewer@v1
  assert_started
  assert_profile "$(of_type reviewer model)" "$(of_type reviewer effort)"
  new_case profile-none
  assert_started
  assert_no_profile
  new_case profile-other-runtime
  assert_started codex --worker-type back-end
  assert_grep "model=default" "$META" "a different runtime got a model name of Claude Code"
  pass "a type gives the model and the effort, and an option of the start wins"
}

fm_test_run \
  test_a_start_with_the_system_limit_runs_in_it \
  test_a_start_without_the_home_file_gets_no_write_limit \
  test_a_type_gives_the_model_and_the_effort \
  test_cleanup_removes_the_files_of_the_type \
  test_a_start_without_a_type_is_unchanged \
  test_a_start_with_a_type_gets_its_session \
  test_a_start_that_cannot_use_a_type_makes_no_terminal \
  test_the_contract_gives_the_type \
  test_a_typed_worker_with_a_contract_needs_a_review_only_for_a_result \
  test_a_done_stays_open_after_a_later_message \
  test_a_different_runtime_gets_the_rules_as_text
