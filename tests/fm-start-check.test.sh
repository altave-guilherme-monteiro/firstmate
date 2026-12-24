#!/usr/bin/env bash
# Behavior tests for the start check of bin/fm-spawn.sh
# (docs/architecture/start-check.md): which refusals leave nothing behind. Each
# case drives the real fm-spawn.sh with a temporary home, a stand-in claude that
# records each sign-in question, and the shared fake tmux and treehouse, which
# record each call. No case reads a real sign-in.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
. "$ROOT/tests/fixtures/fm-fake-claude-lists.sh"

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
[ "\${1:-}" = auth ] || [ ! -e '$CASE/claude-lists' ] || . '$CASE/claude-lists'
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
  for tool in no-mistakes gh; do
    cp "$ROOT/tests/fixtures/fm-start-check-program.sh" "$FAKEBIN/$tool"
    chmod +x "$FAKEBIN/$tool"
  done
  : >"$CASE/launch.log"
  : >"$CASE/calls"
}

publish_to_github() {
  git clone -q --bare "$PROJ" "$CASE/origin.git"
  git -C "$PROJ" config remote.origin.url https://github.com/o/r.git
  git -C "$PROJ" config "url.$CASE/origin.git.insteadOf" https://github.com/o/r.git
}

brief_needing() {
  fm_test_spawn_brief "$HOME_DIR" "$1"
  printf '# Definition of done\nStart needs: %s\n' "$2" >>"$HOME_DIR/data/$1/brief.md"
}

