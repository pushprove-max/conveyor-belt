# SPDX-License-Identifier: Apache-2.0
"""The pick order (upnext(), upread(), lib/pick.sh, jq/upnext.jq): the open issues with no card, each with why it
waits, in the order pick takes them; with all, every one of them. The dependency graph and its cycles (DEPS's graph,
reach and cyclesof, lib/prompts.sh) and who opened an issue (OPENEDBY, lib/paths.sh) are here too."""
import re
import time

from ..fences import Unparsed, unfenced
from .benefitwait import benefitwait
from .cards import (
    SLICE,
    badrule,
    carddeps,
    filingnow,
    landed,
    needs,
    readat,
    tadone,
    unrecorded,
    ups,
)
from .jqv import capture, isnum, jcmp, sort_by, unique


def waitsof(x, fc, opn, done, now):
    """waitsof($fc; $open; $done; $now) of the issue x."""
    here, far = needs(x.get("body"))
    return [n for n in ups(fc, here) if n in now or (n in opn and n not in done)] \
        + [r for r in far if (((x.get("far") or {}).get(r) or {}) if isinstance(x.get("far"), dict) else {}).get("open") is not False]


def graph(cards, issues):
    opn, done, now = [x.get("number") for x in issues], landed(cards), filingnow(cards, readat(issues))
    fc = [x for x in cards if x.get("followups")]
    return {str(x.get("number")): waitsof(x, fc, opn, done, now) for x in issues}


def reach(g, n):
    seen, todo = [], list(g.get(str(n)) or [])
    while todo:
        y, todo = todo[0], todo[1:]
        if y not in seen:
            seen.append(y)
            todo += g.get(y if isinstance(y, str) else str(y)) or []
    return seen


def cyclesof(g):
    r = {k: reach(g, int(k)) for k in sorted(g)}
    out = []
    for k, v in r.items():
        n = int(k)
        if n in v:
            out.append(sort_by([m for m in v if n in (r.get(m if isinstance(m, str) else str(m)) or [])], lambda m: m))
    return unique(out)


def openedby(x, owners):
    a, au = x.get("authorAssociation"), x.get("author")
    lg = au.get("login") if isinstance(au, dict) and isinstance(au.get("login"), str) else None
    if a == "OWNER" or (isinstance(a, str) and lg is not None and lg in owners):
        r = "you"
    elif a in ("COLLABORATOR", "MEMBER"):
        r = "collaborator"
    else:
        r = "outside"
    return {"login": lg, "role": r, "pastContributor": r == "outside" and a in ("CONTRIBUTOR", "FIRST_TIME_CONTRIBUTOR")}


def heldnew(x, owners, ctl):
    r = openedby(x, owners)["role"]
    return r == "outside" or (r == "collaborator" and ctl.get("startCollaborator") != "queue")


def filedheld(x, fu):
    """filedheld (OPENEDBY, lib/paths.sh): a follow-up filed held, its body ended by the line HELDLINE writes (white
    space after it allowed) in its text without code (ownbody(), as ownbodied() gives the pick), not that line quoted
    further up, nor in a code fence opened before it and never closed."""
    b = x.get("body")
    notice = r"(?:^|\n)Filed held: it names [^\n]*\s*\Z"
    return fu in [y.get("name") for y in x.get("labels") or []] and isinstance(b, str) and re.search(notice, b) is not None \
        and re.search(notice, ownbody(b)) is not None


def rank(ls, prio):
    return next((i for i, p in enumerate(prio) if p in ls), len(prio))


def level(ls, prio):
    r = rank(ls, prio)
    return "P3" if r == len(prio) else f"P{min(r, 3)}"


def ownbody(body):
    """ownbody (ownbodied(), lib/grow.sh) of a body: its text without its fenced code blocks and indented code, as the
    one fence reader (pylib/fences.py) keeps it, by its loose read when it refuses the body."""
    t = body.replace("\r\n", "\n").removesuffix("\r")
    try:
        return unfenced(t + "\n", code=True)
    except Unparsed:
        return unfenced(t + "\n", code=True, loose=True)


def ownlines(body):
    """bodylines (BODYLINES, lib/grow.sh) of an issue as ownbodied() reads it, which upnext.jq reads: a body with a
    slice note has its fenced code blocks and its indented code taken out by the one fence reader (pylib/fences.py, which
    knows list items and headings; its loose read when it refuses the body), and its quoted lines; a
    body with none has no lines read. Bug: a reader of its own took a fence it did not know (a ~~~ line in a ``` block, a
    fence after a list marker) as text, and a slice note in it as the issue's; another dropped a note indented in a list
    item and kept one pasted as code right after a heading."""
    if not isinstance(body, str) or "Follow-up of #" not in body:
        return []
    t = ownbody(body).rstrip("\n")
    ys = (re.sub(r"\s+$", "", y.removesuffix("\r")) for y in t.split("\n")) if t else ()
    return [y for y in ys if not re.match(r"^\s*>", y)]


