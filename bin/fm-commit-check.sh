#!/usr/bin/env bash
# commit-check: run the format, lint, and fast test commands of a project
# before a commit, from the pre-commit hook of a fleet launch.
#
# Usage:
#   fm-commit-check.sh applies <config-dir> <project>
#       Exit 0 when <config-dir>/commit-check has a section for <project>,
#       1 when the file or the section is absent, 2 after an error when the
#       file is invalid. The whole file is validated, not only the section.
#   fm-commit-check.sh write <out-file> <config-dir> <project> <machine-config-dir> <worktree>
#       Write the resolved checks of <project> for the hook to <out-file>. The
#       hook runs only for a commit in <worktree>, and lets each other
#       repository commit.
#   fm-commit-check.sh run <check-file>
#       The hook body. Exit 0 lets the commit go on, 1 refuses it.
#
# docs/configuration.md "Commit check (config/commit-check)" owns the file
# format. The commands come only from that private file of the home, never from
# the repository, because a worker can edit a repository file.
#
# run exports the staged tree with git checkout-index into a temporary folder
# and runs each command there, so an unstaged change cannot make a bad commit
# pass and the index, the working files, and the untracked files are never
# touched. The copy is not a git repository. A link line adds a symlink to an
# untracked path of the working copy, such as node_modules, and a command can
# write through it. Each command runs in its own process group with a time
# limit; on expiry, or on TERM, INT, or HUP to the hook, the group and every
# descendant still found get TERM, then KILL. A command that detaches itself
# from both is not stopped, and a process that a passing command leaves running
# is not stopped.
# Before any command runs, each one is matched against the heavy patterns of
# bin/fm-resource-guard.sh in <machine-config-dir>, so a protected machine
# refuses it and names where it must run.
#
# ACCEPTED RESIDUAL. git commit --no-verify skips every hook, this one too, as
# bin/fm-git-strip-ai-trailers.sh records. git merge and git cherry-pick make
# commits without pre-commit, so they skip it as well. The PR check and the
# reviewer must find a commit that skipped it.
set -u
unset CDPATH

SELF_DIR="$(cd "$(dirname "$0")" && pwd -P)"
FM_COMMIT_CHECK_MAX_TIMEOUT=3600
FM_COMMIT_CHECK_TAIL_LINES=20
FM_COMMIT_CHECK_GRACE_SECS=1

usage() {
  cat >&2 <<'USAGE'
usage:
  fm-commit-check.sh applies <config-dir> <project>
  fm-commit-check.sh write <out-file> <config-dir> <project> <machine-config-dir> <worktree>
  fm-commit-check.sh run <check-file>
USAGE
  exit 2
}

fail_config() {
  echo "error: $1" >&2
  return 2
}

