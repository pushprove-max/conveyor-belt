#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: release-prep runs each case its red suite failed alone and judges it as the full test does (issue
# 789, fulljudge()): one that passes every run alone is flaky and blocks nothing; one that fails alone blocks the
# release. Their fixture is alsetup, below, on releaseboard.test.sh's runsetup (release.test.sh's cutsetup).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suitehost.sh"

# alsetup <cases>: runsetup with a suite of the cases named, each failing in the whole run: flips (flaky) passes in a run
# alone, breaks fails there too, and recs passes there only when the Git directory of the checkout it runs in holds no
# pass-recs, which it writes there as it passes (a host runner that skips, with no `ok`, a case it holds a pass of,
# its Git directory noted a line a run in $STUB/gitdir). A run again (CONVEYOR_TEST_RERUN set) runs only the cases its list names to fail,
# notes each in $STUB/alone and the run, its cases on one line, in $STUB/lanes, and prints `ok <case>` for each that
# passes; given a second argument, the first run alone prints a failed alone.test of one file and
# leaves one case passed and one failed in the worktree's case results, then writes the Release panel's state and counts,
# as the snapshot gives them then (a whole snapshot: what the panel reads while the release process runs), in
# $STUB/counts, and its rerun's pass, judged, total, case, done, failed, files, whether its at is not before its since and whether
# its at is the live record's progress, later than the progress read before the case results were made, in $STUB/rerun.
# It polls, as only the real watch moves that progress, until the watch has seen the cases (a progress that stays the
# one the watch set at its start is a time that never advances); the whole run prints "the whole run". release-prep
# 1.1.0 then runs on O; its output is in $T/$CASE.out and its exit in rc.
alsetup() { # <flips | breaks | "flips breaks"> [snap]
  local w=$T/$CASE/cards/release/wt snap=
  # The snapshot step is a here-document, not quoted text, so each sleep in it can say why time must pass.
  [ -z "${2:-}" ] || snap=$(cat <<EOS
    if [ ! -s "\$STUB/counts" ]; then printf '%s\n' 'TESTRUN files=1' '-- FAIL alone.test'
      # b is the watch's first stamp: read before the watch writes it, b was empty and any later stamp beat it.
      i=0; while b=\$(jq -r '.progress // empty' $w.live 2>/dev/null); [ -z "\$b" ] && [ \$i -lt 600 ]; do
        sleep 0.1 # sleep: the pause between two reads of the live record, until the watch's first stamp is in it
        i=\$((i + 1)); done
      sleep 1 # sleep: the watch stamps its progress to the second, so the stamp it sets next differs from b only after a second
      mkdir -p $w.testlog/cases/ok $w.testlog/cases/failed; : > $w.testlog/cases/ok/a; : > $w.testlog/cases/failed/b
      i=0; while [ "\$(jq -r .progress $w.live)" = "\$b" ] && [ \$i -lt 600 ]; do
        sleep 0.1 # sleep: the pause between two reads of the progress, which only the real watch moves
        i=\$((i + 1)); done
      # The watch can stamp again while the snapshot is made: its at is the progress read before it or the one after.
      a0=\$(jq -r .progress $w.live); s=\$(bash $SRC/conveyor.sh snapshot --fresh | jq -c '.suites[] | select(.kind == "release")'); a=\$(jq -r .progress $w.live)
      jq -c '[.state, .failed, .cases]' <<<"\$s" > "\$STUB/counts"
      jq -c --arg b "\$b" --arg a0 "\$a0" --arg a "\$a" '.rerun | [.round, .judged, .total, .case, .done, .failed, .files, .at >= .since, ((.at == \$a0 or .at == \$a) and .at > \$b)]' <<<"\$s" > "\$STUB/rerun"; fi
EOS
)
  runsetup "$(printf '%s\n' 'if [ -n "${CONVEYOR_TEST_RERUN:-}" ]; then awk -F "\t" '\''$1 == "fail" { print $NF }'\'' "$CONVEYOR_TEST_RERUN" | sort | paste -sd " " - >> "$STUB/lanes"; else echo "the whole run"; fi' "for c in $1; do" \
    '  if [ -n "${CONVEYOR_TEST_RERUN:-}" ]; then awk -F "\t" -v c="$c" '\''$1 == "fail" && $NF == c { f = 1 } END { exit !f }'\'' "$CONVEYOR_TEST_RERUN" || continue; echo "$c" >> "$STUB/alone"' \
    "$snap" '  fi' \
    '  if [ "$c" = breaks ] || [ -z "${CONVEYOR_TEST_RERUN:-}" ]; then echo "FAIL [$c]: off"; bad=1' \
    '  elif [ "$c" = recs ]; then g=$(git rev-parse --absolute-git-dir) && echo "$g" >> "$STUB/gitdir" || exit 3' \
    '    if [ -e "$g/pass-recs" ]; then bad=1; else : > "$g/pass-recs" && echo "ok $c"; fi' \
    '  else echo "ok $c"; fi' \
    'done; [ -z "${bad:-}" ]')"
  loop release-prep 1.1.0 > "$T/$CASE.out" 2>&1; rc=$?
}

