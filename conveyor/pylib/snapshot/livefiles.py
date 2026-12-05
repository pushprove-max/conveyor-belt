# SPDX-License-Identifier: Apache-2.0
"""What the snapshot reads of the cards folder (CARDS) beside the records: each card's live record (live(),
lib/views.sh), each bug-card check's (proofs()), the output times of the test runs (testouts()), the cards off the cap
(offcaps()), the cards that gave way (aways()), the main-red fix cards' titles (redtitles(), lib/redfix.sh) and where
a card's step log is (steplog()).
Each is one object by card; a file that is gone or does not read gives no entry, as its jq gives none."""
import glob
import os

from .facts import readjson, readtext
from .jqv import cut, fromdate_or, isnum, jmax, loads, todate


def _docs(path):
    """Each JSON value of the file (jq reads every one), [] when it does not read."""
    t = readtext(path)
    if t is None:
        return []
    from .issues import docs
    try:
        return docs(t)
    except ValueError:
        return []


def _byname(pattern, suffix):
    out = {}
    for p in sorted(glob.glob(pattern)):
        c = os.path.basename(p)[:-len(suffix)]
        for v in _docs(p):
            out[c] = v
    return out


def live(cards):
    """{<card>: its live record} of CARDS/*.live."""
    return _byname(os.path.join(glob.escape(cards), "*.live"), ".live")


def proofs(cards):
    """{<card>: the live record of its check on main} of CARDS/mainrun/*.unfixed.live."""
    return _byname(os.path.join(glob.escape(cards), "mainrun", "*.unfixed.live"), ".unfixed.live")


def testouts(cards):
    """{<card>: the newest of its .test file's, its mutation check's (<card>.mut, <card>.mut.*) write times and its
    main run's live last and progress}, as UTC times."""
    acc = {}
    for p in sorted(glob.glob(os.path.join(glob.escape(cards), "mainrun", "*.live"))):
        c = os.path.basename(p)[:-5]
        if "." in c:
            continue
        try:
            v = loads(readtext(p) or "")
            ts = [fromdate_or(x) for x in (v.get("last"), v.get("progress")) if isinstance(x, str)]
            if any(t is None for t in ts):
                continue
            t = jmax(ts)
        except (ValueError, AttributeError):
            continue
        if isnum(t):
            acc.setdefault(c, []).append(t)
    g = glob.escape(cards)
    for p in glob.glob(os.path.join(g, "*.test")) + glob.glob(os.path.join(g, "*.mut")) + glob.glob(os.path.join(g, "*.mut.*")):
        n = os.path.basename(p)
        c = n.split(".mut", 1)[0] if n.endswith(".mut") or ".mut." in n else n[:-5]
        if "." in c:
            continue
        try:
            acc.setdefault(c, []).append(int(os.path.getmtime(p)))
        except OSError:
            continue
    return {c: todate(max(v)) for c, v in sorted(acc.items())}


# The log a step leaves beside a card's worktree, <card>.<log>, by the step of its record line: a session's output
# (build, fix, rebase, and the build that asked a decision), a review's findings and a test run's output.
STEPLOGS = {"build": "out", "fix": "out", "rebase": "out", "decision": "out", "review": "review", "test": "test"}


def steplog(cards, st, main, c, step):
    """The log of card c's step (STEPLOGS) where it is now, as the snapshot's paths name it, a path from the checkout
    main or from the cards folder: kept/<card>/<card>.<log> in the state folder st, where block() (lib/push.sh) moves a
    blocked card's logs, as a path from main when st is inside the checkout, else as a path from the cards folder (a
    state folder outside the checkout, the host file's stateDir), always with a leading ../ (one inside the cards folder
    as ../<cards folder name>/...); else <card>.<log> from the cards folder.
    None for a step with no log, or a log at neither place."""
    x = STEPLOGS.get(step)
    if x is None or not isinstance(c, str) or "/" in c or c in ("", ".", ".."):
        return None
    n = f"{c}.{x}"
    hascards = isinstance(cards, str) and cards != ""
    if isinstance(st, str) and st != "" and os.path.isfile(k := os.path.join(st, "kept", c, n)):
        p = os.path.relpath(k, main) if isinstance(main, str) and main != "" else ".."
        if p != ".." and not p.startswith(("../", "/")):
            return p
        if hascards:
            # A path with a slash that does not start with ../ is read from the checkout (hooks/units-fetch.sh file), so
            # a state folder inside the cards folder is named through the cards folder's own name.
            p = os.path.relpath(k, cards)
            return p if p.startswith("../") else os.path.join("..", os.path.basename(os.path.normpath(cards)), p)
    if hascards and os.path.isfile(os.path.join(cards, n)):
        return n
    return None


def batchlanded(cards, c):
    v = readjson(os.path.join(cards, f"{c}.batch"))
    return isinstance(v, dict) and v.get("landed") is not None and v.get("landed") is not False


def offcaps(cards):
    """{<card>: true} of each card in its land step that does not wait, and each card of a batch that landed."""
    out = {}
    for p in sorted(glob.glob(os.path.join(glob.escape(cards), "*.nocap"))) + sorted(glob.glob(os.path.join(glob.escape(cards), "*.batch"))):
        c = os.path.basename(p).rsplit(".", 1)[0]
        if batchlanded(cards, c):
            out[c] = True
        elif p.endswith(".nocap") and not os.path.exists(os.path.join(cards, f"{c}.idle")):
            s = (readtext(p) or "").split("\n", 1)[0]
            if s == "land":
                out[c] = True
    return out


def aways(cards):
    """{<card>: {to, toCard, fixing}} of each claim that gave way (giveway(), lib/claim.sh)."""
    out = {}
    for p in sorted(glob.glob(os.path.join(glob.escape(cards), "*.claim"))):
        c = os.path.basename(p)[:-6]
        for v in _docs(p):
            if isinstance(v, dict) and v.get("away") is True and isnum(v.get("to")) and not isinstance(v.get("to"), bool):
                out[c] = {"to": v["to"], "toCard": v.get("toCard") if isinstance(v.get("toCard"), str) else None,
                          "fixing": v.get("fixing") is True}
    return out


def redtitle(e):
    cases = ", ".join(c.get("case") for c in e.get("cases") or [])
    if e.get("push"):
        t = f"Push blocked: {e['push'].get('check')} fails on main" + ("" if not cases else "; main is red: " + cases)
    else:
        t = "Main is red: " + cases
    return cut(t, 200)


def redtitles(path):
    """{<card>: its title as its entry of the main-red record is now}; {} when the record does not read."""
    v = readjson(path)
    try:
        return {e["card"]: redtitle(e) for e in (v.get("reds") or []) if isinstance(e, dict) and e.get("card")}
    except (AttributeError, TypeError):
        return {}
