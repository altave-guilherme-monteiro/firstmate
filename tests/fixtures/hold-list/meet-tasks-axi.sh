#!/usr/bin/env bash
homes=${FM_HOME%/*}
name=${FM_HOME##*/}
case "$name" in
  meet-one) peer=meet-two ;;
  meet-two) peer=meet-one ;;
  *) exec "$REAL_TASKS_AXI" "$@" ;;
esac
: > "$homes/$name.started"
tries=100
while [ ! -e "$homes/$peer.started" ] && [ ! -e "$homes/meet.missed" ]; do
  tries=$((tries - 1))
  [ "$tries" -gt 0 ] || : > "$homes/meet.missed"
  sleep 0.1
done
exec "$REAL_TASKS_AXI" "$@"
