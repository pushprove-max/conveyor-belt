#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the full test suite's fix issues of a run's confirmed cases (fullfix(), lib/fulltest.sh), batched by the
# area of each case's test file, and an open issue of an area reused by a later run.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named fb*: every case file is sourced into one shell, so a name another file uses would replace its.
# Main's test map, as lines of areas (the pack's test.map, read by mapread()): lib/tests/al.test.sh is named by its base
# name, first in alpha, then in beta; lib/tests/g.test.sh by its path, in gamma. Prints main's commit.
fbmap() {
  mkdir -p "$R/lib/tests" && : > "$R/lib/tests/al.test.sh" && : > "$R/lib/tests/g.test.sh"
  printf '%s\n' '{"outside": "lib/x.sh"}' '{"area": "alpha", "test": "al.test.sh"}' '{"area": "beta", "test": "al.test.sh"}' '{"area": "gamma", "test": "lib/tests/g.test.sh"}' > "$R/areas.jsonl"
  git -C "$R" add areas.jsonl lib/tests && git -C "$R" commit -qm map || fail "main's test map could not be committed"
  tune '.test.map = "areas.jsonl"'
  git -C "$R" rev-parse HEAD
}
fbcase() { jq -cn --arg c "$1" '{case: $c, line: "FAIL [\($c)]", runs: ["failed", "failed", "failed"], cause: "a landed commit plausibly caused it"}'; } # <case>: a confirmed case, as fulljudge() gives it

# Bug this guards (#2524): the judge filed an issue for each confirmed case, so one run that broke 14 cases filed 14.
# 12 cases of lib/tests/al.test.sh (alpha, by the test map) and 2 of b.test (no map names it: other) file 3 issues.
t_fullbatch() {
  setup '[]'
  local s i w
  s=$(fbmap)
  { for i in $(seq -w 1 12); do fbcase "lib/tests/al.test.sh: c$i"; done; fbcase "b.test: x"; fbcase "b.test: y"; } > "$STUB/fix"
  fx_in "fullfix $s \"\$STUB/fix\""
  [ "$(jq -sc 'map(.title)' "$STUB/filed" 2>&1)" = "[\"Full test suite fails: 10 cases in alpha at ${s:0:12}\",\"Full test suite fails: 2 cases in alpha at ${s:0:12}\",\"Full test suite fails: 2 cases in other at ${s:0:12}\"]" ] \
    || fail "fullfix of 12 confirmed cases of lib/tests/al.test.sh (alpha) and 2 of b.test (other) did not file 10, 2 and 2 cases: $(jq -sc 'map(.title)' "$STUB/filed" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '[group_by(.issue)[] | [.[0].area, .[0].issue, (map(.reused) | unique), length]]' "$T/$CASE/run.out")" = '[["alpha",100101,[false],10],["alpha",100102,[false],2],["other",100103,[false],2]]' ] \
    || fail "fullfix did not give each case the issue of its batch: $(cat "$T/$CASE/run.out")"
  # Each issue's body: every case of its batch with its failure, runs alone and cause, then a Done-when line for each.
  w=$(jq -cn '[[range(1; 11) | "lib/tests/al.test.sh: c\(if . < 10 then "0" else "" end)\(.)"], ["lib/tests/al.test.sh: c11", "lib/tests/al.test.sh: c12"], ["b.test: x", "b.test: y"]]')
  jq -se --arg s "${s:0:12}" --argjson w "$w" 'length == 3 and all(range(3) as $i | [.[$i].body, $w[$i]]; . as [$b, $cs]
      | ($b | [scan("(?m)^Case: ")] | length) == ($cs | length)
      and all($cs[]; . as $c | $b | contains("Case: \($c)\nFailure: FAIL [\($c)]\nRuns alone at \($s): failed, failed, failed\nCause: a landed commit plausibly caused it"))
      and ($b | split("## Done when\n")[1] | split("\n")) == ($cs | map("- \(.) passes on main, and a test covers its cause.")))' "$STUB/filed" > /dev/null \
    || fail "an issue does not list each case of its batch with its failure, runs and cause, and a Done-when line each: $(jq -sr '.[].body' "$STUB/filed")"
}

