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
