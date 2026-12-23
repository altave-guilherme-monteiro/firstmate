#!/usr/bin/env bash
set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/fixtures.sh"

TMP_ROOT=$(cd "$(fm_test_tmproot fm-hosts)" && pwd -P)
GATE="$ROOT/bin/fm-named-host.sh"
HOSTS=(web-1.example.invalid db.example.invalid 192.0.2.10 2001:db8::10)

decide() {
  jq -n --arg command "$1" '{tool_name: "Bash", tool_input: {command: $command}}' | "$GATE" hook "${HOSTS[@]}" 2>&1
}

assert_permitted() {
  local command out rc
  for command in "$@"; do
    out=$(decide "$command"); rc=$?
    expect_code 0 "$rc" "must be permitted: $command: $out"
  done
}

assert_refused() {
  local needle=$1 command out rc
  shift
  for command in "$@"; do
    out=$(decide "$command"); rc=$?
    expect_code 2 "$rc" "must be refused: $command: $out"
    assert_contains "$out" "named-host: refused." "the refusal should name the check: $command"
    assert_contains "$out" "$needle" "the refusal should give its reason: $command: $out"
  done
}

test_each_program_permits_a_named_host() {
  assert_permitted \
    'ssh web-1.example.invalid uptime' \
    'ssh deploy@web-1.example.invalid' \
    'ssh -p 2222 deploy@192.0.2.10 "df -h"' \
    'ssh ssh://deploy@web-1.example.invalid:2222' \
    'ssh 2001:db8::10' \
    'ssh deploy@2001:db8::10' \
    'ssh -o ConnectTimeout=5 -i /tmp/key web-1.example.invalid' \
    'ssh -J db.example.invalid web-1.example.invalid' \
    'ssh -F /dev/null web-1.example.invalid' \
    'scp report.txt deploy@web-1.example.invalid:/tmp/' \
    'scp -P 2222 -r web-1.example.invalid:/var/log/app ./logs' \
    "scp ./\"\$name\" \"[2001:db8::10]:/tmp/\$name\"" \
    "ssh web-1.example.invalid \"ls \$DIR\"" \
    'sftp -P 2222 deploy@db.example.invalid' \
    'rsync -avz -e "ssh -p 2222" ./dist/ web-1.example.invalid:/srv/app/' \
    'rsync rsync://db.example.invalid/backup/ ./backup' \
    'rsync -a ./from/ ./to/'
  pass "each program permits a named host"
}

test_a_command_without_a_connection_is_permitted() {
  assert_permitted \
    'ls -la' \
    'ssh -V' \
    'command -v ssh' \
    'grep -n ssh /etc/services' \
    'echo "ssh other.example.invalid"' \
    'git log --grep=rsync' \
    'systemctl status ssh'
  pass "a command that opens no connection is permitted"
}

test_another_host_is_refused() {
  assert_refused "does not name the host 'other.example.invalid'" \
    'ssh other.example.invalid' \
    'ssh root@other.example.invalid uptime' \
    'ssh -p 22 other.example.invalid' \
    'ssh -o StrictHostKeyChecking=no other.example.invalid' \
    'scp report.txt other.example.invalid:/tmp/' \
    'sftp other.example.invalid' \
    'rsync -a ./dist/ deploy@other.example.invalid:/srv/' \
    'rsync -a other.example.invalid::module ./m' \
    'scp web-1.example.invalid:/a other.example.invalid:/b'
  assert_refused "Named: web-1.example.invalid, db.example.invalid, 192.0.2.10, 2001:db8::10." 'ssh other.example.invalid'
  assert_refused "does not name the host" \
    'ssh ssh://web-1.example.invalid.other.invalid:22' \
    'ssh WEB-1.example.invalid' \
    'ssh web-1' \
    'ssh 2001:db8::11' \
    'ssh *.example.invalid'
  pass "a host that the task does not name is refused"
}

