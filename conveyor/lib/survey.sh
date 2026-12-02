# SPDX-License-Identifier: Apache-2.0
# The test-speed survey (README.md, The test-speed survey): every speed figure was taken on a busy machine, and single
# runs swing 2-3x, so the project's slowest lists and its survey report go stale. With the pack's test.survey
# "monthly" (or true), on the first day of each month, or "weekly", on each Monday, in the hour the pack names as the
# machine's quietest (test.surveyHour, local time, default 3: 03:00 to 03:59), `serve` files one issue for the
# project, "Test-speed survey, <month> <year>" or "Test-speed survey, week <ISO week> <ISO year>", of the pack's second
# priority. Its card runs each test file alone, records clock and CPU seconds (in the report, and in
# .conveyor/test-times.json), and rewrites the slowest lists and the survey report. A pack with test.survey unset or
# false files none. Filing in the hour does not make the card run in it: pick does (upnext(), lib/pick.sh), taking the
# issue only in test.surveyHour, of that day or a later one, and the card runs its measurements first, so they start in
# that hour.
# $SURVEY keeps {period: "<year>-<month>" or "<ISO year>-W<ISO week>" of the last issue filed, issue, at} (one kept
# before the weekly survey has month in place of period): one issue a period, whatever the loop's turns or restarts in
# that hour. A filing GitHub did not take keeps nothing, and is tried again at the next look within the hour. A loop
# not running in that hour of the day files none that period. One look at a time (a lock).
SURVEY=${STATE%/*}/survey.json
survey() ( # a subshell: the lock it takes ends with it, never held by the loop that calls it
  local on hour lock period day h title n week wday wyear
  packget test.survey on test.surveyHour hour || return 1
  case $on in
    '' | false) return 0 ;;
    true | monthly) on=monthly ;;
    weekly) ;;
    *) echo "conveyor: the pack's test.survey is $on, not false, true, \"weekly\" or \"monthly\": no survey is filed" >&2; return 1 ;;
  esac
  # Now, in local time (CONVEYOR_NOW when set): "<year>-<month> <day> <hour> <ISO week> <ISO weekday, 1 Monday> <ISO
  # year> <Month year>".
  read -r period day h week wday wyear title < <(jq -rn '(($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | localtime
    | strftime("%Y-%m %d %H %V %u %G %B %Y")') || return 1
  [ "$((10#$h))" = "$hour" ] || return 0
  if [ "$on" = weekly ]; then
    [ "$wday" = 1 ] || return 0
    period="$wyear-W$week" title="week $((10#$week)) $wyear"
  else
    [ "$day" = 01 ] || return 0
  fi
  { exec {lock}>>"$SURVEY.lock"; } 2>/dev/null && flock -n "$lock" || return 0
  # A survey.json from before the weekly survey keeps its period as month (a monthly one).
  [ "$(jq -r '.period // .month // ""' "$SURVEY" 2>/dev/null)" != "$period" ] || return 0
  title="Test-speed survey, $title"
  n=$(surveyfile "$title" "$(surveybody "$hour" "$on")") || return 1
  jq -cn --arg p "$period" --argjson n "$n" --arg at "$(clock)" '{period: $p, issue: $n, at: $at}' > "$SURVEY.new" && mv -f "$SURVEY.new" "$SURVEY" \
    || { rm -f "$SURVEY.new"; echo "conveyor: the test-speed survey's issue #$n was filed, but $SURVEY could not be written" >&2; return 1; }
  echo "conveyor: filed #$n, $title"
)
# Files one survey issue, <title>, of the pack's type and second priority (names() sets both) and the area label of the
# file its body names (.conveyor/test-times.json, which its card writes; filearea(), lib/areas.sh), and prints its number.
surveyfile() { # <title> <body>
  local prio out n a
  prio=$(jq -r '.[[1, length - 1] | min]' <<<"$PRIOS"); a=$(filearea "" "$2") || a=''
  out=$(gh_write issue create --title "$1" --label "$TYPE" --label "$prio" ${a:+--label "$a"} --body "$2" 2>&1) \
    && n=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && n=${n##*/} && [ -n "$n" ] \
    || { echo "conveyor: the test-speed survey's issue could not be filed: ${out:0:300}" >&2; return 1; }
  echo "$n"
}
# The first test-speed survey, filed by setup when the owner answers yes (setup(), lib/setup.sh): one issue, titled as
# the weekly and monthly ones are so that pick takes it only in test.surveyHour too, whose card also names, for the
# Foreman to file as cards, each shared helper the measurements point to. It touches no survey.json: the weekly or
# monthly survey runs as test.survey sets it.
firstsurvey() {
  local hour n
  packget test.surveyHour hour || return 1
  n=$(surveyfile "Test-speed survey, first" "$(surveybody "$hour" first)") || return 1
  echo "conveyor: filed #$n, Test-speed survey, first"
}
# The survey issue's body: what its card does and what its report holds; with `weekly`, the weekly survey's; with
# `first`, the first survey's.
surveybody() { # <survey hour> [monthly|weekly|first]
  local when="Conveyor files this issue on the first day of each month, in the machine's quietest hour" step4='' end=''
  [ "${2:-}" != weekly ] || when="Conveyor files this issue on each Monday, in the machine's quietest hour"
  if [ "${2:-}" = first ]; then
    when="Conveyor's setup filed this issue, the project's first test-speed survey, as the owner asked. It runs in the machine's quietest hour"
    step4=$'\n'"4. Name in the report, for the Foreman to file as cards, each shared helper the measurements point to (a slow library call many files repeat, a costly fixture, a runner setting), with the files it would speed up."
    end=", with each shared helper the measurements point to named for the Foreman"
  fi
  printf '%s\n' "$when (the pack's test.surveyHour, $(printf '%02d' "$1"):00 local time). Conveyor picks its card only in that hour, so that the tests are measured while the machine is quiet. It changes no test.

1. First, before any other work, run each of the project's test files alone, one after another, each holding one of the machine's test slots, as the project's test runner takes them. Record for each file its clock seconds (from its start to its end) and its CPU seconds (user plus system, of the run and every process it started), and write them to .conveyor/test-times.json as {\"files\": {\"<file>\": {\"sec\": <clock seconds>, \"cpu\": <CPU seconds>}}}, every file this survey measured and no other.
2. Rewrite the project's slowest lists (the files its runners start first) from these times.
3. Rewrite the project's survey report: a table of every test file, slowest first, with its clock seconds and CPU seconds.$step4

## Done when
- The survey report lists each test file's clock and CPU seconds, measured alone by this card$end.
- The slowest lists and .conveyor/test-times.json are rewritten from the same times."
}
