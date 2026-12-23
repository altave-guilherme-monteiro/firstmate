#!/usr/bin/env bash
# bin/fm-resource-limits-lib.sh - per-home memory and CPU allowances through
# systemd user slices, and the machine warning levels. Sourced by
# bin/backends/hc.sh, bin/fm-spawn.sh, bin/fm-capacity.sh,
# bin/fm-session-start.sh, and bin/fm-resource-guard.sh. docs/configuration.md
# "Resource limits" owns the config/resource-limits format and "Machine guard"
# owns config/machine-guard; this header owns the mechanics.
# Run as a program, it calls the function that its arguments name, so that a
# caller can put a time limit on that function.
#
# A home with config/resource-limits runs each hc terminal it starts inside a
# transient scope (`systemd-run --user --scope`) under its own slice. The slice
# name comes from the resolved home path, so the lead spawned by the main home
# and the workers that lead starts later land in the same slice:
#   fm-main_<hash>.slice        a home without .fm-secondmate-home
#   fm-lead_<id>_<hash>.slice   a lead home, <id> from .fm-secondmate-home
# The `fm-` prefix makes every home slice a child of fm.slice, which carries
# the shared total allowance (the total_* keys). systemd caps a child at its
# parent, so the allowances cascade.
#
# A permanent_memory key in the local root home's file splits fm.slice:
#   fm-permanent.slice          leads, and the session process of each home,
#                               which bin/fm-session-start.sh moves into it;
#                               MemoryMin is permanent_memory
#   fm-workers.slice            MemoryMax is total_memory_max - permanent_memory
#   fm-workers-main_<hash>.slice, fm-workers-lead_<id>_<hash>.slice
#                               the home slices, which hold only that home's
#                               ship and scout workers and carry its limits
# Every local home then reads the total_* keys and permanent_memory from the
# root home, also when it has no file of its own. A worker shell starts under
# `choom` with the highest oom_score_adj, so the kernel selects a worker first.
# A lower value is not enough: user processes can start at 200, and then a large
# permanent process scores above a small worker.
# Each permanent scope also asks for MemoryMin, because without the cgroup2
# mount option memory_recursiveprot the slice value alone reaches no process.
#
# Functions, each taking <home> [config-dir] (default <home>/config) [role],
# where role is worker (default) or permanent:
#   fm_resource_limits_read     parse the file into FM_RL_<KEY>; returns 0
#                               parsed, 1 absent, 2 invalid with FM_RL_ERROR.
#   fm_resource_limits_prepare  apply the limits with `systemctl --user
#                               set-property --runtime` and prove a scope
#                               starts in the slice; returns 0 with FM_RL_SLICE
#                               ready and FM_RL_LAUNCH, the command prefix for
#                               the agent's shell, 1 to launch unchanged (no file, or
#                               systemd user unavailable after a warning), 2 on
#                               an invalid file after an error.
#   fm_resource_limits_usage    FM_RL_SLICE, FM_RL_CURRENT_BYTES (number or
#                               unknown), FM_RL_LIMIT_BYTES (MemoryHigh, else
#                               MemoryMax; number or none), FM_RL_FREE_BYTES
#                               (number, none, or unknown); returns as read.
#                               With permanent_memory a worker gets the tighter
#                               of its home slice and fm-workers.slice, and a
#                               permanent agent gets fm.slice or what is left of
#                               the allowance, whichever is more.
#   fm_resource_limits_protect <home> <config-dir> <pid>
#                               move the running process <pid> into a transient
#                               scope of fm-permanent.slice with MemoryMin, and
#                               confirm its new cgroup. Silent without
#                               permanent_memory or when <pid> is already in
#                               that slice; otherwise one line on stdout, the
#                               move or the reason against it (returns 1).
#   fm_resource_limits_admit    0 admits, 75 refuses with one `deferred:` line
#                               on stderr when under
#                               FM_RESOURCE_LIMITS_MIN_FREE_BYTES is free, 2 on
#                               an invalid file. An unreadable slice admits.
#
# Machine functions:
#   fm_machine_guard_read <config-dir>  parse config/machine-guard into
#                               FM_MG_PROTECTED, FM_MG_WARN_AVAIL_MB,
#                               FM_MG_WARN_DISK_MB, FM_MG_HEAVY,
#                               FM_MG_EARLY_STOP and FM_MG_STOP_AVAIL_MB; returns 0
#                               parsed, 1 absent, 2 invalid after an error.
#   fm_machine_sample_age <sample-file>  print the age in seconds of a readable
#                               measurement; returns 1 when it cannot be read.
#   fm_machine_admit <sample-file>  after a read: 0 admits, 75 refuses with one
#                               `deferred:` line on stderr. A measurement that is
#                               unreadable or over 60 s old refuses.

