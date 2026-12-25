#!/usr/bin/env bash
# fm-message.sh - send one message of a task contract.
#
# Usage:
#   FM_HOME=<home> fm-message.sh <task-id> <draft.json>
#   fm-message.sh -h | --help
#
# The draft is one JSON object with "type" and the fields of that type.
#   worker: question, blocked, wait, result, or proof, each with "summary"
#   lead:   answer, change, fix-list, or stop
# The script adds schema, worker, and contract, and for a worker message at and
# seen, and it checks the message with bin/fm-contract.jq.
# A result and a proof need "lesson" (docs/architecture/event-record.md). An
# evidence path of a lesson must be a file in data/<task-id>/.
# A proof of a contract with "examines" must also pass "bin/fm-proof.sh check",
# after the form check and before the script writes. Its status line starts
# with "proof <verdict>:". A refusal of that check, and a check that did not
# run, send nothing. The script holds no file lock during that check, and the
# check has a limit of FM_PROOF_CHECK_SECONDS seconds, from 1 to 20. Each other
# value gives 20, so a wrong setting cannot remove or extend the limit, and it
# does not block a correct proof. A check that reaches the limit did not run.
# A worker message becomes a message file and then one status line.
# A lead message becomes one inbox record through bin/fm-send.sh, and it needs
# FM_HOME. An answer also closes its question or blocker with --resolve-key.
# A change also has "new_contract", the complete new contract. The script sets
# its version, computes "changed", keeps the old contract as
# data/<task-id>/contract.v<number>.json, and writes the new one before it
# sends the record.
# docs/architecture/worker-contract.md owns the forms and the rules.
#
# The first output line shows the result:
#   sent: <status line>   exit 0, a worker message
#   sent: inbox record N  exit 0, a lead message
#   refused: ...          exit 1, nothing written
#   failed: ...           exit 1, a write did not complete
# A usage error exits 2.
#
# After a stop between two writes, run the same command again with the same
# draft. A worker message writes its file and its line again. A change does not
# increase the version again. A lead message that an inbox record holds is not
# sent again; for a fix list and a stop, only a record that the worker did not
# confirm counts. When an answer is recorded and its question is still open, the
# line "close: <command>" gives the command that closes it.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
HOME_GIVEN=${FM_HOME:-}
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
PROGRAM="$SCRIPT_DIR/fm-contract.jq"
REFUSAL_LINE_MAX=300
EVIDENCE_SECONDS=${FM_PROOF_CHECK_SECONDS:-20}
[[ "$EVIDENCE_SECONDS" =~ ^([1-9]|1[0-9]|20)$ ]] || EVIDENCE_SECONDS=20
SAME_COMMAND='correct the draft, and run the same command again'

# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
. "$SCRIPT_DIR/fm-tenant-lib.sh"
fm_tenant_guard_home "$STATE"
# shellcheck source=bin/fm-watch-doorbell.sh
. "$SCRIPT_DIR/fm-watch-doorbell.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"

usage() {
  sed -n '2,/^set -u$/{/^#/s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
}

printable() {
  jq -Rr --argjson max "$REFUSAL_LINE_MAX" '
    def hex4: . as $code | "\\u" + ([4096, 256, 16, 1]
      | map((($code / .) | floor) % 16 | "0123456789abcdef"[.:. + 1]) | join(""));
    explode
    | map(if . < 32 or (. >= 127 and . < 160) or . == 1564 or . == 8206 or . == 8207
        or (. >= 8232 and . <= 8238) or (. >= 8294 and . <= 8297) then hex4 else [.] | implode end)
    | join("")
    | if length > $max then .[0:$max] + "..." else . end'
}

refuse() {
  local correction=$1
  shift
  {
    printf 'refused: no file and no status line changed\n'
    printf '%s\n' "$@" | printable
    printf 'correct: %s\n' "$correction" | printable
  } >&2
  exit 1
}

