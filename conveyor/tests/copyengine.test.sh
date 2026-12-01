#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the engine copy a case makes (tests/helpers/engine.sh copy_engine).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"

# Issue 2128. Bug it catches: each case that copied the engine (cp -R of $SRC) copied the checkout's state/ folder
# too, the loop's own records and kept work (GBs on a host that runs the loop), and a test run went past its temp
# share. An engine whose state/ cannot be read (so a copy that reads it fails) and holds a file in each of its other
# folders, a dot file and a link: the copy holds each of them but state/, and tests/ only with --with-tests.
# shellcheck disable=SC2034 # SRC is read by copy_engine
t_copyengine() {
  local d=$T/$CASE got
  e=$d/src; trap 'chmod 755 "$e/state" 2>/dev/null' EXIT # e not local: so the case's folder can be removed once it ends
  mkdir -p "$e/lib" "$e/tests/helpers" "$e/state/cards" && echo a > "$e/conveyor.sh" && echo b > "$e/lib/x.sh" \
    && echo c > "$e/tests/helpers/y.sh" && echo d > "$e/.hidden" && ln -s lib/x.sh "$e/link" && echo s > "$e/state/cards/big" \
    && chmod 000 "$e/state" || fail "the engine to copy could not be made"
  ( SRC=$e; copy_engine "$d/plain" ) 2> "$d/err" || fail "copy_engine <dest> failed on an engine whose state/ cannot be read: $(cat "$d/err")"
  got=$(cd "$d/plain" && find . | LC_ALL=C sort | tr '\n' ' ')
  [ "$got" = '. ./.hidden ./conveyor.sh ./lib ./lib/x.sh ./link ' ] || fail "copy_engine <dest> copied: $got"
  [ -L "$d/plain/link" ] || fail "copy_engine <dest> did not keep the link as a link"
  ( SRC=$e; copy_engine "$d/withtests" --with-tests ) 2> "$d/err" || fail "copy_engine <dest> --with-tests failed: $(cat "$d/err")"
  got=$(cd "$d/withtests" && find . | LC_ALL=C sort | tr '\n' ' ')
  [ "$got" = '. ./.hidden ./conveyor.sh ./lib ./lib/x.sh ./link ./tests ./tests/helpers ./tests/helpers/y.sh ' ] \
    || fail "copy_engine <dest> --with-tests copied: $got"
  # A call of another shape copies nothing and says what it was given.
  ( SRC=$e; copy_engine "$d/bad" --tests ) 2> "$d/err"; [ $? = 2 ] && [ ! -e "$d/bad" ] && grep -q 'not: copy_engine .*/bad --tests' "$d/err" \
    || fail "copy_engine <dest> --tests did not refuse with its own call named: $(cat "$d/err")"
  ( SRC=$e; copy_engine '' ) 2> "$d/err"; [ $? = 2 ] || fail "copy_engine with an empty <dest> did not refuse: $(cat "$d/err")"
}
