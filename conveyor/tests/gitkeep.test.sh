#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a command run with the checkout's Git directory kept as it found it (fullgitrun(), lib/gitkeep.sh),
# as a rerun alone runs on a box (hosttests(), lib/suitehost.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug caught: a rerun on a box past testTimeout is ended by a TERM to its process group (HOSTKILL, lib/suitehost.sh),
# and fullgitrun() (lib/gitkeep.sh) removed its Git directory archive only after the command returned, so the archive
# stayed in the box's temp folder. The real hosttests() runs a rerun alone on a box over ssh: ssh is stubbed to run the
# script here, with the box's own temp folder, and the box's `sleep` waits, its first time (the first poll), until the
# command has started (its archive made: the FIFO up), then returns at once. testTimeout is 1 s: a watchdog case, as the
# time limit is the path under test. The case waits on the FIFO done, held open by every process of the run, so it
# reads the temp folder only once the last of them has ended.
t_fullgitrunterm() {
  local b=$T/$CASE/box
  setup '[]'
  mkdir -p "$b/bin" "$b/tmp" "$b/d" "$T/$CASE/wt" && mkfifo "$b/up" "$b/hold" "$b/done" && : > "$T/$CASE/wt.rerun" \
    && git init -q "$b/d/wt" && git -C "$b/d/wt" commit -q --allow-empty -m box || fail "the box's folders could not be made"
  printf '%s\n' '#!/usr/bin/env bash' "export TMPDIR=$(printf %q "$b/tmp")" 'eval "${@: -1}"' > "$b/bin/ssh"
  printf '%s\n' '#!/usr/bin/env bash' "B=$(printf %q "$b")" '[ -e "$B/slept" ] || { read -r _ < "$B/up"; : > "$B/slept"; }' > "$b/bin/sleep"
  chmod +x "$b/bin/ssh" "$b/bin/sleep" || fail "the ssh and sleep stubs could not be made"
  tune --arg c "echo up > $(printf %q "$b/up"); read -r _ < $(printf %q "$b/hold")" '.test.full = $c | .test.passEnv = []'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  B=$b W=$T/$CASE/wt fx_in '. "$HERE/lib/suitehost.sh" || exit 3; SH_KIND=ssh SH_TARGET=box SH_NAME=box SH_STEP=run SH_D="D=$(hostq "$B/d")" HOSTPOLL=0 TEST_TIMEOUT=1 PATH=$B/bin:$PATH
    cat "$B/done" > /dev/null & r=$!
    hosttests "$W" test.full alone 3> "$B/done"; echo "rc=$?"; wait "$r"'
  [ "$(cat "$T/$CASE/run.out")" = rc=124 ] && [ -e "$b/slept" ] && grep -qF 'ran past its time limit' "$T/$CASE/wt.test" \
    || fail "the rerun on the box did not start and then stop past testTimeout (want rc=124): $(cat "$T/$CASE/run.out" "$T/$CASE/wt.test" 2>&1)"
  [ -z "$(ls -A "$b/tmp")" ] || fail "the rerun stopped on the box past testTimeout (HOSTKILL) left its Git directory archive in the box's temp folder: $(ls -A "$b/tmp")"
}