stop_incomplete() {
  printf 'failed: %s Run the same command again.\n' "$1" >&2
  exit 1
}

require_task() {
  command -v jq >/dev/null 2>&1 || {
    printf 'refused: no file and no status line changed\njq: is not installed\ncorrect: tell the lead in the status file\n' >&2
    exit 1
  }
  case "$ID" in
    ''|.*|*/*) refuse 'give the task id of your instructions' "task: $ID is not a task identifier" ;;
  esac
  [ -f "$META" ] || refuse 'set FM_HOME to the home of the task, and give the task id of your instructions' \
    "task: this home has no record of the task $ID"
}

load_draft() {
  local owned
  cat -- "$1" > "$WORK/draft.json" 2>/dev/null || refuse 'give the path of your draft file' 'draft: cannot be read'
  jq -es 'length == 1 and (.[0] | type == "object")' "$WORK/draft.json" >/dev/null 2>&1 \
    || refuse "$SAME_COMMAND" 'draft: is not one JSON object'
  owned=$(jq -r '. as $draft
    | (["schema", "worker", "contract", "at", "seen"] + (if .type == "change" then ["changed"] else [] end))[]
    | select(. as $name | $draft | has($name)) | "draft.\(.): the script adds this field"' "$WORK/draft.json")
  [ -z "$owned" ] || refuse 'remove that field, and run the same command again' "$owned"
  TYPE=$(jq -r '.type | tostring' "$WORK/draft.json")
  case "$TYPE" in
    question|blocked|wait|result|proof|answer|change|fix-list|stop) ;;
    *) refuse "$SAME_COMMAND" 'draft.type: must be question, blocked, wait, result, proof, answer, change, fix-list, or stop' ;;
  esac
}

contract_problems() {
  local problems status=0
  problems=$(jq -n --slurpfile contract "$1" -f "$PROGRAM" 2>&1) || status=$?
  case "$status" in
    0) [ "$(jq -r '.worker' "$1")" = "$ID" ] || problems='contract.worker: is not the task of this message' ;;
    1) ;;
    *) problems='contract: is absent, or is not JSON' ;;
  esac
  printf '%s' "$problems"
}

load_contract() {
  local contract="$DATA/$ID/contract.json"
  CONTRACT_PROBLEMS=$(contract_problems "$contract")
  if [ -z "$CONTRACT_PROBLEMS" ]; then
    cp -- "$contract" "$WORK/contract.json"
    VERSION=$(jq '.version' "$contract")
  else
    printf 'null\n' > "$WORK/contract.json"
    VERSION=1
  fi
}

seen_number() {
  local record number highest=0
  for record in "$(fm_task_inbox_handled_dir "$STATE" "$ID")"/*.msg; do
    [ -e "$record" ] || continue
    number=$(fm_task_inbox_seq_of "${record##*/}") || continue
    [ "$number" -le "$highest" ] || highest=$number
  done
  printf '%s' "$highest"
}

build_message() {
  AT=$(date +%s)
  jq --arg worker "$ID" --argjson contract "$VERSION" --argjson at "$AT" --argjson seen "$(seen_number)" \
    '. + {schema: "fm-message.v1", worker: $worker, contract: $contract, at: $at, seen: $seen}' \
    "$WORK/draft.json" > "$WORK/message.json"
}

build_lead_message() {
  jq --arg worker "$ID" --argjson contract "$VERSION" \
    '. + {schema: "fm-message.v1", worker: $worker, contract: $contract}' \
    "$WORK/draft.json" > "$WORK/message.json"
}

check_form() {
  local problems status=0
  problems=$(jq -n --slurpfile contract "$WORK/contract.json" --slurpfile message "$WORK/message.json" \
    -f "$PROGRAM" 2>&1) || status=$?
  [ "$status" -ne 0 ] || return 0
  [ "$status" -eq 1 ] || refuse 'tell the lead in a blocked message' 'message: the form check did not run'
  [ -n "$CONTRACT_PROBLEMS" ] && [ "$TYPE" != blocked ] || refuse "$SAME_COMMAND" "$problems"
  refuse 'send a blocked message that tells the lead about the contract' "$problems" "$CONTRACT_PROBLEMS"
}

