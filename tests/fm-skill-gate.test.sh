#!/usr/bin/env bash
set -u

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$REPO/tests/lib.sh"
. "$REPO/tests/fixtures/fm-fake-claude-lists.sh"

GATE="$ROOT/bin/fm-skill-gate.sh"
TMP_ROOT=$(fm_test_tmproot fm-skill-gate)
SPEC='first=ponytail ui=product-design end=ponytail-review'
SKILLS='"ponytail:ponytail","ponytail:ponytail-review","product-design"'

make_case() {
  CASE="$TMP_ROOT/$1"
  WT="$CASE/wt"
  STATUS="$CASE/task.status"
  mkdir -p "$CASE/bin"
  fm_git_init_commit "$WT"
  : > "$STATUS"
  printf '#!/bin/sh\nprintf '\''%%s\\n'\'' '\''{"type":"system","subtype":"init","skills":[%s]}'\''\n' \
    "${2-$SKILLS}" > "$CASE/bin/claude"
  chmod +x "$CASE/bin/claude"
}

hook() {
  local rc=0
  OUT=$(printf '%s' "$1" | PATH="$CASE/bin:$PATH" "$GATE" hook "$CASE/gate" "$WT" "$STATUS" "$SPEC" 2>&1) || rc=$?
  return "$rc"
}

event_json() {
  jq -cn --arg e "$1" --argjson more "${2:-{\}}" '{hook_event_name:$e,session_id:"s1"} + $more'
}

session_start() { hook "$(event_json SessionStart)"; }

edit() { hook "$(event_json PreToolUse "$(jq -cn --arg p "$1" '{tool_name:"Edit",tool_input:{file_path:$p}}')")"; }

