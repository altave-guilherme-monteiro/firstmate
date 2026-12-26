#!/usr/bin/env bash
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
set -u

INVENTORY="$ROOT/bin/fm-inventory.sh"
TMP_ROOT=$(fm_test_tmproot fm-inventory)

put() {
  mkdir -p "$(dirname "$REPO/$1")"
  printf '%s\n' "${@:2}" > "$REPO/$1"
}

hook_settings() {
  jq -n --arg command "$1" '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: $command}]}]}}'
}

make_fixture() {
  REPO="$TMP_ROOT/$1"
  git init -q "$REPO"
  put .agents/skills/alpha/SKILL.md "Then load \`charter-skill\`."
  put .agents/skills/named-only-by-itself/SKILL.md "Use \`named-only-by-itself\`."
  put .agents/skills/charter-skill/SKILL.md '# charter-skill'
  put skills/alpha/SKILL.md '# alpha'
  put .agents/skills/agent-skill-trigger-index/SKILL.md "\`named-only-by-itself\` - load it."
  put AGENTS.md "Load \`alpha\` at start. \`agent-skill-trigger-index\` lists the skills." '- Keep it short.' '- One rule of the root.'
  put docs/fork/charters/lead.md 'Use /charter-skill now.' '1. Ask before a merge.'
  put docs/fork/worker-types/shared.md '- Keep it short.'
  put docs/fork/brief-include.md '- Scan the copy.' '- Scan the copy.'
  put docs/fork/worker-types/writer.md '#### Skills' \
    "Open first: \`product-design\` (external), product UX (external), \`alpha\`." \
    'Open last: no closing skill, but examine each link.' \
    '#### Rules' '- Write one page.' '- Ask before a merge.'
  put docs/fork/worker-types/writer/instructions.md '- Write one page.' '- Ask before a merge.'
  put docs/fork/worker-types/writer/type.json \
    '{"skills": [{"name": "product-design"}, {"name": "alpha"}], "hooks": ["skill-gate"]}'
  put docs/documentation-audiences.json '{"surfaces": [
    {"path": "AGENTS.md"}, {"path": "docs/fork/charters/lead.md"}, {"path": "docs/fork/worker-types/shared.md"},
    {"path": "docs/fork/worker-types/writer.md"}, {"path": ".agents/skills/named-only-by-itself/SKILL.md"}, {"path": ".agents/skills/alpha/SKILL.md"},
    {"path": ".agents/skills/agent-skill-trigger-index/SKILL.md"}]}'
  put .claude/settings.json "$(hook_settings "exec \"\$CLAUDE_PROJECT_DIR\"/bin/fm-guard.sh --claude")"
  put .pi/extensions/fm-watch.ts 'export {}'
  put .pi/extensions/lib/helper.ts 'export {}'
  git -C "$REPO" add -A
}

inventory() {
  bash "$INVENTORY" --root "$REPO" "$@" 2>&1
}

assert_line() {
  printf '%s\n' "$1" | grep -qxF -- "  $2" || fail "$3 (no line: '  $2')"$'\n'"$1"
}

test_skills_hooks_and_rules_agree_with_the_files() {
  local out
  make_fixture agree
  out=$(inventory) || fail "the inventory failed: $out"
  assert_contains "$out" 'Skills of this repository: 5' "the skill count"
  assert_line "$out" 'alpha (.agents/skills/alpha/SKILL.md): types writer; charters -; documents 1' "a skill that a type and a document name"
  assert_line "$out" 'charter-skill (.agents/skills/charter-skill/SKILL.md): types -; charters lead; documents 1' "a skill that a charter and another skill name"
  assert_line "$out" 'named-only-by-itself (.agents/skills/named-only-by-itself/SKILL.md): types -; charters -; documents 0' "a skill that only its own file names"
  assert_line "$out" 'product-design: writer' "an external skill"
  assert_line "$out" 'product-ux: writer' "an external skill without code marks"
  assert_line "$out" '.claude/settings.json: PreToolUse Bash fm-guard.sh' "a hook of the settings"
  assert_line "$out" 'type writer: skill-gate' "a hook of a type"
  assert_line "$out" 'plugin: .pi/extensions/fm-watch.ts' "a plugin file"
  assert_not_contains "$out" 'extensions/lib/' "a library is not a plugin"
  assert_line "$out" 'AGENTS.md: 2' "the rules of a file"
  assert_line "$out" 'docs/fork/charters/lead.md: 1' "a numbered rule"
  assert_contains "$out" 'Skills that no type, charter or document names (candidates, not a decision): 1'$'\n''  named-only-by-itself' "the unused skill"
  pass "the inventory lists the skills, hooks, and rules of the files"
}

