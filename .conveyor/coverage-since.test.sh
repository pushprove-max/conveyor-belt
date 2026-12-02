#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# coverage.sh --since (issue 1847): a release traces again only the units a change can affect and keeps the other
# rows of the map it starts from. A unit kept that the change did affect leaves a stale row, and test-changed.sh then
# skips a case that runs the changed code; a unit traced again that it did not affect costs the release its time.
# One scratch checkout, traced whole once, then changed and mapped --since in steps; each case appends its name to
# $RAN as it runs, so a step reads which units it traced again.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P); ROOT=$(dirname "$HERE")
# The scratch test-changed.sh runs the engine's pylib.testsel (tsel): the scratch checkout holds no pylib/.
export CONVEYOR_TESTSEL_CODE=${HERE%/*}/conveyor
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
unset CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_LOG CONVEYOR_TEST_FILELIST CONVEYOR_TEST_RERUN CONVEYOR_TEST_CASES CONVEYOR_COVERAGE_SINCE CONVEYOR_COVERAGE_INPUTS
# A line row for each function more than one unit ran, so a few cases make them.
export COVERAGE_LINEUNITS=1
bad=0; n=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
no() { n=$((n + 1)); echo "not ok $n - $1"; bad=1; }

R=$T/r RAN=$T/ran M=$T/r/.conveyor/coverage.jsonl
mkdir -p "$R/.conveyor" "$R/conveyor/lib" "$R/conveyor/tests" "$R/.claude/hooks/__tests__/lib"
cp "$HERE/coverage.sh" "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$R/.conveyor/"
cp "$ROOT/conveyor/lib/portable.sh" "$ROOT/conveyor/lib/loadfactor.sh" "$ROOT/conveyor/lib/code.awk" "$R/conveyor/lib/"
cp "$ROOT/.claude/hooks/__tests__/lib/case-filter.sh" "$R/.claude/hooks/__tests__/lib/"
for c in test-lint no-browser-tests no-records-split; do : > "$R/.conveyor/$c.sh"; done
printf '%s\n' '{"outside": "conveyor/lib/portable.sh"}' '{"outside": "conveyor/lib/loadfactor.sh"}' '{"outside": "conveyor/lib/code.awk"}' '{"area": "a", "file": "conveyor/lib/f.sh"}' '{"area": "a", "test": "a.test.sh"}' > "$R/.conveyor/engine-areas.json"
printf 'fa() {\n  :\n}\nfb() {\n  :\n}\nfc() {\n  :\n}\n' > "$R/conveyor/lib/f.sh"
printf '%s\n' 'cd "$(dirname "$0")/.." || exit 1' '. conveyor/lib/f.sh' 'for f in conveyor/tests/*.test.sh; do . "$f"; done' \
  'for c in ${CONVEYOR_SHELL_TEST_CASE//,/ }; do "t_$c" || exit 1; done' > "$R/conveyor/conveyor.test.sh"
# case <file> <name> <commands>: an engine case that notes its name in $RAN, then runs <commands>.
case_() { printf 't_%s() {\n  echo %s >> %q; %s\n}\n' "$2" "$2" "$RAN" "$3" >> "$R/conveyor/tests/$1.test.sh"; }
case_ a one fa; case_ a two fb; case_ a idle :
case_ b dat 'cat conveyor/tests/data.txt > /dev/null; fc'
case_ d gone fa
case_ e norec fa
echo data > "$R/conveyor/tests/data.txt"
# A hook test file that selects its checks by their text (as bash-guardrails.test.sh): its one check is a unit. Its
# whole run, untraced, lists the checks with no case set, and notes nothing.
printf 'gk() {\n  :\n}\n"$@"\n' > "$R/.claude/hooks/g.sh"
printf '%s\n' '. "$(dirname "${BASH_SOURCE[0]}")/lib/case-filter.sh"' 'cf_refuse_empty' '[ -z "${CONVEYOR_SHELL_TEST_CASE+x}" ] || cf_install ""' \
  'check() { echo "ok   $1"; }' "check \"the gk check\" \"\$([ -z \"\${CONVEYOR_SHELL_TEST_CASE:-}\" ] || echo k >> $(printf %q "$RAN"); bash \"\$(dirname \"\$0\")/../g.sh\" gk)\"" \
  > "$R/.claude/hooks/__tests__/k.test.sh"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init || no "the scratch checkout could not be made"
C00=$(git -C "$R" rev-parse HEAD)

# cov [<option>...]: coverage.sh run in the scratch checkout, its output in $T/out; prints the cases that ran, sorted.
cov() { : > "$RAN"; (cd "$R" && bash .conveyor/coverage.sh "$@") > "$T/out" 2>&1; echo $? > "$T/rc"; LC_ALL=C sort "$RAN" | paste -sd ' ' -; }
# commit <message>: the scratch checkout's changes committed; prints the commit.
commit() { git -C "$R" add -A && git -C "$R" commit -qm "$1" && git -C "$R" rev-parse HEAD; }
# unitno <case>: the map's number of the unit <case>.
unitno() { jq -r --arg c "$1" 'select(has("unit") and .case == $c) | .unit' "$M"; }
# runs <file> <function>: the cases of the units its row lists, sorted.
runs() {
  jq -rn --arg f "$1" --arg n "$2" '[inputs] as $m | ($m | map(select(has("unit")) | {key: (.unit | tostring), value: (.case // "")}) | from_entries) as $u
    | $m[] | select(.file == $f and .fn == $n and has("sum")) | .units[] | $u[tostring]' "$M" | LC_ALL=C sort | paste -sd ' ' -
}
# lineof <file> <function> <unit>: the lines of that function's line rows that list <unit>.
lineof() { jq -r --arg f "$1" --arg n "$2" --argjson u "$3" 'select(.file == $f and .fn == $n and has("line") and (.units | index($u))) | .line' "$M" | sort -n | paste -sd ' ' -; }

ran=$(cov)
[ "$(cat "$T/rc")" = 0 ] && [ "$ran" = "dat gone idle k norec one two" ] || no "the whole trace did not run each unit once (exit $(cat "$T/rc")): '$ran': $(cat "$T/out")"
C0=$(commit map0)
H=$(printf 'a%.0s' {1..40})
# The inputs record: a.test.sh read f.sh and the runner; b.test.sh's older line names no data.txt, its last does; the
# hook's file, a `reads` line, read g.sh and lists the folder lib/. e.test.sh has no line.
printf '%s\t%s\t%s\n' "$H" "$C00" 'conveyor/tests/a.test.sh	conveyor/conveyor.test.sh	conveyor/lib/f.sh' \
  "$H" "$C00" 'conveyor/tests/b.test.sh	conveyor/lib/f.sh' \
  "$H" "$C00" 'conveyor/tests/b.test.sh	conveyor/lib/f.sh	conveyor/tests/data.txt' \
  "$H" "$C00" 'conveyor/tests/d.test.sh	conveyor/lib/f.sh' \
  "-$H" "$C00" '.claude/hooks/__tests__/k.test.sh	.claude/hooks/g.sh	.claude/hooks/__tests__/lib/' > "$T/rec"
o1=$(unitno one) o6=$(jq -s '[.[] | .unit // empty] | max' "$M") oi=$(unitno idle)
# nums: each unit's and test file's number in the map, `u <case>=<n>` and `t <path>=<n>`, sorted.
nums() { jq -r 'if has("unit") then "u \(.case // "")=\(.unit)" elif has("path") then "t \(.path)=\(.testfile)" else empty end' "$M" | LC_ALL=C sort; }
n0=$(nums)
# Issue 2073: on a box over ssh or a devbox the map's command is given no option, only the environment hostmap() sets
# there: CONVEYOR_COVERAGE_SINCE, and CONVEYOR_COVERAGE_INPUTS at the box's copy of the test results cache
# (<run folder>/in/testpasses.tsv). Bug it catches: a map run there kept no unit's rows, so each release traced every
# unit. With no change since C0, it keeps each unit but norec, which has no record line; the map is then put back as C0 holds it.
mkdir -p "$T/box/in" && cp "$T/rec" "$T/box/in/testpasses.tsv"
ran=$(CONVEYOR_COVERAGE_SINCE=$C0 CONVEYOR_COVERAGE_INPUTS=$T/box/in/testpasses.tsv cov)
kept=$(sed -n 's/^coverage\.sh: the rows of \([0-9]*\) of \([0-9]*\) units are kept from the map at .*/\1 \2/p' "$T/out")
[ "$(cat "$T/rc")" = 0 ] && [ "${kept%% *}" -gt 0 ] 2>/dev/null && [ "$ran" = "norec" ] \
  && ok "the box's form (environment only, the record at in/testpasses.tsv) keeps the rows of ${kept/ / of } units" \
  || no "with CONVEYOR_COVERAGE_INPUTS=$T/box/in/testpasses.tsv, kept '$kept', traced '$ran' (exit $(cat "$T/rc")), not 'norec': $(cat "$T/out")"
git -C "$R" checkout -q "$C0" -- .conveyor/coverage.jsonl || no "the map at C0 could not be put back"

# Step 1: fb's body changes, data.txt changes (b.test.sh's last record line names it), d.test.sh is deleted, and
# c.test.sh adds t_new.
# Bug it catches: a unit is kept when a function it ran changed (two), when it read a changed data file (dat: by the
# last line of its file's record, not the older one), when it is new (new) or has no record (norec); a gone unit's row
# stays; a kept unit, or one traced again, or a test file, takes another number; a new one a number a gone one had; a
# unit that ran no traced function (idle) has no row, so each --since traces it again as new.
printf 'fa() {\n  :\n}\nfb() {\n  true\n}\nfc() {\n  :\n}\n' > "$R/conveyor/lib/f.sh"; echo other > "$R/conveyor/tests/data.txt"
rm "$R/conveyor/tests/d.test.sh"; case_ c new fa
commit step1 > /dev/null
ran=$(cov --since "$C0" --inputs "$T/rec")
[ "$(cat "$T/rc")" = 0 ] && [ "$ran" = "dat new norec two" ] \
  && ok "--since traces again the units of a changed function, a changed input, a new test and one with no record, and keeps the others" \
  || no "--since $C0 traced '$ran' (exit $(cat "$T/rc")), not 'dat new norec two': $(cat "$T/out")"
[ "$(runs conveyor/lib/f.sh fa)" = "new norec one" ] && [ "$(runs conveyor/lib/f.sh fb)" = two ] && [ "$(runs conveyor/lib/f.sh fc)" = dat ] \
  && [ "$(runs .claude/hooks/g.sh gk)" = "the gk check" ] \
  && ok "the map lists the kept units' rows and the new trace's, and no row of the deleted test" \
  || no "fa: '$(runs conveyor/lib/f.sh fa)', fb: '$(runs conveyor/lib/f.sh fb)', fc: '$(runs conveyor/lib/f.sh fc)', gk: '$(runs .claude/hooks/g.sh gk)': $(cat "$M")"
lost=$(LC_ALL=C comm -23 <(grep -v '^u gone=' <<<"$n0") <(nums))
[ -n "$o1" ] && [ -z "$lost" ] && [ "$(wc -l <<<"$n0")" -ge 8 ] && [ "$(unitno new)" = $((o6 + 1)) ] && [ -z "$(unitno gone)" ] \
  && LC_ALL=C sort -c "$M" && ok "kept and traced-again units and test files keep their numbers, a new one takes the next, and the map stays sorted" \
  || no "numbers not kept: '$lost'; new: $(unitno new) (want $((o6 + 1))), gone: '$(unitno gone)'; before: $n0"
[ -n "$oi" ] && [ "$(unitno idle)" = "$oi" ] && ok "a unit that ran no traced function has its row and is kept" \
  || no "idle: '$(unitno idle)' (was '$oi'); traced '$ran'"
C1=$(commit map1)
ln1=$(lineof conveyor/lib/f.sh fa "$o1")

# Step 2: a function fz above fa moves every line of the file by 3, its other lines the same; t_new2 (a new file) runs
# fc, which only dat ran, so it had no line rows.
# Bug it catches: a kept unit's line rows keep the old lines, so a change to fa's line runs no case of it; a kept unit
# of a function that had no line rows is in none of its rows now.
printf 'fz() {\n  :\n}\nfa() {\n  :\n}\nfb() {\n  true\n}\nfc() {\n  :\n}\n' > "$R/conveyor/lib/f.sh"; case_ f new2 fc
commit step2 > /dev/null
ran=$(cov --since "$C1" --inputs "$T/rec")
want=$(for l in $ln1; do echo $((l + 3)); done | paste -sd ' ' -)
[ "$ran" = "new new2 norec" ] && [ -n "$ln1" ] && [ "$(lineof conveyor/lib/f.sh fa "$o1")" = "$want" ] \
  && ok "a kept unit's line rows move with its function" \
  || no "traced '$ran', not 'new new2 norec'; one's lines of fa: '$(lineof conveyor/lib/f.sh fa "$o1")', want '$want' (were '$ln1'): $(cat "$T/out")"
nl=$(jq -s 'map(select(.fn == "fc" and has("line"))) | length' "$M") dl=$(lineof conveyor/lib/f.sh fc "$(unitno dat)")
[ "$nl" -gt 0 ] && [ "$(wc -w <<<"$dl")" = "$nl" ] && ok "a kept unit is in each line row of a function that had none" \
  || no "fc has $nl line rows, dat is in '$dl': $(cat "$M")"
C2=$(commit map2)

# Step 3: f.sh's top-level code changes (its functions the same), and a file is added to the hook's listed folder.
# Bug it catches: a top-level change of a traced file, or a file added to a folder a test lists, keeps the units that
# read it.
printf 'X=1\n' >> "$R/conveyor/lib/f.sh"; : > "$R/.claude/hooks/__tests__/lib/x.txt"
commit step3 > /dev/null
ran=$(cov --since "$C2" --inputs "$T/rec")
[ "$ran" = "dat idle k new new2 norec one two" ] && ok "--since traces again the units that read a traced file's top-level code or list a folder that changed" \
  || no "traced '$ran', not every unit: $(cat "$T/out")"
C3=$(commit map3)

# Issue 2072: maps committed before the fix hold `"line":0` rows (one-line functions). Bug it catches: the reader
# refused the whole map for them, so each release traced every unit. It drops those rows and keeps the rest. Such a
# map was traced with the earlier coverage.sh text SAMEFORM names; bug it catches too: this fix's own change to
# coverage.sh made --since refuse that map as one of another form.
old=$(sed -n 's/^SAMEFORM="\([0-9a-f]*\).*/\1/p' "$HERE/coverage.sh")
git -C "$ROOT" cat-file blob "$old" > "$R/.conveyor/coverage.sh" && Cold=$(commit oldform) || no "no blob $old of coverage.sh"
cp "$HERE/coverage.sh" "$R/.conveyor/"
fa0=$(jq -c 'select(.fn == "fa" and has("sum")) | .units' "$M")
{ jq -c --arg s "$Cold" 'if has("sha") then .sha = $s else . end' "$M"; jq -c 'select(.fn == "fa" and has("sum")) | {file, fn, line: 0, units}' "$M"; } \
  | LC_ALL=C sort > "$M.t" && mv "$M.t" "$M" && C3z=$(commit map3z)
ran=$(cov --since "$C3z" --inputs "$T/rec")
[ "$ran" = "new new2 norec" ] && ! grep -qF 'cannot be read' "$T/out" && [ -z "$(jq -c 'select(.line == 0)' "$M")" ] \
  && [ "$(jq -c 'select(.fn == "fa" and has("sum")) | .units' "$M")" = "$fa0" ] \
  && ok "a map with line-0 rows is read: those rows go, and the other units are kept" \
  || no "traced '$ran', not 'new new2 norec'; fa: $(jq -c 'select(.fn == "fa" and has("sum")) | .units' "$M"), was $fa0: $(cat "$T/out")"

# The map or record of a shape the reader does not know, or none: each is named, and every unit is traced.
# Bug it catches: a map of another format read as this one keeps rows that mean something else.
every="dat idle k new new2 norec one two"
jq -c 'if has("traced") then . + {format: 2} else . end' "$M" > "$M.t" && mv "$M.t" "$M" && C4=$(commit map4)
ln=$(grep -n '"traced"' "$M" | cut -d: -f1)
ran=$(cov --since "$C4" --inputs "$T/rec")
[ "$ran" = "$every" ] && grep -qF "line $ln of the map is not one of its rows" "$T/out" && grep -qF 'cannot be read, so every unit is traced' "$T/out" \
  && ok "a map row of another shape is named by its line, and every unit is traced" || no "traced '$ran': $(cat "$T/out")"
printf 'x\t%s\tconveyor/tests/a.test.sh\n' "$C00" >> "$T/rec"
ran=$(cov --since "$C3" --inputs "$T/rec")
[ "$ran" = "$every" ] && grep -qF "line 6 of $T/rec is not a line of the inputs record" "$T/out" \
  && ok "an inputs record line of another shape is named by its line, and every unit is traced" || no "traced '$ran': $(cat "$T/out")"
ran=$(cov --since "$C3" --inputs "$T/none")
[ "$ran" = "$every" ] && grep -qF "$T/none cannot be read, so each unit is traced again" "$T/out" \
  && ok "an inputs record that is not there is named, and every unit is traced" || no "traced '$ran': $(cat "$T/out")"
: > "$T/empty"; ran=$(cov --since "$C3" --inputs "$T/empty")
[ "$ran" = "$every" ] && ok "an empty inputs record names no unit's inputs, so every unit is traced" || no "traced '$ran': $(cat "$T/out")"
echo '# a change' >> "$R/.conveyor/coverage.sh"; C5=$(commit step5)
ran=$(cov --since "$C5" --inputs "$T/rec")
[ "$ran" = "$every" ] && grep -qF 'coverage.sh or funcs.awk changed since' "$T/out" \
  && ok "a map traced before coverage.sh changed is not kept" || no "traced '$ran': $(cat "$T/out")"
ran=$(cov --since "$C00")
[ "$ran" = "$every" ] && grep -qF "$C00 holds no .conveyor/coverage.jsonl" "$T/out" && ok "--since a commit with no map traces every unit" \
  || no "traced '$ran': $(cat "$T/out")"
out=$(cd "$R" && bash .conveyor/coverage.sh --since 2>&1); rc=$?
[ $rc = 2 ] && grep -qF -- '--since needs a value' <<<"$out" && ok "--since with no commit is refused" || no "coverage.sh --since: exit $rc: $out"
exit $bad
