#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: what the owner does to a card with no GitHub issue before the loop picks it (testcardact(),
# lib/testcardact.sh): `control hold <card id>`, `control release` with card ids and issue numbers together, and `shut
# <card id>`, and `decide <card id> <decision>` of a card with no GitHub issue (carddecide()). Their fixture is testcards.test.sh's
# tcsetup and tcask: two queued cards, f.test.sh's first; or tkfu, below: one blocked review follow-up.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# The helpers are named tk*: every case file is sourced into one shell, so a name another file uses would replace its.
# tkcards: two queued cards, f.test.sh's (its id in $TKF) and g.test.sh's ($TKG).
tkcards() {
  tcsetup; tcask f.test.sh 'Optimize the test file f.test.sh' 'Make it cheaper.'; tcask g.test.sh 'Optimize the test file g.test.sh' 'Make it cheaper.'
  TKF=$(jq -r '.cards[] | select(.file == "f.test.sh") | .id' "$ST/testactions/cards.json"); TKG=$(jq -r '.cards[] | select(.file == "g.test.sh") | .id' "$ST/testactions/cards.json")
  [[ $TKF =~ -0$ ]] && [[ $TKG =~ -0$ ]] || fail "the two queued cards have no card ids: $(cat "$ST/testactions/cards.json")"
}
tkheld() { jq -c '[.cards[] | [.file, (.held // false)]]' "$ST/testactions/cards.json"; } # which queued cards are held

# Bug it catches (#1579): a queued card with no GitHub issue could not be held, so the owner could not stop it from
# being built from a stale brief. The older card f is held: the pick takes g and then nothing; released, the next pick
# takes f. A card the pick has taken is no longer waiting: holding it is refused.
t_tchold() {
  tkcards; local out
  out=$(loop control hold "$TKF" 2>&1) && [ "$out" = "conveyor: card $TKF is held: it is not picked until \`control release $TKF\`" ] || fail "control hold $TKF failed: $out"
  [ "$(tkheld)" = '[["f.test.sh",true],["g.test.sh",false]]' ] || fail "control hold $TKF did not hold only f.test.sh's card: $(tkheld)"
  fx_in 'for i in 1 2; do p=$(locked pick "" "" "[]") || exit 1; echo "pick $i: $p"; done'
  [ "$RC" = 0 ] && grep -qxF "pick 1: $TKG 0 false" "$T/$CASE/run.out" && grep -qx 'pick 2: ' "$T/$CASE/run.out" \
    || fail "after control hold $TKF, the pick took the held card, or not the other: $(cat "$T/$CASE/run.out")"
  loop control release "$TKF" > /dev/null || fail "control release $TKF failed"
  fx_in 'locked pick "" "" "[]"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$TKF 0 false" ] || fail "after control release $TKF, the pick did not take it: $(cat "$T/$CASE/run.out")"
  if out=$(loop control hold "$TKG" 2>&1); then fail "control hold $TKG of a card the pick took was accepted: $out"; fi
  [[ $out == *"$TKG is not a card with no GitHub issue that is waiting to be picked"*"; nothing changed" ]] || fail "the refusal of control hold $TKG does not name the card: $out"
}

# Bug it catches (#1579): `shut <card id>` of a queued card with no GitHub issue said there was no open or blocked card,
# so the card was still picked. It is taken off the record, the other card stays, and the pick never takes it.
t_tcshut() {
  tkcards; local out
  out=$(loop shut "$TKF" 2>&1) && [ "$out" = "conveyor: card $TKF was shut before it was picked; it is taken off the record and never picked" ] || fail "shut $TKF failed: $out"
  [ "$(jq -c '[.cards[].file]' "$ST/testactions/cards.json")" = '["g.test.sh"]' ] || fail "shut $TKF did not take only its card off the record: $(cat "$ST/testactions/cards.json")"
  fx_in 'for i in 1 2; do p=$(locked pick "" "" "[]") || exit 1; echo "pick $i: $p"; done'
  [ "$RC" = 0 ] && grep -qxF "pick 1: $TKG 0 false" "$T/$CASE/run.out" && grep -qx 'pick 2: ' "$T/$CASE/run.out" \
    || fail "after shut $TKF, the pick took it, or not the other card: $(cat "$T/$CASE/run.out")"
  if out=$(loop shut "$TKF" 2>&1); then fail "shut $TKF of a card no longer on the record was accepted: $out"; fi
}

# Bug it catches (#1579): `control hold` and `control release` with a card id and an issue number together refused the
# whole list, so `control release 1575 <card id>` released nothing. Both are acted on. A list with one argument that
# does not fit (a card id not on the record, or neither an issue number nor a card id) is refused naming it, with the
# card ids before it left as they were.
t_tcmix() {
  tkcards; local out nosuch=c20260101T000000-x-0
  # Also caught: a mixed hold printed the card's line and then a saved line with no card id. Its stdout is one line,
  # naming the whole list, compared byte for byte from a file ($(...) drops trailing newlines).
  loop control hold 7 "$TKF" > "$T/$CASE/mix.out" || fail "control hold 7 $TKF failed: $(cat "$T/$CASE/mix.out")"
  cmp -s "$T/$CASE/mix.out" <(printf '%s\n' "conveyor: control hold 7 $TKF: saved") \
    || fail "control hold 7 $TKF did not print only its one line: $(cat -A "$T/$CASE/mix.out")"
  [ "$(loop control | jq -c .held)" = '[7]' ] && [ "$(tkheld)" = '[["f.test.sh",true],["g.test.sh",false]]' ] \
    || fail "control hold 7 $TKF did not hold issue 7 and the card: $(loop control | jq -c .held) $(tkheld)"
  if out=$(loop control hold "$TKG" 8 "$nosuch" 2>&1); then fail "control hold $TKG 8 $nosuch, with a card id that is on no record, was accepted: $out"; fi
  [[ $out == *"$nosuch is not a card with no GitHub issue that is waiting to be picked"*"; nothing changed" ]] && [ "$(loop control | jq -c .held)" = '[7]' ] \
    && [ "$(tkheld)" = '[["f.test.sh",true],["g.test.sh",false]]' ] || fail "control hold $TKG 8 $nosuch did not refuse naming $nosuch and change nothing: $out $(loop control | jq -c .held) $(tkheld)"
  if out=$(loop control release "$TKF" seven 2>&1); then fail "control release $TKF seven, with an argument that is no issue number, was accepted: $out"; fi
  [[ $out == *'"seven" is neither an issue number nor a card id'* ]] && [ "$(tkheld)" = '[["f.test.sh",true],["g.test.sh",false]]' ] \
    || fail "control release $TKF seven did not refuse naming seven and change nothing: $out $(tkheld)"
  loop control release 7 "$TKF" > /dev/null || fail "control release 7 $TKF failed"
  [ "$(loop control | jq -c .held)" = '[]' ] && [ "$(tkheld)" = '[["f.test.sh",false],["g.test.sh",false]]' ] \
    || fail "control release 7 $TKF did not release both: $(loop control | jq -c .held) $(tkheld)"
}

# Bug it catches: `control release <umbrella> <card id>` released the held card, and only then refused the umbrella a
# split holds (splitrefuse(), lib/control.sh), saying nothing changed. The refusal comes first: both stay held.
t_tcmixsplit() {
  tkcards; local out rc=0
  loop control hold 7 "$TKF" > /dev/null || fail "control hold 7 $TKF failed"
  jq -cn '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:07Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: {verdict: "split", filed: [101]}}' >> "$ST/cards.jsonl"
  out=$(loop control release 7 "$TKF" 2>&1) || rc=$?
  [ "$rc" = 2 ] && [ "$out" = 'conveyor: #7 is the umbrella of the split of card c1-7: the split holds it until each of its slices lands, is done on main or has its current card shut by you (a slice cut from a grown slice must land), and then Conveyor closes it; queue its slices instead; nothing changed' ] \
    && [ "$(loop control | jq -c .held)" = '[7]' ] && [ "$(tkheld)" = '[["f.test.sh",true],["g.test.sh",false]]' ] \
    || fail "control release 7 $TKF, #7 the umbrella of a split, exited $rc: $out; held $(loop control | jq -c .held) $(tkheld)"
}

