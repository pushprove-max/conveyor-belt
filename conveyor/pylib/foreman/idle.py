# SPDX-License-Identifier: Apache-2.0
"""The idle rule of conveyor/lib/reidle.sh for the Foreman's Python side: its IDLE test (the jq `def idle` that
watch-conveyor.sh's PROBLEMS and reidle() read a snapshot by) and its IDLETEXT, the same in each. reidle.sh says why
each part of the test is there. reidle.sh stays for its bash callers; conveyor/pylib/tests/foreman/test_idle.py runs
both on the same snapshots."""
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
    """`idle` of reidle.sh IDLE, of one value: an object with nothing on the belt and nothing to pick, and no card record
    or control record changed after it was made. JqError (rowsview g) where jq stops (a .queue that is no object)."""
    # `.queue.next // null == []` is `.next == []`: false and null both give null, which is not [].
    return (isinstance(v, dict) and v.get("belt") == [] and g(v, "queue", "next") == []
            and v.get("recordsNewer") is not True and v.get("controlNewer") is not True)


def idle(text):
    """`jq -e "$IDLE idle"` of a snapshot's text: True when it reads idle."""
    return jq_e(text, idle_of)
