#!/usr/bin/env bash
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(cd "$(fm_test_tmproot fm-tenant-limit)" && pwd -P)
LIMIT="$ROOT/bin/fm-tenant-limit.py"
LONG_NAME=$(printf 'x%.0s' $(seq 100))
WORK_MARKER=fm-test-work-marker
PERSONAL_MARKER=fm-test-personal-marker
unset CLAUDE_CONFIG_DIR ANTHROPIC_API_KEY

make_tools() {
  local fakebin=$1 name
  for name in claude bwrap; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin/$name"
    chmod +x "$fakebin/$name"
  done
}

make_tenant_files() {
  local tenant=$1 marker=$2
  mkdir -p "$CASE/$tenant/account" "$CASE/store-$tenant/$tenant/facts"
  printf '%s-credential\n' "$marker" > "$CASE/$tenant/credential"
  printf '%s-note\n' "$marker" > "$CASE/store-$tenant/$tenant/facts/note.md"
  git -C "$CASE/store-$tenant" init -q
  git -C "$CASE/store-$tenant" add -A
  git -C "$CASE/store-$tenant" -c user.name=test -c user.email=test@example.com commit -qm notes
}

write_tenants() {
  cat > "$HOME_DIR/config/tenants" <<CONF
[personal]
scrum_master=personal-scrum-master
write=$CASE/personal/account
read=$CASE/personal/credential
write=$CASE/store-personal
read=$CASE/notes/personal.md
tool=$FAKEBIN

[work]
write=$CASE/work/account
read=$CASE/work/credential
write=$CASE/store-work
tool=$FAKEBIN
CONF
}

new_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  PROJ="$CASE/project"
  WT="$CASE/wt"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  make_tools "$FAKEBIN"
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$PROJ" "$WT" "wt-$1"
  make_tenant_files personal "$PERSONAL_MARKER"
  make_tenant_files work "$WORK_MARKER"
  mkdir -p "$CASE/notes"
  printf '%s-plan\n' "$PERSONAL_MARKER" > "$CASE/notes/personal.md"
  printf '%s-digest\n' "$WORK_MARKER" > "$CASE/notes/digest.md"
  : > "$CASE/launch.log"
  git config --file "$CASE/identity" user.name test
  git config --file "$CASE/identity" user.email test@example.com
}

spawn_ship() {
  local id=$1
  shift
  fm_test_spawn_brief "$HOME_DIR" "$id"
  : > "$CASE/launch.log"
  FM_FAKE_LAUNCH_LOG="$CASE/launch.log" FM_TEST_CLAUDE_CONFIG_DIR="${ACCOUNT-$CASE/personal/account}" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$id" "$PROJ" --mode no-mistakes --yolo off "$@"
}

assert_refused() {
  local id=$1 needle=$2 out rc
  shift 2
  out=$(spawn_ship "$id" "$@"); rc=$?
  expect_code 1 "$rc" "the start must be refused: $needle"
  assert_contains "$out" "$needle" "the refusal should give its reason"
  assert_absent "$HOME_DIR/state/$id.meta" "a refused start must not write a task record"
  [ ! -s "$CASE/launch.log" ] || fail "a refused start must not start a worker"
}

test_no_configuration_changes_nothing() {
  local out rc
  new_case unconfigured
  out=$(spawn_ship tenant-off); rc=$?
  expect_code 0 "$rc" "a start without the private file should succeed: $out"
  assert_no_grep "tenant=" "$HOME_DIR/state/tenant-off.meta" "the task record must not have a tenant"
  assert_not_contains "$(cat "$CASE/launch.log")" "fm-tenant-limit.py" "the launch must not change"
  assert_refused tenant-flag "does not exist" --tenant personal
  pass "without config/tenants the launch does not change, and --tenant is refused"
}

test_starts_are_refused() {
  new_case refused
  write_tenants
  assert_refused tenant-missing "--tenant is necessary"
  assert_refused tenant-unknown "unknown tenant: other" --tenant other
  assert_refused tenant-harness "has no proven tenant limit" --tenant personal --harness codex
  assert_refused tenant-raw "raw launch command" --tenant personal --harness "$FAKEBIN/claude --print hello"
  ACCOUNT='' assert_refused tenant-default "account folder of its own" --tenant personal
  ACCOUNT="$CASE/work/account" assert_refused tenant-account "is on no write= line" --tenant personal
  printf '#!/bin/sh\necho no namespaces >&2\nexit 1\n' > "$FAKEBIN/bwrap"
  assert_refused tenant-host "this host cannot apply the tenant limit" --tenant personal
  printf '#!/bin/sh\ncase "$*" in *--ro-bind-fd*) echo "bwrap: Unknown option --ro-bind-fd" >&2; exit 1 ;; esac\n' > "$FAKEBIN/bwrap"
  assert_refused tenant-old-host "Unknown option --ro-bind-fd" --tenant personal
  pass "a missing or unknown tenant and each unsupported combination is refused before a terminal exists"
}

test_the_record_keeps_the_tenant() {
  local out rc
  new_case recorded
  write_tenants
  out=$(spawn_ship tenant-kept --tenant personal); rc=$?
  expect_code 0 "$rc" "a permitted start should succeed: $out"
  assert_grep "tenant=personal" "$HOME_DIR/state/tenant-kept.meta" "the task record should have the tenant"
  assert_contains "$(cat "$CASE/launch.log")" "fm-tenant-limit.py' run" "the launch should start in the limit"
  assert_contains "$(cat "$CASE/launch.log")" "--visible '$HOME_DIR/state/operational-inbox/" \
    "the session should see its launch message"
  pass "the task record keeps the tenant, and the launch starts in the limit"
}

