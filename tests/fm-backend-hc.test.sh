#!/usr/bin/env bash
# tests/fm-backend-hc.test.sh - fake-hc-CLI unit tests for the herdr-core
# session-provider adapter (bin/backends/hc.sh) and its dispatcher arms in
# bin/fm-backend.sh. tests/fm-backend-hc-smoke.test.sh drives a real isolated
# hc core; this suite pins selection, identity, keys, liveness, and close
# behavior with a stub so it runs everywhere.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-backend-hc-tests)

# The stub answers `get` from <dir>/<address>.json (exit from <address>.exit,
# 3 = not_found when no file exists), `ls` from <dir>/ls.json, `run` with
# <dir>/run.json, and removes <address>.json on `rm` unless <dir>/rm-sticks
# exists. Every call is logged with its HC_SESSION and HC_SOCKET.
make_hc_fakebin() {  # <dir> -> echoes fakebin dir
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/hc" <<'SH'
#!/usr/bin/env bash
set -u
D="${FAKE_HC_DIR:?}"
{
  printf 'HC_SESSION=%s HC_SOCKET=%s' "${HC_SESSION:-}" "${HC_SOCKET:-}"
  for a in "$@"; do printf '\x1f%s' "$a"; done
  printf '\n'
} >> "$D/log"
cmd=${1:-}
last=""
for a in "$@"; do last=$a; done
case "$cmd" in
  --version) printf 'hc %s\n' "${FAKE_HC_VERSION:-0.1.14}" ;;
  server) printf '{"live":0}\n' ;;
  connect)
    IFS= read -r _req || true
    printf '{"jsonrpc":"2.0","id":1,"result":{"generation":%s}}\n' "${FAKE_HC_GENERATION:-1}"
    ;;
  ls) cat "$D/ls.json" 2>/dev/null || printf '{"terminals":[]}\n' ;;
  run)
    [ ! -f "$D/run.delay" ] || sleep "$(cat "$D/run.delay")"
    cat "$D/run.json"
    ;;
  get)
    [ ! -S "$D/core.sock" ] || exec python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.recv(1)' "$D/core.sock"
    [ -f "$D/$last.exit" ] && exit "$(cat "$D/$last.exit")"
    [ -f "$D/$last.json" ] || { printf '{"error":{"kind":"not_found"}}\n' >&2; exit 3; }
    cat "$D/$last.json"
    ;;
  rm) [ -e "$D/rm-sticks" ] || rm -f "$D/$last.json"; printf '{}\n' ;;
  read) [ ! -f "$D/read.exit" ] || exit 1; printf 'screen of %s\n' "$last" ;;
  send)
    case "$last" in *launch.*) [ ! -f "$D/launch.delay" ] || sleep "$(cat "$D/launch.delay")" ;; esac
    [ ! -f "$D/send.delay" ] || sleep "$(cat "$D/send.delay")"
    if [ -f "$D/send.exit" ]; then
      printf '{"error":{"kind":"%s"}}\n' "$(cat "$D/send.kind" 2>/dev/null || echo blocked)" >&2
      exit "$(cat "$D/send.exit")"
    fi
    cat "$D/send.json" 2>/dev/null || printf '{"started":true,"wait":{"status":"working"}}\n'
    ;;
  *) printf '{}\n' ;;
esac
SH
  chmod +x "$fb/hc"
  printf '%s\n' "$fb"
}

# Each case runs in its own shell with a fresh stub directory and home.
setup_case() {  # <name> -> sets D, FB, HOMEDIR
  D="$TMP_ROOT/$1"
  mkdir -p "$D"
  FB=$(make_hc_fakebin "$D")
  HOMEDIR="$D/home"
  mkdir -p "$HOMEDIR"
}

# hc_shell <script>: run <script> in bash with the adapter sourced against the
# stub. FM_HC_BIN pins the stub so an inherited FM_HC_BIN or an installed
# herdr-core never wins; CASE_HC_BIN overrides it for binary-resolution cases,
# and CASE_PATH_PREFIX puts stub tools such as a platform `uname` first on PATH.
# HOMETAG is exported so the script can build matching labels.
hc_shell() {  # <script>
  FAKE_HC_DIR=$D PATH="${CASE_PATH_PREFIX:+$CASE_PATH_PREFIX:}$FB:$PATH" FM_HC_BIN=${CASE_HC_BIN:-$FB/hc} \
    FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
    HC_SESSION=fmtest FM_HC_KEEP_TASKS=${CASE_HC_KEEP_TASKS:-0} bash -c '
      . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
      fm_backend_source hc || { echo "source failed" >&2; exit 90; }
      HOMETAG=$(fm_backend_hometag)
      '"$1"
}

# terminal_json <address> <state> <task-label> <home> <fg-name> <fg-argv0>
write_terminal() {
  jq -n --arg a "$2" --arg s "$3" --arg t "$4" --arg h "$5" --arg n "$6" --arg v "$7" --arg p "${8:-1}" '
    {address: $a, state: $s, labels: {"firstmate.task": $t, "firstmate.home": $h},
     cwd: "/start", foreground: (if $n == "" then null else {name: $n, argv: [$v], cwd: "/live", pid: ($p | tonumber)} end)}' \
    > "$1/$2.json"
}

start_agent_process() {  # [NAME=value...] -> sets AGENT_PID
  env -u FM_AGENT_LAUNCH "$@" sleep 60 >/dev/null 2>&1 &
  AGENT_PID=$!
  sleep 0.2
}

stop_agent_process() {
  kill "$AGENT_PID" 2>/dev/null || true
}

write_hc_meta() {  # <id> <kind> [extra-line...]
  local id=$1 kind=$2
  shift 2
  mkdir -p "$HOMEDIR/state" "$HOMEDIR/data/$id"
  [ -d "$D/wt" ] || fm_git_worktree "$D/project" "$D/wt" "task-$id"
  printf '%s\n' window=fmtest:t2 "endpoint_task_id=$id" "worktree=$D/wt" "project=$D/project" harness=claude \
    "kind=$kind" backend=hc hc_session=fmtest hc_terminal=t2 spawn_gen=s1 "$@" > "$HOMEDIR/state/$id.meta"
}

hc_control() {  # <id> <verb> [arg...]
  FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
    FM_STATE_OVERRIDE="$HOMEDIR/state" FM_DATA_OVERRIDE="$HOMEDIR/data" FM_CONTROL_POLL=0.05 \
    "$FM_TEST_ROOT/bin/fm-control.sh" "$@" 2>&1
}

assert_no_input() {
  local calls
  calls=$(cat "$D/log")
  assert_not_contains "$calls" $'\x1fsend\x1f' "no text may reach the terminal"
  assert_not_contains "$calls" $'\x1fkeys\x1f' "no key may reach the terminal"
  assert_not_contains "$calls" $'\x1fkill\x1f' "no terminal may be closed"
  assert_not_contains "$calls" $'\x1frun\x1f' "no terminal may be started"
}

hometag_of() {
  FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_source hc; fm_backend_hometag'
}

# expect_refused <cmd...>: the command must exit nonzero.
expect_refused() {
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "expected a refusal from: ${*: -1}"
}

# add_systemd_fakes <dir>: systemctl and systemd-run stubs in the case's
# fakebin. Both log to <dir>/systemd.log; systemd-run exits with
# <dir>/sdrun-exit (default 0); `systemctl show` prints <dir>/total-max
# (default 9663676416) for MemoryMax.
add_systemd_fakes() {  # <dir>
  cat > "$1/fakebin/systemctl" <<'SH'
#!/usr/bin/env bash
D="${FAKE_HC_DIR:?}"
printf 'systemctl %s\n' "$*" >> "$D/systemd.log"
case "$*" in *show*) cat "$D/total-max" 2>/dev/null || echo 9663676416 ;; esac
SH
  cat > "$1/fakebin/systemd-run" <<'SH'
#!/usr/bin/env bash
D="${FAKE_HC_DIR:?}"
printf 'systemd-run %s\n' "$*" >> "$D/systemd.log"
exit "$(cat "$D/sdrun-exit" 2>/dev/null || echo 0)"
SH
  chmod +x "$1/fakebin/systemctl" "$1/fakebin/systemd-run"
}

FM_TEST_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

