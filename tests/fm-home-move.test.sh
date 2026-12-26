#!/usr/bin/env bash
# Behavior tests for bin/fm-home-move.sh. An Orchestrator home, one lead home,
# and one context store with real records go to a second folder and come back. A
# stand-in for ssh runs the remote commands here, or loses the connection.

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
set -u

command -v rsync >/dev/null 2>&1 || { pass "skipped: rsync is not installed"; exit 0; }
TMP_ROOT=$(cd "$(fm_test_tmproot fm-home-move)" && pwd -P)
unset FM_HOME FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
SEEDED="$TMP_ROOT/seeded"

cat >"$FAKEBIN/ssh" <<'SH'
while [ "${1#-}" != "$1" ]; do shift 2; done
[ "$1" = far ] || { echo "ssh: unknown name $1" >&2; exit 255; }
shift
[ ! -e "$OFFLINE" ] || { echo 'ssh: timed out' >&2; exit 255; }
exec bash -c "$*"
SH
chmod +x "$FAKEBIN/ssh"

seed() {
  local main="$SEEDED/firstmate" lead="$SEEDED/leads/a" store="$SEEDED/store"
  mkdir -p "$main/projects" "$main/data/task-1" "$main/state/task-1.inbox/handled" "$main/config" "$SEEDED/leads"
  fm_git_init_commit "$main/projects/alpha"
  fm_git_add_origin "$main/projects/alpha" "$TMP_ROOT/remotes/alpha.git"
  printf -- '- alpha [direct-PR] - alpha project (added 2026-06-22)\n' >"$main/data/projects.md"
  FM_HOME="$main" FM_SECONDMATE_CHARTER='work for alpha' FM_SECONDMATE_SCOPE='work for alpha' \
    "$ROOT/bin/fm-home-seed.sh" lead-a "$lead" alpha >/dev/null || fail "fixture: the lead seed failed"
  printf '## In flight\n\n## Queued\n- [ ] item-1 - one item\n\n## Done\n' | tee "$main/data/backlog.md" >"$lead/data/backlog.md"
  printf 'a report\n' >"$main/data/task-1/report.md"
  printf 'an order\n' >"$main/state/task-1.inbox/001.msg"
  printf 'kind=secondmate\nhome=%s\n' "$lead" >"$main/state/lead-a.meta"
  printf 'done [at=1]: text\n' >"$main/state/lead-a.status"
  printf '999999\n' >"$main/state/.lock"
  printf 'x\n' >"$main/state/one.pr-poll-registration"
  printf 'invented\n' >"$main/config/youtrack-token"
  printf 'invented\n' >"$main/projects/alpha/.env"
  git init -q "$store"
  printf 'a note\n' >"$store/note.md"
  printf 'path=%s\nscope=work\n' "$store" >"$lead/config/context-store"
  git init -q "$main/data/context/company"
  printf 'a second note\n' >"$main/data/context/company/note.md"
  printf 'path=%s\nscope=work\n' "$main/data/context/company" >"$main/config/context-store"
}

new_case() {
  CASE="$TMP_ROOT/$1"
  NEAR="$CASE/near"
  FAR="$CASE/far"
  mkdir -p "$CASE"
  cp -pR "$SEEDED" "$NEAR"
  sed "s#$SEEDED#$NEAR#g" "$SEEDED/firstmate/data/secondmates.md" >"$NEAR/firstmate/data/secondmates.md"
  sed "s#$SEEDED#$NEAR#g" "$SEEDED/firstmate/config/context-store" >"$NEAR/firstmate/config/context-store"
  sed "s#$SEEDED#$NEAR#g" "$SEEDED/leads/a/config/context-store" >"$NEAR/leads/a/config/context-store"
  printf 'kind=secondmate\nhome=%s\n' "$NEAR/leads/a" >"$NEAR/firstmate/state/lead-a.meta"
}

run_move() {
  local home=$1
  shift
  RC=0
  OUT=$(OFFLINE="$CASE/offline" PATH="$FAKEBIN:$PATH" FM_HOME="$home/firstmate" "$ROOT/bin/fm-home-move.sh" "$@" 2>&1) || RC=$?
}

