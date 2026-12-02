#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a Foreman order (a card with no GitHub issue) whose `Depends on: #101` names a slice that a grown
# change's filing closes to replace it (growcheck(), lib/slices.sh: the start line's replaces). growwait() and
# growafter() move the waits of GitHub issues only, so the pick (testpick(), lib/testaction.sh) must read the closed
# slice as filed from its parent, as upnext() does (jq/upnext.jq). Their fixture is testcards.test.sh's nisetup.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# The helpers are named ng*: every case file is sourced into one shell, so a name another file uses would replace its.
# ngorder: a released Foreman order that depends on #101, with #7 open and #101 closed (not in the open issues); its id
# in $NGID. ngstart: the start line of #7's filing that closes #101 (a.sh) and an object-less item (an odd replaces
# entry). nggrown: #7's grown line, which filed #102 (a.sh, in place of #101) and #103 (b.sh, no file of #101).
# ngpick <open issue numbers>: the pick, with those issues open. A line with odd items goes into the records file as
# a hand edit or an older engine left it: the engine's append (state.py append) refuses a field not of its type.
NGP=c20261101T000000-main-7
ngorder() {
  nisetup foremanissues
  local out
  out=$(loop card 'Add a Rules row' $'Make it so.\n\nDepends on: #101' 2>&1) || fail "card with a Depends on line failed: $out"
  NGID=$(jq -r '.cards[0].id' "$(nicards)")
  loop control release "$NGID" > /dev/null || fail "control release $NGID failed"
}
ngstart() { echo "line $NGP 7 start ok '{\"of\":\"file\",\"replaces\":[{\"n\":101,\"files\":[\"a.sh\"]},5]}'"; }
nggrown() { echo "line $NGP 7 grown split '{\"grown\":{\"verdict\":\"split\",\"withdrawn\":[101],\"filed\":[102,103],\"slices\":[{\"files\":[\"a.sh\"]},{\"files\":[\"b.sh\"]}]}}'"; }
ngpick() { fx_in "locked testpick '$(jq -cn '$ARGS.positional | map({number: .})' --jsonargs "$@")'"; }

