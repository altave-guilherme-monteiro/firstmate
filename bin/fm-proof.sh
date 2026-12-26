#!/usr/bin/env bash
# fm-proof.sh - record the runs of a review, and check the proof that names them.
#
# Usage:
#   FM_HOME=<home> fm-proof.sh run <task-id> <run name> -- <command> [<argument>...]
#   FM_HOME=<home> fm-proof.sh check <task-id> [<message file>]
#   fm-proof.sh -h | --help
#
# run starts the command in the present folder and records it in
# data/<task-id>/proof/<run name>/: run.json, output.log, and the files that the
# command writes to the folder in FM_PROOF_DIR, each with a name in UTF-8.
# run.json is written last, so a run that was interrupted is not evidence. When
# the contract examines a commit, the present folder must be a clean Git copy at
# that commit. The command gets the exported variables and functions of the
# caller, and FM_PROOF_DIR. The script protects its record and its check from a
# shell function that the caller exported by accident, not from a caller with
# intent.
# check examines the proof message, by default data/<task-id>/result.json,
# against the contract and the runs that the message names.
# "changed" in run.json lists each tracked file that differs from the examined
# commit, and each new file that Git does not ignore. A file that Git ignores,
# or that Git is told not to examine, is not in the list.
#
# Exit status of run:
#   the status of the command, after "recorded: <name>, exit N: <folder>"
#   125  "refused:", "not run:", or "failed:" on the standard error. The first
#        two make no run folder. "failed" writes no run.json, so nothing that it
#        leaves is evidence.
# Exit status of check:
#   0  accepted. The output has one line for the examined work, and then one for
#      each criterion.
#   1  refused. The output gives each reason.
#   3  "not run:" the check did not run, so it accepts and refuses nothing. A
#      tool or a write that fails gives this status.
# A usage error exits 2.
#
# docs/architecture/proof-check.md owns the rules.
# shellcheck disable=SC2016
CALLER_EXPORTS=$(builtin export -p; builtin export -f -p)
for caller_function in $(compgen -A function); do unset -f "$caller_function"; done
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
PROGRAM="$SCRIPT_DIR/fm-contract.jq"
# shellcheck source=bin/fm-tenant-lib.sh
. "$SCRIPT_DIR/fm-tenant-lib.sh"
RECORD_NAME=run.json
LOG_NAME=output.log
EXIT_REFUSED=1
EXIT_USAGE=2
EXIT_NOT_RUN=3
EXIT_RUN_STOPPED=125

RECORD_FORM='
def sum: type == "string" and test("^[0-9a-f]{64}\\z");
def commit: . == null or (type == "string" and test("^[0-9a-f]{40}\\z"));
def texts: type == "array" and all(.[]; type == "string");
def inside: (test("\u0000") | not) and (split("/") | length > 0 and all(.[]; . != "" and . != "." and . != ".."));
try ($record | fromjson
  | .schema == "fm-proof-run.v1" and .name == $name
  and all(.contract, .started, .ended, .exit; type == "number")
  and has("head") and (.head | commit)
  and has("head_after") and (.head_after | commit)
  and (.changed | texts)
  and (.command | texts and length > 0)
  and (.files | type == "object" and has($log) and all(keys[]; inside) and all(.[]; sum)))
catch false'

usage() {
  sed -n '2,/^set -u$/{/^# shellcheck /d;/^#/s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
}

finish() {
  DECIDED=1
  exit "$1"
}

usage_error() {
  usage >&2
  finish "$EXIT_USAGE"
}

printable() {
  local escaped LC_ALL=C
  if escaped=$(jq -na --arg text "$1" '$text' 2>/dev/null); then
    printf '%s' "${escaped:1:${#escaped}-2}"
  else
    printf '%s' "${1//[![:print:]]/?}"
  fi
}

stop() {
  printf '%s: %s\n' "$1" "$(printable "$2")" >&2
  finish "$STOP_STATUS"
}

cleanup() {
  [ -z "$WORK" ] || rm -rf -- "$WORK"
  [ -n "$DECIDED" ] || exit "$STOP_STATUS"
}

