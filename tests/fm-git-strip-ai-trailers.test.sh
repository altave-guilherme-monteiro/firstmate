#!/usr/bin/env bash
# Behavior tests for the spawn-owned AI commit-trailer strip.
#
# Cursor injects Co-Authored-By after the typed message, so these cases assert
# the commit OBJECT, never the string passed to -m. The strip is the public
# interface; tests drive git commit through the installed hooksPath the same
# way a fleet-launched pane does.
set -u

# A fleet pane already carries GIT_CONFIG core.hooksPath. These cases set that
# override themselves, so drop the inherited one before any git command.
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_CONFIG_PARAMETERS

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

STRIP="$ROOT/bin/fm-git-strip-ai-trailers.sh"
TMP_ROOT=$(fm_test_tmproot fm-git-strip-ai-trailers)

fm_git_identity 'Captain Tests' 'captain@example.invalid'

with_hooks_env() {  # <hooks-dir> <command...>
  local hooks=$1
  shift
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$hooks "$@"
}

make_repo() {
  local dir=$1
  fm_git_init_commit "$dir"
}

test_cursor_trailer_does_not_reach_the_commit_object() {
  local repo hooks body author
  repo="$TMP_ROOT/cursor-object"
  make_repo "$repo"
  hooks="$TMP_ROOT/hooks-cursor"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed on a real git repo"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: keep the typed message clean'
  body=$(git -C "$repo" log -1 --format=%B)
  author=$(git -C "$repo" log -1 --format='%an <%ae>')
  assert_not_contains "$body" "Co-authored-by: Cursor" "Cursor trailer reached the commit object"
  assert_not_contains "$body" "cursoragent@cursor.com" "Cursor email reached the commit object"
  assert_contains "$body" "fix: keep the typed message clean" "subject was rewritten"
  [ "$author" = "Captain Tests <captain@example.invalid>" ] || fail "author was rewritten: $author"
  pass "a Cursor --trailer commit object has no AI co-author and keeps the captain identity"
}


test_human_coauthor_is_kept() {
  local repo hooks body
  repo="$TMP_ROOT/human-coauthor"
  make_repo "$repo"
  hooks="$TMP_ROOT/hooks-human"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' --trailer 'Co-authored-by: Jane Doe <jane@example.com>' -m 'fix: mixed trailers'
  body=$(git -C "$repo" log -1 --format=%B)
  assert_not_contains "$body" "Cursor" "Cursor trailer was not stripped from a mixed message"
  assert_contains "$body" "Co-authored-by: Jane Doe <jane@example.com>" "human co-author was stripped"
  pass "a human Co-authored-by trailer survives next to a stripped Cursor trailer"
}

test_human_at_a_vendor_domain_is_kept() {
  local repo hooks body
  repo="$TMP_ROOT/vendor-human"
  make_repo "$repo"
  hooks="$TMP_ROOT/hooks-vendor-human"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q \
    --trailer 'Co-authored-by: Claude <noreply@anthropic.com>' \
    --trailer 'Co-authored-by: Jane Doe <jane@anthropic.com>' \
    --trailer 'Co-authored-by: Sam Roe <sam@cursor.com>' -m 'fix: vendor staff co-authors'
  body=$(git -C "$repo" log -1 --format=%B)
  assert_not_contains "$body" "noreply@anthropic.com" "the Claude bot trailer reached the commit object"
  assert_contains "$body" "Co-authored-by: Jane Doe <jane@anthropic.com>" "a human at a vendor domain was stripped"
  assert_contains "$body" "Co-authored-by: Sam Roe <sam@cursor.com>" "a human at a vendor domain was stripped"
  pass "a human co-author at a vendor domain survives; only the exact bot address is stripped"
}

test_hook_manager_cannot_displace_the_strip() {
  local repo hooks target body
  if [ "$(id -u)" = 0 ]; then
    pass "a hook manager cannot displace the strip (skipped as root)"
    return 0
  fi
  repo="$TMP_ROOT/hook-manager"
  make_repo "$repo"
  hooks="$TMP_ROOT/hooks-manager"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  target=$(with_hooks_env "$hooks" git -C "$repo" rev-parse --path-format=absolute --git-path hooks)
  [ "$target" = "$hooks" ] || fail "a hook manager in the pane would resolve $target, not the strip dir $hooks"
  mv "$target/commit-msg" "$target/commit-msg.old" 2>/dev/null &&
    fail "a hook manager could rename the strip's commit-msg aside"
  (printf '#!/bin/sh\nexit 0\n' >"$target/commit-msg") 2>/dev/null &&
    fail "a hook manager could overwrite the strip's commit-msg"
  (printf '#!/bin/sh\nexit 0\n' >"$target/post-update") 2>/dev/null &&
    fail "a hook manager could add a hook to the strip dir"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: after a manager tried'
  body=$(git -C "$repo" log -1 --format=%B)
  assert_not_contains "$body" "cursoragent@cursor.com" "Cursor trailer survived a hook manager's install attempt"
  pass "a hook manager resolving the pane hooks dir fails instead of displacing the strip"
}

test_reinstall_replaces_a_read_only_install() {
  local repo hooks body
  repo="$TMP_ROOT/reinstall"
  make_repo "$repo"
  hooks="$TMP_ROOT/hooks-reinstall"
  "$STRIP" install "$hooks" "$repo" || fail "first install should succeed"
  "$STRIP" install "$hooks" "$repo" || fail "a relaunch reinstall over the read-only install failed"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: after reinstall'
  body=$(git -C "$repo" log -1 --format=%B)
  assert_not_contains "$body" "cursoragent@cursor.com" "Cursor trailer survived after a reinstall"
  pass "a relaunch reinstall replaces the read-only strip dir and still strips"
}