test_a_command_behind_another_is_examined() {
  local command
  for command in \
    'env LANG=C ssh other.example.invalid' \
    'sudo -u deploy ssh other.example.invalid' \
    'timeout 30 ssh other.example.invalid' \
    'nohup nice -n 5 ssh other.example.invalid &' \
    'sshpass -p x ssh other.example.invalid' \
    'ssh web-1.example.invalid uptime && ssh other.example.invalid' \
    'ssh web-1.example.invalid; scp a other.example.invalid:/a' \
    'true | ssh other.example.invalid' \
    'if ssh other.example.invalid true; then echo ok; fi' \
    '(cd /tmp && ssh other.example.invalid)' \
    "echo \"\$(ssh other.example.invalid hostname)\"" \
    'bash -c "ssh other.example.invalid"' \
    "ssh web-1.example.invalid 'ssh other.example.invalid'" \
    'ss"h" other.example.invalid'; do
    assert_refused "other.example.invalid" "$command"
  done
  pass "a command behind another command, and each command of a line, is examined"
}

test_a_route_to_another_host_is_refused() {
  assert_refused "does not name the host 'other.example.invalid'" \
    'ssh -J other.example.invalid web-1.example.invalid' \
    'ssh -J db.example.invalid,deploy@other.example.invalid:22 web-1.example.invalid' \
    'ssh web-1.example.invalid -J other.example.invalid' \
    'ssh -o HostName=other.example.invalid web-1.example.invalid' \
    'ssh -oProxyJump=other.example.invalid web-1.example.invalid' \
    'rsync -e "ssh -J other.example.invalid" a web-1.example.invalid:/a' \
    'RSYNC_RSH="ssh -J other.example.invalid" rsync a web-1.example.invalid:/a'
  assert_refused "can reach a host that is not named" \
    'ssh -o ProxyCommand="nc other.example.invalid 22" web-1.example.invalid' \
    'ssh -W other.example.invalid:22 web-1.example.invalid' \
    'ssh -L 8022:other.example.invalid:22 web-1.example.invalid' \
    'ssh -D 1080 web-1.example.invalid' \
    'scp -S /tmp/wrapper a web-1.example.invalid:/a'
  assert_refused "a configuration file" \
    'ssh -F /tmp/config web-1.example.invalid' \
    'scp -F/tmp/config a web-1.example.invalid:/a'
  pass "a jump host, a host option, a forward, and a configuration file cannot add a host"
}

test_a_host_that_cannot_be_read_is_refused() {
  assert_refused "cannot read" \
    "ssh \"\$TARGET\"" \
    "ssh deploy@\${HOST} uptime" \
    "ssh \$(cat host.txt)" \
    "scp report.txt \"\$DEST\"" \
    "rsync -a ./a \"\$REMOTE:/a\"" \
    'echo other.example.invalid | xargs ssh' \
    "ssh -o \"\$OPTION\" web-1.example.invalid" \
    'ssh -Z web-1.example.invalid' \
    "ssh 'unclosed"
  pass "a host that the check cannot read is refused"
}

test_an_empty_list_refuses_each_host() {
  local out rc
  out=$(jq -n '{tool_input: {command: "ssh web-1.example.invalid"}}' | "$GATE" hook 2>&1); rc=$?
  expect_code 2 "$rc" "an empty list must refuse: $out"
  assert_contains "$out" "Named: none." "the refusal should say that no host is named"
  pass "an empty list refuses each host"
}

test_a_check_that_cannot_run_refuses() {
  local out rc bin="$TMP_ROOT/no-node" tool
  mkdir -p "$bin"
  for tool in bash dirname cat; do
    ln -s "$(command -v "$tool")" "$bin/$tool"
  done
  out=$(printf '{"tool_input":{"command":"ls"}}' | PATH="$bin" "$GATE" hook web-1.example.invalid 2>&1); rc=$?
  expect_code 2 "$rc" "without node each command must be refused: $out"
  assert_contains "$out" "node" "the refusal should name the missing program"
  out=$(printf 'not json' | "$GATE" hook web-1.example.invalid 2>&1); rc=$?
  expect_code 2 "$rc" "an input that cannot be read must be refused: $out"
  pass "a check that cannot run refuses"
}

contract_json() {
  jq -n --arg type "$1" --argjson limits "$2" '{type: $type} + (if $limits == null then {} else {limits: $limits} end)'
}

