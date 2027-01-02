#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the lint check's core (conveyor/lib/lint.sh): the pack's lint.commands, the scope each is given, its
# run and its four results; `conveyor.sh lint` in a card's worktree; doctor's probe (lintdoctor); the ratchet's judgment
# of a card's findings against its base run (lintratchet).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

. "$(dirname "${BASH_SOURCE[0]}")/helpers/lint.sh"

# Bugs: a missing tool counts as a pass or as an error; a non-zero exit 1..125 with findings (such as cargo clippy's
# 101) counts as an error instead of findings; a failed run counts as a pass or as findings (a bare 127, an exit 2 or
# 101 with nothing to show, an exit 126 or signal exit 137 with findings, an exit 1 with nothing to show, an exit 0
# that printed findings, a command that hangs after printing a finding, a pipe whose first command failed). Each
# command runs through lintcall and is judged by lintresult, its lines read by lintfindings; exit 101 is also checked
# against exit 1 through lintcheck.
t_lintresults() {
  local over='echo a.txt:1: E1 x; exec sleep 30' # sleep: the command the 1-second limit ends; nothing waits for it
  lintsetup
  # shellcheck disable=SC2016 # expanded by the engine's shell, in lintin
  lintin 'git -C "$MAIN" ls-files -z > "$T/$CASE/paths"; LINT_LIMIT=1
    one() { local rc=0 res; lintcall "$MAIN" "" "$1" "$T/$CASE/o" || rc=$?; lintfindings "$T/$CASE/o" "$T/$CASE/paths" > "$T/$CASE/f"
      res=$(lintresult $rc "$T/$CASE/o" "$(wc -l < "$T/$CASE/f" | tr -d " ")" "$LINT_OVER")
      printf "%s=%s\n" "$2" "$res"; }
    one "echo clean" pass; one "echo a.txt:1: E1 x; exit 1" findings
    one "echo a.txt:1: E1 x; exit 101" exit101; one "echo a.txt:1: E1 x; exit 125" exit125
    one "echo lint: missing shellcheck; exit 127" missing; one "exit 127" bare127
    one "echo a.txt:1: E1 x; exit 126" exit126; one "echo a.txt:1: E1 x; exit 137" exit137
    one "echo bad config; exit 2" exit2_0; one "echo compile failed; exit 101" exit101_0
    one "echo nothing here; exit 1" one0; one "echo a.txt:1: E1 x" zero1
    one "false | cat" pipe; one "'"$over"'" over
    printf "skip=%s\n" "$(lintresult 127 <(echo "lint: missing shell check") 0 "" | tr "\t" /)"'
  [ "$(cut -f1 "$T/$CASE/out" | paste -sd' ')" = "pass=pass findings=findings exit101=findings exit125=findings missing=skipped bare127=error exit126=error exit137=error exit2_0=error exit101_0=error one0=error zero1=error pipe=error over=error skip=skipped/shell check" ] \
    || fail "unexpected lintresult classifications: $(cat "$T/$CASE/out")"
  grep -qxF $'exit2_0=error\tit exited 2: bad config' "$T/$CASE/out" \
    && grep -qxF $'exit101_0=error\tit exited 101: compile failed' "$T/$CASE/out" \
    || fail "no-finding exit 2 or 101 error did not name exit code and first line: $(grep '^exit.*_0=' "$T/$CASE/out")"
  grep -qxF $'over=error\tit ran over its time limit of 1 seconds' "$T/$CASE/out" \
    || fail "timeout after printing a finding line was not reported as a time-limit error: $(grep '^over=' "$T/$CASE/out")"
  lintcmds '[{"files": ["*.rs"], "run": "echo src/a.rs:3:5: warning: text; exit 1"}, {"files": ["*.rs"], "run": "echo src/a.rs:3:5: warning: text; exit 101"}]'
  lintwt src/a.rs one
  echo two >> "$W/src/a.rs"
  lintin 'lintcheck "$W" "$(git -C "$W" rev-parse HEAD)"'
  jq -e -s 'length == 2 and .[0].result == "findings" and .[1].result == "findings" and .[0].findings == .[1].findings
    and .[1].findings == [{file: "src/a.rs", line: 3, column: 5, text: "warning: text", code: "warning:"}]' "$T/$CASE/out" > /dev/null \
    || fail "lintcheck did not handle exit 101 like exit 1: $(cat "$T/$CASE/out")"
}

# Bug: a finding of a file whose name holds a space and a colon is cut at its first colon, so it is a finding of no
# file, or of the wrong one. The path is matched whole against the tree's paths; a line naming no file of the tree is
# no finding.
t_lintpaths() {
  lintsetup
  printf '%s\0' 'a b:c.txt' 'a b' > "$T/$CASE/paths"
  printf '%s\n' 'a b:c.txt:3:2: E1 x: y' 'gone.txt:1: E1 x' 'a b:c.txt: no line' > "$T/$CASE/lines"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'lintfindings "$T/$CASE/lines" "$T/$CASE/paths"'
  [ "$(cat "$T/$CASE/out")" = '{"file":"a b:c.txt","line":3,"column":2,"text":"E1 x: y","code":"E1"}' ] \
    || fail "the finding was not read as one of 'a b:c.txt', line 3, column 2, code E1: $(cat "$T/$CASE/out")"
}

# Bugs: a per-file command is given a deleted file, is given every file for a deletion or a rename, is given the
# renamed file under its old path, or gets an excluded file; a command with nothing to read is called anyway.
t_lintscope() {
  lintsetup
  lintcmds '[{"files": ["*.c", ":(exclude)x/*"], "run": "$L {files}"}, {"files": ["*.py"], "run": "$L {files}"}]'
  lintwt d.c one r.c two m.c three u.c four
  (cd "$W" && git rm -q d.c && git mv r.c r2.c &&echo BAD >> m.c && mkdir x && echo BAD > x/skip.c) || fail "the card's change"
  lintin 'lintcheck "$W" "$(git -C "$W" rev-parse HEAD)"'
  [ "$(lintargs)" = 'run m.c r2.c' ] || fail "the per-file command was not given m.c and r2.c alone: $(lintargs)"
  jq -e -s 'length == 2 and .[0].result == "findings" and .[0].files == 2 and .[0].findings == [{file: "m.c", line: 2, column: null, text: "E1 a bad word", code: "E1"}]
    and .[1].result == "no files" and .[1].files == 0' "$T/$CASE/out" > /dev/null \
    || fail "the results are not the m.c finding and no files: $(cat "$T/$CASE/out")"
}

