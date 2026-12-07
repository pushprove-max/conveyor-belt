# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh history`: the lists the snapshot cuts to their newest, whole, as the last snapshot left them, and the card
# origins of the 24 hours and the 7 days (metrics.origins) (history(), lib/snapshot.sh); `conveyor.sh history test <test file>`: the older runs and test edits of one test file, which the
# snapshot leaves out (testolder(), lib/testfiles.sh); `conveyor.sh history donewhen <card id>`: a card's last
# Done-when check item by item, which the snapshot leaves out too (dwdetail(), lib/donewhen.sh); `conveyor.sh history
# excerpts <card id>`: the lines its reviews' findings cite, kept from the reviewed tree, and its step starts with
# their reloadSec (exdetail(), lib/donewhen.sh);
# `conveyor.sh history reviews <card id>`: its reviews' findings, as the judge sorted them, and answers (revdetail(), lib/donewhen.sh);
# `conveyor.sh history records <card id>`, or `conveyor.sh history <card id>`: every record line of the card, oldest first, archived ones too, such as its
# refused landings (land) and fits (fit) (cardlines(), lib/donewhen.sh);
# `conveyor.sh history debug <round>`: one debug run's reports, diffs and Evidence lines against main now
# (tadebugdetail(), lib/testdebug.sh); `conveyor.sh history misses [<card id>]`: the prompt-cache misses of a card's
# steps by cause, or their sums over the last 7 days, with what they cost (missdetail(), lib/claudelast.sh);
# `conveyor.sh history turns [--last <n>]`: the median and p90 seconds of each part of the loop's last turns
# (turnstats(), lib/turns.sh).
# Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/snapshot.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/flaky.sh" || exit 1
. "$HERE/lib/fulltest.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1
. "$HERE/lib/testdebug.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/testrules.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/turns.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/setup.sh" || exit 1
names || exit 1
# A retry copies an archived card's lines to the retried file, its blocked line with the fields MOVETAG (lib/issues.sh)
# adds: each line once, ordered by time. A blocked line and its copy are one line less those fields (RETRYTAGS, lib/lane.sh); the copy, which
# holds when and why the card was given back (retriedAt), is the one kept, else the first.
cardrecords() { # <card>
  cardlines "$1" 2>/dev/null | jq -cRn --arg c "$1" '[inputs | fromjson? | objects | select(.card == $c)] | to_entries
    | group_by(.value | if .step == "blocked" then '"$RETRYTAGS"' else . end | tojson)
    | map(sort_by(.value.retriedAt == null) | .[0]) | sort_by(.value.time, .key)[].value'
}
# `history <card id>` is `history records <card id>`; only a word of a card id's form (CARDIDRE, lib/control.sh).
[ $# = 2 ] && [[ $2 =~ $CARDIDRE ]] && { cardrecords "$2"; exit; }
case $#:${2:-} in
  1:) history ;;
  3:test) testolder "$3" ;;
  3:donewhen) dwdetail "$3" ;;
  3:excerpts) exdetail "$3" ;;
  3:reviews) revdetail "$3" ;;
  3:records) cardrecords "$3" ;;
  3:debug) tadebugdetail "$3" ;;
  2:misses) missdetail ;;
  3:misses) missdetail "$3" ;;
  2:turns) turnstats 100 ;;
  4:turns) [ "$3" = --last ] || { echo "usage: conveyor.sh history turns [--last <n>]" >&2; exit 2; }; turnstats "$4" ;;
  *) echo "usage: conveyor.sh history [<card id> | test <test file> | donewhen <card id> | excerpts <card id> | reviews <card id> | records <card id> | debug <round> | misses [<card id>] | turns [--last <n>]]" >&2; exit 2 ;;
esac
