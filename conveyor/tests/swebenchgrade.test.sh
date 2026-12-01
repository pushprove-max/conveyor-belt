#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: how `bench swe show`, `history` and `results --json` read what a graded SWE-bench result keeps beyond
# resolved (bench/swe.sh): its class, tests, the reference fix's size and the patch's measures (null, not kept, in a
# result older than them), with clean, the conveyor steps, the time limit and the per-arm figures of a key's results. The
# grade itself (bench/swe_harness.py's class, measures and dataset lock) is tested in ../bench/swe_harness.test.py; the
# cases here use swebench.test.sh's swe().
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/swebench.sh"

# What a new result shows in the three readers: the grade's class, tests, ref and measures in the result, in each task's
# cell of `show`, in each task of `results --json` and as the count of each class in `history`'s columns. The grade is the
# stand-in's, printing $SWE_FX/gradeout; the reader cases are of swe_trial's merge of the grade into the result.
t_swegradeshow() {
  swe; local out id g='{"resolved":false,"class":"broke","tests":{"failToPass":{"passed":2,"failed":0,"failedTests":[]},"passToPass":{"passed":1,"failed":1,"failedTests":["t4"]}},"ref":{"code":{"files":1,"added":1,"removed":1},"test":{"files":0,"added":0,"removed":0}},"measures":{"files":1,"codeAdded":2,"codeRemoved":2,"testAdded":0,"size":2.0,"strays":false}}'
  echo "$g" > "$SWE_FX/gradeout"
  out=$(loop bench swe 1 --arm stub-a 2>&1) || fail "the run failed: $out"
  id=$(loop bench swe history | jq -r '.runs[0].id')
  [ "$(jq -c 'del(.resolved) | [.class, .tests, .ref, .measures] == (input | [.class, .tests, .ref, .measures])' "$B"/results/stub-a-*/*.json <(echo "$g"))" = true ] \
    || fail "the result does not keep the grade's class, tests, ref and measures: $(cat "$B"/results/stub-a-*/*.json)"
  [ "$(loop bench swe show "$id" | jq -c '.tasks[0].cells[0] | [.class, .tests.passToPass.failedTests, .ref.code.added, .measures.size == 2]')" = '["broke",["t4"],1,true]' ] \
    || fail "show does not give the result's grade fields: $(loop bench swe show "$id" | jq -c '.tasks[0].cells[0]')"
  # The grade above has measures from before lintClean and provesFix: they show as null, not kept (never false).
  [ "$(loop bench swe show "$id" | jq -c '.tasks[0].cells[0].measures | [.lintClean, .provesFix]')" = '[null,null]' ] \
    || fail "show does not give lintClean and provesFix of a result kept before them as null: $(loop bench swe show "$id" | jq -c '.tasks[0].cells[0].measures')"
  [ "$(loop bench swe results --json | jq -c '.[0] | [.classes, (.tasks | map([.class, .measures.strays]))]')" = '[{"broke":1},[["broke",false]]]' ] \
    || fail "results --json does not give the class counts and each task's grade fields: $(loop bench swe results --json)"
  [ "$(loop bench swe history | jq -c '.runs[0].cols[0].classes')" = '{"broke":1}' ] || fail "history does not give the class counts of the run's arm: $(loop bench swe history | jq -c '.runs[0].cols')"
  # Bug (#1436): the guide said history shows the per-result fields, but its runs hold figures and no task records, which show and results --json do.
  [ "$(loop bench swe history | jq -c '[.. | objects | select(has("tasks"))] | length')" = 0 ] || fail "history gives task records: $(loop bench swe history | jq -c '.runs[0]' | cut -c1-300)"
  tr '\n' ' ' < "$SRC/../docs/benchmarks.md" | tr -s ' ' | grep -qF '`bench swe show` and `results --json` show them for each result; `history` gives only the figures' \
    || fail "docs/benchmarks.md does not say that only show and results --json give the per-result fields, which the run above shows"
}

