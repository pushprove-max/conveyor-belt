#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the pick (splitwait, jq/upnext.jq) after a card finished or ended the plan of a split that an earlier
# card stopped filing (splitmade(), lib/slices.sh). What must stay true: a slice that the split's records do not keep
# (withdrawn) is never picked from an issue list read before its close, and a kept slice waits on a slice filed in its
# dependency's place only while the issue read is older than the split line: a later edit of the slice (the owner's
# `control depends <slice> remove`) is the slice's own. The fixtures (slices, big, SPLIT2) are slices.test.sh's and
# the stops (killatfile, stopline, restart, splitline) splitresume.test.sh's, each in its helpers/ file,
# which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitresume.sh"

# Three slices: slice 2 depends on slice 1, slice 3 on none.
SPLIT3='{"verdict":"split","why":"three parts","slices":[{"title":"part one","doneWhen":["one done"],"covers":[1]},{"title":"part two","doneWhen":["two done"],"covers":[2],"dependsOn":[1]},{"title":"part three","doneWhen":["three done"],"covers":[3]}]}'

# Card c6 files #100101 and #100102 of a three-slice split and is killed as it files slice 3; the owner closes #100101
# as not planned. c7-7 files #100103 in its place, makes #100102 wait on it, and GitHub saves slice 3 (#100104) though
# its create fails, so c7-7 withdraws #100103, #100102 and #100104 and records the split, resumed from c6, with no
# filed. Bug caught (review): that split line counted as c6's plan recorded, so a pick that read the issues before the
# withdrawal (and after the close) started #100102 from it, its one dependency #100101 closed. Here the pick and the
# Board both hold #100102 by the split, and the pick does not start it.
t_splitresumekeptwithdrawn() {
  local stale held='"the split of #7 by card c6, whose records do not keep this slice"'
  slices on "$SPLIT3" "[$(big 7)]"; : > "$STUB/list-filed"
  killatfile 2
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; splitcheck c6 7'
  [ -e "$STUB/killed" ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] || fail "card c6 was not stopped as it filed slice 3 (exit $RC): $(cat "$STUB/filed" 2>/dev/null)"
  restart
  echo 100101 >> "$STUB/closed"
  # The open issues as the loop read them after the owner closed #100101 and before c7-7 ran: #100102 alone, its one
  # Depends on: line #100101, closed. Each is opened by the owner (the pick holds a stub's, with no author).
  stale=$(jq -sc 'map(select(.number != 100101) | . + {authorAssociation: "OWNER"})' "$STUB/filed")
  # stub: GitHub saves slice 3 once, as c7-7 files it after #100103, and gh fails with no URL.
  printf '%s\n' '[ -e "$STUB/refused" ] || [ "$(cat "$STUB/filed" 2>/dev/null | wc -l | tr -d " ")" != 3 ] || { touch "$STUB/refused"; "$0" issue create "$@" > /dev/null; exit 1; }' > "$STUB/create-cmd"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(splitline)" = '[null,null,"c6"]' ] && [ "$(sort "$STUB/closed" | tr '\n' ' ')" = '100101 100102 100103 100104 ' ] \
    || fail "splitcheck c7-7 7 did not withdraw #100103, the kept #100102 and the saved #100104 and record c6's split with no filed (exit $RC): $(splitline) closed $(sort "$STUB/closed" | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  # The pick's records (recs, olds) and the Board's (their HEALTHLINE summaries, as snapshot() gives them: UPREC, UPOLD).
  fx_in "upnext '$stale' '' all | jq -c 'map([.number, .rule]) | sort'; recs | jq -cR \"\$HEALTHLINE\" > '$T/$CASE/hrec'; olds | jq -cR \"\$HEALTHLINE\" > '$T/$CASE/hold'
    UPREC='$T/$CASE/hrec' UPOLD='$T/$CASE/hold' upnext '$stale' '' all | jq -c 'map([.number, .rule]) | sort'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[[100102,$held]]"$'\n'"[[100102,$held]]" ] \
    || fail "upnext of $stale (pick, then Board), read before c7-7 withdrew the slices, does not hold #100102 by the split (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in "ONLY='[100102]' locked pick '' '' '$stale'"
  [ "$RC" = 0 ] && [ -z "$(st 'select(.step == "picked") | .issue')" ] \
    || fail "pick of #100102 with $stale, read before c7-7 withdrew it, started it (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.step == "picked") | .issue')"
}

