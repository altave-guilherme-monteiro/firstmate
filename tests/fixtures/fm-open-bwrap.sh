#!/usr/bin/env bash
case " $* " in *" --die-with-parent "*) ;; *) exit 0 ;; esac
[ -z "${FM_BWRAP_ARGS:-}" ] || printf '%s\n' "$@" > "$FM_BWRAP_ARGS"
while [ "$1" != inner ]; do shift; done
while [ "$1" != -- ]; do shift; done
exec bash -c "$2"
