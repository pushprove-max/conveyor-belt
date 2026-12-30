# SPDX-License-Identifier: Apache-2.0
"""The host's CLIs and the seats, as the snapshot reads them (lib/control.sh, lib/paths.sh): the host's report of the
installed CLIs and their models (hostclis(), its due read and climodels()), the model catalogue in force
(modelcatalog()), the seats (seat(), modelsettings(), inforce(), homes()), the Claude routes (routesnow()) and the
accounts the guard reads with their last usage readings (guardaccts(), guardread(), reading(), lastread())."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace

from .. import locks
from ..control import routes, seats
from ..control.core import Refused
from ..control.jq import Fails
from ..views import enc
from . import healthin, records
from .facts import PackError, readjson, readtext, writeatomic
from .jqv import fromdate_or, isnum, iso_time, loads, todate


class Host:
    """What the snapshot works out once of the host (HOST_K, MODELS_K, ROUTES_K, SEAT_K): the report, the model
    catalogue and the seats of the control record (those of the issue seatcard, SEATCARD, when it is given)."""

    def __init__(self, f, control, seatcard=""):
        self.f, self.control, self.seatcard = f, control, seatcard
        self.report = None
        self.faults = {}
        self.read = {}
        self.catalog = None
        self._seats = None

    def clisfile(self):
        return os.path.join(self.f.st, "clis.json")

    def installed(self):
        return [c for c in self.f.clinames.split() if self.f.which(self.f.clibin.get(c, c))]


def _run(f, args, *, request=None, cwd=None, account=""):
    env = {**os.environ, "PATH": f.binpath, "HOME": f.home}
    if request:
        env.pop("CLAUDE_CONFIG_DIR", None)
        if account:
            folder = routes.folder(f.host, account, f.home)
            if not folder:
                raise ValueError(f"account {account} has no configDir in the host file")
            env["CLAUDE_CONFIG_DIR"] = folder
    try:
        r = subprocess.run(args, capture_output=True, input=request or b"", cwd=cwd, timeout=20, env=env, check=False)
    except subprocess.TimeoutExpired as exc:
        raise ValueError("timed out after 20 seconds") from exc
    if r.returncode:
        raise ValueError(f"{args[0]} exited with status {r.returncode}")
    return r.stdout.decode()


def _claude(f, account):
    request = b'{"type":"control_request","request_id":"1","request":{"subtype":"initialize"}}\n'
    with tempfile.TemporaryDirectory() as scratch:
        stream = _run(f, ["claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json",
                          "--verbose", "--setting-sources", "", "--strict-mcp-config", "--settings",
                          '{"disableAllHooks":true}'], request=request, cwd=scratch, account=account)
    for line in stream.splitlines():
        event = json.loads(line)
        if not isinstance(event, dict) or event.get("type") != "control_response":
            continue
        reply = event.get("response")
        if not isinstance(reply, dict) or reply.get("request_id") != "1":
            continue
        if reply.get("subtype") == "error":
            raise ValueError("initialize returned an error")
        body = reply.get("response")
        models = body.get("models") if isinstance(body, dict) else None
        if isinstance(models, list):
            return [m.get("resolvedModel") if isinstance(m, dict) else None for m in models]
        raise ValueError("initialize returned no model list")
    raise ValueError("no initialize response")


def climodels(f, c, account=""):
    """Only models from this CLI, in response order. A failed probe never supplies a partial list."""
    if c == "claude":
        out = _claude(f, account)
    elif c == "codex":
        path = os.path.join(f.o.get("codexhome") or os.path.join(f.home, ".codex"), "models_cache.json")
        try:
            with open(path, encoding="utf-8") as cache:
                data = json.load(cache)
        except FileNotFoundError:
            data = json.loads(_run(f, ["codex", "debug", "models"]))
        models = data.get("models") if isinstance(data, dict) else None
        if not isinstance(models, list) or not all(isinstance(m, dict) for m in models):
            raise ValueError("unreadable Codex model list")
        out = [m.get("slug") for m in models if m.get("visibility", "list") == "list"]
    elif c == "opencode":
        out = [x for x in _run(f, ["opencode", "models"]).splitlines() if re.fullmatch(r"[^/\s]+/\S+", x)]
    elif c == "antigravity":
        lines = _run(f, [f.clibin[c], "models"]).splitlines()
        out = [x.split()[0] for x in lines if x.strip()]
    else:
        raise ValueError(f"unknown CLI {c}")
    if not out or not all(isinstance(m, str) and m and not re.search(r"\s", m) and seats._norm_one(c, m) for m in out):
        raise ValueError("empty or unreadable model list")
    return list(dict.fromkeys(out))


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


def _clisread(path):
    try:
        with open(path, encoding="utf-8") as src:
            report = json.load(src)
    except FileNotFoundError:
        return {}
    if not isinstance(report, dict) or any(not isinstance(report.get(k, {}), dict) for k in ("clis", "faults", "read")):
        raise ValueError(f"invalid CLI report in {path}")
    return report


def _refresh(f, path, installed, account, one):
    # Probe outside the lock. Merge into the latest report so a failure cannot erase a concurrent success.
    old = _clisread(path)
    fresh = one == "fresh" or (one == "due" and old.get("at", 0) + int(f.clittl) <= time.time())
    if fresh:
        targets = installed
    elif one == "due":
        targets = [c for c in installed if c in old.get("faults", {})]
        if not targets:
            return old
    else:
        targets = [one]
    answers, errors = {}, {}
    for c in targets:
        if c in installed:
            try:
                answers[c] = (climodels(f, c, account), todate(time.time()))
            except (ValueError, OSError) as exc:
                errors[c] = f"{c} did not give its models: {exc}"
    return _publish(path, installed, targets, fresh, answers, errors)


def _publish(path, installed, targets, fresh, answers, errors):
    # Research and ask can be the first commands to use the state directory.
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with locks.held(path + ".lock"):
        report = _clisread(path)
        clis = report.setdefault("clis", {})
        faults = report.setdefault("faults", {})
        times = report.setdefault("read", {})
        seen = set(report.get("seen", []))
        seen.update(c for c, models in clis.items() if models is not None)
        report["seen"] = sorted(seen.union(installed))
        if fresh:
            report["at"] = int(time.time())
        for c in set(clis).difference(installed) if fresh else set(targets).difference(installed):
            # seatwait still needs the ambiguous null from engines that predate seen.
            if c != "claude" or clis.get(c) is not None:
                clis.pop(c, None)
            faults.pop(c, None)
            times.pop(c, None)
        for c, (models, stamp) in answers.items():
            clis[c] = models
            times[c] = stamp
            faults.pop(c, None)
        for c, fault in errors.items():
            clis.setdefault(c, None)
            faults[c] = fault
        if not faults:
            del report["faults"]
        if not writeatomic(path, enc(report) + "\n", mode=0o600):
            raise OSError(f"could not write {path}")
        return report


def hostclis(h, due=False):
    """Read the report once per snapshot, including each CLI's fault and last good time."""
    path, installed = h.clisfile(), h.installed()
    account = (h.control or {}).get("account")
    report = _refresh(h.f, path, installed, account, "due") if due else _clisread(path)
    h.report = {c: report.get("clis", {}).get(c) for c in installed}
    h.faults = report.get("faults", {})
    h.read = report.get("read", {})
    return h.report


