#!/usr/bin/env bash
set -u

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$REPO/tests/fixtures.sh"

unset FM_AGENT_LAUNCH FM_TASK_ID FM_TASK_INBOX FM_ROOT_OVERRIDE FM_DATA_OVERRIDE FM_PROJECTS_OVERRIDE || :

EARLY_STOP="$ROOT/bin/fm-early-stop.sh"
CAPACITY="$ROOT/bin/fm-capacity.sh"

if [ ! -r /proc/vmstat ]; then
  pass "skipped: the early stop needs the Linux /proc"
  exit 0
fi

if ! command -v tmux >/dev/null 2>&1; then
  pass "skipped: the early stop tests need tmux"
  exit 0
fi

fm_git_identity
TMP_ROOT=$(fm_test_tmproot fm-early-stop)
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
AGENT_PIDS=()
PANES=0
export TMUX_TMPDIR
TMUX_TMPDIR=$(mktemp -d /tmp/es-tmux.XXXXXX) || fail "no short folder for the terminal sockets"
unset TMUX TMUX_PANE
tmux new-session -d -s fm 'sleep 900'

stop_agents() {
  local pid
  tmux kill-server 2>/dev/null || true
  for pid in ${AGENT_PIDS[@]+"${AGENT_PIDS[@]}"}; do
    pkill -KILL -P "$pid" 2>/dev/null || true
    kill -KILL "$pid" 2>/dev/null || true
  done
  pkill -KILL -f "$TMP_ROOT/" 2>/dev/null || true
}
trap 'stop_agents; rm -rf -- "$TMUX_TMPDIR"; fm_test_cleanup' EXIT

make_world() {
  W="$TMP_ROOT/$1"
  H="$W/home"
  mkdir -p "$H/state" "$H/data" "$H/config" "$W/proc" "$W/bin"
  cp "$(command -v bash)" "$W/bin/claude"
  # shellcheck disable=SC2016
  printf '%s\n' 'trap "echo TERM >>\"$1\"" TERM' 'shift' '[ "$#" -eq 0 ] || "$@" &' 'while :; do sleep 0.2; done' >"$W/agent.sh"
  printf '%s\n' 'while :; do sleep 0.2; done' >"$W/fm-proof-heavy.sh"
  printf '%s\n' 'early-stop' 'warn-avail-gb 4' 'stop-avail-gb 2' 'heavy fm-proof-heavy' >"$H/config/machine-guard"
  EPOCH=$(($(date +%s) - 30))
  PSWPIN=1000
}

make_lead_home() {
  local root=$1 child=$2
  mkdir -p "$child/state" "$child/data" "$child/config"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$root" >"$child/.fm-secondmate-parent"
  printf -- '- lead1 - test lead (home: %s; scope: tests; projects: none; added 2026-01-01)\n' "$child" >>"$root/data/secondmates.md"
}