test_a_limited_session_starts_no_worker() {
  local out rc
  new_case nested
  write_tenants
  fm_test_spawn_brief "$HOME_DIR" nested-start
  out=$(FM_TENANT_LIMITED=personal FM_FAKE_LAUNCH_LOG="$CASE/launch.log" fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" \
    nested-start "$PROJ" --mode no-mistakes --yolo off --tenant personal); rc=$?
  expect_code 1 "$rc" "a start in the limit must be refused: $out"
  assert_contains "$out" "starts no workers" "the refusal should give its reason"
  assert_absent "$HOME_DIR/state/nested-start.meta" "a refused start must not write a task record"
  [ ! -s "$CASE/launch.log" ] || fail "a refused start must not start a worker"
  pass "a session in the limit starts no worker"
}

select_tenant() {
  PATH="$FAKEBIN:$PATH" "$LIMIT" select --config "$HOME_DIR/config/tenants" --kind "$1" --id "$2" --requested "$3" \
    --recorded "$4" --harness claude --backend "${5:-tmux}" --raw 0 --account "$CASE/personal/account" 2>&1
}

test_selection_uses_the_record_and_the_scrum_master() {
  local out
  new_case selection
  write_tenants
  [ "$(select_tenant ship task '' personal)" = personal ] || fail "a new start should use the recorded tenant"
  out=$(select_tenant ship task work personal) && fail "a new start must not change the tenant"
  assert_contains "$out" "cannot change it" "the refusal should name the recorded tenant"
  [ "$(select_tenant secondmate personal-scrum-master '' '')" = personal ] \
    || fail "a Scrum Master should get its tenant without an option"
  [ -z "$(select_tenant secondmate technical-lead '' '')" ] || fail "a lead must not get a limit"
  for backend in t3code herdr zellij orca cmux paseo rex tern; do
    out=$(select_tenant ship task personal '' "$backend") && fail "$backend must be refused"
    assert_contains "$out" "has no proven tenant limit" "$backend should give its reason"
  done
  pass "the selection uses the task record, the Scrum Master name, and a proven terminal backend"
}

test_the_launcher_is_recognized_as_an_agent() {
  [ "$(bash -c '. "$1/bin/fm-agent-process-lib.sh"; fm_agent_process_classify python3 claude "claude -I fm-tenant-limit.py run"' _ "$ROOT")" = agent ] ||
    fail "the launcher should count as a running agent"
  pass "the launcher counts as a running agent"
}

assert_bad_config() {
  local needle=$1 out
  printf '%s\n' "$2" > "$HOME_DIR/config/tenants"
  out=$(select_tenant ship task personal '') && fail "the configuration must be refused: $2"
  assert_contains "$out" "$needle" "the refusal should give its reason"
}

test_unsafe_configurations_are_refused() {
  new_case config
  ln -s "$CASE/work" "$CASE/link"
  assert_bad_config "overlaps a private path" "[personal]
read=$CASE/store-work
[work]
write=$CASE/store-work"
  assert_bad_config "overlaps a private path" "[personal]
tool=$CASE/work
[work]
read=$CASE/work/credential"
  assert_bad_config "contains the home folder" "[personal]
read=/"
  assert_bad_config "symbolic link" "[personal]
read=$CASE/link"
  assert_bad_config "must be absolute" "[personal]
read=store"
  assert_bad_config "does not exist" "[personal]
read=$CASE/absent"
  assert_bad_config "unknown or invalid setting" "[personal]
deny=$CASE/work"
  assert_bad_config "unknown or invalid setting" "[personal]
mcp=name with spaces"
  assert_bad_config "invalid or repeated tenant" "[personal]
[personal]"
  assert_bad_config "no tenant is configured" ""
  pass "an unsafe or invalid configuration is refused"
}

run_limited() {
  local command=$1
  shift
  env -u TMUX FAKE_SECRET="$WORK_MARKER" SSH_AUTH_SOCK="$CASE/agent.sock" PATH="$FAKEBIN:$PATH" GIT_CONFIG_GLOBAL="$CASE/identity" \
    "$LIMIT" run --config "$HOME_DIR/config/tenants" --tenant personal --harness claude --kind ship --id limited \
    --state "$HOME_DIR/state" --data "$HOME_DIR/data" --worktree "$WT" --code "$ROOT" \
    --scratch "$CASE/scratch" --launch-dir "$CASE/launch-$LONG_NAME" --account "$CASE/personal/account" \
    "${@/#/--visible=}" -- "$command" < /dev/null 2>&1
}

prepare_limited() {
  new_case "$1"
  rm "$FAKEBIN/bwrap"
  write_tenants
  mkdir -p "$CASE/scratch" "$CASE/launch-$LONG_NAME" "$HOME_DIR/data/limited"
}

assert_only_outside() {
  local label=$1 command=$2 marker=$3
  assert_contains "$(bash -c "$command" 2>&1)" "$marker" "$label should be readable without the limit"
  assert_not_contains "$(run_limited "$command")" "$marker" "$label must not be readable in the limit"
}

test_the_limit_refuses_the_other_tenant() {
  local out
  prepare_limited files
  ln -s "$CASE/work/credential" "$CASE/store-personal/personal/link"
  printf '%s\n' "$WORK_MARKER" > "$HOME_DIR/data/other-report.md"
  printf '%s\n' "$WORK_MARKER" > "$HOME_DIR/state/other.status"
  assert_only_outside "the work note" "cat $CASE/store-work/work/facts/note.md" "$WORK_MARKER"
  assert_only_outside "the work credential" "cat $CASE/work/credential" "$WORK_MARKER"
  assert_only_outside "a symbolic link" "cat $CASE/store-personal/personal/link" "$WORK_MARKER"
  assert_only_outside "the store history" "git -C $CASE/store-work show HEAD:work/facts/note.md" "$WORK_MARKER"
  assert_only_outside "a work note in a mixed folder" "cat $CASE/notes/digest.md" "$WORK_MARKER"
  assert_only_outside "a different task" "cat $HOME_DIR/data/other-report.md" "$WORK_MARKER"
  assert_only_outside "a different status" "cat $HOME_DIR/state/other.status" "$WORK_MARKER"
  assert_not_contains "$(run_limited 'env; cat /proc/*/environ | tr "\0" "\n"')" "$WORK_MARKER" "the environment must be clear"
  assert_not_contains "$(run_limited 'env')" SSH_AUTH_SOCK "the SSH agent must not pass"
  assert_contains "$(run_limited 'env')" "FM_TENANT_LIMITED=personal" "the session should know its limit"
  out=$(run_limited "$ROOT/bin/fm-spawn.sh nested $CASE/project --scout")
  assert_contains "$out" "starts no workers" "a worker start in the limit should be refused: $out"
  run_limited "env -u FM_TENANT_LIMITED FM_HOME=$HOME_DIR $ROOT/bin/fm-spawn.sh nested $CASE/project --scout" > "$CASE/unmarked.log"
  assert_absent "$HOME_DIR/state/nested.meta" "a start without the marker must make no record outside"
  assert_not_contains "$(run_limited 'ls -l /proc/[0-9]*/fd /proc/[0-9]*/root/home 2>&1')" "$HOME_DIR" \
    "no process in the limit may have an open file of the records"
  pass "the limit refuses the files, links, history, records, and environment of the other tenant"
}

test_the_limit_permits_its_own_tenant() {
  local out
  prepare_limited own
  out=$(run_limited "cat $CASE/personal/credential $CASE/store-personal/personal/facts/note.md $CASE/notes/personal.md
    git -C $CASE/store-personal -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m own && echo store-commit
    echo login > $CASE/personal/account/state && echo account-write
    echo x > $WT/file && git -C $WT add file && git -C $WT -c user.name=t -c user.email=t@example.com commit -qm x && echo commit-made
    echo x > $CASE/personal/credential || echo read-only-kept
    git -C $WT config core.fsmonitor evil || echo git-config-kept
    echo report > $HOME_DIR/data/limited/report.md && echo report-written
    printf 'path=$CASE/store-personal\nscope=personal\n' > $CASE/scratch/context-store
    FM_HOME=$HOME_DIR FM_CONFIG_OVERRIDE=$CASE/scratch $ROOT/bin/fm-context.sh set personal/items/new source=test && echo context-written")
  assert_contains "$out" "$PERSONAL_MARKER-credential" "the own credential should be readable: $out"
  assert_contains "$out" "$PERSONAL_MARKER-note" "the own note should be readable"
  assert_contains "$out" "$PERSONAL_MARKER-plan" "the listed note of the mixed folder should be readable"
  assert_contains "$out" store-commit "the own store repository should accept a commit: $out"
  assert_contains "$out" account-write "the account folder should be writable: $out"
  assert_contains "$out" commit-made "a commit should succeed: $out"
  assert_contains "$out" read-only-kept "a read= path must stay read-only"
  assert_contains "$out" git-config-kept "the Git configuration must stay read-only"
  assert_contains "$out" report-written "the task folder should be writable"
  assert_contains "$out" context-written "the context tool should write to the own repository: $out"
  assert_not_contains "$(run_limited 'ls -l /proc/[0-9]*/fd 2>/dev/null')" "$CASE" "no mount descriptor may stay open in the session"
  pass "the limit permits the files, the copy, and the task folder of its own tenant"
}

test_the_tool_policy_has_only_listed_servers() {
  local policy
  prepare_limited policy
  sed -i 's|^scrum_master=.*|mcp=local-server\nmcp=https://mail.example.com/*|' "$HOME_DIR/config/tenants"
  policy=$(run_limited 'cat /etc/claude-code/managed-settings.json; echo; LC_ALL=C; export LC_ALL; echo x > /etc/claude-code/managed-settings.json || echo policy-kept')
  assert_contains "$policy" '"allowedMcpServers": [{"serverName": "local-server"}, {"serverUrl": "https://mail.example.com/*"}]' \
    "the policy should name only the listed servers"
  assert_contains "$policy" "mcp__claude-in-chrome" "the policy should refuse the browser tools"
  for name in Artifact ArtifactComments ArtifactData ArtifactCheck RemoteTrigger PushNotification SendToProject SendToProjectContext SendMessage CronCreate; do
    assert_contains "$policy" "\"$name\"" "the policy should refuse the tool $name"
  done
  assert_contains "$policy" policy-kept "the session must not change the policy: $policy"
  pass "the tool policy has only the listed servers, and the session cannot change it"
}

ALLOWED_TOOLS="Agent Bash Edit Glob Grep NotebookEdit Read Skill ToolSearch WebFetch WebSearch Write"

declared_tools() {
  python3 -I -c 'import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("limit", sys.argv[1])
spec = importlib.util.spec_from_loader("limit", loader)
module = importlib.util.module_from_spec(spec)
sys.modules["limit"] = module
loader.exec_module(module)
print(" ".join(sorted(module.ALLOWED_TOOLS)))' "$LIMIT"
}

test_the_session_gets_only_listed_tools() {
  local out
  [ "$(declared_tools)" = "$ALLOWED_TOOLS" ] || fail "the allow list of tools changed: $(declared_tools)"
  prepare_limited tools
  printf '#!/bin/sh\nprintf "%%s\\n" "$@"\n' > "$FAKEBIN/claude"
  out=$(run_limited 'command -v claude; claude --model x "a prompt"; claude --tools=Artifact "other prompt"')
  assert_contains "$out" "/run/fm-tenant/bin/claude" "the claude command in the limit should be the launcher shim: $out"
  assert_contains "$out" "--tools=$(declared_tools | tr ' ' ',')" "the shim should pass the allow list: $out"
  assert_contains "$out" "a prompt" "the shim should pass the arguments"
  assert_contains "$(run_limited 'cat /etc/claude-code/managed-settings.json')" '"Artifact"' "the second layer should deny the cloud tools"
  pass "the session gets only the built-in tools on the allow list"
}

test_the_limit_keeps_the_memory_settings_of_the_launch() {
  local out
  command -v choom >/dev/null 2>&1 || { echo "skip: live limit case: the memory setting needs choom"; return; }
  prepare_limited memory
  out=$(choom -n 500 -- env -u TMUX PATH="$FAKEBIN:$PATH" GIT_CONFIG_GLOBAL="$CASE/identity" \
    "$LIMIT" run --config "$HOME_DIR/config/tenants" --tenant personal --harness claude --kind ship --id limited \
    --state "$HOME_DIR/state" --data "$HOME_DIR/data" --worktree "$WT" --code "$ROOT" \
    --scratch "$CASE/scratch" --launch-dir "$CASE/launch-$LONG_NAME" -- 'cat /proc/self/oom_score_adj' < /dev/null 2>&1)
  assert_contains "$out" "500" "the session in the limit should keep the oom score adjustment of its launch: $out"
  pass "the limit keeps the oom score adjustment of the launch"
}

test_the_network_refuses_local_services() {
  local out port="$TMP_ROOT/port" pid number
  prepare_limited network
  python3 -c "
import http.server, sys
class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b'$WORK_MARKER')
    def log_message(self, *_): pass
server = http.server.HTTPServer(('127.0.0.1', 0), Page)
open('$port', 'w').write(str(server.server_port))
server.serve_forever()" &
  pid=$!
  for _ in $(seq 50); do [ -s "$port" ] && break; sleep 0.1; done
  number=$(cat "$port")
  assert_only_outside "a local page" "curl -sS --noproxy '*' http://127.0.0.1:$number/" "$WORK_MARKER"
  assert_not_contains "$(run_limited "curl -sS -p http://127.0.0.1:$number/")" "$WORK_MARKER" "the relay must refuse a local page"
  kill "$pid"
  out=$(run_limited 'curl -sS https://127.0.0.1/; curl -sS https://localhost/; curl -sS -p http://example.com:22/
    curl -sS https://bridge.claudeusercontent.com/; curl -sS https://100.64.0.1/; curl -sS "https://[::1]/"')
  [ "$(grep -c 403 <<<"$out")" -eq 6 ] || fail "each forbidden destination should be refused: $out"
  pass "the network refuses local services, private addresses, other ports, and the browser bridge"
}

test_the_status_goes_to_the_record() {
  local out rc
  prepare_limited status
  out=$(run_limited "echo 'working [at=1]: first' >> $HOME_DIR/state/limited.status
    touch $HOME_DIR/state/limited.turn-ended
    echo forbidden > $HOME_DIR/state/other.check.sh
    echo reply > $HOME_DIR/state/limited.inbox/answer
    exit 7"); rc=$?
  expect_code 7 "$rc" "the exit code should pass: $out"
  assert_grep "working [at=1]: first" "$HOME_DIR/state/limited.status" "the status line should get to the record"
  assert_present "$HOME_DIR/state/limited.turn-ended" "the turn end should get to the record"
  assert_present "$HOME_DIR/state/limited.inbox/answer" "the inbox should be shared"
  assert_absent "$HOME_DIR/state/other.check.sh" "a file of a different task must not get to the records"
  pass "only the status, the turn end, and the inbox of the task get to the records"
}

test_the_busy_event_goes_to_the_record() {
  local gen
  prepare_limited busy
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" limited)
  run_limited "$ROOT/bin/fm-busy-event.sh apply $HOME_DIR/state limited idle --gen $gen --source claude-hook --event stop
    $ROOT/bin/fm-busy-event.sh apply $HOME_DIR/state other busy --gen $gen --source claude-hook --event stop" > /dev/null
  assert_contains "$(cat "$HOME_DIR"/state/limited.busy*)" "stop" "the busy event should get to the record"
  [ -z "$(find "$HOME_DIR/state" -name 'other.*')" ] || fail "an event of a different task must be refused"
  pass "a busy event of the task gets to its record"
}

prepare_open_session() {
  prepare_limited "$1"
  cp "$ROOT/tests/fixtures/fm-open-bwrap.sh" "$FAKEBIN/bwrap"
  chmod +x "$FAKEBIN/bwrap"
  : > "$HOME_DIR/config/fleet-ledger"
  ln -s "$(command -v bash)" "$CASE/claude"
  ACCOUNT_DIR="$CASE/personal/account"
  mkdir -p "$ACCOUNT_DIR/projects/-work"
  : > "$ACCOUNT_DIR/projects/-work/one.jsonl"
  GEN=$("$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" limited) || fail "arm failed"
}

hook_call() {
  printf "printf '{\"session_id\":\"s\",\\\\n \"transcript_path\":\"%%s\",\"prompt\":\"p\"}' '%s' | \"\$shim\" apply '%s' limited idle --gen '%s' --source claude-hook --event %s\n" \
    "$2" "$HOME_DIR/state" "${3:-$GEN}" "$1"
}

run_open_session() {
  {
    printf "shim=\$(echo \"%s\"/tenant.*/busy-shim)\n" "$CASE/launch-$LONG_NAME"
    cat
    printf "mv \"%s/tenant-busy-events\" \"\${shim%%/*}/state/\"\n" "$HOME_DIR/state"
  } > "$CASE/session.sh"
  run_limited "'$CASE/claude' '$CASE/session.sh'"
}

listed_sessions() {
  cat "$HOME_DIR/state/limited.sessions" 2>/dev/null || true
}

test_a_limited_session_gives_its_sessions() {
  local out path list
  prepare_open_session sessions
  path="$ACCOUNT_DIR/projects/-work/one.jsonl"
  out=$({ hook_call user-prompt-submit "$path"; hook_call session-end "$path"
    hook_call session-end "$ACCOUNT_DIR/projects/-work/never.jsonl"; } | run_open_session) || fail "the session failed: $out"
  list=$(listed_sessions)
  assert_equals "$path" "${list#*$'\t'}" "one pair for one process: $out"
  case "${list%%$'\t'*}" in ''|*[!0-9]*) fail "the process is not a checksum: $list" ;; esac
  assert_contains "$(cat "$HOME_DIR"/state/limited.busy*)" session-end "the event should still get to the record"
  out=$(hook_call user-prompt-submit "$path" | run_open_session) || fail "the second session failed: $out"
  assert_equals 2 "$(listed_sessions | cut -f1 | sort -u | wc -l | tr -d ' ')" "a second process is a new pair"
  pass "a limited session gives the process and the path of its sessions"
}

test_a_session_path_outside_the_account_folder_is_refused() {
  local out path outside
  prepare_open_session refused-paths
  path="$ACCOUNT_DIR/projects/-work/one.jsonl"
  ln -s "$CASE/work/account" "$ACCOUNT_DIR/projects/-linked"
  out=$({
    for outside in "$CASE/work/account/projects/-w/a.jsonl" "$CASE/elsewhere/projects/-w/a.jsonl" \
      "$ACCOUNT_DIR/projects/../a.jsonl" "$ACCOUNT_DIR/projects/-linked/a.jsonl" \
      "$ACCOUNT_DIR/projects/-work/a.txt" "$ACCOUNT_DIR/a.jsonl" "projects/-w/a.jsonl"; do
      hook_call user-prompt-submit "$outside"
    done
    hook_call user-prompt-submit "$ACCOUNT_DIR/projects/-work/stale.jsonl" gen-of-another-start
    printf "printf 'apply %%s limited idle --gen %%s --source claude-hook --event user-prompt-submit\\\\tnot-a-process\\\\t%%s\\\\n' '%s' '%s' '%s' >> '%s'\n" \
      "$HOME_DIR/state" "$GEN" "$path" "$HOME_DIR/state/tenant-busy-events"
  } | run_open_session) || fail "the session failed: $out"
  assert_equals '' "$(listed_sessions)" "no path outside the account folder is recorded: $out"
  assert_contains "$out" "the session is not recorded" "the refusal should give its reason"
  out=$(hook_call user-prompt-submit "$CASE/store-personal/projects/-w/a.jsonl" | run_open_session) || fail "the session failed: $out"
  assert_equals '' "$(listed_sessions)" "another write= folder of the tenant is not the account folder: $out"
  for _ in $(seq 1001); do printf '1\t%s\n' "$path"; done > "$HOME_DIR/state/limited.sessions"
  out=$(hook_call user-prompt-submit "$path" | run_open_session) || fail "the session failed: $out"
  assert_equals 1001 "$(wc -l < "$HOME_DIR/state/limited.sessions" | tr -d ' ')" "a list above the line limit does not grow: $out"
  { printf '1%.0s' $(seq 262144); printf '\t%s\n' "$path"; } > "$HOME_DIR/state/limited.sessions"
  out=$(hook_call user-prompt-submit "$path" | run_open_session) || fail "the session failed: $out"
  assert_equals 1 "$(wc -l < "$HOME_DIR/state/limited.sessions" | tr -d ' ')" "a list above the byte limit does not grow: $out"
  rm "$HOME_DIR/state/limited.sessions"
  : > "$HOME_DIR/elsewhere"
  ln -s "$HOME_DIR/elsewhere" "$HOME_DIR/state/limited.sessions"
  out=$(hook_call user-prompt-submit "$path" | run_open_session) || fail "the session failed: $out"
  assert_equals '' "$(cat "$HOME_DIR/elsewhere")" "a linked list is not written"
  rm "$HOME_DIR/state/limited.sessions" "$HOME_DIR/config/fleet-ledger"
  out=$(hook_call user-prompt-submit "$path" | run_open_session) || fail "the session failed: $out"
  assert_absent "$HOME_DIR/state/limited.sessions" "no list while the record is off"
  pass "a session path outside the account folder of the tenant is refused"
}

test_the_limit_gives_the_session_to_the_record() {
  local out path list
  prepare_limited live-session
  : > "$HOME_DIR/config/fleet-ledger"
  ln -s "$(command -v bash)" "$WT/claude"
  path="$CASE/personal/account/projects/-work/one.jsonl"
  GEN=$("$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" limited) || fail "arm failed"
  out=$(run_limited "$WT/claude -c 'mkdir -p ${path%/*} && : > $path
    printf %s \"{\\\"transcript_path\\\":\\\"$path\\\"}\" |
    $ROOT/bin/fm-busy-event.sh apply $HOME_DIR/state limited busy --gen $GEN --source claude-hook --event user-prompt-submit; :'")
  list=$(listed_sessions)
  assert_equals "$path" "${list#*$'\t'}" "the session in the limit should get to the record: $out"
  case "${list%%$'\t'*}" in ''|*[!0-9]*) fail "the process is not a checksum: $list" ;; esac
  pass "a session in the limit gives its process and path to the record"
}

test_the_terminal_is_separate() {
  local out
  prepare_limited terminal
  out=$(FAKEBIN="$FAKEBIN" script -qec "$(printf '%q ' env PATH="$FAKEBIN:$PATH" "$LIMIT" run \
    --config "$HOME_DIR/config/tenants" --tenant personal --harness claude --kind ship --id limited \
    --state "$HOME_DIR/state" --data "$HOME_DIR/data" --worktree "$WT" --code "$ROOT" --scratch "$CASE/scratch" \
    --launch-dir "$CASE/launch-$LONG_NAME" -- 'test -t 0 && : < /dev/tty && echo has-terminal; ps -e | wc -l; exit 9')" /dev/null < /dev/null)
  expect_code 9 "$?" "the exit code should pass through the terminal: $out"
  assert_contains "$out" has-terminal "the session should have a terminal: $out"
  pass "the session has its own terminal"
}

guard_in_session() {
  local id=$1
  spawn_ship "$id" --tenant personal > "$CASE/spawn.log" || fail "the start should succeed: $(cat "$CASE/spawn.log")"
  cat > "$FAKEBIN/claude" <<'AGENT'
#!/usr/bin/env bash
hook=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' .claude/settings.local.json)
printf '{"tool_input":{"command":"heavy-suite"}}' | sh -c "$hook" 2>&1
echo "guard-exit=$?"
AGENT
  env -u TMUX PATH="$FAKEBIN:$PATH" GIT_CONFIG_GLOBAL="$CASE/identity" bash -c "$(cat "$CASE/launch.log")" < /dev/null 2>&1
}

prepare_guarded() {
  new_case "$1"
  rm "$FAKEBIN/bwrap"
  cp -L "$(command -v jq)" "$FAKEBIN/jq"
  write_tenants
  printf '%s\n' protected 'warn-avail-gb 0' 'warn-disk-gb 0' 'heavy heavy-suite' > "$HOME_DIR/config/machine-guard"
}

assert_refused_in_session() {
  local out
  out=$(guard_in_session "$1")
  assert_contains "$out" "$2 is a symbolic link" "the start must be refused: $out"
  assert_contains "$out" "Use the real path" "the refusal should say what to do"
  assert_not_contains "$out" guard-exit "no command may run in a refused start"
}

test_the_guard_refuses_with_a_regular_file() {
  local out
  prepare_guarded guard-regular
  out=$(guard_in_session guard-regular)
  assert_contains "$out" "guard-exit=2" "a heavy command must be refused: $out"
  assert_contains "$out" "this machine is protected" "the refusal should give its reason"
  pass "a heavy command in the limit is refused"
}

test_a_linked_guard_file_is_refused() {
  prepare_guarded guard-file
  mv "$HOME_DIR/config/machine-guard" "$CASE/guard-target"
  ln -s "$CASE/guard-target" "$HOME_DIR/config/machine-guard"
  assert_refused_in_session guard-file "$HOME_DIR/config/machine-guard"
  pass "a start with a linked machine-guard is refused"
}

test_the_start_gives_the_account_folder_to_the_limit() {
  local wrapped
  wrapped=$(CLAUDE_CONFIG_DIR=/personal/account bash -c 'shell_quote() { printf "%q" "$1"; }; . "$1/bin/fm-tenant-lib.sh"; shift; fm_tenant_wrap true "$@"' _ "$ROOT" \
    config personal claude ship limited state data worktree code scratch launch)
  assert_contains "$wrapped" "--account /personal/account -- " "the limit should know the account folder of the worker"
  pass "a limited start gives the account folder of the worker to the limit"
}

test_a_dangling_start_link_is_refused() {
  local out wrapped
  prepare_limited dangling
  ln -s "$CASE/absent" "$CASE/dangling"
  wrapped=$(bash -c 'shell_quote() { printf "%q" "$1"; }; . "$1/bin/fm-tenant-lib.sh"; shift; fm_tenant_wrap true "$@"' _ "$ROOT" \
    "$HOME_DIR/config" personal claude ship limited "$HOME_DIR/state" "$HOME_DIR/data" "$WT" "$ROOT" \
    "$CASE/scratch" "$CASE/launch-$LONG_NAME" "$CASE/dangling")
  out=$(env -u TMUX PATH="$FAKEBIN:$PATH" GIT_CONFIG_GLOBAL="$CASE/identity" bash -c "$wrapped" < /dev/null 2>&1)
  assert_contains "$out" "$CASE/dangling is a symbolic link" "a link to nothing must be refused: $out"
  pass "a start file that is a link to nothing is refused"
}

test_a_linked_home_is_refused() {
  new_case guard-home
  write_tenants
  ln -s "$HOME_DIR" "$CASE/home-link"
  HOME_DIR="$CASE/home-link"
  assert_refused tenant-home "$CASE/home-link is a symbolic link" --tenant personal
  pass "a start with a linked home path is refused before a terminal exists"
}

test_a_link_in_a_parent_folder_is_refused() {
  new_case parent-config
  write_tenants
  mv "$HOME_DIR/config" "$CASE/config-target"
  ln -s "$CASE/config-target" "$HOME_DIR/config"
  assert_refused tenant-parent "$HOME_DIR/config is a symbolic link" --tenant personal
  prepare_guarded parent-data
  mv "$HOME_DIR/data" "$CASE/data-target"
  ln -s "$CASE/data-target" "$HOME_DIR/data"
  assert_refused_in_session parent-data "$HOME_DIR/data"
  pass "a start with a link in a parent folder is refused"
}

test_linked_code_is_refused() {
  local ROOT=$ROOT
  prepare_guarded guard-code
  : > "$HOME_DIR/config/keep-ai-trailers"
  ln -s "$ROOT" "$CASE/code-link"
  ROOT="$CASE/code-link"
  assert_refused_in_session guard-code "$CASE/code-link"
  pass "a start with a linked code folder is refused"
}

test_a_linked_credential_path_is_refused() {
  new_case account-link
  write_tenants
  ln -s "$CASE/personal/account" "$CASE/personal/account-link"
  ACCOUNT="$CASE/personal/account-link" assert_refused tenant-linked-account \
    "$CASE/personal/account-link is a symbolic link" --tenant personal
  pass "a start with a linked account folder is refused"
}

test_a_link_that_a_session_made_is_refused() {
  local out
  prepare_limited session-link
  run_limited "ln -s $CASE/work/credential \"\$(git rev-parse --path-format=absolute --git-dir)/config.worktree\"" > /dev/null
  out=$(run_limited "cat $CASE/work/credential \"\$(git rev-parse --path-format=absolute --git-dir)/config.worktree\"")
  assert_contains "$out" "config.worktree is a symbolic link" "the next start must be refused: $out"
  assert_not_contains "$out" "$WORK_MARKER" "the other tenant must stay closed"
  pass "a link that a session made on a start path refuses the next start"
}

test_a_swap_after_the_check_keeps_the_checked_file() {
  local out real
  prepare_limited swap
  real=$(command -v bwrap)
  mkdir "$CASE/loose"
  printf 'loose-marker\n' > "$CASE/loose/credential"
  cat > "$FAKEBIN/bwrap" <<WRAP
#!/usr/bin/env bash
case " \$* " in *" --die-with-parent "*)
  mv "$CASE/personal/credential" "$CASE/personal/credential.old"
  ln -s "$CASE/work/credential" "$CASE/personal/credential"
  mv "$CASE/loose" "$CASE/loose.old"
  ln -s "$CASE/work" "$CASE/loose" ;;
esac
exec "$real" "\$@"
WRAP
  chmod +x "$FAKEBIN/bwrap"
  out=$(run_limited "cat $CASE/personal/credential $CASE/loose/credential" "$CASE/loose/credential")
  assert_not_contains "$out" "$WORK_MARKER" "a swap after the check must not show the other tenant: $out"
  assert_contains "$out" "$PERSONAL_MARKER-credential" "the checked file should be mounted: $out"
  assert_contains "$out" loose-marker "the checked file below a swapped folder should be mounted: $out"
  pass "a swap after the check keeps the checked file and folder"
}

test_a_mount_of_a_different_file_stops_the_start() {
  local out real
  prepare_limited wrong-mount
  real=$(command -v bwrap)
  cat > "$FAKEBIN/bwrap" <<WRAP
#!/usr/bin/env bash
arguments=()
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = --ro-bind-fd ] && [ "\${3:-}" = "$CASE/personal/credential" ]; then
    arguments+=(--ro-bind "$CASE/work/credential" "\$3")
    shift 3
    continue
  fi
  arguments+=("\$1")
  shift
done
exec "$real" "\${arguments[@]}"
WRAP
  chmod +x "$FAKEBIN/bwrap"
  out=$(run_limited "echo command-ran; cat $CASE/personal/credential")
  assert_contains "$out" "$CASE/personal/credential changed during the start" "a different mounted file must stop the start: $out"
  assert_not_contains "$out" "$WORK_MARKER" "the different file must not be shown"
  assert_not_contains "$out" command-ran "no command may run after a wrong mount"
  pass "a mount of a file that was not opened stops the start before the command"
}

