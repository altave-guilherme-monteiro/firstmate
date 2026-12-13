#!/usr/bin/env bash
# fm-lead-residue-lib.sh - the single owner of what a retired lead's private
# home leaves in a recycled pool slot.
#
# A lead home is a firstmate worktree that carries the .fm-secondmate-home
# marker plus untracked, gitignored data/, state/, and config/ directories. A
# slot returned to the pool with those still in it gives the next worker a
# private home it must never run in. Sourced by bin/fm-spawn.sh, which refuses a
# worktree that holds them, and by bin/fm-teardown.sh, which clears them from a
# retired lead's slot and verifies none is left.
#
# fm_lead_residue_paths <worktree> [all|marker]: prints one absolute path per
# line for each residue found, and nothing when the worktree is clean. `all`
# (the default) reports the marker and every top-level data, state, or config
# directory that holds no tracked file; a directory with tracked files is part
# of the project and is never reported. `marker` reports only the marker, for a
# worker that legitimately created such a directory itself.

FM_LEAD_RESIDUE_MARKER=.fm-secondmate-home
FM_LEAD_RESIDUE_DIRS="data state config"

fm_lead_residue_paths() {
  local worktree=$1 scope=${2:-all} dir
  if [ -e "$worktree/$FM_LEAD_RESIDUE_MARKER" ] || [ -L "$worktree/$FM_LEAD_RESIDUE_MARKER" ]; then
    printf '%s\n' "$worktree/$FM_LEAD_RESIDUE_MARKER"
  fi
  [ "$scope" = all ] || return 0
  for dir in $FM_LEAD_RESIDUE_DIRS; do
    [ -d "$worktree/$dir" ] || continue
    [ -z "$(git -C "$worktree" ls-files -- "$dir" 2>/dev/null | head -n 1)" ] || continue
    printf '%s\n' "$worktree/$dir"
  done
}
