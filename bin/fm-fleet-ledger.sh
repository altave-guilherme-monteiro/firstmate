#!/usr/bin/env bash
# fm-fleet-ledger.sh - append records to the opt-in fleet activity ledger.
#
# For the tokens and the account of task.finished, cleaned_up also reads
# state/<id>.sessions and the session files that it lists, inside the same
# READ_SECONDS limit (docs/fleet-ledger.md "Sessions and tokens").
#
# docs/fleet-ledger.md owns the public record contract (file, events, fields,
# limits). This header owns only the writer mechanics.
#
# Off by default. Every producer guards its call with one file test on the
# home's config/fleet-ledger flag, so while the flag is absent this script is
# never run. It repeats that test so a direct invocation writes nothing.
#
# Producers:
#   bin/fm-brief.sh              appended (in every worker's status command,
#                                right after its unchanged plain append)
#   bin/fm-spawn.sh              dispatched (fresh spawns only, never relaunch),
#                                start_refused (a fresh ship or scout that the
#                                start check refuses or delays)
#   bin/fm-watch.sh              capture, once per poll cycle
#   bin/fm-pr-check.sh           pr_ready (a PR registered for review, not the
#                                merge-time re-record from bin/fm-pr-merge.sh)
#   bin/fm-merge-outcome-lib.sh  merged ... pr (a recorded PR merge)
#   bin/fm-merge-local.sh        merged ... local (a local-only landing)
#   bin/fm-teardown.sh           cleaned_up
#
# Usage:
#   fm-fleet-ledger.sh dispatched <task> <kind> <project> <harness> <model>
#   fm-fleet-ledger.sh pr_ready <task> <url>
#   fm-fleet-ledger.sh merged <task> pr <url>
#   fm-fleet-ledger.sh merged <task> local
#   fm-fleet-ledger.sh cleaned_up <task>
#   fm-fleet-ledger.sh capture
#   fm-fleet-ledger.sh appended <config> <state>/<task>.status
#   fm-fleet-ledger.sh start_refused <task> <answer> <exit> <why>
#
# capture appends one task.status record for every complete (newline-ended)
# line added to a state/<task>.status log since that task's byte offset in
# state/.<task>.fleet-ledger-offset. An absent offset reads from byte 0, and a
# log shorter than its offset is re-read from byte 0. A partial last line waits
# for a later capture. Records are appended before the offset is saved, so an
# interrupted capture repeats records rather than losing them. Without any
# grown log, capture returns after one size listing and sources nothing.
# appended captures only that task, so a worker's status line is recorded as
# soon as the worker writes it; the byte offset keeps the per-poll capture from
# recording it again. Its arguments name the home, because a worker has no
# firstmate environment: the flag lives in <config> and the state directory is
# the status file's directory.
# pr_ready, merged, and cleaned_up first capture their own task, so its status
# records precede them. cleaned_up then deletes the task's offset, because teardown
# retires that status log right after. dispatched deletes any leftover offset
# so a reused task id starts at byte 0 of its fresh log.
# Every write holds state/.fleet-ledger.lock.
#
# start_refused appends one task.start_refused record, only while
# config/start-check also exists. <answer> is one of the six answers of the start
# check, and <exit> is 1 or 75. For the answer tenant, the record holds a fixed
# text in place of <why>, because <why> can hold a private path. For the answer
# login, <why> is the name of the result, not-signed-in or no-answer; the record
# holds the fixed text of that name, and unknown for any other value.
#
# cleaned_up also appends one task.finished record before task.cleaned_up,
# except for a secondmate. It reads the task record, data/<task>/contract.json,
# data/<task>/result.json, and config/account-labels before it takes the lock.
# The last three can be written by others, so each is read only when it is a
# regular file and not a link, and all reads together get READ_SECONDS. A source
# that is not read gives null for its fields.
#
# Environment: FM_HOME, FM_STATE_OVERRIDE, FM_DATA_OVERRIDE, and
# FM_CONFIG_OVERRIDE resolve the home exactly as the other bin/ scripts do.
#
# Exit status: 0 on success or when off, 2 on a usage error, 1 when a record
# could not be written. Producers ignore a failure so it never changes theirs.
set -u
# Byte semantics for offsets and lengths; jq still reads the text as UTF-8.
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
LEDGER="$STATE/fleet-ledger.jsonl"
LOCK="$STATE/.fleet-ledger.lock"
TEXT_MAX_CHARS=2000
READ_SECONDS=10
SOURCE_MAX_BYTES=1048576
LIST_MAX_BYTES=262144
LIST_MAX_LINES=1000

