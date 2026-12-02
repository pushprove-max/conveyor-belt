#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the bug-card lock (bugproof.sh buglock(), bugunlock(); #2077): the tests a bug card's proof showed
# failing without the fix are locked for its fix and test-fix sessions, and only an accepted review finding that names
# one unlocks it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/bugproof.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"

# Bug it catches: a proved bug test was not locked, so a fix or test-fix session could weaken it with the file tools
# until it passed; a test file the proof ran that passed without the fix was locked too; the session could edit the
# lock itself. The change adds a.test.sh, which fails on main, and b.test.sh, which passes there, each run alone through
# test.fileCommand (its logs name each file's result). After the proof the lock holds its own path and a.test.sh alone,
# out of the staged change, and the Edit hooks of the card's own settings (cardsettings()) refuse an Edit of a.test.sh
# and of the lock and allow one of the fix a.txt and of b.test.sh. A run that wrote no logs names no file: of its one
# file it says that one failed, of two neither (bugfailed()). Findings at paths that end or start the same, or at the
# lock itself, a finding at the code that cites the test as its proof and an UNPROVEN line on the test unlock nothing
# (a review line that was no accepted finding at the test unlocked it); a finding at a test's line, as ./<test> or by
# the worktree's absolute path or its real path as the judge reads them (judgemarks()), takes that line out and keeps
# the other (the lock looked up the path as written, so a finding the judge accepted left the test locked); the last one
# taken out removes the lock; no test file clears it. The worktree is given by a link for the real-path finding, so its
# real path differs from the given path on every host (a test folder with no link has the same path both ways, and a
# lock that did not take the real path away still passed).
t_buglock() {
  local h out d=$T/$CASE
  TUNE='.test.fileCommand = "bash"' FIX='echo two >> a.txt; echo true > b.test.sh' bugtest 'grep -qx two a.txt'
  [ "$RC" = 0 ] && [ "$(cat "$FXWT/.claude/bugfix-lock" 2>&1)" = $'.claude/bugfix-lock\na.test.sh' ] \
    || fail "the proof of a.test.sh (fails on main) and b.test.sh (passes there) did not lock a.test.sh alone (exit $RC): $(cat "$FXWT/.claude/bugfix-lock" "$FXWT.unfixed" 2>&1)"
  git -C "$FXWT" add -A && ! git -C "$FXWT" diff --cached --name-only | grep -q bugfix-lock \
    || fail "the lock joined the card's change: $(git -C "$FXWT" diff --cached --name-only)"
  fx_in 'cd "$R" && cardsettings "$FXWT.settings"' || fail "the card settings: $(cat "$d/run.out")"
  # The generic hooks, behind the dispatcher (the fixture pack's own hook is a file this worktree does not hold).
  h=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Edit|Write|MultiEdit") | .hooks[].command | select(test("guard-dispatch"))' "$FXWT.settings")
  [[ $h == *bugfix-test-lock.sh* && $h != *$'\n'* ]] || fail "the card's Edit hooks are not one dispatcher call that runs bugfix-test-lock.sh: $h"
  edit() { # <path>: the Edit hooks' answer to an Edit of <path>, and rc=<exit>
    jq -cn --arg f "$FXWT/$1" '{tool_name: "Edit", tool_input: {file_path: $f, old_string: "a", new_string: "b"}}' > "$d/call"
    (cd "$FXWT" && CONVEYOR_HOOK_FIRE_LOG=$d/fire.jsonl CLAUDE_PROJECT_DIR=$FXWT sh -c "$h" < "$d/call" 2>&1; echo "rc=$?")
  }
  out=$(edit a.test.sh); [[ $out == *'a.test.sh is a proved failing test'* && $out == *rc=2 ]] \
    || fail "the Edit hooks given $(cat "$d/call") did not refuse the Edit of the proved test: $out"
  out=$(edit .claude/bugfix-lock); [[ $out == *"Conveyor's lock"* && $out == *rc=2 ]] \
    || fail "the Edit hooks given $(cat "$d/call") did not refuse the Edit of the lock: $out"
  for f in a.txt b.test.sh; do
    out=$(edit "$f"); [ "${out##*$'\n'}" = rc=0 ] || fail "the Edit hooks given $(cat "$d/call") refused it: $out"
  done
  # Each review is read as cardfix() reads it: numbered() of the review beside the worktree.
  printf '%s\n' '[P1] sub/a.test.sh:3 is wrong.' '[P2] xa.test.sh:2 is wrong.' '[P2] .claude/bugfix-lock:1 is wrong.' \
    '[P1] a.txt:1 writes the wrong word. Proof: a.test.sh:1 fails' 'UNPROVEN: a.test.sh:1 may check the wrong word' > "$d/f1"
  printf '%s\n' '[P2] `./a.test.sh:12`: the test checks the wrong line.' > "$d/f2"
  ln -s "$FXWT" "$d/wt"
  printf '%s\n' "[P1] $(cd "$FXWT" && pwd -P)/b.test.sh:1 is wrong." > "$d/f3"
  printf '%s\n' "[P1] $d/wt/a.test.sh:1 is wrong." > "$d/f4"
  fx_in 'un() { cp "$T/$CASE/$1" "$FXWT.review" && bugunlock "${2:-$FXWT}" "$(numbered "$FXWT")"; }
    buglock "$FXWT" a.test.sh b.test.sh && un f1 && cp "$FXWT/.claude/bugfix-lock" "$T/$CASE/lock1" \
    && un f2 && cp "$FXWT/.claude/bugfix-lock" "$T/$CASE/lock2" \
    && un f3 "$T/$CASE/wt" && [ ! -e "$FXWT/.claude/bugfix-lock" ] && echo "gone" \
    && buglock "$FXWT" a.test.sh && un f4 "$T/$CASE/wt" && [ ! -e "$FXWT/.claude/bugfix-lock" ] && echo "gone by link" \
    && buglock "$FXWT" a.test.sh && buglock "$FXWT" && [ ! -e "$FXWT/.claude/bugfix-lock" ] && echo "cleared" \
    && echo "nologs $(bugfailed "$T/$CASE/none" 1 1 x.test.sh | tr "\n" " ")/$(bugfailed "$T/$CASE/none" 1 2 x.test.sh y.test.sh)/"' \
    || fail "bugunlock: $(cat "$d/run.out")"
  [ "$(cat "$d/lock1")" = $'.claude/bugfix-lock\na.test.sh\nb.test.sh' ] || fail "the finding $(cat "$d/f1") changed the lock: $(cat "$d/lock1")"
  [ "$(cat "$d/lock2")" = $'.claude/bugfix-lock\nb.test.sh' ] || fail "the finding $(cat "$d/f2") did not unlock a.test.sh alone: $(cat "$d/lock2")"
  [ "$(cat "$d/run.out")" = $'gone\ngone by link\ncleared\nnologs x.test.sh //' ] \
    || fail "the finding $(cat "$d/f3") or $(cat "$d/f4") (worktree given as $d/wt) did not unlock the last test and remove the lock, buglock with no file did not clear it, or a run with no logs named files it cannot know: $(cat "$d/run.out")"
}

