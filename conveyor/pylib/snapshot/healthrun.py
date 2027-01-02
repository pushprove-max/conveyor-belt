# SPDX-License-Identifier: Apache-2.0
"""health (lib/views.sh) in one process: the record of the loop, the machine and the open cards the snapshot's
health part is, made of the card lines (health.py, stuck.py), what the loop and the machine say (healthin.py), the
open issues' dependency cycles and the issues waiting for the owner's yes before their build (DEPS's cycles and SEE's
before, lib/prompts.sh), then the plan of Record test times (timesadd(), timesplan.py)."""
import datetime
import functools
import os
import re
from typing import Any

from .. import daycost, dispatch, views
from . import acts, health, healthin, hostcli, procs, records, remoteci, stuck
from .facts import PackError, readjson, readtext, times_p95, writeatomic
from .jqv import fromdate_or, isnum, localmidnight, todate
from .rellimit import held as relheld
from .timesplan import timesadd
from .upnext import graph

SECTION = re.compile(r"^##[ \t\r\n\f\v]+What customers or staff will see[ \t\r\n\f\v]*:?[ \t\r\n\f\v]*$", re.IGNORECASE)
ENDS = re.compile(r"^#{1,2}[ \t\r\n\f\v]")
PLANLINE = re.compile(r"^Plan: [A-Za-z0-9][A-Za-z0-9._-]{0,63} [0-9a-f]{12}$")  # a plan's filing's line, no wording as the body's last (SEE)


def healthlines(lines):
    return views.health(views.records("".join(x + "\n" for x in lines).encode("utf-8", "surrogateescape")))


def _card_live(f, card_id):
    """True when card_id has a worktree directory, a live .live pid, or an entry in a live loop.json."""
    if not isinstance(card_id, str) or not card_id or "/" in card_id or "\\" in card_id or card_id in (".", ".."):
        return False
    if f.cards:
        wt = os.path.join(f.cards, card_id)
        if os.path.isdir(wt):
            return True
        lv = readjson(wt + ".live")
        if isinstance(lv, dict):
            # watch() writes {step, at, last, turns, pid} with no "started" field.
            pid = lv.get("pid")
            if isinstance(pid, int) and not isinstance(pid, bool) and pid > 0 and procs.kill0(pid) and procs.state(pid) not in (None, "Z"):
                return True
    sy = healthin.says(f)
    if isinstance(sy, dict):
        lpid, lstarted = sy.get("pid"), sy.get("started")
        if isinstance(lpid, int) and not isinstance(lpid, bool) and isinstance(lstarted, str) and procs.alive(lpid, lstarted):
            for key in ("cards", "others"):
                items = sy.get(key)
                if isinstance(items, list) and card_id in items:
                    return True
    return False


def fixrecheck(f):
    """Callback for health.pusherror(): re-read one card's records and live process or worktree after main-red was read."""
    def check(card_id):
        if not isinstance(card_id, str) or not card_id:
            return [], [], False
        rec_lines, old_lines = records.ask(f.st, [("card", [card_id]), ("retriedcard", [card_id])])
        return healthlines(rec_lines), healthlines(old_lines), _card_live(f, card_id)
    return check


def shutstarts(f):
    """The starts of health.tobeshut(): the facts privshut, ownshut and engshut."""
    return f.o.get("privshut") or "", f.ownshut, f.engshut


def recs(f, k):
    """Read the health fields of cards and retries once per build."""
    if k.health is None:
        k.health = tuple(healthlines(lines) for lines in (k.cards, k.retried))
    return k.health

def section(body):
    """SEE's section: the text of the issue's section of what customers or staff will see, None with none."""
    ls = re.split(r"\r?\n", body or "")
    i = next((k for k, y in enumerate(ls) if SECTION.search(y)), None)
    if i is None:
        return None
    ls = [y for y in ls[i + 1:] if not y.startswith(("Benefit approved:", "Visible change approved:"))]  # they end nothing: see SEE
    e = next((k for k, y in enumerate(ls) if ENDS.search(y)), None)
    if e is None:
        z = next((k for k in range(len(ls) - 1, -1, -1) if re.search(r"\S", ls[k])), None)
        ls = ls[:z] if z is not None and PLANLINE.search(ls[z]) else ls  # only the filing's own line, the last nonblank line left once the approval lines are out
    else:
        ls = ls[:e]
    t = "\n".join(ls)
    t = re.sub(r"\A\s+", "", t)
    t = re.sub(r"\s+\Z", "", t)
    return t or None


