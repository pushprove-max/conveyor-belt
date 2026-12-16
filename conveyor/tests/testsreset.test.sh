#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#3006): `tests reset report`, `plan`, `replay` and `apply` (commands/tests-reset.sh), which classify a
# project's test files from the record of suite runs, the card records and git, write the plan file, replay past fixes
# against it, and make the branch that applies it.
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
# helper), the pack's test.control, or a never-failed file that the pack names or a kept file loads (also by a
# JavaScript import with no extension, as jsloads() reads it), so `remove` held a file a kept test needs.
t_testsresetplan() {
  local out i fs='{}' want ss=()
  setup '[]'
  # core/: each core/s<i> a spine candidate, and core/nfc.test.sh never failed but in pipelineFiles.
  tune '.pipelineFiles = ["core/"] | .test.control = ["ctl.test.sh"] | .test.spineHelpers = ["shared.test.sh"]'
  for i in $(seq 1 13); do fs=$(jq -c --arg f "core/s$i.test.sh" --argjson s "$((14 - i))" '.[$f] = [$s, [1]]' <<<"$fs"); done
  for i in $(seq 1 12); do ss+=("core/s$i.test.sh"); done
  resetfiles 'core/s13.test.sh=. "$(dirname "$0")/../helpers/h.sh"' 'helpers/h.sh=source "${BASH_SOURCE[0]%/*}/h2.sh"' helpers/h2.sh \
    "${ss[@]}" 'rt.test.sh=. ./nfl.test.sh' nfl.test.sh nf.test.sh shared.test.sh core/nfc.test.sh ctl.test.sh none.test.sh \
    "j.test.mjs=import { h } from './jl.test';" jl.test.mjs
  # Each core/s<i> failed and takes 14 - i s, so s13 is the fastest; rt failed and is over 20 s.
  fs=$(jq -c '. + {"shared.test.sh": [1, []], "rt.test.sh": [40, [1]], "nfl.test.sh": [1, []], "nf.test.sh": [1, []], "core/nfc.test.sh": [1, []], "ctl.test.sh": [1, []], "jl.test.mjs": [1, []]}' <<<"$fs")
  resetwhole 2 1 "$fs"
  jq -cn '{time: "2026-11-03T00:00:00Z", how: "hand", sha: "abc", wall: null, files: {"nf.test.sh": {result: "ok", sec: 1}}}' >> "$ST/suiteruns.jsonl"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset plan 2>&1) && fail "tests reset plan with 2 whole-suite runs did not refuse: $out"
  grep -qF "not enough runs on record to judge the test files" <<<"$out" || fail "the refusal with 2 whole-suite runs did not give the reason: $out"
  [ ! -e "$R/.conveyor/tests-reset.plan.json" ] || fail "a refused plan wrote the plan file: $(cat "$R/.conveyor/tests-reset.plan.json")"
  resetwhole 8 4 "$fs"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset plan 2>&1) || fail "tests reset plan with 10 whole-suite runs failed: $out"
  want=$(jq -cn '{spine: [range(13; 1; -1) | "core/s\(.).test.sh"],
    keep: ["core/nfc.test.sh", "core/s1.test.sh", "ctl.test.sh", "helpers/h.sh", "helpers/h2.sh", "jl.test.mjs", "nfl.test.sh", "rt.test.sh", "shared.test.sh"],
    remove: ["nf.test.sh"], undecided: ["a.test.sh", "j.test.mjs", "none.test.sh"]}')
  [ "$(jq -c . "$R/.conveyor/tests-reset.plan.json")" = "$want" ] || fail "the plan file is $(jq -c . "$R/.conveyor/tests-reset.plan.json"), not $want"
}

