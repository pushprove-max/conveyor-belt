# SPDX-License-Identifier: Apache-2.0
# Case helpers from judgeminor.test.sh that other case files use too: each file that uses one sources this file.

# Review passes of card c7 as card() runs them (lib/card.sh): cardreview(), then cardfix() for the review line it leaves, <passes>
# times in a row on the one staged change of judging()'s stub build, in the state card() holds at its first review (the engine
# runs with set -u, so each variable afterreview() reads is set). The review session is replaced by one that gives the review in
# $T/$CASE/said (each run is a line of $T/$CASE/reviewruns); the judge (judged()), reusable() and the card's lines are the
# real ones, so what the passes write is what card() writes. A review with no clear verdict blocks in cardreview(), which
# ends the passes. <before>, when given, runs in the engine shell before the passes (a case's change to an engine function there).
jpasses() { # <passes> [<before>]
  FXWT=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE/cards" && git -C "$R" worktree add -q --detach "$FXWT" && (cd "$FXWT" && . "$STUB/build") && git -C "$FXWT" add -A \
    || fail "the card's change could not be staged"
  fx_settings
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" refix="" fixtree="" vmode="" rounds=0 rv=$REVIEW prv="" fixed=0 finend="{}" finrev="" earlier="" rebased="" tfix="" lfix="" privfix="" p1fix="" isfu="" why=""
    from="" vrule=on
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }
    reviewed() { echo run >> "$T/$CASE/reviewruns"; cp "$T/$CASE/said" "$1.review" && echo "{\"model\":\"m\",\"effort\":\"medium\",\"usage\":{\"input\":7,\"output\":1},\"sec\":9}"; }
    '"${2:-}"'
    for pass in $(seq 1 '"$1"'); do go=end; cardreview; [ "$go" != end ] || break; go=end; cardfix; [ -z "$go" ] || break; done'
  [ "$RC" = 0 ] || fail "the review pass of c7 did not run (exit $RC): $(cat "$T/$CASE/run.out")"
}
