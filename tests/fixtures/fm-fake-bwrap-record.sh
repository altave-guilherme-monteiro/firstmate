#!/usr/bin/env bash
case " $* " in
  *" --die-with-parent "*) printf '%s\n' "$*" > "$0.arguments" ;;
esac
