#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of past faults that a user or a real run met, kept after the test suite reset (issue 3022): the files
# that held their cases were removed whole. Each case calls the engine function of its fault directly; none starts the
# loop, a server or a machine. Each names the fix it guards. mrshared() and mrv() are helpers/mainredproof.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"

# Bug it catches: the brief let a session rename a case and leave the proof with no result for its old name.
t_redbriefnames() {
  setup '[]'
  echo '{"reds":[
    {"card":"c1","sha":"a","cases":[{"case":"a.test: one","by":"c7","files":["a.test"],"last":""}]},
    {"card":"c2","sha":"b","cases":[],"push":{"check":"lint","card":"c8"}}
  ]}' > "$ST/mainred.json"
  fx_in 'cardissueof c1 0 "" "" && cardissueof c2 0 "" ""'
  [ "$RC" = 0 ] && jq -se 'length == 2 and
    (.[0].body | contains("proves the fix by each case") and contains("keep the name of each case")
      and contains("do not remove a case or fold it") and contains("blocks this card")) and
    (.[1].body | contains("case") | not)' "$T/$CASE/run.out" >/dev/null \
    || fail "the brief must explain the proof by name only for the entry with cases: $(cat "$T/$CASE/run.out")"
}

redstopone() { # <selected cases>
  local log=$FXWT.testlog
  mkdir -p "$log/cases" "$log/results" && : > "$log/cases/one" || fail "running mark"
  CASE=one CASE_RUNFILE=a.test SEL=$1 CONVEYOR_TEST_END=0 CONVEYOR_TEST_STOP='' case_stopped "$log/cases/one" || fail "file clock stop"
  printf '%s\n' '== a.test' '-- timeout a.test' > "$log/files"
  echo '== a.test' > "$FXWT.test"
}

# A stop in the first slot used to excuse unstarted cases both at landing and on retry.
t_redstopwaiting() {
  ckpt ready_to_land
  redstopone 'one three four'
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in '
    out=$(testfails "$FXWT.test" 124) || exit 1
    echo "$out"
    ! redcomplete "$out" && rerunlist "$FXWT" change "$out" base tree &&
      cat "$FXWT.rerun" && ! grep -q "^fail.*one$" "$FXWT.rerun"'
  [ "$RC" = 0 ] || fail "unstarted cases lost after file timeout: $(tail "$T/$CASE/run.out")"
}

# A named timeout on main must not turn an unnamed step timeout into a main-red entry.
t_redstopmain() {
  ckpt ready_to_land
  redstopone one
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in '
    probe=$(testfails "$FXWT.test" 124) || exit 1
    mainprobe() { sha=$(git rev-parse HEAD); mf=$probe; }
    out=$(jq -c "del(.ownLimit) | .files=[]" <<<"$probe")
    t=$(verdicts c7 "$FXWT" "$out") || exit 1
    echo "$probe $t"
    jq -e ".verdicts == [{case:\"a.test\",verdict:\"card\"}]" <<<"$t"'
  [ "$RC" = 0 ] || fail "two timeouts blamed main: $(tail "$T/$CASE/run.out")"
}

# The file timer beats the case timer. Losing the stopped worker or a TAP timeout sent a GO to a fix.
t_mainredslowmarks() {
  ckpt ready_to_land
  # A nested case inherits the release runner's arrays, but its selection is its own.
  local -A PFR_CASES=([0]=unrelated) PFR_OF=([unrelated]=0)
  redstopone 'done one'
  jq -e '.selected == ["done", "one"]' "$FXWT.testlog/cases/timedout/one" >/dev/null ||
    fail "nested timeout lost its selection under release cases: ${PFR_CASES[${PFR_OF[unrelated]}]}"
  caserec a.test 'done' ok 1 > "$FXWT.testlog/results/done"
  printf '%s\n' '== b.test' '-- FAIL b.test' >> "$FXWT.testlog/files"
  printf '%s\n' '== a.test' '== b.test' 'not ok 1 - two' '  ---' '  duration_ms: 30' "  failureType: 'testTimeoutFailure'" '  ...' > "$FXWT.test"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in '
    c=c7 n=7 br="" wt=$FXWT rc=124 res=GO repaired=""
    mainprobe() { sha=$(git rev-parse HEAD); mf=null; }
    out=$(testfails "$wt.test" "$rc") && t=$(verdicts "$c" "$wt" "$out") || exit 1
    echo "$out $t"
    [ "$(testroute verdicts "$t")" = main ] && mainfailure && [ "$rc" = 0 ] || exit 1
    echo "$mainreason"
    failnotes "$out" "$t" "$wt.test"
    jq -e --argjson defs "[{}]" --argjson refs "[{}]" "$OWNERS $FAILURE notown(\"a.test\") and fverdict(\"a.test\") == \"slow\"" <<<"$t"'
  [ "$RC" = 0 ] && grep -Fxq 'Tests: landed with a.test: one (ran out of time), b.test: two (ran out of time)' "$T/$CASE/run.out" &&
    grep -Fxq -- '- a.test: one: slow' "$T/$CASE/run.out" &&
    jq -e '[.entries[].case] | sort == ["a.test: one","b.test: two"]' "$ST/flaky.json" >/dev/null ||
    fail "file and TAP timeouts lost at landing, in fix notes, history or flaky sightings: $(tail "$T/$CASE/run.out")"
}

