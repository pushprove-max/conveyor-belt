#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the lint check's review and landing gates (lintgate(), conveyor/lib/lint.sh): the read-only check and
# put-back (lintrun), their fix sessions, their blocks and the lint line in a card's run, and the rule Lint check.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lintgate.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codelink.sh"
# A page of the repository says <text> (lines joined, spaces folded). Each case file that calls it defines its own, named after the file: the bug check puts only the card's test files on main's code, where a helper in lib.sh is missing, and the runner sources the case files into one shell, where one name cannot be defined twice.
pagesays_lintgate() { tr '\n' ' ' < "$SRC/../$1" | tr -s ' ' | grep -qF -- "$2" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <what the run showed>
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The engine as the loop loads it, in a shell of main, <commands> run there: output in run.out, exit in RC (fx_in).
# Card c7's worktree, $FXWT, is made by fx_wt.

# Bug: the read-only check refuses a staged change (a modified, an added and a deleted file) though the linter writes
# nothing, as a check of the worktree against HEAD would. It passes, and the linter read the changed files.
# Bug: the lint line of a run whose change changed a command's trigger (its config) does not say the tools ran as
# installed, so a pass reads as the change's own config passing.
t_lintgatestaged() {
  gatesetup '[]'
  tune '.lint.commands[0].triggers = [".lintrc"]'
  # The empty folder: git cannot stage it, so it is no file that fails the check.
  fx_wt 'echo two >> a.txt && echo new > n.txt && git rm -q d.txt && echo new > .lintrc && mkdir empty' d.txt gone .lintrc old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/o"; rc=$?; echo "rc=$rc"; lintline c7 7 "$T/$CASE/o" $rc review'
  grep -qx 'rc=0' "$T/$CASE/run.out" && [ "$(cat "$STUB/lint-args")" = 'run a.txt n.txt' ] \
    || fail "the staged change did not pass the read-only check, or the linter did not read it: $(cat "$T/$CASE/run.out") $(cat "$STUB/lint-args" 2>&1)"
  [ "$(st 'select(.step == "lint") | [.result, .lint.asInstalled, (.reason | endswith("; tools ran as installed"))] | tojson')" = '["pass",true,true]' ] \
    || fail "the lint line does not say the tools ran as installed: $(st 'select(.step == "lint")')"
  recok "$ST/cards.jsonl" "lintline"
}
# R227. Bug it catches: line() keeps 1500 characters of a reason, and lintline() put each command's whole text before
# its result, so with long commands the last results and "tools ran as installed" were cut out of the card's history.
# Twelve commands of 303 characters each, all passed with a trigger changed: the reason holds all twelve results and
# ends with the note, each command's text cut to fit.
t_lintlinelong() {
  setup '[]'
  jq -cn 'range(1; 13) as $n | {n: $n, run: ("bash lint-\($n).sh " + ("x" * 290)), result: "pass", sec: 1, reported: [], triggered: true}' > "$T/$CASE/o"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'LINT_WHY=; lintline c7 7 "$T/$CASE/o" 0 review'
  [ "$(st 'select(.step == "lint") | [([.reason | scan(": pass, 1 s")] | length), (.reason | endswith("; tools ran as installed")), (.reason | test("lint command 12 \\(bash lint-12\\.sh x+…\\)"))] | tojson')" = '[12,true,true]' ] \
    || fail "with twelve lint commands of 303 characters, the lint line's reason lost a result or the as-installed note: $(st 'select(.step == "lint") | .reason') $(cat "$T/$CASE/run.out")"
}
# Bug: a command whose tool is missing (skipped) and whose trigger the change changed makes the lint line say the
# tools ran as installed, though no tool ran. Bug (#1435): the case called lintrun() and lintline() rather than the gate,
# and passed with an empty reason; it runs lintgate(), and the reason names the skipped command.
t_lintgateskiptrigger() {
  gatesetup '[]' 'echo "lint: missing shellcheck"; exit 127'
  tune '.lint.commands[0].triggers = [".lintrc"]'
  fx_wt 'echo two >> a.txt && echo new > .lintrc' .lintrc old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  grep -qx 'rc=0' "$T/$CASE/run.out" || fail "the skipped command did not let the gate go on: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "lint") | [.lint.commands[0].result, .lint.asInstalled, (.reason | contains("tools ran as installed")), (.reason | test("^lint command 1 \\(.+\\): skipped: missing shellcheck, "))] | tojson')" = '["skipped: missing shellcheck",false,false,true]' ] \
    || fail "the lint line of a skipped command says the tools ran as installed, or its reason does not name the skipped command: $(st 'select(.step == "lint")')"
}

# Bugs: a lint command that writes a tracked file, adds a file git neither tracks nor ignores, or changes the index
# passes the gate, or leaves what it did in the card's change. Each is an execution error, and the worktree and index
# are put back as they were (the staged change, its deleted file still deleted, its added file still added).
t_lintgatewrites() {
  local cmd before
  gatesetup '[]'
  fx_wt 'echo two >> a.txt && echo new > n.txt && git rm -q d.txt' d.txt gone
  # Bug (R267): the put-back deleted the empty folders that were in the worktree before the lint ran (its git clean -d).
  mkdir -p "$FXWT/empty/inner" || fail "the empty folders could not be made"
  before=$(git -C "$FXWT" write-tree)
  # The index commands unset GIT_INDEX_FILE (the gate's copy of the index) to reach the worktree's own.
  for cmd in 'echo spoiled >> a.txt' 'chmod +x a.txt' 'echo x > stray.txt; mkdir -p dir && echo y > dir/f.txt' 'rm n.txt' \
    'env -u GIT_INDEX_FILE git rm -q --cached a.txt' 'echo z > added.txt; env -u GIT_INDEX_FILE git add added.txt'; do
    tune --arg r "$cmd; bash $STUB/lint {files}" '.lint.commands[0].run = $r'
    # shellcheck disable=SC2016 # expanded in fx_in's shell
    fx_in 'lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/o"; echo "rc=$?"; echo "why=$LINT_WHY"'
    grep -qx 'rc=2' "$T/$CASE/run.out" && grep -qx 'why=a lint command changed the worktree or its index; the engine put both back as they were' "$T/$CASE/run.out" \
      || fail "'$cmd' was no execution error put back: $(cat "$T/$CASE/run.out")"
    [ "$(git -C "$FXWT" write-tree)" = "$before" ] && git -C "$FXWT" diff --quiet && [ -z "$(git -C "$FXWT" ls-files -o --exclude-standard)" ] \
      && [ "$(cat "$FXWT/a.txt")" = "$(printf 'one\ntwo')" ] && [ ! -x "$FXWT/a.txt" ] && [ -f "$FXWT/n.txt" ] && [ ! -e "$FXWT/d.txt" ] \
      || fail "after '$cmd' the worktree or index is not as before: $(git -C "$FXWT" status --porcelain)"
    [ -d "$FXWT/empty/inner" ] && [ ! -e "$FXWT/dir" ] || fail "after '$cmd' the put-back deleted the empty folders empty/inner that were there before, or left the folder dir the command made"
  done
}

