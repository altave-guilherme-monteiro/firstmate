#!/usr/bin/env bash
# fm-intermediary-pretool-check.sh - keep the main session an intermediary.
#
# Usage: <PreToolUse JSON> | fm-intermediary-pretool-check.sh
#        fm-intermediary-pretool-check.sh --is-active
#
# The guard compares only the name of the tool with the list below. It reads no
# command, path, or text. bin/fm-intermediary-server.mjs gives the actions and
# examines their fields. docs/architecture/intermediary.md owns the reasons.
#
# It is active only in the main home, and only with config/intermediary. A lead
# home, a worker, and a different repository are not limited.
#
# Exit 0: permitted or not active. Exit 2: refused, with the reason for Claude
# on stderr, also when the call cannot be examined.
# --is-active: exit 0 when the guard is active, else exit 1.
set -u

ACTIONS='read_record list_records show_state send_message answer_decision record_words
hold_decision close_decision send_merge_word handle_notifications confirm_notifications
open_input read_start_output show_contributions show_bearings set_away control_agent'

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
FM_ROOT=${FM_ROOT_OVERRIDE:-$(dirname -- "$SCRIPT_DIR")}
FM_HOME=${FM_HOME:-$FM_ROOT}
CONFIG=${FM_CONFIG_OVERRIDE:-$FM_HOME/config}
. "$SCRIPT_DIR/fm-primary-scope-lib.sh"

is_active() {
  [ -e "$CONFIG/intermediary" ] || [ -L "$CONFIG/intermediary" ] || return 1
  ! fm_root_is_secondmate_home "$FM_HOME" || return 1
  ! command -v git >/dev/null || fm_primary_root_matches "$FM_ROOT"
}

if [ "${1:-}" = --is-active ]; then
  is_active
  exit
fi
is_active || exit 0

TOOL=$(jq -er '.tool_name | strings' 2>/dev/null) || TOOL='a call that is not clear'
[ "$TOOL" != AskUserQuestion ] || exit 0
for action in $ACTIONS; do
  [ "$TOOL" != "mcp__intermediary__$action" ] || exit 0
done
printf '%s\n' "[intermediary] Refused: $TOOL. The main session is only an intermediary and has no other tool. For new work, use the action send_message with kind request: agent personal-scrum-master for personal work, or work-scrum-master for company work. A lead does the work, also when it is small." >&2
exit 2
