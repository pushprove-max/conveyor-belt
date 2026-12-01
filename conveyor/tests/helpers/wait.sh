# SPDX-License-Identifier: Apache-2.0
# Case helpers from wait.test.sh that other case files use too: each file that uses one sources this file.

# wait_fn: prints the text of wait_poll, the wait of a script a case writes. Such a script runs in a shell of its own
# (sh too, or one with no environment), where wait_until is not. The case puts the text in the script
# (`"$(wait_fn)"`), and the script calls `wait_poll <command> [<argument>...]`, as `wait_poll [ -e "$STUB/go" ]`: the
# command is run every 0.1 s until it holds. The ceiling is that of the case as it writes the script: WAIT_CEILING
# seconds (120) times the run's load factor (CONVEYOR_LOAD_FACTOR, 1 with none), rounded up. When it is reached, the
# script prints the command and exits 1, so a hold the case never lets go fails with what it waited for: a loop of
# the script's own (`until [ -e <file> ]; do sleep 0.1; done`) runs until a limit outside the test ends it, and the
# pack's lint (.conveyor/lint-poll.sh) fails it. The text is one line with no single quote and no backslash: it
# stands in quoted text, and in an argument of printf or sed. A case whose command must run in its own shell (one
# that takes a lock or a slot: wait_until runs its condition in a shell of its own, which would take it and lose it)
# makes wait_poll there with `eval "$(wait_fn)"`. It is here, in tests/helpers/wait.sh, which each case file that
# uses it sources (wait.test.sh with its case, t_waitpoll, among them), not in wait.sh: wait.sh is in the map's
# area core, and a change to it runs every engine case.
wait_fn() {
  local n; n=$(awk -v c="${WAIT_CEILING:-120}" -v f="${CONVEYOR_LOAD_FACTOR:-1}" 'BEGIN { x = c * f; print (x == int(x)) ? x : int(x) + 1 }')
  printf 'wait_poll() { _wp=0; until "$@"; do _wp=$((_wp + 1)); [ "$_wp" -le %s ] || { echo "wait_poll: not true after %s s: $*" >&2; exit 1; }; sleep 0.1; done; }\n' "$((n * 10))" "$n"
}
