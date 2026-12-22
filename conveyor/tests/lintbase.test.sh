#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: main's complexity findings list (<worktree>.briefs/lint.base: lintbaseprep(), lintbasebuild(),
# lintpolicychanged() and lintreport(), conveyor/lib/lintreport.sh; shared lintkind()/lintmatch(), conveyor/lib/lint.sh;
# session(), conveyor/lib/session.sh) and its Stop hook behavior (conveyor/lintstop.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

. "$(dirname "${BASH_SOURCE[0]}")/helpers/lint.sh"

# Run `conveyor.sh lint` in <worktree> (default $W), storing output in OUT and exit code in RC.
lb_lint() {
  local wt=${1:-$W}
  OUT=$(cd "$wt" && CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" lint 2>&1); RC=$?
}

# Build main's complexity list for <worktree> (default $W) via lintbaseprep().
lb_prep() {
  local wt=${1:-$W}
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'lintbaseprep "'"$wt"'"'
  [ "$RC" = 0 ] || fail "lintbaseprep failed (exit $RC): $(cat "$T/$CASE/out")"
}

# Bug it catches (D1, #3977): `conveyor.sh lint` passed a new complexity finding in a function main has without that
# finding, so the gate started an extra fix session. Also checks empty lint.base and one-to-one duplicate matching.
t_lintbasenew() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c "$(printf 'one\ntwo\n')"
  lb_prep
  [ -f "$W.briefs/lint.base" ] && [ ! -s "$W.briefs/lint.base" ] \
    || fail "expected empty lint.base for clean main: $(ls -la "$W.briefs" 2>&1)"
  printf 'BIG\ntwo\n' > "$W/a.c"
  lb_lint
  [ "$RC" = 1 ] && grep -qxF '  a.c:1:1: C901 too big' <<<"$OUT" \
    && ! grep -q 'The gate decides these' <<<"$OUT" \
    || fail "new complexity finding in existing function did not fail (exit $RC): $OUT"
  # Duplicate findings in one hunk match one to one: one entry in lint.base lets one stay under "The gate decides these"
  # and fails the second.
  printf '%s\n' '{"n":1,"file":"a.c","code":"C901","text":"C901 size 9","at":1}' > "$W.briefs/lint.base"
  printf '@size\n@size\n' > "$W/a.c"
  lb_lint
  [ "$RC" = 1 ] \
    && [ "$(sed -n '/Findings that fail the check/,/^[^ ]/p' <<<"$OUT" | grep -c '^  a\.c:')" = 1 ] \
    && [ "$(sed -n '/The gate decides these/,/^[^ ]/p' <<<"$OUT" | grep -c '^  a\.c:')" = 1 ] \
    || fail "duplicate complexity findings did not match lint.base one to one (exit $RC): $OUT"
}

# Bug it catches (D2, #3977): a function main already had over the complexity limit failed `conveyor.sh lint` when the
# change touched it and its number changed, or when its file was renamed.
t_lintbaseexisting() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c "$(printf 'fn() @size\nend')" r.c "$(printf 'fn() @size\nline2\nline3\nline4\nline5\nline6\nline7\nline8')"
  lb_prep
  printf 'fn_changed() @size\nend\nmore\n' > "$W/a.c"
  (cd "$W" && git mv r.c s.c && printf 'fn_renamed() @size\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nmore\n' > s.c) || fail "rename and edit"
  lb_lint
  [ "$RC" = 0 ] \
    && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qxF '  a.c:1: C901 size 3' <<<"$OUT" \
    && grep -qxF '  s.c:1: C901 size 9' <<<"$OUT" \
    || fail "existing complexity findings whose number changed or whose file was renamed did not pass under gate (exit $RC): $OUT"
}

# Bug it catches (D3, #3977): a complexity finding in a new file passed `conveyor.sh lint` when no lint.base existed.
t_lintbasenewfile() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c one
  [ ! -e "$W.briefs/lint.base" ] || fail "unexpected lint.base before prep"
  echo 'BIG' > "$W/new.c"
  lb_lint
  [ "$RC" = 1 ] && grep -qxF '  new.c:1:1: C901 too big' <<<"$OUT" \
    && ! grep -q 'The gate decides these' <<<"$OUT" \
    || fail "complexity finding in new file with no lint.base did not fail (exit $RC): $OUT"
}