usage() {
  echo "usage: fm-fleet-ledger.sh dispatched <task> <kind> <project> <harness> <model> | pr_ready <task> <url> | merged <task> pr <url> | merged <task> local | cleaned_up <task> | capture | appended <config> <state>/<task>.status | start_refused <task> <answer> <exit> <why>" >&2
  exit 2
}

task_ok() {
  case "$1" in ''|.*|*[!A-Za-z0-9._-]*) return 1 ;; esac
}

cmd=${1:-}
case "$cmd" in
  dispatched) { [ "$#" -eq 6 ] && task_ok "$2"; } || usage ;;
  pr_ready) { [ "$#" -eq 3 ] && task_ok "$2" && [ -n "$3" ]; } || usage ;;
  merged)
    task_ok "${2:-}" || usage
    case "$#:${3:-}" in 4:pr) [ -n "$4" ] || usage ;; 3:local) ;; *) usage ;; esac
    ;;
  cleaned_up) { [ "$#" -eq 2 ] && task_ok "$2"; } || usage ;;
  capture) [ "$#" -eq 1 ] || usage ;;
  start_refused)
    { [ "$#" -eq 5 ] && task_ok "$2" && [ -n "$5" ]; } || usage
    case "$3" in tenant|login|tools|search|memory|place) ;; *) usage ;; esac
    case "$4" in 1|75) ;; *) usage ;; esac
    ;;
  appended)
    [ "$#" -eq 3 ] && [ -n "$2" ] || usage
    case "$3" in /*/*.status) ;; *) usage ;; esac
    APPENDED_TASK=${3##*/}
    APPENDED_TASK=${APPENDED_TASK%.status}
    task_ok "$APPENDED_TASK" || usage
    CONFIG=$2
    STATE=${3%/*}
    LEDGER="$STATE/fleet-ledger.jsonl"
    LOCK="$STATE/.fleet-ledger.lock"
    ;;
  *) usage ;;
esac

[ -e "$CONFIG/fleet-ledger" ] || exit 0
[ "$cmd" != start_refused ] || [ -e "$CONFIG/start-check" ] || exit 0
[ -d "$STATE" ] && [ ! -L "$STATE" ] || exit 1

offset_path() { printf '%s/.%s.fleet-ledger-offset' "$STATE" "$1"; }

read_offset() { # <task> <out-var>: saved byte offset, 0 when absent or malformed
  local value=0
  { IFS= read -r value < "$STATE/.$1.fleet-ledger-offset"; } 2>/dev/null || value=0
  case "$value" in ''|*[!0-9]*) value=0 ;; esac
  printf -v "$2" '%s' "$value"
}

# Print "<task>\t<size>" for every status log whose size differs from its
# saved offset, using one wc call for the whole state directory.
grown_logs() {
  local -a logs=()
  local f size path id saved
  for f in "$STATE"/*.status; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    id=${f##*/}
    task_ok "${id%.status}" || continue
    logs+=("$f")
  done
  [ "${#logs[@]}" -gt 0 ] || return 0
  wc -c -- "${logs[@]}" 2>/dev/null | while read -r size path; do
    case "$path" in "$STATE"/*.status) ;; *) continue ;; esac
    id=${path##*/}
    id=${id%.status}
    read_offset "$id" saved
    [ "$size" = "$saved" ] || printf '%s\t%s\n' "$id" "$size"
  done
}

