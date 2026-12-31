# SPDX-License-Identifier: Apache-2.0
"""health's parts of the open cards (health(), lib/views.sh): stuck (each card late, stopped, ended and retried,
waiting on a card that is gone, or with a test case running too long), longWait (each card not stuck that has waited
on other cards too long), waitingOnCard, asks and pushWaits. cs is health's $c: each card {card, issue, last, stage,
end, out}; t the tunables {stuck, sstuck, casestuck, waitlimit} in seconds (waitlimit in minutes) and now epoch seconds."""
from ..rowsview import fromdate
from .health import bycard, ending, holder, jqmax, stage
from .jqv import isnum, jmin

SESSIONS = ("build", "fix", "rebase")


def _strs(*xs):
    s = [x for x in xs if isinstance(x, str)]
    return max(s) if s else None


def outof(c, ls, live, proof, testout):
    """A card's output: the newest of its live record's, its proof run's and its test run's last and progress."""
    last, out = ls[-1], []
    v, p, t = live.get(c), proof.get(c), testout.get(c)
    if v is not None and last.get("step") == "start" and last.get("of") == _g(v, "step"):
        out.append(_strs(_g(v, "last"), _g(v, "progress")))
    if p is not None and last.get("step") != "start":
        out.append(_strs(_g(p, "last"), _g(p, "progress")))
    if t is not None and last.get("step") == "start":
        out.append(_strs(t))
    return _strs(*out)


def _g(v, *ks):
    for k in ks:
        if not isinstance(v, dict):
            return None
        v = v.get(k)
    return v


def opencards(rec, live, proof, testout):
    """$c with out."""
    out = []
    for ls in bycard(rec):
        ls = [x for x in ls if x.get("step") != "push"]
        if ls:
            c = ls[0].get("card")
            out.append({"card": c, "issue": ls[0].get("issue"), "last": ls[-1], "stage": stage(ls), "end": ending(ls),
                        "out": outof(c, ls, live, proof, testout)})
    return out


class Ctx:
    """What the stuck parts read: the cards, the retried lines, the live records, the cards gone, the stopped ones,
    and starts, the reasons of a card about to be closed as shut (tobeshut(), health.py)."""

    def __init__(self, cs, old, live, gone, loop, stopped, t, now, starts):
        self.cs, self.old, self.live, self.stopped, self.t, self.now, self.starts = cs, old, live, stopped, t, now, starts
        self.open = [c["card"] for c in cs if c["end"] is None]
        self.gone = [c["card"] for c in cs if c["card"] in gone
                     and not (loop and c["last"].get("step") == "start" and c["last"].get("of") == "land")]

    def holder(self, h):
        return holder(h, self.cs, self.old, self.starts)

    def alive(self, h):
        return h in self.open and h not in self.gone

    def v(self, c):
        return self.live.get(c["card"])

    def waitson(self, c):
        return _g(self.v(c), "waits", "on")

    def onstep(self, c):
        """Its last line starts the step its live record is of."""
        return c["last"].get("step") == "start" and c["last"].get("of") == _g(self.v(c), "step")

    def mainwaits(self, c):
        v = self.v(c)
        return c["last"].get("step") == "start" and c["last"].get("of") == "test" and isinstance(v, dict) \
            and v.get("step") == "test" and isinstance(v.get("action"), str) and v["action"].startswith("waiting for main to change: ")

    def atclaim(self, c):
        v = self.v(c)
        return self.onstep(c) and isinstance(_g(v, "waits", "on"), str) and isinstance(_g(v, "last"), str) \
            and self.now - fromdate(v["last"]) < self.t["stuck"]


def stepof(last):
    return last.get("of") if last.get("step") == "start" else last.get("step")


def late(x, c, since):
    """(late, the session's live record or {}, whether it is a session)."""
    last = c["last"]
    ses = last.get("step") == "start" and last.get("of") in SESSIONS
    v = x.v(c)
    sl = v if ses and v is not None and _g(v, "step") == last.get("of") else {}
    g = c["card"] in x.gone
    if g:
        return True, sl, ses
    if x.mainwaits(c) or last.get("step") == "decision":
        return False, sl, ses
    cpu = sl.get("cpuAt") if isinstance(sl, dict) and isinstance(sl.get("cpuAt"), str) else ""
    lim = min(x.t["stuck"], x.t["sstuck"]) if ses else x.t["stuck"]
    return x.now - fromdate(jqmax([since, cpu])) >= lim, sl, ses


def first(x):
    """The cards late or stopped."""
    out = []
    for c in x.cs:
        if c["end"] is not None:
            continue
        since = jqmax([c["last"].get("time"), c["out"] or ""])
        lt, sl, ses = late(x, c, since)
        if not (lt or x.stopped["cards"].get(c["card"])):
            continue
        h = x.waitson(c)
        o = {"card": c["card"], "issue": c["issue"], "step": "waiting" if h else stepof(c["last"]), "since": since}
        if h:
            o["waitsOn"] = x.holder(h)
        if lt:
            o["late"] = True
        if lt and ses:
            o["outputAt"] = sl.get("last") if isinstance(sl.get("last"), str) else None
            if c["card"] in x.gone:
                o["process"] = "gone"
            elif isnum(sl.get("pid")):
                o.update(process="idle", cpuAt=sl.get("cpuAt") if isinstance(sl.get("cpuAt"), str) else None)
            else:
                o["process"] = "none"
        out.append(o)
    return out


