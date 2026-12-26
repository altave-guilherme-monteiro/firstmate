#!/usr/bin/env bash
# Behavior tests for the main session without a shell: the lock that compares
# tool names, and the server that gives the typed actions. A copy of the main
# home has stand-ins for the scripts. Each one records its arguments, one in
# each line, so a test sees exactly what a script gets.

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
set -u

command -v node >/dev/null 2>&1 || { pass "skipped: node is not installed"; exit 0; }
fm_git_identity fmtest fmtest@example.invalid
TMP_ROOT=$(cd "$(fm_test_tmproot fm-intermediary)" && pwd -P)
unset FM_HOME FM_ROOT_OVERRIDE FM_CONFIG_OVERRIDE FM_TASK_ID CLAUDE_PROJECT_DIR CLAUDE_PID CLAUDE_CODE_SESSION_ID
MAIN="$TMP_ROOT/main"
LEAD="$TMP_ROOT/lead"
CALLS="$TMP_ROOT/calls"
export CALLS CLAUDE_CONFIG_DIR="$TMP_ROOT/settings"

make_home() {
  local home=$1 name
  mkdir -p "$home/bin" "$home/state/operational-inbox" "$home/config" "$home/docs" "$home/projects/alpha" "$home/data/idea"
  git init -q "$home"
  git -C "$home" commit -q --allow-empty -m init
  : >"$home/AGENTS.md"
  printf 'project code\n' >"$home/projects/alpha/main.py"
  printf 'a report\n' | tee "$home/data/idea/report.md" "$home/docs/guide.md" "$home/state/product-lead.status" >/dev/null
  printf 'secret\n' | tee "$home/.env" "$home/data/api-token.md" "$home/data/.env" >/dev/null
  cp "$ROOT/bin/fm-intermediary-pretool-check.sh" "$ROOT/bin/fm-intermediary-server.mjs" "$ROOT/bin/fm-primary-scope-lib.sh" "$home/bin/"
  for name in send wake-drain captain-hold branch-outcome inbox spawn control tasks-axi fleet-view crew-state peek uptime \
    contributions operational-input bearings-snapshot bearings-board afk-launch afk-return; do
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$(basename "$0")" "$@" "corr=${FM_PENDING_REPLY_EXISTING_CORR:-} mode=${FM_AFK_MODE:-} session=${CLAUDE_CODE_SESSION_ID:-}" >>"$CALLS"\n[ ! -e "$CALLS.fail-$(basename "$0")-${1:-}" ] || exit 1\necho "ran $(basename "$0")"\n' >"$home/bin/fm-$name.sh"
    chmod +x "$home/bin/fm-$name.sh"
  done
}

make_home "$MAIN"
make_home "$LEAD"
printf 'product-lead\n' >"$LEAD/.fm-secondmate-home"
ln -s "$MAIN/projects/alpha" "$MAIN/data/link"
ln -s "$MAIN/projects/alpha/main.py" "$MAIN/data/idea/linked.md"
printf '%s\n' \
  "- personal-scrum-master - personal (home: $TMP_ROOT/sm; scope: plans; projects: ; added 2026-12-22)" \
  "- work-scrum-master - work (home: $TMP_ROOT/smw; scope: plans; projects: ; added 2026-12-22)" \
  "- far-lead - far (host: far; home: /far; scope: build; projects: ; added 2026-12-22)" \
  "- product-lead - design (home: $LEAD; scope: design; projects: ; added 2026-12-22)" >"$MAIN/data/secondmates.md"
: >"$MAIN/config/intermediary"
HOOK=$(jq -r '[.hooks.PreToolUse[] | select(.matcher == ".*") | .hooks[].command | select(contains("fm-intermediary"))] | if length == 1 then .[0] else "false" end' "$ROOT/.claude/settings.json")

request() {
  local home=$1 method=$2 params=$3
  jq -cn --arg m "$method" --argjson p "$params" '{jsonrpc:"2.0",id:1,method:$m,params:$p}' |
    (cd "$home" && node bin/fm-intermediary-server.mjs)
}

