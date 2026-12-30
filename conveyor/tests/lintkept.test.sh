#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the lint pass a card keeps for a retry that lands on the owner's yes (<worktree>.linted: lintpassed(),
# lib/lint.sh; lintedown() and block(), lib/push.sh): the engine writes it at each passing gate run, and block() keeps
# only the pass the engine wrote.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lint.sh"

# Capture the exact files and findings a session sees, then let the usual gate finish.
toolgate() { # <fix script> <card lines> [land] [main imports]
  lintsetup
  local run='if grep -q BROKEN a.c; then echo unreadable; exit 2; fi; $L {files}'
  if [ -n "${4:-}" ]; then
    # pipe: tail writes just one short import from the fixture.
    run='if tail -n 1 a.c | grep -Eq "^(import ast|from os import path)$"; then echo "a.c:3: I001 unsorted imports"; exit 1; fi; : {files}'
  fi
  lintcmds "$(jq -cn --arg run "$run" '[{files:["*.c"],run:$run,fix:"bash $STUB/correct {files}"}]')"
  printf '%s\n' 'echo "$*" >> "$STUB/targets"' "$1" > "$STUB/correct"
  lintwt a.c "${4:-$'old\nkeep'}" b.c original
  printf '%s\n' "$2" >> "$W/a.c"
  echo other >> "$W/b.c"
  # shellcheck disable=SC2016 # expanded in fx_in
  FXWT=$W fx_in 'session() {
      cat "$1.briefs/lint.found" >> "$STUB/session"
      git -C "$1" show :a.c > "$STUB/staged"
      cat "$1/a.c" > "$STUB/work"
      echo done > "$1/a.c"; echo "{}"
    }
    checkedgate() { echo checked >> "$STUB/checks"; }
    git -C "$FXWT" add -A || exit 3
    lintgate c7 7 "$FXWT" "{}" prompt br '"${3:-}"'; echo "rc=$?"'
  grep -qx rc=2 "$T/$CASE/run.out" && [ "$(<"$STUB/targets")" = a.c ] && [ -s "$STUB/checks" ] ||
    fail "expected one fix on a.c and review of the checked change: $(cat "$T/$CASE/run.out"); $(st 'select(.step == "lint")')"
}

# A corrected landing skipped review, started a session or lost its correction count.
t_linttoolpass() {
  toolgate 'sed -i s/BAD/good/ "$1"' BAD land
  [ ! -e "$STUB/session" ] && [ "$(git -C "$W" show :a.c)" = $'old\nkeep\ngood' ] &&
    [ "$(st 'select(.step == "lint" and .result == "pass" and (.reason | contains("corrected 1"))) | .lint.commands[0].corrected')" = 1 ] &&
    [ "$(lintargs)" = 'run a.c b.c|run a.c' ] || fail "tool pass: $(lintargs); $(st 'select(.step == "lint")')"
}

# The recheck counted its base run twice and lost the fix time and slot wait.
t_linttooltime() {
  lintsetup
  lintcmds '[{"files":["*.c"],"run":"$L {files}","fix":"printf \"BAD\\ngood\\n\" > {files}"}]'
  lintwt a.c BAD
  echo BAD >> "$W/a.c"
  # Keep the old finding so both checks run on base. Give each lint run 2 s wait,
  # each check/base command 1 s, and the fix 7 s and 11 s wait, without depending on the host clock.
  # shellcheck disable=SC2016 # expanded in fx_in
  FXWT=$W fx_in 'eval "timedtake() $(declare -f lintslottake | sed 1d)"
    eval "timedinvoke() $(declare -f lintinvoke | sed 1d)"
    lintslottake() {
      local had=${lintslotheld:-} status=0
      timedtake "$@" || status=$?
      if [ -n "$had" ]; then LINT_WAIT=0
      elif [ "${FUNCNAME[1]}" = lintcall ]; then LINT_WAIT=11
      else LINT_WAIT=2; fi
      return "$status"
    }
    lintinvoke() {
      local status=0
      timedinvoke "$@" || status=$?
      if [[ $3 == printf* ]]; then LINT_SEC=7
      else LINT_SEC=1; fi
      return "$status"
    }
    checkedgate() { return 0; }
    git -C "$FXWT" add a.c && lintgate c7 7 "$FXWT" "{}" prompt br'
  [ "$RC" = 2 ] && [ "$(st 'select(.step == "lint" and .result == "pass") | [.lint.commands[0].sec, .slotWait] | @tsv')" = $'11\t15' ] ||
    fail "expected 11 seconds of lint and 15 seconds of slot wait: $(st 'select(.step == "lint")'); $(cat "$T/$CASE/run.out")"
}

