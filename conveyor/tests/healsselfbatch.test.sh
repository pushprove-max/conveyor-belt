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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh" # sbsetup()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # nicards: the record of the cards with no GitHub issue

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
# The Self-heals batch cards filed, as [title, held, the number of entries it holds].
sbcards() {
  jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c <(cat "$ST/testactions/cards.json" 2>/dev/null || echo '{}') \
    '[$c[0].cards[]? | select(.title | startswith("Self-heals batch")) | .id as $id | [.title, (.held // false), ([$h[] | select(.batched == $id)] | length)]]'
}
sbcall() { fx_in 'healsselfbatch'; }
# sbsize <jq edit>: the control record's rules changed by the edit (the rule Batch card size, rules.batchsize).
sbsize() {
  jq -c "$1" "$ST/control.json" > "$STUB/control.new" && mv "$STUB/control.new" "$ST/control.json" \
    || fail "the control record could not be changed by $1"
}
# The entry counts of the cards filed, most first: [the number of entries each holds].
sbsizes() {
  jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c <(cat "$ST/testactions/cards.json" 2>/dev/null || echo '{}') \
    '[$c[0].cards[]? | .id as $id | [$h[] | select(.batched == $id)] | length] | sort | reverse'
}

# The Board offered P1 but the batch command refused it before filing.
t_healsbatchpriority() {
  local out
  sbsetup
  sbentries area:engine self-heals 1 1
  out=$(loop heals batch area:engine --held --prio P1 --title Batch h-1 2>&1) || fail "P1 batch refused: $out"
  jq -e 'any(.cards[]; .labels | index("P1"))' "$(nicards)" >/dev/null || fail "P1 batch lost its priority: $out"
}

# Bug it catches: the size of a batch card was the constant HEALSBATCHMAX, so rules.batchsize was not read. With it 5,
# the Board's count of 12 ready entries of one area is 3, and the filing makes cards of 5, 5 and 2.
t_healsbatchsize() {
  sbsetup; sbsize '.rules.batchsize = 5'; sbentries area:engine self-heals 0 12
  fx_in 'healsbatch area:engine "" --count'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 3 ] || fail "heals batch --count with rules.batchsize 5 and 12 entries did not print 3 (rc $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'healsbatch area:engine ""'
  [ "$(sbsizes)" = '[5,5,2]' ] || fail "heals batch with rules.batchsize 5 and 12 entries did not file cards of 5, 5 and 2: $(sbsizes) $(cat "$T/$CASE/run.out")"
  # Self-heals list: no case read the area label of a batch card with no GitHub issue, so a filing that dropped it passed.
  jq -e '[.cards[] | .labels | index("area:engine")] | length == 3 and all(. != null)' "$(nicards)" > /dev/null \
    || fail "a batch card of area:engine with no GitHub issue lacks the area:engine label: $(jq -c '[.cards[] | .labels]' "$(nicards)")"
  # Bug it catches: ctlcheck() takes 5.0 (a whole number) and jq 1.8 prints it as 5.0, which healsbatchmax() read as
  # no number and gave 10. 12 ready entries then counted 2 cards, not 3.
  sbsize '.rules.batchsize = 5.0'; sbentries area:engine self-heals 12 12
  fx_in 'healsbatch area:engine "" --count'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 3 ] || fail "heals batch --count with rules.batchsize 5.0 and 12 entries did not print 3 (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bugs it catches: (1) the record's check took a batchsize out of 1 to 20, or not whole, so a card of 21 or of 0
# entries was filed; such a record does not read, and healsbatchmax() gives 10. (2) A record with no rules.batchsize
# read no size (a card of every entry, or none filed), where it gives 10: the same 12 entries make cards of 10 and 2.
t_healsbatchsizenone() {
  local v
  sbsetup
  for v in 0 21 2.5 '"x"'; do
    sbsize ".rules.batchsize = $v"
    fx_in 'ctl >/dev/null 2>&1 && echo read; healsbatchmax'
    [ "$(cat "$T/$CASE/run.out")" = 10 ] || fail "a record with rules.batchsize $v read, or healsbatchmax() did not give 10: $(cat "$T/$CASE/run.out")"
  done
  sbsize 'del(.rules.batchsize)'; sbentries area:engine self-heals 0 12
  fx_in 'healsbatch area:engine ""'
  [ "$(sbsizes)" = '[10,2]' ] || fail "heals batch with no rules.batchsize ($(cat "$ST/control.json")) and 12 entries did not file cards of 10 and 2: $(sbsizes) $(cat "$T/$CASE/run.out")"
}