# Bugs it catches: with #101 closed by #7's grown filing, the order was picked before #7 landed, as the closed slice was
# no wait; then it was picked once #7 landed with #102, filed in place of #101, still open, as the replacement was never
# named. #103 takes no file of #101, so it holds nothing; once #102 closes, the order is picked.
t_nigrownwait() {
  ngorder
  fx_in '{ '"$(ngstart)"' && '"$(nggrown)"'; } >> "$STATE"'; [ "$RC" = 0 ] || fail "the lines of #7's filing could not be written: $(cat "$T/$CASE/run.out")"
  ngpick 7 102 103
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "the pick took the order $NGID (Depends on: #101, closed by #7's grown filing) while #7 is open: $(cat "$T/$CASE/run.out")"
  fx_in 'append "$(line '"$NGP"' 7 landed ok "{\"sha\":\"abc\",\"product\":false}")"'; ngpick 102 103
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "the pick took the order $NGID once #7 landed while #102, filed in place of #101, is open: $(cat "$T/$CASE/run.out")"
  ngpick 103
  [ "$(cat "$T/$CASE/run.out")" = "$NGID 0 false" ] || fail "the pick did not take the order $NGID once #7 landed and #102 closed (#103, of other files, open): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a card `retry` gave back has its start line in the retried lines, not the card records; the pick
# read only the records, so the closed slice was no wait again.
t_nigrownretried() {
  ngorder
  fx_in 'mkdir -p "${RETRIED%/*}" && { '"$(ngstart)"' && '"$(nggrown)"'; } >> "$RETRIED"'; [ "$RC" = 0 ] || fail "the retried lines could not be written: $(cat "$T/$CASE/run.out")"
  ngpick 7
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "the pick took the order $NGID while #7, whose retried start line closed #101, is open: $(cat "$T/$CASE/run.out")"
  fx_in 'append "$(line '"$NGP"' 7 landed ok "{\"sha\":\"abc\",\"product\":false}")"'; ngpick 102
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "the pick took the order $NGID while #102, filed in place of #101 by a retried grown line, is open: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the build host restarted after #7's filing closed #101 and filed #102, before its grown line; the
# next card of #7 (retry) recovered it (growresume(), lib/grow.sh) with a start line that hands #101 on, and no grown
# line. The pick read replacements only from grown lines, so once #7 landed the order started while #102 was open.
# The handed line is as growresume() prints it (slicesgrownedit.test.sh checks that), with odd items beside it: an
# older one with no `to`, one whose `to` holds no number, and a non-object.
t_nigrownresumed() {
  ngorder
  fx_in 'mkdir -p "${RETRIED%/*}" && '"$(ngstart)"' >> "$RETRIED"'; [ "$RC" = 0 ] || fail "the retried start line could not be written: $(cat "$T/$CASE/run.out")"
  fx_in 'line c20261102T000000-main-7 7 start ok '\''{"of":"file","handed":[{"n":101,"files":["a.sh"],"to":[102]},{"n":101,"files":["a.sh"]},{"n":101,"files":["a.sh"],"to":["103",null]},5]}'\'' >> "$STATE"'
  [ "$RC" = 0 ] || fail "the recovering card's start line could not be written: $(cat "$T/$CASE/run.out")"
  fx_in 'append "$(line c20261102T000000-main-7 7 landed ok "{\"sha\":\"abc\",\"product\":false}")"'; ngpick 102 103
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "the pick took the order $NGID once #7 landed while #102, which a recovered filing handed #101 to, is open: $(cat "$T/$CASE/run.out")"
  ngpick 103
  [ "$(cat "$T/$CASE/run.out")" = "$NGID 0 false" ] || fail "the pick did not take the order $NGID once #7 landed and #102 closed (#103, named by no valid handed item, open): $(cat "$T/$CASE/run.out")"
}

# The proof of a review finding: the build host restarted after #7's filing closed #101 and filed #102 (a.sh) and
# #103 (b.sh) in its place, before its grown line; an engine from before `to` was recorded recovered it with a start
# line that hands #101 on with no `to`, and #7 landed. Bug it catches: the pick read no slice for that item, and
# growgone() takes its files as handed, so no later card records one: the order started while #102 was open. The
# open slices are read from their notes (growto(), lib/grow.sh): #102 holds the order; #103 lists no file of #101,
# and #104, a copy of #102's note an outside author opened, holds nothing.
t_nigrownoldhanded() {
  local note="Follow-up of #7: slice %s of 2. Conveyor card $NGP moved this part out of its change for #7.\n\n## The files of that change this slice builds again\n- %s"
  ngorder
  fx_in 'mkdir -p "${RETRIED%/*}" && '"$(ngstart)"' >> "$RETRIED"'; [ "$RC" = 0 ] || fail "the retried start line could not be written: $(cat "$T/$CASE/run.out")"
  fx_in 'append "$(line c20261102T000000-main-7 7 start ok '\''{"of":"file","handed":[{"n":101,"files":["a.sh"]}]}'\'')" && append "$(line c20261102T000000-main-7 7 landed ok "{\"sha\":\"abc\",\"product\":false}")"'
  [ "$RC" = 0 ] || fail "the recovering card's lines could not be written: $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2059 # the note is the format
  jq -n --arg a "$(printf "$note" 1 a.sh)" --arg b "$(printf "$note" 2 b.sh)" \
    '[{number: 102, body: $a, authorAssociation: "OWNER"}, {number: 103, body: $b, authorAssociation: "OWNER"}, {number: 104, body: $a, authorAssociation: "NONE"}]' > "$T/$CASE/open.json" \
    || fail "the open issues could not be written"
  fx_in "locked testpick \"\$(cat '$T/$CASE/open.json')\""
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] || fail "the pick took the order $NGID once #7 landed while #102, filed in place of #101 and named by no to on the old handed line, is open (issues: $(cat "$T/$CASE/open.json")): $(cat "$T/$CASE/run.out")"
  fx_in "locked testpick \"\$(jq -c 'map(select(.number != 102))' '$T/$CASE/open.json')\""
  [ "$(cat "$T/$CASE/run.out")" = "$NGID 0 false" ] || fail "the pick did not take the order $NGID once #102 closed (#103 of b.sh, and #104 opened by an outside author, open): $(cat "$T/$CASE/run.out")"
}