# Bug it catches (D4, #3977): `conveyor.sh lint` failed instead of falling back to "The gate decides these" when
# lint.base was missing, unreadable/corrupt (bad JSON, at: null, directory), or when the card changed a trigger or
# lint.policy file.
t_lintbasefallback() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": [".lintwords"], "complexity": ["C901"], "run": "$L {files}"}]'
  tune '.lint.policy = ["rules.cfg"]'
  lintwt a.c one .lintwords xyz rules.cfg v1
  echo 'BIG' >> "$W/a.c"

  # 1. Missing lint.base
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qxF '  a.c:2:1: C901 too big' <<<"$OUT" \
    || fail "missing lint.base did not pass under gate (exit $RC): $OUT"

  # 2. Corrupt JSON line
  mkdir -p "$W.briefs" && printf '{not json\n' > "$W.briefs/lint.base"
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qF 'lint.base line 1' <<<"$OUT" \
    || fail "corrupt lint.base did not pass under gate (exit $RC): $OUT"

  # 3. Invalid base entry (at: null is rejected for base)
  printf '%s\n' '{"n":1,"file":"a.c","code":"C901","text":"C901 too big","at":null}' > "$W.briefs/lint.base"
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qF 'lint.base line 1' <<<"$OUT" \
    || fail "at:null in lint.base did not pass under gate (exit $RC): $OUT"

  # 4. Unreadable path (directory)
  rm -f "$W.briefs/lint.base" && mkdir -p "$W.briefs/lint.base"
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qF 'could not be read' <<<"$OUT" \
    || fail "directory lint.base did not pass under gate (exit $RC): $OUT"
  rmdir "$W.briefs/lint.base"

  # 5. Valid empty lint.base + changed trigger file
  lb_prep
  echo other > "$W/.lintwords"
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    || fail "changed trigger file did not fall back to gate (exit $RC): $OUT"

  # 6. Restore trigger, change lint.policy file
  echo xyz > "$W/.lintwords"
  echo v2 > "$W/rules.cfg"
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    || fail "changed lint.policy file did not fall back to gate (exit $RC): $OUT"

  # 7. Missing lint.base.hash falls back to gate
  echo v1 > "$W/rules.cfg"
  rm -f "$W.briefs/lint.base.hash"
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qF 'lint.base.hash could not be read' <<<"$OUT" \
    || fail "missing lint.base.hash did not fall back to gate (exit $RC): $OUT"

  # 8. Malformed lint.base.hash (extra line / wrong key) falls back to gate
  printf 'bad-key\n' > "$W.briefs/lint.base.hash"
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qF 'lint.base.hash line 1' <<<"$OUT" \
    || fail "malformed lint.base.hash did not fall back to gate (exit $RC): $OUT"
}

# Bug it catches (D5, #3977): the Stop hook let a session end with a new complexity finding because `conveyor.sh lint`
# exited 0 instead of 1.
t_lintbasestop() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c one
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'CARDCTL={} lintbrief "'"$W"'" > /dev/null && lintbaseprep "'"$W"'"'
  [ "$RC" = 0 ] || fail "lintbrief/lintbaseprep failed: $(cat "$T/$CASE/out")"
  echo 'BIG' >> "$W/a.c"
  (cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards CLAUDE_PROJECT_DIR=$W bash "$SRC/lintstop.sh" <<<"{\"stop_hook_active\":false}" 2> "$T/$CASE/hook"); RC=$?
  [ "$RC" = 2 ] && grep -qxF '  a.c:2:1: C901 too big' "$T/$CASE/hook" \
    || fail "Stop hook did not send session back (exit 2) with a.c:2 (got $RC): $(cat "$T/$CASE/hook" 2>&1)"
}