# Bug: a lint command that runs past its time limit is ended and counted, but what it wrote before it was ended stays
# in the card's change. It is an execution error, and the worktree is put back as it was.
t_lintgateover() {
  local before
  gatesetup '[]' 'echo spoiled >> a.txt; exec sleep 30' # sleep: ended by the 1-second limit; nothing waits for it
  fx_wt 'echo two >> a.txt' b.txt base
  before=$(git -C "$FXWT" write-tree)
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'LINT_LIMIT=1; at=$SECONDS; lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/o"; echo "rc=$?"; echo "sec=$((SECONDS - at))"'
  grep -qx 'rc=2' "$T/$CASE/run.out" && [ "$(git -C "$FXWT" write-tree)" = "$before" ] && git -C "$FXWT" diff --quiet \
    && [ "$(cat "$FXWT/a.txt")" = "$(printf 'one\ntwo')" ] || fail "the run over its limit was no execution error put back: $(cat "$T/$CASE/run.out"; git -C "$FXWT" diff)"
  # Bug: the gate waits for the command to end on its own (sleep 30 ends with exit 0, and the write alone makes rc 2).
  # The command is ended at its limit, and its result says so.
  [ "$(jq -r .why "$T/$CASE/o")" = 'it ran over its time limit of 1 seconds' ] && [ "$(sed -n 's/^sec=//p' "$T/$CASE/run.out")" -lt "$(loadlimit 20 30)" ] \
    || fail "the command was not ended at its time limit (limit: 20 s times the load factor $CASE_LOAD, under the command's 30 s): $(cat "$T/$CASE/o" "$T/$CASE/run.out")"
}

# Bug: a lint command that cannot start, as its test slots cannot be made, leaves no result (its seconds unset, so the
# record is dropped) and the gate passes. It is an execution error that names the command and why.
t_lintgatenoslot() {
  local host=$XDG_CONFIG_HOME/conveyor/host.json
  gatesetup '[]'
  fx_wt 'echo two >> a.txt' b.txt base
  mkdir -p "${host%/*}" && echo '{"testSlotsDir": "/dev/null/slots"}' > "$host" || fail "the host file"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/o"; echo "rc=$?"; echo "why=$LINT_WHY"'
  rm -f "$host"
  grep -qx 'rc=2' "$T/$CASE/run.out" && grep -q '^why=lint command 1 (.*): it exited 126: conveyor: the test slots folder /dev/null/slots cannot be made' "$T/$CASE/run.out" \
    && [ ! -e "$STUB/lint-args" ] || fail "a command that could not start was no execution error: $(cat "$T/$CASE/run.out")"
}

# Bug: a worktree with an edit that is not staged goes to the linter, and the put-back after it deletes the edit. It is
# an execution error before any command runs, and the edit is still there.
t_lintgateunstaged() {
  gatesetup '[]'
  fx_wt 'echo two >> a.txt' b.txt base
  echo three >> "$FXWT/a.txt"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintrun "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" c7 "$T/$CASE/o"; echo "rc=$?"; echo "why=$LINT_WHY"'
  grep -qx 'rc=2' "$T/$CASE/run.out" && grep -q '^why=the worktree differs from its staged change' "$T/$CASE/run.out" && [ ! -e "$STUB/lint-args" ] \
    && [ "$(cat "$FXWT/a.txt")" = "$(printf 'one\ntwo\nthree')" ] || fail "the unstaged edit was linted or lost: $(cat "$T/$CASE/run.out"; cat "$FXWT/a.txt")"
}

# Bug: a finding that a Done-when or project-check fix session (run by donewhen.sh checked() after the landing gate's lint fix)
# adds counts as one the lint fix left, so the next landing gate blocks the card. lfix is the lint fix's own change:
# the next landing gate gives the changed change one new fix session. donewhen.sh checked() is stubbed as such a fix session.
t_lintgatemergeagain() {
  gatesetup '[]'
  fx_wt 'echo BAD >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'session() { echo lintfix >> "$STUB/did"; (cd "$1" && sed -i "/BAD/d" a.txt && echo fixed >> a.txt); echo "{}"; }
    checked() { [ -e "$STUB/checkfix" ] || { : > "$STUB/checkfix"; echo "BAD from the check fix" >> "$3/a.txt"; }; }
    lfix=""; lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc1=$?"
    lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc2=$?"'
  [ "$(grep '^rc' "$T/$CASE/run.out" | paste -sd' ')" = 'rc1=2 rc2=2' ] && [ "$(did)" = 'lintfix lintfix' ] && [ -z "$(st 'select(.step == "blocked")')" ] \
    || fail "the check fix's finding did not get a new lint fix at the next landing gate: $(cat "$T/$CASE/run.out"); $(did); $(st 'select(.step == "blocked") | .reason')"
}