# Bug it catches (#1579): a hold, a release or a shut that does not take the picker's lock (testpick(), lib/testaction.sh)
# can write the record from a read the pick has made stale, so a card held or shut is picked all the same, or the pick's
# own write puts it back. Here this shell holds that lock, as a pick in its middle does: each of the three commands waits for
# it (a `timeout` ends it with 124, with the record as it was) and, with the lock let go, acts.
# timeout: a command that took no lock would finish at once, so its end at the limit is what shows it waited.
t_tclock() {
  tkcards; local lk cmd i pids=() before
  loop control hold "$TKG" > /dev/null && loop control release "$TKG" > /dev/null && loop control hold "$TKG" > /dev/null || fail "control hold $TKG, before the lock was taken, failed"
  before=$(cat "$ST/testactions/cards.json")
  exec {lk}>>"$ST/testactions/cards.json.lock"; flock "$lk" || fail "this shell could not take the lock of the record"
  i=0; for cmd in "control hold $TKF" "control release $TKG" "shut $TKF"; do
    ( timeout "$(loadlimit 3)" env CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" $cmd > "$T/$CASE/lock.$i.out" 2>&1; echo $? > "$T/$CASE/lock.$i.rc" ) &
    pids+=($!); i=$((i + 1))
  done
  wait "${pids[@]}"
  [ "$(cat "$ST/testactions/cards.json")" = "$before" ] || { exec {lk}>&-; fail "a command wrote the record while this shell held its lock: $(cat "$ST/testactions/cards.json")"; }
  exec {lk}>&-
  [ "$(cat "$T/$CASE/lock.0.rc" "$T/$CASE/lock.1.rc" "$T/$CASE/lock.2.rc" | tr '\n' ' ')" = '124 124 124 ' ] \
    || fail "control hold $TKF, control release $TKG and shut $TKF did not each wait for the lock: rc $(cat "$T/$CASE/lock."*.rc | tr '\n' ' ') out $(cat "$T/$CASE/lock."*.out)"
  loop control hold "$TKF" > /dev/null && loop control release "$TKG" > /dev/null && loop shut "$TKF" > /dev/null || fail "the three commands did not act once the lock was let go"
  [ "$(jq -c '[.cards[] | [.file, (.held // false)]]' "$ST/testactions/cards.json")" = '[["g.test.sh",false]]' ] || fail "the record is not as the three commands leave it: $(cat "$ST/testactions/cards.json")"
}

# Bug it catches (#1579 follow-up): a pick (testpick(), lib/testaction.sh) that does not take the lock hold, release and
# shut take. The real pick is paused after it read the record (at farstates(), its next step). There this shell asks
# for that lock (the one t_tclock shows hold, release and shut wait for) with `flock -n`, which does not wait: it must
# be refused, as the pick holds it. With no lock in the pick it is given, at once and on any runner, and the case fails
# there; a hold timed against a limit could instead read the record late, after the pick's write, and pass. Then
# `control hold` of the card the pick is about to take runs, the pick goes on, and the hold, once it has the lock,
# refuses that card. The pause and the hold's end are waited for as files, as each is in another process.
t_tcpicklock() {
  tkcards; local d=$T/$CASE p rc lk
  ( fx_in 'eval "$(declare -f farstates | sed "1s/^farstates /tkfar0 /")"
    farstates() { if [ "${FUNCNAME[1]}" = testpick ]; then : > "'"$d"'/paused"; wait_until "[ -e \"'"$d"'/go\" ]" || exit 1; fi; tkfar0 "$@"; } # the paused pick waits for the case to let it go
    locked pick "" "" "[]"'; echo "$RC" > "$d/pick.rc" ) & p=$!
  wait_until "[ -e '$d/paused' ]" || fail "the pick did not reach its read of the record"
  exec {lk}>>"$ST/testactions/cards.json.lock"
  if flock -n "$lk"; then exec {lk}>&-; : > "$d/go"; wait "$p"; fail "the lock of the record was free while the pick held its read of the record: hold, release and shut do not wait for the pick"; fi
  exec {lk}>&-
  ( loop control hold "$TKF" > "$d/hold.out" 2>&1; echo $? > "$d/hold.rc" ) &
  : > "$d/go"; wait "$p"
  wait_until "[ -s '$d/hold.rc' ]" || fail "control hold $TKF did not end once the pick let go of the lock: $(cat "$d/hold.out")"
  rc=$(cat "$d/hold.rc")
  [ "$(cat "$d/pick.rc")" = 0 ] && [ "$(cat "$d/run.out")" = "$TKF 0 false" ] || fail "the paused pick did not take $TKF: $(cat "$d/run.out")"
  [ "$rc" = 2 ] && [[ $(cat "$d/hold.out") == *"$TKF is not a card with no GitHub issue that is waiting to be picked"* ]] \
    || fail "control hold $TKF, run while the pick held the record, ended $rc, not 2 with a refusal of the card the pick took:$(cat "$d/hold.out")"
  [ "$(jq -c --arg c "$TKF" '[.cards[] | select(.id == $c) | [.card != null, (.held // false)]]' "$ST/testactions/cards.json")" = '[[true,false]]' ] \
    || fail "after the pick and control hold $TKF, its entry is not picked and unheld: $(cat "$ST/testactions/cards.json")"
}

# Bug it catches (#1579): `control hold` and `control release` of card ids only returned before the wake `control` sends
# (wakeloop(), lib/control.sh), so a loop asleep on its idle timer picked the released card only when the timer ended.
# The stand-in loop counts each URG it is sent; the wait is a poll, as the signal arrives from another process.
t_tcwake() {
  tkcards
  bash -c 'trap "echo urg >> \"\$0.urg\"" URG; : > "$0.ready"; sleep 60 & s=$!; while kill -0 "$s" 2>/dev/null; do wait "$s"; done' "$STUB/loop" & e=$! # sleep: the stand-in loop's own wait
  wait_until '[ -e "$STUB/loop.ready" ]' || fail "the stand-in loop did not start"
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$ST/loop.json"
  loop control hold "$TKF" > /dev/null || fail "control hold $TKF failed"
  WAIT_CEILING=$(loadlimit 10) wait_until '[ "$(wc -l < "$STUB/loop.urg" 2>/dev/null)" = 1 ]' || fail "control hold $TKF did not wake the loop loop.json names: $(cat "$ST/loop.json")"
  # Wakes are coalesced, one each 2 s (wakeloop(), lib/control.sh, from 09f59841a): the stamp of the hold's wake is put
  # 3 s back, as if that time had passed, so the release's own wake is sent.
  printf '%s\n' "$(( ${EPOCHREALTIME//[!0-9]/} - 3000000 ))" > "$ST/loop.wake"
  loop control release "$TKF" > /dev/null || fail "control release $TKF failed"
  WAIT_CEILING=$(loadlimit 10) wait_until '[ "$(wc -l < "$STUB/loop.urg" 2>/dev/null)" = 2 ]' || fail "control release $TKF did not wake the loop loop.json names: $(cat "$ST/loop.json")"
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null; return 0
}

# Bug it catches (#1579 review): `control hold 7 <card id>` woke the loop before it saved the hold of #7, so the woken
# pick, if it took the records' lock first, read #7 as unheld and picked it. Here this shell holds that lock, as such a
# pick does, so the hold of #7 cannot be saved. The command runs with a flock() that marks, as a file, its wait for
# that lock (`locked` takes it on fd 9; the card record's lock is on another fd), which comes after the old wake: once
# it is there, the stand-in loop must not have been woken. This shell then sends the stand-in a WINCH: bash runs
# waiting traps in signal-number order, and URG's number is the lower on Linux and macOS, so a wake sent before is
# logged before the mark. The stand-in, a real process the command signals, is waited for as a file. With the lock let
# go, the command saves the hold of #7 and then wakes the stand-in, which reads #7 held.
t_tcwakeafter() {
  tkcards; local d=$T/$CASE e lk
  bash -c 'trap "echo \"urg \$(jq -c .held \"\$1\")\" >> \"\$0.sig\"" URG; trap "echo mark >> \"\$0.sig\"" WINCH; : > "$0.ready"; sleep 60 & s=$!; while kill -0 "$s" 2>/dev/null; do wait "$s"; done' "$STUB/loop" "$ST/control.json" & e=$! # sleep: the stand-in loop's own wait
  wait_until '[ -e "$STUB/loop.ready" ]' || fail "the stand-in loop did not start"
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$ST/loop.json"
  exec {lk}>>"$ST/cards.jsonl"; flock "$lk" || fail "this shell could not take the records' lock"
  # The command's shell closes its copy of this shell's lock descriptor: a copy left open keeps the lock held after
  # this shell lets it go, and the command then waits for it until the test times out.
  ( exec {lk}>&-; flock() { [ "$1" != 9 ] || : > "$TKWAITS"; command flock "$@"; }; export -f flock; export TKWAITS=$d/waits
    loop control hold 7 "$TKF" > "$d/hold.out" 2>&1; echo $? > "$d/hold.rc" ) &
  wait_until "[ -e '$d/waits' ]" || { exec {lk}>&-; fail "control hold 7 $TKF did not reach the records' lock: $(cat "$d/hold.out")"; }
  kill -WINCH "$e"
  wait_until '[ -s "$STUB/loop.sig" ]' || { exec {lk}>&-; fail "the stand-in loop logged no mark"; }
  # The card's hold, taken under its own lock, is saved: the command is past the point where it used to wake the loop.
  [ "$(tkheld)" = '[["f.test.sh",true],["g.test.sh",false]]' ] && [ "$(cat "$STUB/loop.sig")" = mark ] \
    || { exec {lk}>&-; fail "control hold 7 $TKF, run while this shell held the records' lock, did not hold the card, or woke the loop before it saved the hold of #7 (cards: $(tkheld), the stand-in's log: $(cat "$STUB/loop.sig"), output: $(cat "$d/hold.out"))"; }
  exec {lk}>&-
  wait_until "[ -s '$d/hold.rc' ]" && [ "$(cat "$d/hold.rc")" = 0 ] || fail "control hold 7 $TKF did not end with 0 once the lock was let go: $(cat "$d/hold.out")"
  WAIT_CEILING=$(loadlimit 10) wait_until 'grep -qxF "urg [7]" "$STUB/loop.sig"' || fail "control hold 7 $TKF did not wake the loop with #7 held: $(cat "$STUB/loop.sig")"
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null; return 0
}

# Bug it catches (#1579): a shut queued card leaves what another record still assigns to it. (1) A batch card of the
# self-heals list holds its entries (batched): shut must give them back, or no later batch takes them. (2) A card that
# is a part of a split issue is what that issue waits for: shut refuses it, naming the issue, and changes nothing.
t_tcshutheld() {
  tkcards; local out
  jq -cn --arg c "$TKF" '{id: "h000000001", time: "2026-11-01T00:00:00Z", card: "c5", issue: 5, repo: "r", area: "area:engine", finding: "[P2] a.sh:1 a slow poll", why: "it heals", effect: "self-heals", from: "review", batched: $c}' >> "$ST/selfheals.jsonl"
  jq -cn --arg c "$TKG" '{card: "c20261101T000000-r-60", issue: 60, step: "split", result: "ok", time: "2026-11-01T00:00:00Z", split: {cards: [$c]}}' >> "$ST/cards.jsonl"
  echo OPEN > "$STUB/state.60" # #60 is open: it still waits for its part (#1809).
  if out=$(loop shut "$TKG" 2>&1); then fail "shut $TKG, a part of the split of issue 60, was accepted: $out"; fi
  [[ $out == *"$TKG is a part of the split of issue #60, which waits for it"*"nothing changed" ]] && [ "$(jq -c '[.cards[].file]' "$ST/testactions/cards.json")" = '["f.test.sh","g.test.sh"]' ] \
    || fail "shut $TKG did not refuse naming issue #60 and change nothing: $out $(cat "$ST/testactions/cards.json")"
  out=$(loop shut "$TKF" 2>&1) || fail "shut $TKF failed: $out"
  [ "$(jq -c '[.batched, .freed]' "$ST/selfheals.jsonl")" = "$(jq -cn --arg c "$TKF" '[null, [$c]]')" ] \
    || fail "shut $TKF did not give its self-heals entry back to the list: $(cat "$ST/selfheals.jsonl")"
  # Bug it catches (#1705): shut.sh did not load clock(), so the give-back printed "clock: command not found" and left the entry's seen time empty.
  [ "$out" = "conveyor: card $TKF was shut before it was picked; it is taken off the record and never picked" ] \
    || fail "shut $TKF of a card that holds a self-heals entry printed more than its one line: $out"
  [[ $(jq -r '.seen' "$ST/selfheals.jsonl") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] \
    || fail "shut $TKF freed its self-heals entry with no seen time: $(cat "$ST/selfheals.jsonl")"
}

# Bug it catches: splitcards() saves each part before splitcheck() writes the split line, and shut read only that line,
# so a part shut in that interval was taken off the record and umbrellas() waited for it until a person acted. The
# state of that interval is made by the real splitcards() with no split line written; shut must refuse the part.
t_tcshutsplitting() {
  nisetup splitissues; local a out
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"First part","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"Second part","doneWhen":["b"],"covers":[2],"dependsOn":[1]}]'"'"' 1'
  a=$(jq -r '.cards[0].id' "$(nicards)")
  [ "$RC" = 0 ] && [ "$(jq '.cards | length' "$(nicards)")" = 2 ] && ! grep -q '"step":"split"' "$ST/cards.jsonl" 2>/dev/null \
    || fail "splitcards did not leave two parts and no split line (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$(nicards)")"
  echo OPEN > "$STUB/state.7" # #7, the issue the parts were split from, is open: it still waits for them (#1809).
  if out=$(loop shut "$a" 2>&1); then fail "shut $a, a part of issue 7 saved before its split line, was accepted: $out"; fi
  [[ $out == *"$a is a part of the split of issue #7, which waits for it"*"nothing changed" ]] && [ "$(jq '.cards | length' "$(nicards)")" = 2 ] \
    || fail "shut $a, a part of issue 7 saved before its split line, did not refuse naming #7 and change nothing: $out $(cat "$(nicards)")"
}

# Bug it catches (#1809): shut refused a split part whose issue was already closed (its other part, which it waits
# for, retried away and the issue closed by a split again into new issues), saying the issue waited for it: the part
# stayed held in the queue and on the Board, to build landed work again or wait forever. Issue 7 is split by the real
# splitcards() into A and B, B waits for A; A is picked, blocked and retried away, and #7 is closed. While GitHub does
# not give #7's state, shut B still refuses; with #7 closed, shut B takes it off the record and the Board's queue.
# Also catches a record over the argument limit making shut exit 1 for every card, as one jq argument did.
t_tcshutorphan() {
  nisetup splitissues; local a b out
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"First part","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"Second part","doneWhen":["b"],"covers":[2],"dependsOn":[1]}]'"'"' 1'
  a=$(jq -r '.cards[0].id' "$(nicards)"); b=$(jq -r '.cards[1].id' "$(nicards)")
  jq -cn --arg a "$a" --arg b "$b" '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {mode: "on", hash: "h", size: {doneWhen: 2, files: 4, areas: 1, chars: 900}, verdict: "split", why: "over the thresholds", cards: [$a, $b]}}' >> "$ST/cards.jsonl"
  [ "$(nipick)" = "$a 0 false" ] || fail "the pick did not take part $a first: $(cat "$T/$CASE/run.out")"
  jq -cn --arg a "$a" '{card: $a, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "the slice is too big"}' >> "$ST/cards.jsonl"
  out=$(loop retry "$a" 2>&1) || fail "retry $a failed: $out"
  : > "$STUB/state.7" # GitHub gives no state for #7
  if out=$(loop shut "$b" 2>&1); then fail "shut $b, a part of issue 7 whose state GitHub did not give, was accepted: $out"; fi
  [[ $out == *"$b is a part of the split of issue #7, and whether #7 is still open could not be read"*"nothing changed" ]] \
    || fail "shut $b with #7's state not given did not refuse naming #7: $out"
  # A picked card with a long reason makes the record over Linux's limit of one argument (128 KiB), as a project's is.
  jq -c '.cards += [{id: "pad", card: "c9", reason: ("x" * 140000)}]' "$(nicards)" > "$(nicards).new" && mv -f "$(nicards).new" "$(nicards)"
  out=$(loop snapshot --fresh | jq -c --arg b "$b" '.queue.cards | arrays | [.[] | select(.id == $b or .card == $b) | .id // .card]')
  [ "$out" = "[\"$b\"]" ] || fail "before shut $b, the Board's queue does not list it once: $out"
  echo CLOSED > "$STUB/state.7"
  out=$(loop shut "$b" 2>&1) || fail "shut $b, a part of the split of the closed issue 7, was refused: $out"
  [ "$out" = "conveyor: card $b was shut before it was picked; it is taken off the record and never picked" ] && ! jq -e --arg b "$b" 'any(.cards[]; .id == $b)' "$(nicards)" > /dev/null \
    || fail "shut $b of a part of the closed issue 7 did not take it off the record: $out $(cat "$(nicards)")"
  out=$(loop snapshot --fresh | jq -c --arg b "$b" '.queue.cards | arrays | [.[] | select(.id == $b or .card == $b)]')
  [ "$out" = '[]' ] || fail "after shut $b, the Board's queue still lists it: $out"
}

# tkback <entry id>: the pick takes the entry's card, which blocks and is given back by the real retry(); the card id in
# $TKC.
tkback() {
  local out
  fx_in 'locked pick "" "" "[]"'
  TKC=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$TKC" ] && [ "$(jq -r --arg e "$1" '.cards[] | select(.id == $e) | .card' "$ST/testactions/cards.json")" = "$TKC" ] \
    || fail "the pick did not take the card of $1: $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$TKC" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "the file fails with the change (exit 1)"}' >> "$ST/cards.jsonl"
  out=$(loop retry "$TKC" 2>&1) || fail "retry $TKC of its blocked card failed: $out"
}

# Bug it catches (#1863): a card with no GitHub issue given back (its lines moved to the retried file, by `retry` or
# the loop's own retry of a first block, testpick()) keeps its card on its entry until the next pick, and hold and
# shut took only an entry with no card: both refused it, and retry said it had no card, so the owner could not stop a
# card the loop was to pick again. Card f is picked and given back twice, so its card id is not its entry's id: retry
# says it was given back, hold by that card id keeps the pick off it (the pick takes g), and shut by it takes the entry
# off the record and gives back the self-heals entries its batch holds by the entry id (healsfree()).
t_tcgivenback() {
  tkcards; local out c
  tkback "$TKF"; tkback "$TKF"; c=$TKC
  [ "$c" != "$TKF" ] && [ -z "$(st "select(.card == \"$c\")")" ] && [ "$(jq -c --arg e "$TKF" '.cards[] | select(.id == $e) | [.card, .was]' "$ST/testactions/cards.json")" = "[\"$c\",[\"$TKF\"]]" ] \
    || fail "after the second retry $c, its lines are still in the card records, or its entry does not keep it and $TKF: $(st "select(.card == \"$c\")") $(cat "$ST/testactions/cards.json")"
  if out=$(loop retry "$c" 2>&1); then fail "retry $c of a card given back already was accepted: $out"; fi
  [[ $out == *"card $c was given back already"*"control hold $c"*"shut $c"*"build from nothing, run \`conveyor.sh retry $c --fresh\`"*"nothing changed" ]] || fail "retry $c of a card given back already did not say so: $out"
  # Review E5: by the entry's id, as the queue names it, retry said the card did not exist and gave no way out.
  if out=$(loop retry "$TKF" 2>&1); then fail "retry $TKF, the entry of card $c given back already, was accepted: $out"; fi
  [[ $out == *"card $c was given back already"*"control hold $c"*"retry $c --fresh"* ]] || fail "retry $TKF, the entry of card $c given back already, did not say so: $out"
  out=$(loop control hold "$c" 2>&1) || fail "control hold $c of a card given back was refused: $out"
  [ "$(tkheld)" = '[["f.test.sh",true],["g.test.sh",false]]' ] || fail "control hold $c of a card given back did not hold only its entry: $(tkheld)"
  fx_in 'locked pick "" "" "[]"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$TKG 0 false" ] || fail "after control hold $c of a card given back, the pick did not take $TKG: $(cat "$T/$CASE/run.out")"
  # Review E6: release by the card id, not the entry's id, of the held card given back.
  out=$(loop control release "$c" 2>&1) && [ "$(tkheld)" = '[["f.test.sh",false],["g.test.sh",false]]' ] || fail "control release $c of a held card given back did not release its entry: $out $(tkheld)"
  jq -cn --arg e "$TKF" '{id: "h-a", card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F-a", why: "w", effect: "self-heals", from: "review", batched: $e}' > "$ST/selfheals.jsonl"
  out=$(loop shut "$c" 2>&1) || fail "shut $c of a card given back was refused: $out"
  [ "$out" = "conveyor: card $c was shut while it waited to be picked again; it is taken off the record and never picked" ] \
    && [ "$(jq -c '[.cards[].file]' "$ST/testactions/cards.json")" = '["g.test.sh"]' ] || fail "shut $c of a card given back did not take only its entry off the record: $out $(cat "$ST/testactions/cards.json")"
  [ "$(jq -c '[.batched, .freed]' "$ST/selfheals.jsonl")" = "[null,[\"$TKF\"]]" ] || fail "shut $c did not give back the list entry its entry $TKF holds: $(cat "$ST/selfheals.jsonl")"
}

# Bug it catches (#1863): `retry <card id> --fresh` of a card given back refused it, so its kept patch stayed and its
# next card applied it again. The kept work moves to the dated folder, and the card waits to be picked. The card is
# given back twice and held, and named by its entry's id $TKF, as the queue names it: review E5, that id was said to
# have no card, and its kept work stayed; review E7, the held card was said to be picked again, though it stays held.
t_tcgivenbackfresh() {
  tkcards; local out c
  tkback "$TKF"; tkback "$TKF"; c=$TKC
  mkdir -p "$ST/kept/$c" && echo patch > "$ST/kept/$c/$c.patch"
  loop control hold "$c" > /dev/null || fail "control hold $c of a card given back failed"
  out=$(loop retry "$TKF" --fresh 2>&1) || fail "retry $TKF --fresh, the entry of card $c given back, was refused: $out"
  [ ! -e "$ST/kept/$c" ] && compgen -G "$ST/kept-dropped/*/$c/$c.patch" > /dev/null && [[ $out == *"card $c is given back, and stays held"*"builds from nothing"* ]] \
    || fail "retry $TKF --fresh, the entry of held card $c given back, did not move its kept work or say it stays held: $out $(find "$ST/kept" "$ST/kept-dropped" 2>&1)"
  [ "$(jq -c --arg e "$TKF" '.cards[] | select(.id == $e) | [.card, .held]' "$ST/testactions/cards.json")" = "[\"$c\",true]" ] || fail "retry $TKF --fresh changed its entry: $(cat "$ST/testactions/cards.json")"
}

# Bug it catches (#1863): shut by the card id of a split part given back twice read the split line and the entry's
# parent by that card id, not by the entry id they name: it took the part off the record while its open issue waited
# for it. It is refused, naming the issue, and the entry stays.
t_tcshutsplitagain() {
  nisetup splitissues; local a c out
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"First part","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"Second part","doneWhen":["b"],"covers":[2],"dependsOn":[1]}]'"'"' 1'
  a=$(jq -r '.cards[0].id' "$(nicards)")
  jq -cn --arg a "$a" '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {mode: "on", hash: "h", size: {doneWhen: 2, files: 4, areas: 1, chars: 900}, verdict: "split", why: "over the thresholds", cards: [$a]}}' >> "$ST/cards.jsonl"
  for c in 1 2; do
    c=$(nipick); c=${c%% *}
    jq -cn --arg c "$c" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "the slice is too big"}' >> "$ST/cards.jsonl"
    out=$(loop retry "$c" 2>&1) || fail "retry $c failed: $out"
  done
  [ "$c" != "$a" ] && [ "$(jq -r --arg a "$a" '.cards[] | select(.id == $a) | .card' "$(nicards)")" = "$c" ] || fail "the second pick of part $a did not give it a new card: $c $(cat "$(nicards)")"
  echo OPEN > "$STUB/state.7"
  if out=$(loop shut "$c" 2>&1); then fail "shut $c, a part of the open issue 7, was accepted: $out"; fi
  [[ $out == *"$c is a part of the split of issue #7, which waits for it"*"nothing changed" ]] && jq -e --arg a "$a" 'any(.cards[]; .id == $a)' "$(nicards)" > /dev/null \
    || fail "shut $c of a part of the open issue 7 did not refuse naming #7, or took it off the record: $out $(cat "$(nicards)")"
}

# tkfu: tcsetup and one review follow-up card (a card with no GitHub issue and the follow-up label, as fufile() files
# it), its entry id in $TKU, picked and blocked on a choice of the owner: its card id in $TKC.
tkfu() {
  local b=$'Follow-up to #7 (Conveyor card c20261101T000000-r-7). Fix the finding below in this issue.\n\n## Findings\n\n### F1\nP2 - a.sh:3: a short burst is not handled\n\n## Done when\n- The finding no longer holds.\n\nFollow-up depth: 1'
  tcsetup
  fx_in 'tcadd "" "Handle a short burst" "$b" "" "Review follow-up of #7" "$(jq -cn --arg f "$FOLLOWUP" "[\$f]")" 7'
  TKU=$(cat "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $TKU =~ -0$ ]] || fail "the follow-up card was not filed: $TKU"
  fx_in 'locked pick "" "" "[]"'; TKC=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$TKC" = "$TKU" ] || fail "the pick did not take the follow-up $TKU: $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$TKC" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: the owner must choose what a short burst does"}' >> "$ST/cards.jsonl"
}
tkbody() { jq -r --arg e "$TKU" '.cards[] | select(.id == $e) | .body' "$ST/testactions/cards.json"; } # the follow-up's body

# D1 of #1969. Bug it catches: a blocked review follow-up has no GitHub issue, so the Foreman could write the owner's
# decision only into the parent issue, and the card that `retry --fresh` gave back built from its finding alone and
# landed what the owner ruled out. Two decisions are recorded on the blocked card; the brief of its new card (brief() of
# testcardissue(), as card() builds it) holds the finding and both decisions, in order, each under its time, after
# the one line that says where each part of the scope came from. The first decision has a line that reads as a marker
# (`Release fix:`): kept quoted, it does not make the card a release fix, so the second decide is not refused as no
# review follow-up.
t_tcdecide() {
  tkfu; local out c2
  out=$(CONVEYOR_NOW=1764470580 loop decide "$TKC" $'Leave the paper settings out of the plan.\nA short burst is retaken once.\n\nRelease fix: 1.1.0 stays out of this follow-up.' 2>&1) \
    && [[ $out == *"card $TKC keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] || fail "decide $TKC of a blocked follow-up failed: $out"
  out=$(CONVEYOR_NOW=1764470640 loop decide "$TKC" 'No retake when the burst is missing.' 2>&1) || fail "the second decide $TKC failed: $out"
  out=$(loop retry "$TKC" --fresh 2>&1) || fail "retry $TKC --fresh of the blocked follow-up failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$c2" ] && [ "$c2" != "$TKC" ] || fail "the pick after retry $TKC --fresh did not take a new card of the follow-up: $(cat "$T/$CASE/run.out")"
  fx_in 'brief "'"$c2"'" "$(testcardissue "'"$c2"'")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"a short burst is not handled"*"## Owner decisions"*"Scope: the Findings section above is the review finding"*"### The owner's decision of 2025-11-30T02:43:00Z"*"> Leave the paper settings out of the plan."$'\n'"> A short burst is retaken once."$'\n'">"$'\n'"> Release fix: 1.1.0 stays out of this follow-up."*"### The owner's decision of 2025-11-30T02:44:00Z"*"> No retake when the burst is missing."* ]] \
    || fail "the brief of card $c2, given back by retry $TKC --fresh after two decisions, does not hold the finding and both decisions in order: $out"
  [ "$(grep -c '^## Owner decisions$' <<<"$out")" = 1 ] || fail "the brief of card $c2 has the decisions heading more than once: $out"
}

# D2 of #1969. Bug it catches: a decision recorded on a follow-up in flight or landed would change nothing its card
# builds, or would be lost, while the Foreman believed it kept. Each is refused naming the card's state, and the body
# stays as it was, also once the engine has trimmed the landed card's entry. So is a decision on a card with a GitHub
# issue of its own, and an empty one.
t_tcdecidelate() {
  tkfu; local out was
  loop retry "$TKC" > /dev/null 2>&1 || fail "retry $TKC of the blocked follow-up failed"
  fx_in 'locked pick "" "" "[]"'; TKC=$(cut -d' ' -f1 "$T/$CASE/run.out"); was=$(tkbody)
  if out=$(loop decide "$TKC" 'Leave the paper settings out.' 2>&1); then fail "decide $TKC of a follow-up in flight was accepted: $out"; fi
  [[ $out == *"card $TKC is in flight (its last step is picked)"*"nothing changed" ]] && [ "$(tkbody)" = "$was" ] || fail "decide $TKC of a follow-up in flight did not refuse naming its state, or changed its body: $out $(tkbody)"
  jq -cn --arg c "$TKC" '{card: $c, issue: 0, step: "landed", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: ""}' >> "$ST/cards.jsonl"
  if out=$(loop decide "$TKC" 'Leave the paper settings out.' 2>&1); then fail "decide $TKC of a landed follow-up was accepted: $out"; fi
  [[ $out == *"card $TKC has landed"*"nothing changed" ]] && [ "$(tkbody)" = "$was" ] || fail "decide $TKC of a landed follow-up did not refuse naming its state, or changed its body: $out $(tkbody)"
  # The engine trims a landed card's entry from the record (tcput()): decide then reads its card lines, not only the record.
  jq -c --arg e "$TKU" '.cards |= map(select(.id != $e))' "$ST/testactions/cards.json" > "$T/$CASE/cards.json" && cp "$T/$CASE/cards.json" "$ST/testactions/cards.json"
  was=$(jq -c . "$ST/testactions/cards.json")
  if out=$(loop decide "$TKC" 'Leave the paper settings out.' 2>&1); then fail "decide $TKC of a landed follow-up with its entry trimmed was accepted: $out"; fi
  [[ $out == *"card $TKC has landed"*"nothing changed" ]] && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] \
    || fail "decide $TKC of a landed follow-up with its entry trimmed did not say it landed, or changed the record: $out $(cat "$ST/testactions/cards.json")"
  # D2 of #2108, D2 of #2720: an id of GitHub issue 7 that names no card is refused as no card id, and the record of
  # the cards with no GitHub issue stays as it was.
  was=$(jq -c . "$ST/testactions/cards.json")
  if out=$(loop decide c20261101T000000-r-7 'Leave it.' 2>&1); then fail "decide c20261101T000000-r-7, an id of GitHub issue 7 with no card, was accepted: $out"; fi
  [[ $out == *"c20261101T000000-r-7 is no card id; nothing changed"* ]] && [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] \
    || fail "decide c20261101T000000-r-7, an id of GitHub issue 7 with no card, did not refuse it as no card id, or changed the record: $out"
  if out=$(loop decide "$TKC" '  ' 2>&1); then fail "decide $TKC with a blank decision was accepted: $out"; fi
  [[ $out == *"usage: conveyor.sh decide <card id> <decision>"* ]] || fail "decide $TKC with a blank decision did not print its usage: $out"
}

# D1 of #2108. Bug it catches: decide refused a split part with no GitHub issue (it is no review follow-up), so a part
# blocked on the owner's question could only be given back with no answer, and blocked again on the same question. The
# decision is kept on the blocked part's body under the decisions heading, with a scope line about the part's own text
# (it has no Findings section), and the brief of the part's next card holds it.
t_tcdecidepart() {
  local b=$'Follow-up of #7: slice 1 of 2.\n\n## Done when\n- one done' p c2 out
  tcsetup
  fx_in 'tcadd "" "A part" "$b" "" "Split part of #7" "$(jq -cn --arg f "$FOLLOWUP" "[\$f]")" 7'
  p=$(cat "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $p =~ -0$ ]] || fail "the split part card was not filed: $p"
  fx_in 'locked pick "" "" "[]"'; [ "$RC" = 0 ] && [ "$(cut -d' ' -f1 "$T/$CASE/run.out")" = "$p" ] || fail "the pick did not take the split part $p: $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$p" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: the session changed nothing and waits for the owner'"'"'s decision"}' >> "$ST/cards.jsonl"
  out=$(CONVEYOR_NOW=1764470580 loop decide "$p" 'Option 2: the runner records the manifests.' 2>&1) \
    && [[ $out == *"card $p keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] || fail "decide $p of a blocked split part with no GitHub issue failed: $out"
  out=$(loop retry "$p" --fresh 2>&1) || fail "retry $p --fresh of the blocked split part failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$c2" ] && [ "$c2" != "$p" ] || fail "the pick after retry $p --fresh did not take a new card of the split part: $(cat "$T/$CASE/run.out")"
  fx_in 'brief "'"$c2"'" "$(testcardissue "'"$c2"'")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"- one done"*"## Owner decisions"*"Scope: the text above is the split part"*"### The owner's decision of 2025-11-30T02:43:00Z"*"> Option 2: the runner records the manifests."* ]] \
    || fail "the brief of card $c2, given back by retry $p --fresh after decide $p, does not hold the part's text and the decision: $out"
  [[ $out != *"Findings section"* ]] || fail "the brief of split part card $c2 scopes the decision by a Findings section it has not: $out"
}

# D1 of #2586. Bug it catches: decide refused every card with no GitHub issue that was no follow-up, split part or
# release notes card, so a suite plan card (from the Tests page) blocked on the owner's question could only be given
# back with no answer, and blocked again on it. The decision is kept on the card's body under the decisions heading,
# with the scope line of a card that has none of its own (DECIDECARD), and the brief of the card's next card holds it.
# A Tests page card of a test file (kind test) is kept the same way.
t_tcdecideplan() {
  local b=$'Share one fixture across the cases of f.test.sh.\n\n## Done when\n- one fixture' p c2 out
  tcsetup
  fx_in 'tcadd "" "Share one fixture" "$b" "" "Suite plan"'
  p=$(cat "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $p =~ -0$ ]] || fail "the suite plan card was not filed: $p"
  fx_in 'locked pick "" "" "[]"'; [ "$RC" = 0 ] && [ "$(cut -d' ' -f1 "$T/$CASE/run.out")" = "$p" ] || fail "the pick did not take the suite plan card $p: $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$p" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: NEEDS-OWNER: one fixture for all cases or one per case"}' >> "$ST/cards.jsonl"
  out=$(CONVEYOR_NOW=1764470580 loop decide "$p" 'One fixture for all cases.' 2>&1) \
    && [[ $out == *"card $p keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] || fail "decide $p of a blocked suite plan card with no GitHub issue failed: $out"
  out=$(loop retry "$p" --fresh 2>&1) || fail "retry $p --fresh of the blocked suite plan card failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$c2" ] && [ "$c2" != "$p" ] || fail "the pick after retry $p --fresh did not take a new card of the suite plan entry: $(cat "$T/$CASE/run.out")"
  fx_in 'brief "'"$c2"'" "$(testcardissue "'"$c2"'")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"- one fixture"*"## Owner decisions"*"Scope: the text above is the card, as it was filed."*"### The owner's decision of 2025-11-30T02:43:00Z"*"> One fixture for all cases."* ]] \
    || fail "the brief of card $c2, given back by retry $p --fresh after decide $p, does not hold the card's text and the decision: $out"
  tcask f.test.sh 'Optimize the test file f.test.sh' 'Make it cheaper.'
  p=$(jq -r '.cards[] | select(.file == "f.test.sh") | .id' "$ST/testactions/cards.json")
  out=$(loop decide "$p" 'Leave the slow case.' 2>&1) || fail "decide $p of a Tests page card of a test file, not picked yet, failed: $out"
  [[ $(jq -r --arg e "$p" '.cards[] | select(.id == $e) | .body' "$ST/testactions/cards.json") == *"## Owner decisions"$'\n\n'"Scope: the text above is the card, as it was filed."*"> Leave the slow case." ]] \
    || fail "decide $p did not keep the decision on the Tests page card's body: $(jq -c . "$ST/testactions/cards.json")"
}

# tkplans <reason> <reason>: tcsetup and two suite plan cards, both picked, then each blocked at 2026-11-01T00:01:00Z
# with its reason (blocked before the second pick, the first could be given back by that pick: testpick()); their card
# ids in $TKA and $TKB.
tkplans() {
  local b=$'Share one fixture across the cases.\n\n## Done when\n- one fixture' c
  tcsetup
  fx_in 'tcadd "" "Share one fixture" "$b" "" "Suite plan" && tcadd "" "Share one fixture again" "$b" "" "Suite plan"'
  [ "$RC" = 0 ] || fail "the two suite plan cards were not filed: $(cat "$T/$CASE/run.out")"
  for _ in 1 2; do
    fx_in 'locked pick "" "" "[]"'; c=$(cut -d' ' -f1 "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $c =~ -0$ ]] || fail "the pick took no suite plan card: $c"
    [ -z "$TKA" ] && TKA=$c || TKB=$c
  done
  for c in "$TKA|$1" "$TKB|$2"; do
    jq -cn --arg c "${c%%|*}" --arg r "${c#*|}" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: $r}' >> "$ST/cards.jsonl"
  done
}
tkgone() { [ -z "$(jq -c --arg c "$1" 'select(.card == $c)' "$ST/cards.jsonl")" ]; } # card $1 was given back: its lines moved out

# D3 of #2586. Bug it catches: `retry` gave back a card blocked on the owner's decision with no answer kept, so its next
# card asked the same and blocked again. With no decision, or only one kept before the block, retry and retry --fresh
# refuse with exit 2 naming decide and --no-decision, and the card stays blocked; after decide, the same retry takes it.
# Review E3: plain retry --no-decision takes a card blocked with NEEDSOWNER with no decision; the flag given twice is
# refused with the usage.
t_tcretryasked() {
  local TKA='' TKB='' out rc f
  tkplans "build: the session changed nothing and waits for the owner's decision: one fixture or one per case" \
    "build: the session changed nothing and waits for the owner's decision: Which fixture?"
  CONVEYOR_NOW=1764470580 loop decide "$TKA" 'An old answer, given before the block.' >/dev/null 2>&1 || fail "decide $TKA before its block failed"
  for f in '' --fresh; do
    out=$(loop retry "$TKA" $f 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"card $TKA waits for the owner's decision"*"\`conveyor.sh decide $TKA <decision>\`"*"\`conveyor.sh retry $TKA --no-decision\`"*"nothing changed" ]] && ! tkgone "$TKA" \
      || fail "retry $TKA $f of a card blocked with NEEDSOWNER and only a decision older than the block did not refuse naming decide and --no-decision, or gave it back: exit $rc: $out"
  done
  CONVEYOR_NOW=1793491320 loop decide "$TKA" 'One fixture for all cases.' >/dev/null 2>&1 || fail "decide $TKA after its block failed"
  out=$(loop retry "$TKA" 2>&1) && tkgone "$TKA" || fail "retry $TKA after decide did not give it back: $out"
  out=$(loop retry "$TKB" --no-decision --no-decision 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"usage: conveyor.sh retry <issue | card id> [--fresh] [--no-decision]"* ]] && ! tkgone "$TKB" \
    || fail "retry $TKB --no-decision --no-decision was not refused with the usage, or gave the card back: exit $rc: $out"
  out=$(loop retry "$TKB" --no-decision 2>&1) && tkgone "$TKB" || fail "retry $TKB --no-decision of a card blocked with NEEDSOWNER and no decision did not give it back: $out"
}
# Bug it catches: `retry --no-decision --fresh` of a card whose session asked the owner (ASKSOWNER), with no decision,
# stopped giving it back, and no case ran the two flags together. retry --fresh alone refuses it, naming --no-decision.
t_tcretryaskfresh() {
  local TKA='' TKB='' out rc
  tkplans "build: the session changed nothing and asks the owner: Which fixture?" "test: 2 cases fail"
  out=$(loop retry "$TKA" --fresh 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"\`conveyor.sh retry $TKA --no-decision\`"* ]] && ! tkgone "$TKA" || fail "retry $TKA --fresh of a card blocked with ASKSOWNER and no decision did not refuse naming --no-decision: exit $rc: $out"
  out=$(loop retry "$TKA" --no-decision --fresh 2>&1) && tkgone "$TKA" || fail "retry $TKA --no-decision --fresh of a card blocked with ASKSOWNER and no decision did not give it back: $out"
}

# Review E1. Bug it catches: `retry <umbrella>` gave back a slice blocked on the owner's decision with no decision kept,
# which `retry <slice card>` refuses. It gives back the slice blocked for another reason, refuses the other naming
# decide, and `retry <umbrella> --no-decision` gives that one back.
t_tcretryumbrella() {
  local TKA='' TKB='' out rc
  tkplans "build: the session changed nothing and waits for the owner's decision: one fixture or one per case" "test: 2 cases fail"
  jq -c --arg a "$TKA" --arg b "$TKB" '[.cards[] | select(.card == $a or .card == $b) | .id] as $ids
    | {card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:30Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", repo: "main",
      split: {mode: "on", hash: "h", verdict: "split", why: "", size: {doneWhen: 2, files: 1, areas: 0, chars: 9}, cards: $ids, filed: []}}' \
    "$ST/testactions/cards.json" >> "$ST/cards.jsonl"
  out=$(loop retry 7 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"card $TKA, could not be given back"*"card $TKA waits for the owner's decision"*"\`conveyor.sh decide $TKA <decision>\`"* ]] && ! tkgone "$TKA" && tkgone "$TKB" \
    || fail "retry 7 of the umbrella gave back its slice $TKA blocked with NEEDSOWNER and no decision, or not its slice $TKB blocked for another reason: exit $rc: $out"
  out=$(loop retry 7 --no-decision 2>&1) && tkgone "$TKA" || fail "retry 7 --no-decision of the umbrella did not give back its slice $TKA: $out"
}

# Review E2. Bug it catches: `retry <issue> --usd <dollars>` gave back a card blocked on the owner's decision with no
# decision kept, as the raise skipped the check. It refuses, keeps no raise, and the card stays blocked. Issue #9 is
# open and read, with no comment of the owner (exit 2, not the unread issue's 1); once the owner comments after the
# block, the same retry gives the card back with the raise (bug: --usd refused after the owner answered).
t_tcretryusd() {
  local out rc c=c20261101T000000-main-0
  tcsetup; issue 9 2026-01-01 | jq -cs 'map(.comments = [])' > "$STUB/issues.json"
  jq -cn --arg c "$c" '{card: $c, issue: 9, tokens: {claude: 0, codex: 0}, sha: "", reason: ""} | (. + {step: "picked", time: "2026-11-01T00:00:00Z", result: "ok"}),
    (. + {step: "blocked", time: "2026-11-01T00:01:00Z", result: "blocked", reason: "build: the session changed nothing and waits for the owner'"'"'s decision: a or b"})' >> "$ST/cards.jsonl"
  out=$(loop retry 9 --usd 100 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card $c of issue #9 waits for the owner's decision, and no edit of the issue's body and no comment of the owner on it came after"*"\`conveyor.sh retry 9 --no-decision\`"* ]] && ! tkgone "$c" \
    && [ "$(jq -c '.usdraise // {}' "$ST/control.json" 2>/dev/null)" = '{}' ] \
    || fail "retry 9 --usd 100 of a card blocked with NEEDSOWNER and no decision did not refuse, gave it back or kept the raise: exit $rc: $out $(cat "$ST/control.json" 2>&1)"
  jq -c '.[0].comments = [{authorAssociation: "OWNER", author: {login: "o"}, body: "Take a.", createdAt: "2026-11-01T00:02:00Z"}]' "$STUB/issues.json" > "$STUB/i9" && mv "$STUB/i9" "$STUB/issues.json"
  out=$(loop retry 9 --usd 100 2>&1) && tkgone "$c" && [ "$(jq -c '.usdraise | keys' "$ST/control.json" 2>/dev/null)" = '["9"]' ] \
    || fail "retry 9 --usd 100 after the owner's comment on #9 did not give the card back with the raise: $out $(cat "$ST/control.json" 2>&1)"
}

# D4 of #2586. Bug it catches: the check of a decision held back a card blocked for another reason, among them one
# whose session asked through decision.json options (askowner(), lib/decision.sh). Each is given back with no decision.
t_tcretryother() {
  local TKA='' TKB='' out c
  tkplans "test: 2 cases fail" "build: it asked the owner a decision, but only a Claude build session can ask, as the answer resumes it"
  for c in "$TKA" "$TKB"; do out=$(loop retry "$c" 2>&1) && tkgone "$c" || fail "retry $c of a card blocked for another reason than the owner's question was refused: $out"; done
}

# D1 of #2586, review E1. Bug it catches: decide refused a blocked main-red fix card, which has no entry of the cards
# with no GitHub issue (its stand-in is its entry of MAINRED, redissue()), so its next fix card was built with no
# answer to the question it blocked on. Two decisions go on that entry alone, in order under one heading, and the body
# its next card reads ends with them.
t_tcdecidered() {
  setup '[]'; local c=c20261128T000000-main-0 out
  fx_in 'jq -cn --arg c '"$c"' '\''{reds: [{sha: "abc", card: $c, cases: [{case: "x.test.sh: t_one", files: ["x.test.sh"], by: "c1", last: ""}]},
      {sha: "def", card: "c20261128T000001-main-0", cases: [{case: "y.test.sh: t_two", files: ["y.test.sh"], by: "c1", last: ""}]}]}'\'' > "$MAINRED" \
    && append "$(line '"$c"' 0 picked ok "{\"title\": \"Main is red: x\", \"mainRed\": \"abc\"}")" && append "$(line '"$c"' 0 blocked fail "{\"reason\": \"build: NEEDS-OWNER: fix the case or the runner\"}")"'
  [ "$RC" = 0 ] || fail "the main-red fixture could not be made: $(cat "$T/$CASE/run.out")"
  out=$(CONVEYOR_NOW=1764470580 loop decide "$c" $'Fix the case, not the runner.\nKeep x.test.sh.' 2>&1) && [[ $out == *"card $c keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    || fail "decide $c of a blocked main-red fix card failed: $out"
  out=$(CONVEYOR_NOW=1764470640 loop decide "$c" 'No skip.' 2>&1) || fail "the second decide $c failed: $out"
  fx_in 'redissue '"$c"' | jq -r .body; jq -c "[.reds[1].decided]" "$MAINRED"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"Done when: the cases pass on main."$'\n\n'"## Owner decisions"$'\n\n'"Scope: the text above is the card, as it was filed."*"### The owner's decision of 2025-11-30T02:43:00Z"$'\n\n'"> Fix the case, not the runner."$'\n'"> Keep x.test.sh."$'\n\n'"### The owner's decision of 2025-11-30T02:44:00Z"$'\n\n'"> No skip."$'\n''[null]' ]] \
    && [ "$(grep -c '^## Owner decisions$' <<<"$out")" = 1 ] \
    || fail "after two decisions on main-red fix card $c, the body its next card reads does not end with both in order under one heading, or the other entry got them: $out"
}

# D1 and D2 of #2547. Bug it catches: a split part blocked with its options in its block reason (no decision line), and
# `decide <card> 2` fell back to carddecide(), which kept "> 2" as the owner's decision. A bare number with no asked
# decision is refused with exit 2 and the body is unchanged; a decision in words that starts with that number is kept.
t_tcdecidenumber() {
  local b=$'Follow-up of #7: slice 1 of 2.\n\n## Done when\n- one done' p out was
  tcsetup
  fx_in 'tcadd "" "A part" "$b" "" "Split part of #7" "$(jq -cn --arg f "$FOLLOWUP" "[\$f]")" 7'
  p=$(cat "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $p =~ -0$ ]] || fail "the split part card was not filed: $p"
  fx_in 'locked pick "" "" "[]"'; [ "$RC" = 0 ] && [ "$(cut -d' ' -f1 "$T/$CASE/run.out")" = "$p" ] || fail "the pick did not take the split part $p: $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$p" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: the session changed nothing and waits for the owner'"'"'s decision: (a) one (b) two"}' >> "$ST/cards.jsonl"
  was=$(jq -c . "$ST/testactions/cards.json")
  out=$(loop decide "$p" 2 2>&1); local rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card $p waits on no decision its build session asked"*"give the decision in words; nothing changed" ]] \
    || fail "decide $p 2, on a blocked split part with no decision line, did not exit 2 naming no asked decision: exit $rc: $out"
  [ "$(jq -c . "$ST/testactions/cards.json")" = "$was" ] && [[ $was != *"Owner decisions"* ]] \
    || fail "decide $p 2, on a blocked split part with no decision line, changed the card record: $(jq -c . "$ST/testactions/cards.json")"
  out=$(CONVEYOR_NOW=1764470580 loop decide "$p" '2: the runner records the manifests.' 2>&1) \
    && [[ $out == *"card $p keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] || fail "decide $p '2: the runner records the manifests.' was not kept: $out"
  [[ $(jq -r --arg c "$p" '.cards[] | select(. as $e | $c | IN($e.id, $e.card, ($e.was // [])[])) | .body' "$ST/testactions/cards.json") == *"## Owner decisions"*"> 2: the runner records the manifests." ]] \
    || fail "decide $p '2: the runner records the manifests.' did not keep the text in the part's body: $(jq -c . "$ST/testactions/cards.json")"
}

# D1 of #2146. Bug it catches: decide refused a release notes card (kind issue, label "Release notes", no GitHub
# issue), so the owner's answer to the question its session blocked on reached no retry, and the retried card asked
# the same question and blocked again. The decision is kept on the notes card's body below its draft, with a scope line
# about the card's own text, and the brief of its next card holds the draft and the decision. A notes-labelled entry
# with a parent is no card release-prep of an older engine filed: its decision is kept under DECIDECARD, not DECIDENOTES.
t_tcdecidenotes() {
  local b=$'Add the release notes of 1.17.0 to main.\n\n~~~\n# 1.17.0\n\n- one change\n~~~' p c2 out
  tcsetup
  fx_in 'tcadd "" "Release notes 1.17.0: add docs/releases/1.17.0.md" "$b" "" "Release notes"'
  p=$(cat "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $p =~ -0$ ]] || fail "the release notes card was not filed: $p"
  fx_in 'locked pick "" "" "[]"'; [ "$(cut -d' ' -f1 "$T/$CASE/run.out")" = "$p" ] || fail "the pick did not take the notes card $p: $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$p" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: NEEDS-OWNER: keep the draft heading or rename it"}' >> "$ST/cards.jsonl"
  out=$(CONVEYOR_NOW=1764470580 loop decide "$p" 'Keep the heading as it is.' 2>&1) \
    && [[ $out == *"card $p keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] || fail "decide $p of a release notes card blocked with NEEDS-OWNER failed: $out"
  out=$(loop retry "$p" --fresh 2>&1) || fail "retry $p --fresh of the blocked notes card failed: $out"
  fx_in 'locked pick "" "" "[]"'; c2=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ -n "$c2" ] && [ "$c2" != "$p" ] || fail "the pick after retry $p --fresh did not take a new card of the notes entry: $(cat "$T/$CASE/run.out")"
  fx_in 'brief "'"$c2"'" "$(testcardissue "'"$c2"'")" header'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [[ $out == *"- one change"$'\n'"~~~"*"## Owner decisions"*"Scope: the text above is the release notes card"*"### The owner's decision of 2025-11-30T02:43:00Z"*"> Keep the heading as it is."* ]] \
    || fail "the brief of card $c2, given back by retry $p --fresh after decide $p, does not hold the notes draft and the decision: $out"
  fx_in 'tcadd "" "Release notes 1.18.0: add docs/releases/1.18.0.md" "$b" "" "Release notes" "" 7'
  p=$(cat "$T/$CASE/run.out")
  out=$(loop decide "$p" 'Leave it.' 2>&1) || fail "decide $p of a notes-labelled entry with a parent failed: $out"
  out=$(jq -r --arg e "$p" '.cards[] | select(.id == $e) | .body' "$ST/testactions/cards.json")
  [[ $out == *"Scope: the text above is the card, as it was filed."*"> Leave it." && $out != *"release notes card"* ]] \
    || fail "decide $p of a notes-labelled entry with a parent did not keep the decision under the scope line of a card with none of its own: $out"
}
