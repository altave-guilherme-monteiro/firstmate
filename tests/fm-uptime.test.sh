#!/usr/bin/env bash
# shellcheck source=tests/wake-helpers.sh
set -u

. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

UPTIME="$ROOT/bin/fm-uptime.sh"
WATCH="$ROOT/bin/fm-watch.sh"
DRAIN="$ROOT/bin/fm-wake-drain.sh"

unset FM_HOME FM_STATE_OVERRIDE FM_CONFIG_OVERRIDE FM_DATA_OVERRIDE FM_ROOT_OVERRIDE FM_TASK_ID FM_TASK_INBOX || :
TMP_ROOT=$(fm_test_tmproot fm-uptime)

day_of() {
  date -d "@$1" +%Y-%m-%d 2>/dev/null || date -r "$1" +%Y-%m-%d
}

new_home() {
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state" "$home/config" "$home/data"
  : > "$home/config/uptime"
  printf 'window=x:fm-mate\nkind=secondmate\n' > "$home/state/mate.meta"
  printf 'window=x:fm-task\nkind=ship\n' > "$home/state/task.meta"
  printf '%s\n' "$home"
}

seed_lines() {
  local home=$1 name=$2 now=$3 entry at
  shift 3
  mkdir -p "$home/state/uptime"
  for entry in "$@"; do
    at=$((now - ${entry%%:*}))
    printf '%s\tagent\t%s\t%s\n' "$at" "$name" "${entry#*:}" >> "$home/state/uptime/$(day_of "$at").tsv"
  done
}

uptime() {
  local home=$1
  shift
  FM_HOME="$home" FM_WEDGE_ALARM_EXEC='' "$UPTIME" "$@"
}

state_word() {
  uptime "$1" show | awk -v name="$2" '$1 == name { print $2 }'
}

expect_state() {
  local expected=$1 label=$2 home got
  shift 2
  CASES=$((CASES + 1))
  home=$(new_home "state-$CASES")
  [ "$#" -eq 0 ] || seed_lines "$home" mate "$(date +%s)" "$@"
  got=$(state_word "$home" mate)
  [ "$got" = "$expected" ] || fail "$label: expected $expected, got '$got'"
}

test_state_rule() {
  CASES=0
  expect_state up 'a fresh good signal' 5:up
  expect_state pending 'one minute after the last good signal' 60:up 5:absent
  expect_state down 'two minutes after the last good signal' 121:up 46:absent
  expect_state down 'an unreachable computer' 121:up 31:unreachable
  expect_state down 'a long failure' 400:up 325:absent 250:absent 175:absent 100:absent 25:absent
  expect_state up 'a restart below two minutes' 200:up 125:absent 50:up
  expect_state up 'a long failure that ended' 400:up 325:absent 250:absent 175:absent 100:absent 25:up
  expect_state pending 'the first line after a gap is not a failure' 9000:up 10:unreachable
  expect_state down 'a failure that continues after a gap' 9000:up 130:unreachable 55:unreachable
  expect_state pending 'a sleep during a failure of the network' 9075:up 9000:unreachable 10:unreachable
  expect_state down 'an agent that was absent before and after a gap' 9075:up 9000:absent 10:absent
  expect_state pending 'an agent that never gave a good signal' 80:absent 5:absent
  expect_state down 'an agent that never gave a good signal for two minutes' 130:absent 65:absent 5:absent
  expect_state pending 'the first minute after a planned stop' 300:up 225:planned 60:planned 5:absent
  expect_state down 'two minutes after a planned stop' 300:up 225:planned 130:planned 65:absent 5:absent
  expect_state planned 'a planned stop' 300:up 225:planned 150:planned 75:planned 5:planned
  expect_state unknown 'nobody measured for two minutes' 125:up
  expect_state unknown 'a probe that cannot decide' 200:up 125:unclear 50:unclear
  expect_state unknown 'no line'
  pass "state: one rule gives up, pending, down, planned, and unknown"
}

