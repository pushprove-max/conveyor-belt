# SPDX-License-Identifier: Apache-2.0
# Case helpers from pick.test.sh that other case files use too: each file that uses one sources this file.

# <command> [<arg>...] in a shell with the engine's functions, sourced as the loop's turn sources them
# (commands/run.sh): a case of one function calls it, not the whole program. Its stderr goes to $T/$CASE/err.
pickfn() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && "$@" ) 2> "$T/$CASE/err"
}
