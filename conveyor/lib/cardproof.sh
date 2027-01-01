# SPDX-License-Identifier: Apache-2.0
# Post-build proof checks for cardbuild() (lib/card.sh), moved here to keep card.sh under the line limit
# and reused by unmet-only Done-when retries (dwtest=1), which resume straight to mode=review without a build session.
# Reads and sets card()'s locals (c, n, wt, issue, sprompt, more, plan, br, sf, sk, pk, pt, ps, mk, BUGWHY, REDFAILED).
# Returns 0 to continue to review; returns 1 after blocking, closing, or hitting a hung git call.
# When <retry mode> is set (dwtest=1), never launches a build session (redproofFix or the bugproof rebuild):
# any proof failure blocks with BLOCKCLASS='proof check'.
# shellcheck disable=SC2034 # sets card()'s locals read by cardreview() and cardland.sh
cardproof() { # [<retry mode>]
  local m=${1:-build} buildissue=${buildissue:-$issue} bp trc
  [ -z "${1:-}" ] || REDFAILED=''
  if ! jq -e --arg t "$TYPE" 'any(.labels[]?; .name == $t)' <<<"$issue" >/dev/null; then :
  elif sf=$(speedfile "$issue"); then
    speedproof "$c" "$wt" "$issue" "$sf" || { SPEEDCHECKED=$SPEEDCHECK BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$m: $(<"$wt.unfixed")"; return 1; }
    ! cardhung "$c" "$n" "$wt" "$m" || return 1
  elif sf=$(speedfile "$issue" "$OPTIMIZE") || sf=$(speedfile "$issue" "$REWRITE") || sf=$(speedfile "$issue" "$SPLIT"); then
    sk=$OPTREVIEW; optproof "$c" "$wt" "$issue" "$sf" || { SPEEDCHECKED=$SPEEDCHECK BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$m: $(<"$wt.unfixed")"; return 1; }
    ! cardhung "$c" "$n" "$wt" "$m" || return 1
    pt=$(cardgit "$wt" add -A && cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" "$m" || return 1
    ps=$(stabilised "$wt")
  elif sf=$(speedfile "$issue" "$FIXFAILS"); then
    sk=$STEADYREVIEW; steadyproof "$c" "$wt" "$sf" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$m: $(<"$wt.unfixed")"; return 1; }
    ! cardhung "$c" "$n" "$wt" "$m" || return 1
  elif { pk=$WAITFIX sk=$WAITREVIEW; sf=$(speedfile "$issue" "$pk"); } || { pk=$HOLLOWFIX sk=$HOLLOWREVIEW; sf=$(speedfile "$issue" "$pk"); } \
    || { pk=$DELFILE sk=$DELREVIEW; sf=$(speedfile "$issue" "$pk"); } || { sk=$TRIMREVIEW; pk=$TRIMFIX; sf=$(speedfile "$issue" "$pk"); } || { pk=$TRIMBACK; sf=$(speedfile "$issue" "$pk"); } || { pk=$ALONEFIX sk=$ALONEREVIEW; sf=$(alonefile "$issue"); } || { pk='' sk=''; false; }; then
    fixproof "$c" "$wt" "$issue" "$sf" "$pk" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$m: $(<"$wt.unfixed")"; return 1; }
    ! cardhung "$c" "$n" "$wt" "$m" || return 1
    pt=$(cardgit "$wt" add -A && cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" "$m" || return 1
  elif sf=$(speedfile "$issue" "$MAKERUN"); then
    sk=$RUNREVIEW; mk=$sf; runproof "$wt" "$sf" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$m: $(<"$wt.unfixed")"; return 1; }
    ! cardhung "$c" "$n" "$wt" "$m" || return 1
  elif [ "$n" = 0 ]; then
    # A run on main that gave no result for a test file, twice (bugproof.sh bugproof() exit 2), is blocked with that reason: a
    # build session cannot repair the runner. A main-red fix card is proved by main's failing cases (bugproof.sh redproof()):
    # a named failure with the change gets one fix before blocking. A card whose every case passes on main without
    # its change (exit 3) closes as already done, as nochange() closes a card, its change dropped.
    # bugstep() gives what each exit of the check leads to.
    bugproofed "$c" "$wt" "$buildissue"; trc=$(bugstep $?)
    if [ -n "${1:-}" ]; then
      if [ -n "$REDFAILED" ] || [ "$trc" = block ]; then
        BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$m: $(<"$wt.unfixed")"; return 1
      elif [ "$trc" = close ]; then
        greenclose "$c" "$n" "$wt"; return 1
      elif [ "$trc" = build ]; then
        BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$m: $BUGWHY"$'\n'"$(<"$wt.unfixed")"; return 1
      fi
      return 0
    fi
    if [ -n "$REDFAILED" ]; then
      redproofFix || return 1
      bugproofed "$c" "$wt" "$issue"; trc=$(bugstep $?)
    fi
    if [ "$trc" = close ]; then
      greenclose "$c" "$n" "$wt"; return 1
    fi
    [ "$trc" != block ] || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return 1; }
    if [ "$trc" = build ]; then
      began "$c" "$n" build
      redbrief "$c" "$n" "$br"; bp="$sprompt$more"$'\n\n'"${BUGBUILD//'<why>'/"$BUGWHY"}"$'\n'"$(<"$wt.unfixed")"; t=$(buildsession "$c" "$n" "$wt" "$bp$(planbrief "$plan" "$wt")" "$plan") || { block "$c" "$n" "$wt" "build: $t"; return 1; }
      [ "$n" != 0 ] || redbrief "$c" "$n" "$br" # askowner may have added a decision to the card body
      causekept "$wt" "$issue"; checked "$c" "$n" "$wt" "$issue" "$sprompt" build "$(jq -c --arg r "$BUGWHY" '. + {reason: $r}' <<<"$t")" || return 1
      bugproofed "$c" "$wt" "$issue"; trc=$(bugstep $? again)
      [ "$trc" != block ] || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return 1; }
      [ "$trc" != unproved ] || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $BUGWHY"$'\n'"$(<"$wt.unfixed")"; return 1; }
    fi
  fi
  return 0
}
