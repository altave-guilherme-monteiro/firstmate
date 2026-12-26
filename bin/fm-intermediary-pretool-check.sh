#!/usr/bin/env bash
# fm-intermediary-pretool-check.sh - keep the main session an intermediary.
#
# Usage: <PreToolUse JSON> | fm-intermediary-pretool-check.sh
#
# The guard is active only in the main home, and only with config/intermediary.
# A lead home, a worker, and a different repository are not limited.
# bin/fm-intermediary-policy.mjs owns the short list of permitted actions, and
# docs/architecture/intermediary.md owns the reasons.
#
# Exit 0: permitted or not active. Exit 2: refused, with the reason for Claude
# on stderr. The guard is closed by default: a call that it cannot examine is
# refused.
set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
FM_ROOT=${FM_ROOT_OVERRIDE:-$(dirname -- "$SCRIPT_DIR")}
FM_HOME=${FM_HOME:-$FM_ROOT}
CONFIG=${FM_CONFIG_OVERRIDE:-$FM_HOME/config}
[ -e "$CONFIG/intermediary" ] || [ -L "$CONFIG/intermediary" ] || exit 0

. "$SCRIPT_DIR/fm-primary-scope-lib.sh"
command -v git >/dev/null || { echo '[intermediary] Refused: git is absent, so the guard cannot examine this home.' >&2; exit 2; }
fm_primary_root_matches "$FM_ROOT" || exit 0
! fm_root_is_secondmate_home "$FM_HOME" || exit 0

ANSWER=$(node "$SCRIPT_DIR/fm-intermediary-policy.mjs" --root "$FM_ROOT" --home "$FM_HOME" 2>/dev/null) || ANSWER=
[ "$ANSWER" != allow ] || exit 0
REASON=${ANSWER#deny$'\t'}
[ -n "$REASON" ] || REASON='the guard could not examine this call'
printf '%s\n' "[intermediary] Refused: $REASON. The main session is only an intermediary. Send the words of the user to the Scrum Master of that side: bin/fm-send.sh personal-scrum-master '<words>' for personal work, or bin/fm-send.sh work-scrum-master '<words>' for company work. A lead does the work, also when it is small." >&2
exit 2