shell_call() { hook "$(event_json PreToolUse "$(jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}')")"; }

open_skill() {
  hook "$(event_json PostToolUse "$(jq -cn --arg s "$1" --arg a "${2:-}" \
    '{tool_name:"Skill",tool_input:{skill:$s}} + (if $a == "" then {} else {agent_id:$a} end)')")"
}

type_skill() { hook "$(event_json UserPromptExpansion "$(jq -cn --arg c "$1" '{command_name:$c}')")"; }

stop() { hook "$(event_json Stop)"; }

allows() {
  local label=$1 rc=0
  shift
  "$@" || rc=$?
  expect_code 0 "$rc" "$label: $OUT"
}

refuses() {
  local label=$1 needle=$2 rc=0
  shift 2
  "$@" || rc=$?
  expect_code 2 "$rc" "$label: $OUT"
  assert_contains "$OUT" "$needle" "$label"
}

test_first_edit_needs_the_first_skill() {
  make_case first
  session_start
  refuses "an edit before the skill" ponytail edit "$WT/a.py"
  allows "a file outside the copy" edit "$CASE/result.json"
  open_skill ponytail:ponytail sub-agent
  refuses "a subagent does not open the skill for the worker" ponytail edit "$WT/a.py"
  open_skill ponytail:ponytail
  allows "the same edit after the skill" edit "$WT/a.py"
  pass "the first edit is refused until the first skill is open"
}

test_a_typed_skill_counts() {
  make_case typed
  session_start
  type_skill ponytail:ponytail
  allows "an edit after a typed skill" edit "$WT/a.py"
  pass "a skill that is typed as a command counts as open"
}

test_a_user_interface_file_needs_the_design_skill() {
  make_case ui
  session_start
  open_skill ponytail
  allows "a file that is not user interface" edit "$WT/a.py"
  refuses "a user interface file" product-design edit "$WT/a.vue"
  open_skill product-design
  allows "the same file after the design skill" edit "$WT/a.vue"
  pass "a user interface file also needs the design skill"
}

test_the_end_needs_a_review_of_the_last_change() {
  make_case review
  session_start
  allows "an end with no change" stop
  open_skill ponytail
  printf 'x = 1\n' > "$WT/a.py"
  refuses "an end with no review" ponytail-review stop
  open_skill ponytail-review
  allows "an end after the review" stop
  printf 'x = 2\n' > "$WT/a.py"
  refuses "a new edit after the review" ponytail-review stop
  open_skill ponytail:ponytail-review
  allows "an end after the second review" stop
  git -C "$WT" add -A
  git -C "$WT" -c user.name=t -c user.email=t@example.invalid commit -qm change
  allows "a commit of reviewed work" stop
  pass "the end is refused until the review skill opens after the last change"
}

test_the_end_sees_a_change_that_no_hook_saw() {
  make_case hidden
  session_start
  printf '<p></p>\n' > "$WT/page.html"
  refuses "a change by an unseen route" ponytail-review stop
  assert_contains "$OUT" product-design "the end must also name the design skill"
  assert_contains "$OUT" 'ponytail,' "the end must also name the first skill"
  pass "the end sees a change that no hook saw"
}

test_shell_writes_are_edits() {
  make_case shell
  session_start
  local command
  for command in 'echo x > a.py' "cat >> '$WT/a.py' <<'EOF'" 'printf x | tee -a src/a.ts' \
    "sed -i 's/a/b/' a.py" 'git apply fix.patch' 'run &> out.log' 'echo a > "out file.py"' $'ls\ntee b.py < a.py'; do
    refuses "shell write: $command" ponytail shell_call "$command"
  done
  for command in 'ls -la 2>&1' 'make >/dev/null' "echo 'done [at=1]: x' >> '$STATUS'" \
    'grep -c "a => b" a.py' 'jq -n 1 > /tmp/out.json' 'git commit -m "a > b"' 'grep tee a.py' \
    "echo 'blocked [at=1]: need <input> now' >> '$STATUS'"; do
    allows "not a write in the copy: $command" shell_call "$command"
  done
  open_skill ponytail
  refuses "a shell write of a user interface file" product-design shell_call 'echo x > a.css'
  pass "a visible shell write in the copy counts as an edit"
}

test_a_waiting_worker_can_end_its_turn() {
  make_case waiting
  session_start
  printf 'x = 1\n' > "$WT/a.py"
  touch -d '1 minute ago' "$WT/a.py"
  local verb
  for verb in blocked needs-decision paused failed; do
    printf '%s [at=1]: why\n' "$verb" > "$STATUS"
    allows "a $verb worker" stop
  done
  printf 'done [at=1]: PR x\n' > "$STATUS"
  refuses "a done worker" ponytail-review stop
  printf 'paused [at=1]: old wait\n' > "$STATUS"
  touch -d '2 minutes ago' "$STATUS"
  refuses "a wait line older than the last change" ponytail-review stop
  pass "a worker that asks or waits can end its turn"
}

say() {
  printf '%s [at=1]: %s\n' "$1" "${2:-why}" >> "$STATUS"
}

withdraw() {
  say 'working [key=done-withdrawn]' 'the work is not done'
}

test_a_done_stays_open_until_the_review() {
  local verb
  make_case done-then-failed
  session_start
  printf 'x = 1\n' > "$WT/a.py"
  touch -d '1 minute ago' "$WT/a.py"
  say 'done'
  say failed
  allows "a failure after a done takes the done back" stop
  for verb in needs-decision blocked paused; do
    make_case "done-then-$verb"
    session_start
    printf 'x = 1\n' > "$WT/a.py"
    touch -d '1 minute ago' "$WT/a.py"
    say 'done'
    say "$verb"
    refuses "a $verb line after a done" done-withdrawn stop
    withdraw
    say "$verb"
    allows "a done taken back and then a $verb line" stop
  done
  make_case done-taken-back-first
  session_start
  printf 'x = 1\n' > "$WT/a.py"
  touch -d '1 minute ago' "$WT/a.py"
  say 'done'
  withdraw
  refuses "a done taken back without a question" ponytail-review stop
  assert_not_contains "$OUT" done-withdrawn "a done that is taken back is still named"
  say needs-decision
  allows "a done taken back and then a question" stop
  pass "a done stays open until the review, also after a later line"
}

test_a_reviewed_done_is_closed() {
  make_case done-reviewed
  session_start
  printf 'x = 1\n' > "$WT/a.py"
  say 'done'
  open_skill ponytail
  open_skill ponytail-review
  allows "a done with its review" stop
  printf 'y = 1\n' > "$WT/b.py"
  touch -d '1 minute ago' "$WT/a.py" "$WT/b.py"
  say needs-decision
  allows "a later change and a question" stop
  pass "a done with its review does not block a later question"
}

test_an_older_done_is_not_of_this_session() {
  make_case done-before
  say 'done'
  session_start
  printf 'x = 1\n' > "$WT/a.py"
  touch -d '1 minute ago' "$WT/a.py"
  say needs-decision
  allows "a question after a done of an earlier session" stop
  pass "a done from before the session does not block"
}

test_the_end_gate_cannot_loop() {
  make_case loop
  session_start
  printf 'x = 1\n' > "$WT/a.py"
  local n
  for n in 1 2 3; do
    refuses "refusal $n" ponytail-review stop
  done
  allows "the fourth end" stop
  assert_grep 'blocked [key=skill-gate]' "$STATUS" "the gate must report blocked"
  assert_grep 'ponytail-review' "$STATUS" "the report must give the reason"
  allows "a later end" stop
  [ "$(grep -c skill-gate "$STATUS")" -eq 1 ] || fail "the gate must report one time"
  pass "after three refusals the gate reports blocked and permits the end"
}

test_a_copy_that_changes_by_itself_cannot_loop() {
  make_case selfchange
  session_start
  open_skill ponytail
  local n
  for n in 1 2 3; do
    printf '%s\n' "$n" >> "$WT/run.log"
    refuses "refusal $n of a changing copy" ponytail-review stop
    open_skill ponytail-review
    printf 'after %s\n' "$n" >> "$WT/run.log"
  done
  allows "the fourth end of a changing copy" stop
  assert_grep 'blocked [key=skill-gate]' "$STATUS" "the gate must report blocked"
  pass "a review skill that opens does not reset the refusal count"
}

test_a_reviewed_end_resets_the_count() {
  make_case recount
  session_start
  open_skill ponytail
  local n
  for n in 1 2; do
    printf '%s\n' "$n" > "$WT/a.py"
    refuses "refusal $n" ponytail-review stop
  done
  open_skill ponytail-review
  allows "an end with a valid review" stop
  printf 'more\n' > "$WT/a.py"
  for n in 1 2 3; do
    refuses "new refusal $n" ponytail-review stop
  done
  [ ! -s "$STATUS" ] || fail "three refusals after a valid end must not report: $(cat "$STATUS")"
  pass "an end with a valid review resets the refusal count"
}

test_a_slow_skill_list_turns_the_gate_off() {
  make_case slowlist
  printf '#!/bin/sh\nexec sleep 20\n' > "$CASE/bin/claude"
  local start=$SECONDS
  FM_SKILL_GATE_LIST_SECS=1 session_start
  [ $((SECONDS - start)) -lt 15 ] || fail "the skill list was not time-limited"
  assert_grep 'the gate is off' "$STATUS" "the stand-down must be reported"
  allows "an edit" edit "$WT/a.py"
  pass "a skill list that does not return turns the gate off"
}

test_a_missing_skill_is_reported_and_not_required() {
  make_case missing '"ponytail:ponytail"'
  session_start
  assert_contains "$OUT" 'ponytail-review' "the worker must see the missing skill at the start"
  assert_grep 'working' "$STATUS" "the start must report to the status file"
  assert_grep 'product-design' "$STATUS" "the report must name the skill"
  refuses "the present skill is still required" ponytail edit "$WT/a.vue"
  open_skill ponytail
  allows "a user interface file with no design skill in the session" edit "$WT/a.vue"
  printf 'x = 1\n' > "$WT/a.py"
  allows "an end with no review skill in the session" stop
  pass "a skill that the session does not have is reported and not required"
}

test_an_unreadable_skill_list_turns_the_gate_off() {
  make_case nolist
  printf '#!/bin/sh\nexit 1\n' > "$CASE/bin/claude"
  session_start
  assert_grep 'the gate is off' "$STATUS" "the stand-down must be reported"
  allows "an edit" edit "$WT/a.py"
  printf 'x = 1\n' > "$WT/a.py"
  allows "an end" stop
  pass "with no skill list the gate reports and does not lock the worker"
}

test_each_session_starts_clean() {
  make_case sessions
  session_start
  open_skill ponytail
  local rc=0
  hook "$(jq -cn --arg p "$WT/a.py" '{hook_event_name:"PreToolUse",session_id:"s2",tool_name:"Edit",tool_input:{file_path:$p}}')" || rc=$?
  expect_code 2 "$rc" "a new session must not inherit an open skill: $OUT"
  pass "each session starts with a clean state"
}

test_a_gate_without_a_state_refuses() {
  make_case nostate
  mkdir "$CASE/gate"
  chmod 500 "$CASE/gate"
  refuses "an edit without a state" "cannot keep its state" edit "$WT/a.py"
  allows "a file outside the copy" edit "$CASE/result.json"
  refuses "the first end without a state" "cannot keep its state" stop
  allows "the next end, so that the end cannot loop" hook "$(event_json Stop '{"stop_hook_active":true}')"
  assert_grep "blocked [key=skill-gate]" "$STATUS" "the permitted end should leave a blocker"
  chmod 700 "$CASE/gate"
  make_case lost-state
  session_start
  chmod 000 "$CASE/gate/s1/first"
  refuses "an edit with a state that cannot be read" "cannot keep its state" edit "$WT/a.py"
  chmod 600 "$CASE/gate/s1/first"
  open_skill ponytail
  chmod 400 "$CASE/gate/s1/opened"
  refuses "an edit with a state that cannot be written" "cannot keep its state" edit "$WT/a.py"
  pass "a gate that cannot keep its state refuses, and never permits"
}

test_a_gate_works_when_the_git_data_is_read_only() {
  local rc=0
  make_case readonly-git
  printf 'kept\n' >"$WT/untracked.py"
  find "$WT/.git" -type d -exec chmod 500 {} +
  (
    session_start
    refuses "an edit before the skill, with read-only Git data" ponytail edit "$WT/a.py"
    open_skill ponytail
    printf 'changed\n' >"$WT/later.py"
    refuses "an end after a change, with read-only Git data" ponytail-review stop
  ) || rc=$?
  find "$WT/.git" -type d -exec chmod 700 {} +
  [ "$rc" = 0 ] || fail "the gate did not work with read-only Git data"
  pass "the gate works when the Git data is read-only"
}

test_the_task_line_is_validated() {
  local brief="$TMP_ROOT/brief.md" out rc=0 bad
  printf 'text\n' > "$brief"
  out=$("$GATE" spec "$brief") || fail "a brief with no line must pass"
  [ -z "$out" ] || fail "a brief with no line has no gate, got '$out'"
  printf 'Skill gate: %s\n' "$SPEC" > "$brief"
  out=$("$GATE" spec "$brief") || fail "a valid line must pass"
  [ "$out" = "$SPEC" ] || fail "spec was not read: '$out'"
  for bad in 'Skill gate:' 'Skill gate: last=x' 'Skill gate: end=a end=b' 'Skill gate: end=a;rm' \
    $'Skill gate: end=a\nSkill gate: end=b'; do
    printf '%s\n' "$bad" > "$brief"
    rc=0
    out=$("$GATE" spec "$brief" 2>&1) || rc=$?
    expect_code 1 "$rc" "$bad: $out"
  done
  pass "the task line is read and validated"
}

listed_hook() {
  local rc=0
  OUT=$(printf '%s' "$1" | PATH="$CASE/bin:$PATH" "$GATE" hook "$CASE/gate" "$WT" "$STATUS" "$SPEC" "$CASE/skills.txt" 2>&1) || rc=$?
  return "$rc"
}

listed_edit() {
  listed_hook "$(event_json PreToolUse "$(jq -cn --arg p "$1" '{tool_name:"Edit",tool_input:{file_path:$p}}')")"
}

listed_open() {
  listed_hook "$(event_json PostToolUse "$(jq -cn --arg s "$1" '{tool_name:"Skill",tool_input:{skill:$s}}')")"
}

listed_stop() { listed_hook "$(event_json Stop)"; }

make_listed_case() {
  make_case "$1"
  printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$CASE/asked" > "$CASE/bin/claude"
}

test_a_session_list_replaces_the_question_to_the_runtime() {
  make_listed_case sessionlist
  printf 'worker-type:ponytail\n' > "$CASE/skills.txt"
  listed_hook "$(event_json SessionStart)"
  assert_absent "$CASE/asked" "the gate asked the runtime although it has a list"
  assert_grep 'ponytail-review' "$STATUS" "a skill that the session does not have is reported"
  refuses "an edit before the skill" ponytail listed_edit "$WT/a.py"
  listed_open worker-type:ponytail
  allows "an edit after the skill of the session" listed_edit "$WT/a.py"
  printf 'x = 1\n' > "$WT/a.py"
  allows "an end with no review skill in the session" listed_stop
  pass "the gate reads the skill list of the session"
}

test_an_empty_session_list_requires_nothing() {
  make_listed_case emptylist
  : > "$CASE/skills.txt"
  listed_hook "$(event_json SessionStart)"
  assert_grep 'this session does not have' "$STATUS" "the missing skills must be reported"
  assert_no_grep 'the gate is off' "$STATUS" "an empty list is not a list that cannot be read"
  allows "an edit" listed_edit "$WT/a.py"
  pass "a session with none of the skills gets a report and no refusal"
}

test_an_absent_session_list_requires_each_skill() {
  make_listed_case nosessionlist
  listed_hook "$(event_json SessionStart)"
  assert_grep 'requires each skill' "$STATUS" "the gate must report the absent list"
  refuses "an edit before the skill" ponytail listed_edit "$WT/a.py"
  listed_open ponytail
  printf 'x = 1\n' > "$WT/a.py"
  refuses "an end with no review" ponytail-review listed_stop
  pass "a session list that cannot be read does not make the gate weaker"
}

test_the_install_keeps_an_end_refusal_without_an_end_command() {
  local settings="$TMP_ROOT/no-stop.json"
  printf '{"hooks":{"Stop":[]}}\n' > "$settings"
  "$GATE" install "$settings" "$SPEC" "$TMP_ROOT/no-stop-gate" "$TMP_ROOT" "$TMP_ROOT/status" "$TMP_ROOT/list" \
    || fail "install"
  [ "$(jq -r '.hooks.Stop[0].hooks[0].type' "$settings")" = command ] || fail "no end hook: $(cat "$settings")"
  assert_contains "$(jq -r '.hooks.Stop[0].hooks[0].command' "$settings")" "'$TMP_ROOT/list'" "the list is in the command"
  pass "an install without an end command adds its own end hook"
}

build_typed_session() {
  CASE="$TMP_ROOT/typed"
  local account="$CASE/user/.claude" home="$CASE/home" name
  WT="$CASE/copy"
  SESSION="$home/state/t1.worker-type"
  STATUS="$home/state/t1.status"
  mkdir -p "$account" "$home/config" "$home/state" "$CASE/skills" "$CASE/fake" "$CASE/bin"
  fm_git_init_commit "$CASE/proj"
  git -C "$CASE/proj" worktree add -q "$WT" -b work
  for name in ponytail ponytail-review; do
    mkdir -p "$CASE/skills/$name"
    printf -- '---\nname: %s\n---\ntext\n' "$name" > "$CASE/skills/$name/SKILL.md"
  done
  jq -n --arg skills "$CASE/skills" '{schema: "fm-worker-home.v1",
    skills: (["ponytail", "ponytail-review"] | map({key: ., value: "\($skills)/\(.)"}) | from_entries)}' \
    > "$home/config/worker-types.json"
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo turn-ended"}]}]}}\n' > "$CASE/start-hooks.json"
  printf '[]\n' > "$CASE/fake/plugins.json"
  fm_test_fake_claude_lists "$CASE/bin/claude"
  typed build back-end t1 "$WT" "$CASE/start-hooks.json" > "$CASE/build.log" || fail "build: $(cat "$CASE/build.log")"
}

