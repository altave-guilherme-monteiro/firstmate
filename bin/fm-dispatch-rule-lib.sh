#!/usr/bin/env bash
# fm-dispatch-rule-lib.sh - the single owner of the spawn-time check that a
# crewmate or scout runs on a harness, model, and effort that one rule of
# config/crew-dispatch.json allows.
#
# docs/configuration.md "Crew dispatch profiles" owns the operator-facing
# contract. Sourced by bin/fm-spawn.sh and bin/fm-control.sh.
#
# The rule is named by its zero-based index in `rules`, or by `default` for the
# top-level default profile set. A profile matches when its harness equals the
# spawn harness and its model and effort equal the spawn model and effort. A
# profile that omits model or effort matches only a spawn that leaves that axis
# unset (empty or `default`), so an omitted field never widens a rule.
#
# fm_dispatch_rule_reason_valid <text>: returns 0 for one non-empty line.
# fm_dispatch_rule_name_valid <rule>: returns 0 for an index or `default`.
# fm_dispatch_rule_check <rules-file> <rule> <harness> <model> <effort>:
#   returns 0 when the profile is a member of the rule's `use` list. Otherwise
#   it prints one refusal line to stderr, naming the rule and the profiles it
#   allows, and returns 1.

fm_dispatch_rule_reason_valid() {
  case "$1" in
  '' | *[$'\n\r']*) return 1 ;;
  esac
  return 0
}

fm_dispatch_rule_name_valid() {
  case "$1" in
  default) return 0 ;;
  '' | *[!0-9]*) return 1 ;;
  esac
  return 0
}

fm_dispatch_rule_check() {
  local rules_file=$1 rule=$2 harness=$3 model=$4 effort=$5 allowed
  command -v jq >/dev/null 2>&1 || {
    echo "error: jq is required to check the dispatch rule" >&2
    return 1
  }
  fm_dispatch_rule_name_valid "$rule" || {
    echo "error: --dispatch-rule must be a rule index or 'default' (got '$rule')" >&2
    return 1
  }
  [ "$model" != default ] || model=
  [ "$effort" != default ] || effort=
  allowed=$(jq -r --arg rule "$rule" '
    (if $rule == "default" then .default else (.rules // [])[($rule | tonumber)].use end) as $use
    | if $use == null then "missing"
      else ([$use | if type == "array" then .[] else . end
        | "\(.harness)/\(.model // "default")/\(.effort // "default")"] | join(", "))
      end
  ' "$rules_file" 2>/dev/null) || {
    echo "error: cannot read dispatch rule '$rule' from $rules_file" >&2
    return 1
  }
  [ "$allowed" != missing ] || {
    echo "error: dispatch rule '$rule' does not exist in $rules_file" >&2
    return 1
  }
  jq -e --arg rule "$rule" --arg h "$harness" --arg m "$model" --arg e "$effort" '
    (if $rule == "default" then .default else (.rules // [])[($rule | tonumber)].use end)
    | [if type == "array" then .[] else . end
      | select(.harness == $h and (.model // "") == $m and (.effort // "") == $e)]
    | length > 0
  ' "$rules_file" >/dev/null 2>&1 || {
    echo "error: harness '$harness', model '${model:-default}', effort '${effort:-default}' is not in dispatch rule '$rule' of config/crew-dispatch.json (allowed: $allowed); pass a profile from that rule, name the rule that matches this task, or pass --dispatch-override \"<reason>\"" >&2
    return 1
  }
}
