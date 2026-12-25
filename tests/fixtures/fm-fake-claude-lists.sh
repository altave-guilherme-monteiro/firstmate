#!/usr/bin/env bash

fm_test_fake_claude_lists() {
  cat > "$1" <<'FAKE'
printf '%s\n' "$*" >> "$FAKE/calls"
if [ "$1" = plugin ]; then cat "$FAKE/plugins.json"; exit 0; fi
pwd -P >> "$FAKE/dirs"
[ ! -e "$FAKE/silent" ] || exit 1
settings='' plugin='' tools=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --settings) settings=$2; shift ;;
    --plugin-dir) plugin=$2; shift ;;
    --tools=*) tools=${1#--tools=} ;;
  esac
  shift
done
cp "$settings" "$FAKE/asked.json"
[ ! -e "$FAKE/during" ] || . "$FAKE/during"
{
  for dir in "$plugin"/skills/*/; do
    [ -d "$dir" ] || continue
    name=$(basename "$dir")
    grep -q '^user-invocable: false' "$dir/SKILL.md" || [ -e "$FAKE/lose-$name" ] || printf 'worker-type:%s\n' "$name"
  done
  for name in $(ls .claude/skills 2>/dev/null) $(cat "$FAKE/bundled" 2>/dev/null); do
    jq -e --arg name "$name" '.skillOverrides[$name] == "off"' "$settings" >/dev/null || printf '%s\n' "$name"
  done
  cat "$FAKE/stuck" 2>/dev/null
} > "$FAKE/skills"
jq -cn --rawfile skills "$FAKE/skills" --arg tools "$tools,$(cat "$FAKE/tools" 2>/dev/null)" \
  --arg connectors "$(cat "$FAKE/connectors" 2>/dev/null)" --arg version "$(cat "$FAKE/version" 2>/dev/null || echo 2.1.357)" '
  def lines: split("\n") | map(select(. != ""));
  {type: "system", subtype: "init", claude_code_version: $version, skills: ($skills | lines),
   tools: ($tools | split(",") | map(select(. != ""))), mcp_servers: ($connectors | lines | map({name: .}))}'
FAKE
  chmod +x "$1"
}