# Bug: a result kept before these fields were kept would show them as zero or as a class of its own. Every reader shows
# them as null: not kept.
t_swegradeold() {
  swe; local out f id=r20261117T090000-1
  mkdir -p "$B/results/stub-a" && jq -nc '{task: "proj__a-1", arm: "stub-a", key: "stub-a", label: "stub-a", resolved: true, fired: true, sessions: 1, tokens: 3, minutes: 1, steps: []}' > "$B/results/stub-a/proj__a-1.json" \
    && jq -nc --arg id "$id" '{id: $id, arms: ["stub-a"], cols: [{arm: "stub-a", key: "stub-a"}], n: 1, started: "2026-11-17T09:00:00Z", state: "done", tasks: [{id: "proj__a-1", arm: "stub-a", result: "resolved"}]}' > "$B/runs.jsonl" \
    || fail "the old result could not be written"
  # Each reader is called once: the grade's fields, then the later ones (timedOut, the conveyor steps, each per-arm figure), never zero or false.
  out=$(loop bench swe show "$id") && [ "$(jq -c '.tasks[0].cells[0] | [.resolved, .class, .tests, .ref, .measures, .timedOut, .findingsFixed, .fixRounds]' <<<"$out")" = '[true,null,null,null,null,null,null,null]' ] \
    || fail "show does not give the fields of a result kept before them as not kept: $out"
  f='[.classes, .failToPassPassed, .passToPassBroken, .clean, ([.medians[]] | all(. == null)), ([.rates[]] | all(. == null)), .sameTwice]'
  out=$(loop bench swe results --json) && [ "$(jq -c '.[0] | [.classes, (.tasks[0] | [.class, .tests, .ref, .measures, .timedOut, .findingsFixed, .fixRounds]), (.figures | '"$f"')]' <<<"$out")" \
    = '[null,[null,null,null,null,null,null,null],[null,null,null,null,true,true,null]]' ] || fail "results --json does not give a result kept before as not kept: $out"
  out=$(loop bench swe history) && [ "$(jq -c '[.runs[0].cols[0].classes, (.keys[] | select(.key == "stub-a") | .figures | '"$f"')]' <<<"$out")" = '[null,[null,null,null,null,true,true,null]]' ] \
    || fail "history does not give the classes and figures of a result kept before as not kept: $(jq -c '[.runs[0].cols, .keys]' <<<"$out")"
}

# Bug: a key's results were not added up: a reader had to count the classes, tests, measures and tokens itself, and a
# result with a measure not kept would have counted as zero. The per-arm figures of 5 results (4 resolved, one broke):
# class counts, the totals of fail-to-pass passed and pass-to-pass broken, the clean count, the medians and the rates of
# the measures over the resolved ones, and the tokens over the resolved count. Each rate is different, so one read from
# another's measure fails.
swefigres() { # <task> <resolved> <class> <tokens> <fail-to-pass passed> <pass-to-pass failed> <measures>
  mkdir -p "$B/results/figs" && jq -nc --arg t "$1" --argjson r "$2" --arg c "$3" --argjson k "$4" --argjson f "$5" --argjson p "$6" \
    '{task: $t, arm: "stub-a", key: "figs", resolved: $r, fired: true, sessions: 1, tokens: $k, minutes: 1, class: $c,
      tests: {failToPass: {passed: $f, failed: 0, failedTests: []}, passToPass: {passed: 3, failed: $p, failedTests: []}}, measures: '"$7"'}' > "$B/results/figs/$1.json"
}
t_swefigures() {
  swe; local out
  swefigres t1 true resolved 10 2 0 '{files: 2, codeAdded: 3, codeRemoved: 1, testAdded: 4, size: 1.5, strays: false, lintClean: true, provesFix: false, clean: true}'
  swefigres t2 true resolved 20 1 0 '{files: 1, codeAdded: 5, codeRemoved: 1, testAdded: 0, size: 3, strays: true, lintClean: true, provesFix: false, clean: false}'
  swefigres t3 true resolved 30 2 0 '{files: 3, codeAdded: 1, codeRemoved: 2, testAdded: 2, size: 1, strays: false, lintClean: true, provesFix: true, clean: true}'
  swefigres t4 false broke 40 2 1 '{files: 1, codeAdded: 1, codeRemoved: 1, testAdded: 0, size: 1, strays: false, lintClean: true, provesFix: false, clean: false}'
  swefigres t5 true resolved 50 2 0 '{files: 4, codeAdded: 7, codeRemoved: 4, testAdded: 6, size: 2, strays: true, lintClean: true, provesFix: false, clean: false}'
  out=$(loop bench swe results --json) || fail "results --json failed: $out"
  [ "$(jq -c '.[0].figures' <<<"$out")" = '{"classes":{"broke":1,"resolved":4},"failToPassPassed":9,"passToPassBroken":1,"clean":2,"medians":{"files":2.5,"codeAdded":4,"codeRemoved":1.5,"testAdded":3,"size":1.75},"rates":{"lintClean":1,"size":0.75,"strays":0.5,"provesFix":0.25},"tokensPerResolved":38,"sameTwice":null}' ] \
    || fail "results --json does not add up the key's results: $(jq -c '.[0].figures' <<<"$out")"
  out=$(loop bench swe history) || fail "history failed: $out"
  [ "$(jq -c '.keys[] | select(.key == "figs") | .figures.clean' <<<"$out")" = 2 ] || fail "history does not give the key's figures: $(jq -c .keys <<<"$out")"
}

