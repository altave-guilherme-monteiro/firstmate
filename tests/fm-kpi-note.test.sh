#!/usr/bin/env bash
# shellcheck source=tests/lib.sh
set -u

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

unset FM_HOME FM_STATE_OVERRIDE FM_CONFIG_OVERRIDE FM_DATA_OVERRIDE FM_ROOT_OVERRIDE FM_TASK_ID FM_TASK_INBOX || :
export TZ=UTC
TMP_ROOT=$(fm_test_tmproot fm-kpi-note)
DAY=2026-03-10
START=1773100800
NOW=$((START + 86400 + 900))
KPIS='uptime machines early_stops_and_refused_starts order_to_result accepted_at_first_proof reviews_for_each_item waiting_for_the_user pr_open_to_merge tokens_for_each_accepted_item work_account_part skills_for_each_type user_corrections'

BIN="$TMP_ROOT/bin"
mkdir -p "$BIN"
ln -s "$ROOT"/bin/* "$BIN/"
rm "$BIN/fm-captain-hold.sh" "$BIN/fm-on.sh"
cp "$ROOT/tests/fixtures/kpi-note/"*.sh "$BIN/"
chmod +x "$BIN/fm-captain-hold.sh" "$BIN/fm-on.sh"
NOTE="$BIN/fm-kpi-note.sh"

new_home() {
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state" "$home/config" "$home/data"
  printf '%s\n' "$home"
}

new_root_home() {
  local home store
  home=$(new_home "$1")
  store="$home/store"
  mkdir -p "$store"
  git -C "$store" init -q
  git -C "$store" config user.name test
  git -C "$store" config user.email test@example.invalid
  printf 'path=%s\nscope=kpi\n' "$store" > "$home/config/context-store"
  : > "$home/config/uptime"
  printf '%s\n' "$home"
}

note() {
  local home=$1
  shift
  FM_HOME="$home" FM_KPI_NOTE_NOW="${CLOCK:-$NOW}" "$NOTE" "$@"
}

field() {
  FM_HOME="$1" "$ROOT/bin/fm-context.sh" get "kpi/$DAY" "$2"
}

expect_field() {
  local got
  got=$(field "$1" "$2") || fail "the note has no field $2"
  [ "$got" = "$3" ] || fail "$2: expected '$3', got '$got'"
}

signal() {
  local file=$DAY
  [ "$2" -ge 0 ] || file=2026-03-09
  mkdir -p "$1/state/uptime"
  printf '%s\t%s\t%s\t%s\n' "$((START + $2))" "$3" "$4" "$5" >> "$1/state/uptime/$file.tsv"
}

event() {
  : > "$1/config/fleet-ledger"
  printf '{"v":1,"ts":%s,"event":"%s","task":"%s"%s}\n' "$((START + $2))" "$3" "$4" "${5:+,$5}" >> "$1/state/fleet-ledger.jsonl"
}

finished() {
  local home=$1 at=$2 task=$3 members='"type":null,"tenant":null,"item":null,"account":null,"tokens":null,"result":null,"of":null'
  event "$home" "$at" task.finished "$task" "$members${4:+,$4}"
}

message() {
  mkdir -p "$1/data/$2"
  printf '{"type":"%s","worker":"%s","at":%s,"skills_used":%s}\n' "$4" "$2" "$((START + $3))" "$5" > "$1/data/$2/result.json"
}

tokens() {
  printf '"tokens":{"input":%s,"output":%s,"cache_read":%s,"cache_write":%s}' "$1" "$2" "$3" "$4"
}

register_lead() {
  printf -- '- lead - Invented (home: %s; scope: x; projects: a; added 2026-01-01)\n' "$2" >> "$1/data/secondmates.md"
}

seed_root() {
  local home=$1 at
  signal "$home" -60 agent orchestrator up
  signal "$home" -60 agent mate up
  for at in 0 60 120 180 240 300 360 420 480 540; do signal "$home" "$at" agent mate up; done
  signal "$home" 600 agent mate absent
  signal "$home" 660 agent mate absent
  signal "$home" 720 agent mate up
  signal "$home" 5000 agent mate planned
  signal "$home" 5060 agent mate unclear
  signal "$home" 100 machine box 'mem_avail_mb=5000 load1=1.50 cores=8 disk_free_mb=90000'
  signal "$home" 200 machine box 'mem_avail_mb=3000 load1=0.50 cores=8 disk_free_mb=80000'

  event "$home" -7200 task.dispatched change '"kind":"ship"'
  event "$home" 600 task.status change '"state":"blocked","key":"early-stop","text":" stop 7"'
  event "$home" 601 task.status change '"state":"blocked","key":"early-stop","text":" stop 7"'
  event "$home" 3600 task.status change '"state":"done","key":null,"text":" ready"'
  event "$home" 3700 task.status change '"state":"done","key":null,"text":" ready again"'
  event "$home" 3700 task.pr_ready change '"pr":"https://example.com/pull/1"'
  event "$home" 3800 task.dispatched review-1 '"kind":"scout"'
  event "$home" 5000 task.status review-1 '"state":"done","key":null,"text":" proof fail: one criterion fails"'
  finished "$home" 5100 review-1 "\"type\":\"reviewer@v1\",\"item\":\"work/items/a\",\"result\":\"fail\",\"of\":\"change\",\"tenant\":\"work\",\"account\":\"work\",$(tokens 10 20 30 40)"
  event "$home" 5200 task.dispatched review-2 '"kind":"scout"'
  event "$home" 7000 task.status review-2 '"state":"done","key":null,"text":" proof pass: all pass"'
  finished "$home" 7100 review-2 "\"type\":\"reviewer@v1\",\"item\":\"work/items/a\",\"result\":\"pass\",\"of\":\"change\",\"tenant\":\"work\",\"account\":\"personal\",$(tokens 1 2 3 4)"
  event "$home" 10900 task.merged change '"via":"pr","pr":"https://example.com/pull/1"'
  event "$home" 10901 task.merged change '"via":"pr","pr":"https://example.com/pull/1"'
  event "$home" 10950 task.merged other '"via":"pr","pr":"https://example.com/pull/2"'
  finished "$home" 11000 change "\"type\":\"back-end@v1\",\"item\":\"work/items/a\",\"result\":\"pass\",\"tenant\":\"work\",$(tokens 100 200 300 400)"
  finished "$home" 11001 change '"tenant":"work","account":"work"'
  message "$home" change 3600 result '["ponytail","ponytail","git"]'
  message "$home" review-1 5000 proof '[]'
  message "$home" review-2 7000 proof '[]'
  event "$home" 90000 task.dispatched later '"kind":"ship"'
  finished "$home" 90100 later '"type":"reviewer@v1","item":"work/items/a","result":"fail","of":"change","tenant":"work","account":"work"'
  printf '{"v":1,"ts":' >> "$home/state/fleet-ledger.jsonl"
  cp "$ROOT/tests/fixtures/kpi-note/decisions.json" "$home/state/decisions.json"
}

seed_lead() {
  local home=$1
  signal "$home" 300 machine box 'mem_avail_mb=4000 load1=6.25 cores=8 disk_free_mb=85000'
  event "$home" 0 task.dispatched solo '"kind":"ship"'
  event "$home" 7200 task.status solo '"state":"failed","key":null,"text":" no"'
  event "$home" 7300 task.start_refused next '"answer":"memory"'
  finished "$home" 7400 solo '"type":"front-end@v2","tenant":"work"'
  message "$home" solo 7200 result '["git"]'
}

test_note_has_the_calculated_values() {
  local home lead first
  home=$(new_root_home calculated)
  lead=$(new_home calculated-lead)
  seed_root "$home"
  seed_lead "$lead"
  register_lead "$home" "$lead"
  printf '%s\n' '- far - Invented (host: far-host; root: /srv/fm; home: /srv/home; scope: x; projects: a; added 2026-01-01)' \
    >> "$home/data/secondmates.md"
  note "$home" write "$DAY" || fail "the note was not written"
  expect_field "$home" uptime 'mate: 85.7% up, minutes: up 12, absent 2, unreachable 0, planned 1, not measured 1425; orchestrator: 100% up, minutes: up 1, absent 0, unreachable 0, planned 0, not measured 1439; no value: 2 homes, 0 records'
  expect_field "$home" machines 'box: lowest memory 3000 MB, highest load 6.25 of 8 cores, lowest disk 80000 MB; no value: 1 homes, 0 records'
  expect_field "$home" early_stops_and_refused_starts 'early stops: 1; no value: 1 homes, 0 records; refused starts: 1; no value: 2 homes, 0 records'
  expect_field "$home" order_to_result 'median 1 h 15 min of 4 tasks; no value: 1 homes, 0 records'
  expect_field "$home" accepted_at_first_proof '0 of 1; no value: 1 homes, 0 records'
  expect_field "$home" reviews_for_each_item 'average 2 for 1 items; no value: 1 homes, 0 records'
  expect_field "$home" waiting_for_the_user '2 open decisions, the oldest 72 h 0 min; no value: 2 homes, 1 records'
  expect_field "$home" pr_open_to_merge 'median 2 h 0 min of 1 merges; no value: 1 homes, 1 records'
  expect_field "$home" tokens_for_each_accepted_item 'average for 1 items: input 111, output 222, cache read 333, cache write 444; no value: 1 homes, 0 records'
  expect_field "$home" work_account_part 'work 1 of 4 work tasks, personal 1; no value: 1 homes, 2 records'
  expect_field "$home" skills_for_each_type 'back-end@v1: git 1, ponytail 1; front-end@v2: git 1; no value: 1 homes, 0 records; 2 reviews have no source for their skills'
  expect_field "$home" user_corrections 'unknown - no item has a field for corrections'
  ! grep -rq 'work/items\|review-1\|example.com\|criterion' "$home/store/kpi" || fail "an item, a task, or a text is in the note"
  first=$(cat "$home/store/kpi/$DAY.md")
  note "$home" write "$DAY" || fail "the second run failed"
  [ "$(cat "$home/store/kpi/$DAY.md")" = "$first" ] || fail "a second run changed a value"
  pass "write: the note has the 12 calculated values, and a second run changes none"
}

test_empty_homes_give_unknown() {
  local home name value
  home=$(new_root_home empty)
  register_lead "$home" "$(new_home empty-lead)"
  note "$home" write "$DAY" || fail "the note was not written"
  for name in $KPIS; do
    value=$(field "$home" "$name") || fail "the note has no field $name"
    case "$value" in *'unknown - '*) ;; *) fail "$name of empty homes is not unknown: $value" ;; esac
  done
  [ "$(grep -c '^[a-z_]*: ' "$home/store/kpi/$DAY.md")" = 13 ] || fail "the note must have 12 KPIs and its source"
  pass "write: empty homes give the same 12 fields, all unknown"
}

test_values_without_a_source_are_unknown() {
  local home
  home=$(new_root_home null-tokens)
  event "$home" -100 task.dispatched review '"kind":"scout"'
  finished "$home" 200 review '"type":"reviewer@v1","item":"i","result":"pass","of":"gone"'
  note "$home" write "$DAY" || fail "the note was not written"
  expect_field "$home" tokens_for_each_accepted_item 'unknown - no accepted item has a complete token count; no value: 0 homes, 1 records'
  expect_field "$home" accepted_at_first_proof 'unknown - no first proof with a verdict on this day; no value: 0 homes, 1 records'
  expect_field "$home" early_stops_and_refused_starts 'early stops: 0; no value: 0 homes, 0 records; refused starts: unknown - no home records refused starts; no value: 1 homes, 0 records'
  expect_field "$home" work_account_part 'unknown - no work task ended on this day; no value: 0 homes, 1 records'
  pass "write: a value without a source is unknown, and never zero"
}

test_damaged_sources_do_not_stop_the_note() {
  local home
  home=$(new_root_home damaged)
  register_lead "$home" "$(new_home damaged-lead)"
  printf '%s\n' '- damaged line' >> "$home/data/secondmates.md"
  signal "$home" 10 agent 'bad name' up
  signal "$home" 20 machine box 'mem_avail_mb=x'
  event "$home" -100 task.dispatched solo '"kind":"ship"'
  finished "$home" 200 solo '"type":7,"tenant":"work","account":["x"],"tokens":{"input":"x"}'
  mkdir -p "$home/data/solo"
  mkfifo "$home/data/solo/result.json"
  printf '[1,"x",{"ts":"y"},null]\n' >> "$home/state/fleet-ledger.jsonl"
  note "$home" write "$DAY" || fail "a damaged source stopped the note"
  expect_field "$home" skills_for_each_type 'unknown - no result with its skills and type on this day; no value: 2 homes, 1 records'
  expect_field "$home" work_account_part 'unknown - no work task has an account label; no value: 2 homes, 1 records'
  ! grep -q 'bad name' "$home/store/kpi/$DAY.md" || fail "an incorrect name is in the note"
  pass "write: damaged sources give no value and do not stop the note"
}

test_undated_decisions_are_not_zero() {
  local home
  home=$(new_root_home undated)
  printf '{"items":[{"held":true,"status":"open","hold_set":null},{"held":true,"status":"open","hold_set":null}]}\n' \
    > "$home/state/decisions.json"
  note "$home" write "$DAY" || fail "the note was not written"
  expect_field "$home" waiting_for_the_user 'unknown - no open decision has a date; no value: 0 homes, 2 records'

  home=$(new_root_home no-decisions)
  printf '{"items":[{"held":true,"status":"open","hold_set":"2026-03-11T00:05:00Z"}]}\n' > "$home/state/decisions.json"
  note "$home" write "$DAY" || fail "the note was not written"
  expect_field "$home" waiting_for_the_user '0 open decisions; no value: 0 homes, 0 records'
  pass "write: open decisions without a date are unknown, and never zero"
}

test_later_write_keeps_the_known_values() {
  local home name before after
  home=$(new_root_home later)
  seed_root "$home"
  printf '\n' >> "$home/state/fleet-ledger.jsonl"
  event "$home" 100 task.start_refused next '"answer":"memory"'
  note "$home" write "$DAY" || fail "the note was not written"
  before=$(cat "$home/store/kpi/$DAY.md")
  rm "$home/state/uptime/"*.tsv "$home/config/fleet-ledger"
  CLOCK=$((NOW + 10 * 86400)) note "$home" write "$DAY" 2>/dev/null || fail "the later write failed"
  for name in $KPIS; do
    after=$(field "$home" "$name")
    grep -qxF "$name: $after" <<<"$before" || fail "a later write replaced $name with '$after'"
  done

  : > "$home/config/fleet-ledger"
  event "$home" 200 task.start_refused other '"answer":"memory"'
  CLOCK=$((NOW + 10 * 86400)) note "$home" write "$DAY" 2>/dev/null || fail "the write with a new event failed"
  case "$(field "$home" early_stops_and_refused_starts)" in *'refused starts: 2;'*) ;; *) fail "a new known value was not written" ;; esac
  pass "write: a later write replaces a known value only with a known value"
}

early_stops() {
  local at
  for at in $(seq "$2"); do
    event "$1" "$at" task.status "$3" "\"state\":\"blocked\",\"key\":\"early-stop\",\"text\":\" stop $at\""
  done
}

test_later_write_with_a_lost_home() {
  local home lead before
  home=$(new_root_home lost)
  lead=$(new_home lost-lead)
  register_lead "$home" "$lead"
  event "$home" -100 task.dispatched root-task '"kind":"ship"'
  event "$lead" -100 task.dispatched lead-task '"kind":"ship"'
  early_stops "$home" 3 root-task
  early_stops "$lead" 2 lead-task
  note "$home" write "$DAY" || fail "the note was not written"
  before='early stops: 5; no value: 0 homes, 0 records; refused starts: unknown - no home records refused starts; no value: 2 homes, 0 records'
  expect_field "$home" early_stops_and_refused_starts "$before"

  rm "$lead/config/fleet-ledger"
  note "$home" write "$DAY" 2>/dev/null || fail "the later write failed"
  expect_field "$home" early_stops_and_refused_starts "$before"

  early_stops "$lead" 4 lead-task
  note "$home" write "$DAY" || fail "the write with all homes failed"
  expect_field "$home" early_stops_and_refused_starts "${before/stops: 5/stops: 7}"
  pass "write: a later write with fewer homes keeps the old value"
}

test_result_without_a_skill() {
  local home
  home=$(new_root_home no-skill)
  event "$home" -100 task.dispatched solo '"kind":"ship"'
  finished "$home" 200 solo '"type":"front-end@v2"'
  message "$home" solo 100 result '[]'
  note "$home" write "$DAY" || fail "the note was not written"
  expect_field "$home" skills_for_each_type 'front-end@v2: no skill opened; no value: 0 homes, 0 records'
  pass "write: a result without a skill is not a result without a source"
}

test_first_day_of_the_record() {
  local home name value
  home=$(new_root_home first-day)
  event "$home" 40000 task.dispatched solo '"kind":"ship"'
  event "$home" 40600 task.status solo '"state":"done","key":null,"text":" ready"'
  note "$home" write "$DAY" || fail "the note was not written"
  expect_field "$home" order_to_result 'median 0 h 10 min of 1 tasks; no value: 0 homes, 0 records; the event record of 1 homes started during this day'
  for name in early_stops_and_refused_starts order_to_result accepted_at_first_proof reviews_for_each_item pr_open_to_merge tokens_for_each_accepted_item work_account_part skills_for_each_type; do
    value=$(field "$home" "$name")
    case "$value" in *'; the event record of 1 homes started during this day') ;; *) fail "$name does not name the part of the day: $value" ;; esac
  done
  case "$(field "$home" uptime)" in *'started during'*) fail "the uptime does not come from the event record" ;; esac
  pass "write: the first note names a record that started during its day"
}

daily() {
  CLOCK=$2 note "$1" daily
}

test_daily_run() {
  local home at
  home=$(new_root_home daily)
  daily "$home" "$((START + 86400 + 300))" || fail "a run before 00:10 failed"
  assert_absent "$home/store/kpi" "a note came before 00:10"
  daily "$home" "$NOW" || fail "the daily run failed"
  assert_present "$home/store/kpi/$DAY.md" "the note of the day before is absent"
  [ "$(cat "$home/state/uptime/last-note")" = "$DAY" ] || fail "the completed day was not saved"

  for at in 2026-03-01 2026-03-08; do : > "$home/state/uptime/$at.tsv"; done
  : > "$home/state/uptime/planned-mate"
  daily "$home" "$((NOW + 3 * 86400))" || fail "the run after missed days failed"
  for at in 11 12 13; do assert_present "$home/store/kpi/2026-03-$at.md" "the missed day $at has no note"; done
  assert_absent "$home/state/uptime/2026-03-01.tsv" "an old file stays"
  assert_present "$home/state/uptime/2026-03-08.tsv" "a file of the last eight days was removed"
  assert_present "$home/state/uptime/planned-mate" "a mark was removed"

  daily "$home" "$((NOW + 20 * 86400))" || fail "the run after a long time failed"
  assert_absent "$home/store/kpi/2026-03-23.md" "more than seven missed days were written"
  assert_present "$home/store/kpi/2026-03-24.md" "the seventh missed day has no note"
  assert_present "$home/store/kpi/2026-03-30.md" "the newest day has no note"
  pass "daily: one note for each missed day, seven at most, and old files go away"
}

wakes() {
  grep -c 'check: kpi-note' "$1/state/.wake-queue" 2>/dev/null || true
}

test_daily_failure() {
  local home
  home=$(new_root_home failure)
  mv "$home/store/.git" "$home/store/gone"
  ! daily "$home" "$NOW" 2>/dev/null || fail "a failed note must fail"
  [ "$(wakes "$home")" = 1 ] || fail "the first failure must give one wake"
  mv "$home/store/gone" "$home/store/.git"
  daily "$home" "$((NOW + 600))" || fail "a wait must not fail"
  assert_absent "$home/store/kpi" "the run was tried again before 30 minutes"
  mv "$home/store/.git" "$home/store/gone"
  ! daily "$home" "$((NOW + 1800))" 2>/dev/null || fail "a second failed note must fail"
  [ "$(wakes "$home")" = 1 ] || fail "a second failure of the day gave a wake"
  mv "$home/store/gone" "$home/store/.git"
  daily "$home" "$((NOW + 3600))" || fail "the run after the repair failed"
  assert_present "$home/store/kpi/$DAY.md" "the note is absent after the repair"
  pass "daily: a failure is tried again after 30 minutes and gives one wake"
}

test_daily_is_off_without_its_files() {
  local home
  home=$(new_root_home off)
  rm "$home/config/uptime"
  daily "$home" "$NOW" || fail "a run without config/uptime failed"
  : > "$home/config/uptime"
  printf 'path=%s\nscope=work\n' "$home/store" > "$home/config/context-store"
  daily "$home" "$NOW" || fail "a run without scope=kpi failed"
  assert_absent "$home/store/kpi" "a note was written"
  assert_absent "$home/state/uptime" "a file was written"
  ! note "$home" write 2026-03-11 2>/dev/null || fail "a day that has not ended was accepted"
  ! note "$home" write ../x 2>/dev/null || fail "an incorrect date was accepted"
  pass "daily: nothing occurs without config/uptime and scope=kpi"
}

test_note_has_the_calculated_values
test_empty_homes_give_unknown
test_values_without_a_source_are_unknown
test_damaged_sources_do_not_stop_the_note
test_undated_decisions_are_not_zero
test_later_write_keeps_the_known_values
test_later_write_with_a_lost_home
test_result_without_a_skill
test_first_day_of_the_record
test_daily_run
test_daily_failure
test_daily_is_off_without_its_files

echo "# all fm-kpi-note tests passed"
