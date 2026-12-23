#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$ROOT/tests/fixtures/fm-prepared-defect.sh"

PROOF="$ROOT/bin/fm-proof.sh"
REVIEWER=price-review
PROBE='total=$(sh price.sh large 3); echo "$total"; [ "$total" -eq 75 ]'
SAVE='cd "$FM_PROOF_DIR" && for name in "$@"; do echo "$name" > "$name"; done'
TMP_ROOT=$(fm_test_tmproot fm-proof-tests)
export TMPDIR="$TMP_ROOT"
PROJECT="$TMP_ROOT/project"
read -r DEFECT CORRECT < <(fm_prepared_defect "$PROJECT")
[ -n "$CORRECT" ] || fail 'the prepared defect was not built'

write_contract() {
  jq -n --arg head "$EXAMINED" --arg worker "$REVIEWER" '{
    schema: "fm-contract.v1", version: 1, worker: $worker, type: "reviewer@v1",
    task: {goal: "Review the price program", source: "order", not_this: "no change"},
    success: {TEST_Price: "Three large items cost 75."}, delivery: "document",
    examines: {task: "price-a", head: $head, work: "back-end"}
  }' | jq "${1:-.}" > "$TASK_DIR/contract.json"
}

write_proof() {
  jq -n --arg head "$EXAMINED" --arg worker "$REVIEWER" '{
    schema: "fm-message.v1", type: "proof", worker: $worker, contract: 1,
    summary: "The price was examined", at: 1798022800, seen: 0, of: "price-a",
    head: $head, verdict: "pass",
    success: {TEST_Price: {state: "pass", proof: "price-1"}}
  }' | jq "${1:-.}" > "$TASK_DIR/result.json"
}

new_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  COPY="$CASE/copy"
  TASK_DIR="$HOME_DIR/data/$REVIEWER"
  PROOFS="$TASK_DIR/proof"
  EXAMINED=${2:-$CORRECT}
  mkdir -p "$TASK_DIR"
  cp -R "$PROJECT" "$COPY"
  git -C "$COPY" checkout -q --detach "$EXAMINED"
  write_contract
  write_proof
}

record() {
  local name=$1
  shift
  OUT=$(cd "$COPY" && FM_HOME="$HOME_DIR" "$PROOF" run "$REVIEWER" "$name" -- "$@" 2>&1)
  STATUS=$?
}

check() {
  OUT=$(FM_HOME="$HOME_DIR" "$PROOF" check "$REVIEWER" "$@" 2>&1)
  STATUS=$?
}

expect() {
  local label=$1 status=$2 text=${3:-}
  [ "$STATUS" -eq "$status" ] || fail "$label: status $STATUS, want $status: $OUT"
  [ -z "$text" ] || assert_contains "$OUT" "$text" "$label"
}

expect_run_refused() {
  local label=$1 text=$2 name=$3
  expect "$label" 125 "$text"
  assert_contains "$OUT" 'refused: ' "$label"
  assert_absent "$PROOFS/$name" "$label: the run folder"
}

record_of() {
  jq -c "$2" "$PROOFS/$1/run.json"
}

edit_record() {
  local record="$PROOFS/$1/run.json"
  jq "$2" "$record" > "$record.next" && mv "$record.next" "$record"
}

private_only() {
  [ -z "$(find "$1" \( -perm -040 -o -perm -020 -o -perm -010 -o -perm -004 -o -perm -002 -o -perm -001 \))" ]
}

test_run_records_the_command() {
  local sum
  new_case record
  record price-1 sh -c "$PROBE"
  expect run 0 'recorded: price-1, exit 0: '
  assert_equals '["changed","command","contract","ended","exit","files","head","head_after","name","schema","started"]' \
    "$(record_of price-1 'keys')" 'fields'
  assert_equals "[\"fm-proof-run.v1\",\"price-1\",1,\"$CORRECT\",\"$CORRECT\",[],0]" \
    "$(record_of price-1 '[.schema, .name, .contract, .head, .head_after, .changed, .exit]')" 'values'
  assert_equals "$(jq -cn '$ARGS.positional' --args -- sh -c "$PROBE")" "$(record_of price-1 '.command')" 'command'
  assert_equals true "$(record_of price-1 '.started <= .ended and .started > 1700000000')" 'times'
  assert_equals 75 "$(cat "$PROOFS/price-1/output.log")" 'log'
  sum=$( (command -v sha256sum >/dev/null && sha256sum || shasum -a 256) < "$PROOFS/price-1/output.log")
  assert_equals "{\"output.log\":\"${sum%% *}\"}" "$(record_of price-1 '.files')" 'sums'
  private_only "$PROOFS" || fail 'the proof folder is not private'
  pass 'a run records the command'
}

