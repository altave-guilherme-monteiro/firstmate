#!/usr/bin/env bash
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/tests/lib.sh"

TMP_ROOT=$(cd "$(fm_test_tmproot fm-home-paths)" && pwd -P)
unset FM_HOME FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE

SEEDED="$TMP_ROOT/seeded"

seed_homes() {
  local main="$SEEDED/main"
  mkdir -p "$main/projects" "$main/data" "$main/state"
  fm_git_init_commit "$main/projects/alpha"
  fm_git_add_origin "$main/projects/alpha" "$TMP_ROOT/remotes/alpha.git"
  printf -- '- alpha [direct-PR] - alpha project (added 2026-06-22)\n' >"$main/data/projects.md"
  FM_HOME="$main" FM_SECONDMATE_CHARTER='work for alpha' FM_SECONDMATE_SCOPE='work for alpha' \
    "$ROOT/bin/fm-home-seed.sh" mate "$SEEDED/lead" alpha >/dev/null ||
    fail "fixture: the lead seed failed"
}

new_case() {
  CASE="$TMP_ROOT/$1"
  MAIN="$CASE/main"
  LEAD="$CASE/lead"
  cp -R "$SEEDED" "$CASE"
}

report() {
  FM_HOME="$LEAD" bash -c '. "$1/bin/fm-parent-channel-lib.sh"; fm_parent_channel_report "$2" "$2/state" "$3"' \
    report "$ROOT" "$LEAD" "$1" 2>&1
}

root_home() {
  FM_HOME="$LEAD" bash -c '. "$1/bin/fm-wake-lib.sh"; fm_firstmate_root_home "$2"' root "$ROOT" "$LEAD" 2>&1
}

files_of() {
  (cd "$1" && find . -type f -exec cksum {} + | sort)
}

record_absolute_parent() {
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$1" >"$LEAD/.fm-secondmate-parent"
}

test_the_seed_writes_a_relative_parent_record() {
  assert_equals 'parent_home=../main' "$(grep '^parent_home=' "$SEEDED/lead/.fm-secondmate-parent")" \
    "the parent record of a new lead"
  pass "the seed writes a relative parent record"
}

test_a_copied_lead_reports_to_the_copied_parent() {
  local out before
  new_case copied
  before=$(files_of "$SEEDED")
  out=$(report 'done: from the copy') || fail "the report of the copied lead failed: $out"
  assert_grep 'from the copy' "$MAIN/state/mate.status" "the report is not in the new status file"
  assert_equals "$before" "$(files_of "$SEEDED")" "an old home changed"
  assert_equals "$MAIN" "$(root_home)" "the root home of the copied lead"
  pass "a copied lead reports to the copied parent"
}

test_a_report_without_the_parent_home_fails_and_makes_no_folder() {
  new_case gone
  rm -rf "$MAIN"
  report 'done: nobody reads this' >/dev/null && fail "a report without a parent home succeeded"
  assert_absent "$MAIN" "the report made the parent folder"
  root_home >/dev/null && fail "a lead without a parent home gave a root home"
  pass "a report without the parent home fails and makes no folder"
}

test_an_absolute_record_still_operates() {
  local out
  new_case absolute
  record_absolute_parent "$MAIN"
  out=$(report 'done: absolute') || fail "the report with an absolute record failed: $out"
  assert_grep 'absolute' "$MAIN/state/mate.status" "the report is not in the status file"
  assert_equals "$MAIN" "$(root_home)" "the root home with an absolute record"
  record_absolute_parent "$CASE/no-home"
  report 'done: nobody reads this' >/dev/null && fail "a report to an absent absolute home succeeded"
  assert_absent "$CASE/no-home" "the report made the absent home"
  pass "an absolute record still operates"
}

