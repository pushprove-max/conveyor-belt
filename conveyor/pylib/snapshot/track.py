# SPDX-License-Identifier: Apache-2.0
"""A card's track (jq/track.jq, the comments there say what each part means): reviews, the review rounds of its log,
and track(of, perr), its six steps, the 17 steps of its detail and every line it recorded."""
from ..rowsview import START_STEP, latest_start
from .jqv import alt, each, fromdate, g, isnum, jcmp, jin, jlen, test
from .jqv import tostring as tstr
from .metrics import timeline

NAMES = ["queued", "picked", "worktree ready", "dependencies linked", "brief written", "building", "review 1", "fix 1", "review 2", "fix 2",
         "review 3", "tests", "rebuild", "landing", "pushed", "issue closed", "follow-ups filed"]
SIX = ["Build", "Review", "Fix", "Test", "Land", "Push"]
FAILS = ("pushfail", "pushheld", "issuefail")
WAITING = {"wait": "Landed, waiting for Push landed", "unpushed": "Landed, not pushed yet"}
AFTER = {"push": "pushing", "pushfail": "push failed; it is tried again", "pushheld": "push failed its check and waits for a fix",
         "issue": "waiting for GitHub to close the issue", "issuefail": "GitHub did not close the issue"}
# A lint line's result (lintline(), lib/lint.sh) as its timeline row's chip, [word, kind].
LINTCHIP = {"pass": ["pass", "ok"], "findings": ["findings", "warn"], "error": ["error", "bad"]}
KINDAT = {v: k for k, v in START_STEP.items()}
# What a card does between a passed review and its Test or Land step (the comment above $ready in jq/track.jq).
READY = ("fit", "lint", "wait")
WAITFOR = {"turn": "the landing turn", "part": "another part to land", "cap": "room under the card cap", "release": "the release"}
# A wait at the claim's label: "waiting on", never "waiting for", so the belt row names the card (waitWords(), belt-rules.js).
CLAIMWAIT = "waiting on a card that changes the same files"
CARDSWAIT = "cards"  # the name of a card's wait on another card at its claim (settle()'s waitlap, lib/claim.sh)


def conflictwhy(ln):
    # jq/track.jq conflictwhy: why a card is back in Build, from a start line of its rebuild or port.
    r = ln.get("reason") if isinstance(ln, dict) else None
    return r if isinstance(r, str) and r != "" else "The change conflicts with main"


def took(ln):
    return alt(ln.get("took"), 0)


def prelint(ln):
    """A start line of the review gate's lint before the card's first review (lintgate(), lib/lint.sh: before "review"):
    the card stays on the step it reached, not on Land."""
    return ln.get("of") == "lint" and ln.get("before") == "review"


def reviews(c):
    """reviews: each review of the card's log, its round, verdict, counts, seconds, judge, survived, loopEnd and fixed.
    A review line with no loopEnd takes that of a loopend line after it, before the next review: its stop, written
    when the warm-only fix round after it found its session cold (cardfix(), lib/card.sh). fixed: a fix line before the
    next review, or a fix's start with no such loopend line after it (that round ran no fix)."""
    log = each(g(c, "x", "log"))
    rv = [(k, v) for k, v in enumerate(log) if g(v, "step") == "review"]
    out = []
    for i, (k, e) in enumerate(rv):
        to = rv[i + 1][0] if i + 1 < len(rv) else len(log)
        le = alt(e.get("loopEnd"), next((y["loopEnd"] for y in log[k + 1:to] if g(y, "step") == "loopend" and isinstance(y.get("loopEnd"), dict)), None))
        out.append({"round": i + 1, "verdict": e.get("result"), "counts": alt(e.get("counts"), None), "sec": alt(e.get("took"), None),
                    "judge": alt(e.get("judge"), None), "survived": alt(e.get("survived"), []), "loopEnd": le,
                    "fixed": any(y.get("step") == "fix" for y in log[k + 1:to])
                    or (any(y.get("step") == "start" and y.get("of") == "fix" for y in log[k + 1:to])
                        and not any(y.get("step") == "loopend" for y in log[k + 1:to]))})
    return out


# The step of a line to the method of Seventeen that reads it (the steps of one place, put done, aside).
SEVENTEEN = {s: s for s in ("picked", "review", "fix", "test", "github", "start", "rebase", "filed", "landed", "closed", "issue", "blocked")}


