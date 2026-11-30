#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the withdrawal of the slices of a split that could not be filed whole (splitfile(), splitwithdraw(),
# lib/slices.sh), when the close of some fails. Each case calls the engine function with gh_write replaced; no card runs.
# grownagain, big and GROWN are slices.test.sh's: the runner sources every case file into one shell.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"
# fx_in reads its worktree's .unfixed (FXWT): these cases have no worktree.
# shellcheck disable=SC2034 # read by fx_in (lib.sh)
FXWT=$T/none
# gh_write as GitHub unreachable for each close: the close is logged in $STUB/tried, and fails.
NOCLOSE='gh_write() { [ "$1 $2" != "issue close" ] || { echo "$3" >> "$STUB/tried"; return 1; }; '

# splitfile() files slice 1 as #100101, slice 2 is refused before it is sent (the stub runs no GHGATE), and the close
# of #100101 fails. Bugs caught: the reason said only that slice 2 was not filed, and #100101 stayed open as a slice of
# a split that never was; the exit was 1, as for slices all withdrawn, so the caller built the issue whole beside
# #100101 (2: one may stay open). Only the failed close can give 2 here: slice 2 was never sent.
t_slicewithdrawfile() {
  setup '[]'
  local i='{"number":7,"title":"t","body":"Done when:\n- a\n- b","labels":[],"milestone":null}'
  local sl='[{"title":"s1","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"s2","doneWhen":["b"],"covers":[2],"dependsOn":[]}]'
  fx_in "$NOCLOSE"' [ ! -e "$STUB/one" ] || { echo "HTTP 502"; return 1; }; touch "$STUB/one"; echo https://github.com/o/r/issues/100101; }; '"splitfile c1-7 '$i' '$sl' 0"
  [ "$RC" = 2 ] && [ "$(cat "$STUB/tried" 2>/dev/null)" = 100101 ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'slice 2 was not filed: HTTP 502; Conveyor could not confirm that GitHub closed the slices filed before it (#100101): they may still be open' ] \
    || fail "splitfile c1-7 #7 '$sl', slice 2's create and every close failed: the reason does not say #100101 may still be open (exit $RC, closes tried $(cat "$STUB/tried" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}
# gh_write as GitHub saving the create numbered $LOSTAT (the stub files it) while gh times out and gives no URL; it
# runs splitfile()'s GHGATE first, as gh_write() does just before gh.
LOST='gh_write() { if [ "$1 $2" = "issue create" ]; then echo x >> "$STUB/creates"
    [ "$(wc -l < "$STUB/creates")" -lt "$LOSTAT" ] || { "$GHGATE"; gh "$@" >/dev/null; echo "conveyor: gh timed out" >&2; return 124; }; fi; gh "$@"; }; '
# Slice 2's create times out after GitHub saved it as #100102; #500, slice 2 of another card's split of #7, is open.
# Bug caught: only #100101, whose number came back, was withdrawn, and #100102 stayed open as a slice of a split that
# never was while the caller built #7 whole; or a slice of another card was closed in its place.
t_slicewithdrawlost() {
  setup '[{"number":500,"title":"old","body":"Follow-up of #7: slice 2 of 2. Conveyor card c9-7 split #7 under the rule Split large issues.","labels":[]}]'
  touch "$STUB/list-filed"
  local i='{"number":7,"title":"t","body":"Done when:\n- a\n- b","labels":[],"milestone":null}'
  local sl='[{"title":"s1","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"s2","doneWhen":["b"],"covers":[2],"dependsOn":[]}]'
  fx_in "LOSTAT=2; $LOST splitfile c1-7 '$i' '$sl' 0"
  [ "$RC" = 1 ] && [ "$(sort "$STUB/closed" 2>/dev/null | tr '\n' ' ')" = '100101 100102 ' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'slice 2 was not filed: conveyor: gh timed out' ] \
    || fail "splitfile c1-7 #7 '$sl', slice 2 saved as #100102 and its create timed out: not both slices of c1-7 withdrawn, #500 kept (exit $RC, closed $(cat "$STUB/closed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}