expect_move() {
  local code=$1 text=$2
  shift 2
  run_move "$@"
  expect_code "$code" "$RC" "$*: $OUT"
  assert_contains "$OUT" "$text" "$*"
}

list_of() {
  (cd "$1" && find firstmate leads store -type f ! -path '*/.git/*' ! -path '*.replaced/*' ! -name '.home-*' ! -name .lock ! -name '*.pr-poll-registration' \
    ! -name youtrack-token ! -name .env -exec cksum {} + | sort -k3)
}

assert_lists() {
  assert_equals '' "$(diff <(printf '%s\n' "$1") <(printf '%s\n' "$2") | head -n 6)" "$3"
}

is_locked() { [ -e "$1/firstmate/state/.home-locked" ] && [ -e "$1/leads/a/state/.home-locked" ]; }
is_open() { [ ! -e "$1/firstmate/state/.home-locked" ] && [ ! -e "$1/leads/a/state/.home-locked" ]; }

test_a_move_and_a_return_lose_nothing() {
  local first near=$TMP_ROOT/round/near
  new_case round
  first=$(list_of "$NEAR")
  expect_move 0 'complete: the homes are open at' "$NEAR" move "far:$FAR/firstmate"
  assert_lists "$first" "$(list_of "$FAR")" "the lists after the move"
  OUT_OF_MOVE=$OUT
  is_locked "$NEAR" || fail "the old homes are not locked"
  is_open "$FAR" || fail "the new homes are not open"
  assert_absent "$FAR/firstmate/config/youtrack-token" "a credential moved"
  assert_absent "$FAR/firstmate/projects/alpha/.env" "a credential of a project moved"
  assert_absent "$FAR/firstmate/state/.lock" "a session lock moved"
  assert_absent "$FAR/firstmate/state/one.pr-poll-registration" "a registration of one disk moved"
  assert_contains "$OUT" "write it again: $FAR/firstmate/config/youtrack-token" "the name of the credential"
  expect_move 1 'is complete; move back from there' "$NEAR" move "far:$FAR/firstmate"
  expect_move 1 'this home is locked: moved' "$NEAR" sync "far:$FAR/firstmate"

  FM_HOME="$FAR/firstmate" "$ROOT/bin/fm-home-paths.sh" >/dev/null || fail "the start step of the new home"
  assert_contains "$(cat "$FAR/firstmate/data/secondmates.md")" "home: $FAR/leads/a;" "the registry of the new home"
  assert_contains "$OUT_OF_MOVE" 'correct the folders in config/context-store' "the owed correction"
  printf 'path=%s\nscope=work\n' "$FAR/store" >"$FAR/leads/a/config/context-store"
  printf 'path=%s\nscope=work\n' "$FAR/firstmate/data/context/company" >"$FAR/firstmate/config/context-store"
  printf 'a new note\n' >"$FAR/store/new.md"
  printf -- '- [ ] item-2 - a new item\n' >>"$FAR/leads/a/data/backlog.md"
  printf 'a second order\n' >"$FAR/firstmate/state/task-1.inbox/002.msg"
  mkdir "$FAR/firstmate/data/task-2"
  printf 'a second report\n' >"$FAR/firstmate/data/task-2/report.md"
  mv "$FAR/firstmate/state/task-1.inbox/001.msg" "$FAR/firstmate/state/task-1.inbox/handled/"
  printf 'a late change\n' >"$NEAR/firstmate/data/late.md"
  first=$(list_of "$FAR")
  expect_move 0 'complete: the homes are open at' "$FAR" move "far:$near/firstmate"
  assert_lists "$first" "$(list_of "$NEAR")" "the lists after the return"
  is_open "$NEAR" || fail "the first homes are not open again"
  is_locked "$FAR" || fail "the second homes are not locked"
  assert_present "$NEAR/store/new.md" "the new note of the context store"
  assert_grep item-2 "$NEAR/leads/a/data/backlog.md" "the new item"
  assert_present "$NEAR/firstmate/state/task-1.inbox/002.msg" "the new message"
  assert_absent "$NEAR/firstmate/state/task-1.inbox/001.msg" "a handled message came back"
  assert_equals invented "$(cat "$NEAR/firstmate/config/youtrack-token")" "the credential of the first machine"
  assert_equals 'a late change' "$(cat "$NEAR"/firstmate.replaced/*/data/late.md)" "a change in the locked home is kept"
  FM_HOME="$NEAR/firstmate" "$ROOT/bin/fm-home-paths.sh" >/dev/null || fail "the start step after the return"
  assert_contains "$(cat "$NEAR/firstmate/data/secondmates.md")" "home: $NEAR/leads/a;" "the registry after the return"
  pass "a move and a return lose no item, message, or task"
}