class Seventeen:
    """The 17 steps' reduce: each step's state and seconds, the phase, the reviews and fixes so far and the step now."""

    def __init__(self):
        self.s = [{"state": "todo", "sec": None} for _ in range(17)]
        self.phase, self.nrev, self.nfix, self.cur, self.pl = "main", 0, 0, None, False

    def place(self, kind):
        if kind == "file":
            return 16
        if kind == "rebase":
            return 12
        if kind == "land" or kind in READY or self.phase == "rebuild":
            return 13
        if kind in ("build", "proof"):
            return 5
        if self.phase in ("tfix", "pretest") or kind in ("test", "github"):
            return 11
        if kind == "review":
            return [6, 8, 10][min(self.nrev, 2)]
        return [7, 9][min(self.nfix, 1)]

    def put(self, i, ln, st):
        self.s[i]["sec"] = alt(self.s[i]["sec"], 0) + took(ln)
        self.s[i]["state"] = alt(st, self.s[i]["state"])
        self.cur = i

    def line(self, ln, c):
        st = ln.get("step")
        if self.phase == "pretest" and (st == "review" or (st == "start" and ln.get("of") == "review")):
            self.phase = "main"
        main = "done" if self.phase == "main" else None
        if st in ("worktree", "deps", "brief", "build", "pushed"):
            self.put({"worktree": 2, "deps": 3, "brief": 4, "build": 5, "pushed": 14}[st], ln, "done")
        elif isinstance(st, str) and st in SEVENTEEN:
            getattr(self, SEVENTEEN[st])(ln, c, main)

    def picked(self, ln, c, main):
        self.s[1]["state"] = "done"
        try:
            sec = fromdate(ln.get("time")) - fromdate(ln.get("created"))
        except ValueError:
            sec = None
        self.s[0] = {"state": "done", "sec": sec}

    def review(self, ln, c, main):
        self.put(self.place("review"), ln, main)
        self.nrev += 1

    def fix(self, ln, c, main):
        self.put(self.place("fix"), ln, main)
        self.nfix += 1 if self.phase == "main" else 0

    def rebase(self, ln, c, main):
        self.phase = "rebuild"
        self.put(12, ln, "done")

    def filed(self, ln, c, main):
        self.s[16] = {"state": "done", "sec": alt(ln.get("took"), None), "n": alt(ln.get("n"), 0)}

    def landed(self, ln, c, main):
        self.put(13, ln, "done")
        for i in (16, 12):
            if self.s[i]["state"] == "todo":
                self.s[i]["state"] = "skipped"
        if c.get("issue") == 0:
            self.s[15]["state"] = "skipped"

    def closed(self, ln, c, main):
        self.s[14]["state"], self.s[15]["state"], self.s[16]["state"] = "skipped", "done", "skipped"

    def issue(self, ln, c, main):
        self.s[15] = {"state": "done" if ln.get("result") == "ok" else "failed", "sec": alt(ln.get("took"), None)}

    def test(self, ln, c=None, main=None):
        r = ln.get("result")
        if ln.get("before") == "review":
            self.put(11, ln, None)
            if r in ("fail", "held") and self.phase == "main":
                self.phase = "pretest"
            elif r == "pass" and self.phase == "pretest":
                self.phase = "main"
            return
        i = self.place("test")
        self.put(i, ln, "failed" if r == "fail" else "done" if r == "pass" and i == 11 else None)
        if r == "fail" and self.phase == "main":
            self.phase = "tfix"

    def github(self, ln, c=None, main=None):
        failed = ln.get("result") == "fail"
        self.put(11, ln, "failed" if failed else "done")
        if failed and self.phase == "main":
            self.phase = "tfix"

    def start(self, ln, c=None, main=None):
        if ln.get("of") == "rebase":
            self.put(13, ln, None)
            self.phase, self.cur = "rebuild", 12
        elif ln.get("of") != "split":
            self.pl = prelint(ln)
            self.cur = self.cur if self.pl else self.place(ln.get("of"))

    def blocked(self, ln, c=None, main=None):
        i = alt({"worktree": 2, "deps": 3, "brief": 4}.get(alt(ln.get("stop"), "")), self.cur)
        if not (ln.get("stop") == "yes" or i is None):
            self.s[i]["sec"] = alt(self.s[i]["sec"], 0) + took(ln)
            self.s[i]["state"] = "failed"
        if ln.get("stop") == "deps" and self.s[2]["state"] == "todo":
            self.s[2]["state"] = "done"


