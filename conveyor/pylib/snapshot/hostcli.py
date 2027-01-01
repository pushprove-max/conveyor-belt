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


def _proxytext(f, cli):
    """routes.proxy() of cli on this host and pack: the proxy as JSON text, "" with none."""
    pack = ""
    if cli == "claude":
        try:
            pack = f.text("models.claudeProxy")
        except PackError:
            pack = ""
    return routes.proxy(f.host, pack, cli)


def proxyset(f, cli):
    """codexproxyset() (codex) or claudeproxy() (claude): the proxy as an object, None with none."""
    t = _proxytext(f, cli)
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
    action = sys.argv[1] if len(sys.argv) > 1 else ""
    if action == "codexread" and len(sys.argv) in (6, 7):
        _, _, acct, codex_home, cache_dir, now_s, *rest = sys.argv
        file_store = (rest[0] == "1") if rest else False
        import shutil as _shutil
        _code = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        _app = healthin.dashboard(SimpleNamespace(code=_code))._requests._codex_cached_read(
            cache_dir, codex_home, float(now_s), binary=_shutil.which("codex"), file_store=file_store
        )
        if _app and isinstance(_app.get("readAt"), str):
            _row = {"time": _app["readAt"], "account": acct}
            if isnum(_app.get("usedPct")):
                _row["pct"] = _app["usedPct"]
                if isinstance(_app.get("resetsAt"), str) and _app["resetsAt"]:
                    _row["resetsAt"] = _app["resetsAt"]
            _five = _app.get("fiveHour") if isinstance(_app.get("fiveHour"), dict) else None
            if _five and isnum(_five.get("usedPct")):
                _row["fiveHourPct"] = _five["usedPct"]
                if isinstance(_five.get("end"), str) and _five["end"]:
                    _row["fiveHourResetsAt"] = _five["end"]
            if "pct" in _row or "fiveHourPct" in _row:
                print(enc(_row))
        sys.exit(0)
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


def subroles(f, cli="claude"):
    """Subscription roles (builder/reviewer) for cli: both when no proxy is set, else those marked subscription/fallback.
    Both too, with the cause on stderr, when the proxy does not read, as acctseatblocked() of lib/accounts.sh has it: the
    session that would use it stops with that cause (clifallback())."""
    try:
        p = _proxytext(f, cli)
    except Fails as e:
        print(f"conveyor: {e}", file=sys.stderr)
        p = ""
    return [k for k in ("builder", "reviewer") if not p or routes.role(p, k, cli) in ("subscription", "fallback")]


def _acct_cli(acct):
    return "codex" if isinstance(acct, str) and acct.startswith("codex:") else "claude"


def _acct_alias(acct):
    return acct[6:] if _acct_cli(acct) == "codex" else (acct or "")


def _pool_list(c, cli):
    order = c.get("accountOrder") if isinstance(c, dict) else None
    pool = order.get(cli) if isinstance(order, dict) else None
    return pool if isinstance(pool, list) and len(pool) > 0 else None


def _pool_order(c, cli, role="builder"):
    pool = _pool_list(c, cli)
    if cli == "codex":
        if pool is None:
            return ["codex:"]
        return [f"codex:{x or ''}" for x in pool]
    if pool is None:
        if role == "reviewer":
            ra = c.get("reviewAccount")
            return ["" if ra == "default" else (ra or c.get("account") or "")]
        return [c.get("account") or ""]
    if role == "reviewer" and c.get("reviewAccount") is not None:
        pref = None if c.get("reviewAccount") == "default" else c.get("reviewAccount")
        ordered = [pref] + [x for x in pool if x != pref]
    else:
        ordered = pool
    return [x or "" for x in ordered]


def _cli_thresholds(c, cli):
    if not isinstance(c, dict):
        return None, None
    return (c.get("codexGuard"), c.get("codexGuard5h")) if cli == "codex" else (c.get("guard"), c.get("guard5h"))


