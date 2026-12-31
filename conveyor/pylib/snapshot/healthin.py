# SPDX-License-Identifier: Apache-2.0
"""What health reads beside the card lines (health(), lib/views.sh): the loop's state (state(), daywhy(), machinedaywhy(), ghwait(),
guardhold(), blocknow(), lib/control.sh, lib/records.sh, lib/ghlimit.sh, lib/blockrun.sh), whether the loop runs and
what it said (SAYS), the push in progress and the last push (PUSHING, PUSHLAST), GitHub's sign-in (ghok(), ghreach(),
lib/issues.sh), the host's cap (mhost(), lib/pick.sh), another engine's refusal of the pack (machinerefuses(),
lib/install.sh), the last push that worked (pushed(), lib/push.sh) and the landing pull request's sync (prsync())."""
import fcntl
import importlib.util
import os
import re
import sqlite3
import subprocess
import sys
import time
import types

from .. import daycost, summaries, views
from ..control.checks import quietok, utc
from ..tracker import get_tracker
from ..tracker.base import TrackerError
from . import issues, procs, records
from .facts import Facts, PackError, readjson, readtext, writeatomic
from .issues import _gh_auth, trackertype
from .jqv import floor, fromdate_or, isnum, loads, tostring

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
_DL = None


def dashboard(f):
    """The price script (.claude/scripts/dashboard_limit.py), loaded once."""
    global _DL
    if _DL is None:
        p = os.path.join(os.path.dirname(f.code), ".claude", "scripts", "dashboard_limit.py")
        if os.path.dirname(p) not in sys.path:
            sys.path.append(os.path.dirname(p))
        spec = importlib.util.spec_from_file_location("conveyor_dashboard_limit", p)
        if spec is None or spec.loader is None:
            raise OSError(f"{p} does not load")
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
        _DL = m
    return _DL


def path(f, name):
    return os.path.join(f.st, name)


def capnow(f, c):
    """capnow(): the control record's cap, CAP0 when it has none; None when the record is no object."""
    if not isinstance(c, dict):
        return None
    v = c.get("cap")
    return v if v is not None and v is not False else f.cap0


def prices(f):
    try:
        p = f.get("prices")
    except PackError:
        return {}
    return p if p is not None and p != "" else {}


def dayspent(f, lines):
    """dayspent(): today's spend of the project's steps, local ledgers and outside-cost.json; None on read error."""
    try:
        ls = views.records("".join(x + "\n" for x in lines).encode("utf-8"))
        dash, ps = dashboard(f), prices(f)
        with summaries.PRICE_LOCK:
            w = dash.work_cost({"steps": views.day(ls, f.repo, f.now or ""), "live": None, "prices": ps})
    except (OSError, ValueError, TypeError, AttributeError):
        return None
    u = w.get("usd") if isinstance(w, dict) else None
    start, end = daycost.day_bounds(f.clock())
    return daycost.total(f.st, (u if isnum(u) else 0) + 0, w.get("unpriced") if isnum(w.get("unpriced")) else None,
                         start, end, ps, dash)


def usd(x):
    return daycost.usd(x)


def daywhy(c, spent, now=None):
    """daywhy(): why the daily dollar limit pauses the loop, None when it does not."""
    d = ((c or {}).get("rules") or {}).get("dayusd") if isinstance(c, dict) and isinstance(c.get("rules"), dict) else None
    return daycost.daywhy(d, spent, now)


HOSTREPO = re.compile(r"[A-Za-z0-9._-]+")


def hostrecords(h, f):
    """projects() (lib/machine.sh): [(repo, main)] of the host file h's records, the project alone when it names none;
    None when they are not understood."""
    rs = h.get("records") if isinstance(h, dict) else None
    if rs is None or rs is False:
        rs = [{"repo": f.repo, "main": f.main}]
    if not isinstance(h, dict) or not isinstance(rs, list) or not all(
            isinstance(r, dict) and isinstance(r.get("repo"), str) and HOSTREPO.fullmatch(r["repo"])
            and isinstance(r.get("main"), str) and r["main"].startswith("/") and r.get("engine") in (None, "checkout")
            for r in rs) or len({r["repo"] for r in rs}) != len(rs):
        return None
    return [(r["repo"], r["main"]) for r in rs]


def sameplace(a, b):
    return a == b or (os.path.isdir(a) and os.path.isdir(b) and os.path.realpath(a) == os.path.realpath(b))


def dayfile(st, n):
    """The spend dict of <st>/cards.jsonl.day, None when stale (>15 min), invalid, or from before today's midnight."""
    p = os.path.join(st, "cards.jsonl.day")
    try:
        t = int(os.stat(p).st_mtime)
        v = loads(readtext(p) or "")
    except (OSError, ValueError):
        return None
    if n - t > 900 or time.strftime("%F", time.localtime(t)) != time.strftime("%F", time.localtime(n)):
        return None
    return v if isinstance(v, dict) and isnum(v.get("usd")) and v["usd"] >= 0 else None


def otherspent(f, repo, m, st):
    """dayspent() of another record of the host file: its own lines, priced with its own pack; None when it cannot be
    read."""
    if not os.path.isdir(st):
        return None
    try:
        c, r = records.ask(st, [("lines", ["cards"]), ("lines", ["retried"])])
    except (sqlite3.Error, OSError, ValueError):
        return None
    return dayspent(Facts.for_project(st, m, repo, f.host, f.now, f.binpath), c + r)


