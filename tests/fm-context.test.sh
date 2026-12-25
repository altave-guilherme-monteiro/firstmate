#!/usr/bin/env bash
# shellcheck source=tests/lib.sh
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_git_identity

TMP_ROOT=$(fm_test_tmproot fm-context-tests)
CONTEXT="$ROOT/bin/fm-context.sh"
NOTE=work/items/shared-package

new_world() {
  local world_name=$1 scope=${2:-work}
  WORLD="$TMP_ROOT/$world_name"
  STORE="$WORLD/store"
  HOME_DIR="$WORLD/home"
  mkdir -p "$STORE" "$HOME_DIR/config"
  git -C "$STORE" init -q -b main
  git -C "$STORE" commit -q --allow-empty -m init
  configure "path=$STORE" "scope=$scope"
}

configure() {
  printf '%s\n' "$@" > "$HOME_DIR/config/context-store"
}

context() {
  FM_HOME="$HOME_DIR" bash "$CONTEXT" "$@"
}

commit_count() {
  git -C "$STORE" rev-list --count HEAD
}

refuses() {
  local expected_message=$1 label=$2 before out rc
  shift 2
  before=$(commit_count)
  out=$(context "$@" 2>&1)
  rc=$?
  expect_code 1 "$rc" "$label"
  assert_contains "$out" "$expected_message" "$label"
  [ "$(commit_count)" = "$before" ] || fail "$label: the refusal made a commit"
  [ -z "$(git -C "$STORE" status --porcelain)" ] || fail "$label: the refusal changed the store"
}

test_store_path_must_be_known() {
  local out rc plain
  new_world unknown
  rm "$HOME_DIR/config/context-store"
  out=$(context list 2>&1)
  rc=$?
  expect_code 1 "$rc" "no config file"
  assert_contains "$out" "config/context-store" "no config file names the file"

  configure "scope=work"
  refuses "no path=" "no path line" list

  configure "path=$WORLD/absent" "scope=work"
  refuses "not a directory" "absent store" list

  configure "path=store" "scope=work"
  refuses "must be absolute" "relative store path" list

  plain="$WORLD/plain"
  mkdir -p "$plain"
  configure "path=$plain" "scope=work"
  refuses "not the top of a Git repository" "store without Git" list

  mkdir -p "$STORE/nested"
  configure "path=$STORE/nested" "scope=work"
  refuses "not the top of a Git repository" "store inside another repository" list

  configure "path=$STORE" "colour=blue"
  refuses "unknown line" "unknown config line" list
  pass "a missing or unknown store path stops with a clear error"
}

