#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: `conveyor.sh release-run fixcards <version>` (relfixcards(), lib/relfixcards.sh), the fix cards of a
# failed release run's test files, bundled by the area of their file; and the labels of the issue `conveyor.sh card`
# (cardnew(), lib/testaction.sh), which files them and the Foreman's orders, gives.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

relfixreruns() {
  setup '[]'
  local run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0",
    state: "failed", ended: "2026-11-30T10:00:00Z", sha: $s} + ('"$1"')' > "$run" || fail "cannot write release record"
}

# Bug: a file that passed its rerun was still bundled with one that failed twice.
t_relfixcardspassed() {
  relfixreruns '{files: {failed: ["a.test.sh", "b.test.sh"]}, alone: [
    {case: "a.test.sh", verdict: "failed", line: null}, {case: "b.test.sh", verdict: "flaky", line: null}]}'
  local out
  out=$(loop release-run fixcards 1.1.0 2>&1) || fail "fixcards failed: $out"
  [[ $out == *"rerun passed: 1"* ]] && jq -se 'length == 1 and (.[0].body |
    contains("File: a.test.sh") and (contains("b.test.sh") | not))' "$STUB/filed" > /dev/null \
    || fail "expected one card for a.test.sh and one passed rerun left out: $out"
}

# Bug: the flaky case supplied the failure line when the failed case had none.
t_relfixcardsmixed() {
  relfixreruns '{files: {failed: ["a.test.sh"]}, alone: [
    {case: "a.test.sh: first", verdict: "flaky", line: "first failed"},
    {case: "a.test.sh: second", verdict: "failed", line: null}]}'
  loop release-run fixcards 1.1.0 || fail "fixcards failed"
  jq -se 'length == 1 and (.[0].body | contains("Failure: a.test.sh: second failed"))' "$STUB/filed" > /dev/null \
    || fail "the card did not name the case that failed twice"
}

# Bug: a suite timeout blocked fix cards or lost the failure line saved before the timeout.
t_relfixcardscut() {
  relfixreruns '{files: {failed: ["a.test.sh"]}, alone: [
    {case: "a.test.sh: one", line: "a.test.sh:7: expected 2", runs: [], verdict: "cut"}]}'
  loop release-run fixcards 1.1.0 || fail "fixcards rejected a cut case"
  jq -se 'length == 1 and (.[0].body | contains("File: a.test.sh\nFailure: a.test.sh:7: expected 2"))' "$STUB/filed" > /dev/null \
    || fail "the card lost the failure line saved before the suite timed out"
}

# Bug: an unreadable verdict let the original failure trigger a card.
t_relfixcardsinvalid() {
  relfixreruns '{files: {failed: ["a.test.sh"]}, alone: [{case: "a.test.sh", verdict: "unknown"}]}'
  local out
  out=$(loop release-run fixcards 1.1.0 2>&1) && fail "fixcards accepted an unknown verdict"
  [[ $out == *"verdict"* && ! -s $STUB/filed ]] || fail "expected a verdict error and no cards: $out"
}

# Bug: a broken run filed batches of cards even with 101 uncovered failures.
t_relfixcardslimit() {
  relfixreruns '{files: {failed: [range(101) | "f\(.).test.sh"]}}'
  local out
  out=$(loop release-run fixcards 1.1.0 2>&1) && fail "fixcards accepted 101 files"
  [[ $out == *"broke off"* && $out == *"101"* && ! -s $STUB/filed ]] || fail "expected no cards and the reason: $out"
}

# Bug: `deploy <release run>` quoted as one argument passed the check of the arguments, and filed the suite's fix cards.
t_relfixcardsquoted() {
  relfixreruns '{files: {failed: ["a.test.sh"]}}'
  local out rc
  out=$(loop release-run fixcards 1.1.0 'deploy release-1.1.0-4242-20261230T100000Z' 2>&1); rc=$?
  [[ $rc == 2 && $out == *"usage: "* && ! -s $STUB/filed ]] || fail "fixcards 1.1.0 'deploy release-1.1.0-...' was not refused with its usage (exit $rc): $out"
}