def before(x, area, np):
    s = section(x.get("body"))
    if s is None or re.search(r"\ANothing visible changes\.?\Z", s, re.IGNORECASE):
        return False
    if any(y.startswith("Visible change approved:") for y in re.split(r"\r?\n", x.get("body") or "")):
        return False
    ls = [y.get("name") for y in (x.get("labels") or []) if isinstance(y, dict) and isinstance(y.get("name"), str)
          and y["name"].startswith(area)]
    return not ls or any(y not in np for y in ls)


def befores(f, issues, r, c):
    """before: the open issues that wait for the owner's yes before their build, with no card and nothing else
    holding them."""
    taken = {str(x.get("issue")) for x in r}
    c = c if isinstance(c, dict) else {}
    rules = rl if isinstance(rl := c.get("rules"), dict) else {}
    area, np, built = lab(f, "labels.areaPrefix"), lab(f, "labels.nonProductAreas") or [], lab(f, "labels.built")
    out: list[dict[str, Any]] = []
    for x in issues:
        lb = [y.get("name") for y in x.get("labels") or []]
        if rules.get("visible") is False or not before(x, area or "", np) or str(x.get("number")) in taken or built in lb \
                or x.get("number") in (c.get("held") or []) or any(y in (rules.get("never") or []) for y in lb):
            continue
        row = {"issue": x.get("number"), "title": (x.get("title") or "")[:200], "section": section(x.get("body")),
               "since": x.get("createdAt")}
        if isinstance(x.get("key"), str) and x["key"]:
            row["issueKey"] = x["key"]
        elif isnum(x.get("number")) and x["number"] > 0:
            row["issueKey"] = f"#{x.get('number')}"
        if "url" in x:
            row["issueUrl"] = x["url"] if isinstance(x.get("url"), str) and x["url"] else None
        out.append(row)
    return sorted(out, key=lambda o: o["issue"])


def lab(f, k):
    try:
        return f.get(k)
    except PackError:
        return None


def cycles(r, issues):
    """cycles($cards): every set of open issues that wait on each other, lowest first in each."""
    g = graph(r, issues)
    reach = {}
    for k in sorted(g):
        seen, todo = [], list(g.get(k) or [])
        while todo:
            y, todo = todo[0], todo[1:]
            if y not in seen:
                seen.append(y)
                todo += g.get(str(y)) or []
        reach[k] = seen
    out = []
    for k, v in reach.items():
        n = int(k)
        if n in v:
            cyc = sorted((m for m in v if n in (reach.get(str(m)) or [])), key=lambda m: (isinstance(m, str), m))
            if cyc not in out:
                out.append(cyc)
    return sorted(out, key=lambda c: [(isinstance(m, str), m) for m in c])


def opens(r):
    """wt: each open card's process, as its last worktree line names it: (card, pid, started)."""
    out = []
    for ls in health.bycard(r):
        if any(x.get("step") in ("landed", "closed", "blocked") for x in ls):
            continue
        w = [x for x in ls if x.get("step") == "worktree" and isnum(x.get("pid"))]
        if w:
            out.append((w[-1].get("card"), int(w[-1]["pid"]), w[-1].get("started") or ""))
    return out


def stopsince(f, ls, now):
    """stopsince(): each stopped process "<pid> TAB <card> TAB <epoch>", dated from its first reading as stopped, with
    STATE.stopped kept for the next reading."""
    p = f.state + ".stopped"
    if not ls:
        try:
            writeatomic(p, "")
        except OSError:
            pass
        return ""
    t = {}
    for y in (readtext(p) or "").split("\n"):
        a = y.split("\t")
        if len(a) >= 3:
            t[a[0] + "\t" + a[1]] = a[2]
    kept, out = [], []
    for pid, start, card in ls:
        k = f"{pid}\t{start}"
        t.setdefault(k, str(now))
        if k not in kept:
            kept.append(k)
        out.append(f"{pid}\t{card}\t{t[k]}")
    try:
        writeatomic(p, "".join(f"{k}\t{t[k]}\n" for k in kept))
    except OSError:
        out = [f"{pid}\t{card}\t{now}" for pid, start, card in ls]
    return "\n".join(out) + "\n"


