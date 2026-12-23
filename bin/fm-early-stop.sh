#!/usr/bin/env bash
set -u

FM_ES_SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-resource-limits-lib.sh
. "$FM_ES_SCRIPT_DIR/fm-resource-limits-lib.sh"

FM_ES_PROC=${FM_PROC_ROOT_OVERRIDE:-/proc}
FM_ES_SWAP_IN_PAGES_PER_SECOND=100
FM_ES_SAMPLES_TO_ACT=3
FM_ES_GRACE_SECONDS=5
FM_ES_ROUNDS=10
FM_ES_STATUS_KEY=early-stop
FM_ES_CALL_SECONDS=5
FM_ES_STEP_SECONDS=${FM_EARLY_STOP_STEP_SECONDS:-$((FM_MACHINE_SAMPLE_MAX_AGE - 15))}

fm_es_usage() {
  printf '%s\n' \
    'usage: fm-early-stop.sh step | lost | clear-locks <task-id> <worktree> | relaunched <task-id>' \
    '' \
    'Stop agent work on this machine before memory runs out.' \
    'It acts only with an early-stop line in config/machine-guard (docs/configuration.md "Machine guard").' \
    '' \
    'step         Judge the newest measurement in state/.machine-sample. The machine monitor runs it' \
    '             after each sample, in the local root home.' \
    'lost         Reset the count after a measurement that could not be written.' \
    'clear-locks  Before a new start of a task with an early stop record, move aside the git lock' \
    '             files of its copy. It refuses when a shared lock exists or a process uses the copy.' \
    'relaunched   Note that a new agent started. The record stays until that agent works.' \
    '' \
    'The condition is available memory under stop-avail-gb, or under warn-avail-gb with a swap-in' \
    "rate of $FM_ES_SWAP_IN_PAGES_PER_SECOND pages each second or more. It must be true in $FM_ES_SAMPLES_TO_ACT measurements in sequence." \
    'One action stops the heavy tests of identified agents. When there are none, one action stops the' \
    'newest identified ship or scout worker. An agent is identified only by the launch marker and the' \
    'task environment of its own start, in the terminal of the recorded endpoint of the task.' \
    'A process without a terminal also needs the terminal variables of that endpoint.' \
    'Without certain identification, nothing of that task is stopped.' \
    'A running agent that cannot be identified, and can be the newest worker, protects all workers.' \
    "Each terminal tool call ends after $FM_ES_CALL_SECONDS s, and one step ends after $FM_ES_STEP_SECONDS s." \
    'The next step completes an interrupted stop that left a process suspended or ended the agent after a freeze.' \
    'It removes the record of a stop that froze nothing, or that left the agent running with nothing suspended.' \
    'Before that it continues each process that the stop froze, also one whose suspension still waits.' \
    'A process that was suspended before the stop, or had a suspension waiting, is not one that the stop froze.' \
    'A stop that ended an agent keeps its record until the report is complete, and a failed report stops no other work.' \
    'A step that reaches its limit writes one record for each low memory period.'
}

fm_es_load() {
  # shellcheck source=bin/fm-wake-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-wake-lib.sh"
  # shellcheck source=bin/fm-secondmate-registry-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-secondmate-registry-lib.sh"
  # shellcheck source=bin/fm-agent-process-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-agent-process-lib.sh"
  # shellcheck source=bin/fm-backend.sh
  . "$FM_ES_SCRIPT_DIR/fm-backend.sh"
  # shellcheck source=bin/fm-busy-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-busy-lib.sh"
  # shellcheck source=bin/fm-timeout-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-timeout-lib.sh"
}

fm_es_enabled() {
  local rc=0
  fm_machine_guard_read "${FM_CONFIG_OVERRIDE:-${FM_HOME:-$FM_ES_SCRIPT_DIR/..}/config}" 2>/dev/null || rc=$?
  [ "$rc" -eq 0 ] && [ "$FM_MG_EARLY_STOP" = 1 ]
}

fm_es_supported() {
  [ -r "$FM_ES_PROC/vmstat" ] && [ -r /proc/self/stat ]
}

fm_es_report_once() {
  local slug=$1 message=$2 told="$STATE/.early-stop.told"
  ! grep -qxF -- "$slug" "$told" 2>/dev/null || return 0
  fm_wake_append check "$FM_ES_STATUS_KEY:$slug:$(date +%s)" "check: early-stop: $message" || return 1
  printf '%s\n' "$slug" >>"$told"
}

fm_es_save() {
  printf '%s %s %s\n' "$1" "$2" "$3" >"$STATE/.early-stop"
}

fm_es_pswpin() {
  local key value
  while read -r key value; do
    [ "$key" != pswpin ] || { printf '%s\n' "$value"; return 0; }
  done <"$FM_ES_PROC/vmstat"
  return 1
}

fm_es_condition() {
  local avail_mb=$1 swap_in_rate=$2
  [ "$avail_mb" -lt "$FM_MG_STOP_AVAIL_MB" ] && return 0
  [ "$avail_mb" -lt "$FM_MG_WARN_AVAIL_MB" ] && [ "$swap_in_rate" -ge "$FM_ES_SWAP_IN_PAGES_PER_SECOND" ]
}

