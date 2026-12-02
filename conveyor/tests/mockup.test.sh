#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: an issue's approved mockup, stored as a file in the state folder by `conveyor.sh mockup <issue>
# <file>` (commands/mockup.sh) and by the Foreman's `foreman.sh ask <project> mockup <issue> <file>` (issue 2035), so
# a card on the build machine can read it with no claude.ai login.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# mkhtml <file> <bytes> [<first line>]: an HTML file of that many bytes, its first line given or `<!doctype html>`.
mkhtml() {
  { printf '%s\n' "${3:-<!doctype html>}"; head -c "$2" /dev/zero | tr '\0' 'a'; } | head -c "$2" > "$1" || fail "the file $1 could not be made"
}
# Bug caught: no command kept a mockup on the build machine, so a card could not read one; a second store of the same
# issue left the first file. A file with blank lines before its `<` is an HTML document and is stored. A relative path
# is of the folder the command was called from, not of the main checkout conveyor.sh moves to.
t_mockupstore() {
  local out m=$T/$CASE/m.html n=$T/$CASE/n.html
  setup '[]'
  mkhtml "$m" 1024; mkhtml "$n" 2000 $'\n  \t<html>'
  out=$(cd "$T/$CASE" && loop mockup 7 m.html 2>&1) || fail "mockup 7 m.html, a 1 KB HTML file called by a relative path from $T/$CASE, was refused: $out"
  cmp -s "$m" "$ST/mockups/7.html" || fail "mockup 7 $m did not store the same bytes in $ST/mockups/7.html: $out"
  out=$(cd "$R" && loop mockup 7 "$n" 2>&1) || fail "mockup 7 $n, starting with blank space and <, was refused: $out"
  cmp -s "$n" "$ST/mockups/7.html" || fail "mockup 7 $n, the second store, did not replace $ST/mockups/7.html: $out"
  [ "$(find "$ST/mockups" -type f | wc -l)" = 1 ] || fail "the stores of mockup 7 left more than its one file: $(ls -a "$ST/mockups")"
}
# Bug caught: a file too large for a card to read, or not an HTML document, was stored as the mockup; and a refused
# store must keep the one stored before. Each refusal ends 1 with a reason line and stores nothing.
t_mockuprefused() {
  local out f rc d=$T/$CASE
  setup '[]'
  mkhtml "$d/big.html" $((6 * 1024 * 1024)); printf 'just words <b>\n' > "$d/text.html"; : > "$d/empty.html"; printf ' \n\t\n' > "$d/blank.html"
  mkhtml "$d/edge.html" $((5 * 1024 * 1024))
  for f in big text empty blank missing; do
    out=$(cd "$R" && loop mockup 8 "$d/$f.html" 2>&1); rc=$?
    [ "$rc" = 1 ] && grep -q '^conveyor: mockup: .*nothing stored$' <<<"$out" \
      || fail "mockup 8 $d/$f.html was not refused with a reason line (exit $rc): $out"
    [ ! -e "$ST/mockups/8.html" ] || fail "mockup 8 $d/$f.html, refused, stored a file"
    [ "$f" != big ] || grep -qF 'larger than' <<<"$out" || fail "mockup 8 of a 6 MB file does not say it is too large: $out"
    [ "$f" != text ] || grep -qF 'not an HTML document' <<<"$out" || fail "mockup 8 of a text file does not say it is not HTML: $out"
  done
  out=$(cd "$R" && loop mockup 8 "$d/edge.html" 2>&1) && cmp -s "$d/edge.html" "$ST/mockups/8.html" || fail "mockup 8 of exactly 5 MB was not stored: $out"
  out=$(cd "$R" && loop mockup 8 "$d/big.html" 2>&1); cmp -s "$d/edge.html" "$ST/mockups/8.html" || fail "a refused store changed the stored mockup 8: $out"
  out=$(cd "$R" && loop mockup 0 "$d/edge.html" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == 'usage: conveyor.sh mockup '* ]] || fail "mockup 0, not an issue number, did not end 2 with the usage (exit $rc): $out"
  [ -z "$(find "$ST/mockups" -name '.*' -type f)" ] || fail "a refused store left its temporary file: $(ls -a "$ST/mockups")"
}
# Bug caught: the Foreman's ask passed its own machine's path to the build machine, where no such file is. The ask sends
# the file on stdin, so the engine stores the same bytes; a file the Foreman cannot read is refused before any ask.
t_mockupforeman() {
  local out m=$T/$CASE/m.html
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n --arg r "$R" '{records: [{repo: "alpha", main: $r}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  mkhtml "$m" 1024
  # The seam runs the real engine where the record is, with the ask's stdin, as ssh would.
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_CMD\" > $T/$CASE/cmd; cd \"\$CONVEYOR_MAIN\" && bash $SRC/conveyor.sh \$CONVEYOR_CMD"
  out=$(cd "$R" && CONVEYOR_MAIN=$R bash "$SRC/foreman/foreman.sh" ask alpha mockup 7 "$m" 2>&1) || fail "foreman.sh ask alpha mockup 7 $m failed: $out"
  [ "$(cat "$T/$CASE/cmd")" = 'mockup 7 -' ] || fail "foreman.sh ask alpha mockup 7 $m asked the engine for: $(cat "$T/$CASE/cmd")"
  cmp -s "$m" "$ST/mockups/7.html" || fail "foreman.sh ask alpha mockup 7 $m did not store the same bytes: $out"
  rm -f "$T/$CASE/cmd"
  out=$(cd "$R" && CONVEYOR_MAIN=$R bash "$SRC/foreman/foreman.sh" ask alpha mockup 9 "$T/$CASE/none.html" 2>&1) \
    && fail "foreman.sh ask alpha mockup 9 of a missing file did not fail: $out"
  [ ! -e "$T/$CASE/cmd" ] && [ ! -e "$ST/mockups/9.html" ] || fail "foreman.sh ask alpha mockup 9 of a missing file asked the engine: $out"
}
