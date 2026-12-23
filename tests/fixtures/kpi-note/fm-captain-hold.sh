#!/usr/bin/env bash
decisions="$FM_HOME/state/decisions.json"
if [ -f "$decisions" ]; then cat "$decisions"; else printf '{"items":[]}\n'; fi