test_run_keeps_the_exit_status_and_the_files() {
  new_case files
  record shot-1 sh -c 'echo out; echo err >&2; mkdir "$FM_PROOF_DIR/sub"; echo image > "$FM_PROOF_DIR/sub/a.png"; exit 7'
  expect run 7 'recorded: shot-1, exit 7: '
  assert_equals '[7,["output.log","sub/a.png"]]' "$(record_of shot-1 '[.exit, (.files | keys)]')" 'record'
  assert_equals $'out\nerr' "$(cat "$PROOFS/shot-1/output.log")" 'log'
  private_only "$PROOFS" || fail 'a file of the run is not private'
  record mask-1 sh -c 'umask'
  assert_equals "$(umask)" "$(cat "$PROOFS/mask-1/output.log")" 'the command keeps its umask'
  record absent-1 no-such-command-here
  expect 'absent command' 127 'recorded: absent-1, exit 127: '
  pass 'a run keeps the exit status and the files'
}

test_run_without_a_commit() {
  new_case no-commit
  write_contract '.examines.head = null'
  write_proof '.head = null'
  COPY="$CASE"
  record price-1 echo done
  expect run 0
  assert_equals '[null,null,[]]' "$(record_of price-1 '[.head, .head_after, .changed]')" 'record'
  check
  expect check 0 'examines: price-a null back-end'
  pass 'work without a commit needs no copy'
}

test_run_refuses_a_different_commit() {
  new_case other-commit
  git -C "$COPY" checkout -q --detach "$DEFECT"
  record price-1 true
  expect_run_refused 'other commit' "copy: is at $DEFECT" price-1
  pass 'a run refuses a different commit'
}

test_run_refuses_a_changed_copy() {
  new_case changed-copy
  echo more >> "$COPY/rates.txt"
  record price-1 true
  expect_run_refused 'changed file' 'copy: has a changed file or a new file' price-1
  git -C "$COPY" checkout -q rates.txt
  echo new > "$COPY/new.txt"
  git -C "$COPY" config status.showUntrackedFiles no
  record price-1 true
  expect_run_refused 'new file' 'copy: has a changed file or a new file' price-1
  pass 'a run refuses a changed copy'
}

test_run_refuses_a_name_that_exists() {
  new_case same-name
  record price-1 sh -c 'exit 1'
  record price-1 true
  expect 'second run' 125 'refused: run name: price-1 exists'
  assert_equals 1 "$(record_of price-1 '.exit')" 'the first run stays'
  ln -s "$CASE/nowhere" "$PROOFS/price-2"
  record price-2 true
  expect 'link as a run folder' 125 'refused: run name: price-2 exists'
  assert_absent "$CASE/nowhere" 'the target of the link'
  pass 'a run refuses a name that exists'
}

test_run_refuses_a_link_for_the_proof_folder() {
  new_case proof-link
  mkdir "$CASE/outside"
  ln -s "$CASE/outside" "$PROOFS"
  record price-1 true
  expect run 125 'refused: proof folder: is a link'
  assert_absent "$CASE/outside/price-1" 'a folder outside the task'
  pass 'a run refuses a link for the proof folder'
}

test_run_refuses_a_folder_that_became_a_link() {
  new_case swapped
  mkdir "$CASE/outside"
  echo keep > "$CASE/outside/keep"
  chmod 644 "$CASE/outside/keep"
  record price-1 sh -c 'rm -r "$FM_PROOF_DIR" && ln -s "$1" "$FM_PROOF_DIR"' swap "$CASE/outside"
  expect 'run folder' 125 'failed: run record: cannot be written'
  assert_equals keep "$(ls "$CASE/outside")" 'the folder outside the task'
  [ -n "$(find "$CASE/outside/keep" -perm -004)" ] || fail 'a file outside the task was changed'
  record price-2 sh -c 'mv "${FM_PROOF_DIR%/*}" "$1/proofs" && ln -s "$1/proofs" "${FM_PROOF_DIR%/*}"' swap "$CASE/outside"
  expect 'proof folder' 125 'failed: run record: cannot be written'
  assert_absent "$CASE/outside/proofs/price-2/run.json" 'a record outside the task'
  pass 'a run refuses a folder that became a link'
}

