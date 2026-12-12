# SPDX-License-Identifier: Apache-2.0
"""The host's CLIs and the seats, as the snapshot reads them (lib/control.sh, lib/paths.sh): the host's report of the
installed CLIs and their models (hostclis(), its due read and climodels()), the models.allowed in force
(modelsallowed()), the seats (seat(), modelsettings(), inforce(), homes()), the Claude routes (routesnow()) and the
accounts the guard reads with their last usage readings (guardaccts(), guardread(), reading(), lastread())."""
import json
import os
import re
import subprocess
import time
import urllib.request

from ..control import routes, seats
from ..control.jq import Fails
from ..views import enc
from . import healthin, records
from .facts import PackError, readjson, readtext, writeatomic
from .jqv import fromdate_or, isnum, loads, todate, unique

ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:/@-]{0,199}")


class Host:
    """What the snapshot works out once of the host (HOST_K, MODELS_K, ROUTES_K, SEAT_K): the report, the models
    allowed and the seats of the control record (those of the issue seatcard, SEATCARD, when it is given)."""

    def __init__(self, f, control, seatcard=""):
        self.f, self.control, self.seatcard = f, control, seatcard
        self.report = None
        self.allowed = None
        self._seats = None

    def clisfile(self):
        return os.path.join(self.f.st, "clis.json")

    def installed(self):
        return [c for c in self.f.clinames.split() if self.f.which(self.f.clibin.get(c, c))]


def _run(f, args, timeout):
    """args run with the caller's PATH (f.binpath, as installed() looks a CLI up): its stdout, None when it fails."""
    try:
        r = subprocess.run(args, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=timeout, check=False,
                           env={**os.environ, "PATH": f.binpath})
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout


def _slugs(v):
    if not isinstance(v, dict) or not isinstance(v.get("models"), list):
        return None
    out = [m.get("slug") for m in v["models"] if isinstance(m, dict) and (m.get("visibility") or "list") == "list"]
    out = [s for s in out if isinstance(s, str)]
    return out or None


def proxyset(f, cli):
    """codexproxyset() (codex) or claudeproxy() (claude): the proxy as an object, None with none."""
    pack = ""
    if cli == "claude":
        try:
            pack = f.text("models.claudeProxy")
        except PackError:
            pack = ""
    t = routes.proxy(f.host, pack, cli)
    return loads(t) if t else None


def pxon(f):
    """pxon(): Codex's builder and reviewer both run through a proxy of a kind other than api."""
    p = proxyset(f, "codex")
    if p is None or p.get("kind") == "api":
        return False
    return all(routes.role(json.dumps(p), r) == "proxy" for r in ("builder", "reviewer"))