# Bug: a changed trigger (the linter's config) leaves its command on the changed files alone, so an old file the new
# config fails is never read. It is given every file of the tree its files match (a file not tracked yet too); a
# command without {files} runs too, but not one whose files match no file of the tree (*.md here): its result is
# `no files`.
t_linttrigger() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": [".lintrc"], "run": "$L {files}"}, {"files": ["*.md"], "triggers": [".lintrc"], "run": "$L"},
    {"files": ["*.c"], "triggers": [".lintrc"], "run": "$L"}]'
  lintwt a.c one b.c two .lintrc old
  echo new > "$W/.lintrc"
  lintin 'lintcheck "$W" "$(git -C "$W" rev-parse HEAD)"'
  [ "$(lintargs)" = 'run a.c b.c|run' ] || fail "the trigger did not run the *.c commands alone, the per-file one on every *.c: $(lintargs)"
  jq -e -s '[.[].result] == ["pass", "no files", "pass"]' "$T/$CASE/out" > /dev/null || fail "the *.md command's result is not no files: $(cat "$T/$CASE/out")"
}

# Bug: the lint read refs/heads/main, not the pack's defaultBranch, to list the trigger files main added after the card's
# base: in a project whose branch is trunk, the files of every command with triggers "could not be listed" and the gate
# ended in an error. Here main is trunk and adds the trigger file .lintrc after the card's base: the command is skipped, not an error.
t_lintbranch() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": [".lintrc"], "run": "$L {files}"}]'
  tune '.defaultBranch = "trunk"'
  git -C "$R" branch -m main trunk || fail "main's branch was not renamed"
  lintwt a.c one
  echo two > "$W/a.c"
  echo new > "$R/.lintrc" && git -C "$R" add -f .lintrc && git -C "$R" commit -qm trigger || fail "main's trigger file"
  lintin 'lintcheck "$W" "$(git -C "$W" rev-parse HEAD)"'
  [ "$RC" = 0 ] || fail "the lint of a project whose branch is trunk ended with exit $RC: $(cat "$T/$CASE/out")"
  jq -e -s 'length == 1 and .[0].result == "skipped" and (.[0].why | startswith(".lintrc,"))' "$T/$CASE/out" > /dev/null \
    || fail "the trigger file main added on trunk was not found: $(cat "$T/$CASE/out")"
}

# Bug: adding a command scans untouched files for unchanged commands too, or bypasses policy approval.
t_lintfield() {
  local pack=.conveyor/project.json
  lintsetup
  lintcmds '[{"files":["*.c"],"run":"$L {files}"}]'
  lintwt a.c one b.c two b.txt three
  echo changed > "$W/a.c"
  lintcmds '[{"files":["*.txt"],"run":"$L {files}"},{"run":"$L {files}","files":["*.c"]}]'
  cp "$R/$pack" "$W/$pack" && git -C "$W" add -f "$pack" || fail "stage the new command"
  lintin 'lintpolicy "$W" HEAD "$(jq -c .lint "$R/$pack")"'
  [ "$RC" = 0 ] && grep -Fxq "$pack" "$T/$CASE/out" || fail "the new command did not require approval"
  jq '.lint.policy = ["rules.cfg"]' "$R/$pack" > "$W/$pack" || fail "change policy"
  lintin 'lintcheck "$W" HEAD'
  [ "$RC" = 0 ] && [ "$(lintargs)" = 'run a.txt b.txt|run a.c' ] || fail "new and unchanged commands got $(lintargs)"

  # Changing the C command, a global setting or the pack's readability must widen the C check too.
  local setting
  for setting in command global unreadable; do
    case $setting in
      command) jq '.lint.commands[1].ratchet = false' "$R/$pack" > "$W/$pack" ;;
      global) jq '.lint.global = true' "$R/$pack" > "$W/$pack" ;;
      unreadable) echo '{' > "$W/$pack" ;;
    esac || fail "$setting setting"
    : > "$STUB/lint-args"
    lintin 'lintcheck "$W" HEAD'
    [ "$RC" = 0 ] && [ "$(lintargs)" = 'run a.txt b.txt|run a.c b.c' ] || fail "$setting pack got $(lintargs)"
  done
}

# Bugs: `conveyor.sh lint` in a card's worktree misses an edit that is not staged or a file that is not tracked, stages
# them, makes a state folder or a base worktree, or exits 0 with findings on the lines the change made. A finding on
# a line it did not touch is counted, not listed. The second command, without {files}, lists the project itself with
# `git ls-files`: it must see the file that is not tracked, as the per-file one does.
t_lintcmd() {
  local before after idx
  lintsetup
  lintcmds '[{"files": ["*.c"], "run": "$L {files}"}, {"files": ["*.c"], "run": "$L"}]'
  lintwt a.c "$(printf 'BAD old\none')"
  rm -rf "$ST"
  echo 'BAD edit' >> "$W/a.c"; echo 'BAD new' > "$W/n.c"
  # status first: it refreshes the index's stat data, which is no change of the lint's.
  before=$(git -C "$W" status --porcelain); git -C "$R" worktree list --porcelain > "$T/$CASE/wt.before"
  idx=$(git -C "$W" rev-parse --git-path index); idx=$(cd "$W" && cksum < "$idx")
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1); RC=$?
  [ "$idx" = "$(cd "$W" && cksum < "$(git -C "$W" rev-parse --git-path index)")" ] || fail "conveyor.sh lint changed the worktree's index"
  after=$(git -C "$W" status --porcelain)
  [ "$RC" = 1 ] && [ "$(grep -cxF '  a.c:3: E1 a bad word' <<<"$out")" = 2 ] && [ "$(grep -cxF '  n.c:1: E1 a bad word' <<<"$out")" = 2 ] \
    && grep -qxF '2 finding(s) on lines this change did not touch: counted, not judged here.' <<<"$out" \
    || fail "conveyor.sh lint did not fail on the edit's and the new file's findings of both commands, the old ones counted (exit $RC): $out"
  [ "$before" = "$after" ] || fail "the worktree changed: '$before' then '$after'"
  [ ! -e "$ST" ] && [ ! -e "$T/$CASE/cards/mainrun" ] && git -C "$R" worktree list --porcelain | cmp -s - "$T/$CASE/wt.before" \
    || fail "conveyor.sh lint made a state folder or a base worktree: $(ls "$ST" "$T/$CASE/cards" 2>&1)"
}

