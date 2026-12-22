#!/usr/bin/env bash
set -u

FM_ES_SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-resource-limits-lib.sh
. "$FM_ES_SCRIPT_DIR/fm-resource-limits-lib.sh"

FM_ES_PROC=${FM_PROC_ROOT_OVERRIDE:-/proc}
FM_ES_SWAP_IN_PAGES_PER_SECOND=100
FM_ES_SAMPLES_TO_ACT=3
FM_ES_GRACE_SECONDS=${FM_EARLY_STOP_GRACE_SECONDS:-5}
FM_ES_STATUS_KEY=early-stop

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
    'relaunched   Remove the early stop record of a task and close its status event.' \
    '' \
    'The condition is available memory under stop-avail-gb, or under warn-avail-gb with a swap-in' \
    "rate of $FM_ES_SWAP_IN_PAGES_PER_SECOND pages each second or more. It must be true in $FM_ES_SAMPLES_TO_ACT measurements in sequence." \
    'One action stops the heavy tests of identified agents. When there are none, one action stops the' \
    'newest identified ship or scout worker. An agent is identified only by the launch marker and the' \
    'task environment of its own start. Without certain identification, nothing is stopped.'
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

fm_es_restart_count() {
  fm_es_save 0 "$FM_ES_EPOCH" "$FM_ES_PSWPIN"
}

fm_es_stat() {
  local line='' fields
  { IFS= read -r -d '' line <"/proc/$1/stat" || [ -n "$line" ]; } 2>/dev/null || return 1
  read -r -d '' -a fields <<<"${line##*) }" || true
  FM_ES_STAT_STATE=${fields[0]}
  FM_ES_STAT_PPID=${fields[1]}
  FM_ES_STAT_START=${fields[19]}
}

fm_es_snapshot() {
  local dir pid
  unset FM_ES_PPID FM_ES_START FM_ES_KIDS FM_ES_AGENT
  declare -gA FM_ES_PPID=() FM_ES_START=() FM_ES_KIDS=() FM_ES_AGENT=()
  for dir in /proc/[0-9]*; do
    pid=${dir#/proc/}
    fm_es_stat "$pid" || continue
    FM_ES_PPID[$pid]=$FM_ES_STAT_PPID
    FM_ES_START[$pid]=$FM_ES_STAT_START
    FM_ES_KIDS[$FM_ES_STAT_PPID]+=" $pid"
  done
}

fm_es_argv() {
  local word
  FM_ES_ARGV=()
  { while IFS= read -r -d '' word; do FM_ES_ARGV+=("$word"); done <"/proc/$1/cmdline"; } 2>/dev/null
}

fm_es_marks() {
  local entry
  FM_ES_ENV_ID='' FM_ES_ENV_INBOX='' FM_ES_ENV_LAUNCH=''
  {
    while IFS= read -r -d '' entry; do
      case "$entry" in
        FM_TASK_ID=*) FM_ES_ENV_ID=${entry#*=} ;;
        FM_TASK_INBOX=*) FM_ES_ENV_INBOX=${entry#*=} ;;
        FM_AGENT_LAUNCH=*) FM_ES_ENV_LAUNCH=${entry#*=} ;;
      esac
    done <"/proc/$1/environ"
  } 2>/dev/null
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
  unset FM_ES_MARKED
  declare -gA FM_ES_MARKED=()
  for pid in "${!FM_ES_START[@]}"; do
    fm_es_marks "$pid"
    [ -n "$FM_ES_ENV_LAUNCH" ] && [ -n "$FM_ES_ENV_INBOX" ] || continue
    FM_ES_MARKED["$FM_ES_ENV_INBOX|$FM_ES_ENV_LAUNCH"]+=" $pid:$FM_ES_ENV_ID"
  done
}

fm_es_identify_record() {
  local state=$1 canonical=$2 meta=$3 id kind gen entry pid candidates='' top='' count=0
  id=${meta##*/}
  id=${id%.meta}
  kind=$(fm_meta_get "$meta" kind)
  case "$kind" in ship | scout | secondmate) ;; *) return 0 ;; esac
  gen=$(fm_meta_get "$meta" spawn_gen)
  [ -n "$gen" ] || return 0
  for entry in ${FM_ES_MARKED["$canonical/$id.inbox|$gen"]:-}; do
    pid=${entry%%:*}
    [ "$kind" = secondmate ] || [ "${entry#*:}" = "$id" ] || continue
    fm_es_is_agent "$pid" && candidates+=" $pid"
  done
  for pid in $candidates; do
    fm_es_has_ancestor_in "$pid" "$candidates" || { top=$pid; count=$((count + 1)); }
  done
  [ "$count" -le 1 ] || { FM_ES_AMBIGUOUS=$id; return 0; }
  [ "$count" -eq 1 ] || return 0
  if [ "$kind" = secondmate ]; then
    FM_ES_LEADS+=("$top|$state|$id|$gen")
    return 0
  fi
  case "$FM_ES_LOCKED" in *" $top "*) return 0 ;; esac
  FM_ES_WORKERS+=("$top|$state|$id|$gen")
}