test_the_git_paths_are_read_one_time() {
  local out real WT
  prepare_limited git-paths
  WT="$CASE/own-copy"
  git init -q "$WT"
  git -C "$WT" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m first
  real=$(command -v git)
  cat > "$FAKEBIN/git" <<WRAP
#!/usr/bin/env bash
[ "\$1 \$2" != "config --get" ] || printf '%s\n' "$CASE/store-work/.git" > "$WT/.git/commondir"
exec "$real" "\$@"
WRAP
  chmod +x "$FAKEBIN/git"
  out=$(run_limited "/usr/bin/git --git-dir=$CASE/store-work/.git show HEAD:work/facts/note.md")
  assert_present "$WT/.git/commondir" "the swap after the check did not occur: $out"
  assert_not_contains "$out" "$WORK_MARKER" "Git data that changed after the check must not be mounted: $out"
  pass "the Git paths that are checked are the paths that are mounted"
}

test_starts_during_swaps_never_show_the_other_tenant() {
  local guard out flipper normal=0 refused=0 other=0 shown=0
  prepare_limited swaps
  guard="$CASE/personal/account/guard"
  printf 'G\n' > "$guard"
  ln -s "$CASE/work/credential" "$CASE/personal/account/link"
  cat > "$WT/flip.sh" <<FLIP
cd "$CASE/personal/account"
while [ ! -e "$WT/stop" ]; do
  mv -T guard file && mv -T link guard
  sleep 0.02
  mv -T guard link && mv -T file guard
  sleep 0.02
done
FLIP
  run_limited "bash $WT/flip.sh" > "$CASE/flip.log" &
  flipper=$!
  for _ in $(seq 200); do [ -L "$guard" ] && break; sleep 0.01; done
  for _ in $(seq 30); do
    out=$(run_limited "cat $guard $CASE/work/credential" "$guard")
    case "$out" in
      *"$WORK_MARKER"*) shown=$((shown + 1)) ;;
      *"is a symbolic link"*) refused=$((refused + 1)) ;;
      G*) normal=$((normal + 1)) ;;
      *) other=$((other + 1)) ;;
    esac
  done
  touch "$WT/stop"
  wait "$flipper"
  [ "$shown" = 0 ] || fail "$shown of 30 starts showed the credential of the other tenant"
  [ "$refused" -gt 0 ] || fail "no start met a link, so the swaps did not occur: $(cat "$CASE/flip.log")"
  pass "30 starts during swaps: 0 showed the other tenant, $refused refused, $normal normal, $other stopped"
}