test_the_start_reads_the_contract() {
  local file="$TMP_ROOT/contract.json" out rc limits runtime
  spec() {
    "$GATE" spec "$1" task "$2" 2>&1
  }
  out=$(spec "$TMP_ROOT/absent.json" claude); rc=$?
  expect_code 0 "$rc" "without a contract the start continues: $out"
  [ -z "$out" ] || fail "without a contract there is no hook and no warning: $out"
  contract_json back-end@v1 null > "$file"
  out=$(spec "$file" claude); rc=$?
  expect_code 0 "$rc" "without the list the start continues: $out"
  [ -z "$out" ] || fail "another type without the list gets no hook and no warning: $out"
  for limits in null '{"write": [], "hidden": [], "forbidden": []}'; do
    contract_json devops@v1 "$limits" > "$file"
    for runtime in claude codex; do
      out=$(spec "$file" "$runtime"); rc=$?
      expect_code 2 "$rc" "a devops task without the list must be refused on $runtime: $limits: $out"
      assert_contains "$out" "limits.hosts" "the refusal should name the field"
    done
  done
  contract_json devops@v1 '{"hosts": ["web-1.example.invalid"]}' > "$file"
  out=$(spec "$file" claude); rc=$?
  expect_code 0 "$rc" "a list asks for the hook: $out"
  [ "$out" = '["web-1.example.invalid"]' ] || fail "the start should get the list: $out"
  out=$(spec "$file" codex); rc=$?
  expect_code 0 "$rc" "another runtime starts: $out"
  assert_contains "$out" "warning: named-host" "another runtime should get a warning"
  assert_not_contains "$out" "[" "another runtime gets no hook"
  for limits in '{"hosts": "web-1"}' '{"hosts": ["*.example.invalid"]}' '{"hosts": ["a b"]}' '{"hosts": [1]}' '"text"'; do
    contract_json devops@v1 "$limits" > "$file"
    out=$(spec "$file" claude); rc=$?
    expect_code 2 "$rc" "an invalid list must refuse: $limits: $out"
  done
  for limits in 'not json' ''; do
    printf '%s' "$limits" > "$file"
    out=$(spec "$file" claude); rc=$?
    expect_code 2 "$rc" "a contract that cannot be read must refuse: $limits: $out"
  done
  pass "the start takes the hosts from the contract, and refuses a list that it cannot read"
}

test_the_contract_form_accepts_the_list() {
  local file="$TMP_ROOT/form.json" out rc
  form() {
    jq -n --argjson limits "$1" '{schema: "fm-contract.v1", version: 1, worker: "task", type: "devops@v1",
      task: {goal: "g", source: "s", not_this: "n"}, success: {TEST_A: "a"}, delivery: "pr", limits: $limits}' > "$file"
    jq -n --slurpfile contract "$file" -f "$ROOT/bin/fm-contract.jq" 2>&1
  }
  out=$(form '{"write": [], "hidden": [], "forbidden": []}'); rc=$?
  expect_code 0 "$rc" "limits without the list stay valid: $out"
  out=$(form '{"write": [], "hidden": [], "forbidden": [], "hosts": ["web-1.example.invalid", "2001:db8::10"]}'); rc=$?
  expect_code 0 "$rc" "limits with the list should be valid: $out"
  out=$(form '{"write": [], "hidden": [], "forbidden": [], "hosts": ["*.example.invalid"]}'); rc=$?
  expect_code 1 "$rc" "a pattern is not a host: $out"
  assert_contains "$out" "contract.limits.hosts" "the refusal should name the field"
  pass "the contract form accepts limits.hosts, and refuses a pattern"
}

new_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  WT="$CASE/wt"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$CASE/project" "$WT" "wt-$1"
  : > "$CASE/launch.log"
}

start() {
  fm_test_spawn_brief "$HOME_DIR" "$1"
  [ -z "$2" ] || jq --arg worker "$1" '{schema: "fm-contract.v1", version: 1, worker: $worker,
    task: {goal: "g", source: "brief.md", not_this: "n"}, success: {TEST_A: "a check"}, delivery: "pr"} + .
    | if has("limits") then .limits = {write: [], hidden: [], forbidden: []} + .limits else . end' \
    <<<"$2" > "$HOME_DIR/data/$1/contract.json"
  FM_FAKE_LAUNCH_LOG="$CASE/launch.log" fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$1" "$CASE/project" \
    --mode no-mistakes --yolo off
}