# --- The flaky-test record (verdicts(), lib/mainred.sh; flakycard(), lib/flaky.sh): fix 091c66998d (#2968). A case
# that failed in a card and passed on main is one sighting on the record, unless the card changed a file the case reads.
mrflc() { printf 'c20260101T000000-repo-%s' "$1"; } # the id of the card of issue <n>
# Card <n>'s worktree on main's commit, with <file> staged as its change (<file> gets one line more).
mrflcard() { # <n> <file>
  local w; w=$T/$CASE/cards/$(mrflc "$1")
  git -C "$R" worktree add -q --detach "$w" && echo '# changed' >> "$w/$2" && git -C "$w" add "$2" || fail "card $1's worktree could not be made"
}
mrflentries() { jq -c '[.entries[]? | [.case, .source, .card, .issue]]' "$ST/flaky.json" 2>/dev/null || echo '[]'; }
mrflout() { printf '== a.test\nnot ok 1 - one\n  %s\n-- FAIL a.test\n' "$2" > "$T/$CASE/cards/$(mrflc "$1").test"; } # <n> <line>
MRFLL='{"files":[{"file":"a.test","cases":[{"name":"one","line":"not ok 1 - one"}]}]}' # the card's last run: a.test: one failed, its line as the output has it

# Bug it catches (#2968): a guard test that reads other files (a census) failed in a card because the card's change
# added a value to b.txt, a file it reads; main passed it, so the record counted a flake, filed an issue and kept the
# guard off card tests. Card 7's failure names b.txt, which its change edits: no entry. Card 8's change edits b.txt
# too, but its failure names ab.txt, another file: one entry, as before. Main has no .conveyor/test-links.json
# (review E2: a links file that is not there stopped the record, so card 8 added no entry either).
t_mainredflakynamed() {
  local c d; c=$(mrflc 7); d=$(mrflc 8)
  mrshared one
  git -C "$R" rm -q .conveyor/test-links.json && git -C "$R" commit -qm 'no test links' || fail "main's test links could not be removed"
  mrflcard 7 b.txt; mrflcard 8 b.txt
  mrflout 7 'b.txt: value 7 is not in the inventory'; mrflout 8 'ab.txt: value 7 is not in the inventory'
  mrv "$c" "$MRFLL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFLL, its failure naming b.txt: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFLL, its failure naming b.txt, which its change edits: an entry was added: $(cat "$ST/flaky.json")"
  mrv "$d" "$MRFLL"
  [ "$(mrflentries)" = "[[\"a.test: one\",\"$d\",\"$d\",8]]" ] \
    || fail "card $d given $MRFLL, its failure naming ab.txt and its change editing b.txt: not one entry from the card: $(cat "$ST/flaky.json" 2>&1) $(cat "$STUB/v.$d.err")"
}

# Bug it catches (#2968, review E4): a change to a file the project's test links give a.test counted as a flake of
# a.test, as a link with a * key or to one case was not read as the Test step reads it. The links give *.txt the case
# a.test#one; card 7's change edits b.txt, its failure names no file: no entry.
t_mainredflakylinked() {
  local c; c=$(mrflc 7)
  mrshared one; linkset '{"*.txt": ["a.test#one"]}'
  mrflcard 7 b.txt; mrflout 7 'expected 1, got 2'
  mrv "$c" "$MRFLL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFLL, b.txt linked to a.test: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFLL, its change editing b.txt, which the links {\"*.txt\": [\"a.test#one\"]} give a.test: an entry was added: $(cat "$ST/flaky.json")"
}

# Bug it catches (#2968, review E5): a change to a file the pack's test map (test.map, as main's commit has it) links
# to a.test counted as a flake of a.test. The map links b.txt to a.test, and no test link does; card 7's change edits
# b.txt, its failure names no file: no entry.
t_mainredflakymapped() {
  local c; c=$(mrflc 7)
  mrshared one; tune '.test.map = "map.json"'
  echo '{"b.txt": ["a.test"]}' > "$R/map.json" && git -C "$R" add map.json && git -C "$R" commit -qm map || fail "main's test map could not be committed"
  mrflcard 7 b.txt; mrflout 7 'expected 1, got 2'
  mrv "$c" "$MRFLL"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFLL, its change editing b.txt, which the test map links to a.test: an entry was added: $(cat "$ST/flaky.json") $(cat "$STUB/v.$c.err")"
}

# Bug it catches (#2968, review E3): node's spec reporter prints a failed case's line twice, its failure details under
# the second copy; only the text under the first was read, so a changed file named in the details added an entry.
# Card 7's change edits b.txt, and only the details name it: no entry.
t_mainredflakyspec() {
  local c; c=$(mrflc 7)
  mrshared one; mrflcard 7 b.txt
  printf '%s\n' '== a.test' '✖ one (1.2ms)' '✔ two (0.3ms)' '✖ failing tests:' '' 'test at a.test:2:1' '✖ one (1.2ms)' \
    '  b.txt: value 7 is not in the inventory' '-- FAIL a.test' > "$T/$CASE/cards/$c.test"
  mrv "$c" '{"files":[{"file":"a.test","cases":[{"name":"one","line":"✖ one (1.2ms)"}]}]}'
  [ "$(mrflentries)" = '[]' ] || fail "card $c, its spec output naming b.txt only under the second ✖ one: an entry was added: $(cat "$ST/flaky.json") $(cat "$STUB/v.$c.err")"
}