# Bug: a size finding (a code the command lists in complexity) on a line the change made fails `conveyor.sh lint`,
# though the gate, with the base's findings, decides it. It is listed apart, and the exit is 0.
t_lintgate() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c one
  echo 'BIG' >> "$W/a.c"
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1); RC=$?
  [ "$RC" = 0 ] && [ "$out" = "$(printf '%s\n' 'lint command 1 (bash '"$STUB"'/lint {files}): findings: 1' \
    'The gate decides these (a size finding on a line this change made):' '  a.c:2:1: C901 too big')" ] \
    || fail "the size finding was not listed under the gate's, with exit 0 (exit $RC): $out"
}

# A full pool used to leave lint silent. Only a live gate can show the action before the command starts.
t_lintslotwait() {
  lintsetup
  lintcmds '[{"files":["*.c"],"run":"test ! -e ../c7.live && $L {files}"}]'
  fx_wt 'echo two >> a.c' a.c one
  local pool=$T/$CASE/pool fd pid seen=0
  mkdir "$pool" || fail "slot pool"
  exec {fd}>>"$pool/1"
  flock -n "$fd" || fail "hold the only slot"
  # shellcheck disable=SC2016 # expanded by fx_in
  ( fx_in 'unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:$T/$CASE/pool
      lintgate c7 7 "$FXWT" "{}" prompt br &&
      echo three >> "$FXWT/a.c" && git -C "$FXWT" add a.c &&
      lintgate c7 7 "$FXWT" "{}" prompt br land'
    exit "$RC" ) & pid=$!
  # The live file is the only signal that the blocked gate has published the wait.
  if WAIT_CEILING=15 wait_until '[ "$(jq -r .action "$FXWT.live" 2>/dev/null)" = "waiting for a test slot (1 of 1 in use)" ]'; then
    # A command's wait start would reset the step clock in the snapshot.
    jq -e 'has("at") | not' "$FXWT.live" >/dev/null && seen=1
  fi
  flock -u "$fd"
  exec {fd}>&-
  wait "$pid" && [ "$seen" = 1 ] && [ "$(lintargs)" = 'run a.c|run a.c' ] &&
    jq -es '[.[] | select(.step == "lint") | .slotWait] | length == 2 and (.[0] | numbers) >= 1 and .[1] == 0' "$ST/cards.jsonl" >/dev/null ||
    fail "lint did not show and clear its wait or record busy then free slots: $(lintargs) $(cat "$T/$CASE/run.out")"
}

# Bug (issue 2813): the review gate reports a complexity finding on a line the change made and gives it one fix
# session, but `conveyor.sh lint` in that session lists it under "the gate decides these" with exit 0, so the Stop hook
# (lintstop.sh) lets the session end with it, and the gate blocks the card: "lint: N findings left after its fix
# session". The gate writes the finding to <worktree>.briefs/lint.found, so the hook, given {stop_hook_active: false},
# keeps the session going with it (exit 2); the session fixes it, and the gate's pass removes the file.
t_lintgatefound() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c one
  echo BIG >> "$W/a.c"; git -C "$W" add -A || fail "the card's change could not be staged"
  # shellcheck disable=SC2034 # read in fx_in's shell
  FXWT=$W
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintbrief "$FXWT" > /dev/null || exit 3; checked() { :; }
    session() { (cd "$1" && CLAUDE_PROJECT_DIR=$1 bash "$HERE/lintstop.sh" <<<"{\"stop_hook_active\":false}" 2> "$T/$CASE/hook"); echo "hook=$?" >> "$T/$CASE/hookrc"
      cp "$1.briefs/lint.found" "$T/$CASE/found"; sed -i "s/BIG/two/" "$1/a.c"; echo "{}"; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  [ "$(cat "$T/$CASE/hookrc" 2>&1)" = hook=2 ] && grep -qxF '  a.c:2:1: C901 too big' "$T/$CASE/hook" \
    || fail "in the gate's fix session, the Stop hook on input {stop_hook_active: false} let the session end with the gate's complexity finding a.c:2: $(cat "$T/$CASE/hookrc" "$T/$CASE/hook" 2>&1)"
  [ "$(cat "$T/$CASE/found")" = '{"n":1,"file":"a.c","code":"C901","text":"C901 too big","at":null}' ] \
    || fail "the gate did not write its one finding to lint.found: $(cat "$T/$CASE/found" 2>&1)"
  grep -qx 'rc=2' "$T/$CASE/run.out" && [ ! -e "$W.briefs/lint.found" ] \
    || fail "the gate's pass after the fix did not send the fixed change to the review (2), or left lint.found: $(cat "$T/$CASE/run.out")"
}

# Odd data in lint.found (lintfoundread, lintreport): two equal findings in the tree and one of the gate's match one to
# one, a complexity finding's numbers counting as equal; an entry for a finding no longer there changes nothing; an
# empty file is no finding; a line that is not lintfound's object fails with exit 2, naming the line.
t_lintfound() {
  local f
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c one
  printf '@size\n@size\n' >> "$W/a.c"; f=$W.briefs/lint.found; mkdir -p "${f%/*}"
  printf '%s\n' '{"n":1,"file":"a.c","code":"C901","text":"C901 size 9","at":null}' '{"n":1,"file":"gone.c","code":"E1","text":"E1 a bad word","at":null}' > "$f"
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1); RC=$?
  [ "$RC" = 1 ] && [ "$(sed -n '/reported them on this change/,/^[^ ]/p' <<<"$out" | grep -c '^  ')" = 1 ] \
    && grep -qxF '  a.c:2: C901 size 3' <<<"$out" && [ "$(sed -n '/gate decides these/,$p' <<<"$out" | grep -x '  a\.c:3: C901 size 3')" ] \
    || fail "lint.found's one size entry (other numbers) and a stale entry did not fail exactly one of the two equal findings (exit $RC): $out"
  : > "$f"
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1); RC=$?
  [ "$RC" = 0 ] || fail "an empty lint.found failed the lint (exit $RC): $out"
  printf '%s\n' '{"n":1,"file":"a.c","code":"C901","text":"C901 size 3","at":null}' '{"n":1,"file":"a.c","code":"C901"}' > "$f"
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1); RC=$?
  [ "$RC" = 2 ] && grep -qF "lint.found line 2 is not a finding the lint gate wrote: {\"n\":1" <<<"$out" \
    || fail "a lint.found line with no text was taken, or its line not named (exit $RC): $out"
}