# Bug it catches: the Board's report (report --board, the snapshot's tests.reset) missed a test file that a kept file
# loads through a helper (the Board would then let Remove take it), named a helper that is no test file as a loader,
# or left out the plan file or the runs needed; Save plan (save) wrote a plan that removes a file a kept file loads, a
# path in two lists, a path git does not track, or a shape with another key, or did not write the file plan writes.
t_testsresetboard() {
  local out b rp plan='{"spine":["k.test.sh"],"keep":["rt.test.sh","helpers/h.sh"],"remove":["nf.test.sh"],"undecided":["a.test.sh","nfl.test.sh","helpers/deep.test.sh"]}'
  setup '[]'
  resetfiles 'k.test.sh=. helpers/h.sh' 'helpers/h.sh=source "${BASH_SOURCE[0]%/*}/deep.test.sh"' helpers/deep.test.sh \
    'rt.test.sh=. ./nfl.test.sh' nfl.test.sh nf.test.sh
  resetwhole 3 1 '{"k.test.sh": [1, [1]], "rt.test.sh": [2, []], "nf.test.sh": [1, []]}'
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset report --board 2>&1) || fail "tests reset report --board failed: $out"
  b=$(jq -c '{at, whole, need, few, days, tag, branch, file, plan, committed, loads: [.rows[] | {(.file): .loadedBy}] | add}' "$ST/testsreset.json")
  [ "$b" = '{"at":"2026-12-06T00:00:00Z","whole":3,"need":3,"few":"not enough runs on record to judge the test files","days":90,"tag":"archive/pre-test-reset","branch":"tests-reset","file":".conveyor/tests-reset.plan.json","plan":null,"committed":null,"loads":{"a.test.sh":[],"helpers/deep.test.sh":["k.test.sh"],"k.test.sh":[],"nf.test.sh":[],"nfl.test.sh":["rt.test.sh"],"rt.test.sh":[]}}' ] \
    || fail "the Board's report is $b"
  for bad in "$(jq -c '.remove += ["nfl.test.sh"] | .undecided -= ["nfl.test.sh"]' <<<"$plan")=nfl.test.sh is in remove, and a kept test file loads it" \
    "$(jq -c '.keep += ["nf.test.sh"]' <<<"$plan")=nf.test.sh is in two lists" "$(jq -c '.keep += ["gone.sh"]' <<<"$plan")=gone.sh is no tracked file" \
    "$(jq -c '.remove += ["helpers/h.sh"] | .keep -= ["helpers/h.sh"]' <<<"$plan")=helpers/h.sh is in spine or remove, and is no tracked test file" \
    "$(jq -c '.extra = []' <<<"$plan")=is not an object of the lists"; do
    out=$(loop tests reset save "${bad%%=*}" 2>&1) && fail "tests reset save ${bad%%=*} did not refuse: $out"
    grep -qF "${bad#*=}" <<<"$out" || fail "tests reset save ${bad%%=*} refused with no reason \"${bad#*=}\": $out"
    [ ! -e "$R/.conveyor/tests-reset.plan.json" ] || fail "a refused save of ${bad%%=*} wrote the plan file"
  done
  out=$(loop tests reset save "$plan" 2>&1) || fail "tests reset save of a good plan failed: $out"
  [ "$(jq -c . "$R/.conveyor/tests-reset.plan.json")" = "$plan" ] || fail "the saved plan file is $(cat "$R/.conveyor/tests-reset.plan.json")"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset report --board 2>&1) || fail "tests reset report --board failed: $out"
  [ "$(jq -c .plan "$ST/testsreset.json")" = "$plan" ] || fail "the Board's report does not carry the saved plan: $(jq -c .plan "$ST/testsreset.json")"
  # Bug it catches: the report gave the Board only the plan file in main's folder, so a plan saved after the commit
  # (nf moved to keep) was reviewed while apply reads the committed one, which removes nf.
  [ "$(jq -c .committed "$ST/testsreset.json")" = null ] || fail "the report has a committed plan before any commit: $(jq -c .committed "$ST/testsreset.json")"
  resetplancommit "$plan"
  out=$(loop tests reset save "$(jq -c '.keep += ["nf.test.sh"] | .remove = []' <<<"$plan")" 2>&1) || fail "tests reset save of nf moved to keep failed: $out"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset report --board 2>&1) || fail "tests reset report --board failed: $out"
  [ "$(jq -c '[.plan.remove, .committed]' "$ST/testsreset.json")" = "[[],$plan]" ] \
    || fail "the Board's report after a save not committed is $(jq -c '{plan, committed}' "$ST/testsreset.json"), not the saved plan and the committed $plan"
  # Bug it catches: the Board's report left out the replay file's results (the view could show no missed past bug),
  # or passed on a replay file of another shape for the view to draw. No replay file: null.
  [ "$(jq -c .replay "$ST/testsreset.json")" = null ] || fail "with no replay file the Board's report has replay $(jq -c .replay "$ST/testsreset.json")"
  rp='{"head":"h1","plan":"p1","commits":[{"sha":"a1","subject":"fix: p2","class":"missed","failing":[{"file":"nf.test.sh","list":"remove"}],"uncounted":[]},{"sha":"b2","subject":"fix: p3","class":"not shown","failing":[],"uncounted":["k.test.sh"]}]}'
  printf '%s\n' "$rp" > "$R/.conveyor/tests-reset.replay.json"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset report --board 2>&1) || fail "tests reset report --board with a replay file failed: $out"
  [ "$(jq -c .replay "$ST/testsreset.json")" = "$(jq -c 'del(.commits[].uncounted)' <<<"$rp")" ] \
    || fail "the Board's report does not carry the replay file: $(jq -c .replay "$ST/testsreset.json")"
  jq -c '.commits[0].failing = "nf.test.sh"' <<<"$rp" > "$R/.conveyor/tests-reset.replay.json"
  out=$(CONVEYOR_NOW=$RESETNOW loop tests reset report --board 2>&1) || fail "tests reset report --board with a bad replay file failed: $out"
  [ "$(jq -c .replay "$ST/testsreset.json")" = null ] || fail "a replay file of another shape gave replay $(jq -c .replay "$ST/testsreset.json")"
  rm -f "$R/.conveyor/tests-reset.replay.json"
  # Bug it catches: Save plan took a remove file that the pack's test.control names, a plan apply then refuses.
  tune '.test.control = ["nf.test.sh"]'
  rm -f "$R/.conveyor/tests-reset.plan.json"
  out=$(loop tests reset save "$plan" 2>&1) && fail "tests reset save of a remove file test.control names did not refuse: $out"
  grep -qF "nf.test.sh is in remove, and the pack names it in test.cardSpine, test.spineHelpers, pipelineFiles or test.control" <<<"$out" \
    && [ ! -e "$R/.conveyor/tests-reset.plan.json" ] || fail "tests reset save of a remove file test.control names: $out"
  # A manual edit must not put a protected helper back in remove.
  tune '.test.control = [] | .test.spineHelpers = ["nf.test.sh"]'
  out=$(loop tests reset save "$plan" 2>&1) && fail "save allowed removal of a Spine helper: $out"
  grep -qF "nf.test.sh is in remove" <<<"$out" && [ ! -e "$R/.conveyor/tests-reset.plan.json" ] \
    || fail "save did not protect the Spine helper: $out"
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

