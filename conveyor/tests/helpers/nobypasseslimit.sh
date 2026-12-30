# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# Review-limit fixtures shared by the t_limit* cases of nobypasses.test.sh.
# shellcheck disable=SC2034 # the names set here are read by nobypasses.test.sh

. "$(dirname "${BASH_SOURCE[0]}")/review.sh"

onereview() {
  setup "[$(issue 7 2026-01-01)]"
  G=$STUB sandboxstubs
  loop control rules reviewsmin=1 reviewsmax=1 relnotes=off >/dev/null || fail "could not set review rules"
  printf '%s\n' '[P2] a.txt:2 missing period' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  echo "$GO" > "$STUB/review.2"
}

nogo_onereview() {
  ckpt after_nogo
  loop control rules reviewsmin=1 reviewsmax=1 relnotes=off "$@" >/dev/null || fail "could not set review rules"
}

# card()'s locals at pass 1 after a NO-GO review, for direct calls to cardreview()/cardfix()/afterreview()/cardland().
# shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
LIMITSTATE="$FIRSTPASS"' c=c7 n=7 wt=$FXWT br="" sprompt="" rprompt="" rv=$REVIEWHEAD pretold="" from="" mode="" issue=$(jq -c ".[0]" "$STUB/issues.json")
  SEATCARD=$n USDISSUE=$n PICK="" PICKCARD="" PICKSEAT="" PICKSEATS=""
  rounds=0 reviewcount="" atmax="" res=NO-GO fin="" finend="{}" earlyend="" pretfix="" lintfixed="" p2warmed=""
  rland="" tland="" rline="" ended="{}" fixed=0 refix="" fixtree="" ftree="" vrule=on vmode=normal heldto="" vis="no" vfix=""
  kept="" pk="" pt="" ps="" sf="" sk="" parsecheck="" last="" stop="" merged="" yesfrom="" ro="[]" cwaived="" tskip="" mainreason="" fileup="" dec=""
  redbrief() { :; }
  limitreview() {
    local -a lines=("$@")
    pass=2 go=end tb=false
    prereview() { go=""; }
    pretest() { :; }
    judgeon() { return 1; }
    reviewed() {
      printf "%s\n" "${lines[@]}" > "$1.review"
      echo "{}"
    }
    cardreview && [ -z "$go" ] && [ "${rr:-}" != reused ]
  }'
# Finish pass 2 through cardfix() and cardland() so the review line is written
# and deferred-P2 filing and retry-keeping run their real decisions.
# shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
LIMITLAND='cardfix && [ -z "$go" ] && [ "$after" = last ] && [ -n "$last" ] || exit 5
  cmsg=$(cardsubject "$c" "$issue" "$br") || exit 5
  reading() { :; }; caphold() { :; }; poststart() { :; }; cardland'

# Run pass 1 cardfix() on mixedreview() with a stubbed fix session that edits a.txt; extra commands run next in the same engine shell.
mixedfix() { # <extra commands> [rule args...]
  local body=$1; shift
  nogo_onereview "$@"
  mixedreview "$FXWT.review"
  # shellcheck disable=SC2016 # runs inside fx_in with the engine loaded
  fx_in "$LIMITSTATE"'
    session() { printf "%s\n" "$2" > "$STUB/brief"; echo fixed >> "$1/a.txt"; echo "{}"; }
    checked() { record "$1" "$2" "$6" ok "$7"; }
    cardfix && [ "$go" = next ] || exit 3
    '"$body"
}

mixedreview() {
  printf '%s\n' '[P1] a.txt:2 drops the total' '[P2] b.txt:1 missing period' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$1"
}