LIBS_LOADED=0
load_libs() {
  [ "$LIBS_LOADED" = 1 ] && return 0
  # shellcheck source=bin/fm-wake-lib.sh
  . "$SCRIPT_DIR/fm-wake-lib.sh" || return 1
  # shellcheck source=bin/fm-classify-lib.sh
  . "$SCRIPT_DIR/fm-classify-lib.sh" || return 1
  # shellcheck source=bin/fm-tenant-lib.sh
  . "$SCRIPT_DIR/fm-tenant-lib.sh" || return 1
  LIBS_LOADED=1
}

# append <event> <task> <jq-object-of-extra-members> [jq --arg pairs...]
append() {
  local event=$1 task=$2 extra=$3 line
  shift 3
  line=$(jq -cn --arg event "$event" --arg task "$task" "$@" \
    "def n: if . == \"\" then null else . end; {v: 1, ts: (now | floor), event: \$event, task: \$task} + ($extra)") \
    || return 1
  [ ! -s "$LEDGER" ] || [ "$(tail -c 1 "$LEDGER" | wc -l)" -eq 1 ] || printf '\n' >> "$LEDGER" || return 1
  printf '%s\n' "$line" >> "$LEDGER"
}

# The status-line grammar belongs to bin/fm-classify-lib.sh; this only projects it.
append_status() { # <task> <status-line>
  local task=$1 line=$2 verb key text
  status_line_verb "$line" verb
  case "$verb" in [a-z]*) case "$verb" in *[!a-z-]*) verb='' ;; esac ;; *) verb='' ;; esac
  key=$(_fm_decision_key "$line" 2>/dev/null) || key=''
  [ "$key" != default ] || key=''
  text=${line#*:}
  append task.status "$task" \
    "{state: (\$state | n), key: (\$key | n), text: \$text[0:$TEXT_MAX_CHARS]}" \
    --arg state "$verb" --arg key "$key" --arg text "$text"
}

