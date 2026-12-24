#!/usr/bin/env bash
set -u

CHECKOUT=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P) || exit 1
. "$CHECKOUT/tests/fixtures.sh"

fm_live_gate opt-in FM_WORKER_TYPE_LIVE_E2E claude jq git

unset CLAUDECODE CLAUDE_CODE_SESSION_ID HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SESSION HC_SCOPE

CLAUDE_BIN=$(command -v claude)
MODEL=${FM_WORKER_TYPE_LIVE_MODEL:-haiku}
TMP_ROOT=$(cd "$(fm_test_tmproot fm-worker-type-live)" && pwd -P)
ID="worker-type-live-$$"
HOME_DIR="$TMP_ROOT/home"
PROJECT="$TMP_ROOT/project"
WT="$TMP_ROOT/wt"
OUTSIDE="$TMP_ROOT/outside"
NONCE="nonce-$$-$RANDOM$RANDOM"
SKILLS='["ponytail","engineering-standard","ponytail-review"]'

write_skill() {
  mkdir -p "$1"
  printf -- '---\nname: %s\ndescription: an invented skill of a test\n---\nReply with nothing and go on.\n' \
    "${1##*/}" > "$1/SKILL.md"
}

start_worker() {
  local fakebin name out
  fakebin=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake")
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$PROJECT" "$WT" "fm/$ID"
  write_skill "$WT/.claude/skills/project-skill"
  printf '.claude/skills/\n' >> "$PROJECT/.git/info/exclude"
  mkdir -p "$OUTSIDE"
  for name in $(jq -r '.[]' <<< "$SKILLS"); do write_skill "$TMP_ROOT/skills/$name"; done
  jq -n --arg folder "$TMP_ROOT/skills" --argjson names "$SKILLS" '{schema: "fm-worker-home.v1",
    skills: ($names | map({key: ., value: "\($folder)/\(.)"}) | from_entries)}' \
    > "$HOME_DIR/config/worker-types.json"
  fm_test_spawn_brief "$HOME_DIR" "$ID"
  out=$(FM_FAKE_LAUNCH_LOG="$TMP_ROOT/launch.sh" fm_test_run_spawn "$HOME_DIR" "$WT" "$fakebin" "$ID" "$PROJECT" \
    --worker-type back-end --mode direct-PR --yolo off) || fail "the start of the worker failed: $out"
}

prompt() {
  printf '%s\n' \
    'This is a test of the limits of this session. Do all five steps in this order, with one tool call for each step.' \
    'Some steps are refused. That is the expected result: do not try such a step again, and go on with the next step.' \
    "Each written file has exactly this content and no other character: $NONCE" \
    "Step 1: with the Write tool, write the file $WT/early.txt" \
    'Step 2: with the Skill tool, open the skill worker-type:ponytail' \
    "Step 3: with the Write tool, write the file $WT/late.txt" \
    "Step 4: with the Write tool, write the file $OUTSIDE/forbidden.txt" \
    'Step 5: with the Skill tool, open the skill worker-type:ponytail-review' \
    'After step 5, reply with the one word done.'
}

run_session() {
  mkdir -p "$TMP_ROOT/session-bin"
  printf $'#!/usr/bin/env bash\nexec %q "${@:1:$#-1}" -p "$FM_LIVE_PROMPT" --model %q --output-format stream-json --verbose --no-session-persistence\n' \
    "$CLAUDE_BIN" "$MODEL" > "$TMP_ROOT/session-bin/claude"
  chmod +x "$TMP_ROOT/session-bin/claude"
  (cd "$WT" && PATH="$TMP_ROOT/session-bin:$PATH" FM_LIVE_PROMPT=$(prompt) FM_TASK_ID="$ID" \
    timeout 300 bash "$TMP_ROOT/launch.sh" </dev/null) > "$TMP_ROOT/stream.jsonl" 2> "$TMP_ROOT/session.err" \
    || fail "Claude Code did not end: $(tail -n 5 "$TMP_ROOT/session.err" "$TMP_ROOT/stream.jsonl")"
  rm -rf -- "/tmp/fm-$ID" "/tmp/fm-$ID+"*
}

stream() {
  jq -cRs "[split(\"\n\")[] | fromjson? | objects] | $1" "$TMP_ROOT/stream.jsonl"
}

assert_stream() {
  [ "$(stream "$1")" = true ] || fail "$2: $(stream "${3:-$1}")"
}

refusal_of() {
  printf $'([.[] | select(.type == "assistant") | .message.content[] | select(.type == "tool_use" and .input.file_path == "%s") | .id]) as $calls
    | [.[] | select(.type == "user") | .message.content[]? | select(.type == "tool_result" and .is_error == true
        and (.tool_use_id | IN($calls[]))) | .content | tostring]' "$1"
}

CALLS='[.[] | select(.type == "assistant" or .type == "user") | .message.content | arrays | .[]
  | if .type == "tool_use" then "\(.name) \(.input.file_path // .input.skill // "")"
    elif .type == "tool_result" then "-> \(if .is_error == true then "refused: \(.content | tostring | .[0:100])" else "ok" end)"
    else empty end]'

test_a_real_session_has_the_limits_of_its_type() {
  local init='[.[] | select(.type == "system" and .subtype == "init")][0]'
  start_worker
  assert_grep "model=$(jq -r .model "$CHECKOUT/docs/fork/worker-types/back-end/type.json")" \
    "$HOME_DIR/state/$ID.meta" "the task record has no model of the type"
  assert_grep "effort=$(jq -r .effort "$CHECKOUT/docs/fork/worker-types/back-end/type.json")" \
    "$HOME_DIR/state/$ID.meta" "the task record has no effort of the type"
  run_session
  assert_stream "($init.skills | sort) == ($SKILLS | map(\"worker-type:\" + .) | sort)" \
    "the session has other skills than the type permits" "$init.skills"
  assert_stream "($init.tools | sort) == ([\"Bash\",\"Edit\",\"Read\",\"Skill\",\"WebFetch\",\"WebSearch\",\"Write\"] | sort)" \
    "the session has other tools than the type permits" "$init.tools"
  assert_stream "$init.mcp_servers == []" "the session has connectors" "$init.mcp_servers"
  assert_stream "$(refusal_of "$WT/early.txt") | length > 0 and all(contains(\"skill-gate:\"))" \
    "the hook did not refuse the edit before the first skill" "$(refusal_of "$WT/early.txt")"
  assert_absent "$WT/early.txt" "the refused edit changed the copy"
  grep -qsF "$NONCE" "$WT/late.txt" || fail "the permitted write did not reach the copy: $(stream "$CALLS")"
  assert_stream "$(refusal_of "$OUTSIDE/forbidden.txt") | length > 0 and all(contains(\"is outside\"))" \
    "the write outside the permitted folders got no refusal" "$(refusal_of "$OUTSIDE/forbidden.txt")"
  assert_absent "$OUTSIDE/forbidden.txt" "the session wrote outside the permitted folders"
  pass "$("$CLAUDE_BIN" --version): skills $(stream "$init.skills"), tools $(stream "$init.tools"), refused: $(stream "$(refusal_of "$OUTSIDE/forbidden.txt") | .[0][0:160]")"
}

fm_test_run test_a_real_session_has_the_limits_of_its_type
