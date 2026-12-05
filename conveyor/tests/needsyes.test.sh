#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card held for the owner's yes (a lint policy change or a visible change), of a GitHub issue or of
# none, is put to the owner as one open decision, yes-<card>, in the decision ledger, which auto decide answers by its
# usual rules, and the answer "Approve and retry" takes the Board's Approve (yescards(), lib/needsask.sh, which
# needsask() runs). Each case with no issue starts from the real held card (cyblocked, helpers/cardyes.sh); the case of
# an issue's card from its records (nainit, helpers/needsask.sh). Each calls needsask() or the loop's job (needsjob())
# through fx_in (lib.sh), with the ledger in the case's folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/needsask.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/cardyes.sh"

# nyinit: the held card (CYCARD) and the ledger in the case's folder.
nyinit() { cyblocked; export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl; }
# nyrows: the ledger's rows of the card's yes decision, as one JSON list.
nyrows() { jq -cs --arg id "yes-$CYCARD" 'map(select(.id == $id))' "$CONVEYOR_LEDGER" 2>/dev/null || echo '[]'; }
# nyreason <jq filter>: the card's block reason changed by the filter, as the engine words another stop for the yes.
nyreason() {
  jq -c --arg c "$CYCARD" "if .card == \$c and .step == \"blocked\" then .reason |= ($1) else . end" "$ST/cards.jsonl" > "$T/$CASE/cards.new" \
    && mv "$T/$CASE/cards.new" "$ST/cards.jsonl" || fail "the block reason of $CYCARD could not be changed"
}
# nyyes: the card's approval lines, on the body that stands in for its issue.
nyyes() { jq -r --arg c "$CYCARD" '.cards[] | select(.card == $c) | .body' "$ST/testactions/cards.json" | grep '^Visible change approved:'; }

# D1. Bug it catches: a card held for the owner's yes to a lint policy change was put in no ledger decision, so auto,
# turned on for it, had nothing to answer, and the card waited for the owner. One pass puts one open decision,
# yes-<card>, naming the kind and the files first, with "Approve and retry" recommended; a second pass adds none.
t_needsyeslint() {
  nyinit; nyreason 'sub("^visible to customers or staff: "; "lint policy: ") | sub("yes: .*"; "yes: it changes lint policy: .conveyor/lint-traps.sh")'
  nask; nask
  jq -e --arg q "Card $CYCARD (#0) needs your yes on a lint policy change: .conveyor/lint-traps.sh. Add a Pay button." \
    'length == 1 and (.[0] | .question == $q and .proposedDefault == "Approve and retry" and .options == ["Approve and retry", "Leave it held"] and .answeredAt == null)' \
    <<<"$(nyrows)" > /dev/null || fail "two passes did not put one open decision yes-$CYCARD for the lint policy yes: $(nyrows) $(cat "$T/$CASE/run.out")"
}

# D2. Bug it catches: with auto on, a card held for a lint policy yes (the hold of D1) waited until the owner typed. One
# run of the loop's job (needsauto() runs auto decide; its second needsask pass takes the step) answers yes-<card>
# "Approve and retry", puts the "Visible change approved:" line naming the files on the card once, and gives it back.
t_needsyesauto() {
  nyinit; nyreason 'sub("^visible to customers or staff: "; "lint policy: ") | sub("yes: .*"; "yes: it changes lint policy: .conveyor/lint-traps.sh")'
  naauto on; najob
  [ "$(nyrows | jq -r 'last.answer')" = 'Approve and retry' ] || fail "auto did not answer yes-$CYCARD: $(nyrows) $(cat "$AUTOLOG") $(cat "$T/$CASE/run.out")"
  [ "$(nyyes)" = 'Visible change approved: a lint policy change: .conveyor/lint-traps.sh' ] \
    || fail "the answer did not put one approval line naming the change on $CYCARD: $(cat "$ST/testactions/cards.json") $(cat "$T/$CASE/run.out")"
  naretried "$CYCARD" || fail "the answer did not retry $CYCARD: $(cat "$ST/retried.jsonl" 2>&1) $(cat "$T/$CASE/run.out")"
}

