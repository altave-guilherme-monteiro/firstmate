#!/usr/bin/env bash
# tests/fm-project-mode.test.sh - unit tests for the `forgejo` and `external`
# values of bin/fm-project-mode.sh's closed `forge=` registry binding. The
# binding's grammar, its Gerrit value, and its refusals are pinned in
# tests/fm-task-delivery.test.sh; this file covers only what forgejo and
# external add: forgejo binds in any token order, keeps +yolo (unlike gerrit),
# and is refused on local-only like every forge; external binds, reports
# yolo=off with a refusal like gerrit, and is refused on local-only; and the
# plain (no --forge/--raw) output stays exactly two words, because tests/fm-secondmate-safety.test.sh and
# tests/fm-secondmate-lifecycle-e2e.test.sh assert that shape with strict
# string equality. The pr= and proof= bindings, the warning for an unknown token,
# and the answers for an unregistered project are covered here too.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PROJECT_MODE="$ROOT/bin/fm-project-mode.sh"
TMP_ROOT=$(fm_test_tmproot fm-project-mode-tests)
DATA="$TMP_ROOT/data"
mkdir -p "$DATA"

cat > "$DATA/projects.md" <<'EOF'
## Projects
- legacy - a project registered before any bracket token existed (added 2026-01-01)
- flagged [direct-PR +yolo] - mode and yolo, no forge token (added 2026-01-01)
- lab [no-mistakes forge=forgejo] - forge token after mode (added 2026-01-01)
- lead [forge=forgejo direct-PR +yolo] - forge token first, order must not matter (added 2026-01-01)
- kept [local-only forge=forgejo] - a forge on a mode that publishes nothing (added 2026-01-01)
- colon [no-mistakes forge:forgejo] - a colon-spelled token is not a forge binding (added 2026-01-01)
- glabbed [no-mistakes forge=gitlab] - gitlab is not a forge value (added 2026-01-01)
- reviewed [direct-PR forge=external] - a review tool uploads its own snapshot (added 2026-01-01)
- reviewed-yolo [direct-PR +yolo forge=external] - +yolo cannot apply to an external review (added 2026-01-01)
- reviewed-local [local-only forge=external] - an external review on a mode that publishes nothing (added 2026-01-01)
- near-miss [direct-PR forg=external] - a near miss of the forge key (added 2026-01-01)
- hand [no-mistakes pr=manual] - the worker writes the PR text (added 2026-01-01)
- hand-first [pr=manual no-mistakes +yolo branch=] - pr token first, order must not matter (added 2026-01-01)
- hand-prod [no-mistakes-prod-only pr=manual] - conditional policy keeps the binding (added 2026-01-01)
- hand-direct [direct-PR pr=manual] - direct-PR already leaves the text to the worker (added 2026-01-01)
- hand-local [local-only pr=manual] - local-only opens no PR (added 2026-01-01)
- hand-forgejo [no-mistakes forge=forgejo pr=manual] - a bound forge (added 2026-01-01)
- hand-empty [no-mistakes pr=] - an empty value (added 2026-01-01)
- hand-auto [no-mistakes pr=auto] - auto is the absence of the token, not a value (added 2026-01-01)
- proved [direct-PR proof=required] - a merge needs a reviewer proof (added 2026-01-01)
- proved-first [proof=required direct-PR +yolo branch=] - proof token first, order must not matter (added 2026-01-01)
- proved-prod [no-mistakes-prod-only proof=required] - the direct-PR leg needs the proof (added 2026-01-01)
- proved-forgejo [direct-PR forge=forgejo proof=required] - firstmate merges there too (added 2026-01-01)
- proved-pipeline [no-mistakes proof=required] - the pipeline owns the review (added 2026-01-01)
- proved-default [proof=required] - no mode means no-mistakes (added 2026-01-01)
- proved-local [local-only proof=required] - local-only opens no PR (added 2026-01-01)
- proved-gerrit [direct-PR forge=gerrit proof=required] - firstmate never submits there (added 2026-01-01)
- proved-external [direct-PR forge=external proof=required] - firstmate never merges there (added 2026-01-01)
- proved-empty [direct-PR proof=] - an empty value (added 2026-01-01)
- proved-other [direct-PR proof=off] - off is not a value (added 2026-01-01)
- open-direct [direct-PR proof=none] - the user recorded that no proof is necessary (added 2026-01-01)
- open-prod [no-mistakes-prod-only proof=none] - the same for the direct-PR leg (added 2026-01-01)
- open-local [local-only proof=none] - local-only opens no PR (added 2026-01-01)
- checked [direct-PR verify:make-test] - the check command of the user (added 2026-01-01)
- proved-typo [direct-PR prof=required] - a typing error in the key (added 2026-01-01)
- extra [direct-PR later] - a word after the mode (added 2026-01-01)
EOF

