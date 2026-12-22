#!/usr/bin/env bash
# shellcheck source=bin/fm-wake-lib.sh
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
CONFIG_FILE="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/context-store"

. "$SCRIPT_DIR/fm-wake-lib.sh"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

STATES='next|doing|waiting|proof|done|dropped'
TOP_FOLDERS='work|personal|kpi'
KEY_PATTERN="^($TOP_FOLDERS)(/[A-Za-z0-9_][A-Za-z0-9._-]*)+\$"
FOLDER_PATTERN="^($TOP_FOLDERS)(/[A-Za-z0-9_][A-Za-z0-9._-]*)*\$"
FIELD_PATTERN='^[A-Za-z_][A-Za-z0-9_-]*$'

usage() {
  cat <<'USAGE'
fm-context.sh - the only writer of the context store.

The context store is a private Git repository of Markdown notes
(docs/architecture/agent-hierarchy.md "Context store"). The key of a note is
its path in the store without ".md". The front matter fields are the values.

Usage:
  fm-context.sh get <key> [<field>]
      Print the note, or only the value of one field.
  fm-context.sh set <key> source=<source> [<field>=<value>...]
      Create the note, or replace the named fields. Other fields and the body
      stay. Each write makes one Git commit.
  fm-context.sh list [<folder>]
      Print all keys, or the keys below one folder.
  fm-context.sh check
      Examine all notes. Print one "<key>: <defect>" line for each defect.
  fm-context.sh -h|--help

Rules:
  A key starts with work/, personal/ or kpi/. A key has no "..", no absolute
  path, no hidden segment and no symbolic link.
  Each set needs a source= value. A value is one line.
  state= is one of next, doing, waiting, proof, done or dropped.
  set writes only below the top folder that the scope= line names.

Config, private and local, in $FM_HOME/config/context-store (or below
FM_CONFIG_OVERRIDE). Blank lines and "#" lines are ignored:
  path=<absolute path of the store repository>
  scope=<work|personal|kpi>    necessary for set only

Exit status: 0 success, 1 refusal or defects, 2 incorrect usage.
USAGE
}

die() {
  printf 'fm-context: %s\n' "$*" >&2
  exit 1
}

usage_error() {
  usage >&2
  exit 2
}

load_config() {
  local line top
  STORE=""
  SCOPE=""
  [ -f "$CONFIG_FILE" ] || die "no store is configured: $CONFIG_FILE does not exist"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) ;;
      path=*) STORE=${line#path=} ;;
      scope=*) SCOPE=${line#scope=} ;;
      *) die "unknown line in $CONFIG_FILE: $line" ;;
    esac
  done < "$CONFIG_FILE"
  [ -n "$STORE" ] || die "no path= line in $CONFIG_FILE"
  case "$STORE" in /*) ;; *) die "the store path must be absolute: $STORE" ;; esac
  [ -d "$STORE" ] || die "the store path is not a directory: $STORE"
  STORE=$(cd "$STORE" && pwd -P) || die "cannot open the store"
  top=$(git -C "$STORE" rev-parse --show-toplevel 2>/dev/null) || top=""
  [ "$top" = "$STORE" ] || die "the store path is not the top of a Git repository: $STORE"
}

valid_key() {
  [[ $1 =~ $KEY_PATTERN ]] && [[ $1 != *.md ]]
}

refuse_links() {
  local rest=$1 walked=$STORE
  while [ -n "$rest" ]; do
    walked="$walked/${rest%%/*}"
    [ ! -L "$walked" ] || die "symbolic link in the store path: ${walked#"$STORE/"}"
    case "$rest" in
      */*) rest=${rest#*/} ;;
      *) rest="" ;;
    esac
  done
}

resolve_note() {
  valid_key "$1" || die "invalid key: $1"
  refuse_links "$1.md"
  NOTE_FILE="$STORE/$1.md"
  [ ! -e "$NOTE_FILE" ] || [ -f "$NOTE_FILE" ] || die "the key is not a note: $1"
}

