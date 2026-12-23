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
    --scratch "$CASE/scratch" --launch-dir "$CASE/launch-$LONG_NAME" \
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
    FM_HOME=$HOME_DIR FM_CONFIG_OVERRIDE=$CASE/scratch $ROOT/bin/fm-context.sh set personal/facts/new source=test && echo context-written")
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
  command -v choom >/dev/null 2>&1 || { pass "skipped: the memory setting needs choom"; return; }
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

assert_heavy_refused() {
  local out
  out=$(guard_in_session "$1")
  assert_contains "$out" "guard-exit=2" "a heavy command must be refused with $2: $out"
  assert_contains "$out" "this machine is protected" "the refusal should give its reason with $2"
}

test_the_guard_refuses_with_a_regular_file() {
  prepare_guarded guard-regular
  assert_heavy_refused guard-regular "a regular machine-guard"
  pass "a heavy command in the limit is refused"
}

test_the_guard_refuses_with_a_linked_file() {
  prepare_guarded guard-file
  mv "$HOME_DIR/config/machine-guard" "$CASE/guard-target"
  ln -s "$CASE/guard-target" "$HOME_DIR/config/machine-guard"
  assert_heavy_refused guard-file "a linked machine-guard"
  pass "a heavy command in the limit is refused with a linked machine-guard"
}

test_the_guard_refuses_with_a_linked_home() {
  prepare_guarded guard-home
  ln -s "$HOME_DIR" "$CASE/home-link"
  HOME_DIR="$CASE/home-link"
  assert_heavy_refused guard-home "a linked home path"
  pass "a heavy command in the limit is refused with a linked home path"
}

test_the_guard_refuses_with_linked_code() {
  local ROOT=$ROOT
  prepare_guarded guard-code
  : > "$HOME_DIR/config/keep-ai-trailers"
  ln -s "$ROOT" "$CASE/code-link"
  ROOT="$CASE/code-link"
  assert_heavy_refused guard-code "a linked code folder"
  pass "a heavy command in the limit is refused with a linked code folder"
}

test_a_link_cannot_show_a_different_file() {
  local out
  prepare_limited linked-visible
  ln -s "$CASE/work/credential" "$CASE/operator-link"
  out=$(run_limited "cat $CASE/operator-link" "$CASE/operator-link")
  assert_contains "$out" "overlaps a private path of tenant work" "a link to the other tenant must be refused: $out"
  assert_not_contains "$out" "$WORK_MARKER" "the other tenant must stay closed"
  ln -s "$CASE/notes/digest.md" "$CASE/personal/account/guard"
  ln -s "$CASE/personal/account/guard" "$CASE/chain-link"
  for path in "$CASE/personal/account/guard" "$CASE/chain-link"; do
    out=$(run_limited "cat $path" "$path")
    assert_contains "$out" "a session can change the link" "a link in a write= folder must be refused: $out"
    assert_not_contains "$out" "$WORK_MARKER" "a file on no list must stay closed"
  done
  ln -s "$CASE/notes/personal.md" "$CASE/operator-note"
  out=$(run_limited "cat $CASE/operator-note; test -e $CASE/notes/digest.md || echo digest-closed" "$CASE/operator-note")
  assert_contains "$out" "$PERSONAL_MARKER-plan" "a link that no session can change should be readable: $out"
  assert_contains "$out" digest-closed "no additional file must be visible"
  printf 'relative-marker\n' > "$CASE/relative"
  out=$(cd "$CASE" && run_limited "cat $CASE/relative" relative)
  assert_contains "$out" relative-marker "a relative path keeps its meaning: $out"
  pass "a link that a session can change, or that goes to the other tenant, is refused"
}

test_a_link_in_a_visible_folder_still_starts() {
  local out
  prepare_limited visible-folder
  printf 'file-marker\n' > "$CASE/target"
  mkdir "$CASE/folder"
  printf 'folder-marker\n' > "$CASE/folder/file"
  ln -s "$CASE/target" "$FAKEBIN/file-link"
  ln -s "$CASE/folder" "$FAKEBIN/folder-link"
  ln -s "$FAKEBIN/file-link" "$CASE/outer-link"
  for path in "$FAKEBIN/file-link" "$FAKEBIN/folder-link/file" "$CASE/outer-link"; do
    out=$(run_limited "cat $path" "$path")
    assert_contains "$out" -marker "a link in a visible folder should be readable: $out"
  done
  pass "a link in a folder that the session already sees stays readable"
}

test_the_busy_event_goes_to_the_record_with_linked_code() {
  local gen
  prepare_limited busy-code
  ln -s "$ROOT" "$CASE/code-link"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$HOME_DIR/state" limited)
  local ROOT="$CASE/code-link"
  run_limited "$ROOT/bin/fm-busy-event.sh apply $HOME_DIR/state limited idle --gen $gen --source claude-hook --event stop" > /dev/null
  assert_contains "$(cat "$HOME_DIR"/state/limited.busy*)" "stop" "the busy event should get to the record"
  pass "a busy event gets to its record with a linked code folder"
}

if [ "$#" -gt 0 ]; then
  for selected in "$@"; do "$selected"; done
  exit 0
fi
test_the_launcher_is_recognized_as_an_agent
test_no_configuration_changes_nothing
test_starts_are_refused
test_the_record_keeps_the_tenant
test_a_limited_session_starts_no_worker
test_selection_uses_the_record_and_the_scrum_master
test_unsafe_configurations_are_refused
if bwrap --unshare-all --ro-bind / / true 2>/dev/null; then
  test_the_limit_refuses_the_other_tenant
  test_the_limit_permits_its_own_tenant
  test_the_tool_policy_has_only_listed_servers
  test_the_session_gets_only_listed_tools
  test_the_limit_keeps_the_memory_settings_of_the_launch
  test_the_network_refuses_local_services
  test_the_status_goes_to_the_record
  test_the_busy_event_goes_to_the_record
  test_the_terminal_is_separate
  test_the_guard_refuses_with_a_regular_file
  test_the_guard_refuses_with_a_linked_file
  test_the_guard_refuses_with_a_linked_home
  test_the_guard_refuses_with_linked_code
  test_a_link_cannot_show_a_different_file
  test_a_link_in_a_visible_folder_still_starts
  test_the_busy_event_goes_to_the_record_with_linked_code
else
  echo "skip: this host cannot run bwrap, so the limit itself is not examined"
fi
