#!/usr/bin/env bash
# shellcheck source=bin/fm-wake-lib.sh
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
CONFIG_FILE="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/context-store"

. "$SCRIPT_DIR/fm-wake-lib.sh"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

AGENT_NAME=${FM_TASK_INBOX:-main-home}
AGENT_NAME=${AGENT_NAME##*/}
AGENT_NAME=${AGENT_NAME%.inbox}
export GIT_AUTHOR_NAME=$AGENT_NAME

STATES='next|doing|waiting|proof|done|dropped'
TOP_FOLDERS='work|personal|kpi'
KEY_PATTERN="^($TOP_FOLDERS)(/[A-Za-z0-9_][A-Za-z0-9._-]*)+\$"
FOLDER_PATTERN="^($TOP_FOLDERS)(/[A-Za-z0-9_][A-Za-z0-9._-]*)*\$"
FIELD_PATTERN='^[A-Za-z_][A-Za-z0-9_-]*$'
CLAIMS_SCRIPT="$SCRIPT_DIR/fm-context-claims.py"
CLAIM_TENANTS='work|personal'
CLAIM_KEY_PATTERN="^($CLAIM_TENANTS)/claims/"
OLD_KEY_PATTERN="^($CLAIM_TENANTS)/(facts|decisions)/"
SHORT_CLAIM_PATTERN="^($CLAIM_TENANTS)/[0-9a-f]{8}\$"
NO_FOLDER_STATUS=3
NO_STORE_STATUS=1

usage() {
  cat <<'USAGE'
fm-context.sh - the only writer of the context store.

The context store is a private Git repository of Markdown notes
(docs/architecture/agent-hierarchy.md "Context store"). The key of a note is
its path in the store without ".md". The front matter fields are the values.

Usage:
  fm-context.sh get <key> [<field>]
      Print the note, or only the value of one field. For a claim, print
      "level: <level>" above the note. A claim also has the short key
      <tenant>/<id>. For a note below facts/ or decisions/, get and move show a
      line with a possible secret as a notice, without its text, and get of such
      a note needs python3.
  fm-context.sh set <key> source=<source> [<field>=<value>...]
      Create the note, or replace the named fields. Other fields and the body
      stay. Each write makes one Git commit.
  fm-context.sh add <tenant>/<subject> kind=<kind> claim=<sentence> how=<how>
      origin=<origin> [date=] [note=] [valid_from=] [review_by=] [different=]
      Write one claim as one note, in one Git commit.
  fm-context.sh confirm <tenant>/<id> how= origin= [date=] [note=] [review_by=]
  fm-context.sh contradict <tenant>/<id> how=seen|told origin= note= [date=]
      Add one line of evidence, and print the old level and the new level. A
      source that is already in the claim is refused. confirm with told or
      seen removes review_by.
  fm-context.sh replace <tenant>/<id> claim= how=seen|told origin= [kind=]
      [date=] [note=] [valid_from=] [review_by=] [different=]
      Write a new claim and end the old one, in one commit. The new claim passes
      the rules of add. A current claim with the same words becomes the
      successor. A disputed claim needs how=seen, or how=told origin=user, not
      older than the contradiction.
  fm-context.sh import <tenant> <list file> [<mapping file>]
      Write the claims of a list in one commit, and print a report.
      The list has one JSON object with text values on each line: subject, kind,
      claim, how, origin and date, and optionally note, valid_from, review_by
      and different. The mapping has one line for each old subject name: the
      name, a tab, and a subject of the store. A claim that is in the store gets
      the evidence of the line. A decision or lesson needs no reason here.
      Exit 1 when a line was refused.
  fm-context.sh review <tenant>
      Print one line for each case to examine: a disputed claim, an unknown
      reason, a claim past review_by, a lesson with three sources, a pair that
      was declared different, a possible duplicate, and a damaged note.
  fm-context.sh move <tenant>/<facts|decisions>/<name> [<list file>]
      Without a list file, print the numbered pieces of an old note. With one,
      write its claims and remove the note, in one commit. Each line of the
      file has pieces, a list of piece numbers, and either the fields of an
      import line or leave_out with a reason of three words or more. The commit
      message keeps each reason. Nothing changes while one piece has no line,
      one claim is refused, or one reason has a possible secret. set does not
      write facts/ or decisions/.
  fm-context.sh find <tenant> <word>... [limit=<tokens>] [replaced=yes]
      Print the current claims of all subjects with the most words of the
      question. The limit is 500 tokens without a value. replaced=yes also
      prints replaced claims and hidden unverified claims.
  fm-context.sh search <work|personal> <text>
      Print at most six keys of the folder of the tenant: the notes and current
      claims with the most words of the text, then by key. A note counts the
      words of four or more letters or digits, also inside a longer word, but
      not in a line that get masks. A claim matches as in find, and only in the tenant of scope=. Exit 3 when
      there is no store or no folder of the tenant.
  fm-context.sh brief <tenant>/<subject> [limit=<tokens>]
      Print one line for each current claim of the subject, the disputed
      claims first. The limit is 1500 tokens without a value, at one token for
      each three bytes. "N more" counts the claims that do not fit.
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
  set writes only below the top folder that the scope= line names, and never
  below claims/.
  list prints claims only of the tenant that the scope= line names.
  A write is refused while a file below claims/ of that tenant has a change
  without a commit. A write first repairs an earlier interrupted claim write.
  The author name of each commit is the agent: the name of its FM_TASK_INBOX,
  or main-home without one. get and brief add one line with the time, the agent
  and the key to reads.log in the Git folder of the store.

Claims (docs/architecture/knowledge-base.md owns the form and the level):
  A claim is in <tenant>/claims/<subject>/<id>.md. <tenant> is work or
  personal, and it is equal to scope= for add, import, brief, find and get.
  <subject> has a note <tenant>/subjects/<subject>.md, which set makes.
  kind=   fact, decision, lesson ("When X, do Y, because Z") or question ("?").
  claim=  one sentence, 200 characters at most.
  how=    seen (needs a task: or https: origin and note="<check> => <result>"),
          told or heard.
  origin= an https: link, task:<id>/<path>, user or note:<label>.
  add refuses a claim that is equal to one in the store, a possible secret, a
  control character, a date after today, and a decision or lesson without
  "because", except a lesson with a task: origin.
  add also refuses a claim that is similar to a current claim of the subject.
  different="<id>: <reason of three words or more>" passes it: name each
  printed claim, with "|" between two of them. It never passes an equal claim.

Config, private and local, in $FM_HOME/config/context-store (or below
FM_CONFIG_OVERRIDE). Blank lines and "#" lines are ignored:
  path=<absolute path of the store repository>
  path.work=<absolute path>      the store of one tenant; a command that names
  path.personal=<absolute path>  that tenant uses it in place of path=
  scope=<work|personal|kpi>    necessary for set and each claim command

Exit status: 0 success, 1 refusal or defects, 2 incorrect usage, 3 search has
no store or no folder of the tenant.
USAGE
}

die() {
  printf 'fm-context: %s\n' "$*" >&2
  exit 1
}

die_hidden() {
  die "$2; the $1 is not shown"
}

no_store() {
  printf 'fm-context: %s\n' "$*" >&2
  exit "$NO_STORE_STATUS"
}

usage_error() {
  usage >&2
  exit 2
}

load_config() {
  local tenant=${1:-} line top own=""
  STORE=""
  SCOPE=""
  [ -f "$CONFIG_FILE" ] || no_store "no store is configured: $CONFIG_FILE does not exist"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) ;;
      path=*) STORE=${line#path=} ;;
      path.work=*|path.personal=*) [ "${line%%=*}" != "path.$tenant" ] || own=${line#*=} ;;
      scope=*) SCOPE=${line#scope=} ;;
      *) die "unknown line in $CONFIG_FILE: $line" ;;
    esac
  done < "$CONFIG_FILE"
  [ -z "$own" ] || STORE=$own
  [ -n "$STORE" ] || no_store "no path= line in $CONFIG_FILE"
  case "$STORE" in /*) ;; *) die "the store path must be absolute: $STORE" ;; esac
  [ -d "$STORE" ] || die "the store path is not a directory: $STORE"
  STORE=$(cd "$STORE" && pwd -P) || die "cannot open the store"
  [ ! -d "$STORE/.git" ] || export GIT_COMMON_DIR="$STORE/.git"
  top=$(git -C "$STORE" rev-parse --show-toplevel 2>/dev/null) || top=""
  [ "$top" = "$STORE" ] || die "the store path is not the top of a Git repository: $STORE"
  [ ! -e "$STORE/.git/commondir" ] && [ ! -L "$STORE/.git/commondir" ] ||
    die "the store repository takes its configuration from a different folder"
}

valid_key() {
  [[ $1 =~ $KEY_PATTERN ]] && [[ $1 != *.md ]]
}

refuse_links() {
  local rest=$1 walked=$STORE
  while [ -n "$rest" ]; do
    walked="$walked/${rest%%/*}"
    [ ! -L "$walked" ] || die_hidden key "symbolic link in the store path"
    case "$rest" in
      */*) rest=${rest#*/} ;;
      *) rest="" ;;
    esac
  done
}