# lintratchet on card c7's worktree $W, the change being from its commit: its lines in $T/$CASE/out, exit in RC; then
# each command's reported findings, `<file>:<line>: <text>` joined by `|` and the commands by `;`, in REP.
lintrat() {
  # shellcheck disable=SC2016 # expanded in lintin
  lintin "${1:-}"'lintratchet "$W" "$(git -C "$W" rev-parse HEAD)" c7'
  REP=$(jq -r '[.reported[] | "\(.file):\(.line): \(.text)"] | join("|")' "$T/$CASE/out" 2>/dev/null | paste -sd';' -)
}
# The base worktree is gone, and git lists no worktree of it.
lintgone() { [ ! -e "$T/$CASE/cards/mainrun" ] && ! grep -q 'c7\.lint' <<<"$(git -C "$R" worktree list --porcelain)" || fail "the base worktree is left: $(git -C "$R" worktree list)"; }

# Bugs: a new finding on a line the change did not touch is let through (a definition deleted elsewhere in the file), an
# old one there is reported, a line after a deleted line is compared with the wrong base line, a renamed file's
# findings are all new, and two identical findings in a hunk that replaced a line with one are both matched to it.
t_lintratchet() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c "$(printf '@def\nBAD old\n@use\none')" r.c "$(printf 'BAD x\nl2\nl3\nl4\nl5')" b.c 'BIG a'
  (cd "$W" && printf 'BAD old\n@use\nBAD edit\n' > a.c && git mv r.c s.c && printf 'BAD x\nl2\nl3\nl4\nl5b\n' > s.c && printf 'BIG b\nBIG c\n' > b.c) || fail "the card's change"
  lintrat
  [ "$RC" = 0 ] && [ "$REP" = 'a.c:2: E2 not defined|a.c:3: E1 a bad word|b.c:2: C901 too big' ] \
    || fail "the change's findings are not the lost definition, the edit and one of the two size findings (exit $RC): $REP $(cat "$T/$CASE/out")"
  [ "$(lintargs)" = 'run a.c b.c s.c|run a.c b.c r.c' ] || fail "the base run was not one run on the base paths: $(lintargs)"
  lintgone
}

# Bugs: a size finding on a changed line that base has too is the change's, or is new because its number grew; a
# correctness finding whose number differs from base's is old.
t_lintsize() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c "$(printf 'f() @size\n@num\nend')" b.c 'f() @size'
  printf 'g() @size\n@num\nend\nmore\n' > "$W/a.c"; echo 'g() @size' > "$W/b.c"
  lintrat
  [ "$RC" = 0 ] && [ "$REP" = 'a.c:2: E3 line count 4' ] || fail "the reported findings are not the E3 alone (exit $RC): $REP $(cat "$T/$CASE/out")"
}

# Bugs: a card that tightens a rule in a trigger file is given every old line the new rule fails, as the base run reads
# base's own copy of the file. It reads the tree's. A later command that does not name the file as a trigger reads
# base's copy in its base run, not the copy the first command's run left, so its new finding on a.c is reported.
t_linttighten() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": [".lintwords"], "run": "$L {files}"}, {"files": ["*.c"], "run": "$L {files}"}]'
  lintwt .lintwords xyz a.c "$(printf 'foo\nbar')" b.c foo
  echo foo > "$W/.lintwords"; echo baz >> "$W/a.c"
  lintrat
  [ "$RC" = 0 ] && [ "$REP" = ';a.c:1: W1 foo' ] && [ "$(jq -r .result "$T/$CASE/out" | paste -sd' ' -)" = 'findings findings' ] \
    && [ "$(lintargs)" = 'run a.c b.c|run a.c|run a.c b.c|run a.c' ] \
    || fail "old lines the tightened rule fails were reported, a later command's base run read the tightened file, or no base run was made (exit $RC): $REP $(lintargs) $(cat "$T/$CASE/out")"
}

# Bug (R266): the triggers and lint.policy were synced as one pathspec list, so the policy's :(exclude).lintwords kept
# the tightened trigger out of the base worktree: the base run read the old word, and the untouched a.c:1 was reported.
t_linttightenexclude() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": [".lintwords"], "run": "$L {files}"}]'
  tune '.lint.policy = ["other.cfg", ":(exclude).lintwords"]'
  lintwt .lintwords xyz a.c "$(printf 'foo\nbar')" other.cfg x
  echo foo > "$W/.lintwords"; echo baz >> "$W/a.c"
  lintrat
  [ "$RC" = 0 ] && [ "$REP" = '' ] && [ "$(lintargs)" = 'run a.c|run a.c' ] \
    || fail "with lint.policy [other.cfg, :(exclude).lintwords] the base run did not read the tree's .lintwords (exit $RC): $REP $(lintargs) $(cat "$T/$CASE/out")"
}

# Bug: the triggers and lint.policy kept two sync records. With base's tracked link `config` (to a folder holding
# rules), a card that makes config a folder holding the trigger config/rules, and a policy of config, the second
# command's base run put the policy's record back first (the link again), then the triggers', whose config/rules then
# was deleted through the link: the link's target lost its rules file.
t_lintsynctwolists() {
  local tg=$T/$CASE/target
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": ["config/rules"], "run": "$L {files}"}, {"files": ["*.c"], "run": "$L {files}"}]'
  tune '.lint.policy = ["config"]'
  mkdir -p "$tg" && echo keep > "$tg/rules" && ln -s "$tg" "$R/config" && git -C "$R" add config || fail "main's link"
  lintwt a.c 'BAD old'
  (cd "$W" && rm config && mkdir config && echo new > config/rules && echo two >> a.c) || fail "the card's change"
  lintrat
  [ "$RC" = 0 ] && [ "$(cat "$tg/rules" 2>/dev/null)" = keep ] && [ "$(lintargs)" = 'run a.c|run a.c|run a.c|run a.c' ] \
    || fail "with triggers [config/rules], lint.policy [config] and base's link config to $tg, the target's rules is $(cat "$tg/rules" 2>&1), or a base run was not made (exit $RC): $(lintargs) $(cat "$T/$CASE/out")"
}