# Bug it catches (D6, #3977): a card whose base commit changed kept the old base's lint.base, two cards on the same base
# re-ran the base linter, non-complexity commands ran during base prep, or a failing base command wrote a partial cache.
t_lintbasecache() {
  local w2
  lintsetup
  lintcmds '[{"files": ["*.md"], "run": "$L {files}"}, {"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c one notes.md hi
  # shellcheck disable=SC2016 # expanded in lintin; calls real session() with apitries stubbed so the real caller runs
  lintin '. "$SRC/lib/session.sh" && usdstop() { :; }; assumedshown() { :; }; treeof() { :; }; claudedyn() { :; }; replyout() { :; }; assumedkeep() { :; }; hiddenseen() { :; }; seat() { echo "{\"agent\":\"claude\"}"; }
    apitries() { echo "{}"; }
    session "'"$W"'" "prompt" build >/dev/null'
  [ "$RC" = 0 ] || fail "session() failed (exit $RC): $(cat "$T/$CASE/out")"
  [ "$(lintargs)" = 'run a.c' ] || fail "base prep ran wrong commands (expected only complexity command on a.c): $(lintargs)"
  [ -f "$W.briefs/lint.base" ] && [ ! -s "$W.briefs/lint.base" ] || fail "first base should have no complexity findings"

  # Second card on the same base commit reuses the cache with no second linter run.
  w2=$T/$CASE/cards/c8
  git -C "$R" worktree add -q --detach "$w2" || fail "second worktree"
  lb_prep "$w2"
  [ "$(lintargs)" = 'run a.c' ] || fail "second card on same base re-ran linter: $(lintargs)"
  [ -f "$w2.briefs/lint.base" ] && [ ! -s "$w2.briefs/lint.base" ] || fail "second card did not receive cached empty lint.base"

  # Advance main to add a complexity finding, move card's base to the new commit, and invoke session() again.
  printf 'BIG\n' > "$R/a.c" && git -C "$R" add a.c && git -C "$R" commit -qm big || fail "advance main"
  git -C "$W" reset -q --hard "$(git -C "$R" rev-parse HEAD)" || fail "move card base"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin '. "$SRC/lib/session.sh" && usdstop() { :; }; assumedshown() { :; }; treeof() { :; }; claudedyn() { :; }; replyout() { :; }; assumedkeep() { :; }; hiddenseen() { :; }; seat() { echo "{\"agent\":\"claude\"}"; }
    apitries() { echo "{}"; }
    session "'"$W"'" "prompt" fix >/dev/null'
  [ "$RC" = 0 ] || fail "second session() failed (exit $RC): $(cat "$T/$CASE/out")"
  [ "$(lintargs)" = 'run a.c|run a.c' ] || fail "new base commit did not trigger a new base run: $(lintargs)"
  [ "$(cat "$W.briefs/lint.base")" = '{"n":2,"file":"a.c","code":"C901","text":"C901 too big","at":1}' ] \
    || fail "card with new base did not get new base's list (with n=2): $(cat "$W.briefs/lint.base" 2>&1)"

  # Failing/skipped base command removes stale lint.base and lint.base.hash and writes no cache entry.
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "echo lint: missing tool; exit 127"}]'
  git -C "$R" add -f .conveyor/project.json && git -C "$R" commit -qm skipcmd || fail "commit skip cmd"
  lb_prep "$W"
  [ ! -e "$W.briefs/lint.base" ] && [ ! -e "$W.briefs/lint.base.hash" ] \
    || fail "skipped base command left stale lint.base or lint.base.hash behind"
}