test_duplicates_are_found() {
  local out
  make_fixture duplicates
  out=$(inventory) || fail "the inventory failed: $out"
  assert_line "$out" 'skill alpha: .agents/skills/alpha/SKILL.md, skills/alpha/SKILL.md' "two skills with one name"
  assert_line "$out" 'rule "Keep it short.": AGENTS.md, docs/fork/worker-types/shared.md' "one rule in two files"
  assert_line "$out" 'rule "Ask before a merge.": docs/fork/charters/lead.md, docs/fork/worker-types/writer.md' "a bullet and a numbered rule"
  assert_line "$out" 'rule "Scan the copy.": docs/fork/brief-include.md, docs/fork/brief-include.md' "one rule two times in one file"
  assert_not_contains "$out" 'rule "Write one page."' "a type and its folder are one source"
  assert_not_contains "$out" 'hook PreToolUse' "one hook is not a duplicate"
  pass "the inventory finds duplicates"
}

test_settings_outside_the_repository_need_a_path() {
  local out given="$TMP_ROOT/client-name/user-settings.json"
  make_fixture settings
  mkdir -p "$TMP_ROOT/client-name"
  hook_settings 'DEPLOY=hidden-value /opt/tools/run --flag hidden-value' > "$given"
  put .claude/settings.local.json "$(hook_settings local-only-command)"
  put .agents/skills/untracked/SKILL.md '# untracked'
  out=$(inventory) || fail "the inventory failed: $out"
  assert_not_contains "$out" 'untracked' "an untracked skill is not of this repository"
  assert_not_contains "$out" 'local-only-command' "local settings are not read without a path"
  assert_not_contains "$out" "$given" "a settings file is not read without a path"
  hook_settings 'bash bin/fm-guard.sh' > "$TMP_ROOT/double.json"
  out=$(inventory --settings "$given" --settings "$TMP_ROOT/double.json") || fail "the inventory failed: $out"
  assert_line "$out" 'user-settings.json: PreToolUse Bash DEPLOY' "a given file is read"
  assert_not_contains "$out" 'hidden-value' "a command keeps its arguments private"
  assert_line "$out" 'hook PreToolUse Bash fm-guard.sh: .claude/settings.json, double.json' "a hook that runs two times"
  hook_settings 'jq -e .first' > "$TMP_ROOT/first.json"
  hook_settings 'jq -e .second' > "$TMP_ROOT/second.json"
  out=$(inventory --settings "$TMP_ROOT/first.json" --settings "$TMP_ROOT/second.json") || fail "the inventory failed: $out"
  assert_not_contains "$out" 'hook PreToolUse Bash jq' "two different commands are not one hook"
  pass "settings outside the repository need a path"
}

test_a_given_file_shows_only_the_last_part_of_each_path() {
  local out command given="$TMP_ROOT/client-name/given.json"
  make_fixture paths
  mkdir -p "$TMP_ROOT/client-name"
  for command in '/opt/client-name/run --fast' '"/opt/client-name/zz folder/run" x' '/opt/client-name\ two/run' 'HOME_DIR="/opt/client-name x" /opt/client-name/run'; do
    hook_settings "$command" > "$given"
    out=$(inventory --settings "$given") || fail "the inventory failed: $out"
    assert_not_contains "$out" 'client-name' "a path shows more than its last part: $command"
    assert_not_contains "$out" 'zz' "a quoted path shows more than its last part: $command"
  done
  printf '{"modules": ["/opt/client-name/register.ts"]}' > "$given"
  out=$(inventory --settings "$given") || fail "the inventory failed: $out"
  assert_line "$out" 'given.json: module * register.ts' "a module of a given file"
  printf '{"hooks": {"Stop": "client-name"}}' > "$given"
  out=$(inventory --settings "$given") && fail "a settings file of a wrong form is accepted: $out"
  assert_not_contains "$out" 'client-name' "the refusal shows the content or the path"
  pass "a given file shows only the last part of each path"
}

