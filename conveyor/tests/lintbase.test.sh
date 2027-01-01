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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"

# The project pack rejected long functions. Keep syntax and file size findings when lifting that limit.
t_lintprojectlimits() {
  local pack=$SRC/../.conveyor f
  local -a files=()
  setup '[]'
  tune --slurpfile project "$pack/project.json" '.lint = $project[0].lint'
  for f in "$pack"/{lint-shell.sh,lint-poll.sh,lint-traps.sh,size-exempt.txt,test-size-exempt.txt}; do
    files+=(".conveyor/${f##*/}" "$(<"$f")")
  done
  lintwt "${files[@]}" conveyor/lib/portable.sh "$(<"$SRC/lib/portable.sh")"
  awk 'BEGIN { print "long_function() {"; for (i=1; i<=298; i++) print "  :"; print "}" }' > "$W/long.sh"
  echo 'if true; then' > "$W/broken.sh"
  awk 'BEGIN { for (i=1; i<=1001; i++) print ":" }' > "$W/large.sh"
  mkdir -p "$W/conveyor/tests"
  awk 'BEGIN { for (i=1; i<=600; i++) print ":" }' > "$W/conveyor/tests/exact.test.sh"
  awk 'BEGIN { for (i=1; i<=601; i++) print ":" }' > "$W/conveyor/tests/over.test.sh"
  # setup() puts conveyor/ in .gitignore, so stage the test fixtures explicitly.
  git -C "$W" add -f conveyor/tests/exact.test.sh conveyor/tests/over.test.sh || fail "stage test size fixtures"
  lintin "lintcheck \"$W\" HEAD"
  [ "$RC" = 0 ] && jq -es '
    all(.complexity == [] and (.result == "pass" or .result == "no files" or .result == "findings"))
    and ([.[].findings[]] | all(.file != "long.sh" and .file != "conveyor/tests/exact.test.sh")
      and any(.file == "broken.sh" and (.text | test("SC107[23]")))
      and any(.file == "large.sh" and .text == "size 1001 lines, limit 1000")
      and any(.file == "conveyor/tests/over.test.sh" and .text == "size 601 lines, limit 600"))
  ' "$T/$CASE/out" >/dev/null || fail "project lint findings: $(cat "$T/$CASE/out")"
}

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

# Main has a.c, a function with its header on line 1, holding <text>. The linter reports <code> on that header when a.c
# has over 2 lines, as ruff and ESLint report a long or complex function; only C901 is a complexity code.
lb_header() { # <code> <text>
  lintsetup
  lintcmds '[{"files": ["*.c"], "triggers": ["tool"], "complexity": ["C901"],
    "run": "n=$(($(wc -l < a.c))); [ $n -le 2 ] || { echo a.c:1: '"$1"' size $n; exit 1; }"}]'
  lintwt a.c "$2" tool v1
}

# Bug it catches (#4790): a body-only edit that put a function over the limit passed `conveyor.sh lint` and the Stop
# hook, as the finding is on the untouched header, so the gate started an extra fix session.
t_lintbasebody() {
  lb_header C901 $'fn()\nbody'
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'CARDCTL={} lintbrief "$W" > /dev/null && lintbaseprep "$W"'
  [ "$RC" = 0 ] && [ -f "$W.briefs/lint.base" ] && [ ! -s "$W.briefs/lint.base" ] \
    || fail "expected an empty lint.base: $(cat "$T/$CASE/out")"
  printf 'fn()\nchanged\nmore\n' > "$W/a.c"
  lb_lint
  [ "$RC" = 1 ] && [ "$(grep -A1 '^Findings that fail the check' <<<"$OUT" | tail -n 1)" = '  a.c:1: C901 size 3' ] \
    && [ "$(grep -c 'C901 size 3' <<<"$OUT")" = 1 ] && ! grep -q 'counted, not judged here' <<<"$OUT" \
    || fail "new finding on the untouched header did not fail once (exit $RC): $OUT"
  (cd "$W" && CONVEYOR_CARDS=$T/$CASE/cards CLAUDE_PROJECT_DIR=$W bash "$SRC/lintstop.sh" <<<'{"stop_hook_active":false}' 2> "$T/$CASE/hook"); RC=$?
  [ "$RC" = 2 ] && grep -qxF '  a.c:1: C901 size 3' "$T/$CASE/hook" \
    || fail "Stop hook let the session end with the finding on the untouched header (exit $RC): $(cat "$T/$CASE/hook")"
}