# Bug this guards (#2524): a later run filed a new issue for a new confirmed case though a judge's issue of its area
# was open: it asked only of the area's newest issue, passed over a record with no area, and filed an area's batches
# past its first. The earlier runs: alpha on open #100050, then on closed #100060 (the second issue of a 12-case run);
# other on open #100052 in a record from before cases had an area, then on closed #100051; gamma on closed #100070.
t_fullbatchagain() {
  setup '[]'
  local s i
  s=$(fbmap)
  { jq -cn '{kind: "run", sha: "0123456789ab", state: "failed", cases: [{case: "lib/tests/al.test.sh: c01", verdict: "fix", area: "alpha", issue: 100050},
      {case: "b.test: w", verdict: "fix", issue: 100052}]}'
    jq -cn '{kind: "run", sha: "0123456789ac", state: "failed", cases: [{case: "lib/tests/al.test.sh: c11", verdict: "fix", area: "alpha", issue: 100060},
      {case: "b.test: x", verdict: "fix", area: "other", issue: 100051}, {case: "lib/tests/g.test.sh: g1", verdict: "fix", area: "gamma", issue: 100070}]}'; } >> "$ST/fulltest.jsonl"
  echo OPEN > "$STUB/state.100050"; echo OPEN > "$STUB/state.100052"
  { for i in $(seq 13 24); do fbcase "lib/tests/al.test.sh: c$i"; done; fbcase "b.test: z"; fbcase "lib/tests/g.test.sh: g2"; } > "$STUB/fix"
  fx_in "fullfix $s \"\$STUB/fix\""
  [ "$(grep -o '^1000[0-9]* --body' "$STUB/comments" 2>/dev/null | sort | uniq -c | awk '{print $1 ":" $2}' | paste -sd ' ')" = '2:100050 1:100052' ] \
    && [ "$(grep -c '^Case: lib/tests/al\.test\.sh: c' "$STUB/comments")" = 12 ] && grep -qx 'Case: b.test: z' "$STUB/comments" \
    || fail "fullfix of 12 new alpha cases and one other case did not comment twice on alpha's open 100050 and once on other's open 100052: $(cat "$STUB/comments" 2>&1)"
  [ "$(jq -sc 'map(.title)' "$STUB/filed" 2>&1)" = "[\"Full test suite fails: 1 cases in gamma at ${s:0:12}\"]" ] \
    && [ "$(jq -c '[group_by(.issue)[] | [.[0].area, .[0].issue, .[0].reused, length]]' "$T/$CASE/run.out")" = '[["alpha",100050,true,12],["other",100052,true,1],["gamma",100101,false,1]]' ] \
    || fail "fullfix filed for an area with an open issue, or not for gamma, whose issue is closed: $(cat "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
}

# Bug this guards (#2524 review F1): an issue GitHub cannot find (deleted) gave no state, and the judge stopped there:
# it never reached the area's older open issue, so the area got no comment and no new issue. A 12-case run filed
# #100101 and #100102 for alpha; #100102 is deleted, #100101 is open. The next alpha case goes to #100101 as a comment.
t_fullbatchgone() {
  setup '[]'
  local s
  s=$(fbmap)
  jq -cn '{kind: "run", sha: "0123456789ab", state: "failed", cases: [range(1; 13) | {case: "lib/tests/al.test.sh: c\(.)", verdict: "fix", area: "alpha",
    issue: (if . <= 10 then 100101 else 100102 end)}]}' >> "$ST/fulltest.jsonl"
  echo OPEN > "$STUB/state.100101"
  # stub: gh issue view of the deleted #100102 fails, as GitHub's does for an issue it cannot find.
  echo '[ "$3" != 100102 ] || { echo "GraphQL: Could not resolve to an issue with the number of 100102." >&2; exit 1; }' > "$STUB/view-cmd"
  fbcase "lib/tests/al.test.sh: c13" > "$STUB/fix"
  fx_in "fullfix $s \"\$STUB/fix\""
  [ ! -e "$STUB/filed" ] && [ "$(grep -c '^100101 --body It fails again' "$STUB/comments" 2>/dev/null)" = 1 ] && [ "$(grep -c '^10010[0-9] --body' "$STUB/comments")" = 1 ] \
    && [ "$(jq -c '[.[] | [.area, .issue, .reused, .why]]' "$T/$CASE/run.out")" = '[["alpha",100101,true,null]]' ] \
    || fail "fullfix of an alpha case, whose newer issue 100102 is deleted and older 100101 open, did not comment on 100101 alone: $(cat "$STUB/comments" "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
}