FM_RESOURCE_LIMITS_TOTAL_SLICE=fm.slice
FM_RESOURCE_LIMITS_MIN_FREE_BYTES=1073741824
FM_RESOURCE_LIMITS_PERMANENT_SLICE=fm-permanent.slice
FM_RESOURCE_LIMITS_WORKERS_SLICE=fm-workers.slice
FM_RESOURCE_LIMITS_WORKER_OOM_SCORE_ADJ=1000
FM_RESOURCE_LIMITS_MOVE_CHECKS=20
FM_RESOURCE_LIMITS_MOVE_CHECK_INTERVAL=0.1

fm_resource_limits_size_valid() {
  case "$1" in
    infinity) return 0 ;;
    *[KMGT]) set -- "${1%?}" ;;
  esac
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
}

fm_resource_limits_quota_valid() {
  case "$1" in *%) set -- "${1%\%}" ;; *) return 1 ;; esac
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
}

fm_resource_limits_bytes() {
  case "$1" in
    infinity) printf 'infinity' ;;
    *K) printf '%s' "$(( ${1%K} * 1024 ))" ;;
    *M) printf '%s' "$(( ${1%M} * 1048576 ))" ;;
    *G) printf '%s' "$(( ${1%G} * 1073741824 ))" ;;
    *T) printf '%s' "$(( ${1%T} * 1099511627776 ))" ;;
    *) printf '%s' "$1" ;;
  esac
}

fm_resource_limits_parse() {  # <file> <permanent-allowed>
  local file=$1 line key value lineno=0
  FM_RL_MEMORY_HIGH='' FM_RL_MEMORY_MAX='' FM_RL_CPU_QUOTA=''
  FM_RL_TOTAL_MEMORY_HIGH='' FM_RL_TOTAL_MEMORY_MAX='' FM_RL_TOTAL_CPU_QUOTA=''
  FM_RL_PERMANENT_MEMORY=''
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=${line%%#*}
    line=$(printf '%s' "$line" | tr -d ' \t\r')
    [ -n "$line" ] || continue
    key=${line%%=*}
    value=${line#*=}
    if [ "$key" = "$line" ]; then
      FM_RL_ERROR="$file line $lineno: expected key=value"
      return 2
    fi
    case "$key" in
      permanent_memory)
        [ "$2" = 1 ] || { FM_RL_ERROR="$file line $lineno: only the root home can set permanent_memory"; return 2; }
        { [ "$value" != infinity ] && fm_resource_limits_size_valid "$value"; } || { FM_RL_ERROR="$file line $lineno: $key needs bytes with an optional K, M, G, or T suffix"; return 2; } ;;
      memory_high|memory_max|total_memory_high|total_memory_max)
        fm_resource_limits_size_valid "$value" || { FM_RL_ERROR="$file line $lineno: $key needs bytes with an optional K, M, G, or T suffix, or infinity"; return 2; } ;;
      cpu_quota|total_cpu_quota)
        fm_resource_limits_quota_valid "$value" || { FM_RL_ERROR="$file line $lineno: $key needs a percentage such as 400%"; return 2; } ;;
      *) FM_RL_ERROR="$file line $lineno: unknown key $key"; return 2 ;;
    esac
    printf -v "FM_RL_$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]')" '%s' "$value"
  done < "$file"
  [ -n "$FM_RL_PERMANENT_MEMORY" ] || return 0
  case "$FM_RL_TOTAL_MEMORY_MAX" in
    ''|infinity) FM_RL_ERROR="$file: permanent_memory needs a total_memory_max"; return 2 ;;
  esac
  [ "$(fm_resource_limits_bytes "$FM_RL_PERMANENT_MEMORY")" -lt "$(fm_resource_limits_bytes "$FM_RL_TOTAL_MEMORY_MAX")" ] \
    || { FM_RL_ERROR="$file: permanent_memory must be smaller than total_memory_max"; return 2; }
}

