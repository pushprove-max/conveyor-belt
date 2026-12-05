#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the forced check of the rule Split large issues (splitforce(), splitcheck(), lib/slices.sh). An issue with
# SPLIT_TRIES blocked cards goes to the judge again, whatever its hash line and its size say, once for each text of the
# issue, and not when its last kept patch waits only for the owner's yes or was given back by review-land. What must
# stay true: the judge is asked at most once for a text (a card after the forced one asks none), and a card that takes
# up a kept patch that only waits for the owner's yes is not stopped by a split.
# The fixtures (slices, big, SPLIT2, judged) are those of slices.test.sh, in helpers/slices.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lintyes.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codelink.sh"

# Issue #7 (three Done-when items, under split.doneWhen 9), the rule On, the judge answering <answer>; card c1-7 has
# checked it (its split line holds the issue's text, verdict under), and the judge has not been asked.
forcedissue() { # <answer>
  slices on "$1" "[$(big 7)]"; tune '.split.doneWhen = 9'
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "split") | .split.verdict')" = under ] && [ "$(judged)" = 0 ] \
    || fail "card c1-7's check of #7 was not under the limits with no judge call (exit $RC): $(cat "$T/$CASE/run.out")"
}
# <card> of #7 blocked, given back by <by> (the owner when empty), with <reason>; with a kept patch and a review that gave
# a verdict and said whether the change is visible when a third word is given.
blocked7() { # <card> <reason> [<kept: 1 or ''> [<by>]]
  mkdir -p "$ST/kept/$1"
  if [ -n "${3:-}" ]; then
    echo 'a patch' > "$ST/kept/$1/$1.patch"
    printf 'The change is fine.\nUSER-VISIBLE: yes: a button\nVERDICT: GO\n' > "$ST/kept/$1/$1.review"
  fi
  jq -cn --arg c "$1" --arg r "$2" --arg k "kept/$1" --arg by "${4:-}" '{card: $c, issue: 7, step: "blocked", time: "2026-11-01T0\(($c | ltrimstr("c") | .[0:1])):00:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: $r, kept: $k}
    + (if $by == "" then {} else {retriedBy: $by} end)' >> "$ST/retried.jsonl"
}
# What `retry` does to the card's lines: the card's records, its split line too, move into retried.jsonl.
retried7() { cat "$ST/cards.jsonl" >> "$ST/retried.jsonl" && : > "$ST/cards.jsonl" || fail "the card's lines could not move into retried.jsonl"; }
forcedline() { st 'select(.step == "split" and .card == "'"$1"'") | [.result, .split.verdict, .split.forced, .split.mode] | @json'; }

