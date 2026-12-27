#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of a batch of the self-heals list with both cleanup and other entries: healsparts() (lib/heals.sh), which
# puts the cleanup entries on cards of their own, and the loop's filing healsbatchareas() (lib/healsharmbatch.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh" # sbsetup()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # nicards: the record of the cards with no GitHub issue

# sbsetup <control rules...> then hpentry <id> <effect> <age in seconds> [file stem]: a fresh main whose card c0-1 has landed
# (so no entry waits for its card), the rules set, and entries of area:engine of that age (the oldest leaves first).
hpentry() {
  jq -cn --arg i "$1" --arg e "$2" --argjson s "$3" --arg f "[P2] src/${4:-$1}.sh:3 fault. Proof: p" \
    '{id: $i, card: "c0-1", issue: 1, repo: "r", area: "area:engine", finding: $f, why: "w", effect: $e, from: "review", time: (now - $s | todate)}' \
    >> "$ST/selfheals.jsonl"
}
# The cards filed, in filing order: [the effects of the entries each holds].
hpcards() {
  jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c <(cat "$(nicards)" 2>/dev/null || echo '{}') \
    '[$c[0].cards[]? | .id as $id | [$h[] | select(.batched == $id) | .effect]]'
}

# Bug it catches (healsbatchareas(); #3188): the loop offered one part of an area's self-heals and cleanup entries
# together, and healsbatch() put them on two cards, so one turn queued two cards of one area where the rule files one.
# With 1 self-heals and 1 older cleanup entry, a turn files the cleanup card alone (its entry leaves first).
t_healspartsloop() {
  sbsetup healbatch=on; hpentry h-1 self-heals 60; hpentry h-2 cleanup 86400
  fx_in 'healsselfbatch'
  [ "$(hpcards)" = '[["cleanup"]]' ] \
    || fail "healsselfbatch with 1 self-heals and 1 older cleanup entry of one area did not file one cleanup card: $(hpcards) $(cat "$T/$CASE/run.out")"
}

# Slicing before grouping split a.sh across cards and put b.sh on the first card.
t_healspartsfiles() {
  sbsetup healbatch=on batchsize=2
  hpentry h-1 self-heals 60 b
  hpentry h-2 self-heals 300 a
  hpentry h-3 cleanup 240 a
  hpentry h-4 self-heals 180 c
  hpentry h-5 self-heals 120 a
  fx_in 'healsselfbatch && ! healsselfbatch final'
  [ "$RC" = 0 ] && [ "$(hpcards)" = '[["self-heals","self-heals"]]' ] \
    && jq -se '[.[] | select(.batched) | .id] == ["h-2","h-5"]' "$ST/selfheals.jsonl" >/dev/null \
    || fail "expected one open card with both a.sh self-heals entries: $(hpcards) $(cat "$T/$CASE/run.out")"
}

# Bug it catches (healsparts()): the cleanup cards came after the self-heals ones though their entry leaves the list
# first. With 1 older cleanup and 1 self-heals entry, `heals batch` files the cleanup card first.
t_healspartsorder() {
  sbsetup; hpentry h-1 self-heals 60; hpentry h-2 cleanup 86400
  fx_in 'healsbatch area:engine ""'
  [ "$RC" = 0 ] && [ "$(hpcards)" = '[["cleanup"],["self-heals"]]' ] \
    || fail "heals batch with 1 self-heals and 1 older cleanup entry did not file the cleanup card first (exit $RC): $(hpcards) $(cat "$T/$CASE/run.out")"
}

# Bug it catches (healsparts()): each kind's healsgroups() read rules.batchsize again, so one filing used two sizes.
# Must stay true: one filing packs by one read, while the owner (`control rules`, the other writer) may change the rule
# at any time; the change is forced in just after the first read. 6 self-heals and 6 cleanup entries at size 10 count
# 2 cards; a second read at 5 counted 3.
t_healspartsonce() {
  local i
  sbsetup batchsize=10
  for ((i = 0; i < 6; i++)); do hpentry "h-s$i" self-heals 60; hpentry "h-c$i" cleanup 60; done
  fx_in 'eval "$(declare -f healsbatchmax | sed "1s/healsbatchmax/hpmaxread/")"
    healsbatchmax() { local n; n=$(hpmaxread); jq -c ".rules.batchsize = 5" "$CONTROL" > "$CONTROL.n" && mv "$CONTROL.n" "$CONTROL"; echo "$n"; }
    healsbatch area:engine "" --count'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 2 ] \
    || fail "heals batch --count with 6 self-heals and 6 cleanup entries, rules.batchsize 10 changed to 5 after the first read, did not print 2 (exit $RC): $(cat "$T/$CASE/run.out")"
}
