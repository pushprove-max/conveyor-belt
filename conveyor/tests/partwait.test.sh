#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1891): a split part (a card with no GitHub issue) whose `Depends on:` line names a sibling part that
# ended shut, with no landed line. The pick (testpick(), lib/testaction.sh) blocked nothing and waited with no end, as
# a shut card never lands; now the part is blocked once, for Needs you, naming the sibling (partshut(),
# lib/partwait.sh), and a retry of the sibling gives the part back to wait on it again (partback(), lib/issues.sh retry()).
# The runner, ../conveyor.test.sh, sources this file after lib.sh and runs its cases; run alone, it runs them through it.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named pw*: every case file is sourced into one shell.
PWA=c20261101T000000-main-0 PWB=c20261101T000001-main-0
PWWHY="waits on $PWA (Part one), which was shut without landing: retry the sibling, or shut this part"
# Parts A (PWA) and B (PWB) of #7, B depending on A; A picked, as its id, and then ended by <A's last line>, which
# pwsetup writes to the records file as it is given (a line that does not read stays one).
pwsetup() { # <A's last line>
  setup '[]'; mkdir -p "$ST/testactions"
  jq -cn --arg a "$PWA" --arg b "$PWB" '{cards: [
    {title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null, label: "Split part of #7", parent: 7},
    {title: "Part two", body: "Do b.\n\nDepends on: \($a)", time: "2026-11-01T00:00:01Z", id: $b, card: null, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  pwpick; [ "$(cat "$T/$CASE/run.out")" = "pick: $PWA 0 false" ] || fail "part A was not picked first, as its id: $(cat "$T/$CASE/run.out")"
  printf '%s\n' "$1" >> "$ST/cards.jsonl"
}
# One turn's pick; run.out holds what it picked, and nothing when the pick failed (a failed pick is no wait).
pwpick() { fx_in 'p=$(locked pick "" "" "[]" 2>/dev/null) && echo "pick: $p"'; }
pwshut() { pwsetup "$(jq -cn --arg a "$PWA" '{card: $a, issue: 0, step: "closed", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "shut by the owner", repo: "main"}')"; }

# D1. Bug it catches: B waited on A, shut, with no end and no sign. At the next turn B is blocked with the reason that
# names A and its title, its blocked line names A's card for Retry, and it is not picked; a second turn writes no
# second blocked line.
t_pwblock() {
  pwshut; pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] || fail "with A shut, the pick took a card: $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$PWB\" and .step == \"blocked\") | [.reason, .waitsOn] | @json")" = "$(jq -cn --arg r "$PWWHY" --arg a "$PWA" '[$r, $a]')" ] \
    || fail "B was not blocked with the reason that names A: $(st "select(.card == \"$PWB\")")"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] && [ "$(st "select(.card == \"$PWB\" and .step == \"blocked\") | .card" | wc -l)" = 1 ] \
    || fail "a second turn picked a card or blocked B again: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# D2. Bug it catches: a retry of A left B blocked, or B blocked again at once. `retry A` gives B back too: its