class Six:
    """The six steps' reduce (the comment above it in jq/track.jq)."""

    def __init__(self):
        self.s: list[dict] = [{"state": "todo", "sec": None} for _ in range(6)]
        self.cur, self.rev, self.fix, self.pushed, self.issue, self.closed, self.filed = None, 0, 0, False, None, False, None
        self.last, self.prev, self.rc, self.lg, self.lk, self.runs, self.ag, self.pl = 0, None, False, None, None, None, None, False

    def add(self, i, ln):
        self.s[i]["sec"] = alt(self.s[i]["sec"], 0) + took(ln)
        self.cur = i

    def line(self, ln):
        st, pv = ln.get("step"), self.prev or {}
        fixstart = st == "start" and ln.get("of") == "fix"
        self.rc = fixstart and pv.get("checkFailed") is True
        self.lg = alt(pv.get("gate"), None) if fixstart and pv.get("step") == "lint" and pv.get("result") == "findings" else None
        self.lk = alt(self.lg, self.lk)
        if st in ("worktree", "deps", "brief"):
            self.add(0, ln)
        elif st in ("build", "review"):
            i = 0 if st == "build" else 1
            self.add(i, ln)
            self.s[i]["state"] = "done"
            self.last, self.rev = (0, self.rev) if st == "build" else (self.last, self.rev + 1)
        elif st == "fix":
            self.fixline(ln)
        elif st == "test":
            self.test(ln)
        elif st == "github":
            self.github(ln)
        elif st == "start":
            self.start(ln)
        elif st in ("rebase", "filed", "landed", "pushed", "issue"):
            self.ending(st, ln)
        elif st == "closed":
            self.closed = True
        elif st == "blocked":
            self.blocked(ln)
        self.prev = ln
        if st == "fix":
            self.lk = None

    def fixline(self, ln):
        """A fix: of the lint gate's review or a failed Done-when check, at the step it fixed; else a review's fix."""
        rp = isinstance(ln.get("reason"), str) and ln["reason"].startswith("the Done-when check failed")
        if self.lk == "review" or rp:
            self.add(self.last, ln)
            if self.last == 0:
                self.s[0]["lintFix" if self.lk == "review" else "replyFix"] = "done"
            return
        self.add(2, ln)
        self.s[2]["state"], self.last = "done", 2
        self.fix += 1

    def start(self, ln):
        if ln.get("of") == "split":
            return
        if ln.get("of") == "rebase":
            self.add(4, ln)
        self.pl = prelint(ln)
        self.cur = self.last if self.rc or self.lg == "review" or self.pl else alt({"build": 0, "review": 1, "fix": 2, "test": 3, "github": 3}.get(ln.get("of")), 4)

    def ending(self, st, ln):
        """rebase, filed and landed (the land step); pushed and issue (the step after it)."""
        self.add(4 if st in ("rebase", "filed", "landed") else 5, ln)
        if st == "rebase":
            self.last = 4
        elif st == "filed":
            self.filed = alt(ln.get("n"), 0)
        elif st == "landed":
            self.s[4]["state"] = "done"
        elif st == "pushed":
            self.pushed = True
        else:
            self.issue = ln.get("result")

    def blocked(self, ln):
        i = alt(alt({"worktree": 0, "deps": 0, "brief": 0}.get(alt(ln.get("stop"), "")), self.cur), 0)
        if ln.get("stop") != "yes":
            self.s[i]["sec"] = alt(self.s[i]["sec"], 0) + took(ln)
            self.s[i]["state"] = "failed"

    def github(self, ln):
        self.add(3, ln)
        self.s[3]["state"] = "failed" if ln.get("result") == "fail" else "done"

    def test(self, ln):
        self.add(3, ln)
        s, ok = self.s[3], ln.get("result") == "pass"
        self.runs = alt(self.runs, 0) + (2 if ln.get("rerun") is not None else 1)
        s["state"] = "done" if ok and ln.get("before") != "review" else "todo"
        if ok and ln.get("reused") is True:
            s["rerun"] = s.get("rerun") is True
        elif ln.get("ranFiles") is not None:
            s["rerun"] = any(again(a, ln) for a in each(alt(self.ag, [])))
        else:
            s["rerun"] = ok and ln.get("rerun") is not None
        if ln.get("before") == "review":
            self.ag = alt(ln.get("again"), [])
        if isnum(ln.get("wait")) and isnum(ln.get("run")):
            s["wait"] = alt(s.get("wait"), 0) + ln["wait"]
            s["run"] = alt(s.get("run"), 0) + ln["run"]


def again(a, ln):
    if not jin(a.get("file"), ln["ranFiles"]):
        return True
    rc = alt(ln.get("ranCases"), {}).get(a.get("file"))
    return rc is not None and not jin(a.get("file"), alt(ln.get("ranWhole"), [])) and \
        (a.get("cases") == [] or any(not jin(x, rc) for x in each(a.get("cases"))))


def waitlabel(c, last):
    """The label of a wait the card's last line, a start line of the Test or Land step (but a test run's before the
    first review), opens: the one its waitFor names, or a wait on another card at the claim (settle(), lib/claim.sh:
    a start line with no waitFor, the wait in the live record of that step, its waits.on). None for no such wait."""
    if g(last, "step") != "start" or g(last, "of") not in ("test", "land") or g(last, "before") == "review":
        return None
    w = g(last, "waitFor")
    if w == "turn" and g(last, "healsFix") is True:
        return "waits for the Self-heals fix run to land"
    if isinstance(w, str) and w in WAITFOR:
        return "waiting for " + WAITFOR[w]
    if w is not None:
        return None
    on = g(c, "live", "waits", "on")
    return CLAIMWAIT if isinstance(on, str) and on != "" and g(c, "live", "step") == last["of"] else None


def kindof(c, last, prev):
    if c.get("result") != "":
        return None
    # A fit or lint line right after its own start line: that step is still what the card does, until the next start.
    if g(last, "step") in ("fit", "lint") and g(prev, "step") == "start" and g(prev, "of") == g(last, "step"):
        return last["step"]
    if waitlabel(c, last) is not None:
        return "wait"
    if g(last, "step") == "start" and g(last, "of") != "split":
        return last.get("of")
    if alt(c.get("proof"), False):
        return "proof"
    return KINDAT.get(g(c, "x", "at"))


def betweenof(c, log, kind, after, dec):
    """A running card with no step in work after its build (no start line, no step its row names): between steps."""
    return c.get("result") == "" and after is None and not dec and kind is None and any(y.get("step") == "build" for y in log)


def lintwait(c, after, dec, last):
    """A running card whose last line is a lint with findings (lintline(), lib/lint.sh): its lint fix is to start."""
    return c.get("result") == "" and after is None and not dec and g(last, "step") == "lint" and g(last, "result") == "findings"


def atof(c, t, kind, after, dec, last, between):
    if after in WAITING or between:
        return None
    if alt(after, False):
        return 15 if after in ("issue", "issuefail") else 14
    if c.get("result") != "":
        return None
    if dec or (kind == "lint" and t.pl):
        return alt(t.cur, 4)
    if alt(kind, False):
        return t.place(kind)
    ls = g(last, "step")
    if ls == "picked" or (ls == "start" and g(last, "of") == "split"):
        return 2
    return 3 if ls == "worktree" else 4


