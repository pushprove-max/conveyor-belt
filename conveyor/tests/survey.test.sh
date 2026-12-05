#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the test-speed survey's issue (lib/survey.sh), filed weekly or monthly in the pack's quiet hour.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# <command> [<argument>...] in one shell of the engine for main $R, made as conveyor.sh makes one for its commands
# (conveyor.sh sourced, with its state-dir command, then names()). An engine started for each look or pick took about
# 0.16 s to the look's 0.01 s, and the file's 19 took it to 5.4 s, over its 4 s budget (#417): a case here starts one
# for each main it looks from, and notes in a file what it checks between two looks. The command may call
# this file's functions and lib.sh's (tune), but not lib.sh's setup (the engine's setup replaces it).
# The runner sources every case file into one shell, so each name here at file level is this file's own (sv_): an
# `engine` here replaced followmain.test.sh's.
# The libraries are those of commands/<SVCMD>.sh, survey's by default; a dry pick (drypick()) loads pick's, as
# `conveyor.sh pick --dry` does: the pick refuses a command that did not load lib/lane.sh.
sv_engine() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
  && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/${SVCMD:-survey}.sh")" && names && "$@" ); }
sv_now() { jq -en --arg t "$1" '$t | fromdate'; } # <UTC time>: the engine's clock then (CONVEYOR_NOW)