def _codex_data_dir(f):
    ver = f.o.get("versions") if isinstance(getattr(f, "o", None), dict) else ""
    if ver:
        return os.path.dirname(ver.rstrip("/"))
    return os.path.join(os.environ.get("XDG_DATA_HOME") or os.path.join(f.home, ".local", "share"), "conveyor")


def _codex_login_home(f, alias):
    """Return (home, file_store) for Codex alias ("" for default), or (None, False) if unlisted/invalid."""
    data = _codex_data_dir(f)
    st = getattr(f, "st", "")
    host = getattr(f, "host", "")
    if alias:
        if not host or not os.path.isfile(host):
            return None, False
        try:
            d = routes.codex_home(host, alias, f.home, data=data, st=st)
        except Fails:
            return None, False
        return (d, True) if d else (None, False)
    if host and os.path.isfile(host):
        try:
            d = routes.codex_auth_home(host, f.home, data=data, st=st)
        except Fails:
            return None, False
        if d:
            return d, True
    fo = f.o if isinstance(getattr(f, "o", None), dict) else {}
    return fo.get("codexhome") or os.path.join(f.home, ".codex"), False


def _acct_exists(f, cli, key):
    alias = _acct_alias(key)
    if not alias:
        return True
    if cli == "codex":
        d, _ = _codex_login_home(f, alias)
        return d is not None
    return bool(getattr(f, "host", None) and routes.folder(f.host, alias, f.home))


def _acctstate_sig(f, cli, alias):
    import hashlib
    if cli == "claude":
        d = acctdir(f, alias)
        if not d:
            return ""
        meta = os.path.join(f.home, ".claude.json") if not alias or os.path.realpath(d) == os.path.realpath(os.path.join(f.home, ".claude")) else os.path.join(d, ".claude.json")
        doc = readjson(meta)
        raw = ((doc or {}).get("oauthAccount") or {}).get("emailAddress") if isinstance(doc, dict) else None
    elif cli == "codex":
        d, _ = _codex_login_home(f, alias)
        if not d:
            return ""
        doc = readjson(os.path.join(d, "auth.json"))
        tok = doc.get("tokens") if isinstance(doc, dict) and isinstance(doc.get("tokens"), dict) else {}
        raw = tok.get("account_id") if isinstance(tok.get("account_id"), str) else (doc.get("account_id") if isinstance(doc, dict) else None)
    elif cli == "antigravity":
        d = f.o.get("agydata") or os.path.join(f.home, ".gemini", "antigravity-cli")
        doc = readjson(os.path.join(d, "antigravity-oauth-token"))
        raw = doc.get("id_token_email") if isinstance(doc, dict) else None
    else:
        return ""
    norm = raw.strip().lower() if isinstance(raw, str) else ""
    return hashlib.sha256(norm.encode()).hexdigest()[:16] if norm else ""


def _acctstate_entry(f, cli, key):
    host = getattr(f, "host", "")
    if not isinstance(host, str) or not host:
        return None
    d = os.path.join(os.path.dirname(host), "machine")
    p = os.path.join(d, "account-state.json")
    if os.path.islink(d) or os.path.islink(p) or not os.path.isfile(p):
        return None
    data = readjson(p)
    if not isinstance(data, dict):
        return None
    alias = _acct_alias(key)
    ent = data.get(f"{cli}:{alias}")
    if not isinstance(ent, dict):
        return None
    until = ent.get("until")
    if not isnum(until) or until <= time.time():
        return None
    cur_sig = _acctstate_sig(f, cli, alias)
    old_sig = ent.get("sig") if isinstance(ent.get("sig"), str) else ""
    if cur_sig and old_sig and cur_sig != old_sig:
        return None
    return ent