def labelof(t, kind, after, dec, at, of, wl, between):
    if after in WAITING:
        return WAITING[after]
    if between:
        return "between steps"
    if at is None:
        return ""
    if alt(after, False):
        return AFTER[after]
    if dec:
        return "waiting for your decision"
    if kind is None:
        return ["making the worktree", "linking dependencies", "writing the brief"][at - 2]
    if kind == "wait":
        return wl
    fixed = {"file": "filing follow-ups", "rebase": "rebuilding after a conflict", "land": "landing", "build": "building", "proof": "proof run",
             "fit": "checking that the change still fits main", "lint": "lint", "github": "waiting on GitHub checks"}
    return fixed[kind] if kind in fixed else roundof(t, kind, of)


def roundof(t, kind, of):
    """The label of a review, fix or test step, by the phase it is in."""
    r = t.nrev + 1
    if kind == "fix" and t.phase != "main":
        return "fix after failed tests"
    if t.phase == "rebuild":
        return f"review {r} after the rebuild" if kind == "review" else "tests after the rebuild"
    if t.phase == "tfix":
        return f"review {r} after the test fix" if kind == "review" else "tests again"
    if kind == "review":
        return f"review {r}" + (f" of {of}" if jcmp(r, of) <= 0 else "")
    if kind == "fix" and not t.nrev:
        return "fix"
    return f"fix after review {t.nrev}" if kind == "fix" else "tests"


def detailof(t, at, kind, label, after, dec, pre):
    done = [k for k, s in enumerate(t.s) if s["state"] != "todo" and k != 16]
    reached = min(max(alt(None if kind == "file" else at, -1), max(done) if done else -1), 14)
    out = []
    for i, s in enumerate(t.s):
        if i == at:
            st = "todo" if dec else "failed" if label == "fix after failed tests" or after in FAILS else "now"
        elif s["state"] == "todo" and i < reached and (i != 12 or reached > 13) and not (pre and 6 <= i <= 10):
            st = "skipped"
        else:
            st = s["state"]
        d = {"name": NAMES[i], "state": st, "sec": s.get("sec")}
        if i == 16 and s.get("n") is not None:
            d["n"] = s["n"]
        out.append(d)
    return out


def sixof(c, u, kind, after, dec, between):
    if after in WAITING or between:
        return None
    if alt(after, False):
        return 5
    if c.get("result") != "":
        return None
    if dec:
        return alt(u.cur, 0)
    if kind is None:
        return 0
    if (kind == "fix" and (u.rc or u.lg == "review")) or (kind == "lint" and u.pl):
        return u.cur
    return alt({"build": 0, "proof": 0, "rebase": 0, "review": 1, "fix": 2, "test": 3, "github": 3}.get(kind), 4)


def whyof(u6, log, after, perr):
    if after in ("pushfail", "pushheld"):
        return alt(perr, "the push of main failed")
    if u6[5]["state"] != "failed":
        return None
    il = [y for y in log if y.get("step") == "issue"]
    if not il:
        return "GitHub did not close the issue: no close of it was recorded"
    r = alt(il[-1].get("reason"), "")
    return "GitHub did not close the issue" + ("" if r == "" else f": {r}")


def states6(c, u, six, dec, after):
    """$s6: the six steps' states, Push's from its lines and the step now's."""
    s6 = [dict(s) for s in u.s]
    s6[5]["state"] = "done" if u.closed or (u.pushed and (u.issue == "ok" or c.get("issue") == 0 or g(c, "x", "shut") is True)) \
        else "failed" if u.issue is not None and u.issue != "ok" else "todo"
    if six is not None:
        s6[six]["state"] = "todo" if dec else "failed" if after in FAILS else "now"
    return s6


def untested(log):
    """No test line (but one before the first review) after the card's last review: its Test step is still to come."""
    rv = [k for k, y in enumerate(log) if y.get("step") == "review"]
    return not any(y.get("step") == "test" and y.get("before") != "review" for y in log[(rv[-1] if rv else 0):])


def steps6(c, u, s6, six, kind, top, pre, of, ready, ahead, nx):
    """The six steps; nx is the step whose round runs now (stepmore())."""
    out = []
    for i, s in enumerate(s6):
        st = "skipped" if s["state"] == "todo" and i < top and (i != 4 or u.closed) and not (pre and i in (1, 2)) and not (ahead and i == 3) else s["state"]
        d = {"name": SIX[i], "state": st, "sec": s.get("sec")}
        if ready and i == six:
            d["ready"] = True
            if i == 3:
                d["sec"] = None
            out.append(d)
            continue
        if i == 0 and six == 0 and kind == "rebase":
            d["back"] = True
        if i == 0 and six == 0 and u.rc:
            d["replyFix"] = "now"
        elif i == 0 and s.get("replyFix") is not None:
            d["replyFix"] = s["replyFix"]
        if i == 0 and six == 0 and kind == "fix" and u.lg == "review":
            d["lintFix"] = "now"
        elif i == 0 and s.get("lintFix") is not None:
            d["lintFix"] = s["lintFix"]
        if i in (2, 4) and six == i and kind == "fix" and u.lg is not None:
            d["lintFix"] = "now"
        d.update(stepmore(c, u, s, i, nx, kind, of))
        out.append(d)
    return out