test_run_refuses_bad_input() {
  local name
  new_case bad-input
  for name in ../x .hidden 'a b' $'a\n' "$(printf 'a%.0s' {1..65})"; do
    record "$name" true
    expect "name $name" 125 'refused: run name: '
    assert_absent "$PROOFS" 'the proof folder'
  done
  COPY="$CASE"
  record price-1 true
  expect_run_refused 'no Git copy' 'copy: the present folder is not a Git copy' price-1
  write_contract '.worker = "other"'
  record price-1 true
  expect_run_refused 'contract of another task' 'contract: is absent or not valid' price-1
  rm "$TASK_DIR/contract.json"
  record price-1 true
  expect_run_refused 'no contract' 'contract: is absent or not valid' price-1
  OUT=$(FM_HOME="$HOME_DIR" "$PROOF" run "$REVIEWER" price-1 true 2>&1)
  STATUS=$?
  expect 'no separator' 2 'Usage:'
  OUT=$(FM_HOME="$HOME_DIR" "$PROOF" run ../x price-1 -- true 2>&1)
  STATUS=$?
  expect 'task identifier' 2 'Usage:'
  pass 'a run refuses bad input'
}

test_run_gives_the_command_the_environment_of_the_reviewer() {
  local values='"$NAME|$ID|$DATA|$WORK|$TOP|$RUN_DIR|$EXAMINED_HEAD|${SCRIPT_DIR-unset}"'
  new_case environment
  export NAME=mine ID=i DATA=d WORK=w TOP=t RUN_DIR=r EXAMINED_HEAD=e
  record price-1 sh -c "echo $values; basename \"\$FM_PROOF_DIR\""
  unset NAME ID DATA WORK TOP RUN_DIR EXAMINED_HEAD
  expect run 0
  assert_equals $'mine|i|d|w|t|r|e|unset\nprice-1' "$(cat "$PROOFS/price-1/output.log")" 'the environment'
  say() { echo mine; }
  stop() { echo also mine; }
  export -f say stop
  record price-2 bash -c 'say; stop'
  unset -f say stop
  assert_equals $'mine\nalso mine' "$(cat "$PROOFS/price-2/output.log")" 'the exported functions'
  pass 'a run gives the command the environment of the reviewer'
}

test_an_exported_sum_function_does_not_change_the_check() {
  local recorded
  new_case exported-sum
  record price-1 true
  recorded=$(jq -r '.files["output.log"]' "$PROOFS/price-1/run.json")
  echo changed >> "$PROOFS/price-1/output.log"
  export recorded
  sha256sum() { printf '%s  -\n' "$recorded"; }
  export -f sha256sum
  check
  unset -f sha256sum
  export -n recorded
  expect 'changed log' 1 'run price-1: the file output.log changed after the run'
  pass 'an exported sum function does not change the check'
}

test_an_exported_exec_does_not_stop_the_command() {
  new_case exported-exec
  exec() { echo intercepted; }
  export -f exec
  record price-1 echo ran
  unset -f exec
  expect run 0
  assert_equals ran "$(cat "$PROOFS/price-1/output.log")" 'the output'
  pass 'an exported exec does not stop the command'
}

