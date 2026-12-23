#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR disable=SC2016
# Behavior tests for the home of a generated check file: a copied home runs its
# own checks with its own code, and a check file from before that rule still runs.
set -u

. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

unset FM_HOME FM_STATE_OVERRIDE FM_CONFIG_OVERRIDE FM_DATA_OVERRIDE FM_ROOT_OVERRIDE FM_TASK_ID FM_TASK_INBOX || :
TMP_ROOT=$(cd "$(fm_test_tmproot fm-check-home)" && pwd -P)
SCRIPTS='fm-mail-check fm-startup-growth-check fm-tool-update-check fm-contributions fm-pr-health fm-pr-follow fm-x-poll'
[ "$(uname)" != Darwin ] || SCRIPTS="$SCRIPTS fm-usage-warner"

make_home() {
  local home=$1
  mkdir -p "$home/state" "$home/config" "$home/data"
  cp -R "$ROOT/bin" "$home/bin"
  printf 'FM_MAIL_IMAP_HOST=imap.example.invalid\n' > "$home/.env"
  printf '{"tools":[{"name":"example","command":"example"}]}\n' > "$home/config/watched-tools.json"
  printf 'five_hour:80\n' > "$home/config/usage-warner"
  : > "$home/config/pr-health-monitor"
  : > "$home/config/pr-follow"
}

write_x_check() {
  local home=$1 root=$2
  FM_HOME="$home" bash -c '. "$1/bin/fm-x-lib.sh"; fmx_poll_shim_content "$2" "$1" "$2/state"' _ "$root" "$home" \
    > "$home/state/x-watch.check.sh" || fail "the text of the X check was not written"
  chmod 700 "$home/state/x-watch.check.sh"
}

arm_all() {
  local home=$1 root=$2 name out
  for name in $SCRIPTS; do
    [ "$name" != fm-x-poll ] || continue
    out=$(FM_HOME="$home" "$root/bin/$name.sh" arm 2>&1) || fail "$name arm failed: $out"
  done
  write_x_check "$home" "$root"
}

put_stand_ins() {
  local root=$1 label=$2 name
  for name in $SCRIPTS; do
    rm -f "$root/bin/$name.sh"
    printf '#!/usr/bin/env bash\nprintf "%%s %%s %%s %%s\\n" %q %q "$FM_HOME" "${FM_STATE_OVERRIDE:-none}" >> "$CHECK_LOG"\n' \
      "$label" "$name" > "$root/bin/$name.sh"
    chmod +x "$root/bin/$name.sh"
  done
}

watch_once() {
  local home=$1 root=$2 log=$3 wanted=$4 fakebin i=0 pid
  fakebin=$(fm_fakebin "$home")
  make_fake_crew_state "$fakebin" >/dev/null
  : > "$log"
  env PATH="$fakebin:$PATH" CHECK_LOG="$log" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" TMUX='' FM_BACKEND=tmux \
    FM_CREW_STATE_BIN="$fakebin/fm-crew-state.sh" FM_POLL=1 FM_SIGNAL_GRACE=0 FM_CHECK_INTERVAL=1 FM_HEARTBEAT=999999 \
    "$root/bin/fm-watch.sh" > "$home/watch.out" 2> "$home/watch.err" &
  pid=$!
  while [ "$(sort -u "$log" | wc -l)" -lt "$wanted" ] && is_live_non_zombie "$pid" && [ "$i" -lt 200 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  kill -TERM "$pid" 2>/dev/null || true
  wait_for_exit "$pid" 50 >/dev/null || true
}

expect_all_in() {
  local home=$1 label=$2 log=$3 name line
  for name in $SCRIPTS; do
    line=$(grep " $name " "$log" | sort -u)
    case "$name" in
      fm-contributions|fm-pr-health|fm-pr-follow) assert_equals "$label $name $home $home/state" "$line" "$name" ;;
      *) assert_contains "$line" "$label $name $home " "$name ran in a different home: $(cat "$log" "$home/watch.out" "$home/watch.err")" ;;
    esac
  done
}

count_scripts() {
  printf '%s\n' "$SCRIPTS" | wc -w
}

