#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Fast resolution of Markdown conflicts at landing.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

landfastdocs() { # <before> <after>
  # shellcheck disable=SC2016 # expanded in fx_in
  ACHANGE='echo main > README.md' BCHANGE='echo seven >> a.txt && echo card > README.md' \
    landpass_fixture 'exit 0' 'exit 0' '.' '
      base=$(git rev-parse HEAD)
      judgeon() { :; }
      judgecall() { echo "{\"1\":\"main and card\"}" > "$1.judge"; echo "{\"sec\":1}"; }
      '"$1" "$2" '' "${BSTEP:-cardland}" README.md old
  [ "$(st 'select(.card == "c7" and .step == "fit") | .fitKind')" = judge ] || fail "expected one fast resolution"
}
# A first README conflict skipped the fast resolver and lost the commit that passed Test.
t_landfastdocs() {
  # shellcheck disable=SC2016 # expanded in fx_in
  landfastdocs '' '
      [ "$go" = again ] && testedhere "$wt" && [ "$(passedcommit "$wt")" = "$base" ] &&
        grep -qx "main and card" "$wt/README.md" || exit 12
      # A second clash must reach the rebuild instead of trying the resolver again.
      echo newer > README.md && git commit -qam newer || exit 13
      cardland; [ "$go" = out ] && [[ $t = "rebase onto main conflicts: "* ]]'
}
landfastlast() {
  # shellcheck disable=SC2016 # expanded in fx_in
  local BSTEP='releasewait
    last=1 isfu="" merged="" earlier="" res=NO-GO ended="{\"stop\":\"new-p2\"}"
    printf "%s\n" "[P2] a.txt:7 wrong value" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
    cardland'
  landfastdocs "$@"
}
# A final NO-GO with a P2 skipped the first fast fit and went straight to a port.
t_landfastnogo() {
  # shellcheck disable=SC2016 # expanded in fx_in
  landfastlast '' '[ "$go" = again ] && grep -qx "main and card" "$wt/README.md"'
}
# A GO after a large fast merge dropped the last NO-GO's P2 before filing.
t_landfastnogofile() {
  # shellcheck disable=SC2016 # expanded in fx_in
  landfastlast 'FITLINES=1' '
    [ "$go" = next ] || exit 17
    echo "VERDICT: GO" > "$wt.review"
    res=GO fin="" pass=2 rounds=0 rebased="" tfix="" lfix="" mode="" privfix="" p1fix=""
    afterreview
    [ "$after" = last ] || exit 18
    merged=""
    followups() { grep -Fx "[P2] a.txt:7 wrong value" "$3" > "$STUB/filed" && echo "[]"; }
    cardland
    [ "$go" = landed ] && [ -s "$STUB/filed" ] && [ "$fe" = "{\"stop\":\"new-p2\"}" ]'
}
# A large fit left filing pending even after the new review declined the only outside finding.
t_landfastdeclined() {
  # shellcheck disable=SC2016 # expanded in fx_in
  landfastdocs 'FITLINES=1 res=GO
    echo "VERDICT: GO" > "$FXWT.review"
    echo "{\"finding\":\"[P2] a.txt:7 wrong value\",\"reason\":\"outside\"}" > "$FXWT.outside"' '
    [ "$go" = next ] && [ -s "$wt.outside" ] || exit 15
    jq "{d: [. + {accept:false, outside:false, reason:\"declined\"}]}" "$wt.outside" > "$wt.judge.said" || exit 16
    judgeeffects "$c" "$n" "$wt"
    [ ! -s "$wt.outside" ] && [ -z "$left$dec$fileup" ]'
}
# A large README merge lost its test commit when review replaced the ready file.
t_landfastreview() {
  # shellcheck disable=SC2016 # expanded in fx_in
  landfastdocs 'FITLINES=1 docpass=""' '
    [ "$go" = next ] && [ -s "$wt.fitseen" ] && [ ! -e "$wt.ready" ] || exit 14
    echo "{}" > "$wt.ready"; claimflag() { return 2; }; cardlanding
    testedhere "$wt" && [ "$(passedcommit "$wt")" = "$base" ]'
}
