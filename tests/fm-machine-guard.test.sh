#!/usr/bin/env bash
set -u

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$REPO/tests/fixtures.sh"

unset TASKS_AXI_BACKEND || :

CAPACITY="$ROOT/bin/fm-capacity.sh"
GUARD="$ROOT/bin/fm-resource-guard.sh"
TMP_ROOT=$(fm_test_tmproot fm-machine-guard)
MONITOR_HOMES=()

stop_monitors() {
  local home pid
  for home in ${MONITOR_HOMES[@]+"${MONITOR_HOMES[@]}"}; do
    pid=$(cat "$home/state/.machine-monitor" 2>/dev/null) || continue
    kill "$pid" 2>/dev/null || true
  done
}
trap 'stop_monitors; fm_test_cleanup' EXIT

make_machine() {
  local dir="$TMP_ROOT/$1" fakebin
  fm_test_spawn_home "$dir/home" codex
  mkdir -p "$dir/proc"
  printf '0.10 0.10 0.10 1/1 1\n' > "$dir/proc/loadavg"
  fakebin=$(fm_fakebin "$dir")
  printf '%s\n' '#!/bin/sh' 'echo Linux' > "$fakebin/uname"
  printf '%s\n' '#!/bin/sh' \
    'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"' \
    "echo \"/dev/fake 999999999 1 \$(cat '$dir/disk_kb') 1% /\"" > "$fakebin/df"
  chmod +x "$fakebin"/*
  MONITOR_HOMES+=("$dir/home")
  set_memory_mb "$dir" 16384
  set_disk_mb "$dir" 51200
  printf '%s\n' "$dir"
}

set_memory_mb() {
  printf 'MemTotal: 33554432 kB\nMemAvailable: %s kB\n' "$(($2 * 1024))" > "$1/proc/meminfo"
}

set_disk_mb() {
  printf '%s\n' "$(($2 * 1024))" > "$1/disk_kb"
}

configure() {
  local dir=$1
  shift
  printf '%s\n' "$@" > "$dir/home/config/machine-guard"
}

forget_sample() {
  rm -f "$1/home/state/.machine-sample" "$1/home/state/.machine-monitor"
}

write_sample() {
  printf '%s\n' "$2" > "$1/home/state/.machine-sample"
}

gate() {
  local dir=$1 home=${2:-$1/home}
  PATH="$dir/fakebin:$PATH" FM_HOME="$home" FM_PROC_ROOT_OVERRIDE="$dir/proc" \
    "$CAPACITY" --machine-gate 2>&1
}

assert_gate() {
  local dir=$1 want=$2 label=$3 out rc=0
  shift 3
  forget_sample "$dir"
  out=$(gate "$dir") || rc=$?
  expect_code "$want" "$rc" "$label: $out"
  while [ "$#" -gt 0 ]; do
    assert_contains "$out" "$1" "$label"
    shift
  done
}

test_start_levels_follow_the_machine_mark() {
  local m
  m=$(make_machine levels)
  configure "$m" '# another machine'
  set_memory_mb "$m" 3072
  assert_gate "$m" 0 "another machine with 3 GB"
  set_memory_mb "$m" 1024
  assert_gate "$m" 75 "another machine with 1 GB" "deferred:" "1024 MB of available memory" "warning level of 2048 MB"
  configure "$m" protected 'heavy make'
  set_memory_mb "$m" 3072
  assert_gate "$m" 75 "the protected machine with 3 GB" "3072 MB of available memory" "warning level of 4096 MB"
  set_memory_mb "$m" 5120
  assert_gate "$m" 0 "the protected machine with 5 GB"
  configure "$m" 'warn-avail-gb 6'
  assert_gate "$m" 75 "a configured level above 5 GB" "warning level of 6144 MB"
  pass "the start level is 4 GB on the protected machine, 2 GB elsewhere, and configurable"
}

test_disk_has_a_warning_level() {
  local m
  m=$(make_machine disk)
  configure "$m" '# defaults'
  set_disk_mb "$m" 5120
  assert_gate "$m" 75 "5 GB of free disk" "5120 MB of free disk" "warning level of 10240 MB"
  configure "$m" 'warn-disk-gb 4'
  assert_gate "$m" 0 "a configured disk level under 5 GB"
  pass "free disk under its warning level defers a start"
}

test_lost_measurement_refuses() {
  local m out rc
  m=$(make_machine lost)
  configure "$m" '# defaults'
  rm "$m/proc/meminfo"
  assert_gate "$m" 75 "no measurement" "cannot be read"
  forget_sample "$m"
  write_sample "$m" "epoch=$(($(date +%s) - 120)) mem_avail_mb=16000 load1=0.10 cores=8 disk_free_mb=51200"
  rc=0
  out=$(gate "$m") || rc=$?
  expect_code 75 "$rc" "a stale measurement: $out"
  assert_contains "$out" "s old, over the 60 s limit" "the refusal must give the age and the limit"
  forget_sample "$m"
  write_sample "$m" 'not a measurement'
  rc=0
  out=$(gate "$m") || rc=$?
  expect_code 75 "$rc" "an unreadable measurement: $out"
  assert_contains "$out" "cannot be read" "an unreadable record must be named"
  pass "a missing, stale, or unreadable measurement defers a start"
}

test_settings_are_opt_in_and_validated() {
  local m bad
  m=$(make_machine settings)
  set_memory_mb "$m" 100
  assert_gate "$m" 0 "a machine without config/machine-guard"
  assert_absent "$m/home/state/.machine-sample" "no setting, no monitor"
  for bad in 'unknown-key 1' 'warn-avail-gb lots' 'protected yes' 'heavy ['; do
    configure "$m" "$bad"
    assert_gate "$m" 1 "the invalid line '$bad'" "machine-guard"
  done
  pass "without the file nothing changes, and an invalid file refuses"
}

test_a_lead_home_reads_the_setting_of_its_machine() {
  local m lead out rc=0
  m=$(make_machine lead)
  lead="$m/lead"
  fm_test_spawn_home "$lead" codex
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$m/home" > "$lead/.fm-secondmate-parent"
  configure "$m" 'warn-avail-gb 6'
  set_memory_mb "$m" 5120
  out=$(gate "$m" "$lead") || rc=$?
  expect_code 75 "$rc" "a lead home on a low machine: $out"
  assert_present "$m/home/state/.machine-sample" "the machine has one measurement, in the root home"
  pass "a lead home uses the setting and the measurement of the root home"
}

sample_value() {
  sed -n "s/.*$2=\([^ ]*\).*/\1/p" "$1/home/state/.machine-sample" 2>/dev/null
}