def resumedsplits(rows):
    resumed = {}
    for x in rows:
        if x.get("step") != "split" or not isinstance(x.get("split"), dict):
            continue
        s = x["split"]
        fl = s.get("filed")
        if not isinstance(s.get("resumed"), str) or not isinstance(fl, list) or not isinstance(s.get("slices"), list):
            continue
        for i, sl in enumerate(s["slices"]):
            n = fl[i] if i < len(fl) else None
            if not isnum(n):
                continue
            dep = (sl or {}).get("dependsOn") if isinstance(sl, dict) else None
            d = [fl[k - 1] for k in (dep if isinstance(dep, list) else []) if isnum(k) and k >= 1 and k - 1 < len(fl) and isnum(fl[k - 1])]
            resumed[str(n)] = {"d": d, "t": x.get("time")}
    return resumed


def pending(resumed, x):
    r = resumed.get(str(x.get("number")))
    if r is None or (isinstance(r["t"], str) and isinstance(x.get("readAt"), str) and x["readAt"] > r["t"]):
        return None
    return r


class Ctx:
    """What upnext.jq works out once of the card lines."""

    def __init__(self, cards, retried, issues, shuts, off=None):
        both = cards + retried
        self.takenk = {str(x.get("issue")) for x in cards}
        self.open = [x.get("number") for x in issues]
        self.g = graph(cards, issues)
        self.done, self.now = landed(cards), filingnow(cards, readat(issues))
        # $splitc, $entryof, $issueof, $carddone and $issuedone: the cards split, the entry each picked card was picked
        # with, the issue (over 0) of each card, the cards done (TADONE, not split) with their entries, and the newest
        # done card's time of each issue.
        splitc = {x["card"] for x in both if x.get("step") == "split" and x.get("result") == "split" and isinstance(x.get("card"), str)}
        self.entryof = {x["card"]: x["entry"] for x in both
                        if x.get("step") == "picked" and isinstance(x.get("card"), str) and isinstance(x.get("entry"), str)}
        self.issueof = {x["card"]: x["issue"] for x in both if isinstance(x.get("card"), str) and isnum(x.get("issue")) and x["issue"] > 0}
        # A landed line whose commit main does not hold (off: offlanded(), parts.py, as upread()'s off) is not done.
        off = set(off or [])
        donec = [x["card"] for x in cards if tadone(x, shuts) and not (x.get("step") == "landed" and x.get("sha") in off)
                 and isinstance(x.get("card"), str) and x["card"] not in splitc]
        self.carddone = {y for c in donec for y in (c, self.entryof.get(c)) if y is not None}
        self.issuedone = {}
        for c in donec:
            if c in self.issueof:
                k = str(self.issueof[c])
                self.issuedone[k] = max(self.issuedone.get(k, ""), c[1:16])
        self.fc = [x for x in cards if x.get("followups")] + [
            {"issue": r.get("n"), "followups": [x.get("issue")]} for x in both if x.get("replaces") for r in x["replaces"]]
        self.ready = Ctx.landedfollowups(cards)
        self.filing = {}
        for x in cards:
            if isnum(x.get("issue")):
                self.filing[str(x["issue"])] = x.get("step") == "start" and x.get("of") == "file"
        sp = [x for x in both if x.get("step") == "split"]
        self.unrec = unrecorded(both)
        self.kept, self.resumed = {}, resumedsplits(sp)
        for x in sp:
            s = x.get("split") if isinstance(x.get("split"), dict) else {}
            if not s.get("cards"):
                fd = s.get("filed")
                fl = [n for n in (fd if isinstance(fd, list) else []) if isnum(n)]
                for c in (x.get("card"), s.get("resumed")):
                    if isinstance(c, str):
                        self.kept[c] = self.kept.get(c, []) + fl

    @staticmethod
    def landedfollowups(cards):
        """The follow-ups of the cards that landed: on the filed line of a card that has a landed line (cardland(),
        lib/cardland.sh, files them after the landing) after that line, or on the landed line itself (records written
        before that order). A filed line before the landing (an older engine's, withdrawn when that landing was
        refused) makes none ready. So are those of a parent's whole-feature review, on its whole line (wrrec(),
        lib/whole.sh): its parts landed first."""
        landat: dict[str, int] = {}
        for i, x in enumerate(cards):
            if x.get("step") == "landed" and isinstance(x.get("card"), str):
                landat.setdefault(x["card"], i)
        return [y for i, x in enumerate(cards) if x.get("step") in ("landed", "whole") or (
                    x.get("step") == "filed" and isinstance(x.get("card"), str) and landat.get(x["card"], i) < i)
                for y in (x.get("followups") or [])]

    def depdone(self, d):
        """depdone (upnext.jq): card id d is done, as the card or a later card of the same entry or issue, or its issue closed."""
        n = self.issueof.get(d)
        return d in self.carddone or self.entryof.get(d) in self.carddone \
            or (n is not None and (n not in self.open or self.issuedone.get(str(n), "") > d[1:16]))

    def splitwait(self, x):
        no = x.get("number")
        s = [c for c in (capture(y, SLICE) for y in ownlines(x.get("body"))) if c is not None]
        for c in s:
            if self.filing.get(c["p"]) is True:
                return f"the split of #{c['p']}, whose slices are being filed now"
        for c in s:
            if (c["c"] or "") in self.unrec:
                return f"the split of #{c['p']} that card {c['c']} stopped filing, until a card of #{c['p']} records it or withdraws this slice"
        for c in s:
            if c["c"] is not None and not (isinstance(self.kept.get(c["c"]), list) and no in self.kept[c["c"]]):
                return f"the split of #{c['p']} by card {c['c']}, whose records do not keep this slice"
        r = pending(self.resumed, x)
        if r is None:
            return None
        h = needs(x.get("body"))[0]
        d = [y for y in r["d"] if y not in h]
        return None if not d else "the split that a later card finished, until this issue's Depends on: lines name " + ", ".join(f"#{y}" for y in d)


