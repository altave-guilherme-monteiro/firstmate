#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

usage() {
  cat <<'TEXT'
Usage: fm-inventory.sh [--root <repo>] [--settings <file>]...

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
TEXT
}

refuse() {
  printf 'fm-inventory: %s\n' "$1" >&2
  exit "${2:-2}"
}

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SETTINGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --root) [ "$#" -ge 2 ] || refuse "--root needs a folder"; ROOT=$2; shift 2 ;;
    --settings) { [ "$#" -ge 2 ] && [ -f "$2" ]; } || refuse "--settings needs a file: ${2:-}"; SETTINGS+=("$2"); shift 2 ;;
    *) usage >&2; refuse "unknown argument: $1" ;;
  esac
done

TYPES=docs/fork/worker-types
CHARTERS=docs/fork/charters
AUDIENCES=docs/documentation-audiences.json
INDEX=.agents/skills/agent-skill-trigger-index
IFS= read -r -d '' HOOK_JQ <<'JQ' || true
def leaf: [splits("[/\\\\]")] | map(select(. != "")) | last // "?";
def program:
  (match("^\\s*((?:\"[^\"]*\"|'[^']*'|\\\\.|[^\\s\"'\\\\])+)").captures[0].string // "?")
  | split("=")[0] | gsub("[\"']"; "") | leaf;
def scripts: [scan("[A-Za-z0-9._-]+\\.(?:sh|mjs|py|js|ts)(?![A-Za-z0-9])")] | unique | join("+");
(.hooks // .firstmate // {} | to_entries[] | .key as $event | .value[] | (.matcher // "*") as $matcher | (.hooks // [.])[]
  | (.command // .type // "?") as $command
  | ($command | scripts) as $names
  | [$event, $matcher,
      (if $names == "" then $command | program else $names end),
      $source,
      (if $names == "" then $command else $names end)]),
(.modules // [] | .[] | ["module", "*", leaf, $source, .])
| @tsv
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
  printf '%s (%s): types %s; charters %s; documents %s\n' "$name" "$file" "${types:--}" "${charters:--}" "$others"
}

external_skills() {
  local own
  own=$(for file in $SKILL_FILES; do skill_name "$file"; done | tr '\n' ' ')
  printf '%s\n' "$TYPE_SKILLS" | sort -u | awk -F '\t' -v own="$own" '
    BEGIN { split(own, names, " "); for (i in names) repository[names[i]] = 1 }
    $1 == "" || ($1 in repository) { next }
    !($1 in types) { order[++count] = $1; types[$1] = $2; next }
    { types[$1] = types[$1] ", " $2 }
    END { for (i = 1; i <= count; i++) print order[i] ": " types[order[i]] }'
}

settings_hooks() {
  local file
  for file in $(tracked .claude/settings.json .agents/hooks.json .codex/hooks.json .cursor/hooks.json \
    ':(glob).grok/hooks/*.json' ':(glob).claude/mods/*/hooks/hooks.json'); do
    jq -r --arg source "$file" "$HOOK_JQ" "$ROOT/$file" || refuse "not a valid settings file: $file" 1
  done
  for file in ${SETTINGS[@]+"${SETTINGS[@]}"}; do
    jq -r --arg source "${file##*/}" "$HOOK_JQ" 2>/dev/null < "$file" || refuse "not a valid settings file: ${file##*/}" 1
  done
}

hook_lines() {
  local file
  printf '%s\n' "$HOOKS" | awk -F '\t' 'NF { print $4 ": " $1 " " $2 " " $3 }'
  for file in $TYPE_FOLDERS; do
    jq -r --arg type "$(type_name "$file")" '.hooks[]? | "type \($type): \(.)"' "$ROOT/$file"
  done
  tracked ':(glob).opencode/plugins/*.js' ':(glob).pi/extensions/*.ts' ':(glob).omp/extensions/*.ts' | sed 's/^/plugin: /'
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
    printf '%s: %s\n' "$file" "$(printf '%s\n' "$RULES" | awk -F '\t' -v file="$file" '$2 == file { count++ } END { print count + 0 }')"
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
HOOKS=$(settings_hooks)
RULES=$(rules)
SKILLS=$(for file in $SKILL_FILES; do skill_line "$file"; done)
UNUSED=$(printf '%s\n' "$SKILLS" | awk '/: types -; charters -; documents 0$/ { print $1 }' | sort -u)

counted 'Skills of this repository' "$SKILLS"
counted 'Other skills that types name' "$(external_skills)"
counted 'Hooks' "$(hook_lines)"
counted 'Rule files' "$(rule_counts)"
counted 'Duplicates' "$(duplicate_skills; duplicate_rules; duplicate_hooks)"
counted 'Skills that no type, charter or document names (candidates, not a decision)' "$UNUSED"
