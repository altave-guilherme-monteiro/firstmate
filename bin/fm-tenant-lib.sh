# shellcheck shell=bash

FM_TENANT_LIMIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-tenant-limit.py"
# shellcheck source=bin/fm-operational-input.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-operational-input.sh"

fm_tenant_configured() {
  [ -e "$1/tenants" ] || [ -L "$1/tenants" ]
}

fm_tenant_select() {
  local config=$1 kind=$2 id=$3 requested=$4 recorded=$5 harness=$6 backend=$7 raw=$8 account=$9
  if ! fm_tenant_configured "$config"; then
    [ -n "$requested$recorded" ] || return 0
    echo "error: tenant limit: $config/tenants does not exist, so tenant '${recorded:-$requested}' of $id cannot be applied" >&2
    return 1
  fi
  "$FM_TENANT_LIMIT" select --config "$config/tenants" --kind "$kind" --id "$id" \
    --requested "$requested" --recorded "$recorded" --harness "$harness" \
    --backend "$backend" --raw "$raw" --account "$account"
}

fm_tenant_programs() {
  local config=$1 tenant=$2
  shift 2
  "$FM_TENANT_LIMIT" programs --config "$config/tenants" --tenant "$tenant" -- "$@"
}

fm_tenant_of_task() {
  local config=$1 kind=$2 id=$3 recorded=$4
  fm_tenant_configured "$config" || [ -n "$recorded" ] || return 0
  "$FM_TENANT_LIMIT" name --config "$config/tenants" --kind "$kind" --id "$id" --recorded "$recorded"
}

fm_tenant_collect() {
  local state=$1 id=$2 copy=$3 branch=$4
  [ -d "$state/tenant-git/$id" ] || return 0
  "$FM_TENANT_LIMIT" collect --state "$state" --id "$id" --worktree "$copy" --branch "$branch"
}

fm_tenant_collect_ended() {
  local state=$1 id=$2 copy=$3 branch=$4
  "$FM_TENANT_LIMIT" collect --state "$state" --id "$id" --worktree "$copy" --branch "$branch" --ended
}

fm_tenant_clean() {
  local state=$1 id=$2 copy=$3 branch=$4 data=$5
  shift 5
  "$FM_TENANT_LIMIT" clean --state "$state" --id "$id" --worktree "$copy" --branch "$branch" --data "$data" "$@"
}

fm_tenant_limited() {
  [ -d "$1/tenant-git/$2" ] || grep -q '^tenant=.' "$1/$2.meta" 2>/dev/null
}

# fm_tenant_file <state> <task-id> <read|write|folder|remove> <path> [<tenant>]
# Each use from outside of a path that the session of a task can write. For a
# task in the tenant limit, a link in any part of the path is refused when the
# path opens. read prints the path to read: a private copy for such a task. A
# read that is refused or absent prints a path that does not exist. write takes
# the text on standard input. A task with no limit gets the plain call.
fm_tenant_file() {
  local state=$1 id=$2 action=$3 path=$4 tenant=${5:-}
  if [ -n "$tenant" ] || fm_tenant_limited "$state" "$id"; then
    "$FM_TENANT_LIMIT" file --state "$state" --id "$id" "$action" "$path" || [ "$action" = read ]
    return
  fi
  case "$action" in
    read) printf '%s\n' "$path" ;;
    write) cat > "$path" ;;
    folder) mkdir -p "$path" ;;
    remove) rm -f "$path" ;;
  esac
}

# fm_tenant_record <data> <task-id> <name>
# The path of a start record: brief.md, launch-brief.md, contract.json, or
# contract.v<n>.json. A task that started in the tenant limit has them in
# data/.start-records/<task-id>, which no session can write.
fm_tenant_record() {
  local folder=$1/.start-records/$2
  [ -d "$folder" ] || folder=$1/$2
  printf '%s\n' "$folder/$3"
}

