# SPDX-License-Identifier: Apache-2.0
# Case helpers from fileeach.test.sh that other case files use too: each file that uses one sources this file.

# The worktree $T/$CASE/wt of a fresh main, and a pool of the case's own of <n> slots (the host file's testSlots, in a
# folder no other case shares), so the slots the run can hold are those <n>.
sidewt() { # <n>
  export XDG_CONFIG_HOME=$T/$CASE/config
  setup '[]'; git -C "$R" worktree add -q --detach "$T/$CASE/wt" && mkdir -p "$T/$CASE/wt.testlog" "$XDG_CONFIG_HOME/conveyor" \
    && echo "{\"testSlots\": $1, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the worktree and its pool"
}

# A card's run of the test files <file>... of the worktree, each alone with bash, as its Test step runs it: the command
# filecmd() makes for a card's list, run by testonce() with the engine as serve.sh loads it. SLOT_HOME is set, so the run
# itself takes no slot (as in loadfactor.test.sh): each file takes one of the case's pool. With SIDEFAST set, the run
# stops at its first failure (filecmd() fast: failfast.test.sh). With SIDEPOOL, the pack's test.poolCommand, the files
# run through its workers (filecmd()'s fourth argument). Exits as the run;
# testfails()'s reading of its output is in $T/$CASE/fails.
siderun() { # <file>...
  local w=$T/$CASE/wt
  # shellcheck disable=SC2034 # LIVE, STUCK, TEST_TIMEOUT, TEST_FILES and TEST_GIVEN (as listcmd() sets them) are read by watch(), testclock() and testonce()
  ( LIVE=0.2 STUCK=1200 TEST_TIMEOUT=${SIDELIMIT:-60} TEST_FILES=$(printf '%s\n' "$@") TEST_GIVEN=$#; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards SLOT_HOME=$T/$CASE/slot
    cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/serve.sh")" || exit 99
    testonce "$w" "$(filecmd bash files "${SIDEFAST:+fast}" "${SIDEPOOL:-}")"; rc=$?; testfails "$w.test" "$rc" > "$T/$CASE/fails"; exit $rc )
}
