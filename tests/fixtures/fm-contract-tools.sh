#!/usr/bin/env bash
# Shared fixtures for a task with a worker contract: the contract with the home
# setting, and a result with its status line.
#
# Usage, after sourcing:
#   fm_test_contract <home> <task-id> <delivery>
#   fm_test_contract_result <home> <task-id> <head>

fm_test_contract() {
  mkdir -p "$1/data/$2" "$1/config"
  : > "$1/config/worker-contract"
  jq -n --arg worker "$2" --arg delivery "$3" '{schema: "fm-contract.v1", version: 1, worker: $worker,
    type: "back-end@v1", task: {goal: "g", source: "brief.md", not_this: "n"},
    success: {TEST_A: "a check"}, delivery: $delivery}' > "$1/data/$2/contract.json"
}

fm_test_contract_result() {
  local at summary="end of the work $RANDOM"
  at=$(date +%s)
  jq -n --arg worker "$2" --arg head "$3" --arg summary "$summary" --argjson at "$at" \
    '{schema: "fm-message.v1", type: "result", worker: $worker, contract: 1, summary: $summary, at: $at, seen: 0,
      delivery: "https://github.com/o/r/pull/4", head: $head,
      success: {TEST_A: {state: "pass", proof: "p"}}, skills_used: [], open: [], lesson: "none"}' > "$1/data/$2/result.json"
  printf 'done [at=%s]: %s\n' "$at" "$summary" >> "$1/state/$2.status"
}
