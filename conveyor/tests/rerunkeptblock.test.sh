#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: which changed JS files codesame() (lib/testlines.sh, for rerunsince()) reads as no change of code.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# Bug it catches (self-heals list): codesame() kept a JS block comment that opens after code and closes on its line
# (`f(/* one note */ 1);`) as code, so an edit of its words alone ran the file's tests again. a.js changes only such a
# comment: printed. b.js keeps its comment and changes the code after it: not printed.
t_rerunkeptblock() {
  setup '[]'
  local w=$T/$CASE/cards/c7 f
  # An unclosed comment on a line of its own breaks parsing and must lose the pass.
  for f in a.js b.js c.js; do echo x > "$R/$f"; done
  cachelistsetup a.js b.js c.js
  echo x > "$w/c.js" && printf '%s\n' 'f(/* one note */ 1);' > "$w/a.js" && printf '%s\n' 'g(1); /* a note */ h();' > "$w/b.js" \
    && git -C "$w" add -A && git -C "$w" write-tree > "$T/$CASE/ta" \
    && printf '%s\n' 'f(/* another note, longer */ 1);' > "$w/a.js" && printf '%s\n' 'g(1); /* a note */ k();' > "$w/b.js" \
    && echo "/*" >> "$w/c.js" \
    && git -C "$w" add -A || fail "the two trees could not be staged"
  LASTPASS='' cachelistrun 'printf "%s\n" a.js b.js c.js | codesame "$wt" "$(cat "$T/$CASE/ta")" "$(git -C "$wt" write-tree)" || :'
  [ "$(paste -sd ' ' - < "$T/$CASE/run.out")" = "a.js" ] \
    || fail "codesame of a.js (a closed block comment's words changed), b.js (the code after such a comment changed) and c.js (unclosed comment) did not print a.js alone: $(cat "$T/$CASE/run.out")"
}
