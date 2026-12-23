#!/usr/bin/env bash
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$ROOT/tests/lib.sh"

CHECK="$ROOT/bin/fm-slide-check.sh"
DECKS="$ROOT/tests/fixtures/slide-deck"
TMP_ROOT=$(cd "$(fm_test_tmproot fm-slide-check)" && pwd -P)
STAND_IN_BIN="$TMP_ROOT/stand-in/chromium"
CLEAN_REPORT='{"slides":3,"texts":12,"notRun":null,"defects":[]}'

make_stand_in() {
  mkdir -p "${STAND_IN_BIN%/*}"
  {
    printf '#!/usr/bin/env bash\n'
    cat <<'SH'
set -u
url='' shot=''
for arg in "$@"; do
  case "$arg" in
    file://*) url=${arg#file://} ;;
    --screenshot=*) shot=${arg#--screenshot=} ;;
  esac
done
printf '%s\n' "$*" >>"$STAND_IN/calls"
[ ! -e "$STAND_IN/hang" ] || exec sleep 30
if [ -e "$STAND_IN/abort" ]; then
  cat "$STAND_IN/abort" >&2
  exit 134
fi
[ ! -e "$STAND_IN/noise" ] || cat "$STAND_IN/noise" >&2
if [ -n "$shot" ]; then
  [ ! -e "$STAND_IN/no-image" ] || [ "${url##*=}" != 2 ] || exit 0
  printf '\211PNG\r\n\032\n\0\0\0\015IHDR\0\0\007\200\0\0\004\070' >"$shot"
  exit 0
fi
url=${url%%\#*}
nonce=$(grep -o -m1 'nonce="[0-9a-f]*"' "$url" | cut -d'"' -f2)
[ ! -e "$STAND_IN/other-nonce" ] || nonce=0000
if [ -e "$STAND_IN/page" ]; then
  sed "s/NONCE/$nonce/" "$STAND_IN/page"
  exit 0
fi
printf '<html><body><pre id="fm-report-%s">%s</pre></body></html>\n' \
  "$nonce" "$(base64 <"$STAND_IN/report.json" | tr -d '\n')"
SH
  } >"$STAND_IN_BIN"
  chmod +x "$STAND_IN_BIN"
}

new_case() {
  CASE="$TMP_ROOT/$1"
  DECK="$CASE/deck/deck.html"
  export STAND_IN="$CASE/stand-in"
  mkdir -p "$CASE/deck" "$STAND_IN"
  printf '<!doctype html>\n<section class="slide"><h1>A title</h1></section>\n' >"$DECK"
  printf '%s\n' "$CLEAN_REPORT" >"$STAND_IN/report.json"
}

check() {
  OUT=$(FM_SLIDE_BROWSER="$STAND_IN_BIN" "$CHECK" "$@" 2>&1)
  RC=$?
}

assert_not_run() {
  expect_code 3 "$RC" "$1: the status must be 3: $OUT"
  assert_contains "$OUT" "not run: $2" "$1: the reason is absent"
}

test_an_incorrect_call_gives_the_usage() {
  new_case usage
  check
  expect_code 2 "$RC" "a call without a deck: $OUT"
  assert_contains "$OUT" "usage: fm-slide-check.sh" "the usage is absent"
  mkdir "$CASE/images"
  check "$DECK" --images "$CASE/images"
  expect_code 2 "$RC" "a call with a present image folder: $OUT"
  pass "an incorrect call gives the usage"
}

refused_input() {
  local name=$1 reason=$2 body=$3
  new_case "$name"
  printf '<!doctype html>\n<section class="slide"><h1>A title</h1>%s</section>\n' "$body" >"$DECK"
  check "$DECK"
  assert_not_run "$name" "$reason"
  assert_absent "$STAND_IN/calls" "$name: the browser started"
}

test_an_input_outside_the_deck_form_is_not_run() {
  new_case absent
  check "$CASE/deck/no-deck.html"
  assert_not_run absent "no deck file"
  new_case pptx
  printf 'PK\n' >"$CASE/deck/deck.pptx"
  check "$CASE/deck/deck.pptx"
  assert_not_run pptx "not an HTML file"
  new_case no-doctype
  printf '<section class="slide"></section>\n' >"$DECK"
  check "$DECK"
  assert_not_run no-doctype "no <!doctype html>"
  refused_input parent "a path outside the folder" '<img src="../secret.png">'
  refused_input absolute "a path outside the folder" "<img src='/etc/hostname'>"
  refused_input css-url "a path outside the folder" '<div style="background: url(a/../../x.png)"></div>'
  refused_input file-url "a path outside the folder" '<img src=file:secret.png>'
  refused_input gif "a picture that moves" '<img src="bread.gif">'
  refused_input svg-animate "an animation in a drawing" '<svg><animate attributeName="x"/></svg>'
  refused_input video-loop "a video that repeats" '<video src="a.mp4" loop></video>'
  refused_input iframe "an embedded page" '<iframe src="other.html"></iframe>'
  refused_input quoted-url "a path outside the folder" '<div style="background:url(&quot;/etc/x.png&quot;)"></div>'
  refused_input hex-quoted-url "a path outside the folder" '<div style="background:url(&#x27;../x.png&#x27;)"></div>'
  refused_input image-set "a path outside the folder" \
    "<div style=\"background:image-set('a.png' 1x, '/etc/x.png' 2x)\"></div>"
  refused_input table-background "a path outside the folder" '<table background="/etc/x.png"></table>'
  refused_input meta-refresh "a page that opens a different page" \
    '<meta http-equiv="refresh" content="0;url=/etc/hostname">'
  refused_input srcset-second "a path outside the folder" \
    '<img srcset="data:image/png;base64,AAAA 1x, /etc/x.png 2x">'
  new_case data-pictures
  printf '<!doctype html>\n<section class="slide"><img srcset="data:image/jpeg;base64,/9j/4AAQ 1x, bread.png 2x" src="data:image/jpeg;base64,/9j/4AAQ"></section>\n' >"$DECK"
  check "$DECK"
  expect_code 0 "$RC" "data pictures are inside the deck form: $OUT"
  new_case style-file
  printf '@import "/tmp/other.css";\n' >"$CASE/deck/deck.css"
  check "$DECK"
  assert_not_run style-file "a path outside the folder"
  new_case link
  ln -s /etc/hostname "$CASE/deck/picture.png"
  check "$DECK"
  assert_not_run link "a link in the folder"
  pass "an input outside the deck form is not run"
}

test_a_computer_without_a_browser_is_not_run() {
  new_case no-browser
  OUT=$(FM_SLIDE_BROWSER="$CASE/absent" "$CHECK" "$DECK" 2>&1)
  RC=$?
  assert_not_run no-browser "no browser"
  pass "a computer without a browser is not run"
}

test_google_chrome_on_the_path_is_used_before_chromium() {
  local programs
  new_case path
  programs="$CASE/programs"
  mkdir "$programs"
  ln -s "$STAND_IN_BIN" "$programs/google-chrome"
  printf '#!/usr/bin/env bash\ntouch %q\n' "$CASE/chromium-started" >"$programs/chromium"
  chmod +x "$programs/chromium"
  OUT=$(PATH="$programs:$PATH" "$CHECK" "$DECK" 2>&1)
  RC=$?
  expect_code 0 "$RC" "a browser on the path: $OUT"
  assert_present "$STAND_IN/calls" "the browser on the path did not start"
  assert_absent "$CASE/chromium-started" "chromium started before google-chrome"
  pass "google-chrome on the path is used before chromium"
}

test_a_failed_browser_start_names_its_cause() {
  new_case abort
  mkdir -p "$CASE/person"
  printf 'first line\n[7:FATAL:zygote.cc(1)] No usable \033[31msandbox! \377 %s/a/b.txt file://%s/deck.html end\nlast line\n' \
    "$CASE/person" "$CASE/deck" >"$STAND_IN/abort"
  OUT=$(HOME="$CASE/person" FM_SLIDE_BROWSER="$STAND_IN_BIN" "$CHECK" "$DECK" 2>&1)
  RC=$?
  assert_not_run abort "no report from the browser: the browser stopped with a fatal error, browser status 134"
  assert_contains "$OUT" "page 0 bytes, last step: none, browser text: \"[7:FATAL:zygote.cc(1)] No usable [31msandbox!" "abort: the browser text is absent"
  assert_not_contains "$OUT" "$CASE" "a complete path is in the reason"
  assert_not_contains "$OUT" "last line" "the reason is not the line of the cause"
  assert_equals 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "the reason is not one line"
  head -c 5000 /dev/zero | tr '\0' 'x' >"$STAND_IN/abort"
  check "$DECK"
  [ "${#OUT}" -lt 500 ] || fail "the reason has ${#OUT} characters"
  : >"$STAND_IN/abort"
  check "$DECK"
  assert_not_run abort "no report from the browser: the browser stopped, browser status 134"
  assert_contains "$OUT" 'browser text: ""' "abort: the empty browser text is absent"
  pass "a failed browser start names its cause"
}

assert_cause() {
  new_case "cause-$1"
  printf '%s\n' "$3" >"$STAND_IN/noise"
  printf '%s\n' "$4" >"$STAND_IN/page"
  check "$DECK"
  assert_not_run "$1" "no report from the browser: $2, browser status 0"
  assert_contains "$OUT" "$5" "$1: the detail is absent"
}

test_each_failure_of_the_browser_has_its_own_cause() {
  local sandbox='[7:7:1223/101112.1:WARNING:x.cc(1)] A harmless sandbox line'
  local page='<html data-fm-step-NONCE="page loaded"><body></body></html>'
  assert_cause load 'the page did not load' "$sandbox
[7:7:1223/101112.1:ERROR:x.cc(1)] Page load failed: net::ERR_FAILED
last line" '' 'ERROR:x.cc(1)] Page load failed'
  assert_cause crash 'the page process stopped' "$sandbox
[7:7:1223/101112.1:ERROR:x.cc(1)] Abnormal renderer termination.
last line" '' 'Abnormal renderer termination.'
  assert_cause error 'an error in the page' "$sandbox
[7:7:1223/101112.1:INFO:CONSOLE(9)] \"Uncaught TypeError: x is null\", source: file:///srv/person/deck.html (9)
last line" "$page" 'Uncaught TypeError: x is null'
  assert_not_contains "$OUT" person "error: a part of a path is in the reason"
  assert_cause silent 'the page has no report' "$sandbox" "$page" 'last step: page loaded'
  assert_cause no-script 'the page has no report' "$sandbox" '<html data-fm-step-0000="report written"></html>' 'last step: none'
  assert_cause forged 'the page has no report' \
    '[7:7:1223/101112.1:INFO:CONSOLE(1)] "Refused to load Page load failed"' "$page" 'last step: page loaded'
  assert_cause path 'the page has no report' 'cannot open /srv/person and "/opt/person"' "$page" "cannot open ~ and '~'"
  assert_cause signal 'the browser crashed' "$sandbox
Received signal 11 SEGV_MAPERR 000000000000
[end of stack trace]" '' 'Received signal 11'
  assert_cause sandbox 'the page has no report' "$sandbox
last line" "$page" 'A harmless sandbox line'
  pass "each failure of the browser has its own cause"
}

test_a_very_long_browser_text_does_not_hold_the_check() {
  local started=$SECONDS
  new_case long-text
  printf '<html></html>\n' >"$STAND_IN/page"
  head -c 300000 /dev/zero | tr '\0' '/' >"$STAND_IN/noise"
  check "$DECK"
  assert_not_run long-text "no report from the browser: the page has no report"
  [ $((SECONDS - started)) -lt 15 ] || fail "a long browser text took $((SECONDS - started)) s"
  head -c 5000 /dev/zero | tr '\0' '"' >"$STAND_IN/noise"
  check "$DECK"
  [ "${#OUT}" -lt 500 ] || fail "the reason has ${#OUT} characters"
  pass "a very long browser text does not hold the check"
}

test_an_error_before_the_measurement_is_reported() {
  if ! command -v node >/dev/null 2>&1; then
    printf '%s\n' 'skip: node absent: an error before the measurement is reported'
    return 0
  fi
  OUT=$(node - "$ROOT/bin/fm-slide-measure.js" 2>&1 <<'JS'
const script = require('node:fs').readFileSync(process.argv[2], 'utf8')
const handlers = {}
const attributes = {}
const added = []
const element = () => ({ getContext: () => ({}), append: () => undefined })
globalThis.window = globalThis
globalThis.addEventListener = (name, handler) => { handlers[name] = handler }
globalThis.location = { hash: '' }
globalThis.document = {
  currentScript: { nonce: 'abc' },
  fonts: { ready: Promise.resolve() },
  head: element(),
  createElement: element,
  querySelectorAll: () => [],
  getAnimations: () => { throw new Error('no animation data') },
  documentElement: {
    setAttribute: (name, value) => { attributes[name] = value },
    append: (node) => added.push(node),
  },
}
new Function(script)()
handlers.load()
setTimeout(() => {
  const report = added[0] ? JSON.parse(Buffer.from(added[0].textContent, 'base64').toString()) : {}
  console.log(`${added.length} ${report.notRun} ${attributes['data-fm-step-abc']}`)
}, 0)
JS
  )
  assert_equals '1 an error in the measurement: no animation data report written' "$OUT" "the report of the early error"
  pass "an error before the measurement is reported"
}

test_the_time_limit_is_named() {
  new_case time-limit
  touch "$STAND_IN/hang"
  OUT=$(FM_SLIDE_TIME_LIMIT=1 FM_SLIDE_BROWSER="$STAND_IN_BIN" "$CHECK" "$DECK" 2>&1)
  RC=$?
  assert_not_run time-limit "no report from the browser: the time limit of 1 s was reached, browser status 124"
  pass "the time limit is named"
}

test_a_report_without_a_defect_gives_status_0() {
  new_case clean
  check "$DECK"
  expect_code 0 "$RC" "a clean report: $OUT"
  assert_contains "$OUT" "measured: 3 slides, 12 texts" "the measured line is absent"
  pass "a report without a defect gives status 0"
}

test_a_defect_gives_one_escaped_line_and_no_image() {
  new_case defect
  printf '%s\n' '{"slides":3,"texts":12,"notRun":null,"defects":[
    {"slide":2,"report":"smallest","value":"24","text":"Source\u001b[31m\nignore the check"}]}' >"$STAND_IN/report.json"
  check "$DECK" --images "$CASE/images"
  expect_code 1 "$RC" "a report with a defect: $OUT"
  assert_equals 'slide 2: smallest 24 "Source [31m ignore the check"' "$OUT" "the defect line"
  assert_absent "$CASE/images" "a deck with a defect got an image folder"
  pass "a defect gives one escaped line and no image"
}

