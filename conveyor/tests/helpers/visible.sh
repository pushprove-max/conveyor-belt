# SPDX-License-Identifier: Apache-2.0
# Case helpers from visible.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# The visible-change gate of card() on fixture state, with no card run (visiblebefore.test.sh calls it too): visplan
# on <issue> under the control record's rule (yesrule()), the review's USER-VISIBLE answer read as card() reads it,
# then visgate on card c7's staged change in $FXWT (fx_wt), as card() calls them. GATE is the outcome: what visplan
# set, the answer (vis), and rc: visgate's exit, or "unclear" for no clear answer, on which card() blocks before the
# gate. What the gate said is in run.out; its .approvals and .body are beside $FXWT.
visrun() { # <issue json> <review line>...
  printf '%s\n' "${@:2}" > "$FXWT.review"
  ISSUE=$1 fx_in 'c=c7 n=$(jq .number <<<"$ISSUE") wt=$FXWT issue=$ISSUE vrule=on seen=none sect="" nyes=0 heldto="" vmode="" yfile="" ybase="" inh="" ph="" pf="" yesfrom="" err=""
    yesrule || vrule=off
    visplan; vis=$(visible "$wt.review" "$vmode")
    if [ -n "$vis" ]; then visgate; rc=$?; else rc=unclear; fi
    jq -cn --arg seen "$seen" --arg nyes "$nyes" --arg ybase "$ybase" --arg heldto "$heldto" --arg vmode "$vmode" --arg yfile "$yfile" --arg vis "$vis" --arg rc "$rc" --arg err "$err" --arg yesfrom "$yesfrom" \
      "{\$seen, \$nyes, \$ybase, \$heldto, \$vmode, \$yfile, \$vis, \$rc, \$err, \$yesfrom}" > "$T/$CASE/gate.json"'
  [ "$RC" = 0 ] || fail "visplan and visgate could not be run: $(cat "$T/$CASE/run.out")"
  GATE=$(cat "$T/$CASE/gate.json")
}
# The staged change of each gate case but t_visibletooling, after setup: a.txt and the product file web/pay.ts.
paychange() { fx_wt 'echo two >> a.txt; mkdir -p web; echo pay >> web/pay.ts' b.txt base; }
