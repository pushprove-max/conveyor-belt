# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The blocked card with a kept patch and a kept review that the owner orders to land (`retry 7 --land`), shared by
# nobypasses.test.sh and ownerlandport.test.sh.

ownerland_tpl() (
  CASE=${1#"$T/"}
  ckpt after_build
  loop control rules reviewsmin=1 reviewsmax=1 p2followups=batch relnotes=off >/dev/null || fail "could not set the review limit"
  printf '%s\n' '[P2] a.txt:2 second line needs a period' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  # shellcheck disable=SC2016
  fx_in 'record c7 7 review NO-GO "$(jq -cn --arg reason "$(head -1 "$FXWT.review")" --argjson counts "$(counts "$FXWT.review")" "{\"reason\":\$reason,\"counts\":\$counts}")" &&
    block c7 7 "$FXWT" "review 2: the change needs another review after 1 reviews"'
  [ "$RC" = 0 ] && [ -s "$ST/kept/c7/c7.patch" ] || fail "no kept review block: $(cat "$T/$CASE/run.out")"
  ckpt_end
)

ownerlandblock() {
  template ownerland_blocked ownerland_tpl || fail "could not make the kept review checkpoint"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state
  FXWT=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE" && cp -a "$FIXTURE.ownerland_blocked/." "$T/$CASE/" || fail "could not copy the kept review checkpoint"
  caseown
  PATH=$STUB:$PATH
}