fm_es_measure() {
  local count=0 epoch=0 pswpin=0 now_pswpin gap rate=0
  { read -r count epoch pswpin <"$STATE/.early-stop"; } 2>/dev/null || true
  [[ "$count $epoch $pswpin" =~ ^[0-9]+\ [0-9]+\ [0-9]+$ ]] || { count=0 epoch=0 pswpin=0; }
  if ! fm_machine_sample_read "$STATE/.machine-sample" ||
    [ $(($(date +%s) - FM_MS_EPOCH)) -gt "$FM_MACHINE_SAMPLE_MAX_AGE" ] ||
    ! now_pswpin=$(fm_es_pswpin); then
    fm_es_save 0 0 0
    return 1
  fi
  [ "$FM_MS_EPOCH" != "$epoch" ] || return 1
  gap=$((FM_MS_EPOCH - epoch))
  if [ "$gap" -gt 0 ] && [ "$gap" -le "$FM_MACHINE_SAMPLE_MAX_AGE" ]; then
    rate=$(((now_pswpin - pswpin) / gap))
  else
    count=0
  fi
  if fm_es_condition "$FM_MS_AVAIL_MB" "$rate"; then
    count=$((count + 1))
  else
    count=0
    rm -f "$STATE/.early-stop.told"
  fi
  fm_es_save "$count" "$FM_MS_EPOCH" "$now_pswpin"
  FM_ES_EPOCH=$FM_MS_EPOCH
  FM_ES_PSWPIN=$now_pswpin
  FM_ES_VALUES="available memory $FM_MS_AVAIL_MB MB, stop level $FM_MG_STOP_AVAIL_MB MB, warning level $FM_MG_WARN_AVAIL_MB MB, swap-in $rate pages each second"
  [ "$count" -ge "$FM_ES_SAMPLES_TO_ACT" ]
}

fm_es_stat() {
  local line='' fields
  { IFS= read -r -d '' line <"/proc/$1/stat" || [ -n "$line" ]; } 2>/dev/null || return 1
  read -r -d '' -a fields <<<"${line##*) }" || true
  FM_ES_STAT_STATE=${fields[0]}
  FM_ES_STAT_PPID=${fields[1]}
  FM_ES_STAT_TTY=${fields[4]}
  FM_ES_STAT_START=${fields[19]}
}

fm_es_snapshot() {
  local dir pid
  unset FM_ES_PPID FM_ES_START FM_ES_KIDS FM_ES_AGENT FM_ES_TTY FM_ES_PSTATE
  declare -gA FM_ES_PPID=() FM_ES_START=() FM_ES_KIDS=() FM_ES_AGENT=() FM_ES_TTY=() FM_ES_PSTATE=()
  for dir in /proc/[0-9]*; do
    pid=${dir#/proc/}
    fm_es_stat "$pid" || continue
    FM_ES_PPID[$pid]=$FM_ES_STAT_PPID
    FM_ES_START[$pid]=$FM_ES_STAT_START
    FM_ES_TTY[$pid]=$FM_ES_STAT_TTY
    FM_ES_PSTATE[$pid]=$FM_ES_STAT_STATE
    FM_ES_KIDS[$FM_ES_STAT_PPID]+=" $pid"
  done
}

fm_es_argv() {
  local word
  FM_ES_ARGV=()
  { while IFS= read -r -d '' word; do FM_ES_ARGV+=("$word"); done <"/proc/$1/cmdline"; } 2>/dev/null
}

fm_es_marks() {
  local entry name
  local -A variables=()
  FM_ES_ENV_ID='' FM_ES_ENV_INBOX='' FM_ES_ENV_LAUNCH='' FM_ES_ENV_TERMINAL=''
  {
    while IFS= read -r -d '' entry; do
      case "$entry" in
        FM_TASK_ID=*) FM_ES_ENV_ID=${entry#*=} ;;
        FM_TASK_INBOX=*) FM_ES_ENV_INBOX=${entry#*=} ;;
        FM_AGENT_LAUNCH=*) FM_ES_ENV_LAUNCH=${entry#*=} ;;
        TMUX=* | TMUX_PANE=* | STY=* | WINDOW=* | ZELLIJ_SESSION_NAME=* | ZELLIJ_PANE_ID=* | HERDR_PANE_ID=* | HC_TERMINAL_ID=*)
          variables[${entry%%=*}]=${entry#*=}
          ;;
      esac
    done <"/proc/$1/environ"
  } 2>/dev/null
  for name in TMUX TMUX_PANE STY WINDOW ZELLIJ_SESSION_NAME ZELLIJ_PANE_ID HERDR_PANE_ID HC_TERMINAL_ID; do
    FM_ES_ENV_TERMINAL+="${variables[$name]:-};"
  done
}

fm_es_is_agent() {
  local pid=$1 name=''
  if [ -z "${FM_ES_AGENT[$pid]:-}" ]; then
    { IFS= read -r name <"/proc/$pid/comm"; } 2>/dev/null || true
    fm_es_argv "$pid"
    FM_ES_AGENT[$pid]=$(fm_agent_process_classify "$name" "${FM_ES_ARGV[0]:-}" "${FM_ES_ARGV[*]:-}" "$pid")
  fi
  [ "${FM_ES_AGENT[$pid]}" = agent ]
}

fm_es_descendants() {
  local queue=("$1") index=0 kid
  while [ "$index" -lt "${#queue[@]}" ]; do
    for kid in ${FM_ES_KIDS[${queue[$index]}]:-}; do
      queue+=("$kid")
    done
    index=$((index + 1))
  done
  [ "${#queue[@]}" -lt 2 ] || printf '%s\n' "${queue[@]:1}"
}

fm_es_has_ancestor_in() {
  local pid=$1 set=" $2 " steps=0
  while pid=${FM_ES_PPID[$pid]:-0} && [ "$pid" -gt 1 ] && [ "$steps" -lt 256 ]; do
    case "$set" in *" $pid "*) return 0 ;; esac
    steps=$((steps + 1))
  done
  return 1
}

fm_es_lock_holders() {
  local state pid
  FM_ES_LOCKED=' '
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]}"; do
    pid=''
    { read -r pid <"$state/.lock"; } 2>/dev/null || true
    [ -z "$pid" ] || FM_ES_LOCKED+="$pid "
  done
}

