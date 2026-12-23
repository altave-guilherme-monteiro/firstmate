#!/usr/bin/env bash
# Import of claims: bin/fm-context.sh import with bin/fm-context-claims.py.
# shellcheck source=tests/lib.sh
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_git_identity

TMP_ROOT=$(fm_test_tmproot fm-context-import-tests)
CONTEXT="$ROOT/bin/fm-context.sh"
REAL_GIT=$(command -v git)
CLAIMS_DIR=personal/claims/build-tools

new_world() {
  WORLD="$TMP_ROOT/$1"
  STORE="$WORLD/store"
  HOME_DIR="$WORLD/home"
  LIST="$WORLD/list.jsonl"
  MAP="$WORLD/list.map"
  mkdir -p "$STORE" "$HOME_DIR/config"
  git -C "$STORE" init -q -b main
  git -C "$STORE" commit -q --allow-empty -m init
  printf '%s\n' "path=$STORE" scope=personal > "$HOME_DIR/config/context-store"
  context set personal/subjects/build-tools title='Build tools' source=user || fail "cannot make the subject"
}

context() {
  FM_HOME="$HOME_DIR" bash "$CONTEXT" "$@"
}

commit_count() {
  git -C "$STORE" rev-list --count HEAD
}

store_state() {
  commit_count
  git -C "$STORE" status --porcelain --untracked-files=all
}

refuses() {
  local expected_message=$1 label=$2 before out rc
  shift 2
  before=$(store_state)
  out=$(context "$@" 2>&1)
  rc=$?
  expect_code 1 "$rc" "$label"
  assert_contains "$out" "$expected_message" "$label"
  [ "$(store_state)" = "$before" ] || fail "$label: the refusal changed the store"
}

write_note() {
  local key=$1 claim=$2
  shift 2
  mkdir -p "$STORE/${key%/*}"
  printf '%s\n' --- 'kind: fact' 'subject: build-tools' "claim: $claim" 'valid_from: 2026-01-01' --- "$@" \
    > "$STORE/$key.md"
}

commit_store() {
  git -C "$STORE" add -A
  git -C "$STORE" commit -q -m hand
}

line_of() {
  local claim=$1 how=${2:-told} origin=${3:-user} date=${4:-2026-01-01}
  printf '{"subject":"build-tools","kind":"fact","claim":"%s","how":"%s","origin":"%s","date":"%s"}\n' \
    "$claim" "$how" "$origin" "$date"
}

design_files() {
  cat > "$LIST" <<'LINES'
{"subject":"Tools (old)","kind":"fact","claim":"The linter reads the demo rules.","how":"told","origin":"https://example.com/demo/lint.md","date":"2026-12-01"}
{"subject":"Build notes","kind":"fact","claim":"The linter reads the demo rules.","how":"told","origin":"user","date":"2026-12-02"}
{"subject":"Build notes","kind":"fact","claim":"The demo rules are read by the linter.","how":"told","origin":"user","date":"2026-12-02"}
{"subject":"Tools (old)","kind":"fact","claim":"The cache server is in the cellar.","how":"heard","origin":"note:old-list","date":"2026-12-01"}
{"subject":"Garden","kind":"fact","claim":"The gate has a blue lamp.","how":"told","origin":"user","date":"2026-12-01"}
{"subject":"Tools (old)","kind":"decision","claim":"The user chose the small linter.","how":"told","origin":"user","date":"2026-11-20"}
{"subject":"Tools (old)","kind":"fact","claim":"The linter has a dark mode.","how":"heard","origin":"note:old-list","date":"2026-11-20","review_by":"2026-12-20"}
{"subject":"Garden","kind":"fact","claim":"The bench is made of oak.","how":"told","origin":"user","date":"2026-12-01"}
LINES
  printf '%s\t%s\n' 'Tools (old)' build-tools 'Build notes' build-tools > "$MAP"
}

report_of() {
  printf '%s\n' "lines 8 = accepted $1 + joined $2 + refused 3" "joined without a change: $3" \
    'subjects without a mapping: 1 names, 2 lines' $'  2\tGarden' \
    'line 3: similar claims exist; confirm, contradict or replace one, or give different="<id>: <reason>" for each   personal/19b3b268 confirmed: The linter reads the demo rules.'
}