def stepmore(c, u, s, i, nx, kind, of):
    """Step i's counts: a step whose round runs now (nx) counts that round too."""
    if i == 1:
        return {"n": u.rev + (1 if nx == 1 else 0), "of": of}
    if i == 2:
        return {"n": u.fix + (1 if nx == 2 and not u.rc and u.lg != "review" else 0)}
    if i == 5:
        return {"followups": u.filed} if u.filed is not None else {}
    if i != 3:
        return {}
    d = {"wait": s.get("wait"), "run": s.get("run")} if s.get("wait") is not None else {}
    if s.get("rerun") is True and s["state"] == "done":
        d["rerun"] = True
    if nx == 3:
        b = g(c, "live", "before")
        b = b if kind == "test" and isnum(b) else None
        d["n"] = alt(u.runs, 0) + 1 + (0 if b is None else 1)
        if b is not None:
            d["sec"] = alt(s.get("sec"), 0) + b
    return d


def track(c, of, perr, rv=None, testskip=None):
    """track($of; $perr): the card's track. rv: the card's reviews(), when its row has them already; None reads them.
    The card's live record holds its wait as the snapshot reads it (Snap.track(), snapdefs.py): a stale one dropped."""
    log = each(g(c, "x", "log"))
    t = Seventeen()
    for ln in log:
        t.line(ln, c)
    last = log[-1] if log else None
    begun, finished = latest_start(log) if c.get("result") == "" else (None, False)
    pre = t.phase == "pretest" or (g(begun, "of") == "test" and g(begun, "before") == "review")
    kind = kindof(c, last, log[-2] if len(log) > 1 else None)
    after = alt(g(c, "x", "after"), None)
    dec = c.get("result") == "" and after is None and g(last, "step") == "decision"
    # lw: a lint with findings is the last line, its fix not begun: "Lint: fix starts", on the step the card had reached.
    lw = lintwait(c, after, dec, last)
    # idle: no step in work after the build; between steps but for the wait for a lint fix, which keeps the last review.
    idle = betweenof(c, log, kind, after, dec)
    between = idle and not lw
    stay = (lw and kind is None) or (finished and kind in ("review", "fix"))
    at = alt(t.cur, 4) if stay else atof(c, t, kind, after, dec, last, between)
    if kind == "review" and not begun:
        label = "review"
    elif kind == "review" and finished:
        label = f"review {t.nrev}"
    else:
        label = "Lint: fix starts" if lw else labelof(t, kind, after, dec, at, of, waitlabel(c, last), between)
    detail = detailof(t, at, kind, label, after, dec, pre)
    u = Six()
    for ln in log:
        u.line(ln)
    six = alt(u.cur, 0) if lw and kind is None else sixof(c, u, kind, after, dec, between)
    ready = kind in READY and six == 4
    rv = (reviews(c) if rv is None else rv) if idle or ready else []
    lastrev = {"round": rv[-1]["round"], "verdict": alt(rv[-1]["verdict"], None)} if rv else None
    ahead = ready and testskip is not True and untested(log)
    if ahead and g(lastrev, "verdict") == "GO":
        six = 3
    s6 = states6(c, u, six, dec, after)
    lit = [k for k, s in enumerate(s6) if s["state"] != "todo"]
    top = max(alt(six, -1), max(lit) if lit else -1)
    # Neither a lint run nor the wait for a lint fix begins a new Review, Fix or Test round.
    counting = not (lw or finished or kind == "lint" or (kind == "review" and not begun))
    steps = steps6(c, u, s6, six, kind, top, pre, of, ready, ahead, six if counting else None)
    why = whyof(s6, log, after, perr)
    if g(c, "x", "shut") is True and detail[15]["state"] == "failed":
        detail[15]["state"] = "done"
    src = c.get("proof") if kind == "proof" else alt(c.get("live"), {}) if kind == "test" else None
    gl = [y.get("grown") for y in log if y.get("step") == "grown" and g(y, "grown", "after") is not None]
    kept = [alt(y.get("reason"), "") for y in log if y.get("step") == "worktree" and alt(y.get("reason"), "") != ""]
    since = None if at is None else alt(g(c, "proof", "at") if isinstance(g(c, "proof", "at"), str) else None, g(last, "time")) if kind == "proof" \
        else alt(g(c, "live", "at") if isinstance(g(c, "live", "at"), str) else None, g(last, "time"))
    # A retry shares the Test start, but its first run is already in sec.
    if kind == "test" and isnum(g(c, "live", "before")) and isinstance(g(c, "live", "at"), str):
        since = c["live"]["at"]
    elif begun and kind == begun["of"] and c.get("stepAt"):
        since = c["stepAt"]
    return {"steps": steps, "at": six, "label": label, "since": since, "reason": why, "lastReview": lastrev,
            "back": {"reason": conflictwhy(([y for y in log if g(y, "step") == "start" and g(y, "of") == "rebase"] or [{}])[-1])} if kind == "rebase" and six == 0 else None, "kept": kept[0] if kept else None,
            "grown": None if not gl else {"before": g(gl[-1], "files"), "after": gl[-1].get("after")},
            "files": None if src is None else (alt(src.get("files"), None) if kind == "test" else src.get("files")),
            "tests": None if src is None else (alt(src.get("tests"), None) if kind == "test" else src.get("tests")),
            "list": None if src is None else (alt(src.get("list"), None) if kind == "test" else src.get("list")),
            "detail": detail, "detailAt": at, "records": records(log, label, after, dec, last, why, c)}