wait_until() {
  local tries=100
  while ! "$@"; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || return 1
    sleep 0.1
  done
}

sample_has_memory() {
  [ "$(sample_value "$1" mem_avail_mb)" = "$2" ]
}

process_gone() {
  ! kill -0 "$1" 2>/dev/null
}

test_the_monitor_repeats_the_measurement() {
  local m pid first
  m=$(make_machine monitor)
  configure "$m" '# defaults'
  PATH="$m/fakebin:$PATH" FM_HOME="$m/home" FM_PROC_ROOT_OVERRIDE="$m/proc" \
    FM_MACHINE_SAMPLE_INTERVAL=1 "$CAPACITY" --monitor >/dev/null 2>&1 &
  pid=$!
  wait_until sample_has_memory "$m" 16384 || fail "the monitor wrote no measurement"
  first=$(sample_value "$m" epoch)
  assert_equals 51200 "$(sample_value "$m" disk_free_mb)" "the record must hold the free disk"
  assert_equals 0.10 "$(sample_value "$m" load1)" "the record must hold the processor load"
  sleep 1
  set_memory_mb "$m" 8192
  wait_until sample_has_memory "$m" 8192 || fail "the monitor did not measure again"
  [ "$(sample_value "$m" epoch)" -gt "$first" ] || fail "the new measurement has no new time stamp"
  rm "$m/home/config/machine-guard"
  wait_until process_gone "$pid" || fail "the monitor must stop when the setting is removed"
  pass "the monitor writes memory, load, and disk with a time stamp at each interval"
}

has_uptime_lines() {
  [ "$(cat "$1"/home/state/uptime/*.tsv 2>/dev/null | grep -c "$2")" -ge "$3" ]
}

test_the_monitor_writes_the_uptime_signal() {
  local m pid
  m=$(make_machine uptime)
  configure "$m" '# defaults'
  PATH="$m/fakebin:$PATH" FM_HOME="$m/home" FM_PROC_ROOT_OVERRIDE="$m/proc" \
    FM_MACHINE_SAMPLE_INTERVAL=1 "$CAPACITY" --monitor >/dev/null 2>&1 &
  pid=$!
  wait_until sample_has_memory "$m" 16384 || fail "the monitor wrote no measurement"
  sleep 1
  assert_absent "$m/home/state/uptime" "the monitor wrote a signal without config/uptime"
  : > "$m/home/config/uptime"
  wait_until has_uptime_lines "$m" orchestrator 1 || fail "the monitor wrote no signal of the Orchestrator"
  wait_until has_uptime_lines "$m" machine 1 || fail "the monitor wrote no machine line"
  sleep 2
  ! has_uptime_lines "$m" orchestrator 2 || fail "only each sixth measurement gives a line"
  kill "$pid"
  pass "the monitor writes the uptime signal at each sixth measurement"
}