# fm_tenant_keep_records <state> <data> <task-id> <tenant>
# Moves the start records of a task to that folder before its first session.
fm_tenant_keep_records() {
  local state=$1 data=$2 id=$3 tenant=$4 folder=$2/.start-records/$3 stage path source text
  [ ! -d "$folder" ] || return 0
  stage="$data/.start-records/.$id.${BASHPID:-$$}"
  (umask 077 && mkdir -p "$data/.start-records" && mkdir "$stage") || return 1
  for path in "$data/$id"/brief.md "$data/$id"/contract.json "$data/$id"/contract.v*.json; do
    [ -e "$path" ] || [ -L "$path" ] || continue
    source=$(fm_tenant_file "$state" "$id" read "$path" "$tenant") &&
      text=$(cat -- "$source" && printf x) &&
      printf '%s' "${text%x}" > "$stage/${path##*/}" || {
      rm -rf -- "$stage"
      echo "error: tenant limit: cannot keep the start record $path" >&2
      return 1
    }
  done
  text=$(cat -- "$stage/brief.md" && printf x) &&
    text=${text//"$data/$id/contract.json"/"$folder/contract.json"} &&
    printf '%s' "${text%x}" > "$stage/brief.md" &&
    mv -- "$stage" "$folder" || {
    rm -rf -- "$stage"
    echo "error: tenant limit: cannot make the folder of the start records $folder" >&2
    return 1
  }
  rm -f -- "$data/$id"/brief.md "$data/$id"/contract.json "$data/$id"/contract.v*.json
}

fm_tenant_states() {
  local state line
  while IFS= read -r state; do
    [ -n "$state" ] || continue
    printf '%s\n' "$state"
    while IFS= read -r line; do
      [ ! -d "${line#home=}/state/tenant-git" ] || printf '%s\n' "${line#home=}/state"
    done < <(grep -h '^home=.' "$state"/*.meta 2>/dev/null)
  done <<< "$FM_TENANT_STATE"
}

fm_tenant_copies() {
  local state folder id copy
  while IFS= read -r state; do
    for folder in "$state"/tenant-git/*/; do
      id=${folder%/}
      id=${id##*/}
      [ -f "$state/$id.meta" ] || continue
      copy=$(sed -n 's/^worktree=//p' "$state/$id.meta" | tail -1)
      copy=$(cd -- "${copy:-/dev/null}" 2>/dev/null && pwd -P) || continue
      printf '%s\t%s\t%s\n' "$state" "$id" "$copy"
    done
  done < <(fm_tenant_states)
}

fm_tenant_add_setting() {
  local count=${GIT_CONFIG_COUNT:-0} index name
  for ((index = 0; index < count; index++)); do
    name=GIT_CONFIG_KEY_$index
    [ "${!name:-}" != "$1" ] || return 0
  done
  export "GIT_CONFIG_KEY_$count=$1" "GIT_CONFIG_VALUE_$count=$2" "GIT_CONFIG_COUNT=$((count + 1))"
}

fm_tenant_work_folder() {
  local folder=$PWD
  while [ $# -gt 0 ]; do
    case "$1" in
      -C) folder=$(cd -- "$folder" && cd -- "$2" && pwd -P) || return 1 ; shift 2 ;;
      --work-tree) folder=$(cd -- "$folder" && cd -- "$2" && pwd -P) || return 1 ; shift 2 ;;
      --work-tree=*) folder=$(cd -- "$folder" && cd -- "${1#*=}" && pwd -P) || return 1 ; shift ;;
      -c | --git-dir | --namespace) shift 2 ;;
      -*) shift ;;
      *) break ;;
    esac
  done
  if [ -n "${GIT_WORK_TREE:-}" ]; then folder=$GIT_WORK_TREE; fi
  cd -- "$folder" 2>/dev/null && pwd -P
}

fm_tenant_git() {
  local state=$1 id=$2
  shift 2
  "$FM_TENANT_LIMIT" git --state "$state" --id "$id" -- "$@"
}

