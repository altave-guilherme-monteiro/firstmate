#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/fm-fake-claude-lists.sh"

PROGRAM="$ROOT/bin/fm-worker-type.jq"
DOCUMENT="$ROOT/docs/architecture/worker-types.md"
TYPES="$ROOT/docs/fork/worker-types"
TMP_ROOT=$(fm_test_tmproot fm-worker-type-tests)
EXAMPLES="$TMP_ROOT/examples"
mkdir -p "$EXAMPLES"

awk -v dir="$EXAMPLES" '
  /^Valid `type.json`/ { name = "valid-type" }
  /^Invalid `type.json`/ { name = "invalid-type" }
  /^Valid `config\/worker-types.json`/ { name = "valid-home" }
  /^Invalid `config\/worker-types.json`/ { name = "invalid-home" }
  /^A skill of the repository has `from: repo`/ { name = "repo-skill" }
  name && /^```json$/ { file = dir "/" name ".json"; name = ""; inside = 1; next }
  inside && /^```$/ { inside = 0; next }
  inside { print > file }
' "$DOCUMENT"

check_type() {
  jq -n --arg folder "${2:-back-end}" --slurpfile type "$1" -f "$PROGRAM" 2>&1
}

check_home() {
  jq -n --slurpfile home "$1" -f "$PROGRAM" 2>&1
}

check_both() {
  jq -n --arg folder back-end --slurpfile type "$EXAMPLES/valid-type.json" \
    --slurpfile home "$EXAMPLES/valid-home.json" -f "$PROGRAM" 2>&1
}

variant() {
  local source=$1 target="$TMP_ROOT/$2.json" filter=$3
  shift 3
  jq "$@" "$filter" "$source" > "$target" || fail "cannot build the variant $target"
  printf '%s' "$target"
}

assert_valid() {
  local label=$1 output status
  shift
  output=$("$@")
  status=$?
  [ "$status" -eq 0 ] && [ -z "$output" ] || fail "$label: refused with status $status: $output"
}

assert_refused() {
  local label=$1 expected=$2 output status
  shift 2
  output=$("$@")
  status=$?
  [ "$status" -eq 1 ] || fail "$label: status $status, want 1: $output"
  [ "$(printf '%s\n' "$output" | LC_ALL=C sort)" = "$(printf '%s\n' "$expected" | LC_ALL=C sort)" ] \
    || fail "$label: got '$output' want '$expected'"
}

assert_change() {
  local kind=$1 filter=$2 expected=$3 file
  shift 3
  file=$(variant "$EXAMPLES/valid-$kind.json" change "$filter" "$@")
  if [ -z "$expected" ]; then
    assert_valid "$kind $filter $*" "check_$kind" "$file"
  else
    assert_refused "$kind $filter $*" "$expected" "check_$kind" "$file"
  fi
}

test_document_has_each_example() {
  local name blocks files
  for name in valid-type invalid-type valid-home invalid-home repo-skill; do
    [ -s "$EXAMPLES/$name.json" ] || fail "the document has no $name example"
  done
  blocks=$(grep -c '^```json$' "$DOCUMENT")
  files=$(find "$EXAMPLES" -name '*.json' | wc -l)
  [ "$files" -ge 5 ] || fail "found $files examples, want 5 or more"
  [ "$files" -eq "$blocks" ] || fail "the document has $blocks JSON blocks, the test reads $files"
  pass "the test reads each example of the document"
}

test_valid_examples_pass() {
  assert_valid "valid type" check_type "$EXAMPLES/valid-type.json"
  assert_valid "valid home" check_home "$EXAMPLES/valid-home.json"
  assert_change type '.skills[0] = $skill[0]' '' --slurpfile skill "$EXAMPLES/repo-skill.json"
  pass "each valid example passes"
}

assert_each_reason_has_its_repair() {
  local kind=$1 folder=$2 file="$EXAMPLES/invalid-$1.json" all='' every='.' index other rest
  shift 2
  local -a reasons=() repairs=()
  while [ "$#" -gt 0 ]; do
    reasons+=("$1")
    repairs+=("$2")
    shift 2
  done
  for index in "${!reasons[@]}"; do
    all+="${reasons[$index]}"$'\n'
    every+=" | ${repairs[$index]}"
  done
  assert_refused "invalid $kind" "${all%$'\n'}" "check_$kind" "$file" "$folder"
  for index in "${!reasons[@]}"; do
    rest=''
    for other in "${!reasons[@]}"; do
      [ "$other" = "$index" ] || rest+="${reasons[$other]}"$'\n'
    done
    assert_refused "$kind without '${reasons[$index]}'" "${rest%$'\n'}" \
      "check_$kind" "$(variant "$file" one-repair "${repairs[$index]}")" "$folder"
  done
  assert_valid "repaired $kind" "check_$kind" "$(variant "$file" all-repairs "$every")" "$folder"
}

test_invalid_examples_are_refused_for_each_reason() {
  assert_each_reason_has_its_repair type reviewer \
    'type.version: must be an integer from 1' '.version = 1' \
    'type.skills[0].from: must be repo or home' '.skills[0].from = "home"' \
    'type.tools: Agent is not permitted' '.tools -= ["Agent"]' \
    'type.hooks: must be a list from skill-gate and commit-check' '.hooks = []' \
    'type.limits.write: must give task, and optionally copy' '.limits.write = ["task"]' \
    'type."plugin": is not a field' 'del(.plugin)'
  assert_each_reason_has_its_repair home '' \
    'home.skills.ponytail: must be an absolute path, on one line, without control or direction characters' '.skills.ponytail = "/s/ponytail"' \
    'home.claude.permissions."allow": is not a field' 'del(.claude.permissions.allow)'
  pass "each invalid example is refused for each reason, and each reason has its own repair"
}

test_each_necessary_field() {
  local field
  for field in schema name version model effort delivery skills tools hooks limits; do
    assert_change type "del(.$field)" "type.$field: is necessary"
  done
  for field in write forbidden; do
    assert_change type "del(.limits.$field)" "type.limits.$field: is necessary"
  done
  for field in name from open required; do
    assert_change type "del(.skills[1].$field)" "type.skills[1].$field: is necessary"
  done
  assert_change home 'del(.schema)' 'home.schema: is necessary'
  assert_change home '{schema}' ''
  assert_change home '.claude = {} | .dropped = {}' ''
  assert_change home '.claude = {permissions: {}}' ''
  pass "each necessary field is refused when it is absent, and a home needs only its schema"
}

test_type_field_forms() {
  local value
  assert_change type '.schema = "fm-worker-type.v2"' 'type.schema: must be fm-worker-type.v1'
  for value in '"1"' 0 1.5; do
    assert_change type ".version = $value" 'type.version: must be an integer from 1'
  done
  assert_change type '.version = 12' ''
  for value in 1 '""' '" "'; do
    assert_change type ".model = $value" 'type.model: must be one line of text, without control or direction characters'
  done
  for value in low medium high xhigh; do
    assert_change type ".effort = \"$value\"" ''
  done
  assert_change type '.effort = "max"' 'type.effort: must be low, medium, high, or xhigh'
  assert_change type '.delivery = ["pr", "branch", "document", "page"]' ''
  for value in '[]' '["mail"]' '"pr"' '["pr", 1]'; do
    assert_change type ".delivery = $value" 'type.delivery: must give one or more of pr, branch, document, and page'
  done
  assert_change type '.skills = []' ''
  assert_change type '.skills = {}' 'type.skills: must be a list'
  assert_change type '.skills = ["ponytail"]' 'type.skills[0]: must be an object'
  for value in 1 '"A"' '"a b"' '"../a"' '"a/b"' '""'; do
    assert_change type ".skills[0].name = $value" 'type.skills[0].name: is not a skill name'
  done
  for value in repo home; do
    assert_change type ".skills[0].from = \"$value\"" ''
  done
  for value in first ui end any; do
    assert_change type ".skills[0].open = \"$value\"" ''
  done
  assert_change type '.skills[0].open = "last"' 'type.skills[0].open: must be first, ui, end, or any'
  assert_change type '.skills[0].required = true' ''
  assert_change type '.skills[0].required = "true"' 'type.skills[0].required: must be true or false'
  for value in '[]' '"Bash"' '["Bash,Write"]' '["Bash Write"]' '["mcp__a__b"]' '["bash"]' '[1]'; do
    assert_change type ".tools = $value" 'type.tools: must give one or more names of built-in tools'
  done
  assert_change type '.hooks = []' ''
  assert_change type '.hooks = ["contract-check"]' 'type.hooks: must be a list from skill-gate and commit-check'
  assert_change type '.limits = []' 'type.limits: must be an object'
  assert_change type '.limits.write = ["task"]' ''
  for value in '[]' '["copy"]' '["task", "home"]' '"task"'; do
    assert_change type ".limits.write = $value" 'type.limits.write: must give task, and optionally copy'
  done
  assert_change type '.limits.forbidden = []' ''
  for value in '"a"' '[1]' '[" "]'; do
    assert_change type ".limits.forbidden = $value" \
      'type.limits.forbidden: must be a list of texts, each one line, without control or direction characters'
  done
  assert_refused "a type that is not an object" 'type: must be an object' \
    check_type "$(variant "$EXAMPLES/valid-type.json" list '[.]')"
  pass "each field of type.json has its form"
}

test_name_must_be_the_folder() {
  local reason='type.name: must be the name of the folder, from lowercase letters and hyphens'
  local value file
  assert_refused "another folder" "$reason" check_type "$EXAMPLES/valid-type.json" reviewer
  for value in Back-end back_end back2 -a $'back-end\n'; do
    file=$(variant "$EXAMPLES/valid-type.json" folder '.name = $v' --arg v "$value")
    assert_refused "a folder '$value'" "$reason" check_type "$file" "$value"
  done
  pass "the name agrees with the folder, and it can be the type of a contract"
}