def stoppednow(f, wt, loop, sy, now):
    en = None
    if loop and isinstance(sy, dict) and isinstance(sy.get("pid"), int) and procs.alive(sy["pid"], sy.get("started")) \
            and procs.stopped(sy["pid"]):
        en = (sy["pid"], sy.get("started"))
    ls = [(en[0], en[1], "")] if en else []
    for k, p, t in wt:
        if not procs.alive(p, t):
            continue
        if en:
            ls.append((en[0], en[1], k))
        if procs.stopped(p):
            ls.append((p, t, k))
    text = stopsince(f, ls, now)
    if not text:
        return {"engine": None, "cards": {}}
    st = health.stopped(text, str(en[0]) if en else "", {})
    pids = sorted({p for p in [(st["engine"] or {}).get("pid")] + [q for c in st["cards"].values()
                                                                    for q in (c.get("pid"), (c.get("own") or {}).get("pid"))]
                   if isinstance(p, int)})
    return health.stopped(text, str(en[0]) if en else "", {str(p): procs.stoppedtree(p) for p in pids})


def jsonfile(path, keep):
    v = readjson(path)
    return keep(v) if isinstance(v, dict) else None


class Machine:
    """What health reads of the loop, the machine and GitHub."""

    def __init__(self, f, c, guard, spent, now):
        self.loop = healthin.loopruns(f)
        self.says = healthin.says(f) if self.loop else None
        procs.snaphook(f, "health")
        self.free = procs.dfk(f.cards)
        # The all-projects limit, read at most once: it runs `conveyor.sh state-dir` for each other project.
        mday = functools.cache(lambda: healthin.machinedaywhy(f, spent))
        st = healthin.statenow(f, c, guard, self.free, spent, mday)
        why = "" if isinstance(c, dict) else f"{f.path('CONTROL')} is not a whole control record; nothing is picked while it stands"
        if st == "paused":
            why = c.get("signin") or ""
        elif st == "paused by daily limit":
            why = healthin.daywhy(c, spent(), now) or ""
        elif st == "paused by all-projects daily limit":
            why = mday() or ""
        elif st == "running":
            why = healthin.ghwait(f) or ""
        sy = self.says or {}
        if self.loop and st == "running" and not why and sy.get("state") == "running":
            why = sy.get("reason") or ""
        if self.loop and sy.get("state") == "control record unreadable" and isinstance(sy.get("pid"), int) and _alive(sy["pid"]):
            st, why = "control record unreadable", sy.get("reason") or ""
        self.state, self.why = st, why
        # The state a record of mode run gives, by the same checks (the Board's line for a Run the host took before
        # the next snapshot); None with no whole record.
        self.runst = healthin.statenow(f, {**c, "mode": "run"}, guard, self.free, spent, mday) if isinstance(c, dict) else None
        self.gsaid = healthin.guardhold(st, guard)
        self.commit = sy.get("commit") if self.loop and isinstance(sy.get("commit"), str) else None
        # The running loop is limited by --only (turnsay()'s only, lib/run.sh): it picks no fix card.
        self.only = bool(self.loop and isinstance(sy.get("only"), list) and sy["only"])
        ok = self.loop and isnum(sy.get("building")) and isnum(sy.get("waiting"))
        self.bw = {"building": sy["building"], "waiting": sy["waiting"]} if ok else {"building": None, "waiting": None}
        self.bpause = healthin.blocknow(f, c)
        self.pushing = healthin.pushing(f, now)
        self.pushlast = healthin.pushlast(f)
        if healthin.trackertype(f) == "github":
            self.gh, self.ghwhy, self.ghread = healthin.ghok(f)
            self.ghr = healthin.ghreach(f) if self.gh else None
            self.tracker_type, self.tracker_health = healthin.trackerhealth(f, (self.gh, self.ghwhy, self.ghread, self.ghr))
        else:
            self.tracker_type, self.tracker_health = healthin.trackerhealth(f)
            self.gh = bool(self.tracker_health["ok"])
            self.ghwhy = "" if self.gh else (self.tracker_health["why"] or "")
            self.ghread = self.tracker_health["readAt"]
            self.ghr = self.tracker_health["reached"]
        rm = readjson(f.path("ROOMF")) if self.loop else None
        self.room = rm if isinstance(rm, dict) and isnum(rm.get("issue")) and isinstance(rm.get("reason"), str) else None
        self.mhost = healthin.mhost(f)


