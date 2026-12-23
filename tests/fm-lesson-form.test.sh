#!/usr/bin/env bash
set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/lib.sh"

problems() {
  jq -rn -L "$ROOT/bin" --argjson lesson "$1" 'include "fm-form"; $lesson | lesson_problems("lesson")'
}

assert_accepted() {
  local lesson out
  for lesson in "$@"; do
    out=$(problems "$lesson") || fail "the check did not run: $lesson"
    [ -z "$out" ] || fail "must be accepted: $lesson: $out"
  done
}

assert_refused() {
  local at=$1 lesson out
  shift
  for lesson in "$@"; do
    out=$(problems "$lesson") || fail "the check did not run: $lesson"
    assert_contains "$out" "$at:" "must be refused at $at: $lesson: $out"
  done
}

lesson() {
  jq -cn --arg text "$1" --arg evidence "$2" '{text: $text, evidence: $evidence}'
}

of_length() {
  printf '%*s' "$1" '' | tr ' ' a
}

test_a_lesson_and_an_explicit_none_are_accepted() {
  assert_accepted '"none"' \
    "$(lesson 'The registry needs a login before the build' 'https://example.com/runs/2')" \
    "$(lesson 'Use package@1.2.3 for the build' 'logs/build.log')" \
    "$(lesson "$(of_length 200)" "$(of_length 500)")" \
    "$(lesson 'a' 'https://example.com')"
  pass "a lesson with evidence and an explicit none are accepted"
}

test_the_form_of_the_lesson() {
  assert_refused lesson '"nothing"' 'null' '[]' '7'
  assert_refused lesson.text '{"evidence": "a.log"}'
  assert_refused lesson.evidence '{"text": "The registry is slow"}'
  assert_refused 'lesson."rule"' '{"text": "a", "evidence": "a.log", "rule": "b"}'
  pass "a lesson has a text and evidence, and no other member"
}

test_the_text_of_a_lesson() {
  assert_refused lesson.text \
    '{"text": "a\nb", "evidence": "a.log"}' \
    '{"text": "a\u202eb", "evidence": "a.log"}' \
    '{"text": "   ", "evidence": "a.log"}' \
    '{"text": 7, "evidence": "a.log"}' \
    "$(lesson 'Ask name@example.com' a.log)" \
    "$(lesson 'Ask name@example.com.' a.log)" \
    "$(lesson 'Pin package@1.2.3-beta.rc' a.log)" \
    "$(lesson "$(of_length 201)" a.log)"
  pass "a text is one clean line without an email address"
}

test_the_evidence_of_a_lesson() {
  local evidence
  local tilde='~'
  assert_refused lesson.evidence \
    '{"text": "a", "evidence": "a.log\ndone:"}' \
    '{"text": "a", "evidence": "a\u202e.log"}' \
    '{"text": "a", "evidence": 7}'
  for evidence in '' 'a b.log' 'https://name@example.com/1' '/tmp/a.log' '../a.log' 'logs/../../a.log' \
    "$tilde/a.log" 'http://example.com/1' 'file:/tmp/a.log' 'https://' 'https:///runs/2' "$(of_length 501)"; do
    assert_refused lesson.evidence "$(lesson a "$evidence")"
  done
  pass "evidence is one https URL or one path in the data folder"
}

test_a_lesson_and_an_explicit_none_are_accepted
test_the_form_of_the_lesson
test_the_text_of_a_lesson
test_the_evidence_of_a_lesson