test_three_skills_at_most_before_the_end() {
  local skill='def skill($n; $open): {name: "s\($n)", from: "home", open: $open, required: false};'
  assert_change type "$skill .skills = [skill(1; \"first\"), skill(2; \"ui\"), skill(3; \"any\"), skill(4; \"end\"), skill(5; \"end\")]" ''
  assert_change type "$skill .skills = [skill(1; \"first\"), skill(2; \"ui\"), skill(3; \"any\"), skill(4; \"any\")]" \
    'type.skills: three at most can have a value of open different from end'
  pass "three skills at most have a value different from end"
}

test_unknown_field_at_each_level() {
  assert_change type '.quality = {}' 'type."quality": is not a field'
  assert_change type '.budget = {}' 'type."budget": is not a field'
  assert_change type '.limits.hidden = []' 'type.limits."hidden": is not a field'
  assert_change type '.skills[0].path = "p"' 'type.skills[0]."path": is not a field'
  assert_change type '.["a\nb"] = 1' 'type."a\nb": is not a field'
  assert_change home '.env = {}' 'home."env": is not a field'
  assert_change home '.claude.env = {}' 'home.claude."env": is not a field'
  assert_change home '.claude.permissions.ask = []' 'home.claude.permissions."ask": is not a field'
  assert_change home '.dropped.allow = []' 'home.dropped."allow": is not a field'
  assert_change home '.claude.hooks.PreToolUse[0].if = "x"' 'home.claude.hooks.PreToolUse[0]."if": is not a field'
  pass "an unknown field is refused at each level"
}

test_home_field_forms() {
  local value reason
  assert_change home '.schema = "fm-worker-home.v2"' 'home.schema: must be fm-worker-home.v1'
  assert_change home '.skills = []' 'home.skills: must be an object'
  assert_change home '.skills["A b"] = "/s"' 'home.skills.A b: is not a skill name'
  reason='home.skills.ponytail: must be an absolute path, on one line, without control or direction characters'
  for value in 1 '""' '"~/s"' '"./s"'; do
    assert_change home ".skills.ponytail = $value" "$reason"
  done
  for value in '["r.md"]' '"/r.md"' '[1]'; do
    assert_change home ".rules = $value" \
      'home.rules: must be a list of absolute paths, each one line, without control or direction characters'
  done
  assert_change home '.claude = []' 'home.claude: must be an object'
  assert_change home '.dropped = null' 'home.dropped: must be an object
home.dropped.plugins: must also name guard@example-plugins'
  assert_change home '.claude.permissions = []' 'home.claude.permissions: must be an object'
  reason='must be a list of texts, each one line, without control or direction characters'
  assert_change home '.claude.permissions.deny = "a"' "home.claude.permissions.deny: $reason"
  assert_change home '.dropped.deny = ["Bash(rm *)"]' 'home.dropped."deny": is not a field'
  assert_change home '.dropped.preToolUse = [1]' "home.dropped.preToolUse: $reason"
  assert_change home '.dropped.hooks.PreToolUse = []' \
    'home.dropped.hooks.PreToolUse: name the hook in home.dropped.preToolUse'
  for value in '"a"' '["notes"]' '["a@"]' '["@a"]' '["a b@c"]'; do
    assert_change home "del(.claude.pluginHooks) | .dropped.plugins = $value" \
      'home.dropped.plugins: must be a list of name@source'
  done
  assert_refused "a home that is not an object" 'home: must be an object' \
    check_home "$(variant "$EXAMPLES/valid-home.json" list '[.]')"
  assert_change home '.systemLimit = {write: []}' ''
  assert_change home '.systemLimit = {write: ["/srv/build"]}' ''
  assert_change home '.systemLimit = []' 'home.systemLimit: must be an object'
  assert_change home '.systemLimit = {}' 'home.systemLimit.write: is necessary'
  reason='must be a list of absolute paths, each one line, without control or direction characters'
  for value in '"/a"' '["a"]' '[1]'; do
    assert_change home ".systemLimit = {write: $value}" "home.systemLimit.write: $reason"
  done
  assert_change home '.systemLimit = {write: [], network: false}' 'home.systemLimit."network": is not a field'
  pass "each field of config/worker-types.json has its form"
}

test_hook_form() {
  local at
  assert_change home '.claude.hooks = []' 'home.claude.hooks: must be an object'
  assert_change home '.claude.pluginHooks = []' 'home.claude.pluginHooks: must be an object'
  assert_change home '.dropped.hooks = []' 'home.dropped.hooks: must be an object'
  assert_change home '.claude.pluginHooks.notes = {}' 'home.claude.pluginHooks["notes"]: is not a name@source'
  assert_change home '.claude.pluginHooks["guard@example-plugins"] = []' \
    'home.claude.pluginHooks["guard@example-plugins"]: must be an object'
  for at in '.claude.hooks.PreToolUse' '.claude.pluginHooks["guard@example-plugins"].PreToolUse' '.dropped.hooks.Stop'; do
    assert_change home "$at = {}" "home$at: must be a list"
    assert_change home "$at = [1]" "home${at}[0]: must be an object"
    assert_change home "$at = [{}]" "home${at}[0].hooks: is necessary"
    assert_change home "$at = [{hooks: []}]" "home${at}[0].hooks: needs one or more hooks"
    assert_change home "$at = [{hooks: [1]}]" "home${at}[0].hooks[0]: must be an object"
    assert_change home "$at = [{hooks: [{command: \"c\"}]}]" "home${at}[0].hooks[0].type: is necessary"
    assert_change home "$at = [{matcher: 1, hooks: [{type: \"command\"}]}]" \
      "home${at}[0].matcher: must be one line, without control or direction characters"
  done
  assert_change home '.dropped.hooks["a b"] = []' 'home.dropped.hooks.a b: is not an event name'
  assert_change home '.claude.hooks.Stop = [{matcher: "", hooks: [{type: "a new type", newKey: {n: 1}}]}]' ''
  assert_change home '.claude.hooks.Stop = [{hooks: [{type: "prompt", prompt: "a\nb\r\n\tc", args: [""]}]}]' ''
  pass "a hook entry has its form, and its content stays as the runtime gives it"
}

check_character() {
  local kind=$1 filter=$2 bad=$3
  variant "$EXAMPLES/valid-$kind.json" character "\"$bad\" as \$bad | $filter" > /dev/null
  "check_$kind" "$TMP_ROOT/character.json" > /dev/null
}

test_line_control_and_direction_characters_are_refused() {
  local bad field kind path start end
  local -a fields=(
    'type .model a' 'type .skills[0].name a' 'type .tools[0] A' 'type .limits.forbidden[0] a'
    'home .skills.ponytail /a' 'home .rules[0] /a' 'home .claude.permissions.deny[0] a'
    'home .dropped.preToolUse[0] a' 'home .dropped.plugins[3] p@s' 'home .claude.hooks.PreToolUse[0].matcher a'
    'home .claude.hooks.PreToolUse[0].hooks[0].type a'
  )
  local -a keys=(
    '.skills["a" + $bad] = "/s"'
    '.claude.hooks["Stop" + $bad] = []'
    '.claude.pluginHooks["a@b" + $bad] = {} | .dropped.plugins += ["a@b"]'
  )
  for field in "${fields[@]}"; do
    read -r kind path start <<< "$field"
    for end in 'b' ''; do
      check_character "$kind" "$path = \"$start\" + \$bad + \"$end\"" '' || fail "$field: the value without a character is refused"
      for bad in '\n' '\r' '\t' '\u0000' '\u001b' '\u007f' '\u0085' '\u2028' '\u2029' '\u061c' '\u200e' '\u200f' \
        '\u202a' '\u202e' '\u2066' '\u2069'; do
        ! check_character "$kind" "$path = \"$start\" + \$bad + \"$end\"" "$bad" || fail "$field passes with $bad before '$end'"
      done
    done
  done
  for path in "${keys[@]}"; do
    check_character home "$path" '' || fail "$path: the key without a character is refused"
    for bad in '\n' '\u001b' '\u202e'; do
      ! check_character home "$path" "$bad" || fail "$path passes with $bad"
    done
  done
  assert_change type '.model = "modelo de verificação, à, ç"' ''
  pass "a name, a path, and a text have one line, without control or direction characters"
}

test_hook_content_has_no_hidden_character() {
  local bad at
  for bad in '\u0000' '\u001b' '\u007f' '\u2028' '\u202e' '\u2066'; do
    for at in '.claude.hooks' '.dropped.hooks'; do
      assert_change home "$at.Stop = [{hooks: [{type: \"command\", command: \"a${bad}b\"}]}]" \
        "home$at.Stop[0].hooks[0]: has a control or direction character"
    done
  done
  assert_change home '.claude.hooks.Stop = [{hooks: [{type: "command", ("a\u202e"): 1}]}]' \
    'home.claude.hooks.Stop[0].hooks[0]: has a control or direction character'
  pass "a hook cannot hide a part of its content from a reader"
}

