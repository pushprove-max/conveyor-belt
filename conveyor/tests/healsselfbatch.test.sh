#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the rule Auto-file self-heals batches (rules.healbatch): the loop's step healsselfbatch()
# (lib/healsselfbatch.sh), which run() (lib/run.sh) calls at the turn it calls healsharmbatch(), files one queued
# Self-heals batch card for each area of the self-heals list with ready entries that are not harm entries.
# t_healsselfbatchrun calls serveeng() and nojobs(), from helpers/serve.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"

# sbentries <area> <effect> <first> <count>: that many entries of the self-heals list, ids h-<first>..., of that area
# and effect, each from card c0-1 of issue 1, which has landed (so none waits for its card). Each is written now, so
# the loop's expiry (rules.healsdays) never drops it before the step reads it, whatever the date of the run.
sbentries() {
  local i
  for ((i = $3; i < $3 + $4; i++)); do
    jq -cn --arg i "h-$i" --arg a "$1" --arg e "$2" --arg f "[P2] src/f$i.sh:3 fault $i. Proof: p" \
      '{id: $i, card: "c0-1", issue: 1, repo: "r", area: $a, finding: $f, why: "w", effect: $e, from: "review", time: (now | todate)}'
  done >> "$ST/selfheals.jsonl"
}
# sbsetup <control rules...>: a fresh main with no issue, the rules set, and card c0-1 landed. The batch cards are
# cards with no GitHub issue (followupissues off), so they are read from the Tests page's record.
sbsetup() {
  setup '[]'; landed 1 >> "$ST/cards.jsonl"
  loop control rules followupissues=off "$@" >/dev/null || fail "control rules did not take followupissues=off $*"
}
# The Self-heals batch cards filed, as [title, held, the number of entries it holds].
sbcards() {
  jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c <(cat "$ST/testactions/cards.json" 2>/dev/null || echo '{}') \
    '[$c[0].cards[]? | select(.title | startswith("Self-heals batch")) | .id as $id | [.title, (.held // false), ([$h[] | select(.batched == $id)] | length)]]'
}
sbcall() { fx_in 'healsselfbatch'; }

# Bug it catches: no loop step filed the self-heals entries, so they waited for a batch by hand. Through run() itself
# (one `run 1`): 12 ready entries of one area give one queued card of 10 of them. Then a second call, with its own
# timer fresh (a new process), files none while that card is open: else each minute files a second card of the area.
t_healsselfbatchrun() {
  local c
  sbsetup healbatch=on; sbentries area:engine self-heals 0 12
  tune '.tunables += {idle: 1, poll: 1}'
  # loop: run() is the step's one caller; this checks that its turn calls the step (a direct call cannot show that).
  serveeng "$SRC" 'nojobs; card() { :; }; run 1' > "$STUB/run.out" 2>&1
  c=$(sbcards)
  [ "$c" = '[["Self-heals batch: area:engine",false,10]]' ] \
    || fail "run 1 with healbatch on and 12 ready entries of area:engine did not file one queued card of 10: $c $(cat "$STUB/run.out")"
  sbcall
  [ "$(sbcards)" = "$c" ] || fail "healsselfbatch filed a second card of area:engine while its first is open: $(sbcards) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the step filed with the rule off, or read a record with no healbatch key as on.
t_healsselfbatchoff() {
  sbsetup healbatch=off; sbentries area:engine self-heals 0 12
  sbcall
  [ "$(sbcards)" = '[]' ] || fail "healsselfbatch with rules.healbatch false filed a card: $(sbcards) $(cat "$T/$CASE/run.out")"
  jq -c 'del(.rules.healbatch)' "$ST/control.json" > "$STUB/control.new" && mv "$STUB/control.new" "$ST/control.json" \
    || fail "the control record with no healbatch could not be written"
  sbcall
  [ "$(sbcards)" = '[]' ] || fail "healsselfbatch with a record with no rules.healbatch ($(cat "$ST/control.json")) filed a card: $(sbcards) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the step took harm entries (harmentry), which stay with the rule Harm batches, so with harmbatch off
# they were filed all the same.
t_healsselfbatchharm() {
  sbsetup healbatch=on harmbatch=off; sbentries area:engine harm 0 3
  sbcall
  [ "$(sbcards)" = '[]' ] || fail "healsselfbatch with harm entries alone filed a card: $(sbcards) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the filing healsharmbatch() shares with this step (healsbatchareas(), lib/healsharmbatch.sh) lost
# the harm title or entry test, so the rule Harm batches filed no harm card, or took a self-heals entry into it.
t_healsselfbatchharmcard() {
  local c
  sbsetup harmbatch=on; sbentries area:engine harm 0 2; sbentries area:engine self-heals 2 1
  fx_in 'healsharmbatch'
  c=$(jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c <(cat "$ST/testactions/cards.json" 2>/dev/null || echo '{}') \
    '[$c[0].cards[]? | .id as $id | [.title, ([$h[] | select(.batched == $id) | .effect] | unique)]]')
  [ "$c" = '[["Harm batch: area:engine",["harm"]]]' ] || fail "healsharmbatch with 2 harm and 1 self-heals entry did not file one harm card of the harm entries: $c"
}

# Bug it catches: one area's open card, or one area's filing, stopped the other area's card at the same turn.
t_healsselfbatchareas() {
  sbsetup healbatch=on; sbentries area:engine self-heals 0 2; sbentries area:board self-heals 2 3
  sbcall
  [ "$(sbcards | jq -c sort)" = '[["Self-heals batch: area:board",false,3],["Self-heals batch: area:engine",false,2]]' ] \
    || fail "healsselfbatch with entries in two areas did not file one card for each: $(sbcards) $(cat "$T/$CASE/run.out")"
}