test_show_lists_registered_agents_only() {
  local home out
  home=$(new_home show)
  seed_lines "$home" mate "$(date +%s)" 200:up 125:absent 50:absent
  seed_lines "$home" retired "$(date +%s)" 5:up
  out=$(uptime "$home" show) || fail "show failed"
  [ "$(printf '%s\n' "$out" | awk '{ print $1 }' | tr '\n' ' ')" = 'orchestrator mate ' ] \
    || fail "show must list the Orchestrator and each registered agent, got: $out"
  assert_contains "$out" '(absent)' "show must give the reason of a failure"
  [ "$(state_word "$home" orchestrator)" = unknown ] || fail "an Orchestrator without a line must be unknown"
  pass "show: the registered agents, and the reason of a failure"
}

test_planned_stop_mark() {
  local home now bad
  home=$(new_home planned)
  now=$(date +%s)
  [ "$(uptime "$home" record mate absent "$now")" = absent ] || fail "a line without a mark must stay absent"
  uptime "$home" planned mate 5 >/dev/null || fail "the mark was refused"
  [ "$(uptime "$home" record mate up "$now")" = up ] || fail "the mark changed a present agent"
  [ "$(uptime "$home" record mate unclear "$now")" = unclear ] || fail "the mark changed an unclear answer"
  [ "$(uptime "$home" record mate absent "$now")" = planned ] || fail "the mark did not change absent"
  [ "$(uptime "$home" record mate unreachable "$now")" = planned ] || fail "the mark did not change unreachable"
  [ "$(uptime "$home" record mate absent "$((now + 310))")" = absent ] || fail "the mark did not end at its time"

  uptime "$home" planned mate 60 >/dev/null || fail "a new mark was refused"
  [ "$(uptime "$home" record mate absent "$((now + 500))")" = planned ] || fail "a stop in the first 10 minutes must be planned"
  [ "$(uptime "$home" record mate absent "$((now + 3000))")" = planned ] || fail "a mark in use must stay until its time"
  uptime "$home" record mate up "$((now + 3060))" >/dev/null
  [ "$(uptime "$home" record mate absent "$((now + 3120))")" = absent ] || fail "an up after a planned line must end the mark"

  uptime "$home" planned mate 60 >/dev/null || fail "a new mark was refused"
  uptime "$home" record mate up "$((now + 60))" >/dev/null
  [ "$(uptime "$home" record mate absent "$((now + 700))")" = absent ] || fail "a mark without a stop in 10 minutes must end"

  uptime "$home" planned mate 5 >/dev/null || fail "a new mark was refused"
  uptime "$home" planned mate off >/dev/null || fail "off was refused"
  [ "$(uptime "$home" record mate absent "$now")" = absent ] || fail "off did not end the mark"
  for bad in 0 10081 x -1 '' 99999999999999999999 1.5; do
    ! uptime "$home" planned mate "$bad" >/dev/null 2>&1 || fail "the time '$bad' was accepted"
  done
  uptime "$home" planned mate 010 >/dev/null || fail "a time with a leading zero was refused"
  ! uptime "$home" planned typo 5 >/dev/null 2>&1 || fail "an agent without a registration was accepted"
  ! uptime "$home" planned task 5 >/dev/null 2>&1 || fail "a worker was accepted"
  ! uptime "$home" planned ../mate 5 >/dev/null 2>&1 || fail "a path was accepted"
  pass "planned: the mark has an end, a limit, and a registered agent"
}

test_without_the_flag_nothing_is_written() {
  local home
  home=$(new_home off)
  rm "$home/config/uptime"
  ! uptime "$home" show >/dev/null 2>&1 || fail "show must refuse without config/uptime"
  ! uptime "$home" planned mate 5 >/dev/null 2>&1 || fail "planned must refuse without config/uptime"
  ! uptime "$home" record mate up "$(date +%s)" >/dev/null 2>&1 || fail "record must refuse without config/uptime"
  assert_absent "$home/state/uptime" "a command wrote without config/uptime"
  pass "off: each command refuses and writes nothing"
}

