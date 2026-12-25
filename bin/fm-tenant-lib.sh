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

fm_tenant_strip_nested_git() {
  find "$1" -type d ! -perm -u+rwx -exec chmod u+rwx {} \; 2>/dev/null
  find "$1" -mindepth 2 -name .git -prune -exec rm -rf -- {} +
}

fm_tenant_guard_git() {
  local setting count=${GIT_CONFIG_COUNT:-0}
  for setting in core.fsmonitor=false core.hooksPath=/dev/null diff.ignoreSubmodules=all; do
    export "GIT_CONFIG_KEY_$count=${setting%%=*}" "GIT_CONFIG_VALUE_$count=${setting#*=}"
    count=$((count + 1))
  done
  export GIT_CONFIG_COUNT=$count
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
  local state folder meta id copy project common entry record
  while IFS= read -r state; do
    for folder in "$state"/tenant-git/*/; do
      id=${folder%/}
      id=${id##*/}
      meta="$state/$id.meta"
      [ -f "$meta" ] || continue
      copy=$(sed -n 's/^worktree=//p' "$meta" | tail -1)
      project=$(sed -n 's/^project=//p' "$meta" | tail -1)
      record=
      if common=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
        command git -C "$project" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
        for entry in "$common"/worktrees/*/gitdir; do
          [ "$(cat -- "$entry" 2>/dev/null)" != "$copy/.git" ] || record=${entry%/gitdir}
        done
      fi
      [ -z "$copy" ] || printf '%s\t%s\n' "$copy" "$record"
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

fm_tenant_scope_settings() {
  fm_tenant_add_setting "includeIf.gitdir:$1.path" "$FM_TENANT_SAFE_CONFIG"
}

fm_tenant_scope_copies() {
  local copy record
  while IFS=$'\t' read -r copy record; do
    [ -n "$copy" ] || continue
    fm_tenant_scope_settings "$copy/"
    [ -z "$record" ] || fm_tenant_scope_settings "$record"
  done <<< "$1"
}

fm_tenant_reads_names_only() {
  local word previous='' command=''
  for word in "$@"; do
    case "$previous" in
      -c | -C | --git-dir | --work-tree | --namespace) previous=; continue ;;
    esac
    previous=$word
    case "$command:$word" in
      :-*) ;;
      :*) command=$word ;;
      log:-p | log:--patch | log:--ext-diff | log:--textconv | cat-file:--filters | cat-file:--textconv) return 1 ;;
      remote:show | remote:update | remote:prune) return 1 ;;
      worktree:add | worktree:move | worktree:repair) return 1 ;;
    esac
  done
  case "$command" in
    rev-parse | symbolic-ref | show-ref | for-each-ref | config | remote | reflog | merge-base | rev-list) return 0 ;;
    ls-tree | log | cat-file | check-ref-format | worktree) return 0 ;;
  esac
  return 1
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

fm_tenant_git_dir() {
  local -a options=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -C | -c | --git-dir | --work-tree | --namespace)
        options+=("$1" "$2")
        shift 2
        ;;
      -*)
        options+=("$1")
        shift
        ;;
      *) break ;;
    esac
  done
  command git ${options[@]+"${options[@]}"} rev-parse --absolute-git-dir 2>/dev/null
}

fm_tenant_git() {
  local state=$1 id=$2
  shift 2
  "$FM_TENANT_LIMIT" git --state "$state" --id "$id" -- "$@"
}

fm_tenant_wrapped_git() {
  local copies folder copy record gitdir
  copies=$(fm_tenant_copies)
  fm_tenant_scope_copies "$copies"
  if [ -n "$copies" ] && folder=$(fm_tenant_work_folder "$@"); then
    gitdir=$(fm_tenant_git_dir "$@") || gitdir=
    while IFS=$'\t' read -r copy record; do
      [ -n "$copy" ] || continue
      copy=$(cd -- "$copy" 2>/dev/null && pwd -P) || continue
      [[ $folder == "$copy" || $folder == "$copy"/* || $gitdir == "$copy"/* ]] || continue
      if [ -z "$record" ]; then
        echo "error: tenant limit: the Git record of $copy cannot be found" >&2
        return 128
      fi
      if [ "$folder" != "$copy" ] && [ "$gitdir" != "$record" ] && ! fm_tenant_reads_names_only "$@"; then
        echo "error: tenant limit: a session made this repository, so Git outside does not read its files: $folder" >&2
        return 128
      fi
      if [ "${1:-}" = -C ] && { [ "$folder" = "$copy" ] || [ "$gitdir" = "$record" ]; }; then
        set -- -c core.fsmonitor=false -c core.hooksPath=/dev/null -c diff.ignoreSubmodules=all \
          -C "$2" "--git-dir=$record" "--work-tree=$copy" "${@:3}"
      fi
      break
    done <<< "$copies"
  fi
  command git "$@"
}

fm_tenant_guard_home() {
  [ -d "$1/tenant-git" ] || [ -f "${FM_CONFIG_OVERRIDE:-${FM_HOME:-${1%/state}}/config}/tenants" ] ||
    [ -n "${FM_TENANT_STATE:-}" ] || return 0
  case $'\n'"${FM_TENANT_STATE:-}"$'\n' in
    *$'\n'"$1"$'\n'*) ;;
    *) FM_TENANT_STATE=$1${FM_TENANT_STATE:+$'\n'$FM_TENANT_STATE} ;;
  esac
  FM_TENANT_SAFE_CONFIG="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/fm-tenant-safe.gitconfig"
  git() { fm_tenant_wrapped_git "$@"; }
  export FM_TENANT_STATE FM_TENANT_SAFE_CONFIG
  export -f git fm_tenant_wrapped_git fm_tenant_states fm_tenant_copies fm_tenant_add_setting fm_tenant_scope_settings \
    fm_tenant_scope_copies fm_tenant_reads_names_only fm_tenant_work_folder fm_tenant_git_dir
  fm_tenant_add_setting core.fsmonitor false
  fm_tenant_scope_copies "$(fm_tenant_copies)"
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