test_an_unusual_file_name_is_refused() {
  local out rc path number=0
  for path in '.agents/skills/my skill/SKILL.md' '.agents/skills/a*/SKILL.md' '.agents/skills/caf\xc3\xa9/SKILL.md' \
    'docs/fork/charters/new lead.md' 'docs/fork/worker-types/line\nend.md' '.grok/hooks/my hook.json'; do
    number=$((number + 1))
    make_fixture "name-$number"
    put "$(printf '%b' "$path")" '{}'
    git -C "$REPO" add -A
    rc=0
    out=$(inventory) || rc=$?
    expect_code 1 "$rc" "$path"
    assert_contains "$out" 'a file name has a space, a line end, or a special sign' "$path"
  done
  pass "an unusual file name is refused"
}

test_it_writes_no_file_and_refuses_bad_input() {
  local before after out rc
  make_fixture readonly
  before=$(find "$REPO" -type f -not -path '*/.git/*' -exec cksum {} + | sort)
  inventory > /dev/null || fail "the inventory failed"
  after=$(find "$REPO" -type f -not -path '*/.git/*' -exec cksum {} + | sort)
  assert_equals "$before" "$after" "the inventory changed a file"
  rc=0
  inventory --unknown > /dev/null || rc=$?
  expect_code 2 "$rc" "an unknown option"
  rc=0
  inventory --settings "$TMP_ROOT/absent.json" > /dev/null || rc=$?
  expect_code 2 "$rc" "an absent settings file"
  printf '{' > "$TMP_ROOT/broken.json"
  rc=0
  out=$(inventory --settings "$TMP_ROOT/broken.json") || rc=$?
  expect_code 1 "$rc" "a broken settings file"
  assert_contains "$out" 'broken.json' "the broken file has no name"
  put docs/fork/worker-types/broken/type.json '{'
  git -C "$REPO" add -A
  rc=0
  out=$(inventory) || rc=$?
  expect_code 1 "$rc" "a broken type file"
  assert_contains "$out" 'worker-types/broken/type.json' "the broken type file has no name"
  pass "the inventory writes no file and refuses bad input"
}

test_the_inventory_of_this_repository_agrees_with_its_files() {
  local out file name
  out=$(bash "$INVENTORY" 2>&1) || fail "the inventory of this repository failed: $out"
  while IFS= read -r file; do
    name=${file%/SKILL.md}
    assert_contains "$out" "  ${name##*/} ($file): " "a skill is absent"
  done < <(git -C "$ROOT" ls-files '.agents/skills/*/SKILL.md' 'skills/*/SKILL.md')
  for file in "$ROOT"/docs/fork/worker-types/*/type.json; do
    jq -e '.hooks | length == 0' "$file" > /dev/null && continue
    assert_contains "$out" "  type $(basename "$(dirname "$file")"): " "a type with hooks is absent"
  done
  pass "the inventory of this repository agrees with its files"
}

test_every_tracked_hook_file_is_in_the_list() {
  local out file entries listed
  out=$(bash "$INVENTORY" 2>&1) || fail "the inventory of this repository failed: $out"
  while IFS= read -r file; do
    entries=$(jq '([.. | objects | select(has("command"))] | length) + ([.. | objects | .modules? // empty | .[]] | length)' "$ROOT/$file")
    listed=$(printf '%s\n' "$out" | grep -cF -- "  $file: " || true)
    assert_equals "$entries" "$listed" "the hooks of $file"
  done < <(git -C "$ROOT" ls-files -- ':(glob).*/**/*.json' ':(glob)**/hooks.json' ':(exclude)tests')
  while IFS= read -r file; do
    assert_line "$out" "plugin: $file" "a hook file is absent"
  done < <(git -C "$ROOT" ls-files -- ':(glob).*/**' |
    grep -E '/(hooks|plugins|extensions)/[^/]+\.(js|mjs|cjs|ts|sh|py)$' | grep -v '^\.claude/mods/')
  while IFS= read -r file; do
    assert_contains "$out" "$file" "a hook file of an unknown form is absent"
  done < <(git -C "$ROOT" ls-files | grep -vE '^(tests|docs)/|^\.claude/mods/.*\.ts$|/lib/|/package\.json$' |
    grep -E '(^|/)(\.?(git)?hooks?|plugins?|extensions?)/|(^|/)hooks\.[a-z]+$')
  pass "every tracked hook file is in the list"
}