# The same for a grown change's slice (growcheck() files it through splitfile(), its body names the files): slice 1's
# create times out after GitHub saved it as #100101. Bug caught: the grown slice stayed open, the change kept whole.
t_slicewithdrawlostgrown() {
  setup '[]'; touch "$STUB/list-filed"
  local i='{"number":7,"title":"t","body":"Done when:\n- a","labels":[],"milestone":null}'
  local sl='[{"title":"s1","files":["a.sh"],"doneWhen":["a"],"dependsOn":[]}]'
  fx_in "LOSTAT=1; $LOST splitfile c1-7 '$i' '$sl' 0"
  [ "$RC" = 1 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] \
    || fail "splitfile c1-7 #7 '$sl', the grown slice saved as #100101 and its create timed out: it was not withdrawn (exit $RC, closed $(cat "$STUB/closed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}
# Slice 2's create times out, and the open issues cannot be read. Bug caught: the exit was 1, so the caller built #7
# whole while a saved slice 2 may be open (2: one may stay open, and the card is blocked).
t_slicewithdrawlostunread() {
  setup '[]'; touch "$STUB/list-filed"; echo 'exit 1' > "$STUB/list-cmd"
  local i='{"number":7,"title":"t","body":"Done when:\n- a\n- b","labels":[],"milestone":null}'
  local sl='[{"title":"s1","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"s2","doneWhen":["b"],"covers":[2],"dependsOn":[]}]'
  fx_in "LOSTAT=2; $LOST splitfile c1-7 '$i' '$sl' 0"
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'slice 2 was not filed: conveyor: gh timed out; whether GitHub saved slice 2 all the same could not be read: it may be open' ] \
    || fail "splitfile c1-7 #7 '$sl', slice 2's create timed out and gh issue list failed: the exit is not 2 or the reason does not say slice 2 may be open (exit $RC, closed $(cat "$STUB/closed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}
# Slice 2's create times out before GitHub has saved it; the lookup reads the open issues, finds no slice 2, and only
# then does GitHub save it as #100102. Bug caught: a lookup with no match was taken as proof that the create failed, so
# the exit was 1 and splitcheck() or growcheck() built #7 whole beside #100102 (2: it may be open, the card is blocked).
t_slicewithdrawlostlate() {
  setup '[]'; touch "$STUB/list-filed"
  local i='{"number":7,"title":"t","body":"Done when:\n- a\n- b","labels":[],"milestone":null}'
  local sl='[{"title":"s1","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"s2","doneWhen":["b"],"covers":[2],"dependsOn":[]}]'
  fx_in 'gh_write() { if [ "$1 $2" = "issue create" ]; then echo x >> "$STUB/creates"
      [ "$(wc -l < "$STUB/creates")" -lt 2 ] || { "$GHGATE"; local a=("$@"); declare -p a > "$STUB/late"; echo "conveyor: gh timed out" >&2; return 124; }; fi; gh "$@"; }
    eval "real_$(declare -f splitlost)"; splitlost() { real_splitlost "$@"; local r=$?; . "$STUB/late"; gh "${a[@]}" >/dev/null; return "$r"; }; '"splitfile c1-7 '$i' '$sl' 0"
  [ "$RC" = 2 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'slice 2 was not filed: conveyor: gh timed out; no open issue shows slice 2 yet, but GitHub may still save it: it may be open' ] \
    || fail "splitfile c1-7 #7 '$sl', slice 2's create timed out and GitHub saved it as #100102 after the lookup: the exit is not 2 or the reason does not say slice 2 may be open (exit $RC, closed $(cat "$STUB/closed" 2>/dev/null), filed $(jq -sc 'map(.number)' "$STUB/filed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}
# gh_write and splitlost() as in t_slicewithdrawlostlate: the first create times out once sent, and GitHub saves it
# only after the lookup has read the open issues.
LATE='gh_write() { if [ "$1 $2" = "issue create" ]; then "$GHGATE"; local a=("$@"); declare -p a > "$STUB/late"; echo "conveyor: gh timed out" >&2; return 124; fi; gh "$@"; }
    eval "real_$(declare -f splitlost)"; splitlost() { real_splitlost "$@"; local r=$?; . "$STUB/late"; gh "${a[@]}" >/dev/null; return "$r"; }; '
