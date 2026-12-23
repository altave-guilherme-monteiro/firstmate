#!/usr/bin/env bash
# shellcheck source=bin/fm-wake-lib.sh
set -u

usage() {
  printf '%s\n' \
    'usage: fm-uptime.sh show' \
    '       fm-uptime.sh planned <name> <minutes>|off' \
    '       fm-uptime.sh record <name> <up|absent|unreachable|unclear|planned> <epoch>' \
    '       fm-uptime.sh alarm' \
    '       fm-uptime.sh measure' \
    '' \
    'The uptime signal of the permanent agents (docs/architecture/uptime-signal.md).' \
    'It works only while config/uptime exists (docs/configuration.md "Uptime signal").' \
    '' \
    'show     Print name, state, and start of the state, for the Orchestrator and' \
    '         for each registered agent.' \
    'planned  Mark a planned stop, for 7 days at most. While the mark is active, a' \
    '         stop is no failure and the watcher does not start the agent again.' \
    '         The mark ends when the agent runs again, and when no stop comes in' \
    '         10 minutes.' \
    'record   Add one line to state/uptime/<date>.tsv, and print the written value.' \
    '         bin/fm-watch.sh calls it after each probe.' \
    'alarm    Queue and print one wake for the agents that became unreachable.' \
    '         bin/fm-watch.sh calls it at the end of each pass.' \
    'measure  Add the lines of the Orchestrator and of the machine. When the' \
    '         Orchestrator is down, call the channels of config/wedge-alarm one time.' \
    '         The machine monitor of bin/fm-capacity.sh calls it.' \
    '' \
    'Exit 0 success, 1 refusal, 2 incorrect usage.'
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
RECORDS="$STATE/uptime"
MACHINE_SAMPLE="$STATE/.machine-sample"
DOWN_AFTER_SECS=120
MAX_PLANNED_MINUTES=10080
STOP_WITHIN_SECS=600
MACHINE_SAMPLE_VALID_SECS=60
READ_DAYS=8
ORCHESTRATOR=orchestrator

die() {
  printf 'fm-uptime: %s\n' "$1" >&2
  exit 1
}

usage_error() {
  usage >&2
  exit 2
}

format_time() {
  date -d "@$1" "+$2" 2>/dev/null || date -r "$1" "+$2"
}

is_registered() {
  [[ $1 =~ ^[A-Za-z0-9._-]+$ ]] && grep -qx 'kind=secondmate' "$STATE/$1.meta" 2>/dev/null
}

registered_agents() {
  local meta name
  for meta in "$STATE"/*.meta; do
    name=${meta##*/}
    name=${name%.meta}
    ! is_registered "$name" || printf '%s\n' "$name"
  done
}

state_of() {
  local days=("$RECORDS"/[0-9]*.tsv)
  [ -e "${days[0]}" ] || days=(/dev/null)
  [ "${#days[@]}" -le "$READ_DAYS" ] || days=("${days[@]: -$READ_DAYS}")
  awk -F '\t' -v name="$1" -v now="$2" -v limit="$DOWN_AFTER_SECS" '
    $2 != "agent" || $3 != name { next }
    {
      time = $1 + 0
      gap = !lines++ || time - last > limit
      counting = value != "" && value != "up" && value != "planned"
      if ($4 == "up" || $4 == "planned" || (gap && (!counting || $4 == "unreachable"))) start = time
      if (gap || $4 != value) value_since = time
      last = time
      value = $4
    }
    END {
      state = "unknown"
      since = last
      if (!lines) { value = "none"; since = 0 }
      else if (now - last <= limit) {
        since = value_since
        if (value == "up" || value == "planned") state = value
        else if (value != "unclear") {
          state = now - start >= limit ? "down" : "pending"
          since = start
        }
      }
      print state, since, value
    }
  ' "${days[@]}"
}

show() {
  local name state since value now detail
  now=$(date +%s)
  { printf '%s\n' "$ORCHESTRATOR"; registered_agents; } | while IFS= read -r name; do
    read -r state since value < <(state_of "$name" "$now")
    detail="since $(format_time "$since" '%Y-%m-%d %H:%M:%S')"
    [ "$since" -gt 0 ] || detail='no measurement'
    case "$state" in down|pending) detail="$detail ($value)" ;; esac
    printf '%s %s %s\n' "$name" "$state" "$detail"
  done
}

plan_is_used() {
  local mark="$RECORDS/planned-$1" value=$2 time=$3 end='' stop_before='' stopped=''
  [ -e "$mark" ] || return 1
  read -r end stop_before stopped < "$mark" || true
  if ! [[ $end =~ ^[0-9]+$ && $stop_before =~ ^[0-9]+$ ]] || [ "$time" -ge "$end" ] \
    || { [ "$stopped" = stopped ] && [ "$value" = up ]; } \
    || { [ "$stopped" != stopped ] && [ "$time" -ge "$stop_before" ]; }; then
    rm -f -- "$mark" || die "cannot remove the mark of $1"
    return 1
  fi
  case "$value" in absent|unreachable) ;; *) return 1 ;; esac
  printf '%s %s stopped\n' "$end" "$stop_before" > "$mark" || die "cannot write the mark of $1"
}

