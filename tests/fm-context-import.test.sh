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
  local out before index value
  value=$(new_value)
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
    line_of "Secret$index line is here." told "https://example.com/?token=$value"
  } > "$LIST"
  [ "$(wc -l < "$LIST")" = 330 ] || fail "the list needs 330 lines: $(wc -l < "$LIST")"
  out=$(context import personal "$LIST")
  assert_contains "$out" "lines 330 = accepted 300 + joined 20 + refused 10" "the sum"
  assert_contains "$out" "joined without a change: 10" "repeated lines"
  assert_contains "$out" "line 321: the line is not JSON" "an empty line"
  assert_contains "$out" "line 323: the line has an unknown field or a value that is not text" "an unknown field"
  assert_contains "$out" "line 330: origin has a possible secret" "a secret"
  assert_not_contains "$out" "$value" "the secret is not shown"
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
  printf 'password\tabsentvalue\n' > "$MAP"
  out=$(context import personal "$LIST" "$MAP" 2>&1)
  assert_contains "$out" "the mapping has a line without a subject of the store: line 1" "the line is named by number"
  assert_not_contains "$out" "absentvalue" "the error prints a received line"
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

random_text() {
  local alphabet=$2 text='' index
  for ((index = 0; index < $1; index++)); do text+=${alphabet:RANDOM % ${#alphabet}:1}; done
  printf '%s' "$text"
}

new_value() {
  printf 'kq%szm77' "$(random_text 5 0123456789)"
}

new_move_world() {
  new_world "$1"
  context set personal/subjects/house source=user || fail "cannot make the subject house"
}

old_note() {
  mkdir -p "$STORE/personal/facts"
  printf '%b' "$2" > "$STORE/personal/facts/$1.md"
  commit_store
}

claim_line() {
  local pieces=$1 claim=$2
  printf '{"pieces":[%s],"subject":"house","kind":"fact","claim":"%s","how":"told","origin":"note:old-notes","date":"2026-11-02"}\n' \
    "$pieces" "$claim"
}

left_line() {
  printf '{"pieces":[%s],"leave_out":"%s"}\n' "$1" "${2:-the title repeats the subject}"
}

HEATING='---\ntitle: Heating of the house\nswitch_off: 23:00\nchannel:\nsource: note of 2026-11-02\n---\nThe heating uses gas. The boiler is in the kitchen.\n'

test_move_gives_the_lines_of_the_design() {
  local out key=personal/facts/heating keys
  new_move_world move-design
  old_note heating "$HEATING"
  out=$(context move "$key") || fail "the pieces"
  [ "$out" = "1 title: Heating of the house
2 switch_off: 23:00
3 source: note of 2026-11-02
4 body: The heating uses gas. The boiler is in the kitchen.
empty fields: channel" ] || fail "$out"

  claim_line 2,3 'The heating of the house switches off at 23:00.' > "$LIST"
  refuses "$key: pieces without a line: 1 (title), 4 (body); nothing changed" "a piece without a line" move "$key" "$LIST"

  {
    left_line 1
    claim_line 2,3 'The heating of the house switches off at 23:00.'
    claim_line 4 'Gas is the fuel of the house heating.'
    claim_line 4 'The boiler of the house is in the kitchen.'
  } > "$LIST"
  out=$(context move "$key" "$LIST") || fail "move"
  [ "$out" = "moved $key: 4 pieces = all named; 3 new claims, 0 joined, 1 left out" ] || fail "$out"
  [ ! -e "$STORE/$key.md" ] || fail "the old note must be removed"
  assert_contains "$(git -C "$STORE" log -1 --format=%s)" "move $key" "one commit that starts with move"
  [ -z "$(git -C "$STORE" status --porcelain --untracked-files=all)" ] || fail "a clean store"
  assert_contains "$(git -C "$STORE" show "HEAD~1:$key.md")" "switch_off: 23:00" "the old note stays in the history"
  keys=$(grep -l "^replaces: $key$" "$STORE"/personal/claims/house/*.md | sed 's|.*/|personal/|; s|\.md$||' | sort | tr '\n' ' ')
  out=$(context get "$key" 2>&1) && fail "get of a moved key must fail"
  [ "$out" = "fm-context: no note for the key: $key; moved to ${keys% }" ] || fail "$out"
  [ "$(printf '%s' "$keys" | wc -w)" = 3 ] || fail "three claims: $keys"
  pass "move gives the lines of the design, and get of the old key names the claims"
}

test_each_form_of_an_old_note_moves_with_equal_counts() {
  local name pieces out before others
  new_move_world move-forms
  mkdir -p "$STORE/personal/items"
  printf -- '---\nsource: user\n---\n' > "$STORE/personal/items/keep.md"
  old_note only-source '---\nsource: user\n---\n'
  old_note colon '---\nlink: https://example.com/a: b\nsource: user\n---\n'
  old_note repeated '---\ntag: a\ntag: b\n  - list\nempty:\nsource: user\n---\n'
  old_note body '---\nsource: user\n---\n# Heading\n\n- one\n- two\n---\nlast\n'
  old_note open-end '---\nsource: user\n---\nThe text has no line break at the end.'
  others=$(git -C "$STORE" rev-parse HEAD:personal/items)
  before=$(commit_count)
  for name in only-source:1 colon:2 repeated:4 body:6 open-end:2; do
    pieces=$(context move "personal/facts/${name%:*}" | grep -c '^[0-9]')
    [ "$pieces" = "${name#*:}" ] || fail "${name%:*}: $pieces pieces"
    left_line "$(seq -s , 1 "$pieces")" > "$LIST"
    out=$(context move "personal/facts/${name%:*}" "$LIST") || fail "move ${name%:*}"
    [ "$out" = "moved personal/facts/${name%:*}: $pieces pieces = all named; 0 new claims, 0 joined, 1 left out" ] \
      || fail "$out"
  done
  [ "$(commit_count)" = $((before + 5)) ] || fail "one commit for each note"
  [ -z "$(context list personal/facts)" ] || fail "no old note stays"
  [ "$(git -C "$STORE" rev-parse HEAD:personal/items)" = "$others" ] || fail "other folders must not change"

  old_note plain 'No front matter here.\n'
  refuses "no front matter in personal/facts/plain" "a note without front matter" move personal/facts/plain
  old_note unclosed '---\nsource: user\n'
  refuses "no front matter in personal/facts/unclosed" "front matter that is not closed" move personal/facts/unclosed
  pass "each form of an old note moves with equal counts"
}

test_move_changes_nothing_on_a_refusal() {
  local key=personal/facts/heating title value
  value=$(new_value)
  new_move_world move-refusals
  old_note heating "$HEATING"
  title=$(left_line 1)
  refused_line() {
    local message=$1 label=$2
    printf '%s\n%s\n' "$title" "$3" > "$LIST"
    refuses "$message" "$label" move "$key" "$LIST"
  }
  refused_line "line 2: the claim has two sentences; make two claims; nothing changed" "a refused claim" \
    "$(claim_line 2,3,4 'It is off. It is cold.')"
  refused_line "line 2: claim has a possible secret" "a secret" \
    "$(claim_line 2,3,4 "The heating password: $value is set.")"
  refused_line "line 2: $key has no piece 9; nothing changed" "an absent piece" \
    "$(claim_line 2,3,4,9 'The heating of the house uses gas.')"
  refused_line "line 2: pieces is a list of piece numbers" "pieces as text" \
    '{"pieces":"2,3,4","leave_out":"not useful any more"}'
  refused_line "line 2: leave_out needs a reason of three words or more" "a short reason" "$(left_line 2,3,4 'old data')"
  refused_line "line 2: a line with leave_out has no other field" "leave_out and a claim" \
    '{"pieces":[2,3,4],"leave_out":"not useful any more","claim":"x"}'
  refused_line "line 2: the line gives a field two times" "a repeated field" \
    '{"pieces":[2,3,4],"pieces":[1],"leave_out":"not useful any more"}'
  refused_line "line 2: the subject is not in the list of this tenant" "an unknown subject" \
    '{"pieces":[2,3,4],"subject":"build-tool","kind":"fact","claim":"The heating uses gas.","how":"told","origin":"user","date":"2026-01-01"}'
  refuses "move takes a note below facts/ or decisions/" "an item" move personal/items/x
  refuses "outside the scope" "the other tenant" move work/facts/x
  refuses "no note for the key; the key is not shown" "an absent note" move personal/facts/absent
  printf 'A new line.\n' >> "$STORE/$key.md"
  left_line 1,2,3,4,5 > "$LIST"
  refuses "$key has a change without a commit" "a changed note" move "$key" "$LIST"
  pass "move changes nothing on a refusal"
}

test_move_joins_a_claim_that_is_in_the_store() {
  local out key=personal/facts/heating id
  new_move_world move-join
  old_note heating "$HEATING"
  out=$(context add personal/house kind=fact claim='The boiler of the house is in the kitchen.' how=told origin=user) \
    || fail "seed"
  id=${out#added }
  id=${id%% *}
  {
    left_line 1,2,3
    claim_line 4 'The boiler of the house is in the kitchen.'
  } > "$LIST"
  out=$(context move "$key" "$LIST") || fail "move"
  [ "$out" = "moved $key: 4 pieces = all named; 0 new claims, 1 joined, 1 left out" ] || fail "$out"
  assert_contains "$(context get "$id")" "+ 2026-11-02 told note:old-notes" "the claim gets the evidence"
  out=$(context get "$key" 2>&1)
  [ "$out" = "fm-context: no note for the key: $key; moved to $id" ] || fail "$out"
  pass "move joins a claim that is in the store"
}

assert_moved_to() {
  local out
  out=$(context get "$1" 2>&1)
  [ "$out" = "fm-context: no note for the key: $1; moved to $2" ] || fail "$3: $out"
}

test_move_keeps_each_link_of_a_claim() {
  local out name id old next boiler='The boiler of the house is in the kitchen.'
  local shed='The garden gate code hangs in the shed.'
  new_move_world move-links
  for name in first second; do
    old_note "$name" "$HEATING"
    {
      left_line 1,2,3
      claim_line 4 "$boiler"
    } > "$LIST"
    context move "personal/facts/$name" "$LIST" >/dev/null || fail "move the $name note"
  done
  id=$(context get personal/facts/first 2>&1)
  id=${id##* }
  assert_moved_to personal/facts/first "$id" "the first note keeps its link"
  assert_moved_to personal/facts/second "$id" "the second note gets a link to the same claim"

  out=$(context add personal/house kind=fact claim='The garden gate code hangs in the hall.' how=told origin=user) \
    || fail "seed"
  old=${out#added }
  old=${old%% *}
  out=$(context replace "$old" claim="$shed" how=told origin=user) || fail "replace"
  next=${out#"$old replaced by "}
  next=${next%% *}
  old_note third "$HEATING"
  {
    left_line 1,2,3
    claim_line 4 "$shed"
  } > "$LIST"
  context move personal/facts/third "$LIST" >/dev/null || fail "move to a claim that replaced one"
  assert_moved_to personal/facts/third "$next" "a claim that replaced one gets the link"
  assert_contains "$(context get "$old")" "level: replaced" "the replaced claim stays replaced"
  pass "move keeps each link of a claim"
}

test_a_stopped_move_is_repaired() {
  local at out key=personal/facts/heating
  for at in add commit; do
    new_move_world "move-stop-$at"
    old_note heating "$HEATING"
    {
      left_line 1,2,3
      claim_line 4 'The boiler of the house is in the kitchen.'
    } > "$LIST"
    mkdir -p "$WORLD/stop"
    printf '%s\n' '#!/usr/bin/env bash' \
      "for arg in \"\$@\"; do [ \"\$arg\" != $at ] || { kill -9 \"\$PPID\"; exit 1; }; done" \
      "exec \"$REAL_GIT\" \"\$@\"" > "$WORLD/stop/git"
    chmod +x "$WORLD/stop/git"
    PATH="$WORLD/stop:$PATH" context move "$key" "$LIST" >/dev/null 2>&1 && fail "the stopped move must not succeed"
    out=$(context move "$key" "$LIST" 2>&1) || fail "the move after a stop at $at: $out"
    assert_contains "$out" "an earlier write was interrupted" "stop at $at prints one line"
    assert_contains "$out" "1 new claims, 0 joined, 1 left out" "stop at $at: the move runs again"
    [ -z "$(git -C "$STORE" status --porcelain --untracked-files=all)" ] || fail "stop at $at: a clean store"
  done
  pass "a stopped move is repaired"
}

test_set_refuses_facts_and_decisions() {
  local folder
  new_world set-refuses
  for folder in facts decisions; do
    refuses "set does not write facts/ or decisions/; use add; the key is not shown" "set below $folder" \
      set "personal/$folder/x" source=user
  done
  mkdir -p "$STORE/personal/facts"
  printf -- '---\nsource: user\n---\n' > "$STORE/personal/facts/old.md"
  commit_store
  context check >/dev/null || fail "check accepts an old note"
  [ "$(context get personal/facts/old source)" = user ] || fail "get reads an old note"
  pass "set refuses facts/ and decisions/, and old notes stay readable"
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

test_move_keeps_the_reason_of_each_left_out_line() {
  local key=personal/facts/heating out value
  value=$(new_value)
  new_move_world move-reasons
  old_note heating "$HEATING"
  printf '%s\n%s\n' "$(left_line 1)" "$(left_line 2,3,4 'the data is out of date')" > "$LIST"
  context move "$key" "$LIST" >/dev/null || fail "move"
  out=$(git -C "$STORE" log -1 --format=%B)
  assert_contains "$out" "left out 1: the title repeats the subject" "the first reason is not in the store"
  assert_contains "$out" "left out 2,3,4: the data is out of date" "the second reason is not in the store"
  old_note heating "$HEATING"
  printf '%s\n%s\n' "$(left_line 1)" "$(left_line 2,3,4 "the password is $value now")" > "$LIST"
  refuses "line 2: leave_out has a possible secret" "a secret in a reason" move "$key" "$LIST"
  pass "move keeps the reason of each left out line, and refuses a secret in it"
}

test_a_long_text_is_refused_before_the_secret_check() {
  local key=personal/facts/router long started out command shown
  local -a words
  new_move_world long-note
  long=$(printf 'psk:%.0s' {1..16000})
  old_note router "---\ntitle: Router\nsource: user\n---\n$long\n"
  left_line 1,2,3 > "$LIST"
  for command in "get $key" "get $key title" "move $key" "move $key $LIST"; do
    read -ra words <<<"$command"
    started=$SECONDS
    out=$(context "${words[@]}" 2>&1)
    [ $((SECONDS - started)) -lt 4 ] || fail "$command takes $((SECONDS - started)) seconds"
    assert_contains "$out" "characters; 16000 is the limit; read the file" "$command: the note over the limit"
    assert_not_contains "$out" psk: "$command: the text is shown"
  done
  started=$SECONDS
  out=$(context search personal psk 2>&1)
  [ $((SECONDS - started)) -lt 4 ] || fail "search takes $((SECONDS - started)) seconds"
  assert_contains "$out" "more than 16000 characters; the search reads its key only" "search: the note over the limit"
  assert_not_contains "$out" psk: "search: the text is shown"
  old_note router "---\ntitle: Router\nsource: user\n---\n$(printf 'word %.0s' {1..3000})\n"
  assert_contains "$(context get "$key")" "word word" "a note below the limit is readable"
  left_line 1,2,3 "the old note $long" > "$LIST"
  line_of 'The linter is small today.' > "$WORLD/list"
  printf '%s\t%s\n' "$long" house > "$MAP"
  for shown in "leave_out|move $key $LIST" "a name in the mapping|import personal $WORLD/list $MAP"; do
    read -ra words <<<"${shown#*|}"
    started=$SECONDS
    out=$(context "${words[@]}" 2>&1)
    [ $((SECONDS - started)) -lt 4 ] || fail "${shown%%|*} takes $((SECONDS - started)) seconds"
    assert_contains "$out" "${shown%%|*} has " "${shown%%|*}: over the limit"
    assert_contains "$out" "characters; 16000 is the limit" "${shown%%|*}: the limit"
    assert_not_contains "$out" psk: "${shown%%|*}: the text is shown"
  done
  pass "each way in refuses a long text before the secret check, and does not show it"
}

test_move_prints_no_refused_key_and_no_text_of_git() {
  local token key out
  token="ghp_$(LC_ALL=C tr -dc '[:lower:]' </dev/urandom | head -c 36)"
  key="personal/facts/$token"
  new_move_world refused-key
  old_note "$token" '---\ntitle: Router\nsource: user\n---\nThe router is in the hall.\n'
  left_line 1,2,3 > "$LIST"
  printf '%s\n' '#!/bin/sh' 'git diff --cached --name-only >&2' 'exit 1' > "$STORE/.git/hooks/pre-commit"
  chmod +x "$STORE/.git/hooks/pre-commit"
  out=$(context move "$key" "$LIST" 2>&1) && fail "a refused commit must fail"
  assert_contains "$out" "the commit failed; the store did not change" "a refused commit"
  assert_not_contains "$out" "$token" "a refused commit: the key is shown"
  printf '%s\n' '#!/bin/sh' 'exit 0' > "$STORE/.git/hooks/pre-commit"
  out=$(context move "$key" "$LIST" 2>&1) || fail "move: $out"
  assert_contains "$out" "moved note 1 of personal/facts: 3 pieces" "the success line"
  assert_not_contains "$out" "$token" "the success line shows the key"
  pass "move prints no refused key and no text of Git"
}

test_move_and_get_do_not_show_a_secret_of_an_old_note() {
  local key=personal/facts/router out text value key_block key_line key_lines notices
  value=$(new_value)
  new_move_world move-secret
  ssh-keygen -q -t ed25519 -N '' -C '' -f "$TMP_ROOT/throwaway-key" || fail "cannot make a throwaway key"
  key_block=$(cat "$TMP_ROOT/throwaway-key")
  key_line=$(sed -n 3p "$TMP_ROOT/throwaway-key")
  key_lines=$(grep -c '' "$TMP_ROOT/throwaway-key")
  old_note router "---\ntitle: Router\npassword: $value\nsource: user\n---\nThe key follows.\n$key_block\nAfter the key.\n"
  for text in "$(context move "$key")" "$(context get "$key")"; do
    assert_not_contains "$text" "$value" "the secret is shown"
    assert_not_contains "$text" "$key_line" "a line of the private key is shown"
    notices=$(grep -o 'possible secret (private key); the text is not shown' <<< "$text" | wc -l)
    assert_equals "$key_lines" "$((notices))" "not each line of the key is named as a private key"
    assert_contains "$text" "password: possible secret (named secret); the text is not shown; read the file" \
      "the field is not named"
    assert_contains "$text" "Router" "a clean line is not shown"
    assert_contains "$text" "After the key." "a line after the key is not shown"
  done
  out=$(context get "$key" password) || fail "get of the field"
  assert_equals "possible secret (named secret); the text is not shown; read the file" "$out" "get of a secret field"
  assert_equals "Router" "$(context get "$key" title)" "get of a clean field"
  old_note clean '---\ntitle: Clean\n---\nThe text has no line break at the end.'
  assert_equals "$(cat "$STORE/personal/facts/clean.md")" "$(context get personal/facts/clean)" "a clean note changed"
  pass "move and get do not show a possible secret of an old note"
}

test_move_and_get_use_each_form_of_the_secret_rule() {
  local key=personal/facts/server text value stem
  stem="kq$(random_text 5 0123456789)zm"
  new_move_world move-secret-forms
  old_note server "---\ntitle: Server\nsecret: none\n---\npassword:\n\n${stem}11\n| password | ${stem}22 |\nThe lamp uses pin: GPIO17.\n**Password**: ${stem}33\n"
  for text in "$(context move "$key")" "$(context get "$key")"; do
    for value in "${stem}11" "${stem}22" "${stem}33"; do
      assert_not_contains "$text" "$value" "the secret is shown: $value"
    done
    assert_contains "$text" "secret: none" "a normal field is not shown"
    assert_contains "$text" "pin: GPIO17" "a normal line is not shown"
  done
  pass "move and get use each form of the secret rule"
}

test_move_and_get_hide_each_form_that_the_review_names() {
  local key=personal/facts/vault text out number s
  s="kq$(random_text 5 0123456789)zm"
  new_move_world move-secret-review
  old_note vault "---\ntitle: Vault\npassword: ${s}100\nsecret: none\n---\n## Password\n\n${s}101\npassword:\n1. ${s}102\npassword:\n> ${s}103\n| user | password |\n|---|---|\n| root | ${s}104 |\n\npassword: none\n${s}105\ndbPassword=${s}106\nuserPassword: ${s}107\nclientSecret: ${s}108\naccess_key: ${s}109\npass: ${s}110\npasswords: ${s}111\nsenhas: ${s}112\na senha é: ${s}113\npassword (demo): ${s}114\nAuthorization: ${s}115\npassword -> ${s}116\n*Password*: ${s}117\n_password_: ${s}118\ntoken: 2000000 per day\nThe lamp uses pin: GPIO17.\n"
  for text in "$(context move "$key")" "$(context get "$key")"; do
    for number in $(seq 100 118); do
      assert_not_contains "$text" "$s$number" "the secret is shown: $number"
    done
    for out in "Vault" "secret: none" "token: 2000000 per day" "pin: GPIO17"; do
      assert_contains "$text" "$out" "normal text is not shown: $out"
    done
  done
  out=$(context get "$key" password) || fail "get of the field"
  assert_not_contains "$out" "${s}100" "get of a field shows the secret"
  assert_equals "none" "$(context get "$key" secret)" "get of a field without a value"
  pass "move and get hide each form that the review names"
}

fm_test_run \
  test_a_long_text_is_refused_before_the_secret_check \
  test_move_prints_no_refused_key_and_no_text_of_git \
  test_move_and_get_hide_each_form_that_the_review_names \
  test_move_and_get_use_each_form_of_the_secret_rule \
  test_move_keeps_the_reason_of_each_left_out_line \
  test_move_and_get_do_not_show_a_secret_of_an_old_note \
  test_import_gives_the_report_of_the_design \
  test_import_of_330_lines_adds_up \
  test_import_refuses_bad_lines_and_mappings \
  test_import_adds_evidence_and_closes_no_contradiction \
  test_a_stopped_import_is_repaired \
  test_move_gives_the_lines_of_the_design \
  test_each_form_of_an_old_note_moves_with_equal_counts \
  test_move_changes_nothing_on_a_refusal \
  test_move_joins_a_claim_that_is_in_the_store \
  test_move_keeps_each_link_of_a_claim \
  test_a_stopped_move_is_repaired \
  test_set_refuses_facts_and_decisions \
  test_find_in_1000_claims_is_fast