test_import_gives_the_report_of_the_design() {
  local out rc before
  new_world design
  design_files
  out=$(context import personal "$LIST" "$MAP")
  rc=$?
  expect_code 1 "$rc" "a refused line"
  [ "$out" = "$(report_of 4 1 0)" ] || fail "first report"$'\n'"$out"
  [ "$(commit_count)" = 3 ] || fail "the import must be one commit"
  [ -z "$(git -C "$STORE" status --porcelain)" ] || fail "a clean store"
  assert_contains "$(context brief personal/build-tools)" "6cfc503d confirmed (reason unknown): The user chose the small linter." \
    "an import accepts a decision without a reason"
  before=$(store_state)
  out=$(context import personal "$LIST" "$MAP")
  [ "$out" = "$(report_of 0 5 5)" ] || fail "second report"$'\n'"$out"
  [ "$(store_state)" = "$before" ] || fail "a second run must change nothing"
  pass "import gives the report of the design, and a second run makes no commit"
}

test_import_of_330_lines_adds_up() {
  local out before index
  new_world large
  {
    for index in $(seq 1 300); do
      line_of "Unit$index valve$index keeps its value."
    done
    for index in $(seq 1 10); do
      line_of "Unit$index valve$index keeps its value."
      line_of "Unit$index valve$index keeps its value." told https://example.com/a
    done
    for index in $(seq 1 3); do
      printf '\n'
      printf 'not json\n'
      printf '{"subject":"build-tools","colour":"blue"}\n'
    done
    line_of "Secret$index line is here." told "https://example.com/?to""ken=kq777zm"
  } > "$LIST"
  [ "$(wc -l < "$LIST")" = 330 ] || fail "the list needs 330 lines: $(wc -l < "$LIST")"
  out=$(context import personal "$LIST")
  assert_contains "$out" "lines 330 = accepted 300 + joined 20 + refused 10" "the sum"
  assert_contains "$out" "joined without a change: 10" "repeated lines"
  assert_contains "$out" "line 321: the line is not JSON" "an empty line"
  assert_contains "$out" "line 323: the line has an unknown field or a value that is not text" "an unknown field"
  assert_contains "$out" "line 330: origin has a possible secret" "a secret"
  assert_not_contains "$out" kq777zm "the secret is not shown"
  [ "$(commit_count)" = 3 ] || fail "one commit"
  before=$(store_state)
  out=$(context import personal "$LIST")
  assert_contains "$out" "lines 330 = accepted 0 + joined 320 + refused 10" "the second sum"
  [ "$(store_state)" = "$before" ] || fail "a second run of 330 lines must make no commit"
  pass "an import of 330 lines adds up, and a second run makes no commit"
}

test_import_refuses_bad_lines_and_mappings() {
  local out rc
  new_world refusals
  line_of 'The linter is small today.' > "$LIST"
  printf '%s\t%s\n' 'Tools (old)' tools > "$MAP"
  refuses "the mapping has a line without a subject of the store" "unknown subject in the mapping" \
    import personal "$LIST" "$MAP"
  printf 'Constru\347\343o\tbuild-tools\n' > "$MAP"
  refuses "a name in the mapping has a control or direction character" "a mapping that is not UTF-8" \
    import personal "$LIST" "$MAP"
  printf '%s\n' 'no tab here' > "$MAP"
  refuses "the mapping has a line without a subject of the store" "a mapping line without a tab" \
    import personal "$LIST" "$MAP"
  context set personal/subjects/other source=user || fail "second subject"
  printf '%s\t%s\n' Old build-tools Old other > "$MAP"
  refuses "the mapping gives two subjects" "two subjects for one name" import personal "$LIST" "$MAP"
  refuses "outside the scope" "the other tenant" import work "$LIST"
  refuses "No such file" "an absent list" import personal "$WORLD/absent"

  : > "$LIST"
  out=$(context import personal "$LIST") || fail "an empty list"
  assert_contains "$out" "lines 0 = accepted 0 + joined 0 + refused 0" "an empty list"

  {
    printf '{"subject":"build-tools","kind":"fact","claim":"The linter is small.","how":"told","date":"2026-01-01"}\n'
    printf '{"subject":"build-tools","kind":"fact","claim":7}\n'
    printf '[%.0s' $(seq 1 100000)
    printf '\n'
    printf '{"subject":"a\\u001bb","kind":"fact","claim":"The linter is small.","how":"told","origin":"user","date":"2026-01-01"}\n'
    printf '{"subject":"build-tools","kind":"fact","claim":"The linter is lost.",%s\n' \
      '"claim":"The linter is kept.","how":"told","origin":"user","date":"2026-01-01"}'
    line_of 'The linter is slow today.' told user 2099-01-01
    line_of 'The linter is old today.' told task:absent-study/a.log
  } > "$LIST"
  out=$(context import personal "$LIST")
  rc=$?
  expect_code 1 "$rc" "refused lines"
  assert_contains "$out" "lines 7 = accepted 1 + joined 0 + refused 6" "the sum"
  assert_contains "$out" "line 5: the line gives a field two times" "a repeated field"
  assert_contains "$out" "line 1: the line has no origin" "no origin"
  assert_contains "$out" "line 2: the line has an unknown field or a value that is not text" "a number"
  assert_contains "$out" "line 3: the line is not JSON" "deep JSON"
  assert_contains "$out" "line 4: subject has a control or direction character" "a control character in a name"
  assert_contains "$out" "line 6: date is in the future" "a future date"
  assert_contains "$out" "origins not in this home: 1" "an absent origin"
  pass "import refuses each bad line and a bad mapping"
}