test_a_lead_whose_code_reads_only_absolute_records_keeps_that_form() {
  cat >"$SEEDED/lead/bin/fm-secondmate-parent-lib.sh" <<'SH'
fm_secondmate_parent_record_parse() {
  grep -q "^parent_home=/" "$1"
}
SH
  FM_HOME="$SEEDED/main" FM_SECONDMATE_CHARTER='work for alpha' FM_SECONDMATE_SCOPE='work for alpha' \
    "$ROOT/bin/fm-home-seed.sh" mate "$SEEDED/lead" alpha >/dev/null ||
    fail "the second seed of the lead failed"
  assert_equals "parent_home=$SEEDED/main" "$(grep '^parent_home=' "$SEEDED/lead/.fm-secondmate-parent")" \
    "the parent record of a lead with an old reader"
  pass "a lead whose code reads only absolute records keeps that form"
}

step() {
  STEP_CODE=0
  STEP_OUT=$(env -u FM_STATE_OVERRIDE FM_HOME="$1" "$ROOT/bin/fm-home-paths.sh" 2>&1) || STEP_CODE=$?
}

expect_step() {
  step "$1"
  [ "$STEP_CODE" -eq "$2" ] || fail "$3: exit $STEP_CODE, $STEP_OUT"
}

write_records() {
  local main="$OLD/main" lead="$OLD/lead"
  git -C "$main/projects/alpha" worktree add -q -b fm/worker "$POOL/alpha-1"
  FM_HOME="$main" "$ROOT/bin/fm-brief.sh" worker alpha --mode direct-PR >/dev/null || fail "fixture: the brief failed"
  printf 'kind=ship\nproject=%s\nworktree=%s\n' "$main/projects/alpha" "$POOL/alpha-1" >"$main/state/worker.meta"
  printf 'kind=secondmate\nwindow=w1\nproject=%s\nworktree=%s\nhome=%s\n' "$lead" "$lead" "$lead" >"$main/state/mate.meta"
  FM_HOME="$main" bash -c '
    . "$1/bin/fm-wake-lib.sh"
    . "$1/bin/fm-pending-reply-lib.sh"
    . "$1/bin/fm-task-inbox-lib.sh"
    . "$1/bin/fm-secondmate-nudge-lib.sh"
    . "$1/bin/fm-config-inherit-lib.sh"
    fm_pending_reply_create "$2" "$2/state" mate "one question" >/dev/null &&
      fm_task_inbox_write "$2/state" worker "read $2/data/worker/brief.md" >/dev/null &&
      fm_secondmate_nudge_write "$2/state" mate "$3" abc AGENTS.md text 0 &&
      printf "files\n" >"$3/state/.fm-inherited-config-reread.one" &&
      fm_config_reread_mark_pending "$3/state/.fm-inherited-config-reread.one" "$3/state/.fm-inherited-config-reread.one.pending"
  ' records "$ROOT" "$main" "$lead" || fail "fixture: a record writer failed"
  printf 'id=worker\ndata=%s\nspawn_gen=1\ncleanup_incomplete=0\n' "$main/data" >"$main/state/worker.backlog-close"
  mkdir -p "$main/state/public-followup/registry" "$lead/state/parent-route/mate.inbox/handled" "$lead/data/.parent-route/mate" "$lead/config"
  printf 'work_home=mate\nwork_home_path=%s\n' "$lead" >"$main/state/public-followup/registry/loop"
  printf 'kind=secondmate\nhome=%s\n' "$lead" >"$lead/state/parent-route/mate.meta"
  printf '{"count":1,"env":{"FM_HOME":"%s"},"text":"line\\n%s/x"}\n' "$lead" "$lead" >"$lead/state/parent-route/mate.settings.json"
  printf 'read %s/AGENTS.md\n' "$lead" >"$lead/data/.parent-route/mate/brief.md"
  ln -s "$main/config/t3code-token" "$lead/config/t3code-token"
  git -C "$lead" remote set-url origin "$main"
  printf 'done [at=1]: history of %s\n' "$main" >"$main/state/worker.status"
  printf 'FM_MAIL_IMAP_HOST=imap.example.invalid\n' >"$main/.env"
  printf '{"tools":[{"name":"example","command":"example"}]}\n' >"$main/config/watched-tools.json"
  : >"$main/config/pr-health-monitor"
  : >"$main/config/pr-follow"
  local id
  for id in mail startup-growth tool-updates contributions pr-health pr-follow; do
    printf '#!/usr/bin/env bash\nexport FM_HOME=%s\nexport FM_STATE_OVERRIDE=%s/state\nexec %s/bin/old.sh check\n' "$main" "$main" "$main" >"$main/state/$id.check.sh"
    chmod 700 "$main/state/$id.check.sh"
    FM_HOME="$main" "$ROOT/bin/fm-check-register.sh" "$id" >/dev/null || fail "fixture: the check $id was not registered"
  done
}