# Bugs: an arm that ran a task twice on the same inputs and got a different result each time showed no sign of it, and
# no command ran a task twice on the same inputs (a kept result was always reused). Run 1 resolves the first task; run
# 2, with --again, runs it again and it is not resolved this time, and runs the second task once: same twice is 0 of 1
# task, below 1. Run 3 reuses both results: a reused task line is no run of it, else the second task, resolved on two
# lines, would make the figure 0.5.
t_sweseame() {
  swe; local out first
  first=$(sweorder | head -n 1)
  out=$(loop bench swe 1 --arm stub-a 2>&1) || fail "the first run failed: $out"
  echo "$first" > "$SWE_FX/wrong"
  out=$(loop bench swe 2 --arm stub-a --again 2>&1) || fail "the run with --again failed: $out"
  grep -q "1/2 $first: unresolved$" <<<"$out" || fail "bench swe 2 --again did not run $first again: $out"
  out=$(loop bench swe 2 --arm stub-a 2>&1) || fail "the third run failed: $out"
  [ "$(grep -c "(reused)$" <<<"$out")" = 2 ] || fail "bench swe 2 with no --again did not reuse both kept results: $out"
  out=$(loop bench swe results --json) || fail "results --json failed: $out"
  [ "$(jq -c '.[0].figures.sameTwice' <<<"$out")" = 0 ] \
    || fail "an arm that got its one task run twice a different result each time is not same twice 0: $(jq -c '.[0].figures' <<<"$out") $(cat "$B/runs.jsonl")"
  out=$(loop bench swe history) || fail "history failed: $out"
  [ "$(jq -c '.keys[0].figures.sameTwice' <<<"$out")" = 0 ] || fail "history does not give same twice 0: $(jq -c .keys <<<"$out")"
  # Bug: the --again run wrote its result and patch over the first run's, so the first run then showed the --again
  # run's outcome. Each run shows its own, and the kept result (results, figures) stays the first run's.
  local r1 r2; r1=$(jq -r '.runs[2].id' <<<"$out"); r2=$(jq -r '.runs[1].id' <<<"$out")
  # Bug (#1177): a run's line did not say it ran with --again, so the Board's Live run counted its tasks with a kept
  # result as reused (no time left, no cost) though the run runs each of them again.
  [ "$(jq -c '[.runs[] | .again]' <<<"$out")" = '[null,true,null]' ] || fail "history does not mark the --again run, and only it: $(jq -c '[.runs[] | [.id, .again]]' <<<"$out")"
  [ "$(loop bench swe show "$r1" | jq -c --arg t "$first" '[.tasks[] | select(.id == $t) | .cells[0] | .resolved, (.patch | length > 0)]')" = '[true,true]' ] \
    || fail "bench swe show $r1 (the first run) does not show its own resolved result and patch of $first: $(loop bench swe show "$r1" | jq -c '.tasks')"
  [ "$(loop bench swe show "$r2" | jq -c --arg t "$first" '[.tasks[] | select(.id == $t) | .cells[0].resolved]')" = '[false]' ] \
    || fail "bench swe show $r2 (the --again run) does not show its own unresolved result of $first: $(loop bench swe show "$r2" | jq -c '.tasks')"
  # Bug (#1177): show did not say which cell is a result kept apart, so the Board took diff's reading of the kept one
  # (results/<key>) as the reading of the --again run's own. The first run's cell is the kept one.
  [ "$(loop bench swe show "$r2" | jq -c --arg t "$first" '[.tasks[] | select(.id == $t) | .cells[0].again]')" = "[\"$r2\"]" ] \
    && [ "$(loop bench swe show "$r1" | jq -c --arg t "$first" '[.tasks[] | select(.id == $t) | .cells[0].again]')" = '[null]' ] \
    || fail "bench swe show does not mark the --again run's own result of $first apart from the kept one: $(loop bench swe show "$r2" | jq -c '.tasks')"
  [ "$(jq -c .resolved "$B"/results/*/"$first.json")" = true ] || fail "the --again run replaced the kept result of $first: $(cat "$B"/results/*/"$first.json")"
  # Deleting the --again run takes its own results and leaves the first run's.
  out=$(loop bench swe runs delete "$r2" 2>&1) || fail "bench swe runs delete $r2 failed: $out"
  [ ! -e "$B/again/$r2" ] && [ -s "$(echo "$B"/results/*/"$first.json")" ] \
    || fail "bench swe runs delete $r2 left its own results or took the first run's: $(ls -R "$B/again" "$B/results" 2>&1)"
}