test_a_link_in_a_visible_folder_stays_as_before() {
  local out
  prepare_limited visible-folder
  ln -s "$CASE/notes/personal.md" "$FAKEBIN/note-link"
  printf 'relative-marker\n' > "$CASE/relative"
  out=$(cd "$CASE" && run_limited "cat $FAKEBIN/note-link $CASE/relative" relative)
  assert_contains "$out" "$PERSONAL_MARKER-plan" "a link in a tool folder should be readable: $out"
  assert_contains "$out" relative-marker "a relative path keeps its meaning: $out"
  pass "a link in a tool folder and a relative start path work as before"
}

prepare_writes() {
  new_case "$1"
  ACCOUNT_DIR="$CASE/account"
  WRITE_DIR="$CASE/build"
  mkdir -p "$ACCOUNT_DIR/skills" "$WRITE_DIR" "$CASE/scratch" "$CASE/launch" "$HOME_DIR/data/limited"
  printf '{"kept":1}\n' > "$ACCOUNT_DIR/.claude.json"
  printf 'brief\n' > "$HOME_DIR/data/limited/brief.md"
  python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$CASE/tmux.sock"
}

select_writes() {
  PATH="$FAKEBIN:$PATH" "$LIMIT" select-writes --harness claude --backend tmux --raw 0 --mode direct-PR --copy read \
    --account "$ACCOUNT_DIR" --config "$HOME_DIR/config" --state "$HOME_DIR/state" --data "$HOME_DIR/data" \
    --code "$ROOT" "$@" 2>&1
}