seed_old_homes() {
  OLD="$TMP_ROOT/old"
  POOL="$TMP_ROOT/pool"
  cp -R "$SEEDED" "$OLD"
  sed "s#$SEEDED#$OLD#g" "$SEEDED/main/data/secondmates.md" >"$OLD/main/data/secondmates.md"
  sed "s#$SEEDED#$OLD#g" "$SEEDED/lead/data/charter.md" >"$OLD/lead/data/charter.md"
  mkdir -p "$OLD/main/config"
  write_records
  expect_step "$OLD/main" 0 "the first run of the Orchestrator home"
  expect_step "$OLD/lead" 0 "the first run of the lead home"
}

copy_old_homes() {
  CASE="$TMP_ROOT/$1"
  MAIN="$CASE/main"
  LEAD="$CASE/lead"
  mkdir "$CASE"
  cp -pR "$OLD/main" "$OLD/lead" "$CASE/"
}

files_with_old_path() {
  (cd "$CASE" && grep -rlF -- "$OLD/" main lead 2>/dev/null) |
    grep -vE '/\.git/|/(tests|docs|bin)/|state/worker\.status$' | sort -u
}

test_the_first_run_writes_only_the_path() {
  local before
  copy_old_homes first
  rm "$MAIN/state/.home-path"
  before=$(files_of "$MAIN")
  expect_step "$MAIN" 0 "the first run"
  assert_equals "$MAIN" "$(cat "$MAIN/state/.home-path")" "the recorded path"
  mv "$MAIN/state/.home-path" "$CASE/record"
  assert_equals "$before" "$(files_of "$MAIN")" "the first run changed a different file"
  assert_equals "$OLD/lead
$OLD/main" "$(cat "$OLD/lead/state/.home-path")" "the recorded paths of a lead"
  pass "the first run writes only the path of the home"
}

