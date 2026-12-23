#!/usr/bin/env bash
# fm-skill-gate.sh - skill-gate: a Claude worker opens the required skills before
# it edits and before it ends.
#
# Usage: fm-skill-gate.sh spec <brief>
#        fm-skill-gate.sh check <spec>
#        fm-skill-gate.sh install <settings.json> <spec> <state-dir> <copy> <status-file> [<skill-list>]
#        <hook JSON on stdin> | fm-skill-gate.sh hook <state-dir> <copy> <status-file> <spec> [<skill-list>]
#
# Input: one line in the task instructions, read by bin/fm-spawn.sh:
#   Skill gate: first=<skill>[,<skill>] ui=<skill>[,...] end=<skill>[,...]
# Each key is optional and occurs one time at most. A skill name without a plugin
# prefix also matches that skill from a plugin. No line means no gate.
# spec prints the value of that line and refuses an invalid or repeated line.
# check validates one value. install adds the hooks to the settings of a worker
# and removes the state of an earlier launch. <skill-list> is a file with one
# skill name on each line.
#
# Rules of the gate:
#   first  refuses an edit in the copy until the skill is open.
#   ui     also refuses an edit of a user interface file
#          (.html .htm .css .scss .vue .tsx .jsx .svelte) until the skill is open.
#   end    refuses the end of a turn when the content of the copy changed after
#          the skill opened last. A changed copy also needs each first skill, and
#          each ui skill when a user interface file changed.
# A turn can end with no skill when the content of the copy did not change. With
# no open done line, it can also end when the last status line starts with blocked,
# needs-decision, paused, or failed and is newer than each changed file.
# A done line of this session stays open until the gate permits an end with each
# required skill, or an unchanged copy. A later blocked, needs-decision, or paused
# line does not close it. A later failed line closes it, and so does
# "working [key=done-withdrawn]: <why>".
# With FM_SKILL_GATE_ONLY_OPEN_DONE, the end is examined only when a done line is
# open. bin/fm-worker-stop.sh uses that for an end that is not a result.
# After 3 refused ends, the gate appends "blocked [key=skill-gate]" with the
# reason to the status file and permits each later end. Only an end of a changed
# copy that has each required skill starts the count again.
#
# An open skill is a successful Skill tool call of the main session
# (PostToolUse) or a skill typed as a command (UserPromptExpansion). The gate
# sees that the skill opened, not what the worker did with it.
#
# At the start of a session the gate reads <skill-list>. Without it, the gate asks
# `claude -p /cost` for the skill list (no model call). A required skill that the
# list does not contain is reported to the worker and to the status file, and the
# gate does not require it. With no answer from claude after 30 seconds
# (FM_SKILL_GATE_LIST_SECS), or with a copy that git cannot read, the gate reports
# that it is off. With a <skill-list> that cannot be read, it requires each skill.
# State is kept per session identifier, so a new session starts clean. A new
# session (relaunch or /clear) starts without the open done of an earlier session.
#
# docs/architecture/agent-hierarchy.md "Skill gate" owns the routes that the gate
# cannot see and the harnesses that have no gate.
#
# Exit 0 permits. Exit 2 refuses, with the reason on stderr.
set -u

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
UI_FILE='\.(html?|css|scss|vue|tsx|jsx|svelte)$'
EDIT_TOOLS='Edit|Write|MultiEdit|NotebookEdit|Bash'
END_REFUSAL_LIMIT=3
CODE_ROOT=${SELF%/bin/*}

. "$CODE_ROOT/bin/fm-timeout-lib.sh"

usage() {
  sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$SELF"
}

fail_usage() {
  printf 'error: skill-gate: %s\n' "$1" >&2
  exit 1
}

valid_spec() {
  local names='[A-Za-z0-9._:-]+(,[A-Za-z0-9._:-]+)*' pattern token seen=' '
  pattern="^(first|ui|end)=$names( (first|ui|end)=$names)*\$"
  [[ $1 =~ $pattern ]] || return 1
  for token in $1; do
    [[ $seen != *" ${token%%=*} "* ]] || return 1
    seen+="${token%%=*} "
  done
}

check_spec() {
  valid_spec "$1" ||
    fail_usage "'$1' is not a valid value; use first=<skill> ui=<skill> end=<skill>, each key one time at most, with commas between skills"
}

brief_spec() {
  local brief=$1 count value
  [ -r "$brief" ] || fail_usage "cannot read $brief"
  count=$(grep -c '^Skill gate:' "$brief")
  [ "$count" -ne 0 ] || return 0
  [ "$count" -eq 1 ] || fail_usage "$brief has $count 'Skill gate:' lines; keep one"
  value=$(sed -n 's/^Skill gate:[[:space:]]*//p' "$brief")
  value=${value%"${value##*[![:space:]]}"}
  check_spec "$value"
  printf '%s\n' "$value"
}

