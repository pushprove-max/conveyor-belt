#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the notes card of the release under way goes past a pause (pick(), lib/pick.sh; pausepick() and
# pausenotes(), lib/relfix.sh), and no other card does. The pause also holds the loop's pick of the control record's now
# list (NOWONLY): it takes no card, not even the notes card.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

RPX=c20261130T035131-x-0 RPY=c20261130T035000-x-0
# rpcards: two cards with no issue, queued: Y, older, then X, the notes card of release 1.1.0.
rpcards() {
  mkdir -p "$ST/testactions" && jq -cn --arg x "$RPX" --arg y "$RPY" '{cards: [
    {file: null, title: "y", body: "Do y.", time: "2026-11-30T03:50:00Z", id: $y, card: null},
    {file: null, title: "Release notes 1.1.0: add them", body: "Add the notes.", time: "2026-11-30T03:51:31Z", id: $x, card: null, label: "Release notes"}]}' \
    > "$ST/testactions/cards.json" || fail "the fixture could not be made"
}
# nprec <json>: the project's release record.
nprec() { mkdir -p "$T/$CASE/cards/release" && printf '%s\n' "$1" > "$T/$CASE/cards/release/run.json" || fail "the fixture could not be made"; }
# rppick [percent] [held lanes]: one pick, as a paused or stopped loop's turn asks it (no open issues: the loop asks for
# none unless it runs), with the usage reading's percent and, below the cap, the lanes held (LANESHELD, a json list).
# RPOUT is the line the pick printed, its log lines left out. It runs in no subshell, so a pick that fails ends the case
# and is never read as a pick that took nothing.
rppick() {
  fx_in "${2:+LANESHELD='$2' }locked pick \"\" \"${1:-}\" \"\""
  [ "$RC" = 0 ] || fail "the pick (percent ${1:-none}, held ${2:-none}) failed (exit $RC): $(cat "$T/$CASE/run.out")"
  RPOUT=$(grep -v '^conveyor:' "$T/$CASE/run.out") || RPOUT=''
}
# rpline <card> <step> [reason] [more fields, a json object]: a line of the card records, as the engine writes one.
rpline() { jq -cn --arg c "$1" --arg s "$2" --arg r "${3:-}" --argjson m "${4:-{\}}" '{card: $c, issue: 0, step: $s, time: "2026-11-30T03:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: $r, repo: "main"} + $m' >> "$ST/cards.jsonl" || fail "the fixture could not be made"; }
RPWAIT='{"kind":"release","step":"release-prep","version":"1.1.0","ended":"2026-11-30T03:51:31Z","state":"waiting","restarted":null,"notes":{"card":"'$RPX'","then":"prep","mode":null,"machine":null}}'

