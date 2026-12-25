#!/usr/bin/env bash
# fm-home-move.sh - copy or move the permanent agents to another machine.
#
# Usage: fm-home-move.sh sync|update|copy|move <target>
#        fm-home-move.sh cancel
#
# <target> is the folder of the Orchestrator home on the other side:
#   <ssh name>:<absolute folder>, or <absolute folder> on this machine.
# The local lead homes and the context stores keep their position relative to it.
# FM_HOME names the Orchestrator home here. docs/architecture/home-move.md owns
# the design, the items that do not move, and the limits.
#
#   sync    Copy all to a locked reserve. The agents here can continue.
#   update  Copy only the code, skills, and hooks to a locked copy.
#   copy    Make a locked copy that is equal. No agent here can run.
#   move    Lock the homes here, copy, compare, and open the homes there. A move
#           that stopped continues with the same command.
#   cancel  End a move that did not finish, and open the homes here again.
#
# Run copy, move, and cancel in a terminal without an agent, because the session
# of the Orchestrator must be closed. The script starts no agent and no timer.
#
# A home with state/.home-locked starts no session and no worker. The script
# writes only into an absent folder, an empty folder, or a locked copy with the
# same state/.home-id. copy and move keep each replaced or removed file of the
# other side in <home>.replaced/<time>/. A context store outside the homes has no
# lock, so sync also keeps its replaced files, in <store>.replaced/<time>/.
#
# Exit 0: complete. Exit 1: refused or stopped, with the reason. Exit 2: usage.
set -euo pipefail
export LC_ALL=C
unset FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
. "$SCRIPT_DIR/fm-secondmate-parent-lib.sh"

LOCK=state/.home-locked
ID=state/.home-id
PATH_FORM='^(/[A-Za-z0-9._~+@%-]+)+$'
CONNECT=(ssh -o BatchMode=yes -o ConnectTimeout=10 -o ForwardAgent=no)
EXIT_FILES_VANISHED=24
CREDENTIALS=(--exclude=.env --exclude=.env.local --exclude='/config/*token*' --exclude='/config/*.env')
ONE_MACHINE=(--exclude="/$LOCK" --exclude='/state/.lock' --exclude='/state/.lock-*' --exclude='/state/.lock.*'
  --exclude='/state/*.lock' --exclude='/state/*.lock.*' --exclude='/state/.watch-arm-output.*'
  --exclude='/state/*.herdr-presentation' --exclude='/state/.supervision-host*'
  --exclude='/state/.afk-daemon-terminal*' --exclude='/state/*.pr-poll-registration')
RECORDS=(--exclude=/data --exclude=/state --exclude=/config --exclude=/projects)

die() { printf 'error: %s\n' "$1" >&2; exit "${2:-1}"; }
usage() { sed -n '2,/^set -/p' "$0" | sed -e '/^set -/d' -e 's/^# \{0,1\}//'; }

there() {
  if [ -z "$HOST" ]; then
    bash -c "$1" there "${@:2}"
  else
    "${CONNECT[@]}" "$HOST" "bash -c $(printf '%q ' "$1" there "${@:2}")" </dev/null
  fi
}