test_a_locked_home_starts_nothing() {
  local out
  new_case locked
  expect_move 0 'complete: copy' "$NEAR" copy "$FAR/firstmate"
  is_open "$NEAR" || fail "a copy locked the homes in use"
  is_locked "$FAR" || fail "the copy is not locked"
  out=$(FM_HOME="$FAR/firstmate" "$ROOT/bin/fm-lock.sh" 2>&1) && fail "a session started in a locked home"
  assert_contains "$out" 'this home is locked by bin/fm-home-move.sh (copy of' "the refusal of the session"
  out=$(FM_HOME="$FAR/firstmate" FM_SPAWN_NO_GUARD=1 "$ROOT/bin/fm-spawn.sh" task-1 projects/alpha --mode direct-PR --yolo off 2>&1) &&
    fail "a worker started in a locked home"
  assert_contains "$out" 'this home is locked by bin/fm-home-move.sh' "the refusal of the worker"
  expect_move 1 'this home is locked: copy of' "$FAR" move "$NEAR/firstmate"
  pass "a locked home starts no session and no worker"
}

test_sync_and_update_keep_the_right_parts() {
  new_case reserve
  expect_move 1 'there is no copy to update' "$NEAR" update "$FAR/firstmate"
  expect_move 0 'complete: sync' "$NEAR" sync "$FAR/firstmate"
  assert_lists "$(list_of "$NEAR")" "$(list_of "$FAR")" "the lists after a sync"
  printf 'new code\n' >"$NEAR/firstmate/skill.md"
  printf 'new record\n' >"$NEAR/firstmate/data/new.md"
  cp -R "$NEAR/leads/a/.git" "$NEAR/firstmate/.git"
  git -C "$NEAR/leads/a" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m other
  expect_move 1 'has a different version' "$NEAR" update "$FAR/firstmate"
  git -C "$NEAR/leads/a" reset -q --soft HEAD^
  expect_move 0 'complete: update' "$NEAR" update "$FAR/firstmate"
  assert_equals 'new code' "$(cat "$FAR/firstmate/skill.md")" "the code of the copy"
  assert_absent "$FAR/firstmate/data/new.md" "update changed a record"
  assert_present "$FAR/firstmate/data/backlog.md" "update removed a record"
  printf 'a note of others\n' >"$FAR/store/other.md"
  expect_move 0 'complete: sync' "$NEAR" sync "$FAR/firstmate"
  assert_equals 'a note of others' "$(cat "$FAR"/store.replaced/*/other.md)" "a sync lost a note of the other store"
  assert_lists "$(list_of "$NEAR")" "$(list_of "$FAR")" "the lists after the second sync"
  pass "sync makes a reserve, and update changes only the code"
}