fm_resource_limits_root_config() {  # <home>; empty output for the root home
  (
    lib=$(dirname "${BASH_SOURCE[0]}")
    # shellcheck source=/dev/null # Analyzed separately as a canonical lint root.
    . "$lib/fm-wake-lib.sh" || exit 1
    # shellcheck source=/dev/null # Analyzed separately as a canonical lint root.
    . "$lib/fm-project-capacity-lib.sh" || exit 1
    fm_project_capacity_config_dir "$1" ''
  )
}

fm_resource_limits_read() {
  local config="${2:-$1/config}" root_config='' permanent_allowed=1 rc=0 high max quota
  FM_RL_ERROR=
  if [ -e "$1/.fm-secondmate-parent" ]; then
    root_config=$(fm_resource_limits_root_config "$1") \
      || echo "warning: cannot resolve the root home of $1; its own config/resource-limits applies" >&2
  fi
  [ -z "$root_config" ] || permanent_allowed=0
  fm_resource_limits_parse "$config/resource-limits" "$permanent_allowed" || rc=$?
  [ "$rc" -ne 2 ] || return 2
  [ -n "$root_config" ] || return "$rc"
  grep -Eqs '^[[:space:]]*permanent_memory[[:space:]]*=' "$root_config/resource-limits" || return "$rc"
  high=$FM_RL_MEMORY_HIGH max=$FM_RL_MEMORY_MAX quota=$FM_RL_CPU_QUOTA
  fm_resource_limits_parse "$root_config/resource-limits" 1 || return 2
  FM_RL_MEMORY_HIGH=$high FM_RL_MEMORY_MAX=$max FM_RL_CPU_QUOTA=$quota
}

fm_resource_limits_slice() {  # <home> [role], after a read
  local root id prefix=main hash
  if [ -n "${FM_RL_PERMANENT_MEMORY:-}" ] && [ "${2:-worker}" = permanent ]; then
    printf '%s' "$FM_RESOURCE_LIMITS_PERMANENT_SLICE"
    return
  fi
  root=$(cd "$1" 2>/dev/null && pwd -P) || root=$1
  if [ -f "$1/.fm-secondmate-home" ]; then
    id=$(tr -- '-.' '__' < "$1/.fm-secondmate-home" | tr -cd 'A-Za-z0-9_')
    [ -z "$id" ] || prefix="lead_$id"
  fi
  [ -z "${FM_RL_PERMANENT_MEMORY:-}" ] || prefix="workers-$prefix"
  hash=$(printf '%s' "$root" | cksum | awk '{printf "%08x", $1}')
  printf 'fm-%s_%s.slice' "$prefix" "$hash"
}

fm_resource_limits_set() {  # <slice> <Property=value>...; an empty value is left out
  local slice=$1 property props=()
  shift
  for property in "$@"; do
    [ -z "${property#*=}" ] || props+=("$property")
  done
  [ "${#props[@]}" -eq 0 ] || systemctl --user set-property --runtime "$slice" "${props[@]}" >/dev/null 2>&1
}

fm_resource_limits_workers_max() {
  printf '%s' "$(($(fm_resource_limits_bytes "$FM_RL_TOTAL_MEMORY_MAX") - $(fm_resource_limits_bytes "$FM_RL_PERMANENT_MEMORY")))"
}