test_hc_is_spawn_capable_and_needs_app_signals() {
  local out
  # HC_TERMINAL_ID alone is never a selection: it reaches every process an hc
  # terminal starts. This env lacks the app-terminal claim defined in
  # docs/hc-backend.md "Runtime auto-detection"; an open window is irrelevant.
  out=$(bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_validate_spawn hc && echo spawn-ok
    unset TMUX HERDR_ENV CMUX_WORKSPACE_ID TERM_PROGRAM REX_BLOCK __CFBundleIdentifier HC_TERMINAL_SOCKET
    HC_TERMINAL_ID=t7 HC_SESSION=x HERDR_APP_HOME="'"$TMP_ROOT"'/no-app-home" fm_backend_detect >/dev/null && echo detected || echo not-detected
    fm_backend_required_tools hc' 2>&1)
  assert_contains "$out" spawn-ok "hc must be spawn-capable"
  assert_contains "$out" not-detected "bare HC_TERMINAL_* markers without an app signal must not select hc"
  assert_contains "$out" "hc jq treehouse" "hc needs hc, jq and treehouse"
  pass "hc: spawn-capable, detects only on the Herdr app signals, with its tool set"
}

test_create_task_is_independent_labeled_and_refuses_duplicates() {
  local out tag
  setup_case create
  printf '{"address":"t9"}\n' > "$D/run.json"
  out=$(hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj')
  assert_equals "$out" t9 "create_task prints the new address"
  tag=$(hometag_of)
  out=$(grep $'\x1frun\x1f' "$D/log")
  assert_not_contains "$out" --keep "default task terminals must not be kept"
  for want in HC_SESSION=fmtest --no-parent --outlive-parent --no-notify $'--cwd\x1f/proj' \
    "firstmate.task=fm-a1" "firstmate.home=$tag" "herdr.space=fm-$tag" "herdr.tab=$tag-fm-a1"; do
    assert_contains "$out" "$want" "hc run must carry $want"
  done
  printf '{"terminals":[{"address":"t9"}]}\n' > "$D/ls.json"
  : > "$D/log"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj'
  assert_not_contains "$(cat "$D/log")" $'\x1frun\x1f' "a live duplicate must not start a second terminal"
  pass "hc: create_task starts an independent labeled terminal and refuses a duplicate"
}

test_create_task_keeps_terminal_only_when_requested() {
  setup_case keep
  printf '{"address":"t9"}\n' > "$D/run.json"
  CASE_HC_KEEP_TASKS=1 hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /worktree /proj' \
    >/dev/null || fail "opted-in create_task must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" $'\x1f--keep\x1f' "an opted-in terminal must pass --keep to hc run"
  pass "hc: create_task passes --keep on opt-in"
}

# expected_hash <sha256-prefix> <cksum-crc-hex>: the suffix this host yields,
# the leading SHA-256 hex where shasum or sha256sum exists, else the POSIX
# cksum CRC in hex. Both constants are precomputed from the exact name.
expected_hash() {
  if command -v shasum >/dev/null 2>&1 || command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$1"
  else
    printf '%s' "$2"
  fi
}

# config/hc-spaces picks the Herdr.app space: absent keeps one space per
# home, `project` gives one per home and project directory (expected hashes
# come from expected_hash on the exact directory name), FM_HC_SPACE pins
# one id over both, comments are ignored, and an unknown or doubled value
# refuses before hc run.
test_create_task_space_follows_hc_spaces() {
  local tag out demo
  setup_case spaces
  printf '{"address":"t9"}\n' > "$D/run.json"
  tag=$(hometag_of)
  demo="fm-$tag-demo-$(expected_hash 2a97516c cbe1a486)"
  mkdir -p "$HOMEDIR/config"
  printf 'project\n' > "$HOMEDIR/config/hc-spaces"
  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /wt/1/demo "/x/projects/My Proj"' >/dev/null \
    || fail "a project-space create_task must succeed"
  out=$(grep $'\x1frun\x1f' "$D/log")
  assert_contains "$out" "herdr.space=fm-$tag-My-Proj-$(expected_hash 87f66ddd ac82c9c1)"$'\x1f' "project mode must name the space after the sanitized project directory plus a hash of its exact name"
  assert_contains "$out" $'--cwd\x1f/wt/1/demo' "the project argument must not change the terminal cwd"
  : > "$D/log"
  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /wt/2 /x/projects/My-Proj' >/dev/null || fail "a second project-space create_task must succeed"
  out=$(grep $'\x1frun\x1f' "$D/log")
  assert_contains "$out" "herdr.space=fm-$tag-My-Proj-$(expected_hash e0b656d0 024a9a99)"$'\x1f' "names that sanitize alike must get different spaces"
  : > "$D/log"
  printf 'home\n' > "$HOMEDIR/config/hc-spaces"
  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /wt /x/projects/demo' >/dev/null || fail "home mode must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "herdr.space=fm-$tag"$'\x1f' "home mode keeps the one home space"
  : > "$D/log"
  printf 'project\n' > "$HOMEDIR/config/hc-spaces"
  FM_HC_SPACE=pinned hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /wt /x/projects/demo' >/dev/null || fail "a pinned space must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "herdr.space=pinned"$'\x1f' "FM_HC_SPACE must win over config/hc-spaces"
  : > "$D/log"
  printf '# group by project\n\n  project  # one space each\n' > "$HOMEDIR/config/hc-spaces"
  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /wt /x/projects/demo' >/dev/null || fail "a commented value must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "herdr.space=$demo"$'\x1f' "comments, blank lines, and surrounding whitespace must be ignored"
  : > "$D/log"
  printf 'per-project\n' > "$HOMEDIR/config/hc-spaces"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /wt /x/projects/demo'
  assert_not_contains "$(cat "$D/log")" $'\x1frun\x1f' "an unknown config/hc-spaces value must not start a terminal"
  printf 'home\nproject\n' > "$HOMEDIR/config/hc-spaces"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /wt /x/projects/demo'
  assert_not_contains "$(cat "$D/log")" $'\x1frun\x1f' "two config/hc-spaces values must not start a terminal"
  pass "hc: config/hc-spaces selects one space per home or per project, FM_HC_SPACE pins it, and a bad value refuses"
}

# make_platform_fakebin <dir>: a `uname` that reports FAKE_UNAME (or fails
# when FAKE_UNAME_FAIL is set) and a `cygpath` that logs its arguments and,
# per FAKE_CYGPATH (ok|fail|empty), prints a Windows bash path, fails, or
# prints nothing. Prepended to PATH, it stands in for the host platform.
make_platform_fakebin() {  # <dir> -> echoes fakebin dir
  local pb="$1/platformbin"
  mkdir -p "$pb"
  cat > "$pb/uname" <<'SH'
#!/usr/bin/env bash
[ -z "${FAKE_UNAME_FAIL:-}" ] || exit 1
printf '%s\n' "${FAKE_UNAME:?}"
SH
  cat > "$pb/cygpath" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_HC_DIR:?}/cygpath.log"
case "${FAKE_CYGPATH:-ok}" in
  ok) printf '%s\n' 'C:\Git\usr\bin\bash.exe' ;;
  empty) : ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$pb/uname" "$pb/cygpath"
  printf '%s\n' "$pb"
}

# expected_run_line <hometag> [program...]: the exact logged `hc run` call for
# task fm-a1 in /proj, with any program appended after the labels.
expected_run_line() {  # <hometag> [program...]
  local tag=$1 a
  shift
  printf 'HC_SESSION=fmtest HC_SOCKET='
  for a in run --bg --json --no-parent --outlive-parent --no-notify --cwd /proj \
    --label firstmate.task=fm-a1 --label "firstmate.home=$tag" \
    --label "herdr.space=fm-$tag" --label "herdr.tab=$tag-fm-a1" "$@"; do
    printf '\x1f%s' "$a"
  done
  printf '\n'
}