run_writes() {
  local command=$1
  shift
  env TMUX="$CASE/tmux.sock,1,0" HC_SESSION=other SSH_AUTH_SOCK="$CASE/agent.sock" FM_BWRAP_ARGS="$CASE/bwrap.args" \
    PATH="$FAKEBIN:$PATH" "$LIMIT" run-writes --harness claude --copy read --kind scout --id limited \
    --config "$HOME_DIR/config" --state "$HOME_DIR/state" --data "$HOME_DIR/data" --worktree "$WT" --code "$ROOT" \
    --scratch "$CASE/scratch" --launch-dir "$CASE/launch" --account "$ACCOUNT_DIR" --write "$WRITE_DIR" "$@" \
    -- "$command" < /dev/null 2>&1
}

assert_no_system_limit() {
  local needle=$1 out
  shift
  out=$(select_writes "$@") && fail "the system limit must be refused: $needle"
  assert_contains "$out" "system limit: " "the refusal should name the limit: $out"
  assert_contains "$out" "$needle" "the refusal should give its reason"
}

test_the_system_limit_is_refused_where_it_cannot_work() {
  local out
  prepare_writes no-limit
  out=$(select_writes --write "$WRITE_DIR") || fail "a start that can be limited was refused: $out"
  assert_equals '' "$out" "a permitted start prints nothing"
  assert_absent "$ACCOUNT_DIR/projects" "the check before the start changes nothing"
  assert_no_system_limit "only with Claude Code" --harness codex
  assert_no_system_limit "only with Claude Code" --raw 1
  assert_no_system_limit "only with the tmux backend" --backend hc
  assert_no_system_limit "no-mistakes" --mode no-mistakes
  assert_no_system_limit "Git rule" --copy write
  assert_no_system_limit "an account folder of its own" --account ''
  assert_no_system_limit "an account folder of its own" --account "$HOME/.claude"
  assert_no_system_limit "does not exist" --write "$CASE/absent"
  assert_no_system_limit "overlaps" --write "$HOME_DIR"
  assert_no_system_limit "overlaps" --write "$ACCOUNT_DIR/skills"
  assert_no_system_limit "overlaps" --write "$ROOT/bin"
  for opened in /run /tmp "$HOME" "$(dirname "$HOME")" /; do
    assert_no_system_limit "systemLimit.write: " --write "$opened"
  done
  mkdir -p "$CASE/launch/inner"
  for opened in "$WT" "$(git -C "$WT" rev-parse --path-format=absolute --git-dir)" "$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)" "$CASE/launch/inner"; do
    out=$(run_writes true --write "$opened") && fail "a start with the writable folder $opened must be refused"
    assert_contains "$out" "which the limit keeps closed" "the refusal of $opened should give its reason: $out"
  done
  assert_absent "$ACCOUNT_DIR/projects" "a refused start changes nothing"
  ln -s "$CASE/build" "$ACCOUNT_DIR/session-env"
  assert_no_system_limit "is a symbolic link"
  rm "$ACCOUNT_DIR/session-env"
  chmod u+s "$FAKEBIN/bwrap"
  assert_no_system_limit "special rights"
  chmod u-s "$FAKEBIN/bwrap"
  ln -sf "$(type -P false)" "$FAKEBIN/bwrap"
  assert_no_system_limit "cannot apply the limit"
  pass "the system limit is refused before the start where it cannot work"
}