def stalled(x, s):
    """s with each step the engine ended for making no progress and ran again, then grouped by card."""
    for c in x.cs:
        v = x.v(c)
        if c["end"] is None and c["card"] not in x.gone and isinstance(_g(v, "stalled"), str) and x.onstep(c):
            s.append({"card": c["card"], "issue": c["issue"], "step": v["step"], "since": v["stalled"]})
    out = []
    for grp in bycard(s):
        o = dict(grp[-1])
        if isinstance(_g(x.live.get(grp[0]["card"]), "stalled"), str) and grp[0]["card"] not in x.gone:
            o["did"] = "ended and retried"
        out.append(o)
    return out


def also(xs, more):
    for m in more:
        i = next((j for j, y in enumerate(xs) if y.get("card") == m["card"]), None)
        if i is None:
            xs.append(m)
        else:
            xs[i] = {**xs[i], **m}
    return xs


def waitgone(x, s):
    out = []
    seen = {y.get("card") for y in s}
    for c in x.cs:
        v, h = x.v(c), x.waitson(c)
        if c["end"] is None and c["card"] not in seen and h is not None and not x.alive(h) \
                and isinstance(_g(v, "at"), str) and x.now - fromdate(v["at"]) >= x.t["stuck"]:
            out.append({"card": c["card"], "issue": c["issue"], "step": "waiting", "since": v["at"], "waitsOn": x.holder(h)})
    return s + out


def longs(x, a):
    """Each open card that has waited on other cards for more than waitlimit minutes in all, its holder alive (a) or
    not: one whose holder is not alive is stuck, however short its wait on that holder."""
    out = []
    for c in x.cs:
        v, h = x.v(c), x.waitson(c)
        if c["end"] is not None or h is None or x.alive(h) != a or not x.onstep(c) or not isinstance(_g(v, "at"), str):
            continue
        b = _g(v, "waited", "before")
        w = (b if isnum(b) else 0) + x.now - fromdate(v["at"])
        if w > x.t["waitlimit"] * 60:
            bh = _g(v, "waited", "behind")
            out.append({"card": c["card"], "issue": c["issue"], "step": "waiting", "since": v["at"], "waitsOn": x.holder(h),
                        "waitedMin": int(w / 60 // 1),
                        "waitedOn": [x.holder(y) for y in (bh if isinstance(bh, list) else [h]) if isinstance(y, str)]})
    return out


def waitlong(x, s):
    """longWait: each open card not in the stuck list s that has waited on live cards for more than waitlimit minutes
    in all: a wait, not a stuck card (issue 3152)."""
    sk = {y.get("card") for y in s}
    return [y for y in longs(x, True) if y["card"] not in sk]


def caselong(x):
    out = []
    for c in x.cs:
        if c["end"] is not None or c["last"].get("step") != "start" or c["last"].get("of") != "test":
            continue
        v = x.v(c)
        cases = v.get("cases") if isinstance(v, dict) and v.get("step") == "test" and isinstance(v.get("cases"), list) else []
        k = [y for y in cases if isinstance(y, dict) and isinstance(y.get("name"), str) and isinstance(y.get("since"), str)
             and x.now - fromdate(y["since"]) >= x.t["casestuck"]]
        if k:
            out.append({"card": c["card"], "issue": c["issue"], "step": "test", "since": jmin([y["since"] for y in k]),
                        "cases": [y["name"] for y in k]})
    return out


def stuck(x):
    s = waitgone(x, stalled(x, first(x)))
    s = also(also(s, longs(x, False)), caselong(x))
    return [{**y, **({"stopped": x.stopped["cards"][y["card"]]} if x.stopped["cards"].get(y["card"]) else {})} for y in s]


def withalive(xs, own, shut):
    """Each entry of xs whose card has a live own process (own: {card: pid}) given alive: {pid, shut}, as health()
    (lib/views.sh) and aliveshut() (lib/aliveshut.sh) give stuck and longWait entries."""
    return [{**y, "alive": {"pid": own[y["card"]], "shut": y["card"] in shut}} if y.get("card") in own else y for y in xs]


def waitingoncard(x):
    return [{"card": c["card"], "issue": c["issue"], "since": x.v(c).get("at"), "waitsOn": x.holder(x.v(c)["waits"]["on"])}
            for c in x.cs if c["end"] is None and x.atclaim(c)]


def asks(cs):
    return [{"card": c["card"], "issue": c["issue"], "question": c["last"]["decision"].get("question"), "since": c["last"].get("time")}
            for c in cs if c["end"] is None and c["last"].get("step") == "decision" and isinstance(c["last"].get("decision"), dict)]


def pushwaits(pw, un, fail, loop, ctl, pushing, turn, now):
    """pushWaits: why the loop has not pushed the landed cards, when it gives a reason or its push check is overdue; None otherwise."""
    u = un[-1] if un else None
    rules = ctl.get("rules") if isinstance(ctl, dict) else None
    if u is None or loop is not True or _g(rules, "push") is False or (pushing is not None and not pushing.get("stale")) \
            or any(y.get("sha") == u.get("sha") for y in fail):
        return None
    w = pw
    if w is not None and w.get("sha") == u.get("sha") and isnum(w.get("turns")) and w["turns"] >= 3 and isinstance(w.get("held"), str):
        o = {"held": w["held"], "turns": w["turns"]}
    elif w is not None and now - fromdate(un[0]["since"]) >= 3 * turn and now - fromdate(w.get("at")) >= 3 * turn:
        o = {"held": f"the last recorded push check was at {w.get('at')}", "turns": None}
    else:
        return None
    return {"card": u.get("card"), "issue": u.get("issue"), "sha": u.get("sha"), "since": un[0]["since"],
            "lastTurn": w.get("at") if w is not None else None, **o}