# nyissue: the card of GitHub issue #7, CYCARD, held for the owner's yes to a lint policy change (the LINTYES block of
# D1), with one pass that put yes-<card> and its answer "Approve and retry" (as auto records it); the body each gh issue
# edit is given goes to $STUB/edited.7.
nyissue() {
  setup "[$(issue 7 2026-01-01)]"; nainit 7; CYCARD=c20261201T000000-r-7 # a card id the ledger's reader takes (CARDIDRE)
  jq -c --arg c "$CYCARD" '.card = $c | if .kept then .kept = "kept/\($c)" else . end' "$ST/cards.jsonl" > "$T/$CASE/cards.new" \
    && mv "$T/$CASE/cards.new" "$ST/cards.jsonl" && mkdir -p "$ST/kept/$CYCARD" && mv "$ST/kept/c0-7/c0-7.patch" "$ST/kept/$CYCARD/$CYCARD.patch" \
    || fail "#7's card could not be given the id $CYCARD"
  nyreason '"lint policy: needs Dana'"'"'s yes: it changes lint policy: .conveyor/lint-traps.sh"'
  # stub: the body gh issue edit is given, kept to compare; the shared stub writes only an issue it filed
  printf '%s\n' '[ "$4" != --body-file ] || { cat -- "$5" > "$STUB/edited.$n"; exit 0; }' > "$STUB/edit-cmd"
  nask
  jq -e --arg q "Card $CYCARD (#7) needs your yes on a lint policy change: .conveyor/lint-traps.sh." \
    'length == 1 and (.[0] | .question == $q and .proposedDefault == "Approve and retry" and .answeredAt == null)' <<<"$(nyrows)" > /dev/null \
    && [ -z "$(nadec "$CYCARD")" ] || fail "the pass did not put one open decision yes-$CYCARD alone for #7's lint policy yes: $(cat "$CONVEYOR_LEDGER" 2>&1) $(cat "$T/$CASE/run.out")"
  bash "$SRC/../.claude/scripts/decision.sh" answer "yes-$CYCARD" 'Approve and retry' > /dev/null || fail "the answer to yes-$CYCARD was not recorded"
}

