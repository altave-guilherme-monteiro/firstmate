#!/usr/bin/env bash
# shellcheck source=bin/fm-wake-lib.sh source=bin/fm-timeout-lib.sh source=bin/fm-secondmate-registry-lib.sh
set -u -o pipefail

usage() {
  printf '%s\n' \
    'usage: fm-kpi-note.sh daily' \
    '       fm-kpi-note.sh write <YYYY-MM-DD>' \
    '       fm-kpi-note.sh count <YYYY-MM-DD>' \
    '' \
    'The daily KPI note (docs/architecture/uptime-signal.md "The daily note").' \
    '' \
    'daily  Write the note of yesterday, and of each missed day, seven at most.' \
    '       bin/fm-watch.sh calls it. It does nothing before 00:10, without' \
    '       config/uptime, or when config/context-store has no scope=kpi line.' \
    '       A failure is tried again after 30 minutes, and gives one wake a day.' \
    'write  Write or replace kpi/<date> in the context store. The day must be over.' \
    '       An unknown value, or one from fewer homes, never replaces a known one.' \
    'count  Print the numbers of this home as JSON, without a text of a task.' \
    '' \
    'Exit 0 success, 1 failure, 2 incorrect usage.'
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
RECORDS="$STATE/uptime"
NOW="${FM_KPI_NOTE_NOW:-$(date +%s)}"
DAY_SECS=86400
FIRST_RUN_MINUTE=10
RETRY_SECS=1800
MAX_MISSED_DAYS=7
KEEP_DAYS=8
HOME_SECS=120
DECISION_SECS=60
MESSAGE_READ_SECS=10
MESSAGE_MAX_BYTES=1048576
COUNT_SCHEMA=fm-kpi-count.v1

# shellcheck source=bin/fm-tenant-lib.sh
. "$SCRIPT_DIR/fm-tenant-lib.sh"

die() {
  printf 'fm-kpi-note: %s\n' "$1" >&2
  exit 1
}

usage_error() {
  usage >&2
  exit 2
}

format_time() {
  date -d "@$1" "+$2" 2>/dev/null || date -r "$1" "+$2"
}

epoch_of() {
  date -d "$1 $2" +%s 2>/dev/null || date -j -f '%Y-%m-%d %H:%M:%S' "$1 $2" +%s 2>/dev/null
}

day_start() {
  epoch_of "$1" 00:00:00 || epoch_of "$1" 01:00:00
}

set_day_limits() {
  if ! DAY_START=$(day_start "$1") || ! DAY_END=$(day_start "$(shift_day "$1" 1)"); then
    die "cannot calculate the day $1"
  fi
}

shift_day() {
  local noon
  noon=$(epoch_of "$1" 12:00:00) || return 1
  format_time "$((noon + $2 * DAY_SECS))" %Y-%m-%d
}

is_day() {
  [[ $1 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [ "$(shift_day "$1" 0)" = "$1" ]
}

names_as_json() {
  jq -Rnc '[inputs | select(. != "")]'
}

registered_leads() {
  local meta name
  for meta in "$STATE"/*.meta; do
    name=${meta##*/}
    ! grep -qx 'kind=secondmate' "$meta" 2>/dev/null || printf '%s\n' "${name%.meta}"
  done
}

permanent_agents() {
  [ -e "$CONFIG/uptime" ] || return 0
  printf 'orchestrator\n'
  registered_leads
}

count_signal() {
  local day=$1 start=$2 end=$3 file files=()
  for file in "$RECORDS/$(shift_day "$day" -1).tsv" "$RECORDS/$day.tsv"; do
    [ ! -f "$file" ] || [ -L "$file" ] || files+=("$file")
  done
  jq -L "$SCRIPT_DIR" -Rnc --argjson start "$start" --argjson end "$end" --argjson agents "$(permanent_agents | names_as_json)" \
    'include "fm-kpi-note"; signal_values($start; $end; $agents)' "${files[@]:-/dev/null}"
}

count_record() {
  local record="$STATE/fleet-ledger.jsonl"
  if ! { [ -e "$CONFIG/fleet-ledger" ] && [ -f "$record" ] && [ ! -L "$record" ]; }; then
    printf 'null\n'
    return 0
  fi
  jq -L "$SCRIPT_DIR" -Rnc --argjson start "$1" --argjson end "$2" --argjson leads "$(registered_leads | names_as_json)" \
    'include "fm-kpi-note"; record_values($start; $end; $leads)' "$record"
}

count_skills() {
  local run task message text deadline=$((SECONDS + MESSAGE_READ_SECS))
  while IFS= read -r run; do
    task=$(jq -r .task <<<"$run")
    text=''
    message="$DATA/$task/result.json"
    [[ ! $task =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || message=$(fm_tenant_file "$STATE" "$task" read "$message")
    if [[ $task =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && [ -f "$message" ] && [ ! -L "$message" ] && [ "$SECONDS" -lt "$deadline" ]; then
      text=$(fm_run_timed "$((deadline - SECONDS))" head -c "$MESSAGE_MAX_BYTES" -- "$message" 2>/dev/null) || text=''
    fi
    jq -L "$SCRIPT_DIR" -Rsc --argjson run "$run" 'include "fm-kpi-note"; skills_of($run)' <<<"$text"
  done | jq -L "$SCRIPT_DIR" -sc 'include "fm-kpi-note"; skill_values'
}

count_decisions() {
  local end=$1 list
  if [ "$((NOW - end))" -lt "$DAY_SECS" ] \
    && list=$(fm_run_timed "$DECISION_SECS" "$SCRIPT_DIR/fm-captain-hold.sh" list --json 2>/dev/null) \
    && decisions_are_readable "$list" \
    && jq -L "$SCRIPT_DIR" -c --argjson end "$end" 'include "fm-kpi-note"; decision_values($end)' <<<"$list" 2>/dev/null; then
    return 0
  fi
  printf 'null\n'
}

decisions_are_readable() {
  jq -e '.items | length > 0' <<<"$1" >/dev/null 2>&1 && return 0
  [ -f "$DATA/backlog.md" ] \
    && fm_run_timed "$DECISION_SECS" "$SCRIPT_DIR/fm-tasks-axi.sh" list --state held --limit 1 >/dev/null 2>&1
}

count() {
  local day=$1 signal record skills
  . "$SCRIPT_DIR/fm-timeout-lib.sh"
  set_day_limits "$day"
  signal=$(count_signal "$day" "$DAY_START" "$DAY_END") || die "cannot read the uptime signal"
  record=$(count_record "$DAY_START" "$DAY_END") || die "cannot read the event record"
  skills=null
  [ "$record" = null ] || skills=$(jq -c '.finished[]' <<<"$record" | count_skills) || die "cannot read the results"
  jq -nc --arg schema "$COUNT_SCHEMA" --arg day "$day" --argjson signal "$signal" --argjson record "$record" \
    --argjson skills "$skills" --argjson decisions "$(count_decisions "$DAY_END")" \
    '{schema: $schema, day: $day} + $signal + (($record // {}) | del(.finished)) + {skills: $skills, decisions: $decisions}'
}

home_count() {
  local day=$1 name=$2 home=$3 remote=$4 result
  if [ "$remote" -eq 1 ]; then
    result=$(fm_run_timed "$HOME_SECS" "$SCRIPT_DIR/fm-on.sh" "$name" fm-kpi-note.sh count "$day" 2>/dev/null) || result=''
  elif [ -d "$home" ]; then
    result=$(env -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE FM_HOME="$home" FM_KPI_NOTE_NOW="$NOW" \
      "$SCRIPT_DIR/fm-kpi-note.sh" count "$day" 2>/dev/null) || result=''
  else
    result=''
  fi
  with_name "$day" "$name" "$result"
}

with_name() {
  local day=$1 name=$2 result=$3 one
  one=$(jq -ce --arg schema "$COUNT_SCHEMA" --arg day "$day" --arg home "$name" \
    'select(.schema == $schema and .day == $day) | {home: $home, count: .}' <<<"$result" 2>/dev/null) \
    && render "$DAY_SECS" <<<"[$one]" >/dev/null 2>&1 \
    || one=$(jq -nc --arg home "$name" '{home: $home, count: {}}')
  printf '%s\n' "$one"
}

render() {
  jq -L "$SCRIPT_DIR" -r --argjson day_seconds "$1" 'include "fm-kpi-note"; note_values($day_seconds)'
}

all_counts() {
  local day=$1 own line registry="$DATA/secondmates.md"
  own=$(count "$day") || return 1
  with_name "$day" '' "$own"
  [ -f "$registry" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '- '*) ;; *) continue ;; esac
    if secondmate_registry_parse_line "$line"; then
      home_count "$day" "$SECONDMATE_REGISTRY_ID" "$SECONDMATE_REGISTRY_HOME" "$SECONDMATE_REGISTRY_REMOTE" </dev/null
    else
      with_name "$day" '' ''
    fi
  done < "$registry"
}

unknown_parts() {
  local rest=${1//unknown/}
  printf '%s\n' "$(((${#1} - ${#rest}) / 7))"
}

homes_without_value() {
  grep -oE 'no value: [0-9]+ homes' <<<"$1" | grep -oE '[0-9]+'
}

loses_a_home() {
  local old_count new_count
  while read -r old_count new_count; do
    [ "${new_count:-0}" -le "${old_count:-0}" ] || return 0
  done < <(paste -d ' ' <(homes_without_value "$1") <(homes_without_value "$2"))
  return 1
}

loses_a_known_value() {
  local old=$1 new=$2
  case "$old" in ''|unknown*) return 1 ;; esac
  case "$new" in unknown*) return 0 ;; esac
  ! loses_a_home "$old" "$new" || return 0
  [ "$(unknown_parts "$new")" -gt "$(unknown_parts "$old")" ]
}

write() {
  local day=$1 counts values value name old fields=()
  . "$SCRIPT_DIR/fm-timeout-lib.sh"
  . "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
  set_day_limits "$day"
  [ "$NOW" -ge "$DAY_END" ] || die "the day $day is not over"
  counts=$(all_counts "$day" | jq -sc .) || die "cannot count the values of $day"
  values=$(render "$((DAY_END - DAY_START))" <<<"$counts") || die "cannot calculate the values of $day"
  while IFS= read -r value; do
    name=${value%%=*}
    old=$("$SCRIPT_DIR/fm-context.sh" get "kpi/$day" "$name" 2>/dev/null </dev/null) || old=''
    if loses_a_known_value "$old" "${value#*=}"; then
      printf 'fm-kpi-note: %s of %s keeps its known value\n' "$name" "$day" >&2
    else
      fields+=("$value")
    fi
  done <<<"$values"
  "$SCRIPT_DIR/fm-context.sh" set "kpi/$day" source=fm-kpi-note.sh "${fields[@]}" || die "the note of $day was not written"
}

remove_old_files() {
  local oldest file day
  oldest=$(shift_day "$1" "-$KEEP_DAYS") || return 1
  for file in "$RECORDS"/[0-9]*.tsv; do
    day=${file##*/}
    day=${day%.tsv}
    if is_day "$day" && [[ $day < $oldest ]]; then rm -f -- "$file"; fi
  done
}

missed_days() {
  local yesterday=$1 last='' day back
  { read -r last < "$RECORDS/last-note"; } 2>/dev/null || true
  is_day "$last" || last=$(shift_day "$yesterday" -1)
  for ((back = MAX_MISSED_DAYS - 1; back >= 0; back--)); do
    day=$(shift_day "$yesterday" "-$back")
    [[ ! $day > $last ]] || printf '%s\n' "$day"
  done
}

report_failure() {
  local today=$1 reported=''
  { read -r reported < "$RECORDS/note-failed"; } 2>/dev/null || true
  [ "$reported" != "$today" ] || return 0
  fm_wake_append check "kpi-note-$today" "check: kpi-note $2" && printf '%s\n' "$today" > "$RECORDS/note-failed"
}

is_on() {
  [ -e "$CONFIG/uptime" ] && grep -qx 'scope=kpi' "$CONFIG/context-store" 2>/dev/null
}

daily() {
  local today yesterday last='' tried=0 day problem days
  is_on || return 0
  today=$(format_time "$NOW" %Y-%m-%d)
  [ "$NOW" -ge "$(($(day_start "$today") + FIRST_RUN_MINUTE * 60))" ] || return 0
  yesterday=$(shift_day "$today" -1) || return 1
  { read -r last < "$RECORDS/last-note"; } 2>/dev/null || true
  [ "$last" != "$yesterday" ] || return 0
  { read -r tried < "$RECORDS/note-tried"; } 2>/dev/null || true
  [[ $tried =~ ^[0-9]+$ ]] || tried=0
  [ "$((NOW - tried))" -ge "$RETRY_SECS" ] || return 0
  mkdir -p "$RECORDS" || die "cannot make the folder $RECORDS"
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  fm_lock_try_acquire "$RECORDS/.note.lock" || return 0
  trap 'fm_lock_release "$RECORDS/.note.lock"' EXIT
  printf '%s\n' "$NOW" > "$RECORDS/note-tried" || die "cannot write $RECORDS/note-tried"
  days=$(missed_days "$yesterday")
  for day in $days; do
    if ! problem=$("$SCRIPT_DIR/fm-kpi-note.sh" write "$day" 2>&1 >/dev/null); then
      report_failure "$today" "the note of $day was not written: ${problem##*$'\n'}"
      die "${problem##*$'\n'}"
    fi
    printf '%s\n' "$day" > "$RECORDS/last-note" || die "cannot write $RECORDS/last-note"
  done
  remove_old_files "$today"
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
case "${1:-}:$#" in
  daily:1) daily ;;
  write:2|count:2) is_day "$2" || usage_error; "$1" "$2" ;;
  *) usage_error ;;
esac