def entry(x, k, o):
    """An open issue with later, p, rank, again, waits, before and stuck."""
    from .healthrun import before
    ls = [y.get("name") for y in x.get("labels") or []]
    ctl = o["ctl"]
    rules = ctl.get("rules") if isinstance(ctl.get("rules"), dict) else {}
    cover = o.get("cover", {}).get(f"#{x['number']}")
    waits = waitsof(x, k.fc, k.open, k.done, k.now) + [d for d in carddeps(x.get("body")) if not k.depdone(d)]
    if isinstance(cover, str) and x["number"] not in (ctl.get("now") or []):
        waits.append(cover)
    return {**x, "later": o["fu"] not in ls, "p": level(ls, o["prio"]), "rank": rank(ls, o["prio"]), "again": x.get("number") in o["again"],
            "waits": waits,
            "before": rules.get("visible") is not False and before(x, o["area"], o["np"]),
            "stuck": o["all"] != "" and any(y in o["cyc"] for y in reach(k.g, x.get("number")))}


def rule(x, k, o):
    ctl = o["ctl"]
    rules = ctl.get("rules") if isinstance(ctl.get("rules"), dict) else {}
    nv = sorted(n for n in (y.get("name") for y in x.get("labels") or []) if n in (rules.get("never") or []))
    if nv:
        return nv[0]
    v = (None if rules.get("followups") else "follow-ups") if not x["later"] else x["p"] if rules.get(x["p"]) is False else None
    if v:
        return v
    if o["loud"] and (x.get("title") or "").startswith("Test-speed survey, "):
        return "the survey hour"
    if x.get("number") in o["guarded"]:
        return "the usage guard" if ctl.get("guard5h") else "the weekly limit guard"
    return k.splitwait(x) or badrule(x.get("body")) or (o["nobenefit"] if benefitwait(x) else None)


def upnext(issues, cards, retried, o):
    """The pick list of the open issues. cards: the card lines (landed list, ended list and records, as health reads
    them), retried the retried ones; o: {mode, all, ctl, sh, ow, fu, prio, area, np, guarded, nobenefit, built, now,
    shuts, off (optional: the landed commits main does not hold)}."""
    k = Ctx(cards, retried, issues, o["shuts"], o.get("off"))
    ctl = o["ctl"] if isinstance(o["ctl"], dict) else {}
    o = {**o, "ctl": ctl, "again": unique([x.get("issue") for x in retried]),
         "cyc": [y for c in cyclesof(k.g) for y in c] if o["all"] != "" else [],
         "loud": time.localtime(o["now"]).tm_hour != o["sh"]}
    out = []
    for x in issues:
        ls = [y.get("name") for y in x.get("labels") or []]
        if o["built"] in ls or str(x.get("number")) in k.takenk or (x.get("parts") or []) != [] \
                or (o["mode"] == "retried" and x.get("number") not in o["again"]):
            continue
        if o["fu"] in ls and x.get("number") not in k.ready and re.search(r"^Follow-up to #[0-9]+ \(Conveyor card ", x.get("body") or ""):
            continue
        out.append(entry(x, k, o))
    for x in out:
        x["forced"] = x["waits"] != [] and ctl.get("depGuard") is False and x.get("number") in (ctl.get("forced") or [])
        x["hold"] = x.get("number") in (ctl.get("held") or []) or ((heldnew(x, o["ow"], ctl) or filedheld(x, o["fu"])) and x.get("number") not in (ctl.get("startSeen") or []))
        x["rule"] = rule(x, k, o)
    nm = {str(d) for x in out for d in x["waits"] if isnum(d) and d != x.get("number")}
    if o["all"] == "":
        out = [x for x in out if not x["hold"] and x["rule"] is None and (x["waits"] == [] or x["forced"]) and not x["before"]]
    order = ctl.get("order") if isinstance(ctl.get("order"), list) else None

    def key(x):
        i = next((j for j, y in enumerate(order) if jcmp(y, x.get("number")) == 0), None) if order is not None else None
        return [i if i is not None else len(order or []), x["later"], x["rank"], str(x.get("number")) not in nm, x.get("createdAt")]
    return sort_by(out, key)
