#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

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
  assert_change home '.dropped.deny = [1]' "home.dropped.deny: $reason"
  for value in '"a"' '["notes"]' '["a@"]' '["@a"]' '["a b@c"]'; do
    assert_change home "del(.claude.pluginHooks) | .dropped.plugins = $value" \
      'home.dropped.plugins: must be a list of name@source'
  done
  assert_refused "a home that is not an object" 'home: must be an object' \
    check_home "$(variant "$EXAMPLES/valid-home.json" list '[.]')"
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
  for at in '.claude.hooks' '.claude.pluginHooks["guard@example-plugins"]' '.dropped.hooks'; do
    assert_change home "$at.PreToolUse = {}" "home$at.PreToolUse: must be a list"
    assert_change home "$at.PreToolUse = [1]" "home$at.PreToolUse[0]: must be an object"
    assert_change home "$at.PreToolUse = [{}]" "home$at.PreToolUse[0].hooks: is necessary"
    assert_change home "$at.PreToolUse = [{hooks: []}]" "home$at.PreToolUse[0].hooks: needs one or more hooks"
    assert_change home "$at.PreToolUse = [{hooks: [1]}]" "home$at.PreToolUse[0].hooks[0]: must be an object"
    assert_change home "$at.PreToolUse = [{hooks: [{command: \"c\"}]}]" "home$at.PreToolUse[0].hooks[0].type: is necessary"
    assert_change home "$at.PreToolUse = [{matcher: 1, hooks: [{type: \"command\"}]}]" \
      "home$at.PreToolUse[0].matcher: must be one line, without control or direction characters"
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
    'home .dropped.deny[0] a' 'home .dropped.plugins[3] p@s' 'home .claude.hooks.PreToolUse[0].matcher a'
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
  for name in back-end reviewer; do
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

fm_test_run \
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