test_a_moved_home_uses_its_new_path_in_each_record() {
  local before
  copy_old_homes moved
  mv "$OLD" "$TMP_ROOT/away"
  expect_step "$MAIN" 0 "the step in the moved home"
  assert_equals '' "$(files_with_old_path)" "files with the old path"
  assert_contains "$(cat "$MAIN/data/secondmates.md")" "home: $LEAD;" "the registry"
  assert_equals 'parent_home=../main' "$(grep '^parent_home=' "$LEAD/.fm-secondmate-parent")" "the parent record"
  assert_grep "project=$MAIN/projects/alpha" "$MAIN/state/worker.meta" "the project of the worker"
  assert_grep "worktree=$POOL/alpha-1" "$MAIN/state/worker.meta" "the worker copy moved"
  assert_grep "history of $OLD/main" "$MAIN/state/worker.status" "the history changed"
  assert_equals "$MAIN/projects/alpha/.git" "$(git -C "$POOL/alpha-1" rev-parse --path-format=absolute --git-common-dir)" "the clone of the worker copy"
  assert_equals "$MAIN" "$(git -C "$LEAD" remote get-url origin)" "the origin of the lead home"
  assert_equals '../../main/config/t3code-token' "$(readlink "$LEAD/config/t3code-token")" "the link of the token"
  jq -e --arg lead "$LEAD" '.count == 1 and .env.FM_HOME == $lead and .text == "line\n" + $lead + "/x"' \
    "$LEAD/state/parent-route/mate.settings.json" >/dev/null || fail "the JSON record is not correct"
  assert_equals 6 "$(grep -lF 'BASH_SOURCE' "$MAIN"/state/*.check.sh | wc -l | tr -d ' ')" "the check files that find their home"
  assert_equals "$MAIN" "$(cat "$MAIN/state/.home-path")" "the recorded path"
  assert_equals "$LEAD
$MAIN" "$(cat "$LEAD/state/.home-path")" "the recorded paths of the lead"
  [ ! -s "$MAIN/state/.home-path-pairs" ] || fail "the pairs stay after a complete run"
  before=$(files_of "$CASE")
  expect_step "$MAIN" 0 "the second run"
  expect_step "$LEAD" 0 "the run in the lead home"
  assert_equals "$before" "$(files_of "$CASE")" "the second run changed a file"
  mv "$TMP_ROOT/away" "$OLD"
  git -C "$OLD/main/projects/alpha" worktree repair "$POOL/alpha-1" >/dev/null 2>&1
  pass "a moved home uses its new path in each record, and a second run changes nothing"
}

test_a_copy_does_not_take_the_worker_copy_of_an_old_home() {
  local before
  copy_old_homes copied-beside
  before=$(files_of "$OLD")
  expect_step "$MAIN" 1 "the step beside the old home"
  assert_contains "$STEP_OUT" "$POOL/alpha-1 uses the Git data of the old home $OLD/main" "the report"
  assert_equals "$before" "$(files_of "$OLD")" "the old home or its worker copy changed"
  assert_equals '' "$(files_with_old_path | grep -v 'state/.home-path')" "files with the old path"
  assert_equals '' "$(cat "$MAIN/state/.home-path-reported")" "the lead is reported"
  assert_equals "$OLD/main" "$(cat "$MAIN/state/.home-path")" "the path was recorded before all records are correct"
  sed '/^worktree=/d' "$MAIN/state/worker.meta" >"$CASE/meta" && cp "$CASE/meta" "$MAIN/state/worker.meta"
  expect_step "$MAIN" 0 "the run after the correction by hand"
  assert_equals "$MAIN" "$(cat "$MAIN/state/.home-path")" "the recorded path"
  pass "a copy does not take the worker copy of an old home that still exists"
}

seed_linked_homes() {
  LINKED="$TMP_ROOT/$1/old"
  LINKED_POOL="$TMP_ROOT/$1/pool"
  mkdir -p "$LINKED" "$LINKED_POOL"
  cp -R "$SEEDED/main" "$LINKED/main"
  sed "s#$SEEDED#$LINKED#g" "$SEEDED/main/data/secondmates.md" >"$LINKED/main/data/secondmates.md"
  fm_git_init_commit "$LINKED/main"
  git -C "$LINKED/main" remote add origin "$LINKED/main"
  git -C "$LINKED/main" worktree add -q --detach "$LINKED/lead"
  (cd "$SEEDED/lead" && tar cf - --exclude=./.git .) | (cd "$LINKED/lead" && tar xf -)
  sed "s#$SEEDED#$LINKED#g" "$SEEDED/lead/data/charter.md" >"$LINKED/lead/data/charter.md"
  git -C "$LINKED/main/projects/alpha" worktree add -q --detach "$LINKED/main/copies/inside"
  git -C "$LINKED/main/projects/alpha" worktree add -q --detach "$LINKED_POOL/task"
  git -C "$LINKED/main/projects/alpha" worktree add -q --detach "$LINKED_POOL/idle"
  printf 'kind=ship\nproject=%s\nworktree=%s\n' "$LINKED/main/projects/alpha" "$LINKED/main/copies/inside" >"$LINKED/main/state/inside.meta"
  printf 'kind=ship\nproject=%s\nworktree=%s\n' "$LINKED/main/projects/alpha" "$LINKED_POOL/task" >"$LINKED/main/state/task.meta"
  expect_step "$LINKED/main" 0 "the first run of the linked homes"
  CASE="$TMP_ROOT/$1/new"
  MAIN="$CASE/main"
  LEAD="$CASE/lead"
  mkdir "$CASE"
  cp -pR "$LINKED/main" "$LINKED/lead" "$CASE/"
}