# Every speed figure was taken on a busy machine and the slowest lists go stale as tests are added: a project that
# turns the survey on gets one survey card a week or a month, filed in the machine's quiet hour, and never a second
# in that week or month.
# Local time is UTC here, so the hours below are the pack's.
survey_start() { # [test.survey's JSON value, default "monthly"]
  export TZ=UTC; setup "[]"; tune ".test.survey = ${1:-\"monthly\"}" # the test pack turns it off
  filed() { jq -cs "map($1)" "$STUB/filed" 2>/dev/null || echo '[]'; }   # <jq filter> of each issue filed
  kept() { jq -c '[.period, .issue, .at]' "${1:-$ST}/survey.json" 2>&1; } # [state folder]: the survey it keeps, and when it filed it
}
# The survey's look (survey(), as `conveyor.sh survey` makes it) at each <UTC time>, one after another, in one engine
# shell; fails at the first look that fails.
sv() { sv_engine sv_looks "$@"; }
sv_looks() { local t n; for t; do n=$(sv_now "$t") && CONVEYOR_NOW=$n survey || return 1; done; }
t_survey() {
  survey_start
  # Another day of the month, or the 1st outside the quiet hour (default 03:00 to 03:59): none. Then the 1st, in the
  # hour: one issue, of the pack's second priority, whose card reports each file's clock and CPU seconds. One filed outside the hour on the 1st would be kept with its
  # time (kept, noted in $T/$CASE/dec before the later looks), and the one in the hour would not be filed.
  # Then not again that month: later in the hour, or on a later day. The next month's 1st: its own.
  # Before the later looks, the pack's true (read as "monthly"; a true read as off, or as another period, would file
  # none in January, or a second in December) and survey.json in its older shape, {month, issue, at}: its month is
  # the monthly period, or the 03:59 look would file December's again.
  months() {
    sv_looks 2026-11-30T03:10:00Z 2026-12-01T02:59:59Z 2026-12-01T04:00:00Z 2026-12-01T03:10:00Z && kept > "$T/$CASE/dec" \
      && tune '.test.survey = true' && jq -c '{month: .period, issue, at}' "$ST/survey.json" > "$T/$CASE/old.json" \
      && mv -f "$T/$CASE/old.json" "$ST/survey.json" \
      && sv_looks 2026-12-01T03:59:00Z 2026-12-15T03:10:00Z 2027-01-01T03:00:00Z
  }
  sv_engine months || fail "a look failed"
  [ "$(cat "$T/$CASE/dec")" = '["2026-12",100101,"2026-12-01T03:10:00Z"]' ] \
    || fail "the 1st's quiet hour, and not a look outside it, did not file the month's survey issue: $(cat "$T/$CASE/dec")"
  [ "$(filed '[.title, (.labels | map(.name))]')" = '[["Test-speed survey, December 2026",["bug","P1"]],["Test-speed survey, January 2027",["bug","P1"]]]' ] \
    && [ "$(kept)" = '["2027-01",100102,"2027-01-01T03:00:00Z"]' ] \
    || fail "a second survey issue was filed in one month (survey.json's older month key not read, or true not read as monthly), or the next month filed none, or not of the pack's second priority: $(filed '[.title, .labels]') $(kept)"
  jq -se '.[0].body | contains("each of the project'"'"'s test files alone") and contains("test slots") and contains("clock seconds")
      and contains("CPU seconds") and (contains("budget") | not)
      and contains("slowest lists") and contains("03:00 local time") and contains("writes them to .conveyor/test-times.json") and contains("outside its time limit")' "$STUB/filed" > /dev/null \
    || fail "the survey issue does not ask for each file's clock and CPU seconds, written to .conveyor/test-times.json, or it still names a CPU budget no file has: $(jq -sr '.[0].body' "$STUB/filed")"
}
# Filing in the quiet hour does not make the card run in it: a survey issue filed at 03:59 and picked at 04:00 would be
# measured on a busy machine. So pick takes it only in the pack's test.surveyHour, of any day; other issues any time.
t_surveypick() {
  local d=$T/$CASE/frozen want got
  export TZ=UTC; setup "$(jq -cs '.[0].title = "Test-speed survey, December 2026" | .' <(issue 7 2026-01-01 P1) <(issue 6 2026-02-01 P1))"
  tune 'del(.test.survey)'; mkdir -p "$d"; cp "$ST/control.json" "$d/"
  # <UTC time>...: `<time> <issue>`, a line each, of what `conveyor.sh pick --dry` takes then ('-' for none).
  picks() { local t n p; for t; do n=$(sv_now "$t") && p=$(CONVEYOR_NOW=$n drypick "$STUB/issues.json" "$d") || return 1; echo "$t ${p:--}"; done; }
  # Past its hour, #6; in it, #7, the oldest P1: on the 1st, and on a later day. Then with test.surveyHour 22: #6 at
  # 03:10, #7 at 22:00 (the engine reads the pack again at each look).
  both() { picks 2026-12-01T04:00:00Z 2026-12-01T03:10:00Z 2026-12-02T03:59:59Z && tune '.test.surveyHour = 22' && echo hour 22 \
    && picks 2026-12-01T03:10:00Z 2026-12-01T22:00:00Z; }
  want='2026-12-01T04:00:00Z 6
2026-12-01T03:10:00Z 7
2026-12-02T03:59:59Z 7
hour 22
2026-12-01T03:10:00Z 6
2026-12-01T22:00:00Z 7'
  got=$(SVCMD=pick sv_engine both)
  [ "$got" = "$want" ] || fail "the survey issue was picked outside the pack's test.surveyHour, or not in it: $got"
  # The weekly survey's issue is held to the same hour (hour 22 still in the pack).
  jq '(.[] | select(.number == 7) | .title) = "Test-speed survey, week 49 2026"' "$STUB/issues.json" > "$T/$CASE/weekly.json" \
    && mv -f "$T/$CASE/weekly.json" "$STUB/issues.json" || fail "the weekly survey issue could not be written"
  got=$(SVCMD=pick sv_engine picks 2026-11-30T03:10:00Z 2026-11-30T22:00:00Z)
  [ "$got" = $'2026-11-30T03:10:00Z 6\n2026-11-30T22:00:00Z 7' ] || fail "the weekly survey issue was picked outside the pack's test.surveyHour 22, or not in it: $got"
}
# test.survey "weekly": one issue on each Monday in the quiet hour, "Test-speed survey, week <ISO week> <ISO year>",
# and no second in that ISO week, the 1st included (a weekly pack files no monthly one). 2024-12-30, a Monday, is week
# 1 of 2025: a title of the calendar year would read 2024.
t_surveyweekly() {
  survey_start '"weekly"'
  sv 2024-12-30T03:10:00Z 2026-11-29T03:10:00Z 2026-11-30T02:59:59Z 2026-11-30T03:10:00Z 2026-11-30T03:50:00Z 2026-12-01T03:10:00Z \
    2026-12-07T03:10:00Z || fail "a look failed"
  [ "$(filed .title)" = '["Test-speed survey, week 1 2025","Test-speed survey, week 49 2026","Test-speed survey, week 50 2026"]' ] \
    && [ "$(kept)" = '["2026-W50",100103,"2026-12-07T03:10:00Z"]' ] \
    || fail "test.survey weekly did not file one issue each Monday in the quiet hour, titled by ISO week and year, or filed a second in a week: $(filed .title) $(kept)"
  jq -se 'all(.[]; .body | contains("Monday") and (contains("first day of each month") | not))' "$STUB/filed" > /dev/null \
    || fail "the weekly survey issue does not say it is filed each Monday: $(jq -sr '.[0].body' "$STUB/filed")"
}
# One for each project: each keeps its own in its state folder, so a second project on the machine files its own.
t_surveyprojects() {
  survey_start; local two=$T/$CASE/two
  cp -a "$R" "$two" || fail "the second project could not be made"
  # The second's look is the command itself (`conveyor.sh survey`), which no other case runs.
  sv 2026-12-01T03:10:00Z 2026-12-01T03:20:00Z && CONVEYOR_NOW=$(sv_now 2026-12-01T03:30:00Z) R=$two loop survey || fail "a look failed"
  [ "$(filed .title)" = '["Test-speed survey, December 2026","Test-speed survey, December 2026"]' ] \
    || fail "two projects did not file one survey issue each: $(filed .title)"
  [ "$(kept),$(kept "$two/conveyor/state")" = '["2026-12",100101,"2026-12-01T03:10:00Z"],["2026-12",100102,"2026-12-01T03:30:00Z"]' ] \
    || fail "each project does not keep its own survey: $(kept) $(kept "$two/conveyor/state")"
}
# The pack's settings: test.survey false or unset files none (off is the default); test.surveyHour moves the hour; a
# test.fileBudget left in the pack is ignored: no file has a CPU budget, so the issue names none (#349). First, with the survey on, the running loop files it.
# Bug: `serve` does not look for the survey by itself (run.sh's once-a-minute call dropped), so no survey is ever
# filed: the other looks call `loop survey` straight. Here only the running loop can file it. (Here, not in a case of
# its own: a fifth case waited for a test slot and made the file slower.)
t_surveyoff() {
  survey_start
  tune '.tunables.idle = 1 | .tunables.poll = 1'
  CONVEYOR_NOW=$(jq -n '"2026-12-01T03:10:00Z" | fromdate') loop serve > "$STUB/serve.out" 2>&1 & pid=$!
  trap 'kill $pid 2>/dev/null' EXIT
  # survey.json, the look's last write: survey() is a subshell that outlives the loop's kill, so waiting only for the
  # filed issue let it write survey.json (03:10) after the rm below, and the 03:10 look later in this case filed none.
  wait_until '[ -s "$ST/survey.json" ]' 'cat "$STUB/serve.out"' || fail "serve did not file the survey issue in the 1st's quiet hour"
  [ "$(filed .title)" = '["Test-speed survey, December 2026"]' ] || fail "serve did not file one survey issue: $(filed .title)"
  kill $pid; wait $pid 2>/dev/null; trap - EXIT; rm -f "$STUB/filed" "$ST/survey.json"
  # Off (false, then unset: the default, so a project files none until it turns the survey on), then on with hour 22,
  # in one engine shell (it reads the pack again at each look). An issue filed at any 03:10 would be the one kept, with
  # that time, and none would be filed at 22:30.
  offthen22() {
    tune '.test.survey = false' && sv_looks 2026-12-01T03:10:00Z && tune 'del(.test.survey)' && sv_looks 2026-12-01T03:10:00Z \
      && tune '.test.survey = "monthly" | .test.surveyHour = 22 | .test.fileBudget = 7' && sv_looks 2026-12-01T03:10:00Z 2026-12-01T22:30:00Z
  }
  sv_engine offthen22 || fail "a look failed with the survey off or unset, or with test.surveyHour 22"
  [ "$(filed .title)" = '["Test-speed survey, December 2026"]' ] && [ "$(kept)" = '["2026-12",100101,"2026-12-01T22:30:00Z"]' ] \
    && jq -e '.body | (contains("budget") | not) and contains("22:00 local time")' "$STUB/filed" > /dev/null \
    || fail "test.survey false or unset filed a survey issue, or test.surveyHour 22 filed at 03:10 or not at 22:30, or the issue names the pack's ignored test.fileBudget: $(kept) $(filed '[.title, .body]')"
}
# The Board's Test settings shows the survey's setting, its last filing and the date of the next (surveystate(), the
# snapshot's tests.settings.survey): a wrong next date tells the owner a survey comes that survey() will not file.
# Unset is off with no date; weekly is due on the Monday, today while its hour has not ended, else next Monday, and
# not in a week already filed; monthly reads an older survey.json's month and is due on the next month's 1st; a
# survey.json that is not JSON is no last filing.
t_surveystate() {
  survey_start
  states() {
    local t
    tune 'del(.test.survey)' && CONVEYOR_NOW=$(sv_now 2026-12-01T03:10:00Z) surveystate && tune '.test.survey = "weekly"' || return 1
    for t in 2026-11-30T03:59:00Z 2026-11-30T04:00:00Z; do CONVEYOR_NOW=$(sv_now "$t") surveystate || return 1; done
    echo '{"period": "2026-W49", "issue": 7, "at": "2026-11-30T03:10:00Z"}' > "$ST/survey.json" && CONVEYOR_NOW=$(sv_now 2026-11-30T02:00:00Z) surveystate \
      && tune '.test.survey = true' && echo '{"month": "2026-12", "issue": 8, "at": "2026-12-01T03:10:00Z"}' > "$ST/survey.json" \
      && CONVEYOR_NOW=$(sv_now 2026-12-01T02:00:00Z) surveystate && echo 'not json' > "$ST/survey.json" && CONVEYOR_NOW=$(sv_now 2026-12-01T02:00:00Z) surveystate
  }
  local got; got=$(sv_engine states) || fail "surveystate failed: $got"
  [ "$got" = '{"on":"off","hour":3,"last":null,"next":null}
{"on":"weekly","hour":3,"last":null,"next":"2026-11-30"}
{"on":"weekly","hour":3,"last":null,"next":"2026-12-07"}
{"on":"weekly","hour":3,"last":{"period":"2026-W49","issue":7,"at":"2026-11-30T03:10:00Z"},"next":"2026-12-07"}
{"on":"monthly","hour":3,"last":{"period":"2026-12","issue":8,"at":"2026-12-01T03:10:00Z"},"next":"2027-01-01"}
{"on":"monthly","hour":3,"last":null,"next":"2026-12-01"}' ] || fail "the survey's state for the Board is wrong (unset; weekly at 03:59 and 04:00 of a Monday; that week filed; monthly with an older month; survey.json not JSON): $got"
}