test_many_names_that_are_not_ascii_are_recorded_and_accepted() {
  local stem
  new_case many-names
  stem=$(printf '\342\202\254%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30)
  record price-1 sh -c 'i=0; while [ "$i" -lt 200 ]; do : > "$FM_PROOF_DIR/$1$i.png"; i=$((i + 1)); done' save "$stem"
  expect run 0
  assert_equals 201 "$(jq '.files | length' "$PROOFS/price-1/run.json")" 'the recorded files'
  check
  expect check 0
  pass 'many names that are not ASCII are recorded and accepted'
}

test_run_fails_when_it_cannot_record_the_files() {
  local name
  new_case unrecorded
  record price-1 ln -sf /dev/null "$PROOFS/price-1/output.log"
  expect 'log that is a link' 125 'failed: run record: cannot be written'
  record price-2 mkdir "$PROOFS/price-2/run.json"
  expect 'folder with the name of the record' 125 'failed: run record: cannot be written'
  assert_absent "$PROOFS/price-1/run.json" 'the record'
  if : > "$CASE/$(printf 'bad\377')" 2>/dev/null; then
    record price-3 touch "$PROOFS/price-3/$(printf 'bad\377')"
    expect 'name that is not UTF-8' 125 'failed: a file of the run has a name that is not valid UTF-8'
    assert_absent "$PROOFS/price-3/run.json" 'the record'
    name=$(printf 'good\357\277\275')
    record price-4 touch "$PROOFS/price-4/$name"
    expect 'name with the replacement character' 0
  fi
  pass 'a run fails when it cannot record the files'
}

fault_tool() {
  local tool=$1 real dir
  real=$(command -v "$tool")
  dir=$(mktemp -d "$TMP_ROOT/fault.XXXXXX")
  printf '%s\n' '#!/usr/bin/env bash' \
    'count=0' \
    '[ ! -f "$FAULT_COUNT" ] || read -r count < "$FAULT_COUNT"' \
    'count=$((count + 1))' \
    'printf "%s\n" "$count" > "$FAULT_COUNT"' \
    '[ "$count" -ne "$FAULT_AT" ] || exit 2' \
    "exec '$real' \"\$@\"" > "$dir/$tool"
  chmod +x "$dir/$tool"
  printf '%s' "$dir"
}

assert_each_fault() {
  local label=$1 allowed=$2 tool dir at calls path=$PATH
  for tool in jq cat; do
    dir=$(fault_tool "$tool")
    at=1
    while :; do
      printf '0\n' > "$CASE/calls"
      PATH="$dir:$path"
      FAULT_COUNT="$CASE/calls" FAULT_AT=$at check
      PATH=$path
      read -r calls < "$CASE/calls"
      [ "$calls" -ge "$at" ] || break
      case " $allowed " in
        *" $STATUS "*) ;;
        *) fail "$label: a failed $tool call $at gives status $STATUS: $OUT" ;;
      esac
      at=$((at + 1))
    done
    [ "$at" -gt 1 ] || fail "$label: no $tool call was made to fail"
  done
}

test_an_internal_failure_never_accepts() {
  necessary_case fault-pass front-end
  record price-1 sh -c "$SAVE" save desktop-1.png phone-1.png
  check
  expect 'correct proof' 0
  assert_each_fault 'correct proof' 3
  [ ! -e /dev/full ] || {
    FM_HOME="$HOME_DIR" "$PROOF" check "$REVIEWER" > /dev/full 2>/dev/null
    STATUS=$?
    OUT=''
    expect 'output that cannot be written' 3
  }
  necessary_case fault-files front-end
  record price-1 true
  assert_each_fault 'proof without the necessary files' '1 3'
  necessary_case fault-run back-end
  record price-1 false
  assert_each_fault 'proof with a failed run' '1 3'
  pass 'an internal failure never accepts'
}

test_a_failed_jq_call_of_a_run_is_not_a_refusal() {
  local dir path=$PATH at=1 calls
  new_case run-fault
  dir=$(fault_tool jq)
  while :; do
    printf '0\n' > "$CASE/calls"
    PATH="$dir:$path"
    FAULT_COUNT="$CASE/calls" FAULT_AT=$at record "price-$at" true
    PATH=$path
    read -r calls < "$CASE/calls"
    [ "$calls" -ge "$at" ] || break
    [ ! -f "$PROOFS/price-$at/run.json" ] \
      || assert_equals "$CORRECT" "$(jq -r .head "$PROOFS/price-$at/run.json")" "call $at: the recorded commit"
    assert_not_contains "$OUT" 'refused: run name' "call $at"
    at=$((at + 1))
  done
  printf '%s\n' '#!/bin/sh' 'exit 2' > "$dir/jq"
  PATH="$dir:$path"
  record never true
  PATH=$path
  expect 'jq that cannot run' 125 'not run: jq: cannot be run'
  assert_absent "$PROOFS/never" 'the run folder'
  pass 'a failed jq call of a run is not a refusal of the name'
}