# Bug: a card that deletes a trigger config gets a base run that still reads it. Each run notes whether it sees one.
t_lintdeltrigger() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": [".lintwords"], "run": "{ [ -e .lintwords ] && echo has || echo none; } >> '"$STUB"'/seen; $L {files}"}]'
  lintwt .lintwords foo a.c "$(printf 'foo\nBAD old')"
  git -C "$W" rm -q .lintwords || fail "the card's change"
  lintrat
  [ "$RC" = 0 ] && [ "$REP" = '' ] && [ "$(paste -sd' ' "$STUB/seen")" = 'none none' ] \
    || fail "the base run read the deleted config (exit $RC): $(paste -sd' ' "$STUB/seen") $REP $(cat "$T/$CASE/out")"
}

# Bug: a base run that breaks is read as no base finding, so every old finding is reported. It is an execution error.
t_lintbasefail() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "run": "[ -e new.c ] || { echo the base broke; exit 3; }; $L {files}"}]'
  lintwt a.c "$(printf 'BAD old\none')"
  printf 'BAD old\ntwo\n' > "$W/a.c"; echo fine > "$W/new.c"
  lintrat
  [ "$RC" = 0 ] && [ "$(jq -c '[.result, .why, .reported]' "$T/$CASE/out")" = '["error","the base run: it exited 3: the base broke",[]]' ] \
    || fail "the failed base run is not an execution error (exit $RC): $(cat "$T/$CASE/out")"
  lintgone
}

# Bug: a `ratchet: false` command's old findings are judged against a base run. Each is reported, and none is made.
t_lintratchetoff() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "ratchet": false, "run": "$L {files}"}]'
  lintwt a.c "$(printf 'BAD old\none')"
  printf 'BAD old\nBAD new\n' > "$W/a.c"
  lintrat
  [ "$RC" = 0 ] && [ "$REP" = 'a.c:1: E1 a bad word|a.c:2: E1 a bad word' ] && [ "$(lintargs)" = 'run a.c' ] \
    || fail "not every finding was reported, or a base run was made (exit $RC): $REP $(lintargs)"
  lintgone
}

# Bugs: the base run lacks the head's dependency folders (main's link, and a folder worktree.setup filled), runs
# worktree.setup, holds no test slot or more than one, or its worktree is left. Each run notes its folders, the slots
# held in a pool of two that the case makes its own, and where it ran; worktree.setup would leave a file.
t_lintbasedeps() {
  local p=$T/$CASE/pool d
  lintsetup
  lintcmds '[{"files": ["*.c"], "run": "bash '"$STUB"'/deps.sh; $L {files}"}]'
  tune --arg s "touch $STUB/setup-ran" '.linkFromMain = ["node_modules"] | .worktree.setup = $s'
  printf '%s\n' "h=0; for k in 1 2; do flock -n '$p/'\$k true 2>/dev/null || h=\$((h + 1)); done" \
    'echo "$(cd node_modules && pwd -P) $(cd vendor && pwd -P) slots=$h $(pwd -P)" >> "'"$STUB"'/deps"' > "$STUB/deps.sh" || fail "the dependency probe"
  mkdir -p "$R/node_modules" || fail "main's node_modules"
  lintwt .gitignore "$(printf 'node_modules\nvendor')" a.c "$(printf 'BAD old\none')"
  ln -s "$R/node_modules" "$W/node_modules" && mkdir "$W/vendor" && echo two >> "$W/a.c" || fail "the card's worktree"
  lintrat 'unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=2:'"$p"'; '
  d="$(cd "$R/node_modules" && pwd -P) $(cd "$W/vendor" && pwd -P) slots=1"
  [ "$RC" = 0 ] && [ "$REP" = '' ] && [ "$(cat "$STUB/deps")" = "$d $(cd "$W" && pwd -P)"$'\n'"$d $(cd "$T/$CASE" && pwd -P)/cards/mainrun/c7.lint" ] \
    || fail "the base run did not use the head's folders on one slot of its own (exit $RC): $(cat "$STUB/deps") $(cat "$T/$CASE/out")"
  [ ! -e "$STUB/setup-ran" ] || fail "worktree.setup was run"
  lintgone
}

# Bug: a `ratchet: false` command's finding on a line the change did not touch is only counted, so `conveyor.sh lint`
# passes a rule the project wants kept on every line. Each of its findings is listed, a size one too, and fails, under a
# heading that does not call them findings on lines this change made.
t_lintnoratchet() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "ratchet": false, "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c "$(printf 'BAD old\nBIG old')"
  echo two >> "$W/a.c"
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1); RC=$?
  [ "$RC" = 1 ] && [ "$(grep -c '^  a\.c:' <<<"$out")" = 2 ] && grep -qxF '  a.c:1: E1 a bad word' <<<"$out" && grep -qxF '  a.c:2:1: C901 too big' <<<"$out" \
    && grep -qxF 'Findings that fail the check (on lines this change made, and every finding of a ratchet: false command):' <<<"$out" \
    && ! grep -q 'gate decides\|not judged' <<<"$out" || fail "the ratchet: false command's old findings did not fail the lint, each listed (exit $RC): $out"
}

# The pack's one lint command: the size entry, on *.c, a limit of 3 lines, the exempt file .size-exempt.
lintsizecmd() { tune '.lint = {commands: [{files: ["*.c"], size: {file: 3, exempt: ".size-exempt"}}]}'; }
# The gate's run (lintrun) on card c7's change, staged, after the optional code <first>: its exit in RC, its lines in
# $T/$CASE/res, the reported findings in REP, as lintrat gives them.
lintsizegate() {
  git -C "$W" add -A || fail "the card's change could not be staged"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin "${1:-}"'lintrun "$W" "$(git -C "$W" rev-parse HEAD)" c7 "$T/$CASE/res"'
  REP=$(jq -r '[.reported[] | "\(.file):\(.line): \(.text)"] | join("|")' "$T/$CASE/res" 2>/dev/null)
}

