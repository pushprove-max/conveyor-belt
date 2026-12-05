#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# No real-browser tests in this project, by the owner's order of 2026-11-14: the Board's
# browser layout tests ran a Chromium per case side by side, timed out Board cards on a busy machine and blocked them
# for hours. Exit 1, naming each line, when a tracked or new file under conveyor/ or .claude/ (outside conveyor/state)
# starts or names a browser for a test: playwright, puppeteer, a headless Chrome or Chromium, or CONVEYOR_BROWSER.
# One file is left out, by the owner's ruling of 2026-12-05: conveyor/commands/shots.sh, which holds `conveyor.sh
# shots`, the one browser step of a card (one browser on the machine at a time, under a time limit). Only that exact
# path: a test, or any other file, that names a browser is still refused.
# A test file (under conveyor/tests/ or a __tests__ folder, or named *.test.*) that runs the shots command (`conveyor.sh
# shots`, `loop shots`, `"$X" shots`, with any quotes, or commands/shots.sh sourced) starts the host's browser through it, so it is refused too, but
# the command's own test, conveyor/tests/shotscmd.test.sh, whose cases stub the browser.
# test-changed.sh runs it on every test run (in one-file mode in a test step, once a tree); no-browser-tests.test.sh
# is its own test.
set -u
cd "$(dirname "$0")/.." || exit 1
pat='playwright|puppeteer|chrome-headless|headless[-_ ]?(chrome|chromium|shell)|--headless|CONVEYOR_BROWSER|chromium\.launch'
# cmdpat is matched to a test line with its quotes and backslashes taken out (quotepat), as bash runs `"shots"`,
# `sh'o'ts` and `\shots` as `shots`.
cmdpat='(conveyor\.sh|(^|[^[:alnum:]_-])loop|\$\{?[[:alpha:]_][[:alnum:]_]*\}?)[[:space:]]+shots([^[:alnum:]_-]|$)|commands/shots\.sh'
quotepat='["'\''\\]'
mapfile -t files < <(git ls-files -co --exclude-standard conveyor .claude | grep -v -x -e "conveyor/state/.*" -e "\.conveyor/no-browser-tests.*" -e "conveyor/commands/shots\.sh" | while read -r f; do [ -f "$f" ] && echo "$f"; done)
[ ${#files[@]} = 0 ] && exit 0
mapfile -t tests < <(printf '%s\n' "${files[@]}" | grep -E '^conveyor/tests/|(^|/)__tests__/|\.test\.' | grep -v -x -e "conveyor/tests/shotscmd\.test\.sh")
bad=$(grep -n -I -E "$pat" "${files[@]}" 2>/dev/null; [ ${#tests[@]} = 0 ] || CMDPAT=$cmdpat QUOTEPAT=$quotepat awk \
  'BEGIN { p = ENVIRON["CMDPAT"]; q = ENVIRON["QUOTEPAT"] } { l = $0; gsub(q, "", l); if (l ~ p) print FILENAME ":" FNR ":" $0 }' "${tests[@]}" 2>/dev/null)
# A `$'...'` or `$"..."` quote keeps its `$` once the quote marks are taken out (`$'shots'` reads `$shots`), and
# `$'...'` can spell a letter as an escape (`$'\x73hots'`), so a test line with one is split into words as bash reads
# it (seg_words, the hooks' shared reader) and matched again.
ansi=$([ ${#tests[@]} = 0 ] || awk '/\$["'\'']/ { print FILENAME ":" FNR ":" $0 }' "${tests[@]}" 2>/dev/null)
if [ -n "$ansi" ]; then
  . .claude/hooks/lib/shell-words.sh || exit 1
  while IFS= read -r line; do
    mapfile -d '' -t words < <(seg_words "${line#*:*:}")
    [[ " ${words[*]}" =~ $cmdpat ]] && bad+=${bad:+$'\n'}$line
  done <<<"$ansi"
fi
[ -z "$bad" ] && exit 0
printf "%s\n" "$bad" | sed "s/^/no browser tests (the owner's order, 2026-11-14): /" >&2
exit 1
