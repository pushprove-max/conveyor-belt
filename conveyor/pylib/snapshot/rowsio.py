# SPDX-License-Identifier: Apache-2.0
"""Live marks and the record fold while state.db summaries rebuild."""
import gzip
import os

from .. import rowsview, views
from .jqv import alt, g, loads


def consts(f, yes, lintyes):
    return {"max": f.maxreviews, "nodeps": f.nodeps, "yes": yes, "lintyes": lintyes, "shut": (f.shut, f.ownshut, f.engshut)}


def rows(lines, c):
    """The rows of card lines (text, one a line), as rows.jq makes them."""
    return rowsview.rows(views.records("".join(x + "\n" for x in lines).encode("utf-8")), c)


def archived(archat, live):
    """The lines of the archive files, each read to the size the copy noted (archrecs()); one with another inode than
    the copy noted was written whole since (a set-aside record put back in it: qarchput(), lib/qsplit.sh), and is read
    whole, less each card's lines from its first line the copy's live records (live: its lines) hold: an archive run
    after the copy moved that card's lines there, and a record of it put back goes among them (timeplace()); read,
    they would give the card a second row. Its lines before that one were archived before the copy, and stay."""
    out, held = [], None
    for p, s, i, _ in archat:
        with open(p, "rb") as fh:
            same = os.fstat(fh.fileno()).st_ino == i
            data = fh.read(s) if same else fh.read()
        ys = gzip.decompress(data).decode("utf-8", "replace").split("\n")
        if not same:
            held = set(live) if held is None else held
            ys = movedout(ys, held)
        out += ys
    return [x for x in out if x != ""]


def joined(raw, live):
    """An archive restart before the trim can publish the same picked run twice."""
    if raw[0] in raw[1:] and loads(raw[0]).get("step") == "picked":
        n = raw.index(raw[0], 1)
        while raw[:n] == raw[n:2 * n]:
            raw = raw[n:]
    return movedout(raw, set(live)) + live


def from_records(paths, live, c):
    """Fold archived cards with their live tails in the same order as summaries.refresh."""
    if not paths:
        return [], rows(live, c), []
    lines = archived(paths, live)
    prior, current = {}, {}
    for source, groups in ((lines, prior), (live, current)):
        for line in source:
            if not line.strip():
                continue
            x, = views.records(line.encode())
            if x.get("step") != "push":
                groups.setdefault(x.get("card"), []).append(line)
    merged = [line for cid, raw in prior.items() for line in joined(raw, current.pop(cid, []))]
    return rows(merged, c), rows([line for group in current.values() for line in group], c), lines


def movedout(ys, held):
    """ys less each card's lines from its first line in held on (archived())."""
    gone, out = set(), []
    for y in ys:
        try:
            o = loads(y)
        except ValueError:
            o = None
        c = o.get("card") if isinstance(o, dict) and isinstance(o.get("card"), str) else None
        if y in held and c is not None:
            gone.add(c)
        if y not in held and (c is None or c not in gone):
            out.append(y)
    return out


def archpush(lines):
    """ARCHPUSH: each push or pushed line as the pushes question gives it: {step, time, sec[, head]}."""
    out = []
    for x in lines:
        try:
            o = loads(x)
        except ValueError:
            continue
        if isinstance(o, dict) and o.get("step") in ("push", "pushed"):
            p = {"step": o.get("step"), "time": o.get("time"), "sec": o.get("sec")}
            if isinstance(o.get("head"), str) and o["head"] != "":
                p["head"] = o["head"]
            out.append(p)
    return out


def judgedline(lines):
    """JUDGEDLINE: each review line, and each picked line of a main-red fix card, as the Declined part reads them; a
    review line also keeps its stop (why the card's reviews ended, when they did), for reviewStops
    (snapcost.reviewstops()); so does each loopend line, the stop of the review line before it, written with no stop
    when a fix round followed it that only a warm session may run, whose session went cold (cardfix(), lib/card.sh)."""
    out = []
    for x in lines:
        if x == "":
            continue
        o = loads(x)
        if not isinstance(o, dict):
            continue
        if o.get("step") == "loopend":
            out.append({"card": o.get("card"), "step": "loopend", "time": o.get("time"), "stop": o.get("stop")})
        elif o.get("step") == "review" or (o.get("step") == "picked" and isinstance(o.get("mainRed"), str)):
            b = {"card": o.get("card"), "step": o.get("step")}
            if o.get("step") == "picked":
                b["mainRed"] = o.get("mainRed")
            else:
                j = o.get("judge")
                b.update(time=o.get("time"), model=o.get("model"), effort=o.get("effort"),
                         judge={k: j.get(k) for k in ("accepted", "declined", "outside", "selfheals")} if isinstance(j, dict) else j)
                if isinstance(o.get("stop"), str):
                    b["stop"] = o["stop"]
            out.append(b)
    return out