quote() {
  printf "'%s'" "${1//\'/\'\\\'\'}"
}

install_hooks() {
  local settings=$1 spec=$2 state_dir=$3 copy=$4 status=$5 list=${6-} arguments command
  check_spec "$spec"
  rm -rf -- "$state_dir"
  arguments="$(quote "$state_dir") $(quote "$copy") $(quote "$status") $(quote "$spec")"
  [ -z "$list" ] || arguments="$arguments $(quote "$list")"
  command="$(quote "$SELF") hook $arguments"
  jq --arg command "$command" --arg arguments "$arguments" --arg tools "$EDIT_TOOLS" '
    def gate: {type: "command", command: $command};
    .hooks.SessionStart += [{hooks: [gate + {timeout: 60}]}]
    | .hooks.PreToolUse += [{matcher: $tools, hooks: [gate]}]
    | .hooks.PostToolUse += [{matcher: "Skill", hooks: [gate]}]
    | .hooks.UserPromptExpansion += [{hooks: [gate]}]
    | .hooks.Stop[0].hooks[0].command as $end
    | if ($end | type) != "string" then .hooks.Stop += [{hooks: [gate]}]
      elif $end | test("/fm-worker-stop\\.sh. hook ") then .hooks.Stop[0].hooks[0].command += " " + $arguments
      else .hooks.Stop[0].hooks[0].command |= ($command + "; [ $? -ne 2 ] || exit 2; " + .)
      end
  ' "$settings" >"$settings.skill-gate" && mv "$settings.skill-gate" "$settings"
}