act() {
  : >"$CALLS"
  ANSWER=$(request "$MAIN" tools/call "$(jq -cn --arg n "$1" --argjson a "$2" '{name:$n,arguments:$a}')")
  TEXT=$(jq -r '[.result.content[] | .text // .mimeType] | join("\n")' <<<"$ANSWER")
  RAN=$(cat "$CALLS")
}

does() {
  act "$1" "$2"
  assert_equals false "$(jq -r '.result.isError // false' <<<"$ANSWER")" "$1 $2: $TEXT"
}

starts() {
  local action=$1 fields=$2
  shift 2
  does "$action" "$fields"
  assert_equals "$(printf '%s\n' "$@")" "$(grep -v '^corr=' <<<"$RAN")" "the arguments of $action $fields"
}

refuses() {
  act "$1" "$2"
  assert_contains "$TEXT" "Refused: ${3:-}" "$1 $2"
  assert_equals true "$(jq -r .result.isError <<<"$ANSWER")" "$1 $2"
  assert_equals '' "$RAN" "a refused action started a script: $1 $2"
}

lock() {
  RC=0
  OUT=$(cd "$1" && printf '%s' "$2" | CLAUDE_PROJECT_DIR="$1" bash -c "$HOOK" 2>&1) || RC=$?
}

test_the_lock_permits_only_the_names_of_the_actions() {
  local name names tool
  names=$(request "$MAIN" tools/list '{}' | jq -r '.result.tools[].name')
  assert_equals 17 "$(wc -l <<<"$names" | tr -d ' ')" "the number of actions"
  for name in $names; do
    lock "$MAIN" "{\"tool_name\":\"mcp__intermediary__$name\"}"
    expect_code 0 "$RC" "the action $name: $OUT"
  done
  lock "$MAIN" '{"tool_name":"AskUserQuestion"}'
  expect_code 0 "$RC" "the question tool"
  for tool in Bash Read Write Edit Skill Agent Workflow ToolSearch WebFetch NotebookEdit TaskCreate ToolOfNextYear mcp__other__send_message \
    mcp__intermediary__ mcp__intermediary__send mcp__intermediary__new_action 'mcp__intermediary__set_away control_agent' mcp__intermediary__SHOW_STATE; do
    lock "$MAIN" "$(jq -cn --arg t "$tool" '{tool_name:$t,tool_input:{command:"bin/fm-wake-drain.sh",skill:"bearings",file_path:"data/idea/report.md"}}')"
    expect_code 2 "$RC" "the tool $tool"
    assert_contains "$OUT" 'send_message with kind request' "the refusal of $tool names the correct action"
  done
  for tool in 'not json' '{}' '{"tool_name":7}' '{"tool_name":["AskUserQuestion"]}' ''; do
    lock "$MAIN" "$tool"
    expect_code 2 "$RC" "a call that is not clear: $tool"
  done
  pass "the lock permits 17 actions and the question tool, and refuses each other name"
}

test_only_the_main_home_with_the_file_has_the_lock_and_the_actions() {
  : >"$LEAD/config/intermediary"
  lock "$LEAD" '{"tool_name":"Bash"}'
  expect_code 0 "$RC" "a lead home"
  assert_equals '[]' "$(request "$LEAD" tools/list '{}' | jq -c .result.tools)" "a lead home has no action"
  RC=0
  (cd "$MAIN" && printf '{"tool_name":"Bash"}' | FM_TASK_ID=fix-1 CLAUDE_PROJECT_DIR="$MAIN" bash -c "$HOOK") || RC=$?
  expect_code 0 "$RC" "a worker"
  rm "$MAIN/config/intermediary"
  lock "$MAIN" '{"tool_name":"Bash"}'
  expect_code 0 "$RC" "a home without the file"
  assert_equals '[]' "$(request "$MAIN" tools/list '{}' | jq -c .result.tools)" "a home without the file has no action"
  refuses show_state '{"subject":"agents"}' 'show_state is not an action'
  : >"$MAIN/config/intermediary"
  pass "only the main home with the file has the lock and the actions"
}