fm_es_index_marked() {
  local pid
  unset FM_ES_MARKED FM_ES_TERMINAL FM_ES_UNMARKED
  declare -gA FM_ES_MARKED=() FM_ES_TERMINAL=() FM_ES_UNMARKED=()
  for pid in "${!FM_ES_START[@]}"; do
    fm_es_marks "$pid"
    [ -n "$FM_ES_ENV_INBOX" ] || continue
    if [ -z "$FM_ES_ENV_LAUNCH" ]; then
      FM_ES_UNMARKED["$FM_ES_ENV_INBOX|$FM_ES_ENV_ID"]+=" $pid"
      continue
    fi
    FM_ES_MARKED["$FM_ES_ENV_INBOX|$FM_ES_ENV_LAUNCH"]+=" $pid:$FM_ES_ENV_ID"
    FM_ES_TERMINAL[$pid]=$FM_ES_ENV_TERMINAL
  done
}

fm_es_endpoint_pid() {
  local meta=$1 backend target
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta") || return 1
  case "$backend" in
    tmux) tmux list-panes -t "=${target%%:*}:=${target#*:}" -F '#{pane_pid}' 2>/dev/null | cat ;;
    hc) fm_backend_source hc && fm_backend_hc_get "$target" | jq -r '.foreground.pid // empty' 2>/dev/null ;;
    herdr)
      fm_backend_source herdr &&
        fm_backend_herdr_cli "${target%%:*}" pane process-info --pane "${target#*:}" 2>/dev/null |
        jq -r '.result.process_info.shell_pid // empty' 2>/dev/null
      ;;
    *) return 1 ;;
  esac
}

fm_es_endpoint() {
  local backend pids pid rc=0
  FM_ES_PANES=()
  backend=$(fm_backend_of_meta "$1")
  FM_ES_ENDPOINT_CAUSE="the $backend tool gave no answer"
  [ -z "${FM_ES_SILENT[$backend]:-}" ] || return 1
  pids=$(fm_run_timed "$FM_ES_CALL_SECONDS" "$BASH" "${BASH_SOURCE[0]}" endpoint-pid "$1") || rc=$?
  if [ "$rc" -eq 124 ]; then
    FM_ES_SILENT[$backend]=1
    return 1
  fi
  FM_ES_ENDPOINT_CAUSE="its recorded $backend terminal cannot be read"
  [ "$rc" -eq 0 ] || return 1
  for pid in $pids; do
    [[ $pid =~ ^[0-9]+$ ]] || continue
    fm_es_stat "$pid" || continue
    [ "$FM_ES_STAT_TTY" = 0 ] || FM_ES_PANES+=("$FM_ES_STAT_TTY:$pid")
  done
  [ "${#FM_ES_PANES[@]}" -gt 0 ]
}

fm_es_pane_of() {
  local agent=$1 limited=$2 pane
  for pane in ${FM_ES_PANES[@]+"${FM_ES_PANES[@]}"}; do
    if [ "${FM_ES_TTY[$agent]:-0}" = "${pane%%:*}" ] ||
      { [ -n "$limited" ] && fm_es_has_ancestor_in "$agent" "${pane#*:}"; }; then
      FM_ES_PANE=$pane
      return 0
    fi
  done
  return 1
}