# Card c7 changes line 1 of b.txt and its landing gate's lint passes; then main changes <file> (a line far below in
# b.txt, or c.txt, no file of the card's), the change is fitted onto main as settle() fits it, and the gate runs again.
# With <red run>: before the second gate, the stub linter also finds the card's line `card` (as a linter whose config
# main changed would, a config no trigger names), and <red run> (in fx_in's shell) is the lint run that finds it so, or the step one calls on it. The
# lint fix session is a stub that notes `lintfix` in $STUB/did.
gaterefit() { # <file main changes> [<red run>]
  local red=''
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  [ -z "${2:-}" ] || red='echo red > "$STUB/red"; '$2
  gatesetup '[]'
  [ -z "${2:-}" ] || printf '%s\n' 'echo "run $*" >> "$STUB/lint-args"; r=0' \
    'for f; do n=0; while IFS= read -r l; do n=$((n + 1)); [[ $l != *BAD* && $l:$(cat "$STUB/red" 2>/dev/null) != card:red ]] || { echo "$f:$n: E1 a bad word"; r=1; }; done < "$f"; done; exit $r' \
    > "$STUB/lint" || fail "the stub linter"
  fx_wt 'sed -i "1s/.*/card/" b.txt' b.txt "$(seq 10)" c.txt c
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'session() { echo lintfix >> "$STUB/did"; echo "{}"; }; checked() { :; }
    lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc1=$?"
    echo main >> "$R/'"$1"'" && git -C "$R" commit -qam "main moves" && git -C "$FXWT" diff --cached --binary > "$FXWT.p" \
      && git -C "$FXWT" reset -q --hard main && git -C "$FXWT" apply --index "$FXWT.p" || exit 3
    '"$red"'
    lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc2=$?"'
  [ -n "${2:-}" ] || [ "$(grep '^rc' "$T/$CASE/run.out" | paste -sd' ')" = 'rc1=0 rc2=0' ] || fail "the landing gate did not pass twice: $(cat "$T/$CASE/run.out")"
}
# A lint run after the landing gate's pass (<red run>, gaterefit) found the card's change red, on a main that changed
# none of its files: the gate runs lint again and sends the finding to its fix session, the earlier pass not standing.
gateredagain() { # <red run>
  gaterefit c.txt "$1"
  [ "$(grep '^rc' "$T/$CASE/run.out" | paste -sd' ')" = 'rc1=0 rc2=2' ] && [ "$(did)" = lintfix ] \
    && ! grep -q 'so that pass stands' "$T/$CASE/run.out" && [ "$(st 'select(.step == "lint" and .lint.gate == "land") | .result' | paste -sd,)" = 'pass,findings' ] \
    || fail "after '$1' found the change red, the landing gate's earlier pass stood: $(cat "$T/$CASE/run.out"); $(did); $(st 'select(.step == "lint") | .reason')"
}
# Bug (batchmovedlint, #1164): the card that runs a batch left it for its lint on main as it moved (lintleave()), and
# its landing gate let its earlier pass stand, so it landed with the finding.
t_lintgateleaveagain() { gateredagain 'lintleave c7 "$FXWT" c7'; }
# Bug it catches: the same for a card the batch took, which leaves it by unbatch.
t_lintgatetakenagain() { gateredagain 'lintleave c8 "$CARDS/c8" c7'; }
# Bug it catches: the same for the gate for a waiting card (lintwait()) that found the change red.
t_lintgatewaitagain() { gateredagain 'lintwait c7 7 "$FXWT"'; }
# Bug (#1148): a card fitted onto a main that changed none of its files ran its lint again at each fit, 2 to 3 minutes,
# while other cards landed. The second gate runs no lint command and writes no lint line: the first pass is the card's.
t_lintgatestands() {
  gaterefit c.txt
  [ "$(grep -c '^run ' "$STUB/lint-args")" = 1 ] && [ "$(st 'select(.step == "lint") | "\(.result) \(.lint.gate)"' | paste -sd,)" = 'pass land' ] \
    && grep -q 'main changed none of its files that lint reads, nor the lint settings, since its lint passed, so that pass stands' "$T/$CASE/run.out" \
    || fail "lint ran again on a main that changed none of the card's files: $(cat "$STUB/lint-args"); $(st 'select(.step == "lint") | .reason')"
}
# Bug (R271): a card that changes a trigger (it tightens the linter's config) has its lint run on every file the command
# reads, not on its own files alone; but its pass stood on a main that added such a file, as main changed none of the
# card's files and no trigger. Fitted onto that main, the pass does not stand.
t_lintgatetriggerfile() {
  gatesetup '[]'
  tune '.lint.commands[0].triggers = [".lintrc"]'
  fx_wt 'echo tight > .lintrc' .lintrc old a.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'packget lint l && lintpassed "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" "$l" || exit 3
    echo "BAD new" > "$R/new.txt" && git -C "$R" add new.txt && git -C "$R" commit -qm "main adds a file" && git -C "$FXWT" diff --cached --binary > "$FXWT.p" \
      && git -C "$FXWT" reset -q --hard main && git -C "$FXWT" apply --index "$FXWT.p" || exit 4
    lintstands "$FXWT" "$l"; echo "stands=$?"'
  grep -qx 'stands=1' "$T/$CASE/run.out" \
    || fail "the lint pass of a card that changed the trigger .lintrc stood on a main that added new.txt, a file the command reads (3: no pass kept, 4: no refit): rc $RC, $(cat "$T/$CASE/run.out")"
}
# Card c7 changes line 1 of b.txt (main holds b.txt and the trigger .lintrc) and passes lintgate() at the review gate;
# then <between> runs in fx_in's shell (`refit <file>`: main commits a line to <file>, the change is fitted onto it as
# settle() does) and the landing gate runs.
reviewland() { # <between>
  gatesetup '[]'
  tune '.lint.commands[0].triggers = [".lintrc"]'
  fx_wt 'sed -i "1s/.*/card/" b.txt' b.txt "$(seq 10)" .lintrc old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'refit() { echo main >> "$R/$1" && git -C "$R" commit -qam "main moves" && git -C "$FXWT" diff --cached --binary > "$FXWT.p" \
      && git -C "$FXWT" reset -q --hard main && git -C "$FXWT" apply --index "$FXWT.p" || exit 3; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc1=$?"
    '"$1"'
    lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc2=$?"'
  [ "$(grep '^rc' "$T/$CASE/run.out" | paste -sd' ')" = 'rc1=0 rc2=0' ] || fail "the gates did not pass with '$1' (3: no refit): rc $RC, $(cat "$T/$CASE/run.out")"
}
# Bug (#2568): only the landing gate kept its pass, so a card that passed lint at the review gate and review unchanged
# ran its whole lint again at the landing gate on the same tree. The landing gate runs no command and writes no lint line.
t_lintgatereviewstands() {
  reviewland ':'
  [ "$(grep -c '^run ' "$STUB/lint-args")" = 1 ] && [ "$(st 'select(.step == "lint") | .lint.gate' | paste -sd,)" = review ] \
    && grep -q 'so that pass stands' "$T/$CASE/run.out" || fail "the landing gate ran lint again on the tree the review gate passed: $(cat "$STUB/lint-args"); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the review gate's pass stood at the landing gate after <between> changed what lint reads (the staged
# change, main's b.txt, the trigger .lintrc), so the card landed with a tree lint never checked. Lint runs again there.
reviewlandagain() { # <between>
  reviewland "$1"
  [ "$(grep -c '^run ' "$STUB/lint-args")" = 2 ] && [ "$(st 'select(.step == "lint") | .lint.gate' | paste -sd,)" = review,land ] \
    && ! grep -q 'so that pass stands' "$T/$CASE/run.out" || fail "the review gate's pass stood at the landing gate after '$1': $(cat "$STUB/lint-args"); $(cat "$T/$CASE/run.out")"
}
t_lintgatereviewstaged() { reviewlandagain 'echo staged >> "$FXWT/b.txt" && git -C "$FXWT" add -A'; }
t_lintgatereviewmain() { reviewlandagain 'refit b.txt'; }
t_lintgatereviewtrigger() { reviewlandagain 'refit .lintrc'; }
# Bug: with the command's files and triggers in one pathspec, an :(exclude) of its files (the linter's own script, as
# this repository's pack has) hid that trigger, so the pass of a card that changed another trigger stood on a main that
# changed the linter. Fitted onto that main, the pass does not stand.
t_lintgatetriggerexclude() {
  gatesetup '[]'
  tune '.lint.commands[0].triggers = [".lintrc", "lint.txt"] | .lint.commands[0].files = ["*.txt", ":(exclude)lint.txt"]'
  fx_wt 'echo tight > .lintrc' .lintrc old lint.txt old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'packget lint l && lintpassed "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" "$l" || exit 3
    echo new > "$R/lint.txt" && git -C "$R" commit -qam "main changes the linter" && git -C "$FXWT" diff --cached --binary > "$FXWT.p" \
      && git -C "$FXWT" reset -q --hard main && git -C "$FXWT" apply --index "$FXWT.p" || exit 4
    lintstands "$FXWT" "$l"; echo "stands=$?"'
  grep -qx 'stands=1' "$T/$CASE/run.out" \
    || fail "the lint pass of a card that changed the trigger .lintrc stood on a main that changed the trigger lint.txt, which the command's files exclude (3: no pass kept, 4: no refit): rc $RC, $(cat "$T/$CASE/run.out")"
}
# Bug (R420): the pages said lint runs before each review, but the review gate does not run on the change the landing
# gate's lint fix left (lintgate's lfix) while no other session changes it. Each page that says when lint runs names that
# exception and its condition. Text check: a doc page has no behaviour to run.
# Bug: the check matched the exception's subject and reason apart, and missed the pages' second account of it and the
# sentence on when the gate comes back, so a page that said the review gate does run on that change (`has a lint gate`,
# `does run`), or stays off after another session's change, still passed. It also missed README's `with no gate run
# after it` on the fix session. Each statement is matched on its own clause, with its `no` or `not` in the pattern, so a
# page that turns one round fails; a wording that keeps the rule (`has a lint gate` for `has its lint gate`) passes.
# Bug: the exception's clause on each page did not name the gate whose lint fix it is, so a page that put the fix at the
# review gate still passed. Each such clause now holds `landing gate` before it.
t_lintgatedocs() {
  local e p s d
  for e in 'docs/cards.md|after a fix of lint findings at the landing gate, the review of the change (that|the) (lint )?fix left (has|gets) no lint gate' \
    'docs/cards.md|because the landing gate checks' \
    'docs/cards.md|another session changes it( again)?, the next review (has|gets) (a|an|the|its) lint gate' \
    'docs/cards.md|gate before (that|this|the) review does not run( again)? on the (fixed )?change' \
    'docs/configuration.md|fix of lint findings at the landing gate left: while no other session changes it, no lint command runs before (that|this|the) review' \
    'docs/configuration.md|because the landing gate checks' \
    'conveyor/README.md|the landing gate'\''s lint fix left: while no other session changes it, it has no (review |lint )?gate' \
    'conveyor/README.md|because the landing gate checks' \
    'conveyor/README.md|reply is, with no ([a-z]+ )?gate runs? after it' \
    'conveyor/README.md|review gate of (that|this|the) pass does not run on the change the fix left'; do
    p=${e%%|*} s=${e#*|}
    d=$(tr '\n' ' ' < "$SRC/../$p" | tr -s ' ')
    grep -qiE -- "$s" <<<"$d" \
      || fail "$p does not say that the review of the change the landing gate's lint fix left has no lint gate until another session changes it; no match for: $s"
  done
}
# Bug it catches: a lint pass standing on a main that changed one of the card's files. Lint runs again, as before.
t_lintgatefileagain() {
  gaterefit b.txt
  [ "$(grep -c '^run ' "$STUB/lint-args")" = 2 ] && [ "$(st 'select(.step == "lint") | .result' | paste -sd,)" = 'pass,pass' ] \
    || fail "lint did not run again on a main that changed the card's file: $(cat "$STUB/lint-args"); $(st 'select(.step == "lint") | .reason')"
}

# Bug: a finding left after the review gate's fix session goes to the review, or lands. The gate blocks the card after
# its one fix session.
t_lintgateleft() {
  gatesetup '[]'
  fx_wt 'echo BAD >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'session() { echo lintfix >> "$STUB/did"; echo "still BAD" >> "$1/a.txt"; echo "{}"; }; checked() { :; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  grep -qx 'rc=1' "$T/$CASE/run.out" && [ "$(did)" = lintfix ] \
    && [ "$(st 'select(.step == "blocked") | .reason' | head -n 1)" = 'lint: 2 findings left after its fix session; nothing landed' ] \
    || fail "the finding left did not block the card after one fix session: $(cat "$T/$CASE/run.out"); $(did); $(st 'select(.step == "blocked") | .reason')"
  # Bug (#1366): the lint line gave the count of a command's findings, never the findings, so the Board could not list them.
  [ "$(st 'select(.step == "lint") | [.lint.commands[0].reported[] | [.file, .line, .text]] | tojson' | head -n 1)" = '[["a.txt",2,"E1 a bad word"]]' ] \
    || fail "the first lint line does not carry its finding: $(st 'select(.step == "lint") | .lint.commands')"
}

# Bug (#1368): the lint line kept the first 20 findings of a command and cut each text at 300 characters, so the Board's
# chip counted 21 findings and its row listed 20, with a long message cut. The line carries every finding whole.
t_lintlineall() {
  setup '[]'
  FXWT=$T/$CASE/cards/c7
  jq -cn '{n: 1, run: "x", result: "findings", sec: 0, triggered: false,
    reported: ([range(21)] | map({file: "a.txt", line: ., text: ("E\(.) " + ("w" * 400))}))}' > "$T/$CASE/o"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'LINT_WHY=""; lintline c7 7 "$T/$CASE/o" 1 review'
  [ "$(st 'select(.step == "lint") | .lint.commands[0] | [.findings, (.reported | length), (.reported[20].text | length)] | tojson' | head -n 1)" = '[21,21,404]' ] \
    || fail "the lint line dropped findings after the 20th or cut a text: $(cat "$T/$CASE/run.out") $(st 'select(.step == "lint") | .lint.commands[0] | [.findings, (.reported | length)]')"
}

# Bug: a lint command that fails to run (exit 2) at the gate is taken as findings and sent to a fix session, or as a
# pass. It blocks the card, naming the command, with no fix session.
t_lintgateerror() {
  gatesetup '[]' 'echo "lint: config broken"; exit 2'
  fx_wt 'echo two >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'session() { echo lintfix >> "$STUB/did"; echo "{}"; }; lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  grep -qx 'rc=1' "$T/$CASE/run.out" && [ -z "$(did)" ] \
    && st 'select(.step == "blocked") | .reason' | grep -qF 'lint: an execution error, so nothing landed: lint command 1 (echo "lint: config broken"; exit 2): it exited 2: lint: config broken' \
    || fail "the execution error did not block the card with no fix session: $(cat "$T/$CASE/run.out"); $(did); $(st 'select(.step == "blocked") | .reason')"
  # Bug (#1366): the lint line's command gave its result, error, but not why, so the Board's row for it said nothing more.
  [ "$(st 'select(.step == "lint") | .lint.commands[0] | [.result, .why] | tojson')" = '["error","it exited 2: lint: config broken"]' ] \
    || fail "the lint line's command does not carry its error: $(st 'select(.step == "lint") | .lint.commands')"
}

# Bug: a lint tool that is not installed blocks the card or is left out of its record. The gate lets the card go on,
# its lint line saying the command was skipped and why.
t_lintgateskip() {
  gatesetup '[]' 'echo "lint: missing shellcheck"; exit 127'
  fx_wt 'echo two >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  grep -qx 'rc=0' "$T/$CASE/run.out" && [ "$(st 'select(.step == "lint") | .lint.commands[0].result')" = 'skipped: missing shellcheck' ] \
    && st 'select(.step == "lint") | .reason' | grep -qF 'lint command 1 (echo "lint: missing shellcheck"; exit 127): skipped: missing shellcheck' \
    || fail "the missing tool did not let the gate go on with a skipped lint line: $(cat "$T/$CASE/run.out"); $(st 'select(.step | IN("lint", "blocked")) | .reason')"
}

# Bug: with the rule Lint check off, the gate still runs the pack's lint commands. None runs, the brief has no # Lint
# section, and no lint line is written.
t_lintgateoff() {
  gatesetup '[]'
  fx_wt 'echo BAD >> a.txt' b.txt base
  jq '.rules.lint = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the rule off"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"; echo "brief=$(lintbrief)"'
  grep -qx 'rc=0' "$T/$CASE/run.out" && grep -qx 'brief=' "$T/$CASE/run.out" && [ ! -e "$STUB/lint-args" ] && [ -z "$(st 'select(.step == "lint")' 2>/dev/null)" ] \
    || fail "a lint command, lint line or # Lint section with the rule off: $(cat "$T/$CASE/run.out" "$STUB/lint-args" 2>&1)"
}

# lsrun <worktree> <input json>: the card's Stop hook (lintstop.sh) on <input>, as Claude Code runs it in the worktree;
# prints its stderr, then rc=<exit>.
lsrun() { (cd "$1" && CLAUDE_PROJECT_DIR=$1 bash "$SRC/lintstop.sh" <<<"$2" 2>&1 >/dev/null); echo "rc=$?"; }
# Bugs: a Claude session ends with lint findings on its own lines, which the review gate then sends to one more fix
# session; the brief's lint command is not where the Stop hook reads it, or is left there once the brief has no # Lint
# section; the hook runs the lint again after it kept the session going once (stop_hook_active), so a finding the
# session cannot fix never lets it end. The brief writes its exact command to <worktree>.briefs/lint.cmd; the hook
# runs no lint on stop_hook_active, else runs it and keeps the session going (exit 2) with the finding; with the rule
# Lint check off the file is gone.
t_lintstopfind() {
  local out
  gatesetup '[]'
  fx_wt 'echo BAD >> a.txt' a.txt good
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintbrief "$FXWT" > "$T/$CASE/brief"'
  [ "$RC" = 0 ] && [ -s "$FXWT.briefs/lint.cmd" ] && grep -qF "run \`$(cat "$FXWT.briefs/lint.cmd")\` in this worktree" "$T/$CASE/brief" \
    || fail "the brief's lint command was not written to $FXWT.briefs/lint.cmd as the brief names it (exit $RC): $(cat "$FXWT.briefs/lint.cmd" "$T/$CASE/brief" 2>&1)"
  out=$(lsrun "$FXWT" '{"hook_event_name":"Stop","stop_hook_active":true}')
  [ "$out" = rc=0 ] && [ ! -e "$STUB/lint-args" ] || fail "the Stop hook on input {stop_hook_active: true} ran the lint or kept the session going: $out $(cat "$STUB/lint-args" 2>&1)"
  out=$(lsrun "$FXWT" '{"hook_event_name":"Stop","stop_hook_active":false}')
  [ "${out##*$'\n'}" = rc=2 ] && grep -qF 'a.txt:2: E1 a bad word' <<<"$out" \
    || fail "the Stop hook on input {stop_hook_active: false}, with a finding on the change's line a.txt:2, did not keep the session going with it: $out"
  jq '.rules.lint = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the rule off"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintbrief "$FXWT"'
  [ "$RC" = 0 ] && [ ! -e "$FXWT.briefs/lint.cmd" ] || fail "with the rule Lint check off, the brief left its lint command in $FXWT.briefs/lint.cmd (exit $RC)"
}
# Bugs: the Stop hook keeps a session going for a lint that fails to run (no finding of the change), or for one that
# runs out of its time: without the hook's own limit, a slow lint reaches the guard runner's time-out and counts as a
# guard failure. Each lets the session end, exit 0, before the slow lint's finding comes.
t_lintstoperror() {
  local out at
  gatesetup '[]'
  fx_wt 'echo BAD >> a.txt' a.txt good
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintbrief "$FXWT"'
  printf '%s\n' 'echo "lint: cannot start" >&2; exit 3' > "$STUB/lint"
  out=$(lsrun "$FXWT" '{"stop_hook_active":false}')
  [ "$out" = rc=0 ] || fail "the Stop hook on input {stop_hook_active: false}, its lint command ending in an execution error (exit 3), kept the session going: $out"
  printf '%s\n' 'sleep 8; echo "a.txt:2: E1 a bad word"; exit 1' > "$STUB/lint" # sleep: the slow lint the hook's limit must cut; no check waits on it
  at=$SECONDS; out=$(LINTSTOP_LIMIT=1 lsrun "$FXWT" '{"stop_hook_active":false}')
  [ "$out" = rc=0 ] && [ $((SECONDS - at)) -lt 8 ] \
    || fail "the Stop hook on input {stop_hook_active: false} with LINTSTOP_LIMIT=1, its lint running 8 s, kept the session going or waited for it ($((SECONDS - at)) s): $out"
}
# Bug: the Stop hook runs shell code from lint.cmd, a file the session can write, with no PreToolUse check. It runs
# only the line the brief writes, this engine's conveyor.sh lint, and refuses any other, naming the line; with no
# lint.cmd it lets the session end.
t_lintstoppass() {
  local w=$T/$CASE/wt out ok
  ok="bash $(cd "$SRC" && pwd -P)/conveyor.sh lint"
  mkdir -p "$w" "$w.briefs"
  printf '%s\n' "echo ran >> '$T/$CASE/ran'; echo 'a.txt:1: E1 a bad word'; exit 1" > "$w.briefs/lint.cmd"
  out=$(lsrun "$w" '{"stop_hook_active":false}')
  [ "${out##*$'\n'}" = rc=0 ] && [ ! -e "$T/$CASE/ran" ] && grep -qF "lint.cmd line 1 is not \`$ok\`" <<<"$out" \
    || fail "the Stop hook on input {stop_hook_active: false} ran a lint.cmd of other code, or did not name its line 1: $out"
  printf '%s\n' "$ok" "echo ran >> '$T/$CASE/ran'" > "$w.briefs/lint.cmd"
  out=$(lsrun "$w" '{"stop_hook_active":false}')
  [ "${out##*$'\n'}" = rc=0 ] && [ ! -e "$T/$CASE/ran" ] && grep -qF 'lint.cmd line 2 is not' <<<"$out" \
    || fail "the Stop hook on input {stop_hook_active: false} took a lint.cmd with a second line, or did not name its line 2: $out"
  rm "$w.briefs/lint.cmd"
  out=$(lsrun "$w" '{"stop_hook_active":false}')
  [ "$out" = rc=0 ] || fail "the Stop hook on input {stop_hook_active: false}, with no lint.cmd, kept the session going: $out"
}

# The cases below run card #7 whole (loop run): what they check is where the gate sits in card()'s review loop, which
# sessions and reviews follow it and what lands, which no call of lintgate() alone shows.

# Bugs: a finding at the review gate goes to the review as it is; its fix session spends a review (the card ends its
# loop a review early); a review fix that adds a finding in pass 2 blocks the card, or lands the finding. Each finding
# gets one fix session, then that pass's review session: three NO-GO reviews, and the last one lands with follow-ups.
t_lintgatefix() {
  gatesetup "[$(issue 7 2026-01-01)]"
  for i in 1 2 3; do moved $i "${NOGO/\[P1\]/[P2]}" | p1at2 "$i" > "$STUB/review.$i"; done
  # The build keeps the lint.cmd the card wrote with its brief, for the Stop hook (lintstop.sh) to read.
  gatesessions 'echo BAD >> a.txt; cp "$PWD.briefs/lint.cmd" "$STUB/lint.cmd"' "sed -i '/BAD/d' a.txt; echo good >> a.txt" 'echo "BAD again" >> a.txt'
  # loop: only card()'s review loop shows a lint fix before each pass's review and the count of reviews kept at three
  loop run > /dev/null || fail "run exited non-zero"
  # The last lint line is the landing gate's, on the change the last review read.
  [ "$(did)" = 'build lintfix fix lintfix fix lintfix' ] && [ "$(wc -l < "$STUB/reviews")" = 3 ] \
    || fail "not one lint fix before each of the three reviews, and three reviews: $(did), $(wc -l < "$STUB/reviews") reviews"
  [ "$(st 'select(.step | IN("lint", "fix", "review")) | "\(.step):\(.result)"' | tr '\n' ' ')" \
    = "$(for i in 1 2 3; do printf 'lint:findings fix:ok lint:pass review:NO-GO '; [ $i = 3 ] || printf 'fix:ok '; done)lint:pass " ] \
    || fail "the steps are not lint, its fix, lint again and the review in each pass: $(st 'select(.step | IN("lint", "fix", "review")) | "\(.step):\(.result)"' | tr '\n' ' ')"
  # Bug: card() did not mark the review loop's later passes (lrelint), so the review gate's run after a review fix round
  # had no start line; or it marked the first, and the run right after the build got one. Each lint line, after its line before is a start of=lint.
  [ "$(jq -sc '. as $a | [range(1; length) | select($a[.].step == "lint") | $a[. - 1] | .step == "start" and .of == "lint"]' "$ST/cards.jsonl")" \
    = '[false,true,true,true,true,true,true]' ] \
    || fail "not a start line of lint before each lint run but the first one after the build: $(jq -c 'select(.step | IN("start", "lint")) | [.step, .of, .result]' "$ST/cards.jsonl" | paste -sd' ')"
  [ -n "$(st 'select(.step == "landed") | .sha')" ] && ! grep -q BAD "$R/a.txt" || fail "the card did not land without the findings: $(cat "$R/a.txt")"
  st 'select(.step == "fix") | .reason' | grep -qx 'lint: 1 finding(s) of the change' || fail "the lint fix's line does not say why it ran: $(st 'select(.step == "fix") | .reason')"
  # The sessions' brief has the # Lint section: the command and the engine's own conveyor.sh lint.
  grep -qx '# Lint' "$STUB/brief" && grep -qF "run \`bash $SRC/conveyor.sh lint\` in this worktree" "$STUB/brief" && grep -qF -e "- lint command 1: \`bash $STUB/lint {files}\`" "$STUB/brief" \
    || fail "the brief has no # Lint section naming the command and conveyor.sh lint: $(grep -A3 '^# Lint$' "$STUB/brief")"
  # Bug: the card writes its brief's # Lint section but no lint.cmd, so the Stop hook runs no lint.
  [ "$(cat "$STUB/lint.cmd" 2>&1)" = "bash $SRC/conveyor.sh lint" ] || fail "the card's build found no lint.cmd naming the brief's command: $(cat "$STUB/lint.cmd" 2>&1)"
  recok "$ST/cards.jsonl" "the card with lint lines"
}

# #1444 (R233). Bug it catches: a lint fix that took out the build's only change (its BAD line) left the change empty,
# and the card went on to review it: the check for an empty change ran before the review gate only. The card ends as
# one whose session made no change (nochange()), with no review session.
t_lintgateempty() {
  gatesetup "[$(issue 7 2026-01-01)]"
  gatesessions 'echo BAD >> a.txt' "sed -i '/BAD/d' a.txt"
  # loop: only card()'s review loop shows the empty-change check after the gate's fix and before the review
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(did)" = 'build lintfix' ] && [ ! -s "$STUB/reviews" ] && [ -z "$(st 'select(.issue == 7 and .step == "review")')" ] \
    || fail "a lint fix that left no change was reviewed: $(did), $(wc -l < "$STUB/reviews" 2>/dev/null) reviews"
  [[ $(st 'select(.issue == 7 and .step == "blocked") | .reason') == 'the session made no change, so there is nothing to review.'* ]] \
    || fail "the card whose lint fix left no change did not end as one with no change: $(st 'select(.issue == 7) | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# Bug: a retry that lands an approved kept patch (no build, no review) lands a finding the gate finds in it. The
# finding gets one fix session, then a fresh review session reads the fixed change, and that review lets it land.
t_lintgateland() {
  local i
  i=$(issue 7 2026-01-01)
  gatesetup "[$i]"; codelink web/pay.ts
  # The first card runs with the rule off, so its kept patch, approved, holds the finding.
  jq '.rules.lint = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the rule off"
  gatesessions 'mkdir -p web; echo pay >> web/pay.ts; echo BAD >> a.txt' "sed -i '/BAD/d' a.txt"
  for i in 1 2; do printf '%s\n' 'USER-VISIBLE: yes: guests see a new Pay button' 'VERDICT: GO' > "$STUB/review.$i"; done
  # loop: the kept, approved patch the retry lands from is made only by a whole first card run
  loop run > /dev/null || fail "first run exited non-zero"
  st 'select(.step == "blocked") | .reason' | grep -q "^visible to customers or staff: needs .*'s yes" || fail "the card did not stop for the yes: $(st 'select(.step | IN("blocked", "landed"))')"
  jq '.rules.lint = true' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the rule on"
  jq -c '[.[0] | .body += "\nVisible change approved: r-11\n"]' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json" || fail "the yes"
  # loop: only the retried card run shows the gate's fix and fresh review on the mode=land path
  loop retry 7 > /dev/null && loop run > /dev/null || fail "the retry exited non-zero"
  st 'select(.step == "worktree") | .reason' | grep -q '^landing from the kept patch of card' || fail "the retry did not land from the kept patch: $(st 'select(.step == "worktree") | .reason')"
  [ "$(did)" = 'build lintfix' ] && [ "$(wc -l < "$STUB/reviews")" = 2 ] && [ -n "$(st 'select(.step == "landed") | .sha')" ] && ! grep -q BAD "$R/a.txt" \
    || fail "the kept patch's finding did not get a fix and a fresh review before it landed: $(did), $(wc -l < "$STUB/reviews") reviews, a.txt: $(cat "$R/a.txt")"
}

# Bug: a kept review (a rebuild after a landing conflict that changed documentation alone) stands for a change whose
# rebuild added a finding in README.md. The finding gets one fix session, then a review session reads the fixed change.
t_lintgatekept() {
  gatesetup "[$(issue 7 2026-01-01)]"
  for i in 1 2; do echo "$GO" > "$STUB/review.$i"; done
  echo title > "$R/README.md" && git -C "$R" add README.md && git -C "$R" commit -qm "a README" || fail "main's README"
  gatesessions 'echo seven >> a.txt; echo seven > README.md' "sed -i '/BAD/d' README.md" : 'echo seven >> a.txt; printf "%s\n" main seven BAD > README.md'
  echo '[ -e "$STUB/moved" ] || { : > "$STUB/moved"; echo main > "$R/README.md"; git -C "$R" commit -qam "main moves"; }' >> "$STUB/test-cmd"
  # loop: the landing conflict, rebuild and kept review that the gate must not trust come only from a whole card run
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(did)" = 'build rebuild lintfix' ] && [ "$(wc -l < "$STUB/reviews")" = 2 ] \
    || fail "the rebuild's finding did not get a lint fix and a new review: $(did), $(wc -l < "$STUB/reviews") reviews"
  [ -n "$(st 'select(.step == "landed") | .sha')" ] && [ "$(tr '\n' ' ' < "$R/README.md")" = 'main seven ' ] \
    || fail "the card did not land the fixed README: $(cat "$R/README.md")"
}

# Bug: main adds a lint command and its script (the command's trigger) while a card builds, and the review gate runs
# that command in the card's worktree, made before the script: exit 127, an execution error that blocks the card. The
# review gate skips it, saying why; the landing gate, on the change fitted onto main, runs it on the change: it lands.
t_lintgatelate() {
  gatesetup "[$(issue 7 2026-01-01)]"
  echo "$GO" > "$STUB/review.1"
  # Not $STUB/late.sh: bash looks up a script it cannot find at the top on PATH, which holds $STUB.
  echo 'echo "late $*" >> "$STUB/lint-args"' > "$STUB/late.src"
  jq '.lint.commands += [{files: ["*.txt"], triggers: ["late.sh"], run: "bash late.sh {files}"}]' "$R/.conveyor/project.json" > "$STUB/pack.late" || fail "the late pack"
  printf '%s\n' "cp \"\$STUB/late.src\" '$R/late.sh' && git -C '$R' add -f late.sh && git -C '$R' commit -qm 'late lint script'" \
    "cp \"\$STUB/pack.late\" '$R/.conveyor/project.json'" > "$STUB/addlate"
  gatesessions "echo two >> a.txt; bash \"\$STUB/addlate\"" :
  # loop: only a whole card run builds the worktree before main moves, then fits the change onto main for its landing gate
  loop run > /dev/null || fail "run exited non-zero"
  [ -n "$(st 'select(.step == "landed") | .sha')" ] && [ "$(grep -c '^late ' "$STUB/lint-args")" = 1 ] && grep -qx 'late a.txt' "$STUB/lint-args" \
    || fail "the card did not land with the late command run once on its change: $(st 'select(.step | IN("blocked", "landed")) | .reason'); $(cat "$STUB/lint-args" 2>&1)"
  [ "$(st 'select(.step == "lint") | .lint.commands[1].result' | paste -sd'|')" \
    = 'skipped: missing late.sh, which main added after the commit of this tree: it runs on the change on main as it is now|pass' ] \
    || fail "the review gate did not skip the late command and the landing gate pass it: $(st 'select(.step == "lint") | .reason')"
}

# The card's steps from its first lint line on, the marks (start, deps, filed) left out.
gatesteps() { st 'select(.step | IN("lint", "review", "fix", "test", "landed", "blocked")) | .step' | sed -n '/^lint$/,$p' | paste -sd' '; }

# Bug: a finding that a merge onto main brings lands, or goes to its tests unfixed, as the review gate passed the
# change before the merge. It gets one fix session at the landing gate before any test, then a last review: that
# review's NO-GO lands with its follow-up and no review fix, and the fixed change lands.
t_lintgatemerge() {
  landgate "sed -i '/BAD/d' a.txt" $'[P2] a.txt:1 a nit\nUSER-VISIBLE: no\nVERDICT: NO-GO'
  # loop: the merge onto main between the card's tests and its landing comes only from a whole card run
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(gatesteps)" = 'lint review test lint fix review lint test landed' ] && [ "$(did)" = 'build lintfix' ] \
    || fail "the merge's finding did not get one fix before any test and then a review: $(gatesteps); $(did)"
  [ "$(st 'select(.step == "fix") | .reason')" = 'lint: 1 finding(s) of the change on main as it is now' ] \
    || fail "the fix line does not say it fixed lint findings: $(st 'select(.step == "fix")')"
  # Bug: the lint lines did not say which gate wrote them, so the Board and /units named the landing gate's fix
  # "Build · lint fix" (the review gate's name) or the review gate's "Fix N: lint findings" (track.jq).
  [ "$(st 'select(.step == "lint") | .lint.gate' | paste -sd' ')" = 'review land land' ] \
    || fail "the lint lines do not name the review gate, then the landing gate: $(st 'select(.step == "lint") | .lint.gate' | paste -sd' ')"
  [ "$(st 'select(.step == "landed") | .step')" = landed ] && [ "$(st 'select(.step == "filed") | .followups | length')" = 1 ] && [ -e "$R/gone.txt" ] && ! grep -q BAD "$R/a.txt" \
    || fail "the review after the lint fix was no last review, or the fixed change did not land: $(st 'select(.step == "landed")'); a.txt: $(cat "$R/a.txt")"
}

# Bug: a finding left after the landing gate's fix goes to a second lint fix (the review gate of the next pass) or
# lands. The next landing gate blocks the card, and nothing lands.
t_lintgatemergeleft() {
  landgate 'echo "still BAD" >> a.txt' "$GO"
  # loop: the merge onto main between the card's tests and its landing comes only from a whole card run
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(gatesteps)" = 'lint review test lint fix review lint blocked' ] && [ "$(did)" = 'build lintfix' ] \
    || fail "the finding left did not block at the next landing gate: $(gatesteps); $(did)"
  [ "$(st 'select(.step == "blocked") | .reason' | head -n 1)" = 'lint: 2 findings left after its fix session; nothing landed' ] \
    && [ -z "$(st 'select(.step == "landed")')" ] && ! grep -q BAD "$R/a.txt" \
    || fail "the card did not block with nothing landed: $(st 'select(.step | IN("blocked", "landed")) | .reason')"
}

# Bug (#1897): a P1 in the review after the landing gate's lint fix got one more fix round and a review, though the
# review before that fix had ended the loop. Card #7 gets <review>s in turn (a GO for an empty one): the one before
# last ends the loop, a merge onto main brings a lint finding, and its fix gets one review, the last. Each review's
# stop and pass are <stops> (null: a fix round follows), and its P1 (a.txt:9) is filed as a follow-up, with no fix
# after it. The sessions are <did>.
lintp1() { # <did> <stops> <review>...
  local d=$1 s=$2 k=0; shift 2
  landgate "sed -i '/BAD/d' a.txt" "$GO"; gatesessions 'echo seven >> a.txt; echo BAD >> a.txt' "sed -i '/BAD/d' a.txt" 'echo fixed >> a.txt'
  for r; do k=$((k + 1)); if [ -n "$r" ]; then printf '%s\n' "$r" "USER-VISIBLE: no" "VERDICT: NO-GO"; else echo "$GO"; fi > "$STUB/review.$k"; done; echo "$GO" > "$STUB/review.$((k + 1))"
  # loop: the merge onto main between the card's last review and its landing comes only from a whole card run
  loop run > /dev/null || fail "run exited non-zero"
  [ "$(did)" = "$d" ] && [ "$(wc -l < "$STUB/reviews")" = "$k" ] && [ "$(st 'select(.step == "review") | "\(.stop):\(.pass)"' | paste -sd' ')" = "$s" ] \
    || fail "the reviews did not stop as $s, with no fix after the review after the lint fix: $(did); $(wc -l < "$STUB/reviews") reviews; $(st 'select(.step == "review") | "\(.stop):\(.pass)"' | paste -sd' ')"
  [ -n "$(st 'select(.step == "landed") | .sha')" ] && grep -q 'a.txt:9' "$STUB/filed" 2>/dev/null \
    || fail "the P1 a.txt:9 of the review after the lint fix was not filed as a follow-up: $(st 'select(.step | IN("landed", "blocked")) | .reason'); filed: $(cat "$STUB/filed" 2>&1)"
}
# Review 1 is a GO: the review after the lint fix stops at lint-fix.
t_lintgatemergep1() { lintp1 'build lintfix' 'go:1 lint-fix:2' '' '[P1] a.txt:9 another word'; }
# D4: review 2 repeats the P1 that fix 1 was told to fix (stop repeat); review 3, after the lint fix, is MAX_REVIEWS.
t_lintgaterepeatp1() { lintp1 'build fix lintfix' 'null:null repeat:2 max-reviews:3' '[P1] a.txt:1 a wrong word' '[P1] a.txt:1 a wrong word' '[P1] a.txt:9 another word'; }
# D5: review 3 is the last (MAX_REVIEWS, 3): the review after the lint fix is review 4, still a last one, its pass not reset.
t_lintgatemaxp1() { lintp1 'build fix fix lintfix' 'null:null null:null max-reviews:3 max-reviews:4' '[P1] a.txt:1 a wrong word' '[P1] a.txt:2 a wrong word' '[P2] a.txt:3 a nit' '[P1] a.txt:9 another word'; }

# Review follow-up of #1444. Bug it catches: on a trial card, the review gate wrote its lint line after its fix session
# (the retry) with the pick that named the pipeline files of the change before the fix: a fix that took out the only
# edit to a pipeline file left the retry's lint line, and the Board that reads the last pick, flagging the card. The
# caller's trialflag() ran only after lintgate() returned. The first lint line names pipe.txt; the retry's names none.
t_lintgatetrial() {
  gatesetup '[]'
  tune '.pipelineFiles = ["pipe.txt"]'
  fx_wt 'echo BAD >> pipe.txt && echo two >> a.txt' pipe.txt base a.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  # A whole trial pick, as modelpick() writes it: the record schema (Pick, pylib/schema.py) refuses a line with less.
  fx_in 'session() { echo lintfix >> "$STUB/did"; echo base > "$1/pipe.txt"; echo "{}"; }; checked() { :; }
    PICK="{\"group\":\"small code\",\"choice\":{\"model\":\"m\",\"effort\":null},\"by\":\"auto\",\"trial\":true,\"mode\":\"on\"}" PICKCARD=c7; trialflag "$FXWT"; lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=2' ] && [ "$(did)" = lintfix ] || fail "lintgate on c7 (pipe.txt BAD, fixed by the session) did not fix and return 2: $(cat "$T/$CASE/run.out"); $(did)"
  # The retry line keeps its pick (.trial), with no pipeline files: a line with no pick would leave the Board on the
  # first line's pick (jq/rows.jq reads the last pick), the warning still shown.
  [ "$(st 'select(.step == "lint") | "\(.result):\(.pick.trial):\(.pick.pipeline // [] | join(","))"' | paste -sd' ')" = 'findings:true:pipe.txt pass:true:' ] \
    || fail "lintgate on c7 (a fix that took out its pipe.txt edit): the lint lines do not carry the pick with the pipeline files of the change each run read: $(st 'select(.step == "lint") | "\(.result):\(.pick)"' | paste -sd' ')"
}
