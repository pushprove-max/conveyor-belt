#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the core state facts of the Card Spine, by direct calls of the engine's command or function (no loop
# run): a hold keeps an issue from the pick and a release gives it back; a refused rule write leaves the control record
# as it was; `control now` goes ahead of the queue; of two ready cards, the one ready first lands first. The slow cases
# that need a real loop stay in control.test.sh and readyfirst.test.sh (the Release Tier).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Two open issues: #5 (P0, older) heads the queue, #6 (P2) comes after it.
cssetup() { setup "$(jq -cs . <(issue 5 2026-01-01 P0) <(issue 6 2026-02-01 P2))"; }
# Sets the caller's p to the issue the loop would pick now (`pick --dry`: drypick(), the loop's own queue, upnext()), or
# nothing. Run in the case's own shell, so a dry pick that fails fails the case and is not read as no pick.
cspick() { p=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST") || fail "pick --dry failed (exit $?)"; }

# Bug: a held issue is picked, or `control release` leaves it out of the pick.
t_corestatehold() {
  cssetup
  loop control hold 5 >/dev/null || fail "control hold 5 was refused"
  local p; cspick; [ "$p" = 6 ] || fail "#5, held, was picked (pick: '$p'), not #6: $(cat "$ST/control.json")"
  loop control release 5 >/dev/null || fail "control release 5 was refused"
  cspick; [ "$p" = 5 ] || fail "#5, released, is not picked first (pick: '$p'): $(cat "$ST/control.json")"
}

# Bug: `control hold` on an issue released before does not hold it again (the release's mark wins), so it is picked.
t_corestaterehold() {
  cssetup
  loop control hold 5 >/dev/null && loop control release 5 >/dev/null && loop control hold 5 >/dev/null \
    || fail "control hold 5, release 5, hold 5 was refused"
  local p; cspick; [ "$p" = 6 ] || fail "#5, held again after its release, was picked (pick: '$p'): $(cat "$ST/control.json")"
}

# Bug: a rule write with a value the rule does not take is saved, or it is refused but the record changed anyway.
# The command checks it in the shell (control(), lib/control.sh) and then in pylib.control (rules(), by ctlpy()), which
# makes the record: the shell's check alone would hide a pylib.control that takes the value, so ctlpy() is asked too.
t_corestaterule() {
  cssetup
  loop control hold 6 >/dev/null || fail "control hold 6 was refused"
  cp "$ST/control.json" "$T/$CASE/before.json"
  local out rc; out=$(loop control rules P1=maybe 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "control rules P1=maybe exited $rc, not 2 (refused): $out"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'a=rules p=area: new=$(ctlpy "$CONTROL" "$HOLDLOG" "control rules" P1=maybe); echo "ctlpy: $? ${new:0:80}"'
  grep -q '^ctlpy: 2 $' "$T/$CASE/run.out" || fail "pylib.control took rules P1=maybe (want exit 2, no record): $(cat "$T/$CASE/run.out")"
  cmp -s "$T/$CASE/before.json" "$ST/control.json" \
    || fail "rules P1=maybe, refused, changed the record: $(cat "$T/$CASE/before.json") -> $(cat "$ST/control.json")"
}

# Bug: `control now` does not go ahead of the queue: with a slot free and #5, the queue's head, eligible, the turn's
# pick (turnpick(), lib/run.sh) starts #5, or nothing, not #6 of the now list.
t_corestatenow() {
  cssetup
  loop control now 6 >/dev/null || fail "control now 6 was refused"
  fx_in 'cardrun() { echo "$2" >> "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=0 cap=1 left=5 pct="" running=0 started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    turnpick; echo "turn: $?"; wait'
  [ "$(cat "$T/$CASE/started" 2>&1)" = 6 ] || fail "the now pick did not start #6 alone, ahead of #5 (started: $(cat "$T/$CASE/started" 2>&1)): $(cat "$T/$CASE/run.out")"
}

# Bug: of two ready cards on the same file, the one picked first (older) takes the landing turn, though the other's
# tests passed first. claim() (lib/claim.sh): c8, ready at since 100, claims; c7, picked first and ready at 200, waits on c8.
t_corestateready() {
  cssetup; seq 20 > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  local n c=$T/$CASE/cards; mkdir -p "$c"
  for n in 7 8; do
    git -C "$R" worktree add -q "$c/c$n-$n" -b "card-$n" main || fail "the worktree of c$n-$n"
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
    sed -i "1s/1/card$n/" "$c/c$n-$n/a.txt"; git -C "$c/c$n-$n" add -A
    echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false}" > "$c/c$n-$n.claim"
  done
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'cd "$R" || exit 3
    pass() { echo "{\"issue\":$1}" > "$CARDS/c$1-$1.ready" && tested "$CARDS/c$1-$1" && jq -c --argjson s "$2" ".since = \$s" "$CARDS/c$1-$1.ready" > "$CARDS/r" && mv "$CARDS/r" "$CARDS/c$1-$1.ready"; }
    cl() { local w; w=$(locked claim "c$1-$1" "$CARDS/c$1-$1" $$) || exit 4; [ -n "$w" ] && w=$(jq -r .on <<<"$w") || w=none; echo "c$1: $w"; }
    pass 8 100 && pass 7 200 || exit 3
    cl 7; cl 8'
  [ "$RC" = 0 ] && [ "$(grep '^c[78]: ' "$T/$CASE/run.out" | tr '\n' ' ')" = 'c7: c8-8 c8: none ' ] \
    || fail "c8, ready first, did not take the turn ahead of the older c7 (exit $RC; want c7 waiting on c8-8, c8 on none): $(cat "$T/$CASE/run.out")"
}