field() {
  jq -r "$1" "$WORK/message.json"
}

real_path() {
  perl -MCwd=realpath -e 'print realpath(shift) // ""' "$1"
}

file_of_task() {
  local root
  [ -f "$DATA/$ID/$1" ] && root=$(real_path "$DATA/$ID") && [ -n "$root" ] || return 1
  case $(real_path "$DATA/$ID/$1") in "$root"/*) ;; *) return 1 ;; esac
}

check_lesson_path() {
  local path
  path=$(field '.lesson | objects | .evidence | select(startswith("https://") | not)') \
    || refuse 'tell the lead in a blocked message' 'message.lesson.evidence: the check did not run'
  [ -z "$path" ] || file_of_task "$path" \
    || refuse "put the file into $DATA/$ID, or correct the path, and run the same command again" \
      'message.lesson.evidence: the path is not a file in the data folder of the task'
}

check_evidence() {
  local examined output status=0
  [ "$TYPE" = proof ] || return 0
  examined=$(jq 'has("examines")' "$WORK/contract.json" 2>/dev/null) \
    || refuse 'send a blocked message that tells the lead that the evidence check did not run' \
      'evidence: the check did not run, because the contract cannot be read'
  [ "$examined" = true ] || return 0
  output=$(fm_run_timed "$EVIDENCE_SECONDS" env FM_DATA_OVERRIDE="$DATA" \
    "$SCRIPT_DIR/fm-proof.sh" check "$ID" "$WORK/message.json" 2>&1) || status=$?
  case "$status" in
    0) return 0 ;;
    1) refuse 'correct the runs or the draft, and run the same command again' "$output" ;;
    *) refuse 'send a blocked message that tells the lead that the evidence check did not run' \
      "$output" "evidence: the check did not run, with status $status" ;;
  esac
}

message_target() {
  [ -z "$KEY" ] || { printf '%s/%s/messages/%s.json' "$DATA" "$ID" "$KEY"; return 0; }
  printf '%s/%s/result.json' "$DATA" "$ID"
}

check_status_file() {
  [ ! -L "$STATUS" ] || refuse 'tell the lead' 'status file: is a link'
  [ ! -e "$STATUS" ] || { [ -f "$STATUS" ] && [ -r "$STATUS" ]; } \
    || refuse 'tell the lead' 'status file: is not a readable file'
}

check_targets() {
  local correction='remove the link or the folder, or tell the lead in the status file'
  [ -z "$KEY" ] || [ ! -L "$DATA/$ID/messages" ] || refuse "$correction" 'message folder: is a link'
  [ ! -d "$(message_target)" ] || refuse "$correction" 'message file: is a folder'
  check_status_file
}

key_is_open() {
  _fm_open_set_has "$(status_open_decisions "$STATUS")" "$KEY"
}

check_key() {
  if key_is_open; then
    [ "$TYPE" != wait ] || refuse 'use a different key' 'message.key: is the key of an open question or blocker'
  elif [ "$TYPE" != wait ] && [ -n "$(status_key_closing_verb "$STATUS" "$KEY")" ]; then
    refuse 'use a new key' 'message.key: is closed'
  fi
}

status_line() {
  local verb tags='' note
  note=$(jq -r -L "$SCRIPT_DIR" --slurpfile contract "$WORK/contract.json" \
    'include "fm-form"; status_note($contract[0])' "$WORK/message.json")
  case "$TYPE" in
    question) verb=needs-decision ;;
    blocked) verb=blocked ;;
    wait)
      verb=${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}
      note="$note until $(field '.until')"
      ;;
    result) verb=$(field 'if all(.success[]; .state == "pass") then "done" else "failed" end') ;;
    proof) verb='done' ;;
  esac
  [ -z "$KEY" ] || tags=" [key=$KEY]"
  [ "$TYPE" != wait ] || [ "$(field '.on')" != session-job ] || tags="$tags [wait=job]"
  printf '%s%s [at=%s]: %s' "$verb" "$tags" "$AT" "$note"
}

check_readings() {
  local key job=external until_read until_drafted
  key=$(_fm_decision_key "$LINE" '') && [ "$key" = "$KEY" ] \
    || refuse 'remove the tag from the summary, and run the same command again' \
      'message.summary: the status readers read a key from it'
  [ "$TYPE" = wait ] || return 0
  until_read=$(status_paused_until "$LINE")
  until_drafted=$(fm_utc_iso_to_epoch "$(field '.until')")
  ! status_is_job_wait "$LINE" || job='session-job'
  [ "$until_read" = "$until_drafted" ] && [ "$job" = "$(field '.on')" ] \
    || refuse 'remove the time and the tag from the summary, and run the same command again' \
      'message.summary: the status readers read a different time or wait type from it'
}

recorded_local_head() {
  [ "$(fm_dod_meta_value "$META" mode)" = local-only ] && grep -q '^local_done_head=' "$META"
}

check_head() {
  local head worktree copy correction='set head to the commit of your copy'
  [ "$TYPE" = result ] || return 0
  head=$(field '.head // empty')
  [ -n "$head" ] || return 0
  worktree=$(fm_dod_meta_value "$META" worktree)
  copy=''
  [ -z "$worktree" ] || copy=$(git -C "$worktree" rev-parse --verify HEAD 2>/dev/null)
  [ -n "$copy" ] || refuse 'tell the lead in a blocked message' \
    'message.head: the commit of the copy is not readable'
  [ "$head" != "$copy" ] || return 0
  if [ "$(status_line_verb "$LINE")" = 'done' ] && recorded_local_head; then
    correction='send a blocked message that names the commit of your copy'
  fi
  refuse "$correction" "message.head: is not the commit of the copy, which is $copy"
}

check_done() {
  local kind mode worktree project reason correction='correct the cause, and run the same command again'
  [ "$(status_line_verb "$LINE")" = 'done' ] || return 0
  kind=$(fm_dod_meta_value "$META" kind)
  kind=${kind:-ship}
  mode=$(fm_dod_meta_value "$META" mode)
  worktree=$(fm_dod_meta_value "$META" worktree)
  project=$(fm_dod_meta_value "$META" project)
  reason=$(fm_dod_accept_ship_done "$kind" "$mode" "$worktree" "$project" "$LINE" "$STATE" "$ID" "$META" 2>/dev/null) \
    && return 0
  if recorded_local_head; then
    correction='send a blocked message that names the commit of your copy'
  fi
  refuse "$correction" "done: $reason"
}

publish() {
  {
    mkdir -p "${2%/*}" \
      && STAGED=$(mktemp "${2%/*}/.staging.XXXXXX") \
      && cat "$1" > "$STAGED" \
      && perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' -- "$STAGED" "$2"
  } 2>/dev/null || stop_incomplete "$3"
}

remove_temporary_files() {
  [ -z "$STAGED" ] || rm -f -- "$STAGED"
  rm -rf -- "$WORK"
}

end_last_status_line() {
  [ -z "$(tail -c 1 "$STATUS" 2>/dev/null)" ] || { printf '\n' >> "$STATUS"; } 2>/dev/null
}

write_status_line() {
  end_last_status_line
  { printf '%s\n' "$LINE" >> "$STATUS"; } 2>/dev/null \
    || stop_incomplete 'the message file is written, and the status line is not.'
  [ ! -e "$CONFIG/fleet-ledger" ] \
    || "$SCRIPT_DIR/fm-fleet-ledger.sh" appended "$CONFIG" "$STATUS" >/dev/null 2>&1 || true
  fm_watcher_ring_doorbell "$STATE" "$CONFIG"
}

send_worker_message() {
  build_message
  check_form
  check_lesson_path
  check_evidence
  KEY=$(field '.key // empty')
  check_targets
  [ -z "$KEY" ] || check_key
  LINE=$(status_line)
  check_readings
  check_head
  check_done
  publish "$WORK/message.json" "$(message_target)" 'the message file is not written.'
  write_status_line
  printf 'sent: %s\n' "$LINE"
}

same_terms() {
  jq -en --slurpfile one "$1" --slurpfile other "$2" '($one[0] | del(.version)) == ($other[0] | del(.version))' \
    >/dev/null 2>&1
}

check_contract_file() {
  local correction='remove the link or the folder, and run the same command again'
  [ ! -L "$1" ] || refuse "$correction" "${1##*/}: is a link"
  [ ! -d "$1" ] || refuse "$correction" "${1##*/}: is a folder"
}

