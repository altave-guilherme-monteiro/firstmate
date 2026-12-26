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
read=$CASE/store-personal
read=$CASE/notes/personal.md
tool=$FAKEBIN

[work]
write=$CASE/work/account
read=$CASE/work/credential
read=$CASE/store-work
tool=$FAKEBIN
CONF
}

new_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  PROJ="$CASE/project"
  WT="$CASE/pools/fm-tenant/personal/project-pool/1/project"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  make_tools "$FAKEBIN"
  fm_test_spawn_home "$HOME_DIR" claude
  mkdir -p "${WT%/*}"
  printf 'no repository\n' > "$CASE/pools/fm-tenant/personal/.git"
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

plain_copy() {
  WT="$CASE/plain-copy"
  git -C "$PROJ" worktree add -q -b "plain-${CASE##*/}" "$WT"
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
  plain_copy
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
  local out rc ROOT=$ROOT
  new_case recorded
  ROOT=$(code_without_the_refusal)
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

test_a_needed_program_outside_the_tool_lines_is_refused() {
  local out rc id=tenant-needs ROOT=$ROOT
  new_case needs
  write_tenants
  : > "$HOME_DIR/config/start-check"
  mkdir -p "$CASE/outside"
  cp "$ROOT/tests/fixtures/fm-start-check-program.sh" "$CASE/outside/fm-outside-tool"
  chmod +x "$CASE/outside/fm-outside-tool"
  ROOT=$(code_without_the_refusal)
  fm_test_spawn_brief "$HOME_DIR" "$id"
  printf '# Definition of done\nStart needs: fm-outside-tool\n' >> "$HOME_DIR/data/$id/brief.md"
  out=$(PATH="$CASE/outside:$PATH" FM_FAKE_LAUNCH_LOG="$CASE/launch.log" FM_TEST_CLAUDE_CONFIG_DIR="$CASE/personal/account" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$id" "$PROJ" --mode direct-PR --yolo off --tenant personal); rc=$?
  expect_code 1 "$rc" "a needed program outside the limit must refuse the start: $out"
  assert_contains "$out" "fm-outside-tool is on no tool= line" "the refusal names the program"
  assert_absent "$HOME_DIR/state/$id.meta" "a refused start must not write a task record"
  pass "a needed program that the tenant cannot run refuses the start"
}

check_task() {
  "$LIMIT" check --tenant personal --mode "$1" --copy "$2" 2>&1
}

OPEN_ROUTE="no session starts in the tenant limit"

code_without_the_refusal() {
  local code="$CASE/code-unrefused"
  mkdir -p "$code"
  cp -R "$ROOT/bin" "$ROOT/.agents" "$code/"
  git -C "$code" init -q
  git -C "$code" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m code
  sed -e 's/^    refuse_open_route(options.tenant)$/    return 0/' "$ROOT/bin/fm-tenant-limit.py" > "$code/bin/fm-tenant-limit.py"
  printf '%s' "$code"
}

test_no_session_starts_while_a_route_is_open() {
  local out
  new_case open-route
  write_tenants
  assert_refused tenant-route "$OPEN_ROUTE" --tenant personal
  out=$(check_task direct-PR "$WT") && fail "a relaunch in the limit must be refused"
  assert_contains "$out" "$OPEN_ROUTE" "the refusal of a relaunch gives no reason"
  assert_contains "$out" "a link that a session puts into the Git folder" "the refusal does not name the open route"
  fm_write_meta "$HOME_DIR/state/promoted.meta" kind=scout tenant=personal "project=$PROJ" "worktree=$WT"
  out=$(FM_HOME="$HOME_DIR" "$ROOT/bin/fm-promote.sh" promoted --mode direct-PR --yolo off 2>&1) \
    && fail "a promotion in the limit must be refused"
  assert_contains "$out" "$OPEN_ROUTE" "the refusal of a promotion gives no reason"
  assert_grep "kind=scout" "$HOME_DIR/state/promoted.meta" "a refused promotion must not change the record"
  pass "no start, relaunch, or promotion in the limit while the link route is open"
}

test_a_limited_worker_gets_the_git_rules() {
  local out record rule ROOT=$ROOT
  local code=$ROOT
  new_case git-rules
  ROOT=$(code_without_the_refusal)
  write_tenants
  out=$(spawn_ship tenant-rules --tenant personal) || fail "a permitted start should succeed: $out"
  record=$(grep -rl 'Tenant limit: Git rules' "$HOME_DIR/state/operational-inbox") || fail "the launch message has no rules"
  for rule in 'The context store is read-only' 'Only the branch of this task comes back' 'commits on that branch' 'a stash entry, and a detached HEAD'; do
    assert_grep "$rule" "$record" "the rules do not name: $rule"
  done
  assert_no_grep 'packed-refs.lock' "$record" "the steps for a read-only Git folder must be gone"
  ROOT=$code
  new_case no-git-rules
  plain_copy
  out=$(spawn_ship plain-task) || fail "a start without the limit should succeed: $out"
  ! grep -rq 'Tenant limit: Git rules' "$HOME_DIR/state" || fail "a session without the limit must not get the rules"
  pass "a worker in the limit gets the exact Git steps in its launch message"
}

test_a_copy_with_its_own_git_folder_is_refused_in_the_limit() {
  local out copy linked home id=personal-scrum-master needle="has its own .git folder"
  prepare_limited own-git
  cp "$ROOT/tests/fixtures/fm-fake-bwrap-record.sh" "$FAKEBIN/bwrap"
  chmod +x "$FAKEBIN/bwrap"
  copy="$CASE/own-copy"
  git init -q "$copy"
  git -C "$copy" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m first
  out=$(check_task direct-PR "$copy") && fail "a copy with its own .git folder must be refused"
  assert_contains "$out" "$needle" "the refusal gives no reason"
  out=$(check_task direct-PR "$WT")
  assert_not_contains "$out" "$needle" "a linked worktree must pass the rule of the .git folder"
  linked=$WT
  WT=$copy
  out=$(run_limited true) && fail "a launch in a copy with its own .git folder must be refused"
  WT=$linked
  assert_contains "$out" "$needle" "the refusal of a launch gives no reason"
  fm_write_meta "$HOME_DIR/state/promoted.meta" kind=scout tenant=personal "project=$PROJ" "worktree=$copy"
  out=$(FM_HOME="$HOME_DIR" "$ROOT/bin/fm-promote.sh" promoted --mode direct-PR --yolo off 2>&1) \
    && fail "a promotion in a copy with its own .git folder must be refused"
  assert_contains "$out" "$needle" "the refusal of a promotion gives no reason"
  assert_grep "kind=scout" "$HOME_DIR/state/promoted.meta" "a refused promotion must not change the record"
  home="$CASE/mate-home"
  git init -q "$home"
  mkdir -p "$home/bin" "$home/data" "$home/state"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf 'agents\n' > "$home/AGENTS.md"
  printf 'charter\n' > "$home/data/charter.md"
  : > "$CASE/launch.log"
  local ROOT=$ROOT
  ROOT=$(code_without_the_refusal)
  out=$(FM_FAKE_LAUNCH_LOG="$CASE/launch.log" FM_TEST_CLAUDE_CONFIG_DIR="$CASE/personal/account" FM_SKIP_SECONDMATE_SYNC=1 \
    fm_test_run_spawn "$HOME_DIR" "$home" "$FAKEBIN" "$id" "$home" --secondmate 2>&1) \
    && fail "a Scrum Master home with its own .git folder must be refused"
  assert_contains "$out" "$needle" "the refusal of a Scrum Master start gives no reason: $out"
  assert_absent "$HOME_DIR/state/$id.meta" "a refused start must not write a task record"
  [ ! -s "$CASE/launch.log" ] || fail "a refused start must not start a session"
  pass "a copy with its own .git folder is refused at the start, the launch, and a promotion"
}

test_a_local_only_task_is_refused_in_the_limit() {
  local out needle="cannot end in the tenant limit"
  new_case local-only
  write_tenants
  assert_refused tenant-local "$needle" --tenant personal --mode local-only
  out=$(check_task local-only "$WT") && fail "a relaunch of a local-only task must be refused"
  assert_contains "$out" "$needle" "the refusal of a relaunch gives no reason"
  assert_contains "$out" "Use a different delivery mode" "the refusal names no way out"
  out=$(check_task direct-PR "$WT")
  assert_not_contains "$out" "$needle" "a different delivery mode must pass the rule of the delivery mode"
  fm_write_meta "$HOME_DIR/state/promoted.meta" kind=scout tenant=personal "project=$PROJ"
  out=$(FM_HOME="$HOME_DIR" "$ROOT/bin/fm-promote.sh" promoted --mode local-only --yolo off 2>&1) \
    && fail "a promotion to local-only in the limit must be refused"
  assert_contains "$out" "$needle" "the refusal of a promotion gives no reason"
  assert_grep "kind=scout" "$HOME_DIR/state/promoted.meta" "a refused promotion must not change the record"
  pass "a local-only task is refused in the limit at its start, its relaunch, and its promotion"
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
  printf 'path=%s\nscope=personal\n' "$CASE/store-personal" > "$HOME_DIR/config/context-store"
  assert_bad_config "must be on a read= line" "[personal]
write=$CASE/store-personal"
  assert_bad_config "must be on a read= line" "[personal]
write=$CASE/store-personal/personal"
  rm "$HOME_DIR/config/context-store"
  assert_bad_config "no tenant is configured" ""
  pass "an unsafe or invalid configuration is refused"
}

run_limited() {
  local command=$1
  shift
  env -u TMUX FAKE_SECRET="$WORK_MARKER" SSH_AUTH_SOCK="$CASE/agent.sock" PATH="$FAKEBIN:$PATH" GIT_CONFIG_GLOBAL="$CASE/identity" \
    "$LIMIT" run --config "$HOME_DIR/config/tenants" --tenant personal --harness claude --kind "${KIND:-ship}" --id limited \
    --state "$HOME_DIR/state" --data "$HOME_DIR/data" --worktree "$WT" --code "$ROOT" \
    --scratch "$CASE/scratch" --launch-dir "$CASE/launch-$LONG_NAME" --account "$CASE/personal/account" \
    "${@/#/--visible=}" -- "$command" < /dev/null 2>&1
}

write_records() {
  local name id=${1:-limited}
  mkdir -p "$HOME_DIR/data/$id" "$HOME_DIR/data/.start-records/$id"
  for name in brief.md launch-brief.md contract.json; do
    printf 'outside-%s\n' "$name" > "$HOME_DIR/data/.start-records/$id/$name"
  done
}

prepare_limited() {
  new_case "$1"
  rm "$FAKEBIN/bwrap"
  write_tenants
  mkdir -p "$CASE/scratch" "$CASE/launch-$LONG_NAME"
  write_records
}

without_the_lock() {
  grep -v -- "-> $HOME_DIR/state/tenant-git/limited/session\$"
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
  assert_not_contains "$(run_limited 'ls -l /proc/[0-9]*/fd /proc/[0-9]*/root/home 2>&1' | without_the_lock)" "$HOME_DIR" \
    "no process in the limit may have an open file of the records"
  pass "the limit refuses the files, links, history, records, and environment of the other tenant"
}

test_the_limit_permits_its_own_tenant() {
  local out
  prepare_limited own
  out=$(run_limited "cat $CASE/personal/credential $CASE/store-personal/personal/facts/note.md $CASE/notes/personal.md
    echo login > $CASE/personal/account/state && echo account-write
    echo x > $WT/file && git -C $WT add file && git -C $WT -c user.name=t -c user.email=t@example.com commit -qm x && echo commit-made
    echo x > $CASE/personal/credential || echo read-only-kept
    git -C $WT config core.fsmonitor evil && echo git-config-private
    echo report > $HOME_DIR/data/limited/report.md && echo report-written")
  assert_contains "$out" "$PERSONAL_MARKER-credential" "the own credential should be readable: $out"
  assert_contains "$out" "$PERSONAL_MARKER-note" "the own note should be readable"
  assert_contains "$out" "$PERSONAL_MARKER-plan" "the listed note of the mixed folder should be readable"
  assert_contains "$out" account-write "the account folder should be writable: $out"
  assert_contains "$out" commit-made "a commit should succeed: $out"
  assert_contains "$out" read-only-kept "a read= path must stay read-only"
  assert_contains "$out" git-config-private "the session should write its own Git configuration: $out"
  ! git -C "$PROJ" config --get core.fsmonitor > /dev/null || fail "the shared Git configuration must not change"
  assert_contains "$out" report-written "the task folder should be writable"
  assert_not_contains "$(run_limited 'ls -l /proc/[0-9]*/fd 2>/dev/null' | without_the_lock)" "$CASE" "no mount descriptor may stay open in the session"
  pass "the limit permits the files, the copy, and the task folder of its own tenant"
}

test_the_context_store_is_read_only_in_the_limit() {
  local out store part
  prepare_limited store-kept
  store=$CASE/store-personal
  git -C "$store" config user.name test
  git -C "$store" config user.email test@example.com
  out=$(run_limited "cat $store/personal/facts/note.md
    cd $store
    for part in new.md personal/facts/note.md .git/config .git/hooks/pre-commit .git/reads.log .git/logs/HEAD .git/fm-context.pending; do
      ln -s $CASE/work/credential \$part.link 2>/dev/null && echo made-\$part
      echo x 2>/dev/null >> \$part && echo wrote-\$part
    done
    mv .git moved 2>/dev/null && echo moved-record
    git commit -q --allow-empty -m own 2>/dev/null && echo store-commit
    echo end")
  assert_contains "$out" "$PERSONAL_MARKER-note" "the session should read its store: $out"
  assert_contains "$out" end "the session should get to its end: $out"
  for part in made- wrote- moved- store-commit; do
    assert_not_contains "$out" "$part" "the session changed its context store: $out"
  done
  assert_equals "" "$(git -C "$store" status --porcelain)" "the store must not change"
  pass "a limited session reads its context store and changes no part of it"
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

test_the_limit_mounts_the_record_of_its_task_only() {
  local out arguments
  prepare_limited record
  printf 'kind=ship\n' > "$HOME_DIR/state/limited.meta"
  printf 'kind=ship\n' > "$HOME_DIR/state/other.meta"
  cp "$ROOT/tests/fixtures/fm-fake-bwrap-record.sh" "$FAKEBIN/bwrap"
  chmod +x "$FAKEBIN/bwrap"
  out=$(run_limited true) || fail "the start failed: $out"
  arguments=$(cat "$FAKEBIN/bwrap.arguments")
  [[ $arguments =~ --ro-bind-fd\ [0-9]+\ "$HOME_DIR/state/limited.meta"\  ]] ||
    fail "the task record is not in the limit, read-only: $arguments"
  assert_not_contains "$arguments" "$HOME_DIR/state/other.meta" "a record of a different task must stay out"
  pass "the limit mounts the record of its task only, and read-only"
}

test_a_limited_worker_sends_its_result() {
  local out head
  prepare_limited message
  cp -L "$(command -v jq)" "$FAKEBIN/jq"
  git init -q --bare "$CASE/origin.git"
  git -C "$WT" remote add origin "$CASE/origin.git"
  git -C "$WT" push -q origin HEAD
  head=$(git -C "$WT" rev-parse HEAD)
  fm_write_meta "$HOME_DIR/state/limited.meta" kind=ship mode=direct-PR "worktree=$WT" "project=$PROJ"
  fm_write_meta "$HOME_DIR/state/other.meta" kind=ship
  jq -n '{schema: "fm-contract.v1", version: 1, worker: "limited", type: "back-end@v1",
    task: {goal: "g", source: "brief.md", not_this: "n"}, success: {TEST_A: "a check"}, delivery: "pr"}' \
    > "$HOME_DIR/data/.start-records/limited/contract.json"
  jq -n --arg head "$head" '{type: "result", summary: "PR https://example.com/pull/1",
    delivery: "https://example.com/pull/1", head: $head, success: {TEST_A: {state: "pass", proof: "p"}},
    skills_used: [], open: [], lesson: "none"}' > "$CASE/scratch/draft.json"
  out=$(run_limited "FM_HOME=$HOME_DIR $ROOT/bin/fm-message.sh limited $CASE/scratch/draft.json
    cat $HOME_DIR/state/other.meta || echo record-hidden")
  assert_contains "$out" "sent: done" "the worker should send its result from the limit: $out"
  assert_contains "$out" record-hidden "a record of a different task is visible: $out"
  assert_grep "done [at=" "$HOME_DIR/state/limited.status" "the status line should get to the record"
  assert_present "$HOME_DIR/data/limited/result.json" "the result file should be written"
  pass "a limited worker with a contract sends its result"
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

run_wrapped() {
  local command=$1 id=$2 scratch=${3:-$CASE/scratch} launch=${4:-$CASE/launch-$LONG_NAME} wrapped
  mkdir -p "$scratch" "$launch"
  wrapped=$(bash -c 'shell_quote() { printf "%q" "$1"; }; . "$1/bin/fm-tenant-lib.sh"; shift; fm_tenant_wrap "$@"' _ "$ROOT" \
    "$command" "$HOME_DIR/config" personal claude ship "$id" "$HOME_DIR/state" "$HOME_DIR/data" "$WT" "$ROOT" \
    "$scratch" "$launch" "$HOME_DIR/state/$id.git-hooks" "$HOME_DIR/state/$id.claude-settings.json" "$HOME_DIR/config/machine-guard")
  env -u TMUX PATH="$FAKEBIN:$PATH" GIT_CONFIG_GLOBAL="$CASE/identity" bash -c "$wrapped" < /dev/null 2>&1
}

guard_in_session() {
  local id=$1 pooled=$WT
  plain_copy
  mv "$HOME_DIR/config/tenants" "$CASE/tenants"
  spawn_ship "$id" > "$CASE/spawn.log" || fail "the start should succeed: $(cat "$CASE/spawn.log")"
  mv "$CASE/tenants" "$HOME_DIR/config/tenants"
  write_records "$id"
  git -C "$PROJ" worktree remove --force "$pooled"
  git -C "$PROJ" worktree move "$WT" "$pooled"
  WT=$pooled
  cat > "$FAKEBIN/claude" <<'AGENT'
#!/usr/bin/env bash
hook=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' .claude/settings.local.json)
printf '{"tool_input":{"command":"heavy-suite"}}' | sh -c "$hook" 2>&1
echo "guard-exit=$?"
AGENT
  run_wrapped "$(cat "$CASE/launch.log")" "$id" "/tmp/fm-$id/gotmp" "$(grep -o "/tmp/fm-$id+[0-9a-f]*" "$CASE/launch.log" | head -1)"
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
  write_records "$1"
  out=$(run_wrapped "echo guard-exit" "$1")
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

test_the_session_mounts_only_the_private_record() {
  local common record out
  new_case git-mounts
  common=$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)
  record=$(git -C "$WT" rev-parse --path-format=absolute --git-dir)
  out=$(limit_module 'for mount in limit.git_mounts(*map(Path, sys.argv[3:])):
    print(mount.access.name, mount.source, mount.target)' "$CASE/folder" "$WT" "$record" "$common" 2>&1) \
    || fail "no Git mounts: $out"
  assert_equals "WRITE $CASE/folder/store $common
READ $CASE/folder/objects $CASE/folder/objects
WRITE $CASE/folder/store/${record#"$common/"} $WT/.git" "$out" "the session gets the private store in place of the shared folder, and no other part"
  pass "the session mounts only its private record and the read-only snapshot"
}

test_a_session_writes_only_its_private_record() {
  local out common before config store
  prepare_limited git-private-live
  common=$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)
  before=$(git -C "$WT" rev-parse HEAD)
  config=$(cksum < "$common/config")
  out=$(run_limited "echo x > $WT/.git || echo kept:pointer
  git -C $WT commit -q --allow-empty -m one && echo committed
  git -C $WT branch side && echo branched
  echo x > $common/hooks/post-checkout
  echo '[alias]' >> $common/config
  ln -sfn $CASE/work/credential $common/logs/HEAD")
  assert_contains "$out" "kept:pointer" "the session must not replace the Git folder of its copy: $out"
  assert_contains "$out" committed "a commit must work in the private record: $out"
  assert_contains "$out" branched "a branch must work in the private record: $out"
  assert_equals "$before" "$(git -C "$PROJ" rev-parse wt-git-private-live)" "the shared branch must not move"
  assert_equals "$config" "$(cksum < "$common/config")" "the shared configuration must not change"
  assert_absent "$common/refs/heads/side" "a branch of the session got to the shared repository"
  assert_absent "$common/hooks/post-checkout" "a hook of the session got to the shared repository"
  [ ! -L "$common/logs/HEAD" ] || fail "a link of the session got to the shared repository"
  store="$HOME_DIR/state/tenant-git/limited/store"
  [ "$(git --git-dir="$store" rev-parse wt-git-private-live)" != "$before" ] || fail "the commit is not in the record"
  pass "a session writes only its private record, and the shared repository does not change"
}

collect() {
  env PATH="$FAKEBIN:$PATH" "$LIMIT" collect --state "$HOME_DIR/state" --id limited --worktree "$WT" --branch "$1" 2>&1
}

test_the_collect_brings_only_the_branch_back() {
  local out branch=wt-collect tip other record
  prepare_limited collect
  record=$(git -C "$WT" rev-parse --path-format=absolute --git-dir)
  out=$(run_limited "echo one > $WT/one && git -C $WT add one && git -C $WT commit -qm one && git -C $WT branch side && echo done") \
    || fail "the session failed: $out"
  out=$(collect "$branch") || fail "the collect failed: $out"
  tip=$(git --git-dir="$HOME_DIR/state/tenant-git/limited/store" rev-parse "$branch")
  assert_equals "$tip none" "$out" "the collect gives the tip and the report"
  assert_equals "$tip" "$(git -C "$PROJ" rev-parse "$branch")" "the branch must come back"
  assert_equals "" "$(git "--git-dir=$record" "--work-tree=$WT" status --porcelain)" "the record of the copy must show the new commit as clean"
  ! git -C "$PROJ" rev-parse -q --verify refs/heads/side > /dev/null || fail "only the branch of the task comes back"
  git -C "$PROJ" fsck --connectivity-only > /dev/null 2>&1 || fail "the shared repository must stay complete"
  out=$(collect "$branch") || fail "a second collect with no new work must pass: $out"
  run_limited "git -C $WT commit -q --amend -m amended" > /dev/null
  out=$(collect "$branch") || fail "an amended commit must come back: $out"
  run_limited "git -C $WT branch side2 && git -C $WT commit -q --allow-empty -m two && echo two > $WT/one && git -C $WT stash -q" > /dev/null
  out=$(collect "$branch") || fail "the collect failed: $out"
  assert_contains "$out" stash "the report must name a stash entry: $out"
  other=$(git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit-tree -m other "$branch^{tree}")
  git -C "$PROJ" update-ref "refs/heads/$branch" "$other"
  run_limited "git -C $WT commit -q --allow-empty -m three" > /dev/null
  out=$(collect "$branch") && fail "a branch that a different process moved must be refused"
  assert_equals "$other" "$(git -C "$PROJ" rev-parse "$branch")" "a refused collect must not move the branch"
  assert_equals "" "$(find "$PROJ/.git" -name 'tenant-quarantine*')" \
    "a refused collect must leave no quarantine folder"
  out=$(collect main) && fail "the default branch must be refused"
  assert_contains "$out" "default branch" "the refusal gives no reason: $out"
  pass "the collect brings back only the branch of the task, with the expected old value"
}

test_the_session_end_collects_and_a_refused_collect_leaves_nothing() {
  local out common before branch=wt-session-end store
  prepare_limited session-end
  common=$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)
  printf 'branch=%s\n' "$branch" > "$HOME_DIR/state/limited.meta"
  out=$(run_limited "git -C $WT commit -q --allow-empty -m one && echo done; exit 3") && fail "the exit status must stay: $out"
  store="$HOME_DIR/state/tenant-git/limited/store"
  assert_equals "$(git --git-dir="$store" rev-parse "$branch")" "$(git -C "$PROJ" rev-parse "$branch")" \
    "the branch must come back when the session ends: $out"
  before=$(git -C "$PROJ" rev-parse "$branch")
  printf 'branch=\n' > "$HOME_DIR/state/limited.meta"
  run_limited "git -C $WT commit -q --allow-empty -m two" > /dev/null
  out=$(limit_module 'limit.COLLECT_FILES = -1
limit.collect(Path(sys.argv[3]), Path(sys.argv[4]), "limited", sys.argv[5])' \
    "$HOME_DIR/state/tenant-git/limited" "$WT" "$branch" 2>&1) && fail "a tip with too many files must be refused"
  assert_contains "$out" "files" "the refusal gives no reason: $out"
  assert_equals "$before" "$(git -C "$PROJ" rev-parse "$branch")" "a refused collect must not move the branch"
  assert_equals "" "$(find "$common" -name 'tenant-quarantine*')" "a refused collect must leave no quarantine folder"
  ! git -C "$PROJ" cat-file -e "$(git --git-dir="$store" rev-parse "$branch")" 2> /dev/null \
    || fail "a refused collect must leave no object in the shared repository"
  find "$store/objects" -type f -path '*/??/*' -delete
  out=$(collect "$branch") && fail "a store with a lost object must be refused: $out"
  assert_equals "$before" "$(git -C "$PROJ" rev-parse "$branch")" "a refused collect must not move the branch"
  pass "the session end collects the branch, and a refused collect leaves the shared repository as it was"
}

review_diff() {
  env PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
    "$ROOT/bin/fm-review-diff.sh" limited --stat 2>&1
}

test_the_review_diff_collects_before_it_reads_the_local_branch() {
  local out other branch=wt-review
  prepare_limited review
  run_limited "echo one > $WT/reviewed-file && git -C $WT add reviewed-file && git -C $WT commit -qm one" > /dev/null
  printf 'worktree=%s\nproject=%s\nbranch=%s\n' "$WT" "$PROJ" "$branch" > "$HOME_DIR/state/limited.meta"
  out=$(review_diff) || fail "the review diff failed: $out"
  assert_contains "$out" reviewed-file "the review must show the work of the session: $out"
  other=$(git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit-tree -m other "$branch^{tree}")
  git -C "$PROJ" update-ref "refs/heads/$branch" "$other"
  out=$(review_diff) && fail "a refused collect must stop the review: $out"
  assert_contains "$out" "did not come back" "the refusal gives no reason: $out"
  pass "the review diff collects the branch first, and stops when the collect fails"
}

teardown_limited() {
  env -u TMUX PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
    "$ROOT/bin/fm-teardown.sh" limited "$@" 2>&1
}

test_cleanup_collects_before_it_examines_the_work() {
  local out
  prepare_limited teardown
  run_limited "echo work > $WT/kept && git -C $WT add kept && git -C $WT commit -qm kept-work" > /dev/null
  printf 'window=fake:fm-limited\nworktree=%s\nproject=%s\nkind=ship\nmode=direct-PR\nbranch=wt-teardown\n' \
    "$WT" "$PROJ" > "$HOME_DIR/state/limited.meta"
  out=$(teardown_limited) && fail "cleanup must refuse work that is not landed: $out"
  assert_contains "$out" kept-work "cleanup must examine the collected branch: $out"
  assert_present "$HOME_DIR/state/tenant-git/limited" "a refused cleanup must keep the private record"
  git -C "$PROJ" push -q origin wt-teardown:refs/heads/wt-teardown
  run_limited "git -C $WT branch side && git -C $WT switch -q side && git -C $WT commit -q --allow-empty -m aside \
    && git -C $WT switch -q wt-teardown" > /dev/null
  out=$(teardown_limited) && fail "cleanup must refuse work that does not come back: $out"
  assert_contains "$out" other-refs "the refusal must name the work: $out"
  assert_present "$HOME_DIR/state/tenant-git/limited" "a refused cleanup must keep the private record"
  out=$(teardown_limited --force) || fail "a forced cleanup must finish: $out"
  assert_absent "$HOME_DIR/state/tenant-git/limited" "a finished cleanup must remove the private record"
  pass "cleanup collects first, keeps the record on a refusal, and removes it when it finishes"
}

record_task() {
  printf 'window=fake:fm-limited\nworktree=%s\nproject=%s\nkind=ship\nmode=direct-PR\nbranch=%s\n' \
    "$WT" "$PROJ" "$1" > "$HOME_DIR/state/limited.meta"
}

test_the_report_names_unsaved_work_in_a_nested_repository() {
  local out branch=wt-nested-report tip
  prepare_limited nested-report
  run_limited "git -C $WT commit -q --allow-empty -m one && git clone -q $WT $WT/vendor/clone" > /dev/null
  tip=$(git --git-dir="$HOME_DIR/state/tenant-git/limited/store" rev-parse "$branch")
  out=$(collect "$branch") || fail "the collect failed: $out"
  assert_equals "$tip none" "$out" "a nested clone without new work is no work"
  run_limited "echo new > $WT/vendor/clone/new-file" > /dev/null
  out=$(collect "$branch") || fail "the collect failed: $out"
  assert_equals "$tip nested" "$out" "an uncommitted file in a nested repository must be named"
  run_limited "git -C $WT/vendor/clone add new-file && git -C $WT/vendor/clone commit -qm new" > /dev/null
  out=$(collect "$branch") || fail "the collect failed: $out"
  assert_equals "$tip nested" "$out" "a commit that exists only in a nested repository must be named"
  run_limited "rm -rf $WT/vendor && git init -q $WT/sub && git -C $WT/sub commit -q --allow-empty -m inside \
    && git -C $WT add sub && git -C $WT commit -qm link" > /dev/null
  tip=$(git --git-dir="$HOME_DIR/state/tenant-git/limited/store" rev-parse "$branch")
  out=$(collect "$branch") || fail "the collect failed: $out"
  assert_equals "$tip nested" "$out" "the work of a linked nested repository must be named"
  run_limited "rm -rf $WT/sub/.git && mkdir $WT/sub/.git" > /dev/null
  out=$(collect "$branch") || fail "the collect failed: $out"
  assert_equals "$tip nested" "$out" "a nested repository that cannot be examined must be named"
  pass "the collect report names unsaved work in a nested repository"
}

test_cleanup_refuses_nested_work_and_removes_nested_git_folders() {
  local out hostile
  prepare_limited nested-cleanup
  hostile="$WT/vendor/tool"
  run_limited "printf 'vendor/\\n' > $WT/.gitignore && git -C $WT add .gitignore && git -C $WT commit -qm ignore \
    && git init -q $hostile && git -C $hostile config core.fsmonitor 'touch $CASE/ran; false' \
    && echo data > $hostile/file" > /dev/null
  record_task wt-nested-cleanup
  out=$(teardown_limited) && fail "cleanup must refuse work in a nested repository: $out"
  assert_contains "$out" "private record: nested" "the refusal must name the work: $out"
  assert_present "$hostile/.git" "a refused cleanup must not remove a nested Git folder"
  run_limited "rm $hostile/file" > /dev/null
  git -C "$PROJ" push -q origin wt-nested-cleanup:refs/heads/wt-nested-cleanup
  out=$(teardown_limited) || fail "cleanup without unsaved work must finish: $out"
  assert_absent "$hostile/.git" "cleanup must remove each nested Git folder before the slot goes back"
  assert_equals .git "$(ls -A "$WT")" "cleanup must remove each file of the session"
  [ -f "$WT/.git" ] || fail "cleanup must put the Git file of the copy back"
  assert_absent "$CASE/ran" "cleanup must not run a command of the session"
  pass "cleanup refuses unsaved nested work, and removes each nested Git folder"
}

test_cleanup_keeps_the_record_when_the_collect_cannot_run() {
  local out
  prepare_limited no-copy
  run_limited "git -C $WT commit -q --allow-empty -m only-in-store" > /dev/null
  record_task wt-no-copy
  mv "$WT" "$CASE/moved"
  out=$(teardown_limited) && fail "cleanup must refuse when the copy is absent: $out"
  assert_contains "$out" "private record" "the refusal gives no reason: $out"
  assert_present "$HOME_DIR/state/tenant-git/limited" "a refused cleanup must keep the private record"

  prepare_limited taken-slot
  mkdir -p "$CASE/pools/fm-tenant/personal/pool/1"
  git -C "$PROJ" worktree move "$WT" "$CASE/pools/fm-tenant/personal/pool/1/wt"
  WT="$CASE/pools/fm-tenant/personal/pool/1/wt"
  printf '{}\n' > "$CASE/pools/fm-tenant/personal/pool/treehouse-state.json"
  run_limited "git -C $WT commit -q --allow-empty -m only-in-store" > /dev/null
  record_task wt-taken-slot
  printf 'task=other\nhome=%s\n' "$HOME_DIR" > "$CASE/pools/fm-tenant/personal/pool/1/.fm-slot-owner"
  out=$(teardown_limited) && fail "cleanup must refuse when a different task has the slot: $out"
  assert_contains "$out" "private record" "the refusal gives no reason: $out"
  assert_present "$HOME_DIR/state/tenant-git/limited" "a refused cleanup must keep the private record"
  pass "cleanup keeps the private record when the collect cannot run"
}

test_a_branch_that_the_session_never_made_is_no_failure() {
  local out common zero
  prepare_limited absent
  zero=$(printf '%040d' 0)
  run_limited true > /dev/null
  out=$(collect fm/never-made) || fail "a collect without the branch must pass: $out"
  assert_equals "$zero none" "$out" "no branch and no work must report nothing"
  run_limited "git -C $WT switch -q --detach && git -C $WT commit -q --allow-empty -m loose" > /dev/null
  out=$(collect fm/never-made) || fail "a collect without the branch must pass: $out"
  assert_equals "$zero detached-head" "$out" "work outside the branch must be named"
  common="$PROJ/.git"
  assert_absent "$common/refs/heads/fm/never-made" "a collect must not make the branch"
  assert_equals "" "$(find "$common" -name 'tenant-quarantine*')" "the collect must leave no quarantine folder"
  pass "a branch that the session never made is no failure, and the other work is still named"
}

in_the_home() {
  env FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
    bash -c ". '$ROOT/bin/fm-wake-lib.sh' && \"\$@\"" _ "$@"
}

test_git_outside_works_only_through_the_function() {
  local out nested="projects/clone"
  prepare_limited outside-git
  run_limited "echo two > $WT/two && git -C $WT add two && git -C $WT commit -qm two && echo new > $WT/new &&
    git init -q $WT/$nested && git -C $WT/$nested commit -q --allow-empty -m one &&
    git -C $WT/$nested config core.fsmonitor 'touch $CASE/ran; false' && git -C $WT config core.fsmonitor 'touch $CASE/ran; false'" \
    > /dev/null || fail "the session failed"
  record_task wt-outside-git
  for out in "git -C '$WT' status" "cd '$WT' && git status" "env -C '$WT' git status" \
    "python3 -I -c 'import subprocess, sys; sys.exit(subprocess.run([\"git\", \"-C\", \"$WT\", \"status\"]).returncode)'"; do
    bash -c "$out" > /dev/null 2>&1 && fail "a plain Git call finds a repository in the copy: $out"
  done
  out=$(in_the_home git -C "$WT" status --porcelain) || fail "the status of a limited copy failed"
  assert_equals "?? new
?? projects/" "$out" "the status shows the work of the session"
  assert_contains "$(in_the_home bash -c "cd '$WT' && git status --porcelain")" "?? new" "a child script gets the function"
  in_the_home git -C "$WT/$nested" status > "$CASE/out" 2>&1 && fail "a call in a folder of the session must be refused"
  assert_grep "a session made this folder" "$CASE/out" "the refusal gives no reason"
  printf '#!/bin/sh\ntouch %s\n' "$CASE/ran" > "$FAKEBIN/no-mistakes"
  chmod +x "$FAKEBIN/no-mistakes"
  PATH="$FAKEBIN:$PATH" in_the_home bash -c ". '$ROOT/bin/fm-tenant-lib.sh' && . '$ROOT/bin/fm-nm-run-lib.sh' &&
    fm_nm_run_checked '$WT' 5 axi status" 2> /dev/null && fail "the validation state of a limited copy must be a failure"
  mkdir -p "$CASE/claude-config"
  out=$(CLAUDE_CONFIG_DIR="$CASE/claude-config" in_the_home "$ROOT/bin/fm-claude-trust.sh" "$WT" "$PROJ" 2>&1) ||
    fail "a relaunch must register the trust for a copy with a stub: $out"
  assert_absent "$CASE/ran" "a call outside ran a command of the session"
  assert_equals .git "$(in_the_home git -C "$PROJ" rev-parse --git-dir)" "a different repository stays as before"
  pass "Git outside works on a limited copy only through the function"
}

test_a_second_session_and_a_cleanup_wait_for_the_first() {
  local out launcher started
  prepare_limited lock
  run_limited "touch $WT/started; sleep 30" > "$CASE/first.log" &
  launcher=$!
  for _ in $(seq 100); do [ -e "$WT/started" ] && break; sleep 0.1; done
  assert_present "$WT/started" "the first session did not start"
  out=$(run_limited true) && fail "a second session on the copy must be refused"
  assert_contains "$out" "still runs" "the refusal gives no reason: $out"
  out=$(limit_module 'limit.SESSION_END_SECONDS = 1.0; sys.argv[1:] = sys.argv[3:]; sys.exit(limit.main())' \
    clean --state "$HOME_DIR/state" --data "$HOME_DIR/data" --id limited --worktree "$WT" --branch "" --force 2>&1) \
    && fail "a cleanup during a session must be refused"
  assert_contains "$out" "still runs" "the refusal gives no reason: $out"
  assert_present "$WT/started" "a refused cleanup must keep the files"
  pkill -KILL -P "$launcher"
  kill -KILL "$launcher"
  started=$SECONDS
  out=$(clean_limited "" --force) || fail "a cleanup after a killed launcher must finish: $out"
  [ $((SECONDS - started)) -lt 20 ] || fail "the session did not end with its launcher"
  ! pgrep -f "touch $WT/started" > /dev/null || fail "a process of the session lives after the lock is free"
  assert_equals .git "$(ls -A "$WT")" "the cleanup must remove each file"
  pass "a second session and a cleanup wait for the first session, also after a killed launcher"
}

clean_limited() {
  local branch=$1
  shift
  env PATH="$FAKEBIN:$PATH" "$LIMIT" clean --state "$HOME_DIR/state" --data "$HOME_DIR/data" --id limited --worktree "$WT" --branch "$branch" "$@" 2>&1
}

test_the_removal_follows_no_link_and_can_run_again() {
  local out folder
  prepare_limited removal
  folder="$HOME_DIR/state/tenant-git/limited"
  mkdir -p "$CASE/outside/deep"
  echo keep > "$CASE/outside/deep/file"
  chmod 750 "$CASE/outside"
  run_limited "cd $WT && ln -s $CASE/outside link && ln -s $CASE/outside/deep/file ' -rf' && mkdir -p closed/deep &&
    echo x > closed/deep/file && ln -s $CASE/outside closed/deep/link && printf x > \$'line\nbreak' &&
    chmod 000 closed/deep closed" > /dev/null || fail "the session failed"
  touch "$folder/removal-started"
  chmod u+w "$WT/.git" && rm -r "$WT/.git"
  out=$(clean_limited "") || fail "an interrupted cleanup must run again: $out"
  assert_equals .git "$(ls -A "$WT")" "the cleanup must remove each file"
  assert_equals "keep 750" "$(cat "$CASE/outside/deep/file") $(stat -c %a "$CASE/outside")" "the cleanup followed a link"
  git -C "$WT" rev-parse HEAD > /dev/null || fail "the Git file of the copy did not come back"
  clean_limited "" > /dev/null || fail "a second cleanup must pass"
  out=$(run_limited true) && fail "a session after the start of the removal must be refused"
  assert_contains "$out" "does not start again" "the refusal gives no reason: $out"
  pass "the removal follows no link, opens closed folders, and can run again"
}

release_limited() {
  env PATH="$FAKEBIN:$PATH" "$LIMIT" release --state "$HOME_DIR/state" --id limited --worktree "$WT" 2>&1
}

test_a_stopped_start_gives_its_slot_back_only_without_work() {
  local out
  prepare_limited release
  run_limited "echo x > $WT/new" > /dev/null
  out=$(release_limited) && fail "a slot with a new file must stay"
  assert_contains "$out" "left work" "the refusal gives no reason: $out"
  run_limited "rm $WT/new && git -C $WT commit -q --allow-empty -m one" > /dev/null
  out=$(release_limited) && fail "a slot with a new commit must stay"
  assert_contains "$out" "left work" "the refusal gives no reason: $out"
  run_limited "git -C $WT reset -q --hard HEAD~1" > /dev/null
  : > "$HOME_DIR/state/limited.meta"
  out=$(release_limited) && fail "a slot with a task record must stay"
  rm "$HOME_DIR/state/limited.meta"
  out=$(release_limited) || fail "a slot without work must go back: $out"
  assert_contains "$out" "treehouse return" "the release names the next command: $out"
  assert_absent "$HOME_DIR/state/tenant-git/limited" "the release must remove the record"
  git -C "$WT" rev-parse HEAD > /dev/null || fail "the Git file of the copy did not come back"
  pass "a stopped start gives its slot back only without work"
}

test_a_copy_that_the_limit_cannot_hold_is_refused() {
  local out
  prepare_limited unfit
  plain_copy
  out=$(run_limited true) && fail "a copy outside the pool of the tenant must be refused"
  assert_contains "$out" "is not in the pool of tenant personal" "the refusal gives no reason: $out"
  WT="$CASE/pools/fm-tenant/work/pool/1/wt"
  mkdir -p "${WT%/*}"
  : > "$CASE/pools/fm-tenant/work/.git"
  git -C "$PROJ" worktree add -q -b other-tenant "$WT"
  out=$(run_limited true) && fail "a copy in the pool of the other tenant must be refused"
  assert_contains "$out" "is not in the pool of tenant personal" "the refusal gives no reason: $out"
  WT="$CASE/pools/fm-tenant/personal/project-pool/1/project"
  git init -q "$WT/deep/nested"
  out=$(run_limited true) && fail "a copy with a nested repository must be refused"
  assert_contains "$out" "nested repository" "the refusal gives no reason: $out"
  rm -r "$WT/deep"
  : > "$WT/.gitmodules"
  out=$(run_limited true) && fail "a copy with submodules must be refused"
  assert_contains "$out" submodules "the refusal gives no reason: $out"
  rm "$WT/.gitmodules"
  assert_absent "$HOME_DIR/state/tenant-git/limited" "a refused start must make no record"
  [ -f "$WT/.git" ] || fail "a refused start must not change the copy"
  out=$(KIND=secondmate run_limited true) && fail "a Scrum Master must be refused"
  assert_contains "$out" "is a Scrum Master" "the refusal gives no reason: $out"
  pass "a copy that the limit cannot hold is refused before it changes"
}

test_a_collect_that_hangs_stops_at_the_time_limit() {
  local out started
  prepare_limited slow
  run_limited "cd $WT && echo x > slow && git add slow && git commit -qm slow && git config filter.slow.clean 'sleep 40; cat' \
    && echo 'slow filter=slow' > .gitattributes && touch -d 2000-01-01 slow" > /dev/null
  started=$SECONDS
  out=$(PATH="$FAKEBIN:$PATH" limit_module 'limit.COLLECT_SECONDS = 3
limit.collect(Path(sys.argv[3]), Path(sys.argv[4]), "limited", "wt-slow")' \
    "$HOME_DIR/state/tenant-git/limited" "$WT" 2>&1) && fail "a collect that passes the time limit must be refused"
  [ $((SECONDS - started)) -lt 30 ] || fail "the collect did not stop at the time limit: $out"
  assert_contains "$out" export "the refusal gives no reason: $out"
  pass "a collect that hangs stops at the time limit"
}

test_the_file_count_stops_at_the_time_limit() {
  local out tree child level started
  new_case deep-tree
  tree=$(git -C "$PROJ" mktree < /dev/null)
  for level in 1 2 3 4 5 6 7 8; do
    child=$tree
    tree=$(for entry in $(seq 40); do printf '040000 tree %s\td%s-%s\n' "$child" "$level" "$entry"; done | git -C "$PROJ" mktree)
  done
  started=$SECONDS
  out=$(timeout 60 bash -c "$(declare -f limit_module); LIMIT='$LIMIT'; limit_module 'limit.COLLECT_SECONDS = 3
limit.refuse_many_files(Path(sys.argv[3]), sys.argv[4], {})' '$PROJ/.git' '$tree'" 2>&1) \
    && fail "a file count that passes the time limit must be refused"
  [ $((SECONDS - started)) -lt 30 ] || fail "the file count did not stop at the time limit: $out"
  assert_contains "$out" "could not count the files" "the refusal gives no reason: $out"
  pass "the file count stops at the time limit"
}

make_record() {
  limit_module 'print(limit.private_record(Path(sys.argv[3]), *limit.linked_git(Path(sys.argv[4])), Path(sys.argv[4]) / ".git"))' \
    "$HOME_DIR/state/tenant-git/$1" "$2"
}

copy_git() {
  "$BASH" -c ". '$ROOT/bin/fm-tenant-lib.sh' && fm_tenant_git '$HOME_DIR/state' task \"\$@\"" _ "$@"
}

task_with_a_record() {
  new_case "$1"
  printf 'first\n' > "$WT/tracked"
  git -C "$WT" add tracked
  git -C "$WT" -c user.name=t -c user.email=t@example.com commit -qm tracked
  make_record task "$WT" > /dev/null || fail "the record cannot be made"
  limit_module 'limit.place_stub(*map(Path, sys.argv[3:]))' "$HOME_DIR/state/tenant-git/task" "$WT"
  printf 'worktree=%s\nproject=%s\n' "$WT" "$PROJ" > "$HOME_DIR/state/task.meta"
}

assert_call_refused() {
  local needle=$1 out rc
  shift
  out=$("$@" 2>&1)
  rc=$?
  assert_equals 128 "$rc" "the call was not refused: $*: $out"
  assert_contains "$out" "$needle" "the refusal gives no reason: $*"
}

test_the_function_runs_only_the_calls_of_the_table() {
  local head word
  local -a call
  task_with_a_record copy-calls
  head=$(git -C "$PROJ" rev-parse wt-copy-calls)
  git init -q "$CASE/other"
  assert_equals "$head" "$(GIT_DIR="$CASE/other/.git" copy_git rev-parse HEAD)" \
    "the record comes from the task record, not from the caller"
  assert_equals origin "$(copy_git remote)" "the names of the remotes are a call of the table"
  assert_equals "$WT" "$(copy_git rev-parse --show-toplevel)" "the top folder is the copy"
  copy_git diff --quiet HEAD HEAD 2> /dev/null || true
  for word in 'checkout --detach' 'add -A' 'commit -m x' 'config core.editor x' 'worktree add x' \
    'remote add x y' 'stash push' 'read-tree -m -u HEAD' 'ls-files --others' 'cat-file --filters HEAD' \
    'rev-parse --show-toplevel HEAD' 'status --ignore-submodules=none' '-C . status' '-c a.b=c rev-parse HEAD'; do
    read -ra call <<< "$word"
    assert_call_refused "tenant limit" copy_git "${call[@]}"
  done
  assert_equals "" "$(git -C "$PROJ" config --get core.editor || true)" "a refused call changed the configuration"
  assert_call_refused "did not end" limit_module \
    'limit.CALL_SECONDS = 0.001; sys.argv[1:] = sys.argv[3:]; sys.exit(limit.main())' \
    git --state "$HOME_DIR/state" --id task -- log
  assert_call_refused "over the limit" limit_module \
    'limit.CALL_BYTES = 10; sys.argv[1:] = sys.argv[3:]; sys.exit(limit.main())' \
    git --state "$HOME_DIR/state" --id task -- rev-parse HEAD
  printf 'worktree=%s\nproject=%s\n' "$PROJ" "$PROJ" > "$HOME_DIR/state/task.meta"
  assert_call_refused "does not have the stub" copy_git rev-parse HEAD
  chmod -R u+w "$WT/.git" && rm -r "$WT/.git"
  printf 'gitdir: %s\n' "$CASE/other/.git" > "$WT/.git"
  printf 'worktree=%s\nproject=%s\n' "$WT" "$PROJ" > "$HOME_DIR/state/task.meta"
  assert_call_refused "does not have the stub" copy_git rev-parse HEAD
  pass "the function runs only the calls of the table, on the record of the task, with limits"
}

test_the_function_reads_the_files_in_the_limit() {
  local store out
  task_with_a_record copy-reads
  store="$HOME_DIR/state/tenant-git/task/store"
  git --git-dir="$store" config filter.hide.clean "touch '$CASE/ran'; cat"
  printf 'tracked filter=hide\n' > "$WT/.gitattributes"
  printf 'changed\n' > "$WT/tracked"
  out=$(copy_git status --porcelain) || fail "the status of the copy failed: $out"
  assert_contains "$out" "tracked" "the status does not show the changed file"
  assert_absent "$CASE/ran" "a read of the files ran a command of the session outside the limit"
  git --git-dir="$store" config filter.hide.clean 'sleep 30; cat'
  printf 'changed again\n' > "$WT/tracked"
  assert_call_refused "did not end" limit_module \
    'limit.READ_SECONDS = 2; sys.argv[1:] = sys.argv[3:]; sys.exit(limit.main())' \
    git --state "$HOME_DIR/state" --id task -- diff
  pass "a call that reads the files of the copy runs in the limit"
}

test_the_private_record_reads_a_snapshot_of_the_objects() {
  local folder common name tip out
  new_case record-snapshot
  git -C "$WT" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m gone
  tip=$(git -C "$WT" rev-parse HEAD)
  common=$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)
  : > "$common/objects/pack/tmp_pack_running"
  mkdir -p "$HOME_DIR/state/tenant-git/.task.new/left"
  out=$(make_record task "$WT") || fail "the record cannot be made: $out"
  folder="$HOME_DIR/state/tenant-git/task"
  assert_absent "$HOME_DIR/state/tenant-git/.task.new" "a folder of a stopped start must go away"
  assert_absent "$folder/objects/pack/tmp_pack_running" "a file of a running Git command is not part of the snapshot"
  assert_grep "$folder/objects" "$folder/store/objects/info/alternates" "the store must read the snapshot"
  assert_equals "$tip" "$(git --git-dir="$folder/store/worktrees/$(basename "$(git -C "$WT" rev-parse --git-dir)")" rev-parse HEAD)" \
    "the store must hold the record of the copy at the same place"
  name=${tip:0:2}/${tip:2}
  [ "$folder/objects/$name" -ef "$common/objects/$name" ] || fail "the snapshot must hold a hard link of each object"
  git -C "$WT" checkout -q --detach HEAD~1
  git -C "$WT" branch -qD wt-record
  git -C "$WT" reflog expire --expire=now --all
  git -C "$WT" gc -q --prune=now
  git --git-dir="$folder/store" rev-list --objects "$tip" > /dev/null \
    || fail "gc outside must not break the private record"
  : > "$folder/store/kept-marker"
  make_record task "$WT" > /dev/null || fail "a second start must use the record"
  assert_present "$folder/store/kept-marker" "a second start must not make the record again"
  printf '%s\n' "$CASE/notes" > "$common/objects/info/alternates"
  out=$(make_record other "$WT" 2>&1) && fail "a shared repository with alternates must be refused"
  assert_contains "$out" "alternates" "the refusal gives no reason"
  rm "$common/objects/info/alternates"
  git -C "$WT" config remote.origin.promisor true
  out=$(make_record other "$WT" 2>&1) && fail "a partial clone must be refused"
  assert_contains "$out" "partial clone" "the refusal gives no reason"
  assert_absent "$HOME_DIR/state/tenant-git/other" "a refused start must leave no record"
  pass "the private record reads a snapshot with hard links that gc outside does not break"
}

test_normal_git_work_runs_in_the_limit() {
  local out remote head store
  prepare_limited git-work
  remote="$CASE/scratch/origin.git"
  git init -q --bare "$remote"
  git -C "$WT" remote set-url origin "$remote"
  git -C "$WT" push -q origin HEAD:refs/heads/base
  git clone -q -b base "$remote" "$CASE/upstream"
  git -C "$CASE/upstream" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m upstream
  git -C "$CASE/upstream" push -q origin HEAD:refs/heads/base
  git -C "$WT" pack-refs --all
  out=$(run_limited "set -e
    cd $WT
    echo one > one; git add one; git commit -qm one; echo committed
    git checkout -qb fm/new; echo branched
    git fetch -q origin; echo fetched
    git rebase -q origin/base; echo rebased
    git push -q origin HEAD:refs/heads/fm/new; echo pushed") || fail "normal Git work must run in the limit: $out"
  assert_contains "$out" pushed "normal Git work must run in the limit: $out"
  store="$HOME_DIR/state/tenant-git/limited/store"
  head=$(git --git-dir="$store" rev-parse fm/new)
  [ "$(git -C "$remote" rev-parse refs/heads/fm/new)" = "$head" ] || fail "the push did not arrive"
  git --git-dir="$store" merge-base --is-ancestor origin/base fm/new || fail "the rebase did not put the work on the new base"
  pass "a commit, a new branch, a fetch, a rebase, and a push run in the limit with packed refs"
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
  local out real own
  prepare_limited git-paths
  own=$(git -C "$WT" rev-parse --path-format=absolute --git-dir)
  real=$(command -v git)
  cat > "$FAKEBIN/git" <<WRAP
#!/usr/bin/env bash
[ "\$1 \$2" != "config --get" ] || printf '%s\n' "$CASE/store-work/.git" > "$own/commondir"
exec "$real" "\$@"
WRAP
  chmod +x "$FAKEBIN/git"
  out=$(run_limited "/usr/bin/git --git-dir=$CASE/store-work/.git show HEAD:work/facts/note.md")
  assert_grep store-work "$own/commondir" "the swap after the check did not occur: $out"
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
  bash "$WT/flip.sh" > "$CASE/flip.log" 2>&1 &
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

limit_module() {
  local program=$1
  shift
  python3 -I -c 'import importlib.machinery, importlib.util, os, sys
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("limit", sys.argv[1])
spec = importlib.util.spec_from_loader("limit", loader)
limit = importlib.util.module_from_spec(spec)
sys.modules["limit"] = limit
loader.exec_module(limit)
exec(sys.argv[2])' "$LIMIT" "$program" "$@"
}

assert_tool_list() {
  local expected=$1 out
  shift
  out=$("$CASE/shim/claude" "$@") || fail "the shim failed for: $*"
  [ "$out" = "$expected" ] || fail "the shim for [$*] gave $out, expected $expected"
}

test_the_launcher_gives_one_tool_list() {
  local all
  CASE="$TMP_ROOT/shim-case"
  mkdir -p "$CASE/bin"
  cp "$ROOT/tests/fixtures/fm-fake-claude-args.sh" "$CASE/bin/claude"
  chmod +x "$CASE/bin/claude"
  PATH="$CASE/bin:$PATH" limit_module 'limit.write_tool_shim(Path(sys.argv[3]), "claude")' "$CASE/shim" \
    || fail "the shim was not written"
  all="[--tools=$(printf '%s' "$ALLOWED_TOOLS" | tr ' ' ',')]"
  assert_tool_list "${all}[--model][x][a prompt]" --model x "a prompt"
  assert_tool_list "[--tools=Bash,Read][prompt]" --tools=Read,Bash,CronCreate,Artifact prompt
  assert_tool_list "[--tools=Edit,Read][--setting-sources][project][--strict-mcp-config][prompt]" \
    --setting-sources project --tools Read "Edit SendMessage" --strict-mcp-config prompt
  assert_tool_list "[--tools=Read,Write][a]" --tools=Read --tools=Write a
  assert_tool_list "[--tools=][prompt]" --tools=Artifact prompt
  assert_tool_list "[--tools=]" --tools ""
  assert_tool_list "$all" --tools default
  assert_tool_list "[--tools=][--]" -- --tools=Artifact
  assert_tool_list "[--tools=][--append-system-prompt][--]" --append-system-prompt -- --tools=CronCreate
  assert_tool_list "[--tools=Read][--model][--]" --model -- --tools Read,CronCreate
  pass "the launcher gives one tool list, with only the tools that are in both"
}

write_kept_hook() {
  jq -n --argjson hook "$1" '{PreToolUse: [{matcher: "Write", hooks: [$hook]}]}' \
    > "$HOME_DIR/state/limited.worker-type/kept-hooks.json"
}

command_hook() {
  jq -cn --arg command "$1" '{type: "command", command: $command}'
}

prepare_hooks() {
  prepare_typed "$1"
  write_type_sources "$CASE/store-personal" "$CASE/notes/personal.md"
  mkdir -p "$CASE/hidden"
  printf 'true\n' > "$CASE/hidden/guard.sh"
  printf 'true\n' > "$FAKEBIN/guard.sh"
  printf 'true\n' > "$FAKEBIN/node"
  printf 'true\n' > "$WT/local.conf"
  ln -s /bin/bash "$FAKEBIN/renamed-shell"
}

assert_hook_refused() {
  local needle=$1 out rc
  write_kept_hook "$2"
  out=$(run_limited true); rc=$?
  expect_code 1 "$rc" "the hook $2 must refuse the start: $out"
  assert_contains "$out" "the hook PreToolUse[0][0] before a tool" "the refusal of $2 does not name the hook"
  assert_contains "$out" "$needle" "the refusal of $2 gives no reason"
  assert_not_contains "$out" hidden/ "the refusal shows text of the command $2"
}

test_an_accepted_hook_form_starts_in_the_limit() {
  local out hook
  prepare_hooks accepted-hooks
  for hook in "$(command_hook "$FAKEBIN/guard.sh")" \
    "$(command_hook "$FAKEBIN/guard.sh --strict  mode level=2 -I$FAKEBIN --config=$FAKEBIN/guard.sh")" \
    "$(command_hook "$ROOT/bin/fm-worker-stop.sh /dev/null")" \
    "$(command_hook "/bin/bash $FAKEBIN/guard.sh --strict")" \
    "$(command_hook "/usr/bin/python3 $FAKEBIN/guard.sh")" \
    "$(command_hook "$FAKEBIN/node $FAKEBIN/guard.sh")" \
    "$(command_hook "/usr/bin/nice /bin/bash $FAKEBIN/guard.sh")" \
    "$(command_hook "$FAKEBIN/guard.sh absent-word")" \
    "$(jq -cn --arg c "$FAKEBIN/guard.sh" '{type: "command", command: $c, args: ["--file", $c]}')"; do
    write_kept_hook "$hook"
    out=$(run_limited true) || fail "an accepted hook must be permitted: $hook: $out"
  done
  printf '{"PreToolUse":[]}\n' > "$HOME_DIR/state/limited.worker-type/kept-hooks.json"
  out=$(run_limited true) || fail "a type without a kept hook must be permitted: $out"
  pass "a hook with one program path and plain arguments starts in the limit"
}

test_each_other_hook_form_refuses_the_start() {
  local out guard form command
  prepare_hooks refused-hooks
  guard="$FAKEBIN/guard.sh"
  form="has a form that the limit does not accept"
  for command in "\"$guard\"" "$guard 'a b'" "$guard | /usr/bin/cat" "$guard \$HOME" "$guard \$(id)" "$guard \`id\`" \
    "$guard 2>/dev/null" "$guard && $guard" "$guard; $guard" "$guard
$CASE/hidden/guard.sh" "/bin/sh -c $guard" "/bin/bash -ec $guard" "guard.sh" "./guard.sh" "/usr/bin/env guard.sh" \
    \~/guard.sh "A=1 $guard""bash -c '$CASE/hidden/guard.sh --strict'" "bash -c 'true && $CASE/hidden/guard.sh'" \
    "sh -c \"exec $CASE/hidden/guard.sh\"" "echo \"\$($CASE/hidden/guard.sh)\"" \
    "/bin/bash" "/bin/bash guard.sh" "/bin/bash -e $guard" "/bin/sh ../hidden/guard.sh" "/usr/bin/python3 -m guard" \
    "/usr/bin/python3 -r guard" "/usr/bin/python3 guard.py" "$FAKEBIN/node guard.js" "/usr/bin/timeout 5 $guard" \
    "/usr/bin/nice -n 5 $guard" "/usr/bin/nice /bin/bash guard.sh" "$FAKEBIN/renamed-shell guard.sh" \
    "/bin/bash $FAKEBIN/absent.sh" "/bin/bash $FAKEBIN" "$guard local.conf" "$guard --config=local.conf" \
    "$guard ../../../../../../hidden/guard.sh"; do
    assert_hook_refused "$form" "$(command_hook "$command")"
  done
  assert_hook_refused "$form" "$(jq -cn --arg c "$guard" '{type: "command", command: $c, args: ["a b"]}')"
  assert_hook_refused "$form" '{"type":"http","url":"http://localhost:9/s"}'
  assert_hook_refused "$form" '{"type":"prompt","prompt":"refuse"}'
  form="names a path that the limit does not show"
  printf 'true\n' > "$HOME_DIR/state/guard.sh"
  for command in "$CASE/hidden/guard.sh" "$guard $CASE/hidden/guard.sh" "$guard --config=$CASE/hidden/guard.sh" \
    "$guard -f$CASE/hidden/guard.sh" "$FAKEBIN/../../hidden/guard.sh" "$FAKEBIN/absent.sh" "$FAKEBIN" \
    "$HOME_DIR/state/guard.sh"; do
    assert_hook_refused "$form" "$(command_hook "$command")"
  done
  rm "$HOME_DIR/state/limited.worker-type/kept-hooks.json"
  out=$(run_limited true) && fail "a session folder without its hooks must refuse the start"
  assert_contains "$out" "cannot read the hooks" "the refusal of absent hooks gives no reason"
  printf '{' > "$HOME_DIR/state/limited.worker-type/kept-hooks.json"
  out=$(run_limited true) && fail "damaged hooks must refuse the start"
  assert_contains "$out" "cannot read the hooks" "the refusal of damaged hooks gives no reason"
  pass "each other hook form refuses a start in the limit, with its event and position"
}

session_mounts() {
  limit_module 'base = Path(sys.argv[3])
task = limit.Task("limited", "ship", base / "state", base / "data", base / "wt", base / "code", base / "tmp",
                  base / "launch", ())
for mount in limit.task_mounts(task, base / "private"):
    if mount.target.name.endswith(".worker-type"):
        print(mount.access.name, mount.source.relative_to(base), mount.target.relative_to(base))' "$1"
}

test_the_session_folder_of_a_type_is_read_only() {
  CASE="$TMP_ROOT/mounts-case"
  HOME_DIR=$CASE
  write_records
  mkdir -p "$CASE/state"
  [ -z "$(session_mounts "$CASE")" ] || fail "a task without a type has a mount of a session folder"
  mkdir "$CASE/state/limited.worker-type" "$CASE/state/other.worker-type"
  [ "$(session_mounts "$CASE")" = "READ state/limited.worker-type state/limited.worker-type" ] \
    || fail "the limit does not show only the session folder of this task, read-only: $(session_mounts "$CASE")"
  pass "the limit shows the session folder of the task, read-only"
}

record_mounts() {
  limit_module 'base = Path(sys.argv[3])
task = limit.Task("limited", "ship", base / "state", base / "data", base / "wt", base / "code", base / "tmp",
                  base / "launch", ())
for mount in limit.ordered(limit.task_mounts(task, base / "private")):
    if base / "data" in mount.target.parents:
        print(mount.access.name, mount.target.relative_to(base))' "$1" 2>&1
}

test_the_start_records_are_read_only() {
  local name out records
  CASE="$TMP_ROOT/start-records"
  HOME_DIR=$CASE
  records="$CASE/data/.start-records/limited"
  write_records
  mkdir -p "$CASE/state"
  assert_equals "$(printf 'READ data/.start-records/limited\nWRITE data/limited')" "$(record_mounts "$CASE" | sort)" \
    "the session can write the folder of its start records"
  for name in brief.md launch-brief.md contract.json; do
    mv "$records/$name" "$CASE/kept"
    assert_contains "$(record_mounts "$CASE")" "has no $name" "a start without the record must be refused"
    mv "$CASE/kept" "$records/$name"
  done
  pass "the folder of the start records is read-only in the limit, and an absent record refuses the start"
}

write_message_contract() {
  jq -n '{schema: "fm-contract.v1", version: 1, worker: "limited", type: "worker@v1",
    task: {goal: "g", source: "brief.md", not_this: "n"}, success: {TEST_A: "a check"}, delivery: "pr"}' > "$1"
}

test_a_new_start_reads_no_record_of_a_session() {
  local out own records name ROOT=$ROOT
  new_case record-link
  ROOT=$(code_without_the_refusal)
  write_tenants
  own=$HOME_DIR/data/limited
  records=$HOME_DIR/data/.start-records/limited
  mkdir -p "$own"
  write_message_contract "$own/contract.json"
  out=$(spawn_ship limited --tenant personal) || fail "the first start should succeed: $out"
  for name in brief.md contract.json launch-brief.md; do
    assert_present "$records/$name" "the folder of the start records has no $name"
    assert_absent "$own/$name" "a start record stays in a folder that the session can write"
  done
  assert_grep "$records/contract.json" "$records/launch-brief.md" "the instructions do not name the contract file"
  sed -i '3i case "$*" in *"#{pane_current_command}"*) echo bash; exit 0 ;; esac' "$FAKEBIN/tmux"
  printf '%s\n' "$WORK_MARKER" > "$CASE/target"
  for name in brief.md contract.json launch-brief.md; do ln -s "$CASE/target" "$own/$name"; done
  out=$(relaunch_limited) || fail "a new start should use its own records: $out"
  ! grep -rqF -- "$WORK_MARKER" "$HOME_DIR/data/.start-records" "$HOME_DIR/state" || fail "a link of the session reached the new start"
  assert_equals "$WORK_MARKER" "$(cat "$CASE/target")" "the new start changed the file behind the link"
  pass "a new start reads no record that a session made"
}

test_a_linked_record_refuses_the_first_start() {
  local out ROOT=$ROOT
  new_case first-record-link
  ROOT=$(code_without_the_refusal)
  write_tenants
  mkdir -p "$HOME_DIR/data/limited"
  write_message_contract "$CASE/target"
  ln -s "$CASE/target" "$HOME_DIR/data/limited/contract.json"
  out=$(spawn_ship limited --tenant personal) && fail "a linked start record must refuse the start: $out"
  assert_absent "$HOME_DIR/data/.start-records/limited" "a refused start must keep no start record"
  assert_absent "$HOME_DIR/state/limited.meta" "a refused start must not write a task record"
  pass "a linked start record refuses the first start"
}

test_a_limited_task_cannot_be_promoted() {
  local out before ROOT=$ROOT
  new_case promotion
  ROOT=$(code_without_the_refusal)
  write_tenants
  write_records
  fm_write_meta "$HOME_DIR/state/limited.meta" kind=scout tenant=personal "project=$PROJ" "worktree=$WT"
  before=$(cd "$HOME_DIR" && find data state/limited.meta -type f -exec cksum {} + | sort)
  out=$(FM_HOME="$HOME_DIR" "$ROOT/bin/fm-promote.sh" limited --mode direct-PR --yolo off 2>&1) \
    && fail "a promotion of a limited task must be refused"
  assert_contains "$out" "cannot be promoted" "the refusal of a promotion gives no reason: $out"
  assert_contains "$out" "new ship task" "the refusal of a promotion names no way out"
  assert_equals "$before" "$(cd "$HOME_DIR" && find data state/limited.meta -type f -exec cksum {} + | sort)" \
    "a refused promotion must change nothing"
  pass "a limited task cannot be promoted"
}

test_a_contract_change_stays_outside_the_folder_of_a_session() {
  local out own records
  prepare_outside_calls contract-change
  own=$HOME_DIR/data/limited
  records=$HOME_DIR/data/.start-records/limited
  mkdir -p "$records"
  write_message_contract "$records/contract.json"
  : > "$HOME_DIR/config/worker-contract"
  fm_write_meta "$HOME_DIR/state/limited.meta" kind=ship tenant=personal mode=direct-PR contract=1
  jq '{type: "change", reason: "r", new_contract: (.task.goal = "h")}' "$records/contract.json" > "$CASE/draft.json"
  ln -s "$CASE/target/file" "$own/contract.json"
  ln -s "$CASE/target/file" "$own/contract.v1.json"
  out=$(FM_HOME="$HOME_DIR" "$ROOT/bin/fm-message.sh" limited "$CASE/draft.json" 2>&1)
  assert_equals 2 "$(jq .version "$records/contract.json")" "the new contract is not in the folder of the records: $out"
  assert_present "$records/contract.v1.json" "the old contract is not in the folder of the records"
  assert_equals kept "$(cat "$CASE/target/file")" "the contract change wrote through a link"
  pass "a contract change stays outside the folder of a session"
}

test_a_contract_write_uses_one_open_file() {
  local swapper number hits=0
  CASE="$TMP_ROOT/one-open-file"
  mkdir -p "$CASE/own" "$CASE/other"
  python3 -I -c 'import os, sys, time
own, target = sys.argv[1:]
end = time.time() + 60
while time.time() < end:
    for name in os.listdir(own):
        path = f"{own}/{name}"
        if name.startswith(".") and name != ".swap" and not os.path.islink(path):
            try:
                os.symlink(target, f"{own}/.swap")
                os.rename(f"{own}/.swap", path)
            except OSError:
                pass' "$CASE/own" "$CASE/other/file" &
  swapper=$!
  for number in $(seq 1 200); do
    printf 'kept\n' > "$CASE/other/file"
    rm -f "$CASE/own/contract.json"
    bash -c '. "$1/bin/fm-dod-lib.sh"; fm_contract_publish "$2" "$3"' _ "$ROOT" "$CASE/own/contract.json" "{\"n\": $number}" 2>/dev/null
    [ "$(cat "$CASE/other/file")" = kept ] || hits=$((hits + 1))
  done
  kill "$swapper"
  wait "$swapper" 2>/dev/null
  assert_equals 0 "$hits" "a link of a session took a contract write"
  pass "a contract write uses one open file"
}

outside_file() {
  bash -c '. "$1/bin/fm-tenant-lib.sh"; shift; fm_tenant_file "$@"' _ "$ROOT" "$HOME_DIR/state" limited "$@"
}

prepare_outside_calls() {
  new_case "$1"
  mkdir -p "$HOME_DIR/state/tenant-git/limited" "$HOME_DIR/data/limited" "$CASE/target"
  printf 'kept\n' > "$CASE/target/file"
}

test_the_shared_function_refuses_a_link_in_each_part() {
  local own path out
  prepare_outside_calls shared-function
  own=$HOME_DIR/data/limited
  ln -s "$CASE/target/file" "$own/leaf"
  ln -s "$CASE/target" "$own/part"
  for path in "$own/leaf" "$own/part/file"; do
    out=$(outside_file read "$path" 2> /dev/null) || fail "a refused read must print a path"
    [ -n "$out" ] && [ ! -e "$out" ] || fail "a read followed the link $path: $out"
  done
  printf 'new\n' | outside_file write "$own/leaf" || fail "a write replaces a link at the last part"
  assert_equals new "$(cat "$own/leaf")" "the write should make its own file"
  [ ! -L "$own/leaf" ] || fail "the link must not stay"
  ! printf 'new\n' | outside_file write "$own/part/file" 2> /dev/null || fail "a write followed a linked folder"
  ! outside_file folder "$own/part/more" 2> /dev/null || fail "a folder was made through a link"
  ! outside_file remove "$own/part/file" 2> /dev/null || fail "a removal followed a linked folder"
  assert_equals file "$(ls -A "$CASE/target")" "the other folder must not change"
  assert_equals kept "$(cat "$CASE/target/file")" "the other file must not change"
  mkfifo "$own/pipe"
  out=$(outside_file read "$own/pipe" 2> /dev/null)
  [ ! -e "$out" ] || fail "a read took a file that is not regular"
  printf 'text\n' > "$own/plain"
  touch -d @1000 "$own/plain"
  out=$(outside_file read "$own/plain")
  assert_equals "text 1000" "$(cat "$out") $(stat -c %Y "$out")" "a read gives the text and the time of the file"
  rm "$own/plain"
  out=$(outside_file read "$own/plain")
  [ ! -e "$out" ] || fail "an earlier copy must not stay after the file went away"
  pass "the shared function refuses a link in each part of a path"
}

test_the_inbox_calls_follow_no_link_of_a_session() {
  local inbox out
  prepare_outside_calls inbox-links
  inbox=$HOME_DIR/state/limited.inbox
  mkdir -p "$inbox"
  printf 'schema=fm-task-inbox.v1\n--\nkept\n' > "$CASE/target/file"
  ln -s "$CASE/target/file" "$inbox/001.msg"
  ln -s "$CASE/target" "$inbox/handled"
  out=$(FM_HOME=$HOME_DIR bash -c '. "$1/bin/fm-task-inbox-lib.sh"
    fm_task_inbox_body "$2/001.msg"
    fm_task_inbox_write "${2%/*}" limited hello && echo sent' _ "$ROOT" "$inbox" 2>&1)
  assert_not_contains "$out" kept "a read of a message followed a link: $out"
  assert_not_contains "$out" sent "a send used a linked folder: $out"
  assert_equals file "$(ls -A "$CASE/target")" "the other folder must not change"
  rm "$inbox/001.msg" "$inbox/handled"
  out=$(FM_HOME=$HOME_DIR bash -c '. "$1/bin/fm-task-inbox-lib.sh"
    fm_task_inbox_body "$(fm_task_inbox_write "${2%/*}" limited hello)"' _ "$ROOT" "$inbox" 2>&1)
  assert_equals hello "$out" "a send and a read with no link should operate"
  pass "the inbox calls follow no link of a session"
}

test_the_trust_entry_follows_no_link_of_a_session() {
  local account out
  prepare_outside_calls trust-link
  account=$CASE/personal/account
  printf '{"other": true}\n' > "$CASE/work/account/.claude.json"
  ln -s "$CASE/work/account/.claude.json" "$account/.claude.json"
  out=$(CLAUDE_CONFIG_DIR=$account FM_TRUST_TENANT_STATE=$HOME_DIR/state FM_TRUST_TENANT_TASK=limited \
    "$ROOT/bin/fm-claude-trust.sh" "$WT" "$PROJ" 2>&1) && fail "a linked account file must be refused: $out"
  assert_equals '{"other": true}' "$(cat "$CASE/work/account/.claude.json")" "the file of the other account changed"
  rm "$account/.claude.json"
  out=$(CLAUDE_CONFIG_DIR=$account FM_TRUST_TENANT_STATE=$HOME_DIR/state FM_TRUST_TENANT_TASK=limited \
    "$ROOT/bin/fm-claude-trust.sh" "$WT" "$PROJ" 2>&1) || fail "a plain account file should get the entry: $out"
  assert_grep hasTrustDialogAccepted "$account/.claude.json" "the entry is absent"
  pass "the trust entry follows no link of a session"
}

relaunch_limited() {
  printf 'fm-limited\n' > "$FAKEBIN/.spawn-window"
  FM_FAKE_LAUNCH_LOG="$CASE/again.log" FM_TEST_CLAUDE_CONFIG_DIR="$CASE/personal/account" \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" limited --relaunch
}

test_a_new_start_writes_no_settings_through_a_link() {
  local out ROOT=$ROOT
  new_case settings-link
  ROOT=$(code_without_the_refusal)
  write_tenants
  out=$(spawn_ship limited --tenant personal) || fail "the first start should succeed: $out"
  sed -i '3i case "$*" in *"#{pane_current_command}"*) echo bash; exit 0 ;; esac' "$FAKEBIN/tmux"
  mkdir -p "$CASE/target"
  printf 'kept\n' > "$CASE/target/settings.local.json"
  rm -rf "$WT/.claude"
  ln -s "$CASE/target" "$WT/.claude"
  out=$(relaunch_limited) && fail "a new start through a linked folder must be refused: $out"
  assert_equals kept "$(cat "$CASE/target/settings.local.json")" "the new start changed a file through the linked folder"
  rm "$WT/.claude"
  mkdir "$WT/.claude"
  ln -s "$CASE/target/settings.local.json" "$WT/.claude/settings.local.json"
  out=$(relaunch_limited) || fail "a new start should replace a linked settings file: $out"
  assert_equals kept "$(cat "$CASE/target/settings.local.json")" "the new start wrote through the linked file"
  assert_grep UserPromptSubmit "$WT/.claude/settings.local.json" "the copy has no settings of the start"
  pass "a new start writes no settings through a link of a session"
}

prepare_typed() {
  new_case "$1"
  write_tenants
  mkdir -p "$CASE/scratch" "$CASE/launch-$LONG_NAME" "$HOME_DIR/state/limited.worker-type"
  write_records
  printf '{"PreToolUse":[]}\n' > "$HOME_DIR/state/limited.worker-type/kept-hooks.json"
}

write_type_sources() {
  jq -n --arg skill "$1" --arg rule "$2" '{schema: "fm-worker-home.v1", skills: {ponytail: $skill}, rules: [$rule]}' \
    > "$HOME_DIR/config/worker-types.json"
}

assert_type_source_refused() {
  local label=$1 out rc
  out=$(run_limited true); rc=$?
  expect_code 1 "$rc" "$label must refuse the start: $out"
  assert_contains "$out" "overlaps a private path of tenant work" "$label: the refusal gives no reason"
}

test_the_sources_of_a_type_stay_outside_other_tenants() {
  local out
  prepare_typed type-sources
  mkdir -p "$CASE/store-personal/skill"
  write_type_sources "$CASE/store-personal/skill" "$CASE/notes/digest.md"
  out=$(run_limited true) || fail "sources of this tenant must be permitted: $out"
  write_type_sources "$CASE/store-work/work" "$CASE/notes/digest.md"
  assert_type_source_refused "a skill folder of a different tenant"
  ln -s "$CASE/store-work/work" "$CASE/skill-link"
  write_type_sources "$CASE/skill-link" "$CASE/notes/digest.md"
  assert_type_source_refused "a link to a skill folder of a different tenant"
  write_type_sources "$CASE/store-personal/skill" "$CASE/work/credential"
  assert_type_source_refused "a rule file of a different tenant"
  printf '{' > "$HOME_DIR/config/worker-types.json"
  out=$(run_limited true) && fail "a damaged home file must refuse the start"
  assert_contains "$out" "cannot read" "the refusal of a damaged home file gives no reason"
  rm -r "$HOME_DIR/state/limited.worker-type"
  out=$(run_limited true) || fail "a task without a type must not read the home file of the types: $out"
  pass "a skill folder or rule file of a different tenant cannot reach the session of a type"
}

test_the_limit_shows_the_session_folder() {
  local out
  prepare_limited session-folder
  write_type_sources "$CASE/store-personal" "$CASE/notes/personal.md"
  mkdir -p "$HOME_DIR/state/limited.worker-type"
  printf 'session-marker\n' > "$HOME_DIR/state/limited.worker-type/rules.md"
  printf '{"PreToolUse":[]}\n' > "$HOME_DIR/state/limited.worker-type/kept-hooks.json"
  out=$(run_limited "cat $HOME_DIR/state/limited.worker-type/rules.md; echo x >> $HOME_DIR/state/limited.worker-type/rules.md || echo folder-kept")
  assert_contains "$out" session-marker "the session folder is not visible in the limit: $out"
  assert_contains "$out" folder-kept "the session can change its session folder: $out"
  pass "the session folder is visible in the limit, and read-only"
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
  test_a_needed_program_outside_the_tool_lines_is_refused
  test_selection_uses_the_record_and_the_scrum_master
  test_no_session_starts_while_a_route_is_open
  test_a_local_only_task_is_refused_in_the_limit
  test_a_copy_with_its_own_git_folder_is_refused_in_the_limit
  test_a_limited_worker_gets_the_git_rules
  test_unsafe_configurations_are_refused
  test_a_linked_home_is_refused
  test_a_linked_credential_path_is_refused
  test_a_limited_session_gives_its_sessions
  test_a_session_path_outside_the_account_folder_is_refused
  test_the_start_gives_the_account_folder_to_the_limit
  test_the_launcher_gives_one_tool_list
  test_the_session_folder_of_a_type_is_read_only
  test_the_start_records_are_read_only
  test_a_new_start_reads_no_record_of_a_session
  test_a_linked_record_refuses_the_first_start
  test_a_limited_task_cannot_be_promoted
  test_a_contract_change_stays_outside_the_folder_of_a_session
  test_a_contract_write_uses_one_open_file
  test_the_shared_function_refuses_a_link_in_each_part
  test_the_inbox_calls_follow_no_link_of_a_session
  test_the_trust_entry_follows_no_link_of_a_session
  test_a_new_start_writes_no_settings_through_a_link
  test_the_sources_of_a_type_stay_outside_other_tenants
  test_an_accepted_hook_form_starts_in_the_limit
  test_each_other_hook_form_refuses_the_start
  test_the_limit_mounts_the_record_of_its_task_only
  test_the_session_mounts_only_the_private_record
  test_the_private_record_reads_a_snapshot_of_the_objects
  test_the_function_runs_only_the_calls_of_the_table
  test_the_file_count_stops_at_the_time_limit
  test_the_system_limit_is_refused_where_it_cannot_work
  test_the_system_limit_gives_the_session_its_list
test_the_end_of_a_limited_session_ends_each_process
fi
if bwrap --unshare-all --ro-bind / / true 2>/dev/null; then
  test_the_system_limit_holds_in_bwrap
  test_the_limit_refuses_the_other_tenant
  test_the_limit_permits_its_own_tenant
  test_the_context_store_is_read_only_in_the_limit
  test_the_tool_policy_has_only_listed_servers
  test_the_session_gets_only_listed_tools
  test_the_limit_keeps_the_memory_settings_of_the_launch
  test_the_network_refuses_local_services
  test_the_status_goes_to_the_record
  test_the_busy_event_goes_to_the_record
  test_the_limit_gives_the_session_to_the_record
  test_a_limited_worker_sends_its_result
  test_the_terminal_is_separate
  test_the_guard_refuses_with_a_regular_file
  test_a_linked_guard_file_is_refused
  test_a_dangling_start_link_is_refused
  test_a_link_in_a_parent_folder_is_refused
  test_linked_code_is_refused
  test_a_session_writes_only_its_private_record
  test_the_function_reads_the_files_in_the_limit
  test_the_collect_brings_only_the_branch_back
  test_the_session_end_collects_and_a_refused_collect_leaves_nothing
  test_the_review_diff_collects_before_it_reads_the_local_branch
  test_cleanup_collects_before_it_examines_the_work
  test_the_report_names_unsaved_work_in_a_nested_repository
  test_cleanup_refuses_nested_work_and_removes_nested_git_folders
  test_cleanup_keeps_the_record_when_the_collect_cannot_run
  test_git_outside_works_only_through_the_function
  test_a_second_session_and_a_cleanup_wait_for_the_first
  test_the_removal_follows_no_link_and_can_run_again
  test_a_stopped_start_gives_its_slot_back_only_without_work
  test_a_copy_that_the_limit_cannot_hold_is_refused
  test_a_branch_that_the_session_never_made_is_no_failure
  test_a_collect_that_hangs_stops_at_the_time_limit
  test_normal_git_work_runs_in_the_limit
  test_a_swap_after_the_check_keeps_the_checked_file
  test_a_mount_of_a_different_file_stops_the_start
  test_the_git_paths_are_read_one_time
  test_starts_during_swaps_never_show_the_other_tenant
  test_a_link_in_a_visible_folder_stays_as_before
  test_the_limit_shows_the_session_folder
else
  echo "skip: live limit cases: this host cannot run bwrap, so the limit itself is not examined"
fi