# Bug (#789, D1): a case that failed only in the release's suite run (it passes alone, as cases that fail only inside
# another file's run did) blocked the release, a fix card and a release-prep more each time.
t_relaloneflaky() {
  local O RUN rc
  alsetup flips
  [ $rc = 0 ] || fail "release-prep failed on a case that passes alone: $(cat "$T/$CASE.out")"
  [ "$(sort "$STUB/alone" | uniq -c | awk '{print $1, $2}')" = "3 flips" ] || fail "flips was not run alone three times: $(cat "$STUB/alone" 2>&1)"
  [ "$(jq -c '[.entries[] | [.case, .source]]' "$ST/flaky.json" 2>&1)" = "[[\"flips\",\"release 1.1.0 ${O:0:12}\"]]" ] \
    || fail "the case is not on the flaky-test record with the release as its source: $(cat "$ST/flaky.json" 2>&1)"
  jq -e '.state == "passed" and .failed == 0 and .cases == [] and ([.alone[] | [.case, .verdict, (.runs | join(","))]] == [["flips", "flaky", "passed,passed,passed"]])' "$RUN" > /dev/null \
    || fail "the record does not pass the suite and name the case judged flaky: $(cat "$RUN")"
  grep -q "statuses/$O -f state=success .*judged flaky: flips" "$STUB/gh-calls" || fail "the posted status does not pass and name the flaky case: $(cat "$STUB/gh-calls")"
}
# Bug (#789, D2): a case that fails alone too must still block the release, its runs alone kept with it.
t_relalonefail() {
  local O RUN rc
  alsetup breaks snap
  [ $rc = 1 ] && grep -q "statuses/$O -f state=failure" "$STUB/gh-calls" || fail "release-prep did not fail on a case that fails alone: $(cat "$T/$CASE.out")"
  jq -e '.state == "failed" and .cases == ["breaks"] and ([.alone[] | [.case, .verdict, (.runs | join(","))]] == [["breaks", "failed", "failed,failed,failed"]])' "$RUN" > /dev/null \
    || fail "the record does not carry the case's runs alone: $(cat "$RUN")"
  # Bug (O142): release-prep's line of each case judged named no line of its failure, though the judge had it.
  local ln; ln=$(jq -r '.alone[0].line // empty' "$RUN")
  [ -n "$ln" ] && grep -qF "conveyor: release-prep: breaks: failed ($ln): runs alone" "$T/$CASE.out" \
    || fail "release-prep's failure line for breaks does not name its line '$ln': $(grep 'breaks' "$T/$CASE.out")"
  [ ! -s "$ST/flaky.json" ] || [ "$(jq '.entries | length' "$ST/flaky.json")" = 0 ] || fail "a case that fails alone went on the flaky-test record: $(cat "$ST/flaky.json")"
  # Bug (#789 review): each run alone cleared the suite's output and progress, so the failed release pointed to the
  # last run alone's output, and the Release panel's count went back to that run's while they ran.
  local w=$T/$CASE/cards/release/wt
  grep -q "its output is in $w.test" "$T/$CASE.out" && grep -q '^the whole run$' "$w.test" || fail "the failed release does not point to the suite's own output: $(cat "$w.test" 2>&1)"
  [ "$(cat "$STUB/counts" 2>&1)" = '["running",1,["breaks"]]' ] || fail "the snapshot did not show the suite's counts while the case ran alone: $(cat "$STUB/counts" 2>&1)"
  jq -e 'has("counts") | not' "$RUN" > /dev/null || fail "the ended record kept the counts of the runs alone: $(cat "$RUN")"
  # Bug (#1240): while the failed cases ran again, the record and the Board's release row kept the suite's counts with
  # no sign of the rerun: which pass, how far it was, when it last moved. The run alone printed a failed alone.test.
  [ "$(cat "$STUB/rerun" 2>&1)" = '[1,0,1,"breaks",2,1,{"done":1,"of":1,"failed":["alone.test"]},true,true]' ] \
    || fail "the snapshot's release entry did not show the rerun's pass and progress while breaks ran alone: $(cat "$STUB/rerun" 2>&1)"
  jq -e '.rerun == null' "$RUN" > /dev/null || fail "the ended record still names a rerun under way: $(cat "$RUN")"
}
# Bug (#789, D3): with a flaky case beside one that fails alone, the flaky one must not pass the run, nor be said to block it.
t_relalonemixed() {
  local O RUN rc
  alsetup 'flips breaks'
  [ $rc = 1 ] || fail "release-prep passed with a case that fails alone: $(cat "$T/$CASE.out")"
  jq -e '.state == "failed" and ([.alone[] | [.case, .verdict, (.runs | join(",")), .together]] == [["breaks", "failed", "failed,failed,failed", false], ["flips", "flaky", "passed", true]])' "$RUN" > /dev/null \
    || fail "the record does not judge flips flaky from the run together and breaks the one that blocks from its runs alone: $(cat "$RUN")"
  [ "$(jq -c '[.entries[].case]' "$ST/flaky.json" 2>&1)" = '["flips"]' ] || fail "only flips should be on the flaky-test record: $(cat "$ST/flaky.json" 2>&1)"
  # Bug (#1875): each failed case ran alone three times, one whole run of the command a run (26 cases took hours). The
  # lane runs after the suite, each its cases: both together once, then breaks, which fails there too, alone three
  # times; flips, which passed together, never alone.
  [ "$(paste -sd, "$STUB/lanes" 2>&1)" = 'breaks flips,breaks,breaks,breaks' ] \
    || fail "the reruns were not one run of flips and breaks together, then breaks alone three times (one line a run): $(cat "$STUB/lanes" 2>&1)"
  # Bug (#1875 review): the output said flips passed alone, though it passed only in the run together.
  grep -qE '^conveyor: release-prep: flips: flaky( \(.*\))?: passed when run again with the other failed cases' "$T/$CASE.out" \
    || fail "release-prep's line for flips does not say it passed in the run together: $(grep flips "$T/$CASE.out")"
}
# Bug (#1247): a run alone was named in the release record while the pass before's logs were still in the worktree (the
# run clears them only as it starts), and the last one was still named as release-prep put the suite's logs back, so
# the snapshot showed one pass's counts as another's progress. fulljudge() runs with its run alone stubbed: each pass
# writes its own logs; each write of the record notes the pass it names and the logs then in the worktree.
t_relalonepass() {
  local w=$T/$CASE/wt got
  mkdir -p "$T/$CASE"; got=$( RELRUN=$T/$CASE/run.json; echo '{"rerun":null}' > "$RELRUN"
    eval "$(sed -n '/^fulljudge() {/,/^}/p' "$SRC/lib/fulltest.sh")"; . "$SRC/lib/fullside.sh"; eval "$(sed -n 's/^relrec() {/relrec0() {/p' "$SRC/commands/release-prep.sh")"
    relrec() { relrec0 "$@"; echo "$(jq -c '.rerun.round' "$RELRUN") $(cat "$w.test" 2>/dev/null)/$(cat "$w.testlog/l" 2>/dev/null)" >> "$T/$CASE/seen"; }
    fullalone() { local p; p=p$(jq '.rerun.round' "$RELRUN"); mkdir -p "$1.testlog"; echo "$p" > "$1.testlog/l"; echo "$p" > "$1.test"; echo passed; }
    flaky() { :; }; fullquiet() { :; }
    FULL_ALONE=3 fulljudge "$w" 0123456789abcdef 'bash t' '{"files":[{"file":"a.test","cases":[{"name":"x","line":"x failed"}]}]}' 'release 1.1.0' > /dev/null
    paste -sd, "$T/$CASE/seen" )
  [ "$got" = 'null /,1 /,null p1/p1,2 /,null p2/p2,3 /,null p3/p3' ] \
    || fail "fulljudge on a release's failed case x named a pass beside another pass's logs, or left one named (round logs.test/testlog, each write): $got"
}
# quietjudge <passed | timeout> [release]: fulljudge() and fullquiet() of lib/fulltest.sh on a release (<release>,
# "release 1.1.0" when not given; empty for a full test run) whose suite stopped h.test at its time limit (ownLimit). The machine's load (fullload(), stubbed) is 20.67 on 16 CPUs for its first two reads,
# then 3.00. The run alone (fullalone(), stubbed) times out while the load is high, and once it is low prints <passed
# | timeout>. Prints the judged cases, then the cases fulljudge put on the flaky-test record (flaky(), stubbed).
quietjudge() {
  local d=$T/$CASE
  mkdir -p "$d"; (
    unset CONVEYOR_LOAD_FACTOR
    eval "$(sed -n '/^fulljudge() {/,/^}/p; /^fullquiet() {/,/^}/p' "$SRC/lib/fulltest.sh")"; . "$SRC/lib/fullside.sh"
    relrec() { :; }
    fullload() { echo x >> "$d/reads"; if [ "$(wc -l < "$d/reads")" -le 2 ]; then echo '20.67 16'; else echo '3.00 16'; fi; }
    fullalone() { if [ "$(wc -l < "$d/reads" 2>/dev/null || echo 0)" -le 2 ]; then echo timeout; else echo "$1"; fi; }
    flaky() { jq -r '.[].case' <<<"$2" >> "$d/flaky"; }
    FULL_ALONE=3 FULL_QUIET=60 FULL_QUIET_POLL=0 fulljudge "$1" 0123456789abcdef 'bash t' '{"files":[{"file":"h.test","cases":[]}],"ownLimit":["h.test"]}' "${2-release 1.1.0}"
    cat "$d/flaky" 2>/dev/null )
}
# Bug (#1880): the runs alone began at once after the suite, under its load (20.67 on 16 CPUs), so a file that hung
# only from that load hung alone too, blocked the release and was kept off. It must wait for the quiet machine, pass
# there, be flaky (release-prep passes a suite whose every failed case is flaky) and go on no flaky-test record.
t_relalonequiet() {
  local got
  got=$(quietjudge passed)
  jq -e 'length == 1 and .[0].verdict == "flaky" and .[0].runs == ["passed", "passed", "passed"] and (.[0].why | test("not on the flaky-test record"))' <<<"$got" > /dev/null \
    || fail "fulljudge on h.test, stopped at its limit by a release's suite at load 20.67 on 16 CPUs and passing alone once the load fell, did not judge it flaky from 3 passes: $got"
  [ "$(sed -n '2,$p' <<<"$got")" = '' ] || fail "fulljudge on h.test, which hung only under the suite's load, put it on the flaky-test record: $got"
}
# #1880, the other side: a file that hangs alone on a quiet machine too still blocks the release.
t_relalonehangs() {
  local got
  got=$(quietjudge timeout)
  jq -e 'length == 1 and .[0].verdict == "failed" and .[0].runs == ["timeout", "timeout", "timeout"] and (.[0].why | test("blocks the release"))' <<<"$got" > /dev/null \
    || fail "fulljudge on h.test, stopped at its limit by a release's suite and timing out alone on a quiet machine too, did not block the release: $got"
}
# Bug (#1880 review): the release's exception for a file stopped at its time limit also kept it off the flaky-test
# record in a full test run (fullrun() passes no <release>), which conveyor/README.md promises an entry after 3 of 3
# passes alone, so Conveyor never filed the issue to make that file stable.
t_relalonefullflaky() {
  local got
  got=$(quietjudge passed '')
  jq -e 'length == 1 and .[0].verdict == "flaky" and (.[0].why | test("not on the flaky-test record") | not)' <<<"$(head -n 1 <<<"$got")" > /dev/null \
    || fail "fulljudge on h.test, stopped at its limit by a full test run (no release) and passing alone 3 of 3, did not judge it flaky or said it is not on the flaky-test record: $got"
  [ "$(sed -n '2,$p' <<<"$got")" = 'h.test' ] || fail "fulljudge on h.test, stopped at its limit by a full test run (no release) and passing alone 3 of 3, did not put it on the flaky-test record: $got"
}
# quartree <checkout>: a git checkout as a suite's run leaves it, with a host runner that quarantines a file that runs
# past its budget: q.list (tracked, with the row k.test kept at the commit) holds the row the suite's run wrote for
# a.test too, q-new is an untracked file that run made, and deps/x an ignored dependency the checkout's setup put there.
# The committed row must stay: a rerun that empties or deletes q.list drops the quarantine the host runner relies on.
quartree() {
  mkdir -p "$1/deps" && git init -q "$1" && printf 'deps/\n' > "$1/.gitignore" && echo 'k.test kept at the commit' > "$1/q.list" && git -C "$1" add -A \
    && git -C "$1" commit -qm quarantine && echo 'a.test hung past its budget' >> "$1/q.list" && : > "$1/q-new" && : > "$1/deps/x" \
    || fail "the fixture could not be made"
}
# Bug (#1880 review): the runs again of a release's failed file ran in the worktree the suite's run left, where the
# host's runner had written a quarantine row for the file that hit its budget, so it skipped the file in every rerun
# and even a quiet rerun could not pass. Here the runner (tests(), stubbed) skips and fails a file in q.list or under
# q/, needs the ignored deps/x, and the first run alone also hits the budget (124) and writes q/a.test: each run alone
# must start from the commit's tree, its dependencies kept. A worktree that is not there fails before any run.
t_relaloneunquar() {
  local w=$T/$CASE/wt got
  quartree "$w"
  got=$( . "$SRC/lib/gitkeep.sh" && eval "$(sed -n '/^fullalone() {/,/^}/p' "$SRC/lib/fulltest.sh")"
    tests() { [ -e "$1/deps/x" ] && grep -qx 'k.test kept at the commit' "$1/q.list" || return 3
      ! grep -q a.test "$1/q.list" && [ ! -e "$1/q/a.test" ] || return 1
      [ -e "$1.hung" ] || { : > "$1.hung"; mkdir -p "$1/q" && : > "$1/q/a.test"; return 124; }; }
    for _ in 1 2 3; do fullalone "$w" '{"files":[{"file":"a.test","cases":[]}]}' '{"file":"a.test","case":null}'; done
    fullalone "$T/$CASE/none" '{"files":[]}' '{"file":"a.test","case":null}' || echo "none failed"
    [ ! -e "$T/$CASE/none.hung" ] || echo "none ran" )
  [ "$(paste -sd, - <<<"$got")" = 'timeout,passed,passed,none failed' ] \
    || fail "fullalone of a.test 3 times, in a worktree whose q.list holds the suite's quarantine row for it (and a missing worktree once), did not start each run from the commit's tree with deps/x and k.test's committed row kept (timeout,passed,passed, then none failed): $got"
}
# Bug (#1880 follow-up): a host's runner that records a file's pass in the checkout's Git directory skipped that file
# on the next run alone there, and reset and clean do not touch that folder: a case that failed in the suite and
# passed its first run alone was skipped, with no `ok`, on runs two and three, so it blocked the release. release-prep
# runs the suite and each run alone in the linked worktree it makes for the commit: recs (alsetup) must pass all 3
# runs alone there, each in that worktree's Git directory, and be judged flaky.
t_relalonegitrec() {
  local O RUN rc
  alsetup recs
  [ $rc = 0 ] || fail "release-prep 1.1.0 failed on recs, which passes each run alone in a Git directory with no pass of its own and records one there: $(cat "$T/$CASE.out")"
  jq -e '[.alone[] | [.case, .verdict, (.runs | join(","))]] == [["recs", "flaky", "passed,passed,passed"]]' "$RUN" > /dev/null \
    || fail "release-prep 1.1.0 did not judge recs flaky from 3 passes alone, with a runner that skips a case whose pass it recorded in the Git directory: $(cat "$RUN")"
  [ "$(grep -c '/worktrees/' "$STUB/gitdir" 2>&1)" = 3 ] \
    || fail "release-prep 1.1.0 did not run recs alone 3 times in its linked worktree's Git directory: $(cat "$STUB/gitdir" 2>&1)"
}
# #1880 review, on a box over ssh: hosttests() alone runs in the box's checkout, which the suite's run left with its
# quarantine row too. The box's command passes only in the commit's tree with the ignored deps/x and k.test's committed
# row kept, and (#1880 follow-up) only with no pass of its own in the checkout's Git directory, which it records there
# as it prints `ok` for the case its list names; it skips, with no `ok`, a case it holds a pass of. The second run alone
# must pass too. The box's checkout is a repository of its own (`git init`, hostcheckout()), as quartree makes it.
t_relalonebox() {
  local w=$T/$CASE/wt rc c='g=$(git rev-parse --absolute-git-dir) && [ "$(cat q.list)" = "k.test kept at the commit" ] && [ ! -e q-new ] && [ -e deps/x ] && c=$(awk -F "\t" '\''$1 == "fail" { print $NF }'\'' "$CONVEYOR_TEST_RERUN") && [ "$c" = flips ] && [ ! -e "$g/pass-$c" ] && : > "$g/pass-$c" && echo "ok $c"'
  setup '[]'; boxsetup 3; quartree "$BOX/wt"
  mkdir -p "$T/$CASE" && printf 'fail\ta.test\tflips\n' > "$w.rerun" || fail "the fixture could not be made"
  # shellcheck disable=SC2034,SC2088 # the variables are suitehost.sh's, read by its functions; ~ is the box's home, as text
  rc=$(cd "$R" && REPO=main; relrec() { :; }; packget() { printf -v "$2" %s "$c"; [ $# -lt 4 ] || printf -v "$4" %s '[]'; }; . "$SRC/lib/suitehost.sh" \
    && SH_KIND=ssh SH_NAME=box.example.com SH_TARGET=tester@box.example.com SH_DIR='~/suite' SH_STEP=run && hostd \
    && { hosttests "$w" test.full alone; printf '%s,' $?; hosttests "$w" test.full alone; printf '%s,' $?; grep -c '^ok flips$' "$w.test"; })
  [ "$rc" = 0,0,1 ] || fail "hosttests alone twice, of case flips of a.test, on a box whose checkout holds the suite's quarantine row in q.list and an untracked q-new did not run each time in the commit's tree with deps/x and k.test's committed row kept, and its Git directory with no pass the first run recorded (exits of both runs, then the second's count of ok flips; want 0,0,1): $rc, output $(cat "$w.test" 2>&1), box tree $(git -C "$BOX/wt" status --porcelain --ignored 2>&1)"
}
# Bug (#1875 review): a run together cut off part-way (a lost ssh connection: hosttests() fails with the log so far)
# names only the failures it reached, and the cases it never reported were kept as passed: flaky with no run that
# passed. fullagain() runs with the run stubbed to fail and its log read as only breaks failed: flips, never reported,
# must run alone too; with an `ok flips` in the log, only breaks.
t_relagaincut() {
  local got
  got=$( eval "$(sed -n '/^fullagain() {/,/^}/p' "$SRC/lib/fulltest.sh")"
    fullalone() { echo failed; }
    u='[{"file":"bash t","case":"flips"},{"file":"bash t","case":"breaks"}]'
    testfails() { echo '{"files":[{"file":"bash t","cases":[{"name":"breaks","line":"FAIL [breaks]: off"}]}],"passed":[],"okcases":[],"passcases":[]}'; }
    fullagain "$T/$CASE/wt" '{"files":[]}' "$u"
    testfails() { echo '{"files":[{"file":"bash t","cases":[{"name":"breaks","line":"FAIL [breaks]: off"}]}],"passed":[],"okcases":[{"file":"bash t","cases":["flips"]}],"passcases":[]}'; }
    fullagain "$T/$CASE/wt" '{"files":[]}' "$u" )
  [ "$got" = $'[{"file":"bash t","case":"flips"},{"file":"bash t","case":"breaks"}]\n[{"file":"bash t","case":"breaks"}]' ] \
    || fail "fullagain on units flips and breaks, its failed run's log naming only breaks failed, then also flips ok, did not keep flips unreported then drop it once passed (cut off, then whole): $got"
}
# Bug it catches (O140): release-prep saves the red suite's counts in its record before it runs each failed case alone
# (the Release panel's progress); given to jq as one argument, counts over Linux's 128 KiB limit were not saved. Three
# failed cases with names of 45,001 bytes make counts of over 135 KB in one pass (the three run again
# together and pass there, #1875), not thousands (each case's unit holds the whole name twice, as case and name, with
# its line cut to 200 characters, so it stays under the limit); each run again notes the saved counts' failed and name
# lengths in $STUB/counts, and the cases its list names to run (first letter and length) in $STUB/fails: the three
# units, over 128 KiB together, must reach the one run whole.
t_relalonebig() {
  local O RUN rc
  runsetup "if [ -n \"\${CONVEYOR_TEST_RERUN:-}\" ]; then jq -c '[.counts.failed, (.counts.cases | map(length))]' '$T/$CASE/cards/release/run.json' >> \"\$STUB/counts\"
      awk -F '\t' '\$1 == \"fail\" { printf \"%s%s%d\", s, substr(\$NF, 1, 1), length(\$NF); s = \" \" } END { print \"\" }' \"\$CONVEYOR_TEST_RERUN\" >> \"\$STUB/fails\"
    else for c in a b c; do printf 'FAIL [%s%045000d]: off\n' \"\$c\" 0; done; false; fi"
  loop release-prep 1.1.0 > "$T/$CASE.out" 2>&1; rc=$?
  [ "$(sort -u "$STUB/counts" 2>&1)" = '[3,[45001,45001,45001]]' ] && [ "$(wc -l < "$STUB/counts")" = 1 ] \
    || fail "the record did not keep the suite's counts of 3 failed cases (over 128 KiB) while they ran alone: $(head -c 2000 "$STUB/counts" 2>&1)"
  [ "$(cat "$STUB/fails" 2>&1)" = 'a45001 b45001 c45001' ] \
    || fail "the one run again did not name the three failed cases a, b and c whole to run: $(head -c 2000 "$STUB/fails" 2>&1)"
  [ $rc = 0 ] || fail "release-prep failed on three cases that pass alone: $(head -c 2000 "$T/$CASE.out")"
}
# Bug (#1248): the test command's exit removes wt.live, and with none the snapshot took the rerun's start as its last
# move while it still counted the files the logs show done: a pass that had just finished a file looked as if it had not
# moved since it began. The record here is a pass begun in 2020 with one file done in the logs and no wt.live; the last
# move is the logs' (now), not 2020. (A release-prep run reaches this state too: wt.live goes when the test command
# exits, before the rerun is cleared. The fixture sets it up directly, as a run would take minutes to reach it.)
t_relalonelogs() {
  local k=$T/$CASE/cards/release h at
  setup '[]'
  mkdir -p "$k/wt.testlog/cases/ok" && : > "$k/wt.testlog/cases/ok/a" && printf '%s\n' 'TESTRUN files=1' '-- ok a.test' > "$k/wt.test" \
    && jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2020-01-01T00:00:00Z", ended: null,
      state: "running", sha: $s, counts: {state: "running", failed: 0, cases: ["x"]}, rerun: {round: 1, case: "x", since: "2020-01-01T00:00:00Z", judged: 0, total: 1}}' > "$k/run.json" \
    && exec {h}>>"$k/lock" && flock -n "$h" || fail "the fixture could not be made"
  at=$(loop snapshot --fresh | jq -r '.suites[] | select(.kind == "release") | .rerun.at')
  exec {h}>&-
  [ "${at:0:4}" -gt 2021 ] || fail "the rerun's last move went back to its start while the logs show a file done: at is $at"
}
# Bug (R91): the snapshot read the record's rerun, then the worktree's logs, in two reads: a pass that ended between
# them (fulljudge() clears or moves on the rerun and starts the next pass's logs) was shown with the next pass's
# counts. Here the record says pass 1, and the snapshot's own release() (pylib/snapshot/release.py), called in this
# process, has its suiteprog() wrapped so the record moves to pass 2 as the logs are read: pass 1 is shown with no
# done, failed, files or at. A direct call, not `loop snapshot`: only in-process can the move land between the two reads.
t_relalonerace() {
  local k=$T/$CASE/cards/release h rr
  setup '[]'
  mkdir -p "$k/wt.testlog/cases/ok" && : > "$k/wt.testlog/cases/ok/a" && printf '%s\n' 'TESTRUN files=1' '-- ok a.test' > "$k/wt.test" \
    && jq -cn --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2020-01-01T00:00:00Z", ended: null,
      state: "running", sha: $s, counts: {state: "running", failed: 0, cases: ["x"]}, rerun: {round: 1, case: "x", since: "2020-01-01T00:00:00Z", judged: 0, total: 1}}' > "$k/run.json" \
    && exec {h}>>"$k/lock" && flock -n "$h" || fail "the fixture could not be made"
  rr=$(PYTHONPATH=$SRC python3 -S -c 'import json, os, sys
from pylib.snapshot import release
from pylib.snapshot.jqv import enc
class F:
    main, cards, o = sys.argv[1], sys.argv[2], {}
    def get(self, k):
        with open(self.main + "/.conveyor/project.json", encoding="utf-8") as fh:
            return json.load(fh).get(k)
prog, rd = release.suiteprog, os.path.join(sys.argv[2], "release")
def moving(wt):
    if not os.path.exists(rd + "/moved"):
        open(rd + "/moved", "w").close()
        with open(rd + "/run.json", encoding="utf-8") as fh:
            r = json.load(fh)
        r["rerun"]["round"] = 2
        with open(rd + "/run.new", "w", encoding="utf-8") as fh:
            json.dump(r, fh)
        os.replace(rd + "/run.new", rd + "/run.json")
    return prog(wt)
release.suiteprog = moving
print(enc(release.release(F())))' "$R" "$T/$CASE/cards" | jq -c '.rerun')
  exec {h}>&-
  [ -e "$k/moved" ] || fail "the wrapped suiteprog() did not run on the logs, so the case proves nothing"
  [ "$rr" = '{"round":1,"case":"x","since":"2020-01-01T00:00:00Z","judged":0,"total":1}' ] \
    || fail "the snapshot showed pass 1 with progress read after the record moved to pass 2: rerun is $rr"
}