fm_tenant_find_copy() {
  local folder=$1 state id copy
  while IFS=$'\t' read -r state id copy; do
    [ -n "$copy" ] && [[ $folder/ == "$copy"/* ]] || continue
    printf '%s\t%s\t%s\n' "$state" "$id" "$copy"
    return 0
  done < <(fm_tenant_copies)
  return 1
}

fm_tenant_copy_git() {
  local state=$1 id=$2
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      -C) shift 2 ;;
      --no-optional-locks | --no-pager) shift ;;
      -*)
        echo "error: tenant limit: Git on a copy of a limited task does not take the option $1" >&2
        return 128
        ;;
      *) break ;;
    esac
  done
  fm_tenant_git "$state" "$id" "$@"
}

fm_tenant_wrapped_git() {
  local folder found state id copy
  if ! folder=$(fm_tenant_work_folder "$@") || ! found=$(fm_tenant_find_copy "$folder"); then
    command git "$@"
    return
  fi
  IFS=$'\t' read -r state id copy <<< "$found"
  if [ "$folder" != "$copy" ]; then
    echo "error: tenant limit: a session made this folder, so Git outside does not run in it: $folder" >&2
    return 128
  fi
  if [ -f "$state/tenant-git/$id/removal-started" ] && [ -f "$copy/.git" ]; then
    command git "$@"
    return
  fi
  fm_tenant_copy_git "$state" "$id" "$@"
}

fm_tenant_limited_copy() {
  [ -n "${FM_TENANT_STATE:-}" ] || return 1
  (cd -- "$1" 2>/dev/null && fm_tenant_find_copy "$(pwd -P)")
}

fm_tenant_call_folder() {
  local copy=$1 found state id project
  if found=$(fm_tenant_limited_copy "$copy"); then
    IFS=$'\t' read -r state id copy <<< "$found"
    project=$(sed -n 's/^project=//p' "$state/$id.meta" | tail -1)
    copy=${project:-/dev/null}
  fi
  printf '%s\n' "$copy"
}

fm_tenant_guard_home() {
  [ -z "${FM_TENANT_LIMITED:-}" ] || return 0
  [ -d "$1/tenant-git" ] || [ -f "${FM_CONFIG_OVERRIDE:-${FM_HOME:-${1%/state}}/config}/tenants" ] ||
    [ -n "${FM_TENANT_STATE:-}" ] || return 0
  case $'\n'"${FM_TENANT_STATE:-}"$'\n' in
    *$'\n'"$1"$'\n'*) ;;
    *) FM_TENANT_STATE=$1${FM_TENANT_STATE:+$'\n'$FM_TENANT_STATE} ;;
  esac
  git() { fm_tenant_wrapped_git "$@"; }
  export FM_TENANT_STATE FM_TENANT_LIMIT
  export -f git fm_tenant_wrapped_git fm_tenant_states fm_tenant_copies fm_tenant_find_copy \
    fm_tenant_work_folder fm_tenant_copy_git fm_tenant_git
  fm_tenant_add_setting safe.bareRepository explicit
}

fm_tenant_check_task() {
  local tenant=$1 mode=$2 copy=$3
  [ -n "$tenant" ] || return 0
  "$FM_TENANT_LIMIT" check --tenant "$tenant" --mode "$mode" --copy "$copy"
}

fm_tenant_launch_message() {
  local tenant=$1 brief=$2
  cat -- "$brief" || return 1
  [ -n "$tenant" ] || return 0
  cat <<'RULES'

Tenant limit: Git rules for this session
This session has its own Git record. Only the branch of this task comes back to the repository.
Put all your work in commits on that branch.
A different branch, a stash entry, and a detached HEAD do not come back.
The context store is read-only for this session.
To save a fact, put the fact in your result message. The home outside writes it to the store.
RULES
}

fm_writes_select() {
  local harness=$1 backend=$2 raw=$3 mode=$4 account=$5 config=$6 state=$7 data=$8 code=$9
  shift 9
  "$FM_TENANT_LIMIT" select-writes --harness "$harness" --backend "$backend" --raw "$raw" --mode "$mode" \
    --account "$account" --config "$config" --state "$state" --data "$data" --code "$code" "$@"
}

fm_writes_wrap() {
  local command=$1 config=$2 harness=$3 kind=$4 id=$5 state=$6 data=$7 worktree=$8 code=$9
  local scratch=${10} launch_dir=${11} path wrapped
  shift 11
  wrapped="$(shell_quote "$FM_TENANT_LIMIT") run-writes --harness $harness --kind $kind --id $(shell_quote "$id")"
  wrapped="$wrapped --config $(shell_quote "$config") --state $(shell_quote "$state") --data $(shell_quote "$data")"
  wrapped="$wrapped --worktree $(shell_quote "$worktree") --code $(shell_quote "$code")"
  wrapped="$wrapped --scratch $(shell_quote "$scratch") --launch-dir $(shell_quote "$launch_dir")"
  wrapped="$wrapped --account $(shell_quote "${CLAUDE_CONFIG_DIR:-}")"
  while [ "$1" != -- ]; do
    wrapped="$wrapped $(shell_quote "$1")"
    shift
  done
  shift
  for path in "$@"; do
    { [ ! -e "$path" ] && [ ! -L "$path" ]; } || wrapped="$wrapped --visible $(shell_quote "$path")"
  done
  printf '%s -- %s' "$wrapped" "$(shell_quote "$command")"
}

fm_tenant_refuse_remote() {
  local config=$1 registry=$2 id=$3
  fm_tenant_configured "$config" || return 0
  [ "$(secondmate_registry_field "$registry" "$id" remote 2>/dev/null)" = 1 ] || return 0
  ! grep -Fqx -- "scrum_master=$id" "$config/tenants" || {
    echo "error: tenant limit: $id is a Scrum Master on a remote route, where the limit cannot be applied" >&2
    return 1
  }
}

fm_tenant_wrap() {
  local command=$1 config=$2 tenant=$3 harness=$4 kind=$5 id=$6 state=$7 data=$8 worktree=$9
  local code=${10} scratch=${11} launch_dir=${12} path wrapped
  shift 12
  wrapped="$(shell_quote "$FM_TENANT_LIMIT") run --config $(shell_quote "$config/tenants")"
  wrapped="$wrapped --tenant $tenant --harness $harness --kind $kind --id $(shell_quote "$id")"
  wrapped="$wrapped --state $(shell_quote "$state") --data $(shell_quote "$data")"
  wrapped="$wrapped --worktree $(shell_quote "$worktree") --code $(shell_quote "$code")"
  wrapped="$wrapped --scratch $(shell_quote "$scratch") --launch-dir $(shell_quote "$launch_dir")"
  wrapped="$wrapped --account $(shell_quote "${CLAUDE_CONFIG_DIR:-}")"
  for path in "$@"; do
    { [ ! -e "$path" ] && [ ! -L "$path" ]; } || wrapped="$wrapped --visible $(shell_quote "$path")"
  done
  printf '%s -- %s' "$wrapped" "$(shell_quote "$command")"
}