hook_command() {
  jq -r '.hooks.PreToolUse[]? | select(.matcher == "Bash|Monitor") | .hooks[0].command' "$WT/.claude/settings.local.json"
}

test_a_start_with_hosts_installs_the_hook() {
  local out rc command
  new_case with-hosts
  out=$(start named-with "$(contract_json devops@v1 '{"hosts": ["web-1.example.invalid"]}')"); rc=$?
  expect_code 0 "$rc" "a start with hosts should succeed: $out"
  command=$(hook_command)
  assert_contains "$command" "fm-named-host.sh" "the worker should get the hook"
  case "$command" in *'|| exit 2') ;; *) fail "a hook that cannot run must refuse: $command" ;; esac
  out=$(jq -n '{tool_input: {command: "ssh web-1.example.invalid"}}' | bash -c "$command" 2>&1); rc=$?
  expect_code 0 "$rc" "the installed hook should permit the named host: $out"
  out=$(jq -n '{tool_input: {command: "ssh other.example.invalid"}}' | bash -c "$command" 2>&1); rc=$?
  expect_code 2 "$rc" "the installed hook should refuse another host: $out"
  out=$(printf '{}' | bash -c "${command/fm-named-host.sh/fm-absent.sh}" 2>&1); rc=$?
  expect_code 2 "$rc" "an absent script must refuse: $out"
  pass "a start with hosts installs the hook with the list of this start"
}

test_a_start_without_hosts_does_not_change() {
  local out rc id contract
  for id in named-without named-backend; do
    new_case "$id"
    contract=''
    [ "$id" = named-without ] || contract=$(contract_json back-end@v1 null)
    out=$(start "$id" "$contract"); rc=$?
    expect_code 0 "$rc" "a start without the list should succeed: $id: $out"
    assert_no_grep "fm-named-host.sh" "$WT/.claude/settings.local.json" "no hook without the list: $id"
    assert_not_contains "$out" "named-host:" "no message without the list: $id"
  done
  pass "a start without hosts does not change for a task that is not devops"
}

test_a_devops_start_without_hosts_is_refused() {
  local out rc
  new_case devops-none
  out=$(start named-devops "$(contract_json devops@v1 null)"); rc=$?
  expect_code 1 "$rc" "a devops start without hosts must be refused: $out"
  assert_contains "$out" "named-host: refused." "the refusal should name the check"
  assert_contains "$out" "limits.hosts" "the refusal should name the field"
  assert_absent "$HOME_DIR/state/named-devops.meta" "a refused start must not write a task record"
  [ ! -s "$CASE/launch.log" ] || fail "a refused start must not start a worker"
  pass "a devops start without hosts is refused"
}

test_a_start_with_a_bad_list_is_refused() {
  local out rc
  new_case bad-list
  out=$(start named-bad "$(contract_json devops@v1 '{"hosts": ["*"]}')"); rc=$?
  expect_code 1 "$rc" "a bad list must refuse the start: $out"
  assert_contains "$out" "limits.hosts" "the refusal should name the field"
  assert_absent "$HOME_DIR/state/named-bad.meta" "a refused start must not write a task record"
  [ ! -s "$CASE/launch.log" ] || fail "a refused start must not start a worker"
  pass "a start with a list that cannot be read is refused"
}

test_each_program_permits_a_named_host
test_a_command_without_a_connection_is_permitted
test_another_host_is_refused
test_a_command_behind_another_is_examined
test_a_route_to_another_host_is_refused
test_a_host_that_cannot_be_read_is_refused
test_an_empty_list_refuses_each_host
test_a_check_that_cannot_run_refuses
test_the_start_reads_the_contract
test_the_contract_form_accepts_the_list
test_a_start_with_hosts_installs_the_hook
test_a_start_without_hosts_does_not_change
test_a_devops_start_without_hosts_is_refused
test_a_start_with_a_bad_list_is_refused