def pxmodels(f):
    """codexpxmodels(): the models the Codex proxy lists, None when it lists none or cannot be asked."""
    p = proxyset(f, "codex") if pxon(f) else None
    b = p.get("baseUrl") if isinstance(p, dict) else None
    if not isinstance(b, str) or not b:
        return None
    k, _, var = routes.routekey(json.dumps(p), f.o.get("claudesettings") or os.path.join(f.home, ".claude", "settings.json"),
                                "", os.getcwd())
    k = k or (os.environ.get(var, "") if var else "") or "no-key"

    class Stay(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None
    try:
        rq = urllib.request.Request(b.rstrip("/") + "/models", headers={"Authorization": "Bearer " + k})
        with urllib.request.build_opener(Stay).open(rq, timeout=8) as r:
            d = json.load(r)
    except (OSError, ValueError):
        return None
    ids = [x.get("id") for x in (d.get("data") if isinstance(d, dict) else None) or [] if isinstance(x, dict)]
    return [m for m in ids if isinstance(m, str) and ID.fullmatch(m)] or None


def climodels(f, c):
    """climodels(): (the models of the CLI c, whether the proxy's are among them); (None, False) when none read."""
    if c == "codex":
        own = _slugs(readjson(os.path.join(f.o.get("codexhome") or os.path.join(f.home, ".codex"), "models_cache.json")))
        if own is None:
            t = _run(f, ["codex", "debug", "models"], 20)
            try:
                own = _slugs(loads(t)) if t else None
            except ValueError:
                own = None
        px = pxmodels(f)
        if own is None and px is None:
            return None, False
        return unique_order((own or []) + (px or [])), px is not None
    if c == "opencode":
        t = _run(f, ["opencode", "models"], 20) or ""
        out = [x for x in t.split("\n") if re.fullmatch(r"[^/\s]+/\S+", x)]
    elif c == "antigravity":
        t = _run(f, [f.clibin.get(c, "agy"), "models"], 20) or ""
        out = [m[1] for m in (re.match(r"([A-Za-z0-9][A-Za-z0-9._:-]*)(\s|$)", x) for x in t.split("\n")) if m]
    else:
        return None, False
    return out or None, False


def unique_order(xs):
    out = []
    for x in xs:
        if x not in out:
            out.append(x)
    return out


def _clisread(path):
    t = readtext(path)
    try:
        o = loads(t) if t is not None else None
    except ValueError:
        o = None
    return o if isinstance(o, dict) else {}


def hostclis(h, due=False):
    """hostclis [due]: the host's report {<cli>: its models}; with due, read anew and written to CLIS when it is
    CLI_TTL old (or a proxy's models are listed while Codex's route is off)."""
    f, k = h.f, h.installed()
    o = _clisread(h.clisfile())
    at = o.get("at")
    at = int(at // 1) if isnum(at) else 0
    clis = o.get("clis") if isinstance(o.get("clis"), dict) else {}
    r = {c: clis.get(c) for c in k}
    pxf = o["px"] if isinstance(o.get("px"), bool) else isinstance(clis.get("codex"), list)
    one = ""
    if due and at + int(f.clittl) <= time.time():
        one = "fresh"
    if not one and pxf and "codex" in k and not pxon(f):
        one = "codex"
    if one:
        r = _readnow(h, k, one, o, r)
    h.report = r
    return r


def _codex(f):
    """Codex's models, read until its route is on as the read ends, or no proxy's model was in its list; and px."""
    while True:
        px = pxon(f)
        ms, p = climodels(f, "codex")
        px = px or p
        if pxon(f):
            return ms, True
        if not px:
            return ms, px


def _readnow(h, k, one, o, old):
    f, found, px = h.f, {}, False
    for c in k:
        if c == "codex":
            found[c], px = _codex(f)
        elif one in ("fresh", c):
            found[c] = climodels(f, c)[0]
        else:
            found[c] = old.get(c)
    clis = o.get("clis") if isinstance(o.get("clis"), dict) else {}
    seen = [x for x in (o.get("seen") if isinstance(o.get("seen"), list) else []) if isinstance(x, str)]
    seen = unique(seen + [c for c, v in clis.items() if v is not None] + list(found))
    kept = dict(found)
    if "claude" not in kept and ("claude" in clis and clis["claude"] is None):
        kept["claude"] = None
    if one == "fresh":
        new = {"at": int(time.time()), "clis": kept, "px": px, "seen": seen}
    else:
        new = {**o, "seen": seen}
        new["clis"] = {**clis}
        if one in kept:
            new["clis"][one] = kept[one]
        else:
            new["clis"].pop(one, None)
        new["px"] = px
    try:
        writeatomic(h.clisfile(), enc(new) + "\n")
    except OSError:
        pass
    return found


def modelsallowed(h):
    """modelsallowed(): models.allowed in force as JSON text ("" when the pack does not read)."""
    if h.allowed is None:
        try:
            p = h.f.text("models.allowed")
        except PackError:
            h.allowed = ""
            return ""
        r = h.report if h.report is not None else hostclis(h)
        try:
            h.allowed = seats.allowed(p, enc(r) if r is not None else "", h.f.models0)
        except (Fails, ValueError):
            h.allowed = ""
    return h.allowed


def seat(h, name):
    """seat <name>: the seat of the control record ({model, effort, agent}), None with none."""
    a = modelsallowed(h)
    if not a:
        return None
    if h._seats is None:
        try:
            h._seats = seats.seats(a, enc(h.control), h.seatcard, enc(h.f.efforts))
        except (Fails, ValueError):
            h._seats = [None] * 5
    return h._seats[("builder", "reviewer", "judge", "fix", "testFix").index(name)]


def modelsettings(h):
    """modelsettings(): the seats' settings, None when models.allowed does not read."""
    a = modelsallowed(h)
    if not a:
        return None
    try:
        t = seats.settings(a, enc(h.control), enc(h.f.efforts), enc(h.report if h.report is not None else hostclis(h)))
    except (Fails, ValueError):
        return None
    return loads(t) if t else None


def inforce(h):
    """inforce(): the builder's and the reviewer's model and effort now."""
    a = modelsallowed(h)
    b = r = None
    if a:
        al = loads(a)
        try:
            b = seats.seatnow(al, "builder", h.control)
            r = seats.seatnow(al, "reviewer", h.control)
        except Fails:
            b = r = None
    return {"models": {"claude": (b or {}).get("model"), "codex": (r or {}).get("model")},
            "efforts": {"claude": (b or {}).get("effort"), "codex": (r or {}).get("effort")}}


def homes(h):
    """homes(): where each setting the Rules page shows comes from."""
    f, c = h.f, h.control if isinstance(h.control, dict) else {}
    a = modelsallowed(h)
    try:
        v, s = f.packread()
    except PackError:
        v, s = {}, {}
    sp = s.get("properties") or {}
    m = {}
    if a:
        try:
            m = loads(seats.settings(a, enc(h.control), enc(f.efforts), "{}") or "{}")
        except (Fails, ValueError):
            m = {}

    def fv(k, x, d):
        if x is not None:
            return {k: {"value": x, "home": "pack"}}
        return {k: {"value": d, "home": "schema default"} if d is not None else {"value": None, "home": "none"}}

    out = {}
    tun = t if isinstance(t := v.get("tunables"), dict) else {}
    for k, d in ((sp.get("tunables") or {}).get("properties") or {}).items():
        out.update(fv(f"tunables.{k}", tun.get(k), (d or {}).get("default")))
    out.update(fv("models.allowed", (v.get("models") or {}).get("allowed"), None))
    out.update(fv("rulings.log", (v.get("rulings") or {}).get("log"), None))
    out.update(fv("checks", v.get("checks"), (sp.get("checks") or {}).get("default")))
    al = loads(a) if a else None
    b = seats.seatnow(al, "builder", h.control) if al else None
    r = seats.seatnow(al, "reviewer", h.control) if al else None
    sh = lambda k, x: {"value": x, "home": "control record" if (m.get(k) or {}).get("modelFrom") == "control" else "seed"}
    out["control.cap"] = {"value": c["cap"], "home": "control record"} if c.get("cap") is not None else {"value": f.cap0, "home": "seed"}
    out["control.model"] = sh("builder", b)
    out["control.reviewer"] = sh("reviewer", r)
    return out


def routesnow(f):
    """routesnow(): the Claude routes {subscription, proxy} as ROUTES and the proxy set give them."""
    p = proxyset(f, "claude")
    r = readjson(os.path.join(f.st, "routes.json"))
    r = r if isinstance(r, dict) else {}
    ro = None
    if p is not None:
        rs = p.get("roles") if isinstance(p.get("roles"), dict) else {}
        ro = [rs.get(k) if rs.get(k) in ("subscription", "fallback") else "proxy" for k in ("builder", "reviewer")]
    on = ["builder", "reviewer"] if ro is None else [n for i, n in enumerate(("builder", "reviewer")) if ro[i] != "proxy"]
    sub = {"state": "not used"} if ro is not None and all(x == "proxy" for x in ro) else (r.get("subscription") or {"state": "not checked"})
    if p is None or ro is None:
        px = {"state": "not set"}
    else:
        px = {**(r.get("proxy") or {"state": "not checked"}), "baseUrl": p.get("baseUrl"),
              "roles": {"builder": ro[0], "reviewer": ro[1]}, "route": "fallback" if "fallback" in ro else "proxy"}
    return {"subscription": {**sub, "roles": on}, "proxy": px}


def cardaccts(h):
    """cardaccts(): [the builder's account, the Claude reviewer's] ("" for the default; the second only when the
    reviewer runs on Claude)."""
    c = h.control if isinstance(h.control, dict) else {}
    a = c.get("account") if isinstance(c.get("account"), str) else ""
    out = [a]
    s = seat(h, "reviewer")
    if s is not None and s.get("agent") == "claude":
        v = c.get("reviewAccount") or c.get("account") or ""
        out.append(v if isinstance(v, str) else enc(v))
    return out


def subaccts(h):
    """subaccts(): [(use, account)] of each Claude seat on the subscription: build (fix when the builder is no
    Claude), review."""
    r = routesnow(h.f)["subscription"].get("roles")
    on = r if isinstance(r, list) else ["builder", "reviewer"]
    ag = [(seat(h, a) or {}).get("agent") for a in ("builder", "fix", "testFix")]
    use = "build" if ag[0] == "claude" else "fix"
    ca, out = cardaccts(h), []
    if "claude" in ag and "builder" in on:
        out.append((use, ca[0]))
    if len(ca) > 1 and "reviewer" in on:
        out.append(("review", ca[1]))
    return out


def lastread(f, acct):
    """lastread(): the account's last reading and five-hour availability, None when it has none LIMIT_OLD new."""
    return guardlast(f, acct, "telemetry")


def reset_time(reset):
    match = isinstance(reset, str) and re.fullmatch(r"([0-9-]{10}T[0-9:]{8})([.][0-9]+)?(?:Z|[+]00:00)", reset)
    if not match:
        return None
    iso = match[1] + "Z"
    sec = fromdate_or(iso)
    if sec is None or todate(sec) != iso:
        return None
    return sec + float(match[2] or 0)


def guardlast(f, acct, mode="guard"):
    """A stale reading can hold only until its own window resets."""
    (lines,) = records.ask(f.st, [("limit", [acct])])
    if not lines:
        return None
    try:
        last = loads(lines[-1])
    except ValueError:
        return None
    t = fromdate_or(last.get("time"))
    old = f.tun("limitOld")
    now = time.time()
    if t is None or old is None:
        return None
    row = {"time": last["time"], "pct": last["pct"], "fiveHourAvailable": isnum(last.get("fiveHourPct"))}
    stale = now - t > old
    if mode == "telemetry":
        return None if stale else row

    def window(name, pct, reset):
        if not isnum(pct):
            return None
        end = reset_time(reset)
        if stale and end is None:
            return None
        if end is not None and now >= end and (stale or name == "five_hour"):
            return {"window": name, "state": "reset-pending"} if mode == "health" else None
        return {**row, "pct": pct, "window": name, "account": acct, "stale": stale,
                "resetsAt": reset if end is not None else None}

    week = window("seven_day", last["pct"], last.get("resetsAt"))
    if mode == "guard":
        return week
    return week, window("five_hour", last.get("fiveHourPct"), last.get("fiveHourResetsAt"))


def acctdir(f, a):
    return routes.folder(f.host, a, f.home) if a else os.path.join(f.home, ".claude")


def guardaccts(h):
    """guardaccts(): each account the guard reads, the uses it has and its last reading."""
    f, by = h.f, {}
    for s, a in subaccts(h):
        p = (routes.folder(f.host, a, f.home) or "") + "/.claude.json" if a else os.path.join(f.home, ".claude.json")
        if p == os.path.join(f.home, ".claude", ".claude.json"):
            p = os.path.join(f.home, ".claude.json")
        e = readjson(p) if p != "/.claude.json" else None
        e = ((e or {}).get("oauthAccount") or {}).get("emailAddress") if isinstance(e, dict) else None
        r = guardlast(f, a) or {}
        x = {"account": a or None, "uses": [s], "pct": r.get("pct"), "readAt": r.get("time"),
             "email": e if isinstance(e, str) and e else None}
        if x["account"] in by:
            by[x["account"]]["uses"].append(s)
        else:
            by[x["account"]] = x
    return [by[k] for k in sorted(by, key=lambda k: (k is not None, k or ""))]


def reading(f, acct):
    """reading(): the account's reading, asked anew of LIMIT_CMD when LIMIT_TTL old (no GitHub folder), else the last."""
    lim = os.path.join(f.st, "limit.jsonl")
    if not f.github:
        _ask(f, acct, lim)
    return guardlast(f, acct, "health")


def _ask(f, acct, lim):
    import fcntl
    asked = lim + ".asked" + (f".{acct}" if acct else "")
    with open(lim + ".lock", "a") as lk:
        try:
            fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        try:
            was = int((readtext(asked) or "0").strip() or 0)
        except ValueError:
            was = 0
        if time.time() - was < (f.tun("limitTtl") or 0):
            return
        writeatomic(asked, f"{int(time.time())}\n")
        d = acctdir(f, acct)
        if d is None:
            return
        env = {**os.environ, "CLAUDE_CONFIG_DIR": d, "CODE": f.code}
        try:
            r = subprocess.run(["bash", "-c", f.limitcmd], capture_output=True, text=True, env=env, timeout=30,
                               stdin=subprocess.DEVNULL, check=False)
            body = loads(r.stdout)
            seven = body.get("seven_day", {})
            pct = seven.get("utilization")
        except (OSError, subprocess.TimeoutExpired, ValueError, AttributeError):
            return
        if not isnum(pct):
            return
        o = {"time": todate(time.time()), "pct": pct, **({"account": acct} if acct else {})}
        if isinstance(seven.get("resets_at"), str):
            o["resetsAt"] = seven["resets_at"]
        five = body.get("five_hour") if isinstance(body.get("five_hour"), dict) else {}
        if isnum(five.get("utilization")):
            o["fiveHourPct"] = five["utilization"]
        if isinstance(five.get("resets_at"), str):
            o["fiveHourResetsAt"] = five["resets_at"]
        records.append(f.st, "limit", enc(o))
        records.keep(f.st, "limit", 4000, 2000)


def backoff(f, accounts):
    cache = os.environ.get("XDG_CACHE_HOME") or os.path.join(f.home, ".cache")
    folder = os.path.join(cache, "conveyor", "accounts")
    try:
        usage = healthin.dashboard(f)
    except (ImportError, OSError):
        return False
    for a in accounts:
        path = acctdir(f, a)
        if path and usage.in_backoff(usage.account_cache(folder, path)[1], time.time()):
            return True
    return False


def guardleaders(f, accounts, ask):
    week, five = {}, {}
    for a in accounts:
        rows = reading(f, a) if ask else guardlast(f, a, "stored")
        if rows:
            for best, row in zip((week, five), rows):
                if row and ("pct" not in best or ("pct" in row and row["pct"] >= best["pct"])):
                    best.clear()
                    best.update(row)
    return week, five


def guardread(h, ask=False):
    """Compare each window independently, preferring a weekly hold."""
    accounts = sorted({a for _, a in subaccts(h)})
    week, five = guardleaders(h.f, accounts, ask)
    g, short = h.control.get("guard"), h.control.get("guard5h")
    weekly = g is not None and "pct" in week and week["pct"] >= g
    burst = short is not None and "pct" in five and five["pct"] >= short
    use_five = short is not None and (g is None or (burst and not weekly))
    rd = five if use_five else week
    if rd:
        rd = {**rd, "threshold": short if use_five else g, "fiveHourReading": five.get("pct"),
              "fiveHourResetsAt": five.get("resetsAt"), "fiveHourAvailable": "pct" in five or rd.get("fiveHourAvailable", False)}
    if not ask:
        return rd or None
    if not accounts:
        return {"state": "no-subscription"}
    held = weekly or burst
    if not held and backoff(h.f, accounts):
        return {**rd, "state": "backoff"}
    if not rd:
        return {"state": "never-read"}
    if rd.get("stale") is False:
        return {**rd, "state": "fresh"}
    if rd.get("stale") and held:
        return {**rd, "state": "stale-held"}
    return rd
