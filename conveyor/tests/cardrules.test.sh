#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: what the core card rules tell every card session.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/swebench.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# What the core rules tell a session, checked on the rules a card is given (cardrules(), as the build, fix and review
# prompts are given them), in a project with rules of its own and in one with none. <p> names the project in a failure.
# Bug: a card session was not told what its hooks refuse, so it spent calls on commands a hook then refused (an
# unbounded search, a shell write into a code file, an uncapped node --test). The rules name each refusal, each with
# what to do instead. Bug: the shell-write rule sat in the middle of one long line with the other two refusals and did
# not say that a script such as `python3 - <<EOF` that opens the file for write is a shell write, so sessions kept
# writing code files that way and were refused. The rules hold it as a bullet of its own, before the search rule.
corehooks() { # <p> <rules>
  local w s n
  w=$(grep -nF -- '- Never write a code file from the shell:' <<<"$2")
  [[ $w == *'no script (`python3 - <<EOF`, `node -e`, `perl -i`) that opens it for write'* && $w == *'Use the Edit tool'* && $w == *'`replace_all`'* ]] \
    || fail "a card's rules ($1 rules of its own) have no shell-write rule naming the python3 heredoc and the Edit tool: $w"
  # The search hook skips a grep with no recursive flag, so the rule names only the recursive one.
  s=$(grep -nF -- '- An `rg`, or a recursive `grep`, with no path, or over `.`, the checkout root' <<<"$2")
  [[ $s == *'name the directories to search.' ]] || fail "a card's rules ($1 rules of its own) do not name the unbounded search and its alternative: $s"
  [ -n "$w" ] && [ "${w%%:*}" -lt "${s%%:*}" ] || fail "a card's rules ($1 rules of its own) do not put the shell-write rule before the search rule: $w / $s"
  n=$(grep -F -- '- `node --test` without `--max-old-space-size=4096`' <<<"$2")
  [[ $n == *"pass that flag, or use the project's own test script"* ]] \
    || fail "a card's rules ($1 rules of its own) do not name the uncapped node --test and its alternative: $n"
}
# Bug: a session's big tool results, test logs and whole-file reads, held half its tool output and were read again on
# every later turn (issue #540). The rules tell it to run tests through testbrief.sh and read its log by part, and to
# search before reading and read a file of over 400 lines by line range.
corecontext() { # <p> <rules>
  local s
  s=$(sed -n "/^Keep the session's context small/,/^\$/p" <<<"$2")
  grep -qF '`testbrief.sh -- <command>`' <<<"$s" && grep -qF 'read the log by line range or search it' <<<"$s" \
    || fail "a card's rules ($1 rules of its own) do not tell a session to run tests through testbrief.sh: $s"
  grep -qF 'Search before you read, and read a file of over 400 lines by line range' <<<"$s" \
    || fail "a card's rules ($1 rules of its own) do not tell a session to search first and read a big file by line range: $s"
  # Issue #2883: a session read one file a turn, and printed a long output whole, each kept in every later request. The
  # rules (Claude Code, Codex and OpenCode alike) ask for independent reads in one turn and long output in $CONVEYOR_BRIEFS.
  grep -qF 'Put independent reads and searches in one turn. Send a command'"'"'s long output to a file under `$CONVEYOR_BRIEFS` and read the part you need.' <<<"$s" \
    || fail "a card's rules ($1 rules of its own) do not tell a session to batch independent reads or to send long output to the briefs folder: $s"
  # Issue #543: long output of other commands is shortened, and the rules say where its middle is. Issue #1899: they
  # give outbrief.sh's limits, and a `cat` of the whole saved file is shortened again, so they name sed -n or rg on it.
  grep -qF 'Other commands with over 3,500 characters of output print whole lines from their start up to 2,000 characters' <<<"$s" \
    && grep -qF 'whole lines from their end up to 1,200 characters (each line cut at 300 characters)' <<<"$s" \
    && grep -qF 'read a line range of the saved file with `sed -n` or search it with `rg` on that file, never `cat` of the whole file.' <<<"$s" \
    || fail "a card's rules ($1 rules of its own) do not give outbrief.sh's limits or tell a session to read a long output's saved file by part: $s"
  # Issue #153: a session made one tool call per similar action (the same edit in ten files, many lookups), and each
  # result stayed in every later turn; the rules tell it to batch them into one script and read its summary.
  grep -qF 'When a step is many similar actions (the same change across files, many checks or lookups), write one script that does them all and run it once, then read its summary, not each result.' <<<"$s" \
    || fail "a card's rules ($1 rules of its own) do not tell a session to batch many similar actions into one script: $s"
}
# Bug: the first rule forbade "error handling the issue does not ask for", so builders left out the handling the
# reviewer then asked for. The rules let the changed code have the handling it needs (the read of the staged change
# before the end is t_selfcheck's). The bar for how likely an input is belongs to the project's review.proof setting,
# which the reviewer applies, so the rules name none.
corefinish() { # <p> <rules>
  local line bar
  line=$(grep -F "The smallest change that fully solves the issue." <<<"$2")
  [ "$(grep -c . <<<"$line")" = 1 ] || fail "a card's rules ($1 rules of its own) have no single smallest-change rule: $line"
  grep -qF 'No feature, abstraction or option the issue does not ask for' <<<"$line" \
    || fail "a card's rules ($1 rules of its own) no longer forbid unrequested features, abstractions and options: $line"
  ! grep -qiE 'no [^.;]*error handling' <<<"$line" && grep -qF 'error handling the changed code needs to be correct' <<<"$line" \
    || fail "a card's rules ($1 rules of its own) still forbid the error handling the changed code needs: $line"
  # The reply's [likely] tag is about what the session verified, not about inputs, so it is left out of this search.
  bar=$(sed 's/\[likely\]//g' <<<"$2" | grep -iE 'likely|probab|plausib|realistic|\brare\b|review\.proof')
  [ -z "$bar" ] || fail "a card's rules ($1 rules of its own) name a bar for how likely an input is: $bar"
  # Bug: a session that cannot ask a question met an unclear issue and guessed in silence, so the reviewer could not
  # see the guess. The rules tell it to name the reading on one `Assumed:` line, or change nothing when none is safe.
  line=$(grep -F 'do not guess in silence.' <<<"$2")
  [ "$(grep -c . <<<"$line")" = 1 ] && [[ $line == *'When the issue is unclear, or two of its lines conflict, do not guess'* \
    && $line == *'Build the reading that its Done-when lines support'* \
    && $line == *'on one line `Assumed: <the reading>: <why>`'* && $line == *'When no reading is safe, change nothing and say what is unclear.'* ]] \
    || fail "a card's rules ($1 rules of its own) have no single Assumed-line rule for an unclear issue: $line"
}