# Bug it catches: a red release suite got one fix card for each failed test file, so files of one area that share a
# cause were built as many cards; and a second run filed a second card for a file an open fix card already names.
# A record with 3 failed files of area:x and 1 of area:y must give 2 cards, each titled with its count and area, its
# body naming each file with its failure line, a Done-when line a file and the `Release fix: 1.1.0` line. A second run,
# with one more failed file of area:y, files one card for that file alone. The command is run whole, as the Foreman
# and the docs run it. It calls cardnew --release in the same process for each bundle.
# Also caught: a closed fix card of an older run of 1.1.0 (#50, opened before this run started) kept x/a1.test.sh off a
# card, though the run's fix list (relfixes()) does not count it; an open fix card of 1.1.0 (#55, opened before this run
# started) is counted by relfixes(), so x/a0.test.sh gets no card (#3985); an
# issue the owner released for other work (#51), whose author then added y/b1.test.sh and the Release fix line, kept
# y/b1.test.sh off a card, though the release limit reads it by the text of the yes; the failure line `release` saved
# in the record's reasons was dropped; and a second run before GitHub's search finds the new issues filed them all again.
t_relfixcardsbundle() {
  setup "$(jq -cn '[{number: 50, title: "old closed fix", body: "File: x/a1.test.sh\n\nRelease fix: 1.1.0", createdAt: "2026-11-29T00:00:00Z", state: "CLOSED", labels: []},
    {number: 55, title: "old open fix", body: "File: x/a0.test.sh\n\nRelease fix: 1.1.0", createdAt: "2026-11-29T00:00:00Z", state: "OPEN", labels: []},
    {number: 51, title: "other work", body: "Other work. File: y/b1.test.sh\n\nRelease fix: 1.1.0", createdAt: "2026-12-01T00:00:00Z", labels: [], authorAssociation: "NONE"}]')"
  tune '.labels.areaPaths = {paths: {"x/": "area:x", "y/": "area:y"}, other: "area:other"}'
  mkdir -p "$ST/released-bodies" && printf '%s' 'Other work.' > "$ST/released-bodies/51.md" \
    && jq -c --arg s "$(printf '%s' 'Other work.' | p_sha256)" '.released["51"] = {at: "2026-12-01T01:00:00Z", sum: $s}' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" || fail "the control fixture could not be made"
  local run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0", state: "failed", ended: "2026-11-30T10:00:00Z", sha: $s,
    files: {failed: ["x/a0.test.sh", "x/a1.test.sh", "x/a2.test.sh", "y/b1.test.sh", "x/a3.test.sh"]}, cases: ["x/a1.test.sh: one"], reasons: ["failed: y/b1.test.sh (at y/b1.test.sh:9)"],
    alone: [{case: "x/a2.test.sh: two", line: "x/a2.test.sh:5: expected 2", runs: ["failed"], verdict: "failed"}]}' > "$run"
  loop release-run fixcards 1.1.0 > "$T/$CASE/out1" 2>&1 || fail "the first run failed: $(cat "$T/$CASE/out1")"
  [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["Release fix: 3 failed test files in area:x (1.1.0)","Release fix: 1 failed test files in area:y (1.1.0)"]' ] \
    && grep -qF 'x/a0.test.sh is named by an open fix card of 1.1.0: no card for it' "$T/$CASE/out1" \
    || fail "5 failed files of 2 areas did not skip open #55 and give 2 cards by area, with closed #50 of an older run and #51 edited after its release not counted: $(cat "$STUB/filed" "$T/$CASE/out1" 2>&1)"
  [ "$(jq -sc 'map([.body | scan("(?m)^File: (.*)\nFailure: (.*)$")])' "$STUB/filed")" = "$(jq -nc --arg n "the run's record has no failure line for it: read the suite's output (release/run.log in the cards folder)" \
    '[[["x/a1.test.sh", "x/a1.test.sh: one failed"], ["x/a2.test.sh", "x/a2.test.sh:5: expected 2"], ["x/a3.test.sh", $n]], [["y/b1.test.sh", "y/b1.test.sh (at y/b1.test.sh:9)"]]]')" ] \
    || fail "a card's body did not name each of its files with its failure line: $(cat "$STUB/filed")"
  [ "$(jq -sc 'map([.body | scan("(?m)^- (\\S+) passes in the release suite")[0]])' "$STUB/filed")" = '[["x/a1.test.sh","x/a2.test.sh","x/a3.test.sh"],["y/b1.test.sh"]]' ] \
    && jq -se 'all(.[]; .body | test("\n\nRelease fix: 1\\.1\\.0$"))' "$STUB/filed" > /dev/null \
    || fail "a card's body had no Done-when line for each file, or no Release fix: 1.1.0 line: $(cat "$STUB/filed")"
  # The second run, at once: GitHub reads the issues filed by number (list-filed), but its search does not find them
  # yet (list-cmd lists issues.json alone); y/b2.test.sh is the one file no card names.
  touch "$STUB/list-filed"
  # stub: gh issue list leaves out the issues filed, as GitHub's search does before its index has them.
  echo 'issues() { jq -cs ".[0]" "$STUB/issues.json"; }' > "$STUB/list-cmd"
  jq '.files.failed += ["y/b2.test.sh"]' "$run" > "$run.new" && mv "$run.new" "$run"
  loop release-run fixcards 1.1.0 > "$T/$CASE/out2" 2>&1 || fail "the second run failed: $(cat "$T/$CASE/out2")"
  [ "$(jq -sc '.[2:] | map([.title, [.body | scan("(?m)^File: (.*)$")[0]]])' "$STUB/filed")" = '[["Release fix: 1 failed test files in area:y (1.1.0)",["y/b2.test.sh"]]]' ] \
    && grep -qF 'x/a1.test.sh is named by an open fix card of 1.1.0: no card for it' "$T/$CASE/out2" \
    || fail "the second run, before GitHub's search finds the issues filed, filed a card for a file an open fix card names, or none for the new file: $(cat "$STUB/filed" "$T/$CASE/out2")"
}
# Self-heals entry h882705be3b25. Bug it catches: an outside contributor's issue (#52, never released, so the pick
# holds it until the owner releases it), opened after the run ended and claiming x/a1.test.sh as a fix of 1.1.0, kept
# x/a1.test.sh off a fix card, though no card of #52 can start. The command is run whole, as the Foreman runs it.
t_relfixcardsheld() {
  setup "$(jq -cn '[{number: 52, title: "claim", body: "File: x/a1.test.sh\n\nRelease fix: 1.1.0", createdAt: "2026-12-01T00:00:00Z", labels: [], authorAssociation: "NONE"}]')"
  tune '.labels.areaPaths = {paths: {"x/": "area:x"}, other: "area:other"}'
  local run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0", state: "failed", ended: "2026-11-30T10:00:00Z", sha: $s,
    files: {failed: ["x/a1.test.sh"]}}' > "$run"
  loop release-run fixcards 1.1.0 > "$T/$CASE/out" 2>&1 || fail "fixcards failed: $(cat "$T/$CASE/out")"
  [ "$(jq -sc 'map(.title)' "$STUB/filed" 2>/dev/null)" = '["Release fix: 1 failed test files in area:x (1.1.0)"]' ] \
    || fail "an outsider's issue the pick holds kept x/a1.test.sh off a fix card: $(cat "$STUB/filed" "$T/$CASE/out" 2>&1)"
}
# Bug it catches: a collaborator's fix (#53) seen while collaborators started queued (startSeen has it, held does not),
# then collaborators switched to held. The pick reads the held list and runs #53, but fixcards judged #53 by the start
# setting of now, held it, and filed a second fix card for x/a1.test.sh.
t_relfixcardsseen() {
  setup "$(jq -cn '[{number: 53, title: "claim", body: "File: x/a1.test.sh\n\nRelease fix: 1.1.0", createdAt: "2026-12-01T00:00:00Z", labels: [], authorAssociation: "COLLABORATOR", author: {login: "c1"}}]')"
  tune '.labels.areaPaths = {paths: {"x/": "area:x"}, other: "area:other"}'
  loop control start collaborator held > /dev/null && jq -c '.startSeen += [53]' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" || fail "the control fixture could not be made"
  local run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0", state: "failed", ended: "2026-11-30T10:00:00Z", sha: $s,
    files: {failed: ["x/a1.test.sh"]}}' > "$run"
  loop release-run fixcards 1.1.0 > "$T/$CASE/out" 2>&1 || fail "fixcards failed: $(cat "$T/$CASE/out")"
  [ ! -s "$STUB/filed" ] && grep -qF 'x/a1.test.sh is named by an open fix card of 1.1.0' "$T/$CASE/out" \
    || fail "a queued collaborator's open fix the pick runs did not keep x/a1.test.sh off a second card: $(cat "$STUB/filed" "$T/$CASE/out" 2>&1)"
}
# A fix from this run still claimed its file after the owner released and held it again.
t_relfixcardsownheld() {
  setup "$(jq -cn '[{number: 54, title: "claim", body: "File: x/a1.test.sh\n\nRelease fix: 1.1.0", createdAt: "2026-12-01T00:00:00Z", labels: [], authorAssociation: "OWNER"}]')"
  tune '.labels.areaPaths = {paths: {"x/": "area:x"}, other: "area:other"}'
  loop control hold 54 && loop control release 54 && loop control hold 54 || fail "could not release and hold #54 again"
  local run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0", state: "failed", ended: "2026-11-30T10:00:00Z", sha: $s,
    files: {failed: ["x/a1.test.sh"]}}' > "$run"
  jq '{version, ended, issues: [54]}' "$run" > "${run%/*}/fixcards.json" || fail "could not record fix #54"
  loop release-run fixcards 1.1.0 > "$T/$CASE/out" 2>&1 || fail "fixcards failed: $(cat "$T/$CASE/out")"
  [ "$(jq -sc 'map(.title)' "$STUB/filed" 2>/dev/null)" = '["Release fix: 1 failed test files in area:x (1.1.0)"]' ] \
    || fail "the owner's fix the pick holds (control hold 54) kept x/a1.test.sh off a fix card: $(cat "$STUB/filed" "$T/$CASE/out" 2>&1)"
}
# Bug it catches (#3197): `conveyor.sh card` (cardnew(), lib/testaction.sh), the Foreman's order, filed every issue with
# the pack's type label, so a cleanup was held to the bug-card check, which it cannot pass. A body with no
# `## What happens now` section (one in a fenced block does not count) gets no type label; one with the section gets it;
# a `Labels: bug` line with no such section gets it too, as planissues reads that line.
t_cardtypelabel() {
  setup '[]'
  local b='Rename x.\n\n## Cause\nNone.\n\n## Done when\n- x is renamed.\n' out
  loop card 'Cleanup' "$(printf "$b"'\n```\n## What happens now\n```\n')" > "$T/$CASE/out" 2>&1 \
    && loop card 'Fix' "$(printf '## What happens now\nIt fails.\n\n'"$b")" >> "$T/$CASE/out" 2>&1 \
    && loop card 'Asked' "$(printf 'Labels: bug\n\n'"$b")" >> "$T/$CASE/out" 2>&1 || fail "card failed: $(cat "$T/$CASE/out")"
  out=$(jq -sc 'map([.title, (.labels | map(.name) | index("bug") != null)])' "$STUB/filed")
  [ "$out" = '[["Cleanup",false],["Fix",true],["Asked",true]]' ] \
    || fail "the type label did not follow the body (a cleanup, a fix, a Labels: bug line): $out $(cat "$T/$CASE/out")"
}
# Bug it catches: the rest of the release-check rule, which the Foreman follows for a red release suite, told it to
# file one fix card for each failure, so the Foreman never ran `release-run fixcards` and filed no bundle.
t_relfixcardshow() {
  setup '[]'
  local out
  out=$(loop auto standing release-check how 2>&1) || fail "auto standing release-check how failed: $out"
  [[ $out == *'run `release-run fixcards <version>`'*'bundled by area'* ]] || fail "the release-check rule does not send the Foreman to release-run fixcards: $out"
}
# Self-heals entry he87bff7b69d6. Bug it catches: relfixcards() captured `card --release` with `$(...)`, so a stop
# (the Foreman's 45 s ask limit) while tahold() ran its label edit lost the issue number that cardnew() already printed
# before tahold(), and an immediate retry before GitHub's search indexed the issue filed a duplicate.
t_relfixcardstimeout() {
  local d=$T/$CASE run=$T/$CASE/cards/release/run.json p fd url
  setup '[]'
  tune '.labels.areaPaths = {paths: {"x/": "area:x"}, other: "area:other"}'
  mkdir -p "${run%/*}" && mkfifo "$d/out" || fail "the run folder or FIFO could not be made"
  jq -n --arg s "$(git -C "$R" rev-parse HEAD)" '{kind: "release", step: "release-prep", version: "1.1.0", state: "failed", ended: "2026-11-30T10:00:00Z", sha: $s,
    files: {failed: ["x/a1.test.sh"]}}' > "$run"
  # stub: pause tahold()'s `gh issue edit` after cardnew() printed the new issue's URL, simulating a slow label update.
  printf '%s\n' "printf '%s\\n' \"\$n\" > $(printf %q "$d/editing"); exec sleep 30" > "$STUB/edit-cmd" # sleep: pauses edit until the case sends TERM
  set -m # a group of its own, as timeout runs `foreman.sh ask`
  loop release-run fixcards 1.1.0 > "$d/out" 2> "$d/err" & p=$!
  set +m
  exec {fd}< "$d/out"
  read -r -t "$(loadlimit 5 20)" url <&"$fd"; exec {fd}<&-
  kill -TERM -- "-$p" 2>/dev/null; wait "$p" 2>/dev/null
  [[ $url == */issues/* ]] || fail "relfixcards() did not print and record the new issue before tahold() ended (edit: $(cat "$d/editing" 2>/dev/null), err: $(cat "$d/err" 2>/dev/null))"
  # Immediate retry before GitHub's search finds the issue, while relissue() can read it by number.
  rm -f "$STUB/edit-cmd" && touch "$STUB/list-filed"
  # stub: gh issue list leaves out the newly filed issue, as GitHub's search does before indexing it.
  echo 'issues() { jq -cs ".[0]" "$STUB/issues.json"; }' > "$STUB/list-cmd"
  loop release-run fixcards 1.1.0 > "$d/out2" 2>&1 || fail "the retry failed: $(cat "$d/out2")"
  [ "$(jq -sc length "$STUB/filed")" = 1 ] && grep -qF 'x/a1.test.sh is named by an open fix card of 1.1.0' "$d/out2" \
    || fail "an immediate retry after a timeout during tahold() filed a duplicate: $(cat "$STUB/filed" "$d/out2")"
}
