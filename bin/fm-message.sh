#!/usr/bin/env bash
# fm-message.sh - send one worker message of a task contract.
#
# Usage:
#   FM_HOME=<home> fm-message.sh <task-id> <draft.json>
#   fm-message.sh -h | --help
#
# The draft is one JSON object with "type" (question, blocked, wait, result, or
# proof), "summary", and the fields of that type.
# The script adds schema, worker, contract, at, and seen, checks the message with
# bin/fm-contract.jq, writes the message file, and then writes one status line.
# docs/architecture/worker-contract.md owns the forms and the rules.
#
# The first output line shows the result:
#   sent: <status line>   exit 0
#   refused: ...          exit 1, no file and no status line changed
#   failed: ...           exit 1, a write did not complete
# A usage error exits 2.
#
# After a stop between the message file and the status line, run the same command
# again with the same draft. A key without a status line is not used, so the
# script accepts it, writes the file again, and writes the line.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
PROGRAM="$SCRIPT_DIR/fm-contract.jq"
REFUSAL_LINE_MAX=300
SAME_COMMAND='correct the draft, and run the same command again'

# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-watch-doorbell.sh
. "$SCRIPT_DIR/fm-watch-doorbell.sh"

usage() {
  sed -n '2,/^set -u$/{/^#/s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
}

printable() {
  jq -Rr --argjson max "$REFUSAL_LINE_MAX" '
    def hex4: . as $code | "\\u" + ([4096, 256, 16, 1]
      | map((($code / .) | floor) % 16 | "0123456789abcdef"[.:. + 1]) | join(""));
    explode
    | map(if . < 32 or (. >= 127 and . < 160) or . == 8232 or . == 8233 then hex4 else [.] | implode end)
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
  owned=$(jq -r '. as $draft | ["schema", "worker", "contract", "at", "seen"][]
    | select(. as $name | $draft | has($name)) | "draft.\(.): the script adds this field"' "$WORK/draft.json")
  [ -z "$owned" ] || refuse 'remove that field, and run the same command again' "$owned"
  TYPE=$(jq -r '.type | tostring' "$WORK/draft.json")
  case "$TYPE" in
    question|blocked|wait|result|proof) ;;
    *) refuse "$SAME_COMMAND" 'draft.type: must be question, blocked, wait, result, or proof' ;;
  esac
}

load_contract() {
  local contract="$DATA/$ID/contract.json" status=0
  CONTRACT_PROBLEMS=$(jq -n --slurpfile contract "$contract" -f "$PROGRAM" 2>&1) || status=$?
  case "$status" in
    0) [ "$(jq -r '.worker' "$contract")" = "$ID" ] \
         || CONTRACT_PROBLEMS='contract.worker: is not the task of this message' ;;
    1) ;;
    *) CONTRACT_PROBLEMS='contract: is absent, or is not JSON' ;;
  esac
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

message_target() {
  [ -z "$KEY" ] || { printf '%s/%s/messages/%s.json' "$DATA" "$ID" "$KEY"; return 0; }
  printf '%s/%s/result.json' "$DATA" "$ID"
}

check_targets() {
  local correction='remove the link or the folder, or tell the lead in the status file'
  [ -z "$KEY" ] || [ ! -L "$DATA/$ID/messages" ] || refuse "$correction" 'message folder: is a link'
  [ ! -d "$(message_target)" ] || refuse "$correction" 'message file: is a folder'
  [ ! -L "$STATUS" ] || refuse 'tell the lead' 'status file: is a link'
  [ ! -e "$STATUS" ] || { [ -f "$STATUS" ] && [ -r "$STATUS" ]; } \
    || refuse 'tell the lead' 'status file: is not a readable file'
}

check_key() {
  local open
  open=$(status_open_decisions "$STATUS")
  if _fm_open_set_has "$open" "$KEY"; then
    [ "$TYPE" != wait ] || refuse 'use a different key' 'message.key: is the key of an open question or blocker'
  elif [ "$TYPE" != wait ] && [ -n "$(status_key_closing_verb "$STATUS" "$KEY")" ]; then
    refuse 'use a new key' 'message.key: is closed'
  fi
}

status_line() {
  local verb tags='' note
  note=$(field '.summary')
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

write_message() {
  local target
  target=$(message_target)
  {
    mkdir -p "${target%/*}" \
      && STAGED=$(mktemp "${target%/*}/.staging.XXXXXX") \
      && cat "$WORK/message.json" > "$STAGED" \
      && mv -f "$STAGED" "$target"
  } 2>/dev/null || stop_incomplete 'the message file is not written.'
}

remove_temporary_files() {
  [ -z "$STAGED" ] || rm -f -- "$STAGED"
  rm -rf -- "$WORK"
}

write_status_line() {
  { printf '%s\n' "$LINE" >> "$STATUS"; } 2>/dev/null \
    || stop_incomplete 'the message file is written, and the status line is not.'
  [ ! -e "$CONFIG/fleet-ledger" ] \
    || "$SCRIPT_DIR/fm-fleet-ledger.sh" appended "$CONFIG" "$STATUS" >/dev/null 2>&1 || true
  fm_watcher_ring_doorbell "$STATE" "$CONFIG"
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
  trap remove_temporary_files EXIT
  load_draft "$2"
  load_contract
  build_message
  check_form
  KEY=$(field '.key // empty')
  check_targets
  [ -z "$KEY" ] || check_key
  LINE=$(status_line)
  check_readings
  check_head
  check_done
  write_message
  write_status_line
  printf 'sent: %s\n' "$LINE"
}

main "$@"