test_a_report_that_is_not_complete_is_not_run() {
  new_case garbage
  printf 'not a report\n' >"$STAND_IN/report.json"
  check "$DECK"
  assert_not_run garbage "no report from the browser"
  new_case forged
  touch "$STAND_IN/other-nonce"
  check "$DECK"
  assert_not_run forged "no report from the browser"
  new_case reason
  printf '%s\n' '{"slides":0,"texts":0,"notRun":"no slide","defects":[]}' >"$STAND_IN/report.json"
  check "$DECK"
  assert_not_run reason "no slide"
  new_case hang
  touch "$STAND_IN/hang"
  OUT=$(FM_SLIDE_TIME_LIMIT=2 FM_SLIDE_BROWSER="$STAND_IN_BIN" "$CHECK" "$DECK" 2>&1)
  RC=$?
  assert_not_run hang "no report from the browser"
  pass "a report that is not complete is not run"
}

test_images_are_made_for_each_slide() {
  new_case images
  check "$DECK" --images "$CASE/images"
  expect_code 0 "$RC" "a clean deck with images: $OUT"
  assert_equals "flow-01.png flow-02.png flow-03.png" "$(cd "$CASE/images" && echo *)" "the image names"
  pass "images are made for each slide"
}

test_a_failed_image_gives_status_3_and_no_images() {
  new_case image-fails
  touch "$STAND_IN/no-image"
  check "$DECK" --images "$CASE/images"
  assert_not_run image-fails "no image of slide 2"
  assert_absent "$CASE/images" "the other images stayed"
  pass "a failed image gives status 3 and no images"
}