read_target() {
  HOST=''
  TARGET=$1
  case "$1" in
    /*) ;;
    *:/*) HOST=${1%%:*}; TARGET=${1#*:} ;;
    *) die "the target must be <ssh name>:<absolute folder> or <absolute folder>: $1" 2 ;;
  esac
  [ -z "$HOST" ] || [[ "$HOST" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]*$ ]] || die "not an ssh name: $HOST" 2
  [[ "$TARGET" =~ $PATH_FORM ]] && case "$TARGET/" in */./*|*/../*) false ;; esac || die "not a clear absolute folder: $TARGET" 2
}

folder_there() {
  local relative=$1 folder=$TARGET
  while [ "${relative#../}" != "$relative" ]; do
    [ -n "$folder" ] || die "the target has no place for $1"
    relative=${relative#../}
    folder=${folder%/*}
  done
  printf '%s/%s\n' "$folder" "$relative"
}

add_folder() {
  local place
  place=$(folder_there "$(fm_secondmate_parent_relative "$MAIN" "$1")") || exit 1
  FOLDERS+=("$1")
  PLACES+=("$place")
}

is_in_a_home() {
  local home
  for home in "${FOLDERS[@]}"; do
    case "$1/" in "$home"/*) return 0 ;; esac
  done
  return 1
}

require_apart() {
  local one two
  for one in "${FOLDERS[@]}"; do
    for two in "${FOLDERS[@]}"; do
      [ "$one" = "$two" ] || case "$one/" in "$two"/*) die "$one is inside $two; the script cannot copy that" ;; esac
    done
  done
}

read_homes() {
  local line folder
  FOLDERS=("$MAIN")
  PLACES=("$TARGET")
  REMOTE_LEADS=''
  while IFS= read -r line; do
    case "$line" in '- '*) ;; *) continue ;; esac
    secondmate_registry_parse_line "$line" || die "data/secondmates.md has a line that is not clear: ${SECONDMATE_REGISTRY_ERROR:-$line}"
    if [ -n "$SECONDMATE_REGISTRY_HOST" ]; then
      REMOTE_LEADS="$REMOTE_LEADS $SECONDMATE_REGISTRY_ID"
      continue
    fi
    folder=$(cd "$SECONDMATE_REGISTRY_HOME" 2>/dev/null && pwd -P) || die "the home of the lead $SECONDMATE_REGISTRY_ID is absent"
    add_folder "$folder"
  done < <(cat "$MAIN/data/secondmates.md" 2>/dev/null)
  HOMES=${#FOLDERS[@]}
  while IFS= read -r line; do
    folder=$(cd "${line#path=}" 2>/dev/null && pwd -P) || die "the context store is absent: ${line#path=}"
    is_in_a_home "$folder" || add_folder "$folder"
  done < <(for folder in "${FOLDERS[@]}"; do grep -h '^path=' "$folder/config/context-store" 2>/dev/null || true; done | sort -u)
  require_apart
}

correct_paths() {
  FM_HOME="$1" "$SCRIPT_DIR/fm-home-paths.sh" || die "the recorded paths of $1 need a correction first"
}

lock_text() { cat "$MAIN/$LOCK" 2>/dev/null || true; }

write_locks() {
  local index
  for ((index = 0; index < HOMES; index++)); do
    printf '%s\n' "$1" > "${FOLDERS[index]}/$LOCK"
  done
}

remove_locks() {
  local index
  for ((index = HOMES - 1; index >= 0; index--)); do rm -f "${FOLDERS[index]}/$LOCK"; done
}

reason_not_quiet() {
  local index folder meta pid
  for ((index = 0; index < HOMES; index++)); do
    folder=${FOLDERS[index]}
    case "$(FM_HOME="$folder" FM_STATE_OVERRIDE="$folder/state" "$SCRIPT_DIR/fm-lock.sh" status)" in
      *held*|*unreadable*) printf 'an agent session is open in %s\n' "$folder"; return ;;
    esac
    pid=$(cat "$folder/state/.watch.lock/pid" 2>/dev/null) || pid=
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      printf 'the monitoring of %s still runs\n' "$folder"
      return
    fi
    for meta in "$folder"/state/*.meta; do
      [ -f "$meta" ] || continue
      grep -q '^kind=secondmate$' "$meta" || { printf 'the worker %s of %s still has a record\n' "$(basename "$meta" .meta)" "$folder"; return; }
    done
  done
}

require_quiet() {
  local reason
  reason=$(reason_not_quiet)
  [ -z "$reason" ] || { [ -z "${1:-}" ] || remove_locks; die "$reason"; }
}

make_home_id() {
  local index
  [ -s "$MAIN/$ID" ] || od -An -N16 -tx1 /dev/urandom | tr -d ' \n' > "$MAIN/$ID"
  HOME_ID=$(cat "$MAIN/$ID")
  for ((index = 1; index < HOMES; index++)); do printf '%s' "$HOME_ID" > "${FOLDERS[index]}/$ID"; done
}

state_there() {
  there '
    if [ ! -e "$1" ] || { [ -d "$1" ] && [ -z "$(ls -A "$1")" ]; }; then echo new
    elif [ -f "$1/$2" ] && [ "$(cat "$1/$3" 2>/dev/null)" = "$4" ]; then echo copy
    else echo other; fi' "$1" "$LOCK" "$ID" "$HOME_ID"
}

require_places() {
  local index answer main_answer=''
  for ((index = 0; index < ${#PLACES[@]}; index++)); do
    answer=$(state_there "${PLACES[index]}") || die "no answer from the target ${HOST:-here}"
    [ "$index" -ne 0 ] || main_answer=$answer
    case "$answer" in
      copy) ;;
      new) [ "$1" != update ] || die "there is no copy to update at ${PLACES[index]}" ;;
      *) [ "$index" -ge "$HOMES" ] && [ "$main_answer" = copy ] ||
        die "${PLACES[index]} is in use or belongs to other homes; nothing was written there" ;;
    esac
  done
}

lock_places() {
  local index
  for ((index = 0; index < HOMES; index++)); do
    there 'umask 077; mkdir -p "$1/state" && printf "%s\n" "$5" > "$1/$2" && printf "%s" "$4" > "$1/$3"' \
      "${PLACES[index]}" "$LOCK" "$ID" "$HOME_ID" "copy of $(uname -n):$MAIN" || die "the target ${HOST:-here} cannot be locked"
  done
}

transfer() {
  local index=$1
  shift
  rsync ${REMOTE_SHELL[@]+"${REMOTE_SHELL[@]}"} --no-specials --no-devices --delete "${CREDENTIALS[@]}" "${ONE_MACHINE[@]}" "$@" \
    -- "${FOLDERS[index]}/" "${HOST:+$HOST:}${PLACES[index]}/"
}

copy_folders() {
  local index status stamp count=${#FOLDERS[@]}
  local -a more
  stamp=$(date +%Y%m%dT%H%M%S)
  [ "$1" != update ] || count=$HOMES
  for ((index = 0; index < count; index++)); do
    more=()
    [ "$1" != update ] || more=("${RECORDS[@]}")
    if [ "$1" = copy ] || [ "$1" = move ] || [ "$index" -ge "$HOMES" ]; then
      more=(--backup "--backup-dir=${PLACES[index]}.replaced/$stamp")
    fi
    there 'mkdir -p "$1"' "${PLACES[index]}"
    status=0
    transfer "$index" -a ${more[@]+"${more[@]}"} || status=$?
    [ "$status" -eq 0 ] || { [ "$1" = sync ] && [ "$status" -eq "$EXIT_FILES_VANISHED" ]; } ||
      die "the copy of ${FOLDERS[index]} stopped (rsync $status)"
  done
}

compare_folders() {
  local index different
  for ((index = 0; index < ${#FOLDERS[@]}; index++)); do
    different=$(transfer "$index" -rlpc --omit-dir-times --dry-run --itemize-changes) || die "the comparison of ${FOLDERS[index]} stopped"
    [ -z "$different" ] || die "${PLACES[index]} is different: $(head -n 5 <<< "$different")"
  done
}

open_places() {
  local index
  for ((index = HOMES - 1; index >= 0; index--)); do
    there 'rm -f "$1"' "${PLACES[index]}/$LOCK" || die "the target ${HOST:-here} is complete but still locked; use the same command again"
  done
}

require_same_code() {
  local index commit
  commit=$(git -C "$MAIN" rev-parse HEAD) || die "$MAIN has no version"
  for ((index = 1; index < HOMES; index++)); do
    [ "$(git -C "${FOLDERS[index]}" rev-parse HEAD)" = "$commit" ] ||
      die "${FOLDERS[index]} has a different version than $MAIN; run bin/fm-update.sh first"
  done
}

print_owed() {
  local index
  for ((index = 0; index < HOMES; index++)); do
    (cd "${FOLDERS[index]}" && find . \( -name node_modules -o -name .git \) -prune -o -type f \
      \( -name .env -o -name .env.local -o -path './config/*token*' -o -path './config/*.env' \) -print) |
      sed "s#^\.#not copied, write it again: ${PLACES[index]}#"
  done
  [ -z "$REMOTE_LEADS" ] || printf 'leads on other computers, make their connections there:%s\n' "$REMOTE_LEADS"
  [ "$TARGET" = "$MAIN" ] || printf 'correct the folders in config/context-store of each home there\n'
}

run_move() {
  local text="moving $1"
  case "$(lock_text)" in
    "moved $1")
      [ "$(state_there "$TARGET")" = copy ] || die "the move to $1 is complete; move back from there"
      open_places
      return
      ;;
    ''|"$text") ;;
    *) die "this home is locked: $(lock_text)" ;;
  esac
  require_quiet
  require_places move
  write_locks "$text"
  require_quiet unlock
  lock_places
  copy_folders move
  compare_folders
  write_locks "moved $1"
  open_places
}

run_cancel() {
  case "$(lock_text)" in
    'moving '*) remove_locks; echo 'the homes here are open again; the other side stays locked' ;;
    '') die 'no move is open' ;;
    *) die "this home is locked: $(lock_text)" ;;
  esac
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  sync|update|copy|move) [ "$#" -eq 2 ] || { usage >&2; exit 2; } ;;
  cancel) [ "$#" -eq 1 ] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac

MAIN=$(cd "${FM_HOME:-$SCRIPT_DIR/..}" && pwd -P)
[ ! -e "$MAIN/.fm-secondmate-home" ] || die 'run this in the Orchestrator home, not in the home of a lead'
[ -d "$MAIN/state" ] || die "not a home: $MAIN"
read_target "${2:-$MAIN}"
if [ "$1" = cancel ]; then
  read_homes
  run_cancel
  exit
fi
[ -n "$HOST" ] || [ "$TARGET" != "$MAIN" ] || die 'the target is this home' 2
command -v rsync >/dev/null 2>&1 || die 'rsync is not installed'
REMOTE_SHELL=()
[ -z "$HOST" ] || REMOTE_SHELL=(-e "${CONNECT[*]}")
[ "$1" = move ] || [ -z "$(lock_text)" ] || die "this home is locked: $(lock_text)"
correct_paths "$MAIN"
read_homes
for ((home = 1; home < HOMES; home++)); do correct_paths "${FOLDERS[home]}"; done
make_home_id
case "$1" in
  move) run_move "$2" ;;
  copy) require_quiet; require_places copy; lock_places; copy_folders copy; compare_folders ;;
  update) require_places update; require_same_code; copy_folders update ;;
  sync) require_places sync; lock_places; copy_folders sync ;;
esac
print_owed
if [ "$1" = move ]; then
  printf 'complete: the homes are open at %s. Log in there, and start the Orchestrator in that folder. The homes here are locked.\n' "$2"
else
  printf 'complete: %s at %s. That copy is locked.\n' "$1" "$2"
fi