resolve_note() {
  valid_key "$1" || die_hidden key "invalid key"
  refuse_links "$1.md"
  NOTE_FILE="$STORE/$1.md"
  [ ! -e "$NOTE_FILE" ] || [ -f "$NOTE_FILE" ] || die_hidden key "the key is not a note"
}

has_front_matter() {
  awk 'NR == 1 { if ($0 != "---") exit; next }
       $0 == "---" { closed = 1; exit }
       END { exit !closed }' "$1"
}

claims() {
  command -v python3 >/dev/null 2>&1 || die "python3 is necessary for claims"
  python3 -I -X utf8 "$CLAIMS_SCRIPT" "$@"
}

require_claim_tenant() {
  [[ $SCOPE =~ ^($CLAIM_TENANTS)$ ]] || die "a claim needs scope=work or scope=personal in $CONFIG_FILE"
  [ "$1" = "$SCOPE" ] || die_hidden tenant "the tenant is outside the scope '$SCOPE' of this home"
}

is_claim_reference() {
  [[ $1 =~ $CLAIM_KEY_PATTERN ]] || { [[ $1 =~ $SHORT_CLAIM_PATTERN ]] && [ ! -e "$STORE/$1.md" ]; }
}

record_read() {
  local git_dir
  git_dir=$(git -C "$STORE" rev-parse --absolute-git-dir) || return 0
  { printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$AGENT_NAME" "$1" >> "$git_dir/reads.log"; } 2>/dev/null || return 0
}

cmd_get() {
  local key level="" found
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage_error
  load_config "${1%%/*}"
  key=$1
  if is_claim_reference "$key"; then
    require_claim_tenant "${key%%/*}"
    found=$(claims locate "$STORE" "$key") || exit 1
    key=${found%$'\t'*}
    level=${found#*$'\t'}
  fi
  resolve_note "$key"
  if [ ! -f "$NOTE_FILE" ] && [[ $key =~ $OLD_KEY_PATTERN ]] && [ "${key%%/*}" = "$SCOPE" ]; then
    claims moved "$STORE" "$key" || exit 1
  fi
  [ -f "$NOTE_FILE" ] || die_hidden key "no note for the key"
  record_read "$key"
  local text show=(cat --)
  [[ ! $key =~ $OLD_KEY_PATTERN ]] || show=(claims mask)
  if [ "$#" -eq 1 ]; then
    [ -z "$level" ] || printf 'level: %s\n' "$level"
    "${show[@]}" "$NOTE_FILE"
    return
  fi
  [[ $2 =~ $FIELD_PATTERN ]] || die_hidden "field name" "invalid field name"
  text=$("${show[@]}" "$NOTE_FILE") || exit 1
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
  ' <<<"$text" || die_hidden "field name" "no field with this name in the note"
}

require_scope() {
  [[ $SCOPE =~ ^($TOP_FOLDERS)$ ]] \
    || die "a write needs scope=work, scope=personal or scope=kpi in $CONFIG_FILE"
  [ "${1%%/*}" = "$SCOPE" ] || die_hidden key "the key is outside the scope '$SCOPE' of this home"
}

require_valid_pairs() {
  local pair name value source_value=""
  for pair in "$@"; do
    case "$pair" in
      *$'\n'*|*$'\r'*) die "each value must be a single line" ;;
      *=*) ;;
      *) die_hidden argument "invalid field, expected <field>=<value>" ;;
    esac
    name=${pair%%=*}
    value=${pair#*=}
    [[ $name =~ $FIELD_PATTERN ]] || die_hidden "field name" "invalid field name"
    case "$name" in
      state) [[ $value =~ ^($STATES)$ ]] || die_hidden value "state must be one of ${STATES//|/, }" ;;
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
  git -C "$STORE" add -- "$1.md" >/dev/null 2>&1 \
    && git -C "$STORE" commit -q --allow-empty -m "set $1" -- "$1.md" >/dev/null 2>&1
}