fm_es_identify() {
  local state canonical meta
  FM_ES_WORKERS=() FM_ES_LEADS=() FM_ES_AMBIGUOUS=''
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
  local pattern command
  fm_es_argv "$1"
  command="${FM_ES_ARGV[*]:-}"
  [ -n "$command" ] || return 1
  for pattern in "${FM_MG_HEAVY[@]}"; do
    printf '%s\n' "$command" | grep -Eq -- "$pattern" && return 0
  done
  return 1
}

fm_es_heavy_of_agent() {
  local agent=$1 record=$2 pid chosen=' ' skipped=' '
  for pid in $(fm_es_descendants "$agent"); do
    case "$FM_ES_LOCKED" in *" $pid "*) skipped+="$pid "; continue ;; esac
    case "$skipped" in *" ${FM_ES_PPID[$pid]} "*) skipped+="$pid "; continue ;; esac
    fm_es_is_agent "$pid" && continue
    case "$chosen" in
      *" ${FM_ES_PPID[$pid]} "*) ;;
      *) fm_es_is_heavy "$pid" || continue ;;
    esac
    chosen+="$pid "
    FM_ES_TARGETS+=("$pid:${FM_ES_START[$pid]}")
    case " ${FM_ES_HEAVY_RECORDS[*]:-} " in *" $record "*) ;; *) FM_ES_HEAVY_RECORDS+=("$record") ;; esac
  done
}