# Bugs it catches: (1) `control rules` did not take batchsize=<1-20>, so the owner could not set the rule; or it kept
# the value as the text "5", which the record's check refuses. (2) It took 0, 21 or a word, or changed the record
# before it refused one: each is refused with the usage text and the record keeps its 5.
t_healsbatchsizerule() {
  local v out
  setup '[]'
  out=$(loop control rules batchsize=5 2>&1) && [ "$(jq -c .rules.batchsize "$ST/control.json")" = 5 ] \
    || fail "control rules batchsize=5 did not save the number 5: $out; $(jq -c .rules.batchsize "$ST/control.json")"
  for v in 0 21 x; do
    out=$(loop control rules "batchsize=$v" 2>&1); [ $? = 2 ] && [[ $out == *"usage: conveyor.sh control"*"rules batchsize=<1-20>"* ]] \
      && [ "$(jq -c .rules.batchsize "$ST/control.json")" = 5 ] \
      || fail "control rules batchsize=$v was not refused with the usage text and the record kept at 5: $out; $(jq -c .rules.batchsize "$ST/control.json")"
  done
}

# Bug it catches: the loop's steps (healsbatchareas(), lib/healsharmbatch.sh) offered an area's entries 10 at a time
# whatever rules.batchsize says, so a turn filed cards of more than the rule's size. With it 5, a turn of
# healsselfbatch() and healsharmbatch() files one card of 5 for 12 self-heals entries and one of 5 for 12 harm entries.
t_healsbatchsizeloop() {
  local c
  sbsetup healbatch=on harmbatch=on; sbsize '.rules.batchsize = 5'
  sbentries area:engine self-heals 0 12; sbentries area:engine harm 12 12
  fx_in 'healsselfbatch; healsharmbatch'
  c=$(jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c <(cat "$ST/testactions/cards.json" 2>/dev/null || echo '{}') \
    '[$c[0].cards[]? | .id as $id | [.title, ([$h[] | select(.batched == $id)] | length)]] | sort')
  [ "$c" = '[["Harm batch: area:engine",5],["Self-heals batch: area:engine",5]]' ] \
    || fail "a turn with rules.batchsize 5, 12 self-heals and 12 harm entries did not file one card of 5 of each: $c $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a loop step read rules.batchsize to pick a part of 5 entries, then healsgroups() (through
# healsbatch()) read it again to pack that part. Must stay true: one filing packs by one read of the rule, while the
# owner (the other writer, `control rules`) may change it at any time. The owner's change is forced in at the weak
# point, just after the step's read: the record is set to 3 there, so a second read packs the 5 into cards of 3 and 2.
t_healsbatchsizeonce() {
  local c
  sbsetup healbatch=on harmbatch=on; sbsize '.rules.batchsize = 5'
  sbentries area:engine self-heals 0 12; sbentries area:engine harm 12 12
  fx_in 'eval "$(declare -f healsbatchmax | sed "1s/healsbatchmax/sbmaxread/")"
    sbrule() { jq -c ".rules.batchsize = $1" "$CONTROL" > "$CONTROL.n" && mv "$CONTROL.n" "$CONTROL"; }
    healsbatchmax() { local n; n=$(sbmaxread); sbrule 3; echo "$n"; }
    healsselfbatch; sbrule 5; healsharmbatch'
  c=$(jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c <(cat "$ST/testactions/cards.json" 2>/dev/null || echo '{}') \
    '[$c[0].cards[]? | .id as $id | [.title, ([$h[] | select(.batched == $id)] | length)]] | sort')
  [ "$c" = '[["Harm batch: area:engine",5],["Self-heals batch: area:engine",5]]' ] \
    || fail "with rules.batchsize 5 changed to 3 after each step's read, a turn did not file one card of 5 of each: $c $(cat "$T/$CASE/run.out")"
}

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

# Recent timer checks suppressed both batches after the last card parked its findings.
lastcardbatch() { # <starts left>
  sbsetup healbatch=on harmbatch=on
  sbentries area:engine self-heals 0 3
  sbentries area:engine harm 3 2
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "left=$1"'
    now=running started=1 old="" nopack="" swept=1 batchheld=""
    askend() { :; }
    runpushed() { return 0; }
    mv "$SELFHEALS" "$STUB/last" || exit 1
    jq -cs ".[0] | .id = \"prior\" | .batched = \"closed\"" "$STUB/last" > "$SELFHEALS" || exit 1
    healsharmbatch
    healsselfbatch
    cat "$STUB/last" >> "$SELFHEALS" || exit 1
    runfin'
  [ "$RC" = 0 ] && [ "$(sbcards)" = '[["Self-heals batch: area:engine",false,3]]' ] ||
    fail "exit with left=$1 missed the last card's batch: $(cat "$T/$CASE/run.out")"
  jq -es '[.[] | select(.effect == "harm" and .batched != null)] | length == 2' "$ST/selfheals.jsonl" >/dev/null ||
    fail "exit with left=$1 missed the last card's harm batch: $(cat "$T/$CASE/run.out")"
}
# Spending the last start skipped the next pick and its batch checks.
t_lastcardbatch() { lastcardbatch 0; }
# A run with unused starts skipped final filing when it ran out of issues.
t_lastcardbatchunused() { lastcardbatch 4; }
# Plain run and --only skipped final filing because their counter never reaches zero.
t_lastcardbatchunlimited() { lastcardbatch -1; }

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

# Bug it catches (healsgroups(), lib/heals.sh): test clusters went to the first part with room, in leave order. With
# source clusters of 10, 8 and 9 entries in src/a.sh, the test file's cluster of 1 (soonest to leave) took the 8's
# room, and its cluster of 2 fit nowhere: four cards (10, 9, 9, 2) where three of 10 hold them all.
t_healsgroupsbestfit() {
  local es
  setup '[]'
  es=$(jq -cn '[[["src/a.sh", 1, 10, 0], ["src/a.sh", 200, 8, 100], ["src/a.sh", 400, 9, 200], ["tests/a.test.sh", 1, 1, -50], ["tests/a.test.sh", 300, 2, 300]][]
    | . as [$f, $l, $n, $t] | range(0; $n) | {id: "h-\($f)-\($l + .)", finding: "[P2] \($f):\($l + .) fault. Proof: p", time: (1764547200 + $t + . | todate)}]')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'healsmap() { echo "{\"sources\": {\"src/a.sh\": [\"tests/a.test.sh\"]}, \"shared\": []}"; }
    HEALSBATCHN=10 healsgroups '"'$es'"' | jq -c "map(length) | sort"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[10,10,10]' ] \
    || fail "healsgroups of source clusters of 10, 8 and 9 and test clusters of 1 and 2 did not make three cards of 10 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h38a03dc56b88. Bug it catches (healsgroups(), lib/heals.sh): choosing fullest-fit inside one mapped
# group (parts of 8, 8, 10) over first-fit (9, 5, 6, 6) ignored how pack() later places three unmapped groups of 4:
# first-fit packs all into 4 cards (9, 5+4, 6+4, 6+4), while fullest-fit needed 5 cards.
t_healsgroupspackmin() {
  local es
  setup '[]'
  es=$(jq -cn '[[["conveyor/lib/heals.sh", 1, 2, 0], ["conveyor/lib/heals.sh", 200, 5, 100],
      ["conveyor/tests/healsact.test.sh", 1, 3, 200], ["conveyor/tests/healsact.test.sh", 200, 4, 300],
      ["conveyor/tests/healsact.test.sh", 400, 6, 400], ["conveyor/tests/healsact.test.sh", 600, 6, 500],
      ["conveyor/lib/u1.sh", 1, 4, 600], ["conveyor/lib/u2.sh", 1, 4, 700], ["conveyor/lib/u3.sh", 1, 4, 800]][]
    | . as [$f, $l, $n, $t] | range(0; $n) | {id: "h-\($f)-\($l + .)", finding: "[P2] \($f):\($l + .) fault. Proof: p", time: (1764547200 + $t + . | todate)}]')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'healsmap() { echo "{\"sources\": {\"conveyor/lib/heals.sh\": [\"conveyor/tests/healsact.test.sh\"]}, \"shared\": []}"; }
    HEALSBATCHN=10 healsgroups '"'$es'"' | jq length'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '4' ] \
    || fail "healsgroups packed clusters (2,5)+(3,4,6,6) and three unmapped groups of 4 into $(cat "$T/$CASE/run.out") cards, not 4 (exit $RC)"
}

# Bug it catches (healsbatchone(), lib/heals.sh): a parked [cleanup] FULOW entry written as self-heals before
# cleanmark(), batched by hand before healsparked() ran, was filed as cleanup but kept self-heals on the list. Its open
# harm batch card then did not hold the area (healssweepopen(), harmentry), so the loop could file a second.
t_healsbatchparkedclean() {
  sbsetup harmbatch=on
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -cn --arg w "$FULOW" "{id: \"h-1\", card: \"c0-1\", issue: 1, repo: \"r\", area: \"area:engine\", finding: \"[P2] [cleanup] src/f.sh:3 fault. Proof: p\", why: \$w, effect: \"self-heals\", from: \"review\", time: (now | todate)}" > "$SELFHEALS"
    healsbatch area:engine "" > /dev/null || exit 1
    jq -r .effect "$SELFHEALS"; healssweepopen area:engine "$SELFHEALS" && echo open || echo shut'
  [ "$RC" = 0 ] && [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = 'cleanup open ' ] \
    || fail "a parked [cleanup] entry stored as self-heals and batched by hand did not stay on the list as cleanup with its harm card open (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (healsbatch(), lib/heals.sh; #3188): a cleanup entry was packed on one card with self-heals entries,
# so that card had the type label and its cleanup was held to a test that must fail on main, which no cleanup has: the
# card blocked as having no test file. With 2 self-heals entries and 1 cleanup entry of one area, the filing makes two
# cards: the cleanup one alone, with no type label, and the 2 self-heals ones, with it.
t_healsbatchcleanapart() {
  sbsetup; sbentries area:engine self-heals 0 2; sbentries area:engine cleanup 2 1
  fx_in 'healsbatch area:engine "" > /dev/null && printf %s "$TYPE"'
  local c; c=$(jq -cn --slurpfile h "$ST/selfheals.jsonl" --slurpfile c "$(nicards)" --arg t "$(cat "$T/$CASE/run.out")" \
    '[$c[0].cards[] | .id as $id | [([$h[] | select(.batched == $id) | .effect] | sort), (.labels | index($t) != null)]] | sort')
  [ "$RC" = 0 ] && [ "$c" = '[[["cleanup"],false],[["self-heals","self-heals"],true]]' ] \
    || fail "heals batch with 2 self-heals and 1 cleanup entry did not put the cleanup on its own card with no type label (exit $RC): $c $(cat "$T/$CASE/run.out")"
}

# Bug it catches: one area's open card, or one area's filing, stopped the other area's card at the same turn.
t_healsselfbatchareas() {
  sbsetup healbatch=on; sbentries area:engine self-heals 0 2; sbentries area:board self-heals 2 3
  sbcall
  [ "$(sbcards | jq -c sort)" = '[["Self-heals batch: area:board",false,3],["Self-heals batch: area:engine",false,2]]' ] \
    || fail "healsselfbatch with entries in two areas did not file one card for each: $(sbcards) $(cat "$T/$CASE/run.out")"
}