# Bugs (#1217): no command ran one task of the pinned order alone, so the Board's Run this task again on the second task
# also ran the first; and show gave no log of a task, though the result keeps one. --task runs that task alone (with n 1,
# once, a task of the list): the run's one task is it, and show plans no other. show gives the last bytes of the kept
# log, null where none is kept.
t_sweonetask() {
  swe; local out first second r f
  { read -r first; read -r second; } < <(sweorder)
  out=$(loop bench swe 1 --arm stub-a --task "$second" 2>&1) || fail "bench swe 1 --task $second failed: $out"
  grep -q "^1/1 $second: " <<<"$out" && ! grep -q "$first" <<<"$out" || fail "bench swe 1 --task $second did not run $second alone: $out"
  r=$(loop bench swe history | jq -r '.runs[0].id')
  [ "$(loop bench swe show "$r" | jq -c '[.tasks[].id]')" = "[\"$second\"]" ] \
    || fail "bench swe show $r plans a task other than $second, the run's one: $(loop bench swe show "$r" | jq -c '.tasks[].id')"
  local a; for a in '2 --task x' '1 --task' '1 --task a --task b' '1 --task ../x' '1 --task a/b' '--task x'; do
    # shellcheck disable=SC2086
    out=$(loop bench swe $a 2>&1) && fail "bench swe $a was taken: $out"
    grep -q '^usage: ' <<<"$out" || fail "bench swe $a did not print the usage: $out"
  done
  out=$(loop bench swe 1 --task no-such-task 2>&1) && fail "bench swe 1 --task of a task not in the list was taken: $out"
  grep -q 'no task no-such-task' <<<"$out" || fail "bench swe 1 --task of a task not in the list did not say so: $out"
  f=$(echo "$B"/results/*/"$second.json"); f=${f%.json}
  [ "$(loop bench swe show "$r" | jq -c '.tasks[0].cells[0].log')" = null ] || fail "show gave a log for a result with none kept"
  printf 'one\n' > "$f.log"
  [ "$(loop bench swe show "$r" | jq -c '.tasks[0].cells[0].log')" = '"one"' ] || fail "show did not give the kept log: $(loop bench swe show "$r" | jq -c '.tasks[0].cells[0]')"
  { printf 'cut away\n'; head -c 2990 /dev/zero | tr '\0' x; printf 'the end'; } > "$f.log"
  [ "$(loop bench swe show "$r" | jq -r '.tasks[0].cells[0].log | [length, endswith("the end"), contains("cut away")] | @csv')" = '3000,true,false' ] \
    || fail "show did not give the last 3000 bytes of a longer log"
}

# Bug (#1195): an archived run still counted in the Scoreboard's figures: same twice read its line, and a task whose only
# run was archived still showed as a task with a result. The kept result stays reusable (a new run and Plan a run read
# it from at), so only live, the places the Scoreboard counts, drops it. Run 1 resolves a task, run 2 (--again) leaves it
# unresolved (same twice 0). Archive run 2: same twice is null, the task stays. Archive run 1 as well: at keeps the
# task, live has none; restore run 1 and live has it back.
t_sweseamearch() {
  swe; local out first r1 r2
  first=$(sweorder | head -n 1)
  loop bench swe 1 --arm stub-a > /dev/null 2>&1 || fail "the first run failed"
  echo "$first" > "$SWE_FX/wrong"
  loop bench swe 1 --arm stub-a --again > /dev/null 2>&1 || fail "the run with --again failed"
  out=$(loop bench swe history) || fail "history failed: $out"
  r1=$(jq -r '.runs[1].id' <<<"$out"); r2=$(jq -r '.runs[0].id' <<<"$out")
  [ "$(jq -c '.keys[0].figures.sameTwice' <<<"$out")" = 0 ] || fail "before the archive, same twice is not 0: $(jq -c .keys <<<"$out")"
  loop bench swe runs archive "$r2" > /dev/null 2>&1 || fail "archive $r2 failed"
  out=$(loop bench swe history) || fail "history failed: $out"
  [ "$(jq -c '[.keys[0].figures.sameTwice, (.keys[0].at | length), (.keys[0].live | length)]' <<<"$out")" = '[null,1,1]' ] \
    || fail "an archived --again run still counts in same twice, or its task left the keys: $(jq -c .keys <<<"$out")"
  [ "$(loop bench swe results --json | jq -c '.[0].figures.sameTwice')" = null ] || fail "results --json counts the archived run in same twice"
  loop bench swe runs archive "$r1" > /dev/null 2>&1 || fail "archive $r1 failed"
  out=$(loop bench swe history) || fail "history failed: $out"
  [ "$(jq -c '[.keys[0].at, .keys[0].live]' <<<"$out")" = '[[0],[]]' ] \
    || fail "a task whose only runs are archived is not out of live, or its kept result is out of at (a new run reuses it): $(jq -c .keys <<<"$out")"
  loop bench swe runs restore "$r1" > /dev/null 2>&1 || fail "restore $r1 failed"
  [ "$(loop bench swe history | jq -c '.keys[0].live')" = '[0]' ] || fail "a restored run's task is not back in live"
}

# Bug (#1182): deleting the first run took the kept results of a key while two --again runs still showed it, so same
# twice vanished from results and history, or (when read from again/) the key was listed though a new run could not reuse
# it and diff could not read it. Run 1 resolves the first task, runs 2 and 3 (--again) both leave it unresolved; run 1 is
# deleted: the key stays under results/, same twice is 1, and a run with no --again reuses the kept result.
t_sweseamegone() {
  swe; local out res first r1 key
  first=$(sweorder | head -n 1)
  out=$(loop bench swe 1 --arm stub-a 2>&1) || fail "the first run failed: $out"
  echo "$first" > "$SWE_FX/wrong"
  out=$(loop bench swe 1 --arm stub-a --again 2>&1) || fail "the first --again run failed: $out"
  out=$(loop bench swe 1 --arm stub-a --again 2>&1) || fail "the second --again run failed: $out"
  r1=$(loop bench swe history | jq -r '.runs[2].id')
  out=$(loop bench swe runs delete "$r1" 2>&1) || fail "bench swe runs delete $r1 failed: $out"
  res=$(loop bench swe results --json) || fail "results --json failed: $res"
  [ "$(jq -c '[length, .[0].n, .[0].figures.sameTwice]' <<<"$res")" = '[1,1,1]' ] \
    || fail "results --json after deleting the first run does not give one key with 1 task and same twice 1: $(jq -c . <<<"$res")"
  out=$(loop bench swe history) || fail "history failed: $out"
  [ "$(jq -c '[.keys | length, .[0].figures.sameTwice]' <<<"$out")" = '[1,1]' ] \
    || fail "history after deleting the first run does not give one key with same twice 1: $(jq -c .keys <<<"$out")"
  key=$(jq -r '.[0].key' <<<"$res")
  out=$(loop bench swe diff "$key" "$key" 2>&1) || fail "bench swe diff $key $key after deleting the first run failed: $out"
  out=$(loop bench swe 1 --arm stub-a 2>&1) || fail "the run after deleting the first run failed: $out"
  grep -q "(reused)$" <<<"$out" || fail "a run after deleting the first run did not reuse the kept result: $out"
}

# Bug caught: the case above for the solo arm, whose key is solo-<model>-<hash>, not an arm's name. Deleting the first
# solo run after two --again runs took the key from results --json, or left it with same twice null although two
# runs still ran the task.
t_sweseamegonesolo() {
  swe; local out res first r1
  first=$(sweorder | head -n 1)
  out=$(loop bench swe 1 --solo 2>&1) || fail "the first solo run failed: $out"
  out=$(loop bench swe 1 --solo --again 2>&1) || fail "the first --again solo run failed: $out"
  out=$(loop bench swe 1 --solo --again 2>&1) || fail "the second --again solo run failed: $out"
  r1=$(loop bench swe history | jq -r '.runs[2].id')
  out=$(loop bench swe runs delete "$r1" 2>&1) || fail "bench swe runs delete $r1 failed: $out"
  res=$(loop bench swe results --json) || fail "results --json failed: $res"
  [ "$(jq -c '[length, (.[0].key | startswith("solo-")), (.[0].figures.sameTwice | type)]' <<<"$res")" = '[1,true,"number"]' ] \
    || fail "results --json after deleting the first solo run does not give the solo key with a same twice figure ($first): $(jq -c . <<<"$res") $(cat "$B/runs.jsonl")"
}

# Bug: same twice was rounded to two places, so an arm whose result changed on 1 of 201 tasks run twice showed 1, as
# if every task agreed. Two run lines of key figs run 201 tasks; the last one is resolved only the first time.
t_swesamenear() {
  swe; local out
  swefigres t1 true resolved 10 2 0 '{files: 1, codeAdded: 1, codeRemoved: 1, testAdded: 0, size: 1, strays: false, lintClean: true, provesFix: false, clean: true}'
  jq -nc 'range(2) as $i | {id: "r2026111\($i)T090000-1", arms: ["stub-a"], cols: [{arm: "stub-a", key: "figs"}], state: "done", started: "2026-11-1\($i)T09:00:00Z",
    tasks: [range(201) as $n | {id: "t\($n)", arm: "stub-a", reused: false, result: (if $i == 1 and $n == 200 then "unresolved" else "resolved" end)}]}' > "$B/runs.jsonl"
  out=$(loop bench swe results --json) || fail "results --json failed: $out"
  [ "$(jq -c '.[0].figures.sameTwice | . < 1 and . == 200 / 201' <<<"$out")" = true ] \
    || fail "an arm that changed its result on 1 of 201 tasks run twice is not same twice 200/201: $(jq -c '.[0].figures' <<<"$out")"
}

# Bug: a Conveyor arm's result kept its steps but not how many review findings its fix rounds went on, or whether the
# card's command reached the task's time limit. A card that blocked after two NO-GO reviews with one fix between them:
# 1 fix round and the 3 findings of the review the fix followed (the second review's 2 are not fixed). A card that
# landed at once: 0 and 0, not timed out. A command that ran to the limit is timedOut true.
t_swefixed() {
  swe; local out id
  out=$(loop bench swe 2 2>&1) || fail "the run failed: $out"
  [ "$(jq -c '[.fixRounds, .findingsFixed, .timedOut]' "$B"/results/*-"$EB"/proj__a-1.json)" = '[1,3,false]' ] \
    || fail "the card with a fix round does not keep fixRounds 1 and findingsFixed 3: $(jq -c '[.fixRounds, .findingsFixed, .timedOut, .steps[].step]' "$B"/results/*-"$EB"/proj__a-1.json)"
  [ "$(jq -c '[.fixRounds, .findingsFixed]' "$B"/results/*-"$EB"/proj__b-2.json)" = '[0,0]' ] || fail "the card with no fix round does not keep 0 and 0: $(cat "$B"/results/*-"$EB"/proj__b-2.json)"
  id=$(loop bench swe history | jq -r '.runs[0].id')
  [ "$(loop bench swe show "$id" | jq -c '[.tasks[].cells[0] | [.fixRounds, .findingsFixed, .timedOut]] | sort')" = '[[0,0,false],[1,3,false]]' ] \
    || fail "show does not give each task's fixRounds, findingsFixed and timedOut: $(loop bench swe show "$id" | jq -c '[.tasks[].cells[0]]')"
  # R162: results --json projects its own fields (bench/swe.sh), apart from show's; t_swegradeold reads only its nulls.
  out=$(loop bench swe results --json) && [ "$(jq -c '[.[].tasks[] | [.fixRounds, .findingsFixed, .timedOut]] | sort' <<<"$out")" = '[[0,0,false],[1,3,false]]' ] \
    || fail "results --json does not give each task's measured fixRounds, findingsFixed and timedOut: $out"
}
t_swetimedout() {
  swe; local out
  # The run's command is `timeout <limit> docker exec ... SWE_SB=<sandbox>/work/<task> SWE_PROMPT=...`: this stand-in for
  # timeout ends that call as timeout ends a command at its limit (exit 124), at once instead of after the minute that is
  # the shortest limit; any other call runs the real one.
  cat > "$SWE_FX/bin/timeout" <<'EOF'
#!/usr/bin/env bash
case "$*" in *SWE_SB=*/work/*SWE_PROMPT=*) exit 124 ;; esac
exec "$(PATH=${PATH//"$SWE_FX/bin:"/} command -v timeout)" "$@"
EOF
  chmod +x "$SWE_FX/bin/timeout"
  out=$(loop bench swe 1 --solo 2>&1) || fail "the solo run failed: $out"
  [ "$(jq -c .timedOut "$B"/results/solo-*/*.json)" = true ] || fail "a command that reached the time limit is not timedOut true: $(cat "$B"/results/solo-*/*.json) $out"
}

# Bug: a grade that failed (the harness's exit not 0, no report) returned before the task's sandbox and its trial's
# folder were removed, so the hidden tests the harness wrote in its grade folder (logs/.../eval.sh) stayed in the run's
# folder while the run went on. A harness in front of the fixture's writes eval.sh there and fails the first task's
# grade; the second task's grade notes each eval.sh left under the run's work folder.
t_swegradefaillogs() {
  swe; local out first; first=$(sweorder | head -n 1)
  printf '%s\n' '#!/usr/bin/env bash' \
    'if [ "$2" = grade ] && [ "$5" = "$SWE_FIRST" ]; then mkdir -p "$7/logs/run_evaluation/x" && echo HIDDENTEST > "$7/logs/run_evaluation/x/eval.sh"; exit 1; fi' \
    '[ "$2" != grade ] || find "$B/work" -name eval.sh > "$SWE_FX/evals-left"' 'exec "$SWE_FX/py" "$@"' > "$T/$CASE/py" && chmod +x "$T/$CASE/py" || fail "the harness was not made"
  out=$(SWE_FIRST=$first CONVEYOR_BENCH_PYTHON=$T/$CASE/py loop bench swe 2 --arm stub-a 2>&1) || fail "the run failed: $out"
  grep -q "^1/2 $first: not run: the harness could not grade it (exit 1)$" <<<"$out" || fail "the first task's grade did not fail: $out"
  [ -e "$SWE_FX/evals-left" ] && [ ! -s "$SWE_FX/evals-left" ] || fail "the failed grade of $first left its hidden tests in the run's folder: $(cat "$SWE_FX/evals-left" 2>&1)"
}

# Bug (#1454 R134): a grade that exited 3 (the harness's evaluation wrote no report) after the trial ran said the
# harness could not fetch or build the task's image, and the run's ran left that trial out, so the Board's Plan
# overstated the share of the week one trial uses. The harness in front of the fixture's exits 3 on the grade.
t_swegradefailran() {
  swe; local out first; first=$(sweorder | head -n 1)
  printf '%s\n' '#!/usr/bin/env bash' '[ "$2" != grade ] || exit 3' 'exec "$SWE_FX/py" "$@"' > "$T/$CASE/py" && chmod +x "$T/$CASE/py" || fail "the harness was not made"
  out=$(CONVEYOR_BENCH_PYTHON=$T/$CASE/py loop bench swe 1 --arm stub-a 2>&1) || fail "the run failed: $out"
  grep -q "^1/1 $first: not run: the harness could not grade it (exit 3)$" <<<"$out" || fail "the grade that exited 3 after the trial ran does not say the harness could not grade it: $out"
  out=$(loop bench swe history 2>&1) && [ "$(jq -c '[.runs[0].cols[0] | .ran, .notRun]' <<<"$out")" = '[1,1]' ] \
    || fail "the run's ran leaves out the trial whose grade failed (or its notRun does not count the task): $(jq -c '.runs[0].cols' <<<"$out" 2>&1 || echo "$out")"
}

# Bug: a trial whose command failed on its login (an expired sign-in) was kept as the arm's unresolved result, so
# once the owner signed in again, later runs reused it and never ran the task. It is not run, and runs again. A
# command that spent tokens and then printed such words did try the task: that one stays the arm's failure.
t_swesolologin() {
  swe; local out first second; { read -r first; read -r second; } < <(sweorder)
  echo 'echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"OAuth token has expired · Please run /login\"}"; exit 1' > "$STUB/build"
  out=$(loop bench swe 1 --solo 2>&1) || fail "the solo run failed: $out"
  grep -q "^1/1 $first: not run: its login failed: its command failed (exit 1): " <<<"$out" && ! compgen -G "$B/results/solo-*/$first.json" > /dev/null \
    || fail "the trial whose login failed was not reported as not run, or a result was kept: $out $(cat "$B"/results/solo-*/"$first.json" 2>&1)"
  echo 'echo fixed > x.py' > "$STUB/build"
  out=$(loop bench swe 1 --solo 2>&1) && grep -q "^1/1 $first: resolved$" <<<"$out" || fail "the task was not run again once the login worked: $out"
  # The run of one task checks the arm on that task's image: the preflight's trivial task (hello.py) passes.
  echo 'if [ -e hello.py ]; then echo "print(\"hello\")" > hello.py; else echo "{\"type\":\"result\",\"is_error\":false,\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}"
echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"Please run /login\"}"; exit 1; fi' > "$STUB/build"
  out=$(loop bench swe 1 --solo --task "$second" 2>&1) || fail "the run of $second failed: $out"
  grep -q "^1/1 $second: unresolved (its command failed (exit 1): " <<<"$out" && jq -e '.fired == false' "$B"/results/solo-*/"$second.json" > /dev/null \
    || fail "a command that spent 15 tokens, then printed login words, was not kept as the arm's failure: $out"
}