fm_resource_limits_apply() {  # <role>
  fm_resource_limits_set "$FM_RESOURCE_LIMITS_TOTAL_SLICE" "MemoryHigh=$FM_RL_TOTAL_MEMORY_HIGH" \
    "MemoryMax=$FM_RL_TOTAL_MEMORY_MAX" "CPUQuota=$FM_RL_TOTAL_CPU_QUOTA" || return 1
  if [ -n "$FM_RL_PERMANENT_MEMORY" ]; then
    fm_resource_limits_set "$FM_RESOURCE_LIMITS_PERMANENT_SLICE" "MemoryMin=$FM_RL_PERMANENT_MEMORY" \
      && fm_resource_limits_set "$FM_RESOURCE_LIMITS_WORKERS_SLICE" "MemoryMax=$(fm_resource_limits_workers_max)" \
      || return 1
    [ "$1" != permanent ] || return 0
  fi
  fm_resource_limits_set "$FM_RL_SLICE" "MemoryHigh=$FM_RL_MEMORY_HIGH" "MemoryMax=$FM_RL_MEMORY_MAX" "CPUQuota=$FM_RL_CPU_QUOTA"
}

fm_resource_limits_launch() {  # <role>
  FM_RL_LAUNCH=(systemd-run --user --scope --quiet --collect "--slice=$FM_RL_SLICE")
  if [ -n "$FM_RL_PERMANENT_MEMORY" ] && [ "$1" = permanent ]; then
    FM_RL_LAUNCH+=(-p "MemoryMin=$FM_RL_PERMANENT_MEMORY")
  fi
  FM_RL_LAUNCH+=(--)
  if [ -z "$FM_RL_PERMANENT_MEMORY" ] || [ "$1" != worker ]; then
    return 0
  fi
  if command -v choom >/dev/null 2>&1; then
    FM_RL_LAUNCH+=(choom -n "$FM_RESOURCE_LIMITS_WORKER_OOM_SCORE_ADJ" --)
  else
    echo "warning: choom is not available; at the total limit the kernel can select a permanent agent before a worker" >&2
  fi
}

fm_resource_limits_prepare() {
  local rc=0 role=${3:-worker}
  fm_resource_limits_read "$@" || rc=$?
  [ "$rc" -ne 1 ] || return 1
  [ "$rc" -eq 0 ] || { echo "error: $FM_RL_ERROR" >&2; return 2; }
  FM_RL_SLICE=$(fm_resource_limits_slice "$1" "$role")
  if ! command -v systemd-run >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 \
    || ! fm_resource_limits_apply "$role" \
    || ! systemd-run --user --scope --quiet --collect --slice="$FM_RL_SLICE" true >/dev/null 2>&1; then
    echo "warning: systemd user is not available; launching without the resource limits of $FM_RL_SLICE" >&2
    return 1
  fi
  [ "$(systemctl --user show -p MemoryMax --value "$FM_RESOURCE_LIMITS_TOTAL_SLICE" 2>/dev/null)" != infinity ] \
    || echo "warning: $FM_RESOURCE_LIMITS_TOTAL_SLICE has no MemoryMax; set total_memory_max in the main home's config/resource-limits" >&2
  fm_resource_limits_launch "$role"
}

fm_resource_limits_in_permanent_slice() {  # <pid>
  grep -Fqs "/$FM_RESOURCE_LIMITS_PERMANENT_SLICE/" "${FM_PROC_ROOT_OVERRIDE:-/proc}/$1/cgroup"
}

fm_resource_limits_start_permanent_scope() {  # <pid>, after a read
  {
    busctl --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 \
      org.freedesktop.systemd1.Manager StartTransientUnit 'ssa(sv)a(sa(sv))' \
      "fm-orchestrator-$1.scope" fail 3 PIDs au 1 "$1" Slice s "$FM_RESOURCE_LIMITS_PERMANENT_SLICE" \
      MemoryMin t "$(fm_resource_limits_bytes "$FM_RL_PERMANENT_MEMORY")" 0 >/dev/null
  } 2>&1
}