monitor_continues_after() {
  local ending=$1 m socket shell_pid monitor
  m=$(make_machine "terminal-$ending")
  configure "$m" '# defaults'
  : > "$m/home/config/uptime"
  socket="$m/tmux.sock"
  PATH="$m/fakebin:$PATH" FM_HOME="$m/home" FM_PROC_ROOT_OVERRIDE="$m/proc" FM_MACHINE_SAMPLE_INTERVAL=1 \
    tmux -S "$socket" -f /dev/null new-session -d -s lab "'$CAPACITY' --machine-gate; sleep 60" \
    || fail "the laboratory terminal did not start"
  shell_pid=$(tmux -S "$socket" list-panes -t lab -F '#{pane_pid}')
  if ! wait_until has_uptime_lines "$m" orchestrator 1; then
    tmux -S "$socket" kill-server
    fail "the monitor wrote no signal"
  fi
  monitor=$(cat "$m/home/state/.machine-monitor")
  if [ "$ending" = close ]; then tmux -S "$socket" kill-session -t lab; else kill -KILL "$shell_pid"; fi
  wait_until process_gone "$shell_pid" || fail "the session process did not end"
  tmux -S "$socket" kill-server 2>/dev/null || true
  wait_until has_uptime_lines "$m" orchestrator 2 || fail "the monitor stopped with its terminal"
  [ "$(cat "$m/home/state/.machine-monitor")" = "$monitor" ] || fail "a different monitor wrote the signal"
  kill "$monitor"
}

test_the_monitor_continues_after_a_closed_terminal() {
  command -v tmux >/dev/null 2>&1 || { pass "skip: no tmux for a real terminal"; return 0; }
  monitor_continues_after close
  pass "the monitor continues after its terminal closes"
}

test_the_monitor_continues_after_a_killed_session() {
  command -v tmux >/dev/null 2>&1 || { pass "skip: no tmux for a real terminal"; return 0; }
  monitor_continues_after kill
  pass "the monitor continues after its session process is killed"
}

hook() {
  local dir=$1 command=$2
  jq -cn --arg c "$command" '{tool_name: "Bash", tool_input: {command: $c}}' | "$GUARD" "$dir/home/config" 2>&1
}

assert_hook() {
  local dir=$1 want=$2 command=$3 out rc=0
  out=$(hook "$dir" "$command") || rc=$?
  expect_code "$want" "$rc" "resource-guard on '$command': $out"
  printf '%s' "$out"
}

test_resource_guard_refuses_heavy_work_on_the_protected_machine() {
  local m out command
  m=$(make_machine hook)
  assert_hook "$m" 0 'docker build .' >/dev/null
  configure "$m" 'heavy make'
  assert_hook "$m" 0 'make test' >/dev/null
  configure "$m" protected
  out=$(assert_hook "$m" 2 'bin/fm-lint.sh')
  assert_contains "$out" "resource-guard" "the refusal must name the hook"
  assert_contains "$out" "protected" "the refusal must say why"
  for command in \
    'FM_LINT_JOBS=1 bin/fm-lint.sh bin/fm-watch.sh' \
    'shellcheck --external-sources bin/fm-watch.sh' \
    'git ls-files "*.sh" | xargs shellcheck' \
    'timeout 600 ~/tools/shellcheck x.sh' \
    $'git status\ndocker compose up' \
    'cd /srv/app && podman build .' \
    'bin/fm-test-run.sh --all'; do
    assert_hook "$m" 2 "$command" >/dev/null
  done
  for command in \
    'cat bin/fm-lint.sh' \
    'command -v shellcheck' \
    'git log --grep docker' \
    'bin/fm-test-run.sh tests/one.test.sh' \
    'make test'; do
    assert_hook "$m" 0 "$command" >/dev/null
  done
  configure "$m" protected 'heavy (^|[;&|][[:space:]]*)make([[:space:]]|$)'
  assert_hook "$m" 2 'make test' >/dev/null
  assert_hook "$m" 2 'bin/fm-lint.sh' >/dev/null
  configure "$m" 'nonsense'
  assert_hook "$m" 2 'git status' >/dev/null
  pass "resource-guard refuses lint, full suites, containers, and configured commands on a protected machine only"
}

spawn_guarded() {
  local m=$1 fakebin=$2 id=$3
  FM_PROC_ROOT_OVERRIDE="$m/proc" FM_BACKEND=tmux fm_test_run_spawn "$m/home" "$m/wt" "$fakebin" \
    "$id" "$m/project" --harness claude --mode direct-PR --yolo off
}

