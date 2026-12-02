#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, on a push blocked by its check (health pushError, kind check): one
# poll (--once) at a time of a snapshot given by CONVEYOR_FOREMAN_ASK, the clock set by CONVEYOR_FOREMAN_NOW. Each case
# has a Foreman folder of its own.
# Bug (issue 1683): each landing after a blocked push is a new commit, so a new wake, and the wake for the same block
# (same check, same error, the next card's name) read as a new block; and nothing told the Foreman when the push went
# through, so its next reply could not say so.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0 NOW=$(date +%s) M=$T/alpha
export HOME=$T/home XDG_CONFIG_HOME=$T/config
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CLAUDE_PROJECT_DIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && git init -q "$M" && mkdir -p "$M/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
  || { echo "FAIL [watch-pushblock]: the fixture was not made" >&2; exit 1; }
# A snapshot of the case <case> whose push failed its check <check> on commit <sha> after issue <issue>, the hook's
# test failing at <where> (the failat line lib/push.sh puts in the reason; with none, the reason has no failat line and
# the same output each time), its fix card cfix needing the owner or not, in its state <state> (blocked), the push's time limit <limit> seconds,
# health's loop <loop> (true); with no sha, the push works. A card on the belt, so the record is not idle. Each has a health time of its own.
SNAPN=0
snap() { # <case> [<sha> <issue> <check> <where> <needsYou> <limit> <state> <loop>]
  SNAPN=$((SNAPN + 1))
  jq -cn --argjson n "$SNAPN" --arg s "${2-}" --arg i "${3-0}" --arg c "${4-}" --arg w "${5-}" --arg y "${6-true}" --arg l "${7-900}" --arg st "${8-blocked}" --argjson lp "${9-true}" '(1762862400 + 60 * $n | todate) as $t
    | {belt: [{card: "x"}], queue: {next: []}, health: {time: $t, loop: $lp, gh: true, ghReached: true, state: "running", reason: null,
      stuck: [], waiting: [], blocked: [],
      pushError: (if $s == "" then null else {time: $t, sha: $s, kind: "check", check: $c, card: "c\($i)", issue: ($i | tonumber),
        reason: "exit 1 (124 is the \($l)s timeout): \(if $w == "" then "" else "run \($n): " end)\($c) FAILED \($c)\(if $w == "" then "" else "\nconveyor: a test of the hook failed at \($w)" end)",
        fix: {card: "cfix", issue: 0, state: $st, needsYou: ($y == "true")}} end),
      pushFailingSince: (if $s == "" then null else "2025-11-11T12:00:00Z" end)}}' > "$T/$1.snap"
}
# One poll of the case's Foreman, <n> polls after the first; 0 with a wake put in pending, which wake holds.
poll() { # <case> <n>
  local fd=$T/$1/foreman; rm -f "$fd"/pending/*.wake; wake=
  CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$((NOW + 60 * $2)) CONVEYOR_FOREMAN_ASK="cat $T/$1.snap" \
    bash "$SRC/watch-conveyor.sh" --once 2>> "$T/$1.err" || return
  wake=$(cat "$fd"/pending/*.wake)
}
check() { if "${@:3}"; then echo "ok [watch-pushblock]: $2"; else echo "FAIL [watch-pushblock]: $2: ${wake:-no wake} $(cat "$T/$1.err" 2>/dev/null)" >&2; fails=$((fails + 1)); fi; }

S1=1111111111111111111111111111111111111111 S2=2222222222222222222222222222222222222222 S3=3333333333333333333333333333333333333333
# Two blocks with the same check and the same failing test (the hook's output around it differs): the second wake names
# the first as a repeat. A third with the same check failing at another test is a new block, named as no repeat.
repeat() {
  snap repeat "$S1" 12 typecheck-web apps/web/a.test.ts:4; poll repeat 0 && grep -qF 'push blocked: typecheck-web failed after #12' <<<"$wake" \
    && ! grep -qF 'repeat' <<<"$wake" || return 1
  snap repeat "$S2" 13 typecheck-web apps/web/a.test.ts:4; poll repeat 1 && grep -qF 'push blocked: typecheck-web failed after #13' <<<"$wake" \
    && grep -qF "the same check and error as the push block of ${S1:0:12} after #12 (since " <<<"$wake" && grep -qF 'a repeat of that block, not a new one' <<<"$wake" || return 1
  snap repeat "$S3" 14 typecheck-web apps/web/b.test.ts:9; poll repeat 2 && grep -qF 'push blocked: typecheck-web failed after #14' <<<"$wake" && ! grep -qF 'repeat' <<<"$wake"
}
check repeat 'a second push block with the same check and error names the first; one with another error does not' repeat

# Bug (review of issue 1683): a hook failure with no failat line was compared by its whole reason, whose time limit
# push.sh sets by the machine's load, so the same failure under another load read as a new block.
load() {
  snap load "$S1" 12 typecheck-web '' true 900; poll load 0 && ! grep -qF 'repeat' <<<"$wake" || return 1
  snap load "$S2" 13 typecheck-web '' true 1350; poll load 1 && grep -qF "the same check and error as the push block of ${S1:0:12} after #12 (since " <<<"$wake"
}
check load 'the same failure with no failat line under another time limit is named a repeat' load

# A woken block whose push then works wakes once, "the push went through", also after a poll while its fix card runs
# (needsYou false: no push line, so the watcher's reported keys drop it); a block that never woke (its fix card left the
# owner nothing to do) wakes nothing when it clears. Bug caught (review of issue 1683): the clear looked only at the
# reported keys, so the poll while the fix card ran lost the wake that the push went through.
through() {
  snap through "$S1" 12 typecheck-web apps/web/a.test.ts:4; poll through 0 || return 1
  snap through "$S1" 12 typecheck-web apps/web/a.test.ts:4 false; ! poll through 1 || return 1
  snap through; poll through 2 && grep -qF 'the push went through: the push block of typecheck-web failed after #12' <<<"$wake" || return 1
  ! poll through 3 || return 1
  snap through "$S2" 13 typecheck-web apps/web/a.test.ts:4 false; ! poll through 4 || return 1
  snap through; ! poll through 5
}
check through 'a woken push block that clears wakes once that the push went through; one never woken wakes nothing' through

# A woken block, then a Push now (pushbatch and push-check off) that fails on transport (pushError kind transport,
# pushFailingSince still set), then a push that goes through. Bug it catches (review E1): pushsame() set woken only on
# the poll after the wake, from its key in $SEEN; the transport poll left woken unset and dropped that key from $SEEN,
# so the push that went through woke nothing.
transport() {
  snap transport "$S1" 12 typecheck-web apps/web/a.test.ts:4; poll transport 0 || return 1
  jq -c '.health.pushError.kind = "transport"' "$T/transport.snap" > "$T/transport.tmp" && mv "$T/transport.tmp" "$T/transport.snap" || return 1
  poll transport 1; [ -e "$T/transport/foreman/conveyor-pushblock-alpha.json" ] || return 1
  snap transport; poll transport 2 && grep -qF 'the push went through: the push block of typecheck-web failed after #12' <<<"$wake"
}
check transport 'a woken push block whose next poll fails on transport still wakes that the push went through' transport

# A woken block of one check, then on the next poll a block of another check that never woke (its fix card queued
# while the loop runs, so needsYou false): when that push goes through, nothing wakes. Bug it catches: the new block
# kept the woken flag of the block it replaced, or took it from that block's push: key still in $SEEN, so the clear
# named a block the Foreman was never told of.
replaced() {
  snap replaced "$S1" 12 typecheck-web apps/web/a.test.ts:4; poll replaced 0 || return 1
  snap replaced "$S2" 13 lint-web apps/web/b.test.ts:9 false 900 queued; ! poll replaced 1 || return 1
  snap replaced; ! poll replaced 2
}
check replaced 'a push block that replaces a woken one, and never woke, wakes nothing when it clears' replaced

# A woken block, then a second Push now on the same commit (pushbatchtests=all) failing at another test: both blocks
# have the key push:<sha>. Bug it catches: the watcher skipped the second block's wake as already reported, but
# pushsame() marked it woken from the first block's key, so the clear named a block the Foreman was never told of. With
# needsYou true the second block now wakes, naming the first; with needsYou false it never wakes, so its clear wakes nothing.
samesha() { # <needsYou of the second block>
  snap "samesha-$1" "$S1" 12 typecheck-web apps/web/a.test.ts:4; poll "samesha-$1" 0 || return 1
  snap "samesha-$1" "$S1" 12 typecheck-web apps/web/b.test.ts:9 "$1"
  if [ "$1" = true ]; then
    poll "samesha-$1" 1 && grep -qF 'push blocked: typecheck-web failed after #12' <<<"$wake" \
      && grep -qF "on the same commit as the push block of typecheck-web after #12 (since " <<<"$wake" || return 1
    snap "samesha-$1"; poll "samesha-$1" 2 && grep -qF 'the push went through: the push block of typecheck-web failed after #12' <<<"$wake"
  else
    ! poll "samesha-$1" 1 || return 1
    snap "samesha-$1"; ! poll "samesha-$1" 2
  fi
}
check samesha-true 'a push block that replaces a woken one on the same commit wakes on its own before its clear' samesha true
check samesha-false 'a push block that replaces a woken one on the same commit, and never woke, wakes nothing when it clears' samesha false

# A woken block on S1, its repeat on S2 after another landing (push:S2 reported, the file still holds S1's block), then
# a second Push now on S2 failing at another test (pushbatchtests=all). Bug it catches (review F2): pushsame() made
# the replacement's pushagain line only when the old block's sha was the new one's, so this block never woke (its
# push:S2 key was reported), yet its push: line marked it woken, and its clear named a block the Foreman never heard of.
# Bug it catches too (review E2): that wake said the block after #12 (on S1) was on the same commit; only its repeat
# after #13 was.
afterrepeat() {
  snap afterrepeat "$S1" 12 typecheck-web apps/web/a.test.ts:4; poll afterrepeat 0 || return 1
  snap afterrepeat "$S2" 13 typecheck-web apps/web/a.test.ts:4; poll afterrepeat 1 && grep -qF 'a repeat of that block' <<<"$wake" || return 1
  snap afterrepeat "$S2" 13 typecheck-web apps/web/b.test.ts:9; poll afterrepeat 2 && grep -qF 'push blocked: typecheck-web failed after #13' <<<"$wake" \
    && grep -qF "on the same commit as the repeat after #13 of the push block of typecheck-web after #12 (since " <<<"$wake" || return 1
  ! poll afterrepeat 3 || return 1
  snap afterrepeat; poll afterrepeat 4 && grep -qF 'the push went through: the push block of typecheck-web failed after #13' <<<"$wake"
}
check afterrepeat 'a push block that replaces a repeat on the same commit wakes on its own before its clear' afterrepeat

# The waiter stops a watcher mid-poll with TERM to its process group (waiter.sh stop_groups), for example once it
# relays a blocked card's early wake while the watcher reads the next project. Here beta's ask sends that TERM while
# $T/haltnow is there, after alpha's record() saved a same-commit replacement block and before its wake was put. Bug
# it catches (review of this fix): the next poll read the saved block as the same one, made no pushagain line, and the
# old push:<sha> key kept the push: line quiet, so the Foreman never heard of the block whose clear it was then told of.
H=$T/host2
mkdir -p "$H/conveyor" "$T/beta/.conveyor" && git init -q "$T/beta" && jq -n '{plugin: {follow: "main"}}' > "$T/beta/.conveyor/project.json" \
  && jq -n --arg m "$M" --arg b "$T/beta" '{records: [{repo: "alpha", main: $m}, {repo: "beta", main: $b}], foreman: {groups: [["alpha", "beta"]]}}' > "$H/conveyor/host.json" \
  || { echo "FAIL [watch-pushblock]: the two-project fixture was not made" >&2; exit 1; }
# One poll of the case <case> over alpha ($T/<case>.snap) and beta ($T/halt-b.snap), the watcher in a process group of
# its own (set -m), as the waiter starts it; nonzero with no wake put, as a stopped watcher exits 143.
halt_poll() { # <case> <n>
  local fd=$T/$1/foreman; rm -f "$fd"/pending/*.wake; wake=
  ( set -m; XDG_CONFIG_HOME=$H CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_NOW=$((NOW + 60 * $2)) \
      CONVEYOR_FOREMAN_ASK="if [ \"\$CONVEYOR_REPO\" = beta ]; then [ ! -e '$T/haltnow' ] || kill -TERM 0; cat '$T/halt-b.snap'; else cat '$T/$1.snap'; fi" \
      bash "$SRC/watch-conveyor.sh" --once 2>> "$T/$1.err" & wait "$!" ) || return
  wake=$(cat "$fd"/pending/*.wake)
}
# The woken block, then its same-commit replacement saved by a poll that is stopped before its wake is put.
halt_start() { # <case>
  snap "$1" "$S1" 12 typecheck-web apps/web/a.test.ts:4; halt_poll "$1" 0 && grep -qF 'push blocked: typecheck-web failed after #12' <<<"$wake" || return 1
  snap "$1" "$S1" 12 typecheck-web apps/web/b.test.ts:9; : > "$T/haltnow"; ! halt_poll "$1" 1 && [ -z "$wake" ] \
    && jq -e '.error | contains("b.test.ts:9")' "$T/$1/foreman/conveyor-pushblock-alpha.json" >/dev/null; local r=$?; rm -f "$T/haltnow"; return "$r"
}
snap halt-b
halt() {
  halt_start halt || return 1
  halt_poll halt 2 && grep -qF "on the same commit as the push block of typecheck-web after #12 (since " <<<"$wake" || return 1
  ! halt_poll halt 3 || return 1
  snap halt; halt_poll halt 4 && grep -qF 'the push went through: the push block of typecheck-web failed after #12' <<<"$wake"
}
check halt 'a same-commit replacement block whose watcher was stopped before its wake was put wakes on the next poll, once' halt
# As halt, but the push goes through (push-now, pushbatch and push-check off) before the next poll. Bug it catches
# (review F1): pushsame() saved the replacement as woken because its push: line had text, before its wake was put, so
# the next poll announced the clear of a block the Foreman never heard of.
haltclear() {
  halt_start haltclear || return 1
  snap haltclear; ! halt_poll haltclear 2 && [ ! -e "$T/haltclear/foreman/conveyor-pushblock-alpha.json" ]
}
check haltclear 'a same-commit replacement block whose watcher was stopped before its wake was put wakes nothing when it clears' haltclear

# Issue 2061. Bug it catches: a push block whose fix card was in its build step woke the Foreman only when health read
# the card as gone, so the wake told the owner to act; with the card read in flight, no wake named it at all. The
# card in flight (needsYou false) is named with its step, asking for nothing, once a card: its next step wakes nothing.
flight() {
  snap flight "$S1" 12 typecheck-web apps/web/a.test.ts:4 false 900 build; poll flight 0 \
    && grep -qF 'push blocked: typecheck-web failed after #12; it will not pass on a retry; its fix card cfix is in flight, in its build step: the push waits until it lands on main, and nothing is asked of you' <<<"$wake" \
    && ! grep -qE 'is gone|start the loop|resume the loop|Push now' <<<"$wake" || return 1
  snap flight "$S1" 12 typecheck-web apps/web/a.test.ts:4 false 900 review; ! poll flight 1
}
check flight 'a push block whose fix card is in flight (fix state build, needsYou false) names the card and its step and asks for nothing, once' flight

# Issue 2061, review E7. Bug it catches: a kept snapshot read after the loop ended has health.loop false (snapprint())
# but the needsYou false of its build, and the wake named the card in flight, asking for nothing, though no loop runs.
stopped() {
  snap stopped "$S1" 12 typecheck-web apps/web/a.test.ts:4 false 900 build false; poll stopped 0 \
    && grep -qF 'its fix card cfix is build, and no loop is running to pick it or push main: start the loop' <<<"$wake" && ! grep -qF 'in flight' <<<"$wake"
}
check stopped 'a push block whose fix card is in flight (fix state build, needsYou false) with health.loop false asks the owner to start the loop' stopped

# Issue 2061, as before it. A fix card that ended blocked, was closed, or has no line in the records (gone) still makes
# the wake say so, for the owner. Bug it catches: the in-flight wake taking the place of one of these.
owner() { # <state>
  snap "owner-$1" "$S1" 12 typecheck-web apps/web/a.test.ts:4 true 900 "$1"; poll "owner-$1" 0 \
    && grep -qF "its fix card cfix is $1: the push waits until a fix lands on main" <<<"$wake" && ! grep -qF 'in flight' <<<"$wake"
}
for s in blocked closed gone; do check "owner-$s" "a push block whose fix card is $s (fix state $s, needsYou true) says so" owner "$s"; done

[ "$fails" = 0 ] || exit 1
echo "ok watch-pushblock" # the pass of the case its FAIL lines name, as the main-red proof reads it
