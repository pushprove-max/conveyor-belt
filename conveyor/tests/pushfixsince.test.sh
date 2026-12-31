#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of a push's failed file that main, or another fix card, deals with before its own fix card starts
# (issue 4793): redpushdrop() and redprune(), lib/redfix.sh, through the pick (redfix(), pick(), redpick()) and the push
# turn (checkheld()). The fixtures are pushtests.test.sh's (redbatch, batchlanding, pushnow, PUSHTURN), in
# helpers/pushtests.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# The record names no fix card but <card>..., and none was picked beyond those.
onlyfixes() { # [<card>]...
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "picked" and .issue == 0) | .card')" = "$*" ] ||
    fail "expected only the fix cards '$*' (exit $RC): $(st 'select(.step == "picked")') $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}
# The loop's look for a fix card names none, and the pick starts none beyond <card>....
nofix() { # [<card>]...
  fx_in 'cd "$R" && [ -z "$(redfix "")" ] && locked redpick'
  onlyfixes "$@"
}
# origin's main is <commit>: the push ran on it and passed.
pushedto() { # <commit>
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$1" ] || fail "the push did not run on $1: $(cat "$T/$CASE/push.out")"
}
# A fix card of one case of lib/cart.test.js, picked before the push failed the whole file: another case name.
earlierfix() {
  redbatch
  jq --arg s "$l1" '.reds += [{sha: $s, card: "cf", cases: [{case: "lib/cart.test.js: total", file: "lib/cart.test.js", by: "c9", files: ["lib/cart.test.js"], last: ""}]}]' \
    "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "earlier entry"
  fx_in 'record cf 0 picked ok'
  [ "$RC" = 0 ] || fail "earlier fix card: $(cat "$T/$CASE/run.out")"
}

# Bug these catch: a push failed on c2, main repaired the test file, and the pick still made a fix card for c2's failure.
t_pushfixedsince() {
  local tip
  redbatch
  echo 'grep -qx bad lib/cart.js' > "$R/lib/cart.test.js"
  batchlanding repair 3
  nofix
  pushnow "$PUSHTURN"
  pushedto "$tip"
}
# The fix card changed only lib/cart.js. No pick comes between: the push's own look must drop the old failure.
t_pushfixlanded() {
  local tip
  earlierfix
  echo good > "$R/lib/cart.js"
  batchlanding cf 0
  pushnow "$PUSHTURN"
  onlyfixes cf
  pushedto "$tip"
}
# An unrelated landing repairs nothing: dropping the failure for any newer commit would leave the file with no fix card.
t_pushfixunchanged() {
  local c
  redbatch
  batchlanding other 3
  pickbatchfix
  fx_in 'cd "$R" && locked redpick'
  onlyfixes "$c"
}
# Bug it catches: the pick dropped the failure while cf ran. cf closed as already done for its own case, main did not
# move, and nothing was left to repair the rest of the file.
t_pushfixinflight() {
  local c
  earlierfix
  nofix cf
  fx_in 'record cf 0 closed ok && [ "$(redfix "")" = '"$l2"' ] && locked redpick'
  c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the failure got no fix card once cf closed: $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}
# Bug it catches: the failure that waits for cf was still the pick's first choice. redpick() started nothing for it, so
# no queued issue was picked either while cf ran.
t_pushfixqueue() {
  earlierfix
  jq -s . <(issue 7 2026-11-01T00:00:00Z bug P0) > "$STUB/issues.json"
  fx_in 'cd "$R" && locked pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$(st 'select(.step == "picked" and .issue == 7) | .issue')" = 7 ] ||
    fail "the queued issue was not picked: $(cat "$T/$CASE/run.out")"
  onlyfixes cf
}
# Bug it catches: with each landing pushed as it comes, an unrelated landing had the push run again beside cf.
t_pushfixwaits() {
  local tip
  earlierfix
  loop control rules pushbatch=off >/dev/null || fail "batch rule off"
  batchlanding other 3
  expectfixhold
  grep -q 'fix card cf ' "$T/$CASE/push.out" || fail "the hold does not name cf: $(cat "$T/$CASE/push.out")"
  fx_in 'record cf 0 closed ok'
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = "other 3" ] || fail "the push still waits after cf closed: $(cat "$T/$CASE/push.out")"
}
# Bug it catches: cf landed its case of lib/cart.test.js and left another file for the next pick, so its entry no
# longer named lib/cart.test.js and the old push failure got a second fix card. The left file changed in that landing
# too, so the entry then holds no case at all, and a push that ends later on c2 must still find cf's landing.
t_pushfixleft() {
  local tip
  earlierfix
  jq '(.reds[] | select(.card == "cf") | .cases) += [{case: "lib/cart-all.test.js", file: "lib/cart-all.test.js", by: "c9", files: ["lib/cart-all.test.js"], last: "", push: true}]' \
    "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "joined case"
  echo good > "$R/lib/cart.js"
  echo ': changed' >> "$R/lib/cart-all.test.js"
  batchlanding cf 0
  fx_in 'cd "$R" && redpending cf "[{\"name\": \"lib/cart.test.js: total\"}]"'
  [ "$RC" = 0 ] || fail "redpending: $(cat "$T/$CASE/run.out")"
  nofix cf
  fx_in 'cd "$R" && PUSHRED=1 mainredbatch c2 '"$l2"' lib/cart.test.js lib/cart.test.js ""'
  [ "$RC" = 0 ] && jq -e --arg s "$l2" 'any(.reds[]; .sha == $s)' "$ST/mainred.json" >/dev/null ||
    fail "the late failure was not filed: $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
  nofix cf
}
# Bug it catches: a failure an engine before issue 4793 filed has no push mark, so the pick did not check it against main.
t_pushfixunmarked() {
  redbatch
  jq -e 'any(.reds[].cases[]; .push)' "$ST/mainred.json" >/dev/null && jq 'del(.reds[].cases[].push)' "$ST/mainred.json" > "$ST/extra" &&
    mv "$ST/extra" "$ST/mainred.json" || fail "unmark the case"
  echo 'grep -qx bad lib/cart.js' > "$R/lib/cart.test.js"
  batchlanding repair 3
  nofix
}
