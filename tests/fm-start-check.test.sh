#!/usr/bin/env bash
# Behavior tests for the start check of bin/fm-spawn.sh
# (docs/architecture/start-check.md): which refusals leave nothing behind. Each
# case drives the real fm-spawn.sh with a temporary home, a stand-in claude that
# records each sign-in question, and the shared fake tmux and treehouse, which
# record each call. No case reads a real sign-in.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-start-check)

new_case() {
  local name=$1 tool
  CASE="$TMP_ROOT/$name"
  HOME_DIR="$CASE/home"
  PROJ="$CASE/project"
  WT="$CASE/wt"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$PROJ" "$WT" "wt-$name"
  mkdir -p "$CASE/account"
  printf '%s\n' "$CASE/account" >"$HOME_DIR/config/claude-account"
  cat >"$FAKEBIN/claude" <<SH
#!/usr/bin/env bash
[ "\${1:-} \${2:-}" != 'auth status' ] || printf 'asked\n' >>'$CASE/sign-in-checks'
[ "\${1:-} \${2:-}" != 'auth status' ] || [ ! -e '$CASE/signed-out' ]
SH
  chmod +x "$FAKEBIN/claude"
  for tool in tmux treehouse; do
    mv "$FAKEBIN/$tool" "$FAKEBIN/$tool.fake"
    cat >"$FAKEBIN/$tool" <<SH
#!/usr/bin/env bash
printf '%s %s\n' '$tool' "\$*" >>'$CASE/calls'
exec '$FAKEBIN/$tool.fake' "\$@"
SH
    chmod +x "$FAKEBIN/$tool"
  done
  : >"$CASE/launch.log"
  : >"$CASE/calls"
}

spawn_ship() {
  FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$1" "$PROJ" --mode no-mistakes --yolo off
}

assert_no_terminal_and_no_copy() {
  ! grep -Eq '^(tmux new-window|tmux new-session|treehouse get)' "$CASE/calls" ||
    fail "a refused start must create no terminal and no copy: $(cat "$CASE/calls")"
  assert_absent "$HOME_DIR/state/$1.meta" "a refused start must publish no task record"
}

test_a_permitted_start_writes_the_launch_brief() {
  local out rc id=start-permitted
  new_case permitted
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a start without a refusal should succeed: $out"
  assert_present "$HOME_DIR/data/$id/launch-brief.md" "a permitted start writes the launch brief"
  assert_present "$CASE/sign-in-checks" "a named account is examined"
  pass "a permitted start examines the named account and writes the launch brief"
}

test_a_task_without_a_brief_is_refused_before_the_sign_in_check() {
  local out rc id=start-no-brief
  new_case no-brief
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "a task without a brief must refuse"
  assert_contains "$out" "has no brief" "the refusal names the missing brief"
  assert_absent "$CASE/sign-in-checks" "a task without a brief must refuse before the sign-in check"
  assert_no_terminal_and_no_copy "$id"
  pass "a task without a brief is refused before the sign-in check"
}

test_a_refused_delivery_mode_leaves_no_launch_brief() {
  local out rc id=start-mode
  new_case mode
  fm_test_spawn_brief "$HOME_DIR" "$id"
  printf 'Delivery contract: mode=direct-PR\n' >>"$HOME_DIR/data/$id/brief.md"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "a brief with another delivery mode must refuse"
  assert_contains "$out" "delivery mismatch" "the refusal names the delivery mode"
  assert_absent "$HOME_DIR/data/$id/launch-brief.md" "a refused delivery mode must leave no launch brief"
  assert_no_terminal_and_no_copy "$id"
  pass "a refused delivery mode leaves no launch brief"
}

test_an_invalid_commit_check_file_is_refused_before_a_terminal_and_a_copy() {
  local out rc id=start-commit-check
  new_case commit-check
  fm_test_spawn_brief "$HOME_DIR" "$id"
  printf 'not a valid line\n' >"$HOME_DIR/config/commit-check"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "an invalid commit-check file must refuse"
  assert_contains "$out" "commit-check" "the refusal names the file"
  assert_no_terminal_and_no_copy "$id"
  assert_absent "$HOME_DIR/data/$id/launch-brief.md" "an invalid commit-check file must leave no launch brief"
  pass "an invalid commit-check file is refused before a terminal and a copy"
}

