#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

usage() {
  cat <<'TEXT'
Usage: fm-inventory.sh [--root <repo>] [--settings <file>]...
         [--sessions <file or folder>]... [--home <home>]... [--reviews <file>]

Prints the skills, hooks, and rules of the tracked files of a repository and of
its worker types, their duplicates, and the skills that no type, charter, or
document names. A rule is one list line. A document is a file of
docs/documentation-audiences.json outside the folder of the skill.

A skill that nothing names is a candidate, not a decision: a name in plain
text, in a script, or in agent-skill-trigger-index does not count.

It writes no file. It reads a settings file outside the repository only when
--settings gives its path, and of each path there it prints only the last part.
Of a hook command it prints the script names, or else the last part of the first
word, up to "=".

--sessions reads session files of Claude Code (*.jsonl) and adds the recorded use
to each line: the number, the sessions, the worker types, and the last day (UTC).
From a session it prints only the names of skills and hooks, and numbers.
  - A skill counts each time that the skill tool opens it, and each time that a
    person types its command, for a skill of the first two lists. A name loses
    its plugin part. "not counted" means that these sessions have no record of
    the skill. It does not prove that nobody uses it.
  - "not measurable" is a hook of a type without a record: a different script
    or Git starts it, so Claude Code cannot record it. For a task with a
    contract, skill-gate has no record, so its number can be too low.
  - A hook counts each start that the session records. Claude Code records no
    start for many hooks that print nothing, so the number can be too low, and
    "no record of use" does not prove that a hook is unused. A hook with a
    status message is recorded with that message, and thus has no record here.
    Two entries with the same event and the same scripts show the same number.
  - A rule has no record of its use. AGENTS.md counts each time that a session
    loads a text with the same first line. The other rule files have no record.
  - Other runtimes have no record.
--home gives a home whose records name the worker type of its tasks. A session
without a known task, or whose task has no type, has "no type".

--reviews reads the quality reviews, one on each line, with tabs between:
  skill|hook|rule  <name>  <YYYY-MM-DD>  keep|improve|force|remove
The name is the skill, the hook as this list prints it (its scripts, its name in
a type, or the file name of a plugin), or the path of the rule file. The newest
review of each entry is added to its line, with the day of the last commit of its
files when that day is after the review. The files are the folder of a skill, the
scripts of a hook in bin/, the plugin, or the rule file. A change without a
commit, or on the day of the review, is not shown. A review of a name that is not
in this list is refused, unless its decision is "remove".
TEXT
}

refuse() {
  printf 'fm-inventory: %s\n' "$1" >&2
  exit "${2:-2}"
}

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=bin/fm-tenant-lib.sh
. "$ROOT/bin/fm-tenant-lib.sh"
SETTINGS=()
SESSIONS=()
HOMES=()
REVIEWS=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --root) [ "$#" -ge 2 ] || refuse "--root needs a folder"; ROOT=$2; shift 2 ;;
    --settings) { [ "$#" -ge 2 ] && [ -f "$2" ]; } || refuse "--settings needs a file: ${2:-}"; SETTINGS+=("$2"); shift 2 ;;
    --sessions) { [ "$#" -ge 2 ] && [ -r "$2" ]; } || refuse "--sessions needs a file or a folder: ${2:-}"; SESSIONS+=("$2"); shift 2 ;;
    --home) { [ "$#" -ge 2 ] && [ -d "$2/state" ]; } || refuse "--home needs a home: ${2:-}"; HOMES+=("$(cd "$2" && pwd)"); shift 2 ;;
    --reviews) { [ "$#" -ge 2 ] && [ -f "$2" ]; } || refuse "--reviews needs a file: ${2:-}"; REVIEWS=$2; shift 2 ;;
    *) usage >&2; refuse "unknown argument: $1" ;;
  esac
done
[ "${#HOMES[@]}" -eq 0 ] || [ "${#SESSIONS[@]}" -gt 0 ] || refuse "--home needs --sessions"