class _NeedOwn(Exception):
    """Raised by the CLI when this project's own fresh spend must come from bash dayspent()."""


def _record_state(f, m, bash):
    if sameplace(m, f.main):
        return f.st
    env = {k: v for k, v in os.environ.items() if k != "CONVEYOR_CARDS"}
    env.update(CONVEYOR_MAIN=m, PATH=f.binpath)
    p = _run([bash, os.path.join(f.code, "conveyor.sh"), "state-dir"], 60, env=env)
    return p.stdout.rstrip("\n") if p is not None and p.returncode == 0 else ""


def _record_spend(f, r, m, n, bash, own_day, get_own):
    st = _record_state(f, m, bash)
    if not st:
        return None
    s = own_day if st == f.st else dayfile(st, n)
    return s if s is not None else (get_own() if st == f.st else otherspent(f, r, m, st))


def _sum_projects(f, rs, n, bash, spent):
    own_day = dayfile(f.st, n) if f.st else None
    own_val = []

    def get_own():
        if not own_val:
            own_val.append(spent())
        return own_val[0]

    if f.st and own_day is None and any(sameplace(m, f.main) for _, m in rs):
        get_own()
    total, spends, misses = 0, [], []
    for r, m in rs:
        s = _record_spend(f, r, m, n, bash, own_day, get_own)
        if not isinstance(s, dict) or not isnum(s.get("usd")):
            misses.append(r)
        else:
            total += s["usd"]
            spends.append(s)
    return total, spends, misses


def machinedaywhy(f, spent, on_bad=None, on_miss=None, bash="bash"):
    """machinedaywhy() (lib/records.sh): why the all-projects daily limit (the host file's dayUsd) pauses the loop,
    None when it does not. Unreadable records count as $0."""
    if nohost(f):
        return None
    h = procs.hostjson(f)
    d = h.get("dayUsd") if isinstance(h, dict) else None
    if isinstance(d, bool) or not isinstance(d, (int, float)) or d <= 0:
        return None
    rs = hostrecords(h, f)
    if rs is None:
        if on_bad is not None:
            on_bad(f.host)
        return None
    n = f.clock()
    total, spends, misses = _sum_projects(f, rs, n, bash, spent)
    if on_miss is not None:
        for r in misses:
            on_miss(r)
    return daycost.machinedaywhy(d, total, daycost.merge_parts(spends), daycost.oldest_stale_read(spends, n), n)


def statenow(f, c, pct, free, spent, mday=None):
    """state(): the loop's state of the control record c, the guard's reading pct and the free KB; spent() gives
    today's spend when the daily limit asks for it. A loop that would run is "paused by all-projects daily limit"
    when machinedaywhy() says so, or mday(), its result read once for a caller that also needs the reason."""
    s = statefirst(f, c, pct, free, spent)
    if s != "running":
        return s
    return "paused by all-projects daily limit" if (mday() if mday else machinedaywhy(f, spent)) else s


def quietuntil(f, c):
    """The UTC end HH:MM when c.rules.quiet holds f's UTC clock, else None."""
    return quietend(c, lambda: f.clockstr()[11:16])


def quietend(c, clock):
    r = c.get("rules") if isinstance(c, dict) else None
    q = r.get("quiet") if isinstance(r, dict) else None
    if not isinstance(q, str) or not quietok(q):
        return None
    start, end = q.split("-", 1)
    hm = clock()
    active = (start <= hm < end) if start < end else (hm >= start or hm < end)
    return end if active else None


def statefirst(f, c, pct, free, spent):
    """statenow() before the all-projects daily limit."""
    try:
        fl = f.get("tunables.minFreeDiskGb")
    except PackError:
        fl = None
    fl = fl if isnum(fl) and fl >= 0 else 3
    if not isinstance(c, dict):
        return "control record unreadable"
    if c.get("mode") == "pause":
        return "paused"
    if c.get("mode") == "stop":
        return "stopped"
    threshold = c.get("guard")
    if isinstance(pct, dict):
        cli, win = pct.get("cli"), pct.get("window")
        wk_k, fv_k = ("codexGuard", "codexGuard5h") if cli == "codex" else ("guard", "guard5h")
        wt, ft = c.get(wk_k), (c[fv_k] if fv_k in c else (pct.get("threshold") if win == "five_hour" else None))
        wk = pct.get("weeklyReading") if win == "five_hour" else pct.get("pct")
        fv = pct.get("fiveHourReading") if isnum(pct.get("fiveHourReading")) else (pct.get("pct") if win == "five_hour" else None)
        if (wt is not None and isnum(wk) and wk >= wt) or (ft is not None and isnum(fv) and fv >= ft):
            return "paused by guard"
    elif threshold is not None and isnum(pct) and pct >= threshold:
        return "paused by guard"
    if free is not None and free < fl * 1048576:
        return f"paused: free disk {tostring(floor(free * 10 / 1048576) / 10)} GB under the {tostring(fl)} GB floor"
    qu = quietuntil(f, c)
    if qu:
        return f"paused by quiet hours (until {qu} UTC)"
    du = (c.get("rules") or {}).get("dayusd") if isinstance(c.get("rules"), dict) else None
    if isnum(du) and du > 0:
        return "paused by daily limit" if daywhy(c, spent()) else "running"
    return "running"


def _day_spend(cost):
    ds = cost.get("daySpent") if isinstance(cost, dict) else None
    if isinstance(ds, dict) and isnum(ds.get("usd")):
        return ds
    exact = cost.get("todayExact") if isinstance(cost, dict) else None
    return {"usd": exact} if isnum(exact) else None