if __name__ == "__main__":
    host, account, path, ttl, agy, action, *args = sys.argv[1:]
    facts = SimpleNamespace(host=host, clittl=ttl, clibin={"antigravity": agy}, home=os.environ["HOME"],
                            binpath=os.environ["PATH"], o={"codexhome": os.environ.get("CODEX_HOME")})
    try:
        if args:
            count = args == ["count"]
            installed = [action] if count else args[0].split()
            report = _refresh(facts, path, installed, account, action)
            if count:
                if action in report.get("faults", {}):
                    sys.exit(report["faults"][action])
                print(len(report["clis"][action]))
                sys.exit(0)
            for cli in installed:
                if cli in report.get("faults", {}):
                    print(report["faults"][cli], file=sys.stderr)
            print(enc({c: report["clis"].get(c) for c in installed}))
        else:
            print(enc(climodels(facts, action, account)))
    except (OSError, ValueError) as error:
        sys.exit(f"conveyor: {error}")


def modelcatalog(h):
    """modelcatalog(): the per-CLI model catalogue in force as JSON text."""
    if h.catalog is None:
        r = h.report if h.report is not None else hostclis(h)
        try:
            h.catalog = seats.catalog(enc(r))
        except (Fails, ValueError):
            h.catalog = ""
    return h.catalog


