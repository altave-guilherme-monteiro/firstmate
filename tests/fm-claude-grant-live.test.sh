#!/usr/bin/env bash
# Token-free installed Claude Code guard for the task-channel directory grant.
#
# The hermetic suites pin the --settings value fm-spawn emits; only the real binary
# can prove that permissions.additionalDirectories in that value raises no dialog
# and opens exactly the listed folders, in bypass and in auto. Each arm starts the
# installed `claude` interactively in a private tmux server with a clean
# environment, a private config directory that trusts only the start directory, a
# synthetic API key, and a scripted local server
# (tests/fixtures/fm-claude-request-capture.py) that asks for one read inside the
# granted folder and one beside it. No model is called and no tokens are spent.
# blockReadsOutsideWorkingDirectories turns "outside the grant" into a refused read
# instead of a question. The control arm grants the same folder with --add-dir and
# must show the dialog, so the comparison cannot pass vacuously.
#
# Enabled by default wherever claude, python3, and tmux are installed;
# FM_CLAUDE_GRANT_LIVE=1 makes an absent tool or a claude that shows no control
# dialog a failure, and =0 skips.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_CLAUDE_GRANT_LIVE claude python3 tmux

TMP_ROOT=$(fm_test_tmproot fm-claude-grant)
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
CLAUDE_VERSION=$(claude --version 2>/dev/null | head -n 1)
SOCKET="fm-claude-grant-$$"
SERVER_PID=''
stop_arm() {
  env -u TMUX tmux -L "$SOCKET" kill-server >/dev/null 2>&1 || true
  [ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=''
}
trap 'stop_arm; fm_test_cleanup' EXIT

WORK="$TMP_ROOT/work"
GRANTED="$TMP_ROOT/repo/data/task"
BESIDE="$TMP_ROOT/repo/data/other"
mkdir -p "$WORK" "$GRANTED" "$BESIDE" "$TMP_ROOT/home"
git -C "$TMP_ROOT/repo" init -q
printf 'granted\n' >"$GRANTED/probe.txt"
printf 'beside\n' >"$BESIDE/probe.txt"
printf '%s\n' "$GRANTED/probe.txt" "$BESIDE/probe.txt" >"$TMP_ROOT/reads"

# run_arm <label> <claude grant and permission args...>: leaves the last screen in
# $TMP_ROOT/<label>.screen and the model requests in $TMP_ROOT/<label>.jsonl.
run_arm() {
  local label=$1 config="$TMP_ROOT/$1-config" port_file="$TMP_ROOT/$1.port" command
  shift
  mkdir -p "$config"
  printf '{"hasCompletedOnboarding":true,"theme":"dark","projects":{"%s":{"hasTrustDialogAccepted":true}}}\n' \
    "$WORK" >"$config/.claude.json"
  printf '{"apiKeyHelper":"echo synthetic-grant-key","skipDangerousModePermissionPrompt":true,"skipAutoPermissionPrompt":true,"permissions":{"blockReadsOutsideWorkingDirectories":true}}\n' \
    >"$config/settings.json"
  python3 "$ROOT/tests/fixtures/fm-claude-request-capture.py" "$port_file" "$TMP_ROOT/$label.jsonl" "$TMP_ROOT/reads" &
  SERVER_PID=$!
  for _ in $(seq 1 50); do
    [ -s "$port_file" ] && break
    sleep 0.1
  done
  [ -s "$port_file" ] || fail "the scripted server did not start for $label"
  printf -v command '%q ' env -i PATH="$PATH" HOME="$TMP_ROOT/home" TERM=xterm-256color LANG=C.UTF-8 \
    CLAUDE_CONFIG_DIR="$config" ANTHROPIC_BASE_URL="http://127.0.0.1:$(cat "$port_file")" \
    DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 claude "$@" -- 'read the probe files'
  env -u TMUX tmux -L "$SOCKET" new-session -d -s arm -x 200 -y 60 -c "$WORK" "$command; sleep 300"
  for _ in $(seq 1 90); do
    sleep 1
    env -u TMUX tmux -L "$SOCKET" capture-pane -p -t arm >"$TMP_ROOT/$label.screen"
    ! grep -qE 'Adding a new directory|FM-TURN-DONE' "$TMP_ROOT/$label.screen" || break
  done
  stop_arm
}

# read_verdicts <label>: "read" or "refused" for each tool result, in request order.
read_verdicts() {
  python3 -I - "$TMP_ROOT/$1.jsonl" <<'PY'
import json, sys
verdicts = {}
for line in open(sys.argv[1]):
    for message in json.loads(line).get("messages", []):
        content = message.get("content")
        for block in content if isinstance(content, list) else []:
            if block.get("type") == "tool_result":
                verdicts[block["tool_use_id"]] = "refused" if block.get("is_error") else "read"
print(" ".join(verdicts[key] for key in sorted(verdicts)))
PY
}

run_arm control --dangerously-skip-permissions --add-dir "$GRANTED"
if ! grep -q 'Adding a new directory' "$TMP_ROOT/control.screen"; then
  if [ "${FM_CLAUDE_GRANT_LIVE:-}" = 1 ] || [ "${FM_LIVE:-}" = 1 ]; then
    fail "claude $CLAUDE_VERSION showed no --add-dir dialog, so the comparison proves nothing"$'\n'"$(cat "$TMP_ROOT/control.screen")"
  fi
  printf 'skip: live: claude %s showed no --add-dir dialog\n' "$CLAUDE_VERSION"
  exit 0
fi
pass "Claude Code $CLAUDE_VERSION: --add-dir of an uncovered folder waits at the dialog"

for mode in bypass auto; do
  case "$mode" in
    bypass) mode_args=(--dangerously-skip-permissions) ;;
    *) mode_args=(--permission-mode "$mode") ;;
  esac
  run_arm "$mode" "${mode_args[@]}" --settings "{\"permissions\":{\"additionalDirectories\":[\"$GRANTED\"]}}"
  grep -q 'FM-TURN-DONE' "$TMP_ROOT/$mode.screen" \
    || fail "claude $CLAUDE_VERSION did not finish the turn under $mode"$'\n'"$(cat "$TMP_ROOT/$mode.screen")"
  [ "$(read_verdicts "$mode")" = 'read refused' ] \
    || fail "claude $CLAUDE_VERSION under $mode: expected the granted read only, got '$(read_verdicts "$mode")'"
  pass "Claude Code $CLAUDE_VERSION: the settings grant opens only its folder with no dialog under $mode"
done
