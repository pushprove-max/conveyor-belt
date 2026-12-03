#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# pending_fresh (lib.sh): before a stop relays the pending wakes, each blocked card that its record no longer holds
# blocked as the wake's line says is taken out. Bug (#1434): the stop relayed a wake as the watcher wrote it, so the
# Foreman acted on a card retried since. These cases call pending_fresh itself; waiter.test.sh t_retried runs it
# through a stop.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR CONVEYOR_FOREMAN_WATCHERS
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# fixture <case> <records' repos>: a Foreman of its own in $B/<case> (T, its folder FD, its pending folder made), with
# a host file whose records are the repos named, each with a main checkout folder $T/<repo>.
fixture() {
  CASE=$1 T=$B/$1
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/fd
  FD=$CONVEYOR_FOREMAN_DIR
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$FD/pending" "$T/alpha" "$T/$2" || exit 1
  jq -n --arg r "$2" --arg m "$T/$2" '{records: [{repo: $r, main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
}
WAKE=20261119T100000Z-1-a.wake # a wake put at 10:00
fresh() { bash -c '. "$1/lib.sh" && pending_fresh' _ "$SRC"; } # with CONVEYOR_FOREMAN_ASK: the record's health
wake() { cat "$FD/pending/$WAKE" 2>/dev/null; }

# Bug caught: a health that gives no blocked list (here the whole snapshot in its place, its list under .health) was
# read as nothing blocked, so pending_fresh took every blocked card out of the wake. Such a health keeps its lines.
t_freshnolist() {
fixture freshnolist alpha
local w=$'Conveyor: alpha: blocked: #7\nalpha: #7 is blocked since 2026-11-19T09:58:00Z: tests failed'
printf '%s\n' "$w" > "$FD/pending/$WAKE"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; echo "{\"health\": {\"blocked\": [{\"card\": \"c7\", \"issue\": 7}]}}"' fresh
[ "$(wake)" = "$w" ] || fail "for a wake of #7 blocked and a health with no blocked list ({health: {blocked: [#7]}}), pending_fresh changed the wake: $(wake)"
}

# Bugs caught: a review-retry that failed adds its note after the block's reason (watch-conveyor.sh reviewretry), and
# health gives the reason alone, so pending_fresh read the line as another block and took out the wake that reports the
# failed retry: #7 stayed blocked with no word. A review-retry that worked but whose act was not logged (#8, its line
# marked with the time of an older snapshot too) leaves #8 out of health, so pending_fresh took its line out, and the
# Foreman never heard that the log lacks the act. #7 still blocked as the wake says, #8 retried: the wake is kept whole.
t_freshretrynote() {
fixture freshretrynote alpha
local w=$'Conveyor: alpha: blocked: #7 #8\nalpha: #7 is blocked since 2026-11-19T09:58:00Z: the fix for [P1] a did not hold after 3 rounds; the review-retry of #7 failed: conveyor: card c7 is still ending\nalpha: #8 is blocked since 2026-11-19T09:59:00Z: the fix for [P2] b did not hold after 2 rounds (as of 09:59Z); #8 was retried (review-retry), but the act was not logged: exit 1'
printf '%s\n' "$w" > "$FD/pending/$WAKE"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; echo "{\"blocked\": [{\"card\": \"c7\", \"issue\": 7, \"since\": \"2026-11-19T09:58:00Z\", \"reason\": \"the fix for [P1] a did not hold after 3 rounds\"}]}"' fresh
[ "$(wake)" = "$w" ] || fail "for a wake of #7 blocked with a failed review-retry's note and #8 with a not-logged one, and health holding #7 blocked as the wake says and #8 not at all, pending_fresh changed the wake: $(wake)"
}