# Bug this guards: fulljudge() sent each confirmed case of a run to fullfix() alone, so two cases of one area filed two
# issues; the cases above call fullfix() directly and cannot see it. fulljudge() runs with its runs alone stubbed (each
# failed, with no words) and a cause that confirms them: c1 and c2 of al.test.sh (alpha) share one issue, b.test's y
# (other) has its own.
t_fullbatchjudge() {
  setup '[]'
  local s
  s=$(fbmap); mkdir -p "$T/$CASE/wt"
  fx_in "fullquiet() { :; }; fullcause() { echo 'a landed commit plausibly caused it: abc'; }; fullalone() { : > \"\$1.test\"; echo failed; }
    fulljudge '$T/$CASE/wt' $s 'bash t' '{\"files\":[{\"file\":\"lib/tests/al.test.sh\",\"cases\":[{\"name\":\"c1\",\"line\":\"c1 failed\"},{\"name\":\"c2\",\"line\":\"c2 failed\"}]},{\"file\":\"b.test\",\"cases\":[{\"name\":\"y\",\"line\":\"y failed\"}]}]}'"
  [ "$(jq -sc 'map(.title)' "$STUB/filed" 2>&1)" = "[\"Full test suite fails: 2 cases in alpha at ${s:0:12}\",\"Full test suite fails: 1 cases in other at ${s:0:12}\"]" ] \
    || fail "fulljudge of a run with confirmed cases c1 and c2 of lib/tests/al.test.sh (alpha) and y of b.test (other) did not file one issue of alpha's 2 cases and one of other's: $(jq -sc 'map(.title)' "$STUB/filed" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$(jq -c 'sort_by(.case) | map([.case, .verdict, .area, .issue])' "$T/$CASE/run.out")" \
    = '[["b.test: y","fix","other",100102],["lib/tests/al.test.sh: c1","fix","alpha",100101],["lib/tests/al.test.sh: c2","fix","alpha",100101]]' ] \
    || fail "fulljudge did not give each confirmed case the issue of its area's batch: $(cat "$T/$CASE/run.out")"
}

# Bug this guards (#2524 review F2): a test file took the area that came first in the map as a whole among those that
# name it, not the area of the first line that names it. control comes first (with c.test.sh), but views names
# l.test.sh first: l.test.sh is of views.
t_fullbatchfirstrow() {
  setup '[]'
  local s
  mkdir -p "$R/lib/tests" && : > "$R/lib/tests/c.test.sh" && : > "$R/lib/tests/l.test.sh"
  printf '%s\n' '{"area": "control", "test": "c.test.sh"}' '{"area": "views", "test": "l.test.sh"}' '{"area": "control", "test": "l.test.sh"}' > "$R/areas.jsonl"
  git -C "$R" add areas.jsonl lib/tests && git -C "$R" commit -qm map || fail "main's test map could not be committed"
  tune '.test.map = "areas.jsonl"'
  s=$(git -C "$R" rev-parse HEAD)
  fx_in "fullarea $s lib/tests/l.test.sh; fullarea $s lib/tests/c.test.sh"
  [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'views control' ] \
    || fail "fullarea of l.test.sh (first named by views, after a control line) and c.test.sh did not give views and control: $(cat "$T/$CASE/run.out")"
}
