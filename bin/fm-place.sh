#!/usr/bin/env bash
# fm-place.sh - choose the machine for one new ship or scout, and record why.
#
# Usage:
#   fm-place.sh <task-id> [--tenant <tenant>] [--machine <name> --reason <text>]
#               -- <project> [<other arguments of fm-spawn.sh>]
#   fm-place.sh answer <task-id> -- <project> [<other arguments>]
#
# The first form reads config/machines (docs/configuration.md "Machines" owns the
# file and the order). It asks each machine in that order, and it stops at the
# first one that accepts the task. Local, the question is "fm-spawn.sh --check".
# For a different machine, it is "fm-place.sh answer" through bin/fm-on.sh, with
# the brief and the contract of the task on standard input.
#
# The brief goes only to a machine that the file permits for the tenant of the
# task. The tenant comes from --tenant (here or for fm-spawn.sh), from
# record.tenant or item of data/<task-id>/contract.json, and from --item. All
# present values must be equal. Without a tenant, only the local machine is asked.
#
# --machine asks one machine only, and --reason says why the lead wants it. The
# permission and the check stay.
#
# <project> must be projects/<name>, because each home has its own path.
#
# The result is one JSON line on standard output, and the same line in
# data/<task-id>/place.json:
#   schema "fm-place.v1", at, task, tenant, in_use, machine, reason, examined[]
#   examined[]: machine, answer, why, and start_check when the answer is "yes"
#   answer: yes, refused, deferred, no-answer, not-permitted, or not-examined
# Exit 0: a machine is selected. Exit 75: none now, but one or more deferred the
# task or gave no answer. Exit 1: none, or a refusal of the call. Exit 2: usage.
#
# It starts nothing and reserves nothing: the later start runs all checks again.
#
# The second form runs on the other machine. It makes data/<task-id>/ for the
# duration of "fm-spawn.sh --check=machine" and removes it. It refuses a task
# name that the home already has.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
export FM_HOME
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
MACHINES="$CONFIG/machines"
EXIT_LATER=75
EXIT_NO_CONNECTION=255

die() { printf 'error: %s\n' "$1" >&2; exit "${2:-1}"; }
usage() { sed -n '2,/^set -/p' "$0" | sed -e '/^set -/d' -e 's/^# \{0,1\}//'; }

require_task_id() {
  case "$1" in ''|-*|.*|*[!A-Za-z0-9._-]*) die "not a task name: $1" 2 ;; esac
}