# Bug it catches (#3095): a card's Test step selected a helper module in a test folder, and jest ran it: "No tests
# found, exiting with code 1". Main's run "failed" the same way, so verdicts() made it a main red, wrote a mainred.json
# entry and opened a main-red fix card with nothing to fix. The output is jest's from the issue's record (its project
# name and path made generic). It must be the card's, a selection error, with no main-red entry and no run on main.
t_mainrednotestsfound() {
  local c f=infra/test/jobs-baseline.ts; c=$(mrflc 7)
  mrshared one
  mkdir -p "$R/infra/test" && echo 'export const baseline = 1;' > "$R/$f" && git -C "$R" add "$f" && git -C "$R" commit -qm helper || fail "main's helper could not be committed"
  mrflcard 7 "$f"
  printf '%s\n' "== $f" '' '> infra@0.1.0 test' "> jest test/jobs-baseline.ts" '' 'No tests found, exiting with code 1' \
    'Run with `--passWithNoTests` to exit with code 0' 'In ~/work/infra' '  38 files checked.' '  testMatch: **/*.test.ts - 32 matches' \
    '  testPathIgnorePatterns: /node_modules/ - 38 matches' '  testRegex:  - 0 matches' 'Pattern: test/jobs-baseline.ts - 0 matches' \
    "-- FAIL $f" > "$T/$CASE/cards/$c.test"
  mkdir -p "$T/$CASE/cards/$c.testlog" && printf '%s\n' "== $f" "-- FAIL $f" > "$T/$CASE/cards/$c.testlog/r" || fail "card $c's test log could not be written"
  eng 'TEST_WAIT=; TEST_RUN=; TEST_FREE=; w=$CONVEYOR_CARDS/'"$c"'; verdicts '"$c"' "$w" "$(testfails "$w.test" 1)"' > "$STUB/v.$c" 2> "$STUB/v.$c.err"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = "[{\"case\":\"$f\",\"verdict\":\"card\",\"why\":\"the runner found no tests in it: a selection error\"}]" ] \
    || fail "card $c, jest finding no tests in $f: not the card's selection error: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(jq -c '.reds // []' "$ST/mainred.json" 2>/dev/null || echo '[]')" = '[]' ] || fail "card $c, jest finding no tests in $f: a main-red entry was written: $(cat "$ST/mainred.json")"
  [ ! -s "$STUB/mainruns" ] || fail "card $c, jest finding no tests in $f: it ran on main: $(cat "$STUB/mainruns")"
}
# Bug it catches (#2968, review E3 again): a host runner printed the file's end line (`-- FAIL a.test 7s`) before node's
# spec details; the file's text ended at that line, so b.txt, named only in the details after it, added an entry.
t_mainredflakyspecafter() {
  local c; c=$(mrflc 7)
  mrshared one; mrflcard 7 b.txt
  printf '%s\n' '== a.test' '✖ one (1.2ms)' '-- FAIL a.test 7s' '✖ failing tests:' '' 'test at a.test:2:1' '✖ one (1.2ms)' \
    '  b.txt: value 7 is not in the inventory' > "$T/$CASE/cards/$c.test"
  mrv "$c" '{"files":[{"file":"a.test","cases":[{"name":"one","line":"✖ one (1.2ms)"}]}]}'
  [ "$(mrflentries)" = '[]' ] || fail "card $c, its spec details naming b.txt after its -- FAIL line: an entry was added: $(cat "$ST/flaky.json") $(cat "$STUB/v.$c.err")"
}

