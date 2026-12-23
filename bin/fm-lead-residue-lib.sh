#!/usr/bin/env bash
# fm-lead-residue-lib.sh - the single owner of what a retired lead's private
# home leaves in a recycled pool slot, and of the saved copy that must exist
# before a retirement deletes a lead's data/.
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
# fm_lead_residue_save <lead-home> <parent-data> <lead-id>: copies <lead-home>/data
# to <parent-data>/retired-leads/<lead-id>-<UTC time>[.<n>]/data, compares the two,
# and prints the folder. It prints nothing and makes no copy when data/ is absent
# or empty. The folder is for its owner only. It has that name only after the
# comparison passed; before that its name starts with .partial-. It never writes
# into an older copy. A link is saved as a link and is not followed. It returns 1
# and prints "<path>: <reason>" for an entry that is not a file, folder, or link,
# for a copy that fails, and for a copy that differs.
#
# fm_lead_residue_trial <lead-home> <parent-data> <lead-id>: makes the same copy
# and discards it, so a retirement can refuse before it discards child work.
#
# fm_lead_residue_verify <lead-home> <saved-folder>: the check directly before a
# delete. It returns 1 and prints "<path>: <reason>" unless data/ is absent or
# empty, or equals the copy in <saved-folder> by content, link target, entry,
# and permissions.
#
# fm_lead_residue_clear <worktree> [<saved-folder>]: removes those paths and
# returns 0 when none remains. It removes nothing while any one path holds a
# thing it cannot prove safe to delete, and prints one "<path>: <reason>" line
# for each such path:
# - a data/ that fm_lead_residue_verify refuses;
# - a path that is a symbolic link or has the wrong file type;
# - data/, state/, or config/ that holds a git repository or cannot be read;
# - state/ that holds a task record or a session lock not proven dead;
# - projects/ with an entry that is not a git clone, or a clone with a stash,
#   a submodule store, an uncommitted change in any of its copies, or a commit
#   on any ref that origin does not have.
# A removal that fails prints each path that remains.

_FM_LEAD_RESIDUE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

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
  local repo=$1 stashes copies copy unlanded dirty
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
  . "$_FM_LEAD_RESIDUE_ROOT/bin/fm-session-lock-lib.sh" || { echo "holds a session lock that cannot be read"; return 0; }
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

