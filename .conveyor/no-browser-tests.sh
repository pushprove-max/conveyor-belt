#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# No real-browser tests in this project, by the owner's order of 2026-11-14: the Board's
# browser layout tests ran a Chromium per case side by side, timed out Board cards on a busy machine and blocked them
# for hours. Exit 1, naming each line, when a tracked or new file under conveyor/, .claude/ or bin/ (outside conveyor/state)
# starts or names a browser for a test: playwright, puppeteer, a headless Chrome or Chromium, or CONVEYOR_BROWSER.
# Two exact paths are left out:
# - conveyor/commands/shots.sh (owner ruling of 2026-12-05), which holds `conveyor.sh shots`, the one browser step of
#   a card (one browser on the machine at a time, under a time limit).
# - conveyor/browser/launch.py (owner ruling of 2026-12-30), the sole file holding browser-discovery and launch
#   strings for the per-terminal browser manager.
# Allow the runner name in the header and assignment in conveyor/lib/filerun.sh and in the fixture assignment
# in conveyor/tests/universal.test.sh. The check still refuses any other file that names a browser.
# A test file is refused when it runs:
# - the shots command (`conveyor.sh shots`, `loop shots`, `"$X" shots`, with any quotes, or commands/shots.sh), in files
#   under conveyor/tests/, any __tests__/ folder, or named *.test.*, except exact path conveyor/tests/shotscmd.test.sh,
#   whose cases stub the browser;
# - the per-terminal browser manager (`cb-browser`, `browserd`, `browserd.py`, `launch.py`, `browser.launch`,
#   `browser.browserd`, with or without `conveyor.`, or `import`/`from ... import` of `browser`/`conveyor.browser`, with
#   any quotes), in those test files plus conveyor/pylib/tests/**/test_*.py, conveyor/pylib/foreman/tests/**/test_*.py,
#   and conveyor/unit/*.unit.sh, except exact path .claude/scripts/__tests__/dashboard-term-browser.test.py, the fake-CDP
#   test with mocked processes.
# The project's checks (.conveyor/checks.sh) run it.
set -u
cd "$(dirname "$0")/.." || exit 1
pat='playwright|puppeteer|chrome-headless|headless[-_ ]?(chrome|chromium|shell)|--headless|CONVEYOR_BROWSER|chromium\.launch'
# cmdpat and bcmdpat are matched to a test line with its quotes and backslashes taken out (quotepat), as bash runs
# `"shots"`, `sh'o'ts`, `\shots` and `cb'-'browser` without them.
cmdpat='(conveyor\.sh|(^|[^[:alnum:]_-])loop|\$\{?[[:alpha:]_][[:alnum:]_]*\}?)[[:space:]]+shots([^[:alnum:]_-]|$)|commands/shots\.sh'
bcmdpat='(^|[^[:alnum:]_-])((cb-browser|browserd(\.py)?|launch\.py|(conveyor\.)?browser\.(browserd|launch))([^[:alnum:]_-]|$)|(from|import)[[:space:]]+(conveyor\.)?browser([^[:alnum:]_.-]|$|\.))'
quotepat='["'\''\\]'
mapfile -t files < <(git ls-files -co --exclude-standard conveyor .claude bin | grep -v -x -e "conveyor/state/.*" -e "\.conveyor/no-browser-tests.*" -e "conveyor/commands/shots\.sh" -e "conveyor/browser/launch\.py" | while read -r f; do [ -f "$f" ] && echo "$f"; done)
[ ${#files[@]} = 0 ] && exit 0
# Python unit modules match share_pyunit (.conveyor/test-share.sh) and shell unit tests match conveyor/unit/unit.sh.
mapfile -t tests < <(printf '%s\n' "${files[@]}" | grep -E '^conveyor/tests/|(^|/)__tests__/|\.test\.' | grep -v -x -e "conveyor/tests/shotscmd\.test\.sh")
mapfile -t btests < <(printf '%s\n' "${files[@]}" | grep -E '^conveyor/tests/|(^|/)__tests__/|\.test\.|^conveyor/pylib/(tests|foreman/tests)/([A-Za-z0-9_]+/)*test_[A-Za-z0-9_]+\.py$|^conveyor/unit/[^/]+\.unit\.sh$' | grep -v -x -e "\.claude/scripts/__tests__/dashboard-term-browser\.test\.py")
bad=$(grep -n -I -E "$pat" "${files[@]}" 2>/dev/null | grep -Ev \
  -e '^conveyor/lib/filerun\.sh:[0-9]+:# +`npx --no playwright test <absolute path regex>`$' \
  -e '^(conveyor/lib/filerun\.sh:[0-9]+:    pw|conveyor/tests/universal\.test\.sh:[0-9]+:  local pw)=playwright$'
  [ ${#tests[@]} = 0 ] || CMDPAT=$cmdpat QUOTEPAT=$quotepat awk \
  'BEGIN { p = ENVIRON["CMDPAT"]; q = ENVIRON["QUOTEPAT"] } { l = $0; gsub(q, "", l); if (l ~ p) print FILENAME ":" FNR ":" $0 }' "${tests[@]}" 2>/dev/null
  [ ${#btests[@]} = 0 ] || CMDPAT=$bcmdpat QUOTEPAT=$quotepat awk \
  'BEGIN { p = ENVIRON["CMDPAT"]; q = ENVIRON["QUOTEPAT"] } { l = $0; gsub(q, "", l); if (l ~ p) print FILENAME ":" FNR ":" $0 }' "${btests[@]}" 2>/dev/null)
# A `$'...'` or `$"..."` quote keeps its `$` once the quote marks are taken out (`$'shots'` reads `$shots`), and
# `$'...'` can spell a letter as an escape (`$'\x73hots'`), so a test line with one is split into words as bash reads
# it (seg_words_into, the hooks' shared reader, in this shell) and matched again. A command substitution in double quotes (`"$(...)"`)
# is one word to seg_words, its quotes left as they are, but bash runs its text as a command of its own: the text
# after each `$(` or backquote of the line, as written, is split and matched again, until none is left. It is cut from
# the line and not from the split words: the split takes out the quotes around a quote mark (`"'"`), which a second
# split would then read as a quote of its own. After a backquote, a backslash before a `$`, a backquote or a backslash
# is taken out first, as bash takes it out before it runs that text (`\$'shots'` runs `shots`).
check_ansi() { # <pattern> <test file>...
  local p=$1 ansi line text; shift
  [ $# -gt 0 ] || return 0
  ansi=$(awk '/\$["'\'']/ { print FILENAME ":" FNR ":" $0 }' "$@" 2>/dev/null)
  [ -n "$ansi" ] || return 0
  if ! declare -F seg_words_into >/dev/null; then
    . conveyor/guards/lib/shell-words.sh || exit 1
  fi
  while IFS= read -r line; do
    text=${line#*:*:}
    while [ -n "$text" ]; do
      seg_words_into "$text"
      [[ " ${SEG_WORDS[*]}" =~ $p ]] && { bad+=${bad:+$'\n'}$line; break; }
      if [[ $text =~ (\$\(|\`)(.*) ]]; then
        text=${BASH_REMATCH[2]}; [ "${BASH_REMATCH[1]}" != '`' ] || text=$(sed -E 's/\\([$`\\])/\1/g' <<<"$text")
      else text=; fi
    done
  done <<<"$ansi"
}
check_ansi "$cmdpat" "${tests[@]}"
check_ansi "$bcmdpat" "${btests[@]}"
[ -z "$bad" ] && exit 0
printf "%s\n" "$bad" | sed "s/^/no browser tests (the owner's order, 2026-11-14): /" >&2
exit 1
