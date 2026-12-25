#!/usr/bin/env bash
# One complete start of a copied Orchestrator home. An Orchestrator, a lead, and
# a worker start with the real scripts in a private tmux server. Then the server
# stops, the homes are copied below a different path, and the old homes move
# away. The copy must start, an order to the lead and to the worker must get its
# answer in the copy, and the old homes must keep each byte.
#
# A stand-in replaces only the model: it runs the session start, reads its inbox
# when the doorbell line arrives, and answers with the commands of its
# instructions. docs/architecture/home-paths.md, row H4, owns the requirement.

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
set -u

for tool in tmux treehouse jq node; do
  command -v "$tool" >/dev/null 2>&1 || { pass "skipped: $tool is not installed"; exit 0; }
done

TMP_ROOT=$(cd "$(fm_test_tmproot fm-home-copy)" && pwd -P)
SOCKETS=$(mktemp -d /tmp/hc-tmux.XXXXXX) || fail "no short folder for the terminal sockets"
SOCKET="$SOCKETS/tmux-$(id -u)/default"
AGENTS="$TMP_ROOT/agents"
FAKEBIN="$TMP_ROOT/fakebin"
OLD="$TMP_ROOT/old"
NEW="$TMP_ROOT/new"
AWAY="$TMP_ROOT/away"
WAIT_SECONDS=60
LEAD="hc$$-lead"
WORKER="hc$$-worker"

lab() {
  local home=$1
  shift
  (cd "$home" && env -i "HOME=$TMP_ROOT/user" "USER=$(id -un)" "PATH=$FAKEBIN:$PATH" SHELL=/bin/bash TERM=xterm-256color \
    LANG=C LC_ALL=C "TMUX_TMPDIR=$SOCKETS" "TREEHOUSE_ROOT=$TMP_ROOT/pool" FM_BACKEND=tmux "AGENTS=$AGENTS" "FM_HOME=$home" "$@")
}

stop_terminals() {
  [ ! -S "$SOCKET" ] || env -u TMUX tmux -S "$SOCKET" kill-server 2>/dev/null
}

cleanup() {
  stop_terminals
  rm -rf "$SOCKETS" "/tmp/fm-$LEAD"* "/tmp/fm-$WORKER"*
  fm_test_cleanup
}
trap cleanup EXIT