require_tools() {
  command -v jq >/dev/null 2>&1 || stop 'not run' 'jq: is not installed'
  jq -n . >/dev/null 2>&1 || stop 'not run' 'jq: cannot be run'
  if command -v sha256sum >/dev/null 2>&1; then
    SUM_COMMAND=(sha256sum)
  elif command -v shasum >/dev/null 2>&1; then
    SUM_COMMAND=(shasum -a 256)
  else
    stop 'not run' 'sha256sum or shasum: is not installed'
  fi
}

prepare() {
  case "$ID" in
    ''|.*|*/*) usage_error ;;
  esac
  trap cleanup EXIT
  require_tools
  WORK=$(mktemp -d) || stop 'not run' 'temporary folder: cannot be made'
}

file_sum() {
  local line
  line=$("${SUM_COMMAND[@]}" < "$1" 2>/dev/null) || return 1
  printf '%s' "${line%% *}"
}

load_contract() {
  cat -- "$(fm_tenant_record "$DATA" "$ID" contract.json)" > "$WORK/contract.json" 2>/dev/null \
    && jq -n --slurpfile contract "$WORK/contract.json" -f "$PROGRAM" >/dev/null 2>&1 \
    && [ "$(jq -r '.worker' "$WORK/contract.json")" = "$ID" ]
}

require_run_name() {
  local status=0
  jq -en -L "$SCRIPT_DIR" --arg name "$NAME" 'include "fm-form"; $name | run_name' >/dev/null 2>&1 || status=$?
  case "$status" in
    0) ;;
    1) stop refused "run name: $NAME must have 64 characters at most from letters, digits, dot, hyphen, and underscore" ;;
    *) stop 'not run' 'run name: cannot be examined' ;;
  esac
}

require_clean_copy() {
  local head changed
  { TOP=$(git rev-parse --show-toplevel 2>/dev/null) && head=$(git rev-parse --verify HEAD 2>/dev/null); } \
    || stop refused 'copy: the present folder is not a Git copy with a commit'
  [ "$head" = "$EXAMINED_HEAD" ] \
    || stop refused "copy: is at $head, and the contract examines $EXAMINED_HEAD"
  changed=$(git -C "$TOP" --no-optional-locks status --porcelain --untracked-files=normal --ignore-submodules=none 2>/dev/null) \
    || stop refused 'copy: cannot be examined'
  [ -z "$changed" ] || stop refused 'copy: has a changed file or a new file'
}

make_run_folder() {
  local proofs="$DATA/$ID/proof"
  [ ! -L "$proofs" ] || stop refused 'proof folder: is a link'
  mkdir -p -- "$proofs" 2>/dev/null || stop failed 'proof folder: cannot be made'
  [ ! -e "$proofs/$NAME" ] && [ ! -L "$proofs/$NAME" ] || stop refused "run name: $NAME exists"
  { mkdir -- "$proofs/$NAME" 2>/dev/null && RUN_DIR=$(cd -- "$proofs/$NAME" && pwd -P); } \
    || stop failed 'run folder: cannot be made'
}

examine_copy_after() {
  : > "$WORK/changed"
  HEAD_AFTER=''
  [ -n "$EXAMINED_HEAD" ] || return 0
  { HEAD_AFTER=$(git -C "$TOP" rev-parse --verify HEAD 2>/dev/null) \
    && git -C "$TOP" --no-optional-locks diff --name-only -z --no-renames --ignore-submodules=none \
      "$EXAMINED_HEAD" -- > "$WORK/changed" 2>/dev/null \
    && git -C "$TOP" ls-files -z --others --exclude-standard >> "$WORK/changed" 2>/dev/null; } \
    || stop failed 'copy: cannot be examined after the command'
}

list_sums() {
  local path sum
  [ ! -L "$DATA/$ID/proof" ] && [ ! -L "$RUN_DIR" ] \
    && chmod -R go= "$RUN_DIR" && [ -f "$RUN_DIR/$LOG_NAME" ] && [ ! -L "$RUN_DIR/$LOG_NAME" ] \
    && (cd "$RUN_DIR" && find . -type f ! -path "./$RECORD_NAME" -print0) > "$WORK/found" || return 1
  : > "$WORK/sums" || return 1
  while IFS= read -r -d '' path; do
    sum=$(file_sum "$RUN_DIR/${path#./}") || return 1
    printf '%s\0%s\0' "${path#./}" "$sum" >> "$WORK/sums" || return 1
  done < "$WORK/found"
}

require_utf8_names() {
  local written read_back
  { jq -nj --rawfile sums "$WORK/sums" '$sums' > "$WORK/read-back" \
    && written=$(file_sum "$WORK/sums") && read_back=$(file_sum "$WORK/read-back"); } \
    || stop failed 'run record: cannot be written'
  [ "$written" = "$read_back" ] || stop failed 'a file of the run has a name that is not valid UTF-8'
}

write_record() {
  local started=$1 ended=$2 status=$3 staged
  shift 3
  [ ! -d "$RUN_DIR/$RECORD_NAME" ] && staged=$(mktemp "$RUN_DIR/.record.XXXXXX") || return 1
  jq -n --arg name "$NAME" --slurpfile contract "$WORK/contract.json" \
    --arg head "$EXAMINED_HEAD" --arg head_after "$HEAD_AFTER" \
    --rawfile changed "$WORK/changed" --rawfile sums "$WORK/sums" \
    --argjson started "$started" --argjson ended "$ended" --argjson status "$status" '
    def parts: split("\u0000")[:-1];
    def commit: if . == "" then null else . end;
    {schema: "fm-proof-run.v1", name: $name, contract: $contract[0].version,
     head: ($head | commit), head_after: ($head_after | commit),
     changed: ($changed | parts | unique), command: $ARGS.positional,
     started: $started, ended: $ended, exit: $status,
     files: ($sums | parts | [range(0; length; 2) as $i | {(.[$i]): .[$i + 1]}] | add)}' \
    --args -- "$@" > "$staged" \
    && mv -f -- "$staged" "$RUN_DIR/$RECORD_NAME"
}

record_run() {
  local started ended status command_umask
  load_contract || stop refused 'contract: is absent or not valid'
  EXAMINED_HEAD=$(jq -r '.examines.head // empty' "$WORK/contract.json") \
    || stop 'not run' 'contract: cannot be read'
  [ -z "$EXAMINED_HEAD" ] || require_clean_copy
  command_umask=$(umask)
  umask 077
  make_run_folder
  started=$(date +%s)
  (
    umask "$command_umask" || exit
    set -- "$RUN_DIR" "$@"
    eval "$CALLER_EXPORTS" 2>/dev/null
    builtin export "FM_PROOF_DIR=$1"
    builtin shift
    builtin exec -- "$@"
  ) > "$RUN_DIR/$LOG_NAME" 2>&1
  status=$?
  ended=$(date +%s)
  examine_copy_after
  list_sums || stop failed 'run record: cannot be written'
  require_utf8_names
  write_record "$started" "$ended" "$status" "$@" || stop failed 'run record: cannot be written'
  printf 'recorded: %s, exit %s: %s\n' "$NAME" "$status" "$(printable "$RUN_DIR")"
  finish "$status"
}

say() {
  printf '%s\n' "$1" || stop 'not run' 'the output cannot be written'
}

refuse() {
  printf '%s: refused: %s\n' "$SUBJECT" "$(printable "$1")"
  REFUSED=1
}

check_form() {
  local problems problem status=0
  problems=$(jq -n --slurpfile contract "$WORK/contract.json" --slurpfile message "$WORK/message.json" \
    -f "$PROGRAM" 2>&1) || status=$?
  case "$status" in
    0) return 0 ;;
    1) ;;
    *) stop 'not run' 'message: the form check did not run' ;;
  esac
  while IFS= read -r problem; do
    printf 'refused: %s\n' "$(printable "$problem")"
  done <<< "$problems"
  finish "$EXIT_REFUSED"
}

load_record() {
  local name=$1 record complete recorded version
  record=$(fm_tenant_file "$STATE" "$ID" read "$RUN_DIR/$RECORD_NAME")
  if [ -L "$DATA/$ID/proof" ] || [ -L "$RUN_DIR" ] || [ -L "$RUN_DIR/$RECORD_NAME" ]; then
    refuse "run $name: is a link"
  elif [ ! -d "$RUN_DIR" ]; then
    refuse "run $name: does not exist"
  elif [ ! -f "$record" ]; then
    refuse "run $name: has no $RECORD_NAME"
  else
    { cat -- "$record" > "$WORK/record.json" 2>/dev/null \
      && complete=$(jq -n --arg name "$name" --arg log "$LOG_NAME" --rawfile record "$WORK/record.json" "$RECORD_FORM" 2>/dev/null); } \
      || stop 'not run' "run $name: $RECORD_NAME cannot be examined"
    if [ "$complete" != true ]; then
      refuse "run $name: has no complete $RECORD_NAME"
    else
      { recorded=$(jq '.contract' "$WORK/record.json") && version=$(jq '.version' "$WORK/contract.json"); } \
        || stop 'not run' "run $name: its contract version cannot be examined"
      [ "$recorded" = "$version" ] && return 0
      refuse "run $name: is from contract version $recorded, and the contract has version $version"
    fi
  fi
  return 1
}

is_plain_file() {
  local rest=$1 at=$RUN_DIR
  while [ -n "$rest" ]; do
    at="$at/${rest%%/*}"
    [ ! -L "$at" ] || return 1
    case "$rest" in
      */*) rest=${rest#*/} ;;
      *) rest='' ;;
    esac
  done
  [ -f "$at" ]
}