def _acct_status(ent, blocked, is_lead):
    if ent is not None:
        if ent.get("why") == "login":
            return "sign in needed"
        return f"limit until {time.strftime('%H:%M', time.localtime(ent['until']))}"
    if blocked:
        return "at guard"
    return "in use" if is_lead else "standby"


def codex_subaccts(h):
    """[(use, "codex:")] of each Codex seat on the subscription (builder/fix/testFix, reviewer)."""
    on = subroles(h.f, "codex")
    ag = [(seat(h, a) or {}).get("agent") for a in ("builder", "fix", "testFix")]
    use = "build" if ag[0] == "codex" else "fix"
    out = []
    if "codex" in ag and "builder" in on:
        out.append((use, "codex:"))
    rev = seat(h, "reviewer")
    if rev is not None and rev.get("agent") == "codex" and "reviewer" in on:
        out.append(("review", "codex:"))
    return out


def acctseatblocked(h):
    """True when the required builder seat (without a pool) or any Claude/Codex pool role is blocked in account-state.json."""
    f = h.f
    c = h.control if isinstance(h.control, dict) else {}
    cl_pool = _pool_list(c, "claude") is not None
    cx_pool = _pool_list(c, "codex") is not None
    b = seat(h, "builder")
    agent = b.get("agent") if isinstance(b, dict) else None
    if isinstance(agent, str) and agent and "builder" in subroles(f, agent):
        if agent == "codex" and not cx_pool:
            if _acctstate_entry(f, "codex", "") is not None:
                return True
        elif agent not in ("claude", "codex"):
            if _acctstate_entry(f, agent, seats.acctgroup(agent, b.get("model"))) is not None:
                return True
        elif agent == "claude" and not cl_pool:
            acct = c.get("account") if isinstance(c.get("account"), str) else ""
            if _acctstate_entry(f, "claude", acct) is not None:
                return True
    roles_by_cli = []
    if cl_pool:
        roles_by_cli.append(("claude", sorted({"reviewer" if s == "review" else "builder" for s, _ in subaccts(h)})))
    if cx_pool:
        roles_by_cli.append(("codex", sorted({"reviewer" if s == "review" else "builder" for s, _ in codex_subaccts(h)})))
    for cli, roles in roles_by_cli:
        for role in roles:
            any_rung = False
            all_blocked = True
            for key in _pool_order(c, cli, role):
                if not _acct_exists(f, cli, key):
                    continue
                any_rung = True
                if _acctstate_entry(f, cli, key) is None:
                    all_blocked = False
                    break
            if any_rung and all_blocked:
                return True
    return False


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
    """A reading can hold only until its own window resets. Accepts weekly-only, 5-hour-only, or combined rows."""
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
    pct = last.get("pct")
    five_pct = last.get("fiveHourPct")
    if not isnum(pct) and not isnum(five_pct):
        return None
    row = {"time": last["time"], "pct": pct if isnum(pct) else None, "fiveHourAvailable": isnum(five_pct)}
    stale = now - t > old
    if mode == "telemetry":
        return None if (stale or not isnum(pct)) else row

    def window(name, val, reset):
        if not isnum(val):
            return None
        end = reset_time(reset)
        if stale and end is None:
            return None
        if end is not None and now >= end:
            return {"window": name, "state": "reset-pending"} if mode == "health" else None
        return {**row, "pct": val, "window": name, "account": acct, "stale": stale,
                "resetsAt": reset if end is not None else None}

    week = window("seven_day", pct, last.get("resetsAt"))
    five = window("five_hour", five_pct, last.get("fiveHourResetsAt"))
    if mode == "guard":
        return week or five
    return week, five


def acctdir(f, a):
    return routes.folder(f.host, a, f.home) if a else os.path.join(f.home, ".claude")


def _guard_row_blocked(cli, c, week, five):
    g, short = _cli_thresholds(c, cli)
    wblk = g is not None and isinstance(week, dict) and isnum(week.get("pct")) and week["pct"] >= g
    fblk = short is not None and isinstance(five, dict) and isnum(five.get("pct")) and five["pct"] >= short
    return wblk, fblk