fm_resource_limits_protect() {  # <home> <config-dir> <pid>
  local rc=0 error check
  fm_resource_limits_read "$1" "$2" || rc=$?
  [ "$rc" -ne 1 ] || return 0
  [ "$rc" -eq 0 ] || { echo "session memory: not moved, $FM_RL_ERROR"; return 1; }
  [ -n "$FM_RL_PERMANENT_MEMORY" ] || return 0
  ! fm_resource_limits_in_permanent_slice "$3" || return 0
  fm_resource_limits_apply permanent \
    || { echo "session memory: not moved, systemctl --user cannot set the slice limits"; return 1; }
  error=$(fm_resource_limits_start_permanent_scope "$3") \
    || { echo "session memory: not moved, busctl failed: ${error%%$'\n'*}"; return 1; }
  for ((check = 0; check < FM_RESOURCE_LIMITS_MOVE_CHECKS; check++)); do
    if fm_resource_limits_in_permanent_slice "$3"; then
      echo "session memory: moved process $3 into $FM_RESOURCE_LIMITS_PERMANENT_SLICE"
      return 0
    fi
    sleep "$FM_RESOURCE_LIMITS_MOVE_CHECK_INTERVAL"
  done
  echo "session memory: not moved, process $3 did not reach $FM_RESOURCE_LIMITS_PERMANENT_SLICE"
  return 1
}

fm_resource_limits_current() {  # <slice>
  local current
  current=$(systemctl --user show -p MemoryCurrent --value "$1" 2>/dev/null) || current=unknown
  case "$current" in
    '[not set]') printf '0' ;;
    ''|*[!0-9]*) printf 'unknown' ;;
    *) printf '%s' "$current" ;;
  esac
}

fm_resource_limits_measure() {  # <slice> <limit>
  FM_RL_SLICE=$1 FM_RL_LIMIT_BYTES=none FM_RL_FREE_BYTES=none
  [ -z "$2" ] || FM_RL_LIMIT_BYTES=$(fm_resource_limits_bytes "$2")
  [ "$FM_RL_LIMIT_BYTES" != infinity ] || FM_RL_LIMIT_BYTES=none
  FM_RL_CURRENT_BYTES=$(fm_resource_limits_current "$1")
  [ "$FM_RL_LIMIT_BYTES" != none ] || return 0
  FM_RL_FREE_BYTES=unknown
  [ "$FM_RL_CURRENT_BYTES" = unknown ] || FM_RL_FREE_BYTES=$((FM_RL_LIMIT_BYTES - FM_RL_CURRENT_BYTES))
}

fm_resource_limits_measure_permanent() {
  local used left
  used=$(fm_resource_limits_current "$FM_RESOURCE_LIMITS_PERMANENT_SLICE")
  fm_resource_limits_measure "$FM_RESOURCE_LIMITS_TOTAL_SLICE" "$FM_RL_TOTAL_MEMORY_MAX"
  FM_RL_SLICE=$FM_RESOURCE_LIMITS_PERMANENT_SLICE
  [ "$used" != unknown ] && [ "$FM_RL_FREE_BYTES" != unknown ] || return 0
  left=$(($(fm_resource_limits_bytes "$FM_RL_PERMANENT_MEMORY") - used))
  [ "$left" -le "$FM_RL_FREE_BYTES" ] || FM_RL_FREE_BYTES=$left
}

fm_resource_limits_measure_workers() {  # <home-slice> <home-limit>
  local shared
  fm_resource_limits_measure "$FM_RESOURCE_LIMITS_WORKERS_SLICE" "$(fm_resource_limits_workers_max)"
  shared=$FM_RL_FREE_BYTES
  fm_resource_limits_measure "$1" "$2"
  [ "$shared" != unknown ] || return 0
  case "$FM_RL_FREE_BYTES" in
    unknown) return 0 ;;
    none) ;;
    *) [ "$FM_RL_FREE_BYTES" -gt "$shared" ] || return 0 ;;
  esac
  fm_resource_limits_measure "$FM_RESOURCE_LIMITS_WORKERS_SLICE" "$(fm_resource_limits_workers_max)"
}