LIVEKEYS = ("step", "at", "turns", "last", "usage", "files", "tests", "list", "action", "actionAt", "waits", "before", "cli", "waitFor", "github")


def livepart(v):
    """A running card's live part, from its live record v."""
    lv = {k: g(v, k) for k in LIVEKEYS}
    if g(v, "zero") is True:
        lv["zero"] = True
    if rowsview.truth(g(v, "model")):
        lv["model"] = v["model"]
    if isinstance(g(v, "effort"), str) and v["effort"] != "":
        lv["effort"] = v["effort"]
    if isinstance(g(v, "stalled"), str):
        lv["stalled"] = v["stalled"]
    # The CLI the step's seat runs it on (watch(), lib/session.sh): the running step's model pill (track.py lmodelnow()).
    if isinstance(g(v, "seatCli"), str) and v["seatCli"] != "":
        lv["seatCli"] = v["seatCli"]
    if isinstance(g(v, "stats", "byModel"), dict):
        lv["stats"] = {"byModel": v["stats"]["byModel"]}
    return lv


def withlive(allrows, old, models, live, proof, away, capoff, red, movedout=""):
    """The jq of $d/all: each row with its live record (live), its proof run (proof), the card it gave way to,
    whether it is off the cap and its main-red title; then the retried rows (x.retried) of cards with no live row; each with models, and
    movedOut: true on a split part closed with the reason movedout (MOVEDOUT, lib/paths.sh: `shut <card id> --moved`),
    which metrics.landed() reads as not landed. Bug: the Board listed it in Landed today and counted it as landed."""
    named = {}
    for r in old + allrows:
        if isinstance(r.get("card"), str):
            v = alt(r.get("name"), r.get("title"))
            if isinstance(v, str) and v != "":
                named[r["card"]] = v
    # Release can move just the closing line from the ended list. Keep the full archived history as retried.
    reopened = {r["card"] for r in old if r.get("step") == "closed"}
    out = []
    for r in allrows:
        c = r.get("card")
        v, p = live.get(c), proof.get(c)
        r = dict(r)
        if c in reopened and r.get("step") == "closed":
            r["x"] = {**r["x"], "retried": True}
        r["title"] = alt(red.get(c), r.get("title"))
        a = away.get(c)
        to = a.get("to") if isinstance(a, dict) else None
        r["gaveWay"] = alt(named.get(alt(a.get("toCard"), "")), None) if to == 0 else alt(to, None)
        r["gaveWayFixing"] = isinstance(a, dict) and a.get("fixing") is True
        r["offCap"] = capoff.get(c) is True
        log = g(r, "x", "log") or []
        last = log[-1] if log else None
        if v is not None and r.get("result") == "" and (g(last, "of") == g(v, "step") if g(last, "step") == "start"
                                                        else isinstance(g(v, "cli"), str)):
            r["live"] = livepart(v)
        if isinstance(p, dict) and r.get("result") == "" and g(last, "step") != "start":
            r["proof"] = {k: p.get(k) for k in ("at", "files", "tests", "list", "action")}
        out.append(r)
    # A card with live rows is not listed again by its retried lines: a landed card whose filing step `retry` ran again
    # (refiling(), commands/retry.sh) moves its blocked line alone. Bug: the snapshot listed that card twice.
    livec = {r["card"] for r in allrows if isinstance(r.get("card"), str)}
    for r in old:
        if r.get("card") in livec:
            continue
        x = dict(r.get("x") or {})
        x["retried"] = True
        out.append({**r, "x": x})
    return [{**r, "models": models, **({"movedOut": True} if movedout and r.get("step") == "closed" and r.get("reason") == movedout else {})}
            for r in out]