fm_es_in_copy() {
  local cwd
  [ -n "$2" ] || return 1
  cwd=$(readlink "/proc/$1/cwd" 2>/dev/null) || return 1
  case "$cwd/" in "$2"/*) return 0 ;; esac
  return 1
}

fm_es_tied() {
  local pid=$1 tty=$2 copy=$3 terminal=$4
  if [ "${FM_ES_TTY[$pid]:-0}" != 0 ]; then
    [ "${FM_ES_TTY[$pid]}" = "$tty" ]
    return
  fi
  [ "${FM_ES_TERMINAL[$pid]:-}" = "$terminal" ] && fm_es_in_copy "$pid" "$copy"
}

fm_es_hosts_terminal() {
  local member
  for member in $(fm_es_descendants "$1"); do
    [ "${FM_ES_TTY[$member]:-0}" = 0 ] || [ "${FM_ES_TTY[$member]}" = "$2" ] || return 0
  done
  return 1
}

fm_es_tied_pids() {
  local kind id tty copy key entry pid
  IFS='|' read -r kind id tty copy key <<<"${FM_ES_FACTS[$1]}"
  for entry in ${FM_ES_MARKED[$key]:-}; do
    pid=${entry%%:*}
    [ "$kind" = secondmate ] || [ "${entry#*:}" = "$id" ] || continue
    fm_es_tied "$pid" "$tty" "$copy" "${FM_ES_ENDPOINTS[$1]}" && ! fm_es_hosts_terminal "$pid" "$tty" &&
      printf '%s\n' "$pid"
  done
}

fm_es_spawn_epoch() {
  FM_ES_SPAWN=''
  [[ $1 =~ ^s([0-9]+)\. ]] || return 0
  FM_ES_SPAWN=${BASH_REMATCH[1]}
}

fm_es_block() {
  local id=$1 gen=$2 why=$3
  fm_es_spawn_epoch "$gen"
  [ "${FM_ES_SPAWN:-9999999999}" -ge "$FM_ES_BLOCK_EPOCH" ] || return 0
  FM_ES_BLOCK=$id
  FM_ES_BLOCK_WHY=$why
  FM_ES_BLOCK_EPOCH=${FM_ES_SPAWN:-9999999999}
}

fm_es_note_unprotected() {
  local key=$1 id=$2 meta=$3 pid agents='' limited where=''
  for pid in ${FM_ES_UNMARKED[$key]:-}; do
    case "$FM_ES_LOCKED" in *" $pid "*) continue ;; esac
    ! fm_es_is_agent "$pid" || agents+=" $pid"
  done
  [ -n "$agents" ] || return 0
  if ! fm_es_endpoint "$meta"; then
    fm_es_report_once "unread-$id" "the agent of task $id cannot be identified because $FM_ES_ENDPOINT_CAUSE, so that agent is not stopped; $FM_ES_VALUES"
    return 0
  fi
  limited=$(fm_meta_get "$meta" tenant)
  for pid in $agents; do
    fm_es_pane_of "$pid" "$limited" || continue
    [ "${meta%/*}" -ef "$STATE" ] || where=" (records in ${meta%/*})"
    FM_ES_UNPROTECTED+=("$id$where")
    return 0
  done
}

fm_es_identify_record() {
  local state=$1 canonical=$2 meta=$3 id kind gen key tty='' terminal='' copy entry pid agents=' ' others='' top=0 count=0 limited pane why
  id=${meta##*/}
  id=${id%.meta}
  kind=$(fm_meta_get "$meta" kind)
  case "$kind" in ship | scout | secondmate) ;; *) return 0 ;; esac
  gen=$(fm_meta_get "$meta" spawn_gen)
  [ -n "$gen" ] || return 0
  key="$canonical/$id.inbox|$gen"
  if [ -z "${FM_ES_MARKED[$key]:-}" ]; then
    [ "$kind" = secondmate ] || FM_ES_WITHOUT_MARK+=("$canonical/$id.inbox|$id" "$id" "$meta")
    return 0
  fi
  fm_es_endpoint "$meta" || true
  limited=$(fm_meta_get "$meta" tenant)
  copy=$(fm_meta_get "$meta" worktree)
  { [ -n "$copy" ] && copy=$(CDPATH='' cd -- "$copy" 2>/dev/null && pwd -P); } || copy=''
  for entry in ${FM_ES_MARKED[$key]}; do
    pid=${entry%%:*}
    [ "$kind" = secondmate ] || [ "${entry#*:}" = "$id" ] || continue
    fm_es_is_agent "$pid" || continue
    if fm_es_pane_of "$pid" "$limited"; then
      agents+="$pid "
    else
      others+=" $pid"
    fi
  done
  for pid in $agents; do
    fm_es_has_ancestor_in "$pid" "$agents" || { top=$pid; count=$((count + 1)); }
  done
  if [ "$count" -gt 1 ]; then
    FM_ES_NOTES+=("unclear-$id|more than one agent has the marks of task $id in its terminal, so nothing of that task is stopped")
    [ "$kind" = secondmate ] || fm_es_block "$id" "$gen" 'more than one agent has its marks'
    return 0
  fi
  pane=${FM_ES_PANES[0]:-}
  if [ "$count" -eq 1 ] && fm_es_pane_of "$top" "$limited"; then
    pane=$FM_ES_PANE
  fi
  if [ -n "$pane" ]; then
    tty=${pane%%:*}
    fm_es_marks "${pane#*:}"
    terminal=$FM_ES_ENV_TERMINAL
  fi
  if [ "$count" -eq 0 ] && [ -n "$others" ]; then
    why='it is not in the recorded terminal of the task'
    [ -n "$pane" ] || why=$FM_ES_ENDPOINT_CAUSE
    FM_ES_NOTES+=("unread-$id|the agent of task $id cannot be identified because $why, so that agent is not stopped")
    [ "$kind" = secondmate ] || fm_es_block "$id" "$gen" "$why"
    others=''
  fi
  for pid in $others; do
    [ "$count" -eq 1 ] && fm_es_has_ancestor_in "$pid" "$top" && continue
    FM_ES_NOTES+=("stray-$id|an agent with the marks of task $id is not in the recorded terminal of the task, so that agent is not stopped")
    break
  done
  if [ "$kind" != secondmate ]; then
    case "$FM_ES_LOCKED" in *" $top "*) return 0 ;; esac
  fi
  FM_ES_FACTS["$state/$id"]="$kind|$id|$tty|$copy|$key"
  FM_ES_ENDPOINTS["$state/$id"]=$terminal
  for entry in ${FM_ES_MARKED[$key]}; do
    pid=${entry%%:*}
    [ -n "$tty" ] && [ "${FM_ES_TTY[$pid]:-0}" = 0 ] && [ "${FM_ES_TERMINAL[$pid]:-}" != "$terminal" ] || continue
    [ "$kind" = secondmate ] || [ "${entry#*:}" = "$id" ] || continue
    ! fm_es_has_ancestor_in "$pid" "$top" || continue
    fm_es_in_copy "$pid" "$copy" || continue
    fm_es_is_heavy "$pid" || continue
    FM_ES_NOTES+=("foreign-$id|a heavy test with the marks of task $id comes from another terminal, so it is not stopped")
    break
  done
  FM_ES_TASKS+=("$top|$state|$id|$gen")
  [ "$count" -eq 0 ] || [ "$kind" = secondmate ] || FM_ES_WORKERS+=("$top|$state|$id|$gen")
}

