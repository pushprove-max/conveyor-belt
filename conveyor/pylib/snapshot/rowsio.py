# SPDX-License-Identifier: Apache-2.0
"""The card rows the snapshot reads (snapshot(), lib/snapshot.sh): the rows of the copy and of the retried lines
(snaprows(), made here from the lines whole by pylib.rowsview, with no summary kept), those of the archived cards
(archrows(): the archive files to the sizes the copy noted), their join (ARCHJOIN), and each row with its live
record, its proof run and the other marks of the cards folder (the jq that writes $d/all)."""
import gzip
import os

from .. import rowsview, views
from .jqv import alt, g, loads


def consts(f, yes, lintyes):
    return {"max": f.maxreviews, "nodeps": f.nodeps, "yes": yes, "lintyes": lintyes, "shut": (f.shut, f.ownshut, f.engshut)}


def rows(lines, c):
    """The rows of card lines (text, one a line), as rows.jq makes them."""
    return rowsview.rows(views.records("".join(x + "\n" for x in lines).encode("utf-8")), c)


def archived(archat):
    """The lines of the archive files, each read to the size the copy noted (archrecs()); one with another inode than
    the copy noted was written whole since (a set-aside record put back in it: records.qhome()), and is read whole."""
    out = []
    for p, s, i in archat:
        with open(p, "rb") as fh:
            data = fh.read(s) if os.fstat(fh.fileno()).st_ino == i else fh.read()
        out += gzip.decompress(data).decode("utf-8", "replace").split("\n")
    return [x for x in out if x != ""]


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
    """JUDGEDLINE: each review line, and each picked line of a main-red fix card, as the Declined part reads them."""
    out = []
    for x in lines:
        if x == "":
            continue
        o = loads(x)
        if not isinstance(o, dict):
            continue
        if o.get("step") == "review" or (o.get("step") == "picked" and isinstance(o.get("mainRed"), str)):
            b = {"card": o.get("card"), "step": o.get("step")}
            if o.get("step") == "picked":
                b["mainRed"] = o.get("mainRed")
            else:
                j = o.get("judge")
                b.update(time=o.get("time"), model=o.get("model"), effort=o.get("effort"),
                         judge={k: j.get(k) for k in ("accepted", "declined", "outside", "selfheals")} if isinstance(j, dict) else j)
            out.append(b)
    return out


def archrows(archat, c):
    """(the archived rows, their pushes, their judged lines); ([], [], []) with no archive."""
    if not archat:
        return [], [], []
    lines = archived(archat)
    return rows(lines, c), archpush(lines), judgedline(lines)


def archjoin(arch, live):
    """ARCHJOIN: [the archived cards' rows, the live rows] as one list, the archived ones first; a split part shut as
    done on main after its lines went to the archive is one row."""
    dm = {r["card"]: r for r in live if r.get("step") == "landed" and r.get("sha") == ""}
    ac = {r["card"] for r in arch}
    out = []
    for r in arch:
        v = dm.get(r["card"])
        if v is not None:
            r = {**r, **{k: v.get(k) for k in ("step", "result", "sha", "reason", "tail", "kept")}}
            x = {**(r.get("x") or {}), **{k: g(v, "x", k) for k in ("endAt", "retriedAt", "retriedWhy", "blockedAt", "followups",
                                                                    "rollout", "diff", "paths", "batch")}}
            x["log"] = (x.get("log") or []) + alt(g(v, "x", "log"), [])
            r["x"] = x
        out.append(r)
    return out + [r for r in live if not (r.get("step") == "landed" and r.get("sha") == "" and r["card"] in ac)]


LIVEKEYS = ("step", "at", "turns", "last", "usage", "files", "tests", "list", "action", "waits", "before", "cli", "waitFor")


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
    if isinstance(g(v, "stats", "byModel"), dict):
        lv["stats"] = {"byModel": v["stats"]["byModel"]}
    return lv


def withlive(allrows, old, models, live, proof, away, capoff, red):
    """The jq of $d/all: each row with its live record (live), its proof run (proof), the card it gave way to,
    whether it is off the cap and its main-red title; then the retried rows (x.retried); each with models."""
    named = {}
    for r in old + allrows:
        if isinstance(r.get("card"), str):
            v = alt(r.get("name"), r.get("title"))
            if isinstance(v, str) and v != "":
                named[r["card"]] = v
    out = []
    for r in allrows:
        c = r.get("card")
        v, p = live.get(c), proof.get(c)
        r = dict(r)
        r["title"] = alt(red.get(c), r.get("title"))
        a = away.get(c)
        to = a.get("to") if isinstance(a, dict) else None
        r["gaveWay"] = alt(named.get(alt(a.get("toCard"), "")), None) if to == 0 else alt(to, None)
        r["gaveWayFixing"] = isinstance(a, dict) and a.get("fixing") is True
        r["offCap"] = capoff.get(c) is True
        log = g(r, "x", "log") or []
        last = log[-1] if log else None
        if v is not None and r.get("result") == "" and ((g(last, "step") == "start" and g(last, "of") == g(v, "step"))
                                                        or isinstance(g(v, "cli"), str)):
            r["live"] = livepart(v)
        if isinstance(p, dict) and r.get("result") == "" and g(last, "step") != "start":
            r["proof"] = {k: p.get(k) for k in ("at", "files", "tests", "list", "action")}
        out.append(r)
    for r in old:
        x = dict(r.get("x") or {})
        x["retried"] = True
        out.append({**r, "x": x})
    return [{**r, "models": models} for r in out]
