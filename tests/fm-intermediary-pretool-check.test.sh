#!/usr/bin/env bash
# Behavior tests for the guard that keeps the main session an intermediary. The
# tests send tool calls to the hook command of .claude/settings.json, in a copy
# of the main home with two Scrum Masters and one lead.

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
set -u

command -v node >/dev/null 2>&1 || { pass "skipped: node is not installed"; exit 0; }
fm_git_identity fmtest fmtest@example.invalid
TMP_ROOT=$(cd "$(fm_test_tmproot fm-intermediary)" && pwd -P)
unset FM_HOME FM_ROOT_OVERRIDE FM_CONFIG_OVERRIDE FM_TASK_ID CLAUDE_PROJECT_DIR
MAIN="$TMP_ROOT/main"
LEAD="$TMP_ROOT/lead"

make_home() {
  local home=$1 file
  mkdir -p "$home/bin" "$home/state" "$home/config" "$home/docs" "$home/projects/alpha" "$home/data/idea"
  git init -q "$home"
  git -C "$home" commit -q --allow-empty -m init
  : >"$home/AGENTS.md"
  printf 'x\n' | tee "$home/projects/alpha/main.py" "$home/data/idea/report.md" "$home/state/product-lead.status" "$home/.env" "$home/data/api-token.md" >/dev/null
  for file in fm-intermediary-pretool-check.sh fm-intermediary-policy.mjs fm-arm-command-policy.mjs fm-primary-scope-lib.sh; do
    cp "$ROOT/bin/$file" "$home/bin/$file"
  done
  for file in fm-send fm-wake-drain fm-captain-hold fm-pr-merge fm-spawn fm-control fm-test-run fm-tasks-axi \
    fm-inbox fm-peek fm-contributions fm-operational-input fm-afk-contract fm-afk-launch fm-afk-return; do : >"$home/bin/$file.sh"; done
}

make_home "$MAIN"
make_home "$LEAD"
printf 'product-lead\n' >"$LEAD/.fm-secondmate-home"
ln -s "$MAIN/projects/alpha" "$MAIN/data/link"
printf '%s\n' \
  "- personal-scrum-master - personal (home: $TMP_ROOT/sm; scope: plans; projects: ; added 2026-12-22)" \
  "- work-scrum-master - work (home: $TMP_ROOT/smw; scope: plans; projects: ; added 2026-12-22)" \
  "- product-lead - design (home: $LEAD; scope: design; projects: ; added 2026-12-22)" >"$MAIN/data/secondmates.md"
: >"$MAIN/config/intermediary"
HOOK=$(jq -r '[.hooks.PreToolUse[] | select(.matcher == ".*") | .hooks[].command | select(contains("fm-intermediary"))] | if length == 1 then .[0] else "false" end' "$ROOT/.claude/settings.json")

call() {
  local home=$1
  RC=0
  OUT=$(cd "$home" && jq -cn --arg tool "$2" --argjson input "$3" --arg cwd "$home" '{tool_name:$tool,tool_input:$input,cwd:$cwd}' |
    CLAUDE_PROJECT_DIR="$home" bash -c "$HOOK" 2>&1) || RC=$?
}

permits() {
  call "$MAIN" "$1" "$2"
  expect_code 0 "$RC" "permitted: $1 $2: $OUT"
}

refuses() {
  call "$MAIN" "$1" "$2"
  expect_code 2 "$RC" "refused: $1 $2"
  assert_contains "$OUT" 'Send the words of the user to the Scrum Master' "the refusal names the correct action: $1 $2"
}

permits_command() { permits Bash "$(jq -cn --arg c "$1" '{command:$c}')"; }
refuses_command() { refuses Bash "$(jq -cn --arg c "$1" '{command:$c}')"; }

test_the_role_of_the_intermediary_is_permitted() {
  permits_command "bin/fm-send.sh personal-scrum-master 'A new screen for the panel; it needs \$5 & a plan'"
  permits_command "FM_HOME=$MAIN $MAIN/bin/fm-send.sh work-scrum-master 'line one
line two'"
  permits_command "bin/fm-send.sh product-lead 'Order of the Scrum Master, item personal/items/panel: start.'"
  permits_command "bin/fm-send.sh product-lead --resolve-key choice 'Use the first way'"
  permits_command 'bin/fm-wake-drain.sh 2>&1 | tail -40; bin/fm-wake-drain.sh --ack-through 12 && date'
  permits_command 'cat state/product-lead.status; grep -n done state/product-lead.status 2>/dev/null; ls data'
  permits_command "tail -n 3 $LEAD/data/idea/report.md"
  permits_command "bin/fm-captain-hold.sh answer idea --decision-file data/idea/decision.md --release"
  permits_command 'bin/fm-spawn.sh product-lead --secondmate'
  permits_command 'bin/fm-control.sh product-lead relaunch'
  permits Read "$(jq -cn --arg p "$LEAD/data/idea/report.md" '{file_path:$p}')"
  permits Write "$(jq -cn --arg p "$MAIN/data/new-idea/request.md" '{file_path:$p,content:"words"}')"
  permits AskUserQuestion '{}'
  permits Skill '{"skill":"captain-hold-lifecycle"}'
  pass "the main session can read records, send messages, record words, and answer"
}

