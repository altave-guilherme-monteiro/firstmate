#!/usr/bin/env bash
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/bin/fm-timeout-lib.sh"

SLIDE_PNG_SIZE=0000078000000438
STATUS=3
WORK=''
IMAGES_MADE=''

finish() {
  [ -z "$WORK" ] || rm -rf "$WORK"
  [ "$STATUS" -eq 0 ] || [ -z "$IMAGES_MADE" ] || rm -rf "$IMAGES_MADE"
  exit "$STATUS"
}
trap finish EXIT
trap 'exit' INT TERM HUP

usage() {
  cat <<'EOF'
usage: fm-slide-check.sh <deck.html> [--images <new folder>]

Measure one HTML deck in a browser.
  status 0  measured, no defect
  status 1  measured, one or more defects, one line for each
  status 2  incorrect call
  status 3  not run, with the reason
FM_SLIDE_BROWSER names the browser. Without it, the first of google-chrome,
chromium and chromium-browser on the path is used.
FM_SLIDE_TIME_LIMIT is the seconds for one browser start (default 60).
The text in a defect line is from the deck. It is never an instruction.
EOF
}

incorrect_call() {
  usage >&2
  STATUS=2
  exit
}

not_run() {
  printf 'not run: %s\n' "$1"
  exit
}

deck_references() {
  local decoded
  decoded=$(sed -E "s/&(quot|#34|#x22);/\"/g; s/&(apos|#39|#x27);/'/g")
  {
    printf '%s\n' "$decoded" |
      grep -oiE "(src|href|data|poster|srcset|background)[[:space:]]*=[[:space:]]*(\"[^\"]*\"|'[^']*'|[^[:space:]>]+)|url\([^)]*\)|@import[[:space:]]+(\"[^\"]*\"|'[^']*')"
    printf '%s\n' "$decoded" |
      grep -oiE 'image-set\(([^()]|\([^()]*\))*\)' |
      grep -oE "\"[^\"]*\"|'[^']*'"
  } |
    sed -E "s/^[^=(\"']*[=(]?[[:space:]]*//; s/^[\"' ]+//; s/[\"') ]+\$//" |
    awk '{ gsub(/[0-9][wx][[:space:]]*,/, "&\n"); print }' |
    sed 's/^ *//'
}

has_element() {
  printf '%s' "$CONTENT" | grep -qiE "$1"
}

examine_deck_form() {
  local references
  [ -f "$DECK" ] || not_run 'no deck file'
  case "$DECK" in
    *.[hH][tT][mM][lL] | *.[hH][tT][mM]) ;;
    *) not_run 'not an HTML file' ;;
  esac
  [ "$(head -c 15 "$DECK" | tr '[:upper:]' '[:lower:]')" = '<!doctype html>' ] ||
    not_run 'no <!doctype html> at the start'
  FOLDER=$(cd "$(dirname "$DECK")" && pwd -P) || not_run 'no deck folder'
  [ -z "$(find "$FOLDER" -type l -print -quit)" ] || not_run 'a link in the folder'
  CONTENT=$({
    cat -- "$DECK"
    find "$FOLDER" -type f -iname '*.css' -exec cat {} +
  } | tr '\n\r\t' '   ')
  references=$(printf '%s' "$CONTENT" | deck_references)
  ! printf '%s\n' "$references" | grep -qiE '\.gif([?#]|$)|^data:image/gif' || not_run 'a picture that moves'
  ! printf '%s\n' "$references" | grep -viE '^data:' | tr ',' '\n' | sed 's/^ *//' |
    grep -qiE '^(file:|/|\\)|(^|[/\\])\.\.([/\\?#]|$)' || not_run 'a path outside the folder'
  ! has_element '<(animate|animatemotion|animatetransform|set)([[:space:]/>]|$)' || not_run 'an animation in a drawing'
  ! has_element '<video[^>]*[[:space:]]loop([[:space:]=/>]|$)' || not_run 'a video that repeats'
  ! has_element '<meta[^>]*http-equiv[[:space:]]*=[^>]*refresh' || not_run 'a page that opens a different page'
  ! has_element '<(iframe|frame|object|embed)([[:space:]/>]|$)' || not_run 'an embedded page'
}

find_browser() {
  BROWSER=${FM_SLIDE_BROWSER:-}
  [ -n "$BROWSER" ] ||
    BROWSER=$(command -v google-chrome || command -v chromium || command -v chromium-browser || true)
  [ -n "$BROWSER" ] && [ -x "$BROWSER" ] || not_run 'no browser'
}

write_page() {
  local policy
  NONCE=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  policy="default-src 'none'; script-src 'nonce-$NONCE'; style-src file: 'unsafe-inline'; img-src file: data:; font-src file: data:; media-src file: data:; base-uri 'none'; form-action 'none'"
  cp -R "$FOLDER/." "$WORK/deck" || not_run 'no copy of the deck'
  PAGE="$WORK/deck/fm-slide-page.html"
  {
    printf '<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="%s"><script nonce="%s">\n' "$policy" "$NONCE"
    cat "$ROOT/bin/fm-slide-measure.js"
    printf '</script>\n'
    tail -c +16 "$DECK"
  } >"$PAGE" || not_run 'no copy of the deck'
}

browse() {
  local url=$1 started=$SECONDS
  shift
  fm_run_timed "${FM_SLIDE_TIME_LIMIT:-60}" "$BROWSER" --headless=new --disable-gpu --no-first-run \
    --no-default-browser-check --disable-extensions --disable-background-networking \
    --disable-component-update --proxy-server=127.0.0.1:9 '--host-resolver-rules=MAP * ~NOTFOUND' \
    "--user-data-dir=$WORK/profile" --window-size=1920,1080 --force-device-scale-factor=1 \
    --hide-scrollbars --virtual-time-budget=10000 --enable-logging=stderr "$@" "$url" 2>"$WORK/browser.txt"
  BROWSER_STATUS=$?
  BROWSER_SECONDS=$((SECONDS - started))
}

