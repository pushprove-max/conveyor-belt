#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#3006): `tests reset report` and `tests reset plan` (commands/tests-reset.sh), which classify a
# project's test files from the record of suite runs, the card records and git, and write the plan file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The clock of each command, in epoch seconds as clock() (lib/control.sh) reads it: the 90-day window ends at
# 2026-12-06T00:00:00Z, so the fixture's failures of 2026-11 stay recent on any day the suite runs.
RESETNOW=1796515200
# Commits each <path>[=<text>] to main (the text "t" when none is given), with the subject RESETMSG ("files" when unset).
resetfiles() { # <path>[=<text>]...
  local a p
  for a; do p=${a%%=*}; mkdir -p "$R/$(dirname "$p")"; if [[ $a == *=* ]]; then printf '%s\n' "${a#*=}" > "$R/$p"; else echo t > "$R/$p"; fi; done
  git -C "$R" add -A && git -C "$R" commit -qm "${RESETMSG:-files}" || fail "the fixture's test files could not be committed"
}
# Appends <n> whole-suite runs (a wall) to the record of suite runs, the first at day <from> of 2026-11. <files> is a
# JSON object of <path>: [<sec>, <the run numbers, from 1, that fail>]. Each run gives each file of it.
resetwhole() { # <n> <from> <files json>
  jq -cn --argjson n "$1" --argjson d "$2" --argjson fs "$3" 'range(1; $n + 1) as $i
    | {time: "2026-11-\($d + $i - 1 | tostring | if length == 1 then "0" + . else . end)T00:00:00Z", how: "full", sha: "abc", wall: 100,
       files: ($fs | map_values({result: (if (.[1] | index($i)) then "fail" else "ok" end), sec: .[0], cpu: null}))}' >> "$ST/suiteruns.jsonl"
}
# One landed card line of card <card> at <time> whose testedits name <file>.
resetcard() { # <card> <time> <file>
  jq -cn --arg c "$1" --arg t "$2" --arg f "$3" '{card: $c, issue: 9, step: "landed", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "",
    reason: "", testedits: [{file: $f, read: true, casesDeleted: 0, changedExpected: 0, removedAsserts: 0, skipsAdded: 0, timeoutsRaised: 0}]}' >> "$ST/cards.jsonl"
}

# Bug it catches: a file put in the wrong class (a failure older than 90 days or a run over 20 s made a spine
# candidate, a card older than 90 days counted, a file with no failure and under 10 runs called never failed), a mean
# in place of the median, a file with no run given a time, a run older than the newest 400 lines counted (nf's only
# failure), a test file outside git listed, or the report changing a file.
t_testsresetreport() {
  local out d l before
  setup '[]'
  tune '.pipelineFiles = ["core/"]'
  resetfiles core/sc.test.sh core/old.test.sh cc.test.sh cw.test.sh slow.test.sh nf.test.sh few.test.sh none.test.sh
  echo u > "$R/u.test.sh" # in main's folder, not in git: it has runs and is never listed
  d=$(git -C "$R" log -1 --format=%cs)
  # The oldest line, which the newest 400 leave out: nf.test.sh's one failure.
  jq -cn '{time: "2026-11-01T00:00:00Z", how: "hand", sha: "abc", wall: null, files: {"nf.test.sh": {result: "fail", sec: 1}}}' >> "$ST/suiteruns.jsonl"
  # core/old.test.sh's one failure, older than 90 days; then lines of a file that is gone, up to 391 lines in all.
  jq -cn '{time: "2026-05-01T00:00:00Z", how: "hand", sha: "abc", wall: null, files: {"core/old.test.sh": {result: "fail", sec: 2}}}' >> "$ST/suiteruns.jsonl"
  jq -cn 'range(389) | {time: "2026-11-02T00:00:00Z", how: "hand", sha: "abc", wall: null, files: {"gone.test.sh": {result: "ok", sec: 1}}}' >> "$ST/suiteruns.jsonl"
  # sc's times 1, 12, 12 and 7 of 5: the median is 5, the mean 6. The newest 10 runs, 401 lines in all.
  resetwhole 1 10 '{"core/sc.test.sh": [1, [1]], "cc.test.sh": [4, [1]], "cw.test.sh": [3, [1]], "slow.test.sh": [30, [1]], "core/old.test.sh": [2, []], "nf.test.sh": [1, []], "few.test.sh": [1, []], "u.test.sh": [1, [1]]}'
  resetwhole 2 11 '{"core/sc.test.sh": [12, []], "cc.test.sh": [4, []], "cw.test.sh": [3, []], "slow.test.sh": [30, []], "core/old.test.sh": [2, []], "nf.test.sh": [1, []], "few.test.sh": [1, []]}'
  resetwhole 7 13 '{"core/sc.test.sh": [5, []], "cc.test.sh": [4, []], "cw.test.sh": [3, []], "slow.test.sh": [30, []], "core/old.test.sh": [2, []], "nf.test.sh": [1, []]}'
  [ "$(wc -l < "$ST/suiteruns.jsonl")" = 401 ] || fail "the fixture's record of suite runs is not 401 lines: $(wc -l < "$ST/suiteruns.jsonl")"
  # cc: 3 cards in the window; cw: 2 in it and 1 before it (with it, 3 would make cw a spine candidate).
  for l in k1 k2 k3; do resetcard "$l" 2026-11-20T00:00:00Z cc.test.sh; done
  resetcard k1 2026-11-20T00:00:00Z cw.test.sh; resetcard k4 2026-11-21T00:00:00Z cw.test.sh; resetcard k5 2026-06-01T00:00:00Z cw.test.sh
  before=$(cd "$R" && git status --porcelain && cat .conveyor/project.json "$ST/suiteruns.jsonl" | cksum)
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset report 2>&1) || fail "tests reset report failed: $out"
  # a.test.sh: the fixture's own test file, with no run.
  [ "$out" = "a.test.sh  no time  0 runs, 0 failures, 0 cards in 90 days  last change $(git -C "$R" log -1 --format=%cs -- a.test.sh)  no run on record
cc.test.sh  4 s  10 runs, 1 failure, 3 cards in 90 days  last change $d  spine candidate
core/old.test.sh  2 s  11 runs, 1 failure, 0 cards in 90 days  last change $d  release tier
core/sc.test.sh  5 s  10 runs, 1 failure, 0 cards in 90 days  last change $d  spine candidate
cw.test.sh  3 s  10 runs, 1 failure, 2 cards in 90 days  last change $d  release tier
few.test.sh  1 s  3 runs, 0 failures, 0 cards in 90 days  last change $d  too few runs
nf.test.sh  1 s  10 runs, 0 failures, 0 cards in 90 days  last change $d  never failed
none.test.sh  no time  0 runs, 0 failures, 0 cards in 90 days  last change $d  no run on record
slow.test.sh  30 s  10 runs, 1 failure, 0 cards in 90 days  last change $d  release tier" ] || fail "tests reset report printed: $out"
  [ "$(cd "$R" && git status --porcelain && cat .conveyor/project.json "$ST/suiteruns.jsonl" | cksum)" = "$before" ] && [ ! -e "$R/.conveyor/tests-reset.plan.json" ] \
    || fail "tests reset report changed a file of main or the state folder"
}