test_a_copied_home_runs_its_own_checks() {
  local one="$TMP_ROOT/one/home" two="$TMP_ROOT/two/home" three="$TMP_ROOT/three/a home" log="$TMP_ROOT/copy.log" found
  mkdir -p "$TMP_ROOT/one" "$TMP_ROOT/two" "$TMP_ROOT/three"
  make_home "$one"
  arm_all "$one" "$one"
  found=$(grep -lF "$TMP_ROOT/one" "$one"/state/*.check.sh || true)
  [ -z "$found" ] || fail "a check file holds the path of its home: $found"
  put_stand_ins "$one" old
  cp -pR "$one" "$two"
  put_stand_ins "$two" new
  cp -pR "$two" "$three"

  watch_once "$two" "$two" "$log" "$(count_scripts)"
  expect_all_in "$two" new "$log"
  assert_no_grep '^old ' "$log" "a check of the copy used the code of the old home"

  mv "$TMP_ROOT/one" "$TMP_ROOT/gone"
  watch_once "$three" "$three" "$log" "$(count_scripts)"
  expect_all_in "$three" new "$log"
  pass "a copied home runs each check in itself, with and without the old home"
}

test_a_code_root_outside_the_home_stays_absolute() {
  local root="$TMP_ROOT/code" home="$TMP_ROOT/outside/home" log="$TMP_ROOT/outside.log" moved="$TMP_ROOT/outside/moved"
  mkdir -p "$root" "$TMP_ROOT/outside"
  cp -R "$ROOT/bin" "$root/bin"
  make_home "$home"
  rm -rf "${home:?}/bin"
  arm_all "$home" "$root"
  put_stand_ins "$root" shared
  mv "$home" "$moved"
  watch_once "$moved" "$root" "$log" "$(count_scripts)"
  expect_all_in "$moved" shared "$log"
  pass "a code root outside the home stays absolute"
}

test_a_state_folder_outside_the_home_keeps_the_written_home() {
  local home="$TMP_ROOT/split/home" state="$TMP_ROOT/split/records"
  mkdir -p "$home/config" "$home/data" "$state"
  : > "$home/config/pr-follow"
  FM_HOME="$home" FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-pr-follow.sh" arm >/dev/null || fail "arm failed"
  assert_grep "export FM_HOME=$home" "$state/pr-follow.check.sh" "the home is not written"
  assert_grep "export FM_STATE_OVERRIDE=$state" "$state/pr-follow.check.sh" "the state folder is not written"
  pass "a state folder outside the home keeps the written home"
}

test_a_check_file_from_before_still_runs() {
  local home="$TMP_ROOT/before/home" log="$TMP_ROOT/before.log" name id
  mkdir -p "$TMP_ROOT/before"
  make_home "$home"
  put_stand_ins "$home" new
  for name in $SCRIPTS; do
    case "$name" in
      fm-x-poll) continue ;;
      fm-mail-check) id=mail ;;
      fm-tool-update-check) id='tool-updates' ;;
      fm-startup-growth-check) id=startup-growth ;;
      *) id=${name#fm-} ;;
    esac
    printf '#!/usr/bin/env bash\nexport FM_HOME=%q\nexport FM_STATE_OVERRIDE=%q\nexec %q poll\n' \
      "$home" "$home/state" "$home/bin/$name.sh" > "$home/state/$id.check.sh"
    chmod 700 "$home/state/$id.check.sh"
    FM_HOME="$home" "$ROOT/bin/fm-check-register.sh" "$id" >/dev/null || fail "$id was not registered"
  done
  printf '%s\n' '#!/usr/bin/env bash' \
    '# Auto-generated by fm-bootstrap.sh - X mode connector poll shim.' \
    '# The watcher validates these bytes, then dispatches the trusted poll script.' \
    "export FM_HOME=$home" "exec $home/bin/fm-x-poll.sh" > "$home/state/x-watch.check.sh"
  chmod 700 "$home/state/x-watch.check.sh"
  watch_once "$home" "$home" "$log" "$(count_scripts)"
  expect_all_in "$home" new "$log"
  assert_no_grep 'rejected' "$home/watch.out" "the watcher refused a check file from before"
  printf 'exit 0\n' >> "$home/state/x-watch.check.sh"
  ! FM_HOME="$home" bash -c '. "$1/bin/fm-x-lib.sh"; fmx_poll_shim_valid "$1/state/x-watch.check.sh" "$1" "$1"' _ "$home" \
    || fail "a changed X check was accepted"
  pass "a check file from before this rule still runs, and a changed one is refused"
}

test_the_wake_key_is_the_file_name() {
  local home="$TMP_ROOT/key/home" key
  mkdir -p "$TMP_ROOT/key"
  make_home "$home"
  printf '#!/usr/bin/env bash\nprintf "example result\\n"\n' > "$home/state/example.check.sh"
  chmod 700 "$home/state/example.check.sh"
  FM_HOME="$home" "$ROOT/bin/fm-check-register.sh" example >/dev/null || fail "the check was not registered"
  watch_once "$home" "$home" "$TMP_ROOT/key.log" 1
  key=$(awk -F '\t' '$3 == "check" && $5 ~ /example result/ { print $4 }' "$home/state/.wake-queue")
  assert_equals example.check.sh "$key" "the wake key"
  FM_HOME="$home" bash -c '. "$1/bin/fm-wake-lib.sh"; fm_wake_queue_prune_task "$1/state" example' _ "$home" \
    || fail "the wake was not removed"
  assert_no_grep 'example result' "$home/state/.wake-queue" "the wake of a removed task stayed"
  pass "the wake key is the file name, and the cleanup of the task finds it"
}

test_a_copied_home_runs_its_own_checks
test_a_code_root_outside_the_home_stays_absolute
test_a_state_folder_outside_the_home_keeps_the_written_home
test_a_check_file_from_before_still_runs
test_the_wake_key_is_the_file_name

[ "$(uname)" = Darwin ] || echo 'note: fm-usage-warner arms only on macOS and was not in these cases'
echo '# all fm-check-home tests passed'