prepare_change() {
  local current="$DATA/$ID/contract.json" version=$VERSION base="$WORK/contract.json" problems
  check_contract_file "$current"
  jq -e '.new_contract | type == "object"' "$WORK/draft.json" >/dev/null 2>&1 \
    || refuse "$SAME_COMMAND" 'draft.new_contract: must be the complete new contract'
  jq '.new_contract' "$WORK/draft.json" > "$WORK/requested.json"
  if same_terms "$WORK/requested.json" "$base"; then
    base=$(fm_tenant_file "$STATE" "$ID" read "$DATA/$ID/contract.v$((version - 1)).json")
    { [ -z "$(contract_problems "$base")" ] && ! same_terms "$WORK/requested.json" "$base"; } \
      || refuse "$SAME_COMMAND" 'draft.new_contract: does not differ from the contract'
  else
    KEPT="$DATA/$ID/contract.v$version.json"
    check_contract_file "$KEPT"
    [ ! -e "$KEPT" ] || cmp -s "$(fm_tenant_file "$STATE" "$ID" read "$KEPT")" "$current" \
      || refuse 'move that file away, and run the same command again' "${KEPT##*/}: holds a different contract"
    VERSION=$((version + 1))
  fi
  jq --argjson version "$VERSION" '. + {version: $version}' "$WORK/requested.json" > "$WORK/next.json"
  problems=$(contract_problems "$WORK/next.json")
  [ -z "$problems" ] || refuse "$SAME_COMMAND" "$problems"
  jq --slurpfile old "$base" --slurpfile new "$WORK/next.json" \
    'del(.new_contract) + {changed: [($old[0] + $new[0] | keys[])
      | select(. != "version" and $old[0][.] != $new[0][.])]}' \
    "$WORK/draft.json" > "$WORK/change.json"
  mv -f "$WORK/change.json" "$WORK/draft.json"
  cp -- "$WORK/next.json" "$WORK/contract.json"
}