def grownname(ln, r):
    gr = ln.get("grown") or {}
    if gr.get("after") is not None:
        return f"split for its size: {tstr(gr.get('files'))} files, {tstr(gr.get('after'))} after"
    if r == "split" and gr.get("mode") == "on" and gr.get("filed") is None:
        return f"kept whole: {tstr(gr.get('files'))} files"
    return f"would split for its size: {tstr(gr.get('files'))} files" if r == "split" else f"kept at its size: {tstr(gr.get('files'))} files"


def lname(ln, nth):
    st, r = ln.get("step"), ln.get("result")
    fixed = {"picked": "picked", "worktree": "worktree ready", "deps": "dependencies linked", "brief": "brief written", "build": "building",
             "start": "landing (met a conflict)", "rebase": "rebuild", "landed": "landing", "closed": "landing (issue closed)",
             "filed": "follow-ups filed", "blocked": "stopped", "fit": "fits main",
             # the parent's one review of all its parts (wrrec(), lib/whole.sh)
             "whole": "Whole review"}
    if st == "start" and ln.get("of") != "rebase":
        return "between steps"
    if st in fixed:
        return fixed[st]
    if st == "review":
        return f"review {nth}" + ("" if alt(r, "") == "" else f" ({tstr(r)})")
    if st == "fix":
        return f"fix {nth}"
    if st == "test":
        return "tests " + {"pass": "passed", "held": "held: the machine", "skipped": "skipped"}.get(r, "failed")
    if st == "github":
        return "GitHub checks " + {"pass": "passed", "fail": "failed", "skipped": "skipped"}.get(r, tstr(r))
    if st == "pushed":
        fl = ln.get("flaky")
        return ("pushed" + (f" (flaky: passed alone: {', '.join(fl.get('files'))})" if isinstance(fl, dict) else "")
                + (f" (Tests skipped by the {ln['testsSkipped']})" if ln.get("testsSkipped") else ""))
    # An issue a card landed with unmet Done-when items (open, lib/dwopen.sh dwkept()) stays open.
    if st == "issue" and r == "ok" and isinstance(ln.get("open"), list) and ln.get("open"):
        return "issue kept open"
    if st == "push" and r == "stopped":
        return "push stopped"
    if st in ("push", "issue"):
        ok = {"push": ("push", "push failed"), "issue": ("issue closed", "issue not closed")}[st]
        return ok[0] if r == "ok" else ok[1]
    return grownname(ln, r) if st == "grown" else st


def lstate(ln):
    st, r = ln.get("step"), ln.get("result")
    if (st == "test" and r == "fail") or (st == "github" and r == "fail") or (st == "issue" and r != "ok") or (st == "review" and r in ("fail", "stopped")) \
            or (st in ("judge", "fit", "whole", "relnotes") and r == "failed") or (st == "blocked" and ln.get("stop") != "yes") \
            or (st == "lint" and r == "error"):
        return "failed"
    return "skipped" if st in ("test", "github") and r == "skipped" else "done"


def lwaits(ln):
    """The waits a line holds (line(), lib/records.sh), each {name, sec}: only those with a name and seconds of 0 or
    more, so the Board never draws a wait as "undefined"; [] when it holds none."""
    w = ln.get("waits")
    return [{"name": x["name"], "sec": x["sec"]} for x in (w if isinstance(w, list) else [])
            if isinstance(x, dict) and isinstance(x.get("name"), str) and x["name"] and isnum(x.get("sec")) and x["sec"] >= 0]


def lextra(ln):
    st, r = ln.get("step"), ln.get("result")
    if st == "filed":
        return {"n": alt(ln.get("n"), 0), **({"outside": ln["outside"]} if alt(ln.get("outside"), False) else {})}
    if st == "review":
        return {"counts": alt(ln.get("counts"), None), "judge": alt(ln.get("judge"), None)}
    # The result chip of the steps between a review and the landing, [word, kind]: a fit onto main, a lint run, and the
    # waits before a Test or Land step (each {name, sec}).
    if st == "fit":
        return {"chip": ["conflict", "bad"] if r == "failed" else ["fits", "ok"]}
    if st == "lint":
        c = LINTCHIP.get(r)
        return {"chip": c} if c else {}
    if st == "start" and ln.get("of") != "rebase":
        return {"chip": ["waiting", "warn"], "waits": lwaits(ln)}
    if st != "test":
        return {}
    d = {"rerun": True} if r == "pass" and ln.get("rerun") is not None else {}
    if isnum(ln.get("caseTotal")) and ln["caseTotal"] > 0:
        d["cases"] = ln["caseTotal"]
    return d


def lwhy(ln):
    st, r = ln.get("step"), ln.get("result")
    if st == "blocked" or (st == "test" and r != "pass") or (st == "github" and r != "pass") or (st == "issue" and r != "ok") or (st == "review" and r in ("fail", "stopped")) \
            or (st in ("judge", "relnotes") and r == "failed") or st in ("worktree", "lint"):
        return ln.get("reason")
    if st == "test":
        return "\n".join(note for note in (ln.get("reason"), g(ln, "list", "why")) if note) or None
    gr = ln.get("grown") or {}
    if st == "grown" and r == "split" and g(gr, "mode") == "on" and g(gr, "filed") is None:
        return gr.get("why")
    return None


