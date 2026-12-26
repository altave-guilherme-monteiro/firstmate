#!/usr/bin/env bash
# fm-contract-check.sh - does a valid message cover this end of a worker turn?
#
# A task record with "contract=1" says that the start had a contract. The task is
# then never "off" for a missing contract.json: the end is refused.
#
# Usage:
#   FM_HOME=<home> fm-contract-check.sh [--read-only] [--no-running-job] <task-id> [-- <command>...]
#   fm-contract-check.sh -h | --help
#
#   -- <command>      a further check of a valid result, with the standard input
#                     of this call. Exit status 2 of the command refuses the end
#                     with the same count, and its standard error is the missing
#                     condition. A status of 126 or more means the command did not
#                     finish: the end is permitted as uncovered. Each other status
#                     accepts.
#   --read-only       write nothing: no count of refusals, no blocker, and no
#                     close of a blocker. For a supervisor that examines a task.
#   --no-running-job  the runtime reports that no job of the session runs.
#                     Without such a report, do not give this option.
#
# Exit status and output:
#   0  permit. The standard output has one line: permit: <type>
#        result, proof, question, blocked, wait   a message of this type covers the end
#        off         the task has no contract, or the home has no config/worker-contract
#        uncovered   permitted without a valid message. The standard error gives the reason.
#   1  refuse. The standard error gives the missing condition, the contract, and
#      the send command.
#   2  usage error.
#
# Without --read-only:
#   A refusal adds 1 to the count in state/<task-id>.contract-refusals.
#   After three refusals the end is permitted, and the status file gets the line
#   "blocked [key=contract-check]". The same occurs immediately when the worker
#   cannot correct the cause, and after an internal error.
#   A new inbox record or a covered end sets the count to 0. A covered end also
#   closes that blocker.
# With --read-only, only a covered end and "off" give the exit status 0.
#
# A proof of a contract with "examines" covers an end only when
# "bin/fm-proof.sh check" also accepts it. A refusal of that check is a refusal
# of the end. A check that did not run is a cause that the worker cannot
# correct. The script holds no file lock during that check, and the check has a
# limit of FM_PROOF_CHECK_SECONDS seconds, from 1 to 20, below the limit of the
# end hook. Each other value gives 20, so a wrong setting cannot remove or extend
# the limit, and it does not block a correct proof. A check that reaches the
# limit did not run.
#
# docs/architecture/worker-contract.md owns the rules.
# shellcheck disable=SC1091,SC2329
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
PROGRAM="$SCRIPT_DIR/fm-contract.jq"
BLOCKER_KEY='contract-check'
SCRIPT_KEYS="early-stop|$BLOCKER_KEY|skill-gate"
REFUSAL_HEAD='no valid message covers this stop'
REFUSAL_LIMIT=3
COUNT_REPORTED=$((REFUSAL_LIMIT + 1))
TEXT_MAX=300
TEXT_TAIL=200
EVIDENCE_SECONDS=${FM_PROOF_CHECK_SECONDS:-20}
[[ "$EVIDENCE_SECONDS" =~ ^([1-9]|1[0-9]|20)$ ]] || EVIDENCE_SECONDS=20
NOT_COVERED=10
UNCORRECTABLE=11
INTERNAL_ERROR='contract-check failed with an internal error'

usage() {
  sed -n '2,/^set -u$/{/^# shellcheck /d;/^#/s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
}

usage_error() {
  DECIDED=1
  usage >&2
  exit 2
}