run_mode() {
  FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" "$1" 2>/dev/null
}
run_forge() {
  FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --forge "$1" 2>/dev/null
}

[ "$(run_mode legacy)" = "no-mistakes off" ] || fail "legacy entry's default output changed: $(run_mode legacy)"
[ "$(run_forge legacy)" = "none" ] || fail "an entry with no forge token must report forge none: $(run_forge legacy)"
[ "$(run_mode flagged)" = "direct-PR on" ] || fail "flagged entry's mode/yolo output changed: $(run_mode flagged)"
[ "$(run_forge flagged)" = "none" ] || fail "mode and +yolo with no forge token must report forge none: $(run_forge flagged)"
pass "fm-project-mode: an entry with no forge token reports forge none and keeps its two-word default output"

[ "$(run_mode lab)" = "no-mistakes off" ] || fail "lab entry's mode output changed: $(run_mode lab)"
[ "$(run_forge lab)" = "forgejo" ] || fail "forge=forgejo after the mode token did not resolve: $(run_forge lab)"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" lab 2>&1 >/dev/null)
[ -z "$err" ] || fail "a registered forge=forgejo warned: $err"
pass "fm-project-mode: forge=forgejo placed after the mode token binds forgejo without a warning"

[ "$(run_mode lead)" = "direct-PR on" ] || fail "forge=forgejo must keep +yolo, which only gerrit deactivates: $(run_mode lead)"
[ "$(run_forge lead)" = "forgejo" ] || fail "forge=forgejo placed before the mode token did not resolve: $(run_forge lead)"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" lead 2>&1 >/dev/null)
[ -z "$err" ] || fail "+yolo on a forge=forgejo project was refused or warned: $err"
pass "fm-project-mode: forge=forgejo binds in any token order and keeps +yolo"

for flag in "" --forge; do
  # shellcheck disable=SC2086 # An empty flag must expand to nothing.
  out=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" $flag kept 2>/dev/null)
  status=$?
  [ "$status" -eq 3 ] || fail "local-only with forge=forgejo did not refuse${flag:+ under $flag} (status $status, got '$out')"
  [ -z "$out" ] || fail "a refused local-only forge still handed the caller a posture: '$out'"
done
pass "fm-project-mode: forge=forgejo on local-only is refused like every forge"

[ "$(run_mode colon)" = "no-mistakes off" ] || fail "a colon-spelled token changed the posture: $(run_mode colon)"
[ "$(run_forge colon)" = "none" ] || fail "forge:forgejo must not bind a forge; only forge=forgejo does: $(run_forge colon)"
pass "fm-project-mode: the colon spelling forge:forgejo is not a forge binding"

for flag in "" --forge; do
  # shellcheck disable=SC2086 # An empty flag must expand to nothing.
  out=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" $flag glabbed 2>/dev/null)
  status=$?
  [ "$status" -eq 3 ] || fail "forge=gitlab did not refuse${flag:+ under $flag} (status $status, got '$out')"
  [ -z "$out" ] || fail "a refused forge=gitlab still handed the caller a posture: '$out'"
done
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" glabbed 2>&1 >/dev/null) || true
assert_contains "$err" 'forge=forgejo' "the unknown-forge refusal did not name forge=forgejo as an accepted value"
assert_contains "$err" 'forge=external' "the unknown-forge refusal did not name forge=external as an accepted value"
pass "fm-project-mode: a value outside none|gerrit|forgejo|external is refused and the refusal names the accepted values"