path_valid() {
  case "$1" in
  '' | /* | */ | .. | ../* | */.. | */../*) return 1 ;;
  esac
}

section_complete() {  # <section> <have-timeout> <have-run>
  if [ -z "$1" ] || { [ "$2" = 1 ] && [ "$3" = 1 ]; }; then
    return 0
  fi
  fail_config "$CC_FILE: project $1 needs a timeout and at least one run line"
}

# Parse <config-dir>/commit-check; with a project, fill CC_TIMEOUT, CC_LINKS and
# CC_RUNS for its section. Returns 0 found, 1 absent, 2 invalid.
parse_config() {
  local file="$1/commit-check" project=$2 line key value lineno=0 section='' seen=' ' have_timeout=0 have_run=0
  CC_TIMEOUT='' CC_LINKS=() CC_RUNS=() CC_FOUND=0 CC_FILE=$file
  [ -e "$file" ] || [ -L "$file" ] || return 1
  [ -f "$file" ] && [ -r "$file" ] || { fail_config "$file is not a readable regular file"; return 2; }
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=${line%$'\r'}
    case "$line" in '' | '#'*) continue ;; esac
    key=${line%%[[:space:]]*}
    value=${line#"$key"}
    value=${value#"${value%%[![:space:]]*}"}
    case "$key" in
    project)
      case "$value" in '' | *[[:space:]]*) fail_config "$file line $lineno: project needs one name"; return 2 ;; esac
      case "$seen" in *" $value "*) fail_config "$file line $lineno: project $value is declared twice"; return 2 ;; esac
      section_complete "$section" "$have_timeout" "$have_run" || return 2
      section=$value seen="$seen$value " have_timeout=0 have_run=0
      [ "$section" != "$project" ] || CC_FOUND=1
      continue
      ;;
    timeout | link | run) [ -n "$section" ] || { fail_config "$file line $lineno: $key comes before any project line"; return 2; } ;;
    *) fail_config "$file line $lineno: unknown key $key"; return 2 ;;
    esac
    case "$key" in
    timeout)
      case "$value" in '' | *[!0-9]*) fail_config "$file line $lineno: timeout needs whole seconds"; return 2 ;; esac
      [ "$have_timeout" = 0 ] || { fail_config "$file line $lineno: timeout is given twice"; return 2; }
      value=$((10#$value))
      [ "$value" -ge 1 ] && [ "$value" -le "$FM_COMMIT_CHECK_MAX_TIMEOUT" ] || { fail_config "$file line $lineno: timeout must be 1 to $FM_COMMIT_CHECK_MAX_TIMEOUT seconds"; return 2; }
      have_timeout=1
      [ "$section" != "$project" ] || CC_TIMEOUT=$value
      ;;
    link)
      path_valid "$value" || { fail_config "$file line $lineno: link needs a relative path inside the working copy"; return 2; }
      [ "$section" != "$project" ] || CC_LINKS+=("$value")
      ;;
    run)
      [ -n "$value" ] || { fail_config "$file line $lineno: run needs a command"; return 2; }
      have_run=1
      [ "$section" != "$project" ] || CC_RUNS+=("$value")
      ;;
    esac
  done <"$file"
  section_complete "$section" "$have_timeout" "$have_run" || return 2
  [ "$CC_FOUND" = 1 ] || return 1
}

write_check_file() {
  local out=$1 config=$2 project=$3 machine=$4 worktree=$5 rc=0 tmp item
  parse_config "$config" "$project" || rc=$?
  [ "$rc" = 0 ] || return "$rc"
  tmp=$(mktemp "$out.XXXXXX") || return 2
  {
    printf 'machine-config %s\n' "$machine"
    printf 'worktree %s\n' "$worktree"
    printf 'timeout %s\n' "$CC_TIMEOUT"
    for item in ${CC_LINKS[@]+"${CC_LINKS[@]}"}; do printf 'link %s\n' "$item"; done
    for item in "${CC_RUNS[@]}"; do printf 'run %s\n' "$item"; done
  } >"$tmp" || { rm -f "$tmp"; return 2; }
  mv -f "$tmp" "$out" || { rm -f "$tmp"; return 2; }
}

descendants() {
  local pid=$1 child
  for child in $(ps -A -o pid= -o ppid= 2>/dev/null | awk -v p="$pid" '$2 == p { print $1 }'); do
    printf '%s\n' "$child"
    descendants "$child"
  done
}

stop_group() {
  local pid=$1 found
  found=$(descendants "$pid")
  # shellcheck disable=SC2086
  kill -TERM -- "-$pid" $found 2>/dev/null
  sleep "$FM_COMMIT_CHECK_GRACE_SECS"
  # shellcheck disable=SC2086
  kill -KILL -- "-$pid" $found 2>/dev/null
  return 0
}

report_refusal() {
  local command=$1 reason=$2 log=$3
  {
    echo "commit-check: refused. Command: $command"
    echo "commit-check: $reason"
    if [ -s "$log" ]; then
      echo "commit-check: last $FM_COMMIT_CHECK_TAIL_LINES lines of output:"
      tail -n "$FM_COMMIT_CHECK_TAIL_LINES" "$log"
    fi
  } >&2
}

run_one() {
  local command=$1 limit=$2 dir=$3 log=$4 ticks=0 status
  : >"$log"
  set -m
  (
    cd "$dir" || exit 126
    exec env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE -u GIT_PREFIX -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
      bash -c "$command" </dev/null >>"$log" 2>&1
  ) &
  RUN_PID=$!
  set +m
  while kill -0 "$RUN_PID" 2>/dev/null; do
    if [ "$ticks" -ge $((limit * 10)) ]; then
      stop_group "$RUN_PID"
      report_refusal "$command" "timed out after $limit s, and the command was stopped" "$log"
      RUN_PID=''
      return 1
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  status=0
  wait "$RUN_PID" || status=$?
  RUN_PID=''
  [ "$status" = 0 ] && return 0
  report_refusal "$command" "exit status $status" "$log"
  return 1
}

on_signal() {
  [ -z "${RUN_PID:-}" ] || stop_group "$RUN_PID"
  exit 1
}

refuse_heavy() {
  local machine=$1 command
  shift
  for command in "$@"; do
    jq -n --arg c "$command" '{tool_input: {command: $c}}' | "$SELF_DIR/fm-resource-guard.sh" "$machine" 2>"$TMP_DIR/guard" || {
      echo "commit-check: refused before any command ran. Command: $command" >&2
      cat "$TMP_DIR/guard" >&2
      return 1
    }
  done
}

make_snapshot() {
  local wt=$1 dir=$2 link
  git -C "$wt" checkout-index -a --prefix="$dir/" || { echo "commit-check: refused. The staged files cannot be exported" >&2; return 1; }
  for link in "${LINKS[@]+"${LINKS[@]}"}"; do
    [ -e "$wt/$link" ] && [ ! -e "$dir/$link" ] || continue
    mkdir -p "$(dirname "$dir/$link")" && ln -s "$wt/$link" "$dir/$link" || return 1
  done
}

run_checks() {
  local file=$1 wt key value limit='' machine='' own='' command
  LINKS=() RUNS=()
  while IFS= read -r line || [ -n "$line" ]; do
    key=${line%% *}
    value=${line#* }
    case "$key" in
    machine-config) machine=$value ;;
    worktree) own=$value ;;
    timeout) limit=$value ;;
    link) LINKS+=("$value") ;;
    run) RUNS+=("$value") ;;
    esac
  done <"$file"
  [ -n "$limit" ] && [ "${#RUNS[@]}" -gt 0 ] || { echo "commit-check: refused. The check file $file is not valid" >&2; return 1; }
  wt=$(git rev-parse --show-toplevel) || return 1
  [ "$wt" = "$own" ] || return 0
  TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/fm-commit-check.XXXXXX") || return 1
  trap 'chmod -R u+w "$TMP_DIR" 2>/dev/null; rm -rf "$TMP_DIR"' EXIT
  trap on_signal TERM INT HUP
  refuse_heavy "$machine" "${RUNS[@]}" || return 1
  mkdir "$TMP_DIR/tree" && make_snapshot "$wt" "$TMP_DIR/tree" || return 1
  for command in "${RUNS[@]}"; do
    run_one "$command" "$limit" "$TMP_DIR/tree" "$TMP_DIR/log" || return 1
  done
}

case "${1:-}" in
applies)
  [ "$#" -eq 3 ] || usage
  parse_config "$2" "$3"
  ;;
write)
  [ "$#" -eq 6 ] || usage
  write_check_file "$2" "$3" "$4" "$5" "$6"
  ;;
run)
  [ "$#" -eq 2 ] || usage
  [ -f "$2" ] || { echo "commit-check: refused. The check file $2 is missing" >&2; exit 1; }
  run_checks "$2"
  ;;
*) usage ;;
esac
