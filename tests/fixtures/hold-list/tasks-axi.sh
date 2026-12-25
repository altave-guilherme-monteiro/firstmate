#!/usr/bin/env bash
set -u

started_homes() {
  find "$HOLD_LIST_MEET" -name 'started-*' | wc -l
}

wait_for_four_homes() {
  local turn=0
  while [ "$(started_homes)" -lt 4 ] && [ ! -e "$HOLD_LIST_MEET/four-met" ] && [ "$turn" -lt 100 ]; do
    turn=$((turn + 1))
    sleep 0.1
  done
  [ "$(started_homes)" -ge 4 ] || : > "$HOLD_LIST_MEET/alone"
}

home=${FM_HOME##*/}
case "$home" in
  *-lead-*)
    if [ ! -e "$HOLD_LIST_MEET/started-$home" ]; then
      echo "$$" > "$HOLD_LIST_MEET/pid-$home"
      : > "$HOLD_LIST_MEET/started-$home"
      [ ! -e "$HOLD_LIST_MEET/hold" ] || exec sleep 60
      if [ ! -e "$HOLD_LIST_MEET/four-met" ] && [ ! -e "$HOLD_LIST_MEET/alone" ]; then
        wait_for_four_homes
        sleep 1
        started_homes > "$HOLD_LIST_MEET/together-$home"
        : > "$HOLD_LIST_MEET/four-met"
      fi
    fi
    ;;
esac
exec "$REAL_TASKS_AXI" "$@"