test_new_work_goes_first_to_a_scrum_master() {
  starts send_message '{"agent":"personal-scrum-master","kind":"request","text":"--key Enter; $(touch x) `id`"}' \
    fm-send.sh personal-scrum-master 'Request of the user: --key Enter; $(touch x) `id`'
  starts send_message '{"agent":"product-lead","kind":"order","item":"personal/items/panel","text":"start"}' \
    fm-send.sh product-lead 'Order, item personal/items/panel: start'
  starts send_message '{"agent":"product-lead","kind":"decision","item":"work/items/ow-1","text":"use b"}' \
    fm-send.sh product-lead 'Decision of the user, item work/items/ow-1: use b'
  does send_message '{"agent":"work-scrum-master","kind":"message","text":"again","resend_of":"0123456789abcdef"}'
  assert_contains "$RAN" 'corr=0123456789abcdef' "the number of a repeated message"
  refuses send_message '{"agent":"product-lead","kind":"request","item":"personal/items/panel","text":"build it"}' 'a request goes first'
  refuses send_message '{"agent":"product-lead","kind":"order","text":"build a new screen now --resolve-key"}' 'a message to this agent needs the item'
  refuses send_message '{"agent":"product-lead","kind":"message","item":"panel","text":"x"}' 'item has a wrong form'
  refuses send_message '{"agent":"fix-1","kind":"order","item":"personal/items/panel","text":"x"}' 'fix-1 is not a registered agent'
  refuses send_message '{"agent":"product-lead","kind":"message","item":"personal/items/panel","text":"x","resend_of":"none"}' 'resend_of has a wrong form'
  starts answer_decision '{"agent":"product-lead","key":"choice","text":"--fire"}' fm-send.sh product-lead --resolve-key choice 'Answer: --fire'
  refuses answer_decision '{"agent":"product-lead","key":"--key","text":"x"}' 'key has a wrong form'
  pass "new work goes first to a Scrum Master, and a text is never an option"
}

test_only_records_are_read() {
  local file
  does read_record '{"place":"main","file":"data/idea/report.md"}'
  assert_equals 'a report' "$TEXT" "a record of this home"
  does read_record '{"place":"product-lead","file":"state/product-lead.status"}'
  does read_record '{"place":"docs","file":"guide.md"}'
  printf 'png' >"$MAIN/data/idea/view.png"
  does read_record '{"place":"main","file":"data/idea/view.png"}'
  assert_equals image/png "$TEXT" "an image"
  head -c 70000 /dev/zero | tr '\0' x >"$MAIN/data/idea/long.md"
  does read_record '{"place":"main","file":"data/idea/long.md","page":3}'
  refuses read_record '{"place":"main","file":"data/idea/long.md","page":4}' 'the pages are 1 to 3'
  does list_records '{"place":"main","folder":"data/idea"}'
  assert_contains "$TEXT" report.md "the names in a folder"
  for file in projects/alpha/main.py config/intermediary .env AGENTS.md bin/fm-send.sh data/../projects/alpha/main.py data/./idea/report.md \
    data/link/main.py data/idea/linked.md data/api-token.md data/.env /etc/hostname '~/x' data//idea/report.md data; do
    refuses read_record "$(jq -cn --arg f "$file" '{place:"main",file:$f}')"
  done
  refuses list_records '{"place":"main","folder":"data/link"}' 'data/link is a link'
  refuses list_records '{"place":"main","folder":"projects"}'
  refuses read_record '{"place":"far-lead","file":"data/x.md"}' 'far-lead is not a place on this computer'
  refuses read_record '{"place":"docs","file":"../data/idea/report.md"}'
  pass "only records are read, not a project, a setting, a secret, or a link to outside"
}