session_line() {
  jq -cn --arg uuid "$1" --arg session "$2" --arg day "$3" --argjson record "$4" \
    '{uuid: $uuid, sessionId: $session, timestamp: "\($day)T10:00:00.000Z"} + $record'
}

opened_skill() {
  jq -cn --arg name "$1" --argjson success "${2:-true}" '{type: "user", toolUseResult: {success: $success, commandName: $name}}'
}

stop_of_task() {
  jq -cn --arg task "$1" '{type: "system", subtype: "stop_hook_summary", hookInfos: [
    {command: "touch \u0027\($task).turn-ended\u0027; true"}, {command: "exec \"$CLAUDE_PROJECT_DIR\"/bin/fm-stop.sh --claude"}]}'
}

typed_command() {
  jq -cn --arg name "$1" '{type: "user", message: {role: "user", content: "<command-message>\($name)</command-message>\n<command-name>/\($name)</command-name>"}}'
}

stop_of_contract_task() {
  local settings="$TMP_ROOT/contract-settings.json"
  printf '{"hooks": {}}\n' > "$settings"
  FM_HOME="$1" bash "$ROOT/bin/fm-worker-stop.sh" install "$settings" "$2" gen-1 || fail "the end command of a contract is not installed"
  jq -c '{type: "system", subtype: "stop_hook_summary", hookInfos: [{command: .hooks.Stop[0].hooks[0].command}]}' "$settings"
}

make_sessions() {
  FOLDER="$TMP_ROOT/$1-sessions"
  FM_FIXTURE_HOME="$TMP_ROOT/$1-home"
  mkdir -p "$FOLDER/project/one/subagents" "$FM_FIXTURE_HOME/state" "$FM_FIXTURE_HOME/data/task-one" "$FM_FIXTURE_HOME/data/task-two"
  printf 'worker_type=writer@v3\n' > "$FM_FIXTURE_HOME/state/task-one.meta"
  printf '{"type": "worker@v1"}\n' > "$FM_FIXTURE_HOME/data/task-two/contract.json"
  printf '%s\n' '{"event":"task.finished","task":"task-three","type":"reviewer@v4"}' '{"event":"task.finished","task":"task-three","type":null}' \
    > "$FM_FIXTURE_HOME/state/fleet-ledger.jsonl"
  {
    session_line u1 one 2026-12-01 "$(opened_skill plugin-name:alpha)"
    session_line u2 one 2026-12-02 "$(opened_skill alpha)"
    session_line u3 one 2026-12-02 "$(opened_skill alpha false)"
    session_line u4 one 2026-12-02 "$(stop_of_task "$FM_FIXTURE_HOME/state/task-one")"
    jq -cn '{type: "api-request-blob", sessionId: "one", message: {toolUseResult: {success: true, commandName: "alpha"}}}'
    printf '{"commandName": "cut'
  } > "$FOLDER/project/one.jsonl"
  session_line u5 one 2026-12-03 "$(opened_skill alpha)" > "$FOLDER/project/one/subagents/agent-a.jsonl"
  {
    session_line u2 one 2026-12-02 "$(opened_skill alpha)"
    session_line u6 two 2026-12-05 "$(opened_skill unlisted-skill)"
    session_line u7 two 2026-12-05 "$(opened_skill alpha)"
    session_line u8 two 2026-12-04 "$(stop_of_task "$FM_FIXTURE_HOME/state/task-two")"
    session_line u9 two 2026-12-04 '{"attachment": {"type": "hook_success", "hookEvent": "PreToolUse", "command": "bash bin/fm-guard.sh hidden-value", "stdout": "private-output"}}'
    session_line u10 two 2026-12-04 '{"attachment": {"type": "instructions", "files": [{"type": "Project", "path": "/x/AGENTS.md", "content": "Load `alpha` at start. `agent-skill-trigger-index` lists the skills.\nold text"}]}}'
    session_line u11 two 2026-12-04 '{"attachment": {"type": "instructions", "files": [{"type": "Project", "path": "/y/AGENTS.md", "content": "# A different project"}]}}'
  } > "$FOLDER/project/two.jsonl"
  {
    session_line u12 three 2026-12-06 "$(stop_of_task "$FM_FIXTURE_HOME/state/task-three")"
    session_line u13 three 2026-12-06 "$(typed_command charter-skill)"
    session_line u14 three 2026-12-06 "$(typed_command clear)"
    session_line u15 three 2026-12-06 '{"type": "user", "message": {"content": "The text <command-name>/named-only-by-itself</command-name> is a quote."}}'
  } > "$FOLDER/project/three.jsonl"
  mkdir -p "$FM_FIXTURE_HOME/data/task-four"
  printf '{"type": "reviewer@v4"}\n' > "$FM_FIXTURE_HOME/data/task-four/contract.json"
  session_line u16 four 2026-12-06 "$(stop_of_contract_task "$FM_FIXTURE_HOME" task-four)" > "$FOLDER/project/four.jsonl"
}