# Bugs: at the gate, a new file of limit + 1 lines (its last line with no newline) or a file grown from limit - 1 to
# limit + 1 lines is let through; an exempt file that grows is a finding; an exempt file renamed keeps its exemption
# under its new path; a function's line in the exempt file (path, a tab, its name) exempts its file.
t_lintsizegate() {
  lintsetup; lintsizecmd
  lintwt grow.c "$(printf 'l1\nl2')" old.c "$(printf 'l1\nl2\nl3\nl4\nl5')" mv.c "$(printf 'l1\nl2\nl3\nl4\nl5')" .size-exempt "$(printf 'old.c\nmv.c\nnew.c\tf')"
  (cd "$W" && printf 'l3\nl4\n' >> grow.c && printf 'l1\nl2\nl3\nl4' > new.c && echo l6 >> old.c && git mv mv.c moved.c) || fail "the card's change"
  # lintbasewt notes each call in basewt: the gate removes the base worktree before it returns, so what is left cannot show one was made.
  # shellcheck disable=SC2016 # expanded in lintin
  lintsizegate 'lintbasewt() { touch "$T/$CASE/basewt"; return 1; }; '
  [ "$RC" = 1 ] && [ "$REP" = 'grow.c:4: size 4 lines, limit 3|moved.c:4: size 5 lines, limit 3|new.c:4: size 4 lines, limit 3' ] \
    || fail "the findings are not the grown, the renamed and the new file (exit $RC): $REP $(cat "$T/$CASE/out" "$T/$CASE/res")"
  [ ! -e "$STUB/lint-args" ] && [ ! -e "$T/$CASE/basewt" ] || fail "the size entry ran a command or made a base worktree: $(lintargs)"
}

# Bugs: a card that removes a file's line from the exempt file, and does not change that file, gets no finding for it
# though it is over the limit; the changed exempt file marks the entry triggered, so the gate's lint line says tools
# ran as installed; the brief names a size entry's run as null.
t_lintsizeexempt() {
  lintsetup; lintsizecmd
  lintwt big.c "$(printf 'l1\nl2\nl3\nl4\nl5')" keep.c "$(printf 'l1\nl2\nl3\nl4\nl5')" small.c l1 .size-exempt "$(printf 'big.c\nkeep.c')"
  echo keep.c > "$W/.size-exempt"
  lintsizegate
  [ "$RC" = 1 ] && [ "$REP" = 'big.c:4: size 5 lines, limit 3' ] && [ "$(jq -r '"\(.files) \(.triggered)"' "$T/$CASE/res")" = '3 false' ] \
    || fail "the file no longer exempt is not the one finding, of every *.c file, untriggered (exit $RC): $REP $(cat "$T/$CASE/out" "$T/$CASE/res")"
  # Raw commands and their pathspecs bloated the brief.
  tune '.lint.commands += [{files: ["*.raw"], run: "echo raw-command"}]'
  lintin 'CARDCTL={} lintbrief'
  [ "$RC" = 0 ] && grep -qF 'conveyor.sh lint`' "$T/$CASE/out" && ! grep -Eq 'raw-command|\*\.raw' "$T/$CASE/out" \
    || fail "the lint brief lost the wrapper or dumped a raw command: $(cat "$T/$CASE/out")"
  grep -qxF -e '- lint command 1: no file over 3 lines unless the exempt file `.size-exempt` names it, on `*.c`' "$T/$CASE/out" \
    || fail "the brief does not name the size entry: $(cat "$T/$CASE/out")"
}

# Bug: the gate reads the exempt file from the worktree, so a card lets a new file over the limit through by naming it
# in an exempt file that git ignores and so never lands.
t_lintsizeignored() {
  lintsetup; lintsizecmd
  lintwt .gitignore .size-exempt small.c l1
  printf 'l1\nl2\nl3\nl4\n' > "$W/new.c" && echo new.c > "$W/.size-exempt" || fail "the card's change"
  lintsizegate
  [ "$RC" = 1 ] && [ "$REP" = 'new.c:4: size 4 lines, limit 3' ] \
    || fail "the ignored exempt file naming new.c exempted it at the gate (exit $RC): $REP $(cat "$T/$CASE/out" "$T/$CASE/res")"
}

# Bug: the gate reads a staged exempt file that is a link as its blob, the target's name, so a card exempts a new
# file over the limit by making the exempt file a link to it.
t_lintsizelink() {
  lintsetup; lintsizecmd
  lintwt small.c l1
  (cd "$W" && printf 'l1\nl2\nl3\nl4\n' > new.c && ln -s new.c .size-exempt) || fail "the card's change"
  lintsizegate
  [ "$RC" = 1 ] && [ "$REP" = 'new.c:4: size 4 lines, limit 3' ] \
    || fail "the staged .size-exempt link to new.c exempted it at the gate (exit $RC): $REP $(cat "$T/$CASE/out" "$T/$CASE/res")"
}

# Bug: a tracked absolute link `config` in base, which the card makes a folder holding config/ruff.toml (a trigger),
# has the base run's copy of ruff.toml written through the link into its target folder, and the next sync deletes
# there. Calls lintsync twice, as two commands' base runs do: the copy, then putting base back.
t_lintsynclink() {
  local tg=$T/$CASE/target
  lintsetup
  mkdir -p "$tg" && ln -s "$tg" "$R/config" && git -C "$R" add config || fail "main's link"
  lintwt a.c one
  git -C "$R" worktree add -q --detach "$T/$CASE/bw" || fail "the base worktree"
  (cd "$W" && rm config && mkdir config && echo 'line-length = 1' > config/ruff.toml) || fail "the card's change"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'lintindex "$W" "$T/$CASE/ix" && b=$(git -C "$W" rev-parse HEAD) && bw=$T/$CASE/bw
    lintsync "$W" "$T/$CASE/ix" "$b" "$bw" "$T/$CASE/s" "$T/$CASE/rec" 1 config/ruff.toml || exit 3
    [ ! -L "$bw/config" ] && [ "$(cat "$bw/config/ruff.toml")" = "line-length = 1" ] || exit 4
    [ -z "$(ls -A "'"$tg"'")" ] || exit 5
    lintsync "$W" "$T/$CASE/ix" "$b" "$bw" "$T/$CASE/s" "$T/$CASE/rec" || exit 6
    [ "$(readlink "$bw/config")" = "'"$tg"'" ] || exit 7'
  [ "$RC" = 0 ] && [ -z "$(ls -A "$tg")" ] \
    || fail "lintsync config/ruff.toml over base's link config (exit $RC: 3 sync failed, 4 no folder copy, 5 written into the target, 6 put-back failed, 7 link not back) left the target: $(ls -A "$tg") $(cat "$T/$CASE/out")"
}