restore_note() {
  if [ -n "$BACKUP_FILE" ]; then
    mv -f -- "$BACKUP_FILE" "$NOTE_FILE"
  else
    rm -f -- "$NOTE_FILE"
  fi
  git -C "$STORE" reset -q -- "$1.md" >/dev/null 2>&1
}

release_write() {
  rm -f -- "$PAIRS_FILE" "$NEW_FILE" "$BACKUP_FILE"
  fm_lock_release "$LOCK_DIR"
}

require_committed_claims() {
  local changed
  [[ $SCOPE =~ ^($CLAIM_TENANTS)$ ]] || return 0
  changed=$(git -C "$STORE" status --porcelain --ignore-submodules=all --untracked-files=all -- "$SCOPE/claims" ':(exclude,glob)**/.*' 2>/dev/null) \
    || die "cannot read the store repository"
  [ -z "$changed" ] || die "a claim changed without this script; commit or revert the change in $SCOPE/claims"
}

lock_store() {
  git_dir=$(git -C "$STORE" rev-parse --absolute-git-dir 2>/dev/null) || die "cannot read the store repository"
  LOCK_DIR="$git_dir/fm-context.lock"
  PAIRS_FILE=""
  NEW_FILE=""
  BACKUP_FILE=""
  fm_lock_acquire_wait "$LOCK_DIR" || die "cannot lock the store"
  trap release_write EXIT
  [ ! -e "$git_dir/fm-context.pending" ] || claims repair "$STORE" "$git_dir" || exit 1
  require_committed_claims
}