examine_files() {
  local name=$1 path sum present total examined=0
  { total=$(jq '.files | length' "$WORK/record.json") \
    && jq -j '.files | to_entries[] | "\(.key)\u0000\(.value)\u0000"' "$WORK/record.json" > "$WORK/listed" \
    && : > "$WORK/run-evidence"; } \
    || stop 'not run' "run $name: its files cannot be listed"
  while IFS= read -r -d '' path && IFS= read -r -d '' sum; do
    is_plain_file "$path" || { refuse "run $name: the file $path is absent or is a link"; return 1; }
    present=$(file_sum "$(fm_tenant_file "$STATE" "$ID" read "$RUN_DIR/$path")") || stop 'not run' "run $name: the file $path cannot be read"
    [ "$present" = "$sum" ] || { refuse "run $name: the file $path changed after the run"; return 1; }
    printf '%s\0%s\0%s\0' "$name" "$path" "$sum" >> "$WORK/run-evidence" \
      || stop 'not run' "run $name: its files cannot be listed"
    examined=$((examined + 1))
  done < "$WORK/listed"
  [ "$examined" = "$total" ] || stop 'not run' "run $name: not each file was examined"
  case "$NAMED_RUNS" in
    *" $name "*) ;;
    *)
      NAMED_RUNS="$NAMED_RUNS$name "
      cat "$WORK/run-evidence" >> "$WORK/evidence" || stop 'not run' "run $name: its files cannot be listed"
      ;;
  esac
}