# Bug it catches (#1986): a paused loop picked no card at all, so release-prep's notes card stayed unpicked and the
# release waited on it with no end; or a fix let every queued card past the pause, not the notes card alone. Paused,
# with no release record, a record of a release that no longer waits, and one that names no card the pick reads, the
# pause holds both cards; with the record waiting on notes card X, the pick takes X, and the next pick takes nothing (Y waits).
t_releasepause() {
  setup '[]'; rpcards
  loop control pause > /dev/null || fail "control pause was refused"
  rppick; [ -z "$RPOUT" ] || fail "paused, with no release record, a card was picked: $(cat "$T/$CASE/run.out")"
  nprec "$(jq -c '.state = "passed" | .restarted = "2026-11-30T04:00:00Z"' <<<"$RPWAIT")"
  rppick; [ -z "$RPOUT" ] || fail "paused, with release 1.1.0 no longer waiting on its notes card, a card was picked: $(cat "$T/$CASE/run.out")"
  nprec "$(jq -c '.notes.card = 7' <<<"$RPWAIT")"
  rppick; [ -z "$RPOUT" ] && grep -q "could not be read as a release that waits on its notes card" "$T/$CASE/run.out" \
    || fail "paused, with a waiting record whose notes card is not an id, a card was picked or the log did not say why: $(cat "$T/$CASE/run.out")"
  nprec 'not json'
  rppick; [ -z "$RPOUT" ] || fail "paused, with a release record that is not JSON, a card was picked: $(cat "$T/$CASE/run.out")"
  nprec "$RPWAIT"
  rppick; [ "$RPOUT" = "$RPX 0 false" ] || fail "paused, with release 1.1.0 waiting on notes card $RPX, the pick did not take it: $(cat "$T/$CASE/run.out")"
  rppick; [ -z "$RPOUT" ] || fail "paused, after the notes card $RPX was picked, another card ($RPY) went past the pause: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#1986): a stop let the notes card through as a pause does. Stopped, with the record waiting on notes
# card X, the pick takes nothing.
t_releasepausestop() {
  setup '[]'; rpcards; nprec "$RPWAIT"
  loop control stop > /dev/null || fail "control stop was refused"
  rppick; [ -z "$RPOUT" ] || fail "stopped, with release 1.1.0 waiting on notes card $RPX, a card was picked: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the loop's pick of the control record's now list (NOWONLY, turnpick(), lib/run.sh) let the notes card
# past the pause, though it has no lanes. Paused, with the record waiting on notes card X, the now pick exits 0 and
# takes nothing.
t_releasepausenow() {
  setup '[]'; rpcards; nprec "$RPWAIT"
  loop control pause > /dev/null || fail "control pause was refused"
  fx_in 'NOWONLY=1 locked pick "" "" ""'
  [ "$RC" = 0 ] || fail "paused, the now pick (NOWONLY=1) failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ -z "$(grep -v '^conveyor:' "$T/$CASE/run.out")" ] \
    || fail "paused, with release 1.1.0 waiting on notes card $RPX, the now pick (NOWONLY=1) took a card: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the pause let the notes card past the usage guard and the free disk floor, as state() names a pause
# before either. Paused, with the record waiting on X: at the guard (90 % against a guard of 50) and under a disk floor
# no disk has, nothing is picked; below the guard, with the pack's floor, X is.
t_releasepauselimits() {
  setup '[]'; rpcards; nprec "$RPWAIT"
  loop control pause > /dev/null && loop control guard 50 > /dev/null || fail "control pause or control guard 50 was refused"
  rppick 90; [ -z "$RPOUT" ] || fail "paused, at 90 % with a guard of 50, the notes card $RPX was picked: $(cat "$T/$CASE/run.out")"
  tuned '.tunables.minFreeDiskGb = 1000000000' rppick 10
  [ -z "$RPOUT" ] || fail "paused, at 10 % under a free disk floor of 1000000000 GB, the notes card $RPX was picked: $(cat "$T/$CASE/run.out")"
  rppick 10; [ "$RPOUT" = "$RPX 0 false" ] || fail "paused, at 10 % with a guard of 50, the notes card $RPX was not picked: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the paused pick judged the usage guard with a reading of the account set before `control account`
# against the new control record, as its branch returned before the account check. Paused, guard 50, the record waiting
# on X: given 10 %, read for account first, after the account became second, nothing is picked; given the same 10 %
# with the record it was read for, X is.
t_releasepauseacct() {
  local old now
  export XDG_CONFIG_HOME=$T/$CASE/config; mkdir -p "$XDG_CONFIG_HOME/conveyor" "$T/$CASE/acct1" "$T/$CASE/acct2"
  jq -cn --arg a "$T/$CASE/acct1" --arg b "$T/$CASE/acct2" '{accounts: [{name: "first", configDir: $a}, {name: "second", configDir: $b}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  setup '[]'; rpcards; nprec "$RPWAIT"
  # The record after each account (control with no action prints it; an action prints one line).
  loop control pause > /dev/null && loop control guard 50 > /dev/null && loop control account first > /dev/null && old=$(loop control 2>/dev/null) \
    && loop control account second > /dev/null && now=$(loop control 2>/dev/null) || fail "control pause, guard 50, account first or account second was refused"
  fx_in 'locked pick "" 10 "" "$old"'
  [ "$RC" = 0 ] && [ -z "$(grep -v '^conveyor:' "$T/$CASE/run.out" | grep -v '^wait$')" ] \
    || fail "paused, given 10 % read for account first (pick \"\" 10 \"\" '$old') after the account became second, a card was picked: $(cat "$T/$CASE/run.out")"
  fx_in 'locked pick "" 10 "" "$now"'
  [ "$RC" = 0 ] && [ "$(grep -v '^conveyor:' "$T/$CASE/run.out")" = "$RPX 0 false" ] \
    || fail "paused, given 10 % read for account second (pick \"\" 10 \"\" '$now'), the notes card $RPX was not picked: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the paused pick wrote for cards the pause holds before it kept the notes card alone: it gave back a
# card blocked on its first build (TCRETRY) and blocked a split part that waits on a sibling shut without landing
# (partshut()). Paused, with the record waiting on X: X is picked, Y keeps its blocked line and is not given back, and
# part B gets no line.
t_releasepausewrites() {
  local a=c20261130T034000-x-0 b=c20261130T034001-x-0
  setup '[]'; mkdir -p "$ST/testactions"
  jq -cn --arg x "$RPX" --arg y "$RPY" --arg a "$a" --arg b "$b" '{cards: [
    {file: null, title: "y", body: "Do y.", time: "2026-11-30T03:50:00Z", id: $y, card: $y},
    {title: "Part one", body: "Do a.", time: "2026-11-30T03:40:00Z", id: $a, card: $a, label: "Split part of #7", parent: 7},
    {title: "Part two", body: "Do b.\n\nDepends on: \($a)", time: "2026-11-30T03:40:01Z", id: $b, card: null, label: "Split part of #7", parent: 7},
    {file: null, title: "Release notes 1.1.0: add them", body: "Add the notes.", time: "2026-11-30T03:51:31Z", id: $x, card: null, label: "Release notes"}]}' \
    > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  rpline "$RPY" picked '' "$(jq -cn --arg y "$RPY" '{title: "y", noIssue: "Card", entry: $y}')"; rpline "$RPY" blocked "the build failed"; rpline "$a" picked; rpline "$a" closed "shut by the owner"
  nprec "$RPWAIT"; loop control pause > /dev/null || fail "control pause was refused"
  rppick; [ "$RPOUT" = "$RPX 0 false" ] || fail "paused, with Y blocked and B waiting on shut A, the notes card $RPX was not picked: $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$RPY\") | .step" | tail -n 1)" = blocked ] && ! grep -qF "$RPY" "$ST/retried.jsonl" 2>/dev/null \
    || fail "paused, Y ($RPY), blocked on its first build, was given back: $(st "select(.card == \"$RPY\")")"
  [ -z "$(st "select(.card == \"$b\") | .step")" ] && [ "$(jq -r --arg b "$b" '.cards[] | select(.id == $b) | .card' "$ST/testactions/cards.json")" = null ] \
    || fail "paused, part B ($b), waiting on shut A, was written: $(st "select(.card == \"$b\")") $(jq -c --arg b "$b" '.cards[] | select(.id == $b)' "$ST/testactions/cards.json")"
}

# Bug it catches: the paused pick started the notes card (kind issue) on a lane that does not take its kind. Paused,
# cap 2, both lanes test only, no lending: X waits; with lane 2 open, X is picked.
t_releasepauselanes() {
  setup '[]'; rpcards; nprec "$RPWAIT"
  loop control pause > /dev/null && loop control cap 2 > /dev/null && loop control lanes '[["test"],["test"]]' > /dev/null \
    && loop control lanes lend off > /dev/null || fail "control pause, cap 2, lanes [[test],[test]] or lanes lend off was refused"
  rppick '' '[]'; [ -z "$RPOUT" ] || fail "paused, with lanes [[test],[test]] and no lending, the notes card $RPX was picked: $(cat "$T/$CASE/run.out")"
  loop control lanes '[["test"],[]]' > /dev/null || fail "control lanes [[test],[]] was refused"
  rppick '' '[]'; [ "$RPOUT" = "$RPX 0 false" ] || fail "paused, with lane 2 open, the notes card $RPX was not picked: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the pause kept the notes card's own first-build retry from it, so a notes card blocked on its first
# build stayed blocked and the release waited for a person. Paused, with X and Y both blocked on their first build and
# the record waiting on X: the pick gives X back and takes it again, and Y stays blocked and is not given back.
t_releasepauseretry() {
  setup '[]'; mkdir -p "$ST/testactions"
  jq -cn --arg x "$RPX" --arg y "$RPY" '{cards: [
    {file: null, title: "y", body: "Do y.", time: "2026-11-30T03:50:00Z", id: $y, card: $y},
    {file: null, title: "Release notes 1.1.0: add them", body: "Add the notes.", time: "2026-11-30T03:51:31Z", id: $x, card: $x, label: "Release notes"}]}' \
    > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  rpline "$RPY" picked '' "$(jq -cn --arg y "$RPY" '{title: "y", noIssue: "Card", entry: $y}')"; rpline "$RPY" blocked "the build failed"
  rpline "$RPX" picked '' "$(jq -cn --arg x "$RPX" '{title: "Release notes 1.1.0: add them", noIssue: "Release notes", entry: $x}')"; rpline "$RPX" blocked "the build failed"
  nprec "$RPWAIT"; loop control pause > /dev/null || fail "control pause was refused"
  # The pick's own line names a new card whose picked record's entry is the notes card: a pick that logs the retry and
  # then prints wait has not picked it.
  rppick; [ "${RPOUT#* }" = "0 false" ] && st "select(.card == \"${RPOUT%% *}\" and .step == \"picked\") | .entry" | grep -qxF "$RPX" \
    && grep -qF "card $RPX: retried once" "$T/$CASE/run.out" \
    || fail "paused, the notes card $RPX, blocked on its first build, was not given back and picked again (the pick printed \"$RPOUT\"): $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$RPY\") | .step" | tail -n 1)" = blocked ] && ! grep -qF "$RPY" "$ST/retried.jsonl" 2>/dev/null \
    || fail "paused, Y ($RPY), blocked on its first build, was given back: $(st "select(.card == \"$RPY\")")"
}
