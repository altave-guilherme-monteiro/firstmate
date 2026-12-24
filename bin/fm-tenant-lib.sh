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

fm_tenant_guard_git() {
  local setting count=${GIT_CONFIG_COUNT:-0}
  for setting in core.fsmonitor=false core.hooksPath=/dev/null diff.ignoreSubmodules=all; do
    export "GIT_CONFIG_KEY_$count=${setting%%=*}" "GIT_CONFIG_VALUE_$count=${setting#*=}"
    count=$((count + 1))
  done
  export GIT_CONFIG_COUNT=$count
}

fm_tenant_record_of() {
  local copy=$1 meta id project common entry
  for meta in "$FM_TENANT_STATE"/*.meta; do
    id=${meta##*/}
    id=${id%.meta}
    { [ -d "$FM_TENANT_STATE/tenant-git/$id" ] && grep -Fqx -- "worktree=$copy" "$meta"; } || continue
    project=$(sed -n 's/^project=//p' "$meta" | tail -1)
    common=$(command git -C "$project" rev-parse --path-format=absolute --git-common-dir) || return 2
    for entry in "$common"/worktrees/*/gitdir; do
      [ "$(cat -- "$entry" 2>/dev/null)" != "$copy/.git" ] || { printf '%s\n' "${entry%/gitdir}"; return 0; }
    done
    return 2
  done
  return 1
}

fm_tenant_guard_home() {
  [ -d "$1/tenant-git" ] || return 0
  FM_TENANT_STATE=$1
  git() {
    local record='' status=0
    if [ "${1:-}" = -C ]; then record=$(fm_tenant_record_of "${2:-}") || status=$?; fi
    if [ "$status" -gt 1 ]; then
      echo "error: tenant limit: the Git record of $2 cannot be found" >&2
      return 128
    fi
    [ -z "$record" ] || set -- -c core.fsmonitor=false -c core.hooksPath=/dev/null -c diff.ignoreSubmodules=all \
      -C "$2" "--git-dir=$record" "--work-tree=$2" "${@:3}"
    command git "$@"
  }
  export FM_TENANT_STATE
  export -f git fm_tenant_record_of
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
  for path in "$@"; do
    { [ ! -e "$path" ] && [ ! -L "$path" ]; } || wrapped="$wrapped --visible $(shell_quote "$path")"
  done
  printf '%s -- %s' "$wrapped" "$(shell_quote "$command")"
}