# Bug it catches (#4790): a function that main already has over the limit fails as new when its body grows.
t_lintbasebodyold() {
  lb_header C901 $'fn()\nbody\nmore'
  lb_prep
  grep -qF '"C901 size 3"' "$W.briefs/lint.base" || fail "lint.base lacks main's finding"
  printf 'fn()\nchanged\nmore\nmore\n' > "$W/a.c"
  lb_lint
  [ "$RC" = 0 ] && grep -q '^1 finding(s) .* counted, not judged here' <<<"$OUT" \
    || fail "main's own finding failed when its number grew (exit $RC): $OUT"
}

# Bug it catches (#4790): a finding on an untouched header fails with no usable list of main's findings to compare it with.
t_lintbasebodyfallback() {
  lb_header C901 $'fn()\nbody'
  printf 'fn()\nchanged\nmore\n' > "$W/a.c"
  lb_lint
  [ "$RC" = 0 ] && grep -q '^1 finding(s) .* counted, not judged here' <<<"$OUT" || fail "missing lint.base (exit $RC): $OUT"
  lb_prep
  echo v2 > "$W/tool"
  lb_lint
  [ "$RC" = 0 ] && grep -q '^1 finding(s) .* counted, not judged here' <<<"$OUT" || fail "changed trigger (exit $RC): $OUT"
  echo v1 > "$W/tool"
  echo stale > "$W.briefs/lint.base.hash"
  lb_lint
  [ "$RC" = 0 ] && grep -q '^1 finding(s) .* counted, not judged here' <<<"$OUT" || fail "stale lint.base.hash (exit $RC): $OUT"
}

# Bug it catches (#4790): a finding of a code not in `complexity` fails on a line the change did not touch.
t_lintbasebodyother() {
  lb_header E501 $'fn()\nbody'
  lb_prep
  [ -f "$W.briefs/lint.base" ] || fail "no lint.base"
  printf 'fn()\nchanged\nmore\n' > "$W/a.c"
  lb_lint
  [ "$RC" = 0 ] && grep -q '^1 finding(s) .* counted, not judged here' <<<"$OUT" \
    || fail "E501 on an untouched line was not only counted (exit $RC): $OUT"
}

# Codex used to end with findings. A second block would loop, and a stale lint.cmd would run lint even with the rule off.
t_codexlintstop() {
  cxsetup; lintstub
  lintcmds '[{"files":["*.txt"],"run":"$L {files}"}]'
  fx_wt 'echo BAD >> a.txt' a.txt good
  export -f cxhooks
  cat > "$STUB/cx-cmd" <<'EOF'
cmd=$(cxhooks "$(grep '^hooks.Stop=' "$STUB/cx-args")" | jq -er '.[0].hooks[0] | select(.type == "command").command') || exit 1
for active in false true; do
  bash -c "$cmd" <<<"{\"hook_event_name\":\"Stop\",\"stop_hook_active\":$active}" 2>> "$STUB/findings"
  echo "$?" >> "$STUB/stops"
done
echo '{"type":"thread.started","thread_id":"th-3"}'
echo '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":1}}'
EOF
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cardsettings "$FXWT.settings" && lintbrief "$FXWT" >/dev/null && session "$FXWT" "Build issue 7."'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/stops")" = $'2\n0' ] && grep -qF 'a.txt:2: E1 a bad word' "$STUB/findings" \
    && [ "$(lintargs)" = 'run a.txt' ] || fail "Codex Stop did not return the finding once: $(cat "$T/$CASE/run.out" "$STUB/stops" "$STUB/findings") $(lintargs)"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'CARDCTL="{\"rules\":{\"lint\":false}}" lintbrief "$FXWT" >/dev/null && session "$FXWT" "Fix issue 7."'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/stops")" = $'2\n0\n0\n0' ] && [ "$(lintargs)" = 'run a.txt' ] \
    || fail "Codex Stop ran lint with the rule off: $(cat "$T/$CASE/run.out" "$STUB/stops") $(lintargs)"
}