test_the_use_of_each_entry_comes_from_the_sessions() {
  local out
  make_fixture use
  make_sessions use
  put .codex/hooks.json "$(hook_settings 'bash bin/fm-guard.sh')"
  put .claude/settings.json "$(jq -n '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{command: "exec bin/fm-guard.sh"}]}],
    Stop: [{matcher: "", hooks: [{command: "exec bin/fm-stop.sh"}]}], PostToolUse: [{hooks: [{command: "bin/fm-silent.sh"}]}]}}')"
  git -C "$REPO" add -A
  out=$(inventory --sessions "$FOLDER" --home "$FM_FIXTURE_HOME") || fail "the inventory failed: $out"
  assert_contains "$out" 'Sessions: 4 (writer 1, reviewer 2, no type 1), records from 2026-12-01 to 2026-12-06, damaged lines 1' "the sessions and their types"
  assert_line "$out" 'alpha (.agents/skills/alpha/SKILL.md): types writer; charters -; documents 1; uses 4 in 2 sessions (writer 3, no type 1), last 2026-12-05' "the use of a skill"
  assert_line "$out" 'charter-skill (.agents/skills/charter-skill/SKILL.md): types -; charters lead; documents 1; uses 1 in 1 sessions (reviewer 1), last 2026-12-06' "a skill that a person typed"
  assert_line "$out" 'named-only-by-itself (.agents/skills/named-only-by-itself/SKILL.md): types -; charters -; documents 0; not counted' "a skill without a record, also when a text names its command"
  assert_line "$out" 'product-design: writer; not counted' "an external skill without a record"
  assert_line "$out" 'type writer: skill-gate; not measurable' "a hook of a type"
  assert_not_contains "$out" 'uses 0' "an absent record is shown as a count"
  assert_contains "$out" 'Other skills that sessions opened: 1'$'\n''  unlisted-skill: uses 1 in 1 sessions (no type 1), last 2026-12-05' "an opened skill outside the inventory"
  assert_line "$out" '.claude/settings.json: PreToolUse Bash fm-guard.sh; uses 1 in 1 sessions (no type 1), last 2026-12-04' "the use of a hook"
  assert_line "$out" '.claude/settings.json: Stop * fm-stop.sh; uses 3 in 3 sessions (writer 1, reviewer 1, no type 1), last 2026-12-06' "a hook at the end of a turn"
  assert_line "$out" '.claude/settings.json: PostToolUse * fm-silent.sh; no record of use' "a hook without a record"
  assert_line "$out" '.codex/hooks.json: PreToolUse Bash fm-guard.sh; no record of use' "a hook of a different runtime"
  assert_line "$out" 'AGENTS.md: 2; uses 1 in 1 sessions (no type 1), last 2026-12-04' "a loaded rule file"
  assert_line "$out" 'docs/fork/charters/lead.md: 1; no record of use' "a rule file without a record"
  assert_not_contains "$out" 'hidden-value' "an argument of a hook is shown"
  assert_not_contains "$out" 'private-output' "the output of a hook is shown"
  mkdir -p "$FM_FIXTURE_HOME/data/.start-records/task-four"
  mv "$FM_FIXTURE_HOME/data/task-four/contract.json" "$FM_FIXTURE_HOME/data/.start-records/task-four/"
  printf '{"type": "writer@v1"}\n' > "$FM_FIXTURE_HOME/data/task-four/contract.json"
  out=$(inventory --sessions "$FOLDER" --home "$FM_FIXTURE_HOME") || fail "the inventory failed: $out"
  assert_contains "$out" 'Sessions: 4 (writer 1, reviewer 2, no type 1)' "the type of a limited task comes from its start record"
  out=$(inventory --sessions "$FOLDER/project/two.jsonl") || fail "the inventory failed: $out"
  assert_contains "$out" 'Sessions: 1 (no type 1)' "one session file"
  mkdir -p "$FOLDER/empty"
  out=$(inventory --sessions "$FOLDER/empty") && fail "a folder without a session is accepted: $out"
  assert_contains "$out" 'no session file' "a folder without a session"
  pass "the use of each entry comes from the sessions"
}