# The fixture of apply: core/s1.test.sh, k.test.sh, r1.test.sh and r2.test.sh with a.test.sh, 5 test files, and
# README.md, whose first line names r1.test.sh, committed on main with pipelineFiles ["core/"].
RESETAPPLYPLAN='{"spine": ["core/s1.test.sh"], "keep": ["k.test.sh"], "remove": ["r1.test.sh", "r2.test.sh"], "undecided": ["a.test.sh"]}'
resetapplyfix() {
  setup '[]'
  tune '.pipelineFiles = ["core/"]'
  resetfiles core/s1.test.sh k.test.sh r1.test.sh r2.test.sh 'README.md=run r1.test.sh by hand'
}
# Commits the pack and the plan file <plan json> on main (the fixture's .gitignore leaves .conveyor/ out, a project's does not).
resetplancommit() { # <plan json>
  printf '%s\n' "$1" > "$R/.conveyor/tests-reset.plan.json"
  git -C "$R" add -f .conveyor/project.json .conveyor/tests-reset.plan.json && git -C "$R" commit -qm plan || fail "the plan file could not be committed"
}
# A replay file of the plan whose blob id is <plan blob>, run on main's head, with one missed bug.
resetreplayfile() { # <plan blob>
  jq -cn --arg p "$1" --arg h "$(git -C "$R" rev-parse HEAD)" '{head: $h, plan: $p, commits: [{sha: "abc", subject: "fix: x", class: "missed", failing: [{file: "r2.test.sh", list: "remove"}], uncounted: []}]}' \
    > "$R/.conveyor/tests-reset.replay.json"
}