# The same for c7's grown slice (growcheck(), GROWN: src/s1.sh and src/s2.sh), saved late as #100101: c7 is blocked.
# Then the owner sets the rule Off and retries #7 (the real `retry`, which moves c7's lines to the retried records):
# c8 keeps the whole change, and growbeside() blocks it, naming #100101. Bug it catches (review of the late-save fix):
# a grown line with no filed slices (growstop()'s) read as a finished filing, so c8 built src/s1.sh and src/s2.sh
# beside the open #100101.
t_slicewithdrawlostretry() {
  grownagain '' "$LATE"
  [ "$RC" = 1 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101]' ] && [ "$(st 'select(.card == "c7") | .step' | tail -n 1)" = blocked ] \
    || fail "growcheck c7 7, its slice's create timed out and GitHub saved it as #100101 after the lookup: c7 not blocked (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  loop retry 7 > "$STUB/retry.out" 2>&1 && [ -z "$(st 'select(.card == "c7") | .step')" ] || fail "retry 7 failed or left c7's lines in the card records: $(cat "$STUB/retry.out" "$ST/cards.jsonl")"
  # c8's worktree holds the whole change again, as the retry applies c7's kept patch (block() moved c7's worktree).
  FXWT=$T/$CASE/cards/c8; git -C "$R" worktree add -q --detach "$FXWT" && (cd "$FXWT" && eval "$FIVE") && git -C "$FXWT" add -A || fail "c8's change could not be staged"
  fx_in 'growcheck c8 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 1 ] && st 'select(.card == "c8" and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100101 (src/s1.sh, src/s2.sh)' \
    || fail "growcheck c8 7 under Off, after c7 was blocked with #100101 saved late and open: c8 not blocked naming #100101 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}
# With the pack's privacy.mode public, slice 2 quotes a home path, so gh_write() refuses it before gh runs; no open issue
# shows it, and #100101 closes. Bug caught (review E1): a create that failed with no match in the open issues was taken
# as maybe saved, so the exit was 2 and the card was blocked, though Conveyor knew nothing was sent (1: build it whole).
t_slicewithdrawunsent() {
  setup '[]'; touch "$STUB/list-filed"; tune '.privacy.mode = "public"'
  local h=/hom"e"/x i='{"number":7,"title":"t","body":"Done when:\n- a\n- b","labels":[],"milestone":null}'
  local sl='[{"title":"s1","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"s2","doneWhen":["reads '"$h"'/notes"],"covers":[2],"dependsOn":[]}]'
  fx_in "splitfile c1-7 '$i' '$sl' 0"
  [ "$RC" = 1 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101]' ] \
    && [[ $(cat "$T/$CASE/run.out") == 'slice 2 was not filed: conveyor: privacy: nothing posted;'* ]] && ! grep -q 'may be open\|sent to GitHub' "$T/$CASE/run.out" \
    || fail "splitfile c1-7 #7 '$sl', public privacy mode, slice 2 refused before gh ran and #100101 closed: the exit is not 1, #100101 not withdrawn, or the reason says slice 2 may be open (exit $RC, closed $(cat "$STUB/closed" 2>/dev/null), filed $(jq -sc 'map(.number)' "$STUB/filed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}
# splitfile() files three slices #100101 to #100103, then splitplace() fails; the closes of #100101 and #100103 fail
# while #100102 closes. Bug caught (review E2): a reason that names only the last failed close, names the closed
# #100102, or drops the failed numbers when the slices could not be placed leaves an open slice the record does not name;
# an exit of 1, not 2, let the caller build the issue whole beside the slices that may stay open.
t_slicewithdrawplace() {
  setup '[]'
  local i='{"number":7,"title":"t","body":"Done when:\n- a\n- b\n- c","labels":[],"milestone":null}'
  local sl='[{"title":"s1","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"s2","doneWhen":["b"],"covers":[2],"dependsOn":[]},{"title":"s3","doneWhen":["c"],"covers":[3],"dependsOn":[]}]'
  fx_in 'gh_write() { [ "$1 $2" != "issue close" ] || { echo "$3" >> "$STUB/tried"; [ "$3" = 100102 ]; return; }
      echo x >> "$STUB/made"; echo "https://github.com/o/r/issues/10010$(wc -l < "$STUB/made" | tr -d " ")"; }
    splitplace() { return 1; }; '"splitfile c1-7 '$i' '$sl' 0"
  [ "$RC" = 2 ] && [ "$(tr '\n' ' ' < "$STUB/tried")" = '100101 100102 100103 ' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'the control record could not be read or written, so the slices could not be held or queued as their issue is; Conveyor could not confirm that GitHub closed the slices filed (#100101, #100103): they may still be open' ] \
    || fail "splitfile c1-7 #7 '$sl', splitplace failed and the closes of 100101 and 100103 failed: the reason does not name both (exit $RC, closes tried $(cat "$STUB/tried" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}
