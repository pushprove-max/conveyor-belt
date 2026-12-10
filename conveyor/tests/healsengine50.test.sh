#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of one self-heals batch of area:engine (50), each by a direct call of the function that had the fault:
# the stale notice of the loop's count (turncount(), lib/run.sh), the picks after a wake and loop.json's counts between
# two picks (turnpicks(), lib/pick.sh),
# the Self-heals upkeep job's once-only mark (healscheck1203(), lib/healsrejudge.sh) and a card's files at its end
# (clean(), lib/push.sh). The batch's diff scan cases are t_relscanfilefixed and t_relscanfiledelgone (relscan.test.sh),
# and those its review asked for here: the filed mark of a line left of two same lines (t_h50filemoved) and of an
# entry an older Conveyor wrote (t_h50filelegacy), and the one read of the patterns file (t_h50sidesread).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"

# Self-heals entry hb7c8ed17a0c8. Bug it catches: a loop that follows its checkout, idle with RESTARTGAP passed, said
# "cards are still picked until the restart" when its checkout moved on, though run() skips that turn's pick
# (pinends()) and restarts. The same notice with a card still running (no skip) says the picks go on.
t_h50stalenotice() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cardsbusy() { :; }; stale() { return 0; }; relwait() { return 1; }; blockhold() { :; }; turnsay() { :; }
    declare -A mine=(); FOLLOW=1 due=/new/conveyor.sh new="" RESTARTGAP=0 RAN=abc serve=1 why="" mhold="" pusher="" prober="" keeper=""
    old="" running=0; turncount; old="" running=1; turncount'
  [ "$(grep -o 'nothing new is picked\|cards are still picked' "$T/$CASE/run.out" | tr '\n' ,)" = 'nothing new is picked,cards are still picked,' ] \
    || fail "an idle loop past RESTARTGAP, whose pick run() skips, and a busy one did not say nothing new is picked and cards are still picked: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry ha2092916655a. Bug it catches: after a wake, the picks went on on the turn's issue list while the
# fresh now list named #7, filed and put in now after that list was read: the now pick could not start #7, so the
# turn started #9 and #7 waited for the plan to run out. `control now 7` comes during the first pick (in cardon(),
# which turnpick() runs as it starts the card), and its wake is counted before the next (stdbkeeps(), which
# turnpicks() runs between two picks): the picks end there, so the next turn reads the issues and starts #7.
t_h50nownew() {
  setup "[$(issue 8 2026-01-01), $(issue 9 2026-01-02)]"; loop control cap 3 > /dev/null || fail "cap 3 was refused"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; asked() { cat "$STUB/issues.json"; }; overlap() { OVL=$1; }
    cardon() { [ -e "$STUB/woke" ] || { c=$(ctl) && ctlput "$c" "$(jq -c ".now = [7]" <<<"$c")" && : > "$STUB/woke"; } || echo "now 7 was not saved" >&2; echo "${RAN:-}"; }
    stdbkeeps() { [ ! -e "$STUB/woke" ] || nudged=1; }
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=0 others=0 cap=3 left=5 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= # as run() sets them: turnsay() reads them after each start
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpicks; wait; echo "end: $TURNEND"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ -e "$STUB/woke" ] && ! grep -q 'did not ask\|was not saved' <<<"$out" || fail "the turn did not reach its picks, or #7 was not put in now after the first: $out"
  [ "$(grep -c '^started: issue' <<<"$out")" = 1 ] && grep -qx 'end: wake' <<<"$out" \
    || fail "a wake that put #7, not in the turn's issues, in now: the picks did not end at the wake after 1 card: $out"
}

# Bug it catches: after each pick that started a card, turnpicks() counted the running cards again (cardsrun()) but
# added one to the turn's building, so a card that ended during the picks (its job gone: mine's pid 1 here) left
# loop.json's running 1 (or 0) below its building 2. stdbkeeps(), which turnpicks() runs between two picks, reads
# loop.json after the first pick, then pauses the loop so the turn picks no more.
t_h50picksaycounts() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"; loop control cap 4 > /dev/null || fail "cap 4 was refused"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; asked() { cat "$STUB/issues.json"; }; overlap() { OVL=$1; }
    stdbkeeps() { [ -e "$STUB/paused" ] || { echo "loop.json: $(jq -c "[.building, .running, (.cards | length)]" "$SAYS")"; loop control pause > /dev/null && : >"$STUB/paused"; } || echo "control pause was refused"; }
    declare -A shuts=() took=() mine=([1]="c20260101T000000-r-5 5"); asking="" urgent="" building=1 others=0 cap=4 left=5 pct="" now=running inuse=1 running=1 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= runcards=c20260101T000000-r-5$'"'"'\n'"'"' # as run() sets them
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpicks; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -c '^started: issue' <<<"$out")" = 1 ] || fail "the turn did not pick one card before its pause: $out"
  grep -qx 'loop.json: \[2,2,2\]' <<<"$out" || fail "after one pick beside one card of the turn's count, loop.json's [building, running, cards] were not [2,2,2]: $out"
}