def _alive(pid):
    try:
        os.kill(pid, 0)
    except (OSError, OverflowError):
        return False
    return True


def cores(f, pool):
    return health.cores(pool.kept if pool else [], pool.n if pool else None, procs.reserve_why())


def gitlist(f, *args):
    return [y for y in (healthin.git(f, *args) or "").split("\n") if y]


def pushes(f, c, pl):
    """The commits ahead of the remote (or past the saved pushed commit), the refs excluded from that walk, pushLast
    and whether a configured remote has a commit to compare against."""
    remote, branch = f.o.get("remote") or lab(f, "remote") or "", f.o.get("branch") or lab(f, "defaultBranch") or ""
    # Assigned, not setdefault(): the facts' remote= and branch= are empty to read them from the pack, and an empty
    # value kept here sends the later readers (assemble.pushedto(), healthin) to refs/remotes//.
    f.o["remote"], f.o["branch"] = remote, branch
    nt = [a for a in (healthin.pushedsha(f, c), f"refs/remotes/{remote}/{branch}")
          if a and healthin.git(f, "rev-parse", "-q", "--verify", a + "^{commit}") is not None]
    has_base = bool(nt) and bool(remote) and healthin.git(f, "remote", "get-url", "--", remote) is not None
    if pl is not None and isinstance(pl.get("main"), str):
        if not has_base:
            pl = {**pl, "ahead": None}
        else:
            n = healthin.git(f, "rev-list", "--count", pl["main"], "--not", *nt)
            if n is not None and n.strip().isdigit():
                pl = {**pl, "ahead": int(n)}
    return gitlist(f, "rev-list", f"refs/heads/{branch}", "--not", *nt), nt, pl, has_base


def pushcards(f, records, push, nt):
    """A push can end at a merge or other commit with no landing of its own."""
    if push is None:
        return None
    sha = push.get("sha")
    carry = set()
    if isinstance(sha, str) and re.fullmatch("[0-9a-f]{40}|[0-9a-f]{64}", sha):
        carry.update(gitlist(f, "rev-list", sha, "--not", *(push.get("base") or nt)))
    by = {}
    for y in records:
        if y.get("step") == "landed" and y.get("sha") in carry:
            by.setdefault(y.get("card"), {"card": y.get("card"), "issue": y.get("issue")})
    return {**push, "cards": [by[q] for q in sorted(by, key=lambda q: (q is not None, q or ""))]}


def landprs(f):
    v = readjson(f.path("LANDPR"))
    if not isinstance(v, dict) or not isnum(v.get("number")):
        return None, None
    car = v.get("carried") if isinstance(v.get("carried"), list) else []
    lp = {"number": v["number"], "url": v.get("url"), "merge": v.get("merge"), "carried": car} \
        if v.get("merged") is None and v.get("closed") is None else None
    lm = {"number": v["number"], "merged": v.get("merged"), "carried": car} if v.get("merged") is not None else None
    return lp, lm


def quarantined(f):
    from .issues import docs
    t = readtext(f.path("QUARANTINE")) or ""
    try:
        vs = docs(t)
    except ValueError:
        return []
    return [{"line": v.get("line"), "field": v.get("field"), "time": v.get("time")} for v in vs if isinstance(v, dict)]


def dayends(now):
    """health's dayEnds: this host's next local midnight after now, as an ISO time. The daily limits count the spend of
    the local day (dayfile(), healthin.py), so their pause in health.state holds only until then; a reader on another
    host (the Foreman over SSH) compares its own clock with this, not its own local date."""
    d = datetime.date.fromtimestamp(now) + datetime.timedelta(days=1)
    return todate(localmidnight(d))


