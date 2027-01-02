# SPDX-License-Identifier: Apache-2.0
"""The shared pick order. upnext gives the open issues with no card, each with why it
waits, in the order pick takes them; with all, every one of them. The dependency graph and its cycles (DEPS's graph,
reach and cyclesof, lib/prompts.sh) and who opened an issue (OPENEDBY, lib/paths.sh) are here too."""
import re
import time

from ... import progress
from ...fences import Unparsed, unfenced
from .. import cards as queue
from ..areas import filingareas
from ..benefitwait import benefitwait
from ..cards import (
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
from ..jqv import capture, isnum, jcmp, sort_by, unique

END = {"landed", "closed", "blocked"}


def urgent(cards, live, only):
    picked = {c for c, rows in cards.items() if any(r.get("step") == "picked" for r in rows)}
    issues = set()
    for c in picked.intersection(live):
        dep = (live[c].get("waits") or {}).get("on")
        if not dep or dep in picked or any(r.get("step") in END for r in cards[c]):
            continue
        match = re.search(r"-([0-9]+)$", dep)
        if match and (only is None or int(match[1]) in only):
            issues.add(int(match[1]))
    return sorted(issues)


def redfix(cards, ended, reds, live, own):
    mine = set(own).intersection(r.get("card") for r in reds)
    waits = [live.get(c, {}).get("mainWait") for c in mine]
    if None in waits:
        return
    cases = {case for w in waits for case in w.get("cases") or []}
    for red in reds:
        c = red.get("card")
        if c not in cards and c not in ended and (not mine or any(x["case"] in cases for x in red.get("cases") or [])):
            return red["sha"]


def taken(cards, own):
    return {r["lane"] for c in own for r in cards.get(c, ()) if r.get("step") == "picked" and r.get("lane") is not None}


def priorities(cards, ended, history, old, issues, only, live, own, reds, queued, entries, maximum, offcap, others):
    numbers = urgent(cards, live, only)
    if numbers:
        numbers = expanded(numbers, issues, history, old, landed(history))
    repair = redfix(cards, ended, [r for r in reds if r.get("card") in cards] + queued, live, own)
    return {"held": taken(cards, own), "urgent": numbers, "repair": repair, "only": only,
            "building": len(set(own).union(others).difference(offcap)),
            "redcards": redtests(entries, reds, own, live) if only is None and not repair else [],
            "nowroom": now_room(cards, own, maximum)}


def waitsof(x, fc, opn, done, now):
    """waitsof($fc; $open; $done; $now) of the issue x."""
    here, far = needs(x.get("body"))
    progress()
    return [n for n in ups(fc, here) if n in now or (n in opn and n not in done)] \
        + [r for r in far if (((x.get("far") or {}).get(r) or {}) if isinstance(x.get("far"), dict) else {}).get("open") is not False]


def graph(cards, issues):
    return _dependencies(cards, issues)[0]


def _dependencies(cards, issues):
    opn = [x.get("number") for x in issues]
    done, filing = queue.landed_filing(cards, readat(issues))
    now = list(filing)
    fc = [x for x in cards if x.get("followups")]
    return {str(x.get("number")): waitsof(x, fc, opn, done, now) for x in issues}, done, now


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


def ownbody(body, html=True):
    """ownbody (ownbodied(), lib/splithelpers.sh) of a body: its text without its fenced code blocks and indented code, as the
    one fence reader (pylib/fences.py) keeps it, by its loose read when it refuses the body. With html False, HTML blocks are
    left out too, as GitHub shows no Markdown heading in them."""
    t = body.replace("\r\n", "\n").removesuffix("\r")
    try:
        return unfenced(t + "\n", code=True, html=html)
    except Unparsed:
        return unfenced(t + "\n", code=True, loose=True, html=html)


def ownbody_lines(body, html=True):
    """Lines of ownbody(body, html=html), split on LF with trailing whitespace trimmed."""
    t = ownbody(body, html=html).rstrip("\n")
    return [re.sub(r"\s+$", "", y.removesuffix("\r")) for y in t.split("\n")] if t else []


def ownlines(body):
    """bodylines (BODYLINES, lib/splithelpers.sh) of an issue as ownbodied() reads it: a body with a
    slice note has its fenced code blocks and its indented code taken out by the one fence reader (pylib/fences.py, which
    knows list items and headings; its loose read when it refuses the body), and its quoted lines; a
    body with none has no lines read. Bug: a reader of its own took a fence it did not know (a ~~~ line in a ``` block, a
    fence after a list marker) as text, and a slice note in it as the issue's; another dropped a note indented in a list
    item and kept one pasted as code right after a heading."""
    if not isinstance(body, str) or "Follow-up of #" not in body:
        return []
    return [y for y in ownbody_lines(body) if not re.match(r"^\s*>", y)]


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
    """Facts shared by all candidates in one question."""

    def __init__(self, cards, retried, issues, shuts, off=None):
        both = cards + retried
        self.takenk = {str(x.get("issue")) for x in cards}
        self.open = [x.get("number") for x in issues]
        self.g, self.done, self.now = _dependencies(cards, issues)
        # $splitc, $entryof, $issueof, $carddone and $issuedone: the cards split, the entry each picked card was picked
        # with, the issue (over 0) of each card, the cards done (TADONE, not split) with their entries, and the newest
        # done card's time of each issue.
        splitc = {x["card"] for x in both if x.get("step") == "split" and x.get("result") == "split" and isinstance(x.get("card"), str)}
        self.entryof = {x["card"]: x["entry"] for x in both
                        if x.get("step") == "picked" and isinstance(x.get("card"), str) and isinstance(x.get("entry"), str)}
        self.issueof = {x["card"]: x["issue"] for x in both if isinstance(x.get("card"), str) and isnum(x.get("issue")) and x["issue"] > 0}
        # A landed line whose commit main does not hold (off: offlanded(), parts.py) is not done.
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
        """depdone: card id d is done, as the card or a later card of the same entry or issue, or its issue closed."""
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
    from ..healthrun import before
    ls = [y.get("name") for y in x.get("labels") or []]
    ctl = o["ctl"]
    rules = ctl.get("rules") if isinstance(ctl.get("rules"), dict) else {}
    waits = waitsof(x, k.fc, k.open, k.done, k.now) + [d for d in carddeps(x.get("body")) if not k.depdone(d)]
    cover = o.get("cover", {}).get(f"#{x['number']}")
    if isinstance(cover, str) and x["number"] not in (ctl.get("now") or []):
        waits.append(cover)
    return {**x, "later": o["fu"] not in ls, "p": level(ls, o["prio"]), "rank": rank(ls, o["prio"]), "again": x.get("number") in o["again"],
            "waits": waits,
            "before": rules.get("visible") is not False and before(x, o["area"], o["np"]),
            "stuck": o["all"] != "" and any(y in o["cyc"] for y in reach(k.g, x.get("number")))}


def _never_areas(out, o, binpath=None):
    ctl = o["ctl"]
    rules = ctl.get("rules") if isinstance(ctl.get("rules"), dict) else {}
    never = rules.get("never") or []
    area_prefix = o.get("area") or ""
    area_paths = o.get("areaPaths")
    if not (never and area_prefix and isinstance(area_paths, dict)
            and any(isinstance(n, str) and n.startswith(area_prefix) for n in never)):
        return {}
    bodies = {}
    for i, x in enumerate(out):
        ls = [y.get("name") for y in x.get("labels") or []]
        if any(n in never for n in ls) or any(isinstance(n, str) and n.startswith(area_prefix) for n in ls):
            continue
        bodies[str(i)] = x.get("body") or ""
    return filingareas(bodies, area_paths, o.get("cards") or "", binpath=binpath)


def rule(x, k, o, mapped=None):
    ctl = o["ctl"]
    rules = ctl.get("rules") if isinstance(ctl.get("rules"), dict) else {}
    never = rules.get("never") or []
    ls = [y.get("name") for y in x.get("labels") or []]
    nv = sorted(n for n in ls if n in never)
    if nv:
        return nv[0]
    if isinstance(mapped, str) and mapped in never:
        return mapped
    v = (None if rules.get("followups") else "follow-ups") if not x["later"] else x["p"] if rules.get(x["p"]) is False else None
    if v:
        return v
    if o["loud"] and (x.get("title") or "").startswith("Test-speed survey, "):
        return "the survey hour"
    if x.get("number") in o["guarded"]:
        return "the usage guard" if (ctl.get("guard5h") or ctl.get("codexGuard") or ctl.get("codexGuard5h")) else "the weekly limit guard"
    rel = ctl.get("released") if isinstance(ctl.get("released"), dict) else {}
    return k.splitwait(x) or badrule(x.get("body")) or (o["nobenefit"] if not rel.get(str(x.get("number"))) and benefitwait(x) else None)


def upnext(issues, cards, retried, o, binpath=None):
    """The pick list of the open issues. cards: the landed list, ended list and full records,
    retried the retried ones; o: {mode, all, ctl, sh, ow, fu, prio, area, np, guarded, nobenefit, built, now,
    shuts, off (optional: the landed commits main does not hold)}."""
    k = Ctx(cards, retried, issues, o["shuts"], o.get("off"))
    ctl = o["ctl"] if isinstance(o["ctl"], dict) else {}
    o = {**o, "ctl": ctl, "again": unique([x.get("issue") for x in retried]),
         "cyc": [y for c in cyclesof(k.g) for y in c] if o["all"] != "" else [],
         "loud": time.localtime(o["now"]).tm_hour != o["sh"]}
    out = []
    for x in issues:
        progress()
        ls = [y.get("name") for y in x.get("labels") or []]
        if o["built"] in ls or str(x.get("number")) in k.takenk or (x.get("parts") or []) != [] \
                or (o["mode"] == "retried" and x.get("number") not in o["again"]):
            continue
        if o["fu"] in ls and x.get("number") not in k.ready and re.search(r"^Follow-up to #[0-9]+ \(Conveyor card ", x.get("body") or ""):
            continue
        out.append(entry(x, k, o))
    never_areas = _never_areas(out, o, binpath=binpath)
    for i, x in enumerate(out):
        x["forced"] = x["waits"] != [] and ctl.get("depGuard") is False and x.get("number") in (ctl.get("forced") or [])
        x["hold"] = x.get("number") in (ctl.get("held") or []) or ((heldnew(x, o["ow"], ctl) or filedheld(x, o["fu"])) and x.get("number") not in (ctl.get("startSeen") or []))
        x["rule"] = rule(x, k, o, mapped=never_areas.get(str(i)))
        progress()
    only = o.get("only")
    if only is not None:
        allowed = expanded(only, issues, cards, retried, k.done)
        for x in out:
            if x["number"] not in allowed:
                x["rule"] = "--only"
    nm = {str(d) for x in out if x["rule"] != "--only" and (not o.get("retryRank") or x["again"])
          for d in x["waits"] if isnum(d) and d != x.get("number")}
    if o["all"] == "":
        out = [x for x in out if not x["hold"] and x["rule"] is None and (x["waits"] == [] or x["forced"]) and not x["before"]]
    order = ctl.get("order") if isinstance(ctl.get("order"), list) else None

    def key(x):
        i = next((j for j, y in enumerate(order) if jcmp(y, x.get("number")) == 0), None) if order is not None else None
        return [i if i is not None else len(order or []), x["later"], x["rank"], str(x.get("number")) not in nm, x.get("createdAt")]
    return sort_by(out, key)


def expanded(numbers, issues, lines, retried=(), done=()):
    """Follow filed chains and umbrellas. A grown slice joins an issue pick only after its parent lands."""
    from ..rellimit import grow
    grown = [{"issue": x["issue"], "followups": x["grown"]["filed"]} for rows in (lines, retried) for x in rows
             if x.get("issue") in done and (x.get("grown") or {}).get("filed")]
    return grow({"issues": numbers, "cards": []}, lines + grown, issues, [], None)["issues"]


def lanes(ctl, cap0, maximum):
    cap = int(cap0 if ctl.get("cap") is None else ctl["cap"])
    ls = ctl.get("lanes") or []
    return [ls[i] or [] if cap >= 2 and i < min(maximum, len(ls)) else [] for i in range(cap)]


def assignments(ctl, slots, held, kinds):
    """A dedicated lane wins over an open one, then a loan. Ties go to the lowest lane number."""
    choices = {}
    for n, names in enumerate(slots, 1):
        if n in held:
            continue
        top = next((k for k in names if k in kinds), None)
        if names and not top and not ctl.get("laneLend"):
            continue
        for kind in [top] if top else kinds:
            rank = (0 if top else 2 if names else 1, n)
            if kind not in choices or rank < choices[kind]:
                choices[kind] = rank
    return {k: v[1] for k, v in choices.items()}


REPAIR, URGENT, RED, NOW, NORMAL, LAST = range(6)


def issue_reason(x, waits, release, retried):
    if x["hold"]:
        return "held"
    if x["rule"]:
        return x["rule"]
    if waits:
        return "dependencies"
    if x["before"]:
        return "visible change approval"
    if release is not None and x["number"] not in release["issues"]:
        return "release limit"
    return "retried only" if retried and not x["again"] else None


def card_reason(x, ids, release, retried):
    if x["held"]:
        return "held"
    if x["rule"]:
        return x["rule"]
    if x["waitsFor"]:
        return "dependencies"
    if release is not None and not any(p in release["cards"] for p in ids):
        return "release limit"
    return "retried only" if retried else None


def red_reason(only, retried, paused, full, repairing):
    if only is not None:
        return "--only"
    if retried:
        return "retried only"
    if paused:
        return "paused"
    return "no free slot" if full and not repairing else None


def pickpause(ctl, release, run, clock):
    from ..healthin import quietend
    from ..rellimit import pauselift
    if ctl.get("mode") == "stop":
        return "stopped"
    if ctl.get("mode") == "pause" and (not release or not pauselift(ctl, run)):
        return "paused"
    end = quietend(ctl, clock)
    return f"paused by quiet hours (until {end} UTC)" if end else None


def pickorder(issues, entries, reds, ctl, fu, release, cap0, maximum, held, urgent, repair, *,
              only=None, retried=False, pause=None, redcards=(), nowroom=True, building, nobenefit, preview=None):
    """Answer one question. Lanes describe alternatives for this pick, never reservations for the next one."""
    pins = ctl.get("order") or []
    slots = lanes(ctl, cap0, maximum)
    full = building >= len(slots)
    # A lifted pause admits only ordinary picks from the release's fix list.
    paused = ctl.get("mode") == "pause"
    now = (ctl.get("now") or []) if not paused and slots and (not full or nowroom) else []
    rows = []

    def add(key, kind, place, first, reason, waits=(), on_now=False):
        row = {"id": key, "kind": kind}
        if on_now:
            row["now"] = True
        if reason or pause:
            row["reason"] = reason or pause
        if waits:
            row["waitsFor"] = waits
        rows.append((first, place, row))

    for red in reds:
        sha = red["sha"]
        repairing = sha == repair
        reason = red_reason(only, retried, paused, full, repairing)
        add(sha, "red", -1, REPAIR if repairing else RED, reason)
    for x in issues:
        n = x["number"]
        waits = [] if x["forced"] else x["waits"]
        reason = issue_reason(x, waits, release, retried)
        first = NOW if n in now else URGENT if not paused and x["again"] and n in urgent else NORMAL
        place = now.index(n) if n in now else pins.index(n) if n in pins else len(pins) + 1
        add(n, queue.cardkind(x, fu), place, first, reason, waits, n in now)
    for x in entries:
        ids = [p for p in x["pins"] if isinstance(p, str)]
        beyond = full and not paused and x["card"] in redcards
        reason = card_reason(x, ids, None if beyond else release, retried)
        place = min((pins.index(p) for p in x["pins"] if p in pins), default=len(pins))
        on_now = any(p in now for p in ids)
        if on_now:
            place = min(now.index(p) for p in ids if p in now)
        first = NOW if on_now else REPAIR if beyond else NORMAL
        add(x["card"], x["cardKind"], place, first, reason, x["waitsFor"], on_now)
    answer = pick_answer(rows, ctl, slots, held, full, preview)
    retries = {x["number"] for x in issues if x["again"]}
    for row in answer["ready"]:
        row["again"] = row["id"] in retries
    answer["onlyWait"] = only is not None and any(
        (not retried or x["again"]) and not x["stuck"] and
        (x["rule"] == nobenefit or (not x["rule"] and (x["hold"] or x["waits"] or x["before"])))
        for x in issues)
    return answer


def pick_answer(rows, ctl, slots, held, full, preview):
    rows.sort(key=lambda t: t[:2])
    if preview is not None:
        preview.update((row["id"], n) for n, (_, _, row) in enumerate(rows))
    return place_rows(rows, ctl, slots, held, full)


def place_rows(rows, ctl, slots, held, full):
    kinds = {r["kind"] for _, _, r in rows if "reason" not in r}
    take = {} if full else assignments(ctl, slots, held, kinds)
    ready, waiting = [], []
    for first, _, row in rows:
        row = row.copy()
        kind = row["kind"]
        if "reason" not in row and first != NOW and not (full and slots and first in (REPAIR, URGENT)):
            if kind in take:
                row["lane"] = take[kind]
            elif not full and not any(slots):
                pass  # A landing card can hold the last open lane without using a slot.
            elif first == URGENT and slots:
                first = LAST
            else:
                row["reason"] = "no free slot" if full else "no free lane"
        if "reason" in row:
            waiting.append(row)
        else:
            ready.append((first, row))
    return {"ready": [r for _, r in sorted(ready, key=lambda t: t[0])], "waiting": waiting}


def now_room(records, own, maximum):
    """At the cap only earlier starts beyond it for control now count against NOWMAX."""
    return sum(any(x.get("step") == "picked" and x.get("beyond") == "control now" for x in records.get(c, ()))
               for c in own) < maximum


def repair_title(title):
    return re.match(r"^Fix .+ on main\b", title)


def redtests(entries, reds, own, live):
    """Only a Foreman repair for a failing file that a running card waits on can go past the cap."""
    waits = {c: live.get(c, {}).get("mainWait") for c in own}
    files = {name.partition(": ")[0] for w in waits.values() if w for name in w.get("cases") or []}
    matches = []
    for x in entries:
        file, title = x.get("file"), x.get("title")
        if file and file in files and x.get("foreman") is True and isinstance(title, str) and (
                title == f"Tests page: {file}" or repair_title(title)):
            matches.append(x)
    if any(x.get("card") in waits and waits[x["card"]] is None for x in reds + matches):
        return []
    return [x["id"] for x in matches]


def check_turn(o, ctl):
    if not isinstance(o["live"], dict) or not all(isinstance(o[k], list) for k in ("reds", "own", "prio", "off", "guarded")):
        raise TypeError("expected live records and lists of repairs, active cards, priorities, missing commits and guarded issues")
    for key in ("own", "offCap", "others", "pushed"):
        if key in o and (not isinstance(o[key], list) or not all(isinstance(c, str) and c for c in o[key])):
            raise ValueError(f"{key} needs a list of ids")
    for key in ("cap0", "lmax", "nowMax"):
        if type(o[key]) is not int or o[key] < 1:
            raise ValueError(f"{key} needs a positive integer")
    if ctl.get("cap") is not None and (type(ctl["cap"]) is not int or ctl["cap"] < 0):
        raise ValueError("cap needs a nonnegative integer")


def check_inputs(o):
    iss, ctl, entries, only = o["issues"], o["ctl"], o["entries"], o.get("only")
    if not isinstance(ctl, dict) or not isinstance(iss, list) or not isinstance(entries, list):
        raise TypeError("expected a control object and lists of issues and entries")
    check_turn(o, ctl)
    if only is not None and (not isinstance(only, list) or not all(type(n) is int and n > 0 for n in only)):
        raise ValueError("--only needs issue numbers")
    if o["mode"] not in ("", "retried") or not o["prio"]:
        raise ValueError("invalid pick mode or priority list")
    if any(type(x["number"]) is not int or x["number"] <= 0 for x in iss):
        raise ValueError("expected positive issue numbers")
    if any(not isinstance(x["id"], str) or not x["id"] or type(x.get("held", False)) is not bool for x in entries):
        raise ValueError("expected card ids and boolean holds")
    release = o["release"]
    if release is not None and not all(isinstance(release[k], list) for k in ("issues", "cards")):
        raise ValueError("release needs issue and card lists")


def card_rows(lines):
    # tcqueue reads one row per card. Keep the picked entry and the filed chain across subsequent steps.
    rows = {}
    for r in lines:
        if r.get("step") in ("push", "relnotes", "pushed", "issue"):
            continue
        row = rows.setdefault(r["card"], {"x": {}})
        if r.get("step") == "picked":
            row["name"] = r.get("noIssue")
            row["x"]["entry"] = r.get("entry")
        if r.get("followups"):
            row["x"]["followups"] = r["followups"]
        if r.get("step") == "filed":
            row.pop("filing", None)
        elif row.get("step") != "landed" or r.get("step") in ("picked", "closed"):
            row.update(r)
    return list(rows.values())


def pickanswer(lines, old, o, reds, priority):
    """Record question. The caller supplies the issue read, pack, control and live inputs from this turn."""
    from ..growwaits import replaced
    iss, ctl, entries, only = o["issues"], o["ctl"], o["entries"], o.get("only")
    issues = upnext(iss, lines, old, {**o, "retryRank": o["mode"], "mode": "", "all": "all"})
    if "eligible" in o:
        eligible = set(o["eligible"])
        issues = [x for x in issues if x["number"] in eligible]
    tc = []
    if entries:
        allowed = expanded(only, iss, lines) if only is not None else None
        back = set(o.get("back", ()))
        rows = [r for r in card_rows(lines) if r["card"] not in back]
        progress()
        tc = queue.tcqueue(entries, rows, iss, o["far"], o["parents"], o["shuts"], o["fu"],
                           ctl.get("rules"), o["prio"], filingnow(lines, readat(iss) if iss else o.get("readAt")), o["off"],
                           replaced(lines + old, iss, o["ow"]), unrecorded(lines + old), allowed)
    pause = pickpause(ctl, o["release"], o.get("releaseRun"), lambda: time.strftime("%H:%M", time.gmtime(o["now"])))
    answer = pickorder(issues, tc, reds, ctl, o["fu"], o["release"], o["cap0"], o["lmax"],
                       nobenefit=o["nobenefit"], retried=o["mode"] == "retried", pause=pause, **priority)
    if any(row.get("now") for row in answer["ready"]):
        from ...releaseoverlap import now_waits
        now_waits(answer, iss, o.get("overlapEntries", entries), lines, set(o["own"]).union(o.get("others", ())))
    if o.get("queueChanged"):
        answer["onlyWait"] = True
    return answer
