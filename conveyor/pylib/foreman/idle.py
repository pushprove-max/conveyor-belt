# SPDX-License-Identifier: Apache-2.0
"""The idle test of the Foreman's Conveyor watcher (watch_conveyor.py: its PROBLEMS' $idle and reidle()) and of
idle_fresh.py, and IDLETEXT, the idle row's text. Idle: nothing on the belt and nothing to pick. Not idle when the card records changed after the snapshot was
made (recordsNewer, commands/snapshot.sh): its empty belt can leave out a card begun since (#1032); nor when the
control record did (controlNewer): its next can leave out an issue released since (#1961).
The idle row (idlerow()) has a second form: paused (`control pause`), nothing on the belt, and released issues or
cards that wait on the pause alone, PAUSED with their count, as a card is there to pick once the belt resumes. Its key
holds the count, so a pause after an idle wake, or a new count, wakes again. While released-but-held parts are there
(relheld.py), HELD takes the place of IDLETEXT and PAUSEDHELD that of PAUSED, and names them. IDLERE matches the end of
a wake's line of any form, which the waiter (waiter.sh) reads at its start by `idle-fresh.sh --text` for pending_run (lib.sh).
conveyor/pylib/tests/foreman/test_idle.py runs it on each form of snapshot."""
from ..rowsview import each, g
from ..snapshot.acts import values
from ..snapshot.rellimit import pauselift

# The idle row's text, "<repo>: " before it in a wake.
IDLETEXT = "Conveyor is idle: nothing in flight and nothing to pick"
# The idle row's text while the belt is paused and released cards wait on the pause alone, their count in it.
PAUSED = "paused: {} released card(s) wait"
# The count and names of the released-but-held parts (relheld.py) in the idle row's text.
HELDPART = "{} released card(s) are held: {}"
# The idle row's text in place of IDLETEXT, and in place of PAUSED, while released-but-held parts are there.
HELD = "Conveyor is idle, but " + HELDPART
PAUSEDHELD = PAUSED + ", and " + HELDPART
WAITING = "; {} held card(s) waiting for release"
# The end of a wake's idle line ("<repo>: " and the text of any form), in a form both Python's re and `grep -E` read:
# IDLETEXT has no character either reads as special, the others their parentheses.
IDLERE = ": (" + "|".join([IDLETEXT] + [x.replace("(", r"\(").replace(")", r"\)") for x in (
    PAUSED.format("[0-9]+"), HELD.format("[0-9]+", ".+"), PAUSEDHELD.format("[0-9]+", "[0-9]+", ".+"))]) + ")"
IDLERE += "(" + WAITING.format("[0-9]+").replace("(s)", r"\(s\)") + ")?$"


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


def lifted(v):
    """Whether a red release or a refused release step lifts the pause of a snapshot value for its fix cards, as
    pauselift() (lib/relfix.sh) reads the control record and the release run (CARDS/release/run.json, the snapshot's
    suites entry of kind release)."""
    s = v.get("suites")
    r = next((x for x in s if isinstance(x, dict) and x.get("kind") == "release"), None) if isinstance(s, list) else None
    return pauselift(v.get("control"), r)