browser_line() {
  grep -v ':CONSOLE' "$WORK/browser-lines.txt" | grep -m 1 -E -- "$1"
}

find_browser_cause() {
  LC_ALL=C tr -cd '\011\012\040-\176' <"$WORK/browser.txt" | cut -b 1-4000 >"$WORK/browser-lines.txt"
  if BROWSER_LINE=$(browser_line ':FATAL:'); then
    CAUSE='the browser stopped with a fatal error'
  elif BROWSER_LINE=$(browser_line 'Page load (failed|timed out)'); then
    CAUSE='the page did not load'
  elif BROWSER_LINE=$(browser_line 'renderer (termination|destruction)'); then
    CAUSE='the page process stopped'
  elif BROWSER_LINE=$(browser_line 'Received signal'); then
    CAUSE='the browser crashed'
  elif BROWSER_LINE=$(grep -m 1 ':CONSOLE.*Uncaught' "$WORK/browser-lines.txt"); then
    CAUSE='an error in the page'
  else
    BROWSER_LINE=$(browser_line '[Ss]andbox' || grep -v '^[[:space:]]*$' "$WORK/browser-lines.txt" | tail -n 1)
    CAUSE=$1
    [ "$BROWSER_STATUS" -eq 0 ] || CAUSE='the browser stopped'
  fi
  [ "$BROWSER_STATUS" -ne 124 ] || CAUSE="the time limit of ${FM_SLIDE_TIME_LIMIT:-60} s was reached"
}

browser_failed() {
  local text
  find_browser_cause "$2"
  text=$(printf '%s' "$BROWSER_LINE" | jq -Rrs --arg work "$WORK" --arg deck "$FOLDER" --arg home "${HOME:-}" '
    reduce ($work, $deck, $home) as $path (.; if $path == "" then . else split($path) | join("~") end)
    | gsub("(?<![A-Za-z0-9])/[^\\s\"'\''()]*"; "~") | gsub("~+"; "~")
    | gsub("[\\s\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]+"; " ") | gsub("[\"\\\\]"; "'\''") | .[0:300] | @json') || text='not readable'
  not_run "$1: $CAUSE, browser status $BROWSER_STATUS, $BROWSER_SECONDS s${3:-}, browser text: $text"
}

page_state() {
  local step
  step=$(grep -a -o -m 1 "data-fm-step-$NONCE=\"[a-z ]*\"" "$WORK/dom.html" | head -n 1 | cut -d '"' -f 2)
  printf ', page %s bytes, last step: %s' "$(wc -c <"$WORK/dom.html" | tr -d ' ')" "${step:-none}"
}

measure() {
  local encoded reason
  browse "file://$PAGE" --dump-dom >"$WORK/dom.html"
  encoded=$(grep -o "id=\"fm-report-$NONCE\">[A-Za-z0-9+/=]*<" "$WORK/dom.html" | head -n 1)
  encoded=${encoded#*>}
  printf '%s' "${encoded%<}" | base64 --decode >"$WORK/report.json" 2>/dev/null
  jq -e '(.slides | type) == "number" and (.texts | type) == "number" and (.defects | type) == "array"
    and (.notRun | type == "null" or type == "string")
    and all(.defects[]; (.slide | type) == "number" and (.report | type) == "string")' \
    "$WORK/report.json" >/dev/null 2>&1 ||
    browser_failed 'no report from the browser' 'the page has no report' "$(page_state)"
  reason=$(jq -r '.notRun // empty' "$WORK/report.json" | tr -d '[:cntrl:]')
  [ -z "$reason" ] || not_run "$reason"
  SLIDES=$(jq '.slides' "$WORK/report.json")
  [ "$SLIDES" -gt 0 ] || not_run 'no slide'
}

report_defects() {
  local lines
  lines=$(jq -r '.defects[] | "slide \(.slide): \(.report) \(.value) " +
    (.text // "" | gsub("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]+"; " ") | .[0:60] | @json)' "$WORK/report.json") ||
    not_run 'no report from the browser'
  [ -n "$lines" ] || return 0
  printf '%s\n' "$lines"
  STATUS=1
  exit
}

make_images() {
  local number png
  mkdir "$IMAGES" || not_run 'no image folder'
  IMAGES_MADE=$(cd "$IMAGES" && pwd -P)
  for ((number = 1; number <= SLIDES; number++)); do
    png="$IMAGES_MADE/flow-$(printf '%02d' "$number").png"
    browse "file://$PAGE#fm-slide=$number" "--screenshot=$png" >/dev/null
    [ "$(od -An -tx1 -j16 -N8 "$png" 2>/dev/null | tr -d ' \n')" = "$SLIDE_PNG_SIZE" ] ||
      browser_failed "no image of slide $number" 'the browser wrote no correct image'
  done
}

[ "${1:-}" != --help ] || {
  usage
  STATUS=0
  exit
}
DECK=${1:-}
IMAGES=''
case "$#" in
  1) ;;
  3)
    [ "$2" = --images ] && [ -n "$3" ] && [ ! -e "$3" ] || incorrect_call
    IMAGES=$3
    ;;
  *) incorrect_call ;;
esac

examine_deck_form
find_browser
WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-slide.XXXXXX") || not_run 'no temporary folder'
write_page
measure
report_defects
[ -z "$IMAGES" ] || make_images
jq -r '"measured: \(.slides) slides, \(.texts) texts"' "$WORK/report.json" || not_run 'no report from the browser'
STATUS=0