# Bug: Stop checked the first line for exemptions instead of the last line before Done when.
t_dwstopendline() {
  local reply out rc
  for reply in 'Main covers it.\nALREADY-DONE: a.sh does it' 'Choice pending.\nNEEDS-OWNER: pick a format\n \n## Done when\nD1 met: a.sh' 'ALREADY-DONE: a.sh does it\nMore work remains.'; do
    rc=0
    out=$(CLAUDE_PROJECT_DIR="$T/$CASE" CONVEYOR_DW_ACTIVE='[1,2]' bash "$SRC/lintstop.sh" <<<"{\"last_assistant_message\":\"$reply\"}" 2>&1) || rc=$?
    if [[ $reply == ALREADY-DONE:* ]]; then
      [[ $rc == 2 && $out == *'(D1, D2)'* ]] || fail "Stop accepted misplaced marker in $reply (exit $rc): $out"
    else
      [ "$rc" = 0 ] || fail "Stop rejected final marker in $reply (exit $rc): $out"
    fi
  done
}

# Bug: Stop let a missing active line through without lint, or demanded a withdrawn line or a met verdict.
t_dwstop() {
  cxsetup
  fx_wt 'echo changed >> a.txt' a.txt good
  export -f cxhooks
  cat > "$STUB/cx-cmd" <<'EOF'
cmd=$(cxhooks "$(grep '^hooks.Stop=' "$STUB/cx-args")" | jq -er '.[0].hooks[0].command') || exit 1
for reply in 'D3 met without a colon' 'D3 not met: no log'; do
  bash -c "$cmd" <<<"{\"last_assistant_message\":\"## Done when\\nD1 met: a.txt\\n$reply\"}" 2>> "$STUB/findings"
  echo "$?" >> "$STUB/stops"
done
echo '{"type":"thread.started","thread_id":"th-3"}'
echo '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":1}}'
EOF
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'issue="{\"body\":\"## Done when\\n- Edit a.txt\\n- Mutation score 90%\\n- Log errors\"}"
    cardsettings "$FXWT.settings" && session "$FXWT" "Build issue 7."'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/stops")" = $'2\n0' ] && grep -qF '(D3)' "$STUB/findings" \
    || fail "Stop on malformed D3 then D3 not met, D2 withdrawn: $(cat "$T/$CASE/run.out" "$STUB/stops" "$STUB/findings")"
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
  [ "$files" = "$(cat "$W.briefs/lint.base.hash")" ] \
    || fail "expected one list and no leftover key locks (got: $files)"

  # Keep the old base's list while a live worktree (w2) is still on it.
  w2=$T/$CASE/cards/c8
  git -C "$R" worktree add -q --detach "$w2" || fail "second worktree"
  printf 'BIG\n' > "$R/a.c" && git -C "$R" add a.c && git -C "$R" commit -qm big || fail "advance main"
  git -C "$W" reset -q --hard "$(git -C "$R" rev-parse HEAD)" || fail "move card base"
  lb_prep
  [ "$(ls -1 "$dir" | wc -l | tr -d ' ')" = 2 ] \
    || fail "expected 2 live base cache files (got: $(ls -1 "$dir" | sort | paste -sd, -))"

  # Once w2 is gone, the next publication prunes the old base's list. Hits take no writer lock.
  git -C "$R" worktree remove --force "$w2" || fail "remove w2"
  git -C "$R" commit -qm newer --allow-empty && git -C "$W" reset -q --hard "$(git -C "$R" rev-parse HEAD)" || fail "advance base"
  lb_prep
  [ "$(ls -1 "$dir")" = "$(cat "$W.briefs/lint.base.hash")" ] \
    || fail "expected stale base cache file to be pruned (got: $(ls -1 "$dir" | sort | paste -sd, -))"

  # When the lint field changes, the previous lint field's cache file is pruned too.
  lintcmds '[{"files": ["*.c"], "complexity": ["C901", "E3"], "run": "$L {files}"}]'
  lb_prep
  [ "$(ls -1 "$dir")" = "$(cat "$W.briefs/lint.base.hash")" ] \
    || fail "expected old lint-field cache file to be pruned (got: $(ls -1 "$dir" | sort | paste -sd, -))"
}