test_previous_commit_msg_hook_still_runs() {
  local repo orig hooks
  repo="$TMP_ROOT/chain-hook"
  make_repo "$repo"
  orig=$(git -C "$repo" rev-parse --git-path hooks)
  case "$orig" in
  /*) ;;
  *) orig="$repo/$orig" ;;
  esac
  mkdir -p "$orig"
  cat >"$orig/commit-msg" <<'SH'
#!/usr/bin/env bash
printf 'ran\n' > "$(dirname "$1")/orig-commit-msg.ran"
exit 0
SH
  chmod 700 "$orig/commit-msg"
  hooks="$TMP_ROOT/hooks-chain"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: chain'
  [ -f "$repo/.git/orig-commit-msg.ran" ] || fail "the worktree's previous commit-msg hook did not run"
  assert_not_contains "$(git -C "$repo" log -1 --format=%B)" "Co-authored-by: Cursor" \
    "Cursor trailer survived even though the previous hook ran"
  pass "install chains the previous commit-msg hook after stripping"
}

write_marker_hook() {  # <path> <marker>
  cat >"$1" <<SH
#!/usr/bin/env bash
printf 'ran\n' > "\$PWD/$2.ran"
exit 0
SH
  chmod 700 "$1"
}

test_relative_project_hookspath_still_runs() {
  local repo hooks
  repo="$TMP_ROOT/husky-relative"
  make_repo "$repo"
  mkdir -p "$repo/.husky/_"
  write_marker_hook "$repo/.husky/_/pre-commit" husky-pre-commit
  git -C "$repo" config core.hooksPath .husky/_
  hooks="$TMP_ROOT/hooks-husky"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed with a relative core.hooksPath"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: husky relative'
  [ -f "$repo/husky-pre-commit.ran" ] || fail "the project's relative-hooksPath pre-commit hook did not run"
  assert_not_contains "$(git -C "$repo" log -1 --format=%B)" "Co-authored-by: Cursor" \
    "Cursor trailer survived a relative-hooksPath install"
  pass "a relative project core.hooksPath resolves against the worktree and still runs"
}

test_inherited_hookspath_env_does_not_decide_the_chain() {
  local repo hooks parent
  repo="$TMP_ROOT/nested-spawn"
  make_repo "$repo"
  write_marker_hook "$repo/.git/hooks/pre-commit" project-pre-commit
  parent="$TMP_ROOT/parent-hooks"
  mkdir -p "$parent"
  write_marker_hook "$parent/pre-commit" parent-pre-commit
  hooks="$TMP_ROOT/hooks-nested"
  with_hooks_env "$parent" "$STRIP" install "$hooks" "$repo" ||
    fail "install should succeed with an inherited GIT_CONFIG hooksPath"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q -m 'fix: nested spawn'
  [ -f "$repo/project-pre-commit.ran" ] || fail "the project's own pre-commit hook was not chained"
  [ -f "$repo/parent-pre-commit.ran" ] && fail "a parent spawn's hooks were chained into this worktree"
  pass "an inherited GIT_CONFIG hooksPath does not become the chained previous hooks"
}

test_project_hook_generated_after_install_still_runs() {
  local repo hooks
  repo="$TMP_ROOT/late-husky"
  make_repo "$repo"
  git -C "$repo" config core.hooksPath .husky/_
  hooks="$TMP_ROOT/hooks-late"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed before the project's hooks exist"
  mkdir -p "$repo/.husky/_"
  write_marker_hook "$repo/.husky/_/pre-commit" late-pre-commit
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: late husky'
  [ -f "$repo/late-pre-commit.ran" ] || fail "a project hook generated after the spawn did not run"
  assert_not_contains "$(git -C "$repo" log -1 --format=%B)" "Co-authored-by: Cursor" \
    "Cursor trailer survived a late-generated project hooks directory"
  pass "a project hook that appears after install still runs for the rest of the task"
}

test_pane_hookspath_does_not_reroute_another_repository() {
  local repo other hooks
  repo="$TMP_ROOT/task-wt"
  other="$TMP_ROOT/other-repo"
  make_repo "$repo"
  make_repo "$other"
  write_marker_hook "$other/.git/hooks/pre-commit" other-pre-commit
  write_marker_hook "$repo/.git/hooks/pre-commit" task-pre-commit
  hooks="$TMP_ROOT/hooks-pane"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  printf 'note\n' >>"$other/README.md"
  git -C "$other" add README.md
  with_hooks_env "$hooks" git -C "$other" commit -q -m 'fix: other repo'
  [ -f "$other/other-pre-commit.ran" ] || fail "the other repository's own pre-commit hook did not run"
  [ -f "$other/task-pre-commit.ran" ] && fail "the task worktree's pre-commit ran inside another repository"
  [ -f "$repo/task-pre-commit.ran" ] && fail "the task worktree's pre-commit ran while committing elsewhere"
  pass "a pane GIT_CONFIG hooksPath still chains the repository git is actually in"
}

test_empty_project_hookspath_runs_no_repository_hook() {
  local repo hooks err
  repo="$TMP_ROOT/empty-hookspath"
  make_repo "$repo"
  write_marker_hook "$repo/.git/hooks/pre-commit" default-pre-commit
  git -C "$repo" config core.hooksPath ''
  hooks="$TMP_ROOT/hooks-empty"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed with an empty core.hooksPath"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  err=$(with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: empty hooksPath' 2>&1) ||
    fail "a commit in a repo with an empty core.hooksPath was refused: $err"
  assert_equals "" "$err" "an empty core.hooksPath commit printed errors"
  [ -f "$repo/default-pre-commit.ran" ] && fail "a repository hook ran although core.hooksPath is empty"
  assert_not_contains "$(git -C "$repo" log -1 --format=%B)" "Co-authored-by: Cursor" \
    "Cursor trailer survived an empty-hooksPath commit"
  pass "an empty project core.hooksPath runs no repository hook and still strips the trailer"
}

test_unresolvable_project_hookspath_still_refuses() {
  local repo hooks head err
  repo="$TMP_ROOT/unresolvable-hookspath"
  make_repo "$repo"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  git -C "$repo" config core.hooksPath '~fm-no-such-user-6171/hooks'
  hooks="$TMP_ROOT/hooks-unresolvable"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed with an unresolvable core.hooksPath"
  head=$(git -C "$repo" rev-parse HEAD)
  err=$(with_hooks_env "$hooks" git -C "$repo" commit -q -m 'fix: unresolvable hooksPath' 2>&1) &&
    fail "a commit succeeded although the repository's hooks directory cannot be resolved"
  assert_contains "$err" "refusing to skip its pre-commit hook" "the refusal did not name the skipped hook"
  assert_equals 1 "$(printf '%s\n' "$err" | grep -c 'failed to expand user dir')" "git's lookup error was not shown exactly once"
  assert_equals "$head" "$(git -C "$repo" rev-parse HEAD)" "a refused commit still moved HEAD"
  pass "an unresolvable project core.hooksPath still refuses the commit"
}

test_valueless_project_hookspath_still_refuses() {
  local repo hooks head err
  repo="$TMP_ROOT/valueless-hookspath"
  make_repo "$repo"
  hooks="$TMP_ROOT/hooks-valueless"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed before the valueless key is written"
  head=$(git -C "$repo" rev-parse HEAD)
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  printf '[core]\n\thooksPath\n' >>"$repo/.git/config"
  err=$(with_hooks_env "$hooks" git -C "$repo" commit -q -m 'fix: valueless hooksPath' 2>&1) &&
    fail "a commit succeeded although core.hooksPath has no value"
  assert_contains "$err" "refusing to skip its pre-commit hook" "the refusal did not name the skipped hook"
  assert_equals 1 "$(printf '%s\n' "$err" | grep -c "missing value for 'core.hookspath'")" "git's lookup error was not shown exactly once"
  assert_equals "$head" "$(git -C "$repo" -c core.hooksPath=x rev-parse HEAD)" "a refused commit still moved HEAD"
  pass "a valueless project core.hooksPath still refuses the commit"
}

write_refusing_pre_push() {  # <path> <marker>
  cat >"$1" <<SH
#!/usr/bin/env bash
printf 'ran\n' >> "$2"
exit 1
SH
  chmod 700 "$1"
}

# A publish guard installed as the repository's pre-push must run however the
# pane's hooksPath reaches git: the pane export, git -c (GIT_CONFIG_PARAMETERS),
# or a child process that inherits either one.
test_repository_pre_push_runs_on_every_override_channel() {
  local repo remote hooks marker label child_push
  # shellcheck disable=SC2016 # the child shell expands its own positional args
  child_push='git -C "$1" push -q origin "HEAD:refs/heads/$2"'
  repo="$TMP_ROOT/guarded-push"
  remote="$TMP_ROOT/guarded-remote.git"
  make_repo "$repo"
  git init -q --bare "$remote"
  git -C "$repo" remote add origin "$remote"
  marker="$TMP_ROOT/guarded-push.pre-push"
  write_refusing_pre_push "$repo/.git/hooks/pre-push" "$marker"
  hooks="$TMP_ROOT/hooks-guarded"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  for label in env param env+param child-env child-param; do
    rm -f "$marker"
    case "$label" in
    env) with_hooks_env "$hooks" git -C "$repo" push -q origin "HEAD:refs/heads/$label" 2>/dev/null ;;
    param) git -C "$repo" -c core.hooksPath="$hooks" push -q origin "HEAD:refs/heads/$label" 2>/dev/null ;;
    env+param) with_hooks_env "$hooks" git -C "$repo" -c core.hooksPath="$hooks" push -q origin "HEAD:refs/heads/$label" 2>/dev/null ;;
    child-env) with_hooks_env "$hooks" sh -c "$child_push" _ "$repo" "$label" 2>/dev/null ;;
    child-param) git -C "$repo" -c core.hooksPath="$hooks" -c "alias.guarded-push=!git push -q origin HEAD:refs/heads/$label" guarded-push 2>/dev/null ;;
    esac && fail "push via $label succeeded past the repository's refusing pre-push hook"
    [ -f "$marker" ] || fail "the repository's pre-push hook did not run via $label"
    git -C "$remote" rev-parse -q --verify "refs/heads/$label" >/dev/null &&
      fail "push via $label reached the remote despite the refusing pre-push hook"
  done
  pass "the repository's pre-push runs and can refuse under every hooksPath override channel"
}

test_git_c_override_still_strips_and_chains_commit_hooks() {
  local repo hooks
  repo="$TMP_ROOT/param-commit"
  make_repo "$repo"
  write_marker_hook "$repo/.git/hooks/pre-commit" param-pre-commit
  hooks="$TMP_ROOT/hooks-param-commit"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  git -C "$repo" -c core.hooksPath="$hooks" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: git -c override'
  [ -f "$repo/param-pre-commit.ran" ] || fail "the project's pre-commit hook did not run under git -c core.hooksPath"
  assert_not_contains "$(git -C "$repo" log -1 --format=%B)" "Co-authored-by: Cursor" \
    "Cursor trailer survived a git -c core.hooksPath commit"
  pass "a git -c hooksPath override still strips the trailer and chains the project's hooks"
}

# A pane carries inherited GIT_CONFIG entries, such as a scoped HTTPS
# credential.helper, next to the appended hooksPath entry. The repository's own
# hook (git-lfs pre-push, a husky pre-commit) must still see them, wherever the
# hooksPath entry sits and however many times a relaunch appended it.
test_repository_hook_keeps_inherited_git_config() {
  local repo hooks layout record helpers
  repo="$TMP_ROOT/inherited-config"
  make_repo "$repo"
  record="$TMP_ROOT/inherited-config.record"
  cat >"$repo/.git/hooks/pre-commit" <<SH
#!/usr/bin/env bash
{ git config --get-all credential.helper; printf 'hooksPath=%s\\n' "\$(git config --get-all core.hooksPath)"; } >"$record"
SH
  chmod 700 "$repo/.git/hooks/pre-commit"
  hooks="$TMP_ROOT/hooks-inherited-config"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  hooks=$(cd "$hooks" && pwd -P)
  for layout in last middle relaunched; do
    rm -f "$record"
    printf '%s\n' "$layout" >>"$repo/README.md"
    git -C "$repo" add README.md
    case "$layout" in
    last)
      GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0='' \
        GIT_CONFIG_KEY_1=credential.helper GIT_CONFIG_VALUE_1='!gh auth git-credential' \
        GIT_CONFIG_KEY_2=core.hooksPath GIT_CONFIG_VALUE_2="$hooks" \
        git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m "fix: $layout"
      ;;
    middle)
      GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0='' \
        GIT_CONFIG_KEY_1=core.hooksPath GIT_CONFIG_VALUE_1="$hooks" \
        GIT_CONFIG_KEY_2=credential.helper GIT_CONFIG_VALUE_2='!gh auth git-credential' \
        git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m "fix: $layout"
      ;;
    relaunched)
      GIT_CONFIG_COUNT=4 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0='' \
        GIT_CONFIG_KEY_1=credential.helper GIT_CONFIG_VALUE_1='!gh auth git-credential' \
        GIT_CONFIG_KEY_2=core.hooksPath GIT_CONFIG_VALUE_2="$hooks" \
        GIT_CONFIG_KEY_3=core.hooksPath GIT_CONFIG_VALUE_3="$hooks" \
        git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m "fix: $layout"
      ;;
    esac || fail "commit failed with the hooksPath entry $layout"
    [ -f "$record" ] || fail "the repository's pre-commit hook did not run with the hooksPath entry $layout"
    helpers=$(sed '$d' "$record")
    [ "$(printf '%s\n' "$helpers" | tail -n 2)" = $'\n!gh auth git-credential' ] ||
      fail "the repository hook lost the inherited credential helpers with the hooksPath entry $layout: $helpers"
    [ "$(tail -n 1 "$record")" = "hooksPath=" ] ||
      fail "the repository hook still saw this launch's hooksPath with the entry $layout: $(tail -n 1 "$record")"
    assert_not_contains "$(git -C "$repo" log -1 --format=%B)" "Co-authored-by: Cursor" \
      "Cursor trailer survived with the hooksPath entry $layout"
  done
  pass "the repository's own hook keeps inherited GIT_CONFIG entries such as a scoped credential helper"
}

# env-file may be handed a symlinked spelling of the hooks directory. The
# wrapper must still recognise its own entry, or the repository hook is skipped.
test_env_file_canonicalizes_hooks_dir() {
  local repo hooks link env_file record
  repo="$TMP_ROOT/env-file-symlink"
  make_repo "$repo"
  record="$TMP_ROOT/env-file-symlink.record"
  cat >"$repo/.git/hooks/pre-commit" <<SH
#!/usr/bin/env bash
git config --get-all credential.helper >"$record"
SH
  chmod 700 "$repo/.git/hooks/pre-commit"
  hooks="$TMP_ROOT/hooks-env-file-symlink"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  link="$TMP_ROOT/hooks-env-file-link"
  ln -s "$hooks" "$link"
  env_file="$TMP_ROOT/env-file-symlink.sh"
  GIT_CONFIG_COUNT=2 "$STRIP" env-file "$link" "$env_file" || fail "env-file should succeed through a symlinked hooks path"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0='' \
    GIT_CONFIG_KEY_1=credential.helper GIT_CONFIG_VALUE_1='!gh auth git-credential' \
    sh -c '. "$1" && exec git -C "$2" commit -q -m "fix: symlinked hooks path"' _ "$env_file" "$repo" ||
    fail "commit failed through the symlinked hooks path"
  [ -f "$record" ] || fail "the repository's pre-commit hook was skipped for a symlinked hooks path"
  [ "$(cat "$record")" = $'\n!gh auth git-credential' ] ||
    fail "the repository hook lost the inherited credential helpers for a symlinked hooks path: $(cat "$record")"
  pass "env-file writes the canonical hooks path so wrappers still chain the repository hook"
}

test_cortex_attribution_does_not_reach_the_commit_object() {
  local repo hooks body
  repo="$TMP_ROOT/cortex-object"
  make_repo "$repo"
  hooks="$TMP_ROOT/hooks-cortex"
  "$STRIP" install "$hooks" "$repo" || fail "install should succeed"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  # The exact message Cortex Code 1.1.104 produced live: its typed -m body,
  # a Generated with link line, then the Co-authored-by trailer.
  with_hooks_env "$hooks" git -C "$repo" commit -q \
    -m 'probe commit' \
    -m 'Generated with [Snowflake CoCo](https://docs.snowflake.com/en/user-guide/cortex-code/cortex-code)' \
    -m 'Co-authored-by: Snowflake CoCo <noreply@snowflake.com>' \
    -m 'Co-authored-by: Jane Doe <jane@snowflake.com>' \
    -m 'Generated with care by a human, no link'
  body=$(git -C "$repo" log -1 --format=%B)
  assert_not_contains "$body" "Snowflake CoCo" "Cortex attribution reached the commit object"
  assert_not_contains "$body" "noreply@snowflake.com" "Cortex bot address reached the commit object"
  assert_contains "$body" "probe commit" "subject was rewritten"
  assert_contains "$body" "Co-authored-by: Jane Doe <jane@snowflake.com>" "a human at the vendor domain was stripped"
  assert_contains "$body" "Generated with care by a human, no link" "an unrelated Generated with line was stripped"
  pass "Cortex Code's Generated with line and co-author trailer are stripped; a human at its vendor domain is kept"
}

test_strip_msgfile_alone_does_not_rewrite_author_fields() {
  local msg
  msg="$TMP_ROOT/msg.txt"
  printf '%s\n' 'fix: subject' '' 'Co-authored-by: Cursor <cursoragent@cursor.com>' >"$msg"
  "$STRIP" "$msg" || fail "strip should succeed"
  assert_not_contains "$(cat "$msg")" "Cursor" "strip left the Cursor trailer in the file"
  assert_contains "$(cat "$msg")" "fix: subject" "strip dropped the subject"
  pass "commit-msg file mode strips the trailer and keeps the subject"
}

test_commandcode_trailer_is_stripped() {
  local msg
  msg="$TMP_ROOT/commandcode-msg.txt"
  printf '%s\n' 'Add computed sum to answer.txt' '' 'Co-authored-by: CommandCodeBot <noreply@commandcode.ai>' >"$msg"
  "$STRIP" "$msg" || fail "strip should succeed"
  assert_not_contains "$(cat "$msg")" "CommandCodeBot" "strip left the Command Code trailer in the file"
  assert_contains "$(cat "$msg")" "Add computed sum to answer.txt" "strip dropped the subject"
  pass "the Command Code trailer a worker writes into its own message is stripped"
}

test_no_strip_keeps_the_message_and_still_chains() {
  local repo hooks orig body
  repo="$TMP_ROOT/no-strip"
  make_repo "$repo"
  orig="$repo/.git/hooks"
  mkdir -p "$orig"
  cat >"$orig/commit-msg" <<'SH'
#!/usr/bin/env bash
printf 'ran\n' > "$(dirname "$1")/orig-commit-msg.ran"
SH
  chmod 700 "$orig/commit-msg"
  hooks="$TMP_ROOT/hooks-no-strip"
  "$STRIP" install --no-strip "$hooks" "$repo" || fail "install --no-strip should succeed"
  printf 'note\n' >>"$repo/README.md"
  git -C "$repo" add README.md
  with_hooks_env "$hooks" git -C "$repo" commit -q --trailer 'Co-authored-by: Cursor <cursoragent@cursor.com>' -m 'fix: kept trailer'
  body=$(git -C "$repo" log -1 --format=%B)
  assert_contains "$body" "cursoragent@cursor.com" "install --no-strip still stripped the trailer"
  assert_present "$repo/.git/orig-commit-msg.ran" "install --no-strip did not chain the repository's commit-msg hook"
  pass "install --no-strip leaves commit messages untouched while still chaining"
}

test_push_guard_install_runs_the_guard_before_chaining() {
  local repo hooks guard bare out rc
  repo="$TMP_ROOT/push-guard"
  make_repo "$repo"
  bare="$TMP_ROOT/push-guard-origin.git"
  git init -q --bare "$bare"
  git -C "$repo" remote add origin "file://$bare"
  guard="$TMP_ROOT/push-guard-file"
  "$ROOT/bin/fm-git-push-guard.sh" write "$guard" "$repo" fm/t1 fm/ || fail "guard write failed"
  hooks="$TMP_ROOT/hooks-push-guard"
  "$STRIP" install --push-guard "$guard" "$hooks" "$repo" || fail "install --push-guard should succeed"
  [ ! -w "$hooks/pre-push" ] || fail "the guarded pre-push wrapper is writable"
  [ ! -w "$hooks/fm-push-guard" ] || fail "the installed guard record is writable"
  out=$(with_hooks_env "$hooks" git -C "$repo" push origin HEAD:refs/heads/main 2>&1)
  rc=$?
  [ "$rc" -ne 0 ] || fail "the guarded pre-push let a push to origin through"
  assert_contains "$out" "fm-git-push-guard: refused:" "the guarded pre-push did not run the guard"
  "$STRIP" install --push-guard "$TMP_ROOT/no-such-guard" "$TMP_ROOT/hooks-missing-guard" "$repo" 2>/dev/null \
    && fail "install accepted a missing guard file"
  pass "install --push-guard writes a read-only pre-push that runs the guard before chaining"
}


CHECK="$ROOT/bin/fm-commit-check.sh"

commit_check_repo() {  # <name> <project> <config-lines...> -> sets CC_REPO CC_HOOKS CC_CONFIG CC_MACHINE
  local name=$1 project=$2
  shift 2
  CC_REPO="$TMP_ROOT/cc-$name"
  CC_HOOKS="$TMP_ROOT/cc-hooks-$name"
  CC_CONFIG="$TMP_ROOT/cc-config-$name"
  CC_MACHINE="$TMP_ROOT/cc-machine-$name"
  mkdir -p "$CC_CONFIG" "$CC_MACHINE"
  make_repo "$CC_REPO"
  printf '%s\n' "$@" >"$CC_CONFIG/commit-check"
  "$STRIP" install --commit-check "$CC_CONFIG" "$project" "$CC_MACHINE" "$CC_HOOKS" "$CC_REPO" \
    || fail "install with a commit-check should succeed for $name"
}

cc_commit() {  # <message>
  with_hooks_env "$CC_HOOKS" git -C "$CC_REPO" commit -q -m "$1" 2>&1
}

test_commit_check_refuses_a_bad_commit_and_passes_after_the_fix() {
  local out
  commit_check_repo refuse demo 'project demo' 'timeout 30' 'run cat answer.txt | grep -qx good || { echo "bad line"; echo "answer is not good"; exit 3; }'
  printf 'bad\n' >"$CC_REPO/answer.txt"
  git -C "$CC_REPO" add answer.txt
  out=$(cc_commit 'feat: bad answer') && fail "a commit that breaks a check was accepted"
  assert_contains "$out" 'commit-check: refused' "the refusal is not named"
  assert_contains "$out" 'grep -qx good' "the refusal does not name the command"
  assert_contains "$out" 'answer is not good' "the refusal does not show the last output lines"
  assert_contains "$out" 'status 3' "the refusal does not show the exit status"
  [ "$(git -C "$CC_REPO" rev-list --count HEAD)" = 1 ] || fail "a refused commit moved HEAD"
  printf 'good\n' >"$CC_REPO/answer.txt"
  git -C "$CC_REPO" add answer.txt
  out=$(cc_commit 'feat: good answer') || fail "the corrected commit was refused: $out"
  [ "$(git -C "$CC_REPO" rev-list --count HEAD)" = 2 ] || fail "the corrected commit did not land"
  pass "commit-check refuses a failing commit with the command and its last output, and passes after the fix"
}

test_commit_check_stops_a_long_check_and_all_its_processes() {
  local out pids
  pids="$TMP_ROOT/cc-timeout-pids"
  : >"$pids"
  commit_check_repo timeout demo 'project demo' 'timeout 2' "run (sleep 301 & echo \$! >>\"$pids\"); sleep 302 & echo \$! >>\"$pids\"; wait"
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  out=$(cc_commit 'feat: slow') && fail "a check over its time limit was accepted"
  assert_contains "$out" 'timed out after 2 s' "the refusal does not give the time limit reason"
  [ "$(wc -l <"$pids")" = 2 ] || fail "the check did not start its two processes"
  sleep 1
  assert_none_alive "$pids" "a process of the timed out check still runs"
  pass "a check over its time limit is refused with that reason and none of its processes continue"
}

assert_none_alive() {  # <pid-file> <message>
  local pid
  while read -r pid; do
    ! kill -0 "$pid" 2>/dev/null || { kill -KILL "$pid" 2>/dev/null; fail "$2: $pid"; }
  done <"$1"
}

test_commit_check_stops_its_command_when_the_commit_is_interrupted() {
  local pids started=0 i hook_pid
  pids="$TMP_ROOT/cc-signal-pids"
  : >"$pids"
  commit_check_repo signal demo 'project demo' 'timeout 600' "run sleep 303 & echo \$! >>\"$pids\"; wait"
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  set -m
  (cd "$CC_REPO" && exec "$CHECK" run "$CC_HOOKS/fm-commit-check") >/dev/null 2>&1 &
  hook_pid=$!
  set +m
  for i in $(seq 1 50); do
    [ -s "$pids" ] && { started=1; break; }
    sleep 0.1
  done
  [ "$started" = 1 ] || { kill -KILL -- "-$hook_pid" 2>/dev/null; fail "the check command did not start"; }
  kill -TERM -- "-$hook_pid"
  for i in $(seq 1 50); do
    kill -0 "$hook_pid" 2>/dev/null || break
    sleep 0.1
  done
  sleep 1
  assert_none_alive "$pids" "an interrupted commit left its check command running"
  pass "a signal to the hook stops the running check command and its group"
}

test_commit_check_reports_a_command_that_stops_its_own_group_at_once() {
  local out start
  commit_check_repo selfkill demo 'project demo' 'timeout 60' 'run kill -KILL 0'
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  start=$SECONDS
  out=$(cc_commit 'feat: selfkill') && fail "a command that killed itself was accepted"
  [ $((SECONDS - start)) -lt 20 ] || fail "the hook waited for the time limit after the command had ended"
  assert_contains "$out" 'exit status' "the refusal does not show the exit status"
  assert_not_contains "$out" 'timed out' "a command that ended was reported as a time limit"
  pass "a command that ends its own process group is refused at once with its exit status"
}

test_commit_check_leaves_other_repositories_alone() {
  local other out
  commit_check_repo scope demo 'project demo' 'timeout 30' 'run false'
  other="$TMP_ROOT/cc-other-repo"
  make_repo "$other"
  printf 'y\n' >"$other/b.txt"
  git -C "$other" add b.txt
  out=$(with_hooks_env "$CC_HOOKS" git -C "$other" commit -q -m 'feat: elsewhere' 2>&1) || fail "a commit in another repository was refused: $out"
  rm -rf "$TMP_ROOT/cc-scope-inner"
  rm -f "$CC_REPO/a.txt"
  printf 'project demo\ntimeout 30\nrun git init -q "%s" && git -C "%s" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m inner\n' \
    "$TMP_ROOT/cc-scope-inner" "$TMP_ROOT/cc-scope-inner" >"$CC_CONFIG/commit-check"
  chmod -R u+w "$CC_HOOKS" && rm -rf "$CC_HOOKS"
  "$STRIP" install --commit-check "$CC_CONFIG" demo "$CC_MACHINE" "$CC_HOOKS" "$CC_REPO" || fail "reinstall failed"
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  out=$(cc_commit 'feat: inner commit') || fail "a check that commits in a test repository was refused: $out"
  pass "the check runs only for the working copy of the task, and a check command can commit in a test repository"
}

test_commit_check_hooks_folder_can_be_cleaned_up_like_teardown() {
  commit_check_repo cleanup demo 'project demo' 'timeout 30' 'run true'
  chmod u+w "$CC_HOOKS" 2>/dev/null
  rm -rf "$CC_HOOKS" || fail "the hooks folder with a check cannot be removed after chmod u+w on its top folder"
  [ ! -e "$CC_HOOKS" ] || fail "the hooks folder is still there"
  pass "a hooks folder with a check is removed the way task cleanup removes it"
}

test_commit_check_sees_only_the_staged_content_and_changes_nothing() {
  local out before after
  commit_check_repo staged demo 'project demo' 'timeout 30' 'run grep -qx good answer.txt'
  printf 'good\n' >"$CC_REPO/answer.txt"
  git -C "$CC_REPO" add answer.txt
  cc_commit 'feat: good answer' >/dev/null || fail "setup commit was refused"
  printf 'bad\n' >"$CC_REPO/answer.txt"
  git -C "$CC_REPO" add answer.txt
  printf 'good\n' >"$CC_REPO/answer.txt"
  printf 'loose\n' >"$CC_REPO/untracked.txt"
  before=$(cd "$CC_REPO" && { git ls-files -s; git status --porcelain=v2; cksum answer.txt untracked.txt; git diff; } 2>&1)
  out=$(cc_commit 'feat: staged bad') && fail "an unstaged fix made a bad staged commit pass"
  assert_contains "$out" 'commit-check: refused' "the refusal is not named"
  after=$(cd "$CC_REPO" && { git ls-files -s; git status --porcelain=v2; cksum answer.txt untracked.txt; git diff; } 2>&1)
  [ "$before" = "$after" ] || fail "a refused commit changed the index, the working files, or the untracked files"
  pass "the checks see only the staged content, and a refused commit leaves index, working files, and untracked files as they were"
}

test_commit_check_does_nothing_without_configuration_for_the_project() {
  local out
  commit_check_repo other other 'project other' 'timeout 30' 'run false'
  "$CHECK" applies "$CC_CONFIG" demo && fail "applies named a project that has no section"
  chmod -R u+w "$CC_HOOKS" && rm -rf "$CC_HOOKS"
  "$STRIP" install "$CC_HOOKS" "$CC_REPO" || fail "plain install failed"
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  out=$(cc_commit 'feat: no check') || fail "a commit without configuration was refused: $out"
  [ ! -e "$CC_HOOKS/chain" ] || fail "an install without configuration changed the pre-commit hook"
  rm -f "$CC_CONFIG/commit-check"
  "$CHECK" applies "$CC_CONFIG" demo
  [ "$?" = 1 ] || fail "applies did not report an absent file as not configured"
  pass "without configuration for a project the commit and the hooks are unchanged"
}

test_commit_check_runs_after_the_project_pre_commit_hook() {
  local out order
  commit_check_repo order demo 'project demo' 'timeout 30' "run echo check >>\"$TMP_ROOT/cc-order.log\""
  mkdir -p "$CC_REPO/.git/hooks"
  printf '#!/bin/sh\necho project >>"%s"\n' "$TMP_ROOT/cc-order.log" >"$CC_REPO/.git/hooks/pre-commit"
  printf '#!/bin/sh\necho message >>"%s"\n' "$TMP_ROOT/cc-order.log" >"$CC_REPO/.git/hooks/commit-msg"
  chmod +x "$CC_REPO/.git/hooks/pre-commit" "$CC_REPO/.git/hooks/commit-msg"
  rm -f "$TMP_ROOT/cc-order.log"
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  out=$(cc_commit 'feat: order') || fail "the commit was refused: $out"
  order=$(tr '\n' ' ' <"$TMP_ROOT/cc-order.log")
  [ "$order" = 'project check message ' ] || fail "hook order is '$order', not project, check, message"
  printf 'y\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  printf '#!/bin/sh\necho project >>"%s"\nexit 1\n' "$TMP_ROOT/cc-order.log" >"$CC_REPO/.git/hooks/pre-commit"
  rm -f "$TMP_ROOT/cc-order.log"
  cc_commit 'feat: refused by project' >/dev/null && fail "a refusing project hook was bypassed"
  [ "$(cat "$TMP_ROOT/cc-order.log")" = project ] || fail "the check ran after a refusing project hook"
  pass "the pre-commit hook of the project runs first and unchanged, then the check, then commit-msg"
}

test_commit_check_refuses_heavy_commands_on_a_protected_machine() {
  local out
  commit_check_repo heavy demo 'project demo' 'timeout 30' "run touch \"$TMP_ROOT/cc-heavy-ran\"; bin/fm-lint.sh"
  printf 'protected\n' >"$CC_MACHINE/machine-guard"
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt
  out=$(cc_commit 'feat: heavy') && fail "a heavy check ran on a protected machine"
  assert_contains "$out" 'commit-check: refused' "the refusal is not named"
  assert_contains "$out" 'another machine or in CI' "the refusal does not say where the command must run"
  [ ! -e "$TMP_ROOT/cc-heavy-ran" ] || fail "a command ran before the heavy command was refused"
  rm -f "$CC_MACHINE/machine-guard"
  out=$(cc_commit 'feat: heavy elsewhere') && fail "bin/fm-lint.sh does not exist in the snapshot, so the check must fail"
  assert_not_contains "$out" 'another machine or in CI' "an unprotected machine refused a heavy command"
  pass "a heavy check is refused on a protected machine with the place to run it, before any command runs"
}

test_commit_check_configuration_is_validated() {
  local bad out
  commit_check_repo valid demo 'project demo' 'timeout 30' 'run true'
  for bad in 'run true' 'project demo' 'project demo
timeout 0
run true' 'project demo
timeout 30' 'project demo
timeout 30
run true
project demo
timeout 30
run true' 'project demo
timeout 30
link ../outside
run true' 'project demo
timeout 30
link deps/
run true' 'project demo
timeout 30
verify true
run true'; do
    printf '%s\n' "$bad" >"$CC_CONFIG/commit-check"
    "$CHECK" applies "$CC_CONFIG" demo 2>/dev/null
    [ "$?" = 2 ] || fail "an invalid file was accepted: $bad"
    out=$("$STRIP" install --commit-check "$CC_CONFIG" demo "$CC_MACHINE" "$CC_HOOKS" "$CC_REPO" 2>&1) \
      && fail "install accepted an invalid file: $bad"
    assert_contains "$out" "$CC_CONFIG/commit-check" "the error does not name the file"
  done
  pass "an invalid commit-check file makes the install refuse"
}

test_commit_check_link_gives_an_ignored_folder() {
  local out
  commit_check_repo link demo 'project demo' 'timeout 30' 'link deps' 'run test -f deps/lib.txt'
  mkdir -p "$CC_REPO/deps"
  printf 'lib\n' >"$CC_REPO/deps/lib.txt"
  printf 'deps/\n' >"$CC_REPO/.gitignore"
  printf 'x\n' >"$CC_REPO/a.txt"
  git -C "$CC_REPO" add a.txt .gitignore
  out=$(cc_commit 'feat: linked') || fail "a check that needs a linked ignored folder failed: $out"
  pass "a link line gives the check an ignored folder of the working copy"
}

test_cursor_trailer_does_not_reach_the_commit_object
test_commandcode_trailer_is_stripped
test_human_coauthor_is_kept
test_human_at_a_vendor_domain_is_kept
test_hook_manager_cannot_displace_the_strip
test_reinstall_replaces_a_read_only_install
test_previous_commit_msg_hook_still_runs
test_relative_project_hookspath_still_runs
test_inherited_hookspath_env_does_not_decide_the_chain
test_project_hook_generated_after_install_still_runs
test_pane_hookspath_does_not_reroute_another_repository
test_empty_project_hookspath_runs_no_repository_hook
test_unresolvable_project_hookspath_still_refuses
test_valueless_project_hookspath_still_refuses
test_repository_pre_push_runs_on_every_override_channel
test_git_c_override_still_strips_and_chains_commit_hooks
test_repository_hook_keeps_inherited_git_config
test_env_file_canonicalizes_hooks_dir
test_cortex_attribution_does_not_reach_the_commit_object
test_strip_msgfile_alone_does_not_rewrite_author_fields
test_no_strip_keeps_the_message_and_still_chains
test_push_guard_install_runs_the_guard_before_chaining

test_commit_check_refuses_a_bad_commit_and_passes_after_the_fix
test_commit_check_stops_a_long_check_and_all_its_processes
test_commit_check_stops_its_command_when_the_commit_is_interrupted
test_commit_check_reports_a_command_that_stops_its_own_group_at_once
test_commit_check_leaves_other_repositories_alone
test_commit_check_hooks_folder_can_be_cleaned_up_like_teardown
test_commit_check_sees_only_the_staged_content_and_changes_nothing
test_commit_check_does_nothing_without_configuration_for_the_project
test_commit_check_runs_after_the_project_pre_commit_hook
test_commit_check_refuses_heavy_commands_on_a_protected_machine
test_commit_check_configuration_is_validated
test_commit_check_link_gives_an_ignored_folder

echo "# all fm-git-strip-ai-trailers tests passed"
