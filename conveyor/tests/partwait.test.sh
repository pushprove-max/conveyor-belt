#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1891): a split part (a card with no GitHub issue) whose `Depends on:` line names a sibling part that
# ended shut, with no landed line. The pick (testpick(), lib/testaction.sh) blocked nothing and waited with no end, as
# a shut card never lands; now the part is blocked once, for Needs you, naming the sibling (partshut(),
# lib/partwait.sh), and a retry of the sibling gives the part back to wait on it again (partback(), lib/issues.sh retry()).
# The runner, ../conveyor.test.sh, sources this file after lib.sh and runs its cases; run alone, it runs them through it.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/partwait.sh"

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

# Bug it catches: a review follow-up whose `Depends on:` line on shut A is in its parent issue's body (pdeps,
# tcparents()), not its own, was held by the pick but never blocked, so it had no record that offers Retry.
pwparent() { # <the pick, as fx_in runs it>
  pwshut
  jq '.cards[1] |= (.body = "Do b." | .label = "Review follow-up of #7")' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" \
    && mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "B could not be made a review follow-up of #7"
  printf 'Fix it.\n\nDepends on: %s\n' "$PWA" > "$STUB/body.7" # #7 closed: GitHub gives its body on a view
  fx_in "$1"
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] || fail "with A shut, the pick took a card: $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$PWB\" and .step == \"blocked\") | [.reason, .waitsOn] | @json")" = "$(jq -cn --arg r "$PWWHY" --arg a "$PWA" '[$r, $a]')" ] \
    || fail "B, which waits on A through #7's Depends on: line, was not blocked with the reason that names A: $(st "select(.card == \"$PWB\")")"
}
t_pwblockparent() { pwparent 'p=$(locked pick "" "" "[]" 2>/dev/null) && echo "pick: $p"'; }
# Bug it catches: the normal pick (plan, commit, then its give-backs: tcback(), lib/pickplan.sh) blocked the part
# with the saved cards alone, not their parents' `Depends on:` lines, so the same follow-up was held and never blocked.
t_pwblockparentpick() { pwparent 'p=$(pick "" "" "[]" 2>/dev/null) && echo "pick: $p"'; }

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
# (pickbranch(), which gives A's entry that card: slicetake(), lib/lane.sh), and the card lands. Then [command] runs
# in the engine, if given. The next turn picks: run.out holds what it picked.
pwhandland() { # [command]
  pwshut; pwpick
  fx_in "c=\$(pickbranch $PWA 0 'Part one' \"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\" $PWA) && append \"\$(line \"\$c\" 0 landed ok \"{\\\"sha\\\":\\\"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\\\",\\\"product\\\":true}\")\""
  [ "$RC" = 0 ] || fail "A could not land by hand: $(cat "$T/$CASE/run.out")"
  [ -z "${1:-}" ] || { fx_in "$1"; [ "$RC" = 0 ] || fail "after A landed by hand, the command failed: $1: $(cat "$T/$CASE/run.out")"; }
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

# The same, with A and B cards of no split (no split part's label, which the trim keeps), and 200 newer picked entries
# (held, so the pick skips them) after A's before a new card is queued (tcput()). Bug it catches: the trim dropped A's
# landed entry, the one place that names the card A landed as, so the lookup read A's shut card and B stayed blocked.
t_pwhandlandtrim() {
  local b
  pwhandland 'jq -c ".cards |= map(del(.label)) | .cards += [range(1; 201) | {file: \"d.test.sh\", title: \"t\", body: \"b\", time: \"2026-11-01T00:00:02Z\", card: \"c\(.)\", held: true}]" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" && tcadd "" "Another card" "Its body." held'
  b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] && [ "$b" != "$PWB" ] \
    || fail "after A landed by hand and a new card was queued behind 200 newer picked entries, the next turn did not give B back and pick it: $(cat "$T/$CASE/run.out") entry A: $(jq -c --arg a "$PWA" '.cards[] | select(.id == $a)' "$ST/testactions/cards.json") $(st "select(.card == \"$PWB\")")"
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

# The split line of #7, which names A and B, with the slices <slices json>, appended to <file>; with PWLABELS set (a
# JSON value), its split holds those labels, as splitcards() prints them ({<id>: labels}).
pwsplit() { # <the slices, a jq expression> <file>
  jq -cn --arg a "$PWA" --arg b "$PWB" --argjson s "$(jq -cn "$1")" --arg l "${PWLABELS:-}" '{card: "c20261031T000000-main-7", issue: 7, step: "split", time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", repo: "main", split: ({mode: "on", hash: "h", size: {doneWhen: 2, files: 4, areas: 1, chars: 900}, verdict: "split", why: "over the thresholds", slices: $s, filed: [], cards: [$a, $b]} + if $l == "" then {} else {labels: ($l | fromjson)} end)}' >> "$2"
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
# Bug it catches (#1914 F2): A, shut while queued and never picked, had its entry taken off and no card lines, so
# `retry A --fresh` found nothing to give back and A dropped out of the queue, B waiting on it for good. The case runs
# that input as it is: `shut A` on A never picked (#7 closed: setup '[]'), then `retry A --fresh`; the entry is back
# from the split line, with its own id as its card, the next turn picks A, and B waits on it.
t_pwrestoreunpicked() {
  local out
  setup '[]'; mkdir -p "$ST/testactions"
  jq -cn --arg a "$PWA" --arg b "$PWB" '{cards: [
    {title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null, label: "Split part of #7", parent: 7},
    {title: "Part two", body: "Do b.\n\nDepends on: \($a)", time: "2026-11-01T00:00:01Z", id: $b, card: null, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  pwsplit "$PWSLICES" "$ST/cards.jsonl"
  out=$(loop shut "$PWA" 2>&1) || fail "shut $PWA of the part never picked failed: $out"
  [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a)]' "$ST/testactions/cards.json")" = '[]' ] && [ -z "$(st "select(.card == \"$PWA\")")" ] \
    || fail "shut $PWA did not take off the entry of A, never picked, or wrote it card lines, so this case tests nothing: $out $(cat "$ST/testactions/cards.json")"
  out=$(loop retry "$PWA" --fresh 2>&1) || fail "retry $PWA --fresh of the part shut before its first pick failed: $out"
  grep -qF "card $PWA had no entry" <<<"$out" \
    && [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a) | {title, card}]' "$ST/testactions/cards.json")" = "$(jq -cn --arg a "$PWA" '[{title: "Part one", card: $a}]')" ] \
    || fail "retry $PWA --fresh, after shut $PWA before its first pick, did not put A's entry back from the split line: $out $(cat "$ST/testactions/cards.json")"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = "pick: $(pwcard "$PWA") 0 false" ] && [ "$(pwcard "$PWB")" = null ] && [ -z "$(st "select(.card == \"$PWB\")")" ] \
    || fail "after shut $PWA before its first pick and retry $PWA --fresh, the next turn did not pick A with B waiting on it: $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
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
# Bug it catches: the entry put back took its labels from the open-issue list, and #7, closed, is in none (setup '[]'),
# so A came back with no area label, and the pick took it with that area set to never build (rules.never). Now its
# labels are the ones the split line keeps for A (not B's), as splitcards() gave them to the parts.
t_pwrestorelabels() {
  PWLABELS="{\"$PWA\":[\"area:engine\",\"bug\"],\"$PWB\":[\"area:docs\"]}" pwgone "$PWSLICES"
  [ "$RC" = 0 ] && [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a) | .labels]' "$ST/testactions/cards.json")" = '[["area:engine","bug"]]' ] \
    || fail "retry $PWA --fresh, #7 closed, did not put A back with the split line's labels: exit $RC, $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
  loop control rules area:engine=off > /dev/null || fail "control rules area:engine=off failed"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] || fail "the pick took a card with A's area:engine set to never build: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: split line labels of a shape no split writes (a part's labels a string) were put on the entry as they
# were. It is refused with a line that names the split line, and no entry is added. The line is in the ended list,
# which the record check (pylib/schema.py) does not set a line aside from.
t_pwrestorebadlabels() {
  PWENDED=1 PWLABELS="{\"$PWA\":\"area:engine\"}" pwgone "$PWSLICES"
  [ "$RC" = 1 ] && grep -qF 'the split line that names it is not of the shape' "$T/$CASE/run.out" && grep -qF 'c20261031T000000-main-7' "$T/$CASE/run.out" \
    && [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a)]' "$ST/testactions/cards.json")" = '[]' ] \
    || fail "retry $PWA --fresh with split line labels that are a string was not refused, naming the line: exit $RC, $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a split line written before split lines kept labels has none for A, and the entry put back read them
# from the open-issue list alone, where #7, closed, is not (setup '[]'): A came back with no area label, and the pick
# took it with area:engine set to never build. Now #7's own labels are read from GitHub (closed, it keeps them).
t_pwrestoreoldlabels() {
  # Made before setup, which copies the fixture's stub folder over it and keeps it.
  mkdir -p "$T/$CASE/stub" && echo '["area:engine","bug","area-other"]' > "$T/$CASE/stub/issuelabels.7"
  pwgone "$PWSLICES"
  [ "$RC" = 0 ] && jq -e --arg a "$PWA" '[.cards[] | select(.id == $a) | .labels | index("area:engine") != null and index("area-other") == null] == [true]' "$ST/testactions/cards.json" > /dev/null \
    || fail "retry $PWA --fresh, #7 closed and its split line with no labels, did not put A back with #7's area label: exit $RC, $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
  loop control rules area:engine=off > /dev/null || fail "control rules area:engine=off failed"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] || fail "the pick took a card with A's area:engine set to never build: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: when #7's labels could not be read either, A came back with no area label (as above). Now the retry
# is refused, naming #7, and no entry is added, so the owner can retry when GitHub answers.
t_pwrestorenolabels() {
  mkdir -p "$T/$CASE/stub" && touch "$T/$CASE/stub/issuelabels-fail.7"
  pwgone "$PWSLICES"
  [ "$RC" = 1 ] && grep -qF 'the labels of #7' "$T/$CASE/run.out" && [ "$(jq -c --arg a "$PWA" '[.cards[] | select(.id == $a)]' "$ST/testactions/cards.json")" = '[]' ] \
    || fail "retry $PWA --fresh with #7's labels unread was not refused, naming #7: exit $RC, $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/cards.json")"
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
  # Bug it catches: the restored entry lost its `Depends on:` line, so B no longer waited on A (the pick and partshut()
  # read the dependency from that line of the body alone).
  [ "$(jq -c --arg b "$PWB" '[.cards[] | select(.id == $b) | .body | splits("\n") | select(startswith("Depends on:"))]' "$ST/testactions/cards.json")" = "[\"Depends on: $PWA\"]" ] \
    || fail "retry $PWB --fresh put B's entry back without the line Depends on: $PWA: $(cat "$ST/testactions/cards.json")"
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

# Bug it catches: Needs you offered Retry fresh on B, blocked on its shut sibling A, but `retry B --fresh` retries A
# (partsib(), lib/issues.sh retry()) and drops A's kept work. needsYou.blocked names the sibling as waitsOn, so the
# Board leaves Retry fresh out; a part blocked for another reason (C, its blocked line with no waitsOn) has null.
t_pwwaitson() {
  local snap c=c20261101T000002-main-0
  pwshut; pwpick
  jq -cn --arg c "$c" '{card: $c, issue: 0, time: "2026-11-01T00:00:02Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}
    | (. + {step: "picked", noIssue: "Split part of #7", title: "Part three"}), (. + {step: "blocked", result: "blocked", reason: "tests failed"})' >> "$ST/cards.jsonl"
  snap=$(loop snapshot --fresh) || fail "the snapshot failed"
  [ "$(jq -c --arg b "$PWB" --arg c "$c" '[.needsYou.blocked[] | select(.card | IN($b, $c)) | [.card, .waitsOn]] | sort' <<<"$snap")" = "$(jq -cn --arg a "$PWA" --arg b "$PWB" --arg c "$c" '[[$b, $a], [$c, null]]')" ] \
    || fail "with B blocked on its shut sibling A and C blocked for failed tests, needsYou.blocked does not give B waitsOn A and C waitsOn null: $(jq -c '[.needsYou.blocked[] | {card, waitsOn}]' <<<"$snap")"
}

# #1909: `shut <card id> --done` (partdone(), lib/partwait.sh) shuts a split part whose work main already has.
# D1. Bug it catches: a part main already does, once shut, blocked each part that depends on it, and only a rebuild of
# it, or a shut of each such part, let the loop go on. With A shut and B blocked on it, `shut A --done` writes A a
# landed line with done "main" and no commit, and the next turn gives B back and picks it, with no build of A.
# E8. Bug it catches: only the first part blocked on A was given back. A second part, C, depends on A too, as the two
# parts of the issue's case did: the turn after `shut A --done` gives back B and C, each blocked line closed by a retry.
t_pwdone() {
  local out b x c=c20261101T000006-main-0
  pwshut
  jq -c --arg a "$PWA" --arg c "$c" '.cards += [{title: "Part six", body: "Do c.\n\nDepends on: \($a)", time: "2026-11-01T00:00:06Z", id: $c, card: null, label: "Split part of #7", parent: 7}]' \
    "$ST/testactions/cards.json" > "$T/$CASE/cards.json" && cp "$T/$CASE/cards.json" "$ST/testactions/cards.json" || fail "the entry of part C could not be written"
  pwpick
  [ "$(st 'select(.step == "blocked") | .card' | sort | tr '\n' ' ')" = "$PWB $c " ] || fail "with A shut, B and C were not both blocked on it: $(st 'select(.step == "blocked")')"
  out=$(loop shut "$PWA" --done 2>&1) || fail "shut $PWA --done failed: $out"
  [ "$(st "select(.card == \"$PWA\" and .step == \"landed\") | [.done, .sha] | @json")" = '["main",""]' ] \
    || fail "shut $PWA --done did not write A one landed line, done on main with no commit: $out $(st "select(.card == \"$PWA\")")"
  recok "$ST/cards.jsonl" "shut $PWA --done"
  pwpick; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] && [ "$b" != "$PWB" ] \
    || fail "after shut $PWA --done, the next turn did not give B back and pick it: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
  for x in "$PWB" "$c"; do
    [ -z "$(st "select(.card == \"$x\")")" ] && jq -e --arg b "$x" 'select(.card == $b and .step == "blocked") | .retriedAt | strings' "$ST/retried.jsonl" > /dev/null \
      || fail "after shut $PWA --done, part $x, blocked on A, was not given back: $(st "select(.card == \"$x\")") $(grep -F "$x" "$ST/retried.jsonl" 2>&1)"
  done
  # Bug it catches: Landed today said "Landed and pushed" for A, which has no commit to push: its row's pushed is null.
  out=$(loop snapshot --fresh) || fail "the snapshot failed"
  [ "$(jq -c --arg a "$PWA" '[.landed[] | select(.card == $a) | [.step, .sha, .pushed]]' <<<"$out")" = '[["landed","",null]]' ] \
    || fail "the snapshot's Landed today row of A, shut as done, is not landed with no commit and pushed null: $(jq -c .landed <<<"$out")"
}

# E1. Bug it catches: --done read the live records alone, so a part shut long enough ago that the archive run moved
# its picked and closed lines to the ended list was refused as having no card lines, and its dependants stayed blocked.
t_pwdonearch() {
  local out b rc
  pwshut; pwpick
  fx_in 'ARCHIVE_DAYS=-1; archiverun'
  [ -z "$(st "select(.card == \"$PWA\")")" ] && grep -qF "{\"card\":\"$PWA\"," "$ST/archive/ended.jsonl" \
    || fail "the archive run did not move A's lines to the ended list: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWA\")")"
  out=$(loop shut "$PWA" --done 2>&1) || fail "shut $PWA --done, with A's lines archived, failed: $out"
  pwpick; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] && [ "$b" != "$PWB" ] \
    || fail "after shut $PWA --done with A archived, the next turn did not pick B: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
  # E5. Bug it catches: retry read A's live landed line before its archived shut line, took the shut line as A's end,
  # and moved the landed line out, so the loop built A again. `retry A` is refused as landed, and A's landed line stays.
  out=$(loop retry "$PWA" 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qF 'has a card that landed' <<<"$out" && [ -n "$(st "select(.card == \"$PWA\" and .step == \"landed\" and .done == \"main\")")" ] \
    || fail "retry $PWA, shut as done after its lines were archived, was not refused as landed, or moved A's landed line out: exit $rc: $out $(st "select(.card == \"$PWA\")")"
  # E7. Bug it catches: Landed today showed A as a row of its own live landed line, with no title, beside its archived
  # row. The snapshot joins them: one Landed today row of A, landed with no commit, titled from its archived picked line.
  out=$(loop snapshot --fresh) || fail "the snapshot failed"
  [ "$(jq -c --arg a "$PWA" '[.landed[] | select(.card == $a) | [.title, .step, .sha, .pushed]]' <<<"$out")" = '[["Part one","landed","",null]]' ] \
    || fail "the snapshot's Landed today does not show A, archived and then shut as done, as one row titled Part one: $(jq -c .landed <<<"$out")"
  # E6. Bug it catches: the join kept the archived step history of A, which ends at the old shut, so the row's track
  # drew Land as skipped and had no landed record while its chip said Already on main. The landing follows the shut.
  [ "$(jq -c --arg a "$PWA" '[.landed[] | select(.card == $a) | .track | [(.steps[] | select(.name == "Land") | .state), (.records | map(.name) | .[-2:])]]' <<<"$out")" = '[["done",["landing (issue closed)","landing"]]]' ] \
    || fail "the snapshot's Landed today track of A, archived and then shut as done, does not draw Land as done: $(jq -c --arg a "$PWA" '.landed[] | select(.card == $a) | .track | [.steps, .records]' <<<"$out")"
}

# E3. Bug it catches: the archive run took a card that landed as finished only once it was pushed, so A, shut as done
# with no commit to push, stayed in the live records for good. The run moves it: its landed line to the ended list,
# and A to the landed list; the next turn still reads A as landed and picks B.
t_pwdonearchmove() {
  local out b
  pwshut; pwpick
  out=$(loop shut "$PWA" --done 2>&1) || fail "shut $PWA --done failed: $out"
  fx_in 'ARCHIVE_DAYS=-1; archiverun'
  [ -z "$(st "select(.card == \"$PWA\")")" ] \
    && jq -e --arg a "$PWA" 'select(.card == $a and .step == "landed" and .done == "main")' "$ST/archive/ended.jsonl" > /dev/null \
    && grep -q "^$PWA	0		" "$ST/landed.tsv" \
    || fail "the archive run did not move A, shut as done, out of the live records: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWA\")") $(cat "$ST/landed.tsv" 2>&1)"
  pwpick; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] && [ "$b" != "$PWB" ] \
    || fail "with A archived after shut --done, the next turn did not pick B: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# E2. Bug it catches: --done read a split part by its picked line, so it refused the card land-branch made the part's
# card (its picked line names a branch, no "Split part of #<n>"), and took the card that card took over, which the pick
# no longer reads. A blocked after A's branch was landed by hand as A (pickbranch(), slicetake(), lib/lane.sh) and
# failed: `shut A --done` on the old card is refused, naming the new one, and `shut <new card> --done` lets B be picked.
t_pwdonebranch() {
  local r out rc n b
  pwshut; pwpick
  fx_in "c=\$(pickbranch $PWA 0 'Part one' \"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\" $PWA) && append \"\$(line \"\$c\" 0 blocked ok '{\"reason\":\"the land failed\"}')\" && echo \"\$c\""
  r=$(tail -n 1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$r" = "$(pwcard "$PWA")" ] && [ "$r" != "$PWA" ] || fail "A's branch did not give A a new card, blocked: $(cat "$T/$CASE/run.out")"
  n=$(wc -l < "$ST/cards.jsonl")
  out=$(loop shut "$PWA" --done 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF "is no longer the part's card: its card is $r" <<<"$out" && [ "$(wc -l < "$ST/cards.jsonl")" = "$n" ] \
    || fail "shut $PWA --done on the card A's branch took over was not refused naming $r, or changed the records: exit $rc: $out"
  out=$(loop shut "$r" --done 2>&1) || fail "shut $r --done, A's card from its branch, failed: $out"
  pwpick; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] && [ "$b" != "$PWB" ] \
    || fail "after shut $r --done, the next turn did not pick B: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# D2. Bug it catches: a plain shut of a part wrote it a landed line too, so a part that depends on it was built without
# work main does not have. A blocked, `shut A` closes it with no landed line, and the next turn blocks B on A.
t_pwplainshut() {
  local out
  pwsetup "$(jq -cn --arg a "$PWA" '{card: $a, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "the build failed", repo: "main"}')"
  out=$(loop shut "$PWA" 2>&1) || fail "shut $PWA failed: $out"
  [ "$(st "select(.card == \"$PWA\") | .step" | tail -n 1)" = closed ] && [ -z "$(st "select(.card == \"$PWA\" and .step == \"landed\")")" ] \
    || fail "shut $PWA (no --done) did not close A with no landed line: $out $(st "select(.card == \"$PWA\")")"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] && [ "$(st "select(.card == \"$PWB\" and .step == \"blocked\") | .reason")" = "$PWWHY" ] \
    || fail "after shut $PWA (no --done), B was picked or not blocked on A: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# Bug it catches: --done wrote a landed line for a card it does not fit, so the loop took for landed a card of an
# issue, a card in no entry of the record, a part that never ran, an open part, a card of no issue that is no split
# part (its entry labelled "Card") or a part closed as already done. Each is refused with exit 2 and its reason, the records unchanged; A, shut, is
# shut as done once, and a second --done is refused as landed already.
t_pwdonerefused() {
  local c=c20261101T000002-main-0 d=c20261101T000003-main-0 e=c20261101T000004-main-0 out rc n
  pwshut
  jq -c --arg c "$c" --arg d "$d" --arg e "$e" '.cards += [{title: "Part three", body: "Do c.", time: "2026-11-01T00:00:02Z", id: $c, card: $c, label: "Split part of #7", parent: 7},
    {title: "An order", body: "Do d.", time: "2026-11-01T00:00:03Z", id: $d, card: $d, label: "Card"},
    {title: "Part five", body: "Do e.", time: "2026-11-01T00:00:04Z", id: $e, card: $e, label: "Split part of #7", parent: 7}]' "$ST/testactions/cards.json" > "$T/$CASE/cards.json" \
    && cp "$T/$CASE/cards.json" "$ST/testactions/cards.json" || fail "the entries of parts three, four and five could not be written"
  # E6. Bug it catches: --done took a part whose review passed its ALREADY-DONE and closed it (closed(), lib/followups.sh),
  # which neither blocked nor was shut, and wrote it a second landing. Part five ends so, and is refused.
  { jq -cn --arg c "$c" '{card: $c, issue: 0, step: "picked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", title: "Part three", noIssue: "Split part of #7"}'
    jq -cn --arg d "$d" '{card: $d, issue: 0, step: "picked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", title: "An order", noIssue: "Card"}'
    jq -cn --arg d "$d" '{card: $d, issue: 0, step: "blocked", time: "2026-11-01T00:03:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "the build failed", repo: "main"}'
    jq -cn --arg e "$e" '{card: $e, issue: 0, step: "picked", time: "2026-11-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", title: "Part five", noIssue: "Split part of #7"}'
    jq -cn --arg e "$e" '{card: $e, issue: 0, step: "closed", time: "2026-11-01T00:03:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "ALREADY-DONE: conveyor/lib/a.sh does e", repo: "main"}'; } >> "$ST/cards.jsonl"
  n=$(wc -l < "$ST/cards.jsonl")
  for a in "c20261101T000009-main-7|is no card of a split part" "7|is no card of a split part" "c20261101T000008-main-0|is in no entry of the record" "$PWB|has no card lines" "$c|has not ended" "$d|is no split part" "$e|was closed as already done on main"; do
    out=$(loop shut "${a%%|*}" --done 2>&1); rc=$?
    [ "$rc" = 2 ] && grep -qF "${a#*|}" <<<"$out" && [ "$(wc -l < "$ST/cards.jsonl")" = "$n" ] \
      || fail "shut ${a%%|*} --done was not refused with exit 2 and \"${a#*|}\", or changed the records: exit $rc: $out"
  done
  out=$(loop shut "$PWA" --done 2>&1) || fail "shut $PWA --done failed: $out"
  out=$(loop shut "$PWA" --done 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'landed already' <<<"$out" && [ "$(st "select(.card == \"$PWA\" and .step == \"landed\") | .card" | wc -l)" = 1 ] \
    || fail "a second shut $PWA --done was not refused as landed already, or wrote a second landed line: exit $rc: $out"
  # Bug it catches: a record of the cards with no GitHub issue that does not read was taken as one with no entry, or
  # as one whose part may land: it exits 1, the records unchanged.
  n=$(wc -l < "$ST/cards.jsonl"); printf '{"cards": [' > "$ST/testactions/cards.json"
  out=$(loop shut "$c" --done 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'could not be read' <<<"$out" && [ "$(wc -l < "$ST/cards.jsonl")" = "$n" ] \
    || fail "shut $c --done with the record of cards cut short did not exit 1 with the records unchanged: exit $rc: $out"
}

# Bug it catches: the record check (pylib/schema.py) set aside the landed line --done writes, so the part did not count as
# landed, or let a landed line skip its commit with done any other way. It takes a landed line with done "main", sha ""
# and no product (1) and one with a commit and no done (6); it refuses done "main" with a commit (2), done of another
# value (3), done on a closed line (4) and a landed line with no commit and no done (5).
t_pwdonecheck() {
  local b got
  b='{"card":"c20261101T000000-main-0","issue":0,"time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","reason":"","repo":"main"}'
  got=$(jq -c '., (.sha = "a" | .product = true), (.done = "branch"), (.step = "closed"), del(.done), (del(.done) | .sha = "a" | .product = false)' \
    <<<"$(jq -c '. + {step: "landed", sha: "", done: "main"}' <<<"$b")" | checkrecs | cut -f1 | tr '\n' ' ')
  [ "$got" = '2 3 4 5 ' ] || fail "the record check refused the lines numbered '$got' of the landed lines with and without done, not '2 3 4 5 '"
}

# Bug it catches: the push owed (owed(), lib/push.sh) read the newest landed line, so A's, with no commit, hid a
# landing before it that origin lacks, and the loop did not push it.
t_pwdoneowed() {
  local s out
  pwshut
  git -C "$R" commit -q --allow-empty -m 'landed by card 5' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit failed"
  fx_in "append \"\$(line c20261101T000005-main-5 5 landed ok '{\"sha\":\"$s\",\"product\":true}')\""; [ "$RC" = 0 ] || fail "card 5's landed line was not written: $(cat "$T/$CASE/run.out")"
  out=$(loop shut "$PWA" --done 2>&1) || fail "shut $PWA --done failed: $out"
  fx_in owed
  [ "$(cat "$T/$CASE/run.out")" = "c20261101T000005-main-5 5 $s" ] || fail "with A shut as done after card 5 landed $s, owed did not name card 5's landing: exit $RC: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2621): an issue whose `Depends on:` line names a card (here part A) read that line as one that is
# not a list of #N: its wait did not name A, and it was not picked once A landed. A given back by `retry --fresh` and
# not picked again has no lines in the records; it must not read as done. #9 names A; #10 names A and a card that has no
# lines at all (x), so it waits on x after A lands. The pick takes #9 only once A's next card, of A's entry, lands.
t_pwissuewait() {
  local x=c20261101T000009-main-0 out a2 q
  setup "$(jq -cs --arg a "$PWA" --arg x "$x" '.[0].body = "Do c.\n\nDepends on: \($a)" | .[1].body = "Do d.\nDepends on: \($a)\nDepends on: \($x)"' \
    <(issue 9 2026-01-01) <(issue 10 2026-01-02))"; mkdir -p "$ST/testactions"
  jq -cn --arg a "$PWA" '{cards: [{title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  q='upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map([.number, .waits, .rule])"'
  pwpick; [ "$(cat "$T/$CASE/run.out")" = "pick: $PWA 0 false" ] || fail "part A was not picked first: $(cat "$T/$CASE/run.out")"
  pwline "$PWA" blocked '{"result": "blocked", "reason": "tests failed"}'
  out=$(loop retry "$PWA" --fresh 2>&1) && [ -z "$(st "select(.card == \"$PWA\") | .step")" ] && [ "$(pwcard "$PWA")" = "$PWA" ] \
    || fail "retry $PWA --fresh did not give A back with its lines out of the records, so this case tests nothing: $out $(cat "$ST/testactions/cards.json")"
  fx_in "$q"
  [ "$(cat "$T/$CASE/run.out")" = "[[9,[\"$PWA\"],null],[10,[\"$PWA\",\"$x\"],null]]" ] \
    || fail "with A given back and not picked again, #9 and #10 do not wait on what their Depends on: lines name, with no rule: $(cat "$T/$CASE/run.out")"
  fx_in 'p=$(locked pick "" "" "$(cat "$STUB/issues.json")" 2>/dev/null) && echo "pick: $p"'
  a2=$(pwcard "$PWA")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $a2 0 false" ] && [ "$a2" != "$PWA" ] && [ -z "$(st 'select(.issue == 9 or .issue == 10) | .card')" ] \
    || fail "with A given back, the pick did not take A again as a new card, or took #9 or #10: $(cat "$T/$CASE/run.out") $(st 'select(.issue > 0) | .card')"
  pwline "$a2" landed '{"sha": "", "done": "main"}'
  fx_in "$q"
  [ "$(cat "$T/$CASE/run.out")" = "[[9,[],null],[10,[\"$x\"],null]]" ] \
    || fail "after A's next card $a2 landed, #9 still waits on A, or #10 no longer waits on $x: $(cat "$T/$CASE/run.out")"
  fx_in 'p=$(locked pick "" "" "$(cat "$STUB/issues.json")" 2>/dev/null) && echo "pick: $p"'
  [ "$(st 'select(.step == "picked" and .issue > 0) | .issue')" = 9 ] || fail "after A landed, the pick did not take #9 (and only #9): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: A given back by `retry --fresh`, then landed by hand with `land-branch A` (pickbranch() with A as the
# slice). slicetake() made the new card N the card of A's entry, but N's picked line named no entry, so the pick knew N
# by its own id only: #9, whose `Depends on:` line names A, waited on A after N landed, with no end.
t_pwissuebranch() {
  local out n q
  setup "$(jq -cs --arg a "$PWA" '.[0].body = "Do c.\n\nDepends on: \($a)"' <(issue 9 2026-01-01))"; mkdir -p "$ST/testactions"
  jq -cn --arg a "$PWA" '{cards: [{title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  q='upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map([.number, .waits])"'
  pwpick; [ "$(cat "$T/$CASE/run.out")" = "pick: $PWA 0 false" ] || fail "part A was not picked first: $(cat "$T/$CASE/run.out")"
  pwline "$PWA" blocked '{"result": "blocked", "reason": "tests failed"}'
  out=$(loop retry "$PWA" --fresh 2>&1) && [ -z "$(st "select(.card == \"$PWA\") | .step")" ] \
    || fail "retry $PWA --fresh did not give A back with its lines out of the records, so this case tests nothing: $out"
  fx_in "c=\$(pickbranch $PWA 0 'Part one' \"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\" $PWA) && echo \"\$c\""
  n=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(pwcard "$PWA")" = "$n" ] && [ "$(st "select(.card == \"$n\" and .step == \"picked\") | .entry")" = "$PWA" ] \
    || fail "land-branch $PWA did not pick card $n as A's entry's card, with A's entry on its picked line (exit $RC): $(st "select(.card == \"$n\")") $(cat "$ST/testactions/cards.json")"
  fx_in "$q"; [ "$(cat "$T/$CASE/run.out")" = "[[9,[\"$PWA\"]]]" ] || fail "with A's card $n not landed, #9 does not wait on A: $(cat "$T/$CASE/run.out")"
  pwline "$n" landed '{"sha": "", "done": "main"}'
  fx_in "$q"; [ "$(cat "$T/$CASE/run.out")" = '[[9,[]]]' ] || fail "after A's card $n, landed by land-branch, landed, #9 still waits on A: $(cat "$T/$CASE/run.out")"
}

# As t_pwissuebranch, push off, with A's card N landed by land-branch as commit s on main; then the pack's
# defaultBranch is set to the branch old, made before s. Bug it catches: the pick counted N's landed line done though
# main (old) does not hold s, as umbrellas() and the Board's split cards (offmain()) do not, so #9 went ahead of A.
# Set back to main, which holds s, #9 waits on nothing.
t_pwissueoffmain() {
  local out n s q
  setup "$(jq -cs --arg a "$PWA" '.[0].body = "Do c.\n\nDepends on: \($a)"' <(issue 9 2026-01-01))"; mkdir -p "$ST/testactions"
  jq -c '.rules.push = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"
  jq -cn --arg a "$PWA" '{cards: [{title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  q='upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map([.number, .waits])"'
  pwpick; [ "$(cat "$T/$CASE/run.out")" = "pick: $PWA 0 false" ] || fail "part A was not picked first: $(cat "$T/$CASE/run.out")"
  pwline "$PWA" blocked '{"result": "blocked", "reason": "tests failed"}'
  out=$(loop retry "$PWA" --fresh 2>&1) || fail "retry $PWA --fresh failed: $out"
  fx_in "c=\$(pickbranch $PWA 0 'Part one' \"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\" $PWA) && echo \"\$c\""; n=$(cat "$T/$CASE/run.out")
  git -C "$R" branch old && git -C "$R" commit -q --allow-empty -m 'Part one' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit of A"
  pwline "$n" landed "$(jq -cn --arg s "$s" '{sha: $s, product: false}')" # a whole landed line: the snapshot's check sets aside any other
  tune '.defaultBranch = "old"'
  fx_in "$q"; [ "$(cat "$T/$CASE/run.out")" = "[[9,[\"$PWA\"]]]" ] \
    || fail "with defaultBranch old (lacking $s, A's card $n's landing), #9 does not wait on A: $(cat "$T/$CASE/run.out")"
  # The Board's queue (pylib.snapshot's pick list, pickall()) reads the same: #9 waits on A.
  out=$(loop snapshot --fresh | jq -c '.queue.waiting | map([.issue, .waitsFor])')
  [ "$out" = "[[9,[\"$PWA\"]]]" ] || fail "with defaultBranch old, the snapshot's queue does not show #9 waiting on A: $out"
  # The commands that read the same queue on their own. Bug it catches: `pick --dry` and `control now` did not load
  # offmain() (lib/lane.sh), so they counted N's landing done: the dry pick took #9 and now let #9 in.
  out=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1)
  [ -z "$out" ] || fail "pick --dry --issues issues.json (#9 waiting on A) with defaultBranch old (lacking $s) gave: $out"
  out=$(loop control now 9 2>&1) && fail "control now 9 with defaultBranch old (lacking $s) let #9 in, waiting on A: $out"
  [[ $out == *"$PWA"* ]] || fail "control now 9 with defaultBranch old (lacking $s) did not name A ($PWA) as what #9 waits on: $out"
  tune '.defaultBranch = "main"'
  fx_in "$q"; [ "$(cat "$T/$CASE/run.out")" = '[[9,[]]]' ] || fail "with defaultBranch main (holding $s), #9 still waits on A: $(cat "$T/$CASE/run.out")"
  # The Board's queue too. Bug it catches: the lines the snapshot's order reads (HEALTHLINE, lib/views.sh, and the view
  # health of pylib/views.py) left out a picked line's entry, so the Board showed #9 waiting on A after N landed.
  out=$(loop snapshot --fresh | jq -c '[.queue.waiting, (.queue.order | map(.issue))]')
  [ "$out" = '[[],[9]]' ] || fail "with defaultBranch main (holding $s), the snapshot's queue does not show #9 ready: $out"
}

# Bug it catches (#2621, review E1 and E2): an issue whose `Depends on:` line names the card of a GitHub issue. Such a
# card has no entry, so when `retry` gave it back (X, of #3) the next card of #3 was not tied to it, and the wait never
# ended once that card (Y) landed; a card split under the rule Split large issues (S, of #4) has a closed line that is
# no landing, and read as done while its slices were open. #9 names X, #11 names S. The order: X given back, S split
# (#4 open): both wait; Y lands: #9 is free; #4 closed (its umbrella's slices done): #11 is free.
t_pwissuecard() {
  local x=c20261101T000002-main-3 y=c20261101T000005-main-3 s=c20261101T000004-main-4 q
  setup "$(jq -cs --arg x "$x" --arg s "$s" '.[2].body = "Depends on: \($x)" | .[3].body = "Depends on: \($s)"' \
    <(issue 3 2026-01-01) <(issue 4 2026-01-01) <(issue 9 2026-01-02) <(issue 11 2026-01-02))"
  pwline "$x" picked '{"issue": 3}'; pwline "$x" blocked '{"issue": 3, "result": "blocked"}'
  cat "$ST/cards.jsonl" >> "$ST/retried.jsonl"; : > "$ST/cards.jsonl"
  pwline "$s" picked '{"issue": 4}'; pwline "$s" split '{"issue": 4, "result": "split"}'
  pwline "$s" closed '{"issue": 4, "reason": "split into #20, #21 under the rule Split large issues", "followups": [20, 21]}'
  q='upnext "$(jq -c "map(select(.number != $GONE))" "$STUB/issues.json")" "" all | jq -c "map(select(.number > 8) | [.number, .waits, .rule])"'
  fx_in "GONE=0; $q"
  [ "$(cat "$T/$CASE/run.out")" = "[[9,[\"$x\"],null],[11,[\"$s\"],null]]" ] \
    || fail "with X given back and S split, #9 does not wait on X or #11 does not wait on S: $(cat "$T/$CASE/run.out")"
  pwline "$y" picked '{"issue": 3}'; pwline "$y" landed '{"issue": 3}'
  fx_in "GONE=0; $q"
  [ "$(cat "$T/$CASE/run.out")" = "[[9,[],null],[11,[\"$s\"],null]]" ] \
    || fail "after Y, #3's card after X, landed, #9 still waits on X, or #11 no longer waits on S: $(cat "$T/$CASE/run.out")"
  fx_in "GONE=4; $q"
  [ "$(cat "$T/$CASE/run.out")" = '[[9,[],null],[11,[],null]]' ] || fail "with #4 closed, #11 still waits on S: $(cat "$T/$CASE/run.out")"
}
