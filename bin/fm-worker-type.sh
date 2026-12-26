#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR disable=SC2016
# fm-worker-type.sh - build and check the session folder of a worker type, and
# print a type as text.
#
# Usage:
#   fm-worker-type.sh build <type> <task-id> <copy> <start-hooks.json> [--relaunch]
#   fm-worker-type.sh rules <type> <task-id> [--relaunch]
#   fm-worker-type.sh check <type> <task-id> <copy> <runtime> [--relaunch]
#   fm-worker-type.sh select <task-id> [<type>|none|""] [--relaunch]
#   fm-worker-type.sh text <type>
#
# select prints <type>@v<number>, or nothing for a task without a type. The order
# is the option, the type of data/<task-id>/contract.json, and the task record.
# Only the contract type "worker@v1" and an absent contract type mean no type.
# With config/worker-types.json, each other contract type needs a type folder,
# and it refuses a different option. "none" removes the type and reports that in
# the status file.
#
# check runs each refusal of build, or of rules for a runtime that is not Claude
# Code, and also refuses a tenant and a 'Skill gate:' line. It changes nothing in
# the state folder.
#
# rules prints the rules for a worker runtime that has no limits. It refuses what
# build refuses about the home and the skills, and a type that must not write the
# copy.
#
# build writes state/<task-id>.worker-type/ (plugin/, rules.md, settings.json,
# skills.txt, kept-hooks.json) and prints the start options for Claude Code, one
# on each line. kept-hooks.json holds the hooks before a tool of the home, the
# user, and the plugins. bin/fm-tenant-limit.py reads it.
# <copy> is the Git copy of the worker. <start-hooks.json> is a {"hooks":{...}}
# file with the hooks of the start script. --relaunch selects the last line of a
# refusal for a task that exists. The account folder is CLAUDE_CONFIG_DIR, or
# ~/.claude. A refusal ends with status 1 and keeps a present session folder.
# It prints no complete hook entry, no permission rule, and no text of a hook
# command. It prints only the event, the matcher, the type, the header names, the
# scheme and host of an address, the name of a hook, and the key names of an env
# block.
# The only commands of the runtime are "claude -p /cost", which makes no model
# call, and "claude plugin list --json".
#
# docs/architecture/worker-types.md owns the design. bin/fm-worker-type.jq owns
# the form of type.json and of config/worker-types.json.
set -u
set -o pipefail
unset CDPATH

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
TYPES="$FM_ROOT/docs/fork/worker-types"
HOME_FILE="$CONFIG/worker-types.json"
PLUGIN_NAME=worker-type
MINIMUM_VERSION=2.1.314
ANSWER_SECS=30
RELAUNCH=0
CHECKING=0
SUMMARY_JQ='
  def address:
    (capture("^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*)://(?<authority>[^/?#]*)(?<rest>[\\s\\S]*)$") // null) as $url
    | if $url == null then "..."
      else ($url.authority | sub("^[\\s\\S]*@"; "")) as $host
      | if ($host | test("^([A-Za-z0-9._-]+|\\[[0-9A-Fa-f:.]+\\])(:[0-9]+)?$") | not)
          or (($url.authority | test("^[^@]*:")) and ($url.rest | contains("@")))
        then "\($url.scheme)://..."
        else "\($url.scheme)://\($host)"
        end
      end;
  def shell_word: "(?:\"[^\"`\\\\(]*\"|\u0027[^\u0027]*\u0027|[^\\s\"\u0027`\\\\;&|()<>=])+";
  def base_name: gsub("[\"\u0027]"; "") | split("/") | last // "";
  def script_stem: [capture("^(?<stem>[A-Za-z0-9][A-Za-z0-9_-]*)\\.(sh|bash|py|js|mjs|cjs|ts|rb|pl)$") | .stem][0];
  def program_words:
    if (.args | type) == "array" then {first: .command, second: (.args[0] // "" | tostring)}
    else .command
      | [capture("^\\s*(?:[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:,@%+${}-]*\\s+)*(?<first>\(shell_word))(?:[ \\t]+(?<second>\(shell_word)))?(?=$|[\\s;&|<>])")][0]
    end;
  def file_name:
    if (.command | type) != "string" then null
    else program_words as $words
      | if $words == null then null
        else ($words.first | base_name) as $first
        | if ($words.first | contains("="))
            or ($first | IN("command", "cd", "test", "export", "set", "unset", "if", "for", "while", "until", "case",
              "exec", "env", "eval", "source", "time", "nohup", "nice", "timeout", "sudo", "xargs", "true", "false",
              "type", "which", "read", "trap"))
          then null
          elif $first | test("^(bash|sh|dash|zsh|ksh|python[0-9.]*|node|nodejs|ruby|perl|deno|bun)$")
          then ($words.second // "" | base_name | script_stem) // $first
          else ($first | script_stem) // ([$first | select(test("^[A-Za-z0-9][A-Za-z0-9._-]*$"))][0])
          end
        end
    end;
  def hook_name: if .type == "command" then file_name else null end;
  def summary:
    .hooks[0] as $hook
    | (if (.matcher | type) == "string" then {matcher} else {} end)
      + (if ($hook.type | type) == "string" then {type: $hook.type} else {} end)
      + (if ($hook.headers | type) == "object" then {headers: ($hook.headers | keys)} else {} end)
      + (if ($hook.url | type) == "string" then {url: ($hook.url | address)} else {} end)
      + (($hook | file_name) as $name | if $name then {command: $name} else {} end)
    | tojson;
  def single: . as $group | .hooks[] as $hook | $group | .hooks = [$hook];
  def on_plugins($sources; $folders):
    [$sources[] | .enabledPlugins // {} | to_entries[]] as $set
    | [$set[] | select(.value != false) | .key]
      + [$folders[] | .id as $id
        | select([$set[] | select(.key == $id) | .value] | length == 0 or any(.[]; . != false))
        | $id]
    | unique;
'

. "$SCRIPT_DIR/fm-timeout-lib.sh"
. "$SCRIPT_DIR/fm-exclude-tools-lib.sh"
# shellcheck source=bin/fm-tenant-lib.sh
. "$SCRIPT_DIR/fm-tenant-lib.sh"

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

usage() {
  printf 'usage:\n  fm-worker-type.sh build <type> <task-id> <copy> <start-hooks.json> [--relaunch]\n  fm-worker-type.sh text <type>\n' >&2
  exit 2
}

advice() {
  printf '  The home decides. A worker does not change this file.\n'
  if [ "$RELAUNCH" = 1 ]; then
    printf '  To continue this task without a type: bin/fm-control.sh %s relaunch --worker-type none\n' "$ID"
  else
    printf '  To continue this task without a type: start it with --worker-type none\n'
  fi
}

load_type() {
  local problems
  TYPE=$1
  [[ $TYPE =~ ^[a-z][a-z-]*$ ]] && [ -f "$TYPES/$TYPE/type.json" ] && [ -f "$TYPES/$TYPE/instructions.md" ] \
    || fail "unknown type: $TYPE"
  TYPE_FILE="$TYPES/$TYPE/type.json"
  problems=$(jq -n --arg folder "$TYPE" --slurpfile type "$TYPE_FILE" -f "$SCRIPT_DIR/fm-worker-type.jq" 2>&1) \
    || fail "the type $TYPE is not valid:"$'\n'"$problems"
  GATE=$(jq -r '
    select(any(.hooks[]; . == "skill-gate"))
    | .skills as $skills
    | [("first", "ui", "end") as $open
      | [$skills[] | select(.open == $open) | .name]
      | select(length > 0)
      | "\($open)=\(join(","))"]
    | join(" ")' "$TYPE_FILE") || fail "cannot read the skills of $TYPE"
}

print_text() {
  cat "$TYPES/$TYPE/instructions.md" || fail "cannot read the instructions of $TYPE"
  jq -r '
    {first: "open first", ui: "open before user interface work", end: "open last", any: "open when necessary"} as $when
    | .skills as $skills
    | "\n#### Model, effort, and skills\n\nModel and effort: \(.model), \(.effort).\n",
      ($skills[] | "- `\(.name)` (\(if .from == "home" then "external" else "repository" end)): \($when[.open]).")' \
    "$TYPE_FILE"
  [ -z "$GATE" ] || printf '\nGate value for `bin/fm-brief.sh --skill-gate`: `%s`.\n' "$GATE"
}

source_settings() {
  local folder
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then
    folder=$(dirname "$1")
    while [ ! -e "$folder" ] && [ ! -L "$folder" ]; do folder=$(dirname "$folder"); done
    [ -d "$folder" ] && [ -x "$folder" ] || fail "a source of the user is damaged or not readable: $1"
    echo '{}'
    return 0
  fi
  if [ ! -f "$1" ] || [ ! -r "$1" ] || ! jq -es '
    length == 1 and (.[0]
      | type == "object"
        and (.hooks // {} | type == "object"
          and all(.[]; type == "array" and all(.[]; .hooks | type == "array" and all(.[]; type == "object"))))
        and ([.permissions.deny // [], .permissions.ask // []] | all(.[]; type == "array" and all(.[]; type == "string")))
        and (.enabledPlugins // {} | type == "object")
        and (.env // {} | type == "object"))' "$1" > /dev/null 2>&1; then
    fail "a source of the user is damaged or not readable: $1"
  fi
  cat "$1"
}

folder_plugins() {
  local source folder dir manifest name
  for source in skills-dir synced; do
    folder="$ACCOUNT/skills"
    [ "$source" = skills-dir ] || folder="$ACCOUNT/plugins/synced"
    [ -d "$folder" ] || continue
    [ -r "$folder" ] && [ -x "$folder" ] || fail "a source of the user is not readable: $folder"
    for dir in "$folder"/*/; do
      [ -d "$dir" ] || continue
      [ -x "$dir" ] || fail "a source of the user is not readable: $dir"
      manifest="${dir}.claude-plugin/plugin.json"
      if [ -e "$manifest" ] || [ -L "$manifest" ]; then
        name=$(jq -er '.name | strings' "$manifest" 2> /dev/null) || fail "cannot read the plugin manifest $manifest"
      elif [ "$source" = synced ]; then
        name=$(basename "$dir")
      else
        continue
      fi
      jq -cn --arg id "$name@$source" --arg dir "${dir%/}" '{id: $id, installPath: $dir}'
    done
  done
}

plugin_list() {
  local answer
  answer=$(cd "$COPY" && fm_run_timed "$ANSWER_SECS" claude plugin list --json < /dev/null 2> /dev/null) \
    && printf '%s' "$answer" | jq -ec 'arrays' 2> /dev/null
}

plugin_events() {
  local dir=$1 entry
  {
    if [ -e "$dir/hooks/hooks.json" ] || [ -L "$dir/hooks/hooks.json" ]; then
      { [ -s "$dir/hooks/hooks.json" ] && cat "$dir/hooks/hooks.json"; } || exit 1
    fi
    [ ! -e "$dir/.claude-plugin/plugin.json" ] && [ ! -L "$dir/.claude-plugin/plugin.json" ] \
      || jq -c '.hooks? // empty | if type == "array" then .[] else . end' "$dir/.claude-plugin/plugin.json" \
      | while IFS= read -r entry; do
        case $entry in
          \"*) cat "$dir/$(printf '%s' "$entry" | jq -r .)" || exit 1 ;;
          *) printf '%s\n' "$entry" ;;
        esac
      done
  } 2> /dev/null | jq -c 'if has("hooks") then .hooks else . end
    | if type == "object" and all(.[]; type == "array" and all(.[]; .hooks | type == "array" and all(.[]; type == "object")))
      then . else error("not a list of hooks") end' 2> /dev/null
}

kept_hook_lines() {
  local name=$1 dir lines
  dir=$(printf '%s' "$2" | jq -r --arg id "$name" 'first(.[] | select(.id == $id) | .installPath) // empty')
  [ -n "$dir" ] || return 0
  lines=$(plugin_events "$dir" | jq -r --arg name "$name" "$SUMMARY_JQ"'
    to_entries[] | select(.key != "PreToolUse") | .key as $event | .value[] as $group | $group.hooks[] as $hook
    | "    To keep its hook, add it also in claude.pluginHooks[\($name | tojson)].\($event), with the complete entry of its hook file:  \($group | .hooks = [$hook] | summary)"' \
    2> /dev/null)
  [ -z "$lines" ] || printf '%s\n' "$lines"
}

compare_sources() {
  local missing count noun list name
  SOURCE_USER=$(source_settings "$ACCOUNT/settings.json") || exit 1
  SOURCE_LOCAL=$(source_settings "$MAIN/.claude/settings.local.json") || exit 1
  SOURCE_FOLDERS=$(folder_plugins) || exit 1
  missing=$(jq -cn --slurpfile home "$HOME_FILE" \
    --slurpfile sources <(printf '%s\n' "$SOURCE_USER" "$SOURCE_LOCAL") \
    --slurpfile folders <(printf '%s\n' "$SOURCE_FOLDERS") "$SUMMARY_JQ"'
    def units:
      (.hooks // {}) | to_entries[] | select(.key != "PreToolUse") | .key as $event
      | .value[] | single | {event: $event, unit: .};
    $home[0] as $home
    | {
        hooks: ([$sources[] | units] - [$home.claude // {} | units] - [$home.dropped // {} | units]
          | unique | map({event, line: (.unit | summary)})),
        plugins: (on_plugins($sources; $folders) - ($home.dropped.plugins // [])),
        env: (([$sources[] | .env // {} | keys[]] | unique) - ($home.dropped.env // []))
      }' 2> /dev/null) || fail "cannot compare the sources of the user"
  count=$(printf '%s' "$missing" | jq '[.[] | length] | add')
  [ "$count" != 0 ] || return 0
  noun=entries
  [ "$count" != 1 ] || noun=entry
  {
    printf 'error: config/worker-types.json has no decision for %s %s of the user settings\n' "$count" "$noun"
    printf '%s' "$missing" | jq -r '
      (.hooks[] | "  \(.event) hook  \(.line)\n    include in claude.hooks.\(.event), or drop in dropped.hooks.\(.event)"),
      (.env[] | "  env key \(tojson)\n    the session does not get it; accept that in dropped.env: \(tojson)")'
    list=''
    while IFS= read -r name; do
      [ -n "$list" ] || list=$(printf '%s\n' "$(plugin_list || echo '[]')" "$SOURCE_FOLDERS" \
        | jq -cs '[.[] | if type == "array" then .[] else . end]')
      printf '  plugin %s\n    drop, in dropped.plugins:  "%s"\n' "$name" "$name"
      kept_hook_lines "$name" "$list"
    done < <(printf '%s' "$missing" | jq -r '.plugins[]')
    printf '  This output shows no complete entry. Copy a complete entry from its source file.\n'
    advice
  } >&2
  exit 1
}

refuse_hook() {
  {
    printf 'error: the hook %s of %s cannot run: %s\n' "$2" "$1" "$4"
    printf '  Change this entry of config/worker-types.json, in claude.pluginHooks["%s"].%s:\n    %s\n' "$1" "$2" "$3"
    [ "$2" != PreToolUse ] \
      || printf '  Or remove it in dropped.preToolUse: "%s:%s"\n' "$1" "${5/#-/PreToolUse[<group>][<hook>] of its hook file}"
    advice
  } >&2
  exit 1
}

user_guards() {
  local on list id dir events lines='' guards foreign shared
  USER_RULES=$(jq -n --slurpfile user <(printf '%s\n' "$SOURCE_USER") --slurpfile project <(printf '%s\n' "$SOURCE_LOCAL") \
    --arg account "${ACCOUNT%/}" --arg copy "$COPY" '
    def anchored($root):
      sub("^(?<tool>Read|Edit|Write|MultiEdit|NotebookEdit|Glob|Grep)\\(/(?!/)"; "\(.tool)(/\($root)/");
    def rules($kind):
      [($user[0].permissions[$kind] // [])[] | anchored($account)]
        + [($project[0].permissions[$kind] // [])[] | anchored($copy)]
      | unique;
    {deny: rules("deny"), ask: rules("ask")}') || fail "cannot read the permission rules of the user"
  on=$(jq -rn --slurpfile sources <(printf '%s\n' "$SOURCE_USER" "$SOURCE_LOCAL") \
    --slurpfile folders <(printf '%s\n' "$SOURCE_FOLDERS") "$SUMMARY_JQ"'on_plugins($sources; $folders)[]') \
    || fail "cannot compare the sources of the user"
  PLUGINS='[]'
  if [ -n "$on" ] || jq -e '(.claude.pluginHooks // {}) != {}' "$HOME_FILE" > /dev/null; then
    list=$(plugin_list) || fail "the runtime did not answer to claude plugin list"
    PLUGINS=$(printf '%s\n' "$list" "$SOURCE_FOLDERS" | jq -cs --arg on "$on" '($on | split("\n")) as $on
      | .[0] + (.[1:] | map(select(.id | IN($on[])) | . + {enabled: true}))') || fail "cannot read the plugin list"
  fi
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    dir=$(printf '%s' "$PLUGINS" \
      | jq -r --arg id "$id" 'first(.[] | select(.id == $id and .enabled != false) | .installPath) // empty')
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    if ! { [ -x "$dir" ] && { [ ! -d "$dir/hooks" ] || [ -x "$dir/hooks" ]; } && events=$(plugin_events "$dir"); }; then
      fail "cannot read the hooks of the plugin $id"
    fi
    lines+=$(printf '%s' "$events" | jq -c --arg id "$id" '.PreToolUse // [] | .[] | {id: $id, unit: .}')$'\n'
  done <<< "$on"
  guards=$(printf '%s' "$lines" | jq -cs --slurpfile home "$HOME_FILE" \
    --slurpfile sources <(printf '%s\n' "$SOURCE_USER" "$SOURCE_LOCAL") "$SUMMARY_JQ"'
    def placed($id; $prefix):
      to_entries[] | .key as $group_at | .value as $group | $group.hooks | to_entries[] | .value as $hook
      | {id: $id, unit: ($group | .hooks = [$hook]), at: "\($prefix)PreToolUse[\($group_at)][\(.key)]"};
    $home[0] as $home
    | ($home.dropped.preToolUse // []) as $off
    | ($home.claude.pluginHooks // {}) as $mine
    | [($home.claude.hooks.PreToolUse // [])[] | single] as $named
    | ([$sources[0].hooks.PreToolUse // [] | placed(null; "user:")]
        + [$sources[1].hooks.PreToolUse // [] | placed(null; "local:")]
        + [group_by(.id)[] | .[0].id as $id | [.[].unit] | placed($id; "")])
    | group_by([.id, .unit])
    | map((if .[0].id then "\(.[0].id):" else "" end) as $plugin
        | map($plugin + .at) as $places
        | (.[0].unit.hooks[0] | hook_name) as $file
        | {id: .[0].id, unit: .[0].unit, name: (if $file then $plugin + $file else $places[0] end), places: $places}
        | . + {selectors: ([.name] + .places | unique)})
    | . as $all
    | [$off[] as $selector | {selector: $selector, hits: [$all[] | select(.selectors | index([$selector]))]}] as $asked
    | [$asked[] | .selector as $selector | .hits[]
        | if .name == $selector then .name else "\($selector) (\(.name | split(":") | last))" end] as $removed
    | map(select([.selectors[] | IN($off[])] | any | not)) as $kept
    | {
        shared: [$asked[] | select(.hits | length > 1)
          | "  \(.selector | tojson) fits more than one hook: \([.hits[].places[0]] | sort | join(", "))"],
        user: ([$kept[] | select(.id == null) | .unit] - $named),
        plugins: (reduce ($kept[] | select(.id != null)) as $guard ($mine;
          if [$guard.unit] - [($mine[$guard.id].PreToolUse // [])[] | single] == [] then .
          else .[$guard.id].PreToolUse += [$guard.unit] end)),
        foreign: ([$kept[] | select(.id != null)
          | select(any(.unit | .. | strings;
              test("CLAUDE_PLUGIN_(?!ROOT(?![A-Za-z0-9_]))|\\$\\{user_config\\.|/plugins/+cache(?![A-Za-z0-9_-])")))
          | .name] | unique),
        note: ([
            (([$kept[].name] | unique) | select(. != []) | "runs these hooks of the user before a tool: \(join(", "))"),
            (($removed | unique) | select(. != []) | "starts without these hooks of the user: \(join(", "))"),
            ([$asked[] | select(.hits == []) | .selector] | select(. != [])
              | "no hook of the user has these names of dropped.preToolUse: \(join(", "))")
          ] | join("; "))
      }') || fail "cannot read the hooks of the user"
  shared=$(printf '%s' "$guards" | jq -r '.shared[]')
  if [ -n "$shared" ]; then
    {
      printf 'error: a name in dropped.preToolUse must select one hook. Use the place of one hook instead:\n'
      printf '%s\n' "$shared"
      advice
    } >&2
    exit 1
  fi
  foreign=$(printf '%s' "$guards" | jq -r '.foreign | join(", ")')
  if [ -n "$foreign" ]; then
    {
      printf 'error: these hooks of a plugin cannot run in a session, because they need a plugin variable: %s\n' "$foreign"
      printf '  Remove them by name in dropped.preToolUse.\n'
      advice
    } >&2
    exit 1
  fi
  GUARDS=$(printf '%s' "$guards" | jq -c .user)
  PLUGIN_HOOKS=$(printf '%s' "$guards" | jq -c .plugins)
  GUARD_NOTE=$(printf '%s' "$guards" | jq -r .note)
}

kept_hooks() {
  local names name entry dir version event unit hook file
  KEPT='[]'
  names=$(printf '%s' "$PLUGIN_HOOKS" | jq -r 'keys[]')
  [ -n "$names" ] || return 0
  while IFS= read -r name; do
    entry=$(printf '%s' "$PLUGINS" | jq -c --arg id "$name" 'first(.[] | select(.id == $id and .enabled == true)) // {}')
    dir=$(printf '%s' "$entry" | jq -r '.installPath // empty')
    version=$(printf '%s' "$entry" | jq -r '.version // "unknown"')
    while IFS=$'\t' read -r event unit hook file; do
      [ -n "$dir" ] && [ -d "$dir" ] || refuse_hook "$name" "$event" "$unit" "the plugin is absent or off" "$hook"
      case $dir in
        *[\"\'\$\`\\$'\n']*)
          refuse_hook "$name" "$event" "$unit" "a shell cannot use the plugin folder $(printf '%q' "$dir")" "$hook"
          ;;
      esac
      [ -z "$file" ] || [ -f "$dir/$file" ] \
        || refuse_hook "$name" "$event" "$unit" "$file is absent in version $version" "$hook"
    done < <(printf '%s' "$PLUGIN_HOOKS" | jq -r --arg id "$name" "$SUMMARY_JQ"'
      .[$id] | to_entries[] | .key as $event | .value[] as $group | $group.hooks[] as $hook
      | ($group | .hooks = [$hook] | summary) as $unit
      | [$hook | .. | strings | gsub("[\"\u0027]"; "")
          | scan("\\$\\{?CLAUDE_PLUGIN_ROOT\\}?/([^\\s;&|()<>$`*?]+)") | .[0]] as $files
      | ($files[], if $files == [] then "" else empty end)
      | [$event, $unit, ($hook | hook_name // "-"), .] | join("\t")')
    KEPT=$(printf '%s' "$PLUGIN_HOOKS" | jq -c --arg id "$name" --arg dir "$dir" --slurpfile kept <(printf '%s\n' "$KEPT") '
      def rooted:
        walk(if type == "string"
          then gsub("\\$\\{CLAUDE_PLUGIN_ROOT\\}|\\$CLAUDE_PLUGIN_ROOT(?![A-Za-z0-9_])"; $dir)
          else . end);
      def runnable:
        if .type != "command" then rooted
        elif has("args") then rooted | .args = ["CLAUDE_PLUGIN_ROOT=\($dir)", .command] + .args | .command = "env"
        else rooted | .command = "export CLAUDE_PLUGIN_ROOT=\($dir | @sh); \(.command)"
        end;
      $kept[0] + [.[$id] | map_values(map(.hooks |= map(runnable)))]') \
      || fail "cannot read the hooks of $name"
  done <<< "$names"
}

opens_by_user() {
  ! awk '
    NR == 1 && $0 == "---" { inside = 1; next }
    inside && $0 == "---" { exit }
    inside && /^user-invocable:[[:space:]]*["\047]?false/ { found = 1 }
    END { exit !found }' "$1"
}

link_out_of() {
  local root link
  root=$(cd "$1" && pwd -P) || return 1
  while IFS= read -r -d '' link; do
    case $(perl -MCwd=realpath -e 'print realpath(shift) // ""' "$root/$link") in
      "$root"/*) ;;
      *) printf '%q' "$1/${link#./}"; return 0 ;;
    esac
  done < <(cd "$root" && find . -type l -print0)
  return 1
}

copy_skills() {
  local name from required dir link
  EXPECTED=''
  MISSING=''
  while IFS=$'\t' read -r name from required; do
    if [ "$from" = repo ]; then
      dir="$CODE_ROOT/.agents/skills/$name"
    else
      dir=$(jq -r --arg name "$name" '.skills[$name] // empty' "$HOME_FILE")
      [ -z "$dir" ] || [ -f "$dir/SKILL.md" ] \
        || fail "config/worker-types.json names a folder without SKILL.md, in skills:  \"$name\": \"$dir\""
    fi
    if [ -z "$dir" ] || [ ! -f "$dir/SKILL.md" ]; then
      if [ "$required" = true ]; then
        [ "$from" = home ] || fail "the type $TYPE needs $dir, which is absent"
        fail "the type $TYPE needs the skill $name, which is absent. Add to config/worker-types.json, in skills:  \"$name\": \"/absolute/path/of/the/skill/folder\""
      fi
      MISSING="$MISSING${MISSING:+, }$name"
      continue
    fi
    ! link=$(link_out_of "$dir") \
      || fail "the skill $name has a link to a target outside its folder: $link"
    cp -RL "$dir" "$NEW/plugin/skills/$name" || fail "cannot copy the skill $name from $dir"
    ! opens_by_user "$dir/SKILL.md" || EXPECTED="$EXPECTED$PLUGIN_NAME:$name"$'\n'
  done < <(jq -r '.skills[] | [.name, .from, .required] | @tsv' "$TYPE_FILE")
}

write_rules() {
  local file skill
  cat "$TYPES/shared.md" || return 1
  echo
  cat "$TYPES/$TYPE/instructions.md" || return 1
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    echo
    cat "$file" || return 1
  done < <(jq -r '.rules // [] | .[]' "$HOME_FILE")
  printf '\n### This session\n\n'
  if [ "${1:-}" = session ]; then
    printf -- '- The file tools refuse a write outside your copy and the folders of your task.\n'
    printf -- '- When the work needs a different folder, send `blocked` with the path and the reason.\n'
    printf -- '- Write temporary files in the scratchpad folder of this session.\n'
    [ -z "${LIMIT:-}" ] || printf -- '- A system limit is on, so a shell command cannot write outside these folders either. This session cannot renew its login, so it can stop with a login error, and a relaunch renews the login.\n'
  else
    printf -- '- This worker runtime has no limit of skills, tools, or writes for a type. Obey the rules as text.\n'
  fi
  [ -z "$MISSING" ] \
    || printf -- '- These skills of the type are absent: %s. Work without them, and record each one in your result.\n' "$MISSING"
  if [ -n "$GATE" ]; then
    printf -- '- Open the `first` skills with the Skill tool before your first edit, the `ui` skills before you edit a user interface file, and the `end` skills after your last change: `%s`.\n' "$GATE"
    [ "${1:-}" != session ] || printf -- '- A hook refuses the edit and the end until you do.\n'
  fi
  [ "${1:-}" = session ] || return 0
  printf -- '- The skills of this project are off. When a rule of the project needs one, read its file:\n'
  for skill in "$COPY"/.claude/skills/*/SKILL.md; do
    [ ! -f "$skill" ] || printf '  - %s: %s\n' "$(basename "$(dirname "$skill")")" "$skill"
  done
}

write_settings() {
  local trailers=false
  [ ! -e "$CONFIG/keep-ai-trailers" ] || trailers=true
  SETTINGS=$(jq -n --slurpfile home "$HOME_FILE" --slurpfile start "$START_HOOKS" --slurpfile type "$TYPE_FILE" \
    --slurpfile kept <(printf '%s\n' "$KEPT") --argjson trailers "$trailers" --arg off "$OFF" \
    --slurpfile guards <(printf '%s\n' "$GUARDS") --slurpfile rules <(printf '%s\n' "$USER_RULES") \
    --arg root "$CODE_ROOT" --arg state "$STATE" --arg task "$DATA/$ID" --arg id "$ID" --arg copy "$COPY" '
    def merged: reduce (.[] | to_entries[]) as $entry ({}; .[$entry.key] += $entry.value);
    def closed: "Edit(/\(.))";
    {feedbackDrafts: "off"}
    + (if $trailers then {} else {attribution: {commit: "", pr: "", sessionUrl: false}} end)
    + {
        skipDangerousModePermissionPrompt: true,
        disableAllHooks: false,
        disableBundledSkills: true,
        skillOverrides: ($off | split("\n") | map(select(. != "") | {key: ., value: "off"}) | from_entries),
        autoMemoryEnabled: false,
        hooks: ([$start[0].hooks, ($home[0].claude.hooks // {}),
          (if $guards[0] == [] then {} else {PreToolUse: $guards[0]} end)] + $kept[0] | merged),
        permissions: ((if $rules[0].ask == [] then {} else {ask: $rules[0].ask} end) + {
          blockWritesOutsideWorkingDirectories: true,
          additionalDirectories: ["\($state)/operational-inbox", "\($state)/\($id).inbox", $task, "\($root)/.agents/skills"],
          deny: ((["\($root)/.agents/skills/**", "\($state)/operational-inbox/**",
              "\($task)/brief.md", "\($task)/launch-brief.md", "\($task)/contract.json"]
            + (if any($type[0].limits.write[]; . == "copy") then [] else ["\($copy)/**"] end)
            | map(closed)) + ($home[0].claude.permissions.deny // [])
            + ($rules[0].deny - ($home[0].claude.permissions.deny // [])))
        })
      }') || fail "cannot build the session settings"
  printf '%s\n' "$SETTINGS" > "$NEW/settings.json" || fail "cannot write settings.json"
  jq -n --slurpfile home "$HOME_FILE" --slurpfile guards <(printf '%s\n' "$GUARDS") --slurpfile kept <(printf '%s\n' "$KEPT") \
    '{PreToolUse: [($home[0].claude.hooks // {}), {PreToolUse: $guards[0]}, $kept[0][] | .PreToolUse // [] | .[]]}' \
    > "$NEW/kept-hooks.json" || fail "cannot write kept-hooks.json"
}

ask_runtime() {
  local answer status refusal
  printf '%s\n' "$SETTINGS" | jq '.disableAllHooks = true' > "$NEW/settings.check.json" \
    || fail "cannot write the settings of the check"
  answer=$(cd "$COPY" && fm_run_timed "$ANSWER_SECS" claude -p /cost --output-format stream-json --verbose \
    "${OPTIONS[@]}" --settings "$NEW/settings.check.json" --no-session-persistence < /dev/null 2> /dev/null)
  status=$?
  rm -f "$NEW/settings.check.json"
  [ "$status" != 124 ] || fail "the runtime did not answer in $ANSWER_SECS seconds"
  LISTS=$(printf '%s\n' "$answer" | jq -cRn 'first(inputs | fromjson? | objects
    | select(.type == "system" and .subtype == "init" and (.skills | type) == "array"
      and (.tools | type) == "array" and (.mcp_servers | type) == "array"))' 2> /dev/null)
  [ -n "$LISTS" ] || fail "the runtime did not answer with its lists"
  refusal=$(printf '%s' "$LISTS" | jq -r --arg expected "$EXPECTED" --arg tools "$TOOLS" --arg minimum "$MINIMUM_VERSION" '
    def parts: tostring | split(".") | map(tonumber? // 0);
    ($expected | split("\n") | map(select(. != ""))) as $expected
    | if (.claude_code_version | parts) < ($minimum | parts)
      then "Claude Code \(.claude_code_version) is older than \($minimum), so it has no write limit"
      elif $expected - .skills != [] then "the runtime does not have these selected skills: \($expected - .skills | join(", "))"
      elif .tools - ($tools | split(",")) != []
      then "the runtime has these additional tools: \(.tools - ($tools | split(",")) | join(", "))"
      elif .mcp_servers != []
      then "the runtime has these connectors: \([.mcp_servers[] | .name? // tostring] | join(", "))"
      else empty end') || fail "cannot read the lists of the runtime"
  [ -z "$refusal" ] || fail "$refusal"
  EXTRA=$(printf '%s' "$LISTS" | jq -r --arg expected "$EXPECTED" '.skills - ($expected | split("\n")) | .[]')
}

check_settings() {
  local differences
  differences=$(jq -rn --slurpfile wanted <(printf '%s\n' "$SETTINGS") '
    $wanted[0] as $want | input as $have
    | [($want | keys[]), ($have | keys[])] | unique | map(select($want[.] != $have[.])) | join(", ")' \
    "$NEW/settings.json" 2> /dev/null) || fail "settings.json is damaged"
  [ -z "$differences" ] || fail "settings.json does not agree with the expected value in: $differences"
}

report() {
  printf 'working [at=%s]: type %s@v%s %s\n' "$(date +%s)" "$TYPE" "$(jq -r .version "$TYPE_FILE")" "$1" \
    >> "$STATE/$ID.status" || fail "cannot write the status line"
}

check_home() {
  local problems
  [ -f "$HOME_FILE" ] || fail "config/worker-types.json is absent, so this home does not use worker types"
  problems=$(jq -n --slurpfile home "$HOME_FILE" -f "$SCRIPT_DIR/fm-worker-type.jq" 2>&1) \
    || fail "config/worker-types.json is not valid:"$'\n'"$problems"
}

rules() {
  local text
  check_home
  jq -e 'any(.limits.write[]; . == "copy")' "$TYPE_FILE" > /dev/null \
    || fail "the type $TYPE must not write the copy, and this worker runtime has no write limit"
  NEW=$(mktemp -d) || fail "cannot make a temporary folder"
  trap 'rm -rf "$NEW"' EXIT
  mkdir -p "$NEW/plugin/skills" "$STATE" || fail "cannot make the task folders"
  CODE_ROOT=$(cd "$FM_ROOT" && pwd -P) || exit 1
  copy_skills
  text=$(write_rules) || fail "cannot write the rules: a rule file is absent or not readable"
  [ -z "$MISSING" ] || report "starts without these external skills: $MISSING"
  [ -z "$GATE" ] || report "has no skill gate, because this worker runtime has no hooks"
  printf '%s\n' "$text"
}

print_limit() {
  [ -f "$HOME_FILE" ] || return 0
  check_home
  jq -e 'has("systemLimit")' "$HOME_FILE" > /dev/null || return 0
  if jq -e 'any(.limits.write[]; . == "copy")' "$TYPE_FILE" > /dev/null; then
    echo copy=write
  else
    echo copy=read
  fi
  jq -r '.systemLimit.write[] | "write=\(.)"' "$HOME_FILE"
}

report_lost() {
  printf 'working [at=%s]: the task starts without its worker type %s, because %s\n' "$(date +%s)" "$1" "$2" \
    >> "$STATE/$ID.status" || fail "cannot write the status line"
}

select_type() {
  local option=$1 recorded contract='' wanted file
  file=$(fm_tenant_record "$DATA" "$ID" contract.json)
  recorded=$(sed -n 's/^worker_type=//p' "$STATE/$ID.meta" 2> /dev/null | tail -n 1)
  recorded=${recorded%@*}
  if [ -e "$file" ] || [ -L "$file" ]; then
    contract=$(jq -r '.type // "" | if . == "worker@v1" then "" else . end | sub("(?<=.)@[\\s\\S]*$"; "")' \
      "$file" 2> /dev/null) || fail "cannot read the contract of this task: $file"
  fi
  if [ "$option" = none ]; then
    [ -z "${contract:-$recorded}" ] || report_lost "${contract:-$recorded}" "of --worker-type none"
    return 0
  fi
  if [ ! -f "$HOME_FILE" ]; then
    [ -z "$option" ] || fail "config/worker-types.json is absent, so this home does not use worker types"
    [ -z "$recorded" ] || report_lost "$recorded" "config/worker-types.json is absent"
    return 0
  fi
  if [ -n "$contract" ]; then
    [ -z "$option" ] || [ "$option" = "$contract" ] \
      || fail "the contract of this task has the type $contract, so --worker-type $option is refused"
    [ -n "$option" ] || [ -f "$TYPES/$contract/type.json" ] \
      || fail "the contract of this task has the type $contract, which has no type folder"
  fi
  wanted=${option:-${contract:-$recorded}}
  [ -n "$wanted" ] || return 0
  load_type "$wanted"
  printf '%s@v%s\n' "$TYPE" "$(jq -r .version "$TYPE_FILE")"
}

check_task() {
  local copy=$1 harness=$2 work status
  ! grep -q '^tenant=' "$STATE/$ID.meta" 2> /dev/null || fail "a worker type cannot be used with a tenant"
  ! grep -q '^Skill gate:' "$DATA/$ID/brief.md" 2> /dev/null \
    || fail "a brief of a task with a worker type must not have a 'Skill gate:' line"
  work=$(mktemp -d) || fail "cannot make a temporary folder"
  STATE=$work
  CHECKING=1
  START_HOOKS="$work/hooks.json"
  printf '{"hooks":{"Stop":[]}}\n' > "$START_HOOKS" || fail "cannot write the hooks of the examination"
  case $harness in
    claude*) (build "$copy") > /dev/null ;;
    *) (rules) > /dev/null ;;
  esac
  status=$?
  rm -rf "$work"
  return "$status"
}

build() {
  local common skill excluded no_section='' rc path
  check_home
  jq -es 'length == 1 and (.[0] | keys == ["hooks"] and (.hooks | type == "object" and length > 0))' \
    "$START_HOOKS" > /dev/null 2>&1 || fail "the hooks of the start script are not valid: $START_HOOKS"
  for path in "$FM_ROOT" "$STATE" "$DATA" "$1"; do
    case $path in
      *$'\n'*) fail "a path has a line end: $(printf '%q' "$path")" ;;
    esac
  done
  COPY=$(cd "$1" && pwd -P) || fail "the copy does not exist: $1"
  common=$(git -C "$COPY" rev-parse --path-format=absolute --git-common-dir) || fail "not a Git copy: $COPY"
  MAIN=$(dirname "$common")
  ACCOUNT="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  mkdir -p "$STATE/operational-inbox" "$STATE/$ID.inbox/handled" "$DATA/$ID" || fail "cannot make the task folders"
  STATE=$(cd "$STATE" && pwd -P) || exit 1
  DATA=$(cd "$DATA" && pwd -P) || exit 1
  CODE_ROOT=$(cd "$FM_ROOT" && pwd -P) || exit 1
  case $ACCOUNT in
    /*) ;;
    *) fail "the account folder must be an absolute path: $ACCOUNT" ;;
  esac
  for path in "$CODE_ROOT" "$STATE" "$DATA" "$COPY" "$ACCOUNT"; do
    case $path in
      *[\*\?\[\]\\$'\n']*) fail "a deny rule cannot name this path: $path" ;;
    esac
  done
  compare_sources
  user_guards
  kept_hooks
  NEW="$STATE/$ID.worker-type.new"
  FINAL="$STATE/$ID.worker-type"
  rm -rf "$NEW"
  umask 077
  mkdir -p "$NEW/plugin/.claude-plugin" "$NEW/plugin/skills" || fail "cannot make the session folder"
  trap 'rm -rf "$NEW"' EXIT
  jq -n --arg name "$PLUGIN_NAME" '{name: $name, version: "1.0.0"}' > "$NEW/plugin/.claude-plugin/plugin.json" \
    || fail "cannot write the plugin manifest"
  copy_skills
  LIMIT=$(print_limit) || exit 1
  write_rules session > "$NEW/rules.md" ||fail "cannot write rules.md: a rule file is absent or not readable"
  excluded=$(fm_exclude_tools_names "$CONFIG") || exit 1
  TOOLS=$(jq -r --arg excluded "$excluded" '.tools - ($excluded | split(",")) | join(",")' "$TYPE_FILE")
  OFF=''
  for skill in "$COPY"/.claude/skills/*/SKILL.md; do
    [ ! -f "$skill" ] || OFF="$OFF$(basename "$(dirname "$skill")")"$'\n'
  done
  OPTIONS=(--setting-sources project "--tools=$TOOLS" --strict-mcp-config
    --plugin-dir "$NEW/plugin" --append-system-prompt-file "$NEW/rules.md")
  write_settings
  ask_runtime
  if [ -n "$EXTRA" ]; then
    OFF="$OFF$EXTRA"
    write_settings
    ask_runtime
    [ -z "$EXTRA" ] || fail "these additional skills stay on: ${EXTRA//$'\n'/, }"
  fi
  check_settings
  printf '%s' "$LISTS" | jq -r '.skills[]' > "$NEW/skills.txt" || fail "cannot write skills.txt"
  if jq -e 'any(.hooks[]; . == "commit-check")' "$TYPE_FILE" > /dev/null; then
    "$SCRIPT_DIR/fm-commit-check.sh" applies "$CONFIG" "$(basename "$MAIN")"
    rc=$?
    [ "$rc" != 2 ] || exit 1
    [ "$rc" != 1 ] || no_section=$(basename "$MAIN")
  fi
  gate_state="$FINAL/gate"
  [ -z "$LIMIT" ] || gate_state="/tmp/fm-$ID/skill-gate"
  [ -z "$GATE" ] || "$SCRIPT_DIR/fm-skill-gate.sh" install "$NEW/settings.json" "$GATE" "$gate_state" "$COPY" \
    "$STATE/$ID.status" "$FINAL/skills.txt" || fail "cannot add the skill gate"
  rm -rf "$FINAL" || fail "cannot remove the old session folder"
  mv "$NEW" "$FINAL" || fail "cannot replace the session folder"
  [ -z "$MISSING" ] || report "starts without these external skills: $MISSING"
  [ -z "$no_section" ] || report "has no commit check: config/commit-check has no section for $no_section"
  [ -z "$LIMIT" ] || report "runs with the system limit: it cannot renew its login, so relaunch the task after a login error"
  if [ -n "$GUARD_NOTE" ]; then
    report "$GUARD_NOTE"
    [ "$CHECKING" = 1 ] || printf 'note: type %s %s\n' "$TYPE" "$GUARD_NOTE" >&2
  fi
  printf '%s\n' --setting-sources project "--tools=$TOOLS" --strict-mcp-config \
    --plugin-dir "$FINAL/plugin" --append-system-prompt-file "$FINAL/rules.md" --settings "$FINAL/settings.json"
}

case "${1:-}" in
  text)
    [ "$#" = 2 ] || usage
    load_type "$2"
    print_text
    ;;
  limit)
    [ "$#" = 2 ] || { [ "$#" = 3 ] && [ "$3" = --relaunch ]; } || usage
    load_type "$2"
    print_limit
    ;;
  build)
    [ "$#" = 5 ] || { [ "$#" = 6 ] && [ "$6" = --relaunch ]; } || usage
    [ "$#" = 5 ] || RELAUNCH=1
    ID=$3
    START_HOOKS=$5
    [[ $ID =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "not a task id: $ID"
    load_type "$2"
    build "$4"
    ;;
  rules)
    [ "$#" = 3 ] || { [ "$#" = 4 ] && [ "$4" = --relaunch ]; } || usage
    [ "$#" = 3 ] || RELAUNCH=1
    ID=$3
    [[ $ID =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "not a task id: $ID"
    load_type "$2"
    rules
    ;;
  select)
    [ "$#" -ge 2 ] && [ "$#" -le 4 ] || usage
    ID=$2
    [[ $ID =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "not a task id: $ID"
    [ "${4:-}" != --relaunch ] || RELAUNCH=1
    select_type "${3:-}"
    ;;
  check)
    [ "$#" = 5 ] || { [ "$#" = 6 ] && [ "$6" = --relaunch ]; } || usage
    [ "$#" = 5 ] || RELAUNCH=1
    ID=$3
    [[ $ID =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "not a task id: $ID"
    load_type "$2"
    check_task "$4" "$5"
    ;;
  *) usage ;;
esac