# A session got both findings or the original code after a partial correction.
t_linttoolpartial() {
  toolgate 'sed -i s/BAD/good/ "$1"' $'BAD\nBIG'
  [ "$(<"$STUB/work")" = $'old\nkeep\ngood\nBIG' ] &&
    [ "$(jq -rs 'map(.code) | join(",")' "$STUB/session")" = C901 ] &&
    [ "$(st 'select(.step == "lint" and .result == "findings") | .lint.commands[0].corrected')" = 1 ] ||
    fail "partial correction: $(cat "$STUB/session" "$STUB/work")"
}

# Keeping just the deletion of the card import lost path when the tool merged it into main.
t_linttoolscope() {
  local base=$'from os import getcwd\n# keep'
  toolgate 'printf "from os import getcwd, path\n# keep\n" > "$1"; echo wrong > b.c' 'from os import path' '' "$base"
  [ "$(<"$STUB/work")" = "$base"$'\nfrom os import path' ] && cmp "$STUB/work" "$STUB/staged" &&
    [ "$(jq -r .code "$STUB/session")" = I001 ] && [ "$(<"$W/b.c")" = $'original\nother' ] ||
    fail "merged import changed the session input or leaked a write outside the list"
}

toolrejected() {
  toolgate "$1" BAD
  [ "$(<"$STUB/work")" = $'old\nkeep\nBAD' ] && cmp "$STUB/work" "$STUB/staged" &&
    [ "$(jq -r .code "$STUB/session")" = E1 ] &&
    [[ $(st 'select(.step == "lint" and .result == "findings") | .lint.commands[0].why') == *"$2"* ]] ||
    fail "failed correction reached session or hid $2: $(st 'select(.step == "lint")')"
}
t_linttoolfailure() { toolrejected 'echo good > "$1"; exit 3' 'exited 3'; }
t_linttoolunreadable() { toolrejected 'sed -i s/BAD/BROKEN/ "$1"' unreadable; }
# Rejecting an insertion above main's imports sent a safe move to a session.
t_linttoolmove() {
  toolgate 'printf "import ast\nimport json\nimport os\n" > "$1"' 'import ast' '' $'import json\nimport os'
  [ ! -e "$STUB/session" ] && [ "$(<"$W/a.c")" = $'import ast\nimport json\nimport os' ] &&
    git -C "$W" diff --quiet -- a.c || fail "the gate did not stage the complete import move"
}

# Overlap alone let a single replacement overwrite main's line next to the card line.
t_linttoolmixed() { toolrejected 'printf "old\ngood\n" > "$1"' 'fix made no change'; }

# A no-op review or landing repeated the gate. A fix repeated unchanged blobs, but a change
# to the command's inputs must still invalidate every blob, even when the staged text stays put.
t_lintfilepass() {
  lintsetup
  lintcmds '[{"files":["*.c"],"triggers":["config"],"run":"$L {files}"},{"files":["*.c"],"run":"$L"}]'
  lintwt a.c one b.c two config old
  # shellcheck disable=SC2034 # read in fx_in
  FXWT=$W
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'gate() {
      git -C "$FXWT" add -A && lintgate c7 7 "$FXWT" "{}" prompt br "$@" || exit 1
    }
    echo card >> "$FXWT/a.c"
    echo card >> "$FXWT/b.c"
    gate
    gate
    gate land
    echo fix >> "$FXWT/b.c"
    gate
    echo page > "$FXWT/page"
    gate
    echo upstream > "$FXWT/a.c"
    git -C "$FXWT" commit -qm main --only -- a.c || exit 2
    printf "one\ncard\n" > "$FXWT/a.c"
    gate land
    echo new >> "$FXWT/config"
    gate
    jq ".lint.policy = [\"config\"]" "$FXWT/.conveyor/project.json" > "$STUB/pack" &&
      cat "$STUB/pack" > "$FXWT/.conveyor/project.json" || exit 3
    gate'
  local both='run a.c b.c|run'
  [ "$RC" = 0 ] && [ "$(lintargs)" = "$both|run b.c|run|run|$both|$both|$both" ] &&
    [ "$(st 'select(.step == "lint") | .lint.gate' | paste -sd' ' -)" = 'review review review land review review' ] \
    || fail "gate reuse, single-file fix, page, main, trigger and lint field: $(lintargs); $(cat "$T/$CASE/run.out")"
}