test_set_and_get() {
  local out
  new_world roundtrip
  context set "$NOTE" title='The build installs: the package' state=next card= source=https://example.com/1 \
    || fail "set of a new note failed"
  [ "$(commit_count)" = 2 ] || fail "one write must make one commit"
  [ "$(context get "$NOTE" title)" = 'The build installs: the package' ] || fail "get must return the field value"
  out=$(context get "$NOTE" card) || fail "get of an empty field failed"
  [ -z "$out" ] || fail "an empty field must print an empty value"

  printf 'Depends on [[other]].\nstate: not-a-field\n' >> "$STORE/$NOTE.md"
  context set "$NOTE" state=doing 'proof=a\tb & "c"' source=https://example.com/2 || fail "second set failed"
  [ "$(commit_count)" = 3 ] || fail "the second write must make one commit"
  out=$(context get "$NOTE") || fail "get of the full note failed"
  [ "$out" = "---
title: The build installs: the package
state: doing
card:
source: https://example.com/2
proof: a\\tb & \"c\"
---
Depends on [[other]].
state: not-a-field" ] || fail "set must replace values and keep the rest"$'\n'"$out"

  context set "$NOTE" state=doing source=https://example.com/2 || fail "a repeated write failed"
  [ "$(commit_count)" = 4 ] || fail "a repeated write must also make one commit"
  [ -z "$(git -C "$STORE" status --porcelain)" ] || fail "the store must be clean after a write"

  refuses "no field" "absent field" get "$NOTE" absent
  refuses "no note" "absent note" get work/items/absent
  pass "set writes one commit for each write, and get returns one field or the note"
}

test_refuses_incorrect_state_and_missing_source() {
  local state
  new_world values
  context set "$NOTE" state=next source=seed || fail "seed write failed"
  refuses "state must be one of" "unknown state" set "$NOTE" state=blocked source=seed
  refuses "state must be one of" "empty state" set "$NOTE" state= source=seed
  refuses "state must be one of" "later bad state" set "$NOTE" state=done state=later source=seed
  refuses "needs source=" "no source" set "$NOTE" state=done
  refuses "needs source=" "empty source" set "$NOTE" state=done source=
  refuses "needs source=" "blank source" set "$NOTE" state=done 'source=  '
  refuses "needs source=" "source replaced by blank" set "$NOTE" source=seed source=
  refuses "single line" "value with a new line" set "$NOTE" $'title=a\nstate: later' source=seed
  refuses "invalid field" "bad field name" set "$NOTE" 'bad name=x' source=seed
  refuses "invalid field" "argument without =" set "$NOTE" title source=seed
  for state in next doing waiting proof 'done' dropped; do
    context set "$NOTE" "state=$state" source=seed || fail "state $state must be accepted"
  done

  printf 'plain text\n' > "$STORE/work/items/plain.md"
  git -C "$STORE" add -A
  git -C "$STORE" commit -q -m plain
  refuses "no front matter" "note without front matter" set work/items/plain state=done source=seed
  pass "set refuses an incorrect state and a write without a source"
}

test_refuses_another_tenant() {
  new_world tenant work
  refuses "outside the scope" "personal key from work" set personal/items/x source=seed
  refuses "outside the scope" "kpi key from work" set kpi/2026-01-01 source=seed
  context set work/items/x source=seed || fail "own tenant must be accepted"

  configure "path=$STORE" "scope=kpi"
  context set kpi/2026-01-01 source=seed || fail "the kpi scope must write kpi/"
  refuses "outside the scope" "work key from kpi" set work/items/x source=seed

  configure "path=$STORE"
  refuses "scope=" "no scope" set work/items/x source=seed
  configure "path=$STORE" "scope=other"
  refuses "scope=" "unknown scope" set work/items/x source=seed
  pass "set refuses a key outside the tenant of the caller"
}

test_refuses_keys_that_leave_the_store() {
  local outside key
  new_world escape
  outside="$WORLD/outside"
  mkdir -p "$outside" "$STORE/work/items"
  printf -- '---\nsource: secret\n---\n' > "$outside/note.md"
  for key in ../outside/note work/../../outside/note work/items/../../../outside/note \
    "$outside/note" /work/items/x work//x work/.git/x work work/x/ work/x.md; do
    refuses "invalid key" "set $key" set "$key" source=seed
    refuses "invalid key" "get $key" get "$key"
  done

  ln -s "$outside" "$STORE/work/linked"
  ln -s "$outside/note.md" "$STORE/work/items/linked.md"
  git -C "$STORE" add -A
  git -C "$STORE" commit -q -m links
  for key in work/linked/note work/items/linked; do
    refuses "symbolic link" "set $key" set "$key" source=seed
    refuses "symbolic link" "get $key" get "$key"
  done
  refuses "symbolic link" "list through a link" list work/linked
  [ "$(cat "$outside/note.md")" = $'---\nsource: secret\n---' ] || fail "a note outside the store changed"
  pass "no key leaves the store"
}

test_failed_commit_leaves_the_store_unchanged() {
  new_world rollback
  context set "$NOTE" state=next source=seed || fail "seed write failed"
  printf '%s\n' '#!/bin/sh' 'exit 1' > "$STORE/.git/hooks/pre-commit"
  chmod +x "$STORE/.git/hooks/pre-commit"
  refuses "commit failed" "rejected change" set "$NOTE" state=done source=seed
  refuses "commit failed" "rejected new note" set work/items/new source=seed
  [ ! -e "$STORE/work/items/new.md" ] || fail "a rejected new note must not stay"
  pass "a write without a commit changes nothing"
}

test_records_the_agent_of_each_change_and_read() {
  new_world agent
  FM_TASK_INBOX=/any/state/sample-worker.inbox context set "$NOTE" source=test >/dev/null || fail "set must pass"
  FM_TASK_INBOX=/any/state/sample-worker.inbox context get "$NOTE" >/dev/null || fail "get must pass"
  env -u FM_TASK_INBOX FM_HOME="$HOME_DIR" bash "$CONTEXT" get "$NOTE" >/dev/null || fail "get without an agent must pass"
  [ "$(git -C "$STORE" log -1 --format=%an)" = sample-worker ] || fail "the author must be the agent"
  [ "$(cut -f 2,3 "$STORE/.git/reads.log")" = "sample-worker	$NOTE
main-home	$NOTE" ] || fail "reads.log must name the agent and the key of each read"
  [ -z "$(git -C "$STORE" status --porcelain)" ] || fail "a read must not change the store"
  pass "each change and read has its agent"
}

test_list() {
  local out
  new_world listing
  [ -z "$(context list)" ] || fail "an empty store lists nothing"
  context set work/items/b source=seed || fail "seed b"
  context set work/items/a source=seed || fail "seed a"
  context set work/projects/c source=seed || fail "seed c"
  out=$(context list) || fail "list failed"
  [ "$out" = $'work/items/a\nwork/items/b\nwork/projects/c' ] || fail "list must print all keys in order: $out"
  out=$(context list work/items) || fail "list of a folder failed"
  [ "$out" = $'work/items/a\nwork/items/b' ] || fail "list must print the folder keys: $out"
  [ -z "$(context list personal)" ] || fail "an absent folder lists nothing"
  refuses "invalid key" "list outside the store" list ..
  pass "list prints the keys"
}

test_check_reports_each_defect() {
  local out rc
  new_world checking
  context set "$NOTE" state=next source=seed || fail "seed write failed"
  mkdir -p "$STORE/.obsidian"
  printf 'not a note\n' > "$STORE/.obsidian/hidden.md"
  out=$(context check) || fail "a correct store must pass: $out"
  [ -z "$out" ] || fail "a correct store prints nothing: $out"

  mkdir -p "$STORE/personal/items" "$STORE/other"
  printf 'text\n' > "$STORE/work/items/bare.md"
  printf -- '---\nsource: seed\n' > "$STORE/work/items/open.md"
  printf -- '---\nstate: later\nsource:\n---\n' > "$STORE/work/items/wrong.md"
  printf -- '---\ntitle: a\ntitle: b\n  - list\nsource: seed\n---\n' > "$STORE/personal/items/twice.md"
  printf -- '---\nsource: seed\n---\n' > "$STORE/other/stray.md"
  ln -s bare.md "$STORE/work/items/linked.md"
  out=$(context check)
  rc=$?
  expect_code 1 "$rc" "defects must fail the check"
  [ "$out" = "other/stray: invalid key or folder
personal/items/twice: duplicate field title
personal/items/twice: bad front matter line 4
work/items/bare: no front matter
work/items/linked: symbolic link
work/items/open: front matter not closed
work/items/wrong: missing source
work/items/wrong: incorrect state: later" ] || fail "check must report each defect with its key"$'\n'"$out"
  pass "check examines all notes and reports each defect with its key"
}

test_parallel_writes_lose_no_data() {
  local n pids pid before
  new_world parallel
  context set "$NOTE" source=seed || fail "seed write failed"
  before=$(commit_count)
  pids=()
  for n in 1 2 3 4 5 6 7 8; do
    context set "$NOTE" "field$n=value$n" "source=writer$n" &
    pids+=($!)
    context set "work/items/own-$n" "source=writer$n" &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do
    wait "$pid" || fail "a parallel write failed"
  done
  for n in 1 2 3 4 5 6 7 8; do
    [ "$(context get "$NOTE" "field$n")" = "value$n" ] || fail "field$n was lost"
    [ "$(context get "work/items/own-$n" source)" = "writer$n" ] || fail "note own-$n was lost"
  done
  [ "$(commit_count)" = "$((before + 16))" ] || fail "each parallel write must make one commit"
  [ -z "$(git -C "$STORE" status --porcelain)" ] || fail "parallel writes must leave a clean store"
  pass "parallel writes lose no data"
}

new_note() {
  context set "$1" source=seed "title=$2" >/dev/null || fail "seed $1"
}

test_search_gives_the_six_best_keys() {
  local out again expected
  new_world search
  new_note work/items/alpha 'package schemas of the build'
  new_note work/facts-note/lock-schemas 'nothing else'
  new_note work/items/b 'the package'
  new_note work/items/c 'the package'
  new_note work/items/d 'the package'
  new_note work/items/e 'the package'
  new_note work/items/f 'the package'
  new_note work/items/other 'the lock of a job'
  out=$(context search work 'Pack the SCHEMAS of job build.') || fail "search failed"
  expected=$'work/items/alpha\nwork/facts-note/lock-schemas\nwork/items/b\nwork/items/c\nwork/items/d\nwork/items/e'
  [ "$out" = "$expected" ] || fail "search must order by word count, then by key: $out"
  again=$(context search work 'Pack the SCHEMAS of job build.') || fail "second search failed"
  [ "$out" = "$again" ] || fail "two runs must give the same keys: $again"
  out=$(context search work 'absent words only') || fail "a search without a result must succeed"
  [ -z "$out" ] || fail "no note has these words: $out"
  pass "search gives the six best keys"
}

test_search_has_its_own_status_without_a_folder() {
  local out rc name
  new_world search-absent
  mkdir -p "$STORE/kpi"
  for name in personal kpi; do
    out=$(context search "$name" packer 2>&1)
    rc=$?
    expect_code 3 "$rc" "search of $name"
  done
  mkdir -p "$STORE/work/items" "$STORE/personal"
  new_note work/items/shared 'the packer'
  ln -s ../work "$STORE/personal/items"
  out=$(context search personal packer) || fail "search of a folder with a link failed"
  [ -z "$out" ] || fail "a link to the other folder must give no key: $out"
  pass "search has its own status without a folder of the tenant, and follows no link"
}

test_search_reads_the_store_of_the_tenant() {
  local out rc work_store
  new_world two-stores
  work_store=$STORE
  new_note work/items/w 'the packer'
  STORE="$WORLD/personal-store"
  git init -q -b main "$STORE"
  git -C "$STORE" commit -q --allow-empty -m init
  configure "path=$STORE" scope=personal
  new_note personal/items/p 'the packer'
  configure "path.work=$work_store" "path.personal=$STORE" scope=work
  out=$(context search work packer) || fail "work search failed"
  [ "$out" = work/items/w ] || fail "work search must read the work store: $out"
  out=$(context search personal packer) || fail "personal search failed"
  [ "$out" = personal/items/p ] || fail "personal search must read the personal store: $out"
  context get personal/items/p title >/dev/null || fail "get must read the personal store"
  configure "path.work=$work_store" scope=work
  out=$(context search personal packer 2>&1)
  rc=$?
  expect_code 3 "$rc" "a tenant without a store line"
  pass "each tenant has its own store line"
}

test_search_gives_claims_as_find_does() {
  local out old new
  new_world search-claims personal
  context set personal/subjects/build-tools title='Build tools' source=user || fail "cannot make the subject"
  old=$(context add personal/build-tools kind=fact claim='The demo packer uses version four.' how=told origin=user) \
    || fail "cannot add the claim"
  old=$(printf '%s\n' "$old" | grep -o 'personal/[0-9a-f]\{8\}' | head -n 1)
  old="personal/claims/build-tools/${old##*/}"
  out=$(context search personal packer) || fail "search failed"
  [ "$out" = "$old" ] || fail "search must give the current claim: $out"
  context replace "personal/${old##*/}" claim='The demo packer uses version five.' how=told origin=user >/dev/null \
    || fail "cannot replace the claim"
  out=$(context search personal packer) || fail "search after replace failed"
  [ "$out" != "$old" ] || fail "search must leave out the replaced claim: $out"
  new=$out
  [ "${new%/*}" = personal/claims/build-tools ] || fail "search must give the successor: $new"
  configure "path=$STORE" scope=work
  out=$(context search personal packer) || fail "search of the other tenant failed"
  [ -z "$out" ] || fail "a claim of a tenant outside scope= must give no key: $out"
  pass "search gives current claims, and only of the tenant of scope="
}

test_search_without_a_store_file_has_its_own_status() {
  local out rc
  new_world search-unconfigured
  rm "$HOME_DIR/config/context-store"
  out=$(context search work packer 2>&1)
  rc=$?
  expect_code 3 "$rc" "search without a store file"
  assert_contains "$out" "config/context-store" "the message names the file"
  pass "search without a store file has its own status"
}

test_search_counts_no_word_of_a_hidden_line() {
  local out value
  new_world search-hidden
  value=$(printf 'kq%05dzm77' "$RANDOM")
  mkdir -p "$STORE/work/facts"
  printf '%s\n' --- 'source: seed' --- 'the giraffe' "zebraword password: $value" > "$STORE/work/facts/old.md"
  assert_contains "$(context get work/facts/old)" "possible secret" "get must mask the line"
  out=$(context search work giraffe) || fail "search failed"
  [ "$out" = work/facts/old ] || fail "a shown line must count: $out"
  out=$(context search work zebraword) || fail "search failed"
  [ -z "$out" ] || fail "a hidden line must count no word: $out"
  pass "search counts no word of a line that get masks"
}

fm_test_run \
  test_search_without_a_store_file_has_its_own_status \
  test_search_counts_no_word_of_a_hidden_line \
  test_search_gives_the_six_best_keys \
  test_search_has_its_own_status_without_a_folder \
  test_search_reads_the_store_of_the_tenant \
  test_search_gives_claims_as_find_does \
  test_store_path_must_be_known \
  test_set_and_get \
  test_refuses_incorrect_state_and_missing_source \
  test_refuses_another_tenant \
  test_refuses_keys_that_leave_the_store \
  test_failed_commit_leaves_the_store_unchanged \
  test_records_the_agent_of_each_change_and_read \
  test_list \
  test_check_reports_each_defect \
  test_parallel_writes_lose_no_data