test_each_other_tool_and_skill_is_refused() {
  local tool
  for tool in Agent Workflow NotebookEdit WebSearch WebFetch Artifact TaskCreate EnterPlanMode mcp__browser__click ToolOfNextYear; do
    refuses "$tool" '{}'
  done
  refuses Skill '{"skill":"product-design"}'
  refuses Skill '{"skill":"skill-of-next-year"}'
  pass "each other tool and skill is refused, also an unknown one"
}

test_each_other_command_is_refused() {
  local command
  for command in 'git -C projects/alpha log' 'gh pr merge 1' 'python3 x.py' 'npm test' 'ssh host ls' 'sed -i s/a/b/ AGENTS.md' \
    'rm data/idea/report.md' 'cd projects/alpha' 'command-of-next-year' 'bin/fm-pr-merge.sh idea https://github.com/a/b/pull/1' \
    'bin/fm-test-run.sh' 'bin/fm-spawn.sh fix-1 projects/alpha' 'bin/fm-spawn.sh product-lead --secondmate --force' \
    'bin/fm-control.sh fix-1 exit' 'bin/fm-tasks-axi.sh add idea' 'bash bin/fm-send.sh personal-scrum-master x' \
    '/tmp/fm-send.sh personal-scrum-master x' 'env bin/fm-wake-drain.sh' 'FM_ROOT_OVERRIDE=/tmp bin/fm-wake-drain.sh' \
    'FM_HOME=/tmp bin/fm-wake-drain.sh' 'PATH=/tmp cat data/idea/report.md' 'date > data/idea/report.md' 'date > config/x' 'date & date' \
    'echo $(git push)' 'echo "`git push`"' 'cat <(git log)' '(git log)' 'bin/fm-wake-drain.sh; git push' 'date | xargs git' \
    'for f in a; do date; done' 'cat data/*' 'cat projects/alpha/main.py' 'cat data/link/main.py' 'cat data/../projects/alpha/main.py' \
    'cat .env' 'cat data/api-token.md' 'cat config/intermediary' 'grep -r x' 'grep -rn x data' 'grep x projects/alpha/main.py' \
    'ls projects' 'ls ..' 'echo "open' ''; do
    refuses_command "$command"
  done
  refuses Bash '{"command":"date","run_in_background":true}'
  pass "each other command is refused, also behind a permitted one"
}

test_the_ways_around_the_guard_are_closed() {
  local command
  for command in 'echo x >&1# ; touch pwned' 'echo TEXT >&1file.md; date' 'echo x >&file' 'echo x 2>&-' $'echo \r# ; touch pwned' $'date\v' \
    "\$'/usr/bin/git\\0/../../bin/fm-wake-drain.sh' log" "cat \$'projects\\457alpha\\457main.py'" 'cat $"data/idea/report.md"' \
    'cat data/link/../alpha/main.py' 'data/link/../bin/fm-inbox.sh list' 'date -f .env' 'date -f projects/alpha/main.py' 'date -s 10:00' \
    'wc --files0-from=.env' 'ls' 'ls -R' 'ls -a' 'ls -R ~' 'ls -R data' 'cat ~' 'cat ~/x' 'tail -f state/product-lead.status' \
    'bin/fm-afk-contract.sh field url --path config/sample' 'bin/fm-afk-contract.sh field url --path=config/sample' \
    "bin/fm-afk-contract.sh field 'x//;1e touch pwned' --path data/idea/report.md" 'bin/fm-afk-contract.sh archive' \
    'bin/fm-captain-hold.sh answer q --decision-file projects/alpha/main.py' 'bin/fm-captain-hold.sh hold q --spec=.env' \
    'bin/fm-captain-hold.sh adopt projects/alpha/main.py key' 'bin/fm-captain-hold.sh pr-policy q https://x merged close' \
    'bin/fm-inbox.sh say projects/alpha/main.py' 'bin/fm-inbox.sh ask question' 'bin/fm-peek.sh projects/alpha/main.py' \
    'bin/fm-test-run.sh --help' 'bin/fm-pr-merge.sh --help' 'bin/fm-inbox.sh --help' 'bin/fm-wake-drain.sh --help' \
    'bin/fm-operational-input.sh open projects/alpha/main.py' 'bin/fm-operational-input.sh record away' \
    'bin/fm-send.sh product-lead build a new screen now --resolve-key' 'bin/fm-send.sh product-lead --resolve-key choice'; do
    refuses_command "$command"
  done
  pass "each way around the guard from the review is closed"
}