# Runs tests reset apply with <options> and fails unless it refuses with <the reason> and changes no branch or tag.
resetrefused() { # <the reason> <apply's options...>
  local w=$1 out refs; shift
  refs=$(git -C "$R" for-each-ref)
  out=$(loop tests reset apply "$@" 2>&1) && fail "tests reset apply $* did not refuse ($w): $out"
  grep -qF -- "$w" <<<"$out" || fail "tests reset apply $* did not give the reason \"$w\": $out"
  [ "$(git -C "$R" for-each-ref)" = "$refs" ] || fail "a refused tests reset apply $* changed a branch or a tag: $out"
}

# Bug it catches: apply changed main (its head, its checkout or its pack) or the control record, put the tag anywhere
# but main's head, left a remove file on the branch, changed pipelineFiles or missed test.cardSpine, missed a
# line that names a removed file, gave no count of missed bugs from the replay file, or left out the rules line.
t_testsresetapply() {
  local out head before ctl
  resetapplyfix
  resetplancommit "$RESETAPPLYPLAN"
  head=$(git -C "$R" rev-parse HEAD)
  resetreplayfile "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)"
  before=$(cd "$R" && git status --porcelain && cat .conveyor/project.json | cksum) ctl=$(cksum < "$ST/control.json")
  out=$(loop tests reset apply 2>&1) || fail "tests reset apply failed: $out"
  [ "$(git -C "$R" rev-parse refs/tags/archive/pre-test-reset)" = "$head" ] || fail "the tag archive/pre-test-reset is not on main's head $head: $out"
  [ "$(git -C "$R" rev-parse tests-reset^)" = "$head" ] \
    && [ "$(git -C "$R" diff --name-status "$head" tests-reset | tr '\t\n' ' ')" = "M .conveyor/project.json D r1.test.sh D r2.test.sh " ] \
    || fail "the branch tests-reset is not main's head with the remove files gone and the pack changed: $(git -C "$R" diff --name-status "$head" tests-reset)"
  git -C "$R" show tests-reset:.conveyor/project.json | jq -e '.test.cardSpine == ["core/s1.test.sh"] and .pipelineFiles == ["core/"]' > /dev/null || fail "the branch's pack is $(git -C "$R" show tests-reset:.conveyor/project.json | jq -c '{pipelineFiles, test}')"
  [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] && [ "$(cd "$R" && git status --porcelain && cat .conveyor/project.json | cksum)" = "$before" ] \
    && [ "$(cksum < "$ST/control.json")" = "$ctl" ] || fail "tests reset apply changed main or the control record: $(git -C "$R" status --short)"
  # The committed plan names both removed files too: it is no leftover.
  grep -qxF "README.md:1:run r1.test.sh by hand" <<<"$out" && grep -qF "still name a removed file (1)" <<<"$out" && grep -qF "the replay found 1 past bug(s) that this plan would miss" <<<"$out" \
    || fail "tests reset apply did not print the leftover line or the count of missed bugs: $out"
  [ "$(tail -n 1 <<<"$out")" = "The two tiers expect the rule Skip the Test step off (conveyor.sh control rules testskip=off) and the rule nightly off (conveyor.sh control rules nightly=off); this command changed no rule." ] \
    || fail "the last line of tests reset apply does not name the rules: $out"
}