test_the_words_of_the_user_are_kept() {
  does record_words '{"name":"new-idea","kind":"request","text":"first words"}'
  does record_words '{"name":"new-idea","kind":"request","text":"second words"}'
  assert_grep 'first words' "$MAIN/data/new-idea/request.md" "the first words"
  assert_grep 'second words' "$MAIN/data/new-idea/request.md" "the second words"
  does record_words '{"name":"x","kind":"handoff","text":"next step"}'
  assert_equals 'next step' "$(cat "$MAIN/data/handoff.md")" "the restart note"
  refuses record_words '{"name":"link","kind":"request","text":"x"}' 'the place is a link to outside'
  refuses record_words '{"name":"../config","kind":"request","text":"x"}' 'name has a wrong form'
  refuses record_words '{"name":"idea","kind":"captain","text":"x"}' 'kind must be one of'
  assert_absent "$MAIN/projects/alpha/request.md" "the words went into a project"
  assert_equals 'project code' "$(cat "$MAIN/projects/alpha/main.py")" "a project changed"
  pass "the words of the user are kept only in the records"
}

test_decisions_and_the_merge_word() {
  local commit=0123456789abcdef0123456789abcdef01234567 url=https://github.com/a/b/pull/7
  starts hold_decision '{"name":"which-way","item":"personal/items/panel","question":"Which way?","options":["First","Second"],"recommendation":2,"class":"none","undo_cost":"hours"}' \
    fm-captain-hold.sh hold which-way --spec "$MAIN/data/which-way/spec.json"
  assert_equals '["b",["First","Second"]]' "$(jq -c '.questions[0] | [.recommendation, [.options[].label]]' "$MAIN/data/which-way/spec.json")" "the question"
  refuses hold_decision '{"name":"w","item":"personal/items/panel","question":"A?","options":["One"],"class":"none","undo_cost":"hours"}' 'options has a wrong length'
  printf '#!/usr/bin/env bash\n[ "$1" != list ] || { cat "$CALLS.list"; exit; }\nprintf "%%s\\n" "$(basename "$0")" "$@" >>"$CALLS"\n' >"$MAIN/bin/fm-captain-hold.sh"
  printf '{"items":[{"task":"which-way","question_id":"q","options":[{"id":"a","label":"First"},{"id":"b","label":"Second"}]}]}' >"$CALLS.list"
  printf 'not json' >"$MAIN/data/which-way/spec.json"
  starts close_decision '{"name":"which-way","option":"b","words":"First"}' fm-captain-hold.sh decide which-way q --option b --note First
  starts close_decision '{"name":"which-way","option":"b","words":"b, but\nonly after Friday"}' \
    fm-captain-hold.sh decide which-way q --option b --note $'b, but\nonly after Friday'
  starts close_decision '{"name":"which-way","option":"b","words":"Second"}' fm-captain-hold.sh decide which-way q --option b
  starts close_decision '{"name":"which-way","option":"b","words":"b"}' fm-captain-hold.sh decide which-way q --option b
  rm "$CALLS.list"
  refuses close_decision '{"name":"which-way","option":"b","words":"Second"}' 'the recorded question cannot be read'
  starts close_decision '{"name":"old-call","words":"--release","release":true}' \
    fm-captain-hold.sh answer old-call --decision-file "$MAIN/data/old-call/last-answer.txt" --release
  assert_equals '--release' "$(cat "$MAIN/data/old-call/last-answer.txt")" "the words of the answer"
  starts send_merge_word "{\"agent\":\"product-lead\",\"item\":\"personal/items/panel\",\"url\":\"$url\",\"commit\":\"$commit\"}" \
    fm-send.sh product-lead 'Merge word of the user, item personal/items/panel. The recorded answer is exactly this line:' "Merge $url" "Commit: $commit. Do not merge a different commit."
  assert_grep "Merge $url" "$MAIN/data/panel/decision.md" "the record of the merge word"
  refuses send_merge_word "{\"agent\":\"product-lead\",\"item\":\"personal/items/panel\",\"url\":\"$url\",\"commit\":\"main\"}" 'commit has a wrong form'
  refuses send_merge_word "{\"agent\":\"product-lead\",\"item\":\"personal/items/panel\",\"url\":\"file:///x\",\"commit\":\"$commit\"}" 'url has a wrong form'
  pass "a decision and the merge word are recorded and passed"
}