# blocked line goes out with the retry's time, and the next turn picks A again, while B waits on it, unblocked.
t_pwretry() {
  local out
  pwshut; pwpick
  out=$(loop retry "$PWA" 2>&1); grep -qF "card $PWB, which waits on $PWA, waits on it again" <<<"$out" || fail "retry $PWA did not give B back: $out"
  [ -z "$(st "select(.card == \"$PWB\")")" ] && jq -e --arg b "$PWB" 'select(.card == $b and .step == "blocked") | .retriedAt | strings' "$ST/retried.jsonl" > /dev/null \
    || fail "after retry $PWA, B's blocked line is not closed by the retry: $(st "select(.card == \"$PWB\")") $(cat "$ST/retried.jsonl" 2>&1)"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = "pick: $(jq -r --arg a "$PWA" '.cards[] | select(.id == $a) | .card' "$ST/testactions/cards.json") 0 false" ] \
    && [ -z "$(st "select(.card == \"$PWB\")")" ] || fail "after retry $PWA, the next turn did not pick A again with B waiting: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# A shut, B blocked on it; then A's branch lands by hand as A: `land-branch <A>` picks its card as the slice
# (pickbranch(), which gives A's entry that card: slicetake(), lib/lane.sh), and the card lands. The next turn picks:
# run.out holds what it picked.
pwhandland() {
  pwshut; pwpick
  fx_in "c=\$(pickbranch $PWA 0 'Part one' \"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\" $PWA) && append \"\$(line \"\$c\" 0 landed ok \"{\\\"sha\\\":\\\"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\\\",\\\"product\\\":true}\")\""
  [ "$RC" = 0 ] || fail "A could not land by hand: $(cat "$T/$CASE/run.out")"
  pwpick
}
pwcard() { jq -r --arg i "$1" '.cards[] | select(.id == $i) | .card' "$ST/testactions/cards.json"; } # <entry id>: its card now

# Bug it catches: B stayed blocked after A landed by hand, as only a retry of A gave B back. The next turn gives B back
# (its blocked line closed by the retry's time) and picks it.
t_pwhandland() {
  local b
  pwhandland; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] && [ "$b" != "$PWB" ] \
    && jq -e --arg b "$PWB" 'select(.card == $b and .step == "blocked") | .retriedAt | strings' "$ST/retried.jsonl" > /dev/null \
    || fail "after A landed by hand, the next turn did not give B back and pick it: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# Bug it catches: the card B was blocked as, waiting on A, counted as B's first try (its entry's was), so B's first
# build, once blocked, went to the owner with no automatic retry (TCRETRY) that any first build gets.
t_pwfirsttry() {
  local b
  pwhandland; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] || fail "after A landed, B was not picked: $(cat "$T/$CASE/run.out")"
  fx_in "append \"\$(line $b 0 blocked ok '{\"reason\":\"the build failed\"}')\""; [ "$RC" = 0 ] || fail "B's build could not be blocked: $(cat "$T/$CASE/run.out")"
  pwpick
  jq -e --arg b "$b" 'select(.card == $b and .step == "blocked") | .retriedWhy | strings | startswith("retried once with its kept work")' "$ST/retried.jsonl" > /dev/null \
    || fail "B's first build, blocked, was not retried once: $(st "select(.card == \"$b\")") $(grep -F "$b" "$ST/retried.jsonl" 2>&1)"
}

# Bug it catches: Retry of B (the Needs you action on the blocked part) gave B back alone, so the next turn blocked it
# again on A, still shut. It retries A, which gives B back.
t_pwretrypart() {
  local out
  pwshut; pwpick
  out=$(loop retry "$PWB" 2>&1)
  grep -qF "card $PWA can be picked again" <<<"$out" && [ -z "$(st "select(.card == \"$PWA\" or .card == \"$PWB\")")" ] \
    || fail "retry $PWB did not retry A and give both back: $out $(st "select(.card == \"$PWA\" or .card == \"$PWB\")")"
}

# D3. Bug it catches: a sibling not known to be shut counted as shut, so a part was blocked while its sibling could
# still land. A's closed line does not read (cut short): the pick runs (pwpick() prints nothing when it fails), and B
# waits, as before, neither blocked nor picked.
t_pwunread() {
  pwsetup "{\"card\":\"$PWA\",\"issue\":0,\"step\":\"closed\",\"reason\":\"shut by"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] && [ -z "$(st "select(.card == \"$PWB\")" 2>/dev/null)" ] \
    || fail "with A's last line unread, B was picked or blocked: $(cat "$T/$CASE/run.out") $(grep -F "$PWB" "$ST/cards.jsonl")"
}

# The split line of #7, which names A and B, with the slices <slices json>, appended to <file>.
pwsplit() { # <the slices, a jq expression> <file>
  jq -cn --arg a "$PWA" --arg b "$PWB" --argjson s "$(jq -cn "$1")" '{card: "c20261031T000000-main-7", issue: 7, step: "split", time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", repo: "main", split: {mode: "on", hash: "h", size: {doneWhen: 2, files: 4, areas: 1, chars: 900}, verdict: "split", why: "over the thresholds", slices: $s, filed: [], cards: [$a, $b]}}' >> "$2"
}
# A <step> line of card <card>, with the fields <more json> too, appended to the card records.
pwline() { # <card> <step> <more json>
  jq -cn --arg c "$1" --arg s "$2" --argjson m "$3" '{card: $c, issue: 0, step: $s, time: "2026-11-02T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"} + $m' >> "$ST/cards.jsonl"
}
# #1914: A blocked once, given back (`retry A`), then shut, which takes a given-back part's entry off the record (the
# gh stub says #7 is closed); the split line of #7 names A and B, its slices <slices json>, in the card records (or in
# the ended list with PWENDED set: the archive run moved #7's closed card). Then `retry A --fresh`
# (`retry A` with <plain>), its output in run.out and its exit in RC. With PWLANDED set, a card of that id picked for
# A's entry and landed is in the card records before that retry (its entry trimmed off the record, as tcput() does).
pwgone() { # <the slices, a jq expression> [plain]
  local to
  pwsetup "$(jq -cn --arg a "$PWA" '{card: $a, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "the build failed", repo: "main"}')"
  to=$ST/cards.jsonl; [ -z "${PWENDED:-}" ] || { mkdir -p "$ST/archive"; to=$ST/archive/ended.jsonl; }
  pwsplit "$1" "$to"
  loop retry "$PWA" > /dev/null 2>&1 && loop shut "$PWA" > /dev/null 2>&1 || fail "A could not be given back and shut"
  [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a)]' "$ST/testactions/cards.json")" = '[]' ] || fail "the shut did not take A's entry off, so this case tests nothing"
  [ -z "${PWLANDED:-}" ] || { pwline "$PWLANDED" picked '{"entry": "'"$PWA"'", "noIssue": "Split part of #7"}'; pwline "$PWLANDED" landed '{"sha": "abc", "product": true}'; }
  local f=(--fresh); [ -z "${2:-}" ] || f=()
  RC=0; loop retry "$PWA" "${f[@]}" > "$T/$CASE/run.out" 2>&1 || RC=$?
}
PWSLICES='[{title: "Part one", doneWhen: ["a is done"], covers: [1], dependsOn: []}, {title: "Part two", doneWhen: ["b is done"], covers: [2], dependsOn: [1]}]'
# D1, D2. Bug it catches: `retry A --fresh` said A "has no card; nothing to retry", so A was in no queue and B waited on
# a card that did not exist. Now A's entry is back from its slice of the split line, the next turn picks A, and B
# waits on it: neither picked nor blocked.
t_pwrestore() {
  local e
  pwgone "$PWSLICES"
  [ "$RC" = 0 ] && grep -qF "card $PWA had no entry" "$T/$CASE/run.out" || fail "retry $PWA --fresh (its entry gone) did not put it back: exit $RC, $(cat "$T/$CASE/run.out")"
  e=$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a) | {title, card, label, parent, dw: (.body | test("## Done when\n- a is done$"))}]' "$ST/testactions/cards.json")
  [ "$e" = "$(jq -cn --arg a "$PWA" '[{title: "Part one", card: $a, label: "Split part of #7", parent: 7, dw: true}]')" ] || fail "A's entry was not put back from its slice: $e"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = "pick: $(pwcard "$PWA") 0 false" ] && [ "$(pwcard "$PWA")" != "$PWA" ] && [ "$(pwcard "$PWB")" = null ] && [ -z "$(st "select(.card == \"$PWB\")")" ] \
    || fail "after the retry, the next turn did not pick A with B waiting on it: $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
}
# Bug it catches: a plain `retry A` (no --fresh) of the part with no entry said it "has no card". Now it puts the entry
# back too, as given back (its card A, so its next card starts from A's kept work), exits 0 and says A can be picked again.
t_pwrestoreplain() {
  pwgone "$PWSLICES" plain
  [ "$RC" = 0 ] && grep -qF "card $PWA can be picked again" "$T/$CASE/run.out" && [ "$(pwcard "$PWA")" = "$PWA" ] \
    || fail "retry $PWA (its entry gone) did not put it back as given back: exit $RC, $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
}
# Bug it catches: a split line of a shape the entry is not made from (a slice for each card missing) made an entry with
# no title or Done-when. It is refused with a line that names the split line, and no entry is added.
t_pwrestorebad() {
  pwgone '[{title: "Part one", doneWhen: ["a is done"], covers: [1], dependsOn: []}]'
  [ "$RC" = 1 ] && grep -qF 'the split line that names it is not of the shape' "$T/$CASE/run.out" && grep -qF 'c20261031T000000-main-7' "$T/$CASE/run.out" \
    && [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a)]' "$ST/testactions/cards.json")" = '[]' ] \
    || fail "retry $PWA --fresh with a split line of one slice for two cards was not refused, naming the line: exit $RC, $(cat "$T/$CASE/run.out")"
}
# Bug it catches: once the archive run moved #7's split line to the ended list, `retry A --fresh` said A "has no card",
# as the split line was looked for in the card records and the retried file alone. Now A's entry is put back from it.
t_pwrestoreended() {
  PWENDED=1 pwgone "$PWSLICES"
  [ "$RC" = 0 ] && [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a) | .title]' "$ST/testactions/cards.json")" = '["Part one"]' ] \
    || fail "retry $PWA --fresh, #7's split line in the ended list, did not put A's entry back: exit $RC, $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
}
# Bug it catches: a card picked for A's entry landed, and its entry was trimmed off the record; `retry A --fresh` put
# A's entry back, so the part that landed was queued again. Now the retry is refused, naming the card that landed.
t_pwrestorelanded() {
  PWLANDED=c20261102T000000-main-0 pwgone "$PWSLICES"
  [ "$RC" = 1 ] && grep -qF 'was done already, as card c20261102T000000-main-0' "$T/$CASE/run.out" \
    && [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a)]' "$ST/testactions/cards.json")" = '[]' ] \
    || fail "retry $PWA --fresh, with a card of A's entry landed, was not refused: exit $RC, $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
}
# Bug it catches: B, blocked on shut A (in its entry's depBlocks: no try), given back by `retry A`, then shut; its
# entry put back by `retry B --fresh` kept no depBlocks, so B's next block was taken for a failed build and skipped
# its one automatic retry (testpick(), TCRETRY). Now each card of B blocked on a sibling is in depBlocks again.
t_pwrestoredep() {
  pwshut; pwpick; pwsplit "$PWSLICES" "$ST/cards.jsonl"
  loop retry "$PWA" > /dev/null 2>&1 && loop shut "$PWB" > /dev/null 2>&1 || fail "A could not be retried and B shut"
  [ "$(jq -c --arg b "$PWB" '[.cards[] | select(.id == $b)]' "$ST/testactions/cards.json")" = '[]' ] || fail "the shut did not take B's entry off, so this case tests nothing"
  RC=0; loop retry "$PWB" --fresh > "$T/$CASE/run.out" 2>&1 || RC=$?
  [ "$RC" = 0 ] && [ "$(jq -c --arg b "$PWB" '[.cards[] | select(.id == $b) | .depBlocks]' "$ST/testactions/cards.json")" = "[[\"$PWB\"]]" ] \
    || fail "retry $PWB --fresh did not put B's entry back with its dependency block in depBlocks: exit $RC, $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
}

# D4. Bug it catches: the part waited out of sight. Needs you (needsYou.blocked) and `foreman status`
# (watch-conveyor.sh --status, on the engine's own snapshot) list B under blocked with the reason.
t_pwstatus() {
  local snap out
  pwshut; pwpick
  snap=$T/$CASE/snap.json; loop snapshot --fresh > "$snap" || fail "the snapshot failed"
  [ "$(jq -c --arg b "$PWB" '[.needsYou.blocked[] | select(.card == $b) | .reason]' "$snap")" = "$(jq -cn --arg r "$PWWHY" '[$r]')" ] \
    || fail "Needs you does not list B blocked with the reason: $(jq -c .needsYou.blocked "$snap")"
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "the host file could not be written"
  out=$(XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $snap" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1)
  grep -F "(card $PWB)" <<<"$out" | grep -qF "is blocked since" && grep -qF "$PWWHY" <<<"$out" \
    || fail "foreman status (watch-conveyor.sh --status on the snapshot with B blocked) does not list B under blocked with the reason: $out"
}