# Main taking one checked file out of the diff must invalidate the other file's pass too.
t_lintfileupstream() {
  lintsetup
  lintcmds '[{"files":["*.c"],"run":"$L {files}"}]'
  lintwt a.c one b.c two
  # shellcheck disable=SC2034 # read in fx_in
  FXWT=$W
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'echo card >> "$FXWT/a.c"
    echo card >> "$FXWT/b.c"
    git -C "$FXWT" add -A && lintgate c7 7 "$FXWT" "{}" prompt br &&
      git -C "$FXWT" commit -qm upstream --only -- a.c &&
      lintgate c7 7 "$FXWT" "{}" prompt br land'
  [ "$RC" = 0 ] && [ "$(lintargs)" = 'run a.c b.c|run b.c' ] \
    || fail "main landed a.c without invalidating b.c: $(lintargs); $(cat "$T/$CASE/run.out")"
}

# A spent review count blocked both lint fixes on a kept patch.
t_lintfixlimit() {
  lintsetup
  lintcmds '[{"files":["*.c"],"run":"$L {files}"}]'
  lintwt a.c one
  # shellcheck disable=SC2016 # expanded in fx_in
  FXWT=$W fx_in 'reviewcount=3
    session() { echo fix >> "$STUB/fix"; return 1; }
    block() { echo "blocked $4"; }
    echo BAD >> "$FXWT/a.c"
    git -C "$FXWT" add a.c || exit 2
    mode=review
    lintgate c7 7 "$FXWT" "{}" prompt br
    [ $? = 1 ] || exit 2
    lintgate c7 7 "$FXWT" "{}" prompt br land'
  [ "$RC" = 1 ] && [ "$(grep -cx fix "$STUB/fix")" = 2 ] ||
    fail "review count stopped lint repair: $(tail "$T/$CASE/run.out")"
}

# A finding on the edited file discarded the other file's pass before the lint fix ran.
t_lintfilefix() {
  lintsetup
  lintcmds '[{"files":["*.c"],"run":"$L {files}"}]'
  lintwt a.c one b.c two
  # shellcheck disable=SC2034 # read in fx_in
  FXWT=$W
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'session() { echo fixed > "$FXWT/b.c"; echo "{}"; }
    checkedgate() { return 0; }
    echo card >> "$FXWT/a.c"
    echo card >> "$FXWT/b.c"
    git -C "$FXWT" add -A && lintgate c7 7 "$FXWT" "{}" prompt br || exit 1
    echo BAD >> "$FXWT/b.c"
    git -C "$FXWT" add b.c || exit 1
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  grep -qx rc=2 "$T/$CASE/run.out" && [ "$(lintargs)" = 'run a.c b.c|run b.c|run b.c' ] \
    || fail "the finding or fix repeated a.c or missed b.c: $(lintargs); $(cat "$T/$CASE/run.out")"
}