# Workers must start in the shell fm-spawn types into: on a native-Windows bash
# (uname MINGW*, MSYS*, CYGWIN*) hc run gets Git Bash as a login shell, while
# every other platform keeps hc's default shell with unchanged arguments.
test_create_task_shell_follows_the_host_platform() {
  local tag pb os want out
  setup_case platform
  printf '{"address":"t9"}\n' > "$D/run.json"
  pb=$(make_platform_fakebin "$D")
  tag=$(hometag_of)
  for os in MINGW64_NT-10.0-26100 MINGW32_NT-10.0 MSYS_NT-10.0-26100 CYGWIN_NT-10.0-26100 \
    Linux Darwin FreeBSD; do
    : > "$D/log"
    rm -f "$D/cygpath.log"
    case "$os" in
      MINGW*|MSYS*|CYGWIN*) want=$(expected_run_line "$tag" 'C:\Git\usr\bin\bash.exe' -l) ;;
      *) want=$(expected_run_line "$tag") ;;
    esac
    out=$(FAKE_UNAME=$os CASE_PATH_PREFIX=$pb hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj')
    assert_equals t9 "$out" "create_task on $os prints the new address"
    assert_equals "$want" "$(grep $'\x1frun\x1f' "$D/log")" "hc run arguments on $os"
    case "$os" in
      MINGW*|MSYS*|CYGWIN*)
        assert_equals "-w /usr/bin/bash" "$(cat "$D/cygpath.log")" "$os resolves Git Bash as a Windows path" ;;
      *) [ ! -e "$D/cygpath.log" ] || fail "$os must not consult cygpath" ;;
    esac
  done
  : > "$D/log"
  out=$(FAKE_UNAME_FAIL=1 CASE_PATH_PREFIX=$pb hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj')
  assert_equals t9 "$out" "create_task without a readable platform prints the new address"
  assert_equals "$(expected_run_line "$tag")" "$(grep $'\x1frun\x1f' "$D/log")" \
    "an unreadable platform keeps hc's default shell"
  pass "hc: create_task starts Git Bash on native-Windows bash and the default shell elsewhere"
}