judge_pass() {
  local name=$1 status after
  { status=$(jq '.exit' "$WORK/record.json") && after=$(jq -r '.head_after' "$WORK/record.json"); } \
    || stop 'not run' "run $name: its result cannot be examined"
  [ "$status" = 0 ] || { refuse "run $name: has exit status $status, and a pass needs 0"; return 1; }
  [ "$after" = "$CHECKED_HEAD" ] || { refuse "run $name: ended at $after, not at $CHECKED_HEAD"; return 1; }
}

print_run_line() {
  local state=$1 name=$2 status changed command output=''
  { status=$(jq '.exit' "$WORK/record.json") \
    && changed=$(jq -ac '.changed' "$WORK/record.json") \
    && command=$(jq -ac '.command' "$WORK/record.json"); } \
    || stop 'not run' "run $name: cannot be shown"
  [ -s "$RUN_DIR/$LOG_NAME" ] || output=', no output'
  say "$SUBJECT: $state, run $name, exit $status$output, changed $changed: $command"
}

check_criterion() {
  local state=$2 name=$3
  SUBJECT=$1
  if [ "$state" = not-run ]; then
    say "$SUBJECT: not-run"
    return 0
  fi
  RUN_DIR="$DATA/$ID/proof/$name"
  load_record "$name" && examine_files "$name" || return 0
  [ "$state" != pass ] || judge_pass "$name" || return 0
  print_run_line "$state" "$name"
}