# Bug (R264): a trigger file `config` that the card makes in place of base's folder config (config/old.toml) failed the
# sync, so the base run did not run: rm -f cannot delete a folder. The base worktree gets the file, and putting base
# back gives the folder and its file again. Calls lintsync twice, as two commands' base runs do.
t_lintsyncdir() {
  lintsetup
  lintwt config/old.toml old a.c one
  git -C "$R" worktree add -q --detach "$T/$CASE/bw" || fail "the base worktree"
  (cd "$W" && git rm -rq config && echo 'line-length = 1' > config) || fail "the card's change"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'lintindex "$W" "$T/$CASE/ix" && b=$(git -C "$W" rev-parse HEAD) && bw=$T/$CASE/bw
    lintsync "$W" "$T/$CASE/ix" "$b" "$bw" "$T/$CASE/s" "$T/$CASE/rec" 1 config || exit 3
    [ -f "$bw/config" ] && [ "$(cat "$bw/config")" = "line-length = 1" ] || exit 4
    lintsync "$W" "$T/$CASE/ix" "$b" "$bw" "$T/$CASE/s" "$T/$CASE/rec" || exit 5
    [ "$(cat "$bw/config/old.toml")" = old ] || exit 6'
  [ "$RC" = 0 ] || fail "lintsync of the file config over base's folder config (exit $RC: 3 sync failed, 4 no file copy, 5 put-back failed, 6 folder not back): $(cat "$T/$CASE/out")"
}

# Bugs: `conveyor.sh size --list` leaves out a file over the limit (one the exempt file names: the list is what it
# names; one not tracked yet; one only the worktree it was called in has, not main), lists a file at the limit (edge.c,
# three lines) or one under an excluded folder, prints more than the path, or makes a state folder. It is called in a
# subfolder of card c7's worktree, so the paths are from the worktree's top.
t_lintsizelist() {
  local out
  lintsetup
  tune '.lint = {commands: [{files: ["*.c", ":(exclude)gen/*"], size: {file: 3, exempt: ".size-exempt"}}]}'
  lintwt big.c "$(printf 'l1\nl2\nl3\nl4\nl5')" at.c "$(printf 'l1\nl2\nl3')" edge.c "$(printf 'l1\nl2\nl3')" \
    gen/huge.c "$(printf 'l1\nl2\nl3\nl4\nl5')" .size-exempt big.c
  rm -rf "$ST"
  (cd "$W" && printf 'l1\nl2\nl3\nl4' > new.c && printf 'l4\n' >> at.c) || fail "the card's change"
  out=$(cd "$W/gen" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" size --list 2>&1); RC=$?
  [ "$RC" = 0 ] && [ "$out" = "$(printf 'at.c\nbig.c\nnew.c')" ] \
    || fail "size --list is not the worktree's three files over the limit, the excluded one left out (exit $RC): $out"
  [ ! -e "$ST" ] && [ ! -e "$T/$CASE/cards/mainrun" ] || fail "conveyor.sh size --list made a state folder: $(ls "$ST" "$T/$CASE/cards" 2>&1)"
  # Bug (R263): a list that could not be written (a full disk) still exited 0, as rm was the last command. The sort
  # here fails as a write to /dev/full does, which macOS has not.
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'sort() { echo "sort: write failed: standard output: No space left on device" >&2; return 2; }; lintsizelist "$W"'
  [ "$RC" = 2 ] || fail "lintsizelist whose sort could not write the list exited $RC, not sort's 2: $(cat "$T/$CASE/out")"
}

# Bug (R262): a tracked folder made a link to a folder outside the worktree had the files there counted, under the
# tracked paths: `conveyor.sh size --list` named a file the worktree does not hold. A file under a link is not counted.
t_lintsizelinkdir() {
  local out
  lintsetup
  tune '.lint = {commands: [{files: ["*.c"], size: {file: 3, exempt: ".size-exempt"}}]}'
  lintwt sub/big.c "$(printf 'l1\nl2\nl3\nl4\nl5')" small.c l1
  mkdir -p "$T/$CASE/outside" && printf 'l1\nl2\nl3\nl4\nl5\n' > "$T/$CASE/outside/big.c" \
    && rm -rf "$W/sub" && ln -s "$T/$CASE/outside" "$W/sub" || fail "the card's change"
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" size --list 2>&1); RC=$?
  [ "$RC" = 0 ] && [ -z "$out" ] || fail "size --list counted sub/big.c through the link sub to a folder outside the worktree (exit $RC): $out"
}

# Bug: doctor says nothing of a lint command that cannot run, or runs one with no file to read. Each of five stub
# commands gives its line: ok, findings, missing, error, empty; a size entry, run in the engine, its findings on the
# fixture's two-line .gitignore. lintdoctor is called alone: doctor's other checks
# need a whole setup, and doctor() only prints what it prints.
t_lintdoctor() {
  lintsetup
  lintcmds '[{"files": ["*.txt"], "run": "$L {files}"}, {"files": ["*.txt"], "run": "echo a.txt:1: E1 x; echo a.txt:2: E2 y; exit 1"},
    {"files": ["*.txt"], "run": "echo lint: missing ruff; exit 127"}, {"files": ["*.txt"], "run": "echo the config is bad; echo more; exit 2"},
    {"files": ["*.py"], "run": "$L {files}"}, {"files": [".gitignore"], "size": {"file": 1, "exempt": "none"}}]'
  lintin 'lintdoctor'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/out")" = "$(printf '%s\n' "lint command 1 (bash $STUB/lint {files}): ok" \
    'lint command 2 (echo a.txt:1: E1 x; echo a.txt:2: E2 y; exit 1): findings: 2' 'lint command 3 (echo lint: missing ruff; exit 127): missing: ruff' \
    'lint command 4 (echo the config is bad; echo more; exit 2): error: the config is bad' "lint command 5 (bash $STUB/lint {files}): empty" \
    'lint command 6 (size, limit 1 lines): findings: 1')" ] \
    || fail "doctor's lint lines are not ok, findings, missing, error, empty and the size entry's findings: $(cat "$T/$CASE/out")"
  [ "$(lintargs)" = 'run a.txt' ] || fail "the per-file command was not run on one tracked file alone, or the empty one was run: $(lintargs)"
}