test_plugin_folder_rules() {
  local value
  local settings='home.claude.hooks.PreToolUse[0].hooks[0]: names a plugin folder, so it must be in pluginHooks'
  local plugin='home.claude.pluginHooks["guard@example-plugins"].PreToolUse[0].hooks[0]: only CLAUDE_PLUGIN_ROOT is permitted as a plugin variable or a plugin folder'
  local command='.claude.hooks.PreToolUse[0].hooks[0].command'
  local plugin_command='.claude.pluginHooks["guard@example-plugins"].PreToolUse[0].hooks[0].command'
  local -a cache_folders=(
    '/a/plugins/cache/m/p/1.0.0/s' '"$HOME/.claude/plugins/cache"/m/p/1.0.0/scan.sh' '/a/plugins//cache/m/p/1/s'
  )
  for value in '${CLAUDE_PLUGIN_ROOT}/s' '$CLAUDE_PLUGIN_ROOT/s' '${CLAUDE_PLUGIN_DATA}/s' \
    "${cache_folders[@]}"; do
    assert_change home "$command = \$v" "$settings" --arg v "$value"
  done
  assert_change home '.claude.hooks.PreToolUse[0].hooks[0].args = ["${CLAUDE_PLUGIN_ROOT}"]' "$settings"
  for value in '${CLAUDE_PLUGIN_DATA}/s' '$CLAUDE_PLUGIN_ROOT_2/s' '${CLAUDE_PLUGIN_ROOT}/s ${CLAUDE_PLUGIN_OPTION_A}' \
    '${CLAUDE_PLUGIN_ROOT}/s ${user_config.api_token}' "${cache_folders[@]}"; do
    assert_change home "$plugin_command = \$v" "$plugin" --arg v "$value"
  done
  for value in '"$CLAUDE_PLUGIN_ROOT"/s' 'node -e "process.env.CLAUDE_PLUGIN_ROOT"'; do
    assert_change home "$plugin_command = \$v" '' --arg v "$value"
  done
  assert_change home '.claude.pluginHooks["guard@example-plugins"].PreToolUse[0].hooks[0].args = ["${user_config.api_token}"]' "$plugin"
  assert_change home "$command = \$v" '' --arg v '/a/plugins/cached/s'
  assert_change home '.dropped.hooks.Stop[0].hooks[0] = {type: "command", command: "/a/plugins/cache/${CLAUDE_PLUGIN_DATA}"}' ''
  pass "only the plugin root variable can name a plugin folder, and only for a plugin"
}

test_plugin_with_a_kept_hook_is_dropped() {
  assert_change home '.dropped.plugins -= ["guard@example-plugins"]' \
    'home.dropped.plugins: must also name guard@example-plugins'
  assert_change home 'del(.dropped)' 'home.dropped.plugins: must also name guard@example-plugins'
  pass "a plugin with a kept hook is also in dropped.plugins"
}

test_absent_or_broken_input_is_refused() {
  local empty="$TMP_ROOT/empty.json" broken="$TMP_ROOT/broken.json" two="$TMP_ROOT/two.json"
  : > "$empty"
  printf '{' > "$broken"
  cat "$EXAMPLES/valid-home.json" "$EXAMPLES/valid-home.json" > "$two"
  assert_refused "empty type" 'type: must be an object' check_type "$empty"
  assert_refused "empty home" 'home: must be an object' check_home "$empty"
  assert_refused "two homes" 'home: must be an object' check_home "$two"
  assert_refused "a type and a home" 'input: give a type or a home, not the two' check_both
  ! check_type "$broken" > /dev/null || fail "broken JSON passed"
  ! jq -n -f "$PROGRAM" > /dev/null 2>&1 || fail "a call without a file passed"
  ! jq -n --slurpfile type "$EXAMPLES/valid-type.json" -f "$PROGRAM" > /dev/null 2>&1 \
    || fail "a type passed without the name of its folder"
  pass "an empty, double, broken, or absent input is refused"
}

expected_instructions() {
  awk '
    /^Model and effort: / { next }
    sub(/^Open last: no closing skill, but /, "") { kept = toupper(substr($0, 1, 1)) substr($0, 2) }
    /^#### / {
      skills = $0 == "#### Skills"
      if (!skills && kept != "") { print kept "\n"; kept = "" }
    }
    !skills
  ' "$1"
}

stated_skills() {
  sed -n -e 's/^Open first: //p' -e 's/^Open last: //p' "$1" \
    | grep -v '^no closing skill' \
    | sed 's/\.$//' | tr ',' '\n' | tr -d '`' \
    | sed -e 's/^ *//' -e 's/ (external)$/|home/' -e '/|home$/!s/$/|repo/' -e 's/ /-/g' \
    | LC_ALL=C sort
}

type_gate() {
  jq -r '.skills as $skills
    | [("first", "ui", "end") as $open
      | [$skills[] | select(.open == $open) | .name]
      | select(length > 0)
      | "\($open)=\(join(","))"]
    | join(" ")' "$1"
}

type_differences() {
  local old=$1 folder=$2 type="$2/type.json" gate
  gate=$(type_gate "$type")
  cmp -s <(expected_instructions "$old") "$folder/instructions.md" || echo instructions
  [ "$(sed -n 's/^Model and effort: \(.*\)\.$/\1/p' "$old")" = "$(jq -r '"\(.model), \(.effort)"' "$type")" ] \
    || echo model
  [ "$(stated_skills "$old")" = "$(jq -r '.skills[] | "\(.name)|\(.from)"' "$type" | LC_ALL=C sort)" ] \
    || echo skills
  [ "$(sed -n 's/^Gate value for .*: `\(.*\)`\.$/\1/p' "$old")" = "$gate" ] || echo gate
  jq -e --arg gate "$gate" '(.hooks | index("skill-gate") != null) == ($gate != "")' "$type" > /dev/null \
    || echo hooks
}

assert_difference() {
  local name=$1 file=$2 edit=$3 expected=$4 copy="$TMP_ROOT/copies" output
  rm -rf "$copy"
  mkdir -p "$copy"
  cp -R "$TYPES/$name.md" "$TYPES/$name" "$copy/"
  case "$file" in
    *.json) jq "$edit" "$TYPES/$file" > "$copy/$file" || fail "cannot edit $file" ;;
    *) sed "$edit" "$TYPES/$file" > "$copy/$file" || fail "cannot edit $file" ;;
  esac
  output=$(type_differences "$copy/$name.md" "$copy/$name")
  [ "$output" = "$expected" ] || fail "$file after '$edit': got '$output' want '$expected'"
}

test_type_folders_agree_with_their_old_files() {
  local name output
  for name in back-end reviewer design-reviewer; do
    assert_valid "$name/type.json" check_type "$TYPES/$name/type.json" "$name"
    output=$(type_differences "$TYPES/$name.md" "$TYPES/$name")
    [ -z "$output" ] || fail "$name and $name.md disagree in: $output"
  done
  pass "each type folder passes the form check and agrees with its old file"
}

test_a_change_of_one_copy_is_found() {
  assert_difference back-end back-end.md 's/layer boundaries/borders/' instructions
  assert_difference back-end back-end.md 's/^Work: .*/Work: other./' instructions
  assert_difference back-end back-end.md 's/sonnet, low/sonnet, high/' model
  assert_difference back-end back-end.md 's/engineering standard/other standard/' skills
  assert_difference back-end back-end.md 's/end=ponytail-review/end=other/' gate
  assert_difference back-end back-end/instructions.md 's/in the same PR/later/' instructions
  assert_difference back-end back-end/type.json '.model = "opus"' model
  assert_difference back-end back-end/type.json '.skills[1].name = "other"' skills
  assert_difference back-end back-end/type.json '.skills[1].from = "repo"' skills
  assert_difference back-end back-end/type.json '.skills[0].open = "any"' gate
  assert_difference back-end back-end/type.json '.hooks -= ["skill-gate"]' hooks
  assert_difference reviewer reviewer.md 's/Never edit/Edit/' instructions
  assert_difference reviewer reviewer.md 's/examine each piece/examine one piece/' instructions
  assert_difference reviewer reviewer.md 's/^Open first: `playwright-cli` (external), /Open first: /' skills
  assert_difference reviewer reviewer/instructions.md '/^- Run a security scan\.$/d' instructions
  assert_difference reviewer reviewer/type.json '.effort = "high"' model
  assert_difference reviewer reviewer/type.json '.skills[0].open = "first"' $'gate\nhooks'
  pass "a change of only one copy of a type is found"
}

home_new() {
  H="$TMP_ROOT/$1"
  ACCOUNT="$H/user/.claude"
  PROJECT="$H/proj"
  COPY="$H/copy"
  SESSION="$H/home/state/t1.worker-type"
  CODE="$ROOT"
  mkdir -p "$ACCOUNT" "$H/home/config" "$H/skills" "$H/fake" "$H/bin"
  git -C "$H" init -q -b main proj
  mkdir -p "$PROJECT/.claude/skills/local-notes"
  printf -- '---\nname: local-notes\n---\ntext\n' > "$PROJECT/.claude/skills/local-notes/SKILL.md"
  git -C "$PROJECT" add -A
  git -C "$PROJECT" -c user.name=t -c user.email=t@example.invalid commit -qm start
  git -C "$PROJECT" worktree add -q "$COPY" -b work
  local name
  for name in ponytail ponytail-review playwright-cli; do
    mkdir -p "$H/skills/$name"
    printf -- '---\nname: %s\n---\ntext\n' "$name" > "$H/skills/$name/SKILL.md"
  done
  printf 'Rule of this home.\n' > "$H/rules.md"
  jq -n --arg skills "$H/skills" --arg rules "$H/rules.md" '{
    schema: "fm-worker-home.v1",
    skills: (["ponytail", "ponytail-review", "playwright-cli"] | map({key: ., value: "\($skills)/\(.)"}) | from_entries),
    rules: [$rules]
  }' > "$H/home/config/worker-types.json"
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo activity"}]}]}}\n' > "$H/start-hooks.json"
  printf '[]\n' > "$H/fake/plugins.json"
  fm_test_fake_claude_lists "$H/bin/claude"
}

worker_type() {
  (
    unset FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE
    HOME="$H/user" CLAUDE_CONFIG_DIR="$ACCOUNT" FM_HOME="$H/home" FAKE="$H/fake" PATH="$H/bin:$PATH" \
      FM_ROOT_OVERRIDE="$CODE" "$ROOT/bin/fm-worker-type.sh" "$@" 2>&1
  )
}

