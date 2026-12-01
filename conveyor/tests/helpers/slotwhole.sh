# SPDX-License-Identifier: Apache-2.0
# Case helpers from slotwhole.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2154 # these helpers read names that the case calling them sets

# A stand-in for a whole-suite runner, <name>: it asks for its turn (slot_whole), says it has it (<name>.on), and keeps
# it until told to end (<name>.go). Once it has its turn, a run inside it asks too and must not wait (<name>.inner):
# it would wait behind its own run. What slot_whole says goes to <name>.err.
wholerun() { # <name>
  ( slot_pool && slot_whole 2> "$d/$1.err" || exit 1; : > "$d/$1.on"
    ( slot_pool && slot_whole 2>> "$d/$1.err" ) && : > "$d/$1.inner"
    wait_until "[ -e '$d/$1.go' ]" ) &
}