[ "$(run_forge reviewed)" = "external" ] || fail "forge=external did not resolve: $(run_forge reviewed)"
[ "$(run_mode reviewed)" = "direct-PR off" ] || fail "forge=external changed the two-word output: $(run_mode reviewed)"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" reviewed 2>&1 >/dev/null)
[ -z "$err" ] || fail "a registered forge=external warned: $err"
[ "$(run_mode reviewed-yolo)" = "direct-PR off" ] || fail "+yolo on forge=external must report yolo=off: $(run_mode reviewed-yolo)"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" reviewed-yolo 2>&1 >/dev/null)
assert_contains "$err" "yolo is inactive for forge=external" "+yolo on forge=external was dropped without a refusal"
for flag in "" --forge; do
  # shellcheck disable=SC2086 # An empty flag must expand to nothing.
  out=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" $flag reviewed-local 2>/dev/null)
  status=$?
  [ "$status" -eq 3 ] || fail "local-only with forge=external did not refuse${flag:+ under $flag} (status $status, got '$out')"
  [ -z "$out" ] || fail "a refused local-only external forge still handed the caller a posture: '$out'"
done
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" near-miss 2>&1 >/dev/null)
assert_contains "$err" "forge=external" "the near-miss warning does not list forge=external"
pass "fm-project-mode: forge=external binds direct-PR, reports yolo=off with a refusal, and is refused on local-only"

[ "$(run_forge missing-project)" = "none" ] || fail "a missing project must default --forge to none: $(run_forge missing-project)"
[ "$(FM_DATA_OVERRIDE="$TMP_ROOT/no-such-dir" "$PROJECT_MODE" --forge legacy 2>/dev/null)" = "none" ] \
  || fail "an absent registry file must default --forge to none"
pass "fm-project-mode: a missing project or absent registry defaults --forge to none"

run_pr() {
  FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --pr "$1" 2>/dev/null
}

[ "$(run_pr legacy)" = "auto" ] || fail "an entry with no pr token must report pr auto: $(run_pr legacy)"
[ "$(run_pr flagged)" = "auto" ] || fail "mode and +yolo with no pr token must report pr auto: $(run_pr flagged)"
[ "$(run_pr missing-project)" = "auto" ] || fail "a missing project must default --pr to auto: $(run_pr missing-project)"
[ "$(FM_DATA_OVERRIDE="$TMP_ROOT/no-such-dir" "$PROJECT_MODE" --pr legacy 2>/dev/null)" = "auto" ] \
  || fail "an absent registry file must default --pr to auto"
pass "fm-project-mode: an entry with no pr token, a missing project, or an absent registry reports pr auto"

[ "$(run_pr hand)" = "manual" ] || fail "pr=manual did not resolve: $(run_pr hand)"
[ "$(run_mode hand)" = "no-mistakes off" ] || fail "pr=manual changed the two-word output: $(run_mode hand)"
[ "$(run_forge hand)" = "none" ] || fail "pr=manual changed the forge: $(run_forge hand)"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" hand 2>&1 >/dev/null)
[ -z "$err" ] || fail "a registered pr=manual warned: $err"
[ "$(run_pr hand-first)" = "manual" ] || fail "pr=manual placed first did not resolve: $(run_pr hand-first)"
[ "$(run_mode hand-first)" = "no-mistakes on" ] || fail "pr=manual placed first displaced the mode or +yolo: $(run_mode hand-first)"
[ "$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --branch-prefix hand-first 2>/dev/null)" = "" ] \
  || fail "pr=manual placed first displaced the empty branch= override"
pass "fm-project-mode: pr=manual binds in any token order and leaves mode, yolo, forge, and branch alone"

[ "$(run_pr hand-prod)" = "manual" ] || fail "pr=manual on the conditional policy did not resolve: $(run_pr hand-prod)"
[ "$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --raw hand-prod 2>/dev/null)" = "no-mistakes-prod-only off" ] \
  || fail "pr=manual changed the raw conditional-policy output"
pass "fm-project-mode: pr=manual is kept on a no-mistakes-prod-only project"

for name in hand-direct hand-local hand-forgejo hand-empty hand-auto; do
  for flag in "" --pr; do
    # shellcheck disable=SC2086 # An empty flag must expand to nothing.
    out=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" $flag "$name" 2>/dev/null)
    status=$?
    [ "$status" -eq 3 ] || fail "$name did not refuse${flag:+ under $flag} (status $status, got '$out')"
    [ -z "$out" ] || fail "a refused $name still handed the caller a posture: '$out'"
  done
  [ "$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --forge "$name" 2>/dev/null)" != "" ] \
    || fail "--forge refused over the pr token of $name"
