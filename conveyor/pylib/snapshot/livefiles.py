# SPDX-License-Identifier: Apache-2.0
"""What the snapshot reads of the cards folder (CARDS) beside the records: each card's live record (live(),
lib/views.sh), each bug-card check's (proofs()), the output times of the test runs (testouts()), the cards off the cap
(offcaps()), the cards that gave way (aways()), and the main-red fix cards' titles (redtitles(), lib/redfix.sh).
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
