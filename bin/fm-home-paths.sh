#!/usr/bin/env bash
set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
. "$SCRIPT_DIR/fm-secondmate-parent-lib.sh"
. "$SCRIPT_DIR/fm-timeout-lib.sh"

PATH_FORM='^(/[A-Za-z0-9._~+@%-]+)+$'
GENERATED_CHECKS='mail:fm-mail-check startup-growth:fm-startup-growth-check tool-updates:fm-tool-update-check
  usage-warner:fm-usage-warner contributions:fm-contributions pr-health:fm-pr-health pr-follow:fm-pr-follow'
PAIRS=
KEPT=
REPORTED=
REPORTS=0

usage() {
  cat <<'TXT'
Usage: fm-home-paths.sh [--help]
Correct the records of the home in FM_HOME after the home was copied or moved.
Run it with the session lock of the home. The first run only writes state/.home-path.
Exit: 0 when no record needs a correction by hand, 1 when the run was refused or a record was reported.
TXT
}

say() { printf 'HOME_PATHS: %s\n' "$*"; }
refuse() { say "refused, no record was changed: $*"; exit 1; }
report() { say "not corrected: $*"; REPORTS=$((REPORTS + 1)); }

real_folder() { (CDPATH='' cd -- "$1" 2>/dev/null && pwd -P); }
clear_path() { [[ "$1" =~ $PATH_FORM ]] && case "$1/" in */./*|*/../*) false ;; esac; }
is_at_or_below() { [ "$1" = "$2" ] || [ "${1#"$2"/}" != "$1" ]; }
has_line() { printf '%s\n' "$2" | grep -Fxq -- "$1"; }

write_file() {
  local file=$1 tmp
  [ ! -L "$file" ] || return 1
  tmp=$(mktemp "${file%/*}/.home-path-new.XXXXXX") || return 1
  [ ! -e "$file" ] || cp -p "$file" "$tmp" || return 1
  cat > "$tmp" && mv -f "$tmp" "$file"
}

parent_of() {
  fm_secondmate_parent_record_parse "$1/.fm-secondmate-parent" || return 1
  [ "$FM_SECONDMATE_PARENT_ROUTE" = local ] || return 0
  real_folder "$FM_SECONDMATE_PARENT_HOME" || printf '%s\n' "$FM_SECONDMATE_PARENT_HOME"
}

new_of() {
  local old new
  while IFS=$'\t' read -r old new; do
    [ "$old" != "$1" ] || { printf '%s\n' "$new"; return 0; }
  done <<EOF
$PAIRS
EOF
  return 1
}

add_pair() {
  local line
  line=$(printf '%s\t%s' "$1" "$2")
  PAIRS="${PAIRS:+$PAIRS
}$line"
}

keep_path() {
  KEPT="${KEPT:+$KEPT
}$1"
}

report_lead() {
  REPORTED="${REPORTED:+$REPORTED
}$1"
  report "lead $1: $2"
}

check_pairs() {
  local old new other_new
  while IFS=$'\t' read -r old new; do
    if ! clear_path "$old" || ! clear_path "$new"; then
      refuse "a path has a character that some records cannot hold: $old, $new"
    fi
    while IFS=$'\t' read -r _ other_new; do
      if is_at_or_below "$old" "$other_new" || is_at_or_below "$other_new" "$old"; then
        refuse "the old path $old and the new path $other_new are not separate"
      fi
    done <<EOF
$PAIRS
EOF
  done <<EOF
$PAIRS
EOF
  [ -z "$(printf '%s\n' "$PAIRS" | cut -f1 | sort | uniq -d)$(printf '%s\n' "$PAIRS" | cut -f2 | sort | uniq -d)" ] ||
    refuse "two homes have the same path"
}

lead_is_bound() {
  local folder=$1 id=$2 parent
  [ -f "$folder/.fm-secondmate-home" ] && [ ! -L "$folder/.fm-secondmate-home" ] || return 1
  [ "$(cat "$folder/.fm-secondmate-home")" = "$id" ] || return 1
  parent=$(parent_of "$folder") || return 1
  [ -n "$parent" ] || return 1
  shift 2
  while [ $# -gt 0 ]; do
    [ "$parent" != "$1" ] || return 0
    shift
  done
  return 1
}

pair_lead() {
  local id=$1 path=$2 folder recorded
  clear_path "$path" || refuse "the registry line of lead $id has a path that is not clear: $path"
  ! printf '%s\n' "$PAIRS" | cut -f2 | grep -Fxq -- "$path" || return 0
  ! new_of "$path" >/dev/null || return 0
  if ! is_at_or_below "$path" "$OLD_HOME" && lead_is_bound "$path" "$id" "$HOME_NOW"; then
    return 0
  fi
  folder=$(real_folder "$HOME_NOW/$(fm_secondmate_parent_relative "$OLD_HOME" "$path")") || folder=
  if [ -z "$folder" ] || [ "$folder" = "$path" ] || ! lead_is_bound "$folder" "$id" "$HOME_NOW" "$OLD_HOME"; then
    keep_path "$path"
    report_lead "$id" "its home is not at the same position from this home as before"
    return 0
  fi
  if [ -s "$folder/state/.home-path" ]; then
    IFS= read -r recorded < "$folder/state/.home-path"
    if [ "$recorded" != "$path" ] && [ "$recorded" != "$folder" ]; then
      keep_path "$path"
      report_lead "$id" "its records use a third path, $recorded"
      return 0
    fi
  fi
  add_pair "$path" "$folder"
}

pair_leads() {
  local line
  [ -f "$HOME_NOW/data/secondmates.md" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '- '*) ;; *) continue ;; esac
    secondmate_registry_parse_line "$line" || refuse "a line of data/secondmates.md is not clear: $line"
    [ "$SECONDMATE_REGISTRY_REMOTE" -eq 0 ] || continue
    LEADS="${LEADS:+$LEADS
}$SECONDMATE_REGISTRY_ID"
    pair_lead "$SECONDMATE_REGISTRY_ID" "$SECONDMATE_REGISTRY_HOME"
  done < "$HOME_NOW/data/secondmates.md"
}

pair_parent() {
  local folder
  [ -n "$OLD_PARENT" ] || return 0
  folder=$(real_folder "$HOME_NOW/$(fm_secondmate_parent_relative "$OLD_HOME" "$OLD_PARENT")") || folder=
  [ -n "$folder" ] && [ "$folder" != "$OLD_PARENT" ] || refuse "the home of the parent is not at the same position from this home as before"
  lead_is_bound "$HOME_NOW" "$(cat "$HOME_NOW/.fm-secondmate-home")" "$folder" "$OLD_PARENT" ||
    refuse "the parent record of this home names a different home"
  add_pair "$OLD_PARENT" "$folder"
}

prepare_replacement() {
  local all old_paths
  all=$PAIRS
  if [ -n "$KEPT" ]; then
    all="$all
$(printf '%s\n' "$KEPT" | awk '{ print $0 "\t" $0 }')"
  fi
  old_paths=$(printf '%s\n' "$all" | cut -f1 | awk '{ print length($0) "\t" $0 }' | sort -rn | cut -f2)
  OLD_PATHS=$(printf '%s\n' "$PAIRS" | cut -f1)
  EXPRESSION=$(printf '%s\n' "$old_paths" | sed 's/[.+]/\\&/g' | paste -sd '|' -)
  NEW_PATHS=$(printf '%s\n' "$all" | jq -Rn '[inputs | split("\t") | {(.[0]): .[1]}] | add') || refuse "jq cannot read the paths"
}

replacement() {
  cat <<'JQ'
def name: "\\p{L}\\p{M}\\p{N}._~+@%";
def fix: gsub("(?<![" + name + "/-])(?<old>" + $expression + ")(?![\\p{L}\\p{M}\\p{N}_~+@%-]|\\.[" + name + "/-])"; $new[.old]);
JQ
}

replaced_text() { jq -Rsj --arg expression "$EXPRESSION" --argjson new "$NEW_PATHS" "$(replacement) fix" "$1"; }
replaced_json() {
  jq --arg expression "$EXPRESSION" --argjson new "$NEW_PATHS" \
    "$(replacement) walk(if type == \"string\" then fix else . end)" "$1"
}

names_old_path() { printf '%s\n' "$OLD_PATHS" | grep -qFf - -- "$1"; }

still_names_old_path() {
  [ "$(replaced_text "$1" | cksum)" != "$(cksum < "$1")" ]
}

correct_file() {
  local file=$1 before after found=0
  [ -e "$file" ] || [ -L "$file" ] || return 0
  [ -f "$file" ] || return 0
  names_old_path "$file" 2>/dev/null || found=$?
  [ "$found" -ne 1 ] || return 0
  if [ "$found" -ne 0 ]; then
    report "$file cannot be read"
    return 0
  fi
  if [ -L "$file" ] || ! is_at_or_below "$(real_folder "${file%/*}")" "$TARGET"; then
    report "$file is outside its home or is a link"
    return 0
  fi
  case "$file" in
    *.json)
      if ! before=$(jq . "$file" 2>/dev/null && printf x) || ! after=$(replaced_json "$file" 2>/dev/null && printf x); then
        report "$file is not clear JSON"
        return 0
      fi
      ;;
    *)
      if ! jq -Rsj . "$file" 2>/dev/null | cmp -s - "$file"; then
        report "$file is not clear text"
        return 0
      fi
      before=$(cat "$file" && printf x)
      if ! after=$(replaced_text "$file" 2>/dev/null && printf x); then
        report "$file could not be corrected"
        return 0
      fi
      ;;
  esac
  [ "$before" != "$after" ] || return 0
  if [ "${file%.msg}" != "$file" ] && sed '/^--$/q' "$file" | grep -q '^sig='; then
    report "$file has a signature and names an old path"
    return 0
  fi
  printf '%s' "${after%x}" | write_file "$file" || report "$file cannot be written"
}

correct_check_files() {
  local file id entry script
  for file in "$TARGET"/state/*.check.sh; do
    id=${file##*/}
    id=${id%.check.sh}
    if [ "$id" = x-watch ] || [ ! -f "$file" ] || ! names_old_path "$file" || ! still_names_old_path "$file"; then
      continue
    fi
    script=
    for entry in $GENERATED_CHECKS; do
      [ "${entry%%:*}" != "$id" ] || script=${entry#*:}
    done
    if [ -z "$script" ]; then
      report "$file names an old path, and this step does not know its text"
      continue
    fi
    [ ! -x "$TARGET/bin/$script.sh" ] || script="$TARGET/bin/$script"
    [ "${script#/}" != "$script" ] || script="$SCRIPT_DIR/$script"
    if ! fm_run_timed "${FM_HOME_PATHS_ARM_SECONDS:-20}" env -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
      FM_HOME="$TARGET" "$script.sh" arm >/dev/null 2>&1 </dev/null || still_names_old_path "$file"; then
      report "$file names an old path, and ${script##*/}.sh arm did not write it again"
    fi
  done
}

