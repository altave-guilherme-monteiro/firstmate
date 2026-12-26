#!/usr/bin/env bash
# Behavior tests for the typed hold spec, triage, and the commands the Herdr
# Decisions panel reads: hold --spec, adopt, list --json, due, decide, veto, and
# the release hygiene that keeps answered captain rows out of Queued.
# docs/decisions/0001-decisions-and-work-panels.md owns the design.
set -u

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-captain-hold-decisions)
TASKS_AXI_BIN=$(command -v tasks-axi || true)
T0=2026-11-05T10:00:00Z
T1=2026-11-05T10:30:00Z
T_LATE=2026-11-07T10:00:00Z

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

make_home() {
  local home="$TMP_ROOT/$1" fakebin
  mkdir -p "$home/data" "$home/state" "$home/config" "$home/projects"
  fm_test_tasks_toml "$home/.tasks.toml"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$home/data/backlog.md"
  fakebin=$(fm_fakebin "$home")
  fm_fake_exit0 "$fakebin" tmux treehouse no-mistakes gh gh-axi
  printf '%s\n' "$home"
}

captain() {
  local home=$1 now=$2
  shift 2
  PATH="$home/fakebin:$PATH" REAL_TASKS_AXI="$TASKS_AXI_BIN" FM_CAPTAIN_HOLD_NOW="$now" \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_CONFIG_OVERRIDE="$home/config" "$ROOT/bin/fm-captain-hold.sh" "$@"
}

tasks_in() {
  local home=$1
  shift
  (cd "$home" && tasks-axi "$@")
}