turn_on_start_check() {
  : >"$HOME_DIR/config/start-check"
}

path_without_claude() {
  local dir tool out="$CASE/tools" IFS=:
  mkdir -p "$CASE/tools"
  for dir in $PATH; do
    if [ -x "$dir/claude" ]; then
      for tool in "$dir"/*; do
        [ "${tool##*/}" = claude ] || [ -e "$CASE/tools/${tool##*/}" ] || ln -s "$tool" "$CASE/tools/"
      done
    else
      out=$out:$dir
    fi
  done
  printf '%s\n' "$out"
}

start_check_record() {
  sed -n 's/^start_check=//p' "$HOME_DIR/state/$1.meta"
}

test_a_start_without_the_runtime_program_is_refused() {
  local out rc id=start-no-program
  new_case no-program
  turn_on_start_check
  rm -- "$FAKEBIN/claude" "$HOME_DIR/config/claude-account"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(PATH=$(path_without_claude) spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "a start without the program of the runtime must refuse: $out"
  assert_contains "$out" "this start needs claude, and this machine does not have it" "the refusal names the program"
  assert_no_terminal_and_no_copy "$id"
  assert_absent "$HOME_DIR/data/$id/launch-brief.md" "an absent program must leave no launch brief"
  pass "a start without the program of the runtime is refused"
}

test_a_permitted_start_records_all_six_answers() {
  local out rc record id=start-record
  new_case record
  turn_on_start_check
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a start with the check should succeed: $out"
  record=$(start_check_record "$id")
  printf '%s\n' "$record" | jq -e '
    .schema == "fm-start-check.v1" and (.at | type == "number") and
    (.answers | keys == ["login", "memory", "place", "search", "tenant", "tools"]) and
    .answers.login == {state: "yes"} and
    .answers.tools.state == "yes" and (.answers.tools.programs | index("claude") != null) and
    ([.answers.tenant, .answers.search, .answers.memory, .answers.place] |
      all(.state == "off" and (.why | length > 0)))
  ' >/dev/null || fail "the record must hold all six answers: $record"
  assert_not_contains "$record" "$CASE" "the record must hold no path"
  pass "a permitted start records all six answers"
}

test_an_account_without_a_name_and_without_a_login_is_unknown_and_starts() {
  local out rc record id=start-unnamed
  new_case unnamed
  turn_on_start_check
  rm -- "$HOME_DIR/config/claude-account"
  : >"$CASE/signed-out"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "an unknown login must not refuse: $out"
  assert_contains "$out" "start check: login unknown:" "the start reports the unknown answer"
  record=$(start_check_record "$id")
  printf '%s\n' "$record" | jq -e '.answers.login.state == "unknown" and (.answers.login.why | length > 0)' >/dev/null ||
    fail "the record must hold the unknown login with its reason: $record"
  pass "an account without a name and without a login is unknown and starts"
}

test_a_home_without_the_start_check_file_starts_as_before() {
  local out rc id=start-off
  new_case off
  rm -- "$FAKEBIN/claude" "$HOME_DIR/config/claude-account"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(PATH=$(path_without_claude) spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "without the file, a start is as before: $out"
  assert_no_grep "start_check=" "$HOME_DIR/state/$id.meta" "without the file, the record has no start check"
  pass "a home without config/start-check starts as before"
}

test_a_permitted_start_writes_the_launch_brief
test_a_task_without_a_brief_is_refused_before_the_sign_in_check
test_a_refused_delivery_mode_leaves_no_launch_brief
test_an_invalid_commit_check_file_is_refused_before_a_terminal_and_a_copy
test_a_home_without_the_start_check_file_starts_as_before
test_a_start_without_the_runtime_program_is_refused
test_a_permitted_start_records_all_six_answers
test_an_account_without_a_name_and_without_a_login_is_unknown_and_starts

echo "# all fm-start-check tests passed"
