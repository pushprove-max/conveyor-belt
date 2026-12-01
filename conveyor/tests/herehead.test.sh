#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the commit an engine runs (RAN, lib/paths.sh), taken from the HEAD the test run read once
# (CONVEYOR_HERE_DIR, CONVEYOR_HERE_HEAD, lib.sh) only for an engine in that same folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: each engine a case started ran `git rev-parse` for its own commit, the same HEAD every time (slow suite); and an
# engine in another folder (an install, a case's copy) taking the run's HEAD would run as the wrong commit. RAN is read
# by paths.sh's own lines, run here with HERE set and a git that logs its calls: paths.sh as a whole needs the
# dispatcher's state, and an engine copied to a second folder costs a clone where only HERE has to differ.
t_herehead() {
  local bin=$T/$CASE/bin log=$T/$CASE/git.log fake real got
  [ "$CONVEYOR_HERE_DIR" = "$SRC" ] && real=$(git -C "$SRC" rev-parse -q --verify HEAD) && [ "$CONVEYOR_HERE_HEAD" = "$real" ] \
    || fail "lib.sh did not export the engine folder and its HEAD: CONVEYOR_HERE_DIR='$CONVEYOR_HERE_DIR' CONVEYOR_HERE_HEAD='$CONVEYOR_HERE_HEAD', want '$SRC' '$real'"
  mkdir -p "$bin"; : > "$log"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$log" "$(command -v git)" > "$bin/git"; chmod +x "$bin/git"
  ran() { ( export HERE=$1; PATH=$bin:$PATH; eval "$(sed -n '/^VERSIONS=/,/|| RAN=.*$/p' "$SRC/lib/paths.sh")"; printf %s "$RAN" ); }
  # A HEAD no checkout has: RAN equal to it was read from the variable, not from git.
  fake=0123456789abcdef0123456789abcdef01234567
  got=$(CONVEYOR_HERE_HEAD=$fake ran "$SRC")
  [ "$got" = "$fake" ] && [ ! -s "$log" ] || fail "HERE=$SRC, CONVEYOR_HERE_DIR=$SRC: RAN '$got', want '$fake' with no git started; git ran: $(cat "$log")"
  # The engine folder with no checkout: an empty HEAD is RAN empty, not a git run that would find the same.
  got=$(CONVEYOR_HERE_HEAD='' ran "$SRC")
  [ -z "$got" ] && [ ! -s "$log" ] || fail "HERE=$SRC, CONVEYOR_HERE_HEAD empty: RAN '$got', want '' with no git started; git ran: $(cat "$log")"
  # Another folder, in the same checkout: git gives its HEAD, not the variable's.
  got=$(CONVEYOR_HERE_HEAD=$fake ran "$SRC/lib")
  [ "$got" = "$real" ] && grep -qxF -- "-C $SRC/lib rev-parse -q --verify HEAD" "$log" \
    || fail "HERE=$SRC/lib, CONVEYOR_HERE_DIR=$SRC: RAN '$got', want '$real' read by git rev-parse; git ran: $(cat "$log")"
  # No folder named (an engine run outside the suite): git, as before.
  : > "$log"; got=$(unset CONVEYOR_HERE_DIR; CONVEYOR_HERE_HEAD=$fake ran "$SRC")
  [ "$got" = "$real" ] && grep -qxF -- "-C $SRC rev-parse -q --verify HEAD" "$log" \
    || fail "HERE=$SRC, CONVEYOR_HERE_DIR unset: RAN '$got', want '$real' read by git rev-parse; git ran: $(cat "$log")"
}