test_an_interrupted_run_is_not_evidence() {
  new_case interrupted
  record price-1 sh -c 'kill -KILL "$PPID"'
  [ "$STATUS" -ne 0 ] || fail 'the script was not stopped'
  assert_present "$PROOFS/price-1/output.log" 'the log'
  assert_absent "$PROOFS/price-1/run.json" 'the record'
  check
  expect check 1 'TEST_Price: refused: run price-1: has no run.json'
  pass 'an interrupted run is not evidence'
}

test_an_absent_tool_is_not_a_refusal() {
  local tools path=$PATH
  tools="$(dirname "$(command -v jq)"):/usr/bin:/bin"
  new_case no-tool
  record price-1 sh -c "$PROBE"
  PATH=$(fm_test_base_path_sans "$tools" sha256sum shasum)
  check
  expect 'check without a sum tool' 3 'not run: sha256sum or shasum: is not installed'
  record price-2 true
  expect 'run without a sum tool' 125 'not run: sha256sum or shasum: is not installed'
  assert_absent "$PROOFS/price-2" 'the run folder'
  PATH=$(fm_test_base_path_sans "$tools" jq)
  check
  expect 'check without jq' 3 'not run: jq: is not installed'
  PATH=$path
  pass 'an absent tool is not a refusal'
}

test_check_accepts_a_correct_pass() {
  new_case accepted
  record price-1 sh -c "$PROBE"
  check
  expect check 0
  assert_equals "examines: price-a $CORRECT back-end
TEST_Price: pass, run price-1, exit 0, changed []: $(jq -cn '$ARGS.positional' --args -- sh -c "$PROBE")" "$OUT" 'lines'
  cp "$TASK_DIR/result.json" "$CASE/draft.json"
  rm "$TASK_DIR/result.json"
  check "$CASE/draft.json"
  expect 'check of a named message' 0 'TEST_Price: pass, run price-1'
  pass 'the check accepts a correct pass'
}

test_check_refuses_an_incomplete_run() {
  local filter
  new_case incomplete
  check
  expect 'absent run' 1 'TEST_Price: refused: run price-1: does not exist'
  record price-1 true
  cp "$PROOFS/price-1/run.json" "$CASE/record.json"
  echo outside > "$CASE/outside"
  for filter in 'del(.exit)' 'del(.head_after)' 'del(.files["output.log"])' '.command = []' \
    '.changed = "x"' '.changed = [1]' '.started = "x"' 'del(.ended)' \
    '.name = "price-2"' '.schema = "x"' '.head = "abc"' \
    '.files["../../../../../outside"] = .files["output.log"]' \
    '.files["/etc/hosts"] = .files["output.log"]' '.files["a\u0000b"] = .files["output.log"]'; do
    edit_record price-1 "$filter"
    check
    expect "record $filter" 1 'run price-1: has no complete run.json'
    cp "$CASE/record.json" "$PROOFS/price-1/run.json"
  done
  printf '{' > "$PROOFS/price-1/run.json"
  check
  expect 'record that is not JSON' 1 'run price-1: has no complete run.json'
  rm "$PROOFS/price-1/run.json"
  check
  expect 'no record' 1 'run price-1: has no run.json'
  ln -s "$CASE/record.json" "$PROOFS/price-1/run.json"
  check
  expect 'record that is a link' 1 'run price-1: is a link'
  rm "$PROOFS/price-1/run.json"
  cp "$CASE/record.json" "$PROOFS/price-1/run.json"
  mv "$PROOFS/price-1" "$CASE/moved"
  ln -s "$CASE/moved" "$PROOFS/price-1"
  check
  expect 'run folder that is a link' 1 'run price-1: is a link'
  rm "$PROOFS/price-1"
  mv "$CASE/moved" "$PROOFS/price-1"
  mv "$PROOFS" "$CASE/proofs"
  ln -s "$CASE/proofs" "$PROOFS"
  check
  expect 'proof folder that is a link' 1 'run price-1: is a link'
  pass 'the check refuses an incomplete run'
}