# Bug: the test-speed rules lived in one project's own rules, so another project's cards wrote slow tests and their
# reviews let them through. The core rules, which every project's cards and reviews are given with no setup, hold a
# "Keep tests fast" section of eight rules, each with its reason, and none holds a test file to a CPU budget, which no
# file has (#349); a card's rules hold it whether or not the project adds rules of its own. The same rules hold the
# hook refusals (corehooks), the context rules (corecontext) and the first and last rules (corefinish).
t_speedrules() {
  local f=$SRC/rules/card-core.md s r p
  s=$(sed -n '/^Keep tests fast:$/,/^$/p' "$f")
  [ "$(grep -c '^- ' <<<"$s")" = 8 ] && ! grep -qi 'budget' "$f" || fail "the core card rules have no Keep tests fast section of eight rules, or name a CPU budget: $s"
  # Bug: each rule added to the core grows the text every card, fix and review session reads on every turn; the core
  # stays within 10500 bytes, so a new rule replaces words rather than adds a page.
  [ "$(wc -c < "$f")" -le 10500 ] || fail "the core card rules ($f) are over 10500 bytes: $(wc -c < "$f")"
  # Bug (#2069): a card re-adds shell-wrapped module tests, host reads, state left for a worker pool, end-to-end replays
  # or `sleep` polls, as no core rule asks for in-runtime, hermetic, pool-safe, checkpointed and barrier-synced tests.
  for r in 'No wrapper that only runs other tests again, and no second case of one behaviour' \
    'One fixture, render or build per file where the cases allow it' 'is split into one case per fixture' \
    'Use the project'"'"'s shared fast test helpers rather than the slow real thing, unless the test is about that thing' \
    'call the function rather than run the whole program when only the function is under test' \
    'module in-process with its own test runner, never through a shell loop' \
    'read no host file outside the repository or `$TMPDIR`' 'glob no broad folder to test one file' \
    'at most one or two thin CLI smoke cases' 'import no helper from another test file' '`noCache: true` with a one-line reason' \
    'restore the working folder, env, globals and timers, and stop its background children' \
    'Use pre-built stage fixtures and direct calls where they exist; keep end-to-end runs for stage transitions' \
    'Wait on an event barrier (FIFO, promise, channel) or a virtual clock where one exists, never a `sleep` poll'; do
    grep -qF -- "$r" <<<"$s" || fail "the Keep tests fast section does not say: $r"
  done
  # Each rule gives its reason after the rule: a colon, or ", as", inside its one line.
  ! grep '^- ' <<<"$s" | grep -vE ': [a-z]|, as ' || fail "a Keep tests fast rule gives no reason: $s"
  setup "[]"
  # A project with rules of its own (the test pack's card-rules.md), then one with none.
  for p in own none; do
    [ $p = own ] || rm "$R/.conveyor/card-rules.md"
    r=$( ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && cardrules '{"title": "t", "body": ""}' ) ) \
      || fail "the card rules could not be made: $r"
    [[ $r == *"$s"* ]] || fail "a card's rules, in a project with $p rules of its own, do not hold the Keep tests fast section: $r"
    corehooks $p "$r"; corecontext $p "$r"; corefinish $p "$r"
  done
}

# The rule Only the Test step runs tests (rules.teststeponly, set by `control rules`). Bug it catches: with the rule on,
# a session's rules still told it to run its cases (the core's paragraph or a project's own), so it spent its turns on
# the runs the Test step makes anyway; or the rule, off by default, changed the rules a session gets.
t_teststeponly() {
  local head='Your own test runs, in a build or fix session:' core own
  setup "[]"
  # The project's own test-run paragraph, between two of its other rules.
  printf '\n%s\n- PACK-TEST-RUN: run `bash t.sh <case>`.\n  PACK-TEST-RUN-WRAP.\n\n- PACK-AFTER: kept.\n' "$head" >> "$R/.conveyor/card-rules.md"
  core=$(cat "$SRC/rules/card-core.md"); own=$(cat "$R/.conveyor/card-rules.md")
  grep -qxF "$head" <<<"$core" || fail "the core card rules have no paragraph that starts: $head"
  fx_in 'cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$T/$CASE/rules.off"'; [ "$RC" = 0 ] || fail "the card rules could not be made: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/rules.off")" = "$core"$'\n\n'"$own" ] || fail "with the rule off (the default), the rules are not the files' text: $(cat "$T/$CASE/rules.off")"
  loop control rules teststeponly=on > /dev/null && [ "$(loop control | jq -c .rules.teststeponly)" = true ] \
    || fail "control rules teststeponly=on did not set the rule on: $(loop control | jq -c .rules)"
  fx_in 'cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$T/$CASE/rules.on"'; [ "$RC" = 0 ] || fail "the card rules could not be made with the rule on: $(cat "$T/$CASE/run.out")"
  local r; r=$(cat "$T/$CASE/rules.on")
  ! grep -qF -e "$head" -e 'conveyor/conveyor.test.sh <case>' -e 'Run only the cases the change adds' -e PACK-TEST-RUN <<<"$r" \
    || fail "with the rule on, the rules still tell a session to run tests: $r"
  [ "$(grep -cxF 'The tests, in a build or fix session:' <<<"$r")" = 1 ] && grep -qF "read the last Test step's result: the file \`<worktree>.test\`" <<<"$r" \
    || fail "with the rule on, the rules do not say once that the Test step runs the tests and where its result is: $r"
  grep -qF '`testbrief.sh -- <command>`' <<<"$r" && grep -qxF -- '- PACK-AFTER: kept.' <<<"$r" && grep -qxF -- '- PACK-CARD-RULE: the test pack'"'"'s own rule, given to every card after the core rules.' <<<"$r" \
    || fail "with the rule on, a rule after a test-run paragraph was left out too: $r"
}

# This repository's own pack (.conveyor/card-rules.md) with the rule Only the Test step runs tests on. Bug it catches:
# the pack's test-run paragraph started with a line other than the header, or a `timeout 240` line sat outside that
# paragraph, so a session still got the TESTSTEP paragraph twice or was told to run its cases with `timeout 240`.
t_teststeponlypack() {
  setup "[]"
  cp "$SRC/../.conveyor/card-rules.md" "$R/.conveyor/card-rules.md" && loop control rules teststeponly=on > /dev/null \
    || fail "the pack's card rules could not be copied, or the rule could not be set on"
  fx_in 'cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$T/$CASE/rules.on"'; [ "$RC" = 0 ] || fail "the card rules could not be made: $(cat "$T/$CASE/run.out")"
  local r; r=$(cat "$T/$CASE/rules.on")
  [ "$(grep -cxF 'The tests, in a build or fix session:' <<<"$r")" = 1 ] \
    || fail "with this pack and the rule on, the rules do not give the TESTSTEP paragraph once: $r"
  # fixed limit: not a timeout this case runs, the text of the pack's test-run rule that must not reach the session.
  ! grep -qF 'timeout 240' <<<"$r" || fail "with this pack and the rule on, the rules still hold a timeout 240 line: $(grep -F 'timeout 240' <<<"$r")"
}