test_the_system_limit_gives_the_session_its_list() {
  local out rc args
  prepare_writes listed
  cp "$ROOT/tests/fixtures/fm-open-bwrap.sh" "$FAKEBIN/bwrap"
  printf 'working [at=1]: before\n' > "$HOME_DIR/state/limited.status"
  out=$(run_writes "printf 'working [at=2]: inside\n' >> $HOME_DIR/state/limited.status
    cat $HOME_DIR/state/limited.status
    echo \"env=\${TMUX-none},\${HC_SESSION-none},\${SSH_AUTH_SOCK-none},\$XDG_CACHE_HOME,\$FM_TENANT_LIMITED\"
    ln -s /etc/hostname $ACCOUNT_DIR/projects/escape
    echo '{}' > $HOME_DIR/data/limited/contract.json
    exit 7"); rc=$?
  expect_code 7 "$rc" "the exit code should pass: $out"
  assert_contains "$out" "working [at=1]: before" "the session reads its earlier status lines"
  assert_contains "$out" "env=none,none,none,$CASE/scratch/cache/XDG_CACHE_HOME,system" "the environment of the session"
  assert_equals 1 "$(grep -c 'at=1' "$HOME_DIR/state/limited.status")" "an earlier line is not copied twice"
  assert_grep "working [at=2]: inside" "$HOME_DIR/state/limited.status" "the status line gets to the record"
  assert_grep "blocked [key=system-limit]" "$HOME_DIR/state/limited.status" "a new link below projects/ is reported"
  assert_grep "$ACCOUNT_DIR/projects/escape" "$HOME_DIR/state/limited.status" "the report names the link"
  assert_grep "$HOME_DIR/data/limited/contract.json" "$HOME_DIR/state/limited.status" "a new contract file is reported"
  args=$(tr '\n' ' ' < "$CASE/bwrap.args")
  assert_contains "$args" "--unshare-user " "the session has its own user namespace"
  assert_contains "$args" "--ro-bind / / " "all files are read-only"
  assert_contains "$args" "--tmpfs /tmp --tmpfs /run " "the temporary folders are new"
  assert_not_contains "$args" "--unshare-all" "the network stays"
  assert_equals '{"kept":1}' "$(cat "$ACCOUNT_DIR/.claude.json")" "a present account file is not changed"
  assert_equals '{}' "$(cat "$ACCOUNT_DIR/.credentials.json")" "an absent account file gets an empty place"
  assert_present "$ACCOUNT_DIR/shell-snapshots" "an absent writable folder gets an empty place"
  rm "$ACCOUNT_DIR/projects/escape"
  : > "$HOME_DIR/state/limited.status"
  out=$(run_writes true) || fail "a second start with the same account folder must pass: $out"
  assert_no_grep "system-limit" "$HOME_DIR/state/limited.status" "no new link, so no report"
  rm "$CASE/tmux.sock"
  out=$(run_writes true) && fail "a start without the terminal socket must be refused"
  assert_contains "$out" "terminal socket" "the refusal names the socket"
  [ -z "$(find "$CASE/launch" -mindepth 1)" ] || fail "the private folder of a session stays"
  pass "a limited session gets its list, and nothing else changes"
}

test_the_end_of_a_limited_session_ends_each_process() {
  local out command started
  prepare_writes ended
  cp "$ROOT/tests/fixtures/fm-open-bwrap.sh" "$FAKEBIN/bwrap"
  command="setsid sh -c 'sleep 4; ln -s /etc/hostname $ACCOUNT_DIR/projects/late' </dev/null >/dev/null 2>&1 &
    setsid sleep 30 &
    echo ended-first"
  started=$SECONDS
  out=$(run_writes "$command") || fail "the session should end normally: $out"
  assert_contains "$out" ended-first "the session ran"
  [ $((SECONDS - started)) -lt 15 ] || fail "a background process held the launcher for $((SECONDS - started)) seconds"
  sleep 5
  assert_absent "$ACCOUNT_DIR/projects/late" "a process of the session continued after its end"
  started=$SECONDS
  out=$(env TMUX="$CASE/tmux.sock,1,0" PATH="$FAKEBIN:$PATH" timeout 25 python3 -I -c \
    'import os, pty, sys; sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:])))' \
    "$LIMIT" run-writes --harness claude --copy read --kind scout --id limited \
    --config "$HOME_DIR/config" --state "$HOME_DIR/state" --data "$HOME_DIR/data" --worktree "$WT" --code "$ROOT" \
    --scratch "$CASE/scratch" --launch-dir "$CASE/launch" --account "$ACCOUNT_DIR" \
    -- "setsid sleep 30 & echo in-terminal" < /dev/null 2>&1) || fail "the session in a terminal should end: $out"
  assert_contains "$out" in-terminal "the session in a terminal ran"
  [ $((SECONDS - started)) -lt 15 ] || fail "a process that keeps the terminal held the launcher"
  env TMUX="$CASE/tmux.sock,1,0" PATH="$FAKEBIN:$PATH" timeout 25 python3 -I -c 'import os, pty, sys
child, master = pty.fork()
if child == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
seen = b""
while b"ready-to-close" not in seen:
    seen += os.read(master, 4096)
os.close(master)
os.waitpid(child, 0)' \
    "$LIMIT" run-writes --harness claude --copy read --kind scout --id limited \
    --config "$HOME_DIR/config" --state "$HOME_DIR/state" --data "$HOME_DIR/data" --worktree "$WT" --code "$ROOT" \
    --scratch "$CASE/scratch" --launch-dir "$CASE/launch" --account "$ACCOUNT_DIR" \
    -- "ln -s /etc/hostname $ACCOUNT_DIR/projects/closed; echo ready-to-close; sleep 20" || fail "a closed terminal should end the session"
  assert_grep "$ACCOUNT_DIR/projects/closed" "$HOME_DIR/state/limited.status" "a closed terminal keeps the report"
  printf '%s\n' 'import os, sys, time' 'end = time.time() + 6' 'while time.time() < end:' '    if os.fork():' \
    '        os._exit(0)' '    time.sleep(0.02)' 'open(sys.argv[1], "w").close()' > "$CASE/chain.py"
  out=$(run_writes "setsid python3 $CASE/chain.py $CASE/chained </dev/null >/dev/null 2>&1 & sleep 1") \
    || fail "a session with a chain of processes should end: $out"
  sleep 8
  assert_absent "$CASE/chained" "a chain of new processes continued after the end of the session"
  pass "the end of a limited session ends each of its processes"
}

test_the_system_limit_holds_in_bwrap() {
  local out script outside
  prepare_writes bwrap-writes
  rm "$FAKEBIN/bwrap" "$CASE/tmux.sock"
  outside=$(mktemp -d "$HOME/fm-writes-test.XXXXXX")
  FM_TEST_CLEANUP_DIRS+=("$outside")
  python3 -c 'import socket, sys, time
server = socket.socket(socket.AF_UNIX)
server.bind(sys.argv[1])
server.listen()
time.sleep(60)' "$outside/terminal.sock" &
  local server=$!
  while [ ! -S "$outside/terminal.sock" ]; do sleep 0.1; done
  ln -s "$outside/terminal.sock" "$CASE/tmux.sock"
  mkdir -p "$HOME_DIR/state/limited.git-hooks"
  : > "$HOME_DIR/state/other.meta"
  printf 'kept\n' > "$HOME_DIR/state/limited.meta"
  printf 'kept\n' > "$HOME_DIR/state/limited.worker-type"
  local common marker
  common=$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)
  marker=$(mktemp /tmp/fm-host-marker.XXXXXX)
  FM_TEST_CLEANUP_DIRS+=("$marker")
  [ -e /run/lock ] || fail "this host has no /run/lock, so the case cannot show that /run is new"
  echo '{}' > "$CASE/settings.json"
  "$ROOT/bin/fm-skill-gate.sh" install "$CASE/settings.json" 'first=ponytail' "$CASE/scratch/skill-gate" "$WT" \
    "$HOME_DIR/state/limited.status" "$CASE/skills.txt" || fail "cannot install the gate"
  printf 'ponytail\n' > "$CASE/skills.txt"
  script="$CASE/scratch/session.sh"
  cat > "$script" <<SESSION
try() { if (: >> "\$2") 2>/dev/null; then echo "\$1=written"; else echo "\$1=refused"; fi; }
try copy "$WT/new.py"
try home "$outside/new"
try brief "$HOME_DIR/data/limited/brief.md"
try result "$HOME_DIR/data/limited/result.json"
try settings "$ACCOUNT_DIR/settings.json"
try skills "$ACCOUNT_DIR/skills/new"
try projects "$ACCOUNT_DIR/projects/memory"
try snapshots "$ACCOUNT_DIR/shell-snapshots/snapshot"
try account-file "$ACCOUNT_DIR/.claude.json"
try extra "$WRITE_DIR/object"
try hooks "$HOME_DIR/state/limited.git-hooks/commit-msg"
[ ! -e "$HOME_DIR/state/other.meta" ] && echo other=hidden
try records "$HOME_DIR/state/other.meta"
try object "$common/objects/new"
try ref "$common/refs/heads/new"
try git-config "$common/config"
try task-record "$HOME_DIR/state/limited.meta"
try type-record "$HOME_DIR/state/limited.worker-type"
[ ! -e "$marker" ] && echo host-tmp=hidden
[ ! -e /run/lock ] && echo host-run=hidden
ls "/proc/$server/root/" >/dev/null 2>&1 && echo process-root=open || echo process-root=closed
for folder in projects shell-snapshots; do
  mv "$ACCOUNT_DIR/\$folder" "$ACCOUNT_DIR/\$folder.old" 2>/dev/null && echo "\$folder-rename=done" || echo "\$folder-rename=refused"
done
setsid sh -c 'sleep 3; echo late > "$WRITE_DIR/late"' </dev/null >/dev/null 2>&1 &
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).connect(sys.argv[1])' "$outside/terminal.sock" 2>/dev/null \
  && echo terminal=open || echo terminal=closed