write_contract_change() {
  local current="$DATA/$ID/contract.json"
  publish "$current" "$KEPT" 'the old contract is not written.'
  publish "$WORK/next.json" "$current" 'the new contract is not written.'
}

recorded_number() {
  local record filter=". == \$message[0]"
  local -a records=("$(fm_task_inbox_dir "$STATE" "$ID")"/*.msg)
  case "$TYPE" in
    answer|change) records+=("$(fm_task_inbox_handled_dir "$STATE" "$ID")"/*.msg) ;;
  esac
  for record in "${records[@]}"; do
    [ -f "$record" ] || continue
    fm_task_inbox_body "$record" 2>/dev/null \
      | jq -e --slurpfile message "$WORK/message.json" "$filter" >/dev/null 2>&1 || continue
    record=${record##*/}
    printf '%s' "${record%.msg}"
    return 0
  done
}

check_lead_rules() {
  local head
  case "$TYPE" in
    answer)
      key_is_open || refuse 'give the key of an open question or blocker' 'message.key: is not open'
      ;;
    change|fix-list)
      recorded_local_head || return 0
      head=$(fm_dod_local_done_head "$META") || head='that the task record names'
      refuse "open a new task that starts from the commit $head" \
        "message.type: the result of this task is accepted, so a $TYPE is refused"
      ;;
  esac
}