spawn_ship() {
  FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$1" "$PROJ" --mode no-mistakes --yolo off "${@:2}"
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

path_without() {
  local absent=$1 dir tool out="$CASE/tools" IFS=:
  mkdir -p "$CASE/tools"
  for dir in $PATH; do
    if [ -x "$dir/$absent" ]; then
      for tool in "$dir"/*; do
        [ "${tool##*/}" = "$absent" ] || [ -e "$CASE/tools/${tool##*/}" ] || ln -s "$tool" "$CASE/tools/"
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

refusal_case() {
  new_case "$1"
  turn_on_start_check
  : >"$HOME_DIR/config/fleet-ledger"
}

refused_events() {
  [ ! -f "$HOME_DIR/state/fleet-ledger.jsonl" ] ||
    jq -c 'select(.event == "task.start_refused") | [.task, .answer, .exit, .why]' "$HOME_DIR/state/fleet-ledger.jsonl"
}

assert_one_refused_event() {
  local id=$1 answer=$2 code=$3 why=$4
  assert_equals "[\"$id\",\"$answer\",$code,$(jq -cn --arg why "$why" '$why')]" "$(refused_events)" \
    "one event of the refusal was expected"
}

test_a_refused_tool_answer_writes_one_event() {
  local out rc id=event-tools
  refusal_case event-tools
  brief_needing "$id" 'fm-no-such-program'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "the start must refuse: $out"
  assert_one_refused_event "$id" tools 1 "error: this start needs fm-no-such-program, and this machine does not have it"
  pass "a refused tool answer writes one event"
}

test_a_refused_sign_in_writes_its_named_result() {
  local out rc id=event-signed-out
  refusal_case event-signed-out
  : >"$CASE/signed-out"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "the start must refuse: $out"
  assert_contains "$out" "is not signed in" "the refusal text is as before"
  assert_one_refused_event "$id" login 1 "the named account is not signed in"
  pass "a refused sign-in writes its named result"
}

test_a_sign_in_check_without_an_answer_writes_its_named_result() {
  local out rc id=event-silent
  refusal_case event-silent
  cp "$ROOT/tests/fixtures/fm-start-check-silent-program.sh" "$FAKEBIN/claude"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(FM_WORKER_ACCOUNT_CHECK_SECONDS=1 spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "the start must refuse: $out"
  assert_contains "$out" "gave no answer within 1 s" "the refusal text is as before"
  assert_one_refused_event "$id" login 1 "the sign-in check did not answer"
  pass "a sign-in check without an answer writes its named result"
}

test_a_refused_tenant_writes_a_fixed_text() {
  local out rc id=event-tenant
  refusal_case event-tenant
  printf 'not a tenant line\n' >"$HOME_DIR/config/tenants"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "the start must refuse: $out"
  assert_one_refused_event "$id" tenant 1 "the tenant limit refused the start"
  pass "a refused tenant writes a fixed text"
}

test_a_refused_machine_gate_writes_the_memory_answer() {
  local out rc id=event-memory
  refusal_case event-memory
  printf 'unknown-key 1\n' >"$HOME_DIR/config/machine-guard"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "the start must refuse: $out"
  assert_equals "[\"$id\",\"memory\",1]" "$(refused_events | jq -c '.[0:3]')" "one memory event was expected"
  pass "a refused machine gate writes the memory answer"
}

test_a_delayed_start_writes_the_place_answer_and_75() {
  local out rc id=event-place
  refusal_case event-place
  printf 'project 1\n' >"$HOME_DIR/config/project-capacity"
  printf 'project=%s\nkind=ship\n' "$PROJ" >"$HOME_DIR/state/other-task.meta"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 75 "$rc" "the start must be deferred: $out"
  assert_equals "[\"$id\",\"place\",75]" "$(refused_events | jq -c '.[0:3]')" "one place event was expected"
  assert_contains "$(refused_events)" "deferred: project project admits 1 worker(s)" "the event has the first line"
  pass "a delayed start writes the place answer and 75"
}

test_a_permitted_start_writes_no_refused_event() {
  local out rc id=event-none
  refusal_case event-none
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "the start must succeed: $out"
  assert_equals "" "$(refused_events)" "a permitted start writes no refusal"
  pass "a permitted start writes no refused event"
}

test_a_failed_event_does_not_change_the_refusal() {
  local out rc id=event-unwritable
  refusal_case event-unwritable
  mkdir "$HOME_DIR/state/fleet-ledger.jsonl"
  brief_needing "$id" 'fm-no-such-program'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "a failed write must not change the exit: $out"
  assert_contains "$out" "this start needs fm-no-such-program" "the refusal text is as before"
  pass "a failed event does not change the refusal"
}

test_a_needs_line_in_the_task_text_does_not_count() {
  local out rc id=start-task-text
  new_case task-text
  turn_on_start_check
  fm_test_spawn_brief "$HOME_DIR" "$id" 'Start needs: fm-no-such-program'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a line of the task text must not refuse: $out"
  pass "a Start needs line in the task text does not count"
}

test_a_shell_word_is_not_a_program() {
  local out rc id=start-shell-word
  new_case shell-word
  turn_on_start_check
  brief_needing "$id" 'if'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "a shell word is not a program: $out"
  assert_contains "$out" "this start needs if, and this machine does not have it" "the refusal names the word"
  pass "a shell word is not a program"
}

assert_an_absent_runtime_writes_one_event() {
  local harness=$1 out rc id=event-absent-$1
  refusal_case "event-absent-$harness"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(PATH=$(path_without "$harness") spawn_ship "$id" --harness "$harness"); rc=$?
  expect_code 1 "$rc" "a start without $harness must refuse: $out"
  assert_contains "$out" "error: $harness executable not found on PATH" "the refusal text is as before"
  assert_one_refused_event "$id" tools 1 "error: $harness executable not found on PATH"
  pass "an absent $harness writes one event"
}

test_an_absent_devin_writes_one_event() {
  assert_an_absent_runtime_writes_one_event devin
}

test_an_absent_commandcode_writes_one_event() {
  assert_an_absent_runtime_writes_one_event commandcode
}

test_an_absent_cortex_writes_one_event() {
  assert_an_absent_runtime_writes_one_event cortex
}

test_an_absent_abacusai_writes_one_event() {
  assert_an_absent_runtime_writes_one_event abacusai
}

test_a_start_without_the_runtime_program_is_refused() {
  local out rc id=start-no-program
  new_case no-program
  turn_on_start_check
  rm -- "$FAKEBIN/claude" "$HOME_DIR/config/claude-account"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(PATH=$(path_without claude) spawn_ship "$id"); rc=$?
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

make_back_end_worker_type() {
  local name
  fm_test_fake_claude_lists "$CASE/claude-lists"
  mkdir -p "$CASE/asked" "$CASE/skills"
  printf '[]\n' >"$CASE/asked/plugins.json"
  for name in ponytail ponytail-review playwright-cli; do
    mkdir -p "$CASE/skills/$name"
    printf -- '---\nname: %s\n---\ntext\n' "$name" >"$CASE/skills/$name/SKILL.md"
  done
  jq -n --arg skills "$CASE/skills" '{schema: "fm-worker-home.v1",
    skills: (["ponytail", "ponytail-review", "playwright-cli"] | map({key: ., value: "\($skills)/\(.)"}) | from_entries)}' \
    >"$HOME_DIR/config/worker-types.json"
}

test_a_typed_start_gets_the_same_start_check() {
  local out rc record id=start-typed
  new_case typed
  turn_on_start_check
  make_back_end_worker_type
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(FAKE="$CASE/asked" spawn_ship "$id" --worker-type back-end); rc=$?
  expect_code 0 "$rc" "a typed start with the check should succeed: $out"
  assert_grep "worker_type=back-end@v1" "$HOME_DIR/state/$id.meta" "fixture: the start must be typed"
  record=$(start_check_record "$id")
  printf '%s\n' "$record" | jq -e '.answers | keys == ["login", "memory", "place", "search", "tenant", "tools"]' >/dev/null ||
    fail "a typed start must record all six answers: $record"
  pass "a typed start gets the same start check"
}

test_a_lane_budget_without_a_machine_guard_records_unknown_memory() {
  local out rc record id=start-lane
  new_case lane
  turn_on_start_check
  printf 'auto\nadmit-spawns\nmax-lanes 8\n' >"$HOME_DIR/config/lane-capacity"
  mkdir -p "$CASE/proc"
  printf '0.10 0.10 0.10 1/100 9\n' >"$CASE/proc/loadavg"
  printf 'MemTotal: 33554432 kB\nMemAvailable: 29360128 kB\n' >"$CASE/proc/meminfo"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(FM_PROC_ROOT_OVERRIDE="$CASE/proc" spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a start in an open lane should succeed: $out"
  assert_contains "$out" "start check: memory unknown:" "the start reports the unknown memory"
  record=$(start_check_record "$id")
  printf '%s\n' "$record" | jq -e '.answers.memory.state == "unknown" and .answers.place == {state: "yes"}' >/dev/null ||
    fail "the record must hold the lane answers: $record"
  pass "a lane budget without a machine guard records unknown memory and a place"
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
  out=$(PATH=$(path_without claude) spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "without the file, a start is as before: $out"
  assert_no_grep "start_check=" "$HOME_DIR/state/$id.meta" "without the file, the record has no start check"
  pass "a home without config/start-check starts as before"
}

test_a_start_without_a_program_of_the_brief_is_refused() {
  local out rc id=start-needs
  new_case needs
  turn_on_start_check
  brief_needing "$id" 'sh fm-no-such-program'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "a start without a program of the brief must refuse: $out"
  assert_contains "$out" "this start needs fm-no-such-program, and this machine does not have it" \
    "the refusal names the program"
  assert_no_terminal_and_no_copy "$id"
  assert_absent "$HOME_DIR/data/$id/launch-brief.md" "an absent program must leave no launch brief"
  pass "a start without a program of the brief is refused"
}

test_an_invalid_needs_line_is_refused() {
  local out rc id=start-needs-path
  new_case needs-invalid
  turn_on_start_check
  brief_needing "$id" '../tool'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "a path is not a program name: $out"
  assert_contains "$out" "'../tool' is not a program name" "the refusal names the value"
  printf 'Start needs: sh\n' >>"$HOME_DIR/data/$id/brief.md"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 1 "$rc" "two lines must refuse: $out"
  assert_contains "$out" "has 2 'Start needs:' lines" "the refusal names the two lines"
  assert_no_terminal_and_no_copy "$id"
  pass "an invalid or repeated needs line is refused"
}

test_the_record_lists_each_examined_program() {
  local out rc record id=start-programs
  new_case programs
  turn_on_start_check
  publish_to_github
  brief_needing "$id" 'sh claude'
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "a start with each program present should succeed: $out"
  record=$(start_check_record "$id")
  printf '%s\n' "$record" | jq -e '.answers.tools == {state: "yes", programs: ["claude", "gh", "no-mistakes", "sh"]}' >/dev/null ||
    fail "the record must list each program one time: $record"
  pass "the record lists each examined program"
}

test_gh_without_a_stored_login_is_unknown_and_starts() {
  local out rc record id=start-gh
  new_case gh
  turn_on_start_check
  publish_to_github
  : >"$FAKEBIN/gh.signed-out"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(spawn_ship "$id"); rc=$?
  expect_code 0 "$rc" "gh without a stored login must not refuse: $out"
  assert_contains "$out" "start check: tools unknown: gh has no stored login for github.com" \
    "the start reports the unknown answer"
  record=$(start_check_record "$id")
  printf '%s\n' "$record" | jq -e '.answers.tools.state == "unknown" and (.answers.tools.programs | index("gh") != null)' >/dev/null ||
    fail "the record must hold the unknown answer with the list: $record"
  pass "gh without a stored login is unknown and starts"
}

test_a_start_that_publishes_nothing_needs_no_publish_program() {
  local out rc record id=start-local
  new_case local
  turn_on_start_check
  publish_to_github
  rm -- "$FAKEBIN/no-mistakes"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  out=$(FM_FAKE_LAUNCH_LOG="$CASE/launch.log" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$id" "$PROJ" --mode local-only --yolo off); rc=$?
  expect_code 0 "$rc" "a local-only start should succeed: $out"
  record=$(start_check_record "$id")
  printf '%s\n' "$record" | jq -e '.answers.tools == {state: "yes", programs: ["claude"]}' >/dev/null ||
    fail "a local-only start examines the runtime only: $record"
  pass "a start that publishes nothing needs no publish program"
}

test_a_refused_tool_answer_writes_one_event
test_a_refused_sign_in_writes_its_named_result
test_a_sign_in_check_without_an_answer_writes_its_named_result
test_a_refused_tenant_writes_a_fixed_text
test_a_refused_machine_gate_writes_the_memory_answer
test_a_delayed_start_writes_the_place_answer_and_75
test_a_permitted_start_writes_no_refused_event
test_a_failed_event_does_not_change_the_refusal
test_a_needs_line_in_the_task_text_does_not_count
test_a_shell_word_is_not_a_program
test_an_absent_devin_writes_one_event
test_an_absent_commandcode_writes_one_event
test_an_absent_cortex_writes_one_event
test_an_absent_abacusai_writes_one_event
test_a_start_without_a_program_of_the_brief_is_refused
test_an_invalid_needs_line_is_refused
test_the_record_lists_each_examined_program
test_gh_without_a_stored_login_is_unknown_and_starts
test_a_start_that_publishes_nothing_needs_no_publish_program
test_a_permitted_start_writes_the_launch_brief
test_a_task_without_a_brief_is_refused_before_the_sign_in_check
test_a_refused_delivery_mode_leaves_no_launch_brief
test_an_invalid_commit_check_file_is_refused_before_a_terminal_and_a_copy
test_a_home_without_the_start_check_file_starts_as_before
test_a_start_without_the_runtime_program_is_refused
test_a_permitted_start_records_all_six_answers
test_a_typed_start_gets_the_same_start_check
test_a_lane_budget_without_a_machine_guard_records_unknown_memory
test_an_account_without_a_name_and_without_a_login_is_unknown_and_starts

echo "# all fm-start-check tests passed"