# Bug caught: a "has been blocked for" reminder named no since, so when #7 was retried and blocked again for the same
# reason before the stop, pending_fresh kept it and the stop relayed the old block's time. A check of health's since
# against the time the wake was put (its file name, 10:00) missed a new block that began before the watcher put the
# wake (09:59, while another project's snapshot was read). The reminder names its block's since: health's is another,
# so #7's reminder goes. #8, blocked since the time its reminder names, stays.
t_freshreminder() {
fixture freshreminder alpha
printf '%s\n' 'Conveyor: alpha: still blocked: #7 #8' 'alpha: #7 has been blocked for 30m (since 2026-11-19T09:28:00Z): tests failed' \
  'alpha: #8 has been blocked for 1h0m (since 2026-11-19T09:00:00Z): tests failed' > "$FD/pending/$WAKE"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; echo "{\"blocked\": [{\"card\": \"c7b\", \"issue\": 7, \"since\": \"2026-11-19T09:59:00Z\", \"reason\": \"tests failed\"},
  {\"card\": \"c8\", \"issue\": 8, \"since\": \"2026-11-19T09:00:00Z\", \"reason\": \"tests failed\"}]}"' fresh
[ "$(wake)" = $'Conveyor: alpha: still blocked: #8\nalpha: #8 has been blocked for 1h0m (since 2026-11-19T09:00:00Z): tests failed' ] \
  || fail "for a wake put at 10:00 of #7 blocked since 09:28 and #8 since 09:00 for 'tests failed', and health holding #7 blocked since 09:59 and #8 since 09:00 for that reason, pending_fresh did not keep #8 alone: $(wake)"
}

# Bug caught: pending_fresh found a wake's repo among the host file's records only, but the Foreman of a checkout no
# record names watches it as its own (mine), named for its folder: with records of beta alone, a wake of alpha's #7
# blocked was kept after `retry 7`, and the stop relayed it. Health gives no #7 now: the wake goes.
t_freshown() {
fixture freshown beta
printf '%s\n' 'Conveyor: alpha: blocked: #7' 'alpha: #7 is blocked since 2026-11-19T09:58:00Z: tests failed' > "$FD/pending/$WAKE"
CONVEYOR_MAIN=$T/alpha CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_REPO $CONVEYOR_CMD" = "alpha health" ] || exit 3; echo "{\"blocked\": []}"' fresh
[ ! -e "$FD/pending/$WAKE" ] \
  || fail "for a wake of alpha's #7 blocked, run from checkout alpha with records of beta alone and alpha's health giving nothing blocked, pending_fresh kept the wake: $(wake)"
}

# Bug caught (#1658): a blocked card with no issue (a review follow-up) is named in the wake by its name, and health
# gave it none (its ref #0), so pending_fresh deleted the wake unseen. Health names it now (health.test.sh
# t_healthnoissuename): the wake stays and the stop relays it (pending_run).
t_freshnoissue() {
fixture freshnoissue alpha
local w=$'Conveyor: alpha: blocked: Review follow-up of #7\nalpha: Review follow-up of #7 is blocked since 2026-11-19T09:58:00Z: tests failed'
printf '%s\n' "$w" > "$FD/pending/$WAKE"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; echo "{\"blocked\": [{\"card\": \"c1\", \"issue\": 0, \"name\": \"Review follow-up of #7\", \"since\": \"2026-11-19T09:58:00Z\", \"reason\": \"tests failed\"}]}"' fresh
[ "$(wake)" = "$w" ] \
  || fail "for a wake of 'Review follow-up of #7' blocked and health naming that card blocked as the wake says, pending_fresh changed the wake: $(wake)"
local out; out=$(bash -c '. "$1/lib.sh" && pending_run "$2"' _ "$SRC" "$T/ack")
[ "$out" = "$w" ] || fail "for the kept wake of 'Review follow-up of #7' blocked, pending_run did not relay it: $out"
}

# Bug caught (#1660): two follow-ups of one issue share their name, here blocked at the same time for the same reason;
# c1 was retried since, and health lists c2 alone. Matched by name, c2 kept c1's lines as if fresh. Each line names its
# card id (watch-conveyor.sh who), in each of the three forms (blocked, still blocked, not yet reported): c1's lines go
# and c2's stay. The first line names the shared name once a card: it loses one name in each part, c1's (with all of
# them gone, c2 was not named there), and the stop relays the wake.
t_freshfollowups() {
fixture freshfollowups alpha
local f='Review follow-up of #7' l=' is blocked since 2026-11-19T09:58:00Z: tests failed' r=' has been blocked for 32m (since 2026-11-19T09:58:00Z): tests failed'
printf '%s\n' "Conveyor: alpha: blocked: $f $f; still blocked: $f $f" "alpha: $f (card c1)$l" "alpha: $f (card c2)$l" "alpha: $f (card c1)$r" \
  "alpha: $f (card c2)$r" "alpha: not yet reported: blocked $f (card c1)" "alpha: not yet reported: blocked $f (card c2)" > "$FD/pending/$WAKE"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; echo "{\"blocked\": [{\"card\": \"c2\", \"issue\": 0, \"name\": \"Review follow-up of #7\", \"since\": \"2026-11-19T09:58:00Z\", \"reason\": \"tests failed\"}]}"' fresh
local w; w=$(printf '%s\n' "Conveyor: alpha: blocked: $f; still blocked: $f" "alpha: $f (card c2)$l" "alpha: $f (card c2)$r" "alpha: not yet reported: blocked $f (card c2)")
[ "$(wake)" = "$w" ] \
  || fail "for a wake of follow-ups c1 and c2 of #7 (each blocked, still blocked and not yet reported) and health holding c2 alone blocked, pending_fresh did not keep c2's lines and name alone: $(wake)"
local out; out=$(bash -c '. "$1/lib.sh" && pending_run "$2"' _ "$SRC" "$T/ack")
[ "$out" = "$w" ] || fail "for the kept wake of follow-up c2 of #7 blocked, pending_run did not relay it: $out"
}

# pending_run <ack> <checked> holds back a wake with an idle line that <checked> (idle-fresh.sh's list) does not name,
# by the idle line's text $IDLETEXT, which waiter.sh reads at its start from idle.py (idle-fresh.sh --text), as
# lib/reidle.sh is gone. Bugs caught: a text read wrong or not at all relayed an unchecked idle wake (the Foreman told
# a project was idle with no fresh read) or held back every wake; and with no text (empty IDLETEXT), a wake relayed as
# if none were idle: then every wake waits, and none is listed as relayed.
t_runidletext() {
fixture runidletext alpha
local it out rc p=$FD/pending/20261119T100 run='. "$1/lib.sh" && IDLETEXT=$4 pending_run "$2" "$3"'
it=$(bash "$SRC/idle-fresh.sh" --text) && [ -n "$it" ] || fail "idle-fresh.sh --text gave no idle text"
printf '%s\n' 'Alert: disk low' > "${p}000Z-1-a.wake"
printf '%s\n' 'Conveyor: alpha: idle' "alpha: $it" > "${p}100Z-1-b.wake"
printf '%s\n' 'Conveyor: alpha: idle' "alpha: $it" > "${p}200Z-1-c.wake"
out=$(bash -c "$run" _ "$SRC" "$T/ack" "${p}200Z-1-c.wake" "$it")
[ "$out" = $'Alert: disk low\nConveyor: alpha: idle\nalpha: '"$it" ] && [ "$(cat "$T/ack")" = "${p}000Z-1-a.wake"$'\n'"${p}200Z-1-c.wake" ] \
  || fail "for an alert wake, an idle wake not checked (b) and one checked (c), pending_run relayed [$out] and listed [$(cat "$T/ack")], not the alert and c"
: > "$T/ack" || fail "the ack file was not emptied"
out=$(bash -c "$run" _ "$SRC" "$T/ack" "" ""); rc=$?
[ "$rc" != 0 ] && [ -z "$out" ] && [ ! -s "$T/ack" ] \
  || fail "with an empty IDLETEXT, pending_run ended $rc, relayed [$out] and listed [$(cat "$T/ack")]: not every wake held back"
}

# Bug caught (issue 1659): the waiter counted the wakes pending_fresh took out by a list of the pending files made
# before it, so a watcher's wake put while pending_fresh read health (a watcher of several projects puts one a project)
# was taken out uncounted, and the watcher's exit 0 after it counted toward WATCHER DOWN. Here health's read puts #9's
# wake: both wakes go, and PENDING_DROPPED counts both.
t_freshcount() {
fixture freshcount alpha
printf '%s\n' 'Conveyor: alpha: blocked: #7' 'alpha: #7 is blocked since 2026-11-19T09:58:00Z: tests failed' > "$FD/pending/$WAKE"
local n; n=$(CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; printf "%s\n" "Conveyor: alpha: blocked: #9" "alpha: #9 is blocked since 2026-11-19T09:59:00Z: tests failed" > "$CONVEYOR_FOREMAN_DIR/pending/20261119T100100Z-2-b.wake"; echo "{\"blocked\": []}"' \
  bash -c '. "$1/lib.sh" && pending_fresh; echo "$PENDING_DROPPED"' _ "$SRC")
[ "$n" = 2 ] && ! compgen -G "$FD/pending/*.wake" > /dev/null \
  || fail "for a wake of #7 blocked pending and one of #9 blocked put while health (nothing blocked) was read, pending_fresh did not take out both and count 2 (counted '$n'; left: $(ls "$FD/pending"))"
}

# Bug caught (issue 1752): pending_fresh read only health's blocked list, so a wake that said #7 "needs the owner's yes"
# stayed after the owner answered and #7 was retried (health holds it no longer waiting), and the Foreman was woken about
# a block `foreman status` no longer showed. #7 retried goes, with its ref out of the first line; #8, still waiting
# since the time its line names, stays.
t_freshwaiting() {
fixture freshwaiting alpha
printf '%s\n' "Conveyor: alpha: needs the owner's yes: #7 #8" "alpha: #7 needs the owner's yes since 2026-11-19T09:58:00Z: needs a yes" \
  "alpha: #8 needs the owner's yes since 2026-11-19T09:59:00Z: needs a yes too" > "$FD/pending/$WAKE"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; echo "{\"blocked\": [], \"waiting\": [{\"card\": \"c8\", \"issue\": 8, \"since\": \"2026-11-19T09:59:00Z\", \"reason\": \"needs a yes too\"}]}"' fresh
local want=$'Conveyor: alpha: needs the owner\'s yes: #8\nalpha: #8 needs the owner\'s yes since 2026-11-19T09:59:00Z: needs a yes too'
[ "$(wake)" = "$want" ] || fail "for a wake of #7 and #8 needing the owner's yes and a health holding #8 alone waiting, pending_fresh did not take out #7 alone: $(wake)"
}

# Bug caught (review of issue 1752): the reason of a needs-the-yes line went through the strip of a trailing
# "(as of HH:MMZ)" that a blocked line's reason gets from the watcher, so a live approval whose own reason ends so
# no longer matched health's waiting reason and its wake was dropped. #7 still waiting with such a reason stays whole.
t_freshwaitingasof() {
fixture freshwaitingasof alpha
printf '%s\n' "Conveyor: alpha: needs the owner's yes: #7" "alpha: #7 needs the owner's yes since 2026-11-19T09:58:00Z: USER-VISIBLE: yes: Staff see the last sync time (as of 09:59Z)" > "$FD/pending/$WAKE"
local before; before=$(wake)
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = health ] || exit 3; echo "{\"blocked\": [], \"waiting\": [{\"card\": \"c7\", \"issue\": 7, \"since\": \"2026-11-19T09:58:00Z\", \"reason\": \"USER-VISIBLE: yes: Staff see the last sync time (as of 09:59Z)\"}]}"' fresh
[ "$(wake)" = "$before" ] || fail "for a wake of #7 needing the owner's yes with a reason ending in (as of 09:59Z) and a health holding #7 waiting with that reason, pending_fresh changed the wake: $(wake)"
}

# Bug caught (issue 1856): the alerts watcher put "Question waiting on the owner over 1 h" while a picker stayed open
# over an hour, and the stop at the end of the turn relayed it after the owner had answered it in that picker. A wake of
# d1, answered since, is removed and counted; in a wake of d1 and d2, d2 is still open and stays alone. d1's answer
# (10:30) comes after both wakes were put (09:59, 10:00), so a filter that drops only questions answered before their
# wake keeps both of d1's lines and fails this case.
Q='Alert: Question waiting on the owner over 1 h: beta: '
t_freshquestion() {
fixture freshquestion beta
mkdir -p "$T/beta/.git" "$T/beta/.claude/metrics"
jq -cn '{id: "d1", question: "Approve", askedAt: "2026-01-01T00:00:00Z", answeredAt: null, answer: null, proposedDefault: "yes", source: "s"},
  {id: "d1", question: "Approve", askedAt: "2026-01-01T00:00:00Z", answeredAt: "2026-11-19T10:30:00Z", answer: "yes", proposedDefault: "yes", source: "s"},
  {id: "d2", question: "Merge", askedAt: "2026-01-01T00:00:00Z", answeredAt: null, answer: null, proposedDefault: "yes", source: "s"}' \
  > "$T/beta/.claude/metrics/decisions.jsonl"
printf '%s\n' "${Q}Approve. Action: the owner answers the question" > "$FD/pending/20261119T095900Z-1-a.wake"
printf '%s\n' "${Q}Approve. Action: the owner answers the question" "${Q}Merge. Action: the owner answers the question" > "$FD/pending/$WAKE"
local n; n=$(CONVEYOR_MAIN=$T/beta bash -c '. "$1/lib.sh" && pending_fresh; echo "$PENDING_DROPPED"' _ "$SRC")
[ "$n" = 1 ] && [ ! -e "$FD/pending/20261119T095900Z-1-a.wake" ] && [ "$(wake)" = "${Q}Merge. Action: the owner answers the question" ] \
  || fail "for a wake of answered d1 and a wake of d1 and open d2 (ledger: $(jq -c '[.id, .answeredAt]' "$T/beta/.claude/metrics/decisions.jsonl" | paste -sd' ' -)), pending_fresh did not remove the first, count 1 and leave d2 alone (counted '$n'; left: $(ls "$FD/pending"); wake: $(wake))"
}

# Bug caught: a ledger that does not read holds no open decision, so the check of issue 1856 took every one of its
# project's question lines out as answered. Such a project keeps its lines.
t_freshquestionunread() {
fixture freshquestionunread beta
mkdir -p "$T/beta/.git" "$T/beta/.claude/metrics"
echo '{broken' > "$T/beta/.claude/metrics/decisions.jsonl"
printf '%s\n' "${Q}Approve. Action: the owner answers the question" > "$FD/pending/$WAKE"
local before; before=$(wake)
CONVEYOR_MAIN=$T/beta fresh
[ "$(wake)" = "$before" ] || fail "for a wake of beta's question and beta's ledger '{broken', pending_fresh changed the wake: '$(wake)'"
}

# Bug caught: a flaky push wake that waited through a /restart was relayed with "held for the owner: #102" after the
# owner released #102, and the watcher's key (the push time) stopped any later correction. pending_fresh says the
# line's issues as the control record (`conveyor.sh control`) holds them now: #102 released is a flaky issue, #103
# still held stays held. A wake of an older push (#90), which health's pushFlaky no longer gives (a newer push, or a
# day old), is said again too: #90 released. A line whose issues are not its first line's (#90 against #91) keeps it.
t_freshflaky() {
fixture freshflaky alpha
local fl='alpha: push went on: the pre-push hook failed naming lib/a.test.sh, flaky: passed alone' old=$FD/pending/20261119T090000Z-1-a.wake odd=$FD/pending/20261119T080000Z-1-a.wake
printf '%s\n' 'Conveyor: alpha: push flaky: #101 #102 #103' "$fl; flaky issue: #101; held for the owner: #102, #103" > "$FD/pending/$WAKE"
printf '%s\n' 'Conveyor: alpha: push flaky: #90' "$fl; held for the owner: #90" > "$old"
printf '%s\n' 'Conveyor: alpha: push flaky: #91' "$fl; held for the owner: #90" > "$odd"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = control ] || exit 3; echo "{\"mode\": \"run\", \"held\": [103, 500]}"' fresh
[ "$(wake)" = "$(printf '%s\n' 'Conveyor: alpha: push flaky: #101 #102 #103' "$fl; flaky issue: #101, #102; held for the owner: #103")" ] \
  || fail "for a wake of #102 and #103 held and a control record holding [103, 500], pending_fresh left: $(wake)"
[ "$(cat "$old")" = "$(printf '%s\n' 'Conveyor: alpha: push flaky: #90' "$fl; flaky issue: #90")" ] \
  || fail "for a wake of an older push (#90 held) and a control record holding [103, 500], pending_fresh left: $(cat "$old")"
[ "$(cat "$odd")" = "$(printf '%s\n' 'Conveyor: alpha: push flaky: #91' "$fl; held for the owner: #90")" ] \
  || fail "for a wake whose first line names #91 and whose line holds #90, pending_fresh changed it: $(cat "$odd")"
}

# Bug caught: a release of the last held issue must be said too (a control record holding none, []). And the watcher
# cuts the line to 240 characters, which clips "#2001" to "#200": the issues are read from the first line, so the
# released #2001 is said as a flaky issue, not compared as #200 and kept held.
t_freshflakylast() {
fixture freshflakylast alpha
local fl='alpha: push went on: the pre-push hook failed naming lib/a.test.sh, flaky: passed alone' long cut
printf '%s\n' 'Conveyor: alpha: push flaky: #101 #102 #103' "$fl; flaky issue: #101; held for the owner: #102, #103" > "$FD/pending/$WAKE"
long="push went on: the pre-push hook failed naming lib/$(printf 'a%.0s' {1..135}).test.sh, flaky: passed alone"
cut="alpha: $long; held for the owner: #2001"; cut=${cut:0:247}
[ "${cut: -4}" = '#200' ] || fail "the setup's cut line does not end in #200: $cut"
printf '%s\n' 'Conveyor: alpha: push flaky: #2001' "$cut" > "$FD/pending/20261119T090000Z-1-a.wake"
CONVEYOR_FOREMAN_ASK='[ "$CONVEYOR_CMD" = control ] || exit 3; echo "{\"mode\": \"run\", \"held\": []}"' fresh
[ "$(wake)" = "$(printf '%s\n' 'Conveyor: alpha: push flaky: #101 #102 #103' "$fl; flaky issue: #101, #102, #103")" ] \
  || fail "for a wake of #102 and #103 held and a control record holding [], pending_fresh left: $(wake)"
[ "$(cat "$FD/pending/20261119T090000Z-1-a.wake")" = "$(printf '%s\n' 'Conveyor: alpha: push flaky: #2001' "alpha: $long; flaky issue: #2001")" ] \
  || fail "for a wake of #2001 whose line is cut to 'held for the owner: #200' and a control record holding [], pending_fresh left: $(cat "$FD/pending/20261119T090000Z-1-a.wake")"
}

# Bug caught: the line said again was cut to 240 characters, so a release of #2001 that adds "; flaky issue: #2001"
# moved #2002, still held, past the cut: "held for the owner: #200". The line is said whole, and that longer line is said
# again at a later stop, once #2002 is released too.
t_freshflakylong() {
fixture freshflakylong alpha
local head a
head="alpha: push went on: the pre-push hook failed naming lib/$(printf 'a%.0s' {1..126}).test.sh, flaky: passed alone"
printf '%s\n' 'Conveyor: alpha: push flaky: #2001 #2002' "$head; held for the owner: #2001, #2002" > "$FD/pending/$WAKE"
[ "$(sed -n 2p "$FD/pending/$WAKE" | wc -c)" = 247 ] || fail "the setup's line is not the watcher's 239 characters after 'alpha: ': $(wake)"
for a in '[2002]:flaky issue: #2001; held for the owner: #2002' '[]:flaky issue: #2001, #2002'; do
  CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = control ] || exit 3; echo '{\"held\": ${a%%:*}}'" fresh
  [ "$(wake)" = "$(printf '%s\n' 'Conveyor: alpha: push flaky: #2001 #2002' "$head; ${a#*:}")" ] \
    || fail "for a wake of #2001 and #2002 and a control record holding ${a%%:*}, pending_fresh left: $(wake)"
done
}

# Bug caught: a control record it cannot fully read, or a first line of another shape, must not change the line, as
# said held is the safe side. Each of these keeps "held for the owner: #102": a command that fails, a record of no held
# list, a held of strings, a record that is no object, one that is no JSON; and, with a record holding none, a first
# line that names no push flaky issues or names them in another form.
t_freshflakyodd() {
fixture freshflakyodd alpha
local w h l=$'\nalpha: push went on: the pre-push hook failed naming lib/a.test.sh, flaky: passed alone; held for the owner: #102'
for h in 'exit 3' 'echo "{\"mode\": \"run\"}"' 'echo "{\"held\": [\"102\"]}"' 'echo "[]"' 'echo "{broken"'; do
  w="Conveyor: alpha: push flaky: #102$l"; printf '%s\n' "$w" > "$FD/pending/$WAKE"
  CONVEYOR_FOREMAN_ASK=$h fresh
  [ "$(wake)" = "$w" ] || fail "for a wake of #102 held and the control command '$h', pending_fresh changed the wake: $(wake)"
done
for w in "Conveyor: alpha: blocked: #7$l" "Conveyor: alpha: push flaky: #102, x$l" "Conveyor: beta: push flaky: #102$l"; do
  printf '%s\n' "$w" > "$FD/pending/$WAKE"
  CONVEYOR_FOREMAN_ASK='echo "{\"held\": []}"' fresh
  [ "$(wake)" = "$w" ] || fail "for the wake '$w' and a control record holding [], pending_fresh changed the wake: $(wake)"
done
}

cases=(freshnolist freshretrynote freshreminder freshown freshnoissue freshfollowups runidletext freshcount freshwaiting freshwaitingasof freshquestion freshquestionunread freshflaky freshflakylast freshflakylong freshflakyodd)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do ("t_$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
bad=0
for c in "${cases[@]}"; do
  cat "$B/$c.out" >&2
  # A pass prints `ok <case>`, named as its FAIL line names it: the pass the main-red proof reads.
  if [ -e "$B/$c.passed" ]; then echo "ok $c"; else bad=1; [ -s "$B/$c.out" ] || echo "FAIL [$c]: ended with no word" >&2; fi
done
[ "$bad" = 0 ] || exit 1