def lmore(ln):
    st, r = ln.get("step"), ln.get("result")
    out = st == "blocked" or (st == "test" and r != "pass") or (st == "review" and r == "NO-GO")
    lc = ln.get("lintCommands")
    d = {"why": lwhy(ln),
         "output": ln.get("tail") if out or (st == "review" and test(alt(ln.get("tail"), ""), "(^|\n)(OUTSIDE|SELFHEALS|DECLINED): ")) else None,
         "failures": ln.get("failures") if st == "test" and r != "pass" else None, "coverage": ln.get("coverage") if st == "test" else None,
         "reason": ln.get("reason") if st == "fix" else None, "checkFailed": ln.get("checkFailed"), "gate": ln.get("gate") if st == "lint" else None,
         "lint": lc if st == "lint" and jlen(lc) > 0 else None,
         # The Board's Hidden tests pill (app-steps.js hiddenPill): a Test step's hidden run, a blocked line's mark that a
         # session read the store (its copy of the last run, seen true: hiddenblocked(), lib/hidden.sh), and a landed
         # change that is not the one the run checked (hiddenlanded()).
         "hidden": ln.get("hidden") if st == "test" and isinstance(ln.get("hidden"), dict) else None,
         "hiddenSeen": True if st == "blocked" and isinstance(ln.get("hidden"), dict) and ln["hidden"].get("seen") is True else None,
         "landedDiffers": True if st == "landed" and ln.get("landedDiffers") is True else None}
    return {k: v for k, v in d.items() if v is not None and v != ""}


def lkey(ln):
    """The step of the priced step a journal line ln makes: a blocked line's, its spent session's (failed)."""
    k = ln.get("failed") if ln.get("step") == "blocked" else ln.get("step")
    return k if isinstance(k, str) else None


def lpriced(log, c):
    """Card c's priced step of each line of its log (None for a line with none), by place: the n-th line of one step
    and time is given the n-th priced step of that step and time, so two calls written in one second (warmstop()'s two
    pings) each get their own price, not the first's. The card's steps hold its session lines' steps, in line order,
    then its blocked lines' (rowsview: s1, then s2): a blocked line is counted from the end of its step and time's."""
    by, grp = {}, {}
    for s in each(g(c, "steps"), True):
        if isinstance(s, dict) and isinstance(s.get("step"), str) and isinstance(s.get("time"), str):
            by.setdefault((s["step"], s["time"]), []).append(s)
    for i, ln in enumerate(log):
        t = ln.get("time")
        if lkey(ln) is not None and isinstance(t, str):
            grp.setdefault((lkey(ln), t, ln.get("step") == "blocked"), []).append(i)
    out = [None] * len(log)
    for (k, t, bl), ix in grp.items():
        cs = by.get((k, t), [])
        off = len(cs) - len(ix) if bl else 0
        for n, i in enumerate(ix):
            if 0 <= off + n < len(cs):
                out[i] = cs[off + n]
    return out


def lmodel(ln, s):
    """The model, effort, dollars and tokens (as timeline() gives them) and the CLI of the step a journal line ln
    recorded, from its priced step s (lpriced()): {} for a line that ran no model (a lint, a test run, a set-up step).
    cli is the line's own field, the CLI its seat ran it on (the engine writes it, never worked out here): null on a line
    from before the engine wrote it. tokens is None when s is missing, s.tokens lacks numeric claude or codex counts, or
    unread is set with a zero total (keeping a non-zero count the journal recorded when one try is unread, while never
    showing 0 for an unread count). A line with no priced step that names its model (a keep-warm ping with no usage)
    keeps its model and cli, with no effort, dollars or tokens."""
    t = {} if s is None else timeline(s)
    if not isinstance(t.get("model"), str) or t["model"] == "":
        t = {"model": ln.get("model")}
    if not isinstance(t.get("model"), str) or t["model"] == "":
        return {}
    cli = ln.get("cli")
    tk = g(s, "tokens") if s is not None else None
    raw = tk["claude"] + tk["codex"] if isinstance(tk, dict) and isnum(tk.get("claude")) and isnum(tk.get("codex")) else None
    tok = raw if raw is not None and (raw > 0 or s.get("unread") is None) else None
    out = {"model": t["model"], "effort": t.get("effort"), "usd": t.get("usd"), "tokens": tok,
           "cli": cli if isinstance(cli, str) and cli != "" else None}
    if isinstance(t.get("account"), str) and t["account"]:
        out["account"] = t["account"]
    if isinstance(t.get("attemptAccounts"), list) and len(t["attemptAccounts"]) > 1:
        out["attemptAccounts"] = t["attemptAccounts"]
        if isinstance(t.get("attemptReasons"), list) and t["attemptReasons"]:
            out["attemptReasons"] = t["attemptReasons"]
    if isinstance(t.get("route"), str) and t["route"]:
        out["route"] = t["route"]
    return out