cmd_set() {
  local key git_dir
  [ "$#" -ge 1 ] || usage_error
  key=$1
  shift
  load_config "${key%%/*}"
  resolve_note "$key"
  require_scope "$key"
  [[ ! $key =~ $CLAIM_KEY_PATTERN ]] || die_hidden key "set does not write below claims/; use add"
  [[ ! $key =~ $OLD_KEY_PATTERN ]] || die_hidden key "set does not write facts/ or decisions/; use add"
  require_valid_pairs "$@"
  lock_store

  resolve_note "$key"
  [ ! -f "$NOTE_FILE" ] || has_front_matter "$NOTE_FILE" \
    || die_hidden key "no front matter in the note; correct the note first"
  mkdir -p -- "${NOTE_FILE%/*}" 2>/dev/null || die_hidden key "cannot create the folder of the note"
  PAIRS_FILE=$(mktemp "$git_dir/fm-context.XXXXXX") || die "cannot create a temporary file"
  NEW_FILE=$(mktemp "$NOTE_FILE.tmp.XXXXXX" 2>/dev/null) || die "cannot create a temporary file"
  if [ -f "$NOTE_FILE" ]; then
    BACKUP_FILE=$(mktemp "$git_dir/fm-context.XXXXXX") || die "cannot create a temporary file"
    cp -p -- "$NOTE_FILE" "$BACKUP_FILE" 2>/dev/null || die "cannot save the old note"
  fi
  printf '%s\n' "$@" > "$PAIRS_FILE" || die "cannot write the note"
  current_note | merge_fields "$PAIRS_FILE" > "$NEW_FILE" || die "cannot write the note"
  _fm_atomic_replace "$NEW_FILE" "$NOTE_FILE" 2>/dev/null || die "cannot write the note"
  if ! commit_note "$key"; then
    restore_note "$key"
    die "the commit failed; the store did not change"
  fi
}