# Both cards must reach the busy key, leave the only slot free for another test and share one build.
t_lintbaserace() {
  local w2=$T/$CASE/cards/c8
  lintsetup
  lintcmds '[{"files":["*.c"],"complexity":["C901"],"run":"$L {files}"}]'
  lintwt a.c BIG
  git -C "$R" worktree add -q --detach "$w2" || fail "second worktree"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'mkdir -p "$CARDS/lintbase" && ev_open miss || exit 1
    packget lint field || exit 1
    target=$CARDS/lintbase/$(git -C "$W" rev-parse HEAD)-$(git -C "$W" hash-object --stdin <<<"$field").lock
    exec 8>"$target"
    flock 8 || exit 1
    slot_pool() { SLOT_DIR=$STUB SLOT_N=1 SLOT_HOME="" SLOT_CPUS=""; }
    flock() {
      if [ "$*" = 9 ]; then p_fdis 9 "$target" && ev_signal miss || exit 1; fi
      command flock "$@"
    }
    lintbaseprep "$W" 8>&- & first=$!
    lintbaseprep "$w2" 8>&- & second=$!
    ev_wait miss 10 && ev_wait miss 10 && command flock -n "$STUB/1" true && both=1
    exec 8>&-
    wait "$first" && wait "$second" && [ "${both:-}" = 1 ]'
  [ "$RC" = 0 ] && [ "$(lintargs)" = 'run a.c' ] && [ -s "$W.briefs/lint.base" ] &&
    cmp "$W.briefs/lint.base" "$w2.briefs/lint.base" && cmp "$W.briefs/lint.base.hash" "$w2.briefs/lint.base.hash" ||
    fail "racing misses did not share one build: $(lintargs) $(cat "$T/$CASE/out")"
}

# The second card publishes during a failed slot wait. The first must copy it without another slot attempt.
t_lintbaseslot() {
  local w2=$T/$CASE/cards/c8
  lintsetup
  lintcmds '[{"files":["*.c"],"complexity":["C901"],"run":"$L {files}"}]'
  lintwt a.c BIG
  git -C "$R" worktree add -q --detach "$w2" || fail "second worktree"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'ev_open queued && ev_open resume || exit 1
    (
      slot_pool() { SLOT_HOME=""; }
      slot_try() { [ -z "${waited:-}" ] || exit 1; return 1; }
      slot_wait() { ev_signal queued && ev_wait resume 15 || exit 1; waited=1; return 1; }
      lintbaseprep "$w2"
    ) & queued=$!
    if ev_wait queued 10; then
      lintbaseprep "$W"
      [ -s "$W.briefs/lint.base" ] && published=1
    fi
    ev_signal resume
    wait "$queued" && [ "${published:-}" = 1 ] || exit 1'
  [ "$RC" = 0 ] && [ "$(lintargs)" = 'run a.c' ] && cmp "$W.briefs/lint.base" "$w2.briefs/lint.base" ||
    fail "queued card missed publication or repeated lint: $(lintargs) $(cat "$T/$CASE/out")"
}

# A hit must finish from its open file even when another pack's writer prunes that file during the copy.
t_lintbasereader() {
  local w2=$T/$CASE/cards/c8 key
  lintsetup
  lintcmds '[{"files":["*.c"],"complexity":["C901"],"run":"$L {files}"}]'
  lintwt a.c BIG
  lb_prep
  key=$(cat "$W.briefs/lint.base.hash")
  git -C "$R" worktree add -q --detach "$w2" || fail "second worktree"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'ev_open opened && ev_open resume || exit 1
    (
      flock() { exit 1; }
      cat() {
        if [ /dev/stdin -ef "$CARDS/lintbase/$key" ]; then ev_signal opened && ev_wait resume 15 || exit 1; fi
        command cat "$@"
      }
      lintbaseprep "$w2"
    ) & reader=$!
    if ev_wait opened 10; then
      lintcmds "[{\"files\":[\"*.c\"],\"complexity\":[\"E3\"],\"run\":\"true\"}]"
      lintbaseprep "$W"
      [ ! -e "$CARDS/lintbase/$key" ] && pruned=1
    fi
    ev_signal resume
    wait "$reader" && [ "${pruned:-}" = 1 ]'
  [ "$RC" = 0 ] && [ "$(cat "$w2.briefs/lint.base.hash")" = "$key" ] &&
    jq -e '.code == "C901"' "$w2.briefs/lint.base" >/dev/null && [ -s "$w2.briefs/lint.base" ] ||
    fail "exact read locked or lost its list during prune: $(cat "$T/$CASE/out")"
}

