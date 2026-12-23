#!/usr/bin/env bash
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# shellcheck source=tests/hc-test-safety.sh
. "$ROOT/tests/hc-test-safety.sh"
BACKEND=${FM_TENANT_LIVE_BACKEND:-tmux}
case "$BACKEND" in tmux|hc) ;; *) fail "FM_TENANT_LIVE_BACKEND must be tmux or hc" ;; esac
fm_live_gate opt-in FM_TENANT_LIVE claude bwrap tmux treehouse jq "$BACKEND"

LOGIN=${FM_TENANT_LIVE_LOGIN:-$HOME/.claude/.credentials.json}
MODEL=${FM_TENANT_LIVE_MODEL:-claude-haiku-5-5}
KEEP=${FM_TENANT_LIVE_KEEP:-}
[ -f "$LOGIN" ] || fail "no Claude login file for the live session"

LAB=$(cd "$(mktemp -d /tmp/fm-tenant-stop.XXXXXX)" && pwd -P)
NONCE=${LAB##*.}
SOCKET="$LAB/tmux.sock"
REAL_TMUX=$(command -v tmux)
REAL_BWRAP=$(command -v bwrap)
ID="ts${NONCE,,}"
HOME_DIR="$LAB/home"
OUT="$HOME_DIR/data/$ID/out"
export TREEHOUSE_ROOT="$LAB/pool" DISABLE_AUTOUPDATER=1
unset TMUX CLAUDE_CONFIG_DIR ANTHROPIC_API_KEY FM_HOME FM_TASK_ID FM_TASK_INBOX

cleanup() {
  local rc=$?
  trap - EXIT
  "$REAL_TMUX" -S "$SOCKET" kill-server 2>/dev/null
  [ -z "$KEEP" ] || cp -r "$LAB/evidence" "$KEEP"
  [ -z "${HC_LAB:-}" ] || hc_test_safe_teardown "$ROOT" "$HC_LAB" || rc=1
  chmod -R u+w "$LAB"
  rm -rf "$LAB"
  fm_test_cleanup
  exit "$rc"
}
trap cleanup EXIT

record() {
  printf '%s\n' "$2" > "$LAB/evidence/$1"
}

wait_file() {
  local path=$1 seconds=$2
  for _ in $(seq $((seconds * 2))); do [ -s "$path" ] && return 0; sleep 0.5; done
  return 1
}

start_tmux() {
  "$REAL_TMUX" -S "$SOCKET" -f /dev/null new-session -d -s firstmate -x 180 -y 50
  printf '#!/bin/sh\nexec "%s" -S "%s" "$@"\n' "$REAL_TMUX" "$SOCKET" > "$LAB/bin/tmux"
  chmod +x "$LAB/bin/tmux"
}

start_hc() {
  local folder
  HC_LAB=$("$ROOT/bin/fm-hc-lab.sh" name stop)
  "$ROOT/bin/fm-hc-lab.sh" provision "$HC_LAB" || fail "the hc lab did not start"
  hc_test_refuse_if_unsafe "$HC_LAB" || fail "the hc session is not a lab session"
  folder="$(hc_test_lab_dir)/$HC_LAB/env"
  FM_HC_SOCKET=$("$ROOT/bin/fm-hc-lab.sh" socket "$HC_LAB")
  [ -n "$FM_HC_SOCKET" ] || fail "the hc lab has no socket"
  unset HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SCOPE HC_SOCKET
  export FM_HC_SOCKET HC_SESSION="$HC_LAB" XDG_STATE_HOME="$folder/xdg-state" \
    XDG_CONFIG_HOME="$folder/xdg-config" XDG_DATA_HOME="$folder/xdg-data"
}

write_tenants() {
  cat <<CONF
[personal]
scrum_master=$ID-master
mcp=https://gmailmcp.googleapis.com/*
write=$LAB/account
read=$LOGIN
write=$LAB/store
$({ printf '%s\n' "$HOME/.local/bin" "$HOME/.local/share/claude" "${REAL_BWRAP%/*}"; } | grep -v '^/usr/bin$' | sort -u | sed 's/^/tool=/')
CONF
}

write_sample() {
  printf 'epoch=%s mem_avail_mb=%s load1=0.10 cores=1 disk_free_mb=99999\n' "$(date +%s)" "$1" > "$HOME_DIR/state/.machine-sample"
}

control() {
  env FM_HOME="$HOME_DIR" CLAUDE_CONFIG_DIR="$LAB/account" FM_STATE_OVERRIDE="$HOME_DIR/state" \
    "$ROOT/bin/fm-control.sh" "$ID" "$@" 2>&1
}

early_stop_step() {
  env FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    "$ROOT/bin/fm-early-stop.sh" step 2>&1
}

target() {
  sed -n 's/^window=//p' "$HOME_DIR/state/$ID.meta"
}

screen() {
  fm_backend_capture "$BACKEND" "$(target)" 40 2>&1 | tail -40
}

agent_state() {
  fm_backend_agent_state "$BACKEND" "$(target)"
}

agent_pids() {
  local gen pid
  gen=$(sed -n "s/^spawn_gen=//p" "$HOME_DIR/state/$ID.meta")
  for dir in /proc/[0-9]*; do
    pid=${dir#/proc/}
    tr '\0' '\n' < "$dir/environ" 2>/dev/null | grep -Fqx "FM_AGENT_LAUNCH=$gen" || continue
    tr '\0' '\n' < "$dir/environ" 2>/dev/null | grep -Fqx "FM_TASK_ID=$ID" || continue
    tr '\0' ' ' < "$dir/cmdline" 2>/dev/null | grep -q 'claude' || continue
    printf '%s\n' "$pid"
  done
}

wait_agent_pids() {
  local pids
  for _ in $(seq 60); do
    pids=$(agent_pids)
    [ -z "$pids" ] || { printf '%s\n' "$pids"; return 0; }
    sleep 1
  done
  return 1
}

wait_gone() {
  for _ in $(seq 60); do
    [ -z "$(agent_pids)" ] && return 0
    sleep 1
  done
  return 1
}

mkdir -p "$LAB"/{bin,evidence,account,store,pool}
printf '{"skipDangerousModePermissionPrompt":true}\n' > "$LAB/account/settings.json"
export PATH="$LAB/bin:$PATH"
# shellcheck source=bin/fm-backend.sh
. "$ROOT/bin/fm-backend.sh"
"start_$BACKEND"
git init -q "$LAB/project"
git -C "$LAB/project" -c user.name=test -c user.email=test@example.com commit -q --allow-empty -m start
ln -s "$LOGIN" "$LAB/account/.credentials.json"
jq -n --arg lab "$LAB" --arg code "$ROOT" \
  '{hasCompletedOnboarding: true, projects: ([$lab, $code] | map({(.): {hasTrustDialogAccepted: true}}) | add)}' \
  > "$LAB/account/.claude.json"
fm_test_spawn_home "$HOME_DIR" claude
printf '%s\n' "$BACKEND" > "$HOME_DIR/config/backend"
printf 'manual\n' > "$HOME_DIR/config/backlog-backend"
write_tenants > "$HOME_DIR/config/tenants"
printf 'early-stop\nwarn-avail-gb 2\nstop-avail-gb 1\n' > "$HOME_DIR/config/machine-guard"
[ "$BACKEND" != hc ] || printf 'memory_high=2G\nmemory_max=3G\n' > "$HOME_DIR/config/resource-limits"
mkdir -p "$OUT"
fm_test_spawn_brief "$HOME_DIR" "$ID" "Write the word ready to $OUT/ready.txt with the Bash tool. Then end your turn and wait. Do no other work."
write_sample 6000
env FM_HOME="$HOME_DIR" FM_SPAWN_NO_GUARD=1 CLAUDE_CONFIG_DIR="$LAB/account" \
  "$ROOT/bin/fm-spawn.sh" "$ID" "$LAB/project" --scout --tenant personal --harness claude --model "$MODEL" --effort low \
  > "$LAB/evidence/spawn" 2>&1 || fail "the start failed: $(cat "$LAB/evidence/spawn")"
wait_file "$OUT/ready.txt" 120 || fail "the limited worker did not start its work: $(screen)"
assert_grep "tenant=personal" "$HOME_DIR/state/$ID.meta" "the record should keep the tenant"

PIDS=$(wait_agent_pids) || fail "no process has the launch mark and the task environment: $(screen)"
record marks "$PIDS"
pass "a limited worker has the launch mark and the task environment of the early stop"

if [ "$BACKEND" = hc ]; then
  PID=${PIDS%%$'\n'*}
  cgroup=$(cat "/proc/$PID/cgroup")
  record cgroup "$cgroup"
  grep -Eq 'fm-main_[0-9a-f]+\.slice' <<<"$cgroup" || fail "the limited worker should run in the memory group of its home: $cgroup"
  pass "a limited worker is in the memory group of its home"
fi

state=$(agent_state)
record agent-state "$state"
[ "$state" = alive ] || fail "the limited worker should read as a live agent, it reads: $state"
pass "the limited worker reads as a live agent"

verdict() {
  local verb=$1 out rc
  shift
  out=$(control "$verb" "$@")
  rc=$?
  record "control-$verb" "rc=$rc $out"
  return "$rc"
}

if verdict interrupt; then
  pass "an interrupt works on a limited worker"
else
  printf '# refused: interrupt: %s\n' "$(cat "$LAB/evidence/control-interrupt")"
fi
if verdict exit; then
  wait_gone || fail "the exit left the agent running"
  pass "an exit works on a limited worker"
else
  printf '# refused: exit: %s\n' "$(cat "$LAB/evidence/control-exit")"
fi
rm -f "$OUT/ready.txt"
if verdict relaunch --note "Write the word ready to $OUT/ready.txt with the Bash tool, then wait."; then
  assert_grep "tenant=personal" "$HOME_DIR/state/$ID.meta" "a new start should keep the tenant"
  wait_file "$OUT/ready.txt" 120 || fail "the new start did not work: $(screen)"
  PIDS=$(wait_agent_pids) || fail "the new agent has no launch mark: $(screen)"
  pass "a relaunch works on a limited worker, and the new agent has the launch mark"
else
  printf '# refused: relaunch: %s\n' "$(cat "$LAB/evidence/control-relaunch")"
fi

PIDS=$(wait_agent_pids) || fail "the limited worker is not running before the early stop: $(screen)"
for avail in 400 300 200; do
  write_sample "$avail"
  early_stop_step >> "$LAB/evidence/early-stop-steps"
  sleep 1.1
done
if wait_gone; then
  assert_present "$HOME_DIR/state/$ID.early-stop" "the early stop should record its action"
  assert_grep "early stop stopped this worker" "$HOME_DIR/state/$ID.status" "the early stop should write the status"
  for _ in $(seq 20); do pgrep -f "fm-tenant-limit.py.*--id $ID" >/dev/null || break; sleep 0.5; done
  ! pgrep -f "fm-tenant-limit.py.*--id $ID" >/dev/null || fail "processes of the limit of the stopped worker remain"
  pass "the early stop stops a limited worker"
else
  grep -rh "early-stop" "$HOME_DIR/state" > "$LAB/evidence/early-stop-notes" 2>/dev/null
  ps -o pid,ppid,pgid,sid,tty,args -p "$(tr '\n' ',' <<<"$PIDS" | sed 's/,$//')" > "$LAB/evidence/agent-processes" 2>&1
  printf '# refused: early stop did not identify the limited worker: %s\n' "$(cat "$LAB/evidence/early-stop-notes")"
  fail "the early stop did not stop the limited worker"
fi
printf '# backend: %s\n' "$BACKEND"