# Bug (R265): a pathspec git refuses made git ls-files fail with its error thrown away, so doctor said `empty`. It
# says error, with git's line.
t_lintdoctorgit() {
  lintsetup
  lintcmds '[{"files": [":(glob,literal)*.txt"], "run": "$L {files}"}]'
  lintin 'lintdoctor'
  [ "$RC" = 0 ] && [[ $(cat "$T/$CASE/out") == "lint command 1 (bash $STUB/lint {files}): error: fatal: "*incompatible* ]] \
    || fail "doctor did not give git's error for files [':(glob,literal)*.txt'] (exit $RC): $(cat "$T/$CASE/out")"
  # The first git ls-files, of every tracked path, gives git's line too: run on a main checkout that is no repository.
  mkdir -p "$T/$CASE/norepo" "$T/$CASE/probe"
  lintin 'MAIN=$T/$CASE/norepo GIT_CEILING_DIRECTORIES=$T/$CASE lintprobe '"'"'{"files": ["*.txt"], "run": "true"}'"'"' "$T/$CASE/probe"'
  [ "$RC" = 0 ] && [[ $(cat "$T/$CASE/out") == "error: fatal: not a git repository"* ]] \
    || fail "lintprobe on the main checkout $T/$CASE/norepo, no repository, did not give git's error (exit $RC): $(cat "$T/$CASE/out")"
}

# Bug: a pipe into a reader that ends early (grep -q, head -1, sed q, awk exit) failed a case by chance under the
# runner's pipefail, when its writer was still writing. The test lint (.conveyor/test-lint.sh) names lines 1 to 7, one
# for each reader form, and passes the fix forms, a ||, the lines marked "# pipe: <why>" and a comment. Each pipe is
# built from $p, so this file's own lines hold none.
t_linttestpipe() {
  local p='|' f="$T/$CASE/a.test.sh" out rc
  mkdir -p "$T/$CASE"
  printf '%s\n' "x $p grep -qF y" "x $p grep -c -q y" "x $p head -1" "x $p head -n 1" "x $p sed q" "x $p sed -n '1{p;q}'" \
    "x $p awk '/y/ {exit}'" 'grep -q y <<<"$v"' 'grep -q y file' "x $p grep -c y" "x $p sed -n 1p" "x $p$p grep -q y" \
    "x $p grep -q y # pipe: one short line" '# pipe: one short line' "x $p head -1" "# x $p grep -q y" > "$f"
  out=$(bash "$SRC/../.conveyor/test-lint.sh" "$f"); rc=$?
  [ "$rc" = 1 ] && [ "$(grep "^$f:" <<<"$out" | cut -d: -f2 | paste -sd' ')" = '1 2 3 4 5 6 7' ] \
    || fail "the test lint did not name exactly the seven pipes into an early reader of $f (exit $rc): $out"
}

# Bug: with no file named, the pipe check skipped hooks/*.test.sh and a helper under a tests folder: name both.
t_linttestpipedefault() {
  local p='|' r="$T/$CASE/r" out
  mkdir -p "$r/.conveyor" "$r/hooks" "$r/a/tests" "$r/conveyor/lib" && cp "$SRC/../.conveyor/test-lint.sh" "$r/.conveyor/" \
    && cp "$SRC/lib/shscan.awk" "$r/conveyor/lib/" && git -C "$r" init -q # the lint loads shscan.awk from the checkout
  printf '%s\n' "x $p grep -q y" | tee "$r/hooks/h.test.sh" > "$r/a/tests/b-helper.sh"
  out=$(bash "$r/.conveyor/test-lint.sh")
  [ "$(grep -o '^[a-z/.-]*:1:' <<<"$out" | sort | paste -sd' ')" = 'a/tests/b-helper.sh:1: hooks/h.test.sh:1:' ] \
    || fail "the default test lint run in $r did not name the pipe of hooks/h.test.sh and a/tests/b-helper.sh: $out"
}

# Bug: a pack with no lint field gets lint lines from doctor or a lint run, or fails. There is nothing to say.
t_lintnone() {
  lintsetup
  lintwt a.c BAD
  echo BAD >> "$W/a.c"
  lintin 'lintdoctor && lintcheck "$W" "$(git -C "$W" rev-parse HEAD)"'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/out" ] && [ ! -e "$STUB/lint-args" ] || fail "a pack with no lint field gave lint results (exit $RC): $(cat "$T/$CASE/out")"
  out=$(cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1) && [ "$out" = "conveyor lint: the pack $R/.conveyor/project.json sets no lint commands" ] \
    || fail "conveyor.sh lint with no lint field: $out"
}

# Bug: the review gate took a clean-pass mark beside the worktree (<worktree>.lintstop: the staged tree, HEAD and the
# lint field's hash), which the card session can write, as a lint pass, and ran no linter: a staged `echo $1`, which
# ShellCheck fails (SC2086), got a `pass` lint line. With a forged .linted too, no gate ran a linter. The gate runs
# the lint whatever files lie beside the worktree; the stub linter stands in for ShellCheck, `echo $1` its word.
t_lintstopforged() {
  lintsetup; lintcmds '[{"files": ["*.sh"], "run": "$L {files}"}]'
  # shellcheck disable=SC2016 # the script's text
  lintwt a.sh '#!/bin/bash' .lintwords 'echo $1'
  # shellcheck disable=SC2016 # the script's text
  echo 'echo $1' >> "$W/a.sh"; git -C "$W" add -A || fail "the card's change could not be staged"
  # shellcheck disable=SC2034 # read in fx_in's shell
  FXWT=$W
  # The marks as the session can write them: the hashes are of files and git objects it can read.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'packget lint l && h=$(git -C "$FXWT" rev-parse HEAD) && (lintpassed "$FXWT" "$h" "$l") \
      && printf "%s\t%s\t%s\n" "$(git -C "$FXWT" write-tree)" "$h" "$(git hash-object --stdin <<<"$l")" > "$FXWT.lintstop" || exit 3
    session() { echo "fix session" >> "$STUB/did"; return 1; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  [ -s "$STUB/lint-args" ] && grep -qx rc=1 "$T/$CASE/run.out" && [ "$(cat "$STUB/did" 2>/dev/null)" = 'fix session' ] \
    && [ "$(st 'select(.step == "lint") | "\(.result) \(.lint.gate) \(.lint.commands[0].reported[0].text)"')" = 'findings review W1 echo $1' ] \
    || fail "the review gate took the forged marks as a pass: lint runs $(lintargs); $(cat "$T/$CASE/run.out"); $(st 'select(.step == "lint")')"
}