write_spec() {
  local path=$1
  cat > "$path" <<'EOF'
{"kind":"question","origin":"sauron-merge","questions":[
{"id":"d1","text":"Merge branch X to main?","options":[{"id":"yes","label":"Yes"},{"id":"no","label":"No"}],"recommendation":"yes","class":"merge","undo_cost":"hours","blocks":["ship-x"]},
{"id":"d5","text":"Rename the helper?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"recommendation":"a","class":"none","undo_cost":"minutes","blocks":["ship-x"]},
{"id":"d6","text":"Which log format?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"recommendation":"b","class":"none","undo_cost":"hours"},
{"id":"d4","text":"Which image do the rigs run?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"class":"none","undo_cost":"days"}
]}
EOF
}

hold_plan() {
  local home=$1
  local spec="$home/spec.json"
  write_spec "$spec"
  tasks_in "$home" add ship-x "Ship X" --kind ship --repo sample >/dev/null || return 1
  captain "$home" "$T0" hold sauron-merge-plan --spec "$spec" --repo sample
}

items_of() {
  captain "$1" "$2" list --json | jq -c '.items'
}

assert_eq() {
  [ "$1" = "$2" ] || fail "$3: expected '$2', got '$1'"
}

test_hold_spec_computes_quadrants_and_stores_one_record() {
  local home out
  home=$(make_home spec)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  out=$(items_of "$home" "$T0")
  assert_eq "$(printf '%s' "$out" | jq -r '[.[] | "\(.question_id)=\(.quadrant)"] | join(",")')" \
    "d1=1,d5=3,d6=4,d4=2" "quadrants of the sample plan"
  assert_eq "$(printf '%s' "$out" | jq -r '[.[] | "\(.question_id)=\(.group)"] | join(",")')" \
    "d1=now,d5=orchestrator_pending,d6=orchestrator_pending,d4=this_week" "groups before triage"
  pass "hold --spec computes a quadrant for each question"
}

test_hold_spec_links_blocked_tasks_to_the_hold() {
  local home
  home=$(make_home blocks)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  tasks_in "$home" show ship-x --full | grep -q 'sauron-merge-plan' \
    || fail "the blocked ship does not record the hold as its dependency"
  pass "hold --spec records the dependency of a blocked task"
}

test_hold_spec_refuses_topic_lists_and_unsafe_quadrants() {
  local home spec
  home=$(make_home refuse)
  spec="$home/bad.json"
  printf '%s' '{"kind":"question","questions":[{"id":"q","text":"A? B?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"class":"none","undo_cost":"hours"}]}' > "$spec"
  captain "$home" "$T0" hold bad-topic --spec "$spec" --repo sample >/dev/null 2>"$home/err" \
    && fail "a topic list was accepted"
  grep -q 'more than one question' "$home/err" || fail "the refusal does not name the topic list"
  printf '%s' '{"kind":"question","questions":[{"id":"q","text":"Delete the cache?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"recommendation":"a","class":"delete","undo_cost":"hours","quadrant_override":4,"reason":"cheap"}]}' > "$spec"
  captain "$home" "$T0" hold bad-override --spec "$spec" --repo sample >/dev/null 2>"$home/err" \
    && fail "a never-auto question reached quadrant 4"
  grep -q 'never-auto' "$home/err" || fail "the refusal does not name the never-auto class"
  tasks_in "$home" show bad-topic >/dev/null 2>&1 && fail "a refused spec created a task"
  pass "hold --spec refuses topic lists and never-auto overrides before any write"
}

test_due_lists_only_questions_past_their_ttl() {
  local home rows
  home=$(make_home due)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  assert_eq "$(captain "$home" "$T1" due | cut -f2 | sort | tr '\n' ,)" "d5,d6," "due rows before the 4 hour mark"
  rows=$(captain "$home" 2026-11-05T15:00:00Z due)
  assert_eq "$(printf '%s\n' "$rows" | cut -f2 | sort | tr '\n' ,)" "d1,d5,d6," "due rows after the 4 hour mark"
  assert_eq "$(printf '%s\n' "$rows" | awk -F '\t' '$2 == "d1" { print $5 }')" "1" "bucket of the first re-remind"
  assert_eq "$(captain "$home" 2026-11-09T15:00:00Z due | cut -f2 | sort | tr '\n' ,)" "d1,d4,d5,d6," "due rows after 3 days"
  pass "due lists each open question whose TTL passed"
}

test_decide_auto_applies_cheap_questions_and_refuses_never_auto() {
  local home
  home=$(make_home auto)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  captain "$home" "$T1" decide sauron-merge-plan d5 --auto >/dev/null || fail "quadrant 3 was not applied"
  captain "$home" "$T1" decide sauron-merge-plan d6 --auto >/dev/null || fail "quadrant 4 was not applied"
  captain "$home" "$T1" decide sauron-merge-plan d1 --auto >/dev/null 2>&1 && fail "a merge question was applied"
  captain "$home" "$T1" decide sauron-merge-plan d4 --auto >/dev/null 2>&1 && fail "a question without recommendation was applied"
  assert_eq "$(items_of "$home" "$T1" | jq -r '[.[] | "\(.question_id)=\(.group)"] | join(",")')" \
    "d1=now,d5=applied,d6=decided_for_you,d4=this_week" "groups after triage"
  assert_eq "$(items_of "$home" "$T1" | jq -r '.[] | select(.question_id == "d5") | .veto_until')" \
    "2026-11-06T10:30:00Z" "veto time"
  pass "decide --auto applies quadrant 3 and 4 and refuses never-auto classes"
}

test_user_answers_close_the_task_with_one_record() {
  local home
  home=$(make_home answers)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  captain "$home" "$T1" decide sauron-merge-plan d5 --auto >/dev/null
  captain "$home" "$T1" decide sauron-merge-plan d6 --auto >/dev/null
  captain "$home" "$T1" decide sauron-merge-plan d1 --option yes >/dev/null || fail "answer refused"
  assert_eq "$(tasks_in "$home" show sauron-merge-plan | sed -n 's/^  state: //p')" "queued" "state with a question open"
  captain "$home" "$T1" decide sauron-merge-plan d4 --option b --note "rigs run image B" >/dev/null || fail "last answer refused"
  assert_eq "$(tasks_in "$home" show sauron-merge-plan | sed -n 's/^  state: //p')" "done" "state after the last answer"
  tasks_in "$home" show sauron-merge-plan --full | grep -q 'd5: a - A (auto' || fail "record omits the automatic decision"
  tasks_in "$home" show sauron-merge-plan --full | grep -q 'd1: yes - Yes (user)' || fail "record omits the words of the option"
  assert_eq "$(items_of "$home" "$T1")" "[]" "items after closure"
  assert_eq "$(captain "$home" "$T1" list --json --decided-since 2026-11-05T00:00:00Z | jq -r '[.items[] | .question_id] | join(",")')" \
    "d5,d6" "digest after closure"
  pass "answers close the task when no question stays open and the digest keeps automatic decisions"
}

test_veto_reopens_inside_the_window_and_refuses_after_it() {
  local home out
  home=$(make_home veto)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  captain "$home" "$T1" decide sauron-merge-plan d5 --auto >/dev/null
  captain "$home" "$T1" veto sauron-merge-plan d5 >/dev/null || fail "veto inside the window was refused"
  out=$(items_of "$home" "$T1" | jq -c '.[] | select(.question_id == "d5")')
  assert_eq "$(printf '%s' "$out" | jq -r '"\(.status) \(.quadrant) \(.group) \(.vetoed)"')" "open 2 this_week true" "reopened question"
  printf '%s' "$out" | jq -e '.override_reason | test("Vetoed")' >/dev/null || fail "the panel has no veto reason"
  captain "$home" "$T1" decide sauron-merge-plan d5 --auto >/dev/null 2>&1 && fail "a vetoed question was applied again"
  captain "$home" "$T1" veto sauron-merge-plan d6 >/dev/null 2>&1 && fail "an unapplied question was vetoed"
  pass "veto reopens an applied question as quadrant 2"
}

test_veto_of_a_closed_task_holds_a_new_task_and_steers_the_origin() {
  local home sender
  home=$(make_home veto-closed)
  sender="$home/send.sh"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/send.log"\n' "$home" > "$sender"
  chmod +x "$sender"
  printf 'project=sample\n' > "$home/state/sauron-merge.meta"
  printf '%s' '{"kind":"question","origin":"sauron-merge","questions":[{"id":"d6","text":"Which log format?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"recommendation":"b","class":"none","undo_cost":"hours"}]}' > "$home/one.json"
  captain "$home" "$T0" hold log-format --spec "$home/one.json" --repo sample >/dev/null
  captain "$home" "$T1" decide log-format d6 --auto >/dev/null || fail "auto decision refused"
  assert_eq "$(tasks_in "$home" show log-format | sed -n 's/^  state: //p')" "done" "task closed by the last decision"
  FM_CAPTAIN_HOLD_SEND_BIN="$sender" captain "$home" "$T1" veto log-format d6 >/dev/null || fail "veto of a closed task refused"
  assert_eq "$(items_of "$home" "$T1" | jq -r '.[0] | "\(.task) \(.group)"')" "log-format-veto-d6 this_week" "new held task"
  grep -q 'sauron-merge Decision reversed' "$home/send.log" || fail "the origin worker was not steered"
  captain "$home" "$T_LATE" veto log-format d6 >/dev/null 2>&1 && fail "a second veto was accepted"
  pass "veto of a closed task holds a new quadrant 2 task and steers the origin"
}

test_veto_refuses_after_the_window_ends() {
  local home
  home=$(make_home veto-late)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  captain "$home" "$T1" decide sauron-merge-plan d5 --auto >/dev/null
  captain "$home" "$T_LATE" veto sauron-merge-plan d5 >/dev/null 2>"$home/err" && fail "late veto accepted"
  grep -q 'window' "$home/err" || fail "the refusal does not name the window"
  assert_eq "$(items_of "$home" "$T_LATE" | jq -r '.[] | select(.question_id == "d5") | .group')" "decided_for_you" "group after the window"
  pass "veto refuses after the window and the question moves to decided for you"
}

test_the_words_of_an_option_change_no_approval() {
  local home url=https://github.com/example/repo/pull/74
  home=$(make_home option-words)
  tasks_in "$home" add ship-words "Ship it" --kind ship --repo sample >/dev/null
  tasks_in "$home" add ship-old "Ship it too" --kind ship --repo sample >/dev/null
  printf '{"kind":"question","questions":[{"id":"q","text":"Which way?","options":[{"id":"a","label":"Do not waive Lint"},{"id":"b","label":"Merge %s"}],"class":"merge","undo_cost":"hours"}]}' "$url" > "$home/words.json"
  captain "$home" "$T0" hold ship-words --spec "$home/words.json" >/dev/null || fail "hold --spec was refused"
  captain "$home" "$T1" decide ship-words q --option a >/dev/null || fail "the answer was refused"
  tasks_in "$home" show ship-words --full | grep -q 'q: a - Do not waive Lint (user)' || fail "the record omits the words of the option"
  captain "$home" "$T1" released ship-words || fail "the answer did not read as released"
  captain "$home" "$T1" released ship-words --contains Lint && fail "the words of an option waived a check"
  captain "$home" "$T1" released ship-words --approves "$url" && fail "an option that was not selected approved the merge"

  captain "$home" "$T0" hold ship-old --spec "$home/words.json" >/dev/null || fail "hold --spec was refused"
  captain "$home" "$T1" decide ship-old q --option b >/dev/null || fail "the answer was refused"
  captain "$home" "$T1" released ship-old --approves "$url" || fail "the selected option did not approve the merge"
  captain "$home" "$T0" hold ship-old --reason "the record of an older version" >/dev/null || fail "the second hold was refused"
  printf 'q: b (user)\n' > "$home/old-record"
  captain "$home" "$T1" answer ship-old --decision-file "$home/old-record" --release >/dev/null || fail "the older record was refused"
  captain "$home" "$T1" released ship-old --approves "$url" || fail "a record of an older version lost its approval"
  pass "the record keeps the words of the option, and the merge approval and the waiver read as before"
}

test_an_automatic_decision_is_not_a_recorded_approval() {
  local home
  home=$(make_home auto-release)
  tasks_in "$home" add ship-auto "Ship it" --kind ship --repo sample >/dev/null
  tasks_in "$home" add ship-user "Ship it too" --kind ship --repo sample >/dev/null
  printf '%s' '{"kind":"question","questions":[{"id":"d6","text":"Which log format?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"recommendation":"b","class":"none","undo_cost":"hours"}]}' > "$home/one.json"
  captain "$home" "$T0" hold ship-auto --spec "$home/one.json" --repo sample >/dev/null || fail "hold refused"
  captain "$home" "$T0" hold ship-user --spec "$home/one.json" --repo sample >/dev/null || fail "hold refused"
  captain "$home" "$T1" decide ship-auto d6 --auto >/dev/null || fail "auto decision refused"
  captain "$home" "$T1" released ship-auto && fail "an automatic decision read as the user's approval"
  captain "$home" "$T1" decide ship-user d6 --option b >/dev/null || fail "user decision refused"
  captain "$home" "$T1" released ship-user || fail "the user's decision did not read as released"
  pass "released refuses a release that an automatic decision wrote"
}

test_adopt_holds_a_status_line_and_closes_its_key() {
  local home
  home=$(make_home adopt)
  printf 'needs-decision [at=1] [key=dds-upgrade]: Upgrade the DDS stack on cam3?\n' > "$home/state/x35.status"
  assert_eq "$(captain "$home" "$T0" list --json | jq -r '.drift[] | select(.type == "unfiled") | .key')" "dds-upgrade" "unfiled row"
  captain "$home" "$T0" adopt "$home/state/x35.status" dds-upgrade >/dev/null || fail "adopt refused a parsable line"
  assert_eq "$(items_of "$home" "$T0" | jq -r '.[0] | "\(.task) \(.group)"')" "dds-upgrade this_week" "adopted item"
  assert_eq "$(captain "$home" "$T0" list --json | jq -r '[.drift[] | select(.type == "unfiled")] | length')" "0" "unfiled rows after adopt"
  tail -1 "$home/state/x35.status" | grep -q 'captain-held.*key=dds-upgrade' || fail "the status key was not closed"
  pass "adopt turns an open needs-decision line into a held task and closes the key"
}

test_adopt_leaves_an_unparsable_line_unfiled() {
  local home rc=0
  home=$(make_home adopt-unfiled)
  printf 'needs-decision [at=1] [key=topics]: Which DDS? Which cam3.json? Which zones?\n' > "$home/state/x35.status"
  captain "$home" "$T0" adopt "$home/state/x35.status" topics > "$home/out" || rc=$?
  assert_eq "$rc" "3" "adopt exit status for a topic list"
  grep -q '^unfiled: topics' "$home/out" || fail "adopt did not name the unfiled key"
  tasks_in "$home" show topics >/dev/null 2>&1 && fail "adopt created a task for an unparsable line"
  assert_eq "$(captain "$home" "$T0" list --json | jq -r '[.drift[] | select(.type == "unfiled")] | length')" "1" "row stays unfiled"
  pass "adopt leaves a topic list unfiled"
}

test_list_reports_answered_by_events() {
  local home
  home=$(make_home events)
  printf '%s' '{"kind":"question","origin":"span","watch_key":"low-memory-cache","questions":[{"id":"mem","text":"Free memory first?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"class":"none","undo_cost":"days"}]}' > "$home/mem.json"
  captain "$home" "$T0" hold span-memory-call --spec "$home/mem.json" --repo sample >/dev/null
  printf 'needs-decision [at=1] [key=low-memory-cache]: memory is low\nresolved [at=2] [key=low-memory-cache]: memory 5.4 GB available\n' > "$home/state/span.status"
  assert_eq "$(captain "$home" "$T0" list --json | jq -r '.drift[] | select(.type == "answered_by_events") | .task')" "span-memory-call" "answered by events row"
  pass "list reports a held call answered by events"
}

test_list_legacy_hold_without_spec_shows_in_this_week() {
  local home
  home=$(make_home legacy)
  captain "$home" "$T0" hold old-call --title "Old call" --reason "decide the old call" --repo sample >/dev/null
  assert_eq "$(items_of "$home" "$T0" | jq -r '.[0] | "\(.task) \(.group) \(.legacy)"')" "old-call this_week true" "legacy item"
  assert_eq "$(items_of "$home" "$T0" | jq -r '.[0].reason')" "decide the old call" "legacy reason is decoded"
  assert_eq "$(items_of "$home" "$T0" | jq -r '.[0].body | startswith("Captain hold set:")')" "true" "legacy body is carried"
  pass "list shows a hold without a spec as a legacy this_week item"
}

test_list_all_homes_reads_registered_leads_and_flags_stale_summaries() {
  local main lead out
  main=$(make_home main)
  lead=$(make_home lead)
  printf -- '- lead - charter (home: %s; scope: x; projects: ; added 2026-10-31)\n' "$lead" > "$main/data/secondmates.md"
  captain "$main" "$T0" hold main-call --title "Main call" --reason "main decision" --repo sample >/dev/null
  captain "$lead" "$T0" hold lead-call --title "Lead call" --reason "lead decision" --repo sample >/dev/null
  printf 'working [at=1]: x\n' > "$main/state/lead.status"
  touch -d '2026-11-01 00:00:00' "$main/state/lead.status"
  out=$(captain "$main" 2026-11-05T10:00:00Z list --json --all-homes)
  assert_eq "$(printf '%s' "$out" | jq -r '[.items[].task] | sort | join(",")')" "lead-call,main-call" "tasks of both homes"
  assert_eq "$(printf '%s' "$out" | jq -r '[.homes[].id] | join(",")')" "main,lead" "homes read"
  assert_eq "$(printf '%s' "$out" | jq -r '[.drift[] | select(.type == "stale_summary")] | length')" "1" "stale summary row"
  pass "list --all-homes reads each registered lead and flags a stale lead log"
}

test_list_gives_the_until_date_and_keeps_the_item() {
  local home out
  home=$(make_home until)
  captain "$home" "$T0" hold later-call --title "Later, with commas" --reason "r" --repo sample --until 2099-01-01 >/dev/null
  captain "$home" "$T0" hold past-call --title "Past, with commas" --reason "r" --repo sample --until 2020-01-01 >/dev/null
  captain "$home" "$T0" hold plain-call --title "Plain" --reason "r" --repo sample >/dev/null
  out=$(items_of "$home" "$T0" | jq -r '[.[] | "\(.task)=\(.hold_until)"] | sort | join(" ")')
  assert_eq "$out" "later-call=2099-01-01 past-call=2020-01-01 plain-call=null" "hold_until and the items"
  printf 'yes\n' > "$home/decision.txt"
  captain "$home" "$T1" answer past-call --decision-file "$home/decision.txt" --release >/dev/null || fail "release refused"
  assert_eq "$(items_of "$home" "$T1" | jq -r '[.[].task] | sort | join(",")')" "later-call,plain-call" "a released hold left the list"
  pass "list gives the date of a deferred hold and keeps it after the date"
}

test_list_names_each_lead_home_it_could_not_read() {
  local main locked out
  main=$(make_home unread-main)
  locked=$(make_home unread-locked)
  rm "$locked/data/backlog.md"
  mkdir "$locked/data/backlog.md"
  printf -- '- gone - charter (home: %s; scope: x; projects: ; added 2026-10-31)\n' "$TMP_ROOT/no-such-home" > "$main/data/secondmates.md"
  printf -- '- locked - charter (home: %s; scope: x; projects: ; added 2026-10-31)\n' "$locked" >> "$main/data/secondmates.md"
  captain "$main" "$T0" hold main-call --title "Main call" --reason "r" --repo sample >/dev/null
  out=$(captain "$main" "$T0" list --json --all-homes)
  assert_eq "$(printf '%s' "$out" | jq -r '[.unread_homes[].id] | join(",")')" "gone,locked" "unread homes"
  assert_eq "$(printf '%s' "$out" | jq -r '[.drift[] | select(.type == "unreadable_home")] | length')" "2" "drift rows"
  assert_eq "$(printf '%s' "$out" | jq -r '[.items[].task] | join(",")')" "main-call" "items of the read home"
  assert_eq "$(captain "$locked" "$T0" list --json | jq -r '[.unread_homes[].id] | join(",")')" "main" "own home unread"
  pass "list names each home that it could not read"
}

hold_filled_questions() {
  local home=$1 task=$2 count=$3 filler=$4
  jq -n --argjson count "$count" --argjson filler "$filler" '
    ("x" * $filler) as $fill
    | {kind:"question", origin:"filled", watch_key:"filled-key", questions:[range($count) | {
        id:"q\(.)", text:"Question \(.) \($fill)?", context:"Context \($fill)", details:{text:[range(6) | "Detail \(.) \($fill)"]},
        options:[{id:"a", label:"A"}, {id:"b", label:"B"}], recommendation:"a", class:"merge", undo_cost:"hours", blocks:["ship-x"]}]}' \
    > "$home/$task.json"
  captain "$home" "$T0" hold "$task" --spec "$home/$task.json" --title "Filled call $task" --repo sample >/dev/null
}

filled_status_log() {
  printf 'needs-decision [at=1] [key=filled-key]: memory is low\nresolved [at=2] [key=filled-key]: memory is free\n' > "$1/state/filled.status"
  printf 'needs-decision [at=1] [key=not-filed]: which image\n' > "$1/state/other.status"
}

without_filler() {
  jq -S --arg prefix "$1" 'walk(if type == "string" then gsub("x{5,}"; "xxxxx") | gsub("/\($prefix)-"; "/") else . end)'
}

list_of_a_fleet() {
  local prefix=$1 filler=$2 main lead home
  main=$(make_home "$prefix-main")
  hold_filled_questions "$main" filled-call 15 "$filler" || return 1
  filled_status_log "$main"
  for lead in lead-1 lead-2 lead-3 lead-4 lead-5; do
    home=$(make_home "$prefix-$lead")
    cp "$main/data/backlog.md" "$home/data/backlog.md"
    filled_status_log "$home"
    printf -- '- %s - charter (home: %s; scope: x; projects: ; added 2026-10-31)\n' "$lead" "$home" >> "$main/data/secondmates.md"
  done
  printf -- '- gone - charter (home: %s; scope: x; projects: ; added 2026-10-31)\n' "$TMP_ROOT/$prefix-gone" >> "$main/data/secondmates.md"
  printf 'working [at=1]: x\n' > "$main/state/lead-1.status"
  touch -d '2026-11-01 00:00:00' "$main/state/lead-1.status"
  captain "$main" "$T_LATE" list --json --all-homes
}

test_list_of_many_homes_with_long_questions_is_complete() {
  local small large
  small=$(list_of_a_fleet small 5) || fail "the list of short questions failed"
  large=$(list_of_a_fleet large 280) || fail "the list of long questions failed"
  [ "${#large}" -gt 200000 ] || fail "the long list has only ${#large} bytes"
  assert_eq "$(printf '%s' "$large" | jq '.items | length')" "90" "items of all homes"
  assert_eq "$(printf '%s' "$large" | jq -c '[.drift | group_by(.type)[] | {key:.[0].type, value:length}] | from_entries')" \
    '{"answered_by_events":6,"stale_summary":1,"ttl_due":90,"unfiled":6,"unreadable_home":1}' "drift rows of all homes"
  assert_eq "$(printf '%s' "$large" | jq -r '[.unread_homes[].id] | join(",")')" "gone" "unread homes"
  [ "$(printf '%s' "$large" | without_filler large)" = "$(printf '%s' "$small" | without_filler small)" ] \
    || fail "the long list differs from the short list in more than the filler"
  pass "list of many homes with long questions is complete"
}

test_list_of_one_home_above_the_argument_limit_is_complete() {
  local main lead own all task
  lead=$(make_home big-lead)
  for task in filled-one filled-two filled-three filled-four; do
    hold_filled_questions "$lead" "$task" 20 280 || fail "the long hold $task was refused"
  done
  own=$(captain "$lead" "$T_LATE" list --json) || fail "the list of one large home failed"
  [ "${#own}" -gt 131072 ] || fail "the list of one home has only ${#own} bytes"
  assert_eq "$(printf '%s' "$own" | jq -c '[(.items | length), (.drift | length)]')" "[80,80]" "items and drift rows of the large home"
  main=$(make_home big-main)
  printf -- '- lead - charter (home: %s; scope: x; projects: ; added 2026-10-31)\n' "$lead" > "$main/data/secondmates.md"
  all=$(captain "$main" "$T_LATE" list --json --all-homes) || fail "the list with one large lead home failed"
  assert_eq "$(printf '%s' "$all" | jq -c '.unread_homes')" "[]" "the large home is read"
  [ "$(printf '%s' "$all" | jq -S '[.items, .drift]')" = "$(printf '%s' "$own" | jq -S '[.items, .drift]')" ] \
    || fail "the list of the main home differs from the list of the large home"
  pass "list of one home above the argument limit is complete"
}

test_list_shows_a_vetoed_decision_as_vetoed() {
  local home out
  home=$(make_home vetoed)
  printf '%s' '{"kind":"question","questions":[{"id":"d6","text":"Which log format?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"recommendation":"b","class":"none","undo_cost":"hours"}]}' > "$home/one.json"
  captain "$home" "$T0" hold log-format --spec "$home/one.json" --repo sample >/dev/null
  captain "$home" "$T1" decide log-format d6 --auto >/dev/null || fail "auto decision refused"
  out=$(captain "$home" "$T1" list --json --decided-since "$T0" | jq -r '.items[] | "\(.task) \(.vetoed) \(.reopened_as)"')
  assert_eq "$out" "log-format false null" "an applied decision before the veto"
  captain "$home" "$T1" veto log-format d6 >/dev/null || fail "veto refused"
  out=$(captain "$home" "$T1" list --json --decided-since "$T0" | jq -r '[.items[] | "\(.task) \(.status) \(.vetoed) \(.reopened_as)"] | sort | join("; ")')
  assert_eq "$out" "log-format applied true log-format-veto-d6; log-format-veto-d6 open true null" "the vetoed decision and the open question"
  pass "list shows that a decision was vetoed and that the question is open again"
}

test_release_of_a_captain_row_removes_it_from_queued() {
  local home
  home=$(make_home release)
  captain "$home" "$T0" hold gate-call --title "Gate call" --reason "approve the gate" --repo sample >/dev/null
  printf 'approved\n' > "$home/decision.txt"
  captain "$home" "$T1" answer gate-call --decision-file "$home/decision.txt" --release >/dev/null || fail "release refused"
  tasks_in "$home" list --state queued | grep -q 'gate-call' && fail "a released captain row stays Queued"
  captain "$home" "$T1" answer gate-call --decision-file "$home/decision.txt" --release >/dev/null || fail "release replay refused"
  tasks_in "$home" add ship-y "Ship Y" --kind ship --repo sample >/dev/null
  captain "$home" "$T1" hold ship-y --reason "approve the ship" >/dev/null
  captain "$home" "$T1" answer ship-y --decision-file "$home/decision.txt" --release >/dev/null || fail "ship release refused"
  tasks_in "$home" list --state queued | grep -q 'ship-y' || fail "a released ship row left Queued"
  pass "release closes a captain row and keeps a work row queued"
}

test_hold_spec_keeps_context_and_details_and_refuses_bad_types() {
  local home spec out
  home=$(make_home details)
  spec="$home/rich.json"
  printf '%s' '{"kind":"question","questions":[{"id":"q","text":"Merge the migration?","options":[{"id":"a","label":"Merge"},{"id":"b","label":"Wait"}],"recommendation":"a","class":"merge","undo_cost":"hours","context":"Blocks the redo.","details":{"text":["One.","Two."],"table":[["Rig","Count"],["X43","116"]],"links":[["PR 1","https://example.test/pr/1"]]}}]}' > "$spec"
  captain "$home" "$T0" hold rich-call --spec "$spec" --repo sample >/dev/null || fail "a spec with context and details was refused"
  out=$(items_of "$home" "$T0")
  assert_eq "$(printf '%s' "$out" | jq -r '.[0].context')" "Blocks the redo." "context in list --json"
  assert_eq "$(printf '%s' "$out" | jq -c '.[0].details.table')" '[["Rig","Count"],["X43","116"]]' "details table in list --json"
  assert_eq "$(printf '%s' "$out" | jq -c '.[0].details.links')" '[["PR 1","https://example.test/pr/1"]]' "details links in list --json"
  printf '%s' '{"kind":"question","questions":[{"id":"q","text":"Merge it?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"class":"none","undo_cost":"days","context":"line one\nline two"}]}' > "$spec"
  captain "$home" "$T0" hold bad-context --spec "$spec" --repo sample >/dev/null 2>"$home/err" && fail "a multi-line context was accepted"
  grep -q 'context must be one line' "$home/err" || fail "the refusal does not name the context"
  printf '%s' '{"kind":"question","questions":[{"id":"q","text":"Merge it?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"class":"none","undo_cost":"days","details":{"table":[["a",1]]}}]}' > "$spec"
  captain "$home" "$T0" hold bad-details --spec "$spec" --repo sample >/dev/null 2>"$home/err" && fail "a non-string table cell was accepted"
  grep -q 'details must hold' "$home/err" || fail "the refusal does not name the details"
  pass "hold --spec keeps context and details and refuses wrong types"
}

test_re_hold_never_reopens_an_answered_question() {
  local home spec out before
  home=$(make_home rehold)
  spec="$home/again.json"
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  before=$(items_of "$home" "$T0" | jq -r '.[0].hold_set')
  captain "$home" "$T1" decide sauron-merge-plan d1 --option yes >/dev/null || fail "answer was refused"
  out=$(items_of "$home" "$T1")
  assert_eq "$(printf '%s' "$out" | jq -r '[.[].question_id] | sort | join(",")')" "d4,d5,d6" "an answered question must leave list --json"
  assert_eq "$(printf '%s' "$out" | jq -r '.[0].answered_count')/$(printf '%s' "$out" | jq -r '.[0].question_count')" "1/4" "answered N of M"
  write_spec "$spec"
  captain "$home" "$T1" hold sauron-merge-plan --spec "$spec" >/dev/null 2>"$home/err" && fail "a re-hold that repeats an answered id was accepted"
  grep -q 'repeats an answered question id' "$home/err" || fail "the refusal does not name the answered id: $(cat "$home/err")"
  printf '%s' '{"kind":"question","questions":[{"id":"d4","text":"Which image do the rigs run?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"class":"none","undo_cost":"days"}]}' > "$spec"
  captain "$home" "$T_LATE" hold sauron-merge-plan --spec "$spec" >/dev/null || fail "a re-hold of an open question was refused"
  out=$(items_of "$home" "$T_LATE")
  assert_eq "$(printf '%s' "$out" | jq -r '[.[].question_id] | sort | join(",")')" "d4,d5,d6" "a re-hold of open ids must add nothing"
  assert_eq "$(printf '%s' "$out" | jq -r '.[0].hold_set')" "$before" "a re-hold must keep the age of the card"
  printf '%s' '{"kind":"question","questions":[{"id":"d9","text":"Follow-up: roll back on failure?","options":[{"id":"y","label":"Yes"},{"id":"n","label":"No"}],"recommendation":"y","class":"none","undo_cost":"minutes"}]}' > "$spec"
  captain "$home" "$T_LATE" hold sauron-merge-plan --spec "$spec" >/dev/null || fail "a follow-up question id was refused"
  out=$(items_of "$home" "$T_LATE")
  assert_eq "$(printf '%s' "$out" | jq -r '[.[] | select(.added_at != null) | .question_id] | join(",")')" "d9" "only the new question carries added_at"
  assert_eq "$(printf '%s' "$out" | jq -r '.[0].answered_count')/$(printf '%s' "$out" | jq -r '.[0].question_count')" "1/5" "answered N of M after a follow-up"
  assert_eq "$(printf '%s' "$out" | jq -r '.[0].hold_set')" "$before" "a follow-up must keep the age of the card"
  pass "a re-hold merges new question ids, keeps answered questions closed, and refuses a repeated answered id"
}

test_a_changed_open_question_is_refused() {
  local home spec change url=https://github.com/example/repo/pull/7
  home=$(make_home changed-question)
  spec="$home/again.json"
  printf '{"kind":"question","questions":[{"id":"q","text":"Merge it?","options":[{"id":"a","label":"Wait"},{"id":"b","label":"Merge %s"}],"class":"merge","undo_cost":"hours"}]}' "$url" >"$home/first.json"
  tasks_in "$home" add ship-it "Ship it" --kind ship --repo sample >/dev/null
  captain "$home" "$T0" hold ship-it --spec "$home/first.json" >/dev/null || fail "hold --spec was refused"
  for change in '.options = [{"id":"a","label":"Merge now"},{"id":"b","label":"Hold it"}]' '.options += [{"id":"c","label":"Later"}]' \
    '.text = "Merge the other one?"' '.class = "none"' '.recommendation = "b"' '.undo_cost = "irreversible"'; do
    jq -c "(.questions[0]) |= ($change)" "$home/first.json" >"$spec"
    captain "$home" "$T1" hold ship-it --spec "$spec" >/dev/null 2>"$home/err" && fail "a changed open question was accepted: $change"
    grep -q 'changes an open question (q)' "$home/err" || fail "the refusal does not name the question: $(cat "$home/err")"
  done
  assert_eq "$(items_of "$home" "$T1" | jq -r '.[0].options | map(.label) | join("|")')" "Wait|Merge $url" "the options after the refusals"
  captain "$home" "$T1" hold ship-it --spec "$home/first.json" >/dev/null || fail "the same question was refused"
  captain "$home" "$T1" decide ship-it q --option a >/dev/null || fail "the answer was refused"
  captain "$home" "$T1" released ship-it --approves "$url" && fail "an answer that is not the merge approved it"
  pass "an open question cannot change under the same id"
}

test_adopt_of_a_changed_question_keeps_the_key_open() {
  local home status start='Upgrade the DDS stack on the third camera of the rig that holds the long capture of this week'
  home=$(make_home adopt-changed)
  status="$home/state/x35.status"
  printf 'needs-decision [at=1] [key=dds-upgrade]: %s, on Friday?\n' "$start" > "$status"
  captain "$home" "$T0" adopt "$status" dds-upgrade >/dev/null || fail "adopt refused a parsable line"
  printf 'needs-decision [at=2] [key=dds-upgrade]: %s, on Monday?\n' "$start" >> "$status"
  captain "$home" "$T1" adopt "$status" dds-upgrade >/dev/null 2>"$home/err" && fail "a changed question was adopted under the same key"
  grep -q 'changes an open question (call)' "$home/err" || fail "the refusal does not name the question: $(cat "$home/err")"
  tail -1 "$status" | grep -q '^needs-decision' || fail "the key of the changed question was closed"
  assert_eq "$(items_of "$home" "$T1" | jq -r '.[0].text')" "$start, on Friday?" "the recorded question"
  pass "adopt of a changed question keeps its key open"
}

test_answer_reaches_the_lead_status_and_the_main_wake() {
  local main lead out
  main=$(make_home answer-main)
  lead=$(make_home answer-lead)
  printf 'sample-lead\n' > "$lead/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$main" > "$lead/.fm-secondmate-parent"
  printf 'working [at=1]: building\n' > "$lead/state/origin-ship.status"
  fm_write_meta "$lead/state/origin-ship.meta" "window=firstmate:fm-origin-ship" "kind=ship" "mode=ship" "project=alpha"
  hold_plan "$lead" >/dev/null || fail "hold --spec was refused in the lead home"
  captain "$lead" "$T1" decide sauron-merge-plan d1 --option no --note "wait for the sandbox" >/dev/null || fail "answer refused"
  grep -q 'resolved .*key=captain-hold-sauron-merge-plan-d1.*decision answered: sauron-merge-plan d1 -> No; note: wait for the sandbox' "$lead/state/sauron-merge-plan.status" \
    || fail "no answer line in the lead home: $(cat "$lead/state/sauron-merge-plan.status" 2>&1)"
  grep -q "decision answered: $lead sauron-merge-plan d1 -> No" "$main/state/.wake-queue" \
    || fail "no main wake for the answer: $(cat "$main/state/.wake-queue" 2>&1)"
  captain "$lead" "$T1" decide sauron-merge-plan d4 --option - --note "use image B" >/dev/null || fail "comment-only answer refused"
  grep -q 'd4 -> comment only; note: use image B' "$lead/state/sauron-merge-plan.status" || fail "the comment-only answer has no status line"
  grep -q "sauron-merge-plan d4 -> comment only" "$main/state/.wake-queue" || fail "the comment-only answer has no main wake"
  out=$(captain "$lead" "$T1" list --json | jq -r '[.items[] | select(.question_id == "d4")] | length')
  assert_eq "$out" "0" "the comment-only answer must close its question"
  pass "an answer appends the lead status line and queues the main wake, comment-only answers included"
}

test_answer_in_the_main_home_queues_its_own_wake() {
  local home
  home=$(make_home answer-solo)
  hold_plan "$home" >/dev/null || fail "hold --spec was refused"
  captain "$home" "$T1" decide sauron-merge-plan d1 --option yes >/dev/null || fail "answer refused"
  grep -q 'sauron-merge-plan d1 -> Yes' "$home/state/.wake-queue" || fail "the main home queued no wake: $(cat "$home/state/.wake-queue" 2>&1)"
  pass "an answer in the main home queues one check wake in the same home"
}

test_a_hold_without_a_repository_records_none() {
  local home
  home=$(make_home no-repo)
  captain "$home" "$T0" hold plain-call --title "Choose a plan" --reason "the user must choose" >/dev/null \
    || fail "a hold without a repository was refused"
  captain "$home" "$T0" hold named-call --title "Choose a name" --reason "the user must choose" --repo sample >/dev/null \
    || fail "a hold with a repository was refused"
  assert_contains "$(tasks_in "$home" show plain-call)" 'repo: "-"' "a hold without a repository got one"
  assert_contains "$(tasks_in "$home" show named-call)" 'repo: sample' "the given repository was lost"
  pass "a hold records a repository only when one is given"
}

test_a_hold_takes_no_repository_from_the_record_of_a_home() {
  local home lead_home origin
  home=$(make_home home-records)
  lead_home="$home/homes/firstmate"
  mkdir -p "$lead_home"
  printf 'local-lead\n' > "$lead_home/.fm-secondmate-home"
  fm_write_meta "$home/state/local-lead.meta" "kind=secondmate" "home=$lead_home" "project=$lead_home"
  fm_write_meta "$home/state/remote-lead.meta" "kind=secondmate" "home=/remote/lead" "project=/remote/firstmate"
  fm_write_meta "$home/state/old-lead.meta" "home=/remote/old" "project=/remote/firstmate"
  fm_write_meta "$home/state/home-scout.meta" "kind=scout" "project=$lead_home/"
  fm_write_meta "$home/state/repo-scout.meta" "kind=scout" "project=$home/projects/sample/"
  for origin in local-lead remote-lead old-lead home-scout; do
    captain "$home" "$T0" hold "$origin-call" --title "Call of $origin" --reason "the user must choose" \
      --origin "$origin" >/dev/null || fail "a hold with the origin $origin was refused"
    assert_contains "$(tasks_in "$home" show "$origin-call")" 'repo: "-"' "the home of $origin became a repository"
  done
  captain "$home" "$T0" hold repo-call --title "Call of a project" --reason "the user must choose" \
    --origin repo-scout >/dev/null || fail "a hold with a project origin was refused"
  assert_contains "$(tasks_in "$home" show repo-call)" 'repo: sample' "the project of a scout was lost"
  captain "$home" "$T0" hold named-call --title "Named call" --reason "the user must choose" \
    --origin local-lead --repo sample >/dev/null || fail "a hold with a given repository was refused"
  assert_contains "$(tasks_in "$home" show named-call)" 'repo: sample' "the given repository was lost"
  printf 'needs-decision [at=1] [key=lead-choice]: Choose the sample plan?\n' > "$home/state/local-lead.status"
  captain "$home" "$T0" adopt "$home/state/local-lead.status" lead-choice >/dev/null || fail "adopt refused the line of a lead"
  assert_contains "$(tasks_in "$home" show lead-choice)" 'repo: "-"' "an adopted decision of a lead got a repository"
  pass "a hold takes a repository only from a record of a project"
}

add_lead() {
  printf -- '- %s - charter (home: %s; scope: x; projects: ; added 2026-10-31)\n' "$2" "$3" >> "$1/data/secondmates.md"
}

meet_stub() {
  cp "$ROOT/tests/fixtures/hold-list/meet-tasks-axi.sh" "$1"
  chmod +x "$1"
}

test_list_reads_the_lead_homes_at_the_same_time() {
  local main one two out
  main=$(make_home meet-main)
  one=$(make_home meet-one)
  two=$(make_home meet-two)
  add_lead "$main" one "$one"
  add_lead "$main" two "$two"
  captain "$one" "$T0" hold one-call --title "One" --reason "r" --repo sample >/dev/null
  captain "$two" "$T0" hold two-call --title "Two" --reason "r" --repo sample >/dev/null
  meet_stub "$main/fakebin/tasks-axi"
  out=$(captain "$main" "$T0" list --json --all-homes)
  [ ! -e "$TMP_ROOT/meet.missed" ] || fail "the reads of the lead homes did not overlap"
  assert_eq "$(printf '%s' "$out" | jq -r '[.items[].task] | join(",")')" "one-call,two-call" "items in registry order"
  pass "list --all-homes reads the lead homes at the same time"
}

test_list_keeps_the_order_around_a_failed_home() {
  local main first broken last out
  main=$(make_home order-main)
  first=$(make_home order-first)
  broken=$(make_home order-broken)
  last=$(make_home order-last)
  add_lead "$main" first "$first"
  add_lead "$main" broken "$broken"
  add_lead "$main" last "$last"
  captain "$main" "$T0" hold main-call --title "Main" --reason "r" --repo sample >/dev/null
  captain "$first" "$T0" hold first-call --title "First" --reason "r" --repo sample >/dev/null
  captain "$last" "$T0" hold last-call --title "Last" --reason "r" --repo sample >/dev/null
  rm "$broken/data/backlog.md"
  mkdir "$broken/data/backlog.md"
  out=$(captain "$main" "$T0" list --json --all-homes)
  assert_eq "$(printf '%s' "$out" | jq -r '[.homes[].id] | join(",")')" "main,first,broken,last" "homes"
  assert_eq "$(printf '%s' "$out" | jq -r '[.items[].task] | join(",")')" "main-call,first-call,last-call" "items"
  assert_eq "$(printf '%s' "$out" | jq -r '[.drift[] | "\(.type)=\(.home)"] | join(",")')" "unreadable_home=$broken" "drift"
  assert_eq "$(printf '%s' "$out" | jq -r '[.unread_homes[].id] | join(",")')" "broken" "unread homes"
  pass "list --all-homes keeps the order around a failed home"
}

test_list_gives_no_row_for_an_unregistered_lead() {
  local main lead out
  main=$(make_home stopped-main)
  lead=$(make_home stopped-lead)
  : > "$main/data/secondmates.md"
  fm_write_meta "$main/state/stopped.meta" "kind=secondmate" "home=$lead"
  printf 'needs-decision [at=1] [key=old-choice]: which plan\n' > "$main/state/stopped.status"
  touch -d '2026-11-01 00:00:00' "$main/state/stopped.status"
  out=$(captain "$main" "$T0" list --json --all-homes)
  assert_eq "$(printf '%s' "$out" | jq -c '[.drift, .unread_homes, [.homes[].id]]')" '[[],[],["main"]]' "rows of a stopped lead"
  pass "list gives no row for a lead that is not in the registry"
}

unfiled_of_a_silent_lead() {
  local main=$1
  fm_write_meta "$main/state/away.meta" "kind=secondmate" "home=/remote/away"
  printf 'needs-decision [at=1] [key=away-choice]: which plan\n' > "$main/state/away.status"
  captain "$main" "$T0" list --json --all-homes | jq -r '[.drift[] | "\(.type)=\(.task)"] | join(",")'
}

test_list_keeps_the_row_of_a_remote_lead() {
  local main
  main=$(make_home remote-main)
  printf -- '- away - charter (host: example-host; scope: x; projects: ; added 2026-10-31)\n' > "$main/data/secondmates.md"
  assert_eq "$(unfiled_of_a_silent_lead "$main")" "unfiled=away" "drift rows of a remote lead"
  pass "list keeps the unfiled row of a lead on another computer"
}

test_list_keeps_the_row_of_a_lead_without_a_registry() {
  local main
  main=$(make_home no-registry-main)
  assert_eq "$(unfiled_of_a_silent_lead "$main")" "unfiled=away" "drift rows without a registry"
  pass "list drops no row when the registry is absent"
}

fleet_with_a_meeting_point() {
  local prefix=$1 main lead home
  shift
  main=$(make_home "$prefix-main")
  mkdir -p "$main/meet" "$main/tmp"
  captain "$main" "$T0" hold main-call --title "Main call" --reason "r" --repo sample >/dev/null || return 1
  for lead in "$@"; do
    home=$(make_home "$prefix-$lead")
    sed "s/main-call/$lead-call/g" "$main/data/backlog.md" > "$home/data/backlog.md"
    add_lead "$main" "$lead" "$home"
  done
  cp "$ROOT/tests/fixtures/hold-list/tasks-axi.sh" "$main/fakebin/tasks-axi"
  chmod +x "$main/fakebin/tasks-axi"
  printf '%s\n' "$main"
}

test_list_reads_at_most_four_homes_at_the_same_time() {
  local main out
  main=$(fleet_with_a_meeting_point together lead-1 lead-2 lead-3 lead-4 lead-5 lead-6) || fail "the fleet was not made"
  out=$(HOLD_LIST_MEET="$main/meet" TMPDIR="$main/tmp" captain "$main" "$T0" list --json --all-homes) || fail "the list failed"
  [ ! -e "$main/meet/alone" ] || fail "fewer than four homes were read at the same time"
  assert_eq "$(cat "$main/meet"/together-* | tr -d ' ' | sort -u)" "4" "homes that were read at the same time"
  assert_eq "$(printf '%s' "$out" | jq -r '[.items[].task] | join(",")')" \
    "main-call,lead-1-call,lead-2-call,lead-3-call,lead-4-call,lead-5-call,lead-6-call" "order of the items"
  assert_eq "$(ls -A "$main/tmp")" "" "temporary files after the list"
  pass "list reads at most four homes at the same time"
}

test_a_stopped_list_leaves_no_child_and_no_temporary_file() {
  local main script pid status=0 turn=0
  main=$(fleet_with_a_meeting_point stopped lead-1 lead-2) || fail "the fleet was not made"
  : > "$main/meet/hold"
  env HOLD_LIST_MEET="$main/meet" REAL_TASKS_AXI="$TASKS_AXI_BIN" TMPDIR="$main/tmp" \
    PATH="$main/fakebin:$PATH" FM_CAPTAIN_HOLD_NOW="$T0" FM_HOME="$main" FM_STATE_OVERRIDE="$main/state" \
    FM_DATA_OVERRIDE="$main/data" FM_CONFIG_OVERRIDE="$main/config" \
    "$ROOT/bin/fm-captain-hold.sh" list --json --all-homes >/dev/null 2>&1 &
  script=$!
  while [ ! -e "$main/meet/started-stopped-lead-1" ] || [ ! -e "$main/meet/started-stopped-lead-2" ]; do
    turn=$((turn + 1))
    [ "$turn" -lt 100 ] || break
    sleep 0.1
  done
  kill -TERM "$script"
  wait "$script" || status=$?
  while IFS= read -r pid; do
    ! kill "$pid" 2>/dev/null || fail "a child process stayed after the stop"
  done < <(cat "$main/meet"/pid-*)
  assert_eq "$status" "143" "exit code of a stopped list"
  assert_eq "$(ls -A "$main/tmp")" "" "temporary files after a stop"
  pass "a stopped list leaves no child and no temporary file"
}

fm_test_run \
  test_list_reads_at_most_four_homes_at_the_same_time \
  test_a_stopped_list_leaves_no_child_and_no_temporary_file \
  test_list_reads_the_lead_homes_at_the_same_time \
  test_list_keeps_the_order_around_a_failed_home \
  test_list_gives_no_row_for_an_unregistered_lead \
  test_list_keeps_the_row_of_a_remote_lead \
  test_list_keeps_the_row_of_a_lead_without_a_registry \
  test_list_of_many_homes_with_long_questions_is_complete \
  test_list_of_one_home_above_the_argument_limit_is_complete \
  test_a_hold_takes_no_repository_from_the_record_of_a_home \
  test_a_hold_without_a_repository_records_none \
  test_answer_reaches_the_lead_status_and_the_main_wake \
  test_answer_in_the_main_home_queues_its_own_wake \
  test_re_hold_never_reopens_an_answered_question \
  test_a_changed_open_question_is_refused \
  test_adopt_of_a_changed_question_keeps_the_key_open \
  test_hold_spec_computes_quadrants_and_stores_one_record \
  test_hold_spec_links_blocked_tasks_to_the_hold \
  test_hold_spec_refuses_topic_lists_and_unsafe_quadrants \
  test_hold_spec_keeps_context_and_details_and_refuses_bad_types \
  test_due_lists_only_questions_past_their_ttl \
  test_decide_auto_applies_cheap_questions_and_refuses_never_auto \
  test_user_answers_close_the_task_with_one_record \
  test_veto_reopens_inside_the_window_and_refuses_after_it \
  test_veto_of_a_closed_task_holds_a_new_task_and_steers_the_origin \
  test_veto_refuses_after_the_window_ends \
  test_adopt_holds_a_status_line_and_closes_its_key \
  test_adopt_leaves_an_unparsable_line_unfiled \
  test_list_reports_answered_by_events \
  test_list_legacy_hold_without_spec_shows_in_this_week \
  test_list_all_homes_reads_registered_leads_and_flags_stale_summaries \
  test_list_gives_the_until_date_and_keeps_the_item \
  test_list_names_each_lead_home_it_could_not_read \
  test_list_shows_a_vetoed_decision_as_vetoed \
  test_release_of_a_captain_row_removes_it_from_queued \
  test_the_words_of_an_option_change_no_approval \
  test_an_automatic_decision_is_not_a_recorded_approval