cmd_add() {
  local tenant subject git_dir
  [ "$#" -ge 1 ] && [[ $1 == */* ]] || usage_error
  tenant=${1%%/*}
  subject=${1#*/}
  shift
  load_config "$tenant"
  require_claim_tenant "$tenant"
  lock_store
  claims add "$STORE" "$git_dir" "${FM_DATA_OVERRIDE:-$FM_HOME/data}" "$tenant" "$subject" "$@"
}

cmd_change() {
  local verb=$1 tenant git_dir
  shift
  [ "$#" -ge 1 ] && [[ $1 == */* ]] || usage_error
  tenant=${1%%/*}
  load_config "$tenant"
  require_claim_tenant "$tenant"
  lock_store
  claims "$verb" "$STORE" "$git_dir" "${FM_DATA_OVERRIDE:-$FM_HOME/data}" "$tenant" "$@"
}

cmd_brief() {
  local tenant subject
  [ "$#" -ge 1 ] && [[ $1 == */* ]] || usage_error
  tenant=${1%%/*}
  subject=${1#*/}
  shift
  load_config "$tenant"
  require_claim_tenant "$tenant"
  claims brief "$STORE" "$tenant" "$subject" "$@" || return
  record_read "$tenant/$subject"
}

cmd_find() {
  local tenant
  [ "$#" -ge 2 ] || usage_error
  tenant=$1
  shift
  load_config "$tenant"
  require_claim_tenant "$tenant"
  claims find "$STORE" "$tenant" "$@"
}

cmd_search() {
  local tenant with_claims=no
  [ "$#" -eq 2 ] || usage_error
  tenant=$1
  NO_STORE_STATUS=$NO_FOLDER_STATUS
  load_config "$tenant"
  [[ $tenant =~ ^($CLAIM_TENANTS)$ ]] || exit "$NO_FOLDER_STATUS"
  refuse_links "$tenant"
  [ -d "$STORE/$tenant" ] || exit "$NO_FOLDER_STATUS"
  [ "$tenant" != "$SCOPE" ] || with_claims=yes
  claims search "$STORE" "$tenant" "$with_claims" "$2"
}

cmd_import() {
  local tenant git_dir
  [ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage_error
  tenant=$1
  shift
  load_config "$tenant"
  require_claim_tenant "$tenant"
  lock_store
  claims import "$STORE" "$git_dir" "${FM_DATA_OVERRIDE:-$FM_HOME/data}" "$tenant" "$@"
}

cmd_move() {
  local key git_dir
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage_error
  load_config "${1%%/*}"
  key=$1
  [[ $key =~ $OLD_KEY_PATTERN ]] || die_hidden key "move takes a note below facts/ or decisions/"
  require_claim_tenant "${key%%/*}"
  [ "$#" -eq 1 ] || lock_store
  resolve_note "$key"
  [ -f "$NOTE_FILE" ] || die_hidden key "no note for the key"
  if [ "$#" -eq 1 ]; then
    claims pieces "$STORE" "$key"
    return
  fi
  claims move "$STORE" "$git_dir" "${FM_DATA_OVERRIDE:-$FM_HOME/data}" "${key%%/*}" "$key" "$2"
}

cmd_review() {
  [ "$#" -eq 1 ] || usage_error
  load_config "$1"
  require_claim_tenant "$1"
  claims review "$STORE" "$1"
}

cmd_list() {
  local folder
  [ "$#" -le 1 ] || usage_error
  folder=${1:-}
  load_config "${folder%%/*}"
  if [ -n "$folder" ]; then
    [[ $folder =~ $FOLDER_PATTERN ]] || die_hidden key "invalid key"
    refuse_links "$folder"
    [ -d "$STORE/$folder" ] || return 0
  fi
  (cd "$STORE" && find "./$folder" -name '.?*' -prune -o -type f -name '*.md' -print) \
    | sed 's|^\./||; s|\.md$||' \
    | awk -v pattern="$KEY_PATTERN" -v claim="$CLAIM_KEY_PATTERN" -v own="$SCOPE/claims/" \
      '$0 ~ pattern && ($0 !~ claim || index($0, own) == 1)' \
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

claim_defects_of() {
  printf '%s\n' "$CLAIM_DEFECTS" | awk -F '\t' -v key="$1" '$1 == key { print $2 }'
}

entry_defects() {
  if [ -L "$STORE/$1" ]; then
    echo "symbolic link"
  elif ! valid_key "$2"; then
    echo "invalid key or folder"
  elif [[ $2 =~ $CLAIM_KEY_PATTERN ]]; then
    claim_defects_of "$2"
  else
    note_defects "$STORE/$1"
  fi
}

cmd_check() {
  local entries path key defects claim_keys found=0
  [ "$#" -eq 0 ] || usage_error
  load_config
  entries=$(cd "$STORE" && find . -name '.?*' -prune -o \( -type l -o -type f -name '*.md' \) -print | LC_ALL=C sort) \
    || die "cannot read the store"
  CLAIM_DEFECTS=""
  claim_keys=$(printf '%s\n' "$entries" | sed -n 's|^\./\(.*\)\.md$|\1|p' | grep -E "$CLAIM_KEY_PATTERN")
  if [ -n "$claim_keys" ]; then
    CLAIM_DEFECTS=$(printf '%s\n' "$claim_keys" | claims defects "$STORE") || die "cannot read the claims"
  fi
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
  move) claims clean "${@:3}" || exit 1 ;;
  search) claims clean "${@:2:1}" || exit 1 ;;
  get|set|add|confirm|contradict|replace|brief|find|review|import|list) claims clean "${@:2}" || exit 1 ;;
esac

case "${1:-}" in
  confirm|contradict|replace) cmd_change "$@" ;;
  get|set|add|brief|find|search|review|import|move|list|check)
    verb=$1
    shift
    "cmd_$verb" "$@"
    ;;
  -h|--help) usage ;;
  *) usage_error ;;
esac