typed() {
  env -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_ROOT_OVERRIDE \
    HOME="$CASE/user" CLAUDE_CONFIG_DIR="$CASE/user/.claude" FM_HOME="$CASE/home" FAKE="$CASE/fake" \
    PATH="$CASE/bin:$PATH" "$ROOT/bin/fm-worker-type.sh" "$@" 2>&1
}

session_hook() {
  local event=$1 rc=0 command
  command=$(jq -r --arg event "$event" '.hooks[$event][0].hooks[0].command' "$SESSION/settings.json")
  OUT=$(printf '%s' "$2" | FAKE="$CASE/fake" PATH="$CASE/bin:$PATH" sh -c "$command" 2>&1) || rc=$?
  return "$rc"
}

session_edit() {
  session_hook PreToolUse "$(event_json PreToolUse "$(jq -cn --arg p "$WT/a.py" '{tool_name:"Edit",tool_input:{file_path:$p}}')")"
}

test_a_worker_with_a_type_is_refused_before_the_skill_opens() {
  build_typed_session
  : > "$CASE/fake/calls"
  refuses "an edit before the skill of the type" ponytail session_edit
  [ ! -s "$CASE/fake/calls" ] || fail "the gate asked the runtime: $(cat "$CASE/fake/calls")"
  session_hook PostToolUse "$(event_json PostToolUse '{"tool_name":"Skill","tool_input":{"skill":"worker-type:ponytail"}}')"
  allows "the same edit after the skill" session_edit
  printf 'x = 1\n' > "$WT/a.py"
  refuses "an end with no review" ponytail-review session_hook Stop "$(event_json Stop)"
  assert_not_contains "$OUT" turn-ended "a refused end must not report the end of the turn"
  assert_grep 'first=ponytail end=ponytail-review' "$SESSION/rules.md" "the rules give the gate value"
  pass "a worker with a type is refused before the skill opens, without a line in the brief"
}