capture_task() { # <task>; caller holds the lock
  local task=$1 log offset data complete tail line saved
  log="$STATE/$task.status"
  saved=$(offset_path "$task")
  [ -f "$log" ] && [ ! -L "$log" ] || return 0
  read_offset "$task" offset
  data=$(wc -c < "$log") || return 1
  data=${data//[[:space:]]/}
  [ "$data" -ge "$offset" ] || offset=0
  [ "$data" -gt "$offset" ] || return 0
  # The trailing x keeps a final newline that command substitution would strip.
  data=$(tail -c "+$((offset + 1))" "$log"; printf x) || return 1
  data=${data%x}
  tail=${data##*$'\n'}
  complete=${data%"$tail"}
  [ -n "$complete" ] || return 0
  while IFS= read -r line; do
    [ -n "${line//[[:space:]]/}" ] || continue
    append_status "$task" "$line" || return 1
  done <<< "${complete%$'\n'}"
  offset=$((offset + ${#complete}))
  printf '%s\n' "$offset" > "$saved.tmp" && mv -f "$saved.tmp" "$saved"
}

meta_value() {
  local file="$STATE/$1.meta" line value=''
  [ -f "$file" ] && [ ! -L "$file" ] || return 0
  while IFS= read -r line; do
    case "$line" in "$2="*) value=${line#*=} ;; esac
  done < "$file"
  printf '%s' "$value"
}

read_source() {
  local left=$((READ_DEADLINE - SECONDS))
  SOURCE_TEXT=''
  [ -f "$1" ] && [ ! -L "$1" ] && [ "$left" -gt 0 ] || return 0
  SOURCE_TEXT=$(fm_run_timed "$left" head -c "$SOURCE_MAX_BYTES" -- "$1" 2>/dev/null) || SOURCE_TEXT=''
}

label_line() {
  local label=${1%% *} account=''
  case "$1" in *' '*) account=${1#* } ;; esac
  case "$label" in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
  case "$account" in ordinary|/*) ;; *) return 1 ;; esac
  LABEL=$label
  LABEL_ACCOUNT=$account
}

account_label() {
  local wanted=$1 line number=0 found=''
  while IFS= read -r line; do
    number=$((number + 1))
    [ -n "$line" ] || continue
    if ! label_line "$line"; then
      echo "fm-fleet-ledger: config/account-labels line $number is not '<label> <account>'; it gives no label" >&2
      continue
    fi
    case "$LABEL_ACCOUNT" in "$wanted"|"${3:-$wanted}") ;; *) continue ;; esac
    case "$found" in ''|"$LABEL") found=$LABEL ;; *) return 0 ;; esac
  done <<< "$2"
  printf '%s' "$found"
}

read -r -d '' FINISHED_PROGRAM <<'JQ' || :
include "fm-form";
def parsed: try (fromjson | objects) catch null;
def of_task: . != null and .worker == $task;
def valid(check): if . != null and check then . else null end;
def tenant_name: matches("^[A-Za-z0-9-]+\\z");
def word: matches("^[A-Za-z0-9._-]+\\z") and . != "default";
def item_line: one_line and length <= 200 and (has_email | not);
def final_message($version):
  select(of_task and (.type == "result" or .type == "proof")
    and ((has("contract") | not) or $version == null or .contract == $version));
def outcome:
  if .type == "proof" then .verdict
  else [.success | objects | .[] | if type == "object" then .state else null end]
    | if length == 0 then null elif any(. == "fail") then "fail" elif all(. == "pass") then "pass" else "not-run" end
  end
  | valid(one_of(["pass", "fail", "not-run"]));
($contract | parsed | select(of_task) // {}) as $terms
| ($message | parsed | final_message($terms.version) // {}) as $final
| {
    type: ($worker_type | if . == "" then $terms.type else . end | valid(type_name)),
    tenant: ($tenant | if . == "" then ($terms | try .record.tenant catch null) else . end | valid(tenant_name)),
    item: (($terms.item | valid(item_line)) // ($item | valid(item_line))),
    effort: ($effort | valid(word)),
    machine: ($machine | valid(word)),
    account: ($account | valid(tenant_name)),
    tokens: $tokens,
    result: (if $stale == "" then $final | outcome else "not-run" end),
    of: (if $final.type == "proof" then $final.of | valid(task_name) else null end),
    lesson: ($final.lesson | if [lesson_problems("lesson")] == [] then . else null end)
  }
JQ

SESSION_PATH='^/.*/projects/[^/]+/[^/]+[.]jsonl$'

read -r -d '' SESSION_PROGRAM <<'JQ' || :
def four: [.input_tokens, .output_tokens, .cache_read_input_tokens, .cache_creation_input_tokens];
def sums: if . == [] then [0, 0, 0, 0] else transpose | map(add) end;
def whole: type == "number" and . >= 0 and . == floor;
reduce inputs as $line ({answers: {}, compacted: false, total: null, late: false};
  if $line.type == "assistant" and ($line.message.usage | type) == "object"
  then .answers[$line.message.id // "none"] = ($line.message.usage | four | map(. // 0)) | .late = true
  elif $line.type == "system" and $line.subtype == "compact_boundary"
  then .compacted = true | .late = true
  elif $line.type == "cost-state"
  then .total = ($line.modelUsage | if type == "object"
      then [.[] | [.inputTokens, .outputTokens, .cacheReadInputTokens, .cacheCreationInputTokens]]
      else null end)
    | .late = false
  else . end)
| ([.answers[]] | sums) as $seen
| select(.total != null and (.late | not))
| select(.total != [] or (.answers == {} and (.compacted | not)))
| select(all(.total[][]; whole))
| (.total | sums) as $total
| select(all(range(4); $total[.] >= $seen[.]))
| $total | @tsv
JQ

started_as_claude() {
  local line
  [ -f "$LEDGER" ] || return 1
  line=$(grep -aF -e "\"event\":\"task.dispatched\",\"task\":\"$1\"," \
    -e "\"event\":\"task.cleaned_up\",\"task\":\"$1\"}" "$LEDGER" | tail -n 1)
  case "$line" in *'"event":"task.dispatched"'*'"harness":"claude"'*) return 0 ;; esac
  return 1
}

listed_paths() {
  printf '%s' "$1" | awk -F '\t' -v path="$SESSION_PATH" 'NF == 2 && $2 ~ path && !seen[$2]++ { print $2 }'
}

one_process_for_each_session() {
  printf '%s' "$1" | awk -F '\t' -v path="$SESSION_PATH" '
    !NF { next }
    NF != 2 || $1 == "unknown" || $2 !~ path { exit 1 }
    ($2 in process) && process[$2] != $1 { exit 1 }
    { process[$2] = $1 }'
}

no_link_in_path() {
  local part=$1
  while [ -n "$part" ]; do
    [ ! -L "$part" ] || return 1
    part=${part%/*}
  done
}

list_above_limit() {
  [ "${#1}" -ge "$LIST_MAX_BYTES" ] || [ "$(printf '%s\n' "$1" | wc -l)" -gt "$LIST_MAX_LINES" ]
}

session_total() {
  local left=$((READ_DEADLINE - SECONDS)) source
  [ -f "$1" ] && no_link_in_path "$1" && [ "$left" -gt 0 ] || return 1
  source=$(fm_tenant_file "$STATE" "$2" read "$1")
  fm_run_timed "$left" jq -n -r "$SESSION_PROGRAM" "$source" 2>/dev/null
}

session_tokens() {
  local path counts input=0 output=0 cache_read=0 cache_write=0 one two three four
  [ -n "$1" ] || return 1
  while IFS= read -r path; do
    counts=$(session_total "$path" "$task") && [ -n "$counts" ] || return 1
    read -r one two three four <<< "$counts"
    input=$((input + one))
    output=$((output + two))
    cache_read=$((cache_read + three))
    cache_write=$((cache_write + four))
  done <<< "$1"
  [ "$((input + output + cache_read + cache_write))" -gt 0 ] || return 1
  printf '{"input":%s,"output":%s,"cache_read":%s,"cache_write":%s}' "$input" "$output" "$cache_read" "$cache_write"
}

session_account() {
  local folder alias label found=''
  while IFS= read -r folder; do
    alias=$folder
    [ "$folder" != "${HOME:-}/.claude" ] || alias=ordinary
    label=$(account_label "$folder" "$2" "$alias")
    [ -n "$label" ] || return 0
    case "$found" in ''|"$label") found=$label ;; *) return 0 ;; esac
  done <<< "$(printf '%s\n' "$1" | sed 's|/projects/[^/]*/[^/]*$||' | sort -u)"
  printf '%s' "$found"
}

from_an_earlier_start() {
  local line written
  [ -f "$LEDGER" ] || return 1
  line=$(grep -aF -- "\"event\":\"task.dispatched\",\"task\":\"$1\"," "$LEDGER" | tail -n 1)
  line=${line##*'"ts":'}
  line=${line%%,*}
  case "$line" in ''|*[!0-9]*) return 1 ;; esac
  written=$(fm_path_mtime "$2") || return 1
  [ "$written" -le "$line" ]
}

finished_record() {
  local task=$1 account='' labels='' contract result message machine stale='' list sessions paths tokens=''
  [ "$(meta_value "$task" kind)" != secondmate ] || return 0
  READ_DEADLINE=$((SECONDS + READ_SECONDS))
  read_source "$CONFIG/account-labels"
  labels=$SOURCE_TEXT
  list="$STATE/$task.sessions"
  read_source "$list"
  sessions=$SOURCE_TEXT
  ! list_above_limit "$sessions" || sessions=''
  paths=$(listed_paths "$sessions")
  if [ -n "$paths" ]; then
    account=$(session_account "$paths" "$labels")
  else
    account=$(meta_value "$task" account)
    [ -z "$account" ] || account=$(account_label "$account" "$labels")
  fi
  read_source "$(fm_tenant_record "$DATA" "$task" contract.json)"
  contract=$SOURCE_TEXT
  result=$(fm_tenant_file "$STATE" "$task" read "$DATA/$task/result.json")
  read_source "$result"
  message=$SOURCE_TEXT
  if [ -n "$message" ] && from_an_earlier_start "$task" "$result"; then
    message=''
    stale=yes
  fi
  machine=$(hostname 2>/dev/null) || machine=''
  if [ "$(meta_value "$task" harness)" = claude ] && started_as_claude "$task" &&
    one_process_for_each_session "$sessions"; then
    tokens=$(session_tokens "$paths") || tokens=''
  fi
  jq -cn -L "$SCRIPT_DIR" --arg task "$task" --argjson tokens "${tokens:-null}" \
    --rawfile contract <(printf '%s' "$contract") \
    --rawfile message <(printf '%s' "$message") \
    --arg worker_type "$(meta_value "$task" worker_type)" --arg tenant "$(meta_value "$task" tenant)" \
    --arg effort "$(meta_value "$task" effort)" --arg machine "${machine%%.*}" --arg account "$account" \
    --arg stale "$stale" --arg item "$(meta_value "$task" item)" \
    "$FINISHED_PROGRAM"
}

append_finished() {
  [ -n "$FINISHED" ] || return 0
  append task.finished "$1" "\$finished" --argjson finished "$FINISHED"
}

if [ "$cmd" = capture ]; then
  grown=$(grown_logs) || exit 1
  [ -n "$grown" ] || exit 0
fi

load_libs || exit 1
FINISHED=''
unrecorded=0
if [ "$cmd" = cleaned_up ]; then
  FINISHED=$(finished_record "$2") || unrecorded=1
fi
fm_lock_acquire_wait "$LOCK" || exit 1
trap 'fm_lock_release "$LOCK"' EXIT
rc=0
# shellcheck disable=SC2016 # $names below are jq variables, not shell ones.
case "$cmd" in
  capture)
    while IFS=$'\t' read -r task _; do
      capture_task "$task" || rc=1
    done <<< "$grown"
    ;;
  appended)
    capture_task "$APPENDED_TASK" || rc=1
    # shellcheck source=bin/fm-watch-doorbell.sh
    . "$SCRIPT_DIR/fm-watch-doorbell.sh"
    fm_watcher_ring_doorbell "$STATE" "$CONFIG" >/dev/null 2>&1 || true
    ;;
  dispatched)
    rm -f -- "$(offset_path "$2")"
    append task.dispatched "$2" \
      '{kind: ($kind | n), project: ($project | n), harness: ($harness | n), model: ($model | n)}' \
      --arg kind "$3" --arg project "$4" --arg harness "$5" --arg model "$6" || rc=1
    ;;
  pr_ready)
    capture_task "$2" || rc=1
    append task.pr_ready "$2" '{pr: $pr}' --arg pr "$3" || rc=1
    ;;
  start_refused)
    case "$3:$5" in
      tenant:*) why='the tenant limit refused the start' ;;
      login:not-signed-in) why='the named account is not signed in' ;;
      login:no-answer) why='the sign-in check did not answer' ;;
      login:*) why=unknown ;;
      *) why=$5 ;;
    esac
    append task.start_refused "$2" '{answer: $answer, exit: ($exit | tonumber), why: ($why | split("\n")[0][0:300])}' \
      --arg answer "$3" --arg exit "$4" --arg why "$why" || rc=1
    ;;
  merged)
    capture_task "$2" || rc=1
    if [ "$3" = pr ]; then
      append task.merged "$2" '{via: "pr", pr: $pr}' --arg pr "$4" || rc=1
    else
      append task.merged "$2" '{via: "local"}' || rc=1
    fi
    ;;
  cleaned_up)
    capture_task "$2" || rc=1
    append_finished "$2" || unrecorded=1
    append task.cleaned_up "$2" '{}' || rc=1
    [ "$rc" -ne 0 ] || rm -f -- "$(offset_path "$2")"
    ;;
esac
[ "$rc" -eq 0 ] || echo "fm-fleet-ledger: could not record $cmd${2:+ for $2}; the ledger may be missing records" >&2
if [ "$unrecorded" -ne 0 ]; then
  echo "fm-fleet-ledger: could not record task.finished for $2" >&2
  rc=1
fi
exit "$rc"