fm_es_identify() {
  local state canonical meta
  FM_ES_WORKERS=() FM_ES_TASKS=() FM_ES_NOTES=() FM_ES_UNPROTECTED=() FM_ES_WITHOUT_MARK=()
  FM_ES_BLOCK='' FM_ES_BLOCK_WHY='' FM_ES_BLOCK_EPOCH=0
  unset FM_ES_FACTS FM_ES_ENDPOINTS
  declare -gA FM_ES_FACTS=() FM_ES_ENDPOINTS=()
  fm_es_snapshot
  fm_es_lock_holders
  fm_es_index_marked
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]}"; do
    canonical=$(CDPATH='' cd -- "$state" 2>/dev/null && pwd -P) || continue
    for meta in "$state"/*.meta; do
      [ -f "$meta" ] || continue
      fm_es_identify_record "$state" "$canonical" "$meta"
    done
  done
}

fm_es_is_heavy() {
  local pattern command separators=$'[;&|(\n]'
  fm_es_argv "$1"
  command="${FM_ES_ARGV[*]//$separators/_}"
  [ -n "$command" ] || return 1
  for pattern in "${FM_MG_HEAVY[@]}"; do
    printf '%s\n' "$command" | grep -Eq -- "$pattern" && return 0
  done
  return 1
}

fm_es_own_process() {
  [ "$1" = $$ ] || fm_es_has_ancestor_in "$1" $$ || fm_es_has_ancestor_in $$ "$1"
}

fm_es_protected() {
  local pid=$1 top=$2 steps=0
  while [ "$pid" -gt 1 ] && [ "$pid" != "$top" ] && [ "$steps" -lt 256 ]; do
    case "$FM_ES_LOCKED" in *" $pid "*) return 0 ;; esac
    pid=${FM_ES_PPID[$pid]:-0}
    steps=$((steps + 1))
  done
  return 1
}

fm_es_killable() {
  [ "$1" != "$2" ] && [ "${FM_ES_PSTATE[$1]:-Z}" != Z ] && ! fm_es_own_process "$1" && ! fm_es_protected "$1" "$2"
}

fm_es_heavy_of_task() {
  local agent state id pid member pool
  IFS='|' read -r agent state id _ <<<"$1"
  pool=$(fm_es_tied_pids "$state/$id")
  [ "$agent" = 0 ] || pool+=" $(fm_es_descendants "$agent")"
  for pid in $pool; do
    fm_es_killable "$pid" "$agent" || continue
    ! fm_es_is_agent "$pid" || continue
    fm_es_is_heavy "$pid" || continue
    for member in "$pid" $(fm_es_descendants "$pid"); do
      [ -z "${FM_ES_CHOSEN[$member]:-}" ] || continue
      fm_es_killable "$member" "$agent" || continue
      ! fm_es_is_agent "$member" || continue
      FM_ES_CHOSEN[$member]=1
      FM_ES_TARGETS+=("$member:${FM_ES_START[$member]}")
      case " ${FM_ES_HEAVY_RECORDS[*]:-} " in *" $1 "*) ;; *) FM_ES_HEAVY_RECORDS+=("$1") ;; esac
    done
  done
}

fm_es_heavy_targets() {
  local record
  FM_ES_TARGETS=() FM_ES_HEAVY_RECORDS=()
  unset FM_ES_CHOSEN
  declare -gA FM_ES_CHOSEN=()
  for record in ${FM_ES_TASKS[@]+"${FM_ES_TASKS[@]}"}; do
    fm_es_heavy_of_task "$record"
  done
  [ "${#FM_ES_TARGETS[@]}" -gt 0 ]
}

fm_es_signal() {
  local pid=$1 start=$2 signal=$3
  fm_es_stat "$pid" && [ "$FM_ES_STAT_START" = "$start" ] && kill -s "$signal" "$pid" 2>/dev/null
}

fm_es_running() {
  local target
  for target in "$@"; do
    fm_es_stat "${target%%:*}" && [ "$FM_ES_STAT_START" = "${target#*:}" ] && [ "$FM_ES_STAT_STATE" != Z ] && return 0
  done
  return 1
}

fm_es_suspended() {
  local target
  for target in "$@"; do
    fm_es_stat "${target%%:*}" && [ "$FM_ES_STAT_START" = "${target#*:}" ] && [ "$FM_ES_STAT_STATE" = T ] && return 0
  done
  return 1
}

fm_es_kill() {
  local target
  for target in "$@"; do
    fm_es_signal "${target%%:*}" "${target#*:}" KILL || true
  done
}

fm_es_wait_then_kill() {
  local tries=$((FM_ES_GRACE_SECONDS * 10))
  while [ "$tries" -gt 0 ] && fm_es_running "$@"; do
    sleep 0.1
    tries=$((tries - 1))
  done
  fm_es_kill "$@"
}

fm_es_terminate() {
  local target
  for target in "$@"; do
    fm_es_signal "${target%%:*}" "${target#*:}" TERM || true
  done
  fm_es_wait_then_kill "$@"
}

fm_es_status() {
  local state=$1 id=$2 verb=$3 note=$4
  printf '%s [key=%s] [at=%s]: %s\n' "$verb" "$FM_ES_STATUS_KEY" "$(date +%s)" "$note" >>"$state/$id.status"
}

fm_es_stop_heavy() {
  local record state id stopped_ids=''
  fm_es_terminate "${FM_ES_TARGETS[@]}"
  for record in "${FM_ES_HEAVY_RECORDS[@]}"; do
    IFS='|' read -r _ state id _ <<<"$record"
    stopped_ids+=" $id"
    fm_es_status "$state" "$id" working "the early stop ended a heavy test of this task: $FM_ES_VALUES"
  done
  fm_wake_append check "$FM_ES_STATUS_KEY:tests:$(date +%s)" \
    "check: early-stop: stopped the heavy tests of:$stopped_ids; reason: memory is low; $FM_ES_VALUES"
}

fm_es_newest_worker() {
  local record pid start best=-1
  FM_ES_NEWEST=''
  for record in "${FM_ES_WORKERS[@]}"; do
    pid=${record%%|*}
    start=${FM_ES_START[$pid]:-0}
    [ "$start" -gt "$best" ] || continue
    best=$start
    FM_ES_NEWEST=$record
  done
  [ -n "$FM_ES_BLOCK" ] || return 0
  [ -n "$FM_ES_NEWEST" ] || return 0
  fm_es_spawn_epoch "${FM_ES_NEWEST##*|}"
  [ "$FM_ES_BLOCK_EPOCH" -lt "${FM_ES_SPAWN:-0}" ] || FM_ES_NEWEST=''
}

fm_es_lock_task() {
  local state=$1 id=$2
  fm_lock_try_acquire "$state/.control-$id.lock" || return 1
  fm_lock_try_acquire "$state/.spawn-$id.lock" && return 0
  fm_lock_release "$state/.control-$id.lock"
  return 1
}

fm_es_unlock_task() {
  fm_lock_release "$1/.spawn-$2.lock"
  fm_lock_release "$1/.control-$2.lock"
}

fm_es_task_processes() {
  local agent=$1 pid
  for pid in $(fm_es_descendants "$agent") $(fm_es_tied_pids "$2"); do
    ! fm_es_killable "$pid" "$agent" || printf '%s\n' "$pid"
  done
}

fm_es_stop_waits() {
  local key value
  while read -r key value; do
    case "$key" in SigPnd: | ShdPnd:) [ "$((16#$value & 0x3c0000))" -eq 0 ] || return 0 ;; esac
  done 2>/dev/null <"/proc/$1/status"
  return 1
}

fm_es_note_freeze() {
  fm_es_stat "$1" || return 0
  [ "$FM_ES_STAT_STATE" != T ] || return 0
  ! fm_es_stop_waits "$1" || return 0
  printf 'frozen=%s:%s\n' "$1" "$FM_ES_STAT_START" >>"$2.early-stop"
}

fm_es_freeze() {
  local round pid added
  unset FM_ES_FROZEN
  declare -gA FM_ES_FROZEN=()
  FM_ES_ORDER=()
  for ((round = 0; round < FM_ES_ROUNDS; round++)); do
    fm_es_snapshot
    fm_es_index_marked
    added=0
    for pid in $(fm_es_task_processes "$1" "$2"); do
      [ -z "${FM_ES_FROZEN[$pid]:-}" ] || continue
      fm_es_note_freeze "$pid" "$2"
      fm_es_signal "$pid" "${FM_ES_START[$pid]}" STOP || continue
      FM_ES_FROZEN[$pid]=${FM_ES_START[$pid]}
      FM_ES_ORDER+=("$pid")
      added=1
    done
    [ "$added" = 1 ] || return 0
  done
}

fm_es_kill_frozen() {
  local index pid start name
  local -a gits=()
  for ((index = ${#FM_ES_ORDER[@]} - 1; index >= 0; index--)); do
    pid=${FM_ES_ORDER[$index]}
    start=${FM_ES_FROZEN[$pid]}
    name=''
    { IFS= read -r name <"/proc/$pid/comm"; } 2>/dev/null || true
    if [ "$name" != git ]; then
      fm_es_signal "$pid" "$start" KILL || true
      continue
    fi
    fm_es_signal "$pid" "$start" TERM || true
    gits+=("$pid:$start")
  done
  [ "${#gits[@]}" -gt 0 ] || return 0
  for pid in "${gits[@]}"; do
    fm_es_signal "${pid%%:*}" "${pid#*:}" CONT || true
  done
  fm_es_wait_then_kill "${gits[@]}"
}

fm_es_end_worker() {
  local agent=$1 task=$2 start=${FM_ES_START[$1]} round pid left
  fm_es_note_freeze "$agent" "$task"
  fm_es_signal "$agent" "$start" STOP || return 1
  fm_es_freeze "$agent" "$task"
  printf 'ending=1\n' >>"$task.early-stop"
  fm_es_kill_frozen
  fm_es_signal "$agent" "$start" KILL || true
  for ((round = 0; round < FM_ES_ROUNDS; round++)); do
    fm_es_snapshot
    fm_es_index_marked
    left=$(fm_es_task_processes "$agent" "$task")
    [ -n "$left" ] || return 0
    for pid in $left; do
      fm_es_signal "$pid" "${FM_ES_START[$pid]}" KILL || true
    done
    sleep 0.1
  done
  fm_es_report_once "left-${task##*/}" "processes of worker ${task##*/} still appear after $FM_ES_ROUNDS rounds; $FM_ES_VALUES"
}