# Bug it catches (#2901): with the rule Only the Test step runs tests on, the brief's header (header(), lib/prompts.sh)
# still said "Run only the tests your change touches", against the card rules' "Do not run tests" (TESTSTEP). The rule
# off keeps that sentence; on, with or without Skip the Test step, the header loses only it and keeps the wait rule.
t_teststeponlybrief() {
  local run='Run only the tests your change touches, once, ' off on both
  setup '[]'
  off=$(engine_once '( CARDCTL='"'"'{"rules": {"teststeponly": false}}'"'"'; header off )') || fail "header with teststeponly off failed: $off"
  on=$(engine_once '( CARDCTL='"'"'{"rules": {"teststeponly": true}}'"'"'; header off )') || fail "header with teststeponly on failed: $on"
  both=$(engine_once '( CARDCTL='"'"'{"rules": {"teststeponly": true, "testskip": true}}'"'"'; header off )') || fail "header with both rules on failed: $both"
  grep -qF "$run" <<<"$off" || fail "with teststeponly off, the header lost its sentence to run the touched tests: $off"
  ! grep -qF -e "$run" -e 'changed tests' <<<"$on$both" || fail "with teststeponly on, the header still tells the session to run tests: $on / $both"
  [ "$on" = "$both" ] && [[ $on == *$'\nNever wait on one command for more than 4 minutes.'* ]] \
    || fail "with teststeponly on, the header lost its wait rule or still differs with Skip the Test step on: $on / $both"
}