def _acct_entry(h, cli, s, key, status):
    f = h.f
    alias = _acct_alias(key)
    e = None
    if cli == "claude":
        p = (routes.folder(f.host, alias, f.home) or "") + "/.claude.json" if alias else os.path.join(f.home, ".claude.json")
        if p == os.path.join(f.home, ".claude", ".claude.json"):
            p = os.path.join(f.home, ".claude.json")
        doc = readjson(p) if p != "/.claude.json" else None
        raw = ((doc or {}).get("oauthAccount") or {}).get("emailAddress") if isinstance(doc, dict) else None
        e = raw if isinstance(raw, str) and raw else None
    week, five = guardlast(f, key, "stored") or (None, None)
    r = week or {}
    x = {"account": (key or None) if cli == "claude" else key, "cli": cli, "uses": [s],
         "pct": r.get("pct"), "readAt": r.get("time") or (five or {}).get("time"),
         "email": e, "status": status}
    if cli == "codex":
        sig = _acctstate_sig(f, "codex", alias)
        if sig:
            x["sig"] = sig
    if r.get("resetsAt"):
        x["resetsAt"] = r["resetsAt"]
    if five and isnum(five.get("pct")):
        x.update(fiveHourPct=five["pct"], fiveHourResetsAt=five.get("resetsAt"))
    return x


def guardaccts(h):
    """guardaccts(): each Claude and Codex account the guard/health tracks, with its uses, reading, and status.
    The email goes to the Board alone in the snapshot. Never put it in a record."""
    f, c, by = h.f, h.control if isinstance(h.control, dict) else {}, {}
    sources = [("claude", subaccts(h)), ("codex", codex_subaccts(h))]
    for cli, pairs in sources:
        if not pairs:
            continue
        roles = sorted({"reviewer" if s == "review" else "builder" for s, _ in pairs})
        for role in roles:
            r_uses = [s for s, _ in pairs if ("reviewer" if s == "review" else "builder") == role]
            order = _pool_order(c, cli, role)
            lead_picked = False
            for key in order:
                ent = _acctstate_entry(f, cli, key)
                week, five = guardlast(f, key, "stored") or (None, None)
                wblk, fblk = _guard_row_blocked(cli, c, week, five)
                blocked = wblk or fblk
                is_lead = (ent is None and not blocked and not lead_picked and _acct_exists(f, cli, key))
                if is_lead:
                    lead_picked = True
                status = _acct_status(ent, blocked, is_lead)
                id_key = (key or None) if cli == "claude" else key
                if id_key in by:
                    for u in r_uses:
                        if u not in by[id_key]["uses"]:
                            by[id_key]["uses"].append(u)
                    if by[id_key]["status"] == "standby" and status == "in use":
                        by[id_key]["status"] = status
                else:
                    row = _acct_entry(h, cli, r_uses[0], key, status)
                    for u in r_uses[1:]:
                        if u not in row["uses"]:
                            row["uses"].append(u)
                    if ent is not None:
                        row["until"] = ent["until"]
                    by[id_key] = row
    return [by[k] for k in sorted(by, key=lambda k: (k is not None, str(k or "")))]


def reading(f, acct):
    """reading(): the account's reading, asked anew when LIMIT_TTL old (no GitHub folder), else the last."""
    lim = os.path.join(f.st, "limit.jsonl")
    if not f.github:
        _ask(f, acct, lim)
    return guardlast(f, acct, "health")