fm_es_record_stop() {
  local state=$1 id=$2 gen=$3 agent=$4
  printf 'epoch=%s\nworker=%s\nspawn_gen=%s\nreason=memory is low\nvalues=%s\nagent=%s:%s\n' \
    "$(date +%s)" "$id" "$gen" "$FM_ES_VALUES" "$agent" "${FM_ES_START[$agent]}" >"$state/$id.early-stop"
}

fm_es_report_stop() {
  local state=$1 id=$2 epoch key
  epoch=$(fm_meta_get "$state/$id.early-stop" epoch)
  key="$FM_ES_STATUS_KEY:$id:$epoch"
  if ! grep -q "; stop $epoch\$" "$state/$id.status" 2>/dev/null; then
    fm_wake_queued_keys check | grep -qxF -- "$key" || fm_wake_append check "$key" \
      "check: early-stop: stopped worker $id (records in $state); reason: memory is low; $FM_ES_VALUES" || return 1
    fm_es_status "$state" "$id" blocked "the early stop stopped this worker: $FM_ES_VALUES; the copy is unchanged; run bin/fm-control.sh $id relaunch when memory is above the warning level; stop $epoch"
  fi
  printf 'stopped=1\n' >>"$state/$id.early-stop"
}

fm_es_stop_locked_worker() {
  local chosen=$1 pid state id gen
  IFS='|' read -r pid state id gen <<<"$chosen"
  fm_es_identify
  [ "${#FM_ES_WORKERS[@]}" -gt 0 ] || return 1
  fm_es_newest_worker
  [ "$FM_ES_NEWEST" = "$chosen" ] || return 1
  fm_es_record_stop "$state" "$id" "$gen" "$pid" || return 1
  fm_es_end_worker "$pid" "$state/$id" || { rm -f "$state/$id.early-stop"; return 1; }
  fm_es_report_stop "$state" "$id" || true
}

fm_es_stop_newest_worker() {
  local chosen pid state id gen rc=0
  chosen=$FM_ES_NEWEST
  IFS='|' read -r pid state id gen <<<"$chosen"
  if ! fm_es_lock_task "$state" "$id"; then
    fm_es_report_once "control-$id" "the newest worker $id is in a control action, so no worker is stopped; $FM_ES_VALUES"
    return 1
  fi
  fm_es_stop_locked_worker "$chosen" || rc=$?
  fm_es_unlock_task "$state" "$id"
  return "$rc"
}