def seat(h, name):
    """seat <name>: the seat of the control record ({model, effort, agent}), None with none."""
    a = modelcatalog(h)
    if not a:
        return None
    if h._seats is None:
        try:
            h._seats = seats.seats(a, enc(h.control), h.seatcard, enc(h.f.efforts))
        except (Fails, Refused, ValueError):
            h._seats = [None] * 5
    return h._seats[("builder", "reviewer", "judge", "fix", "testFix").index(name)]


def modelsettings(h):
    """modelsettings(): the seats' settings, None when the catalogue does not read."""
    a = modelcatalog(h)
    if not a:
        return None
    try:
        t = seats.settings(a, enc(h.control), enc(h.f.efforts), enc(h.report), h.faults, h.read)
    except (Fails, ValueError):
        return None
    return loads(t) if t else None


def inforce(h):
    """inforce(): the builder's and the reviewer's model and effort now."""
    a = modelcatalog(h)
    b = r = None
    if a:
        cat = loads(a)
        try:
            b = seats.seatnow(cat, "builder", h.control)
            r = seats.seatnow(cat, "reviewer", h.control)
        except Fails:
            b = r = None
    return {"models": {"claude": (b or {}).get("model"), "codex": (r or {}).get("model")},
            "efforts": {"claude": (b or {}).get("effort"), "codex": (r or {}).get("effort")}}


def homes(h):
    """homes(): where each setting the Rules page shows comes from."""
    f, c = h.f, h.control if isinstance(h.control, dict) else {}
    a = modelcatalog(h)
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
    out.update(fv("rulings.log", (v.get("rulings") or {}).get("log"), None))
    out.update(fv("checks", v.get("checks"), (sp.get("checks") or {}).get("default")))
    cat = loads(a) if a else None
    b = seats.seatnow(cat, "builder", h.control) if cat else None
    r = seats.seatnow(cat, "reviewer", h.control) if cat else None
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
        v = "" if c.get("reviewAccount") == "default" else c.get("reviewAccount") or c.get("account") or ""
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
    """A reading can hold only until its own window resets."""
    (lines,) = records.ask(f.st, [("limit", [acct])])
    if not lines:
        return None
    try:
        last = loads(lines[-1])
    except ValueError:
        return None
    t = reset_time(last.get("time"))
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
        if end is not None and now >= end:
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
        week, five = guardlast(f, a, "stored") or (None, None)
        r = week or {}
        x = {"account": a or None, "uses": [s], "pct": r.get("pct"), "readAt": r.get("time"),
             "email": e if isinstance(e, str) and e else None}
        if r.get("resetsAt"):
            x["resetsAt"] = r["resetsAt"]
        if five:
            x.update(fiveHourPct=five["pct"], fiveHourResetsAt=five["resetsAt"])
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
        ev_at = reset_time(body.get("readAt"))
        o = {"time": iso_time(ev_at) if ev_at is not None else todate(time.time()), "pct": pct, **({"account": acct} if acct else {})}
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
    try:
        usage = healthin.dashboard(f)
    except (ImportError, OSError):
        return False
    folder = usage.accounts_cache(f.home, f.o.get("cache"))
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