git_home_of() { git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>&1; }

test_a_copy_beside_the_old_home_changes_no_git_link() {
  local before new_links
  seed_linked_homes linked-beside
  before=$(files_of "$TMP_ROOT/linked-beside/old"; files_of "$LINKED_POOL")
  new_links=$(cat "$LEAD/.git" "$MAIN/copies/inside/.git"; files_of "$MAIN/.git"; files_of "$MAIN/projects/alpha/.git")
  expect_step "$MAIN" 1 "the step beside the old linked homes"
  [ "$before" = "$(files_of "$TMP_ROOT/linked-beside/old"; files_of "$LINKED_POOL")" ] || fail "the old homes or the pool changed"
  [ "$new_links" = "$(cat "$LEAD/.git" "$MAIN/copies/inside/.git"; files_of "$MAIN/.git"; files_of "$MAIN/projects/alpha/.git")" ] ||
    fail "a git link of the copy changed"
  for copy in "$LEAD" "$MAIN/copies/inside" "$LINKED_POOL/task"; do
    assert_contains "$STEP_OUT" "$copy uses the Git data of the old home $LINKED/main" "the report of $copy"
  done
  assert_contains "$STEP_OUT" 'Move the old home away' "the instruction for the person"
  assert_equals mate "$(cat "$MAIN/state/.home-path-reported")" "the reported lead"
  assert_equals "$LINKED/main/.git" "$(git_home_of "$LINKED/lead")" "the old lead home"
  assert_equals "$LINKED/main/projects/alpha/.git" "$(git_home_of "$LINKED_POOL/idle")" "the idle copy"
  pass "a copy beside the old home changes no git link, and says what a person must do"
}

test_linked_copies_of_a_moved_home_get_their_new_links() {
  local idle
  seed_linked_homes linked-moved
  idle=$(files_of "$LINKED_POOL/idle")
  mv "$LINKED" "$TMP_ROOT/linked-moved/away"
  expect_step "$MAIN" 0 "the step in the moved linked homes"
  assert_equals "$MAIN/.git" "$(git_home_of "$LEAD")" "the lead home"
  assert_equals "$MAIN/projects/alpha/.git" "$(git_home_of "$MAIN/copies/inside")" "the copy in the home"
  assert_equals "$MAIN/projects/alpha/.git" "$(git_home_of "$LINKED_POOL/task")" "the copy in the pool"
  assert_equals "$LEAD/.git" "$(cat "$MAIN/.git/worktrees/lead/gitdir")" "the record of the lead home"
  assert_equals "$MAIN/copies/inside/.git" "$(cat "$MAIN/projects/alpha/.git/worktrees/inside/gitdir")" "the record of the copy in the home"
  assert_equals "$idle" "$(files_of "$LINKED_POOL/idle")" "a copy without a task record changed"
  assert_equals "$LINKED/main" "$(git -C "$MAIN" remote get-url origin)" "the origin that the lead shares with its parent"
  pass "the linked copies of a moved home get their new links, and no other copy changes"
}

test_an_old_place_that_cannot_be_examined_changes_no_link() {
  local before
  seed_linked_homes linked-closed
  before=$(cat "$LINKED_POOL/task/.git" "$LEAD/.git")
  chmod 000 "$LINKED"
  if [ -e "$LINKED/main" ]; then
    chmod 755 "$LINKED"
    printf 'note: this user can read each folder, so the closed folder was not tested\n'
    return 0
  fi
  step "$MAIN"
  chmod 755 "$LINKED"
  assert_equals 1 "$STEP_CODE" "the step with a closed old folder: $STEP_OUT"
  assert_equals "$before" "$(cat "$LINKED_POOL/task/.git" "$LEAD/.git")" "a link changed"
  pass "an old place that cannot be examined changes no link"
}