def unknown(k):
    u = getattr(k, "unknown", None)
    if not u or not u.get("count"):
        return None
    n, t = u["count"], u["newest"]
    return {"count": n, "newest": t, "line": f"{n} card records have fields or steps this engine does not know (newest {t}): "
                                              "a newer engine wrote them; this engine skips them"}


def pushwait(f):
    v = readjson(os.path.join(f.st, "pushwait"))
    return v if isinstance(v, dict) and isinstance(v.get("at"), str) and fromdate_or(v["at"]) is not None else None


def slowpush(f, p, red, r, old, ctx, now):
    """pushSlow (health.pushslow()), with what works on each of its failed files; git is read only for a slow push."""
    slow = health.pushslow(p, f.tun("pushSlowMin"), now)
    if slow is None or not slow["failed"]:
        return slow

    def after(*spec):
        out = healthin.git(f, "rev-list", f"{p['sha']}..refs/heads/{f.o['branch']}", "--", *spec)
        return None if out is None else out.split()

    def specs(x):
        # The file, the files its main-red case names (checkheld() reads them too) and those the push record links to it.
        named = [q for e in health.redof(x, red) for q in e.get("paths", [])]
        return [f":(top,literal){q}" for q in (x, *named)] + ((p["files"].get("links") or {}).get(x) or [])
    past = after()
    return {**slow, "failed": [health.pushfixing(x, after(*specs(x)), past, red, r, old, ctx) for x in slow["failed"]]}


def latehold(f, c):
    """Whether the owed push is held by the owner (the rule Push when a card lands is off), by a release run, or by the
    rule Push after a combined test run (its run is not due, or a check of its last run failed). c: the control record."""
    rules = c.get("rules") if isinstance(c, dict) else None
    rules = rules if isinstance(rules, dict) else {}
    held = (pushwait(f) or {}).get("held")
    return rules.get("push") is False or relheld(f) or (
        rules.get("pushbatch") is True and held is not None and held in (f.o.get("pushbatchwait"), f.o.get("pushbatchfix")))


def latepush(f, c, p, un, red, r, old, ctx, now):
    """health's pushSlow and pushLate, of a snapshot's build and of a kept snapshot's push read now (acts.endedrows())."""
    late = health.pushlate(r, un, f.tun("pushWaitMin"), now)
    return {"pushSlow": slowpush(f, p, red, r, old, ctx, now), "pushLate": None if late is None or latehold(f, c) else late}


def tunables(f):
    t = {k: f.tun(k) for k in ("stuck", "sessionStuck", "caseStuck", "waitLimitMin", "poll", "idle")}
    return {"stuck": t["stuck"], "sstuck": t["sessionStuck"], "casestuck": t["caseStuck"], "waitlimit": t["waitLimitMin"],
            "turn": max(t["poll"] or 0, t["idle"] or 0)}


def aliveshut(cards_raw, want):
    """Of the cards in want (stuck or longWait cards with a live own process), those `conveyor.sh shut` ends
    (aliveshut(), lib/aliveshut.sh: stuckstep() and shutends() in acts.py)."""
    if not want:
        return set()
    by = {}
    for obj in records.loads(cards_raw):
        c = obj.get("card")
        if c in want:
            by.setdefault(c, []).append(obj)
    return {c for c, ls in by.items() if (s := acts.stuckstep(c, ls)) is not None and acts.shutends(c, s, ls)}


def queue_error(path, now, limit=None):
    try:
        waiting = not os.path.exists(path)
        saved = os.path.getmtime(path + ".waiting" if waiting else path)
        if now - saved < 600:
            return None
        last = "The reader has not saved its first queue." if waiting else f"Last queue read at {todate(saved)}."
        try:
            with open(path + ".err", encoding="utf-8", errors="replace") as stream:
                error = stream.read().strip()
        except FileNotFoundError:
            error = ""
        reason = " ".join(filter(None, (error, limit)))
        return last + " " + (reason or "The issue reader reported no error.")
    except FileNotFoundError:
        return None
    except OSError as exc:
        return f"Cannot read the queue status. {exc}"


