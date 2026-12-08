#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the main checkout a command finds from the folder it is called in (MAIN, lib/paths.sh) is never an
# install folder under VERSIONS: such a command stops and names the folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Bug it catches (#3132): `auto decide` called in an install folder, with no CONVEYOR_MAIN, took the install (a git
# clone of its own) as the project and failed at the mkdir of its state folder, with no word of the cause. The fake
# install here is writable, so the old code's mkdir works and makes the state folder this case looks for.
t_installmain() {
  local d out rc
  codeenv; d=$V/0123456789abcdef0123456789abcdef01234567
  # The message names the folder by its physical path (paths.sh reads it with pwd -P), as TMPDIR may be a symlink.
  mkdir -p "$d/conveyor" && git init -q "$d" && d=$(cd "$d" && pwd -P) || fail "the fake install was not made"
  out=$(cd "$d/conveyor" && env -u CONVEYOR_MAIN bash "$SRC/conveyor.sh" auto decide 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "auto decide in $d/conveyor ended with exit $rc, not 1: $out"
  grep -qxF "conveyor: the project's main checkout cannot be found: $d is an install folder; run conveyor.sh in the project's checkout, or name it in CONVEYOR_MAIN" <<<"$out" \
    || fail "auto decide in $d/conveyor did not name the install folder and the next step: $out"
  [ ! -e "$d/conveyor/state" ] || fail "auto decide in $d/conveyor made the state folder in the install: $out"
}