write_agent() {
  mkdir -p "$FAKEBIN" "$AGENTS" "$TMP_ROOT/user"
  printf '#!/bin/bash\n' >"$FAKEBIN/claude"
  cat >>"$FAKEBIN/claude" <<'SH'
[ "${1:-}" != --version ] || { echo '2.1.357 (Claude Code)'; exit 0; }
name=${FM_TASK_ID:-$(basename "$FM_TASK_INBOX" .inbox)}
[ -n "$name" ] || name=main
instructions=${!#}
record=$(sed -n "s/.*read '\([^']*\)'.*/\1/p" <<<"$instructions" | head -n 1)
[ -z "$record" ] || instructions=$(<"$record")
printf '%s\n' "$instructions" >"$AGENTS/$name.instructions"
[ ! -x bin/fm-session-start.sh ] || FM_HOME=$PWD bin/fm-session-start.sh >"$AGENTS/$name.start" 2>&1
printf '%s\n' "$PWD" >"$AGENTS/$name.ready"
while IFS= read -r line; do
  for message in "${FM_TASK_INBOX:-/nonexistent}"/*.msg; do
    [ -f "$message" ] || continue
    corr=$(grep -oE 'corr=[0-9a-f]+' "$message" | head -n 1)
    if [ -n "$corr" ]; then
      FM_HOME=$PWD bin/fm-secondmate-report.sh done "${corr#corr=}" "answer of $name in $PWD" >>"$AGENTS/$name.log" 2>&1
    else
      status=$(grep -oE "/[^ '\"\`]*/state/$name\.status" <<<"$instructions" | head -n 1)
      printf 'done [at=%s]: answer of %s in %s\n' "$(date +%s)" "$name" "$PWD" >>"$status"
    fi
    mv "$message" "$FM_TASK_INBOX/handled/"
  done
done
SH
  chmod +x "$FAKEBIN/claude"
}

wait_for() {
  local text=$1 end=$((SECONDS + WAIT_SECONDS))
  shift
  until "$@" 2>/dev/null; do
    [ "$SECONDS" -lt "$end" ] || fail "$text: $(tail -n 5 "$AGENTS"/*.start "$AGENTS"/*.log 2>/dev/null)"
    sleep 0.3
  done
}

start_main() {
  rm -f "$AGENTS"/*.ready
  mkdir -p -m 700 "$SOCKETS/tmux-$(id -u)"
  lab "$1" tmux -f /dev/null new-session -d -s firstmate -n main -x 200 -y 50 -c "$1" claude || fail "the terminal server did not start"
  wait_for "the Orchestrator did not start" test -s "$AGENTS/main.ready"
}

make_old_homes() {
  local main="$OLD/main"
  mkdir -p "$OLD"
  git clone -q "$ROOT" "$main" || fail "fixture: the clone of the code"
  cp -R "$ROOT/bin/." "$main/bin/"
  mkdir -p "$main/data" "$main/state" "$main/config" "$main/projects"
  printf 'claude\n' >"$main/config/crew-harness"
  printf 'claude\n' >"$main/config/secondmate-harness"
  printf 'manual\n' >"$main/config/backlog-backend"
  printf 'tmux\n' >"$main/config/backend"
  fm_git_init_commit "$main/projects/alpha"
  fm_git_add_origin "$main/projects/alpha" "$TMP_ROOT/remotes/alpha.git"
  printf -- '- alpha [direct-PR] - alpha project (added 2026-06-22)\n' >"$main/data/projects.md"
  lab "$main" env FM_SECONDMATE_CHARTER='work for alpha' FM_SECONDMATE_SCOPE='work for alpha' \
    bin/fm-home-seed.sh "$LEAD" "$OLD/lead" alpha >"$AGENTS/seed.log" 2>&1 || fail "fixture: the lead seed: $(cat "$AGENTS/seed.log")"
  start_main "$main"
  lab "$main" bin/fm-spawn.sh "$LEAD" --secondmate >"$AGENTS/spawn.log" 2>&1 || fail "fixture: the lead start: $(cat "$AGENTS/spawn.log")"
  lab "$main" bin/fm-brief.sh "$WORKER" alpha --mode direct-PR >"$AGENTS/brief.log" 2>&1 || fail "fixture: the brief: $(cat "$AGENTS/brief.log")"
  sed -i.bak -e 's/{TASK}/Answer each order./' -e 's/{FIRSTMATE_SPEC}/Change no file./' "$main/data/$WORKER/brief.md"
  rm "$main/data/$WORKER/brief.md.bak"
  lab "$main" bin/fm-spawn.sh "$WORKER" "$main/projects/alpha" --mode direct-PR --yolo off --harness claude >"$AGENTS/spawn.log" 2>&1 ||
    fail "fixture: the worker start: $(cat "$AGENTS/spawn.log")"
  wait_for "the lead did not start" test -s "$AGENTS/$LEAD.ready"
  wait_for "the worker did not start" test -s "$AGENTS/$WORKER.ready"
}

files_of() {
  (cd "$1" && find . -type f -exec cksum {} + | sort && find . -type l -print -exec readlink {} \; | sort)
}

ask() {
  lab "$1" bin/fm-send.sh "$2" "one question" >"$AGENTS/send.log" 2>&1 || fail "the order to $2: $(cat "$AGENTS/send.log")"
  wait_for "$2 gave no answer in $1" grep -q "answer of $2 in " "$1/state/$2.status"
}

files_with_the_old_path() {
  (cd "$NEW" && grep -rlF --exclude-dir=.git -- "$OLD/" main lead) |
    grep -vE '^(main|lead)/state/(operational-inbox/|\.wake-queue$)' | sort
}

test_a_copied_home_starts_and_gets_each_answer() {
  local before
  write_agent
  make_old_homes
  ask "$OLD/main" "$LEAD"
  ask "$OLD/main" "$WORKER"
  stop_terminals
  mkdir "$NEW"
  cp -pR "$OLD/main" "$OLD/lead" "$NEW/"
  mv "$OLD" "$AWAY"
  before=$(files_of "$AWAY")
  : >"$NEW/main/state/$LEAD.status"
  : >"$NEW/main/state/$WORKER.status"
  start_main "$NEW/main"
  wait_for "the lead did not start in the copy" test -s "$AGENTS/$LEAD.ready"
  assert_equals "$NEW/lead" "$(cat "$AGENTS/$LEAD.ready")" "the folder of the lead"
  ask "$NEW/main" "$LEAD"
  assert_grep "answer of $LEAD in $NEW/lead" "$NEW/main/state/$LEAD.status" "the answer of the lead"
  lab "$NEW/main" tmux new-window -d -t firstmate: -n "fm-$WORKER" -c "$(sed -n 's/^worktree=//p' "$NEW/main/state/$WORKER.meta")"
  lab "$NEW/main" bin/fm-control.sh "$WORKER" relaunch --note 'the home moved' >"$AGENTS/relaunch.log" 2>&1 ||
    fail "the worker did not start in the copy: $(cat "$AGENTS/relaunch.log")"
  wait_for "the worker did not start in the copy" test -s "$AGENTS/$WORKER.ready"
  ask "$NEW/main" "$WORKER"
  assert_equals '' "$(files_with_the_old_path)" "files of the copy with the old path"
  assert_absent "$OLD" "a record wrote below the old path"
  assert_equals "$before" "$(files_of "$AWAY")" "an old home changed"
  pass "a copied home starts, and the lead and the worker answer in the copy"
}

test_a_copied_home_starts_and_gets_each_answer