# Self-heals entry h0501c48c7665. Bug it catches: the migration waited for the self-heals list's lock while
# `heals batch` held it across its GitHub calls, so the upkeep job (and a restart or a run's end, which wait for it)
# waited too. With the lock held it now leaves at once, with no mark, and the next job marks the entry.
# The upkeep job (turnupkeep(), started as turnask() starts it: a background subshell without the loop's fd 8) runs
# while fd 8 of the case's shell holds the lock; its end is read from a FIFO with a deadline (a watchdog: with the bug
# the job waits for the lock for good, and the deadline turns that into a failed assertion, not a hung case). The lock
# is then let go and a second job marks the entry.
t_h50checkbusy() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'echo "{\"id\": \"h-a\", \"file\": null, \"why\": \"w\"}" > "$HEALSCHECK1203"
    echo "{\"id\": \"h-a\", \"dropped\": {\"why\": \"dropped\", \"time\": \"2026-12-01T00:00:00Z\"}}" > "$HEALSDROPPED"
    says() { echo "$1 mark=$([ -e "$HEALSCHECK1203DONE" ] && echo y || echo n) why=$(jq -r .dropped.why "$HEALSDROPPED")"; }
    f=$T/$CASE/upkeep.fifo; mkfifo "$f" && exec 7<>"$f" || exit 8; now=paused
    exec 8>>"$SELFHEALS.lock"; flock 8
    ( turnupkeep; echo ended > "$f" ) 7>&- 8>&- < /dev/null & k=$!
    read -r -t 20 -u 7 e || e=waiting; says "busy $e"; exec 8>&-; wait "$k"
    ( turnupkeep ) 7>&- 8>&- < /dev/null; says free; exec 7>&-; rm -f "$f"'
  [ "$(cat "$T/$CASE/run.out")" = $'busy ended mark=n why=dropped\nfree mark=y why=fixed' ] \
    || fail "the upkeep job with the list's lock held did not end at once with nothing changed, or the next job did not mark it (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry he009f9d1d6e5. Bug it catches: a card's end (clean(): its stop, landing or close) left its
# <worktree>.refusals (guardfail(), lib/guardfail.sh) beside the removed worktree.
t_h50refusals() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'mkdir -p "$CARDS" && echo git-safety.sh > "$CARDS/c1-7.refusals" || exit 8; clean "$CARDS/c1-7"; ls "$CARDS" | grep -c "^c1-7[.]refusals$"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 0 ] || fail "clean() left the card's refusals file: $(cat "$T/$CASE/run.out")"
}

# h50scan <a.test.sh content> [<old.txt at the tag>]: a release to cut (runsetup()), then a commit sets a.test.sh to
# <content>. The pause word comes from H50W, kept out of this file's own lines as relscan.test.sh keeps it.
H50W='sleep'
h50scan() {
  runsetup ':' "${2:-}"
  printf '%s' "$1" > "$R/a.test.sh" && git -C "$R" add a.test.sh && git -C "$R" commit -qm 'test: a' || fail "the fixture could not be made"
}

# Bug it catches (review of the diff scan's line key): the store of filed warnings moved a filed line through the diff,
# and git gives the last of two same lines as the one taken out, so with line 2 of the two deleted, filed line 3, now
# line 2, lost its filed mark and `release-scan file` filed it a second time while its card was open. The scan runs
# through its real caller, release-prep.
t_h50filemoved() {
  local w out rc c tc
  h50scan "$(printf 'echo one\n%s 1\n%s 1\n' "$H50W" "$H50W")"; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  git -C "$R" push -q origin main && out=$(loop release-prep 1.1.0 2>&1) || fail "the first release-prep failed: $out"
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) || fail "release-scan file of line 3 failed: $out"
  c=$(jq -r '.cards[0].id' "$tc")
  printf 'echo one\n%s 1\n' "$H50W" > "$R/a.test.sh" && git -C "$R" commit -qam 'line 2 out' \
    && git -C "$R" push -q origin main && out=$(loop release-prep 1.1.0 2>&1) || fail "the second release-prep failed: $out"
  w=$(jq -c '.patternWarnings' "$RUN")
  jq -e --arg c "$c" '[.items[] | [.line, .filed]] == [[2, $c]]' <<<"$w" > /dev/null || fail "the line left of the two lost its filed mark: $w"
  out=$(loop release-scan file test-sleep:a.test.sh:2 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 1' "$tc" > /dev/null || fail "the line left of the two was filed again ($rc): $out $(cat "$tc")"
}

