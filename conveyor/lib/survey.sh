# SPDX-License-Identifier: Apache-2.0
# The test-speed survey (README.md, The test-speed survey): every speed figure was taken on a busy machine, and single
# runs swing 2-3x, so the project's slowest lists and its survey report go stale. With the pack's test.survey
# "monthly" (or true), on the first day of each month, or "weekly", on each Monday, in the hour the pack names as the
# machine's quietest (test.surveyHour, local time, default 3: 03:00 to 03:59), `serve` files one issue for the
# project, "Test-speed survey, <month> <year>" or "Test-speed survey, week <ISO week> <ISO year>", of the pack's second
# priority. Before its card's build session, the engine runs each test file alone and records clock and CPU seconds in
# .conveyor/test-times.json (surveytimes()); the session puts them in the report and rewrites the slowest lists and
# the survey report. A pack with test.survey unset or
# false files none. Filing in the hour does not make the card run in it: pick does (upnext(), lib/pick.sh), taking the
# issue only in test.surveyHour, of that day or a later one, and the card runs its measurements first, so they start in
# that hour.
# $SURVEY keeps {period: "<year>-<month>" or "<ISO year>-W<ISO week>" of the last issue filed, issue, at} (one kept
# before the weekly survey has month in place of period): one issue a period, whatever the loop's wakes or restarts in
# that hour. A filing GitHub did not take keeps nothing, and is tried again at the next look within the hour. A loop
# not running in that hour of the day files none that period. One look at a time (a lock).
SURVEY=${STATE%/*}/survey.json
# The start of every survey issue's title (snapshot/upnext/ reads the same start).
SURVEYTITLE='Test-speed survey, '
# The filing rules survey() and surveystate() share, as jq: surveynow is now in local time (CONVEYOR_NOW when set),
# broken down; surveyday($on), of a broken-down day, is the period a survey filed that day keeps ("<ISO year>-W<ISO
# week>" on a Monday, weekly; "<year>-<month>" on the 1st, monthly), and nothing on a day that files none.
SURVEYJQ='def surveynow: (($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | localtime;
  def surveyday($on): if $on == "weekly" then select(strftime("%u") == "1") | strftime("%G-W%V")
    else select(strftime("%d") == "01") | strftime("%Y-%m") end;'
# The pack's test.survey <value> as survey() reads it: off (unset or false), weekly or monthly (true too). Any other
# value fails, saying so.
surveyon() { # <value>
  case $1 in
    '' | false) echo off ;;
    true | monthly) echo monthly ;;
    weekly) echo weekly ;;
    *) echo "conveyor: the pack's test.survey is $1, not false, true, \"weekly\" or \"monthly\": no survey is filed" >&2; return 1 ;;
  esac
}
survey() ( # a subshell: the lock it takes ends with it, never held by the loop that calls it
  local on hour lock period h title n
  packget test.survey on test.surveyHour hour && on=$(surveyon "$on") || return 1
  [ "$on" != off ] || return 0
  # Now: "<hour> <period, - on a day that files none> <title: week <ISO week> <ISO year>, or <Month> <year>>".
  read -r h period title < <(jq -rn --arg on "$on" "$SURVEYJQ"'surveynow | [strftime("%H"), (surveyday($on) // "-"),
    (if $on == "weekly" then "week \(strftime("%V") | tonumber) \(strftime("%G"))" else strftime("%B %Y") end)] | join(" ")') || return 1
  [ "$((10#$h))" = "$hour" ] && [ "$period" != - ] || return 0
  { exec {lock}>>"$SURVEY.lock"; } 2>/dev/null && flock -n "$lock" || return 0
  # A survey.json from before the weekly survey keeps its period as month (a monthly one).
  [ "$(jq -r '.period // .month // ""' "$SURVEY" 2>/dev/null)" != "$period" ] || return 0
  title="$SURVEYTITLE$title"
  n=$(surveyfile "$title" "$(surveybody "$hour" "$on")") || return 1
  jq -cn --arg p "$period" --argjson n "$n" --arg at "$(clock)" '{period: $p, issue: $n, at: $at}' > "$SURVEY.new" && mv -f "$SURVEY.new" "$SURVEY" \
    || { rm -f "$SURVEY.new"; echo "conveyor: the test-speed survey's issue #$n was filed, but $SURVEY could not be written" >&2; return 1; }
  echo "conveyor: filed #$n, $title"
)
# The survey for the Board's Test settings (the snapshot's tests.settings.survey), as survey() reads it: {on: off,
# weekly or monthly; hour: test.surveyHour; last: {period, issue, at} of $SURVEY (an older file's month as its
# period), null with none; next: the local date (YYYY-MM-DD) survey() files the next one on, null when off}. The next
# is the first Monday (weekly) or 1st (monthly), today while the hour has not ended, whose period is not the last one
# filed. A test.survey or test.surveyHour survey() does not take fails, printing nothing.
surveystate() {
  local on hour
  packget test.survey on test.surveyHour hour && on=$(surveyon "$on" 2>/dev/null) || return 1
  [[ $hour =~ ^(1?[0-9]|2[0-3])$ ]] || return 1
  jq -cn --arg on "$on" --argjson hour "$hour" --slurpfile s <(jq -c 'objects' "$SURVEY" 2>/dev/null) "$SURVEYJQ"'
    ($s[0] | if . == null then null else {period: ((.period // .month | strings) // null), issue: ((.issue | numbers) // null), at: ((.at | strings) // null)} end) as $last
    | surveynow as $t | ($t | strftime("%H") | tonumber) as $h
    # Each day from today at noon UTC: its date, weekday and period are the calendar'"'"'s, with no clock change between.
    | {on: $on, hour: $hour, last: $last, next: (if $on == "off" then null else
        first(range(0; 40) as $i | ($t | strftime("%Y-%m-%dT12:00:00Z") | fromdate) + $i * 86400 | gmtime
          | select(surveyday($on) != $last.period)
          | select($i > 0 or $h <= $hour) | strftime("%Y-%m-%d")) end)}'
}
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
  n=$(surveyfile "${SURVEYTITLE}first" "$(surveybody "$hour" first)") || return 1
  echo "conveyor: filed #$n, ${SURVEYTITLE}first"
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

1. Conveyor runs each of the project's test files alone, one after another on one of the machine's test slots, before the card's build session starts and outside its time limit. It takes each file's clock seconds (from its start to its end) and CPU seconds (user plus system, of the run and every process it started) itself, not from the test runner, and writes them to .conveyor/test-times.json as {\"files\": {\"<file>\": {\"sec\": <clock seconds>, \"cpu\": <CPU seconds>}}}, every file this survey measured and no other. The build session does not run the test files again.
2. Rewrite the project's slowest lists (the files its runners start first) from these times.
3. Rewrite the project's survey report: a table of every test file, slowest first, with its clock seconds and CPU seconds.$step4

## Done when
- The survey report lists each test file's clock and CPU seconds, measured alone by this card$end.
- The slowest lists and .conveyor/test-times.json are rewritten from the same times."
}
# The survey's command of one test file (tests() with TEST_TIMED, lib/testrun.sh): <command> with the file's path
# added (filecmd() adds it after these words), run under tools/testtime.sh (CONVEYOR_TEST_TIME, testonce()), which adds
# the file's `TESTRUN sec` line, its clock and CPU seconds, to <times file>; the command's output stays the run's.
# What must stay true (#2810): a survey time is Conveyor's own measurement of the one file's run. Bug: the times were
# the runner's and its report's, so a report at a fixed path gave the last file's time alone, and a JUnit report no
# CPU seconds.
timewrap() { # <command> <times file>
  printf 'bash "$CONVEYOR_TEST_TIME" "$CONVEYOR_TEST_FILE" -- bash -c %q _ 3>&1 >> %q' "{ $1 \"\$@\"; } >&3 3>&-" "$2"
}
# The survey card's measurements, taken by the engine in cardbuild() (lib/card.sh) before the build session, not by
# the session: a large project's test files take longer in total than the session's time limit, buildTimeout (#2810).
# Only for a card whose issue's title starts with SURVEYTITLE. Each of the project's test files (testtracked() of
# <worktree>, lib/issues.sh, and each file that testpaths() takes in by a tests.patterns glob of a file's name, as
# test_*.py, not by a folder glob alone, as tests/: bug: a folder glob took in helpers such as tests/lib.sh, which the
# runner does not run as a test, and their times were kept) runs alone, one after another on one test slot, as mergecpu() (lib/testlist.sh) runs them
# (tests() alone, lib/testrun.sh), and the run's limit is testTimeout for each file. The times Conveyor measured
# (timewrap()), a failed file's too, go to <worktree>/.conveyor/test-times.json as {"files": {"<file>": {"sec", "cpu"}}}:
# the files of this run alone, any other key of the file kept. The run's own files are then taken away, so the card's
# Test step starts with none of them. Prints the session's brief: what was measured, and the files with no time.
# Prints nothing for any other card. Fails, printing why, when the project has no test file, the run gave a time for
# none of them, or the file cannot be written.
surveytimes() { # <issue json> <worktree>
  local w=$2 p=$2/.conveyor/test-times.json fs t n m no tl tp nx=''
  jq -e --arg s "$SURVEYTITLE" '.title | strings | startswith($s)' <<<"$1" > /dev/null 2>&1 || return 0
  ! packget tests.patterns tp 2>/dev/null || nx=$(jq -r "$GLOBRX"'map(select(endswith("/") | not)) | if . == [] then "" else globsrx end' <<<"$tp" 2>/dev/null) || nx=''
  fs=$({ testtracked "$w"; [ -z "$nx" ] || git -C "$w" -c core.quotePath=false ls-files | testpaths | grep -E -- "$nx"; } 2>/dev/null | sort -u | grep .) \
    || { echo "the test-speed survey found no test file in the project to measure"; return 1; }
  n=$(wc -l <<<"$fs")
  awk '{ print "fail\t" $0 }' <<<"$fs" > "$w.rerun" || { echo "the test-speed survey could not write its list of test files"; return 1; }
  # Its exit is not read: a failed file is timed too. The run's limit is testTimeout (mainlim(), lib/redfix.sh) for each
  # file, not for the whole run (#2810). CONVEYOR_TEST_ONESLOT: a runner of the command takes no slot past the run's own.
  # TEST_TIMED: each file is timed by Conveyor (timewrap()) into <worktree>.survey.testlog/times, the one source of
  # its times (timed() of <worktree>.survey reads that folder alone), never the runner's lines or its report.
  rm -rf "$w.survey.testlog" && mkdir -p "$w.survey.testlog" || { echo "the test-speed survey could not make its times folder"; return 1; }
  CONVEYOR_TEST_ONESLOT=1 scoped TEST_TIMEOUT "$((n * $(mainlim)))" scoped TEST_TIMED "$w.survey.testlog/times" tests "$w" test.fileCommand alone > /dev/null 2>&1
  # The list goes to jq as a file: as an argument, a big project's passes Linux's 128 KiB limit of one.
  t=$(timed "$w.survey" 2>/dev/null | jq -c --rawfile fs <(printf '%s\n' "$fs") \
    '($fs | split("\n") | map(select(. != "") | {(.): true}) | add) as $in | with_entries(select($in[.key] and (.value.sec | type) == "number" and (.value.cpu | type) == "number"))' 2>/dev/null) || t=''
  tl=$(tail -n 5 "$w.test" 2>/dev/null | tr -d '\000')
  rm -rf "$w.rerun" "$w.test" "$w.testlog" "$w.times" "$w.oldtimes" "$w.reported" "$w.passed" "$w.first" "$w.stop" "$w.limit" "$w.survey.testlog"
  [ -n "$t" ] && [ "$t" != '{}' ] || { echo "the test-speed survey's run of the project's $n test files gave a time for none of them: ${tl:0:300}"; return 1; }
  mkdir -p "$w/.conveyor" && jq --slurpfile o <(jq -c 'objects' "$p" 2>/dev/null) '($o[0] // {}) + {files: .}' <<<"$t" > "$p.new" && mv -f "$p.new" "$p" \
    || { rm -f "$p.new"; echo "the test-speed survey could not write its times to .conveyor/test-times.json"; return 1; }
  m=$(jq 'length' <<<"$t")
  no=$(jq -r --rawfile fs <(printf '%s\n' "$fs") '. as $t | [$fs | split("\n")[] | select(. != "" and $t[.] == null)]
    | if length > 20 then "\(.[:20] | join(", ")) and \(length - 20) more" else join(", ") end' <<<"$t")
  printf '%s\n' "# The survey's measurements" "Conveyor ran each of the project's $n test files alone, one after another on one test slot, before this session, and wrote the clock and CPU seconds it measured for $m of them to .conveyor/test-times.json. Step 1 of the issue is done: do not run the test files again. Write the slowest lists and the survey report from these times.${no:+ These files did not end (their time limit stopped them), so they have no time and the report lists them with none: $no.}"
}