planned() {
  local name=$1 minutes=$2 now end
  [ "$name" = "$ORCHESTRATOR" ] || is_registered "$name" || die "no registered agent has the name '$name'"
  if [ "$minutes" = off ]; then
    rm -f -- "$RECORDS/planned-$name" || die "cannot remove the mark of $name"
    printf '%s: no planned stop\n' "$name"
    return 0
  fi
  [[ $minutes =~ ^[0-9]{1,5}$ ]] && [ "$((10#$minutes))" -ge 1 ] && [ "$((10#$minutes))" -le "$MAX_PLANNED_MINUTES" ] \
    || die "the time must be off, or from 1 to $MAX_PLANNED_MINUTES minutes: '$minutes'"
  now=$(date +%s)
  end=$((now + 10#$minutes * 60))
  mkdir -p "$RECORDS" || die "cannot make the folder $RECORDS"
  printf '%s %s\n' "$end" "$((now + STOP_WITHIN_SECS))" > "$RECORDS/planned-$name" || die "cannot write the mark of $name"
  printf '%s: planned stop until %s\n' "$name" "$(format_time "$end" '%Y-%m-%d %H:%M')"
}

record() {
  local name=$1 value=$2 time=$3
  [[ $name =~ ^[A-Za-z0-9._-]+$ && $time =~ ^[0-9]+$ ]] || usage_error
  case "$value" in up|absent|unreachable|unclear|planned) ;; *) usage_error ;; esac
  ! plan_is_used "$name" "$value" "$time" || value=planned
  mkdir -p "$RECORDS" || die "cannot make the folder $RECORDS"
  printf '%s\tagent\t%s\t%s\n' "$time" "$name" "$value" >> "$RECORDS/$(format_time "$time" %Y-%m-%d).tsv" \
    || die "cannot write the signal of $name"
  [ "$value" != up ] || rm -f -- "$RECORDS/alarm-$name" || die "cannot remove the alarm mark of $name"
  printf '%s\n' "$value"
}

alarm() {
  local name state since value now first=0 reason names=()
  now=$(date +%s)
  while IFS= read -r name; do
    read -r state since value < <(state_of "$name" "$now")
    [ "$state-$value" = down-unreachable ] || continue
    [ ! -e "$RECORDS/alarm-$name" ] || continue
    names+=("$name")
    if [ "$first" -eq 0 ] || [ "$since" -lt "$first" ]; then first=$since; fi
  done < <(registered_agents)
  [ "${#names[@]}" -gt 0 ] || return 0
  reason="check: uptime ${names[*]} cannot be reached from this computer since $(format_time "$first" '%Y-%m-%d %H:%M') - examine the other computer and the network; the agent can still work there, so do not start it here"
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  fm_wake_append check "uptime-unreachable-$now" "$reason" || die "the alarm could not be queued: $reason"
  for name in "${names[@]}"; do
    : > "$RECORDS/alarm-$name" || die "cannot mark the alarm of $name"
  done
  printf '%s\n' "$reason"
}

orchestrator_signal() (
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  . "$SCRIPT_DIR/fm-session-lock-lib.sh"
  fm_session_lock_inspect "$STATE"
  case "$FM_LOCK_INSPECT_LIVE_HARNESS" in
    true) printf 'up\n' ;;
    false) printf 'absent\n' ;;
    *) printf 'unclear\n' ;;
  esac
)

record_machine() {
  local now=$1 sample='' time machine
  local pattern='^epoch=([0-9]+) (mem_avail_mb=.*)$'
  { IFS= read -r sample < "$MACHINE_SAMPLE"; } 2>/dev/null || return 0
  [[ $sample =~ $pattern ]] || return 0
  time=${BASH_REMATCH[1]}
  sample=${BASH_REMATCH[2]}
  [ "$((now - time))" -lt "$MACHINE_SAMPLE_VALID_SECS" ] || return 0
  machine=$(hostname 2>/dev/null) || machine=unknown
  mkdir -p "$RECORDS" || die "cannot make the folder $RECORDS"
  printf '%s\tmachine\t%s\t%s\n' "$time" "${machine%%.*}" "$sample" >> "$RECORDS/$(format_time "$time" %Y-%m-%d).tsv" \
    || die "cannot write the machine line"
}

alarm_user() {
  local state since value text
  read -r state since value < <(state_of "$ORCHESTRATOR" "$1")
  [ "$state-$value" = down-absent ] || return 0
  [ ! -e "$RECORDS/alarm-$ORCHESTRATOR" ] || return 0
  : > "$RECORDS/alarm-$ORCHESTRATOR" || die "cannot mark the alarm of $ORCHESTRATOR"
  text="The Orchestrator does not run since $(format_time "$since" '%Y-%m-%d %H:%M'). Start it again. If you closed it, no action is necessary."
  (
    user_exec=${FM_WEDGE_ALARM_EXEC:-}
    . "$SCRIPT_DIR/fm-supervise-daemon.sh"
    FM_WEDGE_ALARM_EXEC=$user_exec
    export WEDGE_ALARM_TITLE='firstmate: the Orchestrator does not run'
    wedge_alarm_notify "$text" "$RECORDS/alarm-$ORCHESTRATOR"
  )
}

measure() {
  local now
  now=$(date +%s)
  record "$ORCHESTRATOR" "$(orchestrator_signal)" "$now" >/dev/null
  record_machine "$now"
  alarm_user "$now"
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
case "${1:-}:$#" in
  show:1|alarm:1|measure:1|planned:3|record:4) ;;
  *) usage_error ;;
esac
[ -e "$CONFIG/uptime" ] || die "the uptime signal is off, because $CONFIG/uptime does not exist"
"$@"
