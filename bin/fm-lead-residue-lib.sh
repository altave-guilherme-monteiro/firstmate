#!/usr/bin/env bash
# fm-lead-residue-lib.sh - the single owner of what a retired lead's private
# home leaves in a recycled pool slot.
#
# A lead home is a firstmate worktree that carries the .fm-secondmate-home and
# .fm-secondmate-parent files plus untracked, gitignored data/, state/,
# config/, and projects/ directories. A slot returned to the pool with those
# still in it gives the next worker a private home it must never run in.
# Sourced by bin/fm-spawn.sh, which refuses a worktree that holds them, and by
# bin/fm-teardown.sh, which clears them from a retired lead's slot.
#
# fm_lead_residue_paths <worktree> [all|marker]: prints one absolute path per
# line for each residue found, directories first, and nothing when the worktree
# is clean. `marker` reports only the two lead files, for a worker that
# legitimately created such a directory itself. `all` (the default) also
# reports each of the four directories that holds no tracked file, when the
# worktree holds a lead file or is a firstmate copy; another project's data/ or
# config/ is never a retired lead's.
#
# fm_lead_residue_clear <worktree>: removes those paths and returns 0 when none
# remains. It removes nothing while any one path holds a thing it cannot prove
# safe to delete, and prints one "<path>: <reason>" line for each such path:
# - a path that is a symbolic link or has the wrong file type;
# - data/, state/, or config/ that holds a git repository or cannot be read;
# - state/ that holds a task record or a session lock not proven dead;
# - projects/ with an entry that is not a git clone, or a clone with a stash,
#   a submodule store, an uncommitted change in any of its copies, or a commit
#   on any ref that origin does not have.
# A removal that fails prints each path that remains.

_FM_LEAD_RESIDUE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$_FM_LEAD_RESIDUE_LIB_DIR/fm-session-lock-lib.sh"

FM_LEAD_RESIDUE_FILES=(.fm-secondmate-home .fm-secondmate-parent)
FM_LEAD_RESIDUE_DIRS=(data state config projects)

fm_lead_residue_exists() {
  [ -e "$1" ] || [ -L "$1" ]
}

fm_lead_residue_paths() {
  local worktree=$1 scope=${2:-all} name lead=0
  local -a files=()
  for name in "${FM_LEAD_RESIDUE_FILES[@]}"; do
    fm_lead_residue_exists "$worktree/$name" || continue
    files+=("$worktree/$name")
    lead=1
  done
  [ -z "$(git -C "$worktree" ls-files -- bin/fm-spawn.sh 2>/dev/null)" ] || lead=1
  if [ "$scope" = all ] && [ "$lead" = 1 ]; then
    for name in "${FM_LEAD_RESIDUE_DIRS[@]}"; do
      fm_lead_residue_exists "$worktree/$name" || continue
      [ -z "$(git -C "$worktree" ls-files -- "$name" 2>/dev/null | head -n 1)" ] || continue
      printf '%s\n' "$worktree/$name"
    done
  fi
  [ "${#files[@]}" -eq 0 ] || printf '%s\n' "${files[@]}"
}

fm_lead_residue_clone_landed() {
  local repo=$1 stashes copies copy head unlanded dirty
  [ ! -L "$repo" ] && [ -d "$repo/.git" ] && [ ! -L "$repo/.git" ] || return 1
  [ ! -e "$repo/.git/modules" ] || return 1
  stashes=$(git -C "$repo" stash list) || return 1
  [ -z "$stashes" ] || return 1
  copies=$(git -C "$repo" worktree list --porcelain) || return 1
  while IFS= read -r copy; do
    [ -d "$copy" ] || continue
    dirty=$(git -C "$copy" status --porcelain --untracked-files=all) || return 1
    [ -z "$dirty" ] || return 1
  done < <(printf '%s\n' "$copies" | sed -n 's/^worktree //p')
  while IFS= read -r head; do
    unlanded=$(git -C "$repo" log -1 --format=%h "$head" --not --remotes=origin) || return 1
    [ -z "$unlanded" ] || return 1
  done < <(printf '%s\n' "$copies" | sed -n 's/^HEAD //p')
  unlanded=$(git -C "$repo" log -1 --format=%h --all --not --remotes=origin) || return 1
  [ -z "$unlanded" ]
}

fm_lead_residue_projects_blocker() {
  local entry entries
  entries=$(find "$1" -mindepth 1 -maxdepth 1) || { echo "cannot be read"; return 0; }
  [ -n "$entries" ] || return 0
  while IFS= read -r entry; do
    fm_lead_residue_clone_landed "$entry" || { echo "holds unlanded or unknown work at $entry"; return 0; }
  done <<< "$entries"
}

fm_lead_residue_private_blocker() {
  local dir=$1 repos records
  repos=$(find "$dir" -name .git) || { echo "cannot be read"; return 0; }
  [ -z "$repos" ] || { echo "holds a git repository"; return 0; }
  [ "${dir##*/}" = state ] || return 0
  records=$(find "$dir" -maxdepth 1 -name '*.meta') || { echo "cannot be read"; return 0; }
  [ -z "$records" ] || { echo "holds a task record, so work can be live"; return 0; }
  fm_session_lock_inspect "$dir"
  case "$FM_LOCK_INSPECT_STATE" in
    free|stale) ;;
    *) echo "holds a session lock that is not proven dead" ;;
  esac
}

fm_lead_residue_blocker() {
  local path=$1 name=${1##*/}
  [ ! -L "$path" ] || { echo "is a symbolic link"; return 0; }
  case "$name" in
    .fm-secondmate-*) [ -f "$path" ] || echo "is not a regular file" ;;
    *)
      [ -d "$path" ] || { echo "is not a directory"; return 0; }
      if [ "$name" = projects ]; then
        fm_lead_residue_projects_blocker "$path"
      else
        fm_lead_residue_private_blocker "$path"
      fi
      ;;
  esac
}

fm_lead_residue_clear() {
  local worktree=$1 paths path reason blocked=0 remaining
  paths=$(fm_lead_residue_paths "$worktree")
  [ -n "$paths" ] || return 0
  while IFS= read -r path; do
    reason=$(fm_lead_residue_blocker "$path")
    [ -z "$reason" ] || { printf '%s: %s\n' "$path" "$reason"; blocked=1; }
  done <<< "$paths"
  [ "$blocked" = 0 ] || return 1
  while IFS= read -r path; do
    rm -rf -- "$path" || break
  done <<< "$paths"
  remaining=$(fm_lead_residue_paths "$worktree")
  [ -n "$remaining" ] || return 0
  printf '%s\n' "$remaining" | sed 's/$/: could not be removed/'
  return 1
}