test_an_arm_that_hangs_does_not_stop_the_step() {
  local started=$SECONDS
  copy_old_homes hanging
  rm "$MAIN/state/worker.meta"
  mkdir "$MAIN/bin"
  printf '#!/usr/bin/env bash\nexec sleep 60\n' >"$MAIN/bin/fm-mail-check.sh"
  chmod +x "$MAIN/bin/fm-mail-check.sh"
  STEP_CODE=0
  STEP_OUT=$(FM_HOME_PATHS_ARM_SECONDS=1 FM_HOME="$MAIN" "$ROOT/bin/fm-home-paths.sh" 2>&1) || STEP_CODE=$?
  assert_equals 1 "$STEP_CODE" "the step with an arm that hangs: $STEP_OUT"
  assert_contains "$STEP_OUT" "$MAIN/state/mail.check.sh" "the report"
  [ $((SECONDS - started)) -lt 40 ] || fail "the arm had no time limit"
  pass "an arm that hangs does not stop the step"
}

test_a_lead_that_is_not_clear_stays_unchanged() {
  local line before
  line=$(grep '^- mate ' "$OLD/main/data/secondmates.md")
  copy_old_homes absent
  rm "$MAIN/state/worker.meta"
  mv "$LEAD" "$CASE/elsewhere"
  before=$(files_of "$CASE/elsewhere")
  expect_step "$MAIN" 1 "the step without the lead"
  assert_contains "$STEP_OUT" 'lead mate' "the report"
  assert_equals mate "$(cat "$MAIN/state/.home-path-reported")" "the reported lead"
  assert_equals "$line" "$(grep '^- mate ' "$MAIN/data/secondmates.md")" "the registry line changed"
  assert_grep "home=$OLD/lead" "$MAIN/state/mate.meta" "the record of the lead changed"
  assert_equals "$before" "$(files_of "$CASE/elsewhere")" "the lead home changed"
  mv "$CASE/elsewhere" "$LEAD"
  printf 'other\n' >"$LEAD/.fm-secondmate-home"
  expect_step "$MAIN" 1 "the step with a different lead"
  assert_equals "$line" "$(grep '^- mate ' "$MAIN/data/secondmates.md")" "the registry line of a different lead changed"
  printf 'mate\n' >"$LEAD/.fm-secondmate-home"
  expect_step "$MAIN" 0 "the step after the lead came back"
  assert_contains "$(cat "$MAIN/data/secondmates.md")" "home: $LEAD;" "the registry"
  [ ! -s "$MAIN/state/.home-path-reported" ] || fail "the lead is still reported"
  pass "a lead that is absent or different is reported and stays unchanged"
}

test_a_record_that_the_step_cannot_correct_is_reported() {
  copy_old_homes reports
  rm "$MAIN/state/worker.meta"
  printf '#!/usr/bin/env bash\ncat %s/state/x\n' "$OLD/main" >"$MAIN/state/mine.check.sh"
  chmod 700 "$MAIN/state/mine.check.sh"
  FM_HOME="$MAIN" "$ROOT/bin/fm-check-register.sh" mine >/dev/null || fail "the check was not registered"
  printf 'schema=fm-task-inbox.v1\nsig=abc\n--\nread %s/x\n' "$OLD/main" >"$MAIN/state/worker.inbox/009.msg"
  printf 'bad \377 %s/x\n' "$OLD/main" >"$MAIN/state/other.meta"
  cp "$MAIN/state/mine.check.sh" "$MAIN/state/worker.inbox/009.msg" "$MAIN/state/other.meta" "$CASE/"
  expect_step "$MAIN" 1 "the step with records that are not clear"
  for name in mine.check.sh worker.inbox/009.msg other.meta; do
    assert_contains "$STEP_OUT" "$MAIN/state/$name" "the report of $name"
    cmp -s "$MAIN/state/$name" "$CASE/${name##*/}" || fail "$name changed"
  done
  assert_equals "$OLD/main" "$(cat "$MAIN/state/.home-path")" "the path was recorded with open reports"
  pass "a check file of an agent, a signed message, and an unclear text are reported and stay unchanged"
}

