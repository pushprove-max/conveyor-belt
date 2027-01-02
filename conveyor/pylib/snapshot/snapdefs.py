# SPDX-License-Identifier: Apache-2.0
"""The definitions the snapshot (snapmain.out()) builds its record with: the dollars of a list of
steps (priced, leftout, estimated, usd, gap), a card's seats (seatsof) and cost so far (sofar), and Snap, the inputs
with what that jq works out of them once ($c, $runsOf, $laterk, the times of a card, its parent, umbrella, split part,
who opened its issue, a landed card's row and the forecast). The comments in lib/snapshot.sh say what each means."""
import math
import time

from ..rowsview import issuepick, jkey
from . import cards
from .cards import seatsof
from .jqv import (
    add,
    alt,
    capture,
    each,
    fromdate,
    g,
    group_by,
    isnum,
    iso_epoch,
    jadd,
    jcmp,
    jround,
    r4,
    sort_by,
    sub,
    tostring,
    truth,
)
from .metrics import check_tokens, med, runsof
from .snapopen import unmet
from .track import reviews, track
from .upnext import openedby

FROMLINE = r"(?m)^From: (?<l>[A-Za-z0-9][A-Za-z0-9-]*(\[bot\])?), who opened the issue this follows up\.$"


def priced(xs):
    return r4(alt(add([s.get("usd") for s in xs if isnum(s.get("usd"))]), 0))


def leftout(xs):
    return sum(1 for s in xs if s.get("usd") is None)


def estimated(xs):
    return sum(1 for s in xs if s.get("estimate") is not None)


def usd(xs):
    """usd: 0 of none, null when one has no price, else their sum to 4 places."""
    if not xs:
        return 0
    if any(s.get("usd") is None for s in xs):
        return None
    return r4(add([s["usd"] for s in xs]))


def gap(c):
    rs = each(c.get("runSteps"))
    return {"usdKnown": priced(rs), "notPriced": leftout(rs), "estimate": any(s.get("estimate") is not None for s in rs)}


def day(t):
    return time.strftime("%Y-%m-%d", time.localtime(fromdate(t)))


def donereading(steps):
    """True when any finished step ran a model (not test)."""
    return any(s.get("step") != "test" for s in steps)


def donetokens(c, steps=None):
    """A card's finished tokens (x.tokens plus safety-check tokens from its priced steps)."""
    steps = each(alt(c.get("runSteps"), c.get("steps"))) if steps is None else steps
    tk = g(c, "x", "tokens")
    checks = sum(map(check_tokens, steps))
    return {**(tk or {}), "codex": jadd(g(tk, "codex"), checks)} if checks else tk


def sofar(c):
    """sofar: a belt card's tokens and dollars so far, its running step's too."""
    lv = alt(c.get("live"), {})
    u = alt(g(lv, "usage"), None)
    lu = g(c, "live", "usd")
    steps = each(alt(c.get("runSteps"), c.get("steps")))
    reading = donereading(steps) or jcmp(alt(add(list(alt(u, {}).values())), 0), 0) > 0
    tk = donetokens(c, steps)
    done_tokens = tk
    if u is not None:
        tk = dict(alt(tk, {}))
        if g(c, "live", "step") == "review" and not alt(g(c, "live", "model"), "").startswith("claude-"):
            tk["codex"] = jadd(tk.get("codex"), jadd(u.get("input"), u.get("output")))
        else:
            tk["claude"] = jadd(tk.get("claude"), jadd(jadd(jadd(u.get("input"), alt(u.get("write"), 0)), alt(u.get("write1h"), 0)), u.get("output")))
    us = None if not reading or c.get("usd") is None or (u is not None and lu is None) else r4(c["usd"] + alt(lu, 0))
    gp = gap(c)
    return {"reading": reading, "atEnd": not reading and g(c, "live", "zero") is True, "tokens": tk, "usd": us,
            "usdKnown": r4(gp["usdKnown"] + alt(lu, 0)), "notPriced": gp["notPriced"] + (1 if u is not None and lu is None else 0),
            "estimate": gp["estimate"], "doneTokens": done_tokens}


def fromline(x):
    m = capture(alt(g(x, "body"), ""), FROMLINE)
    return None if m is None else m.get("l")


def reasonof(c):
    n = "; " + alt(g(c, "x", "retriedWhy"), "")
    r = alt(c.get("reason"), "")
    if n != "; " and r.endswith(n):
        r = r[:len(r) - len(n)]
    if len(r) <= 800:
        return r
    return sub(r[:400], r"\s+\S*$", "") + " … " + sub(r[-400:], r"^\S*\s+", "")