# Bug it catches: an accepted review finding that names a proved test did not unlock it before the fix round, so the
# fix session could not correct a test the judge found wrong; or a declined finding unlocked one. The review pass runs
# as card() runs it (jpasses(): the real cardreview(), judge and cardfix()). The review names a.test.sh and b.test.sh;
# the judge accepts the first and declines the second, and the fix session sees the lock without a.test.sh alone.
t_buglockfix() {
  judging "[$(issue 7 2026-01-01)]"
  # The build's first run (jpasses(), in the worktree) stands in for the proof's buglock() (t_buglock checks it): it
  # adds the tests and writes the lock, kept out of the change by git's exclude file. Its run in the fix session keeps
  # the lock that session sees.
  cat > "$STUB/build" <<'EOF'
if [ -e .claude/bugfix-lock ]; then cp .claude/bugfix-lock "$STUB/lockseen"; echo three >> a.txt
else echo two >> a.txt; echo 'grep -qx two a.txt' > a.test.sh; echo true > b.test.sh; mkdir -p .claude
  printf '%s\n' .claude/bugfix-lock a.test.sh b.test.sh > .claude/bugfix-lock
  echo /.claude/bugfix-lock >> "$(git rev-parse --path-format=absolute --git-path info/exclude)"; fi
EOF
  # P1: a NO-GO of new P2 findings alone files them and gets no fix round (loopstop(): new-p2).
  # The UNPROVEN line on b.test.sh goes to no judge and stays in the review the fix round reads: it unlocks nothing.
  printf '%s\n' '[P1] a.test.sh:1 the test checks the wrong word. Proof: a.test.sh:1' '[P2] b.test.sh:1 the test checks nothing. Proof: b.test.sh:1' \
    'UNPROVEN: b.test.sh:1 may check nothing' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf '%s\n' 'F1 ACCEPT: harm: the test checks the wrong word. Cost to every card: none' 'F2 DECLINE: its claim is wrong: the test is right' > "$STUB/judge.1"
  jpasses 1
  [ "$(cat "$STUB/lockseen" 2>&1)" = $'.claude/bugfix-lock\nb.test.sh' ] \
    || fail "the fix session after the judge accepted the finding on a.test.sh and declined the one on b.test.sh did not see a.test.sh alone unlocked: $(cat "$STUB/lockseen" 2>&1); sessions: $(cat "$STUB/sessions" 2>&1); $(st '[.step, .result, .reason] | tojson' | tr '\n' ' ')"
}