# Bug caught: an issue under the limits, built twice and blocked twice, was built a third time whole, as its split line
# kept it. The third card asks the judge, its prompt names the reasons of the two blocked cards (cut to 300 characters)
# and says that the issue was built twice, its slices are filed, nothing is built, and its split line holds forced.
t_splitforcedsplit() {
  forcedissue "$SPLIT2"
  blocked7 c1-7 'the review found a P1 in the first build' 1; blocked7 c2-7 "$(printf 'x%.0s' {1..400})"; retried7
  fx_in 'splitcheck c3-7 7'
  [ "$RC" = 1 ] && [ "$(judged)" = 1 ] || fail "the third card of #7 did not file the judge's slices with one judge call (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
  [ "$(forcedline c3-7)" = '["split","split",true,"on"]' ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "the forced check's line is not a forced split with the two slices filed: $(forcedline c3-7) $(cat "$STUB/filed" 2>&1)"
  grep -qF 'the review found a P1 in the first build' "$STUB/prompt" && grep -qF 'built twice and nothing landed' "$STUB/prompt" \
    && ! grep -qF "$(printf 'x%.0s' {1..301})" "$STUB/prompt" && grep -qF "$(printf 'x%.0s' {1..300})" "$STUB/prompt" \
    || fail "the prompt lacks the first reason, the words that the issue was built twice, or holds the second reason cut wrong: $(tail -n 6 "$STUB/prompt" | cut -c1-200)"
  recok "$ST/cards.jsonl" "a forced check that split"
}

# Bug caught: a judge that keeps the issue was asked again by every later card (or: the third card did not build). The
# third card builds (0), with a forced keep line; a fourth card of the same text asks no judge; an edited issue is
# asked once more.
t_splitforcedkeep() {
  forcedissue '{"verdict":"keep","why":"one part"}'
  printf '%s\n' "$GO" > "$STUB/review.1"; printf '%s\n' 'echo build >> "$STUB/did"' 'echo two >> a.txt' > "$STUB/build"
  blocked7 c1-7 'first reason'; blocked7 c2-7 'second reason'; retried7
  # loop: only a whole card run shows that the third card, after a keep, runs its build session and lands
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(judged)" = 1 ] && [ "$(st 'select(.step == "split") | [.result, .split.verdict, .split.forced, .split.mode] | @json')" = '["kept","keep",true,"on"]' ] \
    && [ "$(yesdid)" = build ] && yeslanded \
    || fail "the third card did not build and land after a keep, with a forced keep line (judged $(judged)): $(yessteps); $(yesdid)"
  # The fourth card checks after `retry` gave back c3-7: its forced keep line is then in retried.jsonl only, so a
  # splitforce() that does not read retried.jsonl asks the judge again here.
  blocked7 c3-7 'third reason'; retried7
  fx_in 'splitcheck c4-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] || fail "the fourth card of #7 asked the judge again (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
  jq -c '.[0].body += "\n- fourth"' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"
  fx_in 'splitcheck c5-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] || fail "an edited #7 did not get its own forced check (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
}

# Bug caught: the forced check split an issue whose two blocked cards stopped for the owner's yes: its third card must take
# up the kept patch and land it, and a split would have left that patch to rot. No judge call, one build session in all
# (the first card's), the kept patch landed.
t_splitforcedyes() {
  yessetup 'mkdir -p web; echo pay >> web/pay.ts' $'USER-VISIBLE: yes: guests see a new Pay button\nVERDICT: GO'; codelink web/pay.ts
  jq -c '.rules.split = "on"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  export CONVEYOR_SPLIT_CMD='cat > "$STUB/prompt"; echo x >> "$STUB/judged"; cat "$STUB/answer"'; echo "$SPLIT2" > "$STUB/answer"
  # loop: the stop for the yes, the retry that gives it back and the landing after the approval line are turns of a card's path
  loop run > /dev/null && loop retry 7 > /dev/null && loop run > /dev/null && loop retry 7 > /dev/null || fail "two cards of #7 did not stop for the yes and be given back"
  [ "$(blocks | wc -l)" = 2 ] && ! yeslanded || fail "#7 did not have two cards blocked for the yes: $(blocks | paste -sd'|'); $(yessteps)"
  approve
  # loop: as above, the third card finds the approval line
  loop run > /dev/null || fail "the run after the approval line exited non-zero"
  [ "$(judged)" = 0 ] && yeslanded && [ "$(yesdid)" = build ] \
    || fail "the third card of #7 did not land the kept patch with no judge call and no build (judged $(judged)): $(yesdid); $(yessteps)"
}

# Bug caught: the forced check split an issue that review-land gave back to land its kept patch.
t_splitforcedland() {
  forcedissue "$SPLIT2"
  blocked7 c1-7 'the review found a P1' 1; blocked7 c2-7 'the review found a P1' 1 review-land
  fx_in 'splitcheck c3-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] || fail "the third card of #7 asked the judge though review-land gave it back (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
}

# #7 over the limits (split.doneWhen 3) after its two cards stopped for the owner's yes on the issue as card c1-7
# checked it, each with a kept patch and its body; then the body changed by <jq> (an approval line, say).
yesover7() { # <jq on the issue>
  local yes
  forcedissue "$SPLIT2"
  fx_in 'printf %s "$YES"'; yes=$(cat "$T/$CASE/run.out")
  blocked7 c1-7 "${yes}a button" 1; blocked7 c2-7 "${yes}a button" 1; retried7
  jq -c '.[0] | {body}' "$STUB/issues.json" > "$ST/kept/c2-7/c2-7.body"
  jq -c "map($1)" "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"; tune '.split.doneWhen = 3'
}
# Bug caught: the owner's approval line changed the hash of an issue over the limits, so the card that was to land the
# approved kept patch asked the judge and filed slices in its place. It goes on (0), with no judge call and no split line.
t_splitforcedyesover() {
  yesover7 '.body += "\n\nVisible change approved: example 2026-11-02 (yes)\n"'
  fx_in 'splitcheck c3-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] && [ -z "$(st 'select(.step == "split" and .card == "c3-7") | .card')" ] && [ ! -s "$STUB/filed" ] \
    || fail "the card that lands #7's approved kept patch asked the judge or split it (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
}
# Bug caught: an issue whose section of what customers or staff will see changed since the yes stop (its card builds
# from nothing, keptway() build) was let past the split check too. It asks the judge.
t_splitforcedyesask() {
  yesover7 '.body += "\n\n## What customers or staff will see\nA new Pay button.\n"'
  fx_in 'splitcheck c3-7 7'
  [ "$(judged)" = 1 ] || fail "#7 with a new visible section did not go to the judge (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
}
# Bug caught: an issue that gained a Done-when item with no approval line since the yes stop (keptway() review: the
# patch is built on and reviewed, not landed) was let past the split check too. It asks the judge.
t_splitforcedyesedit() {
  yesover7 '.body += "\n- fourth"'
  fx_in 'splitcheck c3-7 7'
  [ "$(judged)" = 1 ] || fail "#7 with a new Done-when item and no approval did not go to the judge (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
}

# Bug caught: a forced check made for one blocked card whose blocked line is there twice (a card that was ending when
# `retry` took its lines writes a second one, issues.sh retry): the count is of distinct cards. The second card of #7
# asks no judge: its text has a split line, in retried.jsonl where `retry` puts it, and one card is under SPLIT_TRIES.
# The issue is made over the limits (split.doneWhen 3) before the second card: only that split line in retried.jsonl
# keeps the judge from being asked, so a hash check that does not read retried.jsonl fails here.
t_splitforcedone() {
  forcedissue "$SPLIT2"
  blocked7 c1-7 'the review found a P1' 1; blocked7 c1-7 'the review found a P1' 1; retried7
  tune '.split.doneWhen = 3'
  fx_in 'splitcheck c2-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] && [ -z "$(st 'select(.step == "split") | .card')" ] \
    || fail "the second card of #7 asked the judge or wrote a split line with one blocked card (exit $RC, judged $(judged)): $(st 'select(.step == "split")') $(cat "$T/$CASE/run.out")"
}

# Bug caught: a forced check in shadow filed slices, or stopped the card. It writes its line (result split, forced, as
# the judge answered) and the card builds (0); nothing is filed.
t_splitforcedshadow() {
  forcedissue "$SPLIT2"
  jq -c '.rules.split = "shadow"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  blocked7 c1-7 'first reason'; blocked7 c2-7 'second reason'
  fx_in 'splitcheck c3-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] && [ "$(forcedline c3-7)" = '["split","split",true,"shadow"]' ] && [ ! -s "$STUB/filed" ] \
    || fail "the forced check in shadow did not write its line and go on, filing nothing (exit $RC, judged $(judged)): $(forcedline c3-7) $(cat "$STUB/filed" 2>&1)"
}

# Bug caught: a forced split after `retry --fresh` told the judge only why the blocked cards stopped, so a slice kept
# their tests, now in kept-dropped, and its card blocked asking where they were. A kept-dropped/<time>-7 folder later
# than the older of the two reported cards (01:00; this one is 01:30, between them) puts the dropped-work paragraph in.
t_splitforceddropped() {
  forcedissue "$SPLIT2"
  blocked7 c1-7 'first reason' 1; blocked7 c2-7 'second reason'; retried7
  mkdir -p "$ST/kept-dropped/20261101T013000Z-7/c1-7"
  fx_in 'splitcheck c3-7 7'
  [ "$RC" = 1 ] && [ "$(judged)" = 1 ] && grep -qF 'second reason' "$STUB/prompt" \
    && grep -qF 'The work of these blocked cards was dropped by a fresh retry: it is on no branch and in no worktree.' "$STUB/prompt" \
    && grep -qF 'Each slice names only files as they are on main and what that slice builds itself.' "$STUB/prompt" \
    || fail "with kept-dropped/20261101T013000Z-7, the forced check's prompt lacks the dropped-work paragraph (exit $RC, judged $(judged)): $(tail -n 4 "$STUB/prompt" | cut -c1-200)"
}

# Bug caught: the dropped-work paragraph was given when no fresh retry dropped the reported cards' work. With no
# kept-dropped folder splitforce() prints dropped false; with folders older than both cards (00:30), of another issue
# (-17), of a card id (testcardact()'s form) or not a folder, the prompt has the block reasons and no such paragraph.
t_splitforcednotdropped() {
  forcedissue "$SPLIT2"
  blocked7 c1-7 'first reason' 1; blocked7 c2-7 'second reason'; retried7
  fx_in 'splitforce 7 nohash "{}"'
  [ "$RC" = 0 ] && [ "$(jq -c . "$T/$CASE/run.out")" = '{"reasons":["first reason","second reason"],"dropped":false}' ] \
    || fail "splitforce 7 with no kept-dropped folder did not print the two reasons with dropped false (exit $RC): $(cat "$T/$CASE/run.out")"
  mkdir -p "$ST/kept-dropped/20261101T003000Z-7" "$ST/kept-dropped/20261101T030000Z-17" "$ST/kept-dropped/20261101T030000Z-c3-7"
  : > "$ST/kept-dropped/20261101T040000Z-7"
  fx_in 'splitcheck c3-7 7'
  [ "$RC" = 1 ] && [ "$(judged)" = 1 ] && grep -qF 'second reason' "$STUB/prompt" && ! grep -qF 'dropped by a fresh retry' "$STUB/prompt" \
    || fail "with only kept-dropped folders older than the blocked cards, of #17, of a card id or a plain file, the forced check's prompt lacks the reasons or holds the dropped-work paragraph (exit $RC, judged $(judged)): $(tail -n 4 "$STUB/prompt" | cut -c1-200)"
}