def secof(s, e):
    return 0 if e is None else max(fromdate(e) - fromdate(s), 0)


_UNSET = object()


class Snap:
    """The inputs (i: the jq's named arguments) and what the jq works out of them once."""

    def __init__(self, i):
        self.i, self.h, self.ctl = i, i["hs"], i["control"]
        self.testskip = g(self.ctl, "rules", "testskip")
        self.all0, self.waits = i["all"][0], i["all"][1]
        self.iss, self.mx, self.tracks = i["iss"], i["max"], {}
        self.tac, self.tid = i["tt"]["tac"], i["tt"]["tid"]
        # Keep manual seat choices in all0 for spend, outside the card runs and the belt.
        runs = [c for c in self.all0 if not issuepick(c.get("card"), c.get("issue"))]
        self.runsOf = runsof(runs)
        self.laterk = {tostring(k["card"]): True for r in self.runsOf.values() for k in r[:-1]}
        running = self.h.get("pushing")
        if g(running, "stale"):
            running = None
        push = running or self.h.get("pushError")
        carried = {g(y, "card") for y in each(g(push, "cards"), True)}
        # Turning off automatic pushes changes the track, but the failed batch still needs attention.
        self.failed_push = set() if running else carried
        waiting = "wait" if pushoff(self.ctl) else "unpushed"
        state = "push" if running else "pushheld" if g(push, "kind") == "check" else "pushfail"
        if not running and waiting == "wait":
            state = waiting
        self.un = {jkey(g(u, "sha")): state if g(u, "card") in carried else waiting for u in each(self.h.get("unpushed"))}
        self.open_numbers = {jkey(y.get("number")) for y in self.iss or []}
        self.c = [self.after(dict(c)) for c in runs if not truth(g(c, "x", "retried"))]
        self.bycard = {c.get("card"): {"s": c.get("startedAt"), "e": g(c, "x", "endAt"), "from": g(c, "x", "from")} for c in self.all0}
        froms = {g(c, "x", "from") for c in self.all0 if isinstance(g(c, "x", "from"), str)}
        self.rowof = {c.get("card"): c for c in self.all0 if c.get("card") in froms}
        self.parents = {tostring(f): c.get("issue") for c in self.all0 if g(c, "x", "followups") is not None for f in each(c["x"]["followups"])}
        self.ums = {tostring(x.get("number")): x["umbrella"] for x in alt(self.iss, []) if x.get("umbrella") is not None}
        self.bys = {tostring(x.get("number")): self.byis(x) for x in alt(self.iss, [])}
        self.iss_meta = {}
        for x in alt(self.iss, []):
            if not isinstance(x, dict) or not isnum(x.get("number")) or x["number"] <= 0:
                continue
            m = {}
            if isinstance(x.get("key"), str) and x["key"]:
                m["issueKey"] = x["key"]
            if "url" in x:
                m["issueUrl"] = x["url"] if isinstance(x["url"], str) and x["url"] else None
            if m:
                self.iss_meta[tostring(x["number"])] = m
        self.splits, self.places = self.splitsof()
        pe = self.h.get("pushError")
        self.perr = None if pe is None else ". ".join(
            ([f"{pe['check']} failed"] if isinstance(pe.get("check"), str) else []) + ([f"Log: {pe['log']}"] if isinstance(pe.get("log"), str) else [])
            + [tostring(alt(pe.get("reason"), "the push of main failed"))])

    def after(self, c):
        """$c: a card not given back, with x.shut (its issue known closed) and x.after (its push and issue close)."""
        x = c["x"] = dict(alt(c.get("x"), {}))
        x["shut"] = c.get("issue") != 0 and self.iss is not None and jkey(c.get("issue")) not in self.open_numbers
        x["after"] = self.afterof(c)
        return c

    def afterof(self, c):
        if c.get("step") != "landed":
            return None
        h = self.h
        sha = jkey(c.get("sha"))
        if sha in self.un:
            return self.un[sha]
        log = each(g(c, "x", "log"))
        p = ([y for y in log if y.get("step") == "pushed"] or [None])[-1]
        il = ([y for y in log if y.get("step") == "issue"] or [None])[-1]
        if c.get("issue") == 0 or p is None or p.get("pr") is not None or truth(c["x"].get("shut")):
            return None
        if il is None:
            return "issue" if fromdate(h.get("time")) - fromdate(p.get("time")) < self.i["wait"] else "issuefail"
        # A card that landed with unmet Done-when items lands with Refs, not Closes (lib/dwopen.sh): its issue stays open
        # by design, and a failed issue line (dwkept(): GitHub refused the comment) is no failed close.
        return "issuefail" if il.get("result") != "ok" and unmet(c) is None else None

    def track(self, c, perr, rv=None, wait=_UNSET):
        """Card c's track; rv: its reviews() when the caller has them; wait: its waitof() when the caller already read
        it (beltrow()). The track reads c's wait as the belt row does: a stale wait (waitof()) dropped. Bug: the track
        said "waiting on a card that changes the same files" on a card whose row waits on none."""
        k = (id(c), perr)
        if k not in self.tracks:
            lv = c.get("live")
            if truth(g(lv, "waits", "on")):
                if wait is _UNSET:
                    # Imported here, not at the top: snapbelt imports this module.
                    from .snapbelt import waitof
                    wait = waitof(self, c)
                tc = {**c, "live": {**lv, "waits": None}} if not truth(wait) else c
            else:
                tc = c
            self.tracks[k] = (c, track(tc, self.mx, perr, rv, self.testskip))
        return self.tracks[k][1]

    def row(self, k, s, e):
        return {"card": k.get("card"), "start": k.get("startedAt"), "end": g(k, "x", "endAt"), "sec": secof(s, e), "reason": reasonof(k),
                "retried": alt(g(k, "x", "retriedWhy"), None), "track": self.track(k, None)}

    def chain(self, f, n):
        p = self.bycard.get(f) if f is not None else None
        if f is None or n > 20 or p is None:
            return {"sec": 0, "start": None, "earlier": []}
        r = self.chain(p["from"], n + 1)
        return {"sec": r["sec"] + secof(p["s"], p["e"]), "start": alt(r["start"], p["s"]),
                "earlier": [*r["earlier"], self.row(self.rowof[f], p["s"], p["e"])]}

    def times(self, c):
        """times: the card's start, pick-up, the seconds and rows of the earlier cards whose work it resumes, total."""
        r = self.chain(g(c, "x", "from"), 0)
        seen = {e["card"] for e in r["earlier"]}
        more = [k for k in alt(self.runsOf.get(c.get("card")), [])[:-1] if k.get("card") not in seen]
        prior = r["sec"] + alt(add([secof(k.get("startedAt"), g(k, "x", "endAt")) for k in more]), 0)
        st = [s for s in [r["start"], *[k.get("startedAt") for k in more], c.get("startedAt")] if isinstance(s, str)]
        e = g(c, "x", "endAt")
        return {"start": min(st) if st else None, "pickedAt": c.get("startedAt"), "priorSec": prior,
                "earlier": sort_by(r["earlier"] + [self.row(k, k.get("startedAt"), g(k, "x", "endAt")) for k in more], lambda x: x["start"]),
                "totalSec": None if e is None else prior + max(fromdate(e) - fromdate(c.get("startedAt")), 0)}

    def parent(self, c):
        return self.parents.get(tostring(c.get("issue")))

    def umbrella(self, c):
        u = self.ums.get(tostring(c.get("issue")))
        return {} if u is None else {"umbrella": u}

    def splitsof(self):
        """$splits (each split issue's slice cards, the grown ones after them) and $places (cards.places()); self.grown
        the grown lines of every card ($grown), which splitOutcome reads too."""
        grown = self.grown = [{"card": c.get("card"), "cards": y["grown"]["cards"]} for c in self.all0 for y in each(g(c, "x", "log"), True)
                              if isinstance(g(y, "grown", "cards"), list)]
        sp = [c for c in self.c if isinstance(g(c, "x", "split", "cards"), list) and c["x"]["split"]["cards"] != []]
        splits = {tostring(grp[0].get("issue")): cards.splitgrown(grp[-1]["x"]["split"]["cards"], grown, self.tid)
                  for grp in group_by(sp, lambda c: c.get("issue"))}
        return splits, cards.places(self.c, self.all0, self.tid)

    def partof(self, c, label):
        return cards.partof(c, label, self.places)

    def byis(self, x):
        b = openedby(x, self.i["ow"])
        fl = fromline(x) if b["role"] == "you" else None
        return {"by": b, **({"from": fl} if fl is not None else {})}

    def byof(self, c):
        if c.get("issue") == 0:
            t = self.tac.get(c["card"]) if isinstance(c.get("card"), str) else None
            fl = fromline(alt(t, {}))
            return {} if fl is None else {"from": fl}
        return alt(self.bys.get(tostring(c.get("issue"))), {})

    def issmeta(self, item, num=None):
        """Normalized issueKey (and issueUrl when known or local) for an issue/card entry."""
        n = item.get("issue") if num is None and isinstance(item, dict) else num
        if not isnum(n) or n <= 0:
            return {}
        meta = self.iss_meta.get(tostring(n), {})
        d = item if isinstance(item, dict) else {}
        key = next((v for v in (d.get("issueKey"), d.get("key"), meta.get("issueKey")) if isinstance(v, str) and v), None)
        out = {"issueKey": key or f"#{n}"}
        if "issueUrl" in d:
            out["issueUrl"] = d["issueUrl"] if isinstance(d["issueUrl"], str) and d["issueUrl"] else None
        elif "url" in d:
            out["issueUrl"] = d["url"] if isinstance(d["url"], str) and d["url"] else None
        elif "issueUrl" in meta:
            out["issueUrl"] = meta["issueUrl"]
        elif self.h.get("trackerType") == "local":
            out["issueUrl"] = None
        return out

    def landedrow(self, c):
        x = alt(c.get("x"), {})
        r = {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "step": c.get("step"), "time": x.get("endAt"), "usd": c.get("usd"),
             "tokens": donetokens(c), "reading": donereading(each(alt(c.get("runSteps"), c.get("steps")))),
             **gap(c), "reviews": c.get("runReviews"), "followups": x.get("followups"), "parent": self.parent(c), "rounds": reviews(c),
             "fixes": c.get("runFixes"), "track": self.track(c, self.perr), "sha": c.get("sha"),
             "pushed": None if c.get("step") == "closed" or c.get("sha") == "" else jkey(c.get("sha")) not in self.un, "metrics": c.get("metrics"),
             "doneWhen": x.get("doneWhen"), "split": x.get("split"), "seats": seatsof(c), "stalls": x.get("stalls"), "batch": x.get("batch"),
             "rollout": x.get("rollout"), "releaseNotes": x.get("releaseNotes"), **self.times(c), **self.issmeta(c)}
        # With auto-push off the Push step stays pending even in the failed batch.
        if c.get("card") in self.failed_push:
            r["inPush"] = True
        # What the owner's FILE answers filed (the row's asked: an issue number or a follow-up card's id), only when any.
        if x.get("asked"):
            r["asked"] = x["asked"]
        if c.get("issue") == 0:
            r.update(alt(self.tac.get(c.get("card")), {}))
        r.update(self.partof(c, c.get("name")))
        return r

    def forecast(self):
        """forecast: the queue's cards and dollars at the landed cards' median, and where the guard would pause it."""
        h, o = self.h, alt(g(self.i["q"], "order"), None)
        pu = med([c["usd"] for c in self.all0 if c.get("step") == "landed" and c.get("usd") is not None])
        seg = []
        for r in self.i["lim"]:
            rt = iso_epoch(r.get("time"))
            if rt is not None and rt >= fromdate(h.get("time")) - 7 * 86400:
                seg = [r] if seg and jcmp(r.get("pct"), seg[-1].get("pct")) < 0 else [*seg, r]
        per = None
        if len(seg) >= 2:
            a, b = iso_epoch(seg[0].get("time")), iso_epoch(seg[-1].get("time"))
            n = sum(1 for c in self.c if (et := iso_epoch(g(c, "x", "endAt"))) is not None and a <= et <= b)
            if n != 0 and jcmp(seg[-1].get("pct"), seg[0].get("pct")) > 0:
                per = (seg[-1]["pct"] - seg[0]["pct"]) / n
        gd, p = g(h, "guard", "at"), g(h, "guard", "reading")
        k = None
        if o is not None and gd is not None and p is not None:
            k = 0 if jcmp(p, gd) >= 0 else None if per is None else math.ceil((gd - p) / per)
        return {"cards": None if o is None else len(o), "usd": None if o is None or pu is None else jround(pu * len(o) * 100) / 100,
                "perCard": {"usd": pu, "pct": None if per is None else jround(per * 100) / 100}, "guard": gd, "reading": p,
                "pausesAt": None if k is None or k >= len(o) else o[k].get("issue")}


def pushoff(ctl):
    """$pushOff: the rule Push when a card lands is off."""
    r = g(alt(ctl, {}), "rules")
    return isinstance(r, dict) and r.get("push") is False
