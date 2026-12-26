#!/usr/bin/env bash
# fm-intermediary.sh - turn the main session into an intermediary, or back.
#
# Usage: fm-intermediary.sh on|off|status
#
# The user runs it in a terminal, and then starts a new session of the main
# home. FM_HOME names the home, by default the folder of this repository.
#
#   on      Register the local server of the typed actions with Claude Code, only
#           for this home, and create config/intermediary.
#   off     Delete the file, and remove the registration.
#   status  Print on, off, or incomplete.
#
# A lead home is refused, and also a home without a Scrum Master for each side.
# docs/architecture/intermediary.md owns the actions and the reasons.
#
# Exit 0: complete. Exit 1: refused or incomplete, with the reason. Exit 2: usage.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
HOME_FOLDER=$(cd "${FM_HOME:-$ROOT}" && pwd -P)
SWITCH="$HOME_FOLDER/config/intermediary"
SERVER=intermediary

die() { printf 'error: %s\n' "$1" >&2; exit "${2:-1}"; }
in_home() { (cd "$ROOT" && claude mcp "$@"); }
is_registered() { in_home get "$SERVER" >/dev/null 2>&1; }

turn_on() {
  local tool side
  for tool in node jq claude; do command -v "$tool" >/dev/null || die "$tool is not installed"; done
  [ ! -e "$HOME_FOLDER/.fm-secondmate-home" ] || die 'this is the home of a lead'
  for side in personal work; do
    grep -q "^- $side-scrum-master - " "$HOME_FOLDER/data/secondmates.md" 2>/dev/null || die "data/secondmates.md has no $side-scrum-master"
  done
  is_registered || in_home add --scope local "$SERVER" -- node "$ROOT/bin/fm-intermediary-server.mjs" >/dev/null || die 'Claude Code did not register the server'
  : >"$SWITCH"
  echo 'on: start a new session of the main home'
}

turn_off() {
  rm -f "$SWITCH"
  ! is_registered || in_home remove --scope local "$SERVER" >/dev/null || die 'the lock is off, but the registration of the server stays'
  echo 'off: start a new session of the main home'
}

show_status() {
  local registered=no
  ! is_registered || registered=yes
  case "$([ -e "$SWITCH" ] && echo yes || echo no) $registered" in
    'yes yes') echo on ;;
    'no no') echo off ;;
    'yes no') die 'incomplete: the lock is on, but the session has no action; use on again' ;;
    *) die 'incomplete: the server is registered, but the lock is off; use on or off' ;;
  esac
}

case "$#:${1:-}" in
  1:on) turn_on ;;
  1:off) turn_off ;;
  1:status) show_status ;;
  1:-h|1:--help) sed -n '2,/^set -/p' "$0" | sed -e '/^set -/d' -e 's/^# \{0,1\}//' ;;
  *) die 'use on, off, or status' 2 ;;
esac