# A command without {files} may report outside its input group. Deleting its last input must clear those too.
t_lintbasewhole() {
  lintsetup
  lintcmds '[{"files":["*.c"],"complexity":["C901"],"run":"$L"}]'
  lintwt only.c one other.txt BIG
  lb_prep
  grep -q 'other.txt' "$W.briefs/lint.base" || fail "missing whole-project finding"
  git -C "$W" rm -q only.c && git -C "$W" commit -qm remove || fail "remove last input"
  lb_prep
  [ -f "$W.briefs/lint.base" ] && [ ! -s "$W.briefs/lint.base" ] && [ "$(lintargs)" = run ] ||
    fail "obsolete whole-project finding or extra run: $(lintargs)"
}

# Reusing a stale command, losing its duplicates, or appending fresh findings out of order differs from a full build.
t_lintbasereuse() {
  local f prior
  lintsetup
  lintcmds '[{"files":["*.c",":(exclude)tool.c"],"triggers":["tool.c"],"complexity":["C901"],"run":"$L {files}"},
    {"files":["*.js"],"complexity":["C901"],"run":"$L {files}"}]'
  tune '.lint.policy = ["policy"]'
  lintwt a.c one b.js $'BIG\nBIG' tool.c one policy one keep.c BIG gone.c BIG
  f=$W.briefs/lint.base
  lb_prep
  echo BIG > "$W/a.c"
  git -C "$W" rm -q gone.c || fail "remove stale finding"
  git -C "$W" commit -qam source || fail "source change"
  lb_prep
  [ "$(lintargs)" = 'run a.c gone.c keep.c|run b.js|run a.c' ] && [ "$(wc -l < "$f")" -eq 4 ] || fail "partial build: $(lintargs)"
  cp "$f" "$STUB/partial" || fail "save partial"
  # Use a fresh cache so even a live older worktree cannot supply findings for the reference build.
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'CARDS=$STUB/reference; lintbaseprep "$W"'
  cmp "$f" "$STUB/partial" && [ "$(lintargs)" = 'run a.c gone.c keep.c|run b.js|run a.c|run a.c keep.c|run b.js' ] || fail "full build differs"
  echo two > "$W/tool.c"
  git -C "$W" commit -qam trigger || fail "trigger change"
  lb_prep
  echo two > "$W/policy"
  git -C "$W" commit -qam policy || fail "policy change"
  lb_prep
  [ "$(lintargs)" = 'run a.c gone.c keep.c|run b.js|run a.c|run a.c keep.c|run b.js|run a.c keep.c|run a.c keep.c|run b.js' ] || fail "trigger or policy missed: $(lintargs)"
  prior=$T/$CASE/cards/lintbase/$(cat "$f.hash")
  ln "$prior" "$STUB/pinned" || fail "pin list before pruning"
  echo note > "$W/note.md"
  git -C "$W" add note.md && git -C "$W" commit -qm unrelated || fail "advance base"
  # shellcheck disable=SC2016 # expanded in lintin
  lintin 'slot_pool() { exit 1; }; lintbasewt() { exit 1; }
    CARDCTL={}
    packget lint field || exit 1
    eval "compare() $(declare -f lintbaselist | sed 1d)"
    lintbaselist() { start=${EPOCHREALTIME/[^0-9]/}; compare "$@"; }
    ln() {
      command ln "$@" || return 1
      echo "$((${EPOCHREALTIME/[^0-9]/} - start))" > "$STUB/elapsed"
    }
    # A busy machine can delay one try. Slow code is over the limit in all five, each from the same lists as the first.
    for try in 1 2 3 4 5; do
      [ "$try" = 1 ] || { rm "$CARDS/lintbase/$(cat "$f.hash")" "$STUB/elapsed" && command ln "$STUB/pinned" "$prior"; } || exit 1
      lintbaseprep "$W"
      [ "$(cat "$STUB/elapsed")" -ge 50000 ] || break
    done'
  [ "$(cat "$STUB/elapsed")" -lt 50000 ] || fail "clean comparison and link took $(cat "$STUB/elapsed") us"
  [ "$STUB/pinned" -ef "$T/$CASE/cards/lintbase/$(cat "$f.hash")" ] || fail "unrelated change did not hardlink the prior list"
  grep -q "^$(git -C "$W" rev-parse HEAD)-" "$f.hash" && cmp "$f" "$STUB/partial" || fail "clean commands needed a worktree"
}