printable() {
  local escaped
  escaped=$(printf '%s' "$1" | jq -Rsa . 2>/dev/null) || escaped="\"$1\""
  escaped=${escaped:1:${#escaped}-2}
  [ "${#escaped}" -le $((TEXT_MAX + TEXT_TAIL)) ] \
    || escaped="${escaped:0:$TEXT_MAX}...${escaped: -$TEXT_TAIL}"
  printf '%s' "$escaped"
}

status_is_safe() {
  [ ! -L "$STATUS" ] && { [ ! -e "$STATUS" ] || { [ -f "$STATUS" ] && [ -r "$STATUS" ]; }; }
}

append_status() {
  local line
  [ ! -L "$STATUS" ] && { [ ! -e "$STATUS" ] || [ -f "$STATUS" ]; } || return 1
  line=$(status_stamp_line "$1" 2>/dev/null) || line=$1
  { printf '%s\n' "$line" >> "$STATUS"; } 2>/dev/null || return 1
  [ ! -e "$CONFIG/fleet-ledger" ] \
    || "$SCRIPT_DIR/fm-fleet-ledger.sh" appended "$CONFIG" "$STATUS" >/dev/null 2>&1 || true
  fm_watcher_ring_doorbell "$STATE" "$CONFIG"
  return 0
}

blocker_is_open() {
  _fm_open_set_has "$(status_open_decisions "$STATUS")" "$BLOCKER_KEY"
}

open_blocker() {
  append_status "blocked [key=$BLOCKER_KEY]: $(printable "$1")"
}

report_internal_error() {
  ! blocker_is_open 2>/dev/null || return 0
  [[ $(tail -n 1 "$STATUS" 2>/dev/null) != *"$INTERNAL_ERROR"* ]] || return 0
  append_status "blocked [key=$BLOCKER_KEY]: $INTERNAL_ERROR"
}

print_refusal() {
  {
    printf 'refused: %s\n' "$REFUSAL_HEAD"
    printf 'missing: %s\n' "$(printable "$1")"
    printf 'contract: %q\n' "$CONTRACT"
    printf 'send: FM_HOME=%q %q %q <draft.json>\n' "$FM_HOME" "$SCRIPT_DIR/fm-message.sh" "$ID"
  } >&2
}

refuse() {
  print_refusal "$1"
  DECIDED=1
  exit 1
}

permit() {
  printf 'permit: %s\n' "$1"
  DECIDED=1
  exit 0
}

fail_open() {
  [ -z "$DECIDED" ] || return 0
  [ -z "$READ_ONLY" ] || refuse "$INTERNAL_ERROR"
  report_internal_error
  printf 'contract-check: %s\n' "$INTERNAL_ERROR" >&2
  permit uncovered
}

read_count() {
  local count='' record=''
  COUNT=0
  [ -f "$COUNT_FILE" ] || return 0
  { read -r count record < "$COUNT_FILE"; } 2>/dev/null
  [[ "$count" =~ ^[0-$COUNT_REPORTED]$ ]] && [ "$record" = "$NEWEST_RECORD" ] || return 0
  COUNT=$count
}

write_count() {
  local staged
  [ ! -d "$COUNT_FILE" ] || return 1
  staged=$(mktemp "$STATE/.$ID.contract-refusals.XXXXXX" 2>/dev/null) || return 1
  { printf '%s %s\n' "$1" "$NEWEST_RECORD" > "$staged" && mv -f "$staged" "$COUNT_FILE"; } 2>/dev/null && return 0
  rm -f -- "$staged"
  return 1
}

permit_uncovered() {
  local reason=$1
  [ -z "$READ_ONLY" ] || refuse "$reason"
  read_count
  if status_is_safe; then
    blocker_is_open || open_blocker "$reason"
  elif [ "$COUNT" -lt "$COUNT_REPORTED" ]; then
    open_blocker "$reason" && write_count "$COUNT_REPORTED"
  fi
  printf 'contract-check: %s\n' "$(printable "$reason")" >&2
  permit uncovered
}

settle_refused() {
  local reason=$1
  [ -z "$READ_ONLY" ] || refuse "$reason"
  read_count
  [ "$COUNT" -lt "$REFUSAL_LIMIT" ] \
    || permit_uncovered "permitted after $REFUSAL_LIMIT refusals: $reason"
  write_count $((COUNT + 1)) || permit_uncovered "the count of refusals cannot be written: $reason"
  refuse "$reason"
}

end_check() {
  local gap code=0
  gap=$("$@" 2>&1 >/dev/null) || code=$?
  [ "$code" -lt 126 ] || permit_uncovered "a check at the end did not finish: status $code"
  [ "$code" -eq 2 ] || return 0
  REFUSAL_HEAD='a check at the end did not pass'
  settle_refused "$gap"
}

settle_covered() {
  if [ -z "$READ_ONLY" ]; then
    [ ! -e "$COUNT_FILE" ] || write_count 0
    ! blocker_is_open || append_status "resolved [key=$BLOCKER_KEY]: a valid message covers the stop"
  fi
  permit "$1"
}

contract_is_hidden() {
  { [ -d "$DATA" ] && [ ! -x "$DATA" ]; } || { [ -d "$DATA/$ID" ] && [ ! -x "$DATA/$ID" ]; }
}

contract_is_absent() {
  [ ! -e "$CONTRACT" ] && [ ! -L "$CONTRACT" ] && ! contract_is_hidden
}

contract_is_readable() {
  [ -f "$CONTRACT" ] \
    && jq -n --slurpfile contract "$CONTRACT" -f "$PROGRAM" >/dev/null 2>&1 \
    && [ "$(jq -r '.worker' "$CONTRACT")" = "$ID" ]
}

read_message() {
  local problems
  AT=0
  problems=$(jq -n --slurpfile contract "$CONTRACT" --slurpfile message "$1" -f "$PROGRAM" 2>&1) || {
    AT=$(jq -r '.at? | numbers | floor' "$1" 2>/dev/null)
    GAP="${1##*/}: ${problems%%$'\n'*}"
    return 1
  }
  {
    read -r TYPE
    read -r AT
    read -r SEEN
    read -r KEY
    read -r HEAD
    read -r UNTIL
    read -r ON
    IFS= read -r SUMMARY
  } < <(jq -r -L "$SCRIPT_DIR" --slurpfile contract "$CONTRACT" 'include "fm-form";
    .type, .at, .seen, .key // "", .head // "", .until // "", .on // "", status_note($contract[0])' "$1")
}

is_own_line() {
  case "$1" in
    *"[at=$AT]: $2") return 0 ;;
  esac
  return 1
}

copy_matches() {
  local worktree copy='' dirty=''
  worktree=$(fm_dod_meta_value "$META" worktree)
  if ! { [ -n "$worktree" ] \
    && copy=$(git -C "$worktree" rev-parse --verify HEAD 2>/dev/null) \
    && dirty=$(git -C "$worktree" --no-optional-locks status --porcelain --untracked-files=normal 2>/dev/null); }; then
    GAP='the commit of your copy is not readable'
    return 1
  fi
  [ "$copy" = "$HEAD" ] \
    || { GAP="message.head: is not the commit of the copy, which is $copy: send the result again"; return 1; }
  [ -z "$dirty" ] \
    || { GAP='the copy has an uncommitted file: commit or remove it, then send the result again'; return 1; }
}

evidence_covers() {
  local examined output status=0
  examined=$(jq 'has("examines")' "$CONTRACT" 2>/dev/null) || examined=''
  [ "$examined" != false ] || return 0
  [ "$examined" = true ] || {
    NOT_RUN='the evidence check of your proof did not run: the contract cannot be read'
    GAP=$NOT_RUN
    return 1
  }
  output=$(fm_run_timed "$EVIDENCE_SECONDS" env FM_DATA_OVERRIDE="$DATA" \
    "$SCRIPT_DIR/fm-proof.sh" check "$ID" "$1" 2>&1) || status=$?
  case "$status" in
    0) return 0 ;;
    1) GAP="the evidence of your proof is refused: $(printf '%s\n' "$output" | grep -m 1 'refused: ')" ;;
    *)
      NOT_RUN="the evidence check of your proof did not run: ${output:-status $status}"
      GAP=$NOT_RUN
      ;;
  esac
  return 1
}