# An unrelated Python landing used to rerun the shell card. Only the inactive ratcheted command can be ignored.
t_lintkeptinactive() {
  lintsetup
  lintcmds '[{"files":["*.sh"],"run":"true {files}"},{"files":["*.py"],"triggers":["config"],"run":"true"},
    {"files":["*.js"],"ratchet":false,"run":"true"}]'
  lintwt card.sh one other.py one other.js one config one
  # Commit only the upstream file, keeping the staged card patch intact. Stop at the first actual rerun.
  # shellcheck disable=SC2016 # expanded in lintin
  lintin '. "$SRC/lib/claim.sh" || exit 1
    betweenstart() { exit 42; }
    checkpass() {
      local l rc=0
      packget lint l && lintpassed "$W" "$(git -C "$W" rev-parse HEAD)" "$l" || exit 1
      echo main >> "$W/$1"
      git -C "$W" commit -qm main --only -- "$1" || exit 1
      (lintgate c7 7 "$W" "{}" prompt br land) || rc=$?
      echo "$1 $rc"
      [ "$rc" = "$2" ] || exit 1
    }
    echo card >> "$W/card.sh"
    git -C "$W" add card.sh || exit 1
    checkpass other.py 0
    checkpass other.js 42
    checkpass config 42
    echo card >> "$W/config"
    git -C "$W" add config || exit 1
    checkpass other.py 42
    git -C "$W" restore --staged --worktree config || exit 1
    echo card > "$W/card.py"
    git -C "$W" add card.py || exit 1
    checkpass other.py 42
    git -C "$W" restore --staged card.py || exit 1
    jq ".lint.commands[0].run = \"false\"" "$W/.conveyor/project.json" > "$STUB/edit" &&
      mv "$STUB/edit" "$W/.conveyor/project.json" && git -C "$W" add -f .conveyor/project.json || exit 1
    checkpass other.py 42'
  [ "$RC" = 0 ] && grep -q "that pass stands" "$T/$CASE/out" || fail "wrong landing lint decision: $(cat "$T/$CASE/out")"
}

# Bug it catches: block() kept a <worktree>.linted that a session wrote (a subshell stands in for the session's own
# process), so a retry that lands on the owner's yes let its review gate take that pass, and ran no linter. A card built
# with Lint check off gets no real pass, so the file is the session's alone. block() keeps only the pass the engine wrote.
t_lintyesforged() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '(lintpassed "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" x); [ -s "$FXWT.linted" ] || exit 7
    block c7 7 "$FXWT" "visible change: needs a yes"'
  [ "$RC" = 0 ] && [ -d "$ST/kept/c7" ] && [ ! -e "$ST/kept/c7/c7.linted" ] \
    || fail "block() kept a .linted the engine did not write (exit $RC): $(ls "$ST/kept/c7" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: block() kept <worktree>.linted as a symbolic link with a relative target. Beside the worktree it
# read as the engine's own pass (the target c7.pass there holds it), so lintedown() held; moved to kept/c7, the same
# link reads kept/c7/c7.pass, a file a session can forge, and the retry's review gate took that pass. No link is kept.
t_lintyeslink() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintpassed "$FXWT" "$(git -C "$FXWT" rev-parse HEAD)" x && mv "$FXWT.linted" "$FXWT.pass" && ln -s c7.pass "$FXWT.linted" || exit 7
    block c7 7 "$FXWT" "visible change: needs a yes"'
  [ "$RC" = 0 ] && [ -d "$ST/kept/c7" ] && [ ! -L "$ST/kept/c7/c7.linted" ] && [ ! -e "$ST/kept/c7/c7.linted" ] \
    || fail "block() kept a .linted that is a link to c7.pass (exit $RC): $(ls -l "$ST/kept/c7" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the review gate's lint run after its fix session passed but wrote no <worktree>.linted, so a card
# that then stopped for the owner's yes ran lint again on the same change and main after the yes. The stub lintrun
# finds one finding, then none; the pass after the fix stands (lintstands()) and is the engine's own (lintedown()).
t_lintfixpassed() {
  ckpt after_build
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'packget lint l || exit 7; LR=0
    lintrun() { LR=$((LR + 1)); LINT_WHY=""; : > "$4"; [ "$LR" = 1 ] || return 0
      echo "{\"n\": 1, \"run\": \"true\", \"result\": \"findings\", \"sec\": 0, \"triggered\": false, \"reported\": [{\"file\": \"a\", \"line\": 1, \"text\": \"W1\"}]}" > "$4"; return 1; }
    session() { echo fixed; }; checkedgate() { return 0; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$? runs=$LR"; lintstands "$FXWT" "$l" && lintedown "$FXWT" && echo stands'
  grep -qx 'rc=2 runs=2' "$T/$CASE/run.out" && grep -qx stands "$T/$CASE/run.out" \
    || fail "the review gate's pass after its fix session did not stand (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$FXWT.linted" 2>&1)"
}