process_running() {
  local line=''
  { IFS= read -r line <"/proc/$1/stat"; } 2>/dev/null || return 1
  line=${line##*) }
  [ "${line%% *}" != Z ]
}

wait_until() {
  local tries=100
  while ! "$@"; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || return 1
    sleep 0.1
  done
}

comm_is() {
  [ "$(cat "/proc/$1/comm" 2>/dev/null)" = "$2" ]
}

child_of() {
  pgrep -P "$1" -f "$2" | head -1
}

has_child() {
  [ -n "$(child_of "$1" "$2")" ]
}

gen_for() {
  printf 's%s.%s.1' "$((1700000000 + ${1//[^0-9]/}))" "$1"
}

start_of() {
  local line=''
  local -a fields
  { IFS= read -r line <"/proc/$1/stat"; } 2>/dev/null || return 1
  read -r -a fields <<<"${line##*) }"
  printf '%s' "${fields[19]}"
}

write_record() {
  local home=$1 id=$2 kind=$3 gen=$4
  fm_write_meta "$home/state/$id.meta" "kind=$kind" "spawn_gen=$gen" "worktree=$W/wt" "window=fm:$PANE_NAME"
}

open_pane() {
  PANES=$((PANES + 1))
  PANE_NAME="w$PANES"
  PANE_PID=$(tmux new-window -d -t fm: -n "$PANE_NAME" -c "${PANE_CWD:-$W}" -P -F '#{pane_pid}' -- "$@") ||
    fail "the terminal did not open"
}

launch_agent() {
  local home=$1 id=$2 marker=$3
  shift 3
  # shellcheck disable=SC2016
  open_pane bash -c '"$@"; exec sleep 900' terminal \
    env ${marker:+FM_AGENT_LAUNCH="$marker"} FM_TASK_ID="$id" FM_TASK_INBOX="$home/state/$id.inbox" \
    "$W/bin/claude" "$W/agent.sh" "$W/$id.signals" "$@"
  wait_until has_child "$PANE_PID" . || fail "the fake agent did not start"
  AGENT=$(child_of "$PANE_PID" .)
  AGENT_PIDS+=("$AGENT")
  wait_until comm_is "$AGENT" claude || fail "the fake agent did not start"
  sleep 0.1
}

start_agent() {
  local home=$1 id=$2 kind=$3
  shift 3
  launch_agent "$home" "$id" "$(gen_for "$id")" "$@"
  write_record "$home" "$id" "$kind" "$(gen_for "$id")"
}

early_stop() {
  FM_HOME="$H" FM_STATE_OVERRIDE="$H/state" FM_CONFIG_OVERRIDE="$H/config" \
    FM_PROC_ROOT_OVERRIDE="$W/proc" "$EARLY_STOP" "$@"
}

write_measurement() {
  local avail=$1 epoch=$2
  printf 'epoch=%s mem_avail_mb=%s load1=0.10 cores=1 disk_free_mb=99999\n' "$epoch" "$avail" >"$H/state/.machine-sample"
}

next_measurement() {
  local avail=$1 swapped=${2:-0}
  EPOCH=$((EPOCH + 1))
  PSWPIN=$((PSWPIN + swapped))
  write_measurement "$avail" "$EPOCH"
  printf 'pswpin %s\n' "$PSWPIN" >"$W/proc/vmstat"
}

measure() {
  next_measurement "$@"
  early_stop step 2>"$W/stderr" || fail "step failed: $(cat "$W/stderr")"
}

process_state() {
  local line=''
  { IFS= read -r line <"/proc/$1/stat"; } 2>/dev/null || return 1
  line=${line##*) }
  printf '%s' "${line%% *}"
}

frozen() {
  [ "$(process_state "$1")" = T ]
}

kill_tree() {
  local kid
  kill -STOP "$1" 2>/dev/null || return 0
  for kid in $(pgrep -P "$1"); do
    kill_tree "$kid"
  done
  kill -KILL "$1" 2>/dev/null || true
}

interrupt_stop() {
  local worker=$1 delay=${2:-0} step tries=2000
  measure_times 2 1000
  next_measurement 1000
  early_stop step 2>"$W/stderr" &
  step=$!
  while ! frozen "$worker"; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || fail "the stop did not freeze the worker"
    sleep 0.005
  done
  sleep "$delay"
  kill_tree "$step"
  wait "$step" 2>/dev/null || true
  frozen "$worker" || fail "the stop was not interrupted before the kill of the worker"
}

measure_times() {
  local count=$1
  shift
  while [ "$count" -gt 0 ]; do
    measure "$@"
    count=$((count - 1))
  done
}

wake_count() {
  cat "$H/state/.wake-queue" 2>/dev/null | grep -c -- "$1" || true
}

test_without_the_line_nothing_happens() {
  make_world optout
  printf '%s\n' 'warn-avail-gb 4' >"$H/config/machine-guard"
  start_agent "$H" fix-a1 ship
  measure_times 5 100
  process_running "$AGENT" || fail "a worker stopped without the early-stop line"
  assert_absent "$H/state/.early-stop" "no state file without the line"
  assert_absent "$H/state/.wake-queue" "no record without the line"
  pass "without an early-stop line nothing changes"
}

test_short_measurements_stop_nothing() {
  make_world short
  start_agent "$H" fix-a1 ship
  measure_times 2 1000
  measure 8000
  measure_times 2 1000
  process_running "$AGENT" || fail "one or two short measurements stopped a worker"
  write_measurement 1000 "$(($(date +%s) - 120))"
  printf 'pswpin 1\n' >"$W/proc/vmstat"
  early_stop step
  measure_times 2 1000
  process_running "$AGENT" || fail "an old measurement must reset the count"
  early_stop lost
  measure_times 2 1000
  process_running "$AGENT" || fail "a lost measurement must reset the count"
  pass "short, old, and lost measurements stop nothing"
}

test_heavy_tests_stop_first_then_one_worker_at_a_time() {
  local first second heavy gone_first
  make_world order
  start_agent "$H" fix-a1 ship
  first=$AGENT
  start_agent "$H" fix-b2 scout bash "$W/fm-proof-heavy.sh"
  second=$AGENT
  wait_until has_child "$second" fm-proof-heavy || fail "the heavy test did not start"
  heavy=$(child_of "$second" fm-proof-heavy)
  measure_times 3 1000
  ! process_running "$heavy" || fail "the heavy test is still running"
  { process_running "$first" && process_running "$second"; } || fail "a worker stopped while the heavy stop was enough"
  assert_equals 1 "$(wake_count 'heavy tests')" "one record for the heavy stop"
  assert_grep "working [key=early-stop]" "$H/state/fix-b2.status" "the owner learns of the stopped test"

  measure_times 2 1000
  process_running "$second" || fail "the next action needs three new measurements"
  measure 1000
  ! process_running "$second" || fail "the newest worker is still running"
  process_running "$first" || fail "the older worker stopped with the newest one"
  assert_absent "$W/fix-b2.signals" "a stopped agent must receive SIGKILL only"
  assert_present "$H/state/fix-b2.early-stop" "the stop has a task record"
  assert_grep "blocked [key=early-stop]" "$H/state/fix-b2.status" "the stop has a status event"
  assert_contains "$(cat "$H/state/.wake-queue")" "stopped worker fix-b2" "the record names the worker"
  assert_contains "$(cat "$H/state/.wake-queue")" "available memory 1000 MB, stop level 2048 MB" "the record has the values"

  measure_times 3 1000
  gone_first=0
  process_running "$first" || gone_first=1
  assert_equals 1 "$gone_first" "the next worker must stop when the condition continues"
  measure_times 6 1000
  assert_equals 1 "$(wake_count 'no identified worker remains')" "one record for an episode without workers"
  measure 8000
  measure_times 3 1000
  assert_equals 2 "$(wake_count 'no identified worker remains')" "a new episode raises a new record"
  pass "heavy tests stop first, then one worker each three measurements, newest first"
}

test_a_worker_without_a_launch_mark_is_named_and_stays() {
  local old marked report
  make_world unmarked
  launch_agent "$H" fix-a1 ''
  old=$AGENT
  write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
  write_record "$H" fix-c3 ship "$(gen_for fix-c3)"
  start_agent "$H" fix-b2 ship
  marked=$AGENT
  measure_times 3 1000
  ! process_running "$marked" || fail "the identified worker did not stop"
  measure_times 6 1000
  process_running "$old" || fail "a worker that cannot be identified stopped"
  report=$(grep -F 'no identified worker remains' "$H/state/.wake-queue")
  assert_contains "$report" 'no launch mark' "the report does not give the cause"
  assert_contains "$report" 'not protected: fix-a1;' "the report does not name the worker"
  assert_absent "$H/state/fix-a1.early-stop" "a worker that cannot be identified has a stop record"
  pass "a worker without a launch mark is named in the report and is not stopped"
}

report_without_a_worker() {
  grep -F 'no identified worker remains' "$H/state/.wake-queue"
}

test_an_agent_by_hand_of_an_ended_worker_is_not_named() {
  make_world unmarked-ended
  open_pane sleep 300
  write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
  launch_agent "$H" fix-a1 ''
  measure_times 3 1000
  assert_not_contains "$(report_without_a_worker)" 'not protected' "an agent outside the recorded terminal is named"
  pass "an agent outside the recorded terminal is not named as a worker"
}

test_the_holder_of_a_session_lock_is_not_named() {
  make_world unmarked-locked
  launch_agent "$H" fix-a1 ''
  write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
  printf '%s\n' "$AGENT" >"$H/state/.lock"
  measure_times 3 1000
  assert_not_contains "$(report_without_a_worker)" 'not protected' "the holder of a session lock is named"
  process_running "$AGENT" || fail "the holder of a session lock stopped"
  pass "the holder of a session lock is not named as a worker"
}

test_a_worker_without_a_launch_mark_on_an_unreadable_terminal_is_told() {
  make_world unmarked-unread
  launch_agent "$H" fix-a1 ''
  write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
  sed -i 's/^window=.*/window=fm:absent/' "$H/state/fix-a1.meta"
  measure_times 3 1000
  assert_equals 1 "$(wake_count 'fix-a1 cannot be identified because its recorded tmux terminal cannot be read')" \
    "the worker is lost without a message"
  assert_not_contains "$(report_without_a_worker)" 'not protected' "a worker on an unknown terminal is named as certain"
  process_running "$AGENT" || fail "a worker that cannot be identified stopped"
  pass "a worker without a launch mark on an unreadable terminal has its own record"
}

test_a_worker_of_a_lead_home_is_named_with_its_home() {
  local lead
  make_world unmarked-lead
  lead="$W/lead"
  make_lead_home "$H" "$lead"
  launch_agent "$lead" fix-a1 ''
  write_record "$lead" fix-a1 ship "$(gen_for fix-a1)"
  launch_agent "$H" fix-b2 ''
  write_record "$H" fix-b2 ship "$(gen_for fix-b2)"
  measure_times 3 1000
  assert_contains "$(report_without_a_worker)" "not protected: fix-b2, fix-a1 (records in $lead/state);" \
    "the report does not name the home of a task of a lead home"
  pass "a worker of a lead home is named with its home"
}

silence_the_terminal_tool_for() {
  mkdir -p "$W/silent"
  printf 'case "$*" in *list-panes*":=%s"*) exec sleep 30 ;; esac\nexec "%s" "$@"\n' "$1" "$(command -v tmux)" >"$W/silent/tmux"
  chmod +x "$W/silent/tmux"
}

test_the_report_never_changes_the_choice_of_the_stopped_worker() {
  local unmarked older newer
  for unmarked in without with; do
    make_world "choice-$unmarked"
    if [ "$unmarked" = with ]; then
      launch_agent "$H" fix-a1 ''
      write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
      silence_the_terminal_tool_for "$PANE_NAME"
    fi
    start_agent "$H" fix-b2 ship
    older=$AGENT
    start_agent "$H" fix-c3 ship
    newer=$AGENT
    PATH="$W/silent:$PATH" measure_times 3 1000
    ! process_running "$newer" || fail "$unmarked an unmarked worker, the newest worker did not stop"
    process_running "$older" || fail "$unmarked an unmarked worker, the older worker stopped with the newest"
    PATH="$W/silent:$PATH" measure_times 3 1000
    ! process_running "$older" || fail "$unmarked an unmarked worker, the next worker did not stop"
    PATH="$W/silent:$PATH" measure_times 3 1000
    assert_equals 1 "$(wake_count 'no identified worker remains')" "$unmarked an unmarked worker, the last report"
  done
  assert_equals 1 "$(wake_count 'fix-a1 cannot be identified because the tmux tool gave no answer')" \
    "the unmarked worker is lost without a message"
  pass "a worker without a launch mark never changes which worker stops"
}

test_swapping_below_the_warning_level_is_a_condition() {
  make_world swap
  start_agent "$H" fix-a1 ship
  measure_times 5 3000 50
  process_running "$AGENT" || fail "a swap-in rate below 100 pages each second stopped a worker"
  measure_times 5 8000 5000
  process_running "$AGENT" || fail "swapping above the warning level stopped a worker"
  measure_times 3 3000 200
  ! process_running "$AGENT" || fail "swapping below the warning level did not stop the worker"
  pass "available memory below the warning level with swap-in is an early stop condition"
}

test_only_the_launched_agent_of_a_worker_is_a_target() {
  local hand stale locked
  make_world identity
  launch_agent "$H" fix-a1 ''
  hand=$AGENT
  launch_agent "$H" fix-a1 gen-old
  stale=$AGENT
  write_record "$H" fix-a1 ship gen-new
  start_agent "$H" fix-b2 ship
  locked=$AGENT
  printf '%s\n' "$locked" >"$H/state/.lock"
  measure_times 9 1000
  process_running "$hand" || fail "an agent started by hand stopped"
  process_running "$stale" || fail "an agent of an earlier launch stopped"
  process_running "$locked" || fail "a process that holds a session lock stopped"
  pass "an agent by hand, an earlier launch, and a lock holder are never stopped"
}

test_a_lead_never_stops_but_its_heavy_test_does() {
  local lead heavy
  make_world lead
  start_agent "$H" lead1 secondmate bash "$W/fm-proof-heavy.sh"
  lead=$AGENT
  wait_until has_child "$lead" fm-proof-heavy || fail "the heavy test did not start"
  heavy=$(child_of "$lead" fm-proof-heavy)
  measure_times 9 1000
  process_running "$lead" || fail "a lead stopped"
  ! process_running "$heavy" || fail "the heavy test of the lead is still running"
  pass "a lead never stops, and its heavy test does"
}

test_similar_task_names_in_two_homes() {
  local older newer child
  make_world twohomes
  child="$W/lead-home"
  make_lead_home "$H" "$child"
  start_agent "$H" fix-a1 ship
  older=$AGENT
  launch_agent "$child" fix-a1 s1700000001.child.1
  newer=$AGENT
  write_record "$child" fix-a1 ship s1700000001.child.1
  measure_times 3 1000
  ! process_running "$newer" || fail "the newest worker of the lead home is still running"
  process_running "$older" || fail "the worker with the same name in the other home stopped"
  assert_present "$child/state/fix-a1.early-stop" "the record is in the home that owns the worker"
  assert_absent "$H/state/fix-a1.early-stop" "the other home gets no record"
  assert_grep "blocked [key=early-stop]" "$child/state/fix-a1.status" "the status event is in the owner home"
  pass "equal task names in two homes stay separate"
}

test_an_unreadable_home_list_stops_nothing() {
  make_world unreadable
  printf -- '- lead1 - gone (home: %s; scope: tests; projects: none; added 2026-01-01)\n' "$W/missing" >"$H/data/secondmates.md"
  start_agent "$H" fix-a1 ship
  measure_times 6 1000
  process_running "$AGENT" || fail "a worker stopped with an unreadable home list"
  assert_equals 1 "$(wake_count 'list of homes cannot be read')" "the reason is reported once"
  pass "an unreadable home list stops nothing"
}

test_a_task_in_a_control_transaction_is_not_stopped() {
  local holder
  make_world control
  start_agent "$H" fix-a1 ship
  sleep 30 &
  holder=$!
  AGENT_PIDS+=("$holder")
  mkdir "$H/state/.control-fix-a1.lock"
  printf '%s\n' "$holder" >"$H/state/.control-fix-a1.lock/pid"
  measure_times 6 1000
  process_running "$AGENT" || fail "a worker stopped during its control transaction"
  assert_equals 1 "$(wake_count 'in a control action')" "the wait has one record"
  pass "a worker in a control transaction is not stopped"
}

test_a_reused_pid_gets_no_signal() {
  local target
  sleep 30 &
  target=$!
  AGENT_PIDS+=("$target")
  bash -c '. "$1" && ! fm_es_signal "$2" 1 KILL' _ "$EARLY_STOP" "$target" \
    || fail "a signal went to a process with another start time"
  process_running "$target" || fail "the process with a reused PID stopped"
  pass "a signal needs the same PID and the same start time"
}

test_without_proc_it_reports_and_stops_nothing() {
  make_world noproc
  start_agent "$H" fix-a1 ship
  write_measurement 1000 "$(date +%s)"
  early_stop step 2>"$W/stderr"
  assert_equals 1 "$(wake_count 'not supported')" "one record"
  process_running "$AGENT" || fail "a worker stopped without /proc"
  pass "without /proc the early stop reports and stops nothing"
}

file_state() {
  local wt=$1 home=$2
  git -C "$wt" rev-parse HEAD
  git -C "$wt" symbolic-ref HEAD
  sha256sum "$(git -C "$wt" rev-parse --absolute-git-dir)/index" | cut -d' ' -f1
  git --no-optional-locks -C "$wt" status --porcelain
  (cd "$wt" && git ls-files --others --exclude-standard -z | xargs -0 -r sha256sum)
  sha256sum "$home/state/fix-a1.meta" | cut -d' ' -f1
}

test_a_stopped_git_command_leaves_the_copy_the_same() {
  local before
  make_world gitstop
  fm_git_worktree "$W/project" "$W/wt" fix-a1
  printf '%s\n' '#!/bin/sh' 'sleep 60' >"$W/project/.git/hooks/pre-commit"
  chmod +x "$W/project/.git/hooks/pre-commit"
  printf 'changed\n' >>"$W/wt/README.md"
  printf 'new\n' >"$W/wt/untracked.txt"
  git -C "$W/wt" add README.md
  launch_agent "$H" fix-a1 "$(gen_for fix-a1)" git -C "$W/wt" commit -a -m interrupted
  write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
  wait_until has_child "$AGENT" commit || fail "git did not start"
  sleep 1
  assert_present "$W/project/.git/worktrees/wt/index.lock" "git holds its lock while the hook runs"
  before=$(file_state "$W/wt" "$H")
  measure_times 3 1000
  ! process_running "$AGENT" || fail "the worker is still running"
  wait_until git_is_gone || fail "git is still running"
  assert_equals "$before" "$(file_state "$W/wt" "$H")" "the copy and the record must stay the same"
  assert_absent "$W/project/.git/worktrees/wt/index.lock" "git removes its lock when it gets SIGTERM"
  pass "a stop during a git commit changes no file and makes no commit"
}

git_is_gone() {
  ! pgrep -f "git -C $W/wt commit -a" >/dev/null
}

prepare_locks() {
  make_world "$1"
  fm_git_worktree "$W/project" "$W/wt" fix-a1
  GITDIR=$(git -C "$W/wt" rev-parse --absolute-git-dir)
  : >"$GITDIR/index.lock"
  : >"$W/project/.git/refs/heads/fix-a1.lock"
}

clear_locks() {
  early_stop clear-locks fix-a1 "$W/wt" 2>&1
}

test_locks_move_only_when_it_is_safe() {
  local out user
  prepare_locks locks
  clear_locks >/dev/null || fail "clear-locks without a record must pass"
  assert_present "$GITDIR/index.lock" "without an early stop record no lock moves"
  printf 'epoch=1\n' >"$H/state/fix-a1.early-stop"
  : >"$W/project/.git/packed-refs.lock"
  out=$(clear_locks) && fail "a shared lock must refuse"
  assert_contains "$out" "shared repository" "the refusal must say why"
  assert_present "$GITDIR/index.lock" "a refusal moves nothing"
  rm "$W/project/.git/packed-refs.lock"
  (cd "$W/wt" && exec sleep 30) &
  user=$!
  AGENT_PIDS+=("$user")
  wait_until comm_is "$user" sleep || fail "the user of the copy did not start"
  out=$(clear_locks) && fail "a process in the copy must refuse"
  assert_contains "$out" "uses the copy" "the refusal must say why"
  kill -KILL "$user"
  wait "$user" 2>/dev/null || true
  clear_locks >/dev/null || fail "clear-locks must pass for a free copy"
  assert_absent "$GITDIR/index.lock" "the index lock moved aside"
  assert_absent "$W/project/.git/refs/heads/fix-a1.lock" "the lock of the checked-out branch moved aside"
  git -C "$W/wt" commit -q --allow-empty -m after || fail "git must work again"
  pass "git locks of this copy move aside only when it is safe"
}

gate() {
  FM_HOME="$H" FM_PROC_ROOT_OVERRIDE="$W/proc" "$CAPACITY" "$1" 2>&1
}

test_the_new_start_gate_needs_the_line() {
  local out rc=0
  make_world gate
  write_measurement 1000 "$(date +%s)"
  out=$(gate --relaunch-gate) || rc=$?
  expect_code 75 "$rc" "below the warning level: $out"
  printf '%s\n' 'warn-avail-gb 4' >"$H/config/machine-guard"
  rc=0
  out=$(gate --relaunch-gate) || rc=$?
  expect_code 0 "$rc" "without the early-stop line: $out"
  printf '%s\n' 'early-stop' 'warn-avail-gb 2' 'stop-avail-gb 3' >"$H/config/machine-guard"
  rc=0
  out=$(gate --machine-gate) || rc=$?
  expect_code 1 "$rc" "a stop level above the warning level: $out"
  assert_contains "$out" "above the warning level" "the refusal must say why"
  pass "a new start is gated only with an early-stop line, and a stop level above the warning level is invalid"
}

heavy_count() {
  pgrep -f "^bash $W/fm-proof-heavy.sh" | wc -l
}

has_heavy_count() {
  [ "$(heavy_count)" -eq "$1" ]
}

test_a_detached_heavy_test_stops() {
  make_world detached
  mkdir "$W/wt"
  # shellcheck disable=SC2016
  start_agent "$H" fix-a1 ship bash -c 'cd "$1/wt" &&
    (setsid nohup bash "$1/fm-proof-heavy.sh" >/dev/null 2>&1 &) &&
    (nohup bash "$1/fm-proof-heavy.sh" same-terminal >/dev/null 2>&1 &)' _ "$W"
  wait_until has_heavy_count 2 || fail "the detached heavy tests did not start"
  measure_times 3 1000
  wait_until has_heavy_count 0 || fail "a detached heavy test is still running"
  process_running "$AGENT" || fail "the worker stopped while the heavy stop was enough"
  pass "a heavy test that left the process tree with nohup or setsid stops"
}

test_a_program_of_the_user_with_the_marks_is_safe() {
  local worker hand heavy server
  make_world inherited
  mkdir "$W/wt"
  # shellcheck disable=SC2016
  start_agent "$H" fix-a1 ship bash -c 'cd "$1/wt" && tmux -L started new-session -d -s user "exec sleep 300" &&
    tmux -L started display-message -p "#{pid}" >"$1/server"' _ "$W"
  worker=$AGENT
  wait_until test -s "$W/server" || fail "the worker did not start its terminal server"
  server=$(cat "$W/server")
  AGENT_PIDS+=("$server")
  launch_agent "$H" fix-a1 "$(gen_for fix-a1)"
  hand=$AGENT
  PANE_CWD="$W/wt" open_pane env FM_AGENT_LAUNCH="$(gen_for fix-a1)" FM_TASK_ID=fix-a1 \
    FM_TASK_INBOX="$H/state/fix-a1.inbox" bash "$W/fm-proof-heavy.sh"
  heavy=$PANE_PID
  measure_times 3 1000
  ! process_running "$worker" || fail "the worker in its recorded terminal did not stop"
  process_running "$hand" || fail "an agent by hand in another terminal stopped"
  process_running "$heavy" || fail "a heavy test of the user stopped"
  process_running "$server" || fail "a terminal server that the worker started stopped"
  assert_equals 1 "$(wake_count 'not in the recorded terminal')" "the agent by hand has one record"
  measure_times 6 1000
  { process_running "$hand" && process_running "$heavy"; } ||
    fail "a program of the user stopped after the worker ended"
  pass "an agent and a heavy test of the user with inherited marks are never stopped"
}

test_an_agent_by_hand_after_the_worker_ended_is_safe() {
  local hand
  make_world ended
  start_agent "$H" fix-a1 ship
  kill -KILL "$AGENT"
  launch_agent "$H" fix-a1 "$(gen_for fix-a1)"
  hand=$AGENT
  measure_times 3 1000
  process_running "$hand" || fail "an agent by hand stopped after the worker ended"
  assert_equals 1 "$(wake_count 'not in the recorded terminal')" "the agent by hand has one record"
  pass "an agent by hand with the marks of an ended worker is never stopped"
}

test_a_detached_test_from_another_terminal_is_left_with_a_record() {
  local own theirs
  make_world foreign
  mkdir "$W/wt"
  # shellcheck disable=SC2016
  start_agent "$H" fix-a1 ship bash -c 'cd "$1/wt" &&
    tmux -L another new-session -d -s user "exec sleep 300" &&
    tmux -L another display-message -p "#{pid}" >"$1/server" &&
    (setsid nohup bash "$1/fm-proof-heavy.sh" of-the-worker >/dev/null 2>&1 &)' _ "$W"
  wait_until test -s "$W/server" || fail "the worker did not start its terminal server"
  AGENT_PIDS+=("$(cat "$W/server")")
  tmux -L another new-window -d -c "$W/wt" "setsid -f bash '$W/fm-proof-heavy.sh' of-the-user; sleep 300" ||
    fail "the user did not start a test"
  wait_until runs_like 'fm-proof-heavy.sh of-the-worker$' || fail "the test of the worker did not start"
  wait_until runs_like 'fm-proof-heavy.sh of-the-user$' || fail "the test of the user did not start"
  own=$(pid_like 'fm-proof-heavy.sh of-the-worker$')
  theirs=$(pid_like "^bash $W/fm-proof-heavy.sh of-the-user$")
  measure_times 3 1000
  ! process_running "$own" || fail "the detached test of the worker is still running"
  process_running "$theirs" || fail "a detached test from another terminal stopped"
  assert_equals 1 "$(wake_count 'comes from another terminal')" "the test that continues has one record"
  measure_times 6 1000
  ! process_running "$AGENT" || fail "the worker did not stop"
  process_running "$theirs" || fail "a detached test from another terminal stopped with the worker"
  pass "a detached test from another terminal continues with one record"
}

has_children() {
  [ "$(pgrep -P "$1" | wc -l)" -ge "$2" ]
}

test_only_the_unclear_task_is_left_out() {
  local pane twins
  make_world unclear
  # shellcheck disable=SC2016
  open_pane env FM_AGENT_LAUNCH="$(gen_for fix-a1)" FM_TASK_ID=fix-a1 FM_TASK_INBOX="$H/state/fix-a1.inbox" \
    bash -c '"$1" "$2" "$3" & "$1" "$2" "$4" & wait' _ "$W/bin/claude" "$W/agent.sh" "$W/one" "$W/two"
  pane=$PANE_PID
  write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
  wait_until has_children "$pane" 2 || fail "the two agents did not start"
  twins=$(pgrep -P "$pane" | tr '\n' ' ')
  start_agent "$H" fix-b2 ship
  measure_times 3 1000
  ! process_running "$AGENT" || fail "an unclear task protected another worker"
  # shellcheck disable=SC2086
  set -- $twins
  { process_running "$1" && process_running "$2"; } || fail "an agent of the unclear task stopped"
  assert_equals 1 "$(wake_count 'more than one agent')" "the unclear task has one record"
  pass "only the unclear task is left out"
}

stragglers() {
  pgrep -f "^$W/straggler " | wc -l
}

has_stragglers() {
  [ "$(stragglers)" -gt 0 ]
}

test_processes_that_start_during_the_stop_stop_too() {
  make_world stragglers
  # shellcheck disable=SC2016
  printf '%s\n' 'trap "" TERM HUP' 'n=0' \
    'while [ "$n" -lt 600 ]; do bash -c '\''exec -a "$0" sleep 300'\'' "$1" & n=$((n + 1)); sleep 0.02; done' \
    'while :; do sleep 0.2; done' >"$W/spawner.sh"
  start_agent "$H" fix-a1 ship bash "$W/spawner.sh" "$W/straggler"
  wait_until has_stragglers || fail "the worker did not start new processes"
  measure_times 3 1000
  ! process_running "$AGENT" || fail "the worker is still running"
  sleep 1
  assert_equals 0 "$(stragglers)" "a process that started during the stop is still running"
  pass "processes that start during the stop stop too"
}

test_a_stop_runs_no_shell_trap_of_the_worker() {
  make_world trap
  # shellcheck disable=SC2016
  printf '%s\n' 'trap "echo written >\"$1\"; exit" TERM HUP INT' ': >"$1.ready"' 'while :; do sleep 0.2; done' >"$W/trap.sh"
  start_agent "$H" fix-a1 ship bash "$W/trap.sh" "$W/by-trap"
  wait_until test -e "$W/by-trap.ready" || fail "the script did not start"
  measure_times 3 1000
  ! process_running "$AGENT" || fail "the worker is still running"
  sleep 0.5
  assert_absent "$W/by-trap" "a trap wrote a file during the stop"
  pass "a stop runs no shell trap of a process of the worker"
}

pid_like() {
  pgrep -f "$1" | head -1
}

runs_like() {
  [ -n "$(pid_like "$1")" ]
}

test_the_children_of_a_nested_session_holder_continue() {
  local holder kept
  make_world nested
  start_agent "$H" fix-a1 ship "$W/bin/claude" "$W/agent.sh" "$W/nested.signals" sleep 300.7
  wait_until runs_like '^sleep 300.7' || fail "the child of the nested session did not start"
  holder=$(pid_like "^$W/bin/claude $W/agent.sh $W/nested.signals")
  kept=$(pid_like '^sleep 300.7')
  [ -n "$holder" ] || fail "the nested session did not start"
  make_lead_home "$H" "$W/lead-home"
  printf '%s\n' "$holder" >"$W/lead-home/state/.lock"
  measure_times 3 1000
  ! process_running "$AGENT" || fail "the worker is still running"
  { process_running "$holder" && process_running "$kept"; } || fail "the nested session or its child stopped"
  pass "a nested session lock holder and its children continue"
}

test_text_in_an_argument_is_not_a_heavy_command() {
  local quoted lines real
  make_world text
  printf '%s\n' 'while :; do sleep 0.2; done' >"$W/wait.sh"
  # shellcheck disable=SC2016
  start_agent "$H" lead1 secondmate bash -c 'bash "$1" "fix (shellcheck) warnings" &
    bash "$1" "$(printf "one\nshellcheck two")" &
    bash -c "exec -a shellcheck sleep 300.5" & wait' _ "$W/wait.sh"
  wait_until runs_like '^shellcheck 300.5' || fail "the heavy command did not start"
  wait_until runs_like "^bash $W/wait.sh fix" || fail "the quoted command did not start"
  wait_until runs_like "^bash $W/wait.sh one" || fail "the two-line command did not start"
  quoted=$(pid_like "^bash $W/wait.sh fix")
  lines=$(pid_like "^bash $W/wait.sh one")
  real=$(pid_like '^shellcheck 300.5')
  measure_times 3 1000
  ! process_running "$real" || fail "a heavy command did not stop"
  { process_running "$quoted" && process_running "$lines"; } || fail "text in an argument counted as a heavy command"
  pass "text in an argument is not a heavy command"
}

test_the_record_stays_until_the_new_agent_works() {
  local gen
  make_world newstart
  printf 'epoch=1\nworker=fix-a1\n' >"$H/state/fix-a1.early-stop"
  PANE_NAME=none
  write_record "$H" fix-a1 ship gen-new
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$H/state" fix-a1) || fail "the busy record did not arm"
  early_stop relaunched fix-a1
  assert_grep "new_start=waits" "$H/state/fix-a1.early-stop" "the record says that the agent waits"
  assert_grep "blocked [key=early-stop]" "$H/state/fix-a1.status" "the status says that the agent waits"
  measure 8000
  assert_present "$H/state/fix-a1.early-stop" "a session without work keeps the record"
  assert_no_grep "resolved [key=early-stop]" "$H/state/fix-a1.status" "a session without work closes nothing"
  "$ROOT/bin/fm-busy-event.sh" apply "$H/state" fix-a1 busy --gen "$gen" --source claude-hook \
    --event user-prompt-submit || fail "the busy event failed"
  measure 8000
  assert_absent "$H/state/fix-a1.early-stop" "work of the new agent closes the record"
  assert_grep "resolved [key=early-stop]" "$H/state/fix-a1.status" "work of the new agent closes the event"
  pass "the record of a stop stays until the new agent works"
}

check_endpoint_backend() {
  local backend=$1 target=$2 template=$3 other
  make_world "endpoint-$backend"
  start_agent "$H" fix-a1 ship
  sed -i '/^window=/d' "$H/state/fix-a1.meta"
  printf 'backend=%s\nwindow=%s\n' "$backend" "$target" >>"$H/state/fix-a1.meta"
  printf '#!/bin/sh\ncat "%s"\n' "$W/endpoint.json" >"$W/bin/$backend"
  chmod +x "$W/bin/$backend"
  open_pane sleep 300
  other=$PANE_PID
  printf '%s\n' "${template/PID/$other}" >"$W/endpoint.json"
  PATH="$W/bin:$PATH" FM_HC_BIN="$W/bin/hc" measure_times 3 1000
  process_running "$AGENT" || fail "$backend: an agent outside the recorded terminal stopped"
  printf '%s\n' "${template/PID/$AGENT}" >"$W/endpoint.json"
  PATH="$W/bin:$PATH" FM_HC_BIN="$W/bin/hc" measure_times 3 1000
  ! process_running "$AGENT" || fail "$backend: the agent in the recorded terminal did not stop"
}

test_a_newer_worker_without_identification_protects_the_older_ones() {
  local older newer heavy
  make_world newer
  start_agent "$H" fix-a1 ship bash "$W/fm-proof-heavy.sh"
  older=$AGENT
  wait_until has_child "$older" fm-proof-heavy || fail "the heavy test did not start"
  heavy=$(child_of "$older" fm-proof-heavy)
  start_agent "$H" fix-b2 ship
  newer=$AGENT
  write_record "$H" old-c3 ship "$(gen_for old-c3)"
  sed -i 's/^window=.*/window=fm:gone/' "$H/state/old-c3.meta" "$H/state/fix-b2.meta"
  measure_times 3 1000
  ! process_running "$heavy" || fail "the heavy test of an identified worker is still running"
  measure_times 3 1000
  { process_running "$older" && process_running "$newer"; } ||
    fail "a worker stopped while a newer worker cannot be identified"
  assert_equals 1 "$(wake_count 'fix-b2 can be the newest worker and cannot be identified because its recorded tmux terminal cannot be read, so no worker is stopped')" \
    "one record with the true reason"
  kill -KILL "$newer"
  sleep 0.5
  measure_times 3 1000
  ! process_running "$older" || fail "a task whose agent is gone blocked the stop"
  pass "a newer worker that cannot be identified protects the older workers"
}

test_a_terminal_tool_without_an_answer_does_not_hold_the_step() {
  local server watchdog started rc=0
  make_world silent
  start_agent "$H" fix-a1 ship
  server=$(tmux display-message -p '#{pid}')
  measure_times 2 1000
  kill -STOP "$server"
  (sleep 30; kill -CONT "$server") &
  watchdog=$!
  started=$SECONDS
  measure 1000
  kill -CONT "$server"
  kill "$watchdog" 2>/dev/null || true
  [ $((SECONDS - started)) -lt 15 ] || fail "a terminal tool without an answer held the step"
  process_running "$AGENT" || fail "a worker stopped without identification"
  assert_equals 1 "$(wake_count 'the tmux tool gave no answer')" "the record names the true cause"
  assert_equals 0 "$(wake_count 'no identified worker remains')" "no wrong record"
  assert_equals 0 "$(wake_count 'not in the recorded terminal')" "no wrong record"

  measure_times 2 1000
  next_measurement 1000
  kill -STOP "$server"
  (sleep 30; kill -CONT "$server") &
  watchdog=$!
  started=$SECONDS
  FM_EARLY_STOP_STEP_SECONDS=1 early_stop step 2>"$W/stderr" || rc=$?
  kill -CONT "$server"
  kill "$watchdog" 2>/dev/null || true
  { [ "$rc" -eq 124 ] && [ $((SECONDS - started)) -lt 10 ]; } || fail "the whole step has no limit: code $rc after $((SECONDS - started)) s"
  pass "a terminal tool without an answer is left with its true cause, and the step has a limit"
}

test_an_interrupted_stop_is_completed_also_with_normal_memory() {
  local worker
  make_world resume
  open_pane bash --norc --noprofile -i
  sleep 0.3
  tmux send-keys -t "fm:$PANE_NAME" "FM_AGENT_LAUNCH=$(gen_for fix-a1) FM_TASK_ID=fix-a1 FM_TASK_INBOX=$H/state/fix-a1.inbox $W/bin/claude $W/agent.sh $W/fix-a1.signals" Enter
  wait_until has_child "$PANE_PID" agent.sh || fail "the fake agent did not start"
  worker=$(child_of "$PANE_PID" agent.sh)
  AGENT_PIDS+=("$worker")
  write_record "$H" fix-a1 ship "$(gen_for fix-a1)"
  sleep 0.2
  interrupt_stop "$worker"
  measure 9000
  ! process_running "$worker" || fail "the frozen worker was not stopped"
  assert_grep "blocked [key=early-stop]" "$H/state/fix-a1.status" "the owner learns of the stop"
  assert_no_grep "resolved [key=early-stop]" "$H/state/fix-a1.status" "no record says that the worker runs"
  assert_grep "stopped=1" "$H/state/fix-a1.early-stop" "the record stays for the new start"
  assert_equals 1 "$(wake_count 'stopped worker fix-a1')" "one record for the stop"
  tmux send-keys -t "fm:$PANE_NAME" "echo ready >$W/shell" Enter
  wait_until test -s "$W/shell" || fail "the shell of the terminal does not answer"
  pass "an interrupted stop is completed also with normal memory"
}

record_frozen() {
  printf '%s\n' epoch=1 worker=fix-a1 "spawn_gen=$(gen_for fix-a1)" 'reason=memory is low' values=old \
    "agent=$AGENT:$(start_of "$AGENT")" "frozen=$1:$(start_of "$1")" >"$H/state/fix-a1.early-stop"
}

assert_the_worker_continues() {
  { process_running "$AGENT" && ! frozen "$AGENT"; } || fail "$1: the worker did not continue"
  assert_absent "$H/state/fix-a1.early-stop" "$1: the record is dropped"
  assert_absent "$H/state/fix-a1.status" "$1: no status says that the worker stopped"
  assert_equals 0 "$(wake_count 'stopped worker fix-a1')" "$1: no record of a stop"
}

test_an_interrupted_stop_with_nothing_suspended_stops_nothing() {
  make_world gap
  start_agent "$H" fix-a1 ship
  record_frozen "$AGENT"
  measure 9000
  assert_the_worker_continues "ended before the signal"

  interrupt_stop "$AGENT"
  # shellcheck disable=SC2046
  kill -CONT "$AGENT" $(pgrep -P "$AGENT")
  measure 9000
  assert_the_worker_continues "continued by a person"
  pass "an interrupted stop with nothing suspended stops nothing"
}

test_an_interrupted_stop_with_one_suspended_process_is_completed() {
  local child
  make_world child
  start_agent "$H" fix-a1 ship bash "$W/fm-proof-heavy.sh"
  wait_until has_child "$AGENT" fm-proof-heavy || fail "the child did not start"
  child=$(child_of "$AGENT" fm-proof-heavy)
  record_frozen "$child"
  kill -STOP "$child"
  measure 9000
  ! process_running "$AGENT" || fail "the stop was not completed"
  ! process_running "$child" || fail "the suspended process is left"
  assert_equals 1 "$(wake_count 'stopped worker fix-a1')" "one record for the stop"
  pass "an interrupted stop with one suspended process is completed"
}

assert_reports() {
  assert_equals "$1" "$(wake_count 'stopped worker fix-a1')" "$3: records in the wake queue"
  assert_equals "$2" "$(grep -c 'blocked \[key=early-stop\]' "$H/state/fix-a1.status")" "$3: status lines"
}

end_the_step_before_stopped() {
  sed -i '/^stopped=/d' "$H/state/fix-a1.early-stop"
  measure 9000
  assert_grep "stopped=1" "$H/state/fix-a1.early-stop" "the report is closed"
}

test_an_interrupted_report_is_not_repeated_and_not_lost() {
  make_world twice
  start_agent "$H" fix-a1 ship
  measure_times 3 1000
  assert_reports 1 1 "the stop"
  end_the_step_before_stopped
  assert_reports 1 1 "ended after the report"
  rm "$H/state/fix-a1.status"
  end_the_step_before_stopped
  assert_reports 1 1 "ended between the two records"
  : >"$H/state/.wake-queue"
  end_the_step_before_stopped
  assert_reports 0 1 "ended after the report, and the record was acknowledged"
  sed -i 's/^epoch=.*/epoch=1/' "$H/state/fix-a1.early-stop"
  end_the_step_before_stopped
  assert_reports 1 2 "another stop of the same task"
  pass "one stop gives one report after an interruption, and no report is lost"
}

test_an_unfinished_record_without_a_frozen_process_is_dropped() {
  make_world drop
  start_agent "$H" fix-a1 ship
  printf '%s\n' epoch=1 worker=fix-a1 "spawn_gen=$(gen_for fix-a1)" 'reason=memory is low' values=old \
    "agent=$AGENT:$(start_of "$AGENT")" >"$H/state/fix-a1.early-stop"
  printf '3 %s 1000\n' "$(($(date +%s) - 7200))" >"$H/state/.early-stop"
  measure 1000
  process_running "$AGENT" || fail "one low measurement stopped a worker"
  assert_absent "$H/state/fix-a1.early-stop" "the record of a stop that froze nothing is gone"
  measure_times 2 1000
  process_running "$AGENT" || fail "the count did not start again"
  measure 1000
  ! process_running "$AGENT" || fail "three low measurements did not stop the worker"
  pass "an unfinished record without a frozen process is dropped, and the count starts again"
}

test_a_worker_that_started_again_is_not_reported_as_stopped() {
  local newer
  make_world again
  start_agent "$H" fix-a1 ship
  interrupt_stop "$AGENT"
  kill -KILL "$AGENT"
  launch_agent "$H" fix-a1 s1700000009.again.1
  newer=$AGENT
  write_record "$H" fix-a1 ship s1700000009.again.1
  early_stop relaunched fix-a1
  measure 9000
  process_running "$newer" || fail "the new agent stopped"
  assert_equals 0 "$(wake_count 'stopped worker fix-a1')" "no record of a stop after a new start"
  pass "a task that started again is not reported as stopped"
}

test_an_interrupted_stop_is_completed_when_memory_is_low() {
  local worker git_pid newer
  make_world complete
  cp "$(command -v bash)" "$W/bin/git"
  printf '%s\n' 'trap "" TERM' 'while :; do sleep 0.2; done' >"$W/slow-git.sh"
  start_agent "$H" fix-a1 ship "$W/bin/git" "$W/slow-git.sh"
  worker=$AGENT
  wait_until has_child "$worker" slow-git || fail "the fake git did not start"
  git_pid=$(child_of "$worker" slow-git)
  interrupt_stop "$worker" 1
  start_agent "$H" fix-b2 ship
  newer=$AGENT
  measure 1000
  ! process_running "$worker" || fail "the interrupted stop was not completed"
  ! process_running "$git_pid" || fail "a process of the interrupted stop is still there"
  process_running "$newer" || fail "a second worker stopped for the same decision"
  assert_grep "blocked [key=early-stop]" "$H/state/fix-a1.status" "the owner learns of the stop"
  assert_present "$H/state/fix-a1.early-stop" "the record stays for the new start"
  assert_equals 1 "$(wake_count 'stopped worker fix-a1')" "one record for the stop"
  pass "the next low measurement completes an interrupted stop"
}

test_a_newer_agent_outside_its_recorded_terminal_protects_the_older_ones() {
  local older newer window
  make_world outside
  start_agent "$H" fix-a1 ship
  older=$AGENT
  start_agent "$H" fix-b2 ship
  newer=$AGENT
  window=$PANE_NAME
  open_pane sleep 300
  sed -i "s/^window=.*/window=fm:$PANE_NAME/" "$H/state/fix-b2.meta"
  measure_times 3 1000
  { process_running "$older" && process_running "$newer"; } ||
    fail "a worker stopped while a newer agent is outside its recorded terminal"
  assert_equals 1 "$(wake_count 'fix-b2 can be the newest worker')" "one record with the reason"
  assert_equals 1 "$(wake_count 'not in the recorded terminal')" "one record with the reason"

  sed -i "s/^window=.*/window=fm:$window/" "$H/state/fix-b2.meta"
  tmux split-window -b -d -t "fm:$window" 'sleep 300'
  measure_times 3 1000
  ! process_running "$newer" || fail "a worker on the second pane of its window was not found"
  process_running "$older" || fail "the older worker stopped"

  make_world older
  start_agent "$H" fix-a1 ship
  older=$AGENT
  open_pane sleep 300
  sed -i "s/^window=.*/window=fm:$PANE_NAME/" "$H/state/fix-a1.meta"
  start_agent "$H" fix-b2 ship
  measure_times 3 1000
  ! process_running "$AGENT" || fail "an older agent outside its terminal protected a newer worker"
  process_running "$older" || fail "an agent outside its recorded terminal stopped"
  pass "a newer agent outside its recorded terminal protects the older workers"
}

test_a_step_that_reaches_its_limit_is_told_once_in_each_period() {
  local server watchdog
  make_world slow
  start_agent "$H" fix-a1 ship
  server=$(tmux display-message -p '#{pid}')
  (sleep 60; kill -CONT "$server") &
  watchdog=$!
  limited_step() {
    next_measurement 1000
    FM_EARLY_STOP_STEP_SECONDS=1 early_stop step 2>"$W/stderr" || true
  }
  measure_times 2 1000
  kill -STOP "$server"
  limited_step
  limited_step
  kill -CONT "$server"
  assert_equals 1 "$(wake_count 'too slow')" "one record for one low memory period"
  measure 9000
  measure_times 2 1000
  kill -STOP "$server"
  limited_step
  kill -CONT "$server"
  kill "$watchdog" 2>/dev/null || true
  assert_equals 2 "$(wake_count 'too slow')" "a later period tells again"
  process_running "$AGENT" || fail "a slow step stopped a worker"
  pass "a step that reaches its limit is told one time in each low memory period"
}

test_the_recorded_terminal_of_hc_and_herdr() {
  command -v jq >/dev/null 2>&1 || { pass "skipped: the hc and herdr endpoints need jq"; return; }
  check_endpoint_backend hc default:t1 '{"foreground":{"pid":PID}}'
  check_endpoint_backend herdr default:w1-p1 '{"result":{"process_info":{"shell_pid":PID}}}'
  pass "the recorded terminal of an hc and a herdr task is read from its backend"
}

launch_on_own_terminal() {
  local id=$1
  # shellcheck disable=SC2016
  open_pane bash -c 'env FM_AGENT_LAUNCH="gen-$3" FM_TASK_ID="$3" FM_TASK_INBOX="$1/state/$3.inbox" \
    python3 -c "import pty, sys; pty.spawn(sys.argv[1:])" "$2/bin/claude" "$2/agent.sh" "$2/$3.signals"; exec sleep 900' terminal "$H" "$W" "$id"
  wait_until pgrep -f "^$W/bin/claude $W/agent.sh" >/dev/null || fail "the agent on its own terminal did not start"
  AGENT=$(pgrep -f "^$W/bin/claude $W/agent.sh" | head -1)
  AGENT_PIDS+=("$AGENT")
  wait_until comm_is "$AGENT" claude || fail "the agent on its own terminal did not start"
}

test_a_limited_worker_on_its_own_terminal_stops() {
  command -v python3 >/dev/null 2>&1 || { pass "skipped: the own terminal needs python3"; return; }
  make_world limited
  launch_on_own_terminal fix-a1
  fm_write_meta "$H/state/fix-a1.meta" kind=ship spawn_gen=gen-fix-a1 "worktree=$W/wt" "window=fm:$PANE_NAME" tenant=personal
  measure_times 3 1000
  ! process_running "$AGENT" || fail "a limited worker on its own terminal did not stop"
  assert_equals 0 "$(wake_count 'not in the recorded terminal')" "the limited worker has no record of a stray agent"
  pass "the early stop stops a limited worker whose agent runs on its own terminal below the recorded terminal"
}

test_an_agent_on_another_terminal_without_a_tenant_stays() {
  command -v python3 >/dev/null 2>&1 || { pass "skipped: the own terminal needs python3"; return; }
  make_world unlimited
  launch_on_own_terminal fix-a1
  fm_write_meta "$H/state/fix-a1.meta" kind=ship spawn_gen=gen-fix-a1 "worktree=$W/wt" "window=fm:$PANE_NAME"
  measure_times 3 1000
  process_running "$AGENT" || fail "an agent on another terminal stopped, but the task has no tenant"
  assert_equals 1 "$(wake_count 'not in the recorded terminal')" "the agent has one record"
  pass "an agent on its own terminal stays when the task has no tenant"
}

test_an_interrupted_stop_of_a_limited_worker_is_completed() {
  local limiter before
  command -v python3 >/dev/null 2>&1 || { pass "skipped: the own terminal needs python3"; return; }
  make_world limited-cut
  fm_git_init_commit "$W/wt"
  echo work >"$W/wt/uncommitted"
  before=$(git -C "$W/wt" rev-parse HEAD; git -C "$W/wt" status --porcelain)
  launch_on_own_terminal fix-a1
  fm_write_meta "$H/state/fix-a1.meta" kind=ship "spawn_gen=gen-fix-a1" "worktree=$W/wt" "window=fm:$PANE_NAME" tenant=personal
  limiter=$(ps -o ppid= -p "$AGENT" | tr -d ' ')
  AGENT_PIDS+=("$limiter")
  interrupt_stop "$AGENT"
  measure 9000
  ! process_running "$AGENT" || fail "the interrupted stop of a limited worker was not completed"
  wait_until no_process "$W/agent.sh" || fail "a process of the limited worker is left: $(pgrep -af "$W/agent.sh")"
  ! process_running "$limiter" || fail "the limit process is left"
  assert_equals "$before" "$(git -C "$W/wt" rev-parse HEAD; git -C "$W/wt" status --porcelain)" "the copy is unchanged"
  assert_grep "stopped=1" "$H/state/fix-a1.early-stop" "the record stays for the new start"
  pass "an interrupted stop of a limited worker is completed, with its limit process and an unchanged copy"
}

no_process() {
  ! pgrep -f "$1" >/dev/null
}

WAIT_CODE='import os, sys, time; os.posix_spawn("/bin/true", ["true"], {}, file_actions=[(os.POSIX_SPAWN_OPEN, 3, sys.argv[1], os.O_RDONLY, 0)]); time.sleep(300)'

in_state() {
  [ "$(process_state "$1")" = "$2" ]
}

waiter_left_its_wait() {
  ! in_state "$WAITER" D
}

test_a_stop_that_waits_is_taken_back_before_the_record_is_dropped() {
  command -v python3 >/dev/null 2>&1 || { pass "skipped: an uninterruptible wait needs python3"; return; }
  make_world pending
  start_agent "$H" fix-a1 ship
  mkfifo "$W/pause"
  python3 -c "$WAIT_CODE" "$W/pause" &
  WAITER=$!
  AGENT_PIDS+=("$WAITER")
  wait_until in_state "$WAITER" D || fail "no process in an uninterruptible wait"
  record_frozen "$WAITER"
  kill -STOP "$WAITER"
  measure 9000
  assert_absent "$H/state/fix-a1.early-stop" "the record of a stop that suspended nothing is gone"
  : <>"$W/pause"
  wait_until waiter_left_its_wait || fail "the wait did not end"
  sleep 0.3
  in_state "$WAITER" S || fail "a process is suspended without a record: $(process_state "$WAITER")"
  kill -KILL "$WAITER"
  pass "a stop that waits is taken back before the record is dropped"
}

test_a_stop_of_a_person_that_still_waits_is_not_recorded_as_a_stop_of_the_machine() {
  local waiter
  command -v python3 >/dev/null 2>&1 || { pass "skipped: an uninterruptible wait needs python3"; return; }
  make_world person-pending
  mkfifo "$W/pause"
  start_agent "$H" fix-a1 ship python3 -c "$WAIT_CODE" "$W/pause"
  wait_until has_child "$AGENT" posix_spawn || fail "the child did not start"
  wait_until has_child "$(child_of "$AGENT" posix_spawn)" posix_spawn || fail "the child did not start"
  waiter=$(child_of "$(child_of "$AGENT" posix_spawn)" posix_spawn)
  wait_until in_state "$waiter" D || fail "no process in an uninterruptible wait"
  kill -STOP "$waiter"
  measure_times 3 1000
  ! process_running "$AGENT" || fail "the worker did not stop"
  assert_grep "frozen=$AGENT:" "$H/state/fix-a1.early-stop" "the record names the agent that the stop froze"
  assert_no_grep "frozen=$waiter:" "$H/state/fix-a1.early-stop" "a stop of a person is not a stop of the machine"
  pass "a stop of a person that still waits is not recorded as a stop of the machine"
}

test_a_stop_whose_agent_ends_before_its_kill_is_still_reported() {
  make_world vanished
  cp "$(command -v bash)" "$W/bin/git"
  cat >"$W/slow-git.sh" <<'SH'
trap 'kill -KILL "$(cat "$1")"; sleep 0.5; exit' TERM
while :; do sleep 0.2; done
SH
  start_agent "$H" fix-a1 ship "$W/bin/git" "$W/slow-git.sh" "$W/agent.pid"
  printf '%s\n' "$AGENT" >"$W/agent.pid"
  wait_until has_child "$AGENT" slow-git || fail "the fake git did not start"
  measure_times 3 1000
  ! process_running "$AGENT" || fail "the worker did not stop"
  assert_reports 1 1 "the agent ended during the stop"
  assert_grep "stopped=1" "$H/state/fix-a1.early-stop" "the record stays for the new start"
  pass "a stop whose agent ends before its kill is still reported"
}

test_a_reused_process_number_gets_no_signal_when_the_record_is_dropped() {
  local other
  make_world reused-drop
  start_agent "$H" fix-a1 ship
  sleep 300 &
  other=$!
  AGENT_PIDS+=("$other")
  record_frozen "$other"
  sed -i "s/^frozen=.*/frozen=$other:1/" "$H/state/fix-a1.early-stop"
  kill -STOP "$other"
  wait_until frozen "$other" || fail "the other process is not suspended"
  measure 9000
  assert_absent "$H/state/fix-a1.early-stop" "the record is dropped"
  frozen "$other" || fail "a process with another start time got a signal"
  kill -KILL "$other"
  pass "a reused process number gets no signal when the record is dropped"
}

test_a_worker_that_a_person_suspended_before_the_stop_stays_suspended() {
  make_world person-held
  start_agent "$H" fix-a1 ship
  kill -STOP "$AGENT"
  printf '%s\n' epoch=1 worker=fix-a1 "spawn_gen=$(gen_for fix-a1)" 'reason=memory is low' values=old \
    "agent=$AGENT:$(start_of "$AGENT")" >"$H/state/fix-a1.early-stop"
  measure 9000
  assert_absent "$H/state/fix-a1.early-stop" "the record of a stop that froze nothing is gone"
  frozen "$AGENT" || fail "a worker that a person suspended continued"
  kill -KILL "$AGENT"
  pass "a worker that a person suspended before the stop stays suspended"
}

queue_closed() {
  mkdir -p "$H/state/.wake-queue"
}

queue_open() {
  rmdir "$H/state/.wake-queue"
}

test_the_report_of_a_suspended_worker_is_not_lost() {
  make_world person-queue
  start_agent "$H" fix-a1 ship
  kill -STOP "$AGENT"
  measure_times 2 1000
  queue_closed
  next_measurement 1000
  early_stop step 2>"$W/stderr" || true
  ! process_running "$AGENT" || fail "the suspended worker did not stop"
  measure 9000
  assert_present "$H/state/fix-a1.early-stop" "the record stays while the report is not complete"
  queue_open
  measure 9000
  assert_reports 1 1 "the queue opened again"
  assert_grep "stopped=1" "$H/state/fix-a1.early-stop" "the record stays for the new start"

  make_world person-cut
  start_agent "$H" fix-a1 ship
  kill -STOP "$AGENT"
  measure_times 3 1000
  assert_reports 1 1 "the stop"
  sed -i '/^stopped=/d' "$H/state/fix-a1.early-stop"
  rm "$H/state/fix-a1.status"
  : >"$H/state/.wake-queue"
  measure 9000
  assert_reports 1 1 "ended before the report"
  pass "the report of a worker that a person suspended is not lost"
}

measure_with_closed_queue() {
  local count=$1
  while [ "$count" -gt 0 ]; do
    next_measurement 1000
    early_stop step 2>"$W/stderr" || true
    count=$((count - 1))
  done
}

test_a_report_that_fails_does_not_stop_the_protection() {
  local older newer
  make_world queue-blocks
  start_agent "$H" fix-a1 ship
  older=$AGENT
  start_agent "$H" fix-b2 ship
  newer=$AGENT
  queue_closed
  measure_with_closed_queue 3
  ! process_running "$newer" || fail "the newer worker did not stop"
  process_running "$older" || fail "one decision stopped two workers"
  measure_with_closed_queue 2
  process_running "$older" || fail "the count did not start again after the stop"
  measure_with_closed_queue 4
  ! process_running "$older" || fail "an open report stopped the protection"
  queue_open
  measure_times 2 9000
  assert_equals 1 "$(wake_count 'stopped worker fix-a1')" "one record for the older worker"
  assert_equals 1 "$(wake_count 'stopped worker fix-b2')" "one record for the newer worker"
  assert_equals 1 "$(grep -c 'blocked \[key=early-stop\]' "$H/state/fix-a1.status")" "one status line"
  assert_equals 1 "$(grep -c 'blocked \[key=early-stop\]' "$H/state/fix-b2.status")" "one status line"

  make_world queue-completes
  start_agent "$H" fix-a1 ship
  older=$AGENT
  interrupt_stop "$older"
  start_agent "$H" fix-b2 ship
  newer=$AGENT
  queue_closed
  measure_with_closed_queue 1
  ! process_running "$older" || fail "the interrupted stop was not completed"
  process_running "$newer" || fail "a second worker stopped for the same decision"
  queue_open
  pass "a report that fails does not stop the protection, and one decision stops one worker"
}

test_a_new_start_does_not_lose_an_open_report() {
  local newer
  make_world queue-again
  start_agent "$H" fix-a1 ship
  queue_closed
  measure_with_closed_queue 3
  ! process_running "$AGENT" || fail "the worker did not stop"
  launch_agent "$H" fix-a1 s1700000009.again.1
  newer=$AGENT
  write_record "$H" fix-a1 ship s1700000009.again.1
  early_stop relaunched fix-a1
  touch "$H/state/fix-a1.turn-ended"
  measure 9000
  assert_present "$H/state/fix-a1.early-stop" "the record stays while the report is not complete"
  queue_open
  measure 9000
  process_running "$newer" || fail "the new agent stopped"
  assert_equals 1 "$(wake_count 'stopped worker fix-a1')" "one record for the stop"
  assert_grep "blocked [key=early-stop]" "$H/state/fix-a1.status" "the owner learns of the stop"
  touch "$H/state/fix-a1.turn-ended"
  measure 9000
  assert_equals "resolved" "$(tail -1 "$H/state/fix-a1.status" | cut -d' ' -f1)" "the next work of the new agent closes it"
  assert_absent "$H/state/fix-a1.early-stop" "the record is gone after the report"
  pass "a new start does not lose an open report"
}

fm_test_run \
  test_without_the_line_nothing_happens \
  test_short_measurements_stop_nothing \
  test_heavy_tests_stop_first_then_one_worker_at_a_time \
  test_swapping_below_the_warning_level_is_a_condition \
  test_only_the_launched_agent_of_a_worker_is_a_target \
  test_a_lead_never_stops_but_its_heavy_test_does \
  test_similar_task_names_in_two_homes \
  test_an_unreadable_home_list_stops_nothing \
  test_a_task_in_a_control_transaction_is_not_stopped \
  test_a_reused_pid_gets_no_signal \
  test_without_proc_it_reports_and_stops_nothing \
  test_a_stopped_git_command_leaves_the_copy_the_same \
  test_locks_move_only_when_it_is_safe \
  test_the_new_start_gate_needs_the_line \
  test_a_detached_heavy_test_stops \
  test_a_program_of_the_user_with_the_marks_is_safe \
  test_a_detached_test_from_another_terminal_is_left_with_a_record \
  test_a_worker_without_a_launch_mark_is_named_and_stays \
  test_an_agent_by_hand_of_an_ended_worker_is_not_named \
  test_the_holder_of_a_session_lock_is_not_named \
  test_a_worker_without_a_launch_mark_on_an_unreadable_terminal_is_told \
  test_a_worker_of_a_lead_home_is_named_with_its_home \
  test_the_report_never_changes_the_choice_of_the_stopped_worker \
  test_an_agent_by_hand_after_the_worker_ended_is_safe \
  test_only_the_unclear_task_is_left_out \
  test_processes_that_start_during_the_stop_stop_too \
  test_a_stop_runs_no_shell_trap_of_the_worker \
  test_the_children_of_a_nested_session_holder_continue \
  test_text_in_an_argument_is_not_a_heavy_command \
  test_the_record_stays_until_the_new_agent_works \
  test_the_recorded_terminal_of_hc_and_herdr \
  test_a_newer_worker_without_identification_protects_the_older_ones \
  test_a_terminal_tool_without_an_answer_does_not_hold_the_step \
  test_an_interrupted_stop_is_completed_also_with_normal_memory \
  test_an_unfinished_record_without_a_frozen_process_is_dropped \
  test_an_interrupted_stop_with_nothing_suspended_stops_nothing \
  test_an_interrupted_stop_with_one_suspended_process_is_completed \
  test_an_interrupted_report_is_not_repeated_and_not_lost \
  test_a_worker_that_started_again_is_not_reported_as_stopped \
  test_a_newer_agent_outside_its_recorded_terminal_protects_the_older_ones \
  test_a_step_that_reaches_its_limit_is_told_once_in_each_period \
  test_an_interrupted_stop_is_completed_when_memory_is_low \
  test_a_limited_worker_on_its_own_terminal_stops \
  test_an_agent_on_another_terminal_without_a_tenant_stays \
  test_an_interrupted_stop_of_a_limited_worker_is_completed \
  test_a_stop_that_waits_is_taken_back_before_the_record_is_dropped \
  test_a_stop_of_a_person_that_still_waits_is_not_recorded_as_a_stop_of_the_machine \
  test_a_stop_whose_agent_ends_before_its_kill_is_still_reported \
  test_a_reused_process_number_gets_no_signal_when_the_record_is_dropped \
  test_a_worker_that_a_person_suspended_before_the_stop_stays_suspended \
  test_the_report_of_a_suspended_worker_is_not_lost \
  test_a_report_that_fails_does_not_stop_the_protection \
  test_a_new_start_does_not_lose_an_open_report