necessary_names() {
  case "$1" in
    front-end) printf 'desktop phone' ;;
    devops) printf 'answer version return' ;;
    design) printf 'sketch flow' ;;
    requirements) printf 'tests links' ;;
  esac
}

check_necessary_files() {
  local work names prefix name path sum sums=' ' found=' '
  SUBJECT=verdict
  { work=$(jq -r '.examines.work' "$WORK/contract.json") && names=$(necessary_names "$work"); } \
    || stop 'not run' 'contract: the kind of work cannot be read'
  while IFS= read -r -d '' name && IFS= read -r -d '' path && IFS= read -r -d '' sum; do
    for prefix in $names; do
      case "${path##*/}" in
        "$prefix"*) ;;
        *) continue ;;
      esac
      [ -s "$DATA/$ID/proof/$name/$path" ] || refuse "the necessary file $name/$path is empty"
      case "$sums" in
        *" $sum "*) refuse "the necessary file $name/$path has the same content as another necessary file" ;;
      esac
      sums="$sums$sum "
      found="$found$prefix "
      break
    done
  done < "$WORK/evidence" || stop 'not run' 'the necessary files cannot be listed'
  for prefix in $names; do
    case "$found" in
      *" $prefix "*) ;;
      *) refuse "no necessary file has a name that starts with $prefix" ;;
    esac
  done
}

check_proof() {
  local message=$1 examines entries criterion state name verdict total judged=0
  load_contract || stop 'not run' 'contract: is absent or not valid'
  message=$(fm_tenant_file "$STATE" "$ID" read "$message")
  cat -- "$message" > "$WORK/message.json" 2>/dev/null || stop 'not run' 'message: cannot be read'
  check_form
  [ "$(jq -r '.type' "$WORK/message.json")" = proof ] || stop 'not run' 'message: is not a proof'
  examines=$(jq -r '.examines // empty | "\(.task) \(.head) \(.work)"' "$WORK/contract.json") \
    || stop 'not run' 'contract: cannot be read'
  if [ -z "$examines" ]; then
    say 'examines: none, so no evidence was checked'
    finish 0
  fi
  say "examines: $examines"
  { CHECKED_HEAD=$(jq -r '.examines.head' "$WORK/contract.json") \
    && total=$(jq '.success | length' "$WORK/contract.json") \
    && entries=$(jq -r --slurpfile contract "$WORK/contract.json" '
    . as $message | $contract[0].success | keys_unsorted[]
    | "\(.) \($message.success[.].state) \($message.success[.].proof // "-")"' "$WORK/message.json"); } \
    || stop 'not run' 'message: its criteria cannot be read'
  REFUSED=''
  NAMED_RUNS=' '
  : > "$WORK/evidence" || stop 'not run' 'the necessary files cannot be listed'
  while read -r criterion state name; do
    check_criterion "$criterion" "$state" "$name"
    judged=$((judged + 1))
  done <<< "$entries"
  [ "$judged" = "$total" ] || stop 'not run' 'message: not each criterion was judged'
  verdict=$(jq -r '.verdict' "$WORK/message.json") || stop 'not run' 'message: its verdict cannot be read'
  [ -n "$REFUSED" ] || [ "$verdict" != pass ] || check_necessary_files
  [ -z "$REFUSED" ] || finish "$EXIT_REFUSED"
  finish 0
}

main() {
  DECIDED=''
  WORK=''
  STOP_STATUS=$EXIT_NOT_RUN
  case "${1:-}" in
    -h|--help)
      usage
      ;;
    run)
      [ "$#" -ge 5 ] && [ "$4" = -- ] || usage_error
      STOP_STATUS=$EXIT_RUN_STOPPED
      ID=$2
      NAME=$3
      shift 4
      prepare
      require_run_name
      record_run "$@"
      ;;
    check)
      [ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage_error
      ID=$2
      prepare
      check_proof "${3:-$DATA/$ID/result.json}"
      ;;
    *) usage_error ;;
  esac
}

main "$@"