test_a_type_on_a_runtime_without_hooks_keeps_the_instruction() {
  CASE="$TMP_ROOT/typed"
  local out
  out=$(typed rules back-end t1) || fail "rules: $out"
  assert_contains "$out" 'first=ponytail end=ponytail-review' "the rules give the gate value"
  assert_not_contains "$out" 'A hook refuses' "a runtime without hooks has no refusal"
  assert_grep 'has no skill gate' "$CASE/home/state/t1.status" "the missing gate must be reported"
  pass "a runtime without hooks gets the order of the skills as text"
}

fm_test_run \
  test_a_session_list_replaces_the_question_to_the_runtime \
  test_an_empty_session_list_requires_nothing \
  test_an_absent_session_list_requires_each_skill \
  test_the_install_keeps_an_end_refusal_without_an_end_command \
  test_a_worker_with_a_type_is_refused_before_the_skill_opens \
  test_a_type_on_a_runtime_without_hooks_keeps_the_instruction \
  test_first_edit_needs_the_first_skill \
  test_a_typed_skill_counts \
  test_a_user_interface_file_needs_the_design_skill \
  test_the_end_needs_a_review_of_the_last_change \
  test_the_end_sees_a_change_that_no_hook_saw \
  test_shell_writes_are_edits \
  test_a_waiting_worker_can_end_its_turn \
  test_a_done_stays_open_until_the_review \
  test_a_reviewed_done_is_closed \
  test_an_older_done_is_not_of_this_session \
  test_the_end_gate_cannot_loop \
  test_a_copy_that_changes_by_itself_cannot_loop \
  test_a_reviewed_end_resets_the_count \
  test_a_slow_skill_list_turns_the_gate_off \
  test_a_missing_skill_is_reported_and_not_required \
  test_an_unreadable_skill_list_turns_the_gate_off \
  test_each_session_starts_clean \
  test_a_gate_without_a_state_refuses \
  test_a_gate_works_when_the_git_data_is_read_only \
  test_the_task_line_is_validated