# Bug it catches (review of he38dd94ef8ac's fix): an entry an older Conveyor wrote, with nth 1 in place of line and at,
# held only the warning of that rank, so with line 2 fixed, filed line 3 was rank 0, lost its filed mark and
# `release-scan file` filed it again while its card was open.
t_h50filelegacy() {
  local w out rc c tc st=$T/$CASE/cards/release/scan-filed.json
  h50scan "$(printf 'echo one\n%s 1\n%s 1\n' "$H50W" "$H50W")"; tc=$ST/testactions/cards.json
  loop control rules releaseissues=off > /dev/null || fail "control rules did not take releaseissues=off"
  git -C "$R" push -q origin main && out=$(loop release-prep 1.1.0 2>&1) || fail "the first release-prep failed: $out"
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1) || fail "release-scan file of line 3 failed: $out"
  c=$(jq -r '.cards[0].id' "$tc")
  jq -c 'map(del(.line, .at) + {nth: 1})' "$st" > "$st.new" && mv "$st.new" "$st" || fail "the store could not be put in its older form"
  printf 'echo one\necho fixed\n%s 1\n' "$H50W" > "$R/a.test.sh" && git -C "$R" commit -qam 'line 2 fixed' \
    && git -C "$R" push -q origin main && out=$(loop release-prep 1.1.0 2>&1) || fail "the second release-prep failed: $out"
  w=$(jq -c '.patternWarnings' "$RUN")
  jq -e --arg c "$c" '[.items[] | [.line, .filed]] == [[3, $c]]' <<<"$w" > /dev/null || fail "line 3 of an older entry lost its filed mark: $w"
  out=$(loop release-scan file test-sleep:a.test.sh:3 2>&1); rc=$?
  [ $rc = 2 ] && jq -e '.cards | length == 1' "$tc" > /dev/null || fail "line 3 of an older entry was filed again ($rc): $out $(cat "$tc")"
}

# Bug it catches (review of the side fix): relscan() read the patterns file for the warnings' sides, and commitaudit.py
# read it again. A write between the two reads (here the pattern turns from "add" to "del" as the scan starts) gave a
# warning of the deleted old.txt the side "add", so `release-scan file` read its line at the commit scanned, which has
# no old.txt, and exited 1. A direct call of relscan(): its timeout wrapper of commitaudit.py is the point between the
# two reads, and the write there is the other writer acting at that point.
t_h50sidesread() {
  local p='[{"id": "gone-keep", "regex": "keep me", "side": "%s", "reason": "a kept line"}]'
  h50scan 'keep me' 'keep me'
  git -C "$R" rm -q old.txt && git -C "$R" commit -qm 'old.txt gone' || fail "the fixture could not be made"
  # shellcheck disable=SC2059 # p is this case's own format
  mkdir -p "$ST/testactions" && printf "$p\n" add > "$ST/testactions/patterns.json" && printf "$p\n" del > "$STUB/patterns-del" \
    || fail "the patterns files could not be made"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in '. "$HERE/lib/relscan.sh" || exit 8
    timeout() { [ "$3" != "$CODE/tools/commitaudit.py" ] || cp "$STUB/patterns-del" "$TESTACTS/$PSSTORE"; command timeout "$@"; }
    relscan "$(git -C "$MAIN" rev-parse HEAD)" v1.0.0'
  grep -q '"del"' "$ST/testactions/patterns.json" || fail "the patterns file was not changed as the scan started: $(cat "$T/$CASE/run.out")"
  # The scan reads the patterns as they were when it began ("add": the added a.test.sh line), each with that side; with
  # the bug it scans by the "del" one (the deleted old.txt line) and records side "add", and with no patterns, none.
  jq -e '[.items[] | select(.id == "gone-keep") | [.file, .side]] == [["a.test.sh", "add"]]' "$T/$CASE/run.out" > /dev/null \
    || fail "the warnings of the patterns file were not those of one read of it, each with its side: $(cat "$T/$CASE/run.out")"
}