test_an_interrupted_run_is_completed() {
  copy_old_homes interrupted
  rm "$MAIN/state/worker.meta"
  chmod 500 "$MAIN/data"
  expect_step "$MAIN" 1 "the interrupted run"
  chmod 700 "$MAIN/data"
  assert_contains "$(cat "$MAIN/data/secondmates.md")" "home: $OLD/lead;" "the registry changed in the interrupted run"
  assert_equals "$OLD/main	$MAIN
$OLD/lead	$LEAD" "$(cat "$MAIN/state/.home-path-pairs")" "the pairs of the interrupted run"
  sed "s#$OLD/lead#$LEAD#g" "$MAIN/data/secondmates.md" >"$CASE/registry" && cp "$CASE/registry" "$MAIN/data/secondmates.md"
  expect_step "$MAIN" 0 "the completed run"
  assert_equals '' "$(files_with_old_path)" "files with the old path"
  assert_contains "$(cat "$MAIN/data/secondmates.md")" "home: $LEAD;" "the registry"
  pass "an interrupted run is completed with the same pairs"
}

test_a_path_that_is_not_clear_stops_the_run() {
  local before old
  copy_old_homes refused
  while IFS= read -r old; do
    printf '%s\n' "$old" >"$MAIN/state/.home-path"
    before=$(files_of "$CASE")
    expect_step "$MAIN" 1 "the run with the old path $old"
    assert_contains "$STEP_OUT" 'refused' "the text for $old"
    assert_equals "$before" "$(files_of "$CASE")" "a refused run changed a file, old path $old"
  done <<EOF
$CASE
$MAIN/main
relative/home
$OLD/a b
$OLD/../old/main
EOF
  printf '%s\n' "$OLD/main" >"$MAIN/state/.home-path"
  ln -s "$MAIN" "$CASE/link"
  before=$(files_of "$CASE")
  expect_step "$CASE/link" 1 "the run through a link"
  printf -- '- mate - a line that is not complete\n' >>"$MAIN/data/secondmates.md"
  before=$(files_of "$CASE")
  expect_step "$MAIN" 1 "the run with a damaged registry"
  assert_equals "$before" "$(files_of "$CASE")" "a refused run changed a file"
  rm "$MAIN/data/secondmates.md"
  mv "$MAIN/data" "$CASE/shared-data"
  ln -s "$CASE/shared-data" "$MAIN/data"
  expect_step "$MAIN" 1 "the run with a linked data folder"
  assert_contains "$STEP_OUT" 'symbolic link' "the text for a linked folder"
  pass "a path that is not clear stops the run before a record changes"
}

test_only_complete_paths_change() {
  local home="$TMP_ROOT/words/srv/home" text
  mkdir -p "$home/state" "$home/data/a"
  printf '/srv/home\n' >"$home/state/.home-path"
  text='/srv/home2 /srv/home-b /srv/home.d /mnt/srv/home/c'
  printf '%s\nstop /srv/home. x=/srv/home/a "/srv/home"\n' "$text" >"$home/data/a/brief.md"
  expect_step "$home" 0 "the run"
  assert_equals "$text
stop $home. x=$home/a \"$home\"" "$(cat "$home/data/a/brief.md")" "the text"
  pass "only a complete path changes"
}