has_front_matter() {
  awk 'NR == 1 { if ($0 != "---") exit; next }
       $0 == "---" { closed = 1; exit }
       END { exit !closed }' "$1"
}

cmd_get() {
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage_error
  load_config
  resolve_note "$1"
  [ -f "$NOTE_FILE" ] || die "no note for the key: $1"
  if [ "$#" -eq 1 ]; then
    cat -- "$NOTE_FILE"
    return
  fi
  [[ $2 =~ $FIELD_PATTERN ]] || die "invalid field name: $2"
  awk -v name="$2" '
    NR == 1 { if ($0 != "---") exit; next }
    $0 == "---" { exit }
    index($0, name ":") == 1 {
      value = substr($0, length(name) + 2)
      sub(/^ /, "", value)
      print value
      found = 1
      exit
    }
    END { exit !found }
  ' "$NOTE_FILE" || die "no field '$2' in $1"
}

require_scope() {
  [[ $SCOPE =~ ^($TOP_FOLDERS)$ ]] \
    || die "a write needs scope=work, scope=personal or scope=kpi in $CONFIG_FILE"
  [ "${1%%/*}" = "$SCOPE" ] || die "the key is outside the scope '$SCOPE' of this home: $1"
}

require_valid_pairs() {
  local pair name value source_value=""
  for pair in "$@"; do
    case "$pair" in
      *$'\n'*|*$'\r'*) die "each value must be a single line" ;;
      *=*) ;;
      *) die "invalid field, expected <field>=<value>: $pair" ;;
    esac
    name=${pair%%=*}
    value=${pair#*=}
    [[ $name =~ $FIELD_PATTERN ]] || die "invalid field name: $name"
    case "$name" in
      state) [[ $value =~ ^($STATES)$ ]] || die "state must be one of ${STATES//|/, }: '$value'" ;;
      source) source_value=$value ;;
    esac
  done
  [[ $source_value =~ [^[:space:]] ]] || die "a write needs source=<where the value comes from>"
}

merge_fields() {
  awk '
    function emit(field) {
      print (value[field] == "" ? field ":" : field ": " value[field])
      written[field] = 1
    }
    NR == FNR {
      field = substr($0, 1, index($0, "=") - 1)
      if (!(field in value)) order[++count] = field
      value[field] = substr($0, length(field) + 2)
      next
    }
    FNR == 1 { print; in_front = 1; next }
    in_front && $0 == "---" {
      for (i = 1; i <= count; i++) if (!(order[i] in written)) emit(order[i])
      print
      in_front = 0
      next
    }
    in_front {
      field = $0
      sub(/:.*/, "", field)
      if (field in value) {
        if (!(field in written)) emit(field)
        next
      }
    }
    { print }
  ' "$1" -
}

current_note() {
  if [ -f "$NOTE_FILE" ]; then
    cat -- "$NOTE_FILE"
  else
    printf '%s\n' --- ---
  fi
}

commit_note() {
  git -C "$STORE" add -- "$1.md" \
    && git -C "$STORE" commit -q --allow-empty -m "set $1" -- "$1.md"
}

restore_note() {
  if [ -n "$BACKUP_FILE" ]; then
    mv -f -- "$BACKUP_FILE" "$NOTE_FILE"
  else
    rm -f -- "$NOTE_FILE"
  fi
  git -C "$STORE" reset -q -- "$1.md"
}

release_write() {
  rm -f -- "$PAIRS_FILE" "$NEW_FILE" "$BACKUP_FILE"
  fm_lock_release "$LOCK_DIR"
}