def _modereason(st, old_state, old_h, ctl, today, signin=None, now=None):
    if st == "paused":
        return signin or None
    if st == "paused by daily limit":
        return daywhy(ctl, today, now) or (old_h.get("reason") if old_state == "paused by daily limit" else None) or None
    if st == "paused by all-projects daily limit":
        return old_h.get("reason") if old_state == "paused by all-projects daily limit" else None
    if st == "running" and old_state == "running":
        return old_h.get("reason")
    return None


def _guardpct(h):
    g = h.get("guard")
    if not isinstance(g, dict):
        return None
    cli = g.get("cli") or ("codex" if str(g.get("account") or "").startswith("codex:") else "claude")
    if g.get("window") == "five_hour" or cli == "codex":
        fv = g.get("fiveHourReading") if isnum(g.get("fiveHourReading")) else (g.get("reading") if g.get("window") == "five_hour" else None)
        return {"cli": cli, "window": g.get("window"), "pct": g.get("reading"), "fiveHourReading": fv,
                **({"threshold": g.get("at")} if g.get("window") == "five_hour" else {})}
    return g.get("reading")


def refreshmode(f, snap, live):
    """Apply live control mode, pauseUntil, and guard onto a finished snapshot without changing held, pinned, or other
    control fields; recompute health.state and health.reason via statefirst() from values in snap, using live signin
    for a paused reason when present (falling back to snap control.signin), plus f.get (e.g. tunables.minFreeDiskGb)
    and f.clockstr when health.time is missing. Returns snap unchanged when snap, live, control, or health cannot be
    read, or when health.state is control record unreadable."""
    if not isinstance(snap, dict) or not isinstance(live, dict):
        return snap
    old_ctl, old_h = snap.get("control"), snap.get("health")
    if not isinstance(old_ctl, dict) or not isinstance(old_h, dict) or old_h.get("state") == "control record unreadable":
        return snap
    old_state = old_h.get("state")
    ctl = {**old_ctl, **{k: live[k] for k in ("mode", "pauseUntil", "guard") if k in live},
           **{k: live[k] for k in ("codexGuard", "codexGuard5h") if k in live and (k in old_ctl or live[k] is not None)}}
    today = _day_spend(snap.get("cost"))
    at = old_h.get("time")
    sf = types.SimpleNamespace(get=f.get, clockstr=lambda: at) if isinstance(at, str) and len(at) >= 16 else f
    st = statefirst(sf, ctl, _guardpct(old_h), old_h.get("diskFreeKb"), lambda: today)
    if st == "running":
        for prev in (old_state, old_h.get("runState")):
            if prev == "paused by all-projects daily limit" or (prev == "paused by daily limit" and today is None):
                st = prev
                break
    signin = live["signin"] if "signin" in live else ctl.get("signin")
    at_ts = fromdate_or(at) if isinstance(at, str) else None
    return {**snap, "control": ctl, "health": {**old_h, "state": st,
                                                 "reason": _modereason(st, old_state, old_h, ctl, today, signin, at_ts)}}


def _same_mode(old, new):
    """Whether the 5 fields refreshmode() updates match between old and new snapshots."""
    oc, nc = old["control"], new["control"]
    oh, nh = old["health"], new["health"]
    return (all((k in oc) == (k in nc) and oc.get(k) == nc.get(k) for k in ("mode", "pauseUntil", "guard", "codexGuard", "codexGuard5h"))
            and all((k in oh) == (k in nh) and oh.get(k) == nh.get(k) for k in ("state", "reason")))


def refreshmode_file(f, kept, ctl_path, defaults_path, ctlfacts, target=None):
    """Apply live control mode, pauseUntil, and guard onto snapshot.json (kept) under snapshot.json.pub.lock
    (held only for the rename/refresh, never for a snapshot build, so a running build never blocks or drops a
    mode change). When target is given (snapkeep() publishing a staged file while it already holds
    snapshot.json.pub.lock), patches target in place preserving its mtime. For kept, steps mtime by +1 ms from
    the prior file time so staleness checks keep the build-start time while the live feed sees a new file.
    Returns True when updated; False (leaving the file unchanged) when missing, unreadable, or unchanged."""
    from .. import locks
    from . import control as readcontrol
    from .jqv import enc

    def _patch():
        path = kept if target is None else target
        try:
            ctl_st = os.stat(ctl_path)
        except OSError:
            return False
        if ctl_st.st_size <= 0:
            return False
        live = readcontrol(ctl_path, defaults_path, ctlfacts)
        if not isinstance(live, dict):
            return False
        try:
            old_st = os.stat(path)
            with open(path, encoding="utf-8") as fh:
                snap = loads(fh.read())
        except (OSError, ValueError):
            return False
        updated = refreshmode(f, snap, live)
        if updated is snap or _same_mode(snap, updated):
            return False
        mtime_ns = old_st.st_mtime_ns + (1_000_000 if target is None else 0)
        return writeatomic(path, enc(updated) + "\n", mtime_ns=mtime_ns)

    try:
        if target is not None:
            return _patch()
        with locks.held(kept + ".pub.lock"):
            return _patch()
    except OSError:
        return False


def _ghlimit_until(f):
    """Active ISO reset time from GHLIMIT, or None when absent, expired, or unreadable."""
    if not isinstance(getattr(f, "st", None), str) or not f.st:
        return None
    p = path(f, "ghlimit")
    if not isinstance(p, str) or not p or not os.path.exists(p):
        return None
    v = readjson(p)
    u = v.get("until") if isinstance(v, dict) and list(v) == ["until"] else None
    t = fromdate_or(u) if isinstance(u, str) else None
    if t is None or t <= time.time():
        return None
    return u