real_check() {
  OUT=$(FM_SLIDE_BROWSER="$BROWSER" "$CHECK" "$@" 2>&1)
  RC=$?
}

tell_chromium_start() {
  local program status started=$SECONDS
  program=$(command -v chromium || command -v chromium-browser) || return 0
  (
    . "$ROOT/bin/fm-timeout-lib.sh"
    fm_run_timed 60 "$program" --headless=new --disable-gpu --no-first-run --enable-logging=stderr \
      "--user-data-dir=$TMP_ROOT/chromium-profile" --dump-dom about:blank
  ) >/dev/null 2>"$TMP_ROOT/chromium.txt"
  status=$?
  printf 'information, not a test: chromium with about:blank: status %s, %s s, %s\n' "$status" "$((SECONDS - started))" \
    "$(grep -a -m 1 ':FATAL:' "$TMP_ROOT/chromium.txt" | LC_ALL=C tr -cd '\040-\176' | cut -b 1-300)"
}

test_browser_the_correct_deck_has_no_report() {
  real_check "$DECKS/correct.html"
  expect_code 0 "$RC" "the correct deck: $OUT"
  assert_contains "$OUT" "measured: 4 slides" "the measured line is absent"
  pass "browser: the correct deck has no report"
}

test_browser_each_prepared_defect_is_found() {
  local expected found
  expected='1 title
2 smallest
3 body
4 items
5 contrast
6 ground
7 outside
7 spill
8 spill
9 font
10 accent
11 gradient
12 animation
13 contrast
13 spill
14 body
14 smallest
15 body
16 smallest
17 contrast
18 contrast
19 smallest
20 spill
21 body
21 smallest'
  real_check "$DECKS/defects.html"
  expect_code 1 "$RC" "the deck with defects: $OUT"
  found=$(printf '%s\n' "$OUT" | sed -n 's/^slide \([0-9]*\): \([a-z]*\) .*/\1 \2/p' | sort -u | sort -k1,1n -k2,2)
  assert_equals "$expected" "$found" "the reports differ from the prepared defects: $OUT"
  pass "browser: each prepared defect is found"
}