test_a_move_is_refused_before_a_change() {
  local before live
  new_case refused
  before=$(list_of "$NEAR")
  printf 'kind=ship\n' >"$NEAR/leads/a/state/fix-1.meta"
  expect_move 1 'the worker fix-1 of' "$NEAR" move "$FAR/firstmate"
  rm "$NEAR/leads/a/state/fix-1.meta"
  mkdir "$NEAR/leads/a/state/.watch.lock"
  sleep 60 &
  live=$!
  printf '%s\n' "$live" >"$NEAR/leads/a/state/.watch.lock/pid"
  expect_move 1 'the monitoring of' "$NEAR" copy "$FAR/firstmate"
  kill "$live"
  rm -r "$NEAR/leads/a/state/.watch.lock"
  cp "$(command -v bash)" "$TMP_ROOT/claude"
  "$TMP_ROOT/claude" -c 'sleep 60; :' &
  live=$!
  printf '%s\n' "$live" >"$NEAR/firstmate/state/.lock"
  expect_move 1 'an agent session is open' "$NEAR" move "$FAR/firstmate"
  pkill -P "$live"
  kill "$live" 2>/dev/null
  printf '999999\n' >"$NEAR/firstmate/state/.lock"
  assert_absent "$FAR/firstmate" "a refused move wrote to the target"
  mkdir -p "$FAR/firstmate/state"
  printf 'own\n' >"$FAR/firstmate/state/own"
  expect_move 1 'is in use or belongs to other homes' "$NEAR" move "$FAR/firstmate"
  printf 'copy of another\n' >"$FAR/firstmate/state/.home-locked"
  printf 'other' >"$FAR/firstmate/state/.home-id"
  expect_move 1 'is in use or belongs to other homes' "$NEAR" sync "$FAR/firstmate"
  assert_equals own "$(cat "$FAR/firstmate/state/own")" "a file of other homes changed"
  is_open "$NEAR" || fail "a refused move left a lock"
  assert_lists "$before" "$(list_of "$NEAR")" "a refused move changed a home"
  expect_move 2 'not a clear absolute folder' "$NEAR" move "$FAR/../x"
  expect_move 2 'the target must be' "$NEAR" move relative
  expect_move 2 'the target is this home' "$NEAR" move "$NEAR/firstmate"
  expect_move 1 'no move is open' "$NEAR" cancel
  mkdir "$CASE/up"
  mv "$NEAR" "$CASE/up/near"
  mkdir "$CASE/deep"
  mv "$CASE/up/near/firstmate" "$CASE/deep/firstmate"
  rm -f "$CASE/deep/firstmate/state/.home-path"* "$CASE/deep/firstmate/config/context-store"
  sed "s#$NEAR#$CASE/up/near#g" "$CASE/deep/firstmate/data/secondmates.md" >"$CASE/registry"
  cp "$CASE/registry" "$CASE/deep/firstmate/data/secondmates.md"
  expect_move 1 'the target has no place for ../../up/near/leads/a' "$CASE/deep" sync /fm-home-move-absent
  mkdir "$CASE/deep/firstmate/inner"
  sed "s#$CASE/up/near/leads/a#$CASE/deep/firstmate/inner#g" "$CASE/registry" >"$CASE/deep/firstmate/data/secondmates.md"
  expect_move 1 'is inside' "$CASE/deep" sync "$FAR/firstmate"
  pass "a move with an open agent, a worker, or a target of others is refused before a change"
}

test_a_stopped_move_continues_or_ends() {
  new_case stopped
  mv "$FAKEBIN/ssh" "$FAKEBIN/ssh.real"
  printf '#!/usr/bin/env bash\ncase "$*" in *--server*) exit 255 ;; esac\nexec bash "%s" "$@"\n' "$FAKEBIN/ssh.real" >"$FAKEBIN/ssh"
  chmod +x "$FAKEBIN/ssh"
  expect_move 1 'stopped (rsync' "$NEAR" move "far:$FAR/firstmate"
  is_locked "$NEAR" || fail "the old homes are open after a stop"
  is_locked "$FAR" || fail "the new homes are open after a stop"
  expect_move 0 'open again' "$NEAR" cancel
  is_open "$NEAR" || fail "cancel left a lock"
  expect_move 1 'stopped (rsync' "$NEAR" move "far:$FAR/firstmate"
  mv "$FAKEBIN/ssh.real" "$FAKEBIN/ssh"
  : >"$CASE/offline"
  expect_move 1 'no answer from the target' "$NEAR" move "far:$FAR/firstmate"
  rm "$CASE/offline"
  expect_move 0 'complete: the homes are open' "$NEAR" move "far:$FAR/firstmate"
  assert_lists "$(list_of "$NEAR")" "$(list_of "$FAR")" "the lists after the second try"
  expect_move 1 'this home is locked: moved' "$NEAR" cancel
  pass "a stopped move leaves both sides locked, and it can continue or end"
}

seed
test_a_move_and_a_return_lose_nothing
test_a_locked_home_starts_nothing
test_sync_and_update_keep_the_right_parts
test_a_move_is_refused_before_a_change
test_a_stopped_move_continues_or_ends