fm_es_heavy_targets() {
  local record
  FM_ES_TARGETS=() FM_ES_HEAVY_RECORDS=()
  for record in ${FM_ES_WORKERS[@]+"${FM_ES_WORKERS[@]}"} ${FM_ES_LEADS[@]+"${FM_ES_LEADS[@]}"}; do
    fm_es_heavy_of_agent "${record%%|*}" "$record"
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

fm_es_terminate() {
  local target tries=$((FM_ES_GRACE_SECONDS * 10))
  [ "$#" -gt 0 ] || return 0
  for target in "$@"; do
    fm_es_signal "${target%%:*}" "${target#*:}" TERM || true
  done
  while [ "$tries" -gt 0 ] && fm_es_running "$@"; do
    sleep 0.1
    tries=$((tries - 1))
  done
  for target in "$@"; do
    fm_es_signal "${target%%:*}" "${target#*:}" KILL || true
  done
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

fm_es_end_worker() {
  local pid=$1 start=${FM_ES_START[$1]} child
  local -a children=()
  for child in $(fm_es_descendants "$pid"); do
    case "$FM_ES_LOCKED" in *" $child "*) continue ;; esac
    children+=("$child:${FM_ES_START[$child]}")
  done
  fm_es_signal "$pid" "$start" KILL || return 1
  fm_es_terminate ${children[@]+"${children[@]}"}
}

fm_es_record_stop() {
  local state=$1 id=$2 gen=$3
  printf 'epoch=%s\nworker=%s\nspawn_gen=%s\nreason=memory is low\nvalues=%s\n' \
    "$(date +%s)" "$id" "$gen" "$FM_ES_VALUES" >"$state/$id.early-stop"
}

fm_es_stop_locked_worker() {
  local chosen=$1 pid state id gen
  IFS='|' read -r pid state id gen <<<"$chosen"
  fm_es_identify
  [ -z "$FM_ES_AMBIGUOUS" ] && [ "${#FM_ES_WORKERS[@]}" -gt 0 ] || return 1
  fm_es_newest_worker
  [ "$FM_ES_NEWEST" = "$chosen" ] || return 1
  fm_es_record_stop "$state" "$id" "$gen" || return 1
  fm_es_end_worker "$pid" || { rm -f "$state/$id.early-stop"; return 1; }
  fm_es_status "$state" "$id" blocked "the early stop stopped this worker: $FM_ES_VALUES; the copy is unchanged; run bin/fm-control.sh $id relaunch when memory is above the warning level"
  fm_wake_append check "$FM_ES_STATUS_KEY:$id:$(date +%s)" \
    "check: early-stop: stopped worker $id (records in $state); reason: memory is low; $FM_ES_VALUES"
}

fm_es_stop_newest_worker() {
  local chosen pid state id gen rc=0
  fm_es_newest_worker
  chosen=$FM_ES_NEWEST
  IFS='|' read -r pid state id gen <<<"$chosen"
  fm_es_lock_task "$state" "$id" || return 1
  fm_es_stop_locked_worker "$chosen" || rc=$?
  fm_es_unlock_task "$state" "$id"
  return "$rc"
}

fm_es_act() {
  if ! fm_local_firstmate_state_dirs "$STATE"; then
    fm_es_report_once homes "the list of homes cannot be read ($FM_LOCAL_FIRSTMATE_ERROR), so nothing is stopped; $FM_ES_VALUES"
    return
  fi
  fm_es_identify
  if fm_es_heavy_targets; then
    fm_es_stop_heavy
  elif [ -n "$FM_ES_AMBIGUOUS" ]; then
    fm_es_report_once ambiguous "the agent of task $FM_ES_AMBIGUOUS cannot be identified with certainty, so no worker is stopped; $FM_ES_VALUES"
  elif [ "${#FM_ES_WORKERS[@]}" -eq 0 ]; then
    fm_es_report_once no-worker "no identified worker remains and memory is still low; new starts are refused; tell the user; $FM_ES_VALUES"
  else
    fm_es_stop_newest_worker || return 0
  fi
  fm_es_restart_count
}

fm_es_step() {
  fm_es_enabled || return 0
  fm_es_load
  fm_lock_try_acquire "$STATE/.early-stop.lock" || return 0
  if ! fm_es_supported; then
    echo "early-stop: not supported on this machine without /proc; nothing is stopped" >&2
    fm_es_report_once unsupported "not supported on this machine without /proc, so nothing is stopped"
  elif fm_es_measure; then
    fm_es_act
  fi
  fm_lock_release "$STATE/.early-stop.lock"
}

fm_es_lost() {
  fm_es_enabled || return 0
  fm_es_load
  fm_es_save 0 0 0
}

fm_es_own_process() {
  [ "$1" = $$ ] || fm_es_has_ancestor_in "$1" $$ || fm_es_has_ancestor_in $$ "$1"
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
  [ -e "$STATE/$1.early-stop" ] || return 0
  rm -f "$STATE/$1.early-stop"
  fm_es_status "$STATE" "$1" resolved "the task started again from the same copy"
}

fm_es_main() {
  case "${1:-}:$#" in
    step:1) fm_es_step ;;
    lost:1) fm_es_lost ;;
    clear-locks:3) fm_es_clear_locks "$2" "$3" ;;
    relaunched:2) fm_es_relaunched "$2" ;;
    -h:* | --help:*) fm_es_usage ;;
    *) fm_es_usage >&2; return 2 ;;
  esac
}

[ "${BASH_SOURCE[0]}" != "$0" ] || fm_es_main "$@"