# A Windows host whose Git Bash path cannot be resolved must refuse before any
# hc call instead of starting hc's default shell or an empty program.
test_create_task_refuses_an_unresolved_git_bash() {
  local pb mode err rc
  setup_case nobash
  printf '{"address":"t9"}\n' > "$D/run.json"
  pb=$(make_platform_fakebin "$D")
  for mode in fail empty; do
    : > "$D/log"
    rc=0
    err=$(FAKE_UNAME=MINGW64_NT-10.0 FAKE_CYGPATH=$mode CASE_PATH_PREFIX=$pb \
      hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj' 2>&1 >/dev/null) || rc=$?
    [ "$rc" -ne 0 ] || fail "an unresolved Git Bash ($mode) must refuse"
    assert_contains "$err" "Git Bash" "the refusal ($mode) names Git Bash"
    assert_equals "" "$(cat "$D/log")" "an unresolved Git Bash ($mode) must not reach hc"
  done
  pass "hc: create_task refuses when Git Bash cannot be resolved on Windows"
}

test_relaunch_adopts_the_surviving_terminal() {
  local tag out rc=0 id=hcre1 wt launch
  setup_case relaunch
  tag=$(FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_source hc; fm_backend_hometag')
  wt="$D/wt"
  fm_git_worktree "$D/project" "$wt" "task-$id"
  wt=$(cd "$wt" && pwd -P)
  jq -n --arg t "fm-$id" --arg h "$tag" --arg w "$wt" '
    {address: "t2", state: "live", labels: {"firstmate.task": $t, "firstmate.home": $h},
     cwd: $w, foreground: {name: "bash", argv: ["bash"], cwd: $w, pid: 1}}' > "$D/t2.json"
  printf '#!/bin/sh\nexit 0\n' > "$FB/claude"
  chmod +x "$FB/claude"
  mkdir -p "$HOMEDIR/state" "$HOMEDIR/data/$id" "$D/user-home"
  printf '# Task\n## Captain%ss intent\nStart again.\n\n## Firstmate spec\nKeep the copy.\n' "'" > "$HOMEDIR/data/$id/brief.md"
  printf 'window=fmtest:t2\nendpoint_task_id=%s\nworktree=%s\nproject=%s\nharness=claude\nkind=scout\nbackend=hc\nhc_session=fmtest\nhc_terminal=t2\n' \
    "$id" "$wt" "$D/project" > "$HOMEDIR/state/$id.meta"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT \
    HOME="$D/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 \
    "$FM_TEST_ROOT/bin/fm-spawn.sh" "$id" --relaunch 2>&1) || rc=$?
  expect_code 0 "$rc" "a relaunch into a surviving hc terminal should succeed"$'\n'"$out"
  assert_grep "hc_session=fmtest" "$HOMEDIR/state/$id.meta" "the record keeps the session"
  assert_grep "hc_terminal=t2" "$HOMEDIR/state/$id.meta" "the record keeps the terminal"
  assert_not_contains "$(cat "$D/log")" $'\x1frun\x1f' "no new terminal may start"
  launch=$(grep -a $'\x1fsend\x1f' "$D/log" | sed -n "s/.*\. '\([^']*launch\.[^']*\.sh\)'.*/\1/p" | tail -1)
  assert_grep "FM_AGENT_LAUNCH=$(sed -n 's/^spawn_gen=//p' "$HOMEDIR/state/$id.meta") " "$launch" \
    "the replacement agent carries the launch mark of its record"
  : > "$D/log"
  rc=0
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT \
    HOME="$D/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 \
    "$FM_TEST_ROOT/bin/fm-spawn.sh" "$id" --relaunch --harness '(claude --version)' 2>&1) || rc=$?
  expect_code 0 "$rc" "a raw command in parentheses should start"$'\n'"$out"
  launch=$(grep -a $'\x1fsend\x1f' "$D/log" | sed -n "s/.*\. '\([^']*launch\.[^']*\.sh\)'.*/\1/p" | tail -1)
  assert_grep "(claude --version)" "$launch" "the launch file holds the raw command"
  assert_no_grep "FM_AGENT_LAUNCH=" "$launch" "no mark may stand before a parenthesis"
  pass "hc: fm-spawn --relaunch starts the replacement in the surviving terminal"
}

test_control_interrupt_delivers_the_harness_keys() {
  local out rc=0 id=hcint1
  setup_case interrupt
  start_agent_process FM_AGENT_LAUNCH=s1
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" 2.1.312 claude "$AGENT_PID"
  write_hc_meta "$id" scout
  out=$(hc_control "$id" interrupt) || rc=$?
  stop_agent_process
  expect_code 0 "$rc" "interrupt on an hc task should succeed"$'\n'"$out"
  assert_contains "$(grep $'\x1fkeys\x1f' "$D/log")" $'keys\x1f--json\x1ft2\x1f--\x1fesc' "interrupt must press Escape on the recorded terminal"
  pass "hc: fm-control interrupt delivers the harness's interrupt key"
}

test_control_leaves_an_agent_without_the_launch_mark() {
  local out rc id=hchand1 mark
  setup_case byhand
  for mark in FM_TEST_UNRELATED=1 FM_AGENT_LAUNCH=s0; do
    start_agent_process "$mark"
    write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" 2.1.312 claude "$AGENT_PID"
    write_hc_meta "$id" scout
    printf 'brief\n' > "$HOMEDIR/data/$id/brief.md"
    for verb in interrupt exit 'relaunch --note again'; do
      rc=0
      # shellcheck disable=SC2086
      out=$(hc_control "$id" $verb) || rc=$?
      expect_code 1 "$rc" "$verb must refuse an agent with $mark"$'\n'"$out"
      assert_contains "$out" "launch mark" "$verb must say why"
    done
    rc=0
    out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
      "$FM_TEST_ROOT/bin/fm-approval-failover.sh" apply "$id" 2>&1) || rc=$?
    expect_code 1 "$rc" "approval failover must refuse an agent with $mark"$'\n'"$out"
    assert_contains "$out" "launch mark" "approval failover must say why"
    assert_absent "$HOMEDIR/config/claude-permission-mode" "a refused failover must not write its setting"
    stop_agent_process
  done
  assert_no_input
  assert_equals "$(cat "$HOMEDIR/data/$id/brief.md")" brief "a refused relaunch must not change the brief"
  pass "hc: an agent without this record's launch mark is neither stopped nor replaced"
}

test_control_finds_the_launch_mark_below_the_foreground_process() {
  local out rc=0 id=hcbelow1
  setup_case below
  command -v setsid >/dev/null 2>&1 || { pass "skipped: the own session needs setsid"; return; }
  env -u FM_AGENT_LAUNCH bash -c 'FM_AGENT_LAUNCH=s1 setsid sleep 60 </dev/null >/dev/null 2>&1 & wait' >/dev/null 2>&1 &
  AGENT_PID=$!
  sleep 0.5
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" 2.1.312 claude "$AGENT_PID"
  write_hc_meta "$id" scout
  out=$(hc_control "$id" interrupt) || rc=$?
  pkill -P "$AGENT_PID" 2>/dev/null || true
  stop_agent_process
  expect_code 0 "$rc" "interrupt must accept an agent with the mark in its own session below the foreground process"$'\n'"$out"
  pass "hc: the launch mark is also found below the foreground process, in another session"
}

test_control_stops_and_starts_nothing_when_the_state_is_not_certain() {
  local out rc id=hcunsure verb
  setup_case unsure
  write_hc_meta "$id" scout
  printf 'brief\n' > "$HOMEDIR/data/$id/brief.md"
  for state in missing unreadable; do
    [ "$state" = missing ] || printf '1\n' > "$D/t2.exit"
    for verb in interrupt exit 'relaunch --note again'; do
      rc=0
      # shellcheck disable=SC2086
      out=$(hc_control "$id" $verb) || rc=$?
      expect_code 1 "$rc" "$verb must refuse a $state terminal"$'\n'"$out"
      assert_contains "$out" "$state" "$verb must name the state"
    done
  done
  assert_no_input
  pass "hc: a missing terminal or a silent core stops and starts nothing"
}

start_silent_core() {  # -> sets CORE_PID
  python3 -c 'import signal, socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(64); signal.pause()' "$D/core.sock" &
  CORE_PID=$!
  local tries=50
  while [ ! -S "$D/core.sock" ] && [ "$tries" -gt 0 ]; do sleep 0.1; tries=$((tries - 1)); done
  kill -STOP "$CORE_PID"
}

stop_silent_core() {
  kill -KILL "$CORE_PID" 2>/dev/null || true
  wait "$CORE_PID" 2>/dev/null || true
}

bounded() {  # <cmd...>
  . "$FM_TEST_ROOT/bin/fm-timeout-lib.sh"
  fm_run_timed 30 "$@"
}

test_a_silent_core_ends_each_command_with_a_reason() {
  local out rc id=hcsilent verb
  command -v python3 >/dev/null 2>&1 || { echo "skip: python3 not found (silent core case)"; return 0; }
  setup_case silent
  write_hc_meta "$id" scout
  printf 'brief\n' > "$HOMEDIR/data/$id/brief.md"
  start_silent_core
  for verb in interrupt exit 'relaunch --note again'; do
    rc=0
    # shellcheck disable=SC2086
    out=$(FM_HC_CALL_TIMEOUT=1 bounded env FAKE_HC_DIR="$D" PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME="$HOMEDIR" \
      FM_ROOT_OVERRIDE="$HOMEDIR" FM_STATE_OVERRIDE="$HOMEDIR/state" FM_DATA_OVERRIDE="$HOMEDIR/data" \
      "$FM_TEST_ROOT/bin/fm-control.sh" "$id" $verb 2>&1) || rc=$?
    expect_code 1 "$rc" "$verb must end when the core does not answer"$'\n'"$out"
    assert_contains "$out" unreadable "$verb must name the state"
  done
  out=$(FM_HC_CALL_TIMEOUT=1 bounded env FAKE_HC_DIR="$D" PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME="$HOMEDIR" \
    FM_ROOT_OVERRIDE="$HOMEDIR" FM_STATE_OVERRIDE="$HOMEDIR/state" FM_DATA_OVERRIDE="$HOMEDIR/data" \
    "$FM_TEST_ROOT/bin/fm-crew-state.sh" "$id" 2>&1) || true
  stop_silent_core
  assert_contains "$out" "backend unreachable" "crew state must say that hc does not answer"
  assert_no_input
  pass "hc: a core that accepts a connection and does not answer ends each command with a reason"
}

test_a_send_without_an_answer_is_unknown_and_is_not_repeated() {
  local tag out
  setup_case slowsend
  tag=$(hometag_of)
  write_terminal "$D" t2 live fm-a1 "$tag" zsh /bin/zsh
  printf '4\n' > "$D/send.delay"
  out=$(FM_HC_CALL_TIMEOUT=1 hc_shell 'fm_backend_hc_send_text_submit fmtest:t2 hello 1 0.4 0' 2>/dev/null)
  assert_equals unknown "$out" "a send that got no answer in time may have been delivered"
  assert_equals 1 "$(grep -c $'\x1fsend\x1f' "$D/log")" "the text must be sent only one time"
  printf '2\n' > "$D/send.delay"
  out=$(FM_HC_CALL_TIMEOUT=1 hc_shell 'fm_backend_hc_send_text_submit fmtest:t2 hello 5 0.4 0' 2>/dev/null)
  assert_equals empty "$out" "a send that waits for a turn keeps its full wait"
  pass "hc: the call limit keeps a requested wait and never sends again"
}

test_a_creation_without_an_answer_says_the_terminal_can_appear() {
  local out rc=0
  setup_case slowrun
  printf '4\n' > "$D/run.delay"
  out=$(FM_HC_CALL_TIMEOUT=1 hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /tmp /tmp/project' 2>&1) || rc=$?
  expect_code 1 "$rc" "a creation without an answer must fail"$'\n'"$out"
  assert_contains "$out" "gave no answer in time" "the message must say why"
  assert_contains "$out" "the terminal can still appear" "the message must say what can happen"
  pass "hc: a creation at the time limit says that the terminal can still appear"
}

test_a_launch_without_an_answer_says_the_agent_can_start() {
  local out rc=0 id=hcslow wt
  setup_case slowlaunch
  write_hc_meta "$id" scout
  wt=$(cd "$D/wt" && pwd -P)
  write_terminal "$D" t2 live "fm-$id" "$(FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT bash -c \
    '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_source hc; fm_backend_hometag')" bash bash
  jq --arg w "$wt" '.cwd = $w | .foreground.cwd = $w' "$D/t2.json" > "$D/t2.tmp" && mv "$D/t2.tmp" "$D/t2.json"
  sed "s|^worktree=.*|worktree=$wt|" "$HOMEDIR/state/$id.meta" > "$D/meta" && mv "$D/meta" "$HOMEDIR/state/$id.meta"
  printf '#!/bin/sh\nexit 0\n' > "$FB/claude"
  chmod +x "$FB/claude"
  mkdir -p "$D/user-home"
  printf '# Task\n## Captain%ss intent\nStart again.\n\n## Firstmate spec\nKeep the copy.\n' "'" > "$HOMEDIR/data/$id/brief.md"
  printf '4\n' > "$D/launch.delay"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT \
    FM_STATE_OVERRIDE="$HOMEDIR/state" FM_DATA_OVERRIDE="$HOMEDIR/data" FM_CONTROL_POLL=0.05 FM_HC_CALL_TIMEOUT=1 \
    HOME="$D/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 \
    "$FM_TEST_ROOT/bin/fm-control.sh" "$id" relaunch --note again 2>&1) || rc=$?
  expect_code 1 "$rc" "a launch without an answer must fail"$'\n'"$out"
  assert_contains "$out" "launch text for fmtest:t2; the agent can still start" "the launch path must say so"
  assert_contains "$out" "no running agent could be confirmed because hc gave no answer in time, so the agent can still start" \
    "the relaunch result must say so"
  pass "hc: a launch at the time limit says that the agent can still start"
}

watch_tick() {
  rm -f "$HOMEDIR/state/.secondmate-liveness-tick"
  # shellcheck disable=SC2016
  FM_STATE_OVERRIDE="$HOMEDIR/state" hc_shell '. "'"$FM_TEST_ROOT"'/bin/fm-watch.sh"
    wake() { :; }
    secondmate_liveness_tick' >/dev/null 2>&1
}

suspension_reports() {
  grep -c "left alone: its agent" "$HOMEDIR/state/.wake-queue" 2>/dev/null || true
}

test_a_suspended_lead_is_reported_once_for_each_suspension() {
  local id=hcleadsusp
  command -v python3 >/dev/null 2>&1 || { echo "skip: python3 not found (suspended lead case)"; return 0; }
  setup_case suspendedlead
  start_terminal_shell 1 || { echo "skip: no agent stand-in (suspended lead case)"; return 0; }
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" bash bash "$SHELL_PID"
  write_hc_meta "$id" secondmate
  watch_tick
  watch_tick
  assert_equals 1 "$(suspension_reports)" "one suspension gives one report"
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" 2.1.312 claude "$SHELL_PID"
  watch_tick
  sleep 1.1
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" bash bash "$SHELL_PID"
  watch_tick
  stop_terminal_shell
  assert_equals 2 "$(suspension_reports)" "a new suspension gives a new report"
  assert_no_input
  pass "hc: a suspended lead is reported one time for each suspension and left alone"
}

start_terminal_shell() {  # <suspended-agent:0|1> -> sets SHELL_PID, JOB_PIDS, PTY_PID
  local standin tries=50
  standin=$(fm_agent_standin "$D/standin") || return 1
  mkdir -p "$D/bin"
  ln -sf "$standin" "$D/bin/claude"
  rm -f "$D/pids"
  # shellcheck disable=SC2016
  python3 -c 'import os, sys
pid, fd = os.forkpty()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
while True:
    try:
        if not os.read(fd, 1024):
            break
    except OSError:
        break' bash -c 'set -m
    jobs=
    FM_AGENT_LAUNCH=s1 sleep 60 & jobs="$jobs $!"
    if command -v setsid >/dev/null 2>&1; then FM_AGENT_LAUNCH=s1 setsid "$2" 60 </dev/null >/dev/null 2>&1 & jobs="$jobs $!"; fi
    if [ "$3" = 1 ]; then
      FM_AGENT_LAUNCH=s1 "$2" 60 & jobs="$jobs $!"
      sleep 0.2
      kill -STOP "$!"
    fi
    sleep 0.2
    printf "%s%s\n" "$$" "$jobs" > "$1"
    sleep 60' _ "$D/pids" "$D/bin/claude" "$1" >/dev/null 2>&1 &
  PTY_PID=$!
  while [ ! -s "$D/pids" ] && [ "$tries" -gt 0 ]; do sleep 0.1; tries=$((tries - 1)); done
  read -r SHELL_PID JOB_PIDS < "$D/pids"
}

stop_terminal_shell() {
  # shellcheck disable=SC2086
  kill -KILL $JOB_PIDS "$SHELL_PID" "$PTY_PID" 2>/dev/null || true
  wait "$PTY_PID" 2>/dev/null || true
}

start_checks() {
  (
    . "$FM_TEST_ROOT/bin/fm-timeout-lib.sh"
    FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT \
      FM_STATE_OVERRIDE="$HOMEDIR/state" FM_DATA_OVERRIDE="$HOMEDIR/data" FM_SSH_BIN="$FB/ssh" TMPDIR=$D \
      HC_SESSION=fmtest FM_BOOTSTRAP_NETWORK=only fm_run_timed "$1" "$FM_TEST_ROOT/bin/fm-bootstrap.sh"
  ) >/dev/null 2>&1
}

test_a_session_start_keeps_the_report_of_a_suspended_lead() {
  local id=hcleadstart mark rc=0
  command -v python3 >/dev/null 2>&1 || { echo "skip: python3 not found (session start case)"; return 0; }
  setup_case suspendedstart
  start_terminal_shell 1 || { echo "skip: no agent stand-in (session start case)"; return 0; }
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" bash bash "$SHELL_PID"
  write_hc_meta "$id" secondmate
  mark="$HOMEDIR/state/.secondmate-suspended-$id"
  printf '#!/bin/sh\nexit 0\n' > "$FB/gh"
  printf '#!/bin/sh\nexec sleep 30\n' > "$FB/ssh"
  chmod +x "$FB/gh" "$FB/ssh"
  printf '%s\n' window=remote:rsm1 kind=secondmate harness=claude remote_host=lab-host remote_backend=herdr \
    remote_target=fm-remote:w1:p1 home=/remote/rsm1-home > "$HOMEDIR/state/rsm1.meta"
  printf -- '- rsm1 - Remote lead (host: lab-host; root: /remote/root; home: /remote/rsm1-home; scope: s; projects: p; added 2026-01-01)\n' \
    > "$HOMEDIR/data/secondmates.md"
  start_checks 10 || rc=$?
  expect_code 124 "$rc" "the start checks must end at their time limit"
  assert_equals 1 "$(suspension_reports)" "the report stays when the start checks end at their time limit"
  mv "$HOMEDIR/state/rsm1.meta" "$D/rsm1.meta"
  watch_tick
  assert_equals 1 "$(suspension_reports)" "a session start and then a watcher check give one report"

  mv "$mark" "$D/mark.first"
  mv "$HOMEDIR/state/.wake-queue" "$D/queue.first"
  mkdir "$HOMEDIR/state/.wake-queue"
  start_checks 60 || fail "the start checks must end"
  assert_absent "$mark" "a report that is not in the wake queue leaves no mark"
  rmdir "$HOMEDIR/state/.wake-queue"
  watch_tick
  start_checks 60 || fail "the start checks must end"
  stop_terminal_shell
  assert_equals 1 "$(suspension_reports)" "a watcher check and then a session start give one report"
  assert_no_input
  pass "hc: a session start keeps the report of a suspended lead and repeats none"
}

test_a_suspended_agent_is_neither_stopped_nor_replaced() {
  local out rc id=hcsusp verb
  command -v python3 >/dev/null 2>&1 || { echo "skip: python3 not found (suspended agent case)"; return 0; }
  setup_case suspended
  start_terminal_shell 1 || { echo "skip: no agent stand-in (suspended agent case)"; return 0; }
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" bash bash "$SHELL_PID"
  write_hc_meta "$id" scout
  printf 'brief\n' > "$HOMEDIR/data/$id/brief.md"
  for verb in interrupt exit 'relaunch --note again'; do
    rc=0
    # shellcheck disable=SC2086
    out=$(hc_control "$id" $verb) || rc=$?
    expect_code 1 "$rc" "$verb must refuse a suspended agent"$'\n'"$out"
    assert_contains "$out" "suspended" "$verb must say why"
    assert_contains "$out" "Type fg" "$verb must say what to do"
  done
  rc=0
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$FM_TEST_ROOT \
    FM_SPAWN_NO_GUARD=1 "$FM_TEST_ROOT/bin/fm-spawn.sh" "$id" --relaunch 2>&1) || rc=$?
  expect_code 1 "$rc" "fm-spawn --relaunch must refuse a suspended agent"$'\n'"$out"
  assert_contains "$out" "Type fg" "fm-spawn --relaunch must say why"
  # shellcheck disable=SC2016
  out=$(hc_shell 'STATE="'"$HOMEDIR/state"'"; . "'"$FM_TEST_ROOT"'/bin/fm-secondmate-liveness-lib.sh"
    fm_secondmate_liveness_probe "$STATE/'"$id"'.meta" '"$id"' poll; printf %s "$FM_SM_LIVE_STATUS"')
  assert_equals alive "$out" "the lead recovery must count a suspended agent as alive"
  : > "$D/read.exit"
  out=$(FAKE_HC_DIR=$D PATH="$FB:$PATH" FM_HC_BIN="$FB/hc" FM_HOME=$HOMEDIR FM_ROOT_OVERRIDE=$HOMEDIR \
    FM_STATE_OVERRIDE="$HOMEDIR/state" FM_DATA_OVERRIDE="$HOMEDIR/data" "$FM_TEST_ROOT/bin/fm-crew-state.sh" "$id" 2>&1) || true
  stop_terminal_shell
  assert_contains "$out" "Type fg" "crew state must not say that a suspended agent is gone"
  assert_no_input
  pass "hc: a suspended agent is neither stopped nor replaced"
}

test_what_an_agent_left_behind_does_not_count_as_an_agent() {
  local out rc=0 id=hcleft
  command -v python3 >/dev/null 2>&1 || { echo "skip: python3 not found (left process case)"; return 0; }
  setup_case leftbehind
  start_terminal_shell 0 || { echo "skip: no agent stand-in (left process case)"; return 0; }
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" bash bash "$SHELL_PID"
  write_hc_meta "$id" scout
  out=$(hc_control "$id" exit) || rc=$?
  stop_terminal_shell
  expect_code 0 "$rc" "a left child or server with the mark must not refuse"$'\n'"$out"
  assert_contains "$out" "already-stopped" "the agent is gone"
  pass "hc: a child or a server with the launch mark does not count as an agent"
}

test_control_interrupt_refuses_a_gone_agent() {
  local out rc=0 id=hcgone
  setup_case gone
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" bash bash
  write_hc_meta "$id" scout
  out=$(hc_control "$id" interrupt) || rc=$?
  expect_code 1 "$rc" "interrupt must refuse a gone agent"$'\n'"$out"
  assert_contains "$out" "there is nothing to interrupt" "the message must say why"
  assert_no_input
  pass "hc: interrupt refuses a terminal whose agent is gone"
}

test_restart_is_refused_for_a_lead_agent_without_the_launch_mark() {
  local id=hclead1 out
  setup_case leadmark
  write_hc_meta "$id" secondmate
  start_agent_process FM_TEST_UNRELATED=1
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" 2.1.312 claude "$AGENT_PID"
  out=$(hc_shell '. "'"$FM_TEST_ROOT"'/bin/fm-control-lib.sh"; . "'"$FM_TEST_ROOT"'/bin/fm-secondmate-restart-lib.sh"
    fm_secondmate_restart_capable "'"$HOMEDIR/state/$id.meta"'" || declare -p FM_SECONDMATE_RESTART_REASON')
  stop_agent_process
  assert_contains "$out" "launch mark" "a lead agent without the mark must not be restarted"
  assert_contains "$out" "Stop that agent in its terminal, then retry" "the refusal must say what to do next"
  start_agent_process FM_AGENT_LAUNCH=s1
  write_terminal "$D" t2 live "fm-$id" "$(hometag_of)" 2.1.312 claude "$AGENT_PID"
  out=$(hc_shell '. "'"$FM_TEST_ROOT"'/bin/fm-control-lib.sh"; . "'"$FM_TEST_ROOT"'/bin/fm-secondmate-restart-lib.sh"
    fm_secondmate_restart_capable "'"$HOMEDIR/state/$id.meta"'" && printf capable')
  stop_agent_process
  assert_equals "$out" capable "a marked lead agent can be restarted"
  pass "hc: only a lead agent with the record's launch mark is restarted"
}

test_foreign_or_unlabeled_terminal_gets_no_input_and_no_close() {
  local tag
  setup_case foreign
  tag=$(hometag_of)
  write_terminal "$D" t3 live fm-other "$tag" zsh /bin/zsh
  write_terminal "$D" t4 live fm-a1 other-home zsh /bin/zsh
  write_terminal "$D" t5 live "" "" zsh /bin/zsh
  expect_refused hc_shell 'fm_backend_send_key hc fmtest:t3 Enter fm-a1'
  expect_refused hc_shell 'fm_backend_send_key hc fmtest:t4 Enter fm-a1'
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t5'
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t4'
  assert_not_contains "$(cat "$D/log")" $'\x1fkeys\x1f' "no key may reach a foreign terminal"
  assert_not_contains "$(cat "$D/log")" $'\x1fkill\x1f' "no foreign terminal may be closed"
  pass "hc: another task's, another home's, or an unlabeled terminal gets no input and no close"
}

test_invalid_session_never_reaches_hc() {
  setup_case session
  expect_refused hc_shell 'fm_backend_hc_cli "" ls'
  expect_refused hc_shell 'fm_backend_send_key hc :t2 Enter'
  assert_equals "$(cat "$D/log" 2>/dev/null)" "" "an empty or malformed session must not call hc"
  pass "hc: an empty session never falls through to the ambient core"
}

# hc 0.1.14 lets an exported HC_SOCKET win over HC_SESSION, so an inherited one
# would send every call to another core.
test_inherited_socket_never_overrides_the_session() {
  setup_case socket
  HC_SOCKET=/elsewhere/other.sock hc_shell 'fm_backend_hc_cli fmtest ls' >/dev/null
  assert_contains "$(cat "$D/log")" "HC_SESSION=fmtest HC_SOCKET="$'\x1f'"ls" "hc must run with HC_SOCKET unset"
  pass "hc: an inherited HC_SOCKET never overrides the session pin"
}

test_agent_state_classifies_foreground_and_absence() {
  local tag out
  setup_case state
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" 2.1.312 claude
  write_terminal "$D" t2 live fm-a1 "$tag" zsh /bin/zsh
  write_terminal "$D" t3 finished fm-a1 "$tag" "" ""
  write_terminal "$D" t4 live fm-a1 "$tag" node node
  write_terminal "$D" t5 live fm-a1 "$tag" "" ""
  printf '1\n' > "$D/t6.exit"
  # shellcheck disable=SC2016 # the inner shell expands it
  out=$(hc_shell 'for a in t1 t2 t3 t4 t5 t6 t7; do printf "%s=%s " $a "$(fm_backend_agent_state hc fmtest:$a)"; done')
  assert_equals "$out" "t1=alive t2=dead t3=missing t4=ambiguous t5=unreadable t6=unreadable t7=missing " \
    "agent_state over claude, shell, finished, other, no foreground, core error, not found"
  pass "hc: agent_state maps foreground, finished, not_found and core errors onto the shared vocabulary"
}

test_agent_state_reads_a_shell_wrappers_group() {
  local tag out wrapper
  setup_case wrapper
  tag=$(hometag_of)
  # A shell wrapper in its own process group, waiting on a harness child.
  set -m
  bash -c '(exec -a claude sleep 30); :' &
  wrapper=$!
  set +m
  write_terminal "$D" t9 live fm-a1 "$tag" bash bash
  jq --argjson p "$wrapper" '.foreground.pid = $p' "$D/t9.json" > "$D/t9.tmp" && mv "$D/t9.tmp" "$D/t9.json"
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -g "$wrapper" -f '^claude' >/dev/null && break; sleep 0.1; done
  out=$(hc_shell 'fm_backend_agent_state hc fmtest:t9')
  kill -- "-$wrapper" 2>/dev/null || true
  wait "$wrapper" 2>/dev/null || true
  assert_equals "$out" alive "a shell wrapper running a harness child is alive"
  pass "hc: agent_state reads a shell wrapper's process group before calling it dead"
}

test_kill_proves_the_terminal_is_gone() {
  local tag
  setup_case kill
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  hc_shell 'fm_backend_kill hc fmtest:t1' || fail "closing a live own terminal must succeed"
  assert_contains "$(cat "$D/log")" $'\x1fkill\x1f--json\x1ft1' "kill must end the program"
  assert_contains "$(cat "$D/log")" $'\x1frm\x1f--json\x1ft1' "kill must remove the terminal"
  hc_shell 'fm_backend_kill hc fmtest:t1' || fail "an already-gone terminal is a silent success"
  write_terminal "$D" t2 live fm-a1 "$tag" zsh /bin/zsh
  touch "$D/rm-sticks"
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t2'
  pass "hc: kill ends and removes the terminal and refuses when it survives"
}

test_kill_refuses_another_tasks_terminal() {
  local tag
  setup_case kill-label
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-other "$tag" zsh /bin/zsh
  write_terminal "$D" t2 live fm-a1 "$tag" zsh /bin/zsh
  expect_refused hc_shell 'fm_backend_kill hc fmtest:t1 "" fm-a1'
  [ -f "$D/t1.json" ] || fail "another task's terminal must stay alive"
  assert_not_contains "$(cat "$D/log")" $'\x1fkill\x1f' "another task's terminal must not be closed"
  hc_shell 'fm_backend_kill hc fmtest:t2 "" fm-a1' || fail "closing the task's own labeled terminal must succeed"
  [ ! -f "$D/t2.json" ] || fail "the task's own terminal must be removed"
  pass "hc: teardown's expected label refuses another task's terminal and closes the matching one"
}

test_capture_and_current_path_read_the_recorded_terminal() {
  local tag out
  setup_case read
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  out=$(hc_shell 'fm_backend_capture hc fmtest:t1 40 fm-a1; fm_backend_visible_capture hc fmtest:t1 fm-a1; fm_backend_hc_current_path fmtest:t1 fm-a1')
  assert_contains "$out" "screen of t1" "capture reads the recorded terminal"
  assert_contains "$out" "/live" "current_path prefers the foreground cwd"
  assert_contains "$(cat "$D/log")" $'read\x1f--lines\x1f40\x1ft1' "capture asks for the requested history"
  assert_contains "$(cat "$D/log")" $'read\x1f--lines\x1f0\x1ft1' "visible capture reads the screen only"
  pass "hc: capture, visible capture, and current path read the recorded terminal"
}

test_endpoint_validation_binds_hc_meta() {
  local meta out
  setup_case meta
  meta="$D/a1.meta"
  printf 'window=fmtest:t4\nendpoint_task_id=a1\nworktree=/wt\nproject=/p\nbackend=hc\nhc_session=fmtest\nhc_terminal=t4\n' > "$meta"
  out=$(bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_validate_task_endpoint "'"$meta"'" a1 && echo "$FM_BACKEND_VALIDATED_BACKEND $FM_BACKEND_VALIDATED_TARGET"')
  assert_equals "$out" "hc fmtest:t4" "a consistent hc record validates to its target"
  printf 'window=fmtest:t5\nendpoint_task_id=a1\nworktree=/wt\nproject=/p\nbackend=hc\nhc_session=fmtest\nhc_terminal=t4\n' > "$meta"
  expect_refused bash -c '. "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"; fm_backend_validate_task_endpoint "'"$meta"'" a1 2>/dev/null'
  pass "hc: endpoint validation requires window to equal hc_session:hc_terminal"
}

# shellcheck disable=SC2016 # the inner shell expands it
test_create_task_scopes_the_shell_into_the_home_slice() {
  local out run
  setup_case limits
  add_systemd_fakes "$D"
  printf '{"address":"t9"}\n' > "$D/run.json"
  mkdir -p "$HOMEDIR/config"
  printf 'memory_high=4G\nmemory_max=5G\ncpu_quota=400%%\ntotal_memory_max=9G\n' > "$HOMEDIR/config/resource-limits"
  out=$(hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj "$FM_HOME"' 2>&1)
  assert_equals "$out" t9 "a scoped create_task prints only the address"
  run=$(grep $'\x1frun\x1f' "$D/log")
  assert_contains "$run" $'\x1f--\x1fsystemd-run\x1f--user\x1f--scope\x1f--quiet\x1f--collect\x1f--slice=fm-main_' "the shell must start in a scope under the home slice"
  assert_contains "$(cat "$D/systemd.log")" "set-property --runtime fm.slice MemoryMax=9G" "the total allowance must go on fm.slice"
  assert_contains "$(cat "$D/systemd.log")" "MemoryHigh=4G MemoryMax=5G CPUQuota=400%" "the home limits must go on the home slice"
  pass "hc: create_task runs the shell in a scope under the home slice with its limits"
}

# shellcheck disable=SC2016 # the inner shell expands it
test_create_task_without_systemd_warns_and_launches_unchanged() {
  local out
  setup_case limits-nosystemd
  add_systemd_fakes "$D"
  printf '1\n' > "$D/sdrun-exit"
  printf '{"address":"t9"}\n' > "$D/run.json"
  mkdir -p "$HOMEDIR/config"
  printf 'memory_max=5G\n' > "$HOMEDIR/config/resource-limits"
  out=$(hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj "$FM_HOME"' 2>&1)
  assert_contains "$out" "warning: systemd user is not available" "a missing systemd user must warn"
  assert_contains "$out" t9 "the terminal must still start"
  assert_not_contains "$(grep $'\x1frun\x1f' "$D/log")" systemd-run "the launch must be unchanged"
  pass "hc: without systemd user, create_task warns and launches unchanged"
}

# shellcheck disable=SC2016 # the inner shell expands it
test_create_task_without_limits_file_touches_no_systemd() {
  setup_case limits-absent
  add_systemd_fakes "$D"
  printf '{"address":"t9"}\n' > "$D/run.json"
  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj "$FM_HOME"' >/dev/null 2>&1 || fail "create_task without limits must succeed"
  [ ! -e "$D/systemd.log" ] || fail "no systemd call may happen without config/resource-limits"
  assert_not_contains "$(grep $'\x1frun\x1f' "$D/log")" systemd-run "the launch must be unchanged"
  pass "hc: a home without config/resource-limits launches unchanged"
}

# shellcheck disable=SC2016 # the inner shell expands it
test_create_task_refuses_an_invalid_limits_file() {
  setup_case limits-invalid
  add_systemd_fakes "$D"
  printf '{"address":"t9"}\n' > "$D/run.json"
  mkdir -p "$HOMEDIR/config"
  printf 'memory_max=lots\n' > "$HOMEDIR/config/resource-limits"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj "$FM_HOME"'
  assert_not_contains "$(cat "$D/log")" $'\x1frun\x1f' "an invalid limits file must start no terminal"
  pass "hc: an invalid config/resource-limits refuses before any terminal starts"
}

test_lead_home_gets_its_own_slice() {
  local lead
  setup_case limits-lead
  add_systemd_fakes "$D"
  printf '{"address":"t9"}\n' > "$D/run.json"
  lead="$D/lead"
  mkdir -p "$lead/config"
  printf 'example\n' > "$lead/.fm-secondmate-home"
  printf 'memory_max=3G\n' > "$lead/config/resource-limits"
  hc_shell 'fm_backend_hc_create_task fmtest fm-example /proj /proj "'"$lead"'"' >/dev/null 2>&1 || fail "a lead create_task must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "--slice=fm-lead_example_" "a lead runs in its own slice"
  pass "hc: a lead home runs in its own slice named after the lead"
}

# shellcheck disable=SC2016 # the inner shell expands it
test_permanent_memory_splits_the_total_allowance() {
  local lead run log
  setup_case limits-allowance
  add_systemd_fakes "$D"
  printf '#!/bin/sh\nexit 0\n' > "$D/fakebin/choom"
  chmod +x "$D/fakebin/choom"
  printf '{"address":"t9"}\n' > "$D/run.json"
  mkdir -p "$HOMEDIR/config"
  printf 'memory_max=5G\ntotal_memory_max=9G\npermanent_memory=2G\n' > "$HOMEDIR/config/resource-limits"
  lead="$D/lead"
  mkdir -p "$lead/config"
  printf 'example\n' > "$lead/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$HOMEDIR" > "$lead/.fm-secondmate-parent"

  hc_shell 'fm_backend_hc_create_task fmtest fm-a1 /proj /proj "$FM_HOME"' >/dev/null 2>&1 || fail "a worker create_task must succeed"
  log=$(cat "$D/systemd.log")
  assert_contains "$log" "set-property --runtime fm.slice MemoryMax=9G" "the total stays on fm.slice"
  assert_contains "$log" "set-property --runtime fm-permanent.slice MemoryMin=2G" "the allowance is protected"
  assert_contains "$log" "set-property --runtime fm-workers.slice MemoryMax=7516192768" "the workers get the total less the allowance"
  assert_contains "$log" "set-property --runtime fm-workers-main_" "the home limits go on the worker slice"
  run=$(grep $'\x1frun\x1f' "$D/log")
  assert_contains "$run" "--slice=fm-workers-main_" "a worker starts in its home worker slice"
  assert_contains "$run" $'\x1fchoom\x1f-n\x1f1000\x1f--\x1f' "a worker starts with a higher OOM score"

  : > "$D/log"
  hc_shell 'fm_backend_hc_create_task fmtest fm-example /proj /proj "'"$lead"'" "" permanent' >/dev/null 2>&1 || fail "a lead create_task must succeed"
  run=$(grep $'\x1frun\x1f' "$D/log")
  assert_contains "$run" $'--slice=fm-permanent.slice\x1f-p\x1fMemoryMin=2G\x1f--\x1f' "a lead starts in the permanent slice"
  assert_not_contains "$run" choom "a permanent agent keeps its OOM score"

  : > "$D/log"
  hc_shell 'fm_backend_hc_create_task fmtest fm-b2 /proj /proj "'"$lead"'"' >/dev/null 2>&1 || fail "a lead's worker create_task must succeed"
  assert_contains "$(grep $'\x1frun\x1f' "$D/log")" "--slice=fm-workers-lead_example_" "a lead's worker reads the root allowance"

  printf 'permanent_memory=1G\n' > "$lead/config/resource-limits"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-c3 /proj /proj "'"$lead"'"'
  rm "$lead/config/resource-limits"
  printf 'total_memory_max=2G\npermanent_memory=2G\n' > "$HOMEDIR/config/resource-limits"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-d4 /proj /proj "$FM_HOME"'
  printf 'permanent_memory=2G\n' > "$HOMEDIR/config/resource-limits"
  expect_refused hc_shell 'fm_backend_hc_create_task fmtest fm-e5 /proj /proj "$FM_HOME"'
  pass "hc: permanent_memory splits the total between permanent agents and workers"
}

test_container_ensure_gates_binary_version_and_generation() {
  local out
  setup_case gate
  out=$(hc_shell 'fm_backend_hc_container_ensure')
  assert_equals "$out" fmtest "container_ensure prints the session after every gate passes"
  : > "$D/log"
  FAKE_HC_VERSION=0.1.9 expect_refused hc_shell 'fm_backend_hc_container_ensure'
  FAKE_HC_VERSION=bogus expect_refused hc_shell 'fm_backend_hc_container_ensure'
  CASE_HC_KEEP_TASKS=1 FAKE_HC_VERSION=0.1.14 expect_refused hc_shell 'fm_backend_hc_container_ensure'
  CASE_HC_KEEP_TASKS=1 FAKE_HC_VERSION=0.1.15 hc_shell 'fm_backend_hc_container_ensure' >/dev/null \
    || fail "hc 0.1.15 must accept kept tasks"
  FAKE_HC_GENERATION=2 expect_refused hc_shell 'fm_backend_hc_container_ensure'
  FAKE_HC_GENERATION=1 hc_shell 'fm_backend_hc_container_ensure' >/dev/null \
    || fail "generation 1 must be accepted"
  assert_contains "$(cat "$D/log")" $'\x1fconnect\x1f' "container_ensure must run the hello handshake"
  pass "hc: container_ensure refuses a misnamed, old, or wrong-generation binary"
}

test_send_text_submit_confirms_through_send_wait() {
  local tag out log
  setup_case submit
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" empty "a started turn confirms the submit"
  log=$(grep $'\x1fsend\x1f' "$D/log")
  assert_contains "$log" $'--wait\x1f--timeout\x1f' "submit must confirm through send --wait"
  assert_contains "$log" $'\x1f--\x1fdeploy now' "the text must arrive after the -- delimiter"
  printf '9\n' > "$D/send.exit"
  printf 'blocked\n' > "$D/send.kind"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1' 2>&1)
  assert_contains "$out" unknown "a blocked terminal is unknown, never forced"
  assert_contains "$out" blocked "the refusal must name the blocked cause"
  printf '11\n' > "$D/send.exit"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" send-failed "a finished terminal is send-failed"
  printf '3\n' > "$D/send.exit"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" send-failed "a missing terminal is send-failed"
  rm -f "$D/send.exit" "$D/send.kind"
  printf '{"started":null,"wait":{"status":"idle","timed_out":true}}\n' > "$D/send.json"
  out=$(hc_shell 'fm_backend_hc_send_text_submit fmtest:t1 "deploy now" 3 0.4 0 fm-a1')
  assert_equals "$out" unknown "a silent program falls back to the composer screen, which cannot prove empty on a plain pane"
  pass "hc: send_text_submit proves the turn through send --wait and never forces a blocked terminal"
}

test_send_delimiters_and_binary_socket_pins() {
  local tag out
  setup_case pins
  tag=$(hometag_of)
  write_terminal "$D" t1 live fm-a1 "$tag" zsh /bin/zsh
  hc_shell 'fm_backend_hc_send_text_line fmtest:t1 "-rf / --force" fm-a1' \
    || fail "send_text_line must accept flag-looking text"
  assert_contains "$(cat "$D/log")" $'send\x1f--json\x1ft1\x1f--\x1f-rf / --force' \
    "flag-looking text must arrive after the -- delimiter"
  out=$(FM_HC_SOCKET=/tmp/pinned.sock hc_shell 'fm_backend_hc_cli fmtest ls'; cat "$D/log")
  assert_contains "$out" "HC_SOCKET=/tmp/pinned.sock" "FM_HC_SOCKET must pin the socket for the call"
  CASE_HC_BIN=/nonexistent/hc expect_refused hc_shell 'fm_backend_hc_cli fmtest ls'
  mkdir -p "$D/pinned"
  cp "$FB/hc" "$D/pinned/hc"
  out=$(CASE_HC_BIN="$D/pinned/hc" hc_shell 'fm_backend_hc_bin')
  assert_equals "$out" "$D/pinned/hc" "FM_HC_BIN must win over an hc on PATH"
  pass "hc: send text is -- delimited, and FM_HC_BIN/FM_HC_SOCKET pin the call"
}

test_required_tool_check_uses_the_adapter_resolver() {
  local out
  setup_case tools
  mkdir -p "$D/core-only" "$D/none"
  cp "$FB/hc" "$D/core-only/herdr-core"
  out=$(env -u FM_HC_BIN PATH="$D/core-only:/usr/bin:/bin" "$BASH" -c '
    . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_required_tool_available hc hc && echo core-only-ok' 2>&1)
  assert_contains "$out" core-only-ok "a herdr-core-only install must satisfy the hc tool check"
  out=$(FM_HC_BIN="$FB/hc" PATH="$D/none:/usr/bin:/bin" "$BASH" -c '
    . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_required_tool_available hc hc && echo pinned-ok' 2>&1)
  assert_contains "$out" pinned-ok "an FM_HC_BIN-only install must satisfy the hc tool check"
  out=$(FM_HC_BIN=/nonexistent/hc PATH="$FB:/usr/bin:/bin" "$BASH" -c '
    . "'"$FM_TEST_ROOT"'/bin/fm-backend.sh"
    fm_backend_required_tool_available hc hc && echo found || echo missing' 2>&1)
  assert_contains "$out" missing "an unusable FM_HC_BIN must report hc missing even with hc on PATH"
  pass "hc: the bootstrap tool check resolves hc exactly as the adapter does"
}

fm_test_run \
  test_hc_is_spawn_capable_and_needs_app_signals \
  test_required_tool_check_uses_the_adapter_resolver \
  test_create_task_is_independent_labeled_and_refuses_duplicates \
  test_create_task_keeps_terminal_only_when_requested \
  test_create_task_space_follows_hc_spaces \
  test_create_task_shell_follows_the_host_platform \
  test_create_task_refuses_an_unresolved_git_bash \
  test_relaunch_adopts_the_surviving_terminal \
  test_control_interrupt_delivers_the_harness_keys \
  test_control_leaves_an_agent_without_the_launch_mark \
  test_control_finds_the_launch_mark_below_the_foreground_process \
  test_control_stops_and_starts_nothing_when_the_state_is_not_certain \
  test_a_silent_core_ends_each_command_with_a_reason \
  test_a_send_without_an_answer_is_unknown_and_is_not_repeated \
  test_a_suspended_agent_is_neither_stopped_nor_replaced \
  test_a_suspended_lead_is_reported_once_for_each_suspension \
  test_a_session_start_keeps_the_report_of_a_suspended_lead \
  test_a_creation_without_an_answer_says_the_terminal_can_appear \
  test_a_launch_without_an_answer_says_the_agent_can_start \
  test_what_an_agent_left_behind_does_not_count_as_an_agent \
  test_control_interrupt_refuses_a_gone_agent \
  test_restart_is_refused_for_a_lead_agent_without_the_launch_mark \
  test_foreign_or_unlabeled_terminal_gets_no_input_and_no_close \
  test_invalid_session_never_reaches_hc \
  test_inherited_socket_never_overrides_the_session \
  test_agent_state_classifies_foreground_and_absence \
  test_agent_state_reads_a_shell_wrappers_group \
  test_kill_proves_the_terminal_is_gone \
  test_kill_refuses_another_tasks_terminal \
  test_capture_and_current_path_read_the_recorded_terminal \
  test_endpoint_validation_binds_hc_meta \
  test_create_task_scopes_the_shell_into_the_home_slice \
  test_create_task_without_systemd_warns_and_launches_unchanged \
  test_create_task_without_limits_file_touches_no_systemd \
  test_create_task_refuses_an_invalid_limits_file \
  test_lead_home_gets_its_own_slice \
  test_permanent_memory_splits_the_total_allowance \
  test_container_ensure_gates_binary_version_and_generation \
  test_send_text_submit_confirms_through_send_wait \
  test_send_delimiters_and_binary_socket_pins