test_spawn_refuses_at_the_warning_level_and_installs_the_hook() {
  local m home fakebin id=guarded-a1 out rc=0 hook_command
  if [ "$(uname -s)" != Linux ]; then
    pass "skipped: the spawn case reads the Linux probes"
    return
  fi
  m=$(make_machine spawn)
  home="$m/home"
  fakebin=$(fm_test_make_spawn_fakebin "$m/spawn" gh gh-axi no-mistakes)
  cp "$m/fakebin/df" "$fakebin/df"
  fm_git_worktree "$m/project" "$m/wt" wt-guard
  fm_test_spawn_brief "$home" "$id"
  if command -v tasks-axi >/dev/null 2>&1; then
    printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$home/data/backlog.md"
    printf 'backend = "markdown"\n\n[markdown]\npath = "data/backlog.md"\n' > "$home/.tasks.toml"
    tasks-axi add "$id" "guarded item" --kind ship --file "$home/data/backlog.md" >/dev/null
  fi
  configure "$m" protected 'heavy make'
  set_memory_mb "$m" 3072
  out=$(spawn_guarded "$m" "$fakebin" "$id") || rc=$?
  expect_code 75 "$rc" "a spawn at the warning level: $out"
  assert_contains "$out" "3072 MB of available memory, under the warning level of 4096 MB" "the refusal must give value and limit"
  assert_contains "$out" "backlog item stays queued" "the refusal must keep the task queued"
  assert_absent "$home/state/$id.meta" "a refused spawn publishes no record"
  if command -v tasks-axi >/dev/null 2>&1; then
    assert_contains "$(tasks-axi show "$id" --file "$home/data/backlog.md")" "queued" "the item must stay queued"
  fi
  forget_sample "$m"
  set_memory_mb "$m" 8192
  rc=0
  out=$(FM_FAKE_LAUNCH_LOG="$m/launch.log" spawn_guarded "$m" "$fakebin" "$id") || rc=$?
  expect_code 0 "$rc" "a spawn with free memory: $out"
  assert_no_grep "FM_AGENT_LAUNCH=" "$m/launch.log" "no launch mark without an early-stop line"
  hook_command=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$m/wt/.claude/settings.local.json")
  rc=0
  out=$(printf '{"tool_input":{"command":"make all"}}' | sh -c "$hook_command" 2>&1) || rc=$?
  expect_code 2 "$rc" "the installed hook on a heavy command: $out"
  pass "a real spawn defers with exit 75, then starts and installs resource-guard"
}

test_spawn_marks_the_agent_command_with_an_early_stop_line() {
  local m fakebin id=marked-a1 out rc=0
  if [ "$(uname -s)" != Linux ]; then
    pass "skipped: the spawn case reads the Linux probes"
    return
  fi
  m=$(make_machine marked)
  fakebin=$(fm_test_make_spawn_fakebin "$m/spawn" gh gh-axi no-mistakes)
  cp "$m/fakebin/df" "$fakebin/df"
  fm_git_worktree "$m/project" "$m/wt" wt-marked
  fm_test_spawn_brief "$m/home" "$id"
  if command -v tasks-axi >/dev/null 2>&1; then
    printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$m/home/data/backlog.md"
    printf 'backend = "markdown"\n\n[markdown]\npath = "data/backlog.md"\n' > "$m/home/.tasks.toml"
    tasks-axi add "$id" "marked item" --kind ship --file "$m/home/data/backlog.md" >/dev/null
  fi
  configure "$m" early-stop
  out=$(FM_FAKE_LAUNCH_LOG="$m/launch.log" spawn_guarded "$m" "$fakebin" "$id") || rc=$?
  expect_code 0 "$rc" "a spawn with an early-stop line: $out"
  assert_grep "FM_AGENT_LAUNCH=$(sed -n 's/^spawn_gen=//p' "$m/home/state/$id.meta") " "$m/launch.log" \
    "the agent command must carry the spawn_gen of its record"
  assert_no_grep "export FM_AGENT_LAUNCH" "$m/launch.log" "the pane shell must not keep the mark"
  pass "with an early-stop line the launch marks only the agent command"
}

fm_test_run \
  test_start_levels_follow_the_machine_mark \
  test_disk_has_a_warning_level \
  test_lost_measurement_refuses \
  test_settings_are_opt_in_and_validated \
  test_a_lead_home_reads_the_setting_of_its_machine \
  test_the_monitor_repeats_the_measurement \
  test_the_monitor_writes_the_uptime_signal \
  test_the_monitor_continues_after_a_closed_terminal \
  test_the_monitor_continues_after_a_killed_session \
  test_resource_guard_refuses_heavy_work_on_the_protected_machine \
  test_spawn_refuses_at_the_warning_level_and_installs_the_hook \
  test_spawn_marks_the_agent_command_with_an_early_stop_line