def _ask_codex(f, acct):
    alias = _acct_alias(acct)
    codex_home, file_store = _codex_login_home(f, alias)
    if not codex_home:
        return
    codex_bin = f.which("codex") if hasattr(f, "which") and callable(f.which) else None
    if not codex_bin:
        return
    try:
        dash = healthin.dashboard(f)
        cx_cache = dash.accounts_cache(f.home, f.o.get("cache"))
        app = dash._requests._codex_cached_read(cx_cache, codex_home, time.time(), binary=codex_bin, file_store=file_store)
    except (ImportError, OSError, ValueError):
        return
    if not app or not isinstance(app.get("readAt"), str) or reset_time(app["readAt"]) is None:
        return
    o = {"time": app["readAt"], "account": acct}
    if isnum(app.get("usedPct")):
        o["pct"] = app["usedPct"]
        if isinstance(app.get("resetsAt"), str) and app["resetsAt"]:
            o["resetsAt"] = app["resetsAt"]
    five = app.get("fiveHour") if isinstance(app.get("fiveHour"), dict) else None
    if five and isnum(five.get("usedPct")):
        o["fiveHourPct"] = five["usedPct"]
        if isinstance(five.get("end"), str) and five["end"]:
            o["fiveHourResetsAt"] = five["end"]
    if "pct" not in o and "fiveHourPct" not in o:
        return
    (prev,) = records.ask(f.st, [("limit", [acct])])
    if prev:
        try:
            if loads(prev[-1]).get("time") == o["time"]:
                return
        except ValueError:
            pass
    records.append(f.st, "limit", enc(o))
    records.keep(f.st, "limit", 4000, 2000)


def _ask(f, acct, lim):
    import fcntl
    if _acct_cli(acct) == "codex":
        _ask_codex(f, acct)
        return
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
            seven = body.get("seven_day") if isinstance(body.get("seven_day"), dict) else {}
            five = body.get("five_hour") if isinstance(body.get("five_hour"), dict) else {}
            pct = seven.get("utilization")
            five_pct = five.get("utilization")
        except (OSError, subprocess.TimeoutExpired, ValueError, AttributeError):
            return
        if not isnum(pct) and not isnum(five_pct):
            return
        ev_at = reset_time(body.get("readAt"))
        o = {"time": iso_time(ev_at) if ev_at is not None else todate(time.time()), **({"account": acct} if acct else {})}
        if isnum(pct):
            o["pct"] = pct
        if isinstance(seven.get("resets_at"), str):
            o["resetsAt"] = seven["resets_at"]
        if isnum(five_pct):
            o["fiveHourPct"] = five_pct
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
        if _acct_cli(a) != "claude":
            continue
        path = acctdir(f, a)
        if path and usage.in_backoff(usage.account_cache(folder, path)[1], time.time()):
            return True
    return False


def _format_guard_row(cli, c, week, five, *, blocked=False, ask=False):
    g, short = _cli_thresholds(c, cli)
    wblk, fblk = _guard_row_blocked(cli, c, week, five)
    use_five = short is not None and (g is None or (fblk and not wblk) or (not week and bool(five)))
    rd = five if use_five else (week or five)
    if not rd:
        return None
    out = {**rd, "cli": cli, "threshold": short if rd.get("window") == "five_hour" else g,
           "weeklyThreshold": g, "fiveHourThreshold": short,
           "weeklyReading": week.get("pct") if isinstance(week, dict) else None,
           "fiveHourReading": five.get("pct") if isinstance(five, dict) else None,
           "fiveHourResetsAt": five.get("resetsAt") if isinstance(five, dict) else None,
           "fiveHourAvailable": (isinstance(five, dict) and "pct" in five) or rd.get("fiveHourAvailable", False),
           "blocked": blocked}
    if ask:
        if rd.get("stale") is False:
            out["state"] = "fresh"
        elif rd.get("stale") and (wblk or fblk):
            out["state"] = "stale-held"
    return out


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


