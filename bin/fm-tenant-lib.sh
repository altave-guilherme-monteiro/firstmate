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
The common Git folder is read-only in this session. Some Git commands cannot write there.
1. Do not delete a branch or a tag. Do not run git fetch --prune or git remote prune.
   If one of these is necessary, report it to the lead.
2. After a conflict in a rebase or a cherry-pick, Git cannot remove CHERRY_PICK_HEAD.
   First finish the operation with --continue, --skip, or --abort, with exit status 0.
   Then make sure that these two paths are absent:
     git rev-parse --git-path rebase-merge
     git rev-parse --git-path sequencer
   Make sure that git diff --name-only --diff-filter=U prints nothing.
   Only then run: rm -f "$(git rev-parse --git-path CHERRY_PICK_HEAD)"
3. git rebase, git stash, git reset, and git checkout can print an error about packed-refs.lock.
   This message is expected when the command completes with exit status 0.
   Confirm with git status and git log that the branch, the commit, and the files are correct.
4. Push without -u, in this form: git push origin HEAD:refs/heads/<branch>
   The branch then has no upstream, so give gh pr create the option --head <branch>.
5. Do not run git submodule init, add, or update. If a submodule is necessary, report it to the lead.
6. Keep work in commits, not in git stash. The Git logs of this session end with the session.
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
