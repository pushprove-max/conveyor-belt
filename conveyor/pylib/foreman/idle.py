# SPDX-License-Identifier: Apache-2.0
"""The idle test of the Foreman's Conveyor watcher (watch_conveyor.py: its PROBLEMS' $idle and reidle()) and of
idle_fresh.py, and IDLETEXT, the idle row's text, which the waiter (waiter.sh) reads at its start by `idle-fresh.sh
--text` for pending_run (lib.sh). Idle: nothing on the belt and nothing to pick. Not idle when the card records changed after the snapshot was
made (recordsNewer, commands/snapshot.sh): its empty belt can leave out a card begun since (#1032); nor when the
control record did (controlNewer): its next can leave out an issue released since (#1961).
conveyor/pylib/tests/foreman/test_idle.py runs it on each form of snapshot."""
from ..rowsview import g
from ..snapshot.acts import values

# The idle row's text, "<repo>: " before it in a wake.
IDLETEXT = "Conveyor is idle: nothing in flight and nothing to pick"


def jq_e(text, f):
    """`jq -e <f>` of a text, as the shell reads its exit: True when every value of it reads, f gives no error on any,
    and f of the last is neither false nor null; False for a text with no value."""
    try:
        out = [f(v) for v in values(text)]
    except ValueError:
        return False
    return bool(out) and out[-1] is not None and out[-1] is not False


def idle_of(v):
    """The idle test of one value, as jq's `def idle: type == "object" and .belt == [] and (.queue.next // null) == []
    and .recordsNewer != true and .controlNewer != true` reads it: an object with nothing on the belt and nothing to pick, and no card record
    or control record changed after it was made. JqError (rowsview g) where jq stops (a .queue that is no object)."""
    # `.queue.next // null == []` is `.next == []`: false and null both give null, which is not [].
    return (isinstance(v, dict) and v.get("belt") == [] and g(v, "queue", "next") == []
            and v.get("recordsNewer") is not True and v.get("controlNewer") is not True)


def idle(text):
    """`jq -e "$IDLE idle"` of a snapshot's text: True when it reads idle."""
    return jq_e(text, idle_of)