require_spawn_arguments() {
  local argument
  case "${1:-}" in
    projects/*/*|projects/|projects/.*) die "the project must be projects/<name>: $1" 2 ;;
    projects/*) ;;
    *) die "the project must be projects/<name>: ${1:-}" 2 ;;
  esac
  for argument in "$@"; do
    case "$argument" in
      --check|--check=*|--relaunch|--secondmate) die "$argument does not belong to a choice of a machine" 2 ;;
    esac
  done
}

answer() {
  local id=$1 payload
  folder="$DATA/$id"
  shift
  [ ! -e "$folder" ] && [ ! -L "$folder" ] && [ ! -e "$STATE/$id.meta" ] ||
    die "this home already has a task $id"
  payload=$(jq -ce 'select((.brief | type) == "string" and (.contract | type | IN("string", "null")))') ||
    die "the brief of $id did not arrive"
  umask 077
  mkdir "$folder"
  trap 'rm -f -- "$folder/brief.md" "$folder/contract.json"; rmdir -- "$folder"' EXIT
  trap 'exit 1' HUP INT TERM
  printf '%s' "$payload" | jq -j '.brief' > "$folder/brief.md"
  printf '%s' "$payload" | jq -e '.contract == null' >/dev/null ||
    printf '%s' "$payload" | jq -j '.contract' > "$folder/contract.json"
  "$SCRIPT_DIR/fm-spawn.sh" "$id" "$@" --check=machine </dev/null
}

ordered_machines() {
  awk '
    function bad(text) { printf "error: line %d of config/machines: %s\n", NR, text > "/dev/stderr"; failed = 1; exit 1 }
    /^[[:space:]]*(#|$)/ { next }
    $1 == "in-use" {
      if (NF != 2) bad("in-use needs one name")
      if (use != "") bad("in-use is there two times")
      use = $2; next
    }
    $1 == "machine" {
      if (NF < 4 || NF > 5 || (NF == 5 && $5 != "last")) bad("the form is: machine <name> <local|route> <tenant[,tenant]> [last]")
      if ($2 !~ /^[a-z0-9][a-z0-9-]*$/ || $2 == "none") bad("not a machine name: " $2)
      if ($3 !~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/) bad("not a route: " $3)
      if ($4 !~ /^[a-z0-9-]+(,[a-z0-9-]+)*$/) bad("not a list of tenants: " $4)
      if ($2 in line) bad("the machine is there two times: " $2)
      if ($3 == "local" && ++locals > 1) bad("only one machine is local")
      if (NF == 5) { if (final != "") bad("only one machine is last"); final = $2 }
      line[$2] = $2 " " $3 " " $4; order[++count] = $2; next
    }
    { bad("unknown name: " $1) }
    END {
      if (failed) exit 1
      if (use == "" || (use != "none" && !(use in line))) { print "error: config/machines needs in-use with the name of a machine or none" > "/dev/stderr"; exit 1 }
      if (locals != 1) { print "error: config/machines needs one local machine" > "/dev/stderr"; exit 1 }
      print use
      for (i = 1; i <= count; i++) if (order[i] != use && order[i] != final) print line[order[i]]
      if (use != "none" && use != final) print line[use]
      if (final != "") print line[final]
    }' "$MACHINES"
}

add_tenant() {
  [ -n "$1" ] || return 0
  [ -z "$TENANT" ] || [ "$TENANT" = "$1" ] || die "the task names two tenants: $TENANT and $1"
  TENANT=$1
}

item_tenant() {
  case "$1" in */items/*) printf '%s\n' "${1%%/*}" ;; esac
}

read_tenant() {
  local previous='' argument
  for argument in "$@"; do
    case "$previous" in
      --tenant) add_tenant "$argument" ;;
      --item) add_tenant "$(item_tenant "$argument")" ;;
    esac
    case "$argument" in
      --tenant=*) add_tenant "${argument#*=}" ;;
      --item=*) add_tenant "$(item_tenant "${argument#*=}")" ;;
    esac
    previous=$argument
  done
  if [ -n "$CONTRACT" ]; then
    add_tenant "$(jq -r '.record.tenant? // "" | strings' <<< "$CONTRACT")"
    add_tenant "$(item_tenant "$(jq -r '.item? // "" | strings' <<< "$CONTRACT")")"
  fi
}

ask() {
  local route=$1
  shift
  if [ "$route" = local ]; then
    "$SCRIPT_DIR/fm-spawn.sh" "$ID" "$@" --check </dev/null
  else
    jq -cn --rawfile brief "$DATA/$ID/brief.md" --arg contract "$CONTRACT" \
      '{brief: $brief, contract: (if $contract == "" then null else $contract end)}' |
      "$SCRIPT_DIR/fm-on.sh" --stdin "$route" fm-place.sh answer "$ID" -- "$@"
  fi
}

examined() {
  local name=$1 answer=$2 why=$3 start_check=${4:-null}
  EXAMINED=$(jq -c --arg machine "$name" --arg answer "$answer" --arg why "$why" --argjson start_check "$start_check" \
    '. + [{machine: $machine, answer: $answer, why: $why[0:300]}
      + (if $start_check == null then {} else {start_check: $start_check} end)]' <<< "$EXAMINED")
}

examine() {
  local name=$1 route=$2 tenants=$3 status=0 output why
  shift 3
  if [ -n "$SELECTED" ]; then
    examined "$name" not-examined "$SELECTED is before it in the order and accepts the task"
    return
  fi
  if [ -n "$REQUESTED" ] && [ "$name" != "$REQUESTED" ]; then
    examined "$name" not-examined "the lead requested $REQUESTED"
    return
  fi
  if [ -z "$TENANT" ] && [ "$route" != local ]; then
    examined "$name" not-permitted "the task names no tenant, so its brief stays on the local machine"
    return
  fi
  case ",$tenants," in
    *,"$TENANT",*) ;;
    *) [ -z "$TENANT" ] || { examined "$name" not-permitted "config/machines does not permit $TENANT there"; return; } ;;
  esac
  output=$(ask "$route" "$@" 2>"$ERRORS") || status=$?
  why=$(grep -m1 -E '^(error|deferred):' "$ERRORS" || head -n 1 "$ERRORS")
  if [ "$status" -eq 0 ] && output=$(jq -ce 'select(.schema == "fm-start-check.v1")' <<< "$output" 2>/dev/null); then
    SELECTED=$name
    examined "$name" yes "it is the first machine in the order that accepts the task" "$output"
    return
  fi
  case "$status" in
    0) examined "$name" no-answer "the check gave no record" ;;
    "$EXIT_LATER") examined "$name" deferred "$why" ;;
    "$EXIT_NO_CONNECTION") examined "$name" no-answer "${why:-the machine is offline or the connection stopped}" ;;
    *) examined "$name" refused "${why:-the check ended with status $status}" ;;
  esac
}

choose() {
  local in_use name route tenants list record
  [ -f "$MACHINES" ] || die "no list of machines: config/machines"
  [ -f "$DATA/$ID/brief.md" ] || die "task $ID has no brief"
  CONTRACT=''
  [ ! -f "$DATA/$ID/contract.json" ] || CONTRACT=$(jq -ce objects "$DATA/$ID/contract.json" 2>/dev/null) ||
    die "the contract of $ID cannot be read"
  list=$(ordered_machines) || exit 1
  read_tenant "$@"
  in_use=${list%%$'\n'*}
  list=${list#*$'\n'}
  [ -z "$REQUESTED" ] || awk -v name="$REQUESTED" '$1 == name { found = 1 } END { exit !found }' <<< "$list" ||
    die "config/machines has no machine $REQUESTED"
  EXAMINED='[]'
  SELECTED=''
  ERRORS=$(mktemp "${TMPDIR:-/tmp}/fm-place.XXXXXX")
  trap 'rm -f -- "$ERRORS"' EXIT
  while read -r name route tenants <&3; do
    examine "$name" "$route" "$tenants" "$@"
  done 3<<< "$list"
  record=$(jq -cn --arg task "$ID" --arg tenant "$TENANT" --arg in_use "$in_use" --arg machine "$SELECTED" \
    --arg reason "$REASON" --argjson examined "$EXAMINED" --argjson at "$(date +%s)" '
    def text: if . == "" then null else . end;
    {schema: "fm-place.v1", at: $at, task: $task, tenant: ($tenant | text), in_use: $in_use,
      machine: ($machine | text), reason: ($reason | text), examined: $examined}')
  printf '%s\n' "$record" > "$DATA/$ID/.place.json.$$"
  mv -f -- "$DATA/$ID/.place.json.$$" "$DATA/$ID/place.json"
  printf '%s\n' "$record"
  [ -z "$SELECTED" ] || return 0
  printf '%s\n' "$record" | jq -r '.examined[] | "\(.machine): \(.answer): \(.why)"' >&2
  jq -e 'any(.[]; .answer | IN("deferred", "no-answer"))' <<< "$EXAMINED" >/dev/null || return 1
  return "$EXIT_LATER"
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  answer)
    [ "$#" -ge 4 ] && [ "$3" = -- ] || { usage >&2; exit 2; }
    require_task_id "$2"
    require_spawn_arguments "${@:4}"
    answer "$2" "${@:4}"
    exit
    ;;
esac

ID=${1:-}
require_task_id "$ID"
shift
TENANT=''
REQUESTED=''
REASON=''
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
  [ "$#" -ge 2 ] && [ -n "$2" ] || die "$1 needs a value" 2
  case "$1" in
    --tenant) TENANT=$2 ;;
    --machine) REQUESTED=$2 ;;
    --reason) REASON=$2 ;;
    *) die "unknown argument: $1" 2 ;;
  esac
  shift 2
done
[ "${1:-}" = -- ] || { usage >&2; exit 2; }
shift
[ -z "$REQUESTED$REASON" ] || { [ -n "$REQUESTED" ] && [ -n "$REASON" ]; } || die "--machine and --reason belong together" 2
require_spawn_arguments "$@"
choose "$@"