test_notifications_and_away_mode_need_no_shell() {
  local doorbell=1798250013-ab12.msg output
  starts handle_notifications '{}' fm-wake-drain.sh
  starts confirm_notifications '{"through":7,"generation":"1.2.aB","outcomes_through":3,"note":"n1","reply":"-x"}' \
    fm-branch-outcome.sh mark-processed --through 3 fm-inbox.sh reply -- n1 -x fm-inbox.sh drain --ack n1 \
    fm-wake-drain.sh --ack-through 7 --recovery-generation 1.2.aB
  refuses confirm_notifications '{}' 'give the number'
  refuses confirm_notifications '{"through":7}' 'through and generation go together'
  refuses confirm_notifications '{"through":"7 --x","generation":"1"}' 'through must be integer'
  starts open_input "{\"file\":\"$doorbell\"}" fm-operational-input.sh open "$MAIN/state/operational-inbox/$doorbell"
  refuses open_input '{"file":"../../projects/alpha/main.py"}' 'file has a wrong form'
  starts show_contributions '{}' fm-contributions.sh pending
  starts show_bearings '{}' fm-bearings-snapshot.sh
  starts show_bearings '{"board_data":"{}"}' fm-bearings-board.sh build "$MAIN/data/bearings/board-data.json"
  starts set_away '{"mode":"quiet"}' fm-afk-launch.sh quiet-check
  starts set_away '{"mode":"away","words":"merge the green ones"}' fm-afk-launch.sh enter --words-file "$MAIN/data/away/words.txt"
  : >"$MAIN/config/supervision-host-off"
  starts set_away '{"mode":"away"}' fm-afk-launch.sh enter fm-afk-launch.sh start
  rm "$MAIN/config/supervision-host-off"
  : >"$CALLS.fail-fm-afk-launch.sh-quiet-check"
  starts set_away '{"mode":"quiet"}' fm-afk-launch.sh quiet-check fm-afk-launch.sh enter fm-afk-launch.sh start
  assert_contains "$RAN" 'mode=quiet' "the setting of quiet mode"
  rm "$CALLS.fail-fm-afk-launch.sh-quiet-check"
  starts set_away '{"mode":"return"}' fm-afk-return.sh
  output="$CLAUDE_CONFIG_DIR/projects/$(printf '%s' "$MAIN" | tr -c 'A-Za-z0-9' '-')/s/tool-results"
  refuses read_start_output '{}' 'no saved start output exists'
  mkdir -p "$output"
  printf 'SESSION START - the complete text\n' >"$output/hook-1-stdout.txt"
  printf 'project text\n' >"$output/toolu-2.txt"
  does read_start_output '{}'
  assert_equals 'SESSION START - the complete text' "$TEXT" "the saved start output"
  pass "notifications, away mode, and the start output need no shell"
}

