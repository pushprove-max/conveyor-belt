# SPDX-License-Identifier: Apache-2.0
# The idle test of the Foreman's Conveyor watcher for its bash callers. Idle: nothing on the belt and nothing to pick.
# Not idle when the card records changed after the snapshot was made (recordsNewer, commands/snapshot.sh): its empty
# belt can leave out a card begun since (#1032); nor when the control record did (controlNewer): its next can leave
# out an issue released since (#1961). The watcher itself (pylib/foreman/watch_conveyor.py: its PROBLEMS and reidle())
# reads it from its Python twin, with IDLETEXT, pylib/foreman/idle.py (pylib/tests/foreman/test_idle.py runs both on
# the same snapshots).
# shellcheck disable=SC2034 # IDLE is read by pylib/tests/foreman/test_idle.py, which runs it against idle.py
IDLE='def idle: type == "object" and .belt == [] and (.queue.next // null) == [] and .recordsNewer != true and .controlNewer != true;'
# The idle row's text, "<repo>: " before it in a wake: foreman/idle-fresh.sh (by idle.py's copy) finds the line by it to test it again.
# shellcheck disable=SC2034 # IDLETEXT is read by foreman/lib.sh pending_run
IDLETEXT='Conveyor is idle: nothing in flight and nothing to pick'