test_no_lead_starts_before_its_paths_are_correct() {
  local out
  copy_old_homes start
  out=$(lead_status "$MAIN" mate)
  assert_contains "$out" 'skipped' "a lead before the step"
  rm "$MAIN/state/worker.meta"
  mv "$LEAD" "$CASE/elsewhere"
  expect_step "$MAIN" 1 "the step without the lead"
  assert_contains "$(lead_status "$MAIN" mate)" 'skipped' "a reported lead"
  mv "$CASE/elsewhere" "$LEAD"
  expect_step "$MAIN" 0 "the step with the lead"
  assert_not_contains "$(lead_status "$MAIN" mate)" 'home path' "a corrected lead"
  pass "no lead starts before its paths are correct"
}

test_a_remote_lead_corrects_its_paths_before_it_starts() {
  local action before
  copy_old_homes remote
  mkdir "$LEAD/data/note"
  printf 'read %s/AGENTS.md\n' "$OLD/lead" >"$LEAD/data/note/brief.md"
  printf 'relative\n' >"$LEAD/state/.home-path"
  before=$(files_of "$CASE")
  for action in launch relaunch; do
    control_lead "$action"
    assert_contains "$CONTROL_OUT" 'the paths of the home are not correct' "$action with a damaged record"
  done
  assert_equals "$before" "$(files_of "$CASE")" "a refused start changed a file"
  for action in launch relaunch; do
    printf 'read %s/AGENTS.md\n' "$OLD/lead" >"$LEAD/data/note/brief.md"
    printf '%s\n%s\n' "$OLD/lead" "$OLD/main" >"$LEAD/state/.home-path"
    control_lead "$action"
    assert_not_contains "$CONTROL_OUT" 'the paths of the home are not correct' "$action with a clear record"
    assert_grep "read $LEAD/AGENTS.md" "$LEAD/data/note/brief.md" "$action kept the old path"
  done
  pass "a remote lead corrects its paths before it starts"
}

control_lead() {
  local -a arguments=("$1" mate none - -)
  [ "$1" = relaunch ] || arguments+=(rex)
  CONTROL_OUT=$(env -u FM_STATE_OVERRIDE FM_HOME="$LEAD" FM_ROOT_OVERRIDE="$ROOT" \
    "$ROOT/bin/fm-remote-secondmate-control.sh" "${arguments[@]}" 2>&1) || true
}

lead_status() {
  FM_HOME="$1" FM_STATE_OVERRIDE="$1/state" bash -c '
    . "$1/bin/fm-backend.sh"
    . "$1/bin/fm-wake-lib.sh"
    . "$1/bin/fm-secondmate-liveness-lib.sh"
    STATE=$2/state
    fm_secondmate_liveness_probe "$2/state/$3.meta" "$3" poll
    printf "%s %s\n" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_REASON"' probe "$ROOT" "$1" "$2" 2>&1
}

seed_homes
test_the_seed_writes_a_relative_parent_record
test_a_copied_lead_reports_to_the_copied_parent
test_a_report_without_the_parent_home_fails_and_makes_no_folder
test_an_absolute_record_still_operates
seed_old_homes
test_the_first_run_writes_only_the_path
test_a_moved_home_uses_its_new_path_in_each_record
test_a_copy_does_not_take_the_worker_copy_of_an_old_home
test_a_copy_beside_the_old_home_changes_no_git_link
test_linked_copies_of_a_moved_home_get_their_new_links
test_an_old_place_that_cannot_be_examined_changes_no_link
test_an_arm_that_hangs_does_not_stop_the_step
test_a_lead_that_is_not_clear_stays_unchanged
test_a_record_that_the_step_cannot_correct_is_reported
test_an_interrupted_run_is_completed
test_a_path_that_is_not_clear_stops_the_run
test_only_complete_paths_change
test_no_lead_starts_before_its_paths_are_correct
test_a_remote_lead_corrects_its_paths_before_it_starts
test_a_lead_whose_code_reads_only_absolute_records_keeps_that_form
