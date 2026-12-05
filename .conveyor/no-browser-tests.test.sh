#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The ban on browser tests holds (no-browser-tests.sh). Bug it catches: a card adds a test that starts a headless
# browser again, and the check lets it through.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d); trap "rm -rf $T" EXIT
git -C "$T" init -q; mkdir -p "$T/.conveyor" "$T/.claude/scripts/__tests__" "$T/.claude/hooks/lib"
cp "$ROOT/.conveyor/no-browser-tests.sh" "$T/.conveyor/"; cp "$ROOT/.claude/hooks/lib/shell-words.sh" "$T/.claude/hooks/lib/"
echo "assert.ok(true);" > "$T/.claude/scripts/__tests__/a.test.mjs"
bash "$T/.conveyor/no-browser-tests.sh" 2>/dev/null || { echo "not ok - a plain test was refused"; exit 1; }
echo "const b = process.env.CONVEYOR_BROWSER;" > "$T/.claude/scripts/__tests__/b.test.mjs"
out=$(bash "$T/.conveyor/no-browser-tests.sh" 2>&1) && { echo "not ok - a browser test was let through"; exit 1; }
grep -q "b.test.mjs" <<<"$out" || { echo "not ok - the refusal does not name the file: $out"; exit 1; }
rm "$T/.claude/scripts/__tests__/b.test.mjs"
# The one exception, conveyor/commands/shots.sh (the browser step of `conveyor.sh shots`). Bugs caught: the check
# refuses the shots command's own file, so no card can take pictures; or the exception lets a browser through in a
# file beside it (a test of the command, a copy of it under another name).
mkdir -p "$T/conveyor/commands" "$T/conveyor/tests"
echo "const b = process.env.CONVEYOR_BROWSER;" > "$T/conveyor/commands/shots.sh"
out=$(bash "$T/.conveyor/no-browser-tests.sh" 2>&1) || { echo "not ok - the shots command's own file was refused: $out"; exit 1; }
for f in conveyor/tests/shots.test.sh conveyor/commands/shots.sh.orig conveyor/commands/xshots.sh; do
  echo "const b = process.env.CONVEYOR_BROWSER;" > "$T/$f"
  out=$(bash "$T/.conveyor/no-browser-tests.sh" 2>&1) && { echo "not ok - $f, beside the shots command's file, let a browser through"; exit 1; }
  grep -q "^no browser tests (the owner's order, 2026-11-14): $f:1:" <<<"$out" || { echo "not ok - the refusal does not name $f: $out"; exit 1; }
  rm "$T/$f"
done
# A test that runs the shots command starts the host's browser through it. Bugs caught: the check lets a test call
# `conveyor.sh shots` (or `loop shots`, or source the command) because the line names no browser; or it refuses the
# command's own test, whose cases stub the browser; or it refuses a file that is no test (the command table).
# Bug it catches: a quoted subcommand ("shots", 'shots', sh"o"ts, \shots, $'shots', $'\x73hots', $"shots"), which bash
# runs as the bare one, was let through.
for l in 'bash conveyor/conveyor.sh shots m.html p.html' 'bash "$X" shots m.html p.html' 'out=$(loop shots m.html p.html)' '. "$SRC/commands/shots.sh"' \
  'bash conveyor/conveyor.sh "shots" m.html p.html' "bash \"\$X\" 'shots' m.html" 'out=$(loop sh"o"ts m.html)' 'bash "conveyor/conveyor.sh" \shots m.html' 'true && loop "shots" ../m.html | cat' \
  "bash conveyor/conveyor.sh \$'shots' m.html p.html" "out=\$(loop \$'\\x73hots' m.html)" 'bash "$X" $"shots" m.html'; do
  for f in conveyor/tests/look.test.sh .claude/scripts/__tests__/look.test.mjs; do
    printf '%s\n' "$l" > "$T/$f"
    out=$(bash "$T/.conveyor/no-browser-tests.sh" 2>&1) && { echo "not ok - $f, which runs the shots command ($l), was let through"; exit 1; }
    grep -q "^no browser tests (the owner's order, 2026-11-14): $f:1:" <<<"$out" || { echo "not ok - the refusal of $l does not name $f: $out"; exit 1; }
    rm "$T/$f"
  done
done
printf '%s\n' 'out=$(loop shots m.html p.html)' > "$T/conveyor/tests/shotscmd.test.sh"
echo "cmd shots shots.sh 'shots <mockup.html> <page.html>'; # conveyor.sh shots" > "$T/conveyor/conveyor.sh"
out=$(bash "$T/.conveyor/no-browser-tests.sh" 2>&1) || { echo "not ok - the shots command's own test or its command table was refused: $out"; exit 1; }
rm "$T/conveyor/tests/shotscmd.test.sh" "$T/conveyor/conveyor.sh"
# Bug it catches: the `$'...'` reread refuses a test line that only quotes text that way and runs no shots command.
printf '%s\n' "IFS=\$'\\n' read -r a b < \"\$(loop \$'x')/shots.txt\"" >"$T/conveyor/tests/look.test.sh"
out=$(bash "$T/.conveyor/no-browser-tests.sh" 2>&1) || { echo "not ok - a test line with \$'...' and no shots command was refused: $out"; exit 1; }
rm "$T/conveyor/tests/look.test.sh"
bash "$ROOT/.conveyor/no-browser-tests.sh" || { echo "not ok - the project itself has a browser test"; exit 1; }
echo "ok - no browser tests"