def ghwait(f):
    """ghwait(): GitHub's limit is used up until a time to come; None when it is not (or GHLIMIT does not read)."""
    u = _ghlimit_until(f)
    if u is None:
        return None
    return f"GitHub's limit for this account is used up; picking again at {u}"


def guardhold(st, row):
    if st != "paused by guard":
        return ""
    g, p = tostring(row["threshold"]), tostring(row["pct"])
    is_cx = row.get("cli") == "codex" or str(row.get("account") or "").startswith("codex:")
    reset = f" ({row['window']} resets at {row['resetsAt']})" if row.get("resetsAt") else ""
    if row.get("window") == "five_hour":
        cmd = "codex-guard-5h" if is_cx else "guard-5h"
        return (f"picks held by the usage guard: {p}% of {g}%; picks resume when the five-hour reading falls under {g}% "
                f"or you turn off the guard (conveyor.sh control {cmd} off){reset}")
    hint = "conveyor.sh control codex-guard" if is_cx else "conveyor.sh control guard, or Pause at the weekly Claude limit in Rules"
    return (f"picks held by the usage guard: {p}% of {g}%; picks resume when the weekly reading falls under {g}%, or the "
            f"guard is set above {p}% or turned off ({hint}){reset}")


def blocknow(f, c):
    """blocknow(): the pause of the picks after cards blocked in a row, "" for none."""
    k = ((c or {}).get("rules") or {}).get("blockrun") if isinstance(c, dict) and isinstance(c.get("rules"), dict) else None
    k = int(k) if isnum(k) and k >= 0 and k == k // 1 else 0
    if k <= 0:
        return ""
    p = path(f, "blockrun.json")
    b = []
    if os.path.exists(p):
        b = readjson(p)
        if not (isinstance(b, list) and all(isinstance(x, dict) and isinstance(x.get("card"), str)
                                            and (isnum(x.get("show")) or isinstance(x.get("show"), str)) for x in b)):
            return f"the count of the cards blocked in a row does not read ({p})"
    if len(b) < k:
        return ""
    return f"{len(b)} cards in a row blocked: " + ", ".join(f"#{tostring(x['show'])}" if isnum(x["show"]) else x["show"] for x in b)


def nohost(f):
    up = f.host
    while not os.path.lexists(up):
        up = (up.rsplit("/", 1)[0] or "/") if "/" in up else "."
    return up != f.host and os.path.isdir(up) and os.access(up, os.X_OK)