# Self-heals entry h746b073d0cae. Bug it catches: lintgate() unlocked a proved test file that held a lint finding, and
# when the lint fix cleared the finding by editing another file without touching the test, the test stayed unlocked in
# .claude/bugfix-lock for later fix sessions.
t_lintunlockkept() {
  ckpt after_build
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'echo "test" > "$FXWT/a.test.sh" && buglock "$FXWT" a.test.sh && bugkeep "$FXWT" a.test.sh || exit 7
    LR=0
    lintrun() { LR=$((LR + 1)); LINT_WHY=""; : > "$4"; [ "$LR" = 1 ] || return 0
      echo "{\"n\": 1, \"run\": \"true\", \"result\": \"findings\", \"sec\": 0, \"triggered\": false, \"reported\": [{\"file\": \"a.test.sh\", \"line\": 1, \"text\": \"W1\"}]}" > "$4"; return 1; }
    session() { echo fixed >> "$FXWT/code.txt"; printf "{}\n"; }
    checkedgate() { grep -qx "a.test.sh" "$FXWT/$BUGLOCK" && echo "locked-at-checkedgate" || echo "unlocked-at-checkedgate"; return 0; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"
    grep -qx "a.test.sh" "$FXWT/$BUGLOCK" && echo "locked-after" || echo "unlocked-after"'
  grep -qx 'locked-at-checkedgate' "$T/$CASE/run.out" && grep -qx 'locked-after' "$T/$CASE/run.out" \
    || fail "an untouched proved test stayed unlocked after a lint fix edited another file (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h02bd2aad2eff. Bug it catches: lintratchet() kept only kind "line" matches in lint.old, leaving out
# complexity findings on changed hunks matched to main via kind "range". Restoring both headers and fixing the first
# finding then made `conveyor.sh lint` fail on the unchanged second finding because lint.old had no entry for it.
t_lintoldrange() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c "$(printf 'fn1()\nBIG 20\nend1\nfn2()\nBIG 20\nend2')"
  # Change both headers (lines 1-2 and 4-5) so both complexity findings are kind "range"; make fn1 a new extra BIG so
  # the gate reports one finding (at null) and matches the other (line 5 in base) via range.
  printf 'fn1( )\nBIG 70\nBIG 70\nend1\nfn2( )\nBIG 20\nend2\n' > "$W/a.c"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintratchet "'"$W"'" "$(git -C "'"$W"'" rev-parse HEAD)" c7 > "'"$T/$CASE/out"'" || exit 4
    jq -se ".[0].reported | length == 1" "'"$T/$CASE/out"'" >/dev/null || exit 5
    lintfound "'"$W"'" "'"$T/$CASE/out"'" || exit 6
    printf "fn1()\nBIG 20\nend1\nfn2()\nBIG 20\nend2\n" > "'"$W"'/a.c"
    echo "ok" >> "'"$W"'/a.c"
    lintreport "'"$W"'" "$(git -C "'"$W"'" rev-parse HEAD)"'
  [ "$RC" = 0 ] || fail "conveyor.sh lint failed on the unchanged range-matched complexity finding after the reported one was fixed (exit $RC): $(cat "$T/$CASE/run.out") | old=$(cat "$W.briefs/lint.old" 2>&1)"
}

# Bug it catches: lintinvoke() left CONVEYOR_STDB_SOCK exported to project lint commands.
t_lintinvokesocket() {
  setup '[]'
  fx_wt : probe.sh '! printenv CONVEYOR_STDB_SOCK'
  fx_in 'declare -F lintinvoke > /dev/null || . "$HERE/lib/lint.sh"
    export CONVEYOR_STDB_SOCK=$STUB/loop
    LINT_LIMIT=30 SLOT_HOME=1 lintinvoke "$FXWT" "" "bash probe.sh" "$STUB/lint.out" &&
      [ "$CONVEYOR_STDB_SOCK" = "$STUB/loop" ]'
  [ "$RC" = 0 ] || fail "lintinvoke leaked CONVEYOR_STDB_SOCK or removed it from the caller: $(cat "$T/$CASE/run.out" "$STUB/lint.out" 2>/dev/null)"
}
