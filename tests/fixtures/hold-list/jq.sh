#!/usr/bin/env bash
case "$FM_HOME $*" in
  *-lead-damaged\ *generated_at*)
    printf '{"items":['
    exit 0
    ;;
esac
exec "$REAL_JQ" "$@"