test_agents_and_states() {
  starts control_agent '{"agent":"product-lead","action":"start"}' fm-spawn.sh product-lead --secondmate
  starts control_agent '{"agent":"product-lead","action":"restart"}' fm-control.sh product-lead relaunch
  refuses control_agent '{"agent":"fix-1","action":"stop"}' 'fix-1 is not a registered agent'
  starts show_state '{"subject":"agent","name":"product-lead"}' fm-crew-state.sh product-lead
  starts show_state '{"subject":"task","name":"which-way"}' fm-tasks-axi.sh show which-way --full
  refuses show_state '{"subject":"agent"}' 'agent needs a name'
  refuses show_state '{"subject":"screen","name":"private-shell"}' 'private-shell has no record as an agent'
  printf 'kind=secondmate\n' >"$MAIN/state/product-lead.meta"
  starts show_state '{"subject":"screen","name":"product-lead"}' fm-peek.sh product-lead
  refuses show_state '{"subject":"screen","name":"--help"}' 'name has a wrong form'
  refuses show_state '{"subject":"agents","command":"date"}' 'command is not a field'
  refuses show_state '{}' 'subject is necessary'
  refuses record_words "$(jq -cn '{name:"idea",kind:"request",text:"a\u0000b\r"}')" 'text has a control character'
  refuses unknown_action '{}' 'unknown_action is not an action'
  : >"$CALLS.fail-fm-uptime.sh-show"
  act show_state '{"subject":"uptime"}'
  assert_equals true "$(jq -r .result.isError <<<"$ANSWER")" "a script that fails"
  printf '4711\n' >"$MAIN/state/.lock"
  printf 'new-session\n' >"$MAIN/state/.lock-session"
  CLAUDE_PID=4711 CLAUDE_CODE_SESSION_ID=old-session does handle_notifications '{}'
  assert_contains "$RAN" 'session=new-session' "the identity after a clear"
  pass "states and agents use only names, and a failure is visible"
}

switch() {
  RC=0
  OUT=$(PATH="$TMP_ROOT/fake:$PATH" FM_HOME="$1" "$1/bin/fm-intermediary.sh" "$2" 2>&1) || RC=$?
}

test_the_switch_registers_the_server_for_the_main_home_only() {
  local registered="$TMP_ROOT/registered"
  mkdir -p "$TMP_ROOT/fake"
  printf '#!/usr/bin/env bash\ncase "$2" in\nget) [ -e "%s" ] ;;\nadd) printf "%%s\\n" "$PWD" "$@" >"%s" ;;\nremove) rm "%s" ;;\nesac\n' "$registered" "$registered" "$registered" >"$TMP_ROOT/fake/claude"
  chmod +x "$TMP_ROOT/fake/claude"
  cp "$ROOT/bin/fm-intermediary.sh" "$MAIN/bin/"
  cp "$ROOT/bin/fm-intermediary.sh" "$LEAD/bin/"
  switch "$MAIN" status
  expect_code 1 "$RC" "a lock without a server: $OUT"
  switch "$MAIN" on
  expect_code 0 "$RC" "on: $OUT"
  assert_equals "$(printf '%s\n' "$MAIN" mcp add --scope local intermediary -- node "$MAIN/bin/fm-intermediary-server.mjs")" "$(cat "$registered")" "the registration"
  switch "$MAIN" status
  assert_equals on "$OUT" "the state"
  switch "$MAIN" off
  assert_absent "$MAIN/config/intermediary" "the lock after off"
  assert_absent "$registered" "the registration after off"
  switch "$MAIN" status
  assert_equals off "$OUT" "the state after off"
  switch "$LEAD" on
  assert_contains "$OUT" 'this is the home of a lead' "a lead home"
  mv "$MAIN/data/secondmates.md" "$TMP_ROOT/leads"
  switch "$MAIN" on
  assert_contains "$OUT" 'has no personal-scrum-master' "a home without a Scrum Master"
  assert_absent "$registered" "a refused switch registered the server"
  mv "$TMP_ROOT/leads" "$MAIN/data/secondmates.md"
  : >"$MAIN/config/intermediary"
  pass "the switch registers the server for the main home only"
}

test_the_lock_permits_only_the_names_of_the_actions
test_the_switch_registers_the_server_for_the_main_home_only
test_only_the_main_home_with_the_file_has_the_lock_and_the_actions
test_new_work_goes_first_to_a_scrum_master
test_only_records_are_read
test_the_words_of_the_user_are_kept
test_decisions_and_the_merge_word
test_notifications_and_away_mode_need_no_shell
test_agents_and_states