# Bug it catches (E1, #3977): `conveyor.sh lint` matched lint.base by command number alone, so when main's lint field
# changed during a session (a command added above it shifting n, or a code added to complexity with an empty lint.base),
# an existing over-limit function failed as new instead of staying under "The gate decides these".
t_lintbasepackchange() {
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c "$(printf 'fn() @size\nend')" b.c "$(printf 'fn() @num\nend')"
  lb_prep
  printf 'fn_changed() @size\nend\nmore\n' > "$W/a.c"
  # 1. Insert a new lint command above the complexity command so its number shifts from 1 to 2.
  lintcmds '[{"files": ["*.md"], "run": "$L {files}"}, {"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qxF '  a.c:1: C901 size 3' <<<"$OUT" \
    && grep -qF 'lint.base.hash line 1' <<<"$OUT" \
    || fail "command number shift on main failed existing complexity finding (exit $RC): $OUT"

  # 2. Empty lint.base (E3 not in complexity at prep time), then main adds E3 to complexity during the session.
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  printf 'fn() @size\nend\n' > "$W/a.c"
  printf 'fn_empty() @num\nend\n' > "$W/b.c"
  # Prepare an empty lint.base against a clean commit with only @num in b.c
  git -C "$R" rm -q a.c && git -C "$R" commit -qm dropa || fail "drop a.c"
  git -C "$W" reset -q --hard "$(git -C "$R" rev-parse HEAD)" || fail "reset to clean b.c"
  lb_prep
  [ -f "$W.briefs/lint.base" ] && [ ! -s "$W.briefs/lint.base" ] || fail "expected empty lint.base for b.c"
  printf 'fn_changed() @num\nend\nmore\n' > "$W/b.c"
  lintcmds '[{"files": ["*.c"], "complexity": ["C901", "E3"], "run": "$L {files}"}]'
  lb_lint
  [ "$RC" = 0 ] && grep -qxF 'The gate decides these (a size finding on a line this change made):' <<<"$OUT" \
    && grep -qxF '  b.c:1: E3 line count 3' <<<"$OUT" \
    && grep -qF 'lint.base.hash line 1' <<<"$OUT" \
    || fail "code added to complexity on main with empty lint.base failed existing finding (exit $RC): $OUT"
}

# Bug it catches (E2, #3977): $CARDS/lintbase/ accumulated a list file and a .lock file for every base commit and lint
# field with no pruning.
t_lintbaseprune() {
  local w2 dir=$T/$CASE/cards/lintbase files
  lintsetup
  lintcmds '[{"files": ["*.c"], "complexity": ["C901"], "run": "$L {files}"}]'
  lintwt a.c one
  lb_prep
  files=$(ls -1 "$dir" | sort | paste -sd, -)
  [ "$(wc -l <<<"$(ls -1 "$dir")")" = 2 ] && grep -qxF lock <<<"$(ls -1 "$dir")" \
    || fail "expected lock and 1 cache file in lintbase/ (got: $files)"

  # Keep the old base's list while a live worktree (w2) is still on it.
  w2=$T/$CASE/cards/c8
  git -C "$R" worktree add -q --detach "$w2" || fail "second worktree"
  printf 'BIG\n' > "$R/a.c" && git -C "$R" add a.c && git -C "$R" commit -qm big || fail "advance main"
  git -C "$W" reset -q --hard "$(git -C "$R" rev-parse HEAD)" || fail "move card base"
  lb_prep
  [ "$(ls -1 "$dir" | wc -l | tr -d ' ')" = 3 ] \
    || fail "expected lock and 2 live base cache files (got: $(ls -1 "$dir" | sort | paste -sd, -))"

  # Once w2 is gone, the next prep prunes the old base's list.
  git -C "$R" worktree remove --force "$w2" || fail "remove w2"
  lb_prep
  [ "$(ls -1 "$dir" | wc -l | tr -d ' ')" = 2 ] && grep -qxF lock <<<"$(ls -1 "$dir")" \
    || fail "expected stale base cache file to be pruned (got: $(ls -1 "$dir" | sort | paste -sd, -))"

  # When the lint field changes, the previous lint field's cache file is pruned too.
  lintcmds '[{"files": ["*.c"], "complexity": ["C901", "E3"], "run": "$L {files}"}]'
  lb_prep
  [ "$(ls -1 "$dir" | wc -l | tr -d ' ')" = 2 ] && grep -qxF lock <<<"$(ls -1 "$dir")" \
    || fail "expected old lint-field cache file to be pruned (got: $(ls -1 "$dir" | sort | paste -sd, -))"
}
