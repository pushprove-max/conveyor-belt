# SPDX-License-Identifier: Apache-2.0
# Case helpers from batch.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2154 # these helpers read names that the case calling them sets

# Cards (#7, #8, #9) that all change a.txt, a 20-line file, with batches on (the pack's default, 8). Every review is
# a GO. #7 is the first to hold a.txt: the first review of each other card ends only once it does, and #9's only once
# #8 is ready, so #8 became ready before #9. A product check holds #7, once, before its tests until each card named in
# $STUB/ready waits, ready (its own tests passed), at its landing claim, so the batch #7 makes takes them. #7 itself
# becomes ready when its own tests pass at its turn, so it is the last ready of the three. The cards' changes apply
# together, so they would not wait on #7: each other card takes away the patch #7's claim keeps once #7 holds a.txt,
# and waits on it as on a card whose change cannot be read (together()), so #7 is among the cards of the batch it
# makes. With $STUB/overlap the patch stays (t_stackbatch, batchmain.test.sh: the card that waits on #7 is stacked on
# that patch): the cards that wait on #7 are those whose change does not apply with its.
# Each of these waits gives up once the card it waits on is gone (a card that holds its files lands or is blocked, its
# worktree removed): a card that takes another path fails the case rather than hanging it. A card in $STUB/ready not
# yet picked is not gone: the hold waits for it (the hold marks each card it saw, $STUB/seen.<n>). Under load the loop
# can pick #9 after #7 reached its hold, and a hold that went on then made a batch without #9 (#276). So too each
# review's wait (s): a card starts in the background and makes its worktree there, and one with none yet is not gone.
# A live record every second (the pack's default), not the test pack's 0.2 s: a card waiting at its claim, or on the
# card whose batch took it, looks again each `live` seconds, and these cases' cards wait a lot; at 0.2 s those looks
# were 10 to 17% of each case's instructions. The cases wait on what the cards do, not on those seconds.
# #7's review puts the cards in the control record's order list in the order they become ready (#8, #9, #7), unless
# the case set an order of its own: ordered cards never go past each other (claim()), so #8 and #9, ready, wait on #7
# while it holds a.txt in its checks (not in it, a ready card lands first and goes past #7: readyfirst.test.sh), and a
# batch keeps the order they became ready. It is set there, once #7 is picked: ordered cards are picked first. #10
# comes after #7: an ordered #7 would go past an unordered #10 that holds a.txt, and #10 would be reviewed again.
batchsetup() { # <issues json>
  setup "$1"; tune '.landBatch = 8 | .tunables.live = 1'; for i in 1 2 3 4 5 6; do echo "$GO" > "$STUB/review.$i"; done
  seq 20 | sed 1s/1/one/ > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  cat > "$STUB/review-cmd" <<'EOF'
n=${PWD##*-}
[ "$n" != 7 ] || jq -e '.order != []' "$ST/control.json" >/dev/null 2>&1 \
  || { jq -c '.order = [8, 9, 7, 10]' "$ST/control.json" > "$STUB/c.new.7" && mv "$STUB/c.new.7" "$ST/control.json"; }
[ "$n" = 7 ] || [ -e "$STUB/rev.$n" ] || { : > "$STUB/rev.$n"; s=''; while [ -d "$STUB" ]; do jq -e .held ../*-7.claim >/dev/null 2>&1 && break
    if ls -d ../*-7 >/dev/null 2>&1; then s=1; elif [ -n "$s" ]; then break; fi; sleep 0.1; done
  [ -e "$STUB/overlap" ] || rm -f ../*-7.cpatch
  s=''; [ "$n" != 9 ] || while [ -d "$STUB" ]; do jq -e .tested ../*-8.ready >/dev/null 2>&1 && break
    if ls -d ../*-8 >/dev/null 2>&1; then s=1; elif [ -n "$s" ]; then break; fi; sleep 0.1; done; }
EOF
  cat > "$STUB/hold" <<'EOF'
case $PWD in *-7) [ -e "$STUB/held" ] || while [ -d "$STUB" ]; do
  w=1 g=''; for n in $(cat "$STUB/ready"); do
    if ls -d ../*-$n >/dev/null 2>&1; then : > "$STUB/seen.$n"; elif [ -e "$STUB/seen.$n" ]; then g=1; fi
    jq -e .tested ../*-$n.ready >/dev/null 2>&1 && jq -e '.held == false' ../*-$n.claim >/dev/null 2>&1 || w=''; done
  [ -z "$w$g" ] || { : > "$STUB/held"; exit 0; }; sleep 0.1; done ;; esac
EOF
  echo '8 9' > "$STUB/ready"; tune --arg h "$STUB/hold" '.checks = [$h]'
}
cardof() { st "select(.issue == $1 and .step == \"picked\") | .card"; } # <issue>: its card id
batchruns() { grep -c "tests a batch of" <<<"$out"; } # the batch test runs the loop said it made

# The card <issue> that left the batch for its lint: no test failure, one lint fix, then blocked on main as the
# others left it.
lintleft() { # <issue>
  [ -z "$(st "select(.issue == $1 and .step == \"test\" and .result == \"fail\")")" ] || fail "#$1 was told a test failure: $(st "select(.issue == $1 and .step == \"test\")")"
  [ "$(st "select(.issue == $1 and .step == \"fix\") | .reason")" = 'lint: 1 finding(s) of the change on main as it is now' ] \
    || fail "#$1 did not get one lint fix on main: $(st "select(.issue == $1) | \"\(.step) \(.reason)\"" | tr '\n' ,)"
  [ "$(st "select(.issue == $1 and .step == \"blocked\") | .reason" | head -n 1)" = 'lint: 1 findings left after its fix session; nothing landed' ] \
    || fail "#$1 did not block once its lint fix was spent: $(st "select(.issue == $1) | \"\(.step) \(.reason)\"" | tr '\n' ,)"
}