fm_resource_limits_usage() {
  local rc=0 role=${3:-worker} slice limit
  FM_RL_SLICE='' FM_RL_CURRENT_BYTES=unknown FM_RL_LIMIT_BYTES=none FM_RL_FREE_BYTES=none
  fm_resource_limits_read "$@" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  slice=$(fm_resource_limits_slice "$1" "$role")
  limit=${FM_RL_MEMORY_HIGH:-$FM_RL_MEMORY_MAX}
  if [ -z "$FM_RL_PERMANENT_MEMORY" ]; then
    fm_resource_limits_measure "$slice" "$limit"
  elif [ "$role" = permanent ]; then
    fm_resource_limits_measure_permanent
  else
    fm_resource_limits_measure_workers "$slice" "$limit"
  fi
}

fm_resource_limits_admit() {
  local rc
  rc=0
  fm_resource_limits_usage "$@" || rc=$?
  [ "$rc" -ne 1 ] || return 0
  [ "$rc" -eq 0 ] || { echo "error: $FM_RL_ERROR" >&2; return 2; }
  case "$FM_RL_FREE_BYTES" in none|unknown) return 0 ;; esac
  [ "$FM_RL_FREE_BYTES" -lt "$FM_RESOURCE_LIMITS_MIN_FREE_BYTES" ] || return 0
  echo "deferred: slice $FM_RL_SLICE has $FM_RL_CURRENT_BYTES of $FM_RL_LIMIT_BYTES bytes of memory in use, under the $FM_RESOURCE_LIMITS_MIN_FREE_BYTES bytes a new agent needs" >&2
  return 75
}

FM_MACHINE_SAMPLE_INTERVAL=${FM_MACHINE_SAMPLE_INTERVAL:-10}
FM_MACHINE_SAMPLE_MAX_AGE=60
FM_MACHINE_WARN_AVAIL_GB_PROTECTED=4
FM_MACHINE_WARN_AVAIL_GB=2
FM_MACHINE_WARN_DISK_GB=10
FM_MACHINE_STOP_AVAIL_GB_PROTECTED=2
FM_MACHINE_STOP_AVAIL_GB=1
FM_MACHINE_COMMAND_PREFIX='(^|[;&|(])[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|env|nice|nohup|time|exec|bash|sh|setsid|xargs|timeout[[:space:]]+[0-9]+[smh]?|rtk( proxy)?)[[:space:]]+)*([^[:space:];&|()=]*/)?'
FM_MACHINE_COMMAND_END='([[:space:];&|)]|$)'
FM_MACHINE_HEAVY_DEFAULTS=(
  "$FM_MACHINE_COMMAND_PREFIX(fm-lint\.sh|shellcheck)$FM_MACHINE_COMMAND_END"
  "${FM_MACHINE_COMMAND_PREFIX}fm-test-run\.sh([^;&|]*[[:space:]])?--all$FM_MACHINE_COMMAND_END"
  "$FM_MACHINE_COMMAND_PREFIX(docker|podman)[[:space:]]+(build|run|compose)$FM_MACHINE_COMMAND_END"
)

fm_machine_guard_gb_valid() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 6 ]
}

fm_machine_guard_pattern_valid() {
  local rc=0
  [ -n "$1" ] || return 1
  printf '' | grep -Eq -- "$1" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ]
}