cmd_set() {
  local key git_dir
  [ "$#" -ge 1 ] || usage_error
  key=$1
  shift
  load_config
  resolve_note "$key"
  require_scope "$key"
  require_valid_pairs "$@"

  git_dir=$(git -C "$STORE" rev-parse --absolute-git-dir) || die "cannot read the store repository"
  LOCK_DIR="$git_dir/fm-context.lock"
  PAIRS_FILE=""
  NEW_FILE=""
  BACKUP_FILE=""
  fm_lock_acquire_wait "$LOCK_DIR" || die "cannot lock the store"
  trap release_write EXIT

  resolve_note "$key"
  [ ! -f "$NOTE_FILE" ] || has_front_matter "$NOTE_FILE" \
    || die "no front matter in $key; correct the note first"
  mkdir -p -- "${NOTE_FILE%/*}" || die "cannot create the folder of $key"
  PAIRS_FILE=$(mktemp "$git_dir/fm-context.XXXXXX") || die "cannot create a temporary file"
  NEW_FILE=$(mktemp "$NOTE_FILE.tmp.XXXXXX") || die "cannot create a temporary file"
  if [ -f "$NOTE_FILE" ]; then
    BACKUP_FILE=$(mktemp "$git_dir/fm-context.XXXXXX") || die "cannot create a temporary file"
    cp -p -- "$NOTE_FILE" "$BACKUP_FILE" || die "cannot save the old note"
  fi
  printf '%s\n' "$@" > "$PAIRS_FILE" || die "cannot write the note"
  current_note | merge_fields "$PAIRS_FILE" > "$NEW_FILE" || die "cannot write the note"
  _fm_atomic_replace "$NEW_FILE" "$NOTE_FILE" || die "cannot write the note"
  if ! commit_note "$key"; then
    restore_note "$key"
    die "the commit failed; the store did not change"
  fi
}

cmd_list() {
  local folder
  [ "$#" -le 1 ] || usage_error
  folder=${1:-}
  load_config
  if [ -n "$folder" ]; then
    [[ $folder =~ $FOLDER_PATTERN ]] || die "invalid key: $folder"
    refuse_links "$folder"
    [ -d "$STORE/$folder" ] || return 0
  fi
  (cd "$STORE" && find "./$folder" -name '.?*' -prune -o -type f -name '*.md' -print) \
    | sed 's|^\./||; s|\.md$||' \
    | awk -v pattern="$KEY_PATTERN" '$0 ~ pattern' \
    | LC_ALL=C sort
}

note_defects() {
  awk -v states="^($STATES)\$" '
    NR == 1 {
      if ($0 != "---") exit
      opened = 1
      next
    }
    $0 == "---" { closed = 1; exit }
    !/^[A-Za-z_][A-Za-z0-9_-]*:( .*)?$/ { print "bad front matter line " NR; next }
    {
      name = $0
      sub(/:.*/, "", name)
      value = substr($0, length(name) + 2)
      sub(/^ /, "", value)
      if (name in field) print "duplicate field " name
      field[name] = value
    }
    END {
      if (!opened) { print "no front matter"; exit }
      if (!closed) print "front matter not closed"
      if (field["source"] !~ /[^[:space:]]/) print "missing source"
      if (("state" in field) && field["state"] !~ states) print "incorrect state: " field["state"]
    }
  ' "$1"
}

entry_defects() {
  if [ -L "$STORE/$1" ]; then
    echo "symbolic link"
  elif ! valid_key "$2"; then
    echo "invalid key or folder"
  else
    note_defects "$STORE/$1"
  fi
}

cmd_check() {
  local entries path key defects found=0
  [ "$#" -eq 0 ] || usage_error
  load_config
  entries=$(cd "$STORE" && find . -name '.?*' -prune -o \( -type l -o -type f -name '*.md' \) -print | LC_ALL=C sort) \
    || die "cannot read the store"
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    path=${path#./}
    key=${path%.md}
    defects=$(entry_defects "$path" "$key") || die "cannot read the note: $key"
    [ -n "$defects" ] || continue
    printf '%s\n' "$defects" | awk -v key="$key" '{ print key ": " $0 }'
    found=1
  done <<< "$entries"
  return "$found"
}

case "${1:-}" in
  get|set|list|check)
    verb=$1
    shift
    "cmd_$verb" "$@"
    ;;
  -h|--help) usage ;;
  *) usage_error ;;
esac