fm_lead_residue_data() {
  local home=$1 data="$1/data" base real entries
  fm_lead_residue_exists "$data" || return 0
  if ! base=$(cd "$home" && pwd -P) || ! real=$(cd "$data" 2>/dev/null && pwd -P); then
    printf '%s: cannot be read\n' "$data"
    return 1
  fi
  case "$real/" in
    "$base"/*) ;;
    *) printf '%s: resolves outside the lead home\n' "$data"; return 1 ;;
  esac
  entries=$(find "$real" -mindepth 1 -maxdepth 1 2>&1) \
    || { printf '%s: cannot be read: %s\n' "$data" "$entries"; return 1; }
  [ -z "$entries" ] || printf '%s\n' "$real"
}

fm_lead_residue_savable() {
  local special
  special=$(find "$1" ! -type d ! -type f ! -type l 2>&1) \
    || { printf '%s: cannot be read: %s\n' "$1" "$special"; return 1; }
  [ -z "$special" ] || { printf '%s: is not a file, folder, or link\n' "${special%%$'\n'*}"; return 1; }
}

fm_lead_residue_mode() {
  local listing
  listing=$(ls -ld -- "$1") || return 1
  printf '%s\n' "${listing:0:10}"
}

fm_lead_residue_same_entry() {
  local source=$1 copy=$2
  fm_lead_residue_exists "$copy" || return 1
  if [ -L "$source" ]; then
    [ -L "$copy" ] && [ "$(readlink "$source")" = "$(readlink "$copy")" ]
    return
  fi
  [ ! -L "$copy" ] && [ "$(fm_lead_residue_mode "$source")" = "$(fm_lead_residue_mode "$copy")" ] || return 1
  [ -d "$source" ] || cmp -s -- "$source" "$copy"
}

fm_lead_residue_compare() {
  local data=$1 copy=$2 entry
  fm_lead_residue_savable "$data" || return 1
  while IFS= read -r -d '' entry; do
    fm_lead_residue_same_entry "$data/$entry" "$copy/$entry" \
      || { printf '%s: differs from its saved copy\n' "$data/${entry#./}"; return 1; }
  done < <(cd "$data" && find . -print0 || printf './unlisted\0')
  while IFS= read -r -d '' entry; do
    fm_lead_residue_exists "$data/$entry" \
      || { printf '%s: is only in the saved copy\n' "$data/${entry#./}"; return 1; }
  done < <(cd "$copy" && find . -print0 || printf './unlisted\0')
}

fm_lead_residue_discard() {
  find "$1" -type d -exec chmod u+rwx {} +
  rm -rf -- "$1"
}

fm_lead_residue_copy_root() {
  local parent=$1 home=$2 base real out root
  out=$(mkdir -p -- "$parent" 2>&1) || { printf '%s: cannot be made: %s\n' "$parent" "$out"; return 1; }
  { base=$(cd "$home" && pwd -P) && real=$(cd "$parent" && pwd -P); } \
    || { printf '%s: cannot be read\n' "$parent"; return 1; }
  case "$real/" in
    "$base"/*) printf '%s: is inside the lead home\n' "$parent"; return 1 ;;
  esac
  root="$real/retired-leads"
  [ ! -L "$root" ] || { printf '%s: is a symbolic link\n' "$root"; return 1; }
  out=$(mkdir -p -- "$root" 2>&1 && chmod 700 "$root" 2>&1) \
    || { printf '%s: cannot be made: %s\n' "$root" "$out"; return 1; }
  printf '%s\n' "$root"
}

fm_lead_residue_stage() {
  local data=$1 home=$2 parent=$3 id=$4 root partial out
  fm_lead_residue_savable "$data" || return 1
  root=$(fm_lead_residue_copy_root "$parent" "$home") || { printf '%s\n' "$root"; return 1; }
  partial=$(mktemp -d "$root/.partial-$id-XXXXXX" 2>&1) \
    || { printf '%s: cannot make the copy folder: %s\n' "$root" "$partial"; return 1; }
  out=$(cp -pPR "$data" "$partial/data" 2>&1) || {
    fm_lead_residue_discard "$partial"
    printf '%s: cannot be copied: %s\n' "$data" "$out"
    return 1
  }
  printf '%s\n' "$partial"
}

fm_lead_residue_publish() {
  local partial=$1 id=$2 base final attempt=1
  base="${partial%/*}/$id-$(date -u +%Y%m%dT%H%M%SZ)"
  final=$base
  while fm_lead_residue_exists "$final"; do
    attempt=$((attempt + 1))
    final="$base.$attempt"
  done
  mv -- "$partial" "$final" || { printf '%s: cannot be renamed\n' "$partial"; return 1; }
  printf '%s\n' "$final"
}

fm_lead_residue_save() {
  local home=$1 parent=$2 id=$3 data partial problem
  data=$(fm_lead_residue_data "$home") || { printf '%s\n' "$data"; return 1; }
  [ -n "$data" ] || return 0
  partial=$(fm_lead_residue_stage "$data" "$home" "$parent" "$id") || { printf '%s\n' "$partial"; return 1; }
  problem=$(fm_lead_residue_compare "$data" "$partial/data") || {
    fm_lead_residue_discard "$partial"
    printf '%s\n' "$problem"
    return 1
  }
  fm_lead_residue_publish "$partial" "$id"
}

fm_lead_residue_trial() {
  local home=$1 parent=$2 id=$3 data partial
  data=$(fm_lead_residue_data "$home") || { printf '%s\n' "$data"; return 1; }
  [ -n "$data" ] || return 0
  partial=$(fm_lead_residue_stage "$data" "$home" "$parent" "$id") || { printf '%s\n' "$partial"; return 1; }
  fm_lead_residue_discard "$partial"
}

fm_lead_residue_verify() {
  local home=$1 saved=${2:-} data
  data=$(fm_lead_residue_data "$home") || { printf '%s\n' "$data"; return 1; }
  [ -n "$data" ] || return 0
  [ -n "$saved" ] || { printf '%s: has no saved copy\n' "$data"; return 1; }
  fm_lead_residue_compare "$data" "$saved/data"
}

fm_lead_residue_clear() {
  local worktree=$1 saved=${2:-} paths path reason blocked=0 remaining
  paths=$(fm_lead_residue_paths "$worktree")
  [ -n "$paths" ] || return 0
  while IFS= read -r path; do
    reason=$(fm_lead_residue_blocker "$path")
    [ -z "$reason" ] || { printf '%s: %s\n' "$path" "$reason"; blocked=1; }
  done <<< "$paths"
  [ "$blocked" = 0 ] || return 1
  if printf '%s\n' "$paths" | grep -qxF -- "$worktree/data"; then
    reason=$(fm_lead_residue_verify "$worktree" "$saved") || { printf '%s\n' "$reason"; return 1; }
  fi
  while IFS= read -r path; do
    rm -rf -- "$path" || break
  done <<< "$paths"
  remaining=$(fm_lead_residue_paths "$worktree")
  [ -n "$remaining" ] || return 0
  printf '%s\n' "$remaining" | sed 's/$/: could not be removed/'
  return 1
}