# Card c6 files #100101 and #100102 and is killed at its split line; the owner closes #100101 as not planned, and c7-7
# files #100103 in its place, makes #100102 wait on it and records the split. Then the owner takes that dependency off
# (`control depends 100102 remove 100103`). Bug caught (review): the split line still named #100103 for #100102, so
# the pick held #100102 until someone wrote the line back, even after #100103 landed. An issue read begun after the
# split line's second (readAt) offers #100102 with no wait; the same body read in that second is still held.
t_splitresumekeptremoved() {
  local t held='"the split that a later card finished, until this issue'"'"'s Depends on: lines name #100103"'
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100103,100102],null,"c6"]' ] || fail "splitcheck c7-7 7 did not finish c6's plan (exit $RC): $(cat "$T/$CASE/run.out")"
  loop control depends 100102 remove 100103 > "$T/$CASE/dep.out" 2>&1 \
    && [ "$(jq -r 'select(.number == 100102) | .body | split("\n") | map(select(startswith("Depends on:"))) | join("|")' "$STUB/filed")" = 'Depends on: #100101' ] \
    || fail "control depends 100102 remove 100103 did not take #100103 off #100102: $(cat "$T/$CASE/dep.out") $(jq -r 'select(.number == 100102) | .body' "$STUB/filed")"
  # The open issues as a pick reads them (openissues(), from the gh stub; #100101, closed, taken out), that read begun
  # (CONVEYOR_NOW) the second after c7-7's split line, then in that line's own second, and the first with no readAt
  # (a list not from openissues()). The same body each time: only when the read began says whether it is newer than
  # c7-7's edit. Bug caught (review): GitHub's updatedAt in the line's second came from the owner's edit or from an
  # earlier one, and was read either way.
  t=$(st 'select(.step == "split" and .card == "c7-7") | .time')
  fx_in 'for d in 1 0; do CONVEYOR_NOW=$(jq -n --arg t "$t" --argjson d "$d" '"'"'$t | fromdate + $d'"'"') openissues "$FIELDS" \
      | jq -c '"'"'map(select(.number != 100101))'"'"' > "$T/$CASE/read$d" || exit 1; done
    jq -c '"'"'map(del(.readAt))'"'"' "$T/$CASE/read1" > "$T/$CASE/readnone" || exit 1
    for f in read1 read0 readnone; do upnext "$(cat "$T/$CASE/$f")" "" all | jq -c '"'"'map([.number, .waits, .rule]) | sort'"'"' || exit 1; done'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[100102,[],null],[100103,[],null]]'$'\n'"[[100102,[],$held],[100103,[],null]]"$'\n'"[[100102,[],$held],[100103,[],null]]" ] \
    || fail "upnext of the open issues read after control depends 100102 remove 100103 ($(cat "$T/$CASE/read1" 2>/dev/null)), begun the second after c7-7's split line ($t), does not offer #100102 with no wait, or begun in that second or with no readAt does not hold it (exit $RC): $(cat "$T/$CASE/run.out")"
}

# openissues() stamps readAt when the read began, which t_splitresumekeptremoved's fixed clock cannot tell from when it
# ended. Bug caught: a stamp taken after the GitHub calls made a read begun before a split line look newer than it, so
# the pick offered a slice the split still held. On the real clock, gh's list notes the second it starts and returns in
# a later one (a wait on the clock: no event marks the turn of a second); readAt is no later than that start. The
# clock's value does not change the result, so a kept pass stays true.
t_splitresumekeptreadat() {
  setup "[$(issue 7 2026-01-01)]"
  # stub: the shared gh stub's list runs this first; it returns only once the second it started in has passed.
  printf '%s\n' 's=$EPOCHSECONDS; echo "$s" > "$STUB/liststart"; while [ "$EPOCHSECONDS" = "$s" ]; do :; done' > "$STUB/list-cmd"
  fx_in 'unset CONVEYOR_NOW; openissues number | jq -r ".[0].readAt"'
  [ "$RC" = 0 ] && [ -s "$STUB/liststart" ] \
    && jq -en --arg r "$(cat "$T/$CASE/run.out")" --argjson s "$(cat "$STUB/liststart")" '$r | fromdate <= $s' > /dev/null \
    || fail "openissues number, its gh list started at $(cat "$STUB/liststart" 2>/dev/null) and ended a second later, stamped readAt after that start (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals list hdc0a3095dccb, its review E1): the pick read fences with a parser of its own
# (ownlines, jq/upnext.jq), so a ~~~ line inside a ``` block ended it, and a fence after a list marker (`- ~~~`) opened
# none: the slice note the owner quoted in either block was read as #5's own, and the pick held #5 as a slice of #2
# whose records do not keep it (that card's split line keeps #9 alone). The pick now reads the one fence reader
# (pylib/fences.py, through ownbodied(), lib/grow.sh).
t_splitwaitfence() {
  local c=c20261101T000000-x-2 b n
  n="Follow-up of #2: slice 1 of 2. Conveyor card $c split #2."
  b=$'Notes on an old split:\n```\n~~~\n'"$n"$'\n```\n- ~~~\n  '"$n"$'\n  ~~~\nDo it.'
  setup "[$(issue 5 2026-01-01 | jq -c --arg b "$b" '.body = $b')]"
  mkdir -p "$ST" && jq -cn --arg c "$c" '{card: $c, issue: 2, step: "split", time: "2026-11-01T00:00:00Z", split: {filed: [9]}}' >> "$ST/cards.jsonl"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map([.number, .rule])"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[5,null]]' ] \
    || fail "upnext of #5, whose body quotes a slice note in a \`\`\` block after a ~~~ line and in a list item's ~~~ block ($b), held it or failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