test_import_adds_evidence_and_closes_no_contradiction() {
  local out
  new_world evidence
  write_note "$CLAIMS_DIR/aaaaaaaa" 'The linter is small today.' '+ 2026-01-01 told https://example.com/a' \
    '- 2026-01-05 told https://example.org/b other value'
  commit_store
  context add personal/build-tools kind=fact claim='The cache server is in the cellar.' how=heard origin=note:list \
    >/dev/null || fail "heard"
  {
    line_of 'The linter is small today.' told user 2026-01-06
    line_of 'The linter is small today.' told https://example.net/c 2026-01-02
    line_of 'The cache server is in the cellar.' told user
    printf '{"subject":"build-tools","kind":"decision","claim":"The cache server is in the cellar.","how":"told","origin":"user","date":"2026-01-01"}\n'
  } > "$LIST"
  out=$(context import personal "$LIST")
  assert_contains "$out" "lines 4 = accepted 0 + joined 2 + refused 2" "the sum"
  assert_contains "$out" "line 1: personal/aaaaaaaa is disputed; only confirm or replace can close it" "a closing line"
  assert_contains "$out" "has the same words and the kind fact" "another kind"
  out=$(context get personal/aaaaaaaa)
  assert_contains "$out" "level: disputed" "the contradiction stays"
  assert_contains "$out" "+ 2026-01-02 told https://example.net/c" "a line that closes nothing is added"
  out=$(context brief personal/build-tools)
  assert_contains "$out" "reported: The cache server is in the cellar." "new evidence raises the level"
  assert_not_contains "$(context get "personal/$(printf '%s\n' "$out" | sed -n 's/ reported: The cache.*//p')")" \
    "review_by" "told evidence removes the review date"
  pass "import adds evidence to a claim and closes no contradiction"
}

test_a_stopped_import_is_repaired() {
  local out
  new_world stop
  write_note "$CLAIMS_DIR/aaaaaaaa" 'The linter is small today.' '+ 2026-01-01 told https://example.com/a'
  commit_store
  {
    line_of 'The linter is small today.'
    line_of 'The cache server is in the cellar.'
  } > "$LIST"
  mkdir -p "$WORLD/stop"
  printf '%s\n' '#!/usr/bin/env bash' \
    "for arg in \"\$@\"; do [ \"\$arg\" != commit ] || { kill -9 \"\$PPID\"; exit 1; }; done" \
    "exec \"$REAL_GIT\" \"\$@\"" > "$WORLD/stop/git"
  chmod +x "$WORLD/stop/git"
  PATH="$WORLD/stop:$PATH" context import personal "$LIST" >/dev/null 2>&1 && fail "the stopped import must not succeed"
  out=$(context import personal "$LIST" 2>&1) || fail "the next import: $out"
  assert_contains "$out" "an earlier write was interrupted" "one line"
  assert_contains "$out" "lines 2 = accepted 1 + joined 1 + refused 0" "the import runs again"
  [ -z "$(git -C "$STORE" status --porcelain --untracked-files=all)" ] || fail "a clean store"
  pass "a stopped import is repaired"
}

test_find_in_1000_claims_is_fast() {
  local index started seconds
  new_world speed
  for index in $(seq 1 1000); do
    line_of "Unit$index valve$index keeps its value."
  done > "$LIST"
  context import personal "$LIST" >/dev/null || fail "1000 lines"
  started=$SECONDS
  assert_contains "$(context find personal valve500)" "valve500" "find"
  seconds=$((SECONDS - started))
  [ "$seconds" -lt 2 ] || fail "find in 1000 claims took $seconds seconds"
  pass "find with 1000 claims ends in less than two seconds"
}

fm_test_run \
  test_import_gives_the_report_of_the_design \
  test_import_of_330_lines_adds_up \
  test_import_refuses_bad_lines_and_mappings \
  test_import_adds_evidence_and_closes_no_contradiction \
  test_a_stopped_import_is_repaired \
  test_find_in_1000_claims_is_fast