evaluation_covers() {
  local line verb
  line=$(last_crew_status_line "$STATUS" "$SCRIPT_KEYS")
  status_line_verb "$line" verb
  if ! { { [ "$verb" = 'done' ] || [ "$verb" = failed ]; } && is_own_line "$line" "$SUMMARY"; }; then
    GAP="the line of your $TYPE is not the newest line of the status file: send the $TYPE again"
    return 1
  fi
  [ "$TYPE" != result ] || [ -z "$HEAD" ] || copy_matches || return 1
  [ "$TYPE" != proof ] || evidence_covers "$1"
}

open_key_covers() {
  local own_verb=blocked line verb key keyless newest='' closed=''
  [ "$TYPE" != question ] || own_verb=needs-decision
  [ ! -f "$STATUS" ] || while IFS= read -r line || [ -n "$line" ]; do
    status_line_verb "$line" verb
    _fm_status_verb_recognized "$verb" || continue
    keyless=''
    case "$verb" in
      done|failed) closed=1; continue ;;
      "${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}"|\
      "${FM_CLASSIFY_CAPTAIN_HELD_VERB:-$FM_CLASSIFY_CAPTAIN_HELD_VERB_DEFAULT}") keyless=default ;;
    esac
    _fm_decision_key "$line" "$keyless" key && [ "$key" = "$KEY" ] || continue
    newest=$line
    [ "$verb" != "$own_verb" ] || ! is_own_line "$line" "$SUMMARY" || closed=''
  done < "$STATUS"
  status_line_verb "$newest" verb
  if ! { [ -z "$closed" ] \
    && { status_is_captain_held "$newest" || { [ "$verb" = "$own_verb" ] && is_own_line "$newest" "$SUMMARY"; }; }; }; then
    GAP="your $TYPE with the key $KEY is not open: continue the work, or send a new message"
    return 1
  fi
}

wait_covers() {
  local line end
  line=$(status_declared_wait_line "$STATUS")
  is_own_line "$line" "$SUMMARY until $UNTIL" \
    || { GAP='your wait is not the present declared wait: send the wait again'; return 1; }
  end=$(fm_utc_iso_to_epoch "$UNTIL") && [ "$end" -gt "$(date +%s)" ] \
    || { GAP="message.until: $UNTIL is in the past: send a wait with a later time"; return 1; }
  [ "$ON" != session-job ] || [ -z "$NO_RUNNING_JOB" ] \
    || { GAP='no job of the session runs: continue the work, or send a different message'; return 1; }
}