test_alarm_is_not_marked_when_the_queue_fails() {
  local home
  home=$(new_home queue-fails)
  seed_lines "$home" mate "$(date +%s)" 200:up 125:unreachable 50:unreachable
  mkdir "$home/state/.wake-queue"
  ! uptime "$home" alarm >/dev/null 2>&1 || fail "an alarm that was not queued must fail"
  assert_absent "$home/state/uptime/alarm-mate" "an alarm that was not queued was marked as sent"
  rmdir "$home/state/.wake-queue"
  assert_contains "$(uptime "$home" alarm)" 'check: uptime' "the next pass must send the alarm"
  assert_present "$home/state/uptime/alarm-mate" "the sent alarm was not marked"
  uptime "$home" record mate up "$(date +%s)" >/dev/null
  assert_absent "$home/state/uptime/alarm-mate" "the line up must remove the alarm mark immediately"
  pass "alarm: only a queued alarm is marked"
}

make_watch_home() {
  local dir="$TMP_ROOT/$1" fakebin id
  fakebin=$(fm_fakebin "$dir")
  mkdir -p "$dir/state" "$dir/config" "$dir/data"
  : > "$dir/config/uptime"
  for id in rsm1 rsm2; do
    printf 'window=remote:%s\nkind=secondmate\nharness=claude\nremote_host=lab-host\nremote_backend=herdr\nremote_herdr_session=fm-remote\nremote_target=fm-remote:w1:p1\nhome=/remote/%s-home\n' \
      "$id" "$id" > "$dir/state/$id.meta"
    printf -- '- %s - Remote mate (host: lab-host; root: /remote/root; home: /remote/%s-home; scope: remote work; projects: alpha; added 2026-01-01)\n' \
      "$id" "$id" >> "$dir/data/secondmates.md"
  done
  cp "$ROOT/tests/fixtures/uptime/ssh" "$ROOT/tests/fixtures/uptime/tmux" "$fakebin/"
  chmod +x "$fakebin/ssh" "$fakebin/tmux"
  make_fake_crew_state "$fakebin" >/dev/null
  printf '%s\n' "$dir"
}

start_watch() {
  local dir=$1
  shift
  rm -f "$dir/state/.secondmate-liveness-tick"
  env PATH="$dir/fakebin:$PATH" FM_HOME="$dir" FM_ROOT_OVERRIDE="$ROOT" FM_SSH_BIN="$dir/fakebin/ssh" \
    FM_CREW_STATE_BIN="$dir/fakebin/fm-crew-state.sh" TMUX='' FM_BACKEND=tmux FM_TMUX_CALL_LOG="$dir/tmux.log" \
    FM_SECONDMATE_LIVENESS_SECS=1 FM_POLL=1 FM_SIGNAL_GRACE=0 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
    "$@" "$WATCH" > "$dir/watch.out" 2> "$dir/watch.err" &
  WATCH_PID=$!
}

