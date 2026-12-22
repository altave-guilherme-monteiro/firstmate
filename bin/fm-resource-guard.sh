#!/usr/bin/env bash
set -u

usage() {
  printf '%s\n' \
    'usage: <PreToolUse JSON on stdin> | fm-resource-guard.sh <config-dir>' \
    '' \
    'resource-guard: refuse heavy local work on a protected machine.' \
    'It reads <config-dir>/machine-guard (docs/configuration.md "Machine guard")' \
    'and matches .tool_input.command against each heavy pattern.' \
    'Exit 0 allows. Exit 2 refuses, with the reason on stderr.' \
    'No file, or no protected line, allows each command.' \
    'An invalid file or an unreadable command is refused.'
}

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[ "$#" -eq 1 ] || { usage >&2; exit 2; }

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-resource-limits-lib.sh"

deny() {
  printf 'resource-guard: %s\n' "$1" >&2
  exit 2
}

rc=0
fm_machine_guard_read "$1" || rc=$?
[ "$rc" -ne 1 ] || exit 0
[ "$rc" -eq 0 ] || deny "$FM_MG_ERROR"
[ "$FM_MG_PROTECTED" = 1 ] || exit 0

command_text=$(jq -r '.tool_input.command // empty' 2>/dev/null) || deny "the command cannot be read"
for pattern in "${FM_MG_HEAVY[@]}"; do
  ! printf '%s\n' "$command_text" | grep -Eq -- "$pattern" ||
    deny "this machine is protected, and the command matches the heavy work pattern '$pattern'. Run it on another machine or in CI."
done
exit 0