fm_es_act() {
  local note heavy=0 blocked='' unprotected='' unmarked_list=''
  if ! fm_local_firstmate_state_dirs "$STATE"; then
    fm_es_report_once homes "the list of homes cannot be read ($FM_LOCAL_FIRSTMATE_ERROR), so nothing is stopped; $FM_ES_VALUES"
    return
  fi
  fm_es_identify
  fm_es_newest_worker
  ! fm_es_heavy_targets || heavy=1
  [ "$heavy" = 1 ] || [ -n "$FM_ES_NEWEST" ] || blocked=$FM_ES_BLOCK
  for note in ${FM_ES_NOTES[@]+"${FM_ES_NOTES[@]}"}; do
    case "${note%%|*}" in "unread-$blocked" | "unclear-$blocked") continue ;; esac
    fm_es_report_once "${note%%|*}" "${note#*|}; $FM_ES_VALUES"
  done
  if [ "$heavy" = 1 ]; then
    fm_es_stop_heavy
  elif [ -n "$FM_ES_NEWEST" ]; then
    fm_es_stop_newest_worker || return 0
  elif [ -n "$blocked" ]; then
    fm_es_report_once "newer-$blocked" "task $blocked can be the newest worker and cannot be identified because $FM_ES_BLOCK_WHY, so no worker is stopped; tell the user; $FM_ES_VALUES"
  else
    set -- ${FM_ES_WITHOUT_MARK[@]+"${FM_ES_WITHOUT_MARK[@]}"}
    while [ "$#" -gt 0 ]; do
      fm_es_note_unprotected "$1" "$2" "$3"
      shift 3
    done
    if [ "${#FM_ES_UNPROTECTED[@]}" -gt 0 ]; then
      printf -v unmarked_list '%s, ' "${FM_ES_UNPROTECTED[@]}"
      unprotected="these workers have no launch mark (started before the early-stop line, or with a compound launch command), so they are not protected: ${unmarked_list%, }; restart or finish them; "
    fi
    fm_es_report_once no-worker "no identified worker remains and memory is still low; new starts are refused; ${unprotected}tell the user; $FM_ES_VALUES"
  fi
  fm_es_save 0 "$FM_ES_EPOCH" "$FM_ES_PSWPIN"
}

fm_es_started_again() {
  grep -q '^new_start=' "$1" || [ "$(fm_meta_get "$2" spawn_gen)" != "$(fm_meta_get "$1" spawn_gen)" ]
}

fm_es_recover_task() {
  local state=$1 id=$2 record="$1/$2.early-stop" line agent acted=1
  local -a targets=()
  while IFS= read -r line; do
    case "$line" in frozen=*) targets+=("${line#frozen=}") ;; esac
  done <"$record"
  agent=$(fm_meta_get "$record" agent)
  if { [ "${#targets[@]}" -eq 0 ] && ! grep -q '^ending=' "$record"; } ||
    { fm_es_running "$agent" && ! fm_es_suspended "$agent" ${targets[@]+"${targets[@]}"}; }; then
    for line in ${targets[@]+"${targets[@]}"}; do
      fm_es_signal "${line%%:*}" "${line#*:}" CONT || true
    done
    rm -f "$record"
    return
  fi
  FM_ES_VALUES=$(fm_meta_get "$record" values)
  if fm_es_started_again "$record" "$state/$id.meta"; then
    fm_es_kill ${targets[@]+"${targets[@]}"}
    if grep -q '^ending=' "$record"; then
      fm_es_report_stop "$state" "$id"
    else
      printf 'stopped=1\n' >>"$record"
    fi
    return
  fi
  if fm_es_running "$agent"; then
    acted=0
    fm_es_identify
    [ -z "${FM_ES_FACTS[$state/$id]:-}" ] || fm_es_end_worker "${agent%%:*}" "$state/$id" || true
  fi
  fm_es_kill "$agent" ${targets[@]+"${targets[@]}"}
  fm_es_report_stop "$state" "$id" || return "$acted"
}

fm_es_recover() {
  local state record id found=1
  fm_local_firstmate_state_dirs "$STATE" || return 1
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]}"; do
    for record in "$state"/*.early-stop; do
      grep -q '^agent=' "$record" 2>/dev/null || continue
      ! grep -q '^stopped=' "$record" || continue
      id=${record##*/}
      id=${id%.early-stop}
      fm_es_lock_task "$state" "$id" || continue
      ! fm_es_recover_task "$state" "$id" || found=0
      fm_es_unlock_task "$state" "$id"
    done
  done
  return "$found"
}

fm_es_agent_works() {
  local state=$1 id=$2 record source
  if record=$(fm_busy_record_read "$state" "$id"); then
    read -r _ source _ <<<"$record"
    case "$source" in fm-*) ;; *) return 0 ;; esac
  fi
  [ "$state/$id.turn-ended" -nt "$state/$id.early-stop" ]
}

fm_es_close() {
  rm -f "$1/$2.early-stop"
  fm_es_status "$1" "$2" resolved "the task started again from the same copy, and its new agent works"
}

fm_es_close_working() {
  local state record id
  fm_local_firstmate_state_dirs "$STATE" || return 0
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]}"; do
    for record in "$state"/*.early-stop; do
      grep -q '^new_start=' "$record" 2>/dev/null || continue
      ! grep -q '^agent=' "$record" || grep -q '^stopped=' "$record" || continue
      id=${record##*/}
      id=${id%.early-stop}
      ! fm_es_agent_works "$state" "$id" || fm_es_close "$state" "$id"
    done
  done
}