worker_type_with() {
  env -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
    HOME="$H/user" CLAUDE_CONFIG_DIR="$ACCOUNT" FM_HOME="$H/home" FAKE="$H/fake" PATH="$H/bin:$PATH" \
    FM_ROOT_OVERRIDE="$CODE" "$1" "$ROOT/bin/fm-worker-type.sh" build back-end t1 "$COPY" "$H/start-hooks.json" 2>&1
}

build() {
  worker_type build "${1:-back-end}" t1 "$COPY" "$H/start-hooks.json" "${@:2}"
}

assert_built() {
  OUTPUT=$(build "$@") || fail "build ${*:-back-end} was refused: $OUTPUT"
}

assert_no_build() {
  local expected=$1
  shift
  OUTPUT=$(build "$@") && fail "build ${*:-back-end} passed, want: $expected"
  assert_contains "$OUTPUT" "$expected" "refusal of build ${*:-back-end}"
}

setting() {
  jq -c "$1" "$SESSION/settings.json"
}

home_set() {
  jq "$@" "$H/home/config/worker-types.json" > "$H/changed.json" && cp "$H/changed.json" "$H/home/config/worker-types.json"
}

test_build_writes_the_session_folder() {
  home_new whole
  printf 'more\n' > "$H/skills/ponytail/more.md"
  ln -s more.md "$H/skills/ponytail/linked.md"
  assert_built
  assert_contains "$OUTPUT" "--setting-sources
project
--tools=Bash,Edit,Read,Skill,WebFetch,WebSearch,Write
--strict-mcp-config
--plugin-dir
$SESSION/plugin
--append-system-prompt-file
$SESSION/rules.md
--settings
$SESSION/settings.json" "the start options"
  [ -f "$SESSION/plugin/skills/ponytail/linked.md" ] && [ ! -L "$SESSION/plugin/skills/ponytail/linked.md" ] \
    || fail "a skill was not copied"
  [ -d "$SESSION/plugin/skills/ponytail-review" ] || fail "the second skill is absent"
  local rules
  rules=$(cat "$SESSION/rules.md")
  assert_contains "$rules" "### Global rules" "the global rules"
  assert_contains "$rules" "### Worker type: back-end" "the type instructions"
  assert_contains "$rules" "Rule of this home." "the home rules"
  assert_contains "$rules" "engineering-standard" "the missing skill"
  assert_contains "$rules" "$COPY/.claude/skills/local-notes/SKILL.md" "the project skill that is off"
  assert_contains "$rules" 'send `blocked`' "the step for a refused write"
  [ "$(setting keys)" = '["attribution","autoMemoryEnabled","disableAllHooks","disableBundledSkills","feedbackDrafts","hooks","permissions","skillOverrides","skipDangerousModePermissionPrompt"]' ] \
    || fail "settings keys: $(setting keys)"
  [ "$(setting '[.disableAllHooks, .disableBundledSkills, .skipDangerousModePermissionPrompt, .autoMemoryEnabled, .skillOverrides]')" \
    = '[false,true,true,false,{"local-notes":"off"}]' ] || fail "session keys: $(setting .)"
  [ "$(setting '.permissions.blockWritesOutsideWorkingDirectories')" = true ] || fail "no write limit"
  local state="$H/home/state" data="$H/home/data"
  [ "$(setting '.permissions.additionalDirectories')" \
    = "[\"$state/operational-inbox\",\"$state/t1.inbox\",\"$data/t1\",\"$ROOT/.agents/skills\"]" ] \
    || fail "working folders: $(setting .permissions.additionalDirectories)"
  [ "$(setting '.permissions.deny')" = "[\"Edit(/$ROOT/.agents/skills/**)\",\"Edit(/$state/operational-inbox/**)\",\"Edit(/$data/t1/brief.md)\",\"Edit(/$data/t1/launch-brief.md)\",\"Edit(/$data/t1/contract.json)\"]" ] \
    || fail "deny rules: $(setting .permissions.deny)"
  [ "$(setting '.hooks.Stop[0].hooks[0].command | endswith("echo activity")')" = true ] \
    || fail "the start hooks are absent"
  [ "$(LC_ALL=C sort "$SESSION/skills.txt")" = $'worker-type:ponytail\nworker-type:ponytail-review' ] \
    || fail "skills.txt: $(cat "$SESSION/skills.txt")"
  assert_grep "type back-end@v1 starts without these external skills: engineering-standard" \
    "$state/t1.status" "no status line for the missing skill"
  jq -e '.disableAllHooks' "$H/fake/asked.json" > /dev/null || fail "the runtime was asked with hooks on"
  assert_grep "--no-session-persistence" "$H/fake/calls" "a conversation is saved"
  assert_absent "$SESSION/settings.check.json" "the copy of the settings stays"
  pass "a build writes the session folder with only the selected parts"
}

test_a_reviewer_cannot_write_the_copy() {
  home_new reviewer-copy
  : > "$H/home/config/keep-ai-trailers"
  printf 'WebFetch\nRead\n' > "$H/home/config/crew-exclude-tools"
  assert_built reviewer
  assert_contains "$OUTPUT" "--tools=Bash,Skill,Write" "an excluded tool stays"
  setting '.permissions.deny' | grep -qF "Edit(/$COPY/**)" || fail "the copy is writable"
  [ "$(setting 'has("attribution")')" = false ] || fail "attribution does not follow the home"
  home_new design-reviewer-copy
  assert_built design-reviewer
  assert_contains "$OUTPUT" "--tools=Bash,Read,Skill,Write" "a design reviewer has an edit tool"
  setting '.permissions.deny' | grep -qF "Edit(/$COPY/**)" || fail "the design reviewer can write the copy"
  pass "a type without a write limit of copy cannot write the copy"
}

required_type() {
  CODE="$H/code"
  mkdir -p "$CODE/docs/fork/worker-types/needs" "$CODE/.agents/skills/graph"
  printf -- '---\nname: graph\nuser-invocable: false\n---\ntext\n' > "$CODE/.agents/skills/graph/SKILL.md"
  printf 'Shared.\n' > "$CODE/docs/fork/worker-types/shared.md"
  printf 'Needs.\n' > "$CODE/docs/fork/worker-types/needs/instructions.md"
  jq '.name = "needs" | .skills = [
    {name: "graph", from: "repo", open: "first", required: true},
    {name: "ponytail", from: "home", open: "end", required: true}]' \
    "$TYPES/back-end/type.json" > "$CODE/docs/fork/worker-types/needs/type.json"
}

test_a_missing_skill_gives_the_correct_result() {
  home_new skills
  required_type
  assert_built needs
  [ "$(cat "$SESSION/skills.txt")" = worker-type:ponytail ] || fail "a skill that no user opens is expected in the list"
  [ -d "$SESSION/plugin/skills/graph" ] || fail "the repository skill is absent"
  home_set 'del(.skills.ponytail)'
  assert_no_build '"ponytail": "/absolute/path/of/the/skill/folder"' needs
  home_set --arg dir "$H/nothing" '.skills.ponytail = $dir'
  assert_no_build "\"ponytail\": \"$H/nothing\"" needs
  CODE="$ROOT"
  assert_no_build "\"ponytail\": \"$H/nothing\""
  home_set 'del(.skills.ponytail)'
  assert_built
  pass "a missing skill refuses the start only when the type needs it or a line of the home is wrong"
}

test_a_list_that_differs_from_the_type() {
  home_new lists
  printf 'doctor\n' > "$H/fake/bundled"
  assert_built
  [ "$(setting '.skillOverrides.doctor')" = '"off"' ] || fail "an additional skill stays on"
  [ "$(grep -c -- '-p /cost' "$H/fake/calls")" = 2 ] || fail "the runtime was not asked one more time"
  : > "$H/fake/calls"
  printf 'sticky\n' > "$H/fake/stuck"
  assert_no_build "sticky"
  [ "$(grep -c -- '-p /cost' "$H/fake/calls")" = 2 ] || fail "an additional skill: not two asks"
  : > "$H/fake/stuck"
  : > "$H/fake/lose-ponytail"
  assert_no_build "worker-type:ponytail"
  home_new tools
  printf 'Agent' > "$H/fake/tools"
  assert_no_build "Agent"
  home_new connectors
  printf 'mail\n' > "$H/fake/connectors"
  assert_no_build "mail"
  home_new versions
  printf '2.1.313' > "$H/fake/version"
  assert_no_build "2.1.314"
  home_new silent
  : > "$H/fake/silent"
  assert_no_build "the runtime did not answer"
  pass "a list that differs from the type refuses the start"
}

test_damaged_session_settings_are_refused() {
  home_new damaged
  assert_built
  local before
  before=$(cat "$SESSION/settings.json")
  printf '%s\n' 'jq ".permisions = {}" "${settings%.check.json}.json" > "$FAKE/x" && cp "$FAKE/x" "${settings%.check.json}.json"' \
    > "$H/fake/during"
  assert_no_build "permisions"
  printf '%s\n' 'printf "{" > "${settings%.check.json}.json"' > "$H/fake/during"
  assert_no_build "settings.json is damaged"
  [ "$(cat "$SESSION/settings.json")" = "$before" ] || fail "a refusal changed the present session folder"
  assert_absent "$SESSION.new" "the refused folder stays"
  pass "session settings that do not agree refuse the start, and the present folder stays"
}

test_a_damaged_source_of_the_user_is_refused() {
  local file text number=0
  for file in user/.claude/settings.json proj/.claude/settings.local.json; do
    for text in '{' '' '{"hooks":[]}' '{"permissions":{"deny":"all"}}' '{"enabledPlugins":[1]}'; do
      number=$((number + 1))
      home_new "source-$number"
      printf '%s' "$text" > "$H/$file"
      assert_no_build "$H/$file"
    done
  done
  home_new source-folder
  mkdir "$ACCOUNT/settings.json"
  assert_no_build "$ACCOUNT/settings.json"
  home_new source-plugin
  mkdir -p "$ACCOUNT/skills/kit/.claude-plugin"
  printf '{' > "$ACCOUNT/skills/kit/.claude-plugin/plugin.json"
  assert_no_build "$ACCOUNT/skills/kit/.claude-plugin/plugin.json"
  assert_absent "$H/fake/calls" "the runtime was asked after a damaged source"
  pass "a damaged source of the user refuses the start before the runtime is asked"
}

