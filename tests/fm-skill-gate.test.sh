#!/usr/bin/env bash
set -u

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$REPO/tests/lib.sh"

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

fm_test_run \
  test_first_edit_needs_the_first_skill \
  test_a_typed_skill_counts \
  test_a_user_interface_file_needs_the_design_skill \
  test_the_end_needs_a_review_of_the_last_change \
  test_the_end_sees_a_change_that_no_hook_saw \
  test_shell_writes_are_edits \
  test_a_waiting_worker_can_end_its_turn \
  test_the_end_gate_cannot_loop \
  test_a_copy_that_changes_by_itself_cannot_loop \
  test_a_reviewed_end_resets_the_count \
  test_a_slow_skill_list_turns_the_gate_off \
  test_a_missing_skill_is_reported_and_not_required \
  test_an_unreadable_skill_list_turns_the_gate_off \
  test_each_session_starts_clean \
  test_the_task_line_is_validated
