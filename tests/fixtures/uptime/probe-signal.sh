#!/usr/bin/env bash
# shellcheck source=bin/fm-secondmate-liveness-lib.sh
set -u

. "$1/bin/fm-secondmate-liveness-lib.sh"
fm_secondmate_liveness_probe "$2" rsm1 poll
FM_SM_LIVE_SUSPENDED=${FM_TEST_SUSPENDED:-}
FM_SM_LIVE_STATE=${FM_TEST_STATE:-$FM_SM_LIVE_STATE}
fm_secondmate_liveness_signal