def posterror(st):
    """The worker cannot report its own SIGKILL. Check its process until the next landing."""
    path = os.path.join(st, "postcheck")
    error = readtext(path + ".error")
    running = readtext(path + ".running")
    if running and not error:
        pid, _, started = running.strip().partition(" ")
        if not pid.isdecimal() or not procs.alive(int(pid), started):
            return "The previous run stopped before it finished."
    return error


def health_(f, k, c, issues, host, files, pool):
    """health: the record, and the loop's own record (loop.json) its counts are from, None with no loop or none that
    reads. files: the cards folder's {live, proof, testout}; k the copy; host the hostcli.Host."""
    r, old = recs(f, k)
    wt = opens(r)
    gone, own = [], {}
    for x, p, t in wt:
        if procs.alive(p, t):
            own[x] = p
        else:
            gone.append(x)
    cyc = bf = None
    if issues is not None:
        cyc, bf = cycles(r, issues), befores(f, issues, r, c)
    any_guard = isinstance(c, dict) and any(c.get(k) is not None for k in ("guard", "guard5h", "codexGuard", "codexGuard5h"))
    any_pool = isinstance(c, dict) and isinstance(c.get("accountOrder"), dict) and any(
        isinstance(c["accountOrder"].get(k), list) and c["accountOrder"][k] for k in ("claude", "codex"))
    guard = hostcli.guardread(host, ask=True) if (any_guard or any_pool) else None
    now = f.clock()
    m = Machine(f, c, guard, k.daily, now)
    n = int(f.now) if re.fullmatch("[0-9]+", f.now or "") else int(now)
    st = stoppednow(f, wt, m.loop, m.says, n)
    ahead, nt, pl, has_base = pushes(f, c, m.pushlast)
    if not f.github:
        healthin.prsync(f, c)
    lp, lm = landprs(f)
    return body(f, k, c, r, old, dict(locals())), m.says