session_has_rule() {
  [ "$(jq --arg rule "$1" '[.permissions.deny[] | select(. == $rule)] | length' "$SESSION/settings.json")" = 1 ] \
    || fail "the session does not have the deny rule $1: $(setting .permissions.deny)"
}

test_the_session_has_each_deny_rule_of_the_user() {
  home_new user-rules
  printf '%s\n' '{"permissions":{"deny":["Bash(deploy-example *)","Read(/kept-example/**)","Edit(//srv/example/**)",
    "Read(~/example/**)","Read(./example/**)","Bash(/usr/bin/example *)"]}}' > "$ACCOUNT/settings.json"
  printf '%s\n' '{"permissions":{"deny":["Write(/local-example/**)","Bash(deploy-example *)"]}}' \
    > "$PROJECT/.claude/settings.local.json"
  assert_built
  local rule account copy
  account=$ACCOUNT
  copy=$(cd "$COPY" && pwd -P)
  for rule in "Bash(deploy-example *)" "Read(/$account/kept-example/**)" "Edit(//srv/example/**)" \
    "Read(~/example/**)" "Read(./example/**)" "Bash(/usr/bin/example *)" "Write(/$copy/local-example/**)"; do
    session_has_rule "$rule"
  done
  home_set '.claude = {permissions: {deny: ["Bash(deploy-example *)"]}}'
  assert_built
  session_has_rule "Bash(deploy-example *)"
  pass "the session has each deny rule of the user, with the same target"
}