# This repository's own areas map and its six area rule files (#2658, #2670), in a fixture project. Bug it catches: two
# globs of the map name the same rule file, and an issue that names a path of each got that file twice; or an issue
# that names no mapped path (docs/board.md) got an area rule file; or a rule file grew past 150 words.
t_arearulesonce() {
  local f n h w x two none
  setup "[]"
  mkdir -p "$R/.conveyor/rules" && cp "$SRC"/../.conveyor/rules/*.md "$R/.conveyor/rules/" \
    && tune --slurpfile p "$SRC/../.conveyor/project.json" '.areas = $p[0].areas' \
    || fail "this repository's area rule files or its areas map could not be copied into the fixture"
  mkdir -p "$R/hooks" || fail "the fixture's top hooks/ folder could not be made"
  fx_in 'cardrules "{\"title\": \"t\", \"body\": \"conveyor/lib/session.sh and conveyor/lib/review.sh break\"}" > "$T/$CASE/rules.two" \
    && cardrules "{\"title\": \"t\", \"body\": \"docs/board.md breaks\"}" > "$T/$CASE/rules.none" \
    && cardrules "{\"title\": \"t\", \"body\": \"conveyor/lib/healsrejudge.sh breaks\"}" > "$T/$CASE/rules.heals" \
    && cardrules "{\"title\": \"t\", \"body\": \"conveyor/lib/claim.sh breaks\"}" > "$T/$CASE/rules.claim" \
    && ok=1 && for p in lib/pick.sh lib/lane.sh lib/card.sh lib/cardland.sh jq/upnext.jq; do
      cardrules "{\"title\": \"t\", \"body\": \"conveyor/$p breaks\"}" > "$T/$CASE/rules.${p#*/}" || ok=
    done && [ -n "$ok" ] \
    && cardrules "{\"title\": \"t\", \"body\": \"conveyor/tests/cardrules.test.sh and .claude/scripts/__tests__/dashboard-view.health.test.mjs break\"}" > "$T/$CASE/rules.tests" \
    && ok=1 && for p in conveyor/tests/helpers/swebench.sh .claude/scripts/__tests__/dashboard_handlers.py \
      conveyor/pylib/tests/test_snapshot_more.py README.test.sh hooks/units.test.mjs hooks/units.test.tsx; do
      cardrules "{\"title\": \"t\", \"body\": \"$p breaks\"}" > "$T/$CASE/rules.glob.${p##*/}" || ok=
    done && [ -n "$ok" ] && for p in conveyor/lib/benefit.sh conveyor/lib/donewhen.sh conveyor/lib/issueform.sh \
      conveyor/pylib/snapshot/benefit.py conveyor/pylib/snapshot/benefitwait.py; do
      cardrules "{\"title\": \"t\", \"body\": \"$p breaks\"}" > "$T/$CASE/rules.guard.${p##*/}" || ok=
    done && [ -n "$ok" ] && for p in .claude/dashboard/panels/board.js .claude/dashboard/parts/board-rows.js \
      panels/board.js parts/board-rows.js; do
      cardrules "{\"title\": \"t\", \"body\": \"$p breaks\"}" > "$T/$CASE/rules.board.${p//\//_}" || ok=
    done && [ -n "$ok" ] \
    && cardrules "{\"title\": \"t\", \"body\": \"board.js and hooks/sources.ts break\"}" > "$T/$CASE/rules.notail" \
    && for p in conveyor/foreman/stop.sh conveyor/foreman/watch-conveyor.sh conveyor/foreman/watch-idle.sh conveyor/lib/machine.sh; do
      cardrules "{\"title\": \"t\", \"body\": \"$p breaks\"}" > "$T/$CASE/rules.foreman.${p##*/}" || ok=
    done && [ -n "$ok" ]'
  [ "$RC" = 0 ] || fail "the card rules could not be made: $(cat "$T/$CASE/run.out")"
  two=$(cat "$T/$CASE/rules.two"); none=$(cat "$T/$CASE/rules.none")
  # Bug it catches (#2670): each of the two test files matches two test globs, and the issue got test-hygiene.md twice, or not at all.
  h=$(head -n 1 "$R/.conveyor/rules/test-hygiene.md")
  [ "$(grep -cxF -- "$h" "$T/$CASE/rules.tests")" = 1 ] \
    || fail "an issue naming conveyor/tests/cardrules.test.sh and .claude/scripts/__tests__/dashboard-view.health.test.mjs did not get .conveyor/rules/test-hygiene.md exactly once: $(cat "$T/$CASE/rules.tests")"
  # Bug it catches (#2670): the map lost one of the six test globs. Each path below matches only that one glob.
  for f in "$T/$CASE"/rules.glob.*; do
    [ "$(grep -cxF -- "$h" "$f")" = 1 ] || fail "an issue naming the test file ${f##*/rules.glob.} did not get .conveyor/rules/test-hygiene.md exactly once: $(cat "$f")"
  done
  [ "$(find "$T/$CASE" -maxdepth 1 -name 'rules.glob.*' | wc -l)" = 6 ] || fail "the card rules were not made for all six test paths"
  for f in board-state guards cli-adapters records-state test-hygiene foreman-process; do
    n=$(wc -w < "$R/.conveyor/rules/$f.md"); [ "$n" -le 150 ] || fail "the area rule file .conveyor/rules/$f.md has $n words, over 150"
    h=$(head -n 1 "$R/.conveyor/rules/$f.md")
    ! grep -qxF -- "$h" <<<"$none" || fail "an issue naming docs/board.md got the area rule file .conveyor/rules/$f.md: $none"
  done
  h=$(head -n 1 "$R/.conveyor/rules/cli-adapters.md")
  [ "$(grep -cxF -- "$h" <<<"$two")" = 1 ] \
    || fail "an issue naming conveyor/lib/session.sh and conveyor/lib/review.sh did not get .conveyor/rules/cli-adapters.md exactly once: $two"
  # Bug it catches (#2669): the map lost conveyor/lib/healsrejudge.sh or conveyor/lib/claim.sh, so a card on it misses
  # the records-state rules (the (time, id) cursor rule, the lock before the read). Each is mapped by its own line.
  h=$(head -n 1 "$R/.conveyor/rules/records-state.md")
  # The same bug for the files that read the control record, the card records and the issues around the pick lock:
  # pick.sh, lane.sh, card.sh, cardland.sh and upnext.jq.
  for f in heals:lib/healsrejudge.sh claim:lib/claim.sh pick.sh:lib/pick.sh lane.sh:lib/lane.sh card.sh:lib/card.sh \
    cardland.sh:lib/cardland.sh upnext.jq:jq/upnext.jq; do
    [ "$(grep -cxF -- "$h" "$T/$CASE/rules.${f%%:*}")" = 1 ] \
      || fail "an issue naming conveyor/${f#*:} did not get .conveyor/rules/records-state.md exactly once: $(cat "$T/$CASE/rules.${f%%:*}")"
    grep -qF '(time, id)' "$T/$CASE/rules.${f%%:*}" \
      || fail "an issue naming conveyor/${f#*:} did not get the (time, id) cursor rule: $(cat "$T/$CASE/rules.${f%%:*}")"
  done
  # Bug it catches: the Markdown gate readers (the benefit hold, the approval line, the Done-when check) were not
  # mapped to .conveyor/rules/guards.md, so a card on them missed the heading-outside-a-fence and allowlist rules. The
  # two pylib files keep .conveyor/rules/records-state.md as well, from conveyor/pylib/*.
  h=$(head -n 1 "$R/.conveyor/rules/guards.md")
  for f in "$T/$CASE"/rules.guard.*; do
    [ "$(grep -cxF -- "$h" "$f")" = 1 ] && grep -qF 'outside a code fence and a quote' "$f" \
      || fail "an issue naming ${f##*/rules.guard.} did not get .conveyor/rules/guards.md exactly once: $(cat "$f")"
  done
  h=$(head -n 1 "$R/.conveyor/rules/records-state.md")
  for f in "$T/$CASE"/rules.guard.benefit.py "$T/$CASE"/rules.guard.benefitwait.py; do
    [ "$(grep -cxF -- "$h" "$f")" = 1 ] || fail "an issue naming ${f##*/rules.guard.} lost .conveyor/rules/records-state.md: $(cat "$f")"
  done
  # Bug it catches: the Board panel (panels/board.js and parts/board-*.js) saves part of a setting and keeps drafts like
  # the Rules panel, but got no .conveyor/rules/board-state.md: it was not mapped, or the issue named it without
  # .claude/dashboard/ (panels/board.js, parts/board-rows.js) and the whole glob was matched to the path as written.
  h=$(head -n 1 "$R/.conveyor/rules/board-state.md")
  for f in "$T/$CASE"/rules.board.*; do
    [ "$(grep -cxF -- "$h" "$f")" = 1 ] && grep -qF 'never cuts an array' "$f" \
      || fail "an issue naming ${f##*/rules.board.} (/ as _) did not get .conveyor/rules/board-state.md exactly once: $(cat "$f")"
  done
  [ "$(find "$T/$CASE" -maxdepth 1 -name 'rules.board.*' | wc -l)" = 4 ] || fail "the card rules were not made for all four Board panel paths"
  # Bug it catches: the tail match was too wide. A bare file name (board.js) got the Board rules, or a path whose first
  # folder is at the top of the checkout (hooks/sources.ts, with hooks/ made above) got .claude/hooks/*'s guards.md.
  for f in board-state guards; do
    ! grep -qxF -- "$(head -n 1 "$R/.conveyor/rules/$f.md")" "$T/$CASE/rules.notail" \
      || fail "an issue naming board.js and hooks/sources.ts got .conveyor/rules/$f.md: $(cat "$T/$CASE/rules.notail")"
  done
  # Bug it catches: the Foreman stop and watch paths and conveyor/lib/machine.sh were mapped to no area rule, so a card
  # on them missed the pid-and-start-time check and the second-actor test rule. Each brief must hold the whole file, and
  # the file must keep its three rules: a brief cut short, a file that lost rule 2 or 3, or watch-*.sh mapped as one file, fails.
  h=$(head -n 1 "$R/.conveyor/rules/foreman-process.md"); w=$(cat "$R/.conveyor/rules/foreman-process.md")
  for x in 'pid and start time' 'comes from the code that starts those processes' 'with a second actor'; do
    grep -qF -- "$x" <<<"$w" || fail ".conveyor/rules/foreman-process.md lost the rule with the words '$x': $w"
  done
  for f in "$T/$CASE"/rules.foreman.*; do
    [ "$(grep -cxF -- "$h" "$f")" = 1 ] && [[ $(cat "$f") == *"$w"* ]] \
      || fail "an issue naming ${f##*/rules.foreman.} did not get the whole of .conveyor/rules/foreman-process.md exactly once: $(cat "$f")"
  done
  [ "$(find "$T/$CASE" -maxdepth 1 -name 'rules.foreman.*' | wc -l | tr -d ' ')" = 4 ] || fail "the card rules were not made for all four Foreman paths"
}

# The self-check block and the two review rules (odd data and timing, gate readers) every build and fix prompt holds,
# and this project's docs rule, word for word as the issue gives them (#1900). Bug (#2901): the self-check said to read
# the "staged change", but a build leaves its edits unstaged and new files untracked, so that read showed none of them;
# `-uall` lists each new file, as plain `git status --short` shows a new folder only as its name.
SELFCHECK='- Before you end, read `git diff HEAD` and new files (`git status -suall`) as the reviewer will. Check these six; fix what you find.
  1. Odd data: each input the change reads, cuts or converts gives a right result when it is empty, missing, stale or has two or more items. Add a test for one of these only where it can give a wrong result in use, not one test for each kind.
  2. Each changed behaviour has a test that fails without the fix, and each new test says which bug it catches. A test that only finds text in a source file does not test behaviour, unless no behaviour can be run, such as a stylesheet rule in a test with no layout; such a test says why in a one-line comment. A test that only repeats a constant or a default value tests nothing.
  3. Every caller and every sibling of each shared function you changed is still right and covered.
  4. Each doc, comment and rule text that names what you changed is still true.
  5. Each gate reader you changed accepts only the shapes it fully understands and refuses all others with an error that names the line.
  6. Reuse: no copy of a helper, format, style or fact the project has.'