# Bug it catches: a card of a GitHub issue (#7) held for the owner's yes to a lint policy change (LINTYES) got no
# decision, neither yes-<card> nor blocked-<card>, so auto had nothing to answer and the card waited for the owner. One
# pass puts yes-<card> (nyissue); answered "Approve and retry", the next writes the approval line at the end of #7's
# body, as the Board's Approve does, and gives #7 back.
t_needsyesissue() {
  local want
  nyissue; nask
  want=$'body of 7\n\nVisible change approved: a lint policy change: .conveyor/lint-traps.sh'
  [ "$(cat "$STUB/edited.7" 2>&1)" = "$want" ] || fail "#7's body was not given the approval line: $(cat "$STUB/edited.7" 2>&1) $(cat "$T/$CASE/run.out")"
  naretried "$CYCARD" || fail "the answer did not retry #7: $(cat "$ST/retried.jsonl" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the owner's `shut` of #7's card after the pass read the card records and before it wrote the approval
# line was undone: the line went on #7 and the retry queued #7 again. The pass here takes the records read before the
# shut (yescards() is given them as needsask() gives them), so the shut lands at that point; the gate (yesgate()) reads
# the records again under their lock, writes no line on #7 and gives nothing back.
t_needsyesshut() {
  local out
  nyissue; cp "$ST/cards.jsonl" "$T/$CASE/before-shut.jsonl" || fail "the records before the shut could not be kept"
  out=$(loop shut "$CYCARD" 2>&1) || fail "shut $CYCARD failed: $out"
  fx_in "yescards \"\$(cat '$T/$CASE/before-shut.jsonl')\""
  [ ! -e "$STUB/edited.7" ] && ! naretried "$CYCARD" \
    || fail "a shut after the records were read did not stop the approval of #7: $(cat "$STUB/edited.7" 2>&1) $(cat "$ST/retried.jsonl" 2>&1) $(cat "$T/$CASE/run.out")"
  grep -q "card $CYCARD no longer waits for your yes" "$T/$CASE/run.out" || fail "the pass did not say why #7 got no approval line: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals list he1acca3b49e1): the owner's `shut` that reached the records lock while the approval
# line's gh issue edit ran took it once gh ended and the gate let it go, and closed the card; then the approval's retry,
# which counts a card the owner shut as blocked, gave #7 back. The edit here starts that shut, which waits on the lock
# the gate (yesgate()) holds until gh ends. The approval's retry (`conveyor.sh retry`, which yescards() starts once
# gh_write() returns) waits at its start, through BASH_ENV, until the shut has ended and said so on a FIFO: so the shut
# always takes the lock between the line and the retry, the order the bug needs. The line is on #7, and the retry,
# under the lock, finds the card no longer waits for the yes and gives nothing back.
t_needsyesshutedit() {
  local d=$T/$CASE n
  n=$(loadlimit 60); nyissue; mkfifo "$d/shut.fifo" || fail "the FIFO of the shut could not be made"
  # The owner's shut of the card; then its status, and its end on the FIFO, which the retry reads.
  printf '%s\n' "CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$d/cards' bash '$SRC/conveyor.sh' shut '$CYCARD' > '$d/shut.out' 2>&1" \
    "echo \$? > '$d/shut.rc'; timeout $n sh -c 'echo done > \"\$1\"' _ '$d/shut.fifo'" > "$d/shut.sh"
  # The approval's retry waits for the shut's end before it does anything (BASH_ENV runs before conveyor.sh's code).
  # The runner's own BASH_ENV (the shell builtins, lib.sh) runs first, and stays for the retry's children. That loader
  # sources the BASH_ENV it took the place of (this file) after its load (tools/sh-accel/load.sh): the guard, a variable
  # of this shell alone, ends that second run at once, so the two do not source each other until bash runs out of stack.
  printf '%s\n' '[ -z "${retrywaitin:-}" ] || return 0; retrywaitin=1' "${BASH_ENV:+. '$BASH_ENV'}" "[ \"\${0##*/}\" != conveyor.sh ] || [ \"\${1:-}\" != retry ] \\" \
    "  || { export BASH_ENV='${BASH_ENV:-}'; read -r -t $n _ <> '$d/shut.fifo' && : > '$d/retry.waited'; }" > "$d/retrywait.sh"
  # stub: #7's body edit kept, as nyissue's, and on the first one the owner's shut of its card started while gh runs
  printf '%s\n' '[ "$4" != --body-file ] || { cat -- "$5" > "$STUB/edited.$n"' \
    "  [ -e '$d/shut.out' ] || bash '$d/shut.sh' &" '  exit 0; }' > "$STUB/edit-cmd"
  BASH_ENV=$d/retrywait.sh nask
  [ -e "$d/retry.waited" ] && [ "$(cat "$d/shut.rc" 2>&1)" = 0 ] \
    || fail "the owner's shut of $CYCARD started during the approval's edit of #7 did not end before the retry, or failed ($(cat "$d/shut.rc" 2>&1)): $(cat "$d/shut.out" 2>&1)"
  [ -s "$STUB/edited.7" ] && ! naretried "$CYCARD" \
    && [ "$(jq -rs --arg c "$CYCARD" 'map(select(.card == $c and (.step | IN("landed", "closed", "blocked", "pushed")))) | last | .step' "$ST/cards.jsonl")" = closed ] \
    || fail "the approval of #7 gave back $CYCARD, shut while its approval line was written: $(cat "$STUB/edited.7" 2>&1) $(cat "$ST/retried.jsonl" 2>&1) $(cat "$T/$CASE/run.out")"
  grep -q "card $CYCARD no longer waits for your yes (shut, given back or landed since its approval was written)" "$T/$CASE/run.out" \
    || fail "the approval's retry did not say why it gave back nothing: $(cat "$T/$CASE/run.out")"
}

# Bugs it catches: (1) the answer's retry refused (here: the card's process still ending, retry()'s #585 refusal) and
# each later pass wrote the approval line again; (2) a "condition:" in the stop's text went into the line as is, and
# conditional() (lib/prompts.sh) read it as a condition the owner never gave. The card's last worktree line names a
# live process of this case's, so the real retry refuses; a second job writes no second line; once the process ends,
# the next job retries the card, and it still holds one line, its "condition" with no colon.
t_needsyesonce() {
  local pid
  nyinit; nyreason 'sub("guests see .*"; "guests see the condition: Account verified")'
  sleep 300 & pid=$! # sleep: a live process to stand for the card's own, still ending; killed below, never waited on
  jq -cs --arg c "$CYCARD" --argjson p "$pid" --arg s "$(p_started "$pid")" 'map(select(.card == $c and .step == "worktree")) | last | select(.) | .pid = $p | .started = $s' \
    "$ST/cards.jsonl" > "$T/$CASE/wt.line" && [ -s "$T/$CASE/wt.line" ] && cat "$T/$CASE/wt.line" >> "$ST/cards.jsonl" \
    || { kill "$pid"; fail "the worktree line of $CYCARD could not be added"; }
  naauto on; najob; najob
  [ "$(nyyes)" = 'Visible change approved: a visible change: guests see the condition Account verified' ] && ! naretried "$CYCARD" \
    || { kill "$pid"; fail "with the retry refused, two jobs did not leave one approval line with no condition on $CYCARD: $(cat "$ST/testactions/cards.json") $(cat "$T/$CASE/run.out")"; }
  kill "$pid"; wait "$pid" 2>/dev/null
  najob
  naretried "$CYCARD" && [ "$(nyyes | wc -l)" = 1 ] \
    || fail "once its process ended, $CYCARD was not retried with its one approval line: $(cat "$ST/testactions/cards.json") $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a typed Board answer that is neither option ("Please approve and retry") closed the decision and
# took no step, so the card still waited and the owner saw no open decision. The next pass opens it again.
t_needsyestyped() {
  nyinit; nask
  bash "$SRC/../.claude/scripts/decision.sh" answer "yes-$CYCARD" 'Please approve and retry' --by owner > /dev/null || fail "the typed answer to yes-$CYCARD was not recorded"
  nask
  [ "$(nyrows | jq 'last.answeredAt')" = null ] && [ -z "$(nyyes)" ] \
    || fail "a typed answer to yes-$CYCARD did not open it again with no approval: $(nyrows) $(cat "$T/$CASE/run.out")"
}

# D3. Bug it would catch: a yes question whose change names a word the pack's auto.reserved holds ("security") answered
# by auto. The decision is listed under "## Waiting for the owner", left open, and no approval line goes on the card.
t_needsyesreserved() {
  nyinit; tune '.auto.reserved = ["security"]'; nyreason 'sub("guests see .*"; "guests see a new security setting")'
  naauto on; najob
  grep -q "^- yes-$CYCARD: .*(reserved: security)$" <(awk '/^## Waiting for the owner$/ { on = 1; next } on' "$AUTOLOG") \
    || fail "yes-$CYCARD is not under Waiting for the owner as reserved: $(cat "$AUTOLOG") $(nyrows)"
  [ "$(nyrows | jq 'last.answeredAt')" = null ] && [ -z "$(nyyes)" ] && ! naretried "$CYCARD" \
    || fail "auto answered a reserved yes-$CYCARD or approved its card: $(nyrows) $(cat "$ST/testactions/cards.json") $(cat "$T/$CASE/run.out")"
}

# D4. Bug it would catch: the owner approves on the Board (cardyes, then retry) after the decision was put, and the next
# pass leaves the decision open for auto to answer again, or writes a second approval line. The pass closes it instead.
t_needsyesgone() {
  local l="Visible change approved: Dana, 2026-12-03 (Board user dana)" out
  nyinit; nask
  out=$(loop cardyes "$CYCARD" "$l" 2>&1 && loop retry "$CYCARD" 2>&1) || fail "the Board's Approve of $CYCARD failed: $out"
  nask
  [ "$(nyrows | jq -r 'last.answer')" = 'Closed: the card no longer waits for your yes' ] \
    || fail "the pass after the Board's Approve did not close yes-$CYCARD: $(nyrows) $(cat "$T/$CASE/run.out")"
  [ "$(nyyes)" = "$l" ] || fail "$CYCARD does not hold the Board's approval line alone: $(cat "$ST/testactions/cards.json")"
}
