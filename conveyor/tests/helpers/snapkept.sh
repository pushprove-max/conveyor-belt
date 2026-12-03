# SPDX-License-Identifier: Apache-2.0
# Case helpers of snapkept.test.sh and snapfeed.test.sh, kept apart so each case file stays at 600 lines or fewer: the
# fixture of every case and the stubs and waits their cases share.
# shellcheck disable=SC2154 # these helpers read names that the case calling them sets

# A line of the records: <card> <issue> <step> <result> <minute of 2026-11-17T10> [extra json], of the repo
# snapkept_old. Every case file is sourced into one shell (conveyor.test.sh), so the helpers carry the file's name.
snapkept_line() {
  jq -cn --arg c "$1" --argjson i "$2" --arg s "$3" --arg r "$4" --arg t "2026-11-17T10:$5:00Z" --argjson x "${6:-{\}}" \
    '{card: $c, issue: $i, step: $s, time: $t, tokens: {claude: 1, codex: 0}, result: $r, sha: "", reason: "", repo: "snapkept_old"} * $x'
}
# Two issues with cards (one landed with a follow-up, one at its review with a finding the judge declined), a
# retried card and a main-red card, then one snapshot built by the case's build (snaploop, helpers/snapboth.sh) and
# kept: the fixture of every case.
snapkept_setup() {
  setup "[$(issue 1 2026-11-01),$(issue 2 2026-11-02),$(issue 3 2026-11-03)]"; mkdir -p "$ST"
  {
    snapkept_line c1 1 picked ok 00 '{"title": "one"}'
    snapkept_line c1 1 landed ok 01 '{"sha": "abc", "product": false, "followups": [3]}'
    snapkept_line c2 2 picked ok 02 '{"title": "two"}'
    snapkept_line c2 2 review NO-GO 03 '{"judge": {"accepted": [{"n": 1, "finding": "P1 kept"}], "declined": [{"n": 2, "finding": "P2 not so"}]}}'
    snapkept_line c3 0 picked ok 04 '{"mainRed": "abcdef0123456789", "title": "red"}'
  } > "$ST/cards.jsonl"
  { snapkept_line c0 2 picked ok 00 '{"title": "two"}'; snapkept_line c0 2 blocked blocked 01 '{"reason": "brief: failed"}'; } > "$ST/retried.jsonl"
  echo '{"by": "judge", "card": "c2", "issue": 2, "finding": "P2 not so", "time": "2026-11-17T10:05:00Z"}' > "$ST/declined.jsonl"
  snaploop snapshot --fresh > /dev/null || fail "the first snapshot exited non-zero"
  [ -s "$ST/snapshot.json" ] || fail "the first snapshot was not kept: $(ls "$ST")"
}
# Every input of the kept snapshot dated in 2000, and the kept snapshot itself <s> seconds old: none changed since.
# Its build-start file (snapshot.json.at) is dated the same, as a build that ended leaves it (snapkept_building).
# GitHub's answers (snapgh/at) too: asked after the kept snapshot's build began, they are taken for a build to come.
# Its build counted each card's lines of the records as they are now (snapshot.json.records, snapkeep): a line a case
# wrote into them before this is one the kept snapshot holds.
snapkept_quiet() { # <s>
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - $1))
  touch -c -t 200001010000 "$ST/cards.jsonl" "$ST/retried.jsonl" "$ST/control.json" "$ST/snapgh/at" && mkdir -p "$T/$CASE/cards" && touch -t 200001010000 "$T/$CASE/cards" \
    && touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" \
    && jq -r .card "$ST/cards.jsonl" | sort | uniq -c | awk '{ print $1 "\t" $2 }' > "$ST/snapshot.json.records" || fail "the fixture's times could not be set"
}
# A new record line, of a card no earlier line names.
snapkept_new() { snapkept_line c9 3 picked ok 06 '{"title": "three", "repo": "new"}' >> "$ST/cards.jsonl"; }
# The build's pause hook $T/$CASE/hook: a call run with CONVEYOR_SNAP_HOOK=$T/$CASE/hook, and each writer it starts,
# runs <shell> at the pause point copied of each build (snaphook(), lib/views.sh), just after the build read its copy
# of the card records; the other points go on at once. Each build runs it once, whichever build (snapshot(),
# lib/snapshot.sh, or pylib.snapshot, which is given the hook as its fact snaphook) the call makes.
snapkept_hook() { # <shell>
  # shellcheck disable=SC2016 # the hook's own argument
  printf '#!/usr/bin/env bash\n[ "$1" != copied ] || { %s; }\n' "$1" > "$T/$CASE/hook" && chmod +x "$T/$CASE/hook" || fail "the hook could not be written"
}
# The writers a reader starts in the background, waited for with no poll: a reader run with `7> $T/$CASE/<name>.pipe`
# hands that write end to its writer (which keeps each descriptor of the reader but LOGFD and 8), and snapkept_ended
# <name> reads the pipe to its end of file, which comes once every process that held it ended. snapkept_pipe <name>
# makes the pipe and keeps its read end open, so a reader's open of it does not block.
declare -gA SNAPKEPT_END=()
snapkept_pipe() { # <name>
  local p=$T/$CASE/$1.pipe rw r
  rm -f "$p" && mkfifo "$p" && exec {rw}<> "$p" && exec {r}< "$p" && exec {rw}>&- || fail "the pipe $p could not be opened"
  SNAPKEPT_END[$1]=$r
}
snapkept_ended() { # <name>
  local r=${SNAPKEPT_END[$1]} rc
  timeout "${WAIT_CEILING:-120}" cat <&"$r" > /dev/null; rc=$?; exec {r}<&-
  [ "$rc" = 0 ] || fail "a writer given the pipe $1 had not ended after ${WAIT_CEILING:-120} s (exit $rc)"
}
# Shell text for a stub: its first run signals <event>_held and waits until the case signals <event>_go (ev_signal), 60 s
# at most; a later run goes on at once. Each pipe is opened read-write, so neither open waits for the other side.
snapkept_hold() { # <event>
  local evp h g; ev_pipe "$1_held" && h=$evp && ev_pipe "$1_go" && g=$evp || fail "the pipes of $1 could not be made"
  printf "! mkdir '%s' 2> /dev/null || { exec 3<> '%s' 4<> '%s'; echo held >&3; read -r -t 60 -u 4 _; }" "$T/$CASE/$1.first" "$h" "$g"
}
# Once the writers given the pipe <name> ended: no build is under way and the kept snapshot shows c9. A build is under
# way from the time it dates snapshot.json.at (snapkeep) to the rename that dates the kept snapshot the same. Bug
# (#1242): this wait took the kept lock to see that no writer held it, and a writer that found the lock taken by the
# wait ended unbuilt (it takes any holder for a writer that builds next), so no snapshot with c9 came under load. No
# look takes the lock.
snapkept_building() { [ "$ST/snapshot.json.at" -nt "$ST/snapshot.json" ]; }
snapkept_built() { # <name>
  snapkept_ended "$1"
  ! snapkept_building && jq -e '.belt | map(.card) | index("c9")' "$ST/snapshot.json" > /dev/null 2>&1 \
    || fail "once the writers ended, no snapshot with c9 was in place: $(jq -c '[.belt[].card]' "$ST/snapshot.json" 2>&1)"
}
snapkept_ino() { ls -i "$ST/snapshot.json" | awk '{print $1}'; }
# loop.json as <json>, and it and the pack's folder (an input by its own time, snapinputs) dated in 2000 as the rest
# (snapkept_quiet): the kept snapshot <s> (40) s old, due on the clock alone. Sets the caller's <at>, the second it was aged.
snapkeptidleold() { at=$EPOCHSECONDS; jq -cn "$1" > "$ST/loop.json" && snapkept_quiet "${2:-40}" && touch -t 200001010000 "$ST/loop.json" "$R/.conveyor" || fail "the fixture's times could not be set"; }
# A reader by the case's build (snaploop, helpers/snapboth.sh), and once the writer it started ended (a build it began
# has ended too), whether a reader prints a kept snapshot dated at or after <at>: the writer dated it again or built it
# anew. Bug: this wait asked for an age under 10 s, and the age counts from when a build began. A build that took over
# 10 s (under a release run's load) was too old when it was put in place, and none was due again for 30 s (SNAPOLD), so
# each one after it came too old as well.
snapkeptidlewait() {
  snapkept_pipe writers; CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot < /dev/null > /dev/null 7> "$T/$CASE/writers.pipe" || fail "the reader exited non-zero"
  snapkept_ended writers; CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot < /dev/null | jq -e --argjson at "$at" '(.snapshotAt | fromdate) >= $at' > /dev/null
}
snapkept_says() { # <running> <cards>: a live loop.json, last written at 10:05:30
  jq -cn --argjson p "$$" --argjson r "$1" --argjson c "$2" '{pid: $p, state: "running", building: $r, waiting: 0, running: $r, cards: $c}' > "$ST/loop.json" \
    && TZ=UTC touch -t 202611171005.30 "$ST/loop.json" || fail "loop.json could not be written"
}
# The Board's panels (panels(), .claude/scripts/dashboard_panels.sh) from the snapshot <file> as one record's read, the
# parts beside it (limit, decisions, lanes, Foremen) and the kept Foreman note times (dashboard.sh foreman_notes)
# none: the Board's own jq program, not the page server.
snapkept_board() { # <file>
  ( export HERE=$SRC/../.claude/scripts RUN=$T/$CASE/board OUT=$T/$CASE/board NOW; NOW=$(date +%s)
    iso() { (export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$1"); }
    foreman_notes() { echo '{}'; }
    mkdir -p "$RUN" && . "$HERE/dashboard_panels.sh" || exit 1
    jq -c '{host: "h", local: true, reachable: true, error: null, records: [{repo: "alpha", snap: ., steered: true, repoUrl: null, lastPushAt: null, readAt: .snapshotAt}]}' "$1" > "$RUN/conveyor.json" \
      && echo '{"limit": null}' > "$RUN/limit.json" && echo '{"decisions": null, "unsent": []}' > "$RUN/decisions.json" \
      && echo '{"records": []}' > "$RUN/lanes.json" && echo '{"foremen": null}' > "$RUN/foremen.json" && panels ) 2>&1
}
