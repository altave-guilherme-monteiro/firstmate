#!/usr/bin/env bash
# Claims of the context store: bin/fm-context.sh with bin/fm-context-claims.py.
# shellcheck source=tests/lib.sh
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_git_identity

TMP_ROOT=$(fm_test_tmproot fm-context-claims-tests)
PAIRS="$ROOT/tests/fixtures/fm-context-pairs.tsv"
CONTEXT="$ROOT/bin/fm-context.sh"
REAL_GIT=$(command -v git)
SUBJECT=personal/build-tools
CLAIMS_DIR=personal/claims/build-tools

new_world() {
  WORLD="$TMP_ROOT/$1"
  STORE="$WORLD/store"
  HOME_DIR="$WORLD/home"
  mkdir -p "$STORE" "$HOME_DIR/config"
  git -C "$STORE" init -q -b main
  git -C "$STORE" commit -q --allow-empty -m init
  configure "path=$STORE" scope=personal
  context set personal/subjects/build-tools title='Build tools' source=user || fail "cannot make the subject"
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

told() {
  local kind=$1 claim=$2
  shift 2
  context add "$SUBJECT" "kind=$kind" "claim=$claim" how=told origin=user "$@"
}

days_from_today() {
  python3 -c 'import datetime,sys; print(datetime.date.today()+datetime.timedelta(int(sys.argv[1])))' "$1"
}

write_note() {
  local key=$1 kind=$2 claim=$3 extra=$4 subject
  shift 4
  subject=${key%/*}
  subject=${subject##*/}
  mkdir -p "$STORE/${key%/*}"
  {
    printf '%s\n' --- "kind: $kind" "subject: $subject" "claim: $claim" "valid_from: 2026-01-01"
    [ -z "$extra" ] || printf '%s\n' "$extra"
    printf '%s\n' --- "$@"
  } > "$STORE/$key.md"
}

commit_store() {
  git -C "$STORE" add -A
  git -C "$STORE" commit -q -m hand
}

test_add_brief_and_get_show_the_design_examples() {
  local out
  new_world examples
  out=$(told decision 'The user chose plain text files because a database needs a server.') || fail "decision: $out"
  [ "$out" = "added personal/cad97ed9 confirmed: The user chose plain text files because a database needs a server." ] \
    || fail "decision line: $out"
  out=$(context add "$SUBJECT" kind=lesson how=told origin=task:lock-study/runs/2.log \
    claim='When the lock file is old, install again, because the build uses the lock file.' 2>/dev/null) || fail "lesson"
  [ "$out" = "added personal/f8a43532 reported: When the lock file is old, install again, because the build uses the lock file." ] \
    || fail "lesson line: $out"
  out=$(told question 'Does the packer support two targets?') || fail "question"
  [ "$out" = "added personal/60e3fea3 open: Does the packer support two targets?" ] || fail "question line: $out"
  out=$(context add "$SUBJECT" kind=fact claim='The packer keeps seven old outputs.' how=heard \
    origin=note:meeting-2026-12-20) || fail "heard fact"
  [ "$out" = "added personal/78336660 unverified: The packer keeps seven old outputs." ] || fail "heard line: $out"
  out=$(context add "$SUBJECT" kind=fact claim='The packer version of the demo project is 4.2.' how=told \
    origin=https://example.com/packer) || fail "told fact"
  [ "$out" = "added personal/c7d03b16 reported: The packer version of the demo project is 4.2." ] || fail "told line: $out"
  [ "$(commit_count)" = 7 ] || fail "each add must make one commit"
  [ -z "$(git -C "$STORE" status --porcelain)" ] || fail "add must leave a clean store"

  out=$(context brief "$SUBJECT") || fail "brief failed"
  [ "$out" = "personal/build-tools $(days_from_today 0): 5 claims
cad97ed9 confirmed: The user chose plain text files because a database needs a server.
c7d03b16 reported: The packer version of the demo project is 4.2.
f8a43532 reported: When the lock file is old, install again, because the build uses the lock file.
60e3fea3 open: Does the packer support two targets?
78336660 unverified: The packer keeps seven old outputs." ] || fail "brief"$'\n'"$out"

  out=$(context get personal/78336660) || fail "get of a short key failed"
  [ "$out" = "level: unverified
---
kind: fact
subject: build-tools
claim: The packer keeps seven old outputs.
valid_from: $(days_from_today 0)
review_by: $(days_from_today 30)
---
+ $(days_from_today 0) heard note:meeting-2026-12-20" ] || fail "get"$'\n'"$out"
  [ "$(context get "$CLAIMS_DIR/78336660")" = "$out" ] || fail "get of the full key must print the same"
  [ "$(context get personal/78336660 kind)" = fact ] || fail "get of one field of a claim"

  refuses "no claim with this id or key" "absent claim" get personal/00000000
  refuses "outside the scope" "claim of the other tenant" get work/00000000
  refuses "outside the scope" "brief of the other tenant" brief work/build-tools
  refuses "not in the list" "brief of an unknown subject" brief personal/tools
  pass "add, brief and get give the lines of the design"
}

LEVEL_ROWS=(
  'unverified unverified|+ 2026-01-01 heard note:a'
  'unverified unverified|+ 2026-01-01 heard note:a;+ 2026-01-02 heard https://example.org/a'
  'reported reported|+ 2026-01-01 heard note:a;+ 2026-01-02 told https://example.org/a'
  'reported reported|+ 2026-01-01 told https://example.com/a'
  'reported confirmed|+ 2026-01-01 told user'
  'reported reported|+ 2026-01-01 told https://example.com/a;+ 2026-01-02 told https://example.com:443/a?page=2#top'
  'reported reported|+ 2026-01-01 told task:lock-study/a.log;+ 2026-01-02 told task:lock-study/b.log'
  'reported reported|+ 2026-01-01 told note:list-1;+ 2026-01-02 told note:list-2'
  'confirmed confirmed|+ 2026-01-01 told https://example.com/a;+ 2026-01-02 told https://example.org/a'
  'confirmed confirmed|+ 2026-01-01 seen task:demo/a.log tool --version => 1'
  'disputed disputed|+ 2026-01-01 told https://example.com/a;- 2026-01-02 told https://example.org/b other value'
  'disputed disputed|+ 2026-01-01 seen task:demo/a.log tool => 1;- 2026-01-02 told https://example.org/b other value'
  'disputed disputed|+ 2026-01-01 told https://example.com/a;- 2026-01-02 told https://example.org/b other value;+ 2026-01-03 told https://example.net/c'
  'confirmed confirmed|+ 2026-01-01 told https://example.com/a;- 2026-01-02 told https://example.org/b other value;+ 2026-01-02 seen task:demo/a.log tool => 1'
  'confirmed confirmed|+ 2026-01-01 told https://example.com/a;- 2026-01-02 told https://example.org/b other value;+ 2026-01-03 told user'
  'reported confirmed|+ 2026-01-01 told user;- 2026-01-02 told https://example.org/b other value;+ 2026-01-03 told user'
  'disputed disputed|+ 2026-01-01 told https://example.com/a;- 2026-01-02 told https://example.org/b other value;+ 2026-01-03 seen task:demo/a.log tool => 1;- 2026-01-04 told https://example.org/b again'
  'disputed disputed|+ 2026-01-01 told https://example.com/a;- 2026-01-05 told https://example.org/b other value;+ 2026-01-03 told user'
  'disputed disputed|+ 2026-01-01 told https://example.com/a;- 2026-01-05 told https://example.org/b other value;+ 2026-01-03 seen task:demo/a.log tool => 1'
  'reported reported|+ 2026-01-01 told https://github.com/example/demo/blob/main/a.md;+ 2026-01-02 told https://github.com/example/demo/blob/1a2b3c4/a.md'
)

test_each_row_of_the_level_table() {
  local index row kind expected evidence lines id fact_brief decision_brief lesson_brief
  new_world levels
  for kind in fact decision lesson ended; do
    context set "personal/subjects/$kind" title="$kind" source=user || fail "subject $kind"
  done
  index=0
  for row in "${LEVEL_ROWS[@]}"; do
    index=$((index + 1))
    id=$(printf '%07d' "$index")
    evidence=${row#*|}
    IFS=';' read -r -a lines <<< "$evidence"
    write_note "personal/claims/fact/a$id" fact "Row $index is a fact." "" "${lines[@]}"
    write_note "personal/claims/decision/d$id" decision "Row $index is a choice because of a test." "" "${lines[@]}"
    write_note "personal/claims/lesson/b$id" lesson "Row $index is a lesson because of a test." "" "${lines[@]}"
    write_note "personal/claims/ended/e$id" fact "Row $index has ended." "ended: 2026-02-01 a$id" "${lines[@]}"
  done
  write_note personal/claims/fact/f0000000 question "Is this a question?" "" '+ 2026-01-01 told user'
  commit_store

  fact_brief=$(context brief personal/fact) || fail "brief of facts"
  decision_brief=$(context brief personal/decision) || fail "brief of decisions"
  lesson_brief=$(context brief personal/lesson) || fail "brief of lessons"
  index=0
  for row in "${LEVEL_ROWS[@]}"; do
    index=$((index + 1))
    id=$(printf '%07d' "$index")
    expected=${row%%|*}
    assert_contains "$fact_brief" "a$id ${expected% *}: Row $index " "row $index as a fact: ${row#*|}"
    assert_contains "$lesson_brief" "b$id ${expected% *}: Row $index " "row $index as a lesson: ${row#*|}"
    assert_contains "$decision_brief" "d$id ${expected#* }: Row $index " "row $index as a decision: ${row#*|}"
    assert_contains "$(context get "personal/claims/ended/e$id")" "level: replaced" "row $index with ended"
  done
  assert_contains "$(context get personal/claims/fact/f0000000)" "level: open" "a question has the word open"
  assert_contains "$(context brief personal/ended)" ": 0 claims" "brief hides an ended claim"

  write_note personal/claims/fact/c0000000 fact "The new value is here." "replaces: a0000001" '+ 2026-01-01 told user'
  commit_store
  assert_contains "$(context get personal/claims/fact/a0000001)" "level: replaced" "a claim named in replaces is replaced"
  assert_not_contains "$(context brief personal/fact)" "a0000001 " "brief hides a replaced claim"
  pass "each row of the level table gives its level"
}

test_add_refuses_an_equal_claim() {
  new_world equal
  told fact 'The packer version of the demo project is 4.2.' >/dev/null || fail "seed"
  refuses "already in the store" "the same text" add "$SUBJECT" kind=fact how=told origin=https://example.org/a \
    claim='The packer version of the demo project is 4.2.'
  refuses "personal/c7d03b16 reported" "other case, accents and punctuation" add "$SUBJECT" kind=fact how=told origin=user \
    claim='the PACKER vérsion, of the demo project is 4.2!'

  write_note "$CLAIMS_DIR/aaaaaaaa" fact "The packer version of the demo project is 5.0." "replaces: c7d03b16" '+ 2026-01-01 told user'
  commit_store
  refuses "was this claim, and it is replaced" "a replaced claim" add "$SUBJECT" kind=fact how=told origin=user \
    claim='The packer version of the demo project is 4.2.'

  write_note "$CLAIMS_DIR/c7d03b16" fact "A hand changed the words of this claim." "" '+ 2026-01-01 told user'
  commit_store
  refuses "in use by a different claim" "a key with other words" add "$SUBJECT" kind=fact how=told origin=user \
    claim='The packer version of the demo project is 4.2.'
  pass "add refuses an equal claim and a key that is in use"
}

SIMILAR_REFUSAL='fm-context: similar claims exist; confirm, contradict or replace one, or give different="<id>: <reason>" for each'

test_add_refuses_a_similar_claim() {
  local out
  new_world similar
  told fact 'The packer version of the demo project is 4.2.' >/dev/null || fail "seed"
  out=$(context add "$SUBJECT" kind=fact claim='The demo project uses packer version 4.2.' how=told \
    origin=https://example.org/notes 2>&1) && fail "a similar claim must be refused"
  [ "$out" = "$SIMILAR_REFUSAL
  personal/c7d03b16 reported: The packer version of the demo project is 4.2." ] || fail "similar refusal"$'\n'"$out"

  new_world different
  context add "$SUBJECT" kind=fact how=seen origin=task:demo-build/v5.log note='packer --version => 5.0.1' \
    claim='The packer version of the demo project is 5.0.' >/dev/null 2>&1 || fail "seed"
  refuses "personal/193810ec confirmed: The packer version of the demo project is 5.0." "a changed value" \
    add "$SUBJECT" kind=fact how=told origin=user claim='The packer version of the test project is 5.0.'
  refuses 'different needs "<id>: <reason of three words or more>"' "a short reason" add "$SUBJECT" kind=fact \
    how=told origin=user different='193810ec: other project' claim='The packer version of the test project is 5.0.'
  refuses "different names a claim that is not similar" "an id that was not printed" add "$SUBJECT" kind=fact \
    how=told origin=user different='193810ec: the test project is separate|00000000: it is not the same' \
    claim='The packer version of the test project is 5.0.'
  refuses "possible secret" "a secret in a reason" add "$SUBJECT" kind=fact how=told origin=user \
    different="193810ec: the pin is 4821 here" claim='The packer version of the test project is 5.0.'
  refuses "already in the store" "different cannot pass an equal claim" add "$SUBJECT" kind=fact how=told \
    origin=user different='193810ec: the test project is separate' claim='The packer version of the demo project is 5.0!'

  out=$(told fact 'The packer version of the test project is 5.0.' \
    different='193810ec: the test project is a separate project') || fail "different: $out"
  [ "$out" = "added personal/e1e467aa reported: The packer version of the test project is 5.0." ] || fail "$out"
  assert_contains "$(context get personal/e1e467aa)" \
    "~ $(days_from_today 0) 193810ec the test project is a separate project" "the note keeps the reason"
  refuses "personal/e1e467aa" "each similar claim is named" add "$SUBJECT" kind=fact how=told origin=user \
    different='193810ec: the old project is separate' claim='The packer version of the old project is 5.0.'
  told fact 'The packer version of the old project is 5.0.' \
    different='193810ec: the old project is separate|e1e467aa: the old project is separate' >/dev/null \
    || fail "two named claims"
  pass "add refuses a similar claim, and different names each one with a reason"
}

PAIR_ERROR_LIMITS=('first 0 1' 'second 1 1' 'third 0 1' 'reviewer 3 7' 'cross 5 0')

test_the_invented_pairs_give_no_more_errors_than_the_design() {
  local set label first second index kind out results limit missed false_hits max_missed max_false
  new_world pairs
  index=0
  while IFS=$'\t' read -r set label first second; do
    index=$((index + 1))
    kind=fact
    [[ $first != *'?' ]] || kind=question
    printf '%s\n' --- 'source: user' --- > "$STORE/personal/subjects/p$index.md"
    write_note "personal/claims/p$index/$(printf '%08d' "$index")" "$kind" "$first" "" '+ 2026-01-01 told user'
  done < "$PAIRS"
  commit_store
  results="$WORLD/results"
  index=0
  while IFS=$'\t' read -r set label first second; do
    index=$((index + 1))
    kind=fact
    [[ $second != *'?' ]] || kind=question
    if out=$(context add "personal/p$index" "kind=$kind" "claim=$second" how=told origin=user 2>&1); then
      printf '%s %s accepted\n' "$set" "$label"
    else
      case "$out" in
        *'similar claims exist'* | *'already in the store'*) printf '%s %s refused\n' "$set" "$label" ;;
        *) fail "pair $index: $out" ;;
      esac
    fi
  done < "$PAIRS" > "$results"
  [ "$(wc -l < "$results")" = 177 ] || fail "the test needs 177 pairs: $(tail -n 3 "$results")"
  for limit in "${PAIR_ERROR_LIMITS[@]}"; do
    read -r set max_missed max_false <<< "$limit"
    missed=$(awk -v set="$set" '$1 == set && $2 != "diff" && $3 == "accepted"' "$results" | wc -l)
    false_hits=$(awk -v set="$set" '$1 == set && $2 == "diff" && $3 == "refused"' "$results" | wc -l)
    [ "$missed" -le "$max_missed" ] || fail "$set: $missed missed, at most $max_missed"
    [ "$false_hits" -le "$max_false" ] || fail "$set: $false_hits false hits, at most $max_false"
    printf '# %s: %s missed, %s false hits\n' "$set" "$missed" "$false_hits"
  done
  pass "the invented pairs give no more errors than the design states"
}

test_find_gives_the_lines_of_the_design() {
  local out first second
  new_world find
  write_note "$CLAIMS_DIR/c7d03b16" fact 'The packer version of the demo project is 4.2.' \
    "ended: 2026-12-23 193810ec" '+ 2026-01-01 told user'
  commit_store
  context add "$SUBJECT" kind=fact how=seen origin=task:demo-build/v5.log note='packer --version => 5.0.1' \
    claim='The packer version of the demo project is 5.0.' >/dev/null 2>&1 || fail "5.0"
  told question 'Does the packer support two targets?' >/dev/null || fail "question"
  context add "$SUBJECT" kind=fact how=heard origin=note:list claim='The packer keeps seven old outputs.' >/dev/null \
    || fail "heard"
  first='193810ec confirmed: The packer version of the demo project is 5.0. [build-tools]'
  second='60e3fea3 open: Does the packer support two targets? [build-tools]'
  out=$(context find personal packer version limit=70) || fail "find"
  [ "$out" = "$first
$second
1 more; use other words or a higher limit" ] || fail "find"$'\n'"$out"
  out=$(context find personal packer version limit=70 replaced=yes) || fail "find replaced"
  [ "$out" = "$first
c7d03b16 replaced: The packer version of the demo project is 4.2. [build-tools]
2 more; use other words or a higher limit" ] || fail "find replaced"$'\n'"$out"
  assert_not_contains "$(context find personal packer)" "c7d03b16" "find hides a replaced claim"
  assert_contains "$(context find personal tools)" "[build-tools]" "the subject name is searched"
  out=$(context find personal zebra) || fail "find without a match"
  [ -z "$out" ] || fail "no match prints nothing: $out"

  context add "$SUBJECT" kind=fact how=heard origin=note:old-list review_by=2026-01-01 \
    claim='The linter has a dark mode.' >/dev/null || fail "old doubt"
  out=$(context find personal dark mode) || fail "find hidden"
  [ "$out" = "hidden unverified claims past the review date: 1; use replaced=yes" ] || fail "$out"
  assert_contains "$(context find personal dark mode replaced=yes)" \
    "unverified (review 2026-01-01): The linter has a dark mode. [build-tools]" "replaced=yes shows a hidden claim"

  refuses "outside the scope" "find in the other tenant" find work packer
  refuses "one or more words" "find without a word" find personal limit=60
  refuses "limit must be a number of tokens" "find with a bad limit" find personal packer limit=x
  refuses "replaced takes only yes" "find with a bad replaced" find personal packer replaced=no
  refuses "unknown field; the fields are: " "find with an unknown field" find personal packer colour=blue
  pass "find gives the lines of the design"
}

repeat() {
  local text='' index
  for ((index = 0; index < $2; index++)); do text+=$1; done
  printf '%s' "$text"
}

random_text() {
  local alphabet=$2 text='' index
  for ((index = 0; index < $1; index++)); do text+=${alphabet:RANDOM % ${#alphabet}:1}; done
  printf '%s' "$text"
}

test_add_refuses_a_bad_form() {
  local long_claim label
  new_world form
  long_claim="The demo $(repeat 'very ' 40)"
  long_claim="${long_claim:0:199}."
  [ "${#long_claim}" = 200 ] || fail "the test needs 200 characters: ${#long_claim}"
  told fact "$long_claim" >/dev/null || fail "200 characters must be accepted"
  refuses "200 is the limit" "201 characters" add "$SUBJECT" kind=fact how=told origin=user "claim=A$long_claim"

  refuses 'a decision gives its reason with "because"' "decision without a reason" \
    add "$SUBJECT" kind=decision how=told origin=user claim='The user chose plain text files.'
  refuses 'a decision gives its reason' "decision of a task without a reason" \
    add "$SUBJECT" kind=decision how=told origin=task:gate-study/report.md claim='The user chose plain text files.'
  refuses 'a lesson has the form "When X, do Y, because Z"' "lesson without the form" \
    add "$SUBJECT" kind=lesson how=told origin=user claim='Keep the lock file new.'
  refuses 'only a question, ends with "?"' "question without ?" \
    add "$SUBJECT" kind=question how=told origin=user claim='The packer supports two targets.'
  refuses 'only a question, ends with "?"' "fact with ?" \
    add "$SUBJECT" kind=fact how=told origin=user claim='Does the packer support two targets?'
  for label in 'The packer is fast. It is small.' 'The packer is fast; it is small.' 'Is the packer fast? It is small.'; do
    refuses "two sentences" "$label" add "$SUBJECT" kind=fact how=told origin=user "claim=$label"
  done
  refuses "not a sentence" "empty claim" add "$SUBJECT" kind=fact how=told origin=user claim=
  refuses "not a sentence" "no claim" add "$SUBJECT" kind=fact how=told origin=user
  refuses "kind must be one of" "unknown kind" add "$SUBJECT" kind=idea how=told origin=user claim='The packer is fast.'
  refuses "how must be one of" "unknown how" add "$SUBJECT" kind=fact how=guess origin=user claim='The packer is fast.'
  refuses "no valid origin; use user" "no origin" add "$SUBJECT" kind=fact how=told claim='The packer has a cache folder.'
  for label in /etc/demo agent task:x//etc/demo task:x/../../y 'note:Bad Label' http://example.com/a; do
    refuses "no valid origin" "origin $label" add "$SUBJECT" kind=fact how=told "origin=$label" claim='The packer is fast.'
  done
  refuses "seen needs" "seen from the user" add "$SUBJECT" kind=fact how=seen origin=user \
    note='tool => 1' claim='The packer is fast.'
  refuses "seen needs" "seen without a result" add "$SUBJECT" kind=fact how=seen origin=task:demo/a.log \
    claim='The packer is fast.'
  refuses "not in the list of this tenant" "unknown subject" add personal/tools kind=fact how=told origin=user claim='The packer is fast.'
  refuses "not in the list" "subject below the list" add "$SUBJECT/x" kind=fact how=told origin=user claim='The packer is fast.'
  refuses "outside the scope 'personal'" "other tenant" add work/build-tools kind=fact how=told origin=user claim='The packer is fast.'
  refuses "date is in the future" "future date" add "$SUBJECT" kind=fact how=told origin=user \
    "date=$(days_from_today 1)" claim='The packer is fast.'
  refuses "valid_from is in the future" "future valid_from" add "$SUBJECT" kind=fact how=told origin=user \
    "valid_from=$(days_from_today 1)" claim='The packer is fast.'
  refuses "valid_from is not a date" "bad valid_from" add "$SUBJECT" kind=fact how=told origin=user \
    valid_from=20260101 claim='The packer is fast.'
  refuses "review_by is not a date" "bad review_by" add "$SUBJECT" kind=fact how=told origin=user \
    review_by=2026-02-30 claim='The packer is fast.'
  refuses "unknown field; the fields are: " "an unknown field" add "$SUBJECT" kind=fact how=told origin=user \
    colour=x claim='The packer is fast.'
  refuses "two times" "a repeated field" add "$SUBJECT" kind=fact kind=fact how=told origin=user claim='The packer is fast.'
  refuses "name=value" "an argument without =" add "$SUBJECT" kind=fact how=told origin=user 'The packer is fast.'
  refuses "control or direction" "tab" add "$SUBJECT" kind=fact how=told origin=user claim=$'The packer\tis fast.'
  refuses "control or direction" "new line" add "$SUBJECT" kind=fact how=told origin=user claim=$'The packer is\n---\nfast.'
  refuses "control or direction" "direction character" add "$SUBJECT" kind=fact how=told origin=user \
    "claim=The packer is $(printf '\xe2\x80\xae') fast."
  refuses "control or direction" "bytes that are not UTF-8" add "$SUBJECT" kind=fact how=told origin=user \
    "claim=The packer is $(printf '\xff') fast."
  told fact 'The packer reads a list, e.g. the demo list.' >/dev/null || fail "an abbreviation is not a second sentence"
  told fact 'The packer version of the demo project is 4.2.' valid_from=2026-01-01 >/dev/null || fail "past date"
  pass "add refuses each bad form with an unchanged store"
}

refuses_secret() {
  local label=$1 hidden=$2 out
  shift 2
  refuses "possible secret" "$label" add "$SUBJECT" kind=fact how=told "$@"
  out=$(context add "$SUBJECT" kind=fact how=told "$@" 2>&1)
  assert_contains "$out" "the text is not shown" "$label: message"
  assert_not_contains "$out" "$hidden" "$label: the secret must not be shown"
}

test_add_refuses_a_possible_secret() {
  local word name token pin long header index
  local lower=abcdefghijklmnopqrstuvwxyz upper=ABCDEFGHIJKLMNOPQRSTUVWXYZ digits=0123456789
  new_world secrets
  word="kq$(random_text 6 "$digits")zm"
  for name in DB_PASSWORD PASSWORD_PROD APP_SECRET_KEY api_token senha; do
    refuses_secret "name $name" "$word" origin=user "claim=The demo sets $name=$word in the file."
  done
  pin=$(random_text 4 "$digits")
  refuses_secret "PIN with is" "$pin" origin=user "claim=The PIN of the packer is $pin now."
  long=$(random_text 16 "$lower")
  refuses_secret "long value after a colon" "$long" origin=user "claim=The registry password: $long is in use."
  ssh-keygen -q -t ed25519 -N '' -C '' -f "$TMP_ROOT/throwaway-key" || fail "cannot make a throwaway key"
  header=$(head -n 1 "$TMP_ROOT/throwaway-key")
  refuses_secret "private key" "BEGIN" origin=user "claim=The file starts with $header today."
  for index in PEM PKCS8; do
    ssh-keygen -q -t rsa -b 2048 -m "$index" -N '' -C '' -f "$TMP_ROOT/key-$index" || fail "cannot make a $index key"
    header=$(head -n 1 "$TMP_ROOT/key-$index")
    refuses_secret "private key in $index form" "BEGIN" origin=user "claim=The file starts with $header today."
  done
  for token in "AKIA$(random_text 16 "$upper")" "ghp_$(random_text 36 "$lower")" \
    "github_pat_$(random_text 30 "$lower")" "glpat-$(random_text 20 "$lower")" "xoxb-$(random_text 12 "$digits")" \
    "sk-$(random_text 24 "$lower")" "AIza$(random_text 35 "$lower")" \
    "eyJ$(random_text 10 "$lower").$(random_text 10 "$lower").$(random_text 10 "$lower")"; do
    refuses_secret "known token ${token:0:4}" "$token" origin=user "claim=The demo uses $token for the registry."
  done
  token=''
  for index in $(seq 1 9); do
    token+="$(random_text 1 "$lower")$(random_text 1 "$upper")$(random_text 1 "$digits")"
  done
  refuses_secret "long random text" "$token" origin=user "claim=The demo uses $token for the registry."
  refuses_secret "secret in the origin" "$word" "origin=https://example.com/a?token=$word" claim='The packer is fast.'
  refuses_secret "secret in the note" "$word" origin=user "note=senha: $word" claim='The packer is fast.'
  refuses "possible secret" "secret as a subject" add "personal/DB_PASSWORD=$word" kind=fact how=told origin=user claim='The packer is fast.'
  told fact 'The password of the demo registry is in the secret manager.' >/dev/null || fail "the place of a secret is correct"
  pass "add refuses a possible secret and does not show it"
}

test_add_marks_a_missing_reason_and_a_missing_origin() {
  local out err
  new_world reasons
  out=$(context add "$SUBJECT" kind=lesson how=told origin=task:gate-study/report.md \
    claim='Do not start two builds at the same time.' 2>"$WORLD/err") || fail "lesson of a task"
  err=$(cat "$WORLD/err")
  [ "$out" = "added personal/518878d9 reported (reason unknown): Do not start two builds at the same time." ] || fail "$out"
  [ "$err" = "the origin is not in this home: task:gate-study/report.md" ] || fail "missing origin line: $err"
  mkdir -p "$HOME_DIR/data/lock-study/runs"
  : > "$HOME_DIR/data/lock-study/runs/2.log"
  out=$(context add "$SUBJECT" kind=fact how=seen origin=task:lock-study/runs/2.log note='tool => 1' \
    claim='The tool of the demo is at version 1.' 2>&1) || fail "seen: $out"
  assert_contains "$out" " confirmed: " "a direct check gives confirmed"
  assert_not_contains "$out" "not in this home" "a present origin prints no line"
  pass "add marks a reason that is unknown and reports an origin that is absent"
}

test_brief_hides_old_unverified_claims() {
  local out
  new_world hidden
  context add "$SUBJECT" kind=fact how=heard origin=note:old-list review_by=2026-01-01 \
    claim='The linter has a dark mode.' >/dev/null || fail "heard with a past date"
  out=$(context brief "$SUBJECT") || fail "brief"
  [ "$out" = "personal/build-tools $(days_from_today 0): 0 claims
hidden unverified claims past the review date: 1" ] || fail "$out"
  write_note "$CLAIMS_DIR/aaaaaaaa" fact "The linter reads the demo rules." "review_by: 2026-01-01" '+ 2026-01-01 told user'
  write_note "$CLAIMS_DIR/bbbbbbbb" fact "The linter is small." "review_by: $(days_from_today 0)" '+ 2026-01-01 heard note:a'
  printf 'text\n' > "$STORE/$CLAIMS_DIR/cccccccc.md"
  commit_store
  out=$(context brief "$SUBJECT") || fail "brief with a damaged note"
  [ "$out" = "personal/build-tools $(days_from_today 0): 2 claims
aaaaaaaa reported (review 2026-01-01): The linter reads the demo rules.
bbbbbbbb unverified: The linter is small.
damaged note: $CLAIMS_DIR/cccccccc
hidden unverified claims past the review date: 1" ] || fail "$out"
  refuses "damaged" "add in a damaged subject" add "$SUBJECT" kind=fact how=told origin=user claim='The packer is fast.'
  refuses "damaged note" "get of a damaged claim" get personal/cccccccc
  pass "brief hides old unverified claims, counts them and names damaged notes"
}

test_brief_of_thirty_claims_is_small() {
  local index claim out bytes
  new_world size
  for index in $(seq 1 30); do
    claim="Item $index of the demo project keeps its build settings in the shared configuration folder."
    if [ "$index" -le 5 ]; then
      claim="Item $index of the demo project $(repeat 'keeps its old settings ' 8)"
      claim="${claim:0:199}."
      [ "${#claim}" = 200 ] || fail "a long claim needs 200 characters: ${#claim}"
    fi
    write_note "$CLAIMS_DIR/$(printf '%08d' "$index")" fact "$claim" "" '+ 2026-01-01 told user'
  done
  for index in 31 32; do
    write_note "$CLAIMS_DIR/000000$index" fact "Old doubt $index is here." "review_by: 2026-01-01" '+ 2026-01-01 heard note:a'
  done
  commit_store
  out=$(context brief "$SUBJECT") || fail "brief"
  bytes=$(printf '%s\n' "$out" | wc -c)
  assert_contains "$out" ": 30 claims" "30 claims"
  assert_not_contains "$out" " more; " "30 usual claims need no cut"
  [ "$(printf '%s\n' "$out" | wc -l)" = 32 ] || fail "header, 30 claims and the hidden line"
  [ "$bytes" -lt 4500 ] || fail "the brief has $bytes bytes"
  [ "$(printf '%s\n' "$out" | tail -n 1)" = "hidden unverified claims past the review date: 2" ] || fail "last line"
  pass "a brief of 30 claims has $bytes bytes and ends with the hidden number"
}

tokens_of() {
  printf '%s\n' "$1" | LC_ALL=C awk '{ total += int(length($0) / 3) + 1 } END { print total }'
}

claim_lines_of() {
  printf '%s\n' "$1" | grep -E '^[0-9a-f]{8} '
}

assert_cut_brief() {
  local out=$1 limit=$2 label=$3 shown more
  [ "$(tokens_of "$out")" -le "$limit" ] || fail "$label: $(tokens_of "$out") tokens are above $limit"
  shown=$(claim_lines_of "$out" | wc -l)
  more=$(printf '%s\n' "$out" | sed -n 's/^\([0-9]*\) more; use a higher limit$/\1/p')
  [ "$((shown + ${more:-0}))" = 300 ] || fail "$label: $shown shown and ${more:-no} more are not 300"
  [ "$(printf '%s\n' "$out" | tail -n 1)" = "hidden unverified claims past the review date: 1" ] || fail "$label: last line"
}

test_brief_stays_below_its_limit() {
  local index out disputed
  new_world limit
  for index in $(seq 1 295); do
    write_note "$CLAIMS_DIR/$(printf '%08d' "$index")" fact "Item $index of the demo keeps its value." "" \
      '+ 2026-01-01 told user'
  done
  for index in 1 2 3 4 5; do
    write_note "$CLAIMS_DIR/f000000$index" fact "Disputed item $index of the demo keeps its value." "" \
      '+ 2026-01-01 told user' '- 2026-01-02 told note:a other value'
  done
  write_note "$CLAIMS_DIR/eeeeeeee" fact "An old doubt is here." "review_by: 2026-01-01" '+ 2026-01-01 heard note:a'
  commit_store

  out=$(context brief "$SUBJECT") || fail "brief"
  assert_contains "$out" ": 300 claims" "the header counts all claims that are not hidden"
  assert_cut_brief "$out" 1500 "the default limit"
  disputed=$(claim_lines_of "$out" | head -n 5 | grep -c ' disputed: ')
  [ "$disputed" = 5 ] || fail "the disputed claims must come first: $disputed"

  out=$(context brief "$SUBJECT" limit=200) || fail "brief with a limit"
  assert_cut_brief "$out" 200 "a small limit"
  [ "$(claim_lines_of "$out" | grep -c ' disputed: ')" = 5 ] || fail "a small limit keeps the disputed claims"

  out=$(context brief "$SUBJECT" limit=100000) || fail "brief with a large limit"
  assert_not_contains "$out" " more; " "a large limit cuts nothing"
  refuses "limit must be a number of tokens" "a bad limit" brief "$SUBJECT" limit=0
  refuses "limit must be a number of tokens" "a limit that is no number" brief "$SUBJECT" limit=many
  refuses "unknown field; the fields are: " "a field of find" brief "$SUBJECT" replaced=yes
  pass "brief stays below its limit, counts the rest and shows disputed claims first"
}

other_writer_changes() {
  mkdir -p "$STORE/personal/items"
  printf -- '---\nsource: other\n---\n' > "$STORE/personal/items/untracked.md"
  printf -- '---\nsource: other\n---\n' > "$STORE/personal/items/staged.md"
  git -C "$STORE" add -- personal/items/staged.md
}

assert_other_writer_stays_out() {
  local status
  status=$(git -C "$STORE" status --porcelain --untracked-files=all)
  [ "$status" = $'A  personal/items/staged.md\n?? personal/items/untracked.md' ] \
    || fail "$1: the files of another writer must stay out of the commit: $status"
}

stop_at() {
  local git_command=$1
  shift
  mkdir -p "$WORLD/stop"
  printf '%s\n' '#!/usr/bin/env bash' \
    "for arg in \"\$@\"; do [ \"\$arg\" != \"$git_command\" ] || { kill -9 \"\$PPID\"; exit 1; }; done" \
    "exec \"$REAL_GIT\" \"\$@\"" > "$WORLD/stop/git"
  chmod +x "$WORLD/stop/git"
  PATH="$WORLD/stop:$PATH" context "$@"
}

test_a_stop_before_the_commit_is_repaired() {
  local at out claim='The packer is small today.'
  for at in add commit; do
    new_world "stop-$at"
    other_writer_changes
    stop_at "$at" add "$SUBJECT" kind=fact how=told origin=user "claim=$claim" >/dev/null 2>&1 \
      && fail "the stopped write must not succeed"
    [ "$(commit_count)" = 2 ] || fail "a stopped write makes no commit"
    [ -n "$(git -C "$STORE" status --porcelain --untracked-files=all -- "$CLAIMS_DIR")" ] \
      || fail "the stop must come after the file"

    out=$(told fact "$claim" 2>&1) || fail "the next write after a stop at $at: $out"
    assert_contains "$out" "an earlier write was interrupted" "stop at $at prints one line"
    assert_contains "$out" "added personal/" "stop at $at: the write continues"
    [ "$(commit_count)" = 3 ] || fail "the repair and the write make one commit"
    assert_other_writer_stays_out "stop at $at"
  done

  new_world stop-set
  stop_at commit add "$SUBJECT" kind=fact how=told origin=user "claim=$claim" >/dev/null 2>&1
  out=$(context set personal/items/next source=user 2>&1) || fail "set after a stop: $out"
  assert_contains "$out" "an earlier write was interrupted" "set repairs too"
  [ -z "$(git -C "$STORE" status --porcelain --untracked-files=all)" ] || fail "set must leave a clean store"
  assert_contains "$(context brief "$SUBJECT")" ": 0 claims" "the stopped claim is gone"
  pass "a stop between the file and the commit is repaired by the next write"
}

test_a_lock_of_git_stops_the_repair_with_one_line() {
  local lock out rc claim='The packer is small today.'
  new_world stop-lock
  stop_at commit add "$SUBJECT" kind=fact how=told origin=user "claim=$claim" >/dev/null 2>&1
  lock="$STORE/.git/index.lock"
  : > "$lock"
  touch -d '2 days ago' "$lock"
  out=$(told fact "$claim" 2>&1)
  rc=$?
  expect_code 1 "$rc" "add with a lock of Git"
  assert_contains "$out" \
    ".git/index.lock blocks the repair of an interrupted write; remove this file only when no git command runs on the store" \
    "the line names the file and the condition"
  [ "$(printf '%s\n' "$out" | wc -l)" = 1 ] || fail "one line: $out"
  refuses "index.lock blocks the repair" "set with a lock of Git" set personal/items/next source=user
  [ -e "$lock" ] || fail "no program removes the lock of Git"
  rm "$lock"
  out=$(told fact "$claim" 2>&1) || fail "the write after the removal: $out"
  assert_contains "$out" "an earlier write was interrupted" "the repair runs after the removal"
  pass "a lock of Git stops the repair with one line, and no program removes it"
}

test_add_refuses_a_named_secret_with_a_slash() {
  local value name separator index sentence
  new_world secret-slash
  value="Kq$(random_text 3 0123456789)/zM$(random_text 8 0123456789)"
  for name in DB_PASSWORD password senha token "api key"; do
    for separator in '=' ': ' ' is ' ' '; do
      refuses_secret "slash value: $name$separator" "$value" origin=user "claim=The demo has $name$separator$value"
    done
  done

  index=0
  for sentence in 'The password of the demo registry is in the secret manager.' \
    'The token is in config/tokens/demo1.json now.' \
    'The secret is at docs/Team/readme1.md now.' \
    'The password: see docs/access/page2.md' \
    'The API key is stored in vault/kv/demo2 now.' \
    'The token file is /etc/demo/token1 on the host.' \
    'The token docs/api/v2.md explains the login.' \
    'A senha esta em docs/acesso/v2.md agora.' \
    'The password policy is in https://example.com/Docs/Rules1 now.' \
    'The token limit is 1500/3000 for a brief.'; do
    index=$((index + 1))
    new_world "place-$index"
    told fact "$sentence" >/dev/null || fail "a place only must pass: $sentence"
  done
  pass "add refuses a named secret with a slash, and accepts a sentence that only names a place"
}

OLD_PACKER='The packer version of the demo project is 4.2.'
NEW_PACKER='The packer version of the demo project is 5.0.'
CACHE_CLAIM='The cache of the builder is on the disk.'
NIGHT_CLAIM='Tests run on the demo server each night.'

key_of() {
  local out
  out=$(context add "$SUBJECT" "$@" 2>/dev/null) || fail "seed: $*"
  out=${out#added }
  printf '%s\n' "${out%% *}"
}

checked() {
  context "$@" how=seen origin=https://example.com/check note='check => result'
}

test_confirm_and_contradict_change_the_level() {
  local out key=personal/c7d03b16
  new_world evidence-commands
  key_of kind=fact "claim=$OLD_PACKER" how=told origin=https://example.com/packer >/dev/null
  refuses "https://example.com/packer is already a source of $key; it is one source" "the same page" \
    confirm "$key" how=told origin='https://example.com/packer?page=2'
  out=$(context confirm "$key" how=told origin=https://example.org/notes) || fail "confirm"
  [ "$out" = "$key reported -> confirmed" ] || fail "$out"
  refuses "a contradiction needs how=seen or how=told, and a note" "a contradiction without a note" \
    contradict "$key" how=told origin=https://example.com/news
  refuses "a contradiction needs how=seen or how=told, and a note" "a doubt that was only heard" \
    contradict "$key" how=heard origin=note:list note='Version 5.0 was named'
  out=$(context contradict "$key" how=told origin=https://example.com/news note='The news page gives version 5.0') \
    || fail "contradict"
  [ "$out" = "$key confirmed -> disputed" ] || fail "$out"
  refuses "already a source" "the same source cannot contradict two times" \
    contradict "$key" how=told origin=https://example.com/news note='It says so again'
  out=$(context confirm "$key" how=told origin=https://example.com/packer) || fail "the same source confirms again"
  [ "$out" = "$key disputed -> disputed" ] || fail "$out"
  out=$(context confirm "$key" how=told origin=user date=2026-01-01) || fail "an old word"
  [ "$out" = "$key disputed -> disputed" ] || fail "an old date closes nothing: $out"
  out=$(context confirm "$key" how=told origin=user) || fail "the word of the user"
  [ "$out" = "$key disputed -> confirmed" ] || fail "$out"

  refuses "no claim with this id or key" "an absent claim" confirm personal/00000000 how=told origin=user
  refuses "outside the scope" "the other tenant" confirm work/c7d03b16 how=told origin=user
  refuses "unknown field; the fields are: " "confirm takes no claim" confirm "$key" how=told origin=user claim=x
  refuses "possible secret" "a secret in the note of a contradiction" \
    contradict "$key" how=told origin=user note="senha: kq$(repeat 7 3)zm"

  key=$(key_of kind=fact claim='The linter has a dark mode.' how=heard origin=note:old-list)
  context confirm "$key" how=heard origin=https://example.com/forum >/dev/null || fail "heard"
  assert_contains "$(context get "$key")" "review_by" "heard keeps the review date"
  out=$(context confirm "$key" how=told origin=https://example.com/lint) || fail "told"
  [ "$out" = "$key unverified -> reported" ] || fail "$out"
  assert_not_contains "$(context get "$key")" "review_by" "told removes the review date"

  key=$(key_of kind=question claim='Does the packer support two targets?' how=told origin=user)
  refuses "$key is a question; replace it with its answer" "confirm of a question" \
    confirm "$key" how=told origin=https://example.com/a
  refuses "$key is a question" "contradiction of a question" \
    contradict "$key" how=told origin=https://example.com/a note='It does not'
  out=$(context replace "$key" kind=fact claim='The packer supports two targets.' how=told origin=user) \
    || fail "an answer"
  assert_contains "$out" "$key replaced by personal/" "an answer replaces its question"
  pass "confirm and contradict add one line and change the level"
}

test_replace_keeps_the_old_value_out_of_the_views() {
  local out key=personal/c7d03b16 next=personal/193810ec old_note revived today
  today=$(days_from_today 0)
  new_world replaced
  key_of kind=fact "claim=$OLD_PACKER" how=told origin=https://example.com/packer >/dev/null
  context contradict "$key" how=told origin=https://example.com/news note='The news page gives version 5.0' \
    >/dev/null || fail "contradict"
  refuses "seen needs a task: or https: origin" "seen without a result" \
    replace "$key" "claim=$NEW_PACKER" how=seen origin=task:demo-build/v5.log
  refuses "$key is disputed; replace needs how=seen, or how=told origin=user, not older than the contradiction" \
    "a disputed claim and a note" replace "$key" "claim=$NEW_PACKER" how=told origin=note:list
  refuses "is disputed; replace needs" "an old word of the user" \
    replace "$key" "claim=$NEW_PACKER" how=told origin=user date=2026-01-01
  refuses "replace needs how=seen or how=told; write a doubt as a question" "heard" \
    replace "$key" "claim=$NEW_PACKER" how=heard origin=note:list
  refuses "the new claim is the same as the old claim" "equal words" \
    replace "$key" claim='The packer version of the demo project is 4.2!' how=told origin=user
  refuses "two sentences" "the rules of add" replace "$key" claim='It is 5.0. It is new.' how=told origin=user

  out=$(context replace "$key" "claim=$NEW_PACKER" how=seen origin=task:demo-build/v5.log \
    note='packer --version => 5.0.1' 2>/dev/null) || fail "replace"
  [ "$out" = "$key replaced by $next confirmed: $NEW_PACKER" ] || fail "$out"
  assert_contains "$(context get "$key")" "level: replaced" "the old claim"
  assert_contains "$(context get "$key")" "ended: $today 193810ec" "the old note names its successor"
  assert_contains "$(context get "$next")" "replaces: c7d03b16" "the new note names the old claim"
  assert_not_contains "$(context brief "$SUBJECT")" "4.2" "brief"
  assert_not_contains "$(context find personal packer version)" "4.2" "find"
  refuses "$key is replaced ($today 193810ec)" "confirm of a replaced claim" confirm "$key" how=told origin=user
  refuses "$key is replaced" "contradiction of a replaced claim" \
    contradict "$key" how=told origin=user note='It is different'
  refuses "$key is replaced" "replace of a replaced claim" replace "$key" "claim=$CACHE_CLAIM" how=told origin=user
  refuses "$key was this claim, and it is replaced ($today 193810ec); use replace on the current claim" \
    "add of the old value" add "$SUBJECT" kind=fact "claim=$OLD_PACKER" how=told origin=user

  old_note=$(cat "$STORE/$CLAIMS_DIR/c7d03b16.md")
  revived=$(printf 'build-tools\nthe packer version of the demo project is 4.2\n%s' "$today" | sha256sum | cut -c1-8)
  out=$(context replace "$next" "claim=$OLD_PACKER" how=told origin=user) || fail "the old value is true again"
  [ "$out" = "$next replaced by personal/$revived reported: $OLD_PACKER" ] || fail "$out"
  [ "$(cat "$STORE/$CLAIMS_DIR/c7d03b16.md")" = "$old_note" ] || fail "the old note must not change"
  [ "$(context brief "$SUBJECT" | wc -l)" = 2 ] || fail "one current claim: $(context brief "$SUBJECT")"
  pass "replace keeps the old value out of the views, and a value can be true again"
}

test_replace_of_a_disputed_claim_needs_a_closing_word() {
  local out cache night other reason
  new_world disputed-join
  cache=$(key_of kind=fact "claim=$CACHE_CLAIM" how=told origin=user)
  night=$(key_of kind=fact "claim=$NIGHT_CLAIM" how=told origin=https://example.com/night)
  context contradict "$cache" how=told origin=https://example.com/a note='It is on a share' >/dev/null || fail "doubt"
  refuses "is disputed; replace needs" "a disputed claim that joins its duplicate" \
    replace "$cache" "claim=$NIGHT_CLAIM" how=told origin=note:list
  refuses "has the same words and the kind fact" "a join with a different kind" \
    replace "$cache" kind=decision "claim=$NIGHT_CLAIM" how=told origin=user
  out=$(checked replace "$cache" "claim=$NIGHT_CLAIM") || fail "join"
  [ "$out" = "$cache replaced by $night confirmed: $NIGHT_CLAIM" ] || fail "$out"
  assert_contains "$(context get "$night")" "+ $(days_from_today 0) seen" "the successor gets the evidence"
  [ "$(context brief "$SUBJECT" | wc -l)" = 2 ] || fail "two duplicates become one claim"

  printf '%s\n' '{"subject":"build-tools","kind":"decision","claim":"The user chose the small linter.","how":"told","origin":"user","date":"2026-11-20"}' \
    > "$WORLD/list.jsonl"
  context import personal "$WORLD/list.jsonl" >/dev/null || fail "a decision without a reason"
  reason='The user chose the small linter because it needs no setup.'
  context contradict personal/6cfc503d how=told origin=https://example.org/b note='It is the other linter' \
    >/dev/null || fail "doubt on the decision"
  refuses "personal/6cfc503d is disputed; replace needs" "a disputed decision that gets its reason" \
    replace personal/6cfc503d "claim=$reason" how=told origin=note:list
  out=$(context replace personal/6cfc503d "claim=$reason" how=told origin=user valid_from=2026-11-20) || fail "reason"
  [ "$out" = "personal/6cfc503d replaced by personal/9b42db36 confirmed: $reason" ] || fail "$out"

  new_world similar-replace
  cache=$(key_of kind=fact "claim=$OLD_PACKER" how=told origin=user)
  other=$(key_of kind=fact claim='The packer version of the test project is 5.0.' how=told origin=user \
    different="${cache#*/}: the test project is separate")
  refuses "similar claims exist" "a successor that is similar to a third claim" \
    replace "$cache" "claim=$NEW_PACKER" how=told origin=user
  context replace "$cache" "claim=$NEW_PACKER" how=told origin=user \
    different="${other#*/}: the demo project is separate" >/dev/null || fail "different"
  pass "replace of a disputed claim needs a closing word, and it follows the rules of add"
}

test_an_import_with_an_old_date_closes_no_contradiction() {
  local key out
  new_world old-date
  key=$(key_of kind=fact "claim=$CACHE_CLAIM" how=told origin=https://example.com/a)
  context contradict "$key" how=told origin=https://example.com/b note='It is on a share' >/dev/null || fail "doubt"
  printf '{"subject":"build-tools","kind":"fact","claim":"%s","how":"told","origin":"user","date":"2026-01-01"}\n' \
    "$CACHE_CLAIM" > "$WORLD/list.jsonl"
  out=$(context import personal "$WORLD/list.jsonl")
  assert_contains "$out" "lines 1 = accepted 0 + joined 1 + refused 0" "an old line closes nothing"
  assert_contains "$(context get "$key")" "level: disputed" "the contradiction stays"
  pass "an import line with an old date closes no contradiction"
}

assert_old_value_is_hidden() {
  local label=$1 key=$2 old=$3
  assert_not_contains "$(context brief "$SUBJECT")" "$old" "$label: brief"
  assert_not_contains "$(context find personal packer cache builder)" "$old" "$label: find"
  assert_contains "$(git -C "$STORE" show "HEAD:personal/claims/build-tools/${key#*/}.md")" "$old" \
    "$label: the old claim is in the last commit"
}

test_a_stop_in_the_middle_of_replace_shows_no_old_value() {
  local way at old successor new_text out second
  for way in new join; do
    for at in first add commit; do
      new_world "replace-$way-$at"
      old=$(key_of kind=fact "claim=$OLD_PACKER" how=told origin=user)
      new_text=$NEW_PACKER
      second=$old
      if [ "$way" = join ]; then
        successor=$(key_of kind=fact "claim=$NIGHT_CLAIM" how=told origin=user)
        new_text=$NIGHT_CLAIM
        second=$successor
      fi
      stop_at "${at/first/add}" replace "$old" "claim=$new_text" how=seen origin=https://example.com/check \
        note='check => result' >/dev/null 2>&1 && fail "$way $at: the stopped write must not succeed"
      [ "$at" != first ] || git -C "$STORE" checkout -q HEAD -- "personal/claims/build-tools/${second#*/}.md" \
        || fail "$way: cannot restore the second file"
      assert_old_value_is_hidden "$way $at" "$old" 4.2

      out=$(checked replace "$old" "claim=$new_text" 2>&1) || fail "$way $at: the next write: $out"
      assert_contains "$out" "an earlier write was interrupted" "$way $at prints one line"
      assert_contains "$out" "$old replaced by personal/" "$way $at: the second write replaces"
      [ -z "$(git -C "$STORE" status --porcelain --untracked-files=all)" ] || fail "$way $at: a clean store"
    done
  done
  pass "a stop in the middle of replace shows no old value and loses nothing"
}

seed_review_store() {
  context add "$SUBJECT" kind=fact claim="$NEW_PACKER" how=seen origin=https://example.com/check note='check => result' \
    >/dev/null || fail "5.0"
  told fact 'The packer version of the test project is 5.0.' \
    different='193810ec: the test project is a separate project' >/dev/null || fail "different"
  printf '{"subject":"build-tools","kind":"%s","claim":"%s","how":"%s","origin":"%s","date":"2026-01-01"%s}\n' \
    fact 'The linter reads the demo rules.' told https://example.com/demo/lint.md '' \
    decision 'The user chose the small linter.' told user '' \
    fact 'The cache server is in the cellar.' heard note:old-list '' \
    fact 'The linter has a dark mode.' heard note:old-list ",\"review_by\":\"$(days_from_today -3)\"" \
    > "$WORLD/list.jsonl"
  context import personal "$WORLD/list.jsonl" >/dev/null || fail "import"
  key_of kind=decision claim='The user chose plain text files because a database needs a server.' how=told origin=user \
    >/dev/null
  key_of kind=lesson claim='When the lock file is old, install again, because the build uses the lock file.' how=told \
    origin=https://example.org/lock >/dev/null
}

test_review_prints_one_line_for_each_case() {
  local out today lock=personal/f8a43532
  today=$(days_from_today 0)
  new_world review
  [ -z "$(context review personal)" ] || fail "an empty store has no line"
  seed_review_store
  out=$(context review personal) || fail "review"
  [ "$out" = "reason-unknown personal/6cfc503d
review personal/a68a1235: unverified, date $(days_from_today -3)
similar personal/6cfc503d personal/cad97ed9
stated-different personal/e1e467aa 193810ec $today: the test project is a separate project" ] || fail "$out"

  context contradict personal/1b1bb1e0 how=told origin=https://example.com/b note='It is in the attic' >/dev/null \
    || fail "doubt"
  context confirm "$lock" how=told origin=task:lock-study/runs/2.log >/dev/null 2>&1 || fail "a second source"
  write_note "$CLAIMS_DIR/f0000001" lesson "When a test hangs, stop it, because it holds the lock." "" \
    '+ 2026-01-01 told https://example.com/a' '+ 2026-01-01 told https://example.org/b' \
    '+ 2026-01-01 told task:study/1.log'
  write_note "$CLAIMS_DIR/f0000002" fact "The old value was here." "ended: 2026-01-01 f0000001" \
    '+ 2026-01-01 told user' '- 2026-01-02 told user a doubt on a replaced claim'
  printf 'text\n' > "$STORE/$CLAIMS_DIR/f0000003.md"
  commit_store
  out=$(context review personal) || fail "review with every case"
  assert_contains "$out" "disputed personal/1b1bb1e0: It is in the attic" "a disputed claim"
  assert_contains "$out" "ready personal/f0000001: 3 sources" "a lesson that is ready"
  assert_contains "$out" "damaged $CLAIMS_DIR/f0000003" "a damaged note"
  assert_not_contains "$out" "f0000002" "a replaced claim is not listed"
  assert_not_contains "$out" "$lock" "a lesson with fewer sources is not ready"
  [ "$(printf '%s\n' "$out" | wc -l)" = 7 ] || fail "no other line: $out"

  refuses "outside the scope" "the other tenant" review work
  context review personal extra >/dev/null 2>&1
  expect_code 2 $? "review takes one tenant"
  pass "review prints one line for each case"
}

test_a_write_commits_only_its_own_files() {
  local out id
  new_world other-writer
  other_writer_changes
  told fact 'The packer is small today.' >/dev/null || fail "add beside other changes"
  assert_other_writer_stays_out "add"

  printf '%s\n' '#!/bin/sh' 'exit 1' > "$STORE/.git/hooks/pre-commit"
  chmod +x "$STORE/.git/hooks/pre-commit"
  refuses "commit failed" "a refused commit" add "$SUBJECT" kind=fact how=told origin=user claim='The linter is fast now.'
  rm "$STORE/.git/hooks/pre-commit"
  assert_other_writer_stays_out "refused commit"

  id=$(context brief "$SUBJECT" | sed -n '2s/ .*//p')
  printf '+ 2026-01-01 told note:hand\n' >> "$STORE/$CLAIMS_DIR/$id.md"
  refuses "changed without this script" "add after a hand change" \
    add "$SUBJECT" kind=fact how=told origin=user claim='The linter is fast now.'
  refuses "commit or revert the change in personal/claims" "set after a hand change" set personal/items/x source=user
  local token
  token="ghp_$(random_text 36 abcdefghijklmnopqrstuvwxyz)"
  : > "$STORE/$CLAIMS_DIR/$token.md"
  refused_without_the_value "$token" set personal/items/x source=user
  mv "$STORE/$CLAIMS_DIR/$token.md" "$TMP_ROOT/$token.md"
  git -C "$STORE" checkout -q -- "$CLAIMS_DIR"
  refuses "limit must be a number" "a limit with 6000 digits" \
    find personal packer "limit=$(repeat 9 6000)"
  : > "$STORE/$CLAIMS_DIR/.DS_Store"
  told fact 'The tester is fast now.' >/dev/null || fail "a hidden file is not a claim and blocks no write"

  mkdir -p "$WORLD/outside"
  ln -s "$WORLD/outside" "$STORE/personal/claims/linked"
  git -C "$STORE" add -- personal/claims/linked
  git -C "$STORE" commit -q -m link
  context set personal/subjects/linked source=user || fail "subject"
  out=$(context add personal/linked kind=fact how=told origin=user claim='The packer is fast now.' 2>&1) \
    && fail "a claim must not leave the store: $out"
  assert_contains "$out" "symbolic link" "link refusal"
  [ -z "$(ls -A "$WORLD/outside")" ] || fail "a claim left the store"
  pass "a write commits only its own files and refuses a hand change"
}

test_parallel_adds_make_one_claim_each() {
  local index pids=() failures=0
  new_world parallel
  for index in 'The blue lamp hangs near the door.' 'Backups run each night at two.' \
    'Port 8080 serves the demo.' 'Each report lists five results.'; do
    told fact "$index" >/dev/null &
    pids+=($!)
    told fact 'All writers have the same claim.' >/dev/null 2>&1 &
    pids+=($!)
  done
  for index in "${pids[@]}"; do
    wait "$index" || failures=$((failures + 1))
  done
  [ "$failures" = 3 ] || fail "three equal claims must be refused: $failures"
  assert_contains "$(context brief "$SUBJECT")" ": 5 claims" "five claims"
  [ -z "$(git -C "$STORE" status --porcelain)" ] || fail "parallel adds must leave a clean store"
  pass "parallel adds write each claim one time"
}

test_list_check_and_set_with_claims() {
  local out rc
  new_world commands
  told fact 'The packer is small today.' >/dev/null || fail "seed"
  write_note work/claims/build-tools/aaaaaaaa fact "The other tenant has a claim." "" '+ 2026-01-01 told user'
  commit_store

  out=$(context list) || fail "list"
  assert_contains "$out" "$CLAIMS_DIR/" "list prints the claims of the scope"
  assert_not_contains "$out" work/claims "list hides the claims of the other tenant"
  [ -z "$(context list work/claims)" ] || fail "list of the other claims prints nothing"
  configure "path=$STORE"
  assert_not_contains "$(context list)" claims/ "a home without a scope lists no claim"
  refuses "scope=work or scope=personal" "brief without a scope" brief "$SUBJECT"
  configure "path=$STORE" scope=personal

  out=$(context check) || fail "a correct store must pass: $out"
  [ -z "$out" ] || fail "a correct store prints nothing: $out"
  refuses "claims/" "set of a claim" set "$CLAIMS_DIR/aaaaaaaa" source=user
  refuses "claims/" "set below claims" set personal/claims/x source=user

  write_note "$CLAIMS_DIR/bbbbbbbb" fact "A claim without evidence is here." ""
  write_note "$CLAIMS_DIR/cccccccc" fact "A claim has a bad line." "" '+ yesterday told user'
  write_note "$CLAIMS_DIR/dddddddd" idea "A claim has a bad kind." "" '+ 2026-01-01 told user'
  write_note "$CLAIMS_DIR/eeeeeeee" fact "A claim has a bad field." "source: user" '+ 2026-01-01 told user'
  write_note "$CLAIMS_DIR/not-an-id" fact "A claim has a bad name." "" '+ 2026-01-01 told user'
  printf 'text\n' > "$STORE/$CLAIMS_DIR/ffffffff.md"
  mkdir -p "$STORE/personal/items"
  printf 'text\n' > "$STORE/personal/items/bare.md"
  out=$(context check)
  rc=$?
  expect_code 1 "$rc" "defects"
  [ "$out" = "$CLAIMS_DIR/bbbbbbbb: no evidence line
$CLAIMS_DIR/cccccccc: bad evidence line
$CLAIMS_DIR/dddddddd: incorrect kind
$CLAIMS_DIR/eeeeeeee: bad front matter line
$CLAIMS_DIR/ffffffff: no front matter
$CLAIMS_DIR/not-an-id: invalid claim key
personal/items/bare: no front matter" ] || fail "check"$'\n'"$out"
  pass "list, check and set know the claims"
}

test_replace_into_a_duplicate_keeps_the_closing_evidence() {
  local key today
  today=$(days_from_today 0)
  new_world join-evidence
  key=$(key_of kind=fact "claim=$OLD_PACKER" how=told origin=https://example.com/packer)
  context contradict "$key" how=told origin=https://example.com/news note='The news page gives version 5.0' \
    >/dev/null || fail "contradict"
  write_note "$CLAIMS_DIR/bbbbbbbb" fact "$NEW_PACKER" "" '+ 2026-01-01 told user'
  commit_store
  context replace "$key" "claim=$NEW_PACKER" how=told origin=user >/dev/null || fail "replace into the duplicate"
  assert_contains "$(cat "$STORE/$CLAIMS_DIR/bbbbbbbb.md")" "+ $today told user" "the successor lost the evidence line"
  pass "replace into a duplicate keeps the new evidence line"
}

test_replace_refuses_an_end_before_the_start() {
  local key
  new_world ended-order
  key=$(key_of kind=fact "claim=$OLD_PACKER" how=told origin=user)
  refuses "is before the valid_from $(days_from_today 0); leave out date, or give a later valid_from for a new claim" \
    "the refusal tells what to do" replace "$key" "claim=$NEW_PACKER" how=told origin=user date=2026-01-01
  refuses "is before the valid_from" "an old valid_from" \
    replace "$key" "claim=$NEW_PACKER" how=told origin=user valid_from=2026-01-01
  write_note "$CLAIMS_DIR/bbbbbbbb" fact "$NEW_PACKER" "" '+ 2026-01-01 told user'
  commit_store
  refuses "is before the valid_from" "an old evidence date for a duplicate" \
    replace "$key" "claim=$NEW_PACKER" how=told origin=user date=2026-01-01
  pass "replace refuses an end date before the start date of the claim"
}

test_find_counts_its_last_line_in_the_limit() {
  local out claim limit
  new_world find-limit
  for claim in 'The packer version of the demo project is 5.0.' 'The packer keeps seven old outputs.' \
    'The packer needs a network for the first run.'; do
    context add "$SUBJECT" kind=fact how=told origin=user "claim=$claim" >/dev/null || fail "add: $claim"
  done
  for limit in 40 50 60 70; do
    out=$(context find personal packer "limit=$limit") || fail "find"
    assert_contains "$out" "more; use other words or a higher limit" "limit $limit cuts the output"
    [ "$(tokens_of "$out")" -le "$limit" ] || fail "find: $(tokens_of "$out") tokens are above $limit"
  done
  pass "find counts the line of the other claims in its limit"
}

test_add_refuses_each_form_of_a_named_secret() {
  local value claim
  value="kq$(random_text 5 0123456789)zm77"
  new_world secret-forms
  for claim in $'The demo keeps this password:\n'"$value" $'**Password:**\n\n- '"$value" \
    "| password | $value |" "| **Password** of the demo | \`$value\` |" \
    "The file has {\"password\": \"$value\"} in it." "The file has {\"Authorization\": \"Bearer $value\"} in it." \
    "The call sends Authorization: Bearer $value today." "The demo keeps **password**: $value in the file." \
    "The demo sets pwd: $value in the file." "The demo sets DB_PWD=$value in the file." \
    "The demo sets password: none!$value in the file."; do
    refuses_secret "form: ${claim%%"$value"*}" "$value" origin=user "claim=$claim"
  done
  for claim in 'The demo file sets secret: none.' 'A lamp of the board uses pin: GPIO17.' \
    'Each model has a limit of token: 2000000 per day.' 'Our plan gives the value {"secret": "none"}.' \
    'The command pwd prints the folder of a shell.' 'An Authorization: Bearer header carries the key of each caller.' \
    'Each nightly run of the tests shows pass: 47 of 47.' '| user | password | expires |'; do
    context add "$SUBJECT" kind=fact how=told origin=user "claim=$claim" >/dev/null || fail "normal text: $claim"
  done
  pass "add refuses each form of a named secret, and accepts normal text"
}

test_add_refuses_a_value_after_a_word_for_no_value() {
  local value claim day per more pin digits=0123456789
  value="kq$(random_text 5 "$digits")zm77"
  day="1$(random_text 4 "$digits")"
  per="2$(random_text 4 "$digits")"
  more="3$(random_text 4 "$digits")"
  pin="gpio$(random_text 2 "$digits")"
  new_world secret-no-value
  for claim in "password: none.$value" "password: null#$value" "password: none,$value" "password: none, $value" \
    "password: none $value" $'password: none\n'"$value" "password: nil:$value" "password: gpio17#$value" \
    "pin: gpio17#$value" $'password\n'"$value" $'the note\n## Password\n\n'"$value" \
    $'password:\n'"$value user root" $'password:\nuser: root\n'"$value" $'password:\nNone\n'"$value" \
    $'password:"none\n'"$value"; do
    refuses_secret "no value: ${claim%%"$value"*}" "$value" origin=user "claim=The demo sets $claim"
  done
  refuses_secret "number a day" "$day" origin=user "claim=The demo sets password: $day a day"
  refuses_secret "number per day" "$per" origin=user "claim=The demo sets password: $per per day"
  refuses_secret "number after a secret" "$more" origin=user "claim=The demo sets secret: $more per day"
  refuses_secret "pin name after a password" "$pin" origin=user "claim=The demo sets password: $pin"
  pass "add refuses a value after a word for no value, as before"
}

test_add_refuses_the_forms_of_the_review() {
  local value claim
  value="kq$(random_text 5 0123456789)zm77"
  new_world secret-review
  for claim in "dbPassword=$value" "userPassword: $value" "clientSecret: $value" "access_key: $value" \
    "pass: $value" "passwords: $value" "senhas: $value" "a senha é: $value" "password (demo): $value" \
    "Authorization: $value" "password -> $value" "*Password*: $value" "*Password:* $value" "_password_: $value" \
    $'the table\n| user | password |\n|---|---|\n| root | '"$value |" $'password:\n1. '"$value" \
    $'password:\n> '"$value"; do
    refuses_secret "review form: ${claim%%"$value"*}" "$value" origin=user "claim=The demo sets $claim"
  done
  pass "add refuses each form that the review names"
}

test_add_refuses_the_forms_of_the_second_review() {
  local value claim code digits=0123456789
  value="kq$(random_text 5 "$digits")zm77"
  code=$(random_text 6 "$digits")
  new_world secret-second-review
  for claim in $':\npassword | '"$value" $':\npassword - '"$value" $':\n- password, '"$value" \
    " **Password** $value" " <b>Password</b>: $value" " <password>$value</password>" \
    " {\\\"password\\\": \\\"$value\\\"}" " password := $value" " password => $value" \
    " password1: $value" " private key: $value" " pwd is $value" $':\npwd '"$value" \
    " passcode: $value" " psk: $value" " palavra-passe: $value" " chave de acesso: $value" \
    " credenciais: $value" " contraseña: $value" " login: root / $value" " password is now $value" \
    " pa"$'\xe2\x80\x8b'"ssword: $value"; do
    refuses_secret "second review: ${claim%%"$value"*}" "$value" origin=user "claim=The demo sets$claim"
  done
  refuses_secret "one-time code" "$code" origin=user "claim=The demo sends otp: $code to the phone."
  pass "add refuses each simple form that the second review names"
}

test_add_accepts_normal_text_beside_the_new_forms() {
  local claim
  new_world secret-second-normal
  for claim in 'The demo keeps a password - ask the owner.' 'Each model has a limit of tokens: 200000 in total.' \
    'The demo uses login: SSO / OAuth for each person.' 'The login page shows curl -u demo:PASSWORD as an example.' \
    'The host opens with sshpass -p <password> in the manual.' 'The bearer of the card pays 2000 each day.' \
    'The otp: 6 digits arrive by mail.' 'The value psk: ask the owner of the network.' \
    'The command pwd is a part of each shell.' 'The private key: stored in the vault of the team.'; do
    context add "$SUBJECT" kind=fact how=told origin=user "claim=$claim" >/dev/null || fail "normal text: $claim"
  done
  pass "add accepts normal text beside the new forms"
}

test_add_ends_fast_on_many_values_with_a_slash() {
  local claim line='password Kq/77zm' started
  new_world secret-slashes
  claim="The demo sets"$'\n'"$(repeat "$line"$'\n' 850)"
  started=$SECONDS
  refuses "possible secret" "many values with a slash" add "$SUBJECT" kind=fact how=told origin=user "note=$claim" \
    claim='The packer is fast.'
  [ $((SECONDS - started)) -lt 20 ] || fail "many values with a slash take $((SECONDS - started)) seconds"
  pass "add ends fast on many values with a slash"
}

test_add_refuses_a_command_with_a_password() {
  local value claim
  value="kq$(random_text 5 0123456789)zm77"
  new_world secret-commands
  for claim in "curl -u root:$value host" "sshpass -p $value ssh host" "IDENTIFIED BY '$value'" "bearer $value"; do
    refuses_secret "command: ${claim%%"$value"*}" "$value" origin=user "claim=The demo runs $claim"
  done
  pass "add refuses a command that holds a password"
}

test_add_ends_fast_on_spaces_mixed_with_invisible_marks() {
  local mark=$'\xe2\x80\x8b' claim started
  new_world secret-marks
  for claim in "password:$(repeat " $mark" 2000)x" "password$(repeat $'\n'"$mark" 7900)x"; do
    started=$SECONDS
    refuses "control or direction character" "invisible marks" add "$SUBJECT" kind=fact how=told origin=user \
      "note=$claim" claim='The packer is fast.'
    [ $((SECONDS - started)) -lt 4 ] || fail "invisible marks take $((SECONDS - started)) seconds"
  done
  pass "add ends fast on spaces mixed with invisible marks"
}

test_an_error_does_not_print_a_received_value() {
  local value out
  value="kq$(random_text 6 abcdefghij)zm"
  new_world received
  out=$(context add "$SUBJECT" kind=fact how=told "origin=https://example.com/password | $value" claim='The packer is fast.' 2>&1)
  [ "$out" = "fm-context: the claim has no valid origin; use user, note:<name>, task:<id>/<path>, or https://<host>/<path>" ] ||
    fail "the error must name the field and the rule"
  for out in "$(context add "$SUBJECT" kind=fact how=told origin=user "$value=1" 2>&1)" \
    "$(context get "personal/facts/$value" 2>&1)" \
    "$(context confirm "personal/$value" how=told origin=user 2>&1)"; do
    assert_contains "$out" "fm-context:" "the refusal"
    assert_not_contains "$out" "$value" "the error prints a received value"
  done
  pass "an error does not print a received value"
}

test_add_accepts_a_placeholder_and_a_pin_name_after_each_sign() {
  local claim out
  new_world secret-placeholder
  for claim in 'The manual shows curl -u demo:<password> for the host.' \
    "The script runs sshpass -p \"\$PASS\" for the host." "The SQL says IDENTIFIED BY '\${DB_PASS}' for the user." \
    'The lamp sets pin => gpio17.' 'The lamp sets pin := gpio17.' \
    'For the lamp the pin is now gpio17.' $'The board has:\npin - gpio17' $'The board has:\npin, gpio17'; do
    out=$(context add "$SUBJECT" kind=fact how=told origin=user "claim=$claim" 2>&1)
    assert_not_contains "$out" "possible secret" "normal text: $claim"
  done
  pass "add accepts a placeholder in a command and a pin name after each sign"
}

test_a_refused_argument_says_how_to_write_it() {
  local out sentence='the token limit is 200000'
  new_world secret-how-to-write
  out=$(context set personal/items/plain source=user token_limit=200000 2>&1) && fail "a name, a sign and a number"
  assert_contains "$out" "write a usual value as a sentence, such as '$sentence'" "the refusal says how to write it"
  context set personal/items/plain source=user "note=$sentence" || fail "set must accept the sentence"
  out=$(context search personal 'Change the password 2026 policy, token_limit=200000' 2>&1) ||
    fail "search must not examine its goal for a secret: $out"
  refuses "an argument has 16001 characters; 16000 is the limit" "a goal over the limit" \
    search personal "$(repeat a 16001)"
  pass "a refused argument says how to write a usual value, and search accepts such a goal"
}

test_add_ends_fast_on_a_long_run_of_spaces() {
  local spaces claim started
  new_world secret-spaces
  spaces=$(printf '%*s' 15900 '')
  started=$SECONDS
  for claim in "The demo sets password:${spaces}x" "The demo sets password${spaces}x" \
    "The demo sets password${spaces// /$'\n'}x"; do
    refuses "control or direction character" "a long run of spaces" add "$SUBJECT" kind=fact how=told origin=user \
      "note=$claim"$'\t' claim='The packer is fast.'
  done
  [ $((SECONDS - started)) -lt 8 ] || fail "a long run of spaces takes $((SECONDS - started)) seconds"
  pass "add ends fast on a long run of spaces"
}

test_add_refuses_a_value_that_only_begins_like_a_placeholder() {
  local value text
  value="kq$(random_text 5 0123456789)zm77"
  new_world secret-not-placeholder
  for text in "IDENTIFIED BY '\$($value'" "IDENTIFIED BY '\$($value)x'" "IDENTIFIED BY '<name>.$value'" \
    "IDENTIFIED BY '\$ab.$value'" "IDENTIFIED BY '\$ab,$value'" "IDENTIFIED BY '\$AB.$value'" \
    "curl -u root:\"\$($value\" host" "curl -u root:<name>.$value host" "curl -u root:<a>;$value host" \
    "curl -u root:<name>)$value host" "sshpass -p\"\$($value\" ssh host" "sshpass -p\"<name>.$value\" ssh host" \
    "sshpass -p\"\$ab;$value\" ssh host" "sshpass -p\"\$ab)$value\" ssh host" "sshpass -p\"\$AB)$value\" ssh host" \
    "sshpass -p \$$value ssh host" "curl -u root:<$value> host" "sshpass -p \"\$AB$value\" ssh host" \
    "IDENTIFIED BY '\${$value}'" "sshpass -p\"\`$value\`\" ssh host" "curl -u root:\"\`$value\`\" host" \
    "curl -u \`root:$value\` host" "curl -u root:\$AB.$value host" "curl -u root:<name>/$value host" \
    "sshpass -p\$KQ777ÉZM$value ssh host" "sshpass -p \$"$'\xcc\x81'"$value ssh host" \
    "sshpass -p ＄$value ssh host" "IDENTIFIED BY '＄ｋｑ７７７ｚｍ７７'" "IDENTIFIED BY \"$value\"" \
    "IDENTIFIED BY \`$value\`" "curl -u root:<name1> host" "IDENTIFIED BY '\${DB_PASS1}'" \
    "sshpass -p \$(DB_PASS1) ssh host" "sshpass -p \"\$PASS1\"$value ssh host" "sshpass -p \$PASS1. ssh host" \
    "sshpass -p \$PASS1;$value ssh host" "sshpass -p \\\"\$PASS1\\\" ssh host" "sshpass -p \"\$PASS1\" ssh host" \
    "sshpass -p \"\$PASS1 $value\" ssh host" "sshpass -p '\$PASS1 $value' ssh host" \
    "curl -u root:\"\$PASS1 $value\" host" "curl -u \"root:\$PASS1 $value\" host" "IDENTIFIED BY '\$PASS1 $value'" \
    "sshpass -p \"\$PASS1' $value\" ssh host"; do
    refuses_secret "not a placeholder: ${text%%"$value"*}" "$value" origin=user "claim=The demo runs $text"
  done
  pass "add refuses a value that only begins like a placeholder"
}

refused_without_the_value() {
  local value=$1 out
  shift
  if out=$(context "$@" 2>&1); then
    fail "${1} ${2:-}: the command was not refused"
  fi
  assert_contains "$out" "fm-context: " "${1}: the refusal"
  assert_not_contains "$out" "$value" "${1} ${2:-}: the error prints a received value"
}

test_no_error_prints_a_received_value() {
  local token long list note=personal/items/plain
  token="ghp_$(random_text 36 abcdefghijklmnopqrstuvwxyz)"
  long=$(repeat "$token" 8)
  new_world refused-values
  list="$WORLD/list"
  : > "$list"
  context set "$note" source=user || fail "cannot make the note"
  mkdir -p "$STORE/personal/items/$token.md" "$STORE/personal/facts"
  ln -s "$TMP_ROOT" "$STORE/personal/linked-$token"
  printf 'no front matter\n' > "$STORE/personal/items/bare-$token.md"
  printf -- '---\ntitle: Old\n---\nThe body.\n' > "$STORE/personal/facts/old.md"
  printf 'no front matter\n' > "$STORE/personal/facts/bare-$token.md"
  git -C "$STORE" add -A && git -C "$STORE" commit -q -m seed
  refused_without_the_value "$token" move "personal/facts/bare-$token"
  refused_without_the_value "$token" get "personal/items/absent-$token"
  refused_without_the_value "$token" get "personal/items/password: $token"
  refused_without_the_value "$token" get "personal/items/$token"
  refused_without_the_value "$token" get "personal/linked-$token/x"
  refused_without_the_value "$token" get "$note" "$token"
  refused_without_the_value "$token" get "$note" "$token!"
  refused_without_the_value "$token" move "personal/facts/$token"
  refused_without_the_value "$token" move "personal/facts/$token" "$list"
  refused_without_the_value "$token" move "personal/items/$token"
  refused_without_the_value "$token" move personal/facts/old "$WORLD/$token"
  refused_without_the_value "$token" set "personal/items/$token!" source=user
  refused_without_the_value "$token" set "personal/claims/x/$token" source=user
  refused_without_the_value "$token" set "personal/facts/$token" source=user
  refused_without_the_value "$token" set "work/items/$token" source=user
  refused_without_the_value "$token" set "personal/items/bare-$token" source=user
  refused_without_the_value "$token" set "personal/items/$long" source=user
  refused_without_the_value "$token" set "$note" "$token"
  refused_without_the_value "$token" set "$note" "$token!=x" source=user
  refused_without_the_value "$token" set "$note" "state=$token" source=user
  refused_without_the_value "$token" list "personal/$token!"
  refused_without_the_value "$token" list "personal/linked-$token"
  refused_without_the_value "$token" add "$token/build-tools" kind=fact
  refused_without_the_value "$token" confirm "$token/00000000" how=told origin=user
  refused_without_the_value "$token" brief "$token/build-tools"
  refused_without_the_value "$token" find "$token" word
  refused_without_the_value "$token" review "$token"
  refused_without_the_value "$token" import "$token" "$list"
  refused_without_the_value "$token" import personal "$WORLD/$token"
  refused_without_the_value "$token" import personal "$list" "$WORLD/$token"
  pass "no error prints a received value"
}

test_add_refuses_a_long_text_before_the_secret_check() {
  local long field limit started out
  local -a pairs
  new_world long-text
  long=$(repeat 'psk_' 16000)
  for field in claim note origin different; do
    limit=16000
    pairs=("claim=The packer is fast." origin=user)
    case $field in
      claim) limit=200 pairs=("claim=$long" origin=user) ;;
      origin) pairs=("claim=The packer is fast." "origin=$long") ;;
      *) pairs+=("$field=$long") ;;
    esac
    started=$SECONDS
    out=$(context add "$SUBJECT" kind=fact how=told "${pairs[@]}" 2>&1)
    [ $((SECONDS - started)) -lt 4 ] || fail "$field takes $((SECONDS - started)) seconds"
    assert_contains "$out" "$field has 64000 characters; $limit is the limit" "$field over the limit"
    assert_not_contains "$out" psk_ "$field: the text is shown"
  done
  started=$SECONDS
  out=$(context add "personal/$long" kind=fact how=told origin=user claim='The packer is fast.' 2>&1)
  [ $((SECONDS - started)) -lt 4 ] || fail "the subject takes $((SECONDS - started)) seconds"
  assert_contains "$out" "an argument has 64009 characters; 16000 is the limit" "the subject over the limit"
  assert_not_contains "$out" psk_ "the subject is shown"
  pass "add refuses a long text before the secret check, and does not show it"
}

fm_test_run \
  test_add_refuses_a_long_text_before_the_secret_check \
  test_no_error_prints_a_received_value \
  test_a_refused_argument_says_how_to_write_it \
  test_add_refuses_a_value_that_only_begins_like_a_placeholder \
  test_add_refuses_a_value_after_a_word_for_no_value \
  test_add_refuses_the_forms_of_the_review \
  test_add_ends_fast_on_a_long_run_of_spaces \
  test_add_refuses_the_forms_of_the_second_review \
  test_add_refuses_a_command_with_a_password \
  test_add_accepts_normal_text_beside_the_new_forms \
  test_add_ends_fast_on_many_values_with_a_slash \
  test_add_ends_fast_on_spaces_mixed_with_invisible_marks \
  test_an_error_does_not_print_a_received_value \
  test_add_accepts_a_placeholder_and_a_pin_name_after_each_sign \
  test_replace_into_a_duplicate_keeps_the_closing_evidence \
  test_replace_refuses_an_end_before_the_start \
  test_find_counts_its_last_line_in_the_limit \
  test_add_refuses_each_form_of_a_named_secret \
  test_add_brief_and_get_show_the_design_examples \
  test_each_row_of_the_level_table \
  test_add_refuses_an_equal_claim \
  test_add_refuses_a_bad_form \
  test_add_refuses_a_similar_claim \
  test_the_invented_pairs_give_no_more_errors_than_the_design \
  test_find_gives_the_lines_of_the_design \
  test_review_prints_one_line_for_each_case \
  test_confirm_and_contradict_change_the_level \
  test_replace_keeps_the_old_value_out_of_the_views \
  test_replace_of_a_disputed_claim_needs_a_closing_word \
  test_an_import_with_an_old_date_closes_no_contradiction \
  test_a_stop_in_the_middle_of_replace_shows_no_old_value \
  test_add_refuses_a_possible_secret \
  test_add_marks_a_missing_reason_and_a_missing_origin \
  test_brief_hides_old_unverified_claims \
  test_brief_of_thirty_claims_is_small \
  test_brief_stays_below_its_limit \
  test_a_stop_before_the_commit_is_repaired \
  test_a_lock_of_git_stops_the_repair_with_one_line \
  test_add_refuses_a_named_secret_with_a_slash \
  test_a_write_commits_only_its_own_files \
  test_parallel_adds_make_one_claim_each \
  test_list_check_and_set_with_claims