test_the_session_has_each_ask_rule_of_the_user() {
  home_new ask-rules
  printf '%s\n' '{"permissions":{"ask":["Bash(publish-example *)","Read(/asked-example/**)"]}}' > "$ACCOUNT/settings.json"
  printf '%s\n' '{"permissions":{"ask":["Edit(/local-asked/**)","Bash(publish-example *)"]}}' \
    > "$PROJECT/.claude/settings.local.json"
  assert_built
  local copy
  copy=$(cd "$COPY" && pwd -P)
  [ "$(setting '.permissions.ask')" = "$(jq -cn --arg a "Read(/$ACCOUNT/asked-example/**)" --arg c "Edit(/$copy/local-asked/**)" \
    '["Bash(publish-example *)", $a, $c] | unique')" ] || fail "the session ask rules: $(setting .permissions)"
  [ "$(setting '[.permissions.deny[] | select(test("publish|asked"))]')" = '[]' ] || fail "an ask rule became a deny rule"
  printf '{"permissions":{"ask":"all"}}\n' > "$ACCOUNT/settings.json"
  assert_no_build "$ACCOUNT/settings.json"
  pass "the session has each ask rule of the user"
}

session_guards() {
  jq -r '[.hooks.PreToolUse[]?.hooks[].command] | join("\n")' "$SESSION/settings.json"
}

test_a_hook_of_the_user_before_a_tool_stays() {
  home_new guards
  printf '%s\n' '{"hooks":{"PreToolUse":[
    {"matcher":"Write","hooks":[{"type":"command","command":"bash /opt/example/scan-example.sh"}]},
    {"matcher":"Bash","hooks":[{"type":"command","command":"KEY=not-a-name guard-example --token not-a-name"}]}]},
    "enabledPlugins":{"guard@example":true}}' > "$ACCOUNT/settings.json"
  printf '%s\n' '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"python3 local-example.py"}]}]}}' \
    > "$PROJECT/.claude/settings.local.json"
  mkdir -p "$H/plugin/hooks"
  cp "$ROOT/tests/fixtures/fm-plug-example.sh" "$H/plugin/hooks/plug-example.sh"
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Write","hooks":[{"type":"command","command":"sh ${CLAUDE_PLUGIN_ROOT}/hooks/plug-example.sh"}]}]}}' \
    > "$H/plugin/hooks/hooks.json"
  jq -n --arg dir "$H/plugin" '[{id: "guard@example", version: "1", enabled: true, installPath: $dir}]' > "$H/fake/plugins.json"
  home_set '.dropped = {plugins: ["guard@example"]}'
  assert_built
  local name
  for name in scan-example.sh guard-example local-example.py plug-example.sh; do
    assert_contains "$(session_guards)" "$name" "a hook of the user is absent from the session"
  done
  assert_grep "guard-example, guard@example:plug-example, local-example, scan-example" "$H/home/state/t1.status" \
    "the start does not print the names of the hooks"
  [ "$(jq -r '.PreToolUse | length' "$SESSION/kept-hooks.json")" = 4 ] \
    || fail "the session folder does not list the kept hooks without the start hooks: $(cat "$SESSION/kept-hooks.json")"
  home_set '.dropped.preToolUse = ["scan-example", "guard@example:plug-example"]'
  assert_built
  assert_not_contains "$(session_guards)" scan-example.sh "a hook removed by name is in the session"
  assert_not_contains "$(session_guards)" plug-example.sh "a plugin hook removed by name is in the session"
  assert_contains "$(session_guards)" guard-example "a removal by name removed another hook"
  assert_contains "$OUTPUT" "without these hooks of the user: guard@example:plug-example, scan-example" \
    "the start does not print the removed names"
  assert_not_contains "$(cat "$H/home/state/t1.status")" not-a-name "a name shows an argument of a command"
  pass "a hook of the user before a tool stays, and only its name removes it"
}

test_a_removed_name_selects_one_hook() {
  home_new one-hook
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Write","hooks":[{"type":"command","command":"bash /opt/first/run-example.sh"}]}]}}' \
    > "$ACCOUNT/settings.json"
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Write","hooks":[{"type":"command","command":"bash /opt/second/run-example.sh"}]}]}}' \
    > "$PROJECT/.claude/settings.local.json"
  home_set '.dropped.preToolUse = ["run-example"]'
  assert_no_build '"run-example" fits more than one hook: local:PreToolUse[0][0], user:PreToolUse[0][0]'
  assert_contains "$OUTPUT" "Use the place of one hook" "the refusal does not say how to name one hook"
  home_set '.dropped.preToolUse = ["user:PreToolUse[0][0]", "no-such-hook"]'
  assert_built
  assert_not_contains "$(session_guards)" /opt/first/ "the hook at the named place is in the session"
  assert_contains "$(session_guards)" /opt/second/ "a removal by place removed another hook"
  assert_contains "$OUTPUT" "without these hooks of the user: user:PreToolUse[0][0] (run-example)" \
    "the start does not print the removed hook"
  assert_contains "$OUTPUT" "no hook of the user has these names of dropped.preToolUse: no-such-hook" \
    "the start does not name a removal that fits no hook"
  pass "a removed name selects exactly one hook"
}

test_a_hook_name_is_not_the_text_of_a_command() {
  home_new hook-names
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Write","hooks":[
    {"type":"command","command":"AUTH=\"Kind invented-value-77\" guard-one x"},
    {"type":"command","command":"guard-two --file /path/secretclient.sh"},
    {"type":"command","command":"command -v secretword && secretword"},
    {"type":"command","command":"KEY=a/secretword;guard-three"},
    {"type":"http","url":"https://hooks.example.invalid/secretword"}]}]}}' > "$ACCOUNT/settings.json"
  assert_built
  local said
  said="$OUTPUT $(cat "$H/home/state/t1.status")"
  assert_contains "$said" "guard-two" "the program of a command does not name its hook"
  assert_contains "$said" "user:PreToolUse[0][0]" "a hook without a clear program has no place name"
  assert_contains "$said" "user:PreToolUse[0][4]" "an HTTP hook has no place name"
  for said in invented-value-77 secretclient secretword; do
    assert_not_contains "$OUTPUT $(cat "$H/home/state/t1.status")" "$said" "a name shows text of a command"
  done
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"A=\\"x y-invented\\" notify"}]}]}}\n' > "$ACCOUNT/settings.json"
  assert_no_build '{"type":"command"}'
  assert_not_contains "$OUTPUT" invented "a refusal shows text of a command"
  pass "a hook name is never the text of a command"
}

test_an_env_block_of_the_user_needs_each_key_by_name() {
  home_new env-block
  printf '%s\n' '{"env":{"GUARD_ON":"value-one-77","OTHER_KEY":"value-two-77"}}' > "$ACCOUNT/settings.json"
  printf '%s\n' '{"env":{"LOCAL_KEY":"value-three-77"}}' > "$PROJECT/.claude/settings.local.json"
  assert_no_build "has no decision for 3 entries of the user settings"
  local key
  for key in GUARD_ON OTHER_KEY LOCAL_KEY; do
    assert_contains "$OUTPUT" "env key \"$key\"" "the refusal does not name a key"
  done
  assert_not_contains "$OUTPUT" "value-" "the refusal shows a value"
  home_set '.dropped.env = ["GUARD_ON", "OTHER_KEY"]'
  assert_no_build "env key \"LOCAL_KEY\""
  home_set '.dropped.env = ["GUARD_ON", "OTHER_KEY", "LOCAL_KEY"]'
  assert_built
  assert_no_grep "value-" "$SESSION/settings.json" "the session has a value of the env block"
  printf '{"env":"text"}\n' > "$ACCOUNT/settings.json"
  assert_no_build "$ACCOUNT/settings.json"
  pass "an env block of the user needs each key by name"
}

test_user_settings_that_cannot_be_read_refuse_the_start() {
  home_new unreadable
  assert_built
  printf '{"permissions":{"deny":["Bash(deploy-example *)"]}}\n' > "$ACCOUNT/settings.json"
  if [ "$(id -u)" != 0 ]; then
    chmod 000 "$ACCOUNT/settings.json"
    assert_no_build "$ACCOUNT/settings.json"
    chmod 600 "$ACCOUNT/settings.json"
    chmod 000 "$ACCOUNT"
    assert_no_build "$ACCOUNT/settings.json"
    chmod 700 "$ACCOUNT"
  fi
  printf '{"enabledPlugins":{"guard@example":true}}\n' > "$ACCOUNT/settings.json"
  mkdir -p "$H/plugin/hooks"
  printf '{' > "$H/plugin/hooks/hooks.json"
  jq -n --arg dir "$H/plugin" '[{id: "guard@example", version: "1", enabled: true, installPath: $dir}]' > "$H/fake/plugins.json"
  home_set '.dropped = {plugins: ["guard@example"]}'
  assert_no_build "cannot read the hooks of the plugin guard@example"
  printf '{"hooks":{"PreToolUse":"text"}}\n' > "$H/plugin/hooks/hooks.json"
  assert_no_build "cannot read the hooks of the plugin guard@example"
  : > "$H/plugin/hooks/hooks.json"
  assert_no_build "cannot read the hooks of the plugin guard@example"
  rm "$H/plugin/hooks/hooks.json"
  ln -s "$H/plugin/absent.json" "$H/plugin/hooks/hooks.json"
  assert_no_build "cannot read the hooks of the plugin guard@example"
  pass "user settings or plugin hooks that cannot be read refuse the start"
}

test_a_hook_of_the_user_needs_a_decision() {
  home_new decisions
  printf '%s\n' '{"hooks":{"Stop":[{"matcher":"*","hooks":[{"url":"http://localhost:9/s","type":"http"}]}]}}' \
    > "$ACCOUNT/settings.json"
  local unit='{"hooks":[{"type":"http","url":"http://localhost:9/s"}],"matcher":"*"}'
  assert_no_build "has no decision for 1 entry of the user settings"
  assert_contains "$OUTPUT" 'Stop hook  {"matcher":"*","type":"http","url":"http://localhost:9"}' "the entry of the user"
  assert_contains "$OUTPUT" "include in claude.hooks.Stop, or drop in dropped.hooks.Stop" "the two choices"
  assert_contains "$OUTPUT" "start it with --worker-type none" "the step for a first start"
  assert_no_build "relaunch --worker-type none" back-end --relaunch
  assert_absent "$H/fake/calls" "the runtime was asked without a decision"
  cp "$H/home/config/worker-types.json" "$H/base.json"
  home_set --argjson unit "$unit" '.claude = {hooks: {Stop: [$unit]}, permissions: {deny: ["Bash(rm *)"]}}'
  assert_built
  [ "$(setting '[.hooks.Stop[].hooks[0].type]')" = '["command","http"]' ] || fail "the included hook is absent"
  session_has_rule "Bash(rm *)"
  cp "$H/base.json" "$H/home/config/worker-types.json"
  home_set --argjson unit "$unit" '.dropped = {hooks: {Stop: [$unit]}}'
  assert_built
  [ "$(setting '[.hooks.Stop[].hooks[0].type]')" = '["command"]' ] || fail "a dropped hook is in the session"
  home_set '.dropped.hooks.Stop[0].matcher = "Bash"'
  assert_no_build "has no decision for 1 entry of the user settings"
  pass "a hook of the user for another event needs a decision of the home"
}

test_rules_gives_the_rules_to_a_runtime_without_limits() {
  home_new textrules
  OUTPUT=$(worker_type rules back-end t1) || fail "rules was refused: $OUTPUT"
  assert_contains "$OUTPUT" "### Global rules" "the global rules"
  assert_contains "$OUTPUT" "### Worker type: back-end" "the type instructions"
  assert_contains "$OUTPUT" "Rule of this home." "the home rules"
  assert_contains "$OUTPUT" "engineering-standard" "the missing skill"
  assert_contains "$OUTPUT" "This worker runtime has no limit" "the statement about the limits"
  assert_not_contains "$OUTPUT" "The file tools refuse a write" "a limit that does not exist"
  assert_not_contains "$OUTPUT" "The skills of this project are off" "a skill list that does not exist"
  assert_absent "$H/fake/calls" "rules started the runtime"
  assert_absent "$SESSION" "rules made a session folder"
  assert_contains "$(cat "$H/home/state/t1.status")" \
    "type back-end@v1 starts without these external skills: engineering-standard" "the report"
  pass "a runtime without limits gets the rules of the type"
}

test_rules_refuses_what_build_refuses() {
  home_new textrefused
  OUTPUT=$(worker_type rules reviewer t1) && fail "a type that must not write the copy got rules"
  assert_contains "$OUTPUT" "the type reviewer must not write the copy" "the reviewer"
  cp "$H/home/config/worker-types.json" "$H/base.json"
  home_set --arg dir "$H/absent" '.skills.ponytail = $dir'
  OUTPUT=$(worker_type rules back-end t1) && fail "a folder without SKILL.md passed"
  assert_contains "$OUTPUT" "names a folder without SKILL.md" "the skill folder"
  cp "$H/base.json" "$H/home/config/worker-types.json"
  home_set --arg file "$H/absent.md" '.rules = [$file]'
  OUTPUT=$(worker_type rules back-end t1) && fail "an absent rule file passed"
  assert_contains "$OUTPUT" "a rule file is absent" "the rule file"
  mv "$H/home/config/worker-types.json" "$H/away.json"
  OUTPUT=$(worker_type rules back-end t1) && fail "rules passed without the home file"
  assert_contains "$OUTPUT" "config/worker-types.json is absent" "the home file"
  assert_absent "$H/home/state/t1.status" "a refusal wrote a status line"
  pass "rules refuses what build refuses"
}

task_contract() {
  mkdir -p "$H/home/data/t1"
  jq -n --arg type "$1" '{type: $type}' > "$H/home/data/t1/contract.json"
}

assert_selected() {
  local expected=$1
  shift
  OUTPUT=$(worker_type select t1 "$@") || fail "select ${*:-without an option} was refused: $OUTPUT"
  [ "$OUTPUT" = "$expected" ] || fail "select ${*:-without an option} gave '$OUTPUT', want '$expected'"
}

assert_no_selection() {
  local expected=$1
  shift
  OUTPUT=$(worker_type select t1 "$@") && fail "select ${*:-without an option} passed, want: $expected"
  assert_contains "$OUTPUT" "$expected" "refusal of select ${*:-without an option}"
}

test_a_build_with_the_system_limit_says_what_a_person_sees() {
  home_new limited
  assert_built
  assert_not_contains "$(cat "$SESSION/rules.md")" "renew" "a session without the limit has no login note"
  assert_contains "$(setting .hooks.PreToolUse)" "$SESSION/gate" "the gate state without the limit"
  home_set '.systemLimit = {write: []}'
  assert_built
  assert_contains "$(cat "$SESSION/rules.md")" "cannot renew its login" "the worker rules state the limit"
  assert_contains "$(cat "$SESSION/rules.md")" "a relaunch renews" "the worker rules state what to do"
  assert_grep "cannot renew its login, so relaunch the task after a login error" "$H/home/state/t1.status" \
    "the lead gets the limit and the action"
  assert_contains "$(setting .hooks.PreToolUse)" "/tmp/fm-t1/skill-gate" "the gate state is where the session can write"
  assert_not_contains "$(setting .hooks.PreToolUse)" "$SESSION/gate" "the gate state is not in the session folder"
  pass "a build with the system limit states the login limit and moves the gate state"
}

test_limit_gives_the_system_limit_of_a_type() {
  home_new limit
  OUTPUT=$(worker_type limit back-end) || fail "limit was refused: $OUTPUT"
  [ -z "$OUTPUT" ] || fail "a home without the field has no system limit: $OUTPUT"
  home_set '.systemLimit = {write: ["/srv/build"]}'
  OUTPUT=$(worker_type limit back-end) || fail "limit was refused: $OUTPUT"
  [ "$OUTPUT" = $'copy=write\nwrite=/srv/build' ] || fail "the limit of a type that writes the copy: $OUTPUT"
  OUTPUT=$(worker_type limit reviewer --relaunch) || fail "limit was refused on a relaunch: $OUTPUT"
  [ "$OUTPUT" = $'copy=read\nwrite=/srv/build' ] || fail "the limit of a type that does not write the copy: $OUTPUT"
  pass "the system limit of a type is off unless the home has the field"
}

test_select_gives_the_type_of_a_task() {
  home_new select
  mkdir -p "$H/home/state"
  assert_selected ''
  assert_selected back-end@v1 back-end
  assert_selected '' none
  assert_absent "$H/home/state/t1.status" "a status line without a lost type"
  assert_no_selection "unknown type: nothing" nothing
  local reviewer
  reviewer="reviewer@v$(jq -r .version "$TYPES/reviewer/type.json")"
  printf 'worker_type=reviewer@v1\n' > "$H/home/state/t1.meta"
  assert_selected "$reviewer"
  assert_selected back-end@v1 back-end
  task_contract worker@v1
  assert_selected "$reviewer"
  printf '{}\n' > "$H/home/data/t1/contract.json"
  assert_selected "$reviewer"
  task_contract researcher@v1
  assert_no_selection "the type researcher, which has no type folder"
  assert_no_selection "the contract of this task has the type researcher" back-end
  task_contract worker@v2
  assert_no_selection "the type worker, which has no type folder"
  task_contract @v1
  assert_no_selection "the type @v1, which has no type folder"
  task_contract back-end@v1
  assert_selected back-end@v1
  assert_selected back-end@v1 back-end
  assert_selected '' none
  assert_contains "$(cat "$H/home/state/t1.status")" \
    "starts without its worker type back-end, because of --worker-type none" "the report of the step back"
  assert_no_selection "the contract of this task has the type back-end" reviewer
  printf '{' > "$H/home/data/t1/contract.json"
  assert_no_selection "cannot read the contract of this task"
  task_contract back-end@v1
  mv "$H/home/config/worker-types.json" "$H/away.json"
  assert_no_selection "this home does not use worker types" back-end
  : > "$H/home/state/t1.status"
  assert_selected ''
  assert_contains "$(cat "$H/home/state/t1.status")" "starts without its worker type reviewer" "the report of the lost type"
  pass "the option, the contract, the record, and the home give the type of a task"
}

assert_checked() {
  OUTPUT=$(worker_type check "$1" t1 "$COPY" "$2") || fail "check $1 for $2 was refused: $OUTPUT"
}

assert_no_check() {
  local expected=$3
  OUTPUT=$(worker_type check "$1" t1 "$COPY" "$2") && fail "check $1 for $2 passed, want: $expected"
  assert_contains "$OUTPUT" "$expected" "refusal of check $1 for $2"
}

test_check_examines_and_leaves_nothing() {
  home_new examine
  mkdir -p "$H/home/state"
  assert_checked back-end claude
  assert_present "$H/fake/calls" "check did not ask the runtime"
  assert_absent "$SESSION" "check made a session folder"
  assert_absent "$H/home/state/t1.status" "check wrote a status line"
  assert_built
  : > "$H/home/state/t1.status"
  local before
  before=$(cat "$SESSION/settings.json" "$SESSION/rules.md")
  assert_checked back-end claude
  [ "$(cat "$SESSION/settings.json" "$SESSION/rules.md")" = "$before" ] || fail "check changed the session folder of the task"
  rm "$H/fake/calls"
  assert_checked back-end codex
  assert_no_check reviewer codex "must not write the copy"
  assert_absent "$H/fake/calls" "a different runtime asked Claude Code"
  printf 'tenant=personal\n' > "$H/home/state/t1.meta"
  assert_no_check back-end claude "cannot be used with a tenant"
  rm "$H/home/state/t1.meta"
  mkdir -p "$H/home/data/t1"
  printf 'Skill gate: first=ponytail\n' > "$H/home/data/t1/brief.md"
  assert_no_check back-end claude "'Skill gate:' line"
  rm "$H/home/data/t1/brief.md"
  : > "$H/fake/silent"
  assert_no_check back-end claude "did not answer with its lists"
  pass "check refuses what a start refuses, and leaves nothing"
}

test_a_refusal_prints_no_secret_of_the_user() {
  home_new secrets
  local token="sk-$RANDOM$RANDOM" at
  at=$(printf '\100')
  jq -n --arg t "$token" --arg at "$at" '"https://user:\($t)" as $login | {
    hooks: {Stop: [{matcher: "*", hooks: [
      {type: "http", url: "\($login)\($at)hooks.example.invalid:8443/p/\($t)?key=\($t)", headers: {Authorization: "Bearer \($t)"}},
      {type: "http", url: "\($login)/broken\($at)hooks.example.invalid/p"},
      {type: "command", command: "notify --token \($t)"},
      {type: "command", command: "KEY=\($t) notify"},
      {type: "command", command: "notify;KEY=\($t)"}
    ]}]},
    permissions: {deny: ["Bash(curl -H \($t) *)", "Bash(KEY=\($t) curl)"]},
    enabledPlugins: {"guard@example": true}
  }' > "$ACCOUNT/settings.json"
  mkdir -p "$H/plugin/hooks"
  jq -n --arg t "$token" '{hooks: {PostToolUse: [{matcher: "Write", hooks: [{type: "command", command: "scan --key \($t)"}]}]}}' \
    > "$H/plugin/hooks/hooks.json"
  jq -n --arg dir "$H/plugin" '[{id: "guard@example", version: "1", enabled: true, installPath: $dir}]' > "$H/fake/plugins.json"
  assert_no_build "has no decision for 6 entries of the user settings"
  assert_not_contains "$OUTPUT" "$token" "a secret in the refusal for a missing decision"
  assert_contains "$OUTPUT" '{"matcher":"*","type":"http","headers":["Authorization"],"url":"https://hooks.example.invalid:8443"}' "the HTTP hook"
  assert_contains "$OUTPUT" '{"matcher":"*","type":"http","url":"https://..."}' "an address that cannot be read"
  assert_contains "$OUTPUT" '{"matcher":"*","type":"command","command":"notify"}' "the command hook"
  assert_contains "$OUTPUT" '{"matcher":"Write","type":"command","command":"scan"}' "the hook of the plugin"
  home_set --arg t "$token" '.claude = {pluginHooks: {"guard@example": {PreToolUse: [{matcher: "Write", hooks:
    [{type: "command", command: "${CLAUDE_PLUGIN_ROOT}/hooks/absent.sh --key \($t)"}]}]}}} | .dropped = {plugins: ["guard@example"]}'
  printf '{"enabledPlugins":{"guard@example":true}}\n' > "$ACCOUNT/settings.json"
  assert_no_build "hooks/absent.sh is absent"
  assert_not_contains "$OUTPUT" "$token" "a secret in the refusal for a kept hook"
  pass "a refusal prints no secret of the user"
}

test_a_link_that_leaves_the_skill_folder_is_refused() {
  home_new link-out
  ln -s "$H/rules.md" "$H/skills/ponytail/outside.md"
  assert_no_build "$H/skills/ponytail/outside.md"
  assert_absent "$SESSION" "a refused start wrote a session folder"
  home_new link-folder
  mkdir -p "$H/skills/ponytail/sub" "$H/skills/ponytail-more"
  ln -s ../../ponytail-more "$H/skills/ponytail/sub/more"
  assert_no_build "$H/skills/ponytail/sub/more"
  pass "a link whose target is outside the skill folder refuses the start"
}

test_the_settings_of_the_session_are_private() {
  home_new private
  local token="sk-$RANDOM$RANDOM" real
  real=$(command -v jq)
  guard_plugin 1.0.0 with-file
  printf '{"enabledPlugins":{"guard@example":true}}\n' > "$ACCOUNT/settings.json"
  home_set --arg t "$token" '.claude = {
    hooks: {Stop: [{hooks: [{type: "command", command: "notify --token \($t)"}]}]},
    pluginHooks: {"guard@example": {PreToolUse: [{matcher: "Write", hooks:
      [{type: "command", command: "${CLAUDE_PLUGIN_ROOT}/hooks/scan.sh --key \($t)"}]}]}}
  } | .dropped = {plugins: ["guard@example"]}'
  printf 'printf "%%s\\n" "$@" >> "%s"\nexec "%s" "$@"\n' "$H/fake/jq-args" "$real" > "$H/bin/jq"
  chmod +x "$H/bin/jq"
  (umask 022 && build > "$H/fake/output") || fail "build was refused: $(cat "$H/fake/output")"
  assert_grep "$token" "$SESSION/settings.json" "the hooks of the home are absent"
  assert_no_grep "$token" "$H/fake/jq-args" "a setting is an argument of jq"
  local path
  for path in "$SESSION" "$SESSION/settings.json" "$SESSION/rules.md"; do
    case $(ls -ld "$path") in
      ????------*) ;;
      *) fail "others can read $path: $(ls -ld "$path")" ;;
    esac
  done
  pass "the settings of the session are private and are not an argument"
}

test_a_path_that_cannot_be_used_refuses_the_start() {
  home_new paths
  printf '{"enabledPlugins":{"guard@example":true}}\n' > "$ACCOUNT/settings.json"
  home_set '.claude = {pluginHooks: {"guard@example": {PreToolUse: [{matcher: "Write", hooks:
    [{type: "command", command: "\"${CLAUDE_PLUGIN_ROOT}\"/hooks/scan.sh"}]}]}}} | .dropped = {plugins: ["guard@example"]}'
  local sign
  for sign in '"' "'" '$' '`' "\\" $'\n'; do
    guard_plugin "1${sign}0" with-file
    assert_no_build "a shell cannot use the plugin folder"
  done
  guard_plugin 2.0.0
  mkdir "$H/cache/guard/2.0.0/hooks/scan.sh"
  assert_no_build "hooks/scan.sh is absent in version 2.0.0"
  guard_plugin 3.0.0 with-file
  local real_copy=$COPY end=$'x\ny'
  COPY="$H/$end"
  assert_no_build "a path has a line end"
  COPY=$real_copy
  mkdir "$H/$end"
  ln -s "$ROOT/docs" "$H/$end/docs"
  OUTPUT=$(worker_type_with "FM_ROOT_OVERRIDE=$H/$end") && fail "a code folder with a line end passed"
  assert_contains "$OUTPUT" "a path has a line end" "the code folder"
  for sign in FM_STATE_OVERRIDE FM_DATA_OVERRIDE; do
    OUTPUT=$(worker_type_with "$sign=$H/$end") && fail "$sign with a line end passed"
    assert_contains "$OUTPUT" "a path has a line end" "$sign"
  done
  pass "a path that a shell or a rule cannot use refuses the start"
}

folder_plugin() {
  mkdir -p "$1/.claude-plugin"
  jq -n --arg name "$2" '{name: $name}' > "$1/.claude-plugin/plugin.json"
}

test_a_plugin_of_the_user_needs_a_decision() {
  home_new plugins
  printf '{"enabledPlugins":{"guard@example":true,"off@example":false,"muted@skills-dir":false}}\n' > "$ACCOUNT/settings.json"
  printf '{"enabledPlugins":{"notes@example":true}}\n' > "$PROJECT/.claude/settings.local.json"
  folder_plugin "$ACCOUNT/skills/dir" status
  folder_plugin "$ACCOUNT/skills/muted" muted
  folder_plugin "$ACCOUNT/plugins/synced/one" shared
  mkdir -p "$ACCOUNT/plugins/synced/bare"
  assert_no_build "has no decision for 4 entries of the user settings"
  assert_not_contains "$OUTPUT" "bare@synced" "a folder without a manifest is not a plugin"
  local name
  for name in guard@example notes@example status@skills-dir shared@synced; do
    assert_contains "$OUTPUT" "drop, in dropped.plugins:  \"$name\"" "the line for $name"
  done
  home_set '.dropped = {plugins: ["guard@example", "notes@example", "status@skills-dir", "shared@synced"]}'
  assert_built
  local manifest="$ACCOUNT/plugins/synced/bare/.claude-plugin/plugin.json"
  mkdir "${manifest%/*}"
  printf '{' > "$manifest"
  assert_no_build "cannot read the plugin manifest $manifest"
  rm "$manifest"
  ln -s absent.json "$manifest"
  assert_no_build "cannot read the plugin manifest $manifest"
  pass "each plugin of the user that is on needs a decision"
}

guard_plugin() {
  local dir="$H/cache/guard/$1"
  mkdir -p "$dir/hooks"
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Write","hooks":[{"type":"command","command":"\"${CLAUDE_PLUGIN_ROOT}\"/hooks/scan.sh"}]}],
    "PostToolUse":[{"matcher":"Write","hooks":[{"type":"command","command":"\"${CLAUDE_PLUGIN_ROOT}\"/hooks/log.sh"}]}]}}' \
    > "$dir/hooks/hooks.json"
  [ -z "${2:-}" ] || printf 'true\n' > "$dir/hooks/scan.sh"
  jq -n --arg dir "$dir" --arg version "$1" \
    '[{id: "guard@example", version: $version, enabled: true, installPath: $dir}]' > "$H/fake/plugins.json"
}

test_a_kept_hook_of_a_plugin_follows_an_update() {
  home_new kept
  printf '{"enabledPlugins":{"guard@example":true}}\n' > "$ACCOUNT/settings.json"
  guard_plugin 1.0.0 with-file
  local unit='{"hooks":[{"command":"\"${CLAUDE_PLUGIN_ROOT}\"/hooks/scan.sh","type":"command"}],"matcher":"Write"}'
  assert_no_build 'drop, in dropped.plugins:  "guard@example"'
  assert_contains "$OUTPUT" "add it also in claude.pluginHooks[\"guard@example\"].PostToolUse, with the complete entry of its hook file:  {\"matcher\":\"Write\",\"type\":\"command\",\"command\":\"log\"}" \
    "the line that keeps the hook"
  assert_not_contains "$OUTPUT" "].PreToolUse:" "a hook before a tool needs no decision"
  home_set '.dropped = {plugins: ["guard@example"]}'
  assert_built
  assert_contains "$(setting .hooks.PreToolUse)" "$H/cache/guard/1.0.0" "a hook of a plugin before a tool stays"
  home_set --argjson unit "$unit" '.claude = {pluginHooks: {"guard@example": {PreToolUse: [$unit]}}}'
  assert_built
  [ "$(setting '[.hooks.PreToolUse[].hooks[] | select(.command | contains("/hooks/scan.sh"))] | length')" = 1 ] \
    || fail "a hook that the home also keeps runs two times"
  local command
  command=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SESSION/settings.json")
  [ "$command" = "export CLAUDE_PLUGIN_ROOT='$H/cache/guard/1.0.0'; \"$H/cache/guard/1.0.0\"/hooks/scan.sh" ] \
    || fail "the kept hook: $command"
  guard_plugin 2.0.0 with-file
  assert_built
  assert_contains "$(setting .hooks.PreToolUse)" "$H/cache/guard/2.0.0" "the folder after an update"
  assert_not_contains "$(setting .hooks.PreToolUse)" "$H/cache/guard/1.0.0" "the old folder stays"
  guard_plugin 3.0.0
  assert_no_build "the hook PreToolUse of guard@example cannot run: hooks/scan.sh is absent in version 3.0.0"
  assert_contains "$OUTPUT" '{"matcher":"Write","type":"command","command":"scan"}' "the entry to change"
  printf '[]\n' > "$H/fake/plugins.json"
  assert_no_build "the plugin is absent or off"
  guard_plugin 4.0.0 with-file
  jq '.[0].enabled = false' "$H/fake/plugins.json" > "$H/changed.json" && cp "$H/changed.json" "$H/fake/plugins.json"
  assert_no_build "the plugin is absent or off"
  home_set '.claude.pluginHooks["guard@example"].PreToolUse[0].hooks[0] = {type: "command", command: "${CLAUDE_PLUGIN_ROOT}/hooks/scan.sh", args: ["-q"]}'
  guard_plugin 5.0.0 with-file
  assert_built
  [ "$(setting '.hooks.PreToolUse[0].hooks[0] | [.command, .args]')" \
    = "[\"env\",[\"CLAUDE_PLUGIN_ROOT=$H/cache/guard/5.0.0\",\"$H/cache/guard/5.0.0/hooks/scan.sh\",\"-q\"]]" ] \
    || fail "a hook with arguments: $(setting .hooks.PreToolUse)"
  pass "a kept hook of a plugin runs from the present folder, and the start is refused when it cannot run"
}

test_a_start_that_cannot_use_a_type_is_refused() {
  home_new refused
  assert_no_build "unknown type" ../back-end
  assert_no_build "unknown type" absent
  OUTPUT=$(worker_type build back-end ../t1 "$COPY" "$H/start-hooks.json") && fail "an incorrect task id passed"
  printf '{}\n' > "$H/start-hooks.json"
  assert_no_build "start-hooks.json"
  home_new refused-home
  home_set '.claude = {permissions: {allow: ["Bash"]}}'
  assert_no_build "is not a field"
  home_new refused-absent
  mv "$H/home/config/worker-types.json" "$H/away.json"
  assert_no_build "config/worker-types.json is absent"
  assert_absent "$H/fake/calls" "the runtime was asked for a refused start"
  assert_absent "$SESSION" "a refused start wrote a session folder"
  pass "an incorrect type, task, hook file, or home file refuses the start"
}

test_commit_check_without_a_section_is_reported() {
  home_new commits
  printf 'project other\ntimeout 60\nrun true\n' > "$H/home/config/commit-check"
  local code=0
  "$ROOT/bin/fm-commit-check.sh" applies "$H/home/config" proj || code=$?
  expect_code 1 "$code" "the commit-check file of the test"
  assert_built
  assert_grep "no section for proj" "$H/home/state/t1.status" "no report for the project without a section"
  pass "a project without a commit-check section is reported"
}

test_a_type_prints_as_text() {
  home_new text
  mv "$H/home/config/worker-types.json" "$H/away.json"
  OUTPUT=$(worker_type text back-end) || fail "text was refused: $OUTPUT"
  assert_contains "$OUTPUT" "$(cat "$TYPES/back-end/instructions.md")" "the instructions"
  assert_contains "$OUTPUT" "Model and effort: sonnet, low." "the model line"
  assert_contains "$OUTPUT" '- `ponytail` (external): open first.' "a skill line"
  assert_contains "$OUTPUT" 'Gate value for `bin/fm-brief.sh --skill-gate`: `first=ponytail end=ponytail-review`.' "the gate value"
  OUTPUT=$(worker_type text reviewer) || fail "text was refused: $OUTPUT"
  assert_not_contains "$OUTPUT" "Gate value" "a type without a gate"
  pass "a type prints as text without a home file"
}

fm_test_run \
  test_build_writes_the_session_folder \
  test_a_reviewer_cannot_write_the_copy \
  test_a_missing_skill_gives_the_correct_result \
  test_a_list_that_differs_from_the_type \
  test_damaged_session_settings_are_refused \
  test_a_damaged_source_of_the_user_is_refused \
  test_a_hook_of_the_user_needs_a_decision \
  test_the_session_has_each_deny_rule_of_the_user \
  test_the_session_has_each_ask_rule_of_the_user \
  test_a_hook_of_the_user_before_a_tool_stays \
  test_a_removed_name_selects_one_hook \
  test_a_hook_name_is_not_the_text_of_a_command \
  test_an_env_block_of_the_user_needs_each_key_by_name \
  test_user_settings_that_cannot_be_read_refuse_the_start \
  test_a_refusal_prints_no_secret_of_the_user \
  test_a_link_that_leaves_the_skill_folder_is_refused \
  test_the_settings_of_the_session_are_private \
  test_a_path_that_cannot_be_used_refuses_the_start \
  test_a_plugin_of_the_user_needs_a_decision \
  test_a_kept_hook_of_a_plugin_follows_an_update \
  test_a_start_that_cannot_use_a_type_is_refused \
  test_commit_check_without_a_section_is_reported \
  test_a_type_prints_as_text \
  test_rules_gives_the_rules_to_a_runtime_without_limits \
  test_rules_refuses_what_build_refuses \
  test_a_build_with_the_system_limit_says_what_a_person_sees \
  test_limit_gives_the_system_limit_of_a_type \
  test_select_gives_the_type_of_a_task \
  test_check_examines_and_leaves_nothing \
  test_document_has_each_example \
  test_valid_examples_pass \
  test_invalid_examples_are_refused_for_each_reason \
  test_each_necessary_field \
  test_type_field_forms \
  test_name_must_be_the_folder \
  test_three_skills_at_most_before_the_end \
  test_unknown_field_at_each_level \
  test_home_field_forms \
  test_hook_form \
  test_line_control_and_direction_characters_are_refused \
  test_hook_content_has_no_hidden_character \
  test_plugin_folder_rules \
  test_plugin_with_a_kept_hook_is_dropped \
  test_absent_or_broken_input_is_refused \
  test_type_folders_agree_with_their_old_files \
  test_a_change_of_one_copy_is_found