locate() {
  local old new
  OLD_PLACE=
  NEW_PATH=$1
  while IFS=$'\t' read -r old new; do
    if is_at_or_below "$1" "$old" && [ "${#old}" -gt "${#OLD_PLACE}" ]; then
      OLD_PLACE=$old
      NEW_PATH=$new${1#"$old"}
    fi
  done <<EOF
$PAIRS
EOF
}

is_gone() {
  local place=$1
  [ ! -e "$place" ] && [ ! -L "$place" ] || return 1
  while [ ! -e "$place" ]; do
    place=${place%/*}
    place=${place:-/}
  done
  [ -d "$place" ] && [ -x "$place" ]
}

common_git_folder() {
  real_folder "$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || printf '/dev/null')"
}

report_old_git_data() {
  report "$1 uses the Git data of the old home $2, and that home is still there or cannot be examined. No Git link was changed. Move the old home away and start again, or end the use of $1. Do not run git worktree repair: it also changes the copies of the old home"
}

correct_git_link() {
  local clone=$1 copy=$2 link record back wanted common
  [ -f "$copy/.git" ] || return 0
  link=$(sed -n 's/^gitdir: //p' "$copy/.git")
  common=$(common_git_folder "$clone") || common=
  if [ "${link#/}" = "$link" ]; then
    [ -n "$common" ] && [ "$(common_git_folder "$copy")" = "$common" ] || report "the Git link of $copy is not clear"
    return 0
  fi
  locate "$link"
  record=$NEW_PATH
  if [ -n "$OLD_PLACE" ] && ! is_gone "$OLD_PLACE"; then
    report_old_git_data "$copy" "$OLD_PLACE"
    return 0
  fi
  wanted="$(real_folder "$copy")/.git"
  back=$(cat "$record/gitdir" 2>/dev/null) || back=
  [ "$link" != "$record" ] || [ "$back" != "$wanted" ] || return 0
  locate "$back"
  if [ -z "$common" ] || [ "$(real_folder "$record/../..")" != "$common" ] || [ "$NEW_PATH" != "$wanted" ]; then
    report "the Git data of $clone does not belong to $copy. No Git link was changed"
    return 0
  fi
  if [ -n "$OLD_PLACE" ] && ! is_gone "$OLD_PLACE"; then
    report_old_git_data "$copy" "$OLD_PLACE"
    return 0
  fi
  if ! { [ "$back" = "$wanted" ] || printf '%s\n' "$wanted" | write_file "$record/gitdir"; } ||
    ! { [ "$link" = "$record" ] || printf 'gitdir: %s\n' "$record" | write_file "$copy/.git"; } ||
    [ "$(common_git_folder "$copy")" != "$common" ]; then
    report "git cannot connect $copy to $clone"
  fi
}

last_value() { sed -n "s/^$2=//p" "$1" | tail -n 1; }

repair_worker_copies() {
  local meta
  for meta in "$TARGET"/state/*.meta "$TARGET"/state/parent-route/*.meta; do
    [ -f "$meta" ] && [ "$(last_value "$meta" kind)" != secondmate ] || continue
    correct_git_link "$(last_value "$meta" project)" "$(last_value "$meta" worktree)"
  done
}

correct_lead_links() {
  local main_old=$1 main_new=$2 link="$TARGET/config/t3code-token" url
  if [ -L "$link" ] && [ "$(readlink "$link")" = "$main_old/config/t3code-token" ]; then
    ln -sfn "$(fm_secondmate_parent_relative "$TARGET/config" "$main_new/config")/t3code-token" "$link" ||
      report "$link cannot be written"
  fi
  correct_git_link "$main_new" "$TARGET"
  [ "$(common_git_folder "$TARGET")" = "$TARGET/.git" ] || return 0
  url=$(git -C "$TARGET" config --get remote.origin.url) || return 0
  [ "$url" != "$main_old" ] || git -C "$TARGET" remote set-url origin "$main_new" ||
    report "origin of $TARGET cannot be written"
}

correct_home() {
  local file
  TARGET=$1
  for file in "$TARGET/.fm-secondmate-parent" "$TARGET/data/charter.md" \
    "$TARGET"/data/*/brief.md "$TARGET"/data/*/launch-brief.md \
    "$TARGET"/data/.start-records/*/brief.md "$TARGET"/data/.start-records/*/launch-brief.md \
    "$TARGET"/state/*.meta "$TARGET"/state/*.inbox/*.msg "$TARGET"/state/*.backlog-close \
    "$TARGET"/state/pending-replies/* "$TARGET"/state/public-followup/registry/* \
    "$TARGET"/state/.secondmate-nudge-pending/*.pending "$TARGET"/state/.fm-inherited-config-reread*; do
    correct_file "$file"
  done
  while IFS= read -r file; do
    correct_file "$file"
  done < <(find "$TARGET/state/parent-route" "$TARGET/data/.parent-route" "$TARGET/state/.fm-inherited-config-reread-retry" \
    -type f ! -path '*/handled/*' ! -name '*.status' ! -name '*.log' ! -name '.home-path-new.*' 2>/dev/null)
  correct_check_files
  repair_worker_copies
  for file in "$TARGET"/config/*; do
    [ ! -f "$file" ] || [ -L "$file" ] || ! names_old_path "$file" 2>/dev/null || ! still_names_old_path "$file" ||
      say "note: $file names an old path, and only a person can correct it"
  done
}

check_layout() {
  local name
  for name in state data config; do
    [ ! -L "$1/$name" ] || refuse "$1/$name is a symbolic link"
  done
}

write_home_path() {
  printf '%s\n' "$2" ${3:+"$3"} | write_file "$1/state/.home-path"
}

correct_leads() {
  local id path before
  while IFS=$'\t' read -r id path <&3; do
    before=$REPORTS
    correct_home "$path"
    correct_lead_links "$OLD_HOME" "$HOME_NOW"
    if [ "$REPORTS" -eq "$before" ] && ! write_home_path "$path" "$path" "$HOME_NOW"; then
      report "$path/state/.home-path cannot be written"
    fi
    [ "$REPORTS" -eq "$before" ] || REPORTED="${REPORTED:+$REPORTED
}$id"
  done 3<<EOF
$1
EOF
}

lead_homes() {
  local path
  printf '%s\n' "$PAIRS" | cut -f2 | while IFS= read -r path; do
    [ "$path" = "$HOME_NOW" ] || printf '%s\t%s\n' "$(cat "$path/.fm-secondmate-home")" "$path"
  done
}

correct_all() {
  local leads path
  LEADS=
  IS_LEAD=
  [ ! -e "$HOME_NOW/.fm-secondmate-home" ] || IS_LEAD=1
  if [ -s "$HOME_NOW/state/.home-path-pairs" ]; then
    PAIRS=$(cat "$HOME_NOW/state/.home-path-pairs")
    [ "$(new_of "$OLD_HOME")" = "$HOME_NOW" ] || refuse "state/.home-path-pairs is for a different path"
  else
    add_pair "$OLD_HOME" "$HOME_NOW"
    [ -z "$IS_LEAD" ] || pair_parent
  fi
  [ -n "$IS_LEAD" ] || pair_leads
  check_pairs
  leads=
  [ -n "$IS_LEAD" ] || leads=$(lead_homes)
  while IFS= read -r path; do
    [ -z "$path" ] || check_layout "$path"
  done <<EOF
$(printf '%s\n' "$leads" | cut -f2)
EOF
  prepare_replacement
  if ! printf '%s\n' "$LEADS" | write_file "$HOME_NOW/state/.home-path-reported" ||
    ! printf '%s\n' "$PAIRS" | write_file "$HOME_NOW/state/.home-path-pairs"; then
    refuse "the state folder cannot be written"
  fi

  [ -z "$leads" ] || correct_leads "$leads"
  correct_home "$HOME_NOW"
  [ -n "$IS_LEAD" ] || correct_file "$HOME_NOW/data/secondmates.md"
  if [ -n "$IS_LEAD" ] && [ -n "$OLD_PARENT" ]; then
    correct_lead_links "$OLD_PARENT" "$(new_of "$OLD_PARENT")"
  fi

  printf '%s' "${REPORTED:+$REPORTED
}" | write_file "$HOME_NOW/state/.home-path-reported" || exit 1
  if [ "$REPORTS" -ne 0 ]; then
    say "$REPORTS item(s) need a correction by hand. The next start examines them again."
    exit 1
  fi
  if ! write_home_path "$HOME_NOW" "$HOME_NOW" "$(new_of "$OLD_PARENT")"; then
    say "state/.home-path cannot be written. The next start tries again."
    exit 1
  fi
  : | write_file "$HOME_NOW/state/.home-path-pairs"
  say "the records now use $HOME_NOW in place of $OLD_HOME"
}

main() {
  local home record rest='' logical name
  case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    '') ;;
    *) usage >&2; exit 2 ;;
  esac
  home=${FM_HOME:-}
  [ -n "$home" ] || { say "FM_HOME is not set"; exit 2; }
  HOME_NOW=$(real_folder "$home") || refuse "the home $home does not exist"
  [ -d "$HOME_NOW/state" ] || exit 0
  for name in STATE DATA CONFIG; do
    logical="FM_${name}_OVERRIDE"
    logical=${!logical:-}
    [ -z "$logical" ] || [ "$(real_folder "$logical")" = "$HOME_NOW/$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')" ] || exit 0
  done
  record="$HOME_NOW/state/.home-path"
  OLD_HOME=
  OLD_PARENT=
  if [ -e "$record" ] || [ -L "$record" ]; then
    [ -f "$record" ] && [ ! -L "$record" ] || refuse "state/.home-path is not a file"
    { IFS= read -r OLD_HOME; IFS= read -r OLD_PARENT; IFS= read -r rest; } < "$record"
    [ "$OLD_HOME" != "$HOME_NOW" ] || exit 0
    if [ -n "$rest" ] || ! clear_path "$OLD_HOME" || ! clear_path "${OLD_PARENT:-/none}"; then
      refuse "state/.home-path is damaged"
    fi
  fi
  logical=$(CDPATH='' cd -- "$home" && pwd)
  [ "$logical" = "$HOME_NOW" ] || refuse "FM_HOME goes through a symbolic link: $logical"
  check_layout "$HOME_NOW"
  if [ -z "$OLD_HOME" ]; then
    clear_path "$HOME_NOW" || refuse "the home path has a character that some records cannot hold: $HOME_NOW"
    [ ! -e "$HOME_NOW/.fm-secondmate-home" ] || OLD_PARENT=$(parent_of "$HOME_NOW") || refuse "the parent record of this home is not clear"
    write_home_path "$HOME_NOW" "$HOME_NOW" "$OLD_PARENT" || refuse "state/.home-path cannot be written"
    exit 0
  fi
  correct_all
}

main "$@"