def _eval_cli_guard(h, cli, pairs, ask):
    """Evaluate one CLI's active subscription roles into (blocked_row, best_ok_row, accounts_seen)."""
    f, c = h.f, h.control if isinstance(h.control, dict) else {}
    g, short = _cli_thresholds(c, cli)
    has_pool = _pool_list(c, cli) is not None
    roles = sorted({"reviewer" if s == "review" else "builder" for s, _ in pairs})
    if not has_pool:
        accts = sorted({a for _, a in pairs})
        if not accts:
            return None, None, []
        week, five = guardleaders(f, accts, ask)
        wblk, fblk = _guard_row_blocked(cli, c, week, five)
        held = wblk or fblk
        rd = _format_guard_row(cli, c, week, five, blocked=held, ask=ask)
        return (rd if held else None), (None if held else rd), accts
    seen = []
    blk_week = blk_five = best_ok = None
    for role in roles:
        has_ok = has_unk = False
        ok_rung = unk_rung = None
        role_guards = []
        for key in _pool_order(c, cli, role):
            if key not in seen:
                seen.append(key)
            if not _acct_exists(f, cli, key):
                continue
            if _acctstate_entry(f, cli, key) is not None:
                continue
            rows = reading(f, key) if ask else guardlast(f, key, "stored")
            week, five = rows if rows else (None, None)
            wblk, fblk = _guard_row_blocked(cli, c, week, five)
            if wblk or fblk:
                row = _format_guard_row(cli, c, week, five, blocked=True, ask=ask)
                if row:
                    role_guards.append((wblk, row))
                continue
            rd = _format_guard_row(cli, c, week, five, blocked=False, ask=ask)
            w_fresh = isinstance(week, dict) and week.get("stale") is False
            f_fresh = isinstance(five, dict) and five.get("stale") is False
            is_ok = (g is None and short is None) or w_fresh or (g is None and f_fresh)
            if is_ok and not has_ok:
                has_ok = True
                ok_rung = rd
            elif not is_ok and not has_unk:
                has_unk = True
                unk_rung = rd
        if has_ok or has_unk:
            pick = ok_rung if has_ok else unk_rung
            if pick and (best_ok is None or (isnum(pick.get("pct")) and (not isnum(best_ok.get("pct")) or pick["pct"] > best_ok["pct"]))):
                best_ok = pick
        elif role_guards:
            role_guards.sort(key=lambda x: (not x[0], x[1].get("resetsAt") or "9999"))
            is_w, row = role_guards[0]
            if is_w:
                blk_week = row if blk_week is None else blk_week
            else:
                blk_five = row if blk_five is None else blk_five
    return (blk_week or blk_five), best_ok, seen


def guardread(h, ask=False):
    """Evaluate Claude and Codex subscription guards with pool rollover, preferring weekly holds over five-hour holds."""
    c = h.control if isinstance(h.control, dict) else {}
    cl_on = c.get("guard") is not None or c.get("guard5h") is not None or _pool_list(c, "claude") is not None
    cx_on = c.get("codexGuard") is not None or c.get("codexGuard5h") is not None or _pool_list(c, "codex") is not None
    all_accts = []
    blk_week = blk_five = best_ok = None
    for cli, enabled in (("claude", cl_on), ("codex", cx_on)):
        if not enabled:
            continue
        pairs = subaccts(h) if cli == "claude" else codex_subaccts(h)
        blk, ok, seen = _eval_cli_guard(h, cli, pairs, ask)
        all_accts.extend(seen)
        if blk:
            if blk.get("window") == "five_hour":
                blk_five = blk_five or blk
            else:
                blk_week = blk_week or blk
        elif ok and (best_ok is None or (isnum(ok.get("pct")) and (not isnum(best_ok.get("pct")) or ok["pct"] > best_ok["pct"]))):
            best_ok = ok
    rd = blk_week or blk_five or best_ok
    if not ask:
        return rd or None
    if not all_accts:
        return {"state": "no-subscription"}
    held = bool(blk_week or blk_five)
    if not held and backoff(h.f, all_accts):
        return {**(rd or {}), "state": "backoff"}
    if not rd:
        return {"state": "never-read"}
    return rd
