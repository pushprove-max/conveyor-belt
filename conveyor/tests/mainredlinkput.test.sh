#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: mainred.sh linkput(), the write (and delete) of a main-red fix card's .conveyor/test-links.json, when a session
# process makes .conveyor, or test-links.json itself, a symlink to a folder outside the worktree. Its cases call
# mainred.test.sh's linkfix() and linkfns(). The runner, ../conveyor.test.sh, sources this file after the shared setup
# (lib.sh) and runs its cases; run alone, this file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"

# Issue 1488. Bug it catches: linkput() checked .conveyor, then renamed its new file into place through the path
# "<worktree>/.conveyor/test-links.json", so a session process that swapped .conveyor for a symlink between the check
# and the rename made the engine replace test-links.json in the folder the symlink names, outside the worktree. Here
# mv swaps the folder just before the rename runs: the outside file keeps its text, and the links go to the folder
# that was checked.
t_mainredlinkputswap() {
  local w=$T/$CASE got
  linkfix '{}'; mkdir -p "$w/out/.conveyor" && echo keep > "$w/out/.conveyor/test-links.json" || fail "the fixture could not be made"
  got=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json
    sw=$w # linkput() sets its own w in its subshell, where this mv runs
    mv() { command mv -- "$sw/fix/.conveyor" "$sw/moved" && ln -s "$sw/out/.conveyor" "$sw/fix/.conveyor" && command mv "$@"; }
    testlinks cfix "$w/fix" && echo staged; : ) || fail "the fixture failed: $got"
  [ "$(cat "$w/out/.conveyor/test-links.json")" = keep ] \
    || fail "linkput() with .conveyor swapped for a symlink before its rename replaced the file outside the worktree: $got: $(cat "$w/out/.conveyor/test-links.json")"
  [ "$(jq -c . "$w/moved/test-links.json" 2>&1)" = '{"lib/a.sh":["tests/b.test.sh"]}' ] \
    || fail "linkput() did not write the links in the .conveyor it checked: $(cat "$w/moved/test-links.json" 2>&1)"
}
# Bug it catches: when main has no test-links.json, linksonly() deleted the worktree's copy with rm -f through the path
# "<worktree>/.conveyor/test-links.json" after its check of .conveyor, so a session process that swapped .conveyor for
# a symlink in between made the engine delete test-links.json in the folder the symlink names, outside the worktree.
# Here rm swaps the folder just before it runs: the outside file stays, and the file goes from the folder checked.
t_mainredlinkputrmswap() {
  local w=$T/$CASE got
  linkfix '{}'; git -C "$w/fix" rm -q .conveyor/test-links.json && git -C "$w/fix" commit -qm 'no links' \
    && mkdir -p "$w/out/.conveyor" && echo keep > "$w/out/.conveyor/test-links.json" || fail "the fixture could not be made"
  got=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json
    testlinks cfix "$w/fix" || exit 1
    sw=$w # linkput() sets its own w in its subshell, where this rm runs
    rm() { [ -e "$sw/moved" ] || { command mv -- "$sw/fix/.conveyor" "$sw/moved" && ln -s "$sw/out/.conveyor" "$sw/fix/.conveyor"; }; command rm "$@"; }
    linksonly cfix "$w/fix" && echo only; : ) || fail "the fixture failed: $got"
  [ "$(cat "$w/out/.conveyor/test-links.json" 2>&1)" = keep ] \
    || fail "linksonly() with .conveyor swapped for a symlink before its delete deleted the file outside the worktree: $got"
  [ -d "$w/moved" ] && [ ! -e "$w/moved/test-links.json" ] \
    || fail "linksonly() did not delete test-links.json in the .conveyor it checked: $got: $(ls -A "$w/moved" 2>&1)"
}
# Issue 1488. Bug it catches: testlinks() wrote through linkput() with no check of .conveyor (only linksonly() checked
# it), so a session that left .conveyor as a symlink to a folder outside the worktree made the engine replace
# test-links.json there. testlinks() now fails and the outside file keeps its text.
t_mainredlinkputdirlink() {
  local w=$T/$CASE got
  linkfix '{}'; mkdir -p "$w/out/.conveyor" && echo keep > "$w/out/.conveyor/test-links.json" \
    && rm -rf "$w/fix/.conveyor" && ln -s "$w/out/.conveyor" "$w/fix/.conveyor" || fail "the fixture could not be made"
  got=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json
    testlinks cfix "$w/fix" && echo staged; : ) || fail "the fixture failed: $got"
  [ -z "$got" ] && [ "$(cat "$w/out/.conveyor/test-links.json")" = keep ] \
    || fail "testlinks() with .conveyor a symlink to an outside folder wrote through it, or did not fail: $got: $(cat "$w/out/.conveyor/test-links.json")"
}
# Issue 1488. Bug it catches: linkput() renamed its new file with a plain mv -f, so a session that left
# test-links.json as a symlink to a folder outside the worktree made mv move the engine's file into that folder. The
# outside folder stays empty, and test-links.json becomes the worktree's own file with the links.
t_mainredlinkputfilelink() {
  local w=$T/$CASE got
  linkfix '{}'; mkdir -p "$w/out/links" && ln -sfn "$w/out/links" "$w/fix/.conveyor/test-links.json" || fail "the fixture could not be made"
  got=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json
    testlinks cfix "$w/fix" && echo staged; : ) || fail "the fixture failed: $got"
  [ -z "$(ls -A "$w/out/links")" ] \
    || fail "testlinks() with test-links.json a symlink to an outside folder moved its file into it: $got: $(ls -A "$w/out/links")"
  [ ! -L "$w/fix/.conveyor/test-links.json" ] && [ "$(jq -c . "$w/fix/.conveyor/test-links.json" 2>&1)" = '{"lib/a.sh":["tests/b.test.sh"]}' ] \
    || fail "testlinks() with test-links.json a symlink to an outside folder did not write the links in its place: $got"
}
# Bug it catches (F3): testlinks() treated an invalid .conveyor/test-links.json as {} and overwrote and staged it with
# only the new links, dropping every other link. Invalid file must fail with file and index unchanged; missing file
# still stages the entry's links.
t_mainredlinkputinvalid() {
  local w=$T/$CASE out rc idx
  linkfix '{broken' || fail "the fixture could not be made"
  out=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json; spineon() { return 1; }
    testlinks cfix "$w/fix" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  [ "$rc" != 0 ] && grep -q 'test-links.json could not be read' <<<"$out" \
    && [ "$(cat "$w/fix/.conveyor/test-links.json")" = '{broken' ] && [ -z "$idx" ] \
    || fail "testlinks() overwrote or staged invalid test-links.json (rc=$rc, idx=$idx): $out"
  git -C "$w/fix" rm -q .conveyor/test-links.json && git -C "$w/fix" commit -qm 'drop links' || fail "could not remove links file"
  out=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json; spineon() { return 1; }
    testlinks cfix "$w/fix" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  [ "$rc" = 0 ] && [ "$idx" = .conveyor/test-links.json ] \
    && [ "$(jq -c . "$w/fix/.conveyor/test-links.json" 2>&1)" = '{"lib/a.sh":["tests/b.test.sh"]}' ] \
    || fail "testlinks() did not stage links when test-links.json was missing (rc=$rc, idx=$idx): $out"
}
# Bug it catches (E1): testlinks() treated any symlink at .conveyor/test-links.json as empty {}, dropping existing links
# when it pointed to a valid JSON file in the same worktree.
t_mainredlinkputvalidlink() {
  local w=$T/$CASE out rc idx
  linkfix '{}' || fail "the fixture could not be made"
  printf '{"lib/keep.sh":["tests/keep.test.sh"]}\n' > "$w/fix/.conveyor/shared-links.json" \
    && ln -sfn shared-links.json "$w/fix/.conveyor/test-links.json" \
    && git -C "$w/fix" add .conveyor/shared-links.json .conveyor/test-links.json \
    && git -C "$w/fix" commit -qm 'symlink links' || fail "could not commit symlinked links file"
  out=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json; spineon() { return 1; }
    testlinks cfix "$w/fix" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  [ "$rc" = 0 ] && [ "$idx" = .conveyor/test-links.json ] \
    && [ "$(jq -cS . "$w/fix/.conveyor/test-links.json" 2>&1)" = '{"lib/a.sh":["tests/b.test.sh"],"lib/keep.sh":["tests/keep.test.sh"]}' ] \
    || fail "testlinks() dropped existing links from symlinked test-links.json (rc=$rc, idx=$idx): $out"
}
# Bug it catches (E8): testlinks() followed a symlink pointing outside the card worktree and staged that checkout's
# links into the card's index. Must fail closed with symlink and index unchanged.
t_mainredlinkputoutsidelink() {
  local w=$T/$CASE out rc idx
  linkfix '{}' || fail "the fixture could not be made"
  printf '{"lib/outside.sh":["tests/outside.test.sh"]}\n' > "$w/out/other-links.json" \
    && ln -sfn "$w/out/other-links.json" "$w/fix/.conveyor/test-links.json" \
    || fail "could not create outside symlink fixture"
  out=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json; spineon() { return 1; }
    testlinks cfix "$w/fix" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  [ "$rc" != 0 ] && grep -q 'test-links.json could not be read' <<<"$out" \
    && [ -L "$w/fix/.conveyor/test-links.json" ] && [ -z "$idx" ] \
    || fail "testlinks() read or staged outside symlink target (rc=$rc, idx=$idx): $out"
}
# Bug it catches (E9): testlinks() treated a symlink whose target lies behind an unsearchable directory as missing
# (because -e is false while -L is true), or collapsed locked/.. before opening locked, and staged a replacement
# instead of refusing.
t_mainredlinkputunsearchable() {
  [ "$(id -u)" != 0 ] || return 0
  local w=$T/$CASE out rc idx
  linkfix '{}' || fail "the fixture could not be made"
  mkdir -p "$w/fix/.conveyor/locked" \
    && printf '{"lib/keep.sh":["tests/keep.test.sh"]}\n' > "$w/fix/.conveyor/locked/links.json" \
    && printf '{"lib/keep.sh":["tests/keep.test.sh"]}\n' > "$w/fix/.conveyor/shared-links.json" \
    && ln -sfn locked/links.json "$w/fix/.conveyor/test-links.json" \
    && chmod 0000 "$w/fix/.conveyor/locked" \
    || fail "could not create unsearchable symlink target fixture"
  out=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json; spineon() { return 1; }
    testlinks cfix "$w/fix" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  if [ "$rc" = 0 ] || ! grep -q 'test-links.json could not be read' <<<"$out" \
    || [ ! -L "$w/fix/.conveyor/test-links.json" ] || [ -n "$idx" ]; then
    chmod 0700 "$w/fix/.conveyor/locked"
    fail "testlinks() replaced symlink behind unsearchable dir (rc=$rc, idx=$idx): $out"
  fi
  ln -sfn locked/../shared-links.json "$w/fix/.conveyor/test-links.json" || { chmod 0700 "$w/fix/.conveyor/locked"; fail "could not point symlink through locked/.."; }
  out=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json; spineon() { return 1; }
    testlinks cfix "$w/fix" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  if [ "$rc" = 0 ] || ! grep -q 'test-links.json could not be read' <<<"$out" \
    || [ ! -L "$w/fix/.conveyor/test-links.json" ] || [ -n "$idx" ]; then
    chmod 0700 "$w/fix/.conveyor/locked"
    fail "testlinks() collapsed locked/.. and replaced symlink behind unsearchable dir (rc=$rc, idx=$idx): $out"
  fi
  # Bug it catches (E11): locked with mode 0400 opens for reading, then stepping through '..' popped the fd stack
  # without checking search permission on locked.
  chmod 0400 "$w/fix/.conveyor/locked" || { chmod 0700 "$w/fix/.conveyor/locked"; fail "could not set locked dir mode 0400"; }
  out=$( eval "$(linkfns)"; export MAINRED=$w/mainred.json; spineon() { return 1; }
    testlinks cfix "$w/fix" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  chmod 0700 "$w/fix/.conveyor/locked" || fail "could not restore locked dir permissions"
  [ "$rc" != 0 ] && grep -q 'test-links.json could not be read' <<<"$out" \
    && [ -L "$w/fix/.conveyor/test-links.json" ] && [ -z "$idx" ] \
    || fail "testlinks() stepped back through 0400 dir without checking search permission (rc=$rc, idx=$idx): $out"
}
# Bug it catches (E10): testlinks() passed a FIFO at .conveyor/test-links.json to blocking jq instead of failing fast.
t_mainredlinkputfifo() {
  local w=$T/$CASE out rc idx
  linkfix '{}' || fail "the fixture could not be made"
  rm -f "$w/fix/.conveyor/test-links.json" && mkfifo "$w/fix/.conveyor/test-links.json" \
    || fail "could not create FIFO fixture"
  out=$( timeout "$(loadlimit 10)" bash -c "$(declare -p w SRC); . \"\$SRC/lib/portable.sh\"; $(linkfns); export MAINRED=\$w/mainred.json; spineon() { return 1; }; testlinks cfix \"\$w/fix\"" 2>&1 ); rc=$?
  idx=$(git -C "$w/fix" diff --cached --name-only)
  rm -f "$w/fix/.conveyor/test-links.json"
  [ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q 'test-links.json could not be read' <<<"$out" && [ -z "$idx" ] \
    || fail "testlinks() hung or failed wrongly on FIFO test-links.json (rc=$rc, idx=$idx): $out"
}