fm_machine_guard_read() {
  local file="$1/machine-guard" key value avail='' stop='' disk=$FM_MACHINE_WARN_DISK_GB
  FM_MG_PROTECTED=0 FM_MG_WARN_AVAIL_MB='' FM_MG_WARN_DISK_MB='' FM_MG_EARLY_STOP=0 FM_MG_STOP_AVAIL_MB=''
  FM_MG_HEAVY=("${FM_MACHINE_HEAVY_DEFAULTS[@]}")
  [ -e "$file" ] || [ -L "$file" ] || return 1
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    echo "error: $file is not a readable regular file" >&2
    return 2
  fi
  while read -r key value || [ -n "$key" ]; do
    case "$key" in
      ''|'#'*) continue ;;
      protected) [ -z "$value" ] && FM_MG_PROTECTED=1 && continue ;;
      warn-avail-gb) fm_machine_guard_gb_valid "$value" && avail=$value && continue ;;
      warn-disk-gb) fm_machine_guard_gb_valid "$value" && disk=$value && continue ;;
      early-stop) [ -z "$value" ] && FM_MG_EARLY_STOP=1 && continue ;;
      stop-avail-gb) fm_machine_guard_gb_valid "$value" && stop=$value && continue ;;
      heavy) fm_machine_guard_pattern_valid "$value" && FM_MG_HEAVY+=("$value") && continue ;;
    esac
    echo "error: $file: invalid line '$key${value:+ $value}'" >&2
    return 2
  done < "$file"
  if [ -z "$avail" ]; then
    avail=$FM_MACHINE_WARN_AVAIL_GB
    [ "$FM_MG_PROTECTED" = 0 ] || avail=$FM_MACHINE_WARN_AVAIL_GB_PROTECTED
  fi
  FM_MG_WARN_AVAIL_MB=$((10#$avail * 1024))
  FM_MG_WARN_DISK_MB=$((10#$disk * 1024))
  if [ -z "$stop" ]; then
    stop=$FM_MACHINE_STOP_AVAIL_GB
    [ "$FM_MG_PROTECTED" = 0 ] || stop=$FM_MACHINE_STOP_AVAIL_GB_PROTECTED
  fi
  FM_MG_STOP_AVAIL_MB=$((10#$stop * 1024))
  if [ "$FM_MG_EARLY_STOP" = 1 ] && [ "$FM_MG_STOP_AVAIL_MB" -gt "$FM_MG_WARN_AVAIL_MB" ]; then
    echo "error: $file: the stop level of $((10#$stop)) GB is above the warning level of $((10#$avail)) GB" >&2
    return 2
  fi
  return 0
}

fm_machine_sample_read() {
  local line='' pattern='^epoch=([0-9]+) mem_avail_mb=([0-9]+) load1=[^ ]+ cores=[^ ]+ disk_free_mb=([0-9]+)$'
  { IFS= read -r line < "$1"; } 2>/dev/null || return 1
  [[ $line =~ $pattern ]] || return 1
  FM_MS_EPOCH=${BASH_REMATCH[1]} FM_MS_AVAIL_MB=${BASH_REMATCH[2]} FM_MS_DISK_MB=${BASH_REMATCH[3]}
}

fm_machine_sample_age() {
  fm_machine_sample_read "$1" || return 1
  printf '%s\n' "$(($(date +%s) - FM_MS_EPOCH))"
}

fm_machine_defer() {
  echo "deferred: $1 (config/machine-guard)" >&2
  return 75
}

fm_machine_admit() {
  local age
  fm_machine_sample_read "$1" || { fm_machine_defer "the machine measurement cannot be read from $1"; return; }
  age=$(($(date +%s) - FM_MS_EPOCH))
  if [ "$age" -gt "$FM_MACHINE_SAMPLE_MAX_AGE" ]; then
    fm_machine_defer "the machine measurement is $age s old, over the $FM_MACHINE_SAMPLE_MAX_AGE s limit"
    return
  fi
  if [ "$FM_MS_AVAIL_MB" -lt "$FM_MG_WARN_AVAIL_MB" ]; then
    fm_machine_defer "this machine has $FM_MS_AVAIL_MB MB of available memory, under the warning level of $FM_MG_WARN_AVAIL_MB MB"
    return
  fi
  if [ "$FM_MS_DISK_MB" -lt "$FM_MG_WARN_DISK_MB" ]; then
    fm_machine_defer "this machine has $FM_MS_DISK_MB MB of free disk, under the warning level of $FM_MG_WARN_DISK_MB MB"
    return
  fi
  return 0
}

[ "${BASH_SOURCE[0]}" != "$0" ] || "$@"