test_each_entry_shows_its_newest_review() {
  local out rc line reviews="$TMP_ROOT/reviews.tsv"
  make_fixture reviews
  put bin/fm-guard.sh 'exit 0'
  git -C "$REPO" add -A
  GIT_COMMITTER_DATE='2026-11-03T12:00:00Z' git -C "$REPO" -c user.name=test -c user.email=test@example.invalid commit -qm fixture \
    || fail "the fixture has no commit"
  printf '%s\t%s\t%s\t%s\n' skill alpha 2026-11-02 keep skill alpha 2026-11-01 remove hook fm-guard.sh 2026-11-03 improve \
    hook skill-gate 2026-11-04 force hook fm-watch.ts 2026-11-06 keep rule AGENTS.md 2026-11-05 keep > "$reviews"
  out=$(inventory --reviews "$reviews") || fail "the inventory failed: $out"
  assert_line "$out" 'alpha (.agents/skills/alpha/SKILL.md): types writer; charters -; documents 1; review 2026-11-02 keep, file changed later on 2026-11-03' "the newest review of a skill that changed after it"
  assert_line "$out" 'charter-skill (.agents/skills/charter-skill/SKILL.md): types -; charters lead; documents 1; review never' "a skill without a review"
  assert_line "$out" '.claude/settings.json: PreToolUse Bash fm-guard.sh; review 2026-11-03 improve' "the review of a hook"
  assert_line "$out" 'type writer: skill-gate; review 2026-11-04 force' "the review of a hook of a type"
  assert_line "$out" 'plugin: .pi/extensions/fm-watch.ts; review 2026-11-06 keep' "the review of a plugin"
  assert_line "$out" 'AGENTS.md: 2; review 2026-11-05 keep' "the review of a rule file"
  printf 'hook\tfm-guard.sh\t2026-11-01\tkeep\n' > "$reviews"
  out=$(inventory --reviews "$reviews") || fail "the inventory failed: $out"
  assert_line "$out" '.claude/settings.json: PreToolUse Bash fm-guard.sh; review 2026-11-01 keep, file changed later on 2026-11-03' "a hook script that changed after its review"
  printf 'skill\talhpa\t2026-11-02\tkeep\n' > "$reviews"
  rc=0
  out=$(inventory --reviews "$reviews") || rc=$?
  expect_code 1 "$rc" "a review of an unknown name"
  assert_contains "$out" 'no entry has the name of this review: skill alhpa' "a review of an unknown name"
  printf 'skill\told-skill\t2026-11-02\tremove\n' > "$reviews"
  inventory --reviews "$reviews" > /dev/null || fail "the review that removed an entry is refused"
  for line in 'skill\talpha\t2026-99-99\tkeep' 'skill\talpha\t2026-02-29\tkeep' 'skill\talpha\t2026-11-02' 'skill\talpha\tyesterday\tkeep''skill\talpha\t2026-11-02\tgood' 'tool\talpha\t2026-11-02\tkeep'; do
    printf '# reviews\n%b\n' "$line" > "$reviews"
    rc=0
    out=$(inventory --reviews "$reviews") || rc=$?
    expect_code 1 "$rc" "$line"
    assert_contains "$out" 'line 2 of the reviews has an incorrect form' "$line"
  done
  pass "each entry shows its newest review"
}

test_skills_hooks_and_rules_agree_with_the_files
test_the_use_of_each_entry_comes_from_the_sessions
test_each_entry_shows_its_newest_review
test_duplicates_are_found
test_settings_outside_the_repository_need_a_path
test_a_given_file_shows_only_the_last_part_of_each_path
test_an_unusual_file_name_is_refused
test_it_writes_no_file_and_refuses_bad_input
test_the_inventory_of_this_repository_agrees_with_its_files
test_every_tracked_hook_file_is_in_the_list