test_the_orders_of_the_permitted_skills_work() {
  local settings="$TMP_ROOT/settings" output
  output="$settings/projects/$(printf '%s' "$MAIN" | tr -c 'A-Za-z0-9' '-')/s/tool-results/hook.txt"
  mkdir -p "$(dirname "$output")" "$settings/projects/other/s/tool-results" "$MAIN/state/operational-inbox"
  printf 'x\n' | tee "$output" "$settings/projects/other/s/tool-results/hook.txt" "$MAIN/state/operational-inbox/1.msg" >/dev/null
  export CLAUDE_CONFIG_DIR="$settings"
  permits Read "$(jq -cn --arg p "$output" '{file_path:$p}')"
  refuses Read "$(jq -cn --arg p "$settings/projects/other/s/tool-results/hook.txt" '{file_path:$p}')"
  unset CLAUDE_CONFIG_DIR
  permits_command "bin/fm-operational-input.sh open '$MAIN/state/operational-inbox/1.msg'"
  permits_command 'bin/fm-contributions.sh pending'
  permits_command 'bin/fm-afk-launch.sh enter --words-file data/idea/request.md'
  permits_command 'bin/fm-afk-contract.sh field mode'
  permits_command 'bin/fm-afk-return.sh; bin/fm-afk-return.sh check'
  permits_command "bin/fm-captain-hold.sh hold q --spec data/idea/spec.json"
  permits_command "bin/fm-captain-hold.sh hold q --title 'A / B' --reason 'see https://example.com/a'"
  permits_command 'bin/fm-inbox.sh drain --ack 1; date +%s; bin/fm-captain-hold.sh --help'
  permits Write "$(jq -cn --arg p "$MAIN/data/idea/spec.json" '{file_path:$p,content:"{}"}')"
  pass "each order of the permitted skills works"
}

test_new_work_cannot_go_around_the_scrum_master() {
  refuses_command "bin/fm-send.sh product-lead 'Design a new screen'"
  assert_contains "$OUT" 'needs the key of an item' "the reason of the refusal"
  refuses_command "bin/fm-send.sh fix-1 'personal/items/panel: start'"
  refuses_command 'bin/fm-send.sh product-lead --key Enter'
  refuses_command 'bin/fm-send.sh'
  pass "a message without an item goes only to a Scrum Master"
}

test_only_records_are_read_and_written() {
  local file
  for file in projects/alpha/main.py data/link/main.py .env config/intermediary bin/fm-send.sh; do
    refuses Read "$(jq -cn --arg p "$MAIN/$file" '{file_path:$p}')"
  done
  for file in AGENTS.md config/intermediary data/captain.md data/idea/report.md data/idea/deep/request.md data/link/request.md docs/x.md ../x/data/idea/request.md; do
    refuses Write "$(jq -cn --arg p "$MAIN/$file" '{file_path:$p,content:"x"}')"
    refuses Edit "$(jq -cn --arg p "$MAIN/$file" '{file_path:$p}')"
  done
  pass "only records are read, and only the words of the user are written"
}

test_a_call_that_is_not_clear_is_refused() {
  local rc=0
  printf 'not json' | (cd "$MAIN" && CLAUDE_PROJECT_DIR="$MAIN" bash -c "$HOOK") 2>/dev/null || rc=$?
  expect_code 2 "$rc" "a damaged call"
  refuses Read '{}'
  refuses Bash '{}'
  mv "$MAIN/bin/fm-intermediary-policy.mjs" "$TMP_ROOT/policy"
  refuses AskUserQuestion '{}'
  mv "$TMP_ROOT/policy" "$MAIN/bin/fm-intermediary-policy.mjs"
  pass "the guard is closed when it cannot examine a call"
}

test_only_the_main_home_with_the_file_is_limited() {
  : >"$LEAD/config/intermediary"
  call "$LEAD" Bash '{"command":"git log"}'
  expect_code 0 "$RC" "a lead home"
  RC=0
  OUT=$(cd "$MAIN" && printf '{"tool_name":"WebSearch"}' | FM_TASK_ID=fix-1 CLAUDE_PROJECT_DIR="$MAIN" bash -c "$HOOK" 2>&1) || RC=$?
  expect_code 0 "$RC" "a worker"
  rm "$MAIN/config/intermediary"
  call "$MAIN" Bash '{"command":"git log"}'
  expect_code 0 "$RC" "a main home without the file"
  : >"$MAIN/config/intermediary"
  pass "a lead, a worker, and a home without the file are not limited"
}

test_the_role_of_the_intermediary_is_permitted
test_each_other_tool_and_skill_is_refused
test_each_other_command_is_refused
test_the_ways_around_the_guard_are_closed
test_the_orders_of_the_permitted_skills_work
test_new_work_cannot_go_around_the_scrum_master
test_only_records_are_read_and_written
test_a_call_that_is_not_clear_is_refused
test_only_the_main_home_with_the_file_is_limited