def pausewaits(v):
    """The released issues and cards of a snapshot value that wait on the pause alone: those the pick takes once the
    belt resumes (`control resume`) and not before. The pause (`control pause`) holds them while nothing is on the
    belt: each issue of queue.order (the whole pick list: queue.next has its first 10 alone) and each queued card that
    is released (not held), skipped by no rule and waiting on no issue or card; neither one the release limit keeps
    off the belt (release) nor one of a kind no lane takes (queue.unserved), as the pause does not hold those alone.
    While a red release or a refused release step lifts the pause (lifted()), the release limit's state
    (queue.releaseLimit, as the pick reads it) says which: on (its set), the pick takes the release's fix cards now
    and the limit holds each other card, so 0; off (null: no fix card filed), the pick takes nothing until the resume,
    so each one counts. 0 for any other mode, for a snapshot made before the last change of the card records or the
    control record (as idle_of()), and for a queue of no known shape: a queue.order that is not a list (not read),
    queue.cards or queue.unserved neither a list nor missing, or, while a red release or a refused release step lifts
    the pause, a queue.releaseLimit missing or not null."""
    if not isinstance(v, dict) or v.get("belt") != [] or v.get("recordsNewer") is True or v.get("controlNewer") is True:
        return 0
    c, q = v.get("control"), v.get("queue")
    if not isinstance(c, dict) or c.get("mode") != "pause" or not isinstance(q, dict) or not isinstance(q.get("order"), list):
        return 0
    cards, un = q.get("cards") or [], q.get("unserved") or []
    if not isinstance(cards, list) or not isinstance(un, list):
        return 0
    if lifted(v) and ("releaseLimit" not in q or q["releaseLimit"] is not None):
        return 0
    off = {i for x in un if isinstance(x, dict) and isinstance(x.get("cards"), list) for i in x["cards"]}
    return (sum(1 for x in q["order"] if isinstance(x, dict) and x.get("release") is None and x.get("issue") not in off)
            + sum(1 for x in cards if isinstance(x, dict) and x.get("held") is not True and x.get("rule") is None
                  and x.get("waitsFor") in (None, []) and x.get("release") is None and x.get("card") not in off))


def idlerow(v, held=()):
    """(key, text) of the idle row of one snapshot value, None when it has none: ("idle:paused:<n>", PAUSED with n)
    while n released issues or cards wait on the pause alone (pausewaits()), else ("idle", IDLETEXT) when it reads idle
    (idle_of()). While held, the names of the record's released-but-held parts (relheld.names()), is not empty, the key
    includes ":held:<names, comma-joined>" and the text is PAUSEDHELD or HELD with them, so a new set wakes again.
    Cards and issues waiting for owner release add their count to the key and text."""
    n = pausewaits(v)
    if not n and not idle_of(v):
        return None
    key = f"idle:paused:{n}" if n else "idle"
    text = PAUSED.format(n) if n else IDLETEXT
    if held:
        key += f":held:{','.join(held)}"
        names = ", ".join(held)
        text = PAUSEDHELD.format(n, len(held), names) if n else HELD.format(len(held), names)
    waiting = len(each(g(v, "needsYou", "heldCards"), optional=True))
    # Covered issues still count through open.held below.
    waiting += sum(1 for row in each(g(v, "needsYou", "covered"), optional=True) if g(row, "card"))
    for issue in each(g(v, "open", "held"), optional=True):
        reasons = each(g(issue, "reasons"), optional=True)
        # Exclude a split umbrella even when heldwhy still shows an owner hold from before the split: the idle total
        # counts the held slices, and releasing the umbrella would build nothing.
        if any(g(r, "kind") == "split" for r in reasons):
            continue
        if (g(issue, "umbrella") or g(issue, "sliceCards")) and any(
                g(r, "kind") == "card" and g(r, "step") == "closed" for r in reasons):
            continue
        if any(g(r, "kind") == "you" for r in reasons):
            waiting += 1
    if waiting:
        return f"{key}:waiting:{waiting}", text + WAITING.format(waiting)
    return key, text


def iskey(k):
    """Whether a watcher key is an idle row's (idlerow()): "idle", or "idle:" and more."""
    return k == "idle" or k.startswith("idle:")


def idleline(text, held=()):
    """The idle row's text of a snapshot's text (idlerow() of its last value, with held), as `jq -e` reads it (jq_e):
    None when a value does not read or gives an error, or the last one has no idle row. The watcher's reidle() and
    idle_fresh.py compare it with a line put before: a line whose text is not this one now is stale."""
    try:
        out = [idlerow(v, held) for v in values(text)]
    except ValueError:
        return None
    return out[-1][1] if out and out[-1] else None


def hasrow(text):
    """Whether a snapshot's text has an idle row of any form (idleline()): the reads that give the row its
    released-but-held parts (relheld.names()) ask it first, as the parts are read only for such a snapshot."""
    return idleline(text) is not None