private_git() {
  local objects
  objects=$(git -C "$COPY" rev-parse --git-path objects) || return 1
  case "$objects" in /*) ;; *) objects="$COPY/$objects" ;; esac
  mkdir -p "$SESSION/objects" &&
    GIT_OBJECT_DIRECTORY="$SESSION/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects" git -C "$COPY" "$@"
}

tree_of() {
  local index copy_index="$SESSION/index.$$" tree status=1
  index=$(git -C "$COPY" rev-parse --git-path index) || return 1
  case "$index" in /*) ;; *) index="$COPY/$index" ;; esac
  rm -f "$copy_index"
  [ ! -f "$index" ] || cp -p "$index" "$copy_index" || return 1
  if GIT_INDEX_FILE="$copy_index" private_git add -A >/dev/null 2>&1; then
    tree=$(GIT_INDEX_FILE="$copy_index" private_git write-tree 2>/dev/null) && status=0
  fi
  rm -f "$copy_index"
  [ "$status" -eq 0 ] && printf '%s\n' "$tree"
}

same_skill() {
  [ "$1" = "$2" ] && return 0
  [[ $1 != *:* && $2 == *:"$1" ]] && return 0
  [[ $2 != *:* && $1 == *:"$2" ]]
}

listed() {
  local wanted=$1 file=$2 tree=${3-} name at
  while read -r name at; do
    same_skill "$wanted" "$name" && { [ -z "$tree" ] || [ "$at" = "$tree" ]; } && return 0
  done <"$file"
  return 1
}

spec_names() {
  local token
  for token in $SPEC; do
    [ "${token%%=*}" != "$1" ] || printf '%s\n' "${token#*=}" | tr ',' '\n'
  done
}

list_skills() {
  (cd "$COPY" && export DISABLE_AUTOUPDATER=1 &&
    fm_run_timed "${FM_SKILL_GATE_LIST_SECS:-30}" claude -p /cost --output-format stream-json --verbose \
      --settings '{"disableAllHooks":true}' --no-session-persistence --strict-mcp-config </dev/null 2>/dev/null) |
    jq -Rr 'fromjson? | select(.type == "system" and .subtype == "init") | .skills[]'
}

append_status() {
  printf '%s [at=%s]: skill-gate: %s\n' "$1" "$(date +%s)" "$2" >>"$STATUS"
}

report_at_start() {
  append_status working "$1"
  printf 'skill-gate: %s\n' "$1" >>"$SESSION/notice"
}

stand_down() {
  report_at_start "$1, so the gate is off"
  rm -f "$SESSION/first" "$SESSION/ui" "$SESSION/end"
}

require_present_skills() {
  local key name missing=''
  for key in first ui end; do
    : >"$SESSION/$key"
    while read -r name; do
      if listed "$name" "$SESSION/available"; then
        printf '%s\n' "$name" >>"$SESSION/$key"
      else
        missing="$missing $name"
      fi
    done < <(spec_names "$key")
  done
  [ -z "$missing" ] ||
    report_at_start "this session does not have:$missing. The gate does not require a missing skill. Record it in the result."
}

available_skills() {
  if [ -z "$LIST" ]; then
    list_skills
  elif [ -f "$LIST" ] && [ -r "$LIST" ]; then
    cat "$LIST"
  else
    report_at_start "the skill list of this session folder cannot be read, so the gate requires each skill"
    spec_names first
    spec_names ui
    spec_names end
  fi
}

ensure_session() {
  local baseline
  [ -f "$SESSION/baseline" ] && return 0
  mkdir -p "$SESSION"
  : >"$SESSION/opened"
  : >"$SESSION/notice"
  available_skills >"$SESSION/available"
  baseline=$(tree_of) || baseline=unreadable
  if [ -z "$LIST" ] && [ ! -s "$SESSION/available" ]; then
    stand_down "the skill list of this session cannot be read"
  elif [ "$baseline" = unreadable ]; then
    stand_down "git cannot read the copy"
  else
    require_present_skills
  fi
  mark_reviewed
  printf '%s\n' "$baseline" >"$SESSION/baseline"
}

mark_reviewed() {
  wc -l 2>/dev/null <"$STATUS" >"$SESSION/reviewed" || :
}

done_is_open() {
  local seen
  seen=$(cat "$SESSION/reviewed" 2>/dev/null || printf 0)
  tail -n "+$((seen + 1))" "$STATUS" 2>/dev/null |
    awk '/^done[ :[]/ { open = 1 } /^failed[ :[]/ || /^working[^:]*\[key=done-withdrawn\]/ { open = 0 } END { exit !open }'
}

unopened() {
  local key=$1 tree=${2-} name
  [ -f "$SESSION/$key" ] || return 0
  while read -r name; do
    listed "$name" "$SESSION/opened" "$tree" || printf '%s\n' "$name"
  done <"$SESSION/$key"
}

joined() {
  local text
  text=$(printf '%s\n' "$@" | grep . | paste -sd, -)
  printf '%s' "${text//,/, }"
}

record_skill() {
  local name=${1#/} tree=-
  [ -n "$name" ] || return 0
  if [ -f "$SESSION/end" ] && listed "$name" "$SESSION/end"; then
    tree=$(tree_of) || tree=unreadable
  fi
  printf '%s %s\n' "$name" "$tree" >>"$SESSION/opened"
}

in_copy() {
  local path=$1
  path=${path#[\'\"]}
  path=${path%[\'\"]}
  case "$path" in
  '' | *'$'* | '~'*) return 1 ;;
  "$COPY"/* | "$COPY_REAL"/*) printf '%s\n' "$path" ;;
  /*) return 1 ;;
  *) printf '%s\n' "$path" ;;
  esac
}

shell_targets() {
  local command=$1
  printf '%s\n' "$command" | sed 's/$/ ;/' |
    grep -oE "\"[^\"]*\"|'[^']*'|>>?[|]?|[^][:space:]\"'<>|;&()[]+|[][|;&()<]" |
    awk '
      { previous = token; token = $0 }
      redirected { redirected = 0; if (token !~ /^[|;&()<]$/) print token; next }
      token ~ /^>/ { redirected = 1; next }
      token == "tee" && previous ~ /^[|;&(]?$/ { teeing = 1; next }
      teeing && token ~ /^-/ { next }
      teeing { teeing = 0; if (token !~ /^[|;&()<>]/) print token }'
  if printf '%s\n' "$command" |
    grep -qE '(^|[|;&(])[[:space:]]*(sed([[:space:]]+-[A-Za-z]+)*[[:space:]]+(-[A-Za-z]*i|--in-place)|perl[[:space:]]+-[A-Za-z]*i|git[[:space:]]+(apply|am)([[:space:]]|$)|patch[[:space:]])'; then
    printf '.\n'
    printf '%s\n' "$command" | grep -oE "[^[:space:];&|<>()'\"]+\.[A-Za-z0-9]+"
  fi
}

edited_paths() {
  local tool target
  tool=$(field .tool_name)
  if [ "$tool" = Bash ]; then
    while IFS= read -r target; do in_copy "$target"; done < <(shell_targets "$(field .tool_input.command)")
  else
    in_copy "$(field '.tool_input.file_path // .tool_input.notebook_path')"
  fi
}

gate_edit() {
  local paths need ui=''
  paths=$(edited_paths)
  [ -n "$paths" ] || return 0
  ! grep -Eiq "$UI_FILE" <<<"$paths" || ui=$(unopened ui)
  need=$(joined "$(unopened first)" "$ui")
  [ -n "$need" ] || return 0
  printf 'skill-gate: open these skills with the Skill tool in the main session, follow them, then edit again: %s. If a skill cannot open, append "blocked [at=<epoch>]: <reason>" to your status file and stop.\n' "$need" >&2
  return 2
}

waiting() {
  local changed=$1 file
  case "$(grep -vE '\[key=(contract-check|skill-gate)\]' "$STATUS" 2>/dev/null | tail -n 1)" in
  blocked* | needs-decision* | failed* | "${FM_CLASSIFY_PAUSED_VERB:-paused}"*) ;;
  *) return 1 ;;
  esac
  while IFS= read -r file; do
    [ ! "$COPY/$file" -nt "$STATUS" ] || return 1
  done <<<"$changed"
}

gate_end() {
  local baseline now changed need ui='' refusals open='' ask
  baseline=$(cat "$SESSION/baseline")
  [ "$baseline" != unreadable ] || return 0
  ! done_is_open || open=1
  [ -n "$open" ] || [ -z "${FM_SKILL_GATE_ONLY_OPEN_DONE:-}" ] || return 0
  now=$(tree_of) || now=unreadable
  [ "$now" != "$baseline" ] || {
    mark_reviewed
    return 0
  }
  changed=$(private_git -c core.quotePath=false diff --name-only "$baseline" "$now" 2>/dev/null)
  [ -n "$open" ] || ! waiting "$changed" || return 0
  ! grep -Eiq "$UI_FILE" <<<"$changed" || ui=$(unopened ui)
  need=$(joined "$(unopened first)" "$ui" "$(unopened end "$now")")
  if [ -z "$need" ]; then
    rm -f "$SESSION/refusals"
    mark_reviewed
    return 0
  fi
  refusals=0
  if [ -z "${FM_SKILL_GATE_COUNTED_BY_CALLER:-}" ]; then
    refusals=$(($(cat "$SESSION/refusals" 2>/dev/null || printf 0) + 1))
    printf '%s\n' "$refusals" >"$SESSION/refusals"
  fi
  if [ "$refusals" -gt "$END_REFUSAL_LIMIT" ]; then
    [ "$refusals" -gt $((END_REFUSAL_LIMIT + 1)) ] ||
      append_status 'blocked [key=skill-gate]' \
        "the end was refused $END_REFUSAL_LIMIT times and these skills did not open for the last change: $need"
    return "${FM_SKILL_GATE_GIVE_UP_STATUS:-0}"
  fi
  ask='To ask or to wait, append a blocked, needs-decision, paused, or failed status line first.'
  [ -z "$open" ] ||
    ask="Your done line is open until this review. To ask or to wait first, take the done back: append 'working [key=done-withdrawn]: <why>' to the status file, then send your question, blocker, or wait again."
  printf 'skill-gate: the work changed and these skills did not open for the last change: %s. Open them with the Skill tool in the main session, act on their findings, then end. %s\n' "$need" "$ask" >&2
  return 2
}

field() {
  jq -r "$1 // empty" <<<"$INPUT" 2>/dev/null
}

state_usable() {
  local key
  { : >>"$SESSION/opened"; } 2>/dev/null && [ -r "$SESSION/opened" ] && [ -r "$SESSION/baseline" ] || return 1
  for key in first ui end; do
    [ ! -e "$SESSION/$key" ] || [ -r "$SESSION/$key" ] || return 1
  done
}

gate_without_state() {
  case "$(field .hook_event_name)" in
  PreToolUse) [ -n "$(edited_paths)" ] || return 0 ;;
  Stop)
    if [ "$(field .stop_hook_active)" = true ]; then
      append_status 'blocked [key=skill-gate]' "the gate cannot keep its state in $SESSION, so no skill was examined"
      return "${FM_SKILL_GATE_GIVE_UP_STATUS:-0}"
    fi
    ;;
  *) return 0 ;;
  esac
  printf 'skill-gate: the gate cannot keep its state in %s, so it refuses. Append "blocked [at=<epoch>]: <reason>" to your status file and stop.\n' "$SESSION" >&2
  return 2
}

run_hook() {
  [ "$#" -eq 4 ] || [ "$#" -eq 5 ] || fail_usage "hook needs <state-dir> <copy> <status-file> <spec> [<skill-list>]"
  local state_dir=$1 session
  COPY=$2 STATUS=$3 SPEC=$4 LIST=${5-}
  COPY_REAL=$(cd "$COPY" && pwd -P) || return 0
  INPUT=$(cat)
  session=$(field .session_id | tr -cd 'A-Za-z0-9-')
  SESSION="$state_dir/${session:-unknown}"
  ensure_session
  if ! state_usable; then
    gate_without_state
    return
  fi
  case "$(field .hook_event_name)" in
  SessionStart)
    [ ! -s "$SESSION/notice" ] ||
      jq -n --rawfile notice "$SESSION/notice" \
        '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $notice}}'
    ;;
  PreToolUse) gate_edit ;;
  PostToolUse) [ -n "$(field .agent_id)" ] || record_skill "$(field .tool_input.skill)" ;;
  UserPromptExpansion) record_skill "$(field .command_name)" ;;
  Stop) gate_end ;;
  esac
}

case "${1:-}" in
-h | --help) usage ;;
spec) brief_spec "${2:?brief}" ;;
check) check_spec "${2-}" ;;
install)
  [ "$#" -eq 6 ] || [ "$#" -eq 7 ] ||
    fail_usage "install needs <settings.json> <spec> <state-dir> <copy> <status-file> [<skill-list>]"
  shift
  install_hooks "$@"
  ;;
hook)
  shift
  run_hook "$@"
  ;;
*)
  usage >&2
  exit 1
  ;;
esac