def mhost(f):
    """mhost(): the host's cap, pause, and timed pause end, {unread: true} when the host file does not read; None with neither."""
    if nohost(f):
        return None
    h = procs.hostjson(f)
    if not isinstance(h, dict):
        return {"unread": True}
    cap = h.get("cap")
    paused = h.get("mode") == "pause"
    pu = h.get("pauseUntil") if paused else None
    o = {"cap": int(cap // 1) if isnum(cap) and cap >= 1 else None, "paused": paused}
    if isinstance(pu, str) and utc(pu):
        o["pauseUntil"] = pu
    return o if o["cap"] is not None or o["paused"] else None


def _run(args, timeout, cwd=None, env=None):
    try:
        return subprocess.run(args, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=timeout, cwd=cwd,
                              env=env, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None


def ghok(f):
    """ghok(): (signed in, why not, ghRead: the time of the GitHub read it is from)."""
    if f.github and os.path.exists(os.path.join(f.github, "gh")):
        rd = str(os.stat(os.path.join(f.github, "gh")).st_mtime_ns)
        if (readtext(os.path.join(f.github, "gh")) or "").rstrip("\n") == "true":
            return True, "", rd
        # Its trailing newlines dropped, as the $(…) of ghok() (lib/issues.sh) drops them.
        w = (readtext(os.path.join(f.github, "ghwhy")) or "")[:300].rstrip("\n")
        return False, w or "the GitHub folder says signed out, with no reason", rd
    rd = str(int(time.time() * 1e6))
    host, auth_ref = _gh_auth(f)
    from ..forge import github as forge_github

    try:
        target_host = forge_github.resolve_host(host or None, os.environ)
    except (TypeError, ValueError) as e:
        return False, str(e).replace("\n", " ")[:300], rd
    ok, detail = forge_github.auth_check_local(host=target_host, auth_ref=auth_ref, repo_root=f.main, timeout=20)
    return ok, detail.replace("\n", " ")[:300], rd


def ghreach(f):
    if f.github:
        return (readtext(os.path.join(f.github, "ghreach")) or "").rstrip("\n") == "true"
    host, auth_ref = _gh_auth(f)
    if auth_ref is not None:
        from ..tracker.github import GitHubTracker

        try:
            return bool(GitHubTracker(host=host, auth_ref=auth_ref, repo_root=f.main, timeout=20).auth_status().get("ok"))
        except (TrackerError, OSError, ValueError, TypeError):
            return False
    r = _run(["gh", "auth", "status"], 20, cwd=f.main)
    return r is not None and r.returncode == 0


def _trackerratelimit(f, tt, ok, reached, drv=None):
    """Normalized rateLimit dict for trackerHealth, from GHLIMIT or drv.rate_limit(); None when unavailable."""
    u = _ghlimit_until(f)
    if u is not None:
        return {"limited": True, "until": u}
    if tt == "local" or not ok or reached is False:
        return None
    if tt == "github" and getattr(f, "github", ""):
        return None
    try:
        if drv is None:
            drv = get_tracker(repo_root=f.main)
        rl = drv.rate_limit()
    except (TrackerError, OSError, ValueError, TypeError):
        return None
    if not isinstance(rl, dict):
        return None
    out = {}
    for k in ("remaining", "limit"):
        val = rl.get(k)
        if isinstance(val, (int, float)) and not isinstance(val, bool):
            out[k] = int(val)
    reset_at = rl.get("resetAt")
    if isinstance(reset_at, str) and reset_at:
        out["resetAt"] = reset_at
    return out or None


def trackerhealth(f, gh_tuple=None):
    """(trackerType, trackerHealth) for health.py/healthrun.py. Reuses gh_tuple=(ok, why, readAt, reached) for GitHub."""
    tt = trackertype(f)
    if tt == "github":
        if gh_tuple is not None:
            ok, why, rd, reached = gh_tuple
        else:
            ok, why, rd = ghok(f)
            reached = ghreach(f) if ok else None
        out = {"type": "github", "ok": ok, "reached": reached, "why": None if ok else (why or None), "readAt": rd}
        rl = _trackerratelimit(f, tt, ok, reached)
        if rl is not None:
            out["rateLimit"] = rl
        return tt, out
    rd = str(int(time.time() * 1e6))
    drv = None
    try:
        drv = get_tracker(repo_root=f.main)
        rc = drv.reach_check()
        checks = rc.get("checks") if isinstance(rc, dict) else None
        if not isinstance(checks, list) or not checks or not all(
            isinstance(c, dict) and isinstance(c.get("ok"), bool) for c in checks
        ) or checks[0].get("name") != "auth":
            raise ValueError(f"{tt} returned invalid connection checks")
        ok = checks[0]["ok"]
        failed = next((c for c in checks if not c["ok"]), None)
        if rc.get("ok") is not (failed is None):
            raise ValueError(f"{tt} returned inconsistent connection checks")
        reached = rc["ok"] if ok else None
        why = failed.get("detail") if failed else None
        if failed and (not isinstance(why, str) or not why):
            raise ValueError(f"{tt} returned no detail for the failed check")
    except (TrackerError, OSError, ValueError, TypeError) as e:
        ok, reached, why = False, None, str(e).replace("\n", " ")[:300]
    out = {"type": tt, "ok": ok, "reached": reached, "why": None if (ok and reached is not False) else (str(why)[:300] if why else None), "readAt": rd}
    rl = _trackerratelimit(f, tt, ok, reached, drv)
    if rl is not None:
        out["rateLimit"] = rl
    return tt, out


def says(f):
    """The loop's own record (SAYS), None when it does not read."""
    v = readjson(f.path("SAYS"))
    return v if isinstance(v, dict) else None


SAYSLOOP = re.compile(r'\{"pid":([1-9][0-9]*),"started":"([^"\\]+)"[,}]')


def loopgone(f):
    """saysloop() (lib/paths.sh) returning 1: loop.json, in the shape the loop writes, names a process that is gone or
    a pid that now runs a process started at another time."""
    m = SAYSLOOP.match(readtext(f.path("SAYS")) or "")
    return m is not None and not procs.alive(int(m.group(1)), m.group(2))


def loopruns(f):
    """Whether the loop runs: its lock on STATE.run is held, and loop.json names no loop that is gone (the lock is then
    held by the cards' processes it left: issue 2710)."""
    try:
        fd = os.open(f.state + ".run", os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o644)
    except OSError:
        return not loopgone(f)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return not loopgone(f)
    finally:
        os.close(fd)
    return False


def projects(f):
    h = procs.hostjson(f) if os.path.exists(f.host) else None
    if h is None:
        return [(f.repo, f.main)] if not os.path.exists(f.host) else []
    rs = h.get("records") if isinstance(h, dict) else None
    return [(r.get("repo"), r.get("main")) for r in rs if isinstance(r, dict)] if isinstance(rs, list) else [(f.repo, f.main)]


HEX_COMMIT = re.compile(r"[0-9a-f]{7,64}")


def plugin_version(root, *, reject_symlink=False):
    """The non-empty version string from <root>/.claude-plugin/plugin.json, or None."""
    if not root:
        return None
    p = os.path.join(root, ".claude-plugin", "plugin.json")
    if reject_symlink and (not os.path.isfile(p) or os.path.islink(p)):
        return None
    v = readjson(p)
    ver = v.get("version") if isinstance(v, dict) else None
    return ver if isinstance(ver, str) and ver else None


def machinecommit(f):
    """machinecommit() (lib/install.sh): the hex commit the machine's Conveyor loop runs, or None."""
    m = readjson(os.path.join(os.path.dirname(f.host), "machine", "loop.json"))
    c = m.get("commit") if isinstance(m, dict) else None
    if isinstance(c, str) and HEX_COMMIT.fullmatch(c) and procs.alive(m.get("pid"), m.get("started")):
        return c
    return None


def machineinfo(f):
    """Build host's running machine commit (machinecommit()) and plugin version."""
    mc = machinecommit(f)
    vs = f.o.get("versions") or ""
    ver = plugin_version(os.path.join(vs, mc)) if mc and vs else None
    if ver is None:
        ver = plugin_version(os.path.dirname(f.code))
    return mc, ver


def machinerefuses(f):
    """machinerefuses(): {commit, refused, project} of the machine's engine on another commit whose own check refuses
    this pack; None when it does not."""
    vs = f.o.get("versions") or ""
    if not vs or not any(isinstance(m, str) and os.path.exists(m) and os.path.samefile(m, f.main) for _, m in projects(f)):
        return None
    c = machinecommit(f)
    if not c or c == f.o.get("own", ""):
        return None
    pk = os.path.join(vs, c, "conveyor", "lib", "pack.sh")
    if not os.path.isfile(pk):
        return None
    r = _run(["bash", os.path.join(f.code, "lib", "servicepack.sh"), vs, c, f.main], 60, cwd=f.main)
    if r is None or r.returncode == 0:
        return None
    o = (r.stdout + r.stderr).rstrip("\n")
    fs = re.findall(r"^conveyor pack: .*: (\.[^:]*): not a field of the schema$", o, re.MULTILINE)
    try:
        p = f.text("plugin.commit")
        if f.text("plugin.follow"):
            e = readjson(f.engine)
            ec = e.get("commit") if isinstance(e, dict) else None
            p = ec if isinstance(ec, str) and re.fullmatch("[0-9a-f]{40}", ec) else ""
    except PackError:
        p = ""
    return {"commit": c, "refused": ", ".join(fs) or o.replace("\n", "; "), "project": p or None}


def landas(f, c):
    try:
        d = f.text("push.landAs")
    except PackError:
        return None
    x = c.get("landAs") if isinstance(c, dict) else None
    return x if x is not None and x is not False else d


def pushedsha(f, c):
    """pushed(): the commit of the last push that worked to the branch it lands on, "" for none."""
    t = (readtext(os.path.join(f.st, "pushed")) or "").split("\n", 1)[0].split()
    la = landas(f, c)
    to = (f.o.get("landing") or "conveyor/landing") if la == "pr" else f.o.get("branch", "")
    return t[0] if len(t) >= 3 and t[1] == f.o.get("remote", "") and la is not None and t[2] == to else ""


def git(f, *args, timeout=60):
    r = _run(["git", *args], timeout, cwd=f.main)
    return r.stdout if r is not None and r.returncode == 0 else None


def pushing(f, now):
    """The push in progress (PUSHING), with stale, sec, its log's last line and its last 20 lines that are not blank
    (tail, each cut at 300 characters); None with none."""
    v = readjson(f.path("PUSHING"))
    if not (isinstance(v, dict) and isnum(v.get("pid")) and isinstance(v.get("since"), str)):
        return None
    st = v.get("started")
    o = {"pid": v["pid"], "since": v["since"], "started": st if isinstance(st, str) else v["since"], "sha": v.get("sha"),
         "stage": v.get("stage"), "log": v.get("log"), "base": [x for x in (v.get("base") if isinstance(v.get("base"), list) else [])
                                                                if isinstance(x, str)],
         "files": v.get("files") if isinstance(v.get("files"), dict) else None}
    try:
        os.kill(int(v["pid"]), 0)
        stale = False
    except (OSError, ValueError, OverflowError):
        stale = True
    out = ""
    if isinstance(o["log"], str) and o["log"]:
        try:
            with open(o["log"], "rb") as fh:
                fh.seek(max(os.path.getsize(o["log"]) - 65536, 0))
                out = fh.read().decode("utf-8", "replace")
        except OSError:
            out = ""
    ls = [x for x in ANSI.sub("", out).replace("\r", "\n").split("\n") if re.search(r"\S", x)]
    ps = [x for x in ls if re.search(r"\b[0-9]+/[0-9]+ passed\b", x)]
    line = ps[-1] if ps else ls[-1] if ls else None
    t = fromdate_or(o["since"])
    if t is None:
        return None
    return {**o, "stale": stale, "sec": int(max(now - t, 0) // 1), "line": line[:300] if line else line, "tail": [x[:300] for x in ls[-20:]]}


def pushlast(f):
    v = readjson(f.path("PUSHLAST"))
    return v if isinstance(v, dict) and isinstance(v.get("time"), str) else None


def prstate(f, n, fn):
    """prstate(): LANDPR rewritten for the pull request n by fn(record, now)."""
    x = readjson(f.path("LANDPR"))
    x = x if isinstance(x, dict) and x.get("number") == n else {"number": n, "url": None, "merge": None, "merged": None}
    try:
        writeatomic(f.path("LANDPR"), views.enc(fn(dict(x), f.clockstr())) + "\n")
    except OSError:
        pass


def _ghjson(f, args, timeout):
    try:
        out = issues.gh(f, args, timeout=timeout)
    except issues.GhFailed:
        return None
    try:
        return loads(out)
    except ValueError:
        return None


def prcarried(f, n):
    """prcarried(): the cards pushed to an earlier pull request whose landed commits the branch has past the remote."""
    try:
        env = {**os.environ, "GIT_TERMINAL_PROMPT": "0", **{k: str(v) for k, v in (f.get("push.env") or {}).items()}}
    except PackError:
        return None
    rb = f"refs/remotes/{f.o.get('remote', '')}/{f.o.get('branch', '')}"
    r = _run(["git", "fetch", "-q", f.o.get("remote", ""), f"+refs/heads/{f.o.get('branch', '')}:{rb}"],
             f.tun("pushTimeout") or 600, cwd=f.main, env=env)
    if r is None or r.returncode != 0 or git(f, "rev-parse", "-q", "--verify", rb + "^{commit}") is None:
        return None
    on = set((git(f, "rev-list", f"refs/heads/{f.o.get('branch', '')}", "--not", rb) or "").split())
    (ls,) = records.ask(f.st, [("lines", ["cards"])])
    rs = [o for o in (_obj(x) for x in ls) if o is not None]
    landed = {o.get("card") for o in rs if o.get("step") == "landed" and o.get("sha") in on}
    return sorted({o["card"] for o in rs if o.get("step") == "pushed" and isnum(o.get("pr")) and o["pr"] != n
                   and o.get("card") in landed})


def _obj(x):
    try:
        o = loads(x)
    except ValueError:
        return None
    return o if isinstance(o, dict) else None


def prsync(f, c):
    """prsync(): LANDPR brought up to date with the landing pull request GitHub has (no GitHub folder)."""
    with open(f.path("LANDPR") + ".lock", "a") as lk:
        try:
            fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        lp = readjson(f.path("LANDPR"))
        openpr = isinstance(lp, dict) and lp.get("merged") is None and lp.get("closed") is None and isnum(lp.get("number"))
        if landas(f, c) == "pr" or openpr:
            _sync(f, lp)


def _sync(f, lp):
    import urllib.parse
    b = urllib.parse.quote(f.o.get("branch", ""), safe="")
    land = f.o.get("landing") or "conveyor/landing"
    out = _ghjson(f, ["api", f"repos/{{owner}}/{{repo}}/pulls?head={{owner}}:{land}&base={b}&state=open&per_page=100"], 20)
    if not isinstance(out, list):
        return
    out = [{"number": x.get("number"), "url": x.get("html_url")} for x in out
           if isinstance(x, dict) and ((x.get("head") or {}).get("repo") or {}).get("full_name") is not None
           and x["head"]["repo"]["full_name"] == ((x.get("base") or {}).get("repo") or {}).get("full_name")]
    n = (out[0].get("number") if out else None) or 0
    if not isnum(n):
        return
    if n != 0:
        u = out[0].get("url") or ""
        car = "keep" if isinstance(lp, dict) and lp.get("number") == n else prcarried(f, n)
        if car is None:
            return

        def opened(x, t):
            x = {**x, "closed": None, "url": u if u else x.get("url")}
            return x if car == "keep" else {**x, "carried": car}
        prstate(f, n, opened)
    elif isinstance(lp, dict) and lp.get("merged") is None and isnum(lp.get("number")):
        prclosed(f, lp)


def prclosed(f, lp):
    n = lp["number"]
    out = _ghjson(f, ["pr", "view", str(n), "--json", "state,mergedAt,closedAt"], 20)
    if not isinstance(out, dict) or not isinstance(out.get("state"), str):
        return
    u = out.get("mergedAt") if out["state"] == "MERGED" and isinstance(out.get("mergedAt"), str) else ""
    m = None
    if not u and isinstance(out.get("closedAt"), str):
        ms = _ghjson(f, ["pr", "list", "--head", f.o.get("landing") or "conveyor/landing", "--base", f.o.get("branch", ""),
                         "--state", "merged", "--limit", "200", "--json", "number,mergedAt,isCrossRepository"], 20)
        if not isinstance(ms, list):
            return
        ms = [x for x in ms if x.get("isCrossRepository") is False and isinstance(x.get("mergedAt"), str)
              and x["mergedAt"] >= out["closedAt"]]
        if ms:
            x = max(reversed(ms), key=lambda y: y["mergedAt"])
            m = {"number": x.get("number"), "mergedAt": x.get("mergedAt")}
    if m is None:
        prstate(f, n, lambda x, t: {**x, "closed": x.get("closed") or t, "merged": u or None})
        return
    (ls,) = records.ask(f.st, [("lines", ["cards"])])
    car = sorted({o.get("card") for o in (_obj(x) for x in ls) if o and o.get("step") == "pushed" and o.get("pr") == n}
                 | set(lp.get("carried") if isinstance(lp.get("carried"), list) else []), key=str)
    prstate(f, m["number"], lambda x, t: {**x, "closed": t, "merged": m["mergedAt"], "carried": car})


def _parse_own(s):
    if not s or s == "-":
        return None
    try:
        v = loads(s)
    except ValueError:
        return None
    return v if isinstance(v, dict) and isnum(v.get("usd")) and v["usd"] >= 0 else None


def _cli(argv):
    if len(argv) == 4 and argv[0] == "trackerhealth":
        _, health = trackerhealth(Facts.for_project(*argv[1:]))
        print(tostring(health))
        return 0
    if len(argv) in (12, 13) and argv[0] == "refreshmode":
        _, st, main, repo, host, now, ctl_path, defaults_path, lanekinds, lanesmax, nowmax, cardidre, *rest = argv
        try:
            ctlfacts = {"repo": repo, "lanekinds": loads(lanekinds), "lanesmax": int(lanesmax), "nowmax": int(nowmax), "cardidre": cardidre}
        except ValueError:
            print("usage: pylib.snapshot.healthin refreshmode <state-dir> <main> <repo> <host> <now> <control> <defaults> <lanekinds> <lanesmax> <nowmax> <cardidre> [<target>]", file=sys.stderr)
            return 2
        f = Facts.for_project(st, main, repo, host, now, os.environ.get("PATH"))
        refreshmode_file(f, os.path.join(st, "snapshot.json"), ctl_path, defaults_path, ctlfacts, rest[0] if rest else None)
        if not rest:
            refreshmode_file(f, os.path.join(st, "snapshot.live.json"), ctl_path, defaults_path, ctlfacts)
        return 0
    if len(argv) not in (7, 8) or argv[0] != "machinedaywhy":
        print("usage: pylib.snapshot.healthin machinedaywhy <state-dir> <main> <repo> <host> <now> <bash> [<own>]", file=sys.stderr)
        return 2
    _, st, main, repo, host, now, bash, *rest = argv
    env = os.environ
    f = Facts.for_project(st, main, repo, host, now, env.get("PATH"))
    note = bool(env.get("DAYNOTE"))

    def need_own():
        raise _NeedOwn()

    spent = (lambda: _parse_own(rest[0])) if rest else need_own
    try:
        why = machinedaywhy(
            f, spent,
            on_bad=lambda p: print(f"conveyor: the records of {p} are not understood", file=sys.stderr),
            on_miss=(lambda r: print(f"conveyor: the all-projects daily dollar limit counts {r} as $0: its spend today could not be read",
                                     file=sys.stderr)) if note else None,
            bash=bash or "bash")
    except _NeedOwn:
        return 3
    if why is None:
        return 1
    print(why)
    return 0


CI_STATES = frozenset({"green", "pending", "red", "missing", "unavailable", "none", "unknown"})


def _ci_unknown(reason="remote CI status is unavailable"):
    return {"mode": "unknown", "state": "unknown", "reason": reason}


def normalize_remote_ci(raw):
    """Validate and normalize a remoteCi payload from a snapshot or feed; missing or malformed data never yields green."""
    if not isinstance(raw, dict):
        return _ci_unknown()
    mode = raw.get("mode")
    if mode == "off":
        return {"mode": "off"}
    if mode == "unconfigured":
        return {"mode": "unconfigured"}
    if mode == "unknown":
        r = raw.get("reason")
        return _ci_unknown(r if isinstance(r, str) and r else "remote CI status is unavailable")
    if mode != "on":
        return _ci_unknown("remote CI feed has an unrecognized mode")
    state = raw.get("state")
    names = raw.get("names")
    checks = raw.get("checks")
    sha = raw.get("sha")
    reason = raw.get("reason")
    url = raw.get("url")
    unp = raw.get("unpushed")
    if (
        state not in CI_STATES
        or not isinstance(names, list)
        or not all(isinstance(x, str) for x in names)
        or not isinstance(checks, list)
        or not isinstance(sha, str)
        or not isinstance(reason, str)
        or not isinstance(url, str)
        or (unp is not None and (isinstance(unp, bool) or not isinstance(unp, int) or unp < 0))
        or (state == "green" and not sha)
    ):
        return {
            "mode": "on", "sha": sha if isinstance(sha, str) else "", "names": [],
            "state": "unavailable", "reason": "cached CI feed is malformed", "url": "",
            "checks": [], "unpushed": None,
        }
    out = {
        "mode": "on", "sha": sha, "names": list(names), "state": state,
        "reason": reason, "url": url, "checks": list(checks), "unpushed": unp,
    }
    lp = raw.get("landingParent")
    if (
        state == "missing" and isinstance(lp, dict) and lp.get("state") == "green"
        and lp.get("identicalTree") is True and isinstance(lp.get("sha"), str) and lp["sha"]
        and isinstance(lp.get("url"), str)
    ):
        out["landingParent"] = {"sha": lp["sha"], "state": "green", "url": lp["url"], "identicalTree": True}
    return out


def remoteci(f, c=None):
    """Read cached remote CI state from <f.github>/ci without making network calls."""
    ctl_val = c.get("pushCi") if isinstance(c, dict) else None
    if ctl_val is False:
        return {"mode": "off"}
    if ctl_val is not None and not isinstance(ctl_val, bool):
        return _ci_unknown("cannot read control.pushCi")
    chosen = c.get("pushChecks") if isinstance(c, dict) else None
    if chosen is not None and (not isinstance(chosen, list) or not all(isinstance(x, str) and x for x in chosen)):
        return _ci_unknown("cannot read control.pushChecks")
    if not chosen:
        try:
            pack_ci = f.get("push.ci")
        except PackError:
            return _ci_unknown("cannot read push.ci from .conveyor/project.json")
        if pack_ci is not None and (not isinstance(pack_ci, list) or not all(isinstance(x, str) for x in pack_ci)):
            return _ci_unknown("cannot read push.ci from .conveyor/project.json")
        if not pack_ci:
            if ctl_val is True:
                return _ci_unknown("control push-ci is on, but neither control.pushChecks nor .conveyor/project.json push.ci is set")
            return {"mode": "unconfigured"}
    ci_path = os.path.join(f.github, "ci") if f.github else ""
    if ci_path and os.path.exists(ci_path):
        text = readtext(ci_path)
        if text is None:
            return {
                "mode": "on", "sha": "", "names": [], "state": "unavailable",
                "reason": "cached CI feed cannot be read", "url": "", "checks": [], "unpushed": None,
            }
        try:
            data = loads(text)
        except ValueError:
            return {
                "mode": "on", "sha": "", "names": [], "state": "unavailable",
                "reason": "cached CI feed is malformed", "url": "", "checks": [], "unpushed": None,
            }
        norm = normalize_remote_ci(data)
        if norm.get("mode") in ("off", "unconfigured"):
            return _ci_unknown("remote CI status has not been collected yet")
        return norm
    return _ci_unknown("remote CI status has not been collected yet")


if __name__ == "__main__":
    sys.exit(_cli(sys.argv[1:]))