ODDDATA='- Add a timing case for paged, background or timed work, or a limit case for text the change cuts or converts, only where that case can fail in use. A card adds no case for each kind of input by default.'
GATEREADER='- A fix to a reader that guards a gate or a check is an allowlist. It accepts only the shapes it fully understands and refuses every other one with an error that names the line. Never fix it by adding support for one more shape.'
TESTKEPT='- Never delete, skip or weaken a test so that a bug passes. When the change removes or redesigns a behaviour, delete or update the tests of the old behaviour in the same diff. Change an existing test for no other cause, unless the issue asks for that test to change or go.'
MEMORYRULE='- Change `CLAUDE.md` or `AGENTS.md`, or a file they link, only to correct text that your change made wrong, or where the issue asks for that change. Never add to them for any other cause: each later session in the project reads them again.'
DOCSRULE='- A change to what a user sees changes its page under `docs/`, or `README.md` or `conveyor/README.md`, in the same
  change.'
# The build prompt cardopen() makes (cardprompt() with the rules of cardrules()), for a card of issue 7, to $T/$CASE/prompt.
selfprompt() {
  fx_in 'r=$(cardrules "{\"title\": \"t\", \"body\": \"\"}") && cardprompt c7 HDR "$r" BRIEF > "$T/$CASE/prompt"'
  [ "$RC" = 0 ] || fail "the build prompt could not be made: $(cat "$T/$CASE/run.out")"
}
# How many times the prompt holds <text> as whole lines, one after another.
promptholds() { # <text>
  local p n=0 w=$'\n'"$1"$'\n'
  p=$'\n'$(cat "$T/$CASE/prompt")$'\n'
  while [[ $p == *"$w"* ]]; do n=$((n + 1)); p=$'\n'${p#*"$w"}; done
  echo "$n"
}

# Bug (#1900): the reviewer checked each change against rules the build and fix sessions were never given (odd data
# and timing cases, gate readers as allowlists, docs in the same change), so first reviews found what the builder could
# have checked. With this project's pack, the build prompt holds the six-point self-check once, the odd-data and
# gate-reader rules, and the project's docs rule.
t_selfcheck() {
  setup "[]"
  cp "$SRC/../.conveyor/card-rules.md" "$R/.conveyor/card-rules.md" || fail "the pack's card rules could not be copied"
  selfprompt
  [ "$(promptholds "$SELFCHECK")" = 1 ] || fail "the build prompt does not hold the six-point self-check once: $(grep -n 'Before you end, read' "$T/$CASE/prompt")"
  [ "$(promptholds "$ODDDATA")" = 1 ] && [ "$(promptholds "$GATEREADER")" = 1 ] \
    || fail "the build prompt does not hold the odd-data and the gate-reader rules once each: $(grep -nE 'Paged, background|guards a gate' "$T/$CASE/prompt")"
  [ "$(promptholds "$DOCSRULE")" = 1 ] || fail "with this project's pack, the build prompt does not hold the docs-in-the-same-change rule: $(grep -n 'what a user sees' "$T/$CASE/prompt")"
  # Bug (#1953): "never weaken an existing test" was only in this project's pack, so cards in other projects never got
  # it; and with it in both, this project read it twice. The core gives it once (t_selfchecknopack shares the core
  # text), and this pack no longer repeats it.
  [ "$(promptholds "$TESTKEPT")" = 1 ] || fail "with this project's pack, the build prompt does not hold the keep-existing-tests rule once: $(grep -n 'weaken' "$T/$CASE/prompt")"
  [ "$(grep -ciF 'weaken' "$T/$CASE/prompt")" = 1 ] || fail "with this project's pack, the build prompt gives the weaken rule more than once: $(grep -n 'weaken' "$T/$CASE/prompt")"
}

# Bug (#1964): a build session wrote its own copy of a helper the project already had (the Board's Done-when items
# drawn as plain text, not with its shared text part), as only one project's pack named reuse, and only for the Board.
# The core rules give the reuse line, so each session that writes a change reads it in any project: the build, a fix,
# a test fix and a fit onto main. The fixture project is the test pack, with card rules of its own, not this one.
REUSE="- Before you write anything, find and use the project's helper, parser, formatter, style or data source for it. Read a fact from its one source. Add one only if none exists, by its siblings."
t_reuserule() {
  local s
  setup "[]"
  [ -s "$R/.conveyor/card-rules.md" ] && ! grep -qF 'DASH_APP' "$R/.conveyor/card-rules.md" \
    || fail "the fixture project is not a project of its own with card rules of its own"
  fx_in 'r=$(cardrules "{\"title\": \"t\", \"body\": \"\"}") && p=$(cardprompt c7 HDR "$r" BRIEF) && d=$T/$CASE \
    && printf "%s" "$p" > "$d/build" && fixprompt "$p" "E1 a finding" > "$d/fix" \
    && testfixprompt "$p" "$d/wt" 1 > "$d/testfix" && rebaseprompt "$p" "$d/wt" "a conflict" abc123 > "$d/fit"'
  [ "$RC" = 0 ] || fail "the session prompts could not be made: $(cat "$T/$CASE/run.out")"
  for s in build fix testfix fit; do
    [ "$(grep -cxF -- "$REUSE" "$T/$CASE/$s")" = 1 ] || fail "the $s session's prompt does not hold the reuse line once: $(grep -n 'by its siblings' "$T/$CASE/$s")"
  done
}

# Bug it catches: the self-check sat in a paragraph the rule Only the Test step runs tests leaves out, or was given
# twice. With the rule on, the build prompt still holds it once, and no test-run paragraph.
t_selfcheckteststep() {
  setup "[]"
  loop control rules teststeponly=on > /dev/null || fail "the rule Only the Test step runs tests could not be set on"
  selfprompt
  [ "$(promptholds "$SELFCHECK")" = 1 ] || fail "with the rule on, the build prompt does not hold the self-check once: $(grep -n 'Before you end, read' "$T/$CASE/prompt")"
  ! grep -qF 'Your own test runs' "$T/$CASE/prompt" || fail "with the rule on, the build prompt still holds a test-run paragraph: $(grep -n 'Your own test runs' "$T/$CASE/prompt")"
}

# Bug it catches: the self-check lived in one project's own rules, so a project with none built without it; and the
# docs rule, whose paths are this project's, reached other projects. A pack with no card-rules.md gets the self-check
# and the two review rules, and not the docs rule.
t_selfchecknopack() {
  setup "[]"
  rm "$R/.conveyor/card-rules.md" || fail "the test pack's card rules could not be removed"
  selfprompt
  [ "$(promptholds "$SELFCHECK")" = 1 ] && [ "$(promptholds "$ODDDATA")" = 1 ] && [ "$(promptholds "$GATEREADER")" = 1 ] && [ "$(promptholds "$TESTKEPT")" = 1 ] \
    || fail "a pack with no card rules of its own does not get the self-check, the two review rules and the keep-existing-tests rule: $(cat "$T/$CASE/prompt")"
  ! grep -qF 'A change to what a user sees' "$T/$CASE/prompt" || fail "a pack with no card rules of its own gets this project's docs rule: $(grep -n 'what a user sees' "$T/$CASE/prompt")"
  # Bug (#1981): no card rule named a project's memory files, so a card added lines to CLAUDE.md or AGENTS.md that
  # every later session in that project read again. The core rules, which reach every project, limit such edits, and
  # still let a card make any change to them that its issue asks for (a removal too, not only an addition).
  [ "$(promptholds "$MEMORYRULE")" = 1 ] || fail "a pack with no card rules of its own does not get the memory-file rule once: $(grep -n 'AGENTS.md' "$T/$CASE/prompt")"
}

# Bug it catches (#2998): the card rules, the card reviewer's prompt and the review wording made every card add an
# empty, missing, stale, two-or-more, limit and timing case, and flagged a missing one, while the only rule on old tests
# was to keep them; so cards grew tests on each round and kept tests of behaviour they removed. Each text now drops that
# mandate, lets a change delete or update obsolete tests, and still flags a changed behaviour with no test.
t_nopermutations() {
  local f m
  setup "[]"
  fx_in 'd=$T/$CASE; cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$d/rules" && printf "%s\n" "$REVIEW" > "$d/review" \
    && (set -- wording review; . "$HERE/commands/wording.sh") > "$d/wording"'
  [ "$RC" = 0 ] || fail "the card rules, the review prompt or the review wording could not be made: $(cat "$T/$CASE/run.out")"
  for f in rules review wording; do
    tr '\n' ' ' < "$T/$CASE/$f" | tr -s ' ' > "$T/$CASE/$f.flat"
    # Each clause of the old mandate, as card-core.md and review.md worded it.
    for m in 'is tested empty, missing, stale and with two or more items' 'gets timing cases' 'needs timing cases' \
      'limit and odd-data cases' 'a change that lacks the cases its kind needs is a finding'; do
      ! grep -qF -- "$m" "$T/$CASE/$f.flat" || fail "the $f text still holds the permutation mandate: $m"
    done
  done
  grep -qF 'delete or update the tests of the old behaviour in the same diff' "$T/$CASE/rules.flat" \
    || fail "the card rules do not let a change delete or update obsolete tests: $(grep -n 'weaken' "$T/$CASE/rules")"
  for f in review wording; do
    grep -qF 'removes or redesigns the behaviour it protected' "$T/$CASE/$f.flat" \
      || fail "the $f text still flags an obsolete test the change deletes: $(grep -n 'weaken' "$T/$CASE/$f")"
    grep -qF 'is not a finding by default' "$T/$CASE/$f.flat" || fail "the $f text still flags a missing permutation case"
  done
  grep -qF 'a changed behaviour with no test' "$T/$CASE/review.flat" && grep -qF 'a changed behaviour with no test that fails without the change is a finding' "$T/$CASE/wording.flat" \
    || fail "a changed behaviour with no test is no longer a finding"
}

# Bug: a card session waited on one command for longer than its saved context lasts (five minutes of silence), so the
# next turn paid for the whole context again; and a run still going was reported as passed. The header a session on
# a CLI other than claude starts with (waittext()) gives the four-minute rule, the background form with an output file and an exit-status file, a wait that
# ends within four minutes and runs on Linux and macOS alike, and says a run that has not ended is never passed.
longwait() { # <the brief a build session was given>
  local h w b c n s seg ok='sleep timeout date stat find sed grep flock'
  h=$(tr '\n' ' ' < "$1")
  grep -qF 'Never wait on one command for more than 4 minutes.' <<<"$h" || fail "the header has no four-minute rule: $h"
  # fixed limit: the brief's own text, which the case looks for word for word
  b='rm -f /tmp/<name>.rc; (timeout 600 <command> > /tmp/<name>.out 2>&1; echo $? > /tmp/<name>.rc) &'
  grep -qF "\`$b\`" <<<"$h" \
    || fail "the header does not show the background run with its output file and its exit-status file: $h"
  grep -qF 'a run with no exit-status file has not ended and is reported as unfinished, never as passed' <<<"$h" \
    || fail "the header does not say an unfinished run is never reported as passed: $h"
  w=$(grep -o '`i=0; while [^`]*`' <<<"$h" | tr -d '`')
  [ -n "$w" ] || fail "the header shows no wait: $h"
  # Each command of the wait is a bash builtin or keyword, or a tool the engine has on both systems (portable.sh, p_tools).
  while IFS= read -r seg; do
    read -r c _ <<<"$seg"
    case $c in ''|while|do|done) continue ;; esac
    [[ $c == *=* ]] || [ "$(type -t "$c")" = builtin ] || [ "$(type -t "$c")" = keyword ] || [[ " $ok " == *" $c "* ]] \
      || fail "the wait runs $c, which is not in the engine's portable command set: $w"
  done < <(sed -E 's/(;|&&|\|\||\bdo\b)/\n/g' <<<"$w")
  ! grep -q 'tail\|--pid' <<<"$w" || fail "the wait uses tail --pid, which macOS does not have: $w"
  # It ends within four minutes when the run does not end, and at once when it has.
  n=$(sed -n 's/.*-lt \([0-9]*\) \].*/\1/p' <<<"$w"); s=$(sed -n 's/.*sleep \([0-9]*\);.*/\1/p' <<<"$w")
  [ -n "$n" ] && [ -n "$s" ] && [ $((n * s)) -le 240 ] || fail "the wait does not end within four minutes: $w"
  echo 0 > "$T/$CASE.rc"
  timeout "$(loadlimit 5)" bash -c "${w//\/tmp\/<name>/$T/$CASE}" || fail "the wait does not end at once when the exit-status file is there: $w"
  # A status file an earlier run left is not read as this run's: started as shown over an old 0, a run still going
  # leaves no exit-status file, and the wait does not end before it does.
  b=${b//<command>/sleep 6} # sleep: a stand-in run still going while the wait is checked; the test never waits for it
  # Half a second is enough: the wait looks at once and then sleeps $s seconds, at least one, before it looks again.
  [ "$s" -ge 1 ] || fail "the wait sleeps under a second between looks: $w"
  # fixed limit: a lower bound (the wait must still run when it ends), under the wait's first pause of $s seconds
  timeout 0.5 bash -c "${b//\/tmp\/<name>/$T/$CASE} ${w//\/tmp\/<name>/$T/$CASE}" && fail "the wait read an earlier run's status: $b $w"
  [ ! -e "$T/$CASE.rc" ] || fail "an earlier run's status file is still there while the run goes on: $b"
}
# Bug (#1980): a claude card session checked a long run every 3 to 4 minutes, each check a new turn that sent its whole
# context again, where the Bash tool's background run wakes the session once, when the command ends. A claude
# session's brief (build and fix alike) tells it to use that run, to wait for its end notice and never to poll, keeps
# the exit-status file rule, and holds no wait loop. That wait is silent, so a command with a 10-minute timeout
# outlived the five-minute prompt cache: every command, the tests the header names too, stays under 4 minutes.
bgwait() { # <the brief a claude session was given>
  local h
  h=$(tr '\n' ' ' < "$1")
  grep -qF 'Never let one command run for more than 4 minutes, in the foreground or in the background.' <<<"$h" && grep -qF 'run_in_background' <<<"$h" \
    && grep -qF 'Then wait for the notice that it ended: never poll it with a wait loop' <<<"$h" || fail "the claude brief $1 does not tell the session to wait for the end notice of the Bash tool's background run: $h"
  ! grep -qF 'every 3 to 4' <<<"$h" && ! grep -qF 'i=0; while' <<<"$h" || fail "the claude brief $1 still tells the session to poll: $h"
  # fixed limit: the brief's own text, which the case looks for word for word
  grep -qF 'Run only the tests your change touches, once, each under `timeout 240`;' <<<"$h" && ! grep -qF 'timeout 600' <<<"$h" \
    || fail "the claude brief $1 lets a command run past the 4-minute bound: $h"
  # fixed limit: the brief's own text, which the case looks for word for word
  grep -qF '`rm -f /tmp/<name>.rc; timeout 240 <command> > /tmp/<name>.out 2>&1; echo $? > /tmp/<name>.rc`' <<<"$h" \
    && grep -qF 'a run with no exit-status file has not ended and is reported as unfinished, never as passed' <<<"$h" \
    || fail "the claude brief $1 lost the exit-status file rule: $h"
}

# Bug (#1980): the per-CLI wait text reached a session on another CLI. A codex or opencode session has no background
# run that wakes it, so its prompt keeps the header's wait loop as it is (checked whole by longwait()); a claude one
# gets the background-run text in its place. The header is made as card() makes it, then given to waittext() as
# session1() gives it, for each CLI.
t_waitcli() {
  local c
  setup "[]"
  fx_in 'header off'
  [ "$RC" = 0 ] || fail "header failed (exit $RC): $(cat "$T/$CASE/run.out")"
  cp "$T/$CASE/run.out" "$T/$CASE/header"
  for c in codex opencode; do
    fx_in 'waittext '"$c"' "$(header off)"'
    cmp -s "$T/$CASE/header" "$T/$CASE/run.out" || fail "waittext $c changed the header: $(diff "$T/$CASE/header" "$T/$CASE/run.out")"
  done
  longwait "$T/$CASE/run.out"
  fx_in 'waittext claude "$(header off)"'
  bgwait "$T/$CASE/run.out"
}

# Bug (#628): a build session ran whole area files and ran failing cases again on a second checkout of HEAD, with sleep
# loops waiting on them, until it hit its time limit; the Test step does both jobs, and no rule told the session so.
# The prompt a build session and a fix session are given holds the three lines that say what to run and what not to.
# The build and fix briefs' headers, both on the claude stub, are checked by bgwait() on the same run.
t_ownruns() {
  local f l
  setup "[$(issue 7 2026-01-01)]"
  echo 'cp "$STUB/brief" "$STUB/brief.$(wc -l < "$STUB/sessions")"; echo "fix$(wc -l < "$STUB/sessions")" >> a.txt' > "$STUB/build"
  printf '%s\n' '[P1] a.txt:1 wrong word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  printf '%s\n' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/review.2"
  # loop: the briefs a real build and fix session are given, header and rules, exist only in a run of the loop.
  loop run --only 7 >/dev/null || fail "run exited non-zero"
  [ -s "$STUB/brief.1" ] && grep -qF '# Reviewer findings: fix these findings' "$STUB/brief.2" \
    || fail "no build brief, or the second session was no fix session: $(cat "$STUB/sessions" 2>&1)"
  for f in "$STUB/brief.1" "$STUB/brief.2"; do
    bgwait "$f"
    for l in '- Run only the cases the change adds or changes, by name: `bash conveyor/conveyor.test.sh <case>`. Also run the existing cases that cover the changed code. For a project with no case runner, run the test file the change touches.' \
      '- Do not run a whole area file, the whole suite, or many files to look for failures. The Test step selects and runs them.' \
      '- Do not run tests on a second checkout of HEAD or main to find out whether a failure was there before. The Test step does that run on main.'; do
      grep -qxF -- "$l" "$f" || fail "the ${f##*/} prompt does not hold the line: $l"
    done
  done
}

# The benchmark's Conveyor arm on the project's rules (bench/swe_arms.sh, swe_pack), on the SWE-bench fixture of
# swebench.test.sh (swe): the host arm conveyor-rules takes the seats Codex builds and Claude reviews, the project's
# judge (on, Codex, always accepting P3) stands, the project keeps other seats for issue 1 (cards), and the pack maps
# x.py, which the task's issue names, and nomatch/* to area rule files.
swerulesarm() {
  swe
  jq -c '.judgeOn = true | .judgeAlways = ["P3"] | .judge = {cli: "codex", model: "x"} | .cards = {"1": {builder: {model: "m", effort: "low"}, reviewer: {model: "x"}}}' \
    "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json" \
    && jq '.seats = {model: {cli: "codex", model: "x"}, reviewer: {cli: "claude", model: "m"}} | .rules = "project" | .label = "Conveyor, project rules"' \
      "$SWE_FX/arms/conveyor.json" > "$SWE_FX/arms/conveyor-rules.json" \
    && mkdir -p "$R/rules" && echo AREA-RULE-X > "$R/rules/x.md" && echo AREA-RULE-OTHER > "$R/rules/other.md" \
    && tune '.areas = {"x.py": "rules/x.md", "nomatch/*": "rules/other.md"}' || fail "the arm, the control record or the area rules were not set"
}

# Bug: the benchmark's card did not get what the arm chose. Its sandbox kept the project's per-issue seats (cards), and
# every task is issue 1 there, so a project's cards["1"] changed the arm's builder and reviewer; and its pack held no
# project card rules or area rules, so an arm could not run a card on the rules the project's own cards get. The card
# in the container sees the engine version asked for, the arm's seats, the arm's review policy over the project's, no
# per-issue seats, and the rules cardrules() gives it there: the core rules, the project's card rules and the area rule
# its issue names. Bug: a saved arm could not turn the judge off or set the finding priorities, so the host's always
# stood, and its own judgeAlways list did not replace the host's ["P3"]. The arm is a saved one (the Board's form),
# Claude builds at high effort and Codex reviews, on the project's rules, with the judge off, P3 findings off and
# "style" the judge's one always-accepted kind; P2, which it leaves out, is the project's. Bug (#703): the arm was
# refused when an area rule file was missing that no card of the run reads; the pack also maps gone/* to a file that
# is not there, a path neither the preflight task nor the task run names, so the run goes on and its pack maps no
# area to that file. Bug (#702): with P3 off the task's issue, which has no priority label and so is P3, was kept off
# the queue and no card ran (the fake engine runs the real dry pick).
t_swerules() {
  swerulesarm; local out r id
  tune '.areas["gone/*"] = "rules/gone.md"' || fail "the absent area rule was not mapped"
  id=$(loop bench swe arms save 'Project rules' '{"kind":"conveyor","seats":{"model":{"cli":"claude","model":"m","effort":"high"},"reviewer":{"cli":"codex","model":"x"}},"rules":"project","policy":{"judgeOn":false,"judgeAlways":["style"],"P3":false}}' 2>&1) \
    || fail "the arm was not saved: $id"
  out=$(loop bench swe 1 --arm "$id" --engine v1.0.0 2>&1) || fail "the run failed: $out"
  [ -s "$SWE_FX/log" ] && ! grep -v '^A ' "$SWE_FX/log" || fail "the card did not run on the engine version asked for: $(cat "$SWE_FX/log")"
  jq -e '.model == {cli: "claude", model: "m", effort: "high"} and .reviewer == {cli: "codex", model: "x"} and .cards == {}
    and .judgeOn == false and .rules.P3 == false and .rules.P2 == true and .judgeAlways == ["style"] and .judge.cli == "codex" and .judge.model == "x"' "$SWE_FX/control.seen" > /dev/null \
    || fail "the card's control record does not hold the arm's seats and its review policy over the project's, or holds the project's cards: $(cat "$SWE_FX/control.seen")"
  r=$(cat "$SWE_FX/rules.seen")
  [[ $r == "$(cat "$SRC/rules/card-core.md")"* ]] && [[ $r == *PACK-CARD-RULE* ]] && [[ $r == *AREA-RULE-X* ]] && [[ $r != *AREA-RULE-OTHER* ]] \
    || fail "the card's rules are not the core rules, the project's card rules and the area rule of x.py alone: $r"
  jq -e '.areas | keys == ["x.py"]' "$SWE_FX/pack.seen" > /dev/null || fail "the card's pack maps an area its task does not name: $(jq -c .areas "$SWE_FX/pack.seen")"
  # With P3 off, the task's issue is labelled the least urgent priority whose rule is on, P2 (#1435: a P0 passed too).
  [ "$(jq -c .labels "$SWE_FX/issue.seen" 2>&1)" = '[{"name":"P2"}]' ] || fail "the task's issue is not labelled P2, the least urgent priority still on: $(cat "$SWE_FX/issue.seen")"
}

# The benchmark's fix and testFix seats (the repairs of review findings and of failed tests). Bugs: a saved arm took a
# review model for a repair seat, which runs the builder's sessions; the card in the container got the project's
# repair seats, not the arm's; a fix seat on Codex, with every other seat on Claude, had no Codex login there; and an
# earlier engine, whose control record knows no such seat (the fixture's v1.0.0), ran the arm, its card passing the
# seats over unread and repairing on the builder, with nobody told.
t_swefixseats() {
  swe; local out id
  tune '.models.allowed["codex-builder"] = ["xb"]' || fail "the Codex builder model was not allowed"
  out=$(loop bench swe arms save 'Review model fixes' '{"kind":"conveyor","seats":{"fix":{"cli":"codex","model":"x"}}}' 2>&1) \
    && fail "a review model was saved as the fix seat: $out"
  [[ $out == *'the project does not allow "x" on codex for the fix seat'* ]] || fail "the review model was not refused for the fix seat: $out"
  id=$(loop bench swe arms save 'Codex fixes' '{"kind":"conveyor","seats":{"model":{"cli":"claude","model":"m"},"reviewer":{"cli":"claude","model":"claude-sonnet-5-5"},"fix":{"cli":"codex","model":"xb","effort":"high"},"testFix":{"cli":"claude","model":"m","effort":"low"}},"policy":{"judgeOn":false}}' 2>&1) \
    || fail "the arm was not saved: $id"
  out=$(loop bench swe 1 --arm "$id" --engine v1.0.0 2>&1) && fail "an engine with no fix or testFix seat ran the arm: $out"
  [[ $out == *"the card's fix and testFix seat is set (by the arm or the project), and the engine version it runs on has no such seat"* ]] \
    || fail "the earlier engine's refusal does not say why: $out"
  [ ! -e "$SWE_FX/log" ] || fail "a card ran on the engine with no repair seats: $(cat "$SWE_FX/log")"
  out=$(loop bench swe 1 --arm "$id" 2>&1) || fail "the run on main's engine failed: $out"
  jq -e '.fix == {cli: "codex", model: "xb", effort: "high"} and .testFix == {cli: "claude", model: "m", effort: "low"}' "$SWE_FX/control.seen" > /dev/null \
    || fail "the card's control record does not hold the arm's repair seats: $(jq -c '{fix, testFix}' "$SWE_FX/control.seen")"
  [ "$(cat "$SWE_FX/codex.seen" 2>/dev/null)" = CODEX-LOGIN ] || fail "the container of an arm whose fix seat is on Codex had no Codex login"
}

# An arm whose policy turns off every level the task's issue can have would start a loop that never picks its card;
# it is refused, and says why.
t_swepolicyoff() {
  swe; local out
  jq '.policy = {P0: false, P1: false, P2: false, P3: false}' "$SWE_FX/arms/conveyor.json" > "$SWE_FX/arms/conveyor-off.json" || fail "the arm was not made"
  out=$(loop bench swe 1 --arm conveyor-off 2>&1) && fail "the run started with every priority off: $out"
  grep -qF "the arm's policy turns off every priority the task's issue can have, so its card would never be picked" <<<"$out" \
    || fail "the run was not refused for its policy: $out"
  [ ! -e "$SWE_FX/log" ] || fail "a card ran with every priority off: $(cat "$SWE_FX/log")"
}

# Bug: an arm that takes the project's rules ran with one of them missing, so its cards built on fewer rules than the
# arm says. The run is refused, and says which file is missing.
t_sweruleless() {
  swerulesarm; local out
  rm "$R/rules/x.md"
  out=$(loop bench swe 1 --arm conveyor-rules 2>&1) && fail "the run started with an area rule file missing: $out"
  grep -qF "the arm conveyor-rules cannot run: its preflight failed: the arm takes the project's rules, and the area rule file rules/x.md its pack maps to x.py is missing" <<<"$out" \
    || fail "the run was not refused for the missing area rule file: $out"
  [ ! -e "$SWE_FX/log" ] || fail "a card ran with the area rule file missing: $(cat "$SWE_FX/log")"
}