done
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --pr hand-empty 2>&1 >/dev/null)
assert_contains "$err" "empty PR-text binding" "the empty pr= refusal did not name the empty value"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --pr hand-auto 2>&1 >/dev/null)
assert_contains "$err" "pr=manual" "the unknown pr value refusal did not name the accepted value"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --pr hand-direct 2>&1 >/dev/null)
assert_contains "$err" "only a no-mistakes ship takes it" "the direct-PR refusal did not say why"
pass "fm-project-mode: pr=manual refuses another mode, a bound forge, an empty value, and an unknown value, but leaves --forge answerable"

run_proof() {
  FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --proof "$1" 2>/dev/null
}

for name in proved proved-first proved-prod proved-forgejo; do
  [ "$(run_proof "$name")" = required ] || fail "$name: proof=required did not resolve: $(run_proof "$name")"
  err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --proof "$name" 2>&1 >/dev/null)
  [ -z "$err" ] || fail "$name: a registered proof=required warned: $err"
done
[ "$(run_mode proved)" = "direct-PR off" ] || fail "proof=required changed the two-word output: $(run_mode proved)"
[ "$(run_mode proved-first)" = "direct-PR on" ] || fail "proof=required placed first displaced the mode or +yolo: $(run_mode proved-first)"
[ "$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --branch-prefix proved-first 2>/dev/null)" = "" ] \
  || fail "proof=required displaced the empty branch= override"
for name in legacy flagged lead colon hand checked; do
  [ "$(run_proof "$name")" = required ] || fail "$name: an entry without a proof setting must need the proof: $(run_proof "$name")"
done
for name in open-direct open-prod; do
  [ "$(run_proof "$name")" = none ] || fail "$name: the recorded proof=none did not resolve: $(run_proof "$name")"
done
pass "fm-project-mode: only a recorded proof=none answers none, and an entry without a proof setting needs the proof"

for name in proved-pipeline proved-default proved-local proved-gerrit proved-external proved-empty proved-other open-local; do
  for flag in "" --proof; do
    out=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" ${flag:+"$flag"} "$name" 2>/dev/null)
    status=$?
    [ "$status" -eq 3 ] || fail "$name did not refuse${flag:+ under $flag} (status $status, got '$out')"
    [ -z "$out" ] || fail "a refused $name still handed the caller a posture: '$out'"
  done
  err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --proof "$name" 2>&1 >/dev/null)
  assert_contains "$err" "proof=" "$name: the refusal did not name the token"
done
pass "fm-project-mode: proof= refuses another mode, a forge that firstmate does not merge on, and another value"

for row in "proved-typo prof=required" "extra later"; do
  name=${row%% *}
  [ "$(run_mode "$name")" = "direct-PR off" ] || fail "$name: an unknown token changed the posture: $(run_mode "$name")"
  [ "$(run_proof "$name")" = required ] || fail "$name: an unknown token removed the proof: $(run_proof "$name")"
  err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" --proof "$name" 2>&1 >/dev/null)
  assert_contains "$err" "unknown token \"${row#* }\"" "$name: the unknown token gave no warning"
done
[ "$(run_mode checked)" = "direct-PR off" ] || fail "verify: changed the posture: $(run_mode checked)"
err=$(FM_DATA_OVERRIDE="$DATA" "$PROJECT_MODE" checked 2>&1 >/dev/null)
[ -z "$err" ] || fail "a verify: token of the user gave a warning: $err"
pass "fm-project-mode: an unknown token changes nothing and gives a warning, and verify: gives none"

[ "$(run_mode missing-project)" = "direct-PR off" ] || fail "an unregistered project must default to direct-PR off: $(run_mode missing-project)"
[ "$(run_proof missing-project)" = required ] || fail "an unregistered project must need a proof: $(run_proof missing-project)"
[ "$(FM_DATA_OVERRIDE="$TMP_ROOT/no-such-dir" "$PROJECT_MODE" legacy 2>/dev/null)" = "direct-PR off" ] \
  || fail "an absent registry must default to direct-PR off"
[ "$(FM_DATA_OVERRIDE="$TMP_ROOT/no-such-dir" "$PROJECT_MODE" --proof legacy 2>/dev/null)" = required ] \
  || fail "an absent registry must need a proof"
pass "fm-project-mode: an unregistered project gets direct-PR off with a proof"

echo "# fm-project-mode.test.sh: all assertions passed"
