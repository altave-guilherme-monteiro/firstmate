#!/usr/bin/env bash
# named-host: a task reaches only the hosts that its contract names.
#
# Usage:
#   fm-named-host.sh spec <contract.json> <task-id> <runtime>
#       Print the hosts of the task as a JSON list, or nothing when the start
#       adds no hook. A devops task without limits.hosts exits 2, and so does a
#       contract or a list that cannot be read. A runtime without this hook gets
#       one warning line.
#   fm-named-host.sh install <settings.json> <spec>
#       Add the hook with this list to the Claude settings of the worker.
#   <PreToolUse JSON> | fm-named-host.sh hook [<host> ...]
#       Exit 0 permits. Exit 2 refuses, also when the check cannot run.
#
# bin/fm-named-host.mjs owns what a command is.
# docs/architecture/named-host-and-card-shape.md owns the design and the limits.
set -u

SELF_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
SELF="$SELF_DIR/fm-named-host.sh"

quote() {
  printf "'%s'" "${1//\'/\'\\\'\'}"
}

refuse() {
  echo "named-host: refused. $1" >&2
  exit 2
}

warn() {
  echo "warning: named-host: $1" >&2
}

spec() {
  local contract=$1 id=$2 runtime=$3 verdict
  [ -e "$contract" ] || [ -L "$contract" ] || return 0
  command -v jq >/dev/null 2>&1 || refuse "jq is absent, so $contract cannot be read"
  verdict=$(jq -rs -L "$SELF_DIR" '
    include "fm-form";
    if length != 1 or (.[0] | type) != "object" then "bad"
    else .[0]
      | if has("limits") and (.limits | type) != "object" then "bad"
        elif .limits | . != null and has("hosts") then
          if .limits.hosts | host_list then .limits.hosts | tojson else "bad" end
        elif .type | type == "string" and startswith("devops@") then "devops"
        else ""
        end
    end' "$contract" 2>/dev/null) || verdict=bad
  case "$verdict" in
  '') ;;
  bad) refuse "$id: the contract or its limits.hosts cannot be read; each host is one name or address, without a pattern" ;;
  devops) refuse "$id: a devops task needs limits.hosts in its contract; an empty list permits no host" ;;
  *)
    case "$runtime" in
    claude*) printf '%s\n' "$verdict" ;;
    *) warn "$id: $runtime has no host check, so limits.hosts is not enforced" ;;
    esac
    ;;
  esac
}

install_hook() {
  local settings=$1 hosts=$2
  jq --arg self "$(quote "$SELF")" --argjson hosts "$hosts" '
    .hooks.PreToolUse += [{matcher: "Bash|Monitor", hooks: [{type: "command",
      command: ($self + " hook" + ($hosts | map(" " + @sh) | add // "") + " || exit 2")}]}]
  ' "$settings" >"$settings.named-host" && mv "$settings.named-host" "$settings"
}

case "${1:-}" in
spec)
  [ "$#" -eq 4 ] || refuse "spec needs <contract.json> <task-id> <runtime>"
  spec "$2" "$3" "$4"
  ;;
install)
  [ "$#" -eq 3 ] || refuse "install needs <settings.json> <spec>"
  install_hook "$2" "$3"
  ;;
hook)
  shift
  command -v node >/dev/null 2>&1 || refuse "node is absent, so no command can be examined"
  node "$SELF_DIR/fm-named-host.mjs" "$@" || exit 2
  ;;
*)
  echo "usage: fm-named-host.sh spec|install|hook ..." >&2
  exit 2
  ;;
esac
