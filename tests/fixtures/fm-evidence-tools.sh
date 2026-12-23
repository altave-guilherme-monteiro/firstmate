#!/usr/bin/env bash
# fm-evidence-tools.sh - stand-ins for the tools that the evidence tests make
# fail or watch. Sourced by a test, after tests/lib.sh.
#
# fault_tool <tool> prints a folder with a <tool> that runs the real tool, but
# exits with status ${FAULT_STATUS:-2} at call number $FAULT_AT. The calls are
# counted in the file $FAULT_COUNT.
# limit_tool prints a folder with a timeout that writes the bound of each call of
# fm-proof.sh to the file $LIMIT_LOG.

fault_tool() {
  local tool=$1 real dir
  real=$(command -v "$tool")
  dir=$(mktemp -d "$TMP_ROOT/fault.XXXXXX")
  {
    printf '%s\n' '#!/usr/bin/env bash'
    cat <<'SH'
count=0
[ ! -f "$FAULT_COUNT" ] || read -r count < "$FAULT_COUNT"
count=$((count + 1))
printf "%s\n" "$count" > "$FAULT_COUNT"
[ "$count" -ne "$FAULT_AT" ] || exit "${FAULT_STATUS:-2}"
SH
    printf '%s\n' "exec '$real' \"\$@\""
  } > "$dir/$tool"
  chmod +x "$dir/$tool"
  printf '%s' "$dir"
}

limit_tool() {
  local real dir
  real=$(command -v timeout)
  dir=$(mktemp -d "$TMP_ROOT/limit.XXXXXX")
  {
    printf '%s\n' '#!/usr/bin/env bash'
    cat <<'SH'
case "$*" in *fm-proof.sh*) printf "%s\n" "$3" >> "$LIMIT_LOG" ;; esac
SH
    printf '%s\n' "exec '$real' \"\$@\""
  } > "$dir/timeout"
  chmod +x "$dir/timeout"
  printf '%s' "$dir"
}