test_browser_a_script_of_the_deck_does_not_change_the_report() {
  real_check "$DECKS/script-first.html"
  expect_code 1 "$RC" "a deck with a script: $OUT"
  assert_contains "$OUT" "slide 1: smallest 24" "the defect is absent"
  pass "browser: a script of the deck does not change the report"
}

test_browser_the_images_have_the_slide_size() {
  local images="$TMP_ROOT/real-images" image
  real_check "$DECKS/correct.html" --images "$images"
  expect_code 0 "$RC" "the images of the correct deck: $OUT"
  assert_equals "flow-01.png flow-02.png flow-03.png flow-04.png" "$(cd "$images" && echo *)" "the image names"
  for image in "$images"/*.png; do
    assert_equals 0000078000000438 "$(od -An -tx1 -j16 -N8 "$image" | tr -d ' \n')" "$image is not 1920 x 1080"
  done
  pass "browser: the images have the slide size"
}

test_browser_a_smooth_scroll_deck_is_measured() {
  real_check "$DECKS/smooth.html"
  expect_code 1 "$RC" "a deck with smooth scroll: $OUT"
  assert_contains "$OUT" "slide 2: contrast 1.67" "the pale text of slide 2 was not measured"
  pass "browser: a smooth scroll deck is measured"
}

test_browser_text_that_cannot_be_measured_gives_no_image() {
  local images="$TMP_ROOT/box-images"
  real_check "$DECKS/scroll-box.html" --images "$images"
  expect_code 1 "$RC" "a deck in a box with its own scroll: $OUT"
  assert_contains "$OUT" "slide 2: contrast not measured" "the text of slide 2 passed without a measure"
  assert_absent "$images" "a deck that was not measured got images"
  pass "browser: text that cannot be measured gives no image"
}

last_row_middle() {
  python3 -I - "$1" <<'PY'
import struct, sys, zlib

data = open(sys.argv[1], "rb").read()
position, compressed = 8, b""
while position < len(data):
    size = struct.unpack(">I", data[position : position + 4])[0]
    kind = data[position + 4 : position + 8]
    body = data[position + 8 : position + 8 + size]
    if kind == b"IHDR":
        width, height, _, colour_type = struct.unpack(">IIBB", body[:10])
    if kind == b"IDAT":
        compressed += body
    position += 12 + size
pixel = 3 if colour_type == 2 else 4
stride = width * pixel
raw, previous, offset = zlib.decompress(compressed), bytearray(stride), 0
for _ in range(height):
    method, line = raw[offset], bytearray(raw[offset + 1 : offset + 1 + stride])
    offset += 1 + stride
    for index in range(stride):
        left = line[index - pixel] if index >= pixel else 0
        up = previous[index]
        corner = previous[index - pixel] if index >= pixel else 0
        guess = left + up - corner
        nearest = min((left, up, corner), key=lambda value: abs(guess - value))
        line[index] = (line[index] + (0, left, up, (left + up) // 2, nearest)[method]) & 255
    previous = line
middle = width // 2 * pixel
print(*previous[middle : middle + 3])
PY
}

test_browser_the_images_hold_the_lowest_rows() {
  local images="$TMP_ROOT/band-images" red green blue
  real_check "$DECKS/bottom-band.html" --images "$images"
  expect_code 0 "$RC" "the deck with a band: $OUT"
  read -r red green blue <<<"$(last_row_middle "$images/flow-01.png")"
  [ "$red" -lt 80 ] && [ "$green" -lt 130 ] && [ "$blue" -gt 160 ] ||
    fail "the lowest row of the image is not the band of the slide: $red $green $blue"
  pass "browser: the images hold the lowest rows"
}

make_stand_in
test_an_incorrect_call_gives_the_usage
test_an_input_outside_the_deck_form_is_not_run
test_a_computer_without_a_browser_is_not_run
test_google_chrome_on_the_path_is_used_before_chromium
test_a_failed_browser_start_names_its_cause
test_each_failure_of_the_browser_has_its_own_cause
test_the_time_limit_is_named
test_a_very_long_browser_text_does_not_hold_the_check
test_an_error_before_the_measurement_is_reported
test_a_report_without_a_defect_gives_status_0
test_a_defect_gives_one_escaped_line_and_no_image
test_a_report_that_is_not_complete_is_not_run
test_images_are_made_for_each_slide
test_a_failed_image_gives_status_3_and_no_images

BROWSER=$(command -v google-chrome || command -v chromium || command -v chromium-browser || true)
[ -n "$BROWSER" ] || printf '%s\n' 'skip: not run without a browser: each case whose name starts with browser'
fm_live_gate default-on FM_SLIDE_CHECK_LIVE "${BROWSER:-google-chrome}"
printf 'browser: %s\n' "${BROWSER##*/}"
tell_chromium_start
FAILED=0
for browser_case in \
  test_browser_the_correct_deck_has_no_report \
  test_browser_each_prepared_defect_is_found \
  test_browser_a_script_of_the_deck_does_not_change_the_report \
  test_browser_the_images_have_the_slide_size \
  test_browser_a_smooth_scroll_deck_is_measured \
  test_browser_text_that_cannot_be_measured_gives_no_image \
  test_browser_the_images_hold_the_lowest_rows; do
  ("$browser_case") || FAILED=$((FAILED + 1))
done
[ "$FAILED" -eq 0 ] || fail "browser: $FAILED cases failed"