line_count() {
  cat "$1"/state/uptime/*.tsv 2>/dev/null | wc -l | tr -d ' '
}

run_quiet_watch() {
  local dir=$1 wanted i=0
  wanted=$(($(line_count "$dir") + $2))
  shift 2
  start_watch "$dir" "$@"
  while [ "$(line_count "$dir")" -lt "$wanted" ] && [ "$i" -lt 200 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  sleep 0.5
  kill -TERM "$WATCH_PID" 2>/dev/null || true
  wait_for_exit "$WATCH_PID" 50 >/dev/null || true
  [ "$i" -lt 200 ] || fail "the watcher did not write its lines: $(cat "$dir/watch.err")"
}

acknowledge_wakes() {
  local dir=$1 seq gen
  FM_HOME="$dir" "$DRAIN" > /dev/null 2> "$dir/drain.err" || true
  seq=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\).*$/\1/p' "$dir/drain.err")
  gen=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--recovery-generation \([A-Za-z0-9._-]*\).*$/\1/p' "$dir/drain.err")
  [ -n "$seq" ] && [ -n "$gen" ] || return 0
  FM_HOME="$dir" "$DRAIN" --ack-through "$seq" --recovery-generation "$gen" > /dev/null 2>&1 || true
}

expect_alarm() {
  local dir=$1
  start_watch "$dir" FM_FAKE_REMOTE_RC=255
  wait_for_exit "$WATCH_PID" 200 >/dev/null || fail "the watcher gave no alarm: $(cat "$dir/watch.err")"
  [ "$(grep -c '^check: uptime rsm1 rsm2 cannot be reached from this computer' "$dir/watch.out")" -eq 1 ] \
    || fail "one alarm must name both agents: $(cat "$dir/watch.out" "$dir/watch.err")"
  [ "$(grep -c 'check: uptime' "$dir/state/.wake-queue")" -eq 1 ] \
    || fail "the queue must have one alarm: $(cat "$dir/state/.wake-queue")"
  acknowledge_wakes "$dir"
}

seed_reachable_until() {
  local dir=$1 id now
  now=$(date +%s)
  rm -f "$dir/state/uptime"/*.tsv
  for id in rsm1 rsm2; do
    seed_lines "$dir" "$id" "$now" 150:up 75:unreachable
  done
}

test_watcher_alarms_one_time_for_each_failure() {
  local dir
  dir=$(make_watch_home watch-alarm)
  seed_reachable_until "$dir"
  expect_alarm "$dir"
  [ "$(state_word "$dir" rsm1)" = down ] || fail "an unreachable agent must show as down"

  run_quiet_watch "$dir" 4 FM_FAKE_REMOTE_RC=255
  ! grep -q 'check: uptime' "$dir/watch.out" "$dir/state/.wake-queue" 2>/dev/null \
    || fail "the same failure gave a second alarm"

  run_quiet_watch "$dir" 2 FM_FAKE_REMOTE_REPLY=alive
  [ "$(state_word "$dir" rsm1)" = up ] || fail "an agent that came back must show as up"
  ! grep -q 'check: uptime' "$dir/watch.out" || fail "the recovery gave a wake"

  seed_reachable_until "$dir"
  expect_alarm "$dir"
  pass "watcher: one alarm for all unreachable agents, and a second one only after an up"
}

make_local_watch_home() {
  local dir
  dir=$(make_watch_home "$1")
  rm "$dir/state/rsm1.meta" "$dir/state/rsm2.meta"
  printf 'window=firstmate:fm-lsm\nkind=secondmate\nharness=claude\nbackend=tmux\nhome=%s\n' "$TMP_ROOT/lsm-home" \
    > "$dir/state/lsm.meta"
  printf '%s\n' "$dir"
}

test_watcher_writes_the_success_of_an_automatic_start() {
  local dir
  dir=$(make_local_watch_home watch-restart)
  mkdir -p "$dir/root/bin"
  cp "$ROOT/tests/fixtures/uptime/fm-spawn.sh" "$dir/root/bin/"
  chmod +x "$dir/root/bin/fm-spawn.sh"
  seed_lines "$dir" lsm "$(date +%s)" 100:up
  start_watch "$dir" FM_ROOT_OVERRIDE="$dir/root" FM_FAKE_WINDOW=main
  wait_for_exit "$WATCH_PID" 200 >/dev/null || fail "the automatic start gave no wake: $(cat "$dir/watch.err")"
  assert_grep 'check: secondmate lsm auto-relaunched' "$dir/watch.out" "the automatic start did not succeed"
  [ "$(cat "$dir"/state/uptime/*.tsv | cut -f4 | tr '\n' ' ')" = 'up absent up ' ] \
    || fail "one pass must write absent and then up: $(cat "$dir"/state/uptime/*.tsv)"
  [ "$(state_word "$dir" lsm)" = up ] || fail "an agent that was started again must show as up"
  pass "watcher: a successful automatic start writes up in the same pass"
}

test_watcher_does_not_start_a_planned_stop() {
  local dir
  dir=$(make_local_watch_home watch-planned)
  uptime "$dir" planned lsm 5 >/dev/null || fail "the mark was refused"
  run_quiet_watch "$dir" 3
  [ "$(state_word "$dir" lsm)" = planned ] || fail "the stop must show as planned"
  assert_absent "$dir/tmux.log" "the watcher touched the terminal of a planned stop"
  assert_absent "$dir/state/.secondmate-relaunch-lsm" "the watcher started a planned stop again"

  uptime "$dir" planned lsm off >/dev/null || fail "off was refused"
  start_watch "$dir"
  wait_for_exit "$WATCH_PID" 200 >/dev/null || fail "the end of the mark must give the automatic start back"
  assert_grep 'check: secondmate lsm auto-relaunch' "$dir/watch.out" "the automatic start did not run"
  pass "watcher: a planned stop is not started again until the mark ends"
}

test_watcher_starts_the_daily_note() {
  local dir i=0
  dir=$(make_watch_home watch-note)
  mkdir "$dir/store"
  git -C "$dir/store" init -q
  git -C "$dir/store" config user.name test
  git -C "$dir/store" config user.email test@example.invalid
  printf 'path=%s\nscope=kpi\n' "$dir/store" > "$dir/config/context-store"
  start_watch "$dir" TZ=UTC FM_KPI_NOTE_NOW=1773188100 FM_FAKE_REMOTE_REPLY=alive
  while [ ! -e "$dir/state/uptime/last-note" ] && [ "$i" -lt 200 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  kill -TERM "$WATCH_PID" 2>/dev/null || true
  wait_for_exit "$WATCH_PID" 50 >/dev/null || true
  assert_present "$dir/store/kpi/2026-03-10.md" "the watcher did not start the note of the day before"
  pass "watcher: the first pass after 00:10 writes the note of the day before"
}

test_watcher_without_the_flag_is_unchanged() {
  local dir i=0
  dir=$(make_watch_home watch-off)
  rm "$dir/config/uptime"
  start_watch "$dir" FM_FAKE_REMOTE_RC=255
  while [ "$(grep -c 'rsm2 liveness' "$dir/state/.watch-triage.log" 2>/dev/null)" -lt 2 ] && [ "$i" -lt 200 ]; do
    sleep 0.1
    i=$((i + 1))
  done 2>/dev/null
  kill -TERM "$WATCH_PID" 2>/dev/null || true
  wait_for_exit "$WATCH_PID" 50 >/dev/null || true
  [ "$i" -lt 200 ] || fail "the watcher did not probe two times: $(cat "$dir/watch.err")"
  assert_absent "$dir/state/uptime" "the watcher wrote a signal without config/uptime"
  [ ! -s "$dir/watch.out" ] || fail "the watcher gave a wake without config/uptime: $(cat "$dir/watch.out")"
  pass "watcher: without config/uptime nothing is written"
}

orchestrator_values() {
  cat "$1"/state/uptime/*.tsv 2>/dev/null | awk -F '\t' '$2 == "agent" && $3 == "orchestrator" { printf "%s ", $4 }'
}

expect_orchestrator() {
  local expected=$1 label=$2 home=$3 got
  uptime "$home" measure || fail "$label: the measurement failed"
  got=$(orchestrator_values "$home")
  [ "${got% }" = "$expected" ] || fail "$label: expected '$expected', got '$got'"
}

test_orchestrator_state_comes_from_the_session_lock() {
  local home holder
  home=$(new_home lock-free)
  expect_orchestrator absent 'no session lock' "$home"

  home=$(new_home lock-stale)
  sleep 0 &
  holder=$!
  wait "$holder"
  printf '%s\n' "$holder" > "$home/state/.lock"
  expect_orchestrator absent 'a session process that ended' "$home"

  home=$(new_home lock-other)
  sleep 60 &
  holder=$!
  printf '%s\n' "$holder" > "$home/state/.lock"
  expect_orchestrator absent 'a number that a different program uses' "$home"
  kill "$holder"

  home=$(new_home lock-held)
  ln -s "$(command -v bash)" "$home/claude"
  "$home/claude" -c 'read -r -t 60 < <(sleep 60)' &
  holder=$!
  printf '%s\n' "$holder" > "$home/state/.lock"
  expect_orchestrator up 'a session that runs' "$home"
  kill "$holder"

  home=$(new_home lock-unreadable)
  mkdir "$home/state/.lock"
  expect_orchestrator unclear 'a lock that cannot be read' "$home"
  pass "measure: the session lock gives the signal of the Orchestrator"
}

test_measure_writes_the_machine_line() {
  local home now machine
  home=$(new_home machine)
  now=$(date +%s)
  printf 'epoch=%s mem_avail_mb=4096 load1=0.50 cores=8 disk_free_mb=9000\n' "$now" > "$home/state/.machine-sample"
  uptime "$home" measure || fail "the measurement failed"
  machine=$(awk -F '\t' '$2 == "machine"' "$home"/state/uptime/*.tsv)
  [ "$(cut -f1 <<< "$machine")" = "$now" ] || fail "the machine line must have the time of its measurement: $machine"
  [ -n "$(cut -f3 <<< "$machine")" ] || fail "the machine line has no machine name"
  [ "$(cut -f4 <<< "$machine")" = 'mem_avail_mb=4096 load1=0.50 cores=8 disk_free_mb=9000' ] \
    || fail "the machine line has incorrect values: $machine"

  home=$(new_home machine-old)
  printf 'epoch=%s mem_avail_mb=4096 load1=0.50 cores=8 disk_free_mb=9000\n' "$((now - 90))" > "$home/state/.machine-sample"
  uptime "$home" measure || fail "the measurement failed"
  [ -z "$(awk -F '\t' '$2 == "machine"' "$home"/state/uptime/*.tsv)" ] || fail "an old measurement was written again"
  pass "measure: a new machine measurement gives one line"
}

calls_of() {
  if [ -e "$1/calls" ]; then wc -l < "$1/calls" | tr -d ' '; else echo 0; fi
}

test_orchestrator_alarm_goes_to_the_user_one_time() {
  local home now
  home=$(new_home user-alarm)
  printf 'command:cat >> "%s/calls"\n' "$home" > "$home/config/wedge-alarm"
  now=$(date +%s)
  seed_lines "$home" orchestrator "$now" 90:up 30:absent
  uptime "$home" measure || fail "the measurement failed"
  [ "$(calls_of "$home")" = 0 ] || fail "the alarm came before two minutes"

  rm -r "$home/state/uptime"
  seed_lines "$home" orchestrator "$now" 190:up 130:absent 70:absent
  uptime "$home" measure || fail "the measurement failed"
  uptime "$home" measure || fail "the measurement failed"
  [ "$(calls_of "$home")" = 1 ] || fail "one failure must give one call: $(cat "$home/calls" 2>/dev/null)"
  [ "$(state_word "$home" orchestrator)" = down ] || fail "show does not say down"
  assert_grep 'Orchestrator does not run' "$home/calls" "the alarm does not name the failure"
  assert_grep 'If you closed it' "$home/calls" "the alarm does not name a stop by the user"

  uptime "$home" record orchestrator up "$now" >/dev/null
  assert_absent "$home/state/uptime/alarm-orchestrator" "a good signal must remove the mark of the alarm"

  home=$(new_home user-planned)
  printf 'command:cat >> "%s/calls"\n' "$home" > "$home/config/wedge-alarm"
  uptime "$home" planned orchestrator 60 >/dev/null || fail "the planned stop was refused"
  seed_lines "$home" orchestrator "$now" 190:up 130:planned 70:planned
  uptime "$home" measure || fail "the measurement failed"
  [ "$(calls_of "$home")" = 0 ] || fail "a planned stop gave an alarm"

  home=$(new_home user-bad-channel)
  printf 'command:exit 3\n' > "$home/config/wedge-alarm"
  seed_lines "$home" orchestrator "$now" 190:up 130:absent 70:absent
  uptime "$home" measure || fail "a channel that fails must not stop the measurement"

  home=$(new_home user-title)
  mkdir "$home/fakebin"
  cp "$ROOT/tests/fixtures/uptime/herdr" "$home/fakebin/"
  printf 'herdr\n' > "$home/config/wedge-alarm"
  seed_lines "$home" orchestrator "$now" 190:up 130:absent 70:absent
  FM_FAKE_HERDR_LOG="$home/calls" PATH="$home/fakebin:$PATH" uptime "$home" measure || fail "the measurement failed"
  assert_grep 'firstmate: the Orchestrator does not run' "$home/calls" "the notification has the title of a different alarm"
  pass "measure: a stopped Orchestrator gives one call of the channel of the user"
}

test_state_rule
test_orchestrator_state_comes_from_the_session_lock
test_measure_writes_the_machine_line
test_orchestrator_alarm_goes_to_the_user_one_time
test_show_lists_registered_agents_only
test_planned_stop_mark
test_without_the_flag_nothing_is_written
test_alarm_is_not_marked_when_the_queue_fails
test_watcher_alarms_one_time_for_each_failure
test_watcher_writes_the_success_of_an_automatic_start
test_watcher_does_not_start_a_planned_stop
test_watcher_starts_the_daily_note
test_watcher_without_the_flag_is_unchanged

echo "# all fm-uptime tests passed"
