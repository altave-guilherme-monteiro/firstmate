#!/usr/bin/env bash
CHECKOUT=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P) || exit 1
. "$CHECKOUT/tests/fm-watch-triage-pause.test.sh" second