def lmodelnow(c):
    """The same four of the step in progress, from card c's live record when it names a model (usd: its dollars so far;
    cli: its seatCli, the CLI its seat runs it on, as watch() writes it; null on a record from before it did)."""
    m = g(c, "live", "model")
    if not isinstance(m, str) or m == "":
        return {}
    cli = g(c, "live", "seatCli")
    return {"model": m, "effort": alt(g(c, "live", "effort"), None), "usd": alt(g(c, "live", "usd"), None),
            "cli": cli if isinstance(cli, str) and cli != "" else None}


def lorder(log):
    """The order of log's lines (their indexes) the records come in. reviewlines() (lib/card.sh) writes a review's judge
    line (step judge, of review) before its review line, but the judge runs after the reviewer: the judge's line goes
    directly after the review line that follows it, the next line of the two kinds. A judge with no review line after
    it (a pass that stopped between the two writes), and a judge of a split, keep their place (jq/track.jq lorder)."""
    def jr(ln):
        return ln.get("step") == "judge" and ln.get("of") == "review"
    out, held = [], {}
    for i, ln in enumerate(log):
        j = next((j for j in range(i + 1, len(log)) if log[j].get("step") == "review" or jr(log[j])), None) if jr(ln) else None
        if j is not None and log[j].get("step") == "review":
            held[j] = i
            continue
        out.append(i)
        if i in held:
            out.append(held.pop(i))
    return out


def records(log, label, after, dec, last, why, c):
    p = log[0] if log else {}
    try:
        sec = fromdate(g(p, "time")) - fromdate(g(p, "created"))
    except ValueError:
        sec = None
    out = [{"name": "queued", "state": "done", "sec": sec, "at": alt(g(p, "time"), None) if log else None}]
    seen, pr = {}, lpriced(log, c)
    for i in lorder(log):
        ln = log[i]
        st = ln.get("step")
        nth = seen.get(st, 0) + 1
        seen[st] = nth
        ws = lwaits(ln)
        # A start line is no step of its own, but for a rebase's, and a Test or Land step's that holds waits: the time
        # between the card's line before it and that step, its row "between steps".
        if st == "start" and ln.get("of") != "rebase" and not (ln.get("of") in ("test", "land") and ws):
            continue
        # A row "between steps" holds only time outside every step. A fit or lint line's waits ended before its step's start
        # line, which holds none (settle(), lib/claim.sh; HOLDSWAITS, lib/waits.sh): a row before its own, its seconds
        # the waits', ended at the line before. So does a wait on another card (CARDSWAIT) on any other line but a start
        # line: settle() ends it before the fit begins, and a fitting session's fix line (written before its fit line) is
        # the first line to hold it. Every other wait is time in its own line's step (a test's wait for its
        # slot after its start line, tests(), lib/testrun.sh; a review's judge, which has its own row): said on its row,
        # with no seconds of their own. A wait on a card ended before the fit's start line when one is among the start
        # lines just before its line (a fitting session's: fit, then fix), so its row ends there, not at the fix's start.
        between = st in ("fit", "lint")
        pre = ws if between else [] if st == "start" else [x for x in ws if x["name"] == CARDSWAIT]
        ws = [] if between else [x for x in ws if x not in pre]
        if pre:
            b = next((j for j in range(i - 1, -1, -1) if log[j].get("step") != "start"), -1)
            end = i - 1 if between else next((j for j in range(b + 1, i) if log[j].get("of") == "fit"), i - 1)
            out.append({"name": "between steps", "state": "done", "sec": sum(x["sec"] for x in pre),
                        "at": alt(log[end].get("time"), None) if end >= 0 else None, "chip": ["waiting", "warn"], "waits": pre})
        # A fit's seconds are its own (fitrec(), lib/claim.sh), but never past the line before it: a fitting session's fix
        # line comes first and holds the session's time (settle()). An older fit line with none, its time since the line before.
        fs = [x for x in (ln.get("sec"), ln.get("took")) if isnum(x)]
        sec = None if st == "picked" else alt(ln.get("sec"), None) if st in ("judge", "warm") else (min(fs) if fs else None) if st == "fit" \
            else alt(ln.get("took"), None)
        # A judge's step ends when its call ended, a keep-warm ping's when the ping ended: not when their lines were written.
        at = alt(ln.get("judgedAt"), ln.get("time")) if st == "judge" else alt(ln.get("pingedAt"), ln.get("time")) if st == "warm" else ln.get("time")
        out.append({"name": lname(ln, nth), "state": lstate(ln), "sec": sec, "at": at, **lextra(ln), **lmore(ln),
                    **({"waits": ws} if ws and st != "start" and not between else {}), **lmodel(ln, pr[i])})
        # The rebuild or port after a landing conflict: a row "back to Build" with its reason, once a rebuild (a wait
        # for room under the cap writes a start line of the rebase before began()'s, caphold(), lib/cardland.sh).
        if st == "start" and ln.get("of") == "rebase" and not (i > 0 and g(log[i - 1], "step") == "start" and g(log[i - 1], "of") == "rebase"):
            out.append({"name": "back to Build", "state": "done", "sec": None, "at": ln.get("time"), "chip": [conflictwhy(ln), "warn"]})
    if label != "" and after not in WAITING:
        if after in FAILS:
            x = {k: v for k, v in {"state": "failed", "at": g(last, "time"), "why": why}.items() if v is not None and v != ""}
        else:
            x = {"state": "todo"} if dec else {"state": "now", **lmodelnow(c)}
        out.append({"name": label, "sec": None, **x})
    return out
