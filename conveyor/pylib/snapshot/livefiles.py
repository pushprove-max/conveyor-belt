# SPDX-License-Identifier: Apache-2.0
"""What the snapshot reads of the cards folder (CARDS) beside the records: each card's live record (live(),
lib/views.sh), each bug-card check's (proofs()), the output times of the test runs (testouts()), the cards off the cap
(offcaps()), the cards that gave way (aways()), and the main-red fix cards' titles (redtitles(), lib/redfix.sh).
Each is one object by card; a file that is gone or does not read gives no entry, as its jq gives none."""
import glob
import os

from .facts import readtext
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



def offcaps(cards, cap):
    """{<card>: true} for landing, GitHub and part waits (the latter two stay off-cap with .idle), and for cards
    parked on their decision, up to parkfree()'s limit (lib/runwake.sh) at the card cap `cap`. A card's end removes its
    mark (block() and tidy(), lib/push.sh), so a mark here is a live card's."""
    out, parked = {}, 0
    for p in sorted(glob.glob(os.path.join(glob.escape(cards), "*.nocap"))):
        c = os.path.basename(p).rsplit(".", 1)[0]
        s = (readtext(p) or "").split("\n", 1)[0]
        parked += s == "decision"
        if s in ("github", "part") or (s == "land" and not os.path.exists(os.path.join(cards, f"{c}.idle"))) \
                or (s == "decision" and parked <= max(4, cap * 2)):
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
        t = "Main is red: " + ("checks after landing" if e.get("post") else cases)
    return cut(t, 200)


def redtitles(entries):
    """Current titles by card from the same copy as the pick order."""
    return {e["card"]: redtitle(e) for e in entries if e.get("card")}
