#!/usr/bin/env bash
# bin/fm-resource-limits-lib.sh - per-home memory and CPU allowances through
# systemd user slices, and the machine warning levels. Sourced by
# bin/backends/hc.sh, bin/fm-spawn.sh, bin/fm-capacity.sh, and
# bin/fm-resource-guard.sh. docs/configuration.md "Resource limits" owns the
# config/resource-limits format and "Machine guard" owns config/machine-guard;
# this header owns the mechanics.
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
# Functions, each taking <home> [config-dir] (default <home>/config):
#   fm_resource_limits_read     parse the file into FM_RL_<KEY>; returns 0
#                               parsed, 1 absent, 2 invalid with FM_RL_ERROR.
#   fm_resource_limits_prepare  apply the limits with `systemctl --user
#                               set-property --runtime` and prove a scope
#                               starts in the slice; returns 0 with FM_RL_SLICE
#                               ready, 1 to launch unchanged (no file, or
#                               systemd user unavailable after a warning), 2 on
#                               an invalid file after an error.
#   fm_resource_limits_usage    FM_RL_SLICE, FM_RL_CURRENT_BYTES (number or
#                               unknown), FM_RL_LIMIT_BYTES (MemoryHigh, else
#                               MemoryMax; number or none), FM_RL_FREE_BYTES
#                               (number, none, or unknown); returns as read.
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

fm_resource_limits_read() {
  local file="${2:-$1/config}/resource-limits" line key value lineno=0
  FM_RL_MEMORY_HIGH='' FM_RL_MEMORY_MAX='' FM_RL_CPU_QUOTA=''
  FM_RL_TOTAL_MEMORY_HIGH='' FM_RL_TOTAL_MEMORY_MAX='' FM_RL_TOTAL_CPU_QUOTA=''
  FM_RL_ERROR=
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
      memory_high|memory_max|total_memory_high|total_memory_max)
        fm_resource_limits_size_valid "$value" || { FM_RL_ERROR="$file line $lineno: $key needs bytes with an optional K, M, G, or T suffix, or infinity"; return 2; } ;;
      cpu_quota|total_cpu_quota)
        fm_resource_limits_quota_valid "$value" || { FM_RL_ERROR="$file line $lineno: $key needs a percentage such as 400%"; return 2; } ;;
      *) FM_RL_ERROR="$file line $lineno: unknown key $key"; return 2 ;;
    esac
    printf -v "FM_RL_$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]')" '%s' "$value"
  done < "$file"
  return 0
}

fm_resource_limits_slice() {
  local root id prefix=main hash
  root=$(cd "$1" 2>/dev/null && pwd -P) || root=$1
  if [ -f "$1/.fm-secondmate-home" ]; then
    id=$(tr -- '-.' '__' < "$1/.fm-secondmate-home" | tr -cd 'A-Za-z0-9_')
    [ -z "$id" ] || prefix="lead_$id"
  fi
  hash=$(printf '%s' "$root" | cksum | awk '{printf "%08x", $1}')
  printf 'fm-%s_%s.slice' "$prefix" "$hash"
}

fm_resource_limits_set() {
  local props=()
  [ -z "$2" ] || props+=("MemoryHigh=$2")
  [ -z "$3" ] || props+=("MemoryMax=$3")
  [ -z "$4" ] || props+=("CPUQuota=$4")
  [ "${#props[@]}" -eq 0 ] || systemctl --user set-property --runtime "$1" "${props[@]}" >/dev/null 2>&1
}

fm_resource_limits_prepare() {
  local rc
  rc=0
  fm_resource_limits_read "$@" || rc=$?
  [ "$rc" -ne 1 ] || return 1
  [ "$rc" -eq 0 ] || { echo "error: $FM_RL_ERROR" >&2; return 2; }
  FM_RL_SLICE=$(fm_resource_limits_slice "$1")
  if ! command -v systemd-run >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 \
    || ! fm_resource_limits_set "$FM_RESOURCE_LIMITS_TOTAL_SLICE" "$FM_RL_TOTAL_MEMORY_HIGH" "$FM_RL_TOTAL_MEMORY_MAX" "$FM_RL_TOTAL_CPU_QUOTA" \
    || ! fm_resource_limits_set "$FM_RL_SLICE" "$FM_RL_MEMORY_HIGH" "$FM_RL_MEMORY_MAX" "$FM_RL_CPU_QUOTA" \
    || ! systemd-run --user --scope --quiet --collect --slice="$FM_RL_SLICE" true >/dev/null 2>&1; then
    echo "warning: systemd user is not available; launching without the resource limits of $FM_RL_SLICE" >&2
    return 1
  fi
  [ "$(systemctl --user show -p MemoryMax --value "$FM_RESOURCE_LIMITS_TOTAL_SLICE" 2>/dev/null)" != infinity ] \
    || echo "warning: $FM_RESOURCE_LIMITS_TOTAL_SLICE has no MemoryMax; set total_memory_max in the main home's config/resource-limits" >&2
  return 0
}

fm_resource_limits_usage() {
  local rc limit current
  FM_RL_SLICE='' FM_RL_CURRENT_BYTES=unknown FM_RL_LIMIT_BYTES=none FM_RL_FREE_BYTES=none
  rc=0
  fm_resource_limits_read "$@" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  FM_RL_SLICE=$(fm_resource_limits_slice "$1")
  limit=${FM_RL_MEMORY_HIGH:-$FM_RL_MEMORY_MAX}
  [ -z "$limit" ] || FM_RL_LIMIT_BYTES=$(fm_resource_limits_bytes "$limit")
  [ "$FM_RL_LIMIT_BYTES" != infinity ] || FM_RL_LIMIT_BYTES=none
  current=$(systemctl --user show -p MemoryCurrent --value "$FM_RL_SLICE" 2>/dev/null) || current=unknown
  case "$current" in
    '[not set]') FM_RL_CURRENT_BYTES=0 ;;
    ''|*[!0-9]*) FM_RL_CURRENT_BYTES=unknown ;;
    *) FM_RL_CURRENT_BYTES=$current ;;
  esac
  if [ "$FM_RL_LIMIT_BYTES" != none ]; then
    FM_RL_FREE_BYTES=unknown
    [ "$FM_RL_CURRENT_BYTES" = unknown ] || FM_RL_FREE_BYTES=$((FM_RL_LIMIT_BYTES - FM_RL_CURRENT_BYTES))
  fi
  return 0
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