# Bug it catches: plan wrote a file with fewer than 3 whole-suite runs, or no reason; put more than 12 files in spine,
# or not the fastest first; left out a helper that a Spine file loads (through a variable path, or through another
# helper), the pack's test.control, or a never-failed file that pipelineFiles names or a kept file loads (also by a
# JavaScript import with no extension, as jsloads() reads it), so `remove` held a file a kept test needs.
t_testsresetplan() {
  local out i fs='{}' want ss=()
  setup '[]'
  # core/: each core/s<i> a spine candidate, and core/nfc.test.sh never failed but in pipelineFiles.
  tune '.pipelineFiles = ["core/"] | .test.control = ["ctl.test.sh"]'
  for i in $(seq 1 13); do fs=$(jq -c --arg f "core/s$i.test.sh" --argjson s "$((14 - i))" '.[$f] = [$s, [1]]' <<<"$fs"); done
  for i in $(seq 1 12); do ss+=("core/s$i.test.sh"); done
  resetfiles 'core/s13.test.sh=. "$(dirname "$0")/../helpers/h.sh"' 'helpers/h.sh=source "${BASH_SOURCE[0]%/*}/h2.sh"' helpers/h2.sh \
    "${ss[@]}" 'rt.test.sh=. ./nfl.test.sh' nfl.test.sh nf.test.sh core/nfc.test.sh ctl.test.sh none.test.sh \
    "j.test.mjs=import { h } from './jl.test';" jl.test.mjs
  # Each core/s<i> failed and takes 14 - i s, so s13 is the fastest; rt failed and is over 20 s.
  fs=$(jq -c '. + {"rt.test.sh": [40, [1]], "nfl.test.sh": [1, []], "nf.test.sh": [1, []], "core/nfc.test.sh": [1, []], "ctl.test.sh": [1, []], "jl.test.mjs": [1, []]}' <<<"$fs")
  resetwhole 2 1 "$fs"
  jq -cn '{time: "2026-11-03T00:00:00Z", how: "hand", sha: "abc", wall: null, files: {"nf.test.sh": {result: "ok", sec: 1}}}' >> "$ST/suiteruns.jsonl"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset plan 2>&1) && fail "tests reset plan with 2 whole-suite runs did not refuse: $out"
  grep -qF "not enough runs on record to judge the test files" <<<"$out" || fail "the refusal with 2 whole-suite runs did not give the reason: $out"
  [ ! -e "$R/.conveyor/tests-reset.plan.json" ] || fail "a refused plan wrote the plan file: $(cat "$R/.conveyor/tests-reset.plan.json")"
  resetwhole 8 4 "$fs"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset plan 2>&1) || fail "tests reset plan with 10 whole-suite runs failed: $out"
  want=$(jq -cn '{spine: [range(13; 1; -1) | "core/s\(.).test.sh"],
    keep: ["core/nfc.test.sh", "core/s1.test.sh", "ctl.test.sh", "helpers/h.sh", "helpers/h2.sh", "jl.test.mjs", "nfl.test.sh", "rt.test.sh"],
    remove: ["nf.test.sh"], undecided: ["a.test.sh", "j.test.mjs", "none.test.sh"]}')
  [ "$(jq -c . "$R/.conveyor/tests-reset.plan.json")" = "$want" ] || fail "the plan file is $(jq -c . "$R/.conveyor/tests-reset.plan.json"), not $want"
}