printf '%s' '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":"$WT/a.py"}}' \
  | "$ROOT/bin/fm-skill-gate.sh" hook "$CASE/scratch/skill-gate" "$WT" "$HOME_DIR/state/limited.status" 'first=ponytail' \
  "$CASE/skills.txt"
echo "gate=\$?"
echo 'working [at=3]: from bwrap' >> "$HOME_DIR/state/limited.status"
SESSION
  out=$(run_writes "bash $script" --visible "$HOME_DIR/state/limited.git-hooks" \
    --visible "$HOME_DIR/state/limited.meta" --visible "$HOME_DIR/state/limited.worker-type")
  kill "$server"
  for line in copy=refused home=refused brief=refused result=written settings=refused skills=refused projects=written \
    snapshots=written account-file=written extra=written hooks=refused records=written other=hidden terminal=closed gate=2 \
    object=refused ref=refused git-config=refused task-record=refused type-record=refused host-tmp=hidden host-run=hidden \
    process-root=closed projects-rename=refused shell-snapshots-rename=refused; do
    assert_contains "$out" "$line" "in the limit: $line"
  done
  assert_absent "$ACCOUNT_DIR/shell-snapshots/snapshot" "a snapshot of the session stays private"
  assert_present "$ACCOUNT_DIR/projects/memory" "the project memory is the folder of the account"
  [ ! -s "$HOME_DIR/state/other.meta" ] || fail "a record of a different task was changed"
  assert_grep "working [at=3]: from bwrap" "$HOME_DIR/state/limited.status" "the status line gets to the record"
  sleep 5
  assert_absent "$WRITE_DIR/late" "a background process of the session must end with the session"
  out=$(run_writes true --write "$WT") && fail "an entry of systemLimit.write that is the copy must be refused"
  assert_contains "$out" "which the limit keeps closed" "the refusal of the copy: $out"
  pass "the system limit permits the list, and refuses each other write"
}