# Bug it catches: apply went on with no plan committed on main, a remove list over 80% without --large, no replay file
# or a replay of another plan or of a main whose test or code files changed since, an existing archive tag, or a remove file in the pack's Spine; made a tag or branch on a
# refusal; refused with --no-replay, or made no branch; or gave a Spine to a pack that has one.
t_testsresetapplyrefuse() {
  local out
  resetapplyfix
  # p.sh is code under test: k.test.sh reads it. The replay check below edits it.
  resetfiles 'p.sh=echo old' 'k.test.sh=[ "$(cat p.sh)" = "echo old" ]'
  printf '%s\n' "$RESETAPPLYPLAN" > "$R/.conveyor/tests-reset.plan.json"
  resetrefused "tests-reset.plan.json is not committed on main" --no-replay
  # 5 of the 5 test files: over 80%.
  resetplancommit '{"spine": [], "keep": [], "remove": ["a.test.sh", "core/s1.test.sh", "k.test.sh", "r1.test.sh", "r2.test.sh"], "undecided": []}'
  resetrefused "the plan removes 5 of the 5 test files, over 80%: give --large" --no-replay
  resetreplayfile "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)"
  tune '.test.cardSpine = ["k.test.sh"]'
  resetplancommit "$RESETAPPLYPLAN"
  resetrefused "the plan changed after the replay: run tests reset replay first, or give --no-replay"
  rm "$R/.conveyor/tests-reset.replay.json"
  resetrefused "there is no .conveyor/tests-reset.replay.json: run tests reset replay first, or give --no-replay"
  git -C "$R" tag archive/pre-test-reset HEAD~1
  resetrefused "the tag archive/pre-test-reset exists" --no-replay
  git -C "$R" tag -d archive/pre-test-reset > /dev/null
  # k.test.sh is in the pack's Spine: removing it would leave the Spine naming a file the branch does not have.
  resetplancommit '{"spine": [], "keep": ["core/s1.test.sh"], "remove": ["k.test.sh", "r1.test.sh"], "undecided": ["a.test.sh", "r2.test.sh"]}'
  resetrefused "k.test.sh is in remove, and the pack names it in test.cardSpine" --no-replay
  # A committed plan can bypass save and remove a helper from the branch.
  tune '.test.spineHelpers = ["r1.test.sh"]'
  resetplancommit "$RESETAPPLYPLAN"
  resetrefused "r1.test.sh is in remove" --no-replay
  tune 'del(.test.spineHelpers)'
  resetplancommit "$RESETAPPLYPLAN"
  # Bug it catches: the Board's apply made the branch of a plan other than the one it reviewed. The report (and so the
  # review) has the plan that keeps r1.test.sh; main then reverts to the plan that removes it, whose replay still
  # matches, and the press gives the reviewed plan's id.
  resetreplayfile "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)"
  resetplancommit "$(jq -c '.keep += ["r1.test.sh"] | .remove -= ["r1.test.sh"]' <<<"$RESETAPPLYPLAN")"
  out=$(loop tests reset report --board 2>&1) || fail "tests reset report --board failed: $out"
  jq -e --arg c "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)" '.committedId == $c and .committed.keep == ["k.test.sh", "r1.test.sh"]' "$ST/testsreset.json" > /dev/null \
    || fail "the Board's report does not give the committed plan and its blob id: $(jq -c '{committed, committedId}' "$ST/testsreset.json")"
  git -C "$R" revert --no-edit HEAD > /dev/null || fail "the plan commit could not be reverted"
  resetrefused "the plan committed on main is not the plan reviewed" --plan "$(jq -r .committedId "$ST/testsreset.json")"
  # Bug it catches: apply looked only at test files, so it took a replay of a main whose code under test changed since.
  # Main edits p.sh (a non-test, non-doc file that k.test.sh reads) after resetreplayfile() records the old HEAD and
  # leaves the plan and every test file as they were; that replay record belongs to the old p.sh, so its count may no
  # longer hold.
  RESETMSG='change code' resetfiles 'p.sh=echo changed'
  resetrefused "p.sh changed on main after the replay: run tests reset replay first, or give --no-replay" --plan "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)"
  resetreplayfile "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)"
  # Bug it catches: apply took a replay of a main that still had a test file the plan keeps. Main deletes a.test.sh
  # after the replay and leaves the plan, so the plan's blob id still matches the replay's, but the replay's count of
  # missed bugs credits a.test.sh with catches it can no longer make.
  git -C "$R" rm -q a.test.sh && git -C "$R" commit -qm 'drop a' || fail "a.test.sh could not be deleted"
  resetrefused "a.test.sh changed on main after the replay: run tests reset replay first, or give --no-replay" --plan "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)"
  rm "$R/.conveyor/tests-reset.replay.json"
  out=$(loop tests reset apply --no-replay --plan "$(git -C "$R" rev-parse HEAD:.conveyor/tests-reset.plan.json)" 2>&1) || fail "tests reset apply --no-replay with no replay file did not go on: $out"
  git -C "$R" rev-parse -q --verify refs/heads/tests-reset > /dev/null && grep -qF "the Card Spine kept as it was" <<<"$out" \
    && [ "$(git -C "$R" diff HEAD tests-reset -- .conveyor/project.json)" = "" ] \
    || fail "apply --no-replay made no branch, or changed the pack of a project whose test.cardSpine is set: $out $(git -C "$R" diff HEAD tests-reset -- .conveyor/project.json)"
}
