#!/usr/bin/env bash
# fm-worker-stop.sh - the one end command of a worker with a contract.
#
# Usage:
#   fm-worker-stop.sh install <settings.json> <task-id> <busy-gen> [<gate arguments>]
#   <Stop hook JSON on stdin> | fm-worker-stop.sh hook <task-id> <busy-gen> [<gate arguments>]
#   fm-worker-stop.sh -h | --help
#
# <gate arguments> are <state-dir> <copy> <status-file> <spec> [<skill-list>] of
# "fm-skill-gate.sh hook".
#
# install replaces the Stop hooks of the settings with this one command, with the
# present FM_HOME and its state, data, and config folders.
#
# hook asks bin/fm-contract-check.sh whether a message covers the end. The skill
# gate examines a result, with the same count of refusals. For each other end with
# the home setting, it runs after the check and examines only an open done line,
# with its own count. Without the home setting, the skill gate runs as it does for
# a task without a contract.
# A refused end records busy and exits 2. Each other end records idle, touches
# state/<task-id>.turn-ended, and exits 0, also after an error of a check.
# A check that does not finish in FM_WORKER_STOP_SECONDS seconds, from 1 to 25,
# is stopped, so the record is written before the limit of the hook. The end is
# then permitted, and the status file gets "blocked [key=contract-check]". The
# same occurs when the gate that runs after the check reaches its limit of
# refusals. No further line is added while that key is open.
#
# docs/architecture/worker-contract.md owns the rules.
# shellcheck disable=SC1091
set -u

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SCRIPT_DIR=${SELF%/*}
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
CHECK_SECONDS=${FM_WORKER_STOP_SECONDS:-25}
[[ "$CHECK_SECONDS" =~ ^([1-9]|1[0-9]|2[0-5])$ ]] || CHECK_SECONDS=25
. "$SCRIPT_DIR/fm-timeout-lib.sh"
. "$SCRIPT_DIR/fm-classify-lib.sh"

usage() {
  sed -n '2,/^set -u$/{/^set -u$/d;/^# shellcheck /d;s/^# \{0,1\}//;p;}' "$SELF"
}

quote() {
  printf "'%s'" "${1//\'/\'\\\'\'}"
}

install_hook() {
  local settings=$1 command argument
  shift
  command="FM_HOME=$(quote "$FM_HOME") FM_STATE_OVERRIDE=$(quote "$STATE")"
  command+=" FM_DATA_OVERRIDE=$(quote "$DATA") FM_CONFIG_OVERRIDE=$(quote "$CONFIG") $(quote "$SELF") hook"
  for argument in "$@"; do
    command+=" $(quote "$argument")"
  done
  jq --arg command "$command" '.hooks.Stop = [{hooks: [{type: "command", command: $command, timeout: 30}]}]' \
    "$settings" >"$settings.end" && mv "$settings.end" "$settings"
}

record() {
  "$SCRIPT_DIR/fm-busy-event.sh" apply "$STATE" "$ID" "$1" --gen "$GEN" --source claude-hook --event "$2" \
    >/dev/null 2>&1 || true
}

open_blocker() {
  local status="$STATE/$ID.status"
  [ ! -L "$status" ] || return 0
  ! _fm_open_set_has "$(status_open_decisions "$status")" contract-check || return 0
  printf 'blocked [key=contract-check] [at=%s]: %s\n' "$(date +%s)" "$1" >>"$status"
}

refuse() {
  record busy stop-refused
  printf '%s\n' "$1" >&2
  exit 2
}

run_hook() {
  local input verdict gap code=0 gate_code=0 only_done=''
  local -a gate=() check=()
  ID=$1 GEN=$2
  shift 2
  input=$(cat)
  check=("$SCRIPT_DIR/fm-contract-check.sh" "$ID")
  if [ "$#" -gt 0 ]; then
    gate=("$SCRIPT_DIR/fm-skill-gate.sh" hook "$@")
    check+=(-- env FM_SKILL_GATE_COUNTED_BY_CALLER=1 "${gate[@]}")
  fi
  verdict=$(printf '%s' "$input" | fm_run_timed "$CHECK_SECONDS" "${check[@]}" 2>&1) || code=$?
  [ "$code" -ne 1 ] || refuse "$verdict"
  if [ "${#gate[@]}" -gt 0 ] && ! printf '%s\n' "$verdict" | grep -qx 'permit: result'; then
    printf '%s\n' "$verdict" | grep -qx 'permit: off' || only_done=1
    gap=$(printf '%s' "$input" | fm_run_timed "$CHECK_SECONDS" env FM_SKILL_GATE_GIVE_UP_STATUS=3 \
      FM_SKILL_GATE_ONLY_OPEN_DONE="$only_done" "${gate[@]}" 2>&1 >/dev/null) || gate_code=$?
    [ "$gate_code" -ne 2 ] || refuse "$gap"
  fi
  [ "$gate_code" -ne 3 ] || open_blocker 'the end was permitted with no review: the skill gate reached its limit'
  case "$code:$gate_code" in
    0:0|0:3) ;;
    124:*|*:124) open_blocker "the end check did not finish in $CHECK_SECONDS seconds" ;;
    *) open_blocker "the end check failed with status $code, and the skill gate with status $gate_code" ;;
  esac
  touch "$STATE/$ID.turn-ended"
  record idle stop
  exit 0
}

case "${1:-}" in
  -h|--help) usage ;;
  install)
    [ "$#" -ge 4 ] || { usage >&2; exit 1; }
    shift
    install_hook "$@"
    ;;
  hook)
    [ "$#" -ge 3 ] || { usage >&2; exit 1; }
    shift
    run_hook "$@"
    ;;
  *)
    usage >&2
    exit 1
    ;;
esac