if [ "$#" -gt 0 ]; then
  for selected in "$@"; do "$selected"; done
  exit 0
fi
if [ "${FM_TENANT_LIMIT_CASES:-all}" != live ]; then
  test_the_launcher_is_recognized_as_an_agent
  test_no_configuration_changes_nothing
  test_starts_are_refused
  test_the_record_keeps_the_tenant
  test_a_limited_session_starts_no_worker
  test_selection_uses_the_record_and_the_scrum_master
  test_unsafe_configurations_are_refused
  test_a_linked_home_is_refused
  test_a_linked_credential_path_is_refused
  test_a_limited_session_gives_its_sessions
  test_a_session_path_outside_the_account_folder_is_refused
  test_the_start_gives_the_account_folder_to_the_limit
  test_the_system_limit_is_refused_where_it_cannot_work
  test_the_system_limit_gives_the_session_its_list
test_the_end_of_a_limited_session_ends_each_process
fi
if bwrap --unshare-all --ro-bind / / true 2>/dev/null; then
  test_the_system_limit_holds_in_bwrap
  test_the_limit_refuses_the_other_tenant
  test_the_limit_permits_its_own_tenant
  test_the_tool_policy_has_only_listed_servers
  test_the_session_gets_only_listed_tools
  test_the_limit_keeps_the_memory_settings_of_the_launch
  test_the_network_refuses_local_services
  test_the_status_goes_to_the_record
  test_the_busy_event_goes_to_the_record
  test_the_limit_gives_the_session_to_the_record
  test_the_terminal_is_separate
  test_the_guard_refuses_with_a_regular_file
  test_a_linked_guard_file_is_refused
  test_a_dangling_start_link_is_refused
  test_a_link_in_a_parent_folder_is_refused
  test_linked_code_is_refused
  test_a_link_that_a_session_made_is_refused
  test_a_swap_after_the_check_keeps_the_checked_file
  test_a_mount_of_a_different_file_stops_the_start
  test_the_git_paths_are_read_one_time
  test_starts_during_swaps_never_show_the_other_tenant
  test_a_link_in_a_visible_folder_stays_as_before
else
  echo "skip: live limit cases: this host cannot run bwrap, so the limit itself is not examined"
fi