fail_recorded() {
  printf 'failed: inbox record %s holds the message. Do not send it again.\n' "$1" >&2
  if [ "$TYPE" = answer ] && key_is_open; then
    printf 'the question with the key %s is still open. Close it with this command:\n' "$KEY" >&2
    printf "close: printf '%%s\\\\n' 'resolved [key=%s]: answered' >> %q\n" "$KEY" "$STATUS" >&2
  fi
}

fail_unrecorded() {
  local written=''
  [ "$TYPE" != change ] \
    || written=" The contract version $VERSION is written, and contract.v$((VERSION - 1)).json holds the old one. Run this change again before each other lead message."
  printf 'failed: no inbox record holds the message.%s Correct the cause, and run the same command again.\n' \
    "$written" >&2
}

deliver() {
  local output number status=0
  local -a options=()
  if [ "$TYPE" = answer ]; then
    options=(--resolve-key "$KEY")
    end_last_status_line
  fi
  output=$("$SCRIPT_DIR/fm-send.sh" "$ID" ${options[@]+"${options[@]}"} "$(jq -ac . "$WORK/message.json")" 2>&1) \
    || status=$?
  number=$(recorded_number)
  if [ "$status" -eq 0 ]; then
    printf 'sent: inbox record %s\n' "${number:-that the worker confirmed}"
  elif [ -n "$number" ]; then
    fail_recorded "$number"
  else
    fail_unrecorded
  fi
  [ -z "$output" ] || printf '%s\n' "$output" | printable >&2
  [ "$status" -eq 0 ] || exit 1
}

send_lead_message() {
  local number=''
  [ -n "$HOME_GIVEN" ] || refuse 'set FM_HOME to the home of the task' 'FM_HOME: a lead message needs it'
  [ -z "$CONTRACT_PROBLEMS" ] \
    || refuse 'correct the contract file, and run the same command again' "$CONTRACT_PROBLEMS"
  [[ "$VERSION" =~ ^[0-9]+$ ]] \
    || refuse 'correct the contract file, and run the same command again' \
      "contract.version: must be a plain integer, not $VERSION"
  check_status_file
  [ "$TYPE" != change ] || prepare_change
  build_lead_message
  check_form
  KEY=$(field '.key // empty')
  [ -n "$KEPT" ] || number=$(recorded_number)
  if [ -n "$number" ]; then
    if [ "$TYPE" = answer ] && key_is_open; then
      fail_recorded "$number"
      exit 1
    fi
    printf 'sent: inbox record %s already holds this message\n' "$number"
    return 0
  fi
  check_lead_rules
  [ -z "$KEPT" ] || write_contract_change
  deliver
}

main() {
  case "${1:-}" in
    -h|--help) usage; return 0 ;;
  esac
  [ "$#" -eq 2 ] || { usage >&2; return 2; }
  ID=$1
  META="$STATE/$ID.meta"
  STATUS="$STATE/$ID.status"
  require_task
  # shellcheck source=bin/fm-task-inbox-lib.sh
  . "$SCRIPT_DIR/fm-task-inbox-lib.sh"
  WORK=$(mktemp -d 2>/dev/null) || stop_incomplete 'no temporary folder is available.'
  STAGED=''
  KEPT=''
  trap remove_temporary_files EXIT
  load_draft "$2"
  load_contract
  case "$TYPE" in
    answer|change|fix-list|stop) send_lead_message ;;
    *) send_worker_message ;;
  esac
}

main "$@"