message_covers() {
  read_message "$1" || return 1
  [ "$SEEN" -ge "$NEWEST_RECORD" ] || {
    GAP="the inbox record $NEWEST_RECORD is newer than your message: read and confirm it in $(fm_task_inbox_dir "$STATE" "$ID"), then send a message"
    return 1
  }
  case "$TYPE" in
    result|proof) evaluation_covers "$1" ;;
    question|blocked) open_key_covers ;;
    wait) wait_covers ;;
    *) GAP="${1##*/}: is not a worker message"; return 1 ;;
  esac
}

examine() {
  local file newest_at=-1 reason='no message covers this stop: send a result, a question, a blocked, or a wait message'
  NOT_RUN=''
  status_is_safe || { printf 'the status file is a link or is not readable'; return "$UNCORRECTABLE"; }
  command -v jq >/dev/null 2>&1 || { printf 'jq is not installed'; return "$UNCORRECTABLE"; }
  contract_is_readable || {
    printf 'the contract is not readable: it is absent, is not JSON, has an incorrect form, or names a different task'
    return "$UNCORRECTABLE"
  }
  for file in "$DATA/$ID/result.json" "$DATA/$ID/messages"/*.json; do
    [ -f "$file" ] || continue
    file=$(fm_tenant_file "$STATE" "$ID" read "$file")
    [ -f "$file" ] || continue
    if message_covers "$file"; then
      printf '%s' "$TYPE"
      return 0
    fi
    [[ "$AT" =~ ^[0-9]{1,12}$ ]] || AT=0
    [ "$AT" -le "$newest_at" ] || { newest_at=$AT; reason=$GAP; }
  done
  [ -z "$NOT_RUN" ] || { printf '%s' "$NOT_RUN"; return "$UNCORRECTABLE"; }
  printf '%s' "$reason"
  return "$NOT_COVERED"
}

parse_arguments() {
  ID=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; DECIDED=1; exit 0 ;;
      --read-only) READ_ONLY=1 ;;
      --no-running-job) NO_RUNNING_JOB=1 ;;
      --) shift; END_CHECK=("$@"); break ;;
      -*) usage_error ;;
      *) [ -z "$ID" ] || usage_error; ID=$1 ;;
    esac
    shift
  done
  case "$ID" in
    ''|.*|*/*) usage_error ;;
  esac
}

load_libraries() {
  . "$SCRIPT_DIR/fm-classify-lib.sh" \
    && . "$SCRIPT_DIR/fm-dod-lib.sh" \
    && . "$SCRIPT_DIR/fm-watch-doorbell.sh" \
    && . "$SCRIPT_DIR/fm-timeout-lib.sh" \
    && . "$SCRIPT_DIR/fm-task-inbox-lib.sh" \
    && . "$SCRIPT_DIR/fm-tenant-lib.sh" \
    && fm_tenant_guard_home "$STATE"
}

main() {
  local next outcome code
  DECIDED=''
  READ_ONLY=''
  NO_RUNNING_JOB=''
  END_CHECK=()
  parse_arguments "$@"
  CONTRACT="$DATA/$ID/contract.json"
  STATUS="$STATE/$ID.status"
  META="$STATE/$ID.meta"
  COUNT_FILE="$STATE/$ID.contract-refusals"
  NEWEST_RECORD=0
  [ -e "$CONFIG/worker-contract" ] || permit off
  ! contract_is_absent || grep -qx 'contract=1' "$META" 2>/dev/null || permit off
  trap fail_open EXIT
  load_libraries || exit
  CONTRACT=$(fm_tenant_record "$DATA" "$ID" contract.json)
  next=$(fm_task_inbox_next_seq "$(fm_task_inbox_dir "$STATE" "$ID")") \
    || { [ "$?" -eq 1 ] || exit; permit_uncovered 'the inbox is not readable'; }
  NEWEST_RECORD=$((10#$next - 1))
  ! contract_is_absent || settle_refused 'contract.json of this task is gone'
  outcome=$(examine)
  code=$?
  case "$code" in
    0)
      [ "$outcome" != result ] || [ "${#END_CHECK[@]}" -eq 0 ] || end_check "${END_CHECK[@]}"
      settle_covered "$outcome"
      ;;
    "$NOT_COVERED") settle_refused "$outcome" ;;
    "$UNCORRECTABLE") permit_uncovered "$outcome" ;;
    *) exit ;;
  esac
}

main "$@"