# Bug it catches (#2992 review): a bug card with no test file of its own, whose issue's Done-when names its proof
# w.test.sh, changes s.sh, which main's links tie to l.test.sh. The link made testsel() select a file, so bugnamed()
# (lib/bugproof.sh) never ran w.test.sh and the card failed as having no test. w.test.sh runs alone with the fix
# (passes) and without it (fails), and the check holds.
t_bugnamedlinked() {
  setup '[]'; linkset '{"s.sh": ["l.test.sh"]}'
  jq -cn '{number: 7, body: "body\n\n## Done when\nw.test.sh fails on main and passes with the fix."}' > "$T/$CASE/issue.json" || fail "the issue"
  printf '%s\n' 'while IFS=$'"'\\t'"' read -r k f; do [ "$k" = fail ] || continue; echo "$f" >> "$STUB/mainran"; bash "$f" || exit 1; done < "${CONVEYOR_TEST_RERUN:-/dev/null}"' \
    > "$STUB/mainrun-cmd" || fail "the run on main" # stub: each file of the run's list, as test.fileCommand runs it, noted
  fx_wt "echo new > s.sh" s.sh old w.test.sh '! grep -q old s.sh' l.test.sh true
  fx_in 'echo "{\"reds\":[{\"card\":\"c7\",\"push\":{}}]}" > "$MAINRED" || exit 9
    bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/mainran" 2>&1)" = $'w.test.sh\nw.test.sh' ] \
    || fail "the Done-when's w.test.sh was not the proof of a change a link ties to l.test.sh (exit $RC): $(cat "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (#2709, fix 135bbe4109): the first plugin update to the stop's guard had install-service's restart cut
# the old machine's stop short after its freeze, so its loop stayed stopped (T) and held its project's run lock, and
# the new machine's loop never ran. machinegone() (lib/machine.sh), which the next machine calls before it writes
# loop.json, must end each process that carries the gone machine's mark, a stopped one too. loop.json is the old
# engine's, the one that update stopped: it has no mark field, so machinegone finds the stand-in (stopped) by the old
# mark's form, CONVEYOR_MACHINE_ID=<the pid loop.json names>.<a number>; that pid is gone (its start time matches none).
t_machinegonestopped() {
  # A pid of this case alone, over any pid_max, so no live process has it: machinegone reads every process.
  local a s p=9$BASHPID$RANDOM m
  m=CONVEYOR_MACHINE_ID=$p.1
  setup '[]'; mkfifo "$T/$CASE/up" || fail "the stand-in's start barrier could not be made"
  # The stand-in is stopped only once it says it is up: a process forked and not yet run through env has no mark in
  # its environment.
  env "$m" sh -c 'echo up > "$1"; exec sleep 600' sh "$T/$CASE/up" & a=$! # sleep: the stand-in, held until machinegone or this case ends it
  # A global: the trap (this case's subshell's) runs after this function's locals are gone, on each fail below too.
  MGSTANDIN=$a; trap 'kill -KILL $MGSTANDIN 2>/dev/null' EXIT
  read -r -t 10 _ < "$T/$CASE/up" && kill -STOP "$a" || fail "the stand-in $a did not start or could not be stopped"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mkdir -p "$MACH" && jq -cn "{pid: '"$p"', started: \"never\"}" > "$MACH/loop.json" && machinegone'
  s=$(ps -o stat= -p "$a" 2>/dev/null); kill -KILL "$a" 2>/dev/null; wait "$a" 2>/dev/null # Z: ended, not yet waited for
  [[ -z $s || $s == Z* ]] || fail "machinegone left the gone machine's stopped process $a (stat $s): $(cat "$T/$CASE/run.out")"
  grep -qxF "conveyor: the machine's Conveyor before this one (pid $p) left processes of its own (1): they are ended" "$T/$CASE/run.out" \
    || fail "machinegone did not say what it ended: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2969, fix 04ae9a28be): the fix line's reason was the first 300 characters of the persisted-contract
# check's output, so a check that printed shell errors before its refusal left only "printf: Broken pipe" there, and
# the owner waived the check blind. The reason holds the check's BLOCKED line: the writer it names and the test it
# wants. contractgate() (lib/contract.sh) is called with the check (contractrun) stubbed to print noise, then refuse.
t_contractfixreason() {
  setup '[]'
  local noise="hook.sh: line 392: printf: Broken pipe"$'\n'"hook.sh: line 392: printf: write error: Broken pipe"
  local MSG='BLOCKED: persisted-contract writer src/repositories/widget-repository.ts needs one changed test that names both it and a changed reader.'
  FXWT=$T/$CASE/cards/c7; git -C "$R" worktree add -q --detach "$FXWT" || fail "the card's worktree"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'contractrun() { CONTRACT_OUT=$(printf "%s\n" '"$(printf %q "$noise")"' "$MSG" "conveyor: a line after the refusal"); return 2; }
    contractwaived() { return 1; }; readyrm() { :; }; locked() { :; }; began() { :; }; redbrief() { :; }; session() { echo "{}"; }
    checkedgate() { jq -r .reason <<<"$7" > "$STUB/fixreason"; return 1; }
    MSG='"$(printf %q "$MSG")"'; cfix=""; contractgate c7 7 "$FXWT" "{}" prompt br'
  [ "$(cat "$STUB/fixreason" 2>&1)" = "contract: $MSG" ] \
    || fail "the fix line's reason is not the check's refusal (check output: noise, then $MSG): $(cat "$STUB/fixreason" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bugs it catches (#2939, fix eb7d9d678d): beside a finding the judge got again the staged lines that the diff in its
# message adds already, and a finding's later file:line gave no lines, also when it cited one place three times first.
# excerpts() (lib/excerpts.sh) of one finding that cites n.txt:2 three times, then c.txt:4: both places, once each (the
# repeats do not take the EXCERPTCITES places). exshown() on three excerpts and the change's hunk n.txt 1-3: the staged
# one inside it goes; the staged one with a line outside it and the HEAD one stay.
t_exshowncites() {
  local w=$T/$CASE/w x
  mkdir -p "$w" && git -C "$w" init -q && seq 1 5 > "$w/c.txt" && git -C "$w" add c.txt && git -C "$w" commit -qm c \
    && printf '%s\n' n1 n2 n3 > "$w/n.txt" && git -C "$w" add n.txt || fail "the worktree with a staged n.txt could not be made"
  echo '[P1] n.txt:2 wrong. See n.txt:2, and n.txt:2 again; the caller at c.txt:4 reads it.' > "$w.review"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|DWHOLD|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; excerpts "$w")
  # sort, not unique: a repeat of n.txt:2 in the excerpts is the bug too.
  [ "$(jq -c '[.[].at] | sort' <<<"$x")" = '["c.txt:4","n.txt:2"]' ] \
    || fail "a finding citing n.txt:2 three times, then c.txt:4, did not give the lines of both places once each: $x"
  x=$(. "$SRC/lib/excerpts.sh" && exshown $'n.txt\t1\t3' <<<'[{"at":"n.txt:2","side":"new","from":2,"lines":["n2"]},
    {"at":"n.txt:3","side":"new","from":3,"lines":["n3","n4"]},{"at":"n.txt:2","side":"old","from":2,"lines":["n2"]}]')
  [ "$(jq -c 'map([.at, .side])' <<<"$x")" = '[["n.txt:3","new"],["n.txt:2","old"]]' ] \
    || fail "exshown with the hunk n.txt 1-3 did not drop only the staged lines the diff shows (n.txt:2): $x"
}

# Bug it catches (fix 1f99c86532, review follow-ups of #2973): the `heals fix` verdict reader (healsfixread(),
# lib/healsfix.sh) took an uncertain answer (`STALE ?`, a sentence of only `?`) as a verdict, so a second model's doubt
# dropped the entry; or cast out a malformed second line for an entry (`STALE? maybe`) before the check for two
# answers, so the other line stood alone; or read a question mark inside bold (`STALE: **? I cannot tell**`), behind
# another mark (`~~? I cannot tell~~`, `(? unsure)`) or a verdict with no colon (`STALE probably gone`) as STALE. h-i,
# whose sentence starts with a code span, must keep its verdict and its backticks.
t_healsfixverdicts() {
  local o=$T/$CASE/s
  # The session's answer text, as healsrun() (lib/healscheck.sh) leaves it for each CLI.
  mkdir -p "$T/$CASE" && printf '{"id":"h-%s"}\n' a b c d e f g h i > "$o.in" \
    && printf '%s\n' 'h-a STALE ? I cannot tell' 'h-b STALE: gone.' 'h-b STALE? maybe' 'h-c FIXED: the comment says so.' 'h-d NOTCOMMENT: ?' \
      'h-e STALE: **? I cannot tell**' 'h-f STALE probably gone' 'h-g STALE: ~~? I cannot tell~~' 'h-h STALE: (? unsure)' 'h-i FIXED: `x` is gone.' > "$o.ans" \
    || fail "the answer could not be written"
  ( export CODE=$SRC && . "$SRC/lib/healsfix.sh" && healsfixread "$o" "$T/$CASE/v" FIXED STALE NOTCOMMENT ) || fail "healsfixread failed"
  [ "$(jq -c 'select(.v != null) | [.id, .v, .why]' "$T/$CASE/v" | paste -sd' ' -)" = '["h-c","FIXED","the comment says so."] ["h-i","FIXED","`x` is gone."]' ] \
    || fail "the reader did not give h-c's and h-i's verdicts alone: $(cat "$T/$CASE/v")"
  # Bug it catches (self-heals batch): a refused line left no verdict and no error, so no one could see which line the
  # reader refused. Each refused entry now names its lines, in the why that healsfixresult() records for the run.
  local w=$T/$CASE/w
  [ "$(jq -r 'select(.v == null) | .id' "$T/$CASE/v" | paste -sd' ' -)" = 'h-a h-b h-d h-e h-f h-g h-h' ] \
    || fail "the reader did not refuse each malformed or repeated answer: $(cat "$T/$CASE/v")"
  mkdir -p "$w/j" && cp "$T/$CASE/v" "$w/j/second.0.v" && : > "$w/files" && : > "$w/judgeok" \
    && printf '{"id":"h-%s","file":"src/a.sh"}\n' f b > "$w/entries" \
    && printf '{"id":"h-%s","pass":false,"checked":false,"why":""}\n' f b > "$w/j/second.0.r" || fail "the run folder could not be written"
  ( export CODE=$SRC && . "$SRC/lib/healsfix.sh" && HFREC='{"id": "r1", "landing": []}' healsfixresult ) || fail "healsfixresult failed"
  [ "$(jq -r '"\(.id) \(.result): \(.why)"' "$w/result")" = 'h-f open: the second model gave no verdict: its line `h-f STALE probably gone` is not `<id> <WORD>: <sentence>`
h-b open: the second model gave no verdict: its lines `h-b STALE: gone.` and `h-b STALE? maybe` answer it more than once' ] \
    || fail "the run's result did not name each refused line: $(cat "$w/result")"
}

# Bug it catches (fix c2e5e4c001, the follow-up of issue 2956): the count of a card's picture runs (SHOTS_MAX a round,
# <worktree>.shots.d/count) was not reset for a fix round, so a card that used its runs in the build could not take the
# pictures its review asked for. began() (lib/card.sh) of a fix removes the count and keeps the rest of .shots.d.
t_shotsfixround() {
  ckpt after_build
  mkdir -p "$FXWT.shots.d" && echo 3 > "$FXWT.shots.d/count" && : > "$FXWT.shots.d/keep" || fail "the card's run count"
  fx_in 'cd "$R" && began c7 7 fix || exit 1'
  [ "$RC" = 0 ] && [ ! -e "$FXWT.shots.d/count" ] && [ -e "$FXWT.shots.d/keep" ] \
    || fail "began fix (exit $RC) kept the run count of the build or removed .shots.d: $(cat "$FXWT.shots.d/count" "$T/$CASE/run.out" 2>&1)"
}

# The gates around cardtest's project check.
checkfix_in() {
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue="{}" sprompt="Build it." br="" parsecheck="" tmain="" away="" go=end
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; locked() { :; }
    began() { :; }; hiddenbegin() { :; }; redbrief() { :; }; checkedgate() { :; }
    '"$1"
}

# A build or review fix used to spend a full check before Test. The landing repair must still see the mockup.
t_checkfixshots() {
  ckpt after_build
  echo '<p>mock</p>' > "$FXWT.mockup.html" || fail "the card's mockup"
  tune --arg c 'echo run >> "$STUB/runs"; [ -f repaired ] || { echo "lint: a.sh:1 bad"; exit 1; }' '.test.checkCommand = $c' || fail "set check"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  checkfix_in 'dwchecked() { :; }; lastreply() { :; }; docschecked() { :; }; warmon() { :; }
    session() { [[ $3 == fix && $2 == *"$MOCKUPSHOTS"* && $2 == *"$CHECKFIX"* ]] || return 1
      printf "%s\\n" "$2" > "$STUB/fixprompt"; touch "$wt/repaired"; echo "{}"; }
    for step in build fix; do
      checked "$c" "$n" "$wt" "$issue" "$sprompt" "$step" "{}" && [ ! -e "$STUB/runs" ] || exit 1
    done
    cardtest; [ "$go" = next ]'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/runs")" -eq 2 ] && grep -qF 'lint: a.sh:1 bad' "$STUB/fixprompt" \
    || fail "expected checks only at Test and after the mockup fix: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: when the project's checks failed at the start of the Test step (cardtest(), lib/cardland.sh), the
# fix session was sent (TESTSTEP, lib/buildprompt.sh) to <worktree>.test, which still held an earlier run's pass, and
# that run's per-file logs stayed. The checks' failure must be in that file, and the old logs gone, as the session starts.
t_checkfixtestfile() {
  ckpt after_build
  echo 'PASS: an earlier run' > "$FXWT.test" && mkdir -p "$FXWT.testlog" && echo ok > "$FXWT.testlog/a.log" || fail "the earlier run's output"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  checkfix_in 'treecheck() { [ ! -e "$STUB/seen" ] || return 0; echo "lint: a.sh:1 bad"; return 1; }
    session() { { cat "$wt.test"; [ ! -e "$wt.testlog" ] || echo "the old testlog"; } > "$STUB/seen"; echo "{}"; }
    cardtest; echo "go=$go"'
  [ "$RC" = 0 ] && grep -qx 'go=next' "$T/$CASE/run.out" && grep -qF 'lint: a.sh:1 bad' "$STUB/seen" \
    && ! grep -qe 'PASS: an earlier run' -e 'the old testlog' "$STUB/seen" \
    || fail "the check fix session (exit $RC) saw no checks' failure in <worktree>.test, or the earlier run's: $(cat "$STUB/seen" "$T/$CASE/run.out" 2>&1)"
}

# Prime the cache. The Test step must use its cached verdict and reason.
checktimeout() {
  ckpt after_build
  tune --arg c 'echo "$CONVEYOR_LOAD_FACTOR" >> "$STUB/runs"
    '"$1"'
    echo "FAIL x: timed out after 30 seconds"
    exit 1' '.test.checkCommand = $c' || fail "could not set the project check"
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue="{}" sprompt="Build it." br="" parsecheck="" tmain="" docpass="" mk=""
    export CONVEYOR_LOAD_FACTOR=5
    treecheck "$wt"
    settle() { :; }; mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }
    orderfix() { :; }; giveway() { :; }; began() { :; }; hiddenbegin() { :; }; redbrief() { :; }; checkedgate() { :; }
    session() { echo "$3" >> "$STUB/sessions"; echo "{}"; }
    mainredhold() { return 9; }; testedhere() { return 1; }; tests() { :; }; zerobounce() { :; }; tested() { :; }
    hiddentest() { :; }; mutstep() { :; }; cardland() { touch "$STUB/land"; }
    cardlanding'
  [ "$RC" = 0 ] || fail "the Test step stopped ($RC): $(cat "$T/$CASE/run.out")"
}

# A timeout followed by a pass spent a fix session and lost the flaky case on the Test line.
t_checkretry() {
  checktimeout 'if [ "$(wc -l < "$STUB/runs")" -eq 2 ]; then echo recovered; exit 0; fi'
  [ -f "$STUB/land" ] && [ ! -e "$STUB/sessions" ] || fail "expected recovery and landing: $(cat "$T/$CASE/run.out")"
  jq -es 'any(.step == "test" and .result == "pass" and (.reason | contains("The checks ran again: FAIL x: timed out after 30 seconds")))' "$ST/cards.jsonl" >/dev/null ||
    fail "missing retry reason: $(tail -1 "$ST/cards.jsonl")"
  grep -qx recovered "$FXWT.checks/"*.out && grep -qx 'FAIL x: timed out after 30 seconds' "$FXWT.checks/"*.out || fail "lost check output"
}

# A persistent timeout must reach the fix session after two tries, even across a cache hit.
t_checkretryfail() {
  checktimeout ''
  [ "$(wc -l < "$STUB/runs")" -eq 2 ] && [ "$(<"$STUB/sessions")" = fix ] || fail "expected two checks and one fix"
}

# One real failure among timeouts makes a retry unsafe.
t_checkmixed() {
  checktimeout 'echo "FAIL y: mismatch"'
  [ "$(wc -l < "$STUB/runs")" -eq 1 ] && [ "$(<"$STUB/sessions")" = fix ] || fail "mixed failures must go straight to fix"
}

# An inherited factor above the cap exposes commands that bypass loadfactor().
t_checkload() {
  checktimeout 'exit 124'
  [ "$(<"$STUB/runs")" = $'3\n3' ] || fail "exit 124 should give both attempts the capped factor: $(cat "$STUB/runs")"
}

# Bug it catches: a card editing one of these state readers or pick files got no records and state rules.
t_statereaderrules() {
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.areas = $pack[0].areas' &&
    ln -s "$SRC/../.conveyor/rules" "$R/.conveyor/rules" || fail "the state area rules"
  fx_in 'expected=$(cat "$MAIN/.conveyor/rules/records-state.md") && [ -n "$expected" ] || exit 1
    for name in control heals mainred run packread pickserver testaction testcardact \
      partwait cardlanes relfix turns planlaunch; do
      path=conveyor/lib/$name.sh
      rules=$(cardrules "{\"title\":\"Edit $path\"}") && [[ $rules == *"$expected"* ]] ||
        { echo "$path did not receive records-state.md"; exit 1; }
    done'
  [ "$RC" = 0 ] || fail "State reader card rules: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: Foreman process rules reached the shims but missed the waiter, Python modules and claim hooks.
t_foremanprocessrules() {
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.areas = $pack[0].areas' &&
    ln -s "$SRC/../.conveyor/rules" "$R/.conveyor/rules" || fail "the Foreman area rules"
  fx_in 'expected=$(cat "$MAIN/.conveyor/rules/foreman-process.md") && [ -n "$expected" ] || exit 1
  cd "$HERE/.." || exit 1
  for path in conveyor/foreman/{waiter,lib}.sh conveyor/pylib/foreman/{stop,start,main,common_claim,common_wake}.py \
    conveyor/pylib/foreman/watch_*.py hooks/{agy-hook,codex-hook,interactive}.sh; do
    rules=$(cardrules "{\"title\":\"$path\"}") && [[ $rules == *"$expected"* ]] ||
      { echo "$path did not receive foreman-process.md"; exit 1; }
  done'
  [ "$RC" = 0 ] || fail "Foreman card rules: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: only the filing shims got guard rules, leaving files.jq and Python gate edits without guards.md.
t_filingguardrules() {
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.areas = $pack[0].areas' &&
    ln -s "$SRC/../.conveyor/rules" "$R/.conveyor/rules" || fail "the filing area rules"
  fx_in 'for file in filing.py filing_plan.py filing_heredoc.py common_filing.py; do
    rules=$(cardrules "{\"title\":\"conveyor/pylib/foreman/$file\"}") || exit 1
    for rule in guards records-state; do
      expected=$(cat "$MAIN/.conveyor/rules/$rule.md") && [ -n "$expected" ] &&
        [[ $rules == *"$expected"* ]] || { echo "$file did not receive $rule"; exit 1; }
    done
  done
  expected=$(cat "$MAIN/.conveyor/rules/guards.md") && [ -n "$expected" ] &&
    rules=$(cardrules "{\"title\":\"conveyor/foreman/files.jq\"}") &&
    [[ $rules == *"$expected"* ]] || { echo "conveyor/foreman/files.jq did not receive guards"; exit 1; }'
  [ "$RC" = 0 ] || fail "filing card rules: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: cards editing Plan filing, runs, drafts or mockups missed the records and state rules.
t_planstaterules() {
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.areas = $pack[0].areas' &&
    ln -s "$SRC/../.conveyor/rules" "$R/.conveyor/rules" || fail "the Plan area rules"
  fx_in 'expected=$(cat "$MAIN/.conveyor/rules/records-state.md") && [ -n "$expected" ] || exit 1
    for path in conveyor/commands/plan-file.sh conveyor/lib/plan{run,draft,mock}.sh; do
      rules=$(cardrules "{\"title\":\"Edit $path\"}") && [[ $rules == *"$expected"* ]] ||
        { echo "$path did not receive records-state.md"; exit 1; }
    done'
  [ "$RC" = 0 ] || fail "Plan card rules: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: Plan cards missed refresh rules even when they got the control guidance shared with the shell.
t_plancontrolrules() {
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.areas = $pack[0].areas' &&
    ln -s "$SRC/../.conveyor/rules" "$R/.conveyor/rules" || fail "the Board area rules"
  fx_in 'for prefix in .claude/dashboard/parts parts; do
    for part in plan-page plan-review plan-mockup ct-shell ct-shell-rules board-cards; do
      path=$prefix/$part.js
      rules=$(cardrules "{\"title\":\"$path\"}") || exit 1
      case $part in
        plan-*) want=(board-plan board-state) ;;
        board-*) want=(board-state) ;;
        ct-*) want=(board-plan) ;;
      esac
      for rule in "${want[@]}"; do
        expected=$(cat "$MAIN/.conveyor/rules/$rule.md") && [ -n "$expected" ] && [[ $rules == *"$expected"* ]] ||
          { echo "$path did not receive $rule"; exit 1; }
      done
    done
  done'
  [ "$RC" = 0 ] || fail "Board card rules: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: cards editing the terminal page, its ct-term parts or its server modules got no terminal area rule.
t_boardterminalrules() {
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.areas = $pack[0].areas' &&
    ln -s "$SRC/../.conveyor/rules" "$R/.conveyor/rules" || fail "the terminal area rules"
  fx_in 'expected=$(cat "$MAIN/.conveyor/rules/board-terminal.md") && [ -n "$expected" ] || exit 1
    for path in .claude/dashboard/terminal.js .claude/dashboard/terminal-chrome.js .claude/dashboard/terminal-ui.js \
      .claude/dashboard/parts/ct-term.js .claude/dashboard/parts/ct-term-status.js \
      .claude/scripts/dashboard_server_term.py .claude/scripts/dashboard_server_term_ws.py; do
      rules=$(cardrules "{\"title\":\"Edit $path\"}") && [[ $rules == *"$expected"* ]] ||
        { echo "$path did not receive board-terminal.md"; exit 1; }
    done'
  [ "$RC" = 0 ] || fail "Board terminal card rules: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: cards editing usage limit readers got no limit-readings area rule.
t_limitreadingsrules() {
  setup '[]'
  tune --slurpfile pack "$SRC/../.conveyor/project.json" '.areas = $pack[0].areas' &&
    ln -s "$SRC/../.conveyor/rules" "$R/.conveyor/rules" || fail "the limit reader area rules"
  fx_in 'expected=$(cat "$MAIN/.conveyor/rules/limit-readings.md") && [ -n "$expected" ] || exit 1
    for path in .claude/scripts/dashboard_limit.py .claude/scripts/dashboard_limit_pricing.py \
      .claude/scripts/dashboard_limit_probes.py .claude/scripts/dashboard_limit_requests.py \
      .claude/scripts/dashboard_limit_usage.py; do
      rules=$(cardrules "{\"title\":\"Edit $path\"}") && [[ $rules == *"$expected"* ]] ||
        { echo "$path did not receive limit-readings.md"; exit 1; }
    done
    snap=$(cardrules "{\"title\":\"Edit conveyor/pylib/snapshot/panels_hist.py\"}") &&
      state=$(cat "$MAIN/.conveyor/rules/records-state.md") &&
      [[ $snap == *"$state"* && $snap != *"$expected"* ]] ||
      { echo "panels_hist.py did not keep records-state.md without limit-readings.md"; exit 1; }'
  [ "$RC" = 0 ] || fail "Limit reader card rules: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: cardrulestail() (lib/prompts.sh) matched a glob cut after its leading folders to a path that names no
# file there, so an issue that quotes a log's tests/test_b.py got the area rule of conveyor/tests/*, though main has no
# conveyor/tests/test_b.py. A path that names a file under the cut folders (panels/board.js) still gets its rule.
t_cardrulestailfile() {
  setup '[]'
  mkdir -p "$R/conveyor/tests" "$R/.claude/dashboard/panels" "$R/arules" && touch "$R/.claude/dashboard/panels/board.js" \
    && echo 'TESTS AREA RULE' > "$R/arules/tests.md" && echo 'BOARD AREA RULE' > "$R/arules/board.md" || fail "main's files"
  tune '.areas = {"conveyor/tests/*": "arules/tests.md", ".claude/dashboard/panels/*": "arules/board.md"}'
  fx_in 'cardrules "{\"title\": \"t\", \"body\": \"tests/test_b.py failed; see panels/board.js\"}" > "$T/$CASE/rules"'
  [ "$RC" = 0 ] && ! grep -qx 'TESTS AREA RULE' "$T/$CASE/rules" && grep -qx 'BOARD AREA RULE' "$T/$CASE/rules" \
    || fail "the card rules (exit $RC) of an issue naming tests/test_b.py (no such file under conveyor/tests) and panels/board.js: $(grep 'AREA RULE' "$T/$CASE/rules" 2>&1; cat "$T/$CASE/run.out")"
}

# Bugs it catches (stall.test.sh's t_warmfixtidy, and the fix that made tidy() remove .times and the report files
# again): tidy() (lib/push.sh) left a card's .claudelast or .ready files behind (two of its paths were joined into
# one), its .times, .reported, .report and numbered .report files, its docs answers and hints, or its .shots.d folder (mutclear()), so a later card of the same id read them.
t_tidyreports() {
  setup '[]'; mkdir -p "$T/$CASE/cards"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7; for e in docskept docsadvice claudelast claudelast.new ready ready.new ready.new.1 ready.lock times reported report report.1 report.12; do : > "$w.$e"; done
    mkdir -p "$w.shots.d/shots"; : > "$w.shots.d/count"; : > "$w.shots.d/start"; : > "$w.shots.d/shots/p.png"
    tidy "$w"; ls "$CONVEYOR_CARDS"'
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "tidy() of c7 left files (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (issue 2020): a build refused after its first answer writes the model's answer, then a <synthetic>
# assistant event (the note Claude Code writes for an API error no model answered). stall.test.sh's
# t_apifirstsynthetic has the note with no answer before it, so a reader of the last assistant event alone passed it,
# but found no answer in this stream: the build ran again fresh and its work was lost. resumeid() (lib/claudelast.sh)
# of this stream names the session and succeeds; of a stream with the note alone it fails with no output, as
# session1() (lib/session.sh) takes the resume branch on its exit status.
t_resumesynthafter() {
  setup '[]'; mkdir -p "$T/$CASE"
  local s='"session_id":"0aa1-b2"' n='"message":{"model":"<synthetic>","content":[{"type":"text","text":"API Error: 500"}]}'
  printf '%s\n' "{\"type\":\"system\",$s}" "{\"type\":\"assistant\",$s,\"message\":{\"model\":\"m1\"}}" "{\"type\":\"assistant\",$s,$n}" > "$T/$CASE/after.out"
  printf '%s\n' "{\"type\":\"system\",$s}" "{\"type\":\"assistant\",$s,$n}" > "$T/$CASE/alone.out"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'for f in after alone; do i=$(resumeid "$T/$CASE/$f.out" claude) && r=0 || r=$?; echo "$f=$i rc=$r"; done'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf 'after=0aa1-b2 rc=0\nalone= rc=1')" ] \
    || fail "resumeid of a stream with an answer then a <synthetic> note did not name 0aa1-b2 and succeed, or one with the note alone did not fail with no output: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (setnamed(), lib/setgone.sh): with a change that takes the per-rule `on` (test.rules.list.on) out of
# the schema and keeps the switch test.rules.on, precheck named the JSON example's line that sets the switch's "on"
# (README.md:8) as naming the removed field. Only the line of the rule's own "on" (README.md:9) names it.
t_setnamedparenton() {
  local s='{"properties": {"test": {"properties": {"rules": {"properties": {"on": {"type": "boolean"},
    "list": {"items": {"properties": {"name": {"type": "string"}, "on": {"type": "boolean"}}}}}}}}}}'
  setup '[]'
  # The case's main ignores conveyor/, so its schema is added by force.
  mkdir -p "$R/conveyor/schema" && jq . <<<"$s" > "$R/conveyor/schema/pack.schema.json" && git -C "$R" add -f conveyor/schema/pack.schema.json \
    || fail "the schema could not be added to main"
  fx_wt 'jq "del(.properties.test.properties.rules.properties.list.items.properties.on)" conveyor/schema/pack.schema.json > s.new && mv s.new conveyor/schema/pack.schema.json' \
    README.md "$(printf '%s\n' '# P' '' '### Test rules' '' 'One switch, `test.rules.on`, turns every rule on or off.' '' '```json' \
      '"test": {"rules": {"on": true, "list": [' '  {"name": "slow", "on": true}]}}' '```')"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'docdrift "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'README.md:9: names test.rules.list.on, which this change removed' ] \
    || fail "docdrift of a change that removes test.rules.list.on did not name README.md:9 alone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bare words, release history and test helpers used to start a builder. A later fix also lost earlier answers.
t_docsadvisory() {
  setup '[]'
  mkdir -p "$R/docs/releases" "$R/conveyor/tests"
  echo 'again() { :; }' > "$R/conveyor/tests/helper.sh"
  git -C "$R" add -f conveyor/tests/helper.sh
  fx_wt 'git rm -q helpers.sh sample.test.sh conveyor/tests/helper.sh' helpers.sh 'checks() { :; }' \
    sample.test.sh 'asks() { :; }' docs/releases/old.md 'checks()' \
    later.sh 'verdict() { :; }' README.md $'It checks names. rechecks() again() asks()\nchecks() verdict()\n`checks`\n`checks()`'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$FXWT; trailerview() { :; }; testedits() { echo "[]"; }; testeditsfmt() { :; }
    session() { echo "$2" >> "$w.calls"; }
    scan() { docschecked c7 7 "$w" || exit 1; }
    scan; [ ! -e "$w.calls" ] || exit 2
    reviewseen "$w" proof
    lastreply() { echo "$answer"; }
    for answer in "Docs kept: README.md:2 example" "Docs kept: README.md:3 history" "fixed"; do assumedkeep "$w" || exit 3; done
    # An answer for checks() must not hide a later removal of verdict() on the same line.
    git -C "$w" rm -q later.sh || exit 4
    scan; reviewseen "$w" proof
    CARDCTL=$(ctl | jq ".rules.docsfix = true"); scan
    [ ! -e "$w.calls" ] && grep -q "README.md:4:" "$w.docsadvice"'
  local hit=": names checks, which this change removed"
  [ "$RC" = 0 ] && [ "$(grep -E "advisory|: names " "$T/$CASE/run.out")" = "$(printf '## Possible docs changes (advisory)\nREADME.md:2%s\nREADME.md:3%s\nREADME.md:4%s\n## Possible docs changes (advisory)\nREADME.md:4%s\nREADME.md:2: names verdict, which this change removed' "$hit" "$hit" "$hit" "$hit")" ] \
    || fail "wrong docs hints, lost kept answers or legacy setting started a builder (exit $RC): $(cat "$T/$CASE/run.out")"
}