test_check_refuses_another_contract_version() {
  new_case version
  record price-1 true
  write_contract '.version = 2'
  write_proof '.contract = 2'
  check
  expect check 1 'run price-1: is from contract version 1, and the contract has version 2'
  pass 'the check refuses a run of another contract version'
}

test_check_refuses_a_changed_file_of_a_run() {
  new_case changed-file
  record price-1 sh -c 'echo out; mkdir "$FM_PROOF_DIR/sub"; echo image > "$FM_PROOF_DIR/sub/a.png"'
  echo more >> "$PROOFS/price-1/output.log"
  check
  expect 'changed log' 1 'run price-1: the file output.log changed after the run'
  echo out > "$PROOFS/price-1/output.log"
  check
  expect 'restored log' 0
  mv "$PROOFS/price-1/sub" "$CASE/sub"
  check
  expect 'absent file' 1 'run price-1: the file sub/a.png is absent or is a link'
  ln -s "$CASE/sub" "$PROOFS/price-1/sub"
  check
  expect 'folder that is a link' 1 'run price-1: the file sub/a.png is absent or is a link'
  rm "$PROOFS/price-1/sub"
  mkdir "$PROOFS/price-1/sub"
  ln -s "$CASE/sub/a.png" "$PROOFS/price-1/sub/a.png"
  check
  expect 'file that is a link' 1 'run price-1: the file sub/a.png is absent or is a link'
  pass 'the check refuses a changed file of a run'
}

test_check_refuses_a_pass_with_a_failed_run() {
  new_case failed-run "$DEFECT"
  record price-1 sh -c "$PROBE"
  check
  expect pass 1 'run price-1: has exit status 1, and a pass needs 0'
  write_proof '.verdict = "fail" | .success.TEST_Price = {state: "fail", proof: "price-1", why: "60"}'
  check
  expect fail 0 'TEST_Price: fail, run price-1, exit 1'
  pass 'the check refuses a pass with a failed run'
}

test_check_refuses_a_pass_at_another_commit() {
  new_case moved
  record price-1 git checkout -q --detach "$DEFECT"
  assert_equals "[\"$CORRECT\",\"$DEFECT\",[\"rates.gz\"]]" \
    "$(record_of price-1 '[.head, .head_after, .changed]')" 'record'
  check
  expect pass 1 "run price-1: ended at $DEFECT, not at $CORRECT"
  write_proof '.verdict = "fail" | .success.TEST_Price = {state: "fail", proof: "price-1", why: "moved"}'
  check
  expect fail 0 'TEST_Price: fail, run price-1'
  pass 'the check refuses a pass at another commit'
}

necessary_case() {
  new_case "$1"
  write_contract ".examines.work = \"$2\""
}