fm_es_step() {
  local enabled=0 recovered=0
  fm_es_load
  fm_lock_try_acquire "$STATE/.early-stop.lock" || return 0
  unset FM_ES_SILENT
  declare -gA FM_ES_SILENT=()
  ! fm_es_enabled || enabled=1
  ! fm_es_recover || recovered=1
  fm_es_close_working
  if [ "$recovered" = 1 ]; then
    fm_es_save 0 0 0
  elif [ "$enabled" = 1 ]; then
    if ! fm_es_supported; then
      fm_es_report_once unsupported "not supported on this machine without /proc, so nothing is stopped"
    elif fm_es_measure; then
      fm_es_act
    fi
  fi
  fm_lock_release "$STATE/.early-stop.lock"
}

fm_es_bounded_step() {
  local rc=0
  fm_es_load
  fm_run_timed "$FM_ES_STEP_SECONDS" "$BASH" "${BASH_SOURCE[0]}" bounded-step || rc=$?
  [ "$rc" -ne 124 ] ||
    fm_es_report_once slow "a step did not finish in $FM_ES_STEP_SECONDS s because the tools were too slow, so nothing was stopped, or the next step completes the stop; tell the user"
  return "$rc"
}

fm_es_lost() {
  fm_es_enabled || return 0
  fm_es_load
  fm_es_save 0 0 0
}

fm_es_copy_user() {
  local copy=$1 pid cwd name
  fm_es_snapshot
  for pid in "${!FM_ES_START[@]}"; do
    fm_es_own_process "$pid" && continue
    cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null) || continue
    case "$cwd" in "$copy" | "$copy"/*) ;; *) continue ;; esac
    name=''
    { IFS= read -r name <"/proc/$pid/comm"; } 2>/dev/null || continue
    [ "$(fm_agent_process_classify_name "$name")" = shell ] && [ -z "${FM_ES_KIDS[$pid]:-}" ] && continue
    printf '%s (%s)\n' "$pid" "$name"
    return 0
  done
  return 1
}

fm_es_find_locks() {
  local lock branch_lock
  FM_ES_OWN_LOCKS=() FM_ES_SHARED_LOCKS=()
  while IFS= read -r -d '' lock; do
    FM_ES_OWN_LOCKS+=("$lock")
  done < <(find "$2" -path "$2/worktrees" -prune -o -type f -name '*.lock' -print0)
  [ "$2" != "$3" ] || return 0
  branch_lock="$3/$(git -C "$1" symbolic-ref -q HEAD).lock"
  while IFS= read -r -d '' lock; do
    if [ "$lock" = "$branch_lock" ]; then
      FM_ES_OWN_LOCKS+=("$lock")
    else
      FM_ES_SHARED_LOCKS+=("$lock")
    fi
  done < <(find "$3" \( -path "$3/worktrees" -o -path "$3/objects" \) -prune -o -type f -name '*.lock' -print0)
}

fm_es_move_locks() {
  local destination lock number=0
  destination="$1/early-stop-locks/$(date +%s)"
  mkdir -p "$destination" || return 1
  for lock in "${FM_ES_OWN_LOCKS[@]}"; do
    number=$((number + 1))
    mv "$lock" "$destination/$number-${lock##*/}.moved" || return 1
    echo "early-stop: moved the git lock $lock to $destination" >&2
  done
}

fm_es_clear_locks() {
  local id=$1 copy gitdir common user
  # shellcheck source=bin/fm-wake-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-wake-lib.sh"
  # shellcheck source=bin/fm-agent-process-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-agent-process-lib.sh"
  [ -e "$STATE/$id.early-stop" ] || return 0
  copy=$(CDPATH='' cd -- "$2" && pwd -P) || return 1
  gitdir=$(git -C "$copy" rev-parse --absolute-git-dir) || return 1
  gitdir=$(CDPATH='' cd -- "$gitdir" && pwd -P) || return 1
  common=$(CDPATH='' cd -- "$copy" && CDPATH='' cd -- "$(git rev-parse --git-common-dir)" && pwd -P) || return 1
  fm_es_find_locks "$copy" "$gitdir" "$common"
  if [ "${#FM_ES_SHARED_LOCKS[@]}" -gt 0 ]; then
    echo "error: a git lock in the shared repository can belong to another copy: ${FM_ES_SHARED_LOCKS[*]}. Remove it after you confirm that no git process holds it, then start task $id again" >&2
    return 1
  fi
  [ "${#FM_ES_OWN_LOCKS[@]}" -gt 0 ] || return 0
  if user=$(fm_es_copy_user "$copy"); then
    echo "error: process $user uses the copy of task $id, so its git locks stay; stop that process, then start the task again" >&2
    return 1
  fi
  fm_es_move_locks "$gitdir"
}

fm_es_relaunched() {
  # shellcheck source=bin/fm-wake-lib.sh
  . "$FM_ES_SCRIPT_DIR/fm-wake-lib.sh"
  local record="$STATE/$1.early-stop"
  [ -e "$record" ] || return 0
  grep -v '^new_start=' "$record" >"$record.new"
  printf 'new_start=waits for the first turn of the new agent; a dialog in its terminal can wait for a person\n' >>"$record.new"
  mv "$record.new" "$record"
  fm_es_status "$STATE" "$1" blocked "a new agent started from the same copy and has not begun its work; a dialog in its terminal can wait for a person"
}

fm_es_main() {
  case "${1:-}:$#" in
    step:1) fm_es_bounded_step ;;
    bounded-step:1) fm_es_step ;;
    endpoint-pid:2)
      fm_es_load
      fm_es_endpoint_pid "$2"
      ;;
    lost:1) fm_es_lost ;;
    clear-locks:3) fm_es_clear_locks "$2" "$3" ;;
    relaunched:2) fm_es_relaunched "$2" ;;
    -h:* | --help:*) fm_es_usage ;;
    *) fm_es_usage >&2; return 2 ;;
  esac
}

[ "${BASH_SOURCE[0]}" != "$0" ] || fm_es_main "$@"