TYPES=docs/fork/worker-types
CHARTERS=docs/fork/charters
AUDIENCES=docs/documentation-audiences.json
INDEX=.agents/skills/agent-skill-trigger-index
IFS= read -r -d '' HOOK_NAMES_JQ <<'JQ' || true
def leaf: [splits("[/\\\\]")] | map(select(. != "")) | last // "?";
def program:
  (match("^\\s*((?:\"[^\"]*\"|'[^']*'|\\\\.|[^\\s\"'\\\\])+)").captures[0].string // "?")
  | split("=")[0] | gsub("[\"']"; "") | leaf;
def scripts: [scan("[A-Za-z0-9._-]+\\.(?:sh|mjs|py|js|ts)(?![A-Za-z0-9])")] | unique | join("+");
def shown: scripts as $names | if $names == "" then program else $names end;
JQ
IFS= read -r -d '' HOOK_JQ <<'JQ' || true
(.hooks // .firstmate // {} | to_entries[] | .key as $event | .value[] | (.matcher // "" | if . == "" then "*" else . end) as $matcher | (.hooks // [.])[]
  | (.command // .type // "?") as $command
  | ($command | scripts) as $names
  | [$event, $matcher,
      ($command | shown),
      $source,
      (if $names == "" then $command else $names end)]),
(.modules // [] | .[] | ["module", "*", leaf, $source, .])
| @tsv
JQ
IFS= read -r -d '' USE_JQ <<'JQ' || true
def row($number; $key): ["use", "\(.uuid) \($number)", .sessionId, (.timestamp // "")[0:10], $key] | map(gsub("[\t\n]"; " ")) | @tsv;
fromjson? // "damaged"
| if . == "damaged" then .
  elif type != "object" or (.uuid | type) != "string" or (.sessionId | type) != "string" then empty
  elif (.toolUseResult | type) == "object" and .toolUseResult.success == true and (.toolUseResult.commandName | type) == "string" then
    row(0; "skill " + (.toolUseResult.commandName | sub("^.*:"; "")))
  elif .type? == "user" and (.message.content? | type) == "string" and (.message.content | test("^\\s*<command-(name|message)>")) then
    (.message.content | capture("<command-name>/(?<name>[^<\\s]+)</command-name>") | .name | sub("^.*:"; "")) as $name
    | if $known | split(" ") | index([$name]) then row(0; "skill " + $name) else empty end
  elif .attachment.type? == "hook_success" and (.attachment.command | type) == "string" then
    row(0; "hook \(.attachment.hookEvent) \(.attachment.command | shown)")
  elif .attachment.type? == "instructions" then
    [.attachment.files[]? | select(.type == "Project" and (.path | endswith("/AGENTS.md")) and (.content | split("\n")[0]) == $title)] as $files
    | if $files == [] then empty else row(0; "rule AGENTS.md") end
  elif .subtype? == "stop_hook_summary" then
    . as $record | [.hookInfos[]?.command | strings] | to_entries[] | . as $hook
    | ($record | row($hook.key; "hook Stop \($hook.value | shown)")),
      ($hook.value
        | (capture("(?<task>/[^'\"]*/state/[A-Za-z0-9._-]+)\\.turn-ended") | .task),
          (capture("FM_STATE_OVERRIDE='(?<state>[^']+)'.*/fm-worker-stop\\.sh' hook '(?<id>[A-Za-z0-9._-]+)'") | "\(.state)/\(.id)")
        | ["task", $record.sessionId, .] | @tsv)
  else empty end
JQ

tracked() {
  git -C "$ROOT" ls-files -- "$@"
}

[ -f "$ROOT/$AUDIENCES" ] || refuse "no document inventory: $ROOT/$AUDIENCES" 1

UNUSUAL=$(git -C "$ROOT" ls-files -z -- .agents/skills skills "$TYPES" "$CHARTERS" .grok/hooks .claude/mods |
  tr '\n\0' '?\n' | grep -m 1 '[^A-Za-z0-9._/-]' || true)
[ -z "$UNUSUAL" ] || refuse "a file name has a space, a line end, or a special sign: $UNUSUAL" 1
SKILL_FILES=$(tracked ':(glob).agents/skills/*/SKILL.md' ':(glob)skills/*/SKILL.md')
TYPE_TEXTS=$(tracked ":(glob)$TYPES/*.md" | grep -vx "$TYPES/shared.md" || true)
TYPE_FOLDERS=$(tracked ":(glob)$TYPES/*/type.json")
DOCUMENTS=$(jq -r '.surfaces[].path' "$ROOT/$AUDIENCES" | awk -v skip="$INDEX/" 'index($0, skip) != 1')

skill_name() {
  local folder=${1%/SKILL.md}
  printf '%s\n' "${folder##*/}"
}

type_name() {
  local path=${1#"$TYPES"/}
  path=${path%%/*}
  printf '%s\n' "${path%.md}"
}

joined() {
  sort -u | awk 'NF { printf "%s%s", separator, $0; separator = ", " }'
}

indented() {
  awk 'NF { print "  " $0 }'
}

counted() {
  local title=$1 lines=$2
  printf '%s: %s\n' "$title" "$(printf '%s\n' "$lines" | grep -c . || true)"
  printf '%s\n' "$lines" | indented
  printf '\n'
}

type_skills() {
  local file
  for file in $TYPE_TEXTS; do
    sed -n -e 's/^Open first: //p' -e 's/^Open last: //p' "$ROOT/$file" | tr ',' '\n' |
      awk -v type="$(type_name "$file")" '
        match($0, /`[^`]+`/) { print substr($0, RSTART + 1, RLENGTH - 2) "\t" type; next }
        sub(/ \(external\).*$/, "") { sub(/^ +/, ""); gsub(/ /, "-"); print tolower($0) "\t" type }'
  done
  for file in $TYPE_FOLDERS; do
    jq -r --arg type "$(type_name "$file")" '.skills[]?.name + "\t" + $type' "$ROOT/$file" ||
      refuse "not a valid type file: $file" 1
  done
}

documents_that_name() {
  local name=$1 own_folder=$2
  { git -C "$ROOT" grep -lE -e "(\`/?|(^|[[:space:](])/|skills/)$name([\`/[:space:].,;:)]|\$)" || true; } |
    { grep -xF -- "$DOCUMENTS" || true; } |
    awk -v own="$own_folder/" 'index($0, own) != 1'
}

session_files() {
  find -L "${SESSIONS[@]}" -type f -name '*.jsonl' -print0
}

session_records() {
  local title
  title=$(head -n 1 "$ROOT/AGENTS.md" 2>/dev/null || true)
  session_files |
    { xargs -0 grep -hE '"commandName":|<command-name>/|"type":"(hook_success|instructions)"|"subtype":"stop_hook_summary"' || true; } |
    jq -rR --arg title "$title" --arg known "$KNOWN_SKILLS" "$HOOK_NAMES_JQ$USE_JQ"
}

home_types() {
  local home file
  for home in ${HOMES[@]+"${HOMES[@]}"}; do
    for file in "$home"/state/*.meta; do
      [ -f "$file" ] || continue
      sed -n "s|^worker_type=|${file%.meta}	|p" "$file"
    done
    [ ! -f "$home/state/fleet-ledger.jsonl" ] || jq -nrR --arg state "$home/state/" '
      reduce (inputs | fromjson? | objects | select(.event == "task.finished" and (.type | type) == "string")) as $event ({};
        .[$event.task] = $event.type) | to_entries[] | "\($state)\(.key)\t\(.value)"' "$home/state/fleet-ledger.jsonl"
    for file in "$home"/data/*/; do
      file=${file%/}
      jq -r --arg task "$home/state/${file##*/}" '.type | strings | $task + "\t" + .' \
        "$(fm_tenant_record "$home/data" "${file##*/}" contract.json)" 2>/dev/null || true
    done
  done | awk -F '\t' '!($1 in seen) { seen[$1] = 1; sub(/@v[0-9]+$/, "", $2); if ($2 ~ /^[a-z-]+$/ && $2 != "worker") print "type\t" $1 "\t" $2 }'
}

session_ids() {
  session_files | tr '\0' '\n' | awk '{ sub(/\/subagents\/.*$/, ""); sub(/^.*\//, ""); sub(/\.jsonl$/, ""); print "session\t" $0 }' | sort -u
}

recorded_use() {
  { home_types; session_ids; session_records; } | awk -F '\t' '
    function listed(typed, key,   i, text) {
      text = ""
      for (i = 1; i <= types; i++) if ((key, name[i]) in typed) text = text ", " name[i] " " typed[key, name[i]]
      return substr(text ((key, "") in typed ? ", no type " typed[key, ""] : ""), 3)
    }
    $1 == "damaged" { damaged++ }
    $1 == "type" { type[$2] = $3; if (!($3 in known)) { known[$3] = 1; name[++types] = $3 } }
    $1 == "session" { session[$2] = 1; sessions++ }
    $1 == "task" && ($3 in type) { of[$2] = type[$3] }
    $1 == "use" && !($2 in seen) { seen[$2] = 1; rows[++count] = $3 FS $4 FS $5 }
    END {
      for (id in session) by["all", of[id]]++
      for (r = 1; r <= count; r++) {
        split(rows[r], part, FS); key = part[3]
        if (!(key in uses)) order[++keys] = key
        uses[key]++; by[key, of[part[1]]]++
        if (!((key, part[1]) in opened)) { opened[key, part[1]] = 1; in_sessions[key]++ }
        if (part[2] > last[key]) last[key] = part[2]
        if (part[2] != "" && (first == "" || part[2] < first)) first = part[2]
        if (part[2] > newest) newest = part[2]
      }
      printf "all\t%d (%s), records from %s to %s, damaged lines %d\n", sessions, listed(by, "all"), first, newest, damaged
      for (k = 1; k <= keys; k++) {
        key = order[k]
        printf "%s\tuses %d in %d sessions (%s), last %s\n", key, uses[key], in_sessions[key], listed(by, key), last[key]
      }
    }'
}

newest_reviews() {
  awk -F '\t' '
    function valid(day,   part, last) {
      if (day !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) return 0
      split(day, part, "-")
      last = part[2] ~ /^(04|06|09|11)$/ ? 30 : 31
      if (part[2] == "02") last = (part[1] % 4 == 0 && part[1] % 100 != 0) || part[1] % 400 == 0 ? 29 : 28
      return part[2] >= 1 && part[2] <= 12 && part[3] >= 1 && part[3] <= last
    }
    /^(#|$)/ { next }
    NF != 4 || $1 !~ /^(skill|hook|rule)$/ || $2 == "" || !valid($3) ||$4 !~ /^(keep|improve|force|remove)$/ { bad = NR; exit }
    { key = $1 " " $2; if ($3 >= date[key]) { date[key] = $3; decision[key] = $4 } }
    END { if (bad) { print bad; exit 1 } for (key in date) print key "\t" date[key] " " decision[key] }' "$REVIEWS"
}

value_of() {
  printf '%s\n' "$2" | awk -F '\t' -v key="$1" '$1 == key { print $2 }'
}

hook_files() {
  printf 'bin/%s\n' "${1//+/$'\n'bin/}"
}

entry_names() {
  local file
  printf '%s\n' "$KNOWN_SKILLS" | tr ' ' '\n' | awk 'NF { print "skill " $0 }'
  printf '%s\n' "$USE" | cut -f 1
  printf '%s\n' "$HOOKS" | awk -F '\t' 'NF { print "hook " $3 }'
  for file in $TYPE_FOLDERS; do jq -r '.hooks[]? | "hook " + .' "$ROOT/$file"; done
  plugin_files | awk -F / '{ print "hook " $NF }'
  rule_files | awk '{ print "rule " $0 }'
}

unknown_review() {
  { entry_names; printf '\n%s\n' "$NEWEST_REVIEWS"; } | awk -F '\t' '
    NF < 2 { listed[$1] = 1; next }
    !($1 in listed) && $2 !~ / remove$/ { print $1; exit }'
}

use_and_review() {
  local use_key=$1 review_key=$2 absent=$3 files=$4 value changed
  if [ "${#SESSIONS[@]}" -gt 0 ]; then
    value=$(value_of "$use_key" "$USE")
    printf '; %s' "${value:-$absent}"
  fi
  if [ -n "$REVIEWS" ]; then
    value=$(value_of "$review_key" "$NEWEST_REVIEWS")
    printf '; review %s' "${value:-never}"
    [ -n "$value" ] && [ -n "$files" ] || return 0
    changed=$(printf '%s\n' "$files" | tr '\n' '\0' |
      GIT_LITERAL_PATHSPECS=1 xargs -0 git -C "$ROOT" log -1 --format=%cs -- 2>/dev/null || true)
    [[ ! "$changed" > "${value%% *}" ]] || printf ', file changed later on %s' "$changed"
  fi
}

skill_line() {
  local file=$1 name found types charters others doc
  name=$(skill_name "$file")
  found=$(documents_that_name "$name" "${file%/SKILL.md}")
  types=$({
    printf '%s\n' "$TYPE_SKILLS" | awk -F '\t' -v name="$name" '$1 == name { print $2 }'
    for doc in $found; do
      case "$doc" in
        "$TYPES"/shared.md) ;;
        "$TYPES"/*) type_name "$doc" ;;
      esac
    done
  } | joined)
  charters=$(printf '%s\n' "$found" | sed -n "s|^$CHARTERS/\(.*\)\.md\$|\1|p" | grep -vx README | joined || true)
  others=$(printf '%s\n' "$found" | awk -v charters="$CHARTERS/" -v types="$TYPES/" '
    NF && (index($0, charters) != 1 || $0 == charters "README.md") &&
      (index($0, types) != 1 || $0 == types "shared.md") { count++ }
    END { print count + 0 }')
  printf '%s (%s): types %s; charters %s; documents %s%s\n' "$name" "$file" "${types:--}" "${charters:--}" "$others" \
    "$(use_and_review "skill $name" "skill $name" 'not counted' "${file%/SKILL.md}")"
}

external_skills() {
  local own name types
  own=$(for file in $SKILL_FILES; do skill_name "$file"; done | tr '\n' ' ')
  printf '%s\n' "$TYPE_SKILLS" | sort -u | awk -F '\t' -v own="$own" '
    BEGIN { split(own, names, " "); for (i in names) repository[names[i]] = 1 }
    $1 == "" || ($1 in repository) { next }
    !($1 in types) { order[++count] = $1; types[$1] = $2; next }
    { types[$1] = types[$1] ", " $2 }
    END { for (i = 1; i <= count; i++) print order[i] "\t" types[order[i]] }' |
    while IFS=$'\t' read -r name types; do
      printf '%s: %s%s\n' "$name" "$types" "$(use_and_review "skill $name" "skill $name" 'not counted' '')"
    done
}

other_opened_skills() {
  {
    for file in $SKILL_FILES; do skill_name "$file"; done
    printf '%s\n' "$TYPE_SKILLS" | cut -f 1
    printf '\n%s\n' "$USE" | sed -n "s/^skill /	/p"
  } | awk -F '\t' 'NF < 2 { listed[$1] = 1; next } !($2 in listed) { print $2 ": " $3 }'
}

settings_hooks() {
  local file
  for file in $(tracked .claude/settings.json .agents/hooks.json .codex/hooks.json .cursor/hooks.json \
    ':(glob).grok/hooks/*.json' ':(glob).claude/mods/*/hooks/hooks.json'); do
    jq -r --arg source "$file" "$HOOK_NAMES_JQ$HOOK_JQ" "$ROOT/$file" || refuse "not a valid settings file: $file" 1
  done
  for file in ${SETTINGS[@]+"${SETTINGS[@]}"}; do
    jq -r --arg source "${file##*/}" "$HOOK_NAMES_JQ$HOOK_JQ" 2>/dev/null < "$file" || refuse "not a valid settings file: ${file##*/}" 1
  done
}

hook_lines() {
  local file event matcher names source command use_key
  printf '%s\n' "$HOOKS" | awk NF | while IFS=$'\t' read -r event matcher names source command; do
    use_key="hook $event $names"
    case "$source" in .agents/*|.codex/*|.cursor/*|.grok/*) use_key='' ;; esac
    printf '%s: %s %s %s%s\n' "$source" "$event" "$matcher" "$names" "$(use_and_review "$use_key" "hook $names" 'no record of use' "$(hook_files "$names")")"
  done
  for file in $TYPE_FOLDERS; do
    jq -r '.hooks[]?' "$ROOT/$file" | while IFS= read -r names; do
      printf 'type %s: %s%s\n' "$(type_name "$file")" "$names" "$(use_and_review "hook Stop fm-$names.sh" "hook $names" 'not measurable' "bin/fm-$names.sh")"
    done
  done
  plugin_files | while IFS= read -r file; do
    printf 'plugin: %s%s\n' "$file" "$(use_and_review '' "hook ${file##*/}" 'no record of use' "$file")"
  done
}

plugin_files() {
  tracked ':(glob).opencode/plugins/*.js' ':(glob).pi/extensions/*.ts' ':(glob).omp/extensions/*.ts'
}

rule_files() {
  tracked AGENTS.md docs/fork/brief-include.md ":(glob)$CHARTERS/*.md" ":(glob)$TYPES/*.md" ":(glob)$TYPES/*/instructions.md"
}

rules() {
  local file
  for file in $(rule_files); do
    awk -v file="$file" '/^[[:space:]]*(-|[0-9]+\.) / {
      sub(/^[[:space:]]*(-|[0-9]+\.) +/, ""); sub(/[[:space:]]+$/, ""); print $0 "\t" file }' "$ROOT/$file"
  done
}

rule_counts() {
  local file
  for file in $(rule_files); do
    printf '%s: %s%s\n' "$file" "$(printf '%s\n' "$RULES" | awk -F '\t' -v file="$file" '$2 == file { count++ } END { print count + 0 }')" \
      "$(use_and_review "rule $file" "rule $file" 'no record of use' "$file")"
  done
}

duplicate_skills() {
  local file
  for file in $SKILL_FILES; do
    printf '%s\t%s\n' "$(skill_name "$file")" "$file"
  done | awk -F '\t' '
    !($1 in files) { order[++count] = $1; files[$1] = $2; next }
    { files[$1] = files[$1] ", " $2; repeated[$1] = 1 }
    END { for (i = 1; i <= count; i++) if (order[i] in repeated) print "skill " order[i] ": " files[order[i]] }'
}

duplicate_rules() {
  printf '%s\n' "$RULES" | awk -F '\t' '
    NF { file = $2; sub(/\/instructions\.md$/, ".md", file) }
    !NF || (($1, file) in path && path[$1, file] != $2) { next }
    { path[$1, file] = $2 }
    !($1 in files) { order[++count] = $1; files[$1] = file; next }
    { files[$1] = files[$1] ", " file; repeated[$1] = 1 }
    END { for (i = 1; i <= count; i++) if (order[i] in repeated) print "rule \"" order[i] "\": " files[order[i]] }'
}

duplicate_hooks() {
  printf '%s\n' "$HOOKS" | awk -F '\t' '
    !NF || $4 ~ /^\.(agents|codex|cursor|grok|claude\/mods)\// { next }
    { key = $1 " " $2 " " $5 }
    !(key in sources) { order[++count] = key; label[key] = $1 " " $2 " " $3; sources[key] = $4; next }
    { sources[key] = sources[key] ", " $4; repeated[key] = 1 }
    END { for (i = 1; i <= count; i++) if (order[i] in repeated) print "hook " label[order[i]] ": " sources[order[i]] }'
}

TYPE_SKILLS=$(type_skills)
KNOWN_SKILLS=$({ for file in $SKILL_FILES; do skill_name "$file"; done; printf '%s\n' "$TYPE_SKILLS" | cut -f 1; } | sort -u | tr '\n' ' ')
USE=''
if [ "${#SESSIONS[@]}" -gt 0 ]; then
  [ -n "$(session_ids)" ] || refuse "no session file (*.jsonl) in --sessions" 1
  USE=$(recorded_use)
fi
NEWEST_REVIEWS=''
[ -z "$REVIEWS" ] || NEWEST_REVIEWS=$(newest_reviews) || refuse "line $NEWEST_REVIEWS of the reviews has an incorrect form" 1
HOOKS=$(settings_hooks)
[ -z "$REVIEWS" ] || UNKNOWN=$(unknown_review)
[ -z "${UNKNOWN:-}" ] || refuse "no entry has the name of this review: $UNKNOWN" 1
RULES=$(rules)
SKILLS=$(for file in $SKILL_FILES; do skill_line "$file"; done)
UNUSED=$(printf '%s\n' "$SKILLS" | awk '/: types -; charters -; documents 0$/ { print $1 }' | sort -u)

[ -z "$USE" ] || printf 'Sessions: %s\n\n' "$(value_of all "$USE")"
counted 'Skills of this repository' "$SKILLS"
counted 'Other skills that types name' "$(external_skills)"
[ -z "$USE" ] || counted 'Other skills that sessions opened' "$(other_opened_skills)"
counted 'Hooks' "$(hook_lines)"
counted 'Rule files' "$(rule_counts)"
counted 'Duplicates' "$(duplicate_skills; duplicate_rules; duplicate_hooks)"
counted 'Skills that no type, charter or document names (candidates, not a decision)' "$UNUSED"
