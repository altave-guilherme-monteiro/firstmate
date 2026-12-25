#!/usr/bin/env bash
# Behavior tests for bin/fm-place.sh: the order of the machines, the permission
# of the tenant, and the record of each choice. Each case drives the real
# fm-place.sh, fm-on.sh, and fm-spawn.sh --check with two temporary homes. A
# stand-in for ssh runs the command in the second home, or loses the connection.

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
set -u
. "$ROOT/tests/fixtures/fm-fake-claude-lists.sh"

TMP_ROOT=$(fm_test_tmproot fm-place)
mkdir -p "$TMP_ROOT"
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
ID=task-a

make_home() {
  fm_test_spawn_home "$1" claude
  mkdir -p "$1/projects" "$1/user-home" "$CASE/account"
  printf '%s\n' "$CASE/account" > "$1/config/claude-account"
  : > "$1/config/start-check"
  fm_git_worktree "$1/projects/app" "$1/worktree" "branch-${1##*/}"
}

new_case() {
  local tool
  CASE="$TMP_ROOT/$1"
  NEAR="$CASE/near"
  FAR="$CASE/far"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$FAKEBIN/claude"
  for tool in no-mistakes gh; do cp "$ROOT/tests/fixtures/fm-start-check-program.sh" "$FAKEBIN/$tool"; done
  printf '%s\n' '#!/usr/bin/env bash' > "$FAKEBIN/ssh"
  cat >> "$FAKEBIN/ssh" <<'SH'
while [ "$1" != -- ]; do shift; done
printf '%s\n' "$2" >> "$CASE/connections"
[ ! -e "$CASE/offline" ] || { echo 'ssh: connect to host far-host: timed out' >&2; exit 255; }
cat > "$CASE/sent"
far_home=$(printf '%s' "$6" | base64 --decode)
arguments=()
while IFS= read -r -d '' argument; do arguments+=("$argument"); done < <(printf '%s' "$7" | base64 --decode)
[ ! -e "$CASE/low-memory" ] || { echo 'deferred: this machine has 1000 MB of available memory' >&2; exit 75; }
FM_HOME="$far_home" FM_STATE_OVERRIDE="$far_home/state" FM_DATA_OVERRIDE="$far_home/data" \
  FM_PROJECTS_OVERRIDE="$far_home/projects" FM_CONFIG_OVERRIDE="$far_home/config" \
  "$ROOT/bin/${arguments[0]}" "${arguments[@]:1}" < "$CASE/sent"
SH
  chmod +x "$FAKEBIN"/*
  make_home "$NEAR"
  make_home "$FAR"
  printf -- '- far-lead - Build work (host: far-host; root: %s; home: %s; scope: build; projects: app; added 2026-12-25)\n' \
    "$ROOT" "$FAR" > "$NEAR/data/secondmates.md"
  machines 'in-use laptop' 'machine laptop local work,personal' 'machine desktop far-lead personal'
  write_brief
  contract '{"record": {"tenant": "personal"}}'
}

machines() { printf '%s\n' "$@" > "$NEAR/config/machines"; }

contract() {
  jq -n --arg worker "$ID" --argjson more "$1" '{schema: "fm-contract.v1", version: 1, worker: $worker, type: "worker@v1",
    task: {goal: "g", source: "brief.md", not_this: "n"}, success: {TEST_A: "a check"}, delivery: "pr"} + $more' \
    > "$NEAR/data/$ID/contract.json"
}

write_brief() {
  fm_test_spawn_brief "$NEAR" "$ID"
  printf 'Ship branch: fm/%s\nDelivery contract: mode=no-mistakes\n' "$ID" >> "$NEAR/data/$ID/brief.md"
}

place() {
  RC=0
  OUT=$(CASE="$CASE" ROOT="$ROOT" FM_ROOT_OVERRIDE='' FM_HOME="$NEAR" HOME="$NEAR/user-home" CLAUDE_CONFIG_DIR='' \
    FM_STATE_OVERRIDE="$NEAR/state" FM_DATA_OVERRIDE="$NEAR/data" FM_PROJECTS_OVERRIDE="$NEAR/projects" \
    FM_CONFIG_OVERRIDE="$NEAR/config" FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$NEAR/worktree" TMUX=fake,1,0 \
    PATH="$FAKEBIN:$PATH" "$ROOT/bin/fm-place.sh" "$ID" "$@" \
    -- projects/app --mode no-mistakes --yolo off 2> "$CASE/errors") || RC=$?
  ERR=$(cat "$CASE/errors")
}

answers() {
  jq -r '[.machine // "none"] + [.examined[] | "\(.machine)=\(.answer)"] | join(" ")' <<< "$OUT"
}

assert_choice() {
  expect_code "$1" "$RC" "$3: $OUT $ERR"
  assert_equals "$2" "$(answers)" "$3: $OUT"
}

far_files() { (cd "$FAR" && find data state config | sort); }

test_the_machine_in_use_is_the_last_choice() {
  local before
  new_case order
  before=$(far_files)
  place
  assert_choice 0 'desktop desktop=yes laptop=not-examined' "the free machine is first"
  assert_equals "$OUT" "$(cat "$NEAR/data/$ID/place.json")" "the choice is recorded"
  assert_equals '["fm-place.v1","task-a","personal","laptop",null]' "$(jq -c '[.schema, .task, .tenant, .in_use, .reason]' <<< "$OUT")" "the record"
  assert_equals 'fm-start-check.v1' "$(jq -r '.examined[0].start_check.schema' <<< "$OUT")" "the record of the check"
  assert_contains "$(jq -r '.examined[1].why' <<< "$OUT")" 'desktop is before it' "each machine has a reason"
  assert_equals "$before" "$(far_files)" "the check leaves a file on the other machine"
  machines 'in-use desktop' 'machine desktop far-lead personal' 'machine laptop local work,personal'
  place
  assert_choice 0 'laptop laptop=yes desktop=not-examined' "the machine in use moves to the end"
  machines 'in-use desktop' 'machine laptop local work,personal last' 'machine desktop far-lead personal'
  place
  assert_choice 0 'desktop desktop=yes laptop=not-examined' "a fixed last machine stays after the machine in use"
  machines 'in-use none' 'machine desktop far-lead personal' 'machine laptop local work,personal'
  place
  assert_choice 0 'desktop desktop=yes laptop=not-examined' "without a machine in use, the order of the file"
  pass "the machine in use is the last choice, and the record has each reason"
}

test_a_machine_that_cannot_work_gives_the_task_to_the_next_one() {
  new_case next
  : > "$CASE/offline"
  place
  assert_choice 0 'laptop desktop=no-answer laptop=yes' "an offline machine"
  assert_contains "$(jq -r '.examined[0].why' <<< "$OUT")" 'timed out' "the reason of an offline machine"
  rm "$CASE/offline"
  : > "$CASE/low-memory"
  place
  assert_choice 0 'laptop desktop=deferred laptop=yes' "a full machine"
  rm "$CASE/low-memory"
  rm -rf "$FAR/projects/app"
  place
  assert_choice 0 'laptop desktop=refused laptop=yes' "a machine without the project"
  rm "$FAR/config/start-check"
  place
  assert_contains "$(jq -r '.examined[0].why' <<< "$OUT")" 'config/start-check' "a home without the start check"
  mkdir "$FAR/data/$ID"
  printf 'own\n' > "$FAR/data/$ID/brief.md"
  place
  assert_contains "$(jq -r '.examined[0].why' <<< "$OUT")" "already has a task $ID" "a home with a task of that name"
  assert_equals own "$(cat "$FAR/data/$ID/brief.md")" "the brief of the other home changed"
  pass "a machine that cannot work gives the task to the next one"
}

test_another_machine_needs_no_backlog_item_before_the_handoff() {
  new_case backlog
  printf '## In flight\n\n## Queued\n\n## Done\n' | tee "$NEAR/data/backlog.md" > "$FAR/data/backlog.md"
  place
  assert_choice 0 'desktop desktop=yes laptop=not-examined' "the item is still in the backlog of the first home"
  place --machine laptop --reason 'the local start needs the item'
  assert_choice 1 'none desktop=not-examined laptop=refused' "a local start without an item"
  pass "another machine needs no backlog item before the handoff"
}

test_a_brief_stays_away_from_a_machine_without_permission() {
  new_case tenant
  contract '{"record": {"tenant": "work"}}'
  place
  assert_choice 0 'laptop desktop=not-permitted laptop=yes' "a machine of the other tenant"
  contract '{"item": "work/items/a"}'
  place
  assert_choice 0 'laptop desktop=not-permitted laptop=yes' "the tenant of the item"
  rm "$NEAR/data/$ID/contract.json"
  place
  assert_choice 0 'laptop desktop=not-permitted laptop=yes' "a task without a tenant"
  assert_absent "$CASE/connections" "a machine without permission was asked"
  place --tenant personal
  assert_choice 0 'desktop desktop=yes laptop=not-examined' "a tenant from the option"
  contract '{"item": "work/items/a", "record": {"tenant": "personal"}}'
  place
  expect_code 1 "$RC" "two tenants"
  assert_contains "$ERR" 'the task names two tenants: personal and work' "two tenants"
  pass "a brief stays away from a machine without permission"
}

test_a_request_asks_one_machine_only() {
  new_case request
  place --machine laptop --reason 'the camera is there'
  assert_choice 0 'laptop desktop=not-examined laptop=yes' "a requested machine"
  assert_equals 'the camera is there' "$(jq -r .reason <<< "$OUT")" "the reason of the request"
  : > "$CASE/offline"
  place --machine desktop --reason 'the graphics card is there'
  assert_choice 75 'none desktop=no-answer laptop=not-examined' "a requested machine that is offline"
  assert_contains "$ERR" 'desktop: no-answer: ' "the refusal names each machine"
  place --machine laptop
  expect_code 2 "$RC" "a request without a reason"
  place --machine unknown --reason text
  expect_code 1 "$RC" "a request for an unknown machine"
  pass "a request asks one machine only and needs a reason"
}

test_no_machine_ends_with_a_delay_or_a_refusal() {
  new_case none
  rm "$NEAR/config/start-check" "$FAR/config/start-check"
  place
  assert_choice 1 'none desktop=refused laptop=refused' "each machine refuses"
  : > "$CASE/low-memory"
  place
  assert_choice 75 'none desktop=deferred laptop=refused' "one machine defers"
  pass "no machine ends with a delay or a refusal"
}

test_an_incorrect_file_or_call_is_refused() {
  local text expected
  new_case bad
  while IFS='|' read -r text expected; do
    printf '%b\n' "$text" > "$NEAR/config/machines"
    place
    expect_code 1 "$RC" "$text"
    assert_contains "$ERR" "$expected" "$text"
  done <<'CASES'
machine laptop local personal|needs in-use
in-use other\nmachine laptop local personal|needs in-use
in-use laptop\nmachine laptop far-lead personal|needs one local machine
in-use laptop\nmachine laptop local|line 2 of config/machines
in-use laptop\nmachine laptop local personal\nmachine laptop far-lead personal|two times: laptop
in-use laptop\nmachine laptop local personal last\nmachine desktop far-lead personal last|only one machine is last
in-use laptop\nmachine laptop local personal\norder laptop|unknown name: order
CASES
  rm "$NEAR/config/machines"
  place
  assert_contains "$ERR" 'no list of machines' "an absent file"
  RC=0
  ERR=$(FM_HOME="$NEAR" "$ROOT/bin/fm-place.sh" "$ID" -- /srv/app 2>&1) || RC=$?
  expect_code 2 "$RC" "an absolute project path"
  RC=0
  ERR=$(FM_HOME="$NEAR" "$ROOT/bin/fm-place.sh" "$ID" -- projects/app --relaunch 2>&1) || RC=$?
  expect_code 2 "$RC" "a relaunch"
  assert_absent "$CASE/connections" "an incorrect call asked a machine"
  pass "an incorrect file or call is refused"
}

test_the_machine_in_use_is_the_last_choice
test_a_machine_that_cannot_work_gives_the_task_to_the_next_one
test_another_machine_needs_no_backlog_item_before_the_handoff
test_a_brief_stays_away_from_a_machine_without_permission
test_a_request_asks_one_machine_only
test_no_machine_ends_with_a_delay_or_a_refusal
test_an_incorrect_file_or_call_is_refused