def body(f, k, c, r, old, v):
    m, now = v["m"], v["now"]
    t = tunables(f)
    _, yes, lintyes = f.names()
    lv = v["files"]
    cs = stuck.opencards(r, lv["live"], lv["proof"], lv["testout"])
    x = stuck.Ctx(cs, old, lv["live"], v["gone"], m.loop, v["st"], t, now, shutstarts(f))
    un = health.unpushed(r, set(v["ahead"]))
    fail = health.fails(r, un)
    pu = pushcards(f, r, m.pushing, v["nt"])
    sk = stuck.stuck(x)
    lw = stuck.waitlong(x, sk)
    own = v["own"]
    shut = aliveshut(k.cards, {y["card"] for y in sk + lw if y.get("card") in own})
    sk, lw = stuck.withalive(sk, own, shut), stuck.withalive(lw, own, shut)
    lp_ = health.lineparts(r, old, set(v["ahead"]), now, c, yes, lintyes, shutstarts(f),
                           readjson(os.path.join(f.st, "testactions", "cards.json")))
    rd = v["guard"] or {}
    short = c.get("guard5h") if isinstance(c, dict) else None
    cx_g = c.get("codexGuard") if isinstance(c, dict) else None
    cx_short = c.get("codexGuard5h") if isinstance(c, dict) else None
    g = rd.get("threshold") or (next((x for x in (c.get("guard"), short, cx_g, cx_short) if x is not None), None) if isinstance(c, dict) else None)
    try:
        tr = f.get("test.report")
    except PackError:
        tr = None
    mh = jsonfile(os.path.join(f.st, "machinehold.json"), lambda y: {q: y.get(q) for q in ("since", "card", "sha", "controls", "cases")})
    red = k.redpush or []
    ctx = {"loop": m.loop, "state": m.state, "ctl": c, "only": m.only, "recheck": fixrecheck(f), "starts": shutstarts(f)}
    error = health.pusherror(r, old, set(v["ahead"]), red, ctx)
    out = {"time": todate(now), "dayEnds": dayends(now), "repo": f.repo, "loop": m.loop, "room": m.room, "machine": m.mhost, "cores": cores(f, v["pool"]),
           "commit": m.commit, "state": m.state, "reason": m.why or None, "runState": m.runst, "nowMax": f.nowmax,
           "only": m.says["only"] if m.only else None,
           "others": (m.says or {}).get("others") or [],
           "guard": {"at": g, "reading": rd.get("pct"), "readAt": rd.get("time"),
                     "missing": rd.get("state") != "no-subscription" and g is not None and "pct" not in rd,
                     "account": rd.get("account"), "cli": rd.get("cli"), "window": rd.get("window"), "resetsAt": rd.get("resetsAt"),
                     "fiveHourAt": short, "fiveHourReading": rd.get("fiveHourReading"), "fiveHourResetsAt": rd.get("fiveHourResetsAt"),
                     "codexAt": cx_g, "codexFiveHourAt": cx_short,
                     "accounts": hostcli.guardaccts(v["host"]),
                     "state": rd.get("state"), "fiveHourAvailable": rd.get("fiveHourAvailable", False), "said": m.gsaid or None},
           "start": c.get("start") if isinstance(c, dict) else None, "newest": r[-1].get("time") if r else None,
           "blocked": lp_["blocked"], "waiting": lp_["waiting"], "asks": stuck.asks(cs), "stuck": sk, "longWait": lw,
           "engineStopped": v["st"]["engine"], "waitingOnCard": stuck.waitingoncard(x), "unpushed": lp_["unpushed"],
           "pushError": pushcards(f, r, error, v["nt"]),
           "pushFailingSince": lp_["pushFailingSince"], "pushFails": lp_["pushFails"],
           "ahead": len(v["ahead"]) if v["has_base"] else None,
           "pushing": None if pu is None else {**{q: y for q, y in pu.items() if q != "base"}, "ahead": len(v["ahead"]) if v["has_base"] else None},
           **latepush(f, c, m.pushing, un, red, r, old, ctx, now),
           "pushLast": v["pl"],
           "pushWaits": stuck.pushwaits(pushwait(f), un, fail, m.loop, c, pu, t["turn"], now),
           "pushFlaky": lp_["pushFlaky"], "gh": m.gh, "ghReached": m.ghr, "ghWhy": None if m.gh else m.ghwhy, "ghRead": m.ghread,
           "diskFreeKb": m.free, "builderCap": healthin.capnow(f, c), "building": m.bw["building"], "waitingCount": m.bw["waiting"]}
    force = hostcli.inforce(v["host"])
    mc, mv = healthin.machineinfo(f)
    out.update({"models": force["models"], "efforts": force["efforts"], "cycles": v["cyc"], "before": v["bf"],
                "homes": hostcli.homes(v["host"]), "refused": lp_["refused"], "untimed": lp_["untimed"], "split": lp_["split"],
                "unchecked": lp_["unchecked"], "report": tr, "routes": hostcli.routesnow(f), "quarantined": quarantined(f),
                "unknownRecords": unknown(k), "serviceOld": healthin.machinerefuses(f), "machineCommit": mc, "machineVersion": mv,
                "machineUpdate": f.o.get("machineupdate"), "postCheckError": posterror(f.st),
                "machineHold": mh, "blockPause": m.bpause or None, "snapshotBuildP95": times_p95(f.st),
                "landingPr": health.landingpr(r, v["lp"]),
                "landingMerged": None if v["lm"] is None else health.landingmerged(
                    r + (healthlines(k.oldpushed) if k.oldpushed else []), v["lm"]),
                "remoteCi": remoteci.withcards(healthin.remoteci(f, c), r),
                "githubJobs": healthin.githubjobs(f, r + old, now),
                "trackerType": m.tracker_type, "trackerHealth": m.tracker_health})
    if waits := dispatch.latest(os.path.join(f.st, "dispatch.jsonl")):
        out["dispatch"] = waits
    if error := readtext(os.path.join(f.st, "record.error")):
        out["recordError"] = error
    if error := daycost.outside_error(f.st):
        out["outsideCostError"] = error
    if m.loop and (error := queue_error(f.path("ISSUES"), now, healthin.ghwait(f))):
        out["queueError"] = error
    restart = (m.says or {}).get("restart")
    if isinstance(restart, dict) and isnum(restart.get("since")) and now - restart["since"] > 900:
        out["restartWait"] = restart["reason"]
    health.pushtitles(out, r, old)
    res = timesadd(f, health.withnames(out, health.names(r, old)))
    res["remoteCiNeeds"] = remoteci.cirepair_needs(f, c)
    return res