# Bug it catches: replay counted a test file that fails on the unchanged head (tbad would make "fix: p3" caught), put a
# bug in the wrong class (a failing file in keep called missed, or one in remove called caught), took a commit that is
# no fix or that changes no test file, changed the plan file, left its copy of main behind, or let --last pass 50.
t_testsresetreplay() {
  local out plan wts head
  setup '[]'
  tune '.test.fileCommand = "bash"'
  RESETMSG='feat: base' resetfiles p1.sh=bad p2.sh=bad p3.sh=bad
  # Each fix makes its p<n>.sh good and adds the test file that checks it. tbad.test.sh fails on any tree.
  RESETMSG='fix: p1 is good' resetfiles p1.sh=good 't1.test.sh=[ "$(cat p1.sh)" = good ]'
  RESETMSG='fix: p2 is good' resetfiles p2.sh=good 't2.test.sh=[ "$(cat p2.sh)" = good ]'
  RESETMSG='fix: p3 is good' resetfiles p3.sh=good t3.test.sh=true 'tbad.test.sh=exit 1'
  # Not taken: a feat commit (its t4 would fail once p4.sh is gone), and a fix that changes no test file.
  RESETMSG='feat: p4' resetfiles p4.sh=x 't4.test.sh=[ -f p4.sh ]'
  RESETMSG='fix: p5' resetfiles p5.sh=x
  head=$(git -C "$R" rev-parse HEAD)
  printf '%s\n' '{"spine": [], "keep": ["t1.test.sh", "t3.test.sh", "t4.test.sh", "tbad.test.sh"], "remove": ["t2.test.sh"], "undecided": ["a.test.sh"]}' \
    > "$R/.conveyor/tests-reset.plan.json"
  plan=$(cksum < "$R/.conveyor/tests-reset.plan.json"); wts=$(git -C "$R" worktree list | wc -l)
  out=$(loop tests reset replay --last 51 2>&1) && fail "tests reset replay --last 51 did not refuse: $out"
  grep -qF -- "--last takes a number of commits from 1 to 50" <<<"$out" || fail "the refusal of --last 51 gave no reason: $out"
  out=$(loop tests reset replay 2>&1) || fail "tests reset replay failed: $out"
  [ "$(jq -c '[.commits[] | {subject, class, failing, uncounted}]' "$R/.conveyor/tests-reset.replay.json")" = '[{"subject":"fix: p3 is good","class":"not shown","failing":[],"uncounted":["tbad.test.sh"]},{"subject":"fix: p2 is good","class":"missed","failing":[{"file":"t2.test.sh","list":"remove"}],"uncounted":[]},{"subject":"fix: p1 is good","class":"caught by the kept set","failing":[{"file":"t1.test.sh","list":"keep"}],"uncounted":[]}]' ] \
    || fail "the replay file is $(jq -c . "$R/.conveyor/tests-reset.replay.json")"
  jq -e --arg h "$head" --arg p "$(git -C "$R" hash-object .conveyor/tests-reset.plan.json)" '.head == $h and .plan == $p' "$R/.conveyor/tests-reset.replay.json" > /dev/null \
    || fail "the replay file does not name main's head $head and the plan it read: $(jq -c '{head, plan}' "$R/.conveyor/tests-reset.replay.json")"
  grep -qxF "missed: $(git -C "$R" log -1 --format=%H --grep='^fix: p2' | cut -c1-12) fix: p2 is good: t2.test.sh" <<<"$out" \
    && grep -qF "1 caught by the kept set, 1 missed, 1 not shown, 0 not replayable" <<<"$out" \
    && grep -qF "a catch by another kept file is not seen" <<<"$out" || fail "tests reset replay printed: $out"
  [ "$(cksum < "$R/.conveyor/tests-reset.plan.json")" = "$plan" ] && git -C "$R" diff --quiet HEAD && [ "$(git -C "$R" worktree list | wc -l)" = "$wts" ] \
    || fail "tests reset replay changed the plan or main, or left its copy of main: $(git -C "$R" status --short; git -C "$R" worktree list)"
  out=$(loop tests reset replay --last 1 2>&1) || fail "tests reset replay --last 1 failed: $out"
  [ "$(jq -c '[.commits[].subject]' "$R/.conveyor/tests-reset.replay.json")" = '["fix: p3 is good"]' ] || fail "--last 1 replayed $(jq -c . "$R/.conveyor/tests-reset.replay.json")"
}