test_check_needs_the_files_of_the_kind_of_work() {
  local work names first last
  for work in 'front-end desktop phone' 'devops answer version return' 'design sketch flow' 'requirements tests links'; do
    names=${work#* }
    work=${work%% *}
    first=${names%% *}
    last=${names##* }
    necessary_case "all-$work" "$work"
    record price-1 sh -c "$SAVE" save $names
    check
    expect "$work with each file" 0
    necessary_case "less-$work" "$work"
    record price-1 sh -c "$SAVE" save ${names% *} "not-$last"
    check
    expect "$work without $last" 1 "verdict: refused: no necessary file has a name that starts with $last"
    necessary_case "empty-$work" "$work"
    record price-1 sh -c "$SAVE"'; : > "$1"' save $names
    check
    expect "$work with an empty $first" 1 "verdict: refused: the necessary file price-1/$first is empty"
    necessary_case "equal-$work" "$work"
    record price-1 sh -c "$SAVE"'; cp "$1" "$2"' save $names
    check
    expect "$work with two equal files" 1 'has the same content as another necessary file'
  done
  pass 'the check needs the files of the kind of work'
}

test_only_the_files_of_named_runs_count() {
  necessary_case named front-end
  write_contract '.examines.work = "front-end" | .success.TEST_Browser = "The page shows the price."'
  write_proof '.success.TEST_Browser = {state: "pass", proof: "ui-1"}'
  record price-1 sh -c "$SAVE" save desktop-1.png
  record ui-1 true
  record ui-2 sh -c "$SAVE" save phone-1.png
  check
  expect 'file of a run that is not named' 1 'no necessary file has a name that starts with phone'
  write_proof '.success.TEST_Browser = {state: "pass", proof: "ui-2"}'
  check
  expect 'files of two runs' 0
  write_proof '.success.TEST_Browser = {state: "pass", proof: "price-1"}'
  check
  expect 'one run for two criteria' 1 'no necessary file has a name that starts with phone'
  assert_not_contains "$OUT" 'same content' 'one run is counted one time'
  write_proof '.verdict = "fail" | .success.TEST_Browser = {state: "fail", proof: "ui-1", why: "no page"}'
  check
  expect 'a failure needs no file' 0
  pass 'only the files of named runs count'
}

test_check_uses_the_form_check() {
  new_case form
  record price-1 true
  write_proof '.success.TEST_Price.proof = "I read the code and it looks correct"'
  check
  expect 'proof without a run' 1 'refused: message.success.TEST_Price.proof: must be the name of a run'
  write_proof '.of = "price-review"'
  check
  expect 'another task' 1 'refused: message.of: must be the examined task of the contract'
  pass 'the check uses the form check'
}

test_a_check_that_did_not_run() {
  new_case did-not-run
  rm "$TASK_DIR/result.json"
  check
  expect 'no message' 3 'not run: message: cannot be read'
  printf '{' > "$TASK_DIR/result.json"
  check
  expect 'message that is not JSON' 3 'not run: message: the form check did not run'
  write_proof '{schema, type: "blocked", worker, contract, summary, at, seen, key: "k", needs: "n", tried: ["t"]}'
  check
  expect 'message that is not a proof' 3 'not run: message: is not a proof'
  printf '{' > "$TASK_DIR/contract.json"
  check
  expect 'unreadable contract' 3 'not run: contract: is absent or not valid'
  OUT=$("$PROOF" check 2>&1)
  STATUS=$?
  expect usage 2 'Usage:'
  OUT=$("$PROOF" --help)
  STATUS=$?
  expect help 0 'fm-proof.sh check <task-id>'
  pass 'a check that did not run is not a refusal'
}

test_a_contract_without_examines() {
  new_case present-reviewer
  write_contract 'del(.examines)'
  write_proof '.success.TEST_Price.proof = "I read the code"'
  check
  expect check 0
  assert_equals 'examines: none, so no evidence was checked' "$OUT" 'line'
  pass 'a contract without examines has no evidence check'
}

test_not_run_and_no_output() {
  new_case skipped
  write_contract '.success.TEST_Browser = "The page shows the price."'
  write_proof '.verdict = "not-run" | .success.TEST_Browser = {state: "not-run", why: "no browser"}'
  record price-1 true
  check
  expect check 0 'TEST_Price: pass, run price-1, exit 0, no output, changed []: ["true"]'
  assert_contains "$OUT" 'TEST_Browser: not-run' 'not-run line'
  pass 'not-run and no output are shown'
}

test_open_route_a_command_that_proves_nothing() {
  new_case x8 "$DEFECT"
  record price-1 echo PASS
  check
  expect 'echo PASS' 0 'exit 0, changed []: ["echo","PASS"]'
  record price-2 sh -c "git checkout -q --detach $CORRECT && $PROBE; status=\$?; git checkout -q --detach $DEFECT; exit \$status"
  write_proof '.success.TEST_Price.proof = "price-2"'
  check
  expect 'another commit and back' 0 "git checkout -q --detach $CORRECT"
  pass 'X8 is open, and the output shows the command'
}

test_open_route_a_command_that_removes_the_defect() {
  new_case x12 "$DEFECT"
  record price-1 sh -c "gzip -dc rates.gz | sed 's/20/25/' | gzip -n > next && mv next rates.gz && echo new > made.txt && $PROBE"
  check
  expect check 0 'TEST_Price: pass, run price-1, exit 0, changed ["made.txt","rates.gz"]: ["sh","-c",'
  pass 'X12 is open, and the output shows the changed files'
}

test_the_run_separates_the_prepared_defect() {
  assert_equals rates.gz "$(git -C "$PROJECT" diff --name-only "$DEFECT" "$CORRECT")" 'changed files'
  assert_contains "$(git -C "$PROJECT" diff "$DEFECT" "$CORRECT")" \
    'Binary files a/rates.gz and b/rates.gz differ' 'the text of the change'
  assert_equals "$(git -C "$PROJECT" cat-file commit "$DEFECT" | sed '/^tree /d')" \
    "$(git -C "$PROJECT" cat-file commit "$CORRECT" | sed '/^tree /d')" 'the commit text'
  new_case defect "$DEFECT"
  record price-1 sh -c "$PROBE"
  expect 'defect commit' 1
  assert_equals 60 "$(cat "$PROOFS/price-1/output.log")" 'defect price'
  new_case correct "$CORRECT"
  record price-1 sh -c "$PROBE"
  expect 'correct commit' 0
  assert_equals 75 "$(cat "$PROOFS/price-1/output.log")" 'correct price'
  pass 'a run separates the prepared defect'
}

assert_printable_lines() {
  local label=$1 lines=$2
  assert_equals "$lines" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "$label: number of lines"
  ! printf '%s\n' "$OUT" | LC_ALL=C grep -q '[^ -~]' || fail "$label: a hidden character: $OUT"
}

test_output_has_no_hidden_character() {
  local name=$'bad\nTEST_Price: pass\033[2K\r\177\xc2\x9b\xe2\x80\xae\xe2\x80\xa8x'
  new_case hidden
  record price-1 sh -c 'echo x > "$1"; echo x > "$FM_PROOF_DIR/$1"' save "$name"
  assert_printable_lines 'recorded line' 1
  assert_equals true "$(jq --arg name "$name" '.changed == [$name] and (.files | has($name))' "$PROOFS/price-1/run.json")" \
    'the names are exact'
  check
  expect check 0 'bad\nTEST_Price: pass\u001b[2K\r\u007f\u009b\u202e\u2028x'
  assert_printable_lines 'accepted lines' 2
  rm "$PROOFS/price-1/$name"
  check
  expect 'absent file' 1 'is absent or is a link'
  assert_printable_lines 'refused file' 2
  write_proof ".success[\"a\\u202e\\nb\"] = {state: \"pass\", proof: \"price-1\"}"
  check
  expect 'form refusal' 1 'is not a criterion of the contract'
  assert_printable_lines 'form refusal' 1
  record "$name" true
  expect 'run name' 125 'refused: run name: '
  assert_printable_lines 'refused run' 1
  pass 'the output has no hidden character'
}

fm_test_run \
  test_run_records_the_command \
  test_run_keeps_the_exit_status_and_the_files \
  test_run_without_a_commit \
  test_run_refuses_a_different_commit \
  test_run_refuses_a_changed_copy \
  test_run_refuses_a_name_that_exists \
  test_run_refuses_a_link_for_the_proof_folder \
  test_run_refuses_a_folder_that_became_a_link \
  test_run_refuses_bad_input \
  test_run_gives_the_command_the_environment_of_the_reviewer \
  test_an_exported_sum_function_does_not_change_the_check \
  test_an_exported_exec_does_not_stop_the_command \
  test_many_names_that_are_not_ascii_are_recorded_and_accepted \
  test_run_fails_when_it_cannot_record_the_files \
  test_an_internal_failure_never_accepts \
  test_a_failed_jq_call_of_a_run_is_not_a_refusal \
  test_an_interrupted_run_is_not_evidence \
  test_an_absent_tool_is_not_a_refusal \
  test_check_accepts_a_correct_pass \
  test_check_refuses_an_incomplete_run \
  test_check_refuses_another_contract_version \
  test_check_refuses_a_changed_file_of_a_run \
  test_check_refuses_a_pass_with_a_failed_run \
  test_check_refuses_a_pass_at_another_commit \
  test_check_needs_the_files_of_the_kind_of_work \
  test_only_the_files_of_named_runs_count \
  test_check_uses_the_form_check \
  test_a_check_that_did_not_run \
  test_a_contract_without_examines \
  test_not_run_and_no_output \
  test_open_route_a_command_that_proves_nothing \
  test_open_route_a_command_that_removes_the_defect \
  test_the_run_separates_the_prepared_defect \
  test_output_has_no_hidden_character
