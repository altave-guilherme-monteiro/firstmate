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

seed_homes
test_the_seed_writes_a_relative_parent_record
test_a_copied_lead_reports_to_the_copied_parent
test_a_report_without_the_parent_home_fails_and_makes_no_folder
test_an_absolute_record_still_operates
test_a_lead_whose_code_reads_only_absolute_records_keeps_that_form
