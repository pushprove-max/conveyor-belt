# SPDX-License-Identifier: Apache-2.0
"""The snapshot in one process (snapbuild(), commands/snapshot.sh, runs it after snapfacts()): each input of
snapmain.out() read from its source with this package's readers, then the record ("> $d/out") and what the shell adds to
it before it prints it (snaptail.py).

Usage: python3 -S -m pylib.snapshot <state folder> <key>=<value>...    (from conveyor/; stdb_rpc -m snapshot runs it
       in the daemon, its folder the state folder)

The keys are facts.py's: the daemon has not the caller's environment. The record is printed as jq -c prints it (with
times=1, the build's stage times then go on one line of stderr: snaptimes()); exit 1
when the card records cannot be copied or checked, 2 for a call refused (a key not known, a needed one missing).

The files it reads and writes are the shell's, with the names and formats it gives them (the kept copy of the card
records: records.py; indexed panels and full export: summaries.py).
It calls git and gh only where the shell does."""
import contextlib
import functools
import hashlib
import json
import os
import re
import sys
import threading
import time
from types import SimpleNamespace

from .. import cardruns, daycost, locks, summaries, tables, views
from ..rowsview import issuepick
from . import (
    acts,
    bench,
    cards,
    growwaits,
    health,
    healthin,
    healthrun,
    hostcli,
    issues,
    jqv,
    livefiles,
    metrics,
    parts,
    procs,
    queued,
    records,
    release,
    rowsio,
    snapcost,
    snapdefs,
    snapmain,
    snapneeds,
    snaptail,
    suite,
    tabs,
    testkeys,
    tests,
    timerates,
    wakes,
)
from . import control as readcontrol
from .facts import Facts, PackError, Refused, parse, readjson, readtext
from .jqv import JqError, alt, enc, fromdate, isnum, tostring
from .metrics import guardwindows
from .rellimit import NONE, rellimit
from .rellimit import held as relheld
from .testfiles import testowners
from .upnext import expanded, pending, resumedsplits, upnext

USAGE = "usage: python3 -S -m pylib.snapshot <state folder> <key>=<value>..."
# The keys that name a path: in the daemon each is checked with its mine().
PATHS = ("main", "cards", "host", "home", "github", "notes", "counts", "versions", "claudesettings", "codexhome", "agydata", "cache",
         "presets0", "presets", "snaphook", "stages")
# One snapshot at a time in a process: TZ (the tz key) is the process's own.
LOCK = threading.Lock()
# The build's stages on its snaptimes line (snaptimes()), in order: parts is the build's time less the others before
# write, which is the record's print.
STAGES = ("records", "rows", "archive", "tests", "pricing", "history", "parts", "write")


@contextlib.contextmanager
def zone(tz):
    """TZ set to tz while the snapshot is made (the days are local days); nothing for an empty tz."""
    old = os.environ.get("TZ")
    if tz:
        os.environ["TZ"] = tz
        time.tzset()
    try:
        yield
    finally:
        if tz:
            if old is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = old
            time.tzset()


def run(folder, args, mine=lambda p: p):
    """Print the snapshot of the state folder and return the exit status."""
    try:
        o = parse(args)
    except Refused as e:
        print(e, file=sys.stderr)
        return 2
    for k in PATHS:
        if o.get(k):
            mine(o[k])
    f = Facts(mine(folder), o)
    with LOCK, zone(o.get("tz", "")):
        procs.TIMES.clear()
        procs.STAGESFILE = o.get("stages") or ""
        t = time.monotonic()
        try:
            r = build(f, sys.stderr)
        except BaseException:
            # A build that raises still gives the stages it ran (the one it raised in too, procs.stage()), before
            # its traceback: the shell keeps them on the failed build's line (snappytimes).
            if o.get("times"):
                snaptimes(buildtimes(t), sys.stderr)
            raise
        ts = buildtimes(t)
    t = time.monotonic()
    try:
        if r is not None:
            print(enc(r), flush=True)
    finally:
        # A write that raises (no space left as stdout flushes) still gives the stages, its own write too, before
        # its traceback, as a build that raises does.
        if r is not None:
            ts["write"] = time.monotonic() - t
        if o.get("times"):
            snaptimes(ts, sys.stderr)
    return 1 if r is None else 0


def buildtimes(t):
    """The build's stages so far (procs.TIMES), with parts: the time since t (time.monotonic()) less the others."""
    ts = dict(procs.TIMES)
    ts["parts"] = max(0.0, time.monotonic() - t - sum(ts.values()))
    return ts


def snaptimes(ts, err):
    """The build's stage times on one line of err, as the shell reads it (snappytimes, commands/snapshot-times.sh):
    `snaptimes <stage>=<seconds, 3 decimals>...`, in STAGES' order, only the stages that ran."""
    print("snaptimes " + " ".join(f"{s}={ts[s]:.3f}" for s in STAGES if s in ts), file=err, flush=True)


def main(argv):
    if not argv or "=" in argv[0]:
        print(USAGE, file=sys.stderr)
        return 2
    return run(argv[0], argv[1:])


def build(f, err):
    """The snapshot of the inputs read now; None when they cannot be read, or the record cannot be made (said on
    err)."""
    saw = f.clockstr()
    cardruns.fresh()
    # Streaming a cold index must not pin the history in the per-build decode cache.
    token = cardruns.record_objects.set(None if f.o.get("panel") else {})
    try:
        if f.o.get("panel") in ("tests", "heals", "full"):
            return requested(f, err)
        try:
            if f.o.get("panel") == "live":
                out = build_live(f, err)
            else:
                got = inputs(f, err)
                if got is None:
                    return None
                i, k, pr, aj, tp, sp = got
                record = projection(i)
                out = snaptail.tail(f, record, k, saw, pr, aj, err, tp, sp)
            if out is None:
                return None
            home = f.o.get("codexhome") or os.path.join(f.home, ".codex")
            try:
                codex_spec = f.clibin.get("codex") or ("codex" if "codex" in (f.clinames or "").split() else None)
                codex_bin = f.which(codex_spec) if codex_spec else None
                cx_cache = healthin.dashboard(f).accounts_cache(f.home, f.o.get("cache"))
                usage = healthin.dashboard(f).codex(os.path.join(home, "sessions"), f.clock(), home=f.home,
                                                    cache_dir=cx_cache, binary=codex_bin)
                if usage["readAt"] or usage.get("error"):
                    out["codexLimit"] = usage
            except OSError as exc:
                print(f"conveyor: cannot read Codex usage: {exc}", file=err)
            agy_spec = f.clibin.get("antigravity") or ("agy" if "antigravity" in (f.clinames or "").split() else None)
            agy_bin = f.which(agy_spec) if agy_spec else None
            if agy_bin:
                ag_cache = healthin.dashboard(f).accounts_cache(f.home, f.o.get("cache"))
                try:
                    ag = healthin.dashboard(f).antigravity(ag_cache, f.clock(), binary=agy_bin)
                    if ag is not None:
                        out["antigravityLimit"] = ag
                except OSError as exc:
                    print(f"conveyor: cannot read Antigravity usage: {exc}", file=err)
            # Only the build host has the plan and self-heal ledgers for this checkout.
            try:
                now_ts = f.clock()
                dash = healthin.dashboard(f)
                out["cost"]["outside"] = dash.build_host_cost(f.st, now_ts)
                if hasattr(dash, "week_start"):
                    out["cost"]["outsideWeek"] = dash.build_host_cost(f.st, now_ts, since=dash.week_start(now_ts))
                exact = out["cost"].get("todayExact")
                if jqv.isnum(exact):
                    start_ts, end_ts = daycost.day_bounds(now_ts)
                    out["cost"]["daySpent"] = daycost.total(
                        f.st, exact, out["cost"].get("todayLeftOut") or 0, start_ts, end_ts, healthin.prices(f), dash
                    )
            except (OSError, ValueError, KeyError, TypeError) as exc:
                print(f"conveyor: cannot read plan and self-heal costs: {exc}", file=err)
            live = readcontrol(f.path("CONTROL"), os.path.join(f.code, "lib", "control-defaults.json"),
                               records.ctlfacts(f))
            return healthin.refreshmode(f, out, live)
        except JqError as e:
            print(f"conveyor: the snapshot's record cannot be made: {e}", file=err)
            return None
    finally:
        cardruns.record_objects.reset(token)


def projection(i):
    record = snapmain.out(i)
    record["foreman"] = i["foreman"]
    # tabs.finish consumes the private fields. Leave the projection inputs intact for reuse.
    record.update({key: dict(value) if isinstance(value, dict) else value for key, value in i.get("summary", {}).items()})
    if i.get("summary"):
        tabs.finish(record)
    return record


def livepart(k, name, key, make):
    """The selected card window owns this cache. Clock and non-card inputs can change independently."""
    old, value = k.livecache.get(name, (None, None))
    if old != key:
        value = make()
        k.livecache[name] = key, value
    return value


def liveprojection(i, k):
    """Reuse the projection between clock boundaries and update elapsed times at each read."""
    h = i["hs"]
    now = fromdate(h["time"])
    # A close timeout, a forecast sample leaving the week or a paused clock can change the projection.
    clock = (timerates.hstart(now), h["time"][11:16] if h.get("state") == "paused" else None,
             snapneeds.stopped(h),
             now if any(timerates.livestep(c, now) for c in i["all"][0] if c.get("live")) else None,
             sum((jqv.iso_epoch(r["time"]) or 0) >= now - 7 * 86400 for r in i["lim"]),
             sum(fromdate(r["time"]) + i["wait"] > now for r in i["pu"] if r.get("step") == "pushed"))
    fields = ("repo", "landingPr", "remoteCi", "unpushed", "pushError", "pushFails", "pushFailingSince", "loop", "state",
              "engineStopped", "before", "guard", "trackerType", "room", "only", "nowMax", "blocked", "waiting")
    push = jqv.g(h, "pushing", "cards"), jqv.g(h, "pushing", "stale")
    key = k.revs.get("live"), clock, push, {**i, "hs": tuple(h.get(name) for name in fields)}
    record = dict(livepart(k, "projection", key, lambda: projection(i)))
    # The projection adds names and filters replaced cards. Pass through fresh host readings on cache hits.
    record["health"] = health.withnames({**h, **{name: record["health"][name] for name in ("blocked", "waiting")}},
                                        {c["card"]: c["name"] for c in i["all"][0] if c.get("name")})
    if k.runs_at != now:
        needs = dict(record["needsYou"])
        for name in ("blocked", "waiting"):
            needs[name] = [row if row.get("push") or jqv.g(row, "metrics", "waitMaxSec") is None else
                           {**row, "metrics": {**row["metrics"], "waitMaxSec": row["metrics"]["waitMaxSec"] + now - k.runs_at}}
                           for row in needs[name]]
        record["needsYou"] = needs
    if record["time"] != h["time"]:
        m = record["metrics"]
        waits = i["all"][1]
        if waits:
            h24 = m["rates"]["h24"]
            m["today"]["waitMaxSec"] = metrics.waitseconds(waits, i["t0d"], now)
            m["week"]["waitMaxSec"] = metrics.waitseconds(waits, i["t0w"], now)
            m["rates"]["d7"]["totals"]["waitMaxSec"] = m["week"]["waitMaxSec"]
            h24["totals"]["waitMaxSec"] = metrics.waitseconds(waits, fromdate(h24["buckets"][0]["start"]), now)
        p = m["projection"]
        times = snapcost.forecast_times(p["queueEmptyHours"], p["dayUsd"], m["rates"]["h24"].get("usdPerHour"), now)
        record.update(time=h["time"], metrics={**m, "projection": {**p, **times}})
    # The belt carries both the current run and the total across retries.
    for card in record["belt"]:
        if card["totalSec"] is None:
            totals = card["metrics"]
            own = totals.get("thisRun", totals)
            elapsed = snapdefs.secof(card["pickedAt"], h["time"])
            totals["runSec"] += elapsed - own["runSec"]
            own["runSec"] = elapsed
    return record


def build_live(f, err):
    """Build the operational record without reading monthly runs or publishing history."""
    saw = f.clockstr()
    got = inputs(f, err, live=True)
    if got is None:
        return None
    i, k, pr, aj, tp, sp = got
    r = snaptail.tail(f, liveprojection(i, k), k, saw, pr, aj, err, tp, sp)
    m = r["metrics"]
    m["cards"] = [{a: x.get(a) for a in ("card", "issue", "state", "sha")} for x in m["cards"]]
    for row in r["declined"] + r["declinedRest"]:
        finding = row.get("finding")
        if isinstance(finding, str) and len(finding) > 2048:
            row["finding"] = finding[:2047] + "…"
    return r


def guarded(f, c, iss, daily):
    """The server's guarded list: each open issue with seats of its own whose accounts are at the guard (cardheld()),
    plus non-override issues when the project's default seats are held by account-state or (with overrides) the guard."""
    has_guard = any(c.get(k) is not None for k in ("guard", "guard5h", "codexGuard", "codexGuard5h"))
    has_pool = isinstance(c.get("accountOrder"), dict) and any(
        isinstance(c["accountOrder"].get(k), list) and c["accountOrder"][k] for k in ("claude", "codex"))
    open_ = {tostring(x.get("number")) for x in iss}
    cards_map = c.get("cards") if isinstance(c.get("cards"), dict) else {}
    free = procs.dfk(f.cards) if cards_map and (has_guard or has_pool) else None
    def_h = hostcli.Host(f, c)
    def_blk = hostcli.acctseatblocked(def_h)
    # Only expand a usage-guard hold into per-issue skips when an override exists (matching DEFGUARD in pickserver.sh),
    # so a global pause keeps the queue and forecast intact.
    if not def_blk and cards_map and (has_guard or has_pool):
        def_blk = healthin.statenow(f, c, hostcli.guardread(def_h), free, daily) == "paused by guard"
    out = []
    if def_blk:
        for x in iss:
            n = tostring(x.get("number"))
            if not re.fullmatch("[0-9]+", n):
                continue
            if n not in cards_map:
                out.append(int(n))
                continue
            h = hostcli.Host(f, c, n)
            if hostcli.acctseatblocked(h) or ((has_guard or has_pool) and healthin.statenow(f, c, hostcli.guardread(h), free, daily) == "paused by guard"):
                out.append(int(n))
        return sorted(out)
    for n in sorted(cards_map):
        if not re.fullmatch("[0-9]+", n) or n not in open_:
            continue
        h = hostcli.Host(f, c, n)
        if hostcli.acctseatblocked(h) or ((has_guard or has_pool) and healthin.statenow(f, c, hostcli.guardread(h), free, daily) == "paused by guard"):
            out.append(int(n))
    return out


def issueinputs(iss):
    return [cards.drop(x, "readAt") for x in iss] if iss is not None else None


def keptpicks(f, c, iss, k, cs, old, landed, area, fu, builtl, only):
    """Keep the pick lists under the records and the live decisions that upnext and the Board lists read."""
    if iss is None:
        return None, None, None, None, None
    rw = relwait(f, iss, c, k)
    unread = (None, rw, None, None, None)
    if not isinstance(c, dict):
        return unread
    try:
        from . import heals
        o = {"mode": "", "all": "all", "ctl": c, "only": only, "sh": f.get("test.surveyHour"), "ow": f.get("owners") or [],
             "fu": fu, "prio": f.get("labels.priorities"), "area": area, "areaPaths": heals.areamap(f), "cards": f.cards,
             "np": f.get("labels.nonProductAreas"), "nobenefit": f.nobenefit, "built": builtl,
             "now": f.clock(), "guarded": guarded(f, c, iss, k.daily), "shuts": [f.shut, f.ownshut, f.engshut]}
        path = os.path.join(f.st, "overlap-waits.json")
        if os.path.exists(path):
            cover = readjson(path)
            if not isinstance(cover, dict):
                raise JqError(f"cannot read covering cards from {path}")
            o["cover"] = cover
        o["off"] = parts.offlanded(f, [x["sha"] for x in cs if isinstance(x, dict) and x.get("issue") == 0
                                       and x.get("step") == "landed" and isinstance(x.get("sha"), str)])
        # Only the local hour affects survey eligibility. Hash the source lines instead of encoding every card.
        labelled = issues.labelled(f, builtl) if any(builtl in cards.labels(x) for x in iss) else {}
        # A fresh read matters only when it clears a follow-up or resumed split wait.
        resumed = resumedsplits(cs + old)
        waits = [cards.filingnow(cs, cards.readat(iss)), [pending(resumed, x) for x in iss]]
        h = hashlib.sha256(enc([issueinputs(iss), waits, {**o, "now": time.localtime(o["now"]).tm_hour}, rw, landed, labelled,
                                testkeys.stats(testkeys.engine(f))]).encode("utf-8", "surrogateescape"))
        if hasattr(k, "rows"):
            h.update(enc([k.revs["live"], parts.days(f.clock())[0]]).encode())
        else:
            for text in (k.ended or "", "\n".join(k.cards), "\n".join(k.retried)):
                h.update(b"\0")
                h.update(text.encode("utf-8", "surrogateescape"))
    except (PackError, JqError, TypeError, AttributeError, OSError):
        return unread

    def make():
        try:
            ua = upnext(iss, cs, old, o, binpath=getattr(f, "binpath", None))
        except (PackError, JqError, TypeError, AttributeError, OSError):
            return None
        return picklists(ua, rw, area, fu, iss, builtl, labelled)

    return parts.keyed(f, "picks", h.hexdigest(), make) or unread


def relwait(f, iss, c, k):
    """The active limit with its version, empty if the fix set cannot be read. None while the limit is off."""
    try:
        rl = rellimit(f, iss, c, k.cards, k.ended)
    except (OSError, ValueError, TypeError, AttributeError) as exc:
        print(f"conveyor: cannot read the release limit: {exc}", file=sys.stderr)
        rl = NONE
    r = readjson(os.path.join(f.cards, "release", "run.json"))
    v = r.get("version") if isinstance(r, dict) else None
    # While a run holds the release hold, its own version (relhold(), lib/push.sh): a new run waits there for a
    # landing or a push under way before relstart() writes it, and run.json still names the last release then.
    hv = (readtext(os.path.join(f.st, "release.hold")) or "").strip()
    if hv and "\n" not in hv and relheld(f):
        v = hv
    if not isinstance(rl, dict) or not isinstance(v, str):
        return None
    return {"issues": rl.get("issues"), "cards": alt(rl.get("cards"), []), "version": v}


def picklists(ua, rw, area, fu, iss, builtl, labelled):
    """The queue and next picks under the current release hold."""
    try:
        q = cards.queue(ua, rw, area, fu)
    except JqError:
        q = None
    try:
        nx = cards.nextup(ua, rw)
        bl = cards.built(iss, builtl, labelled)
    except JqError:
        nx = bl = None
    return [ua, rw, q, nx, bl]


def tacards(f):
    """tt: the cards with no GitHub issue (TACARDS) by card (tac: body, filed, filedUrl) and by id (tid: the card it
    has now and all its cards), and queued, the entries (None when the record is not read)."""
    v = readjson(os.path.join(f.st, "testactions", "cards.json"))
    if not isinstance(v, dict):
        return {"tac": {}, "tid": {}, "queued": None}
    es = [x for x in v["cards"] if isinstance(x, dict)] if isinstance(v.get("cards"), list) else []
    tac = {x["card"]: {"body": alt(x.get("body"), None), "filed": alt(x.get("filed"), None), "filedUrl": alt(x.get("filedUrl"), None)}
           for x in es if isinstance(x.get("card"), str)}
    tid = {}
    for x in es:
        if isinstance(x.get("id"), str):
            was = alt(x.get("was"), [])
            if not isinstance(was, list):
                tid = {}
                break
            tid[x["id"]] = {"card": alt(x.get("card"), None), "all": [y for y in [x["id"], x.get("card"), *was] if isinstance(y, str)]}
    return {"tac": tac, "tid": tid, "queued": es if isinstance(v.get("cards"), list) else None}


def ftcards(f, tt=None):
    """Tests page cards for fulltest closed-card checks: the list, [] when absent, or None when unreadable."""
    queued = (tacards(f) if tt is None else tt)["queued"]
    if queued is not None:
        return queued
    return [] if not os.path.exists(os.path.join(f.st, "testactions", "cards.json")) else None


def far(f):
    """(cf, cp): queuedfar()'s and queuedparents()'s answers as kept in the GitHub folder (None with none), else read
    now (queued.py)."""
    if not f.github:
        return queued.far(f)
    return tuple(readjson(os.path.join(f.github, n)) for n in ("cardfar", "cardparents"))


def machine(f):
    """(the test-slot pool, None when it cannot be read; ts: its slots in use of how many)."""
    tp = f.o.get("testpool")
    try:
        pool = procs.Pool(f, {**os.environ, **({"CONVEYOR_TEST_POOL": tp} if tp else {})})
    except OSError:
        return None, None
    try:
        return pool, {"used": pool.used(), "of": pool.n}
    except OSError:
        return pool, None


def limits(f, acct):
    """The readings of the account the next card will use (stdb ask limit)."""
    try:
        (ls,) = records.ask(f.st, [("limit", [acct])])
    except (OSError, ValueError, LookupError):
        return []
    return records.loads(ls)


def pushedto(f, c):
    """The commits the remote has (atorigin(): the last push that worked and the remote's branch), after health read
    the remote and the branch into the facts."""
    return [a for a in (healthin.pushedsha(f, c), f"refs/remotes/{f.o.get('remote', '')}/{f.o.get('branch', '')}") if a]


def builtin_prices_key(f):
    try:
        dl = healthin.dashboard(f)
    except OSError as exc:
        print(f"conveyor: cannot load the price table: {exc}", file=sys.stderr)
        return None
    builtins = {k: sorted(v) if isinstance(v, set) else v for k, v in dl._BUILTINS.items()}
    prices = json.dumps([builtins, dl.PRICES_FROM], sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(prices.encode()).hexdigest()


def summary_config(f):
    _, yes, lintyes = f.names()
    return {"consts": rowsio.consts(f, yes, lintyes), "prices": healthin.prices(f),
            "builtins": builtin_prices_key(f)}


def putback(f, err):
    with contextlib.suppress(FileNotFoundError):
        if os.path.getsize(f.path("QUARANTINE")) > 0:
            return records.putback(f, err)
    return True


def copied(f, err):
    """(the open issues, the copy, the control record) after the set-aside records went back; None when the copy
    cannot be taken or checked."""
    building = f.o.get("panel") not in ("full", "tests", "heals")
    iss = issues.snapissues(f) if building else None
    try:
        if f.o.get("panel") != "tests" and not putback(f, err):
            return None
        k, rc = records.copy(f, iss, err, summary_config(f))
    except (OSError, ValueError) as exc:
        print(f"conveyor: cannot copy the card records: {exc}", file=err)
        return None
    # Only the snapshot writer signals the copy barrier. A panel read can run alongside it.
    if building:
        procs.snaphook(f, "copied")
    if rc == 3:
        iss = None
    # The control record as the copy read it, before the card records (records.copy()), never the live file: a split's
    # hold read after the copy would show its umbrella held with no split line in the records.
    c = None if k.control is None else readcontrol(f.path("CONTROL"), os.path.join(f.code, "lib", "control-defaults.json"),
                                                   records.ctlfacts(f), k.control)
    cache = cardruns.record_objects.get()
    if cache is not None:
        for lines in (k.cards, k.retried, (k.ended or "").split("\n")):
            for line in lines:
                cache.setdefault(line, cardruns.MISS)
    if not records.check(f, k, err):
        return None
    return iss, k, c


def writenotes(f, pnm):
    """The foreman folder and its parsed notes; writes the formatted notes file when f.o['notes'] is set."""
    folder = parts.foremandir(f)
    pn, nf = parts.notes(folder, pnm)
    if f.o.get("notes"):
        with contextlib.suppress(OSError), open(f.o["notes"], "w", encoding="utf-8") as fh:
            fh.write(nf + "\n")
    return folder, pn


def live_lane_counts(f, k, since):
    research = parts.research_prices(f)
    if not research:
        return {}
    dashboard = healthin.dashboard(f)
    projects, worktree = research["projects"], research["worktree"]
    files = dashboard.lane_transcripts(projects, since)
    key = worktree, {path: (st.st_size, st.st_mtime_ns, st.st_ctime_ns) for path, st in files}

    def count():
        kept = parts.lane_path(f)
        with parts.PRICE_LOCK:
            dashboard.private_mode(kept)
            return dashboard.lane_models(projects, worktree, since, kept)

    return livepart(k, "lane_counts", key, count)


def closewait(f):
    wait = f.tun("closeWait")
    return wait + 300 if isnum(wait) else None


def pickrecords(f, c, k, ended, only, iss, area, fu, builtl):
    def cardlines(lines):
        return [r for r in records.loads(lines) if not issuepick(r.get("card"), r.get("issue"))]

    current, old = cardlines(k.cards), cardlines(k.retried)
    landed = records.landedtsv(f)
    history = landed + ended + current
    ua, rw, q, nx, bl = keptpicks(f, c, iss, k, history, old, landed, area, fu, builtl, only)
    grouped = {}
    for row in current:
        grouped.setdefault(row["card"], []).append(row)
    allowed = expanded(only, iss or [], history) if only is not None else None
    ended_ids = {x["card"] for x in ended}
    queued = release.redqueued(f, k.reds, grouped, ended_ids, pushedto(f, c))
    return current, {"pickRecords": grouped, "allowed": allowed, "history": history, "old": old, "ended": ended_ids,
                     "ua": ua, "rw": rw, "q": q, "next": nx, "built": bl,
                     "repairs": queued, "rq": [{"title": r["title"], "sha": r["sha"]} for r in queued]}


def snapshot_host(f, c, err):
    host = hostcli.Host(f, c)
    try:
        hostcli.hostclis(host, due=not f.github)
    except (OSError, ValueError) as exc:
        print(f"conveyor: cannot read or refresh {host.clisfile()}: {exc}", file=err)
        return None
    return host


def requested(f, err):
    """Build only the requested panels. Use the live record for Board context and harm status."""
    panel = f.o["panel"]
    name = "snapshot.json" if panel == "full" else "snapshot.live.json"
    snap = readjson(os.path.join(f.st, name))
    if not isinstance(snap, dict):
        print(f"conveyor: cannot read {name} for {panel}", file=err)
        return None
    if panel == "tests":
        if not putback(f, err):
            return None
        # Read control before the records, as in records.copy. Keep one WAL snapshot for both readers.
        c = readcontrol(f.path("CONTROL"), os.path.join(f.code, "lib", "control-defaults.json"), records.ctlfacts(f))
        config = summary_config(f)
        with contextlib.ExitStack() as stack:
            with locks.held(f.state + ".checked.lock"), tables.turn(f.st):
                db = stack.enter_context(contextlib.closing(tables.opened(f.st, ["cards", "retried"], config=config)))
                # Release any sync writer before scanning files or waiting at the publication hook.
                db.commit()
                stack.enter_context(db)
                db.execute("BEGIN")
                ready = (summaries.current(db, f.st, config, older=True) and not db.execute("SELECT 1 FROM invalid LIMIT 1").fetchone()
                         and not any(db.execute(f"SELECT 1 FROM {src} WHERE card IS NULL LIMIT 1").fetchone() for src in summaries.SOURCES))
            if ready:
                k = SimpleNamespace(db=db, revs=summaries.revisions(db))
                return panels(f, snap, k, c)
    got = copied(f, err)
    if got is None:
        return None
    _, k, c = got
    return panels(f, snap, k, c)


def panels(f, snap, k, c):
    panel = f.o["panel"]
    day, since = parts.days(f.clock())[:2]
    r = {"control": c, "modelSettings": snap.get("modelSettings")}
    if panel != "tests":
        common = tabs.commonkey(f, day)
    if panel != "heals":
        ks = testkeys.keys(f, k, c, since)
        defs, refs = (None, None) if hasattr(k, "db") else parts.keyed(f, "owners", ks.owners, lambda: list(testowners(f)))
        k.actions = acts.actrecords(os.path.join(f.st, "testactions"))
        tp = tests.parts(f, ks, c, since, defs, refs, k.actions)
        sp = suite.parts(f, k, c, machine(f)[0], ks.tests if hasattr(k, "db") else None)
        snaptail.testsin(f, r, tp, sp)
        if panel == "tests":
            tabs.details(f, r["tests"])
            running = set((snap.get("testSummary") or {}).get("running", ()))
            rows = (r["tests"] or {}).get("files", [])
            for i, row in enumerate(rows):
                if row["file"] in running:
                    if isinstance(row, views.PrintedRow):
                        rows[i] = row = views.loads(row.raw)
                    row["running"] = True
            opened = (snap.get("open") or {}).get("issues")
            if isinstance(opened, list):
                r["open"] = {"issues": [{"issue": x.get("issue")} for x in opened]}
    if panel != "tests":
        records_key, hs, _ = tabs.revisions(f, k, c, common)
        rev = (snap.get("partRevs") or {}).get("heals")
        r["selfheals"] = parts.keyed(f, "heals", tabs.digest(hs, records_key, snap.get("snapshotAt"), rev),
                                     lambda: tabs.heals.healssnap(f, k.cards, k.ended, snap, getattr(k, "actions", None)))
    if panel == "full":
        del r["control"], r["modelSettings"]
    return r


def inputs(f, err, *, live=False):
    """(snapmain.out()'s inputs (Snap's i), the copy, the prices part, the archive's review and picked lines, the Tests
    page's parts: tests.parts(), the suite's and the benchmarks' parts: suite.parts() and bench.parts()),
    read now; None when the card records cannot be copied or checked."""
    with procs.stage("records"):
        got = copied(f, err)
    if got is None:
        return None
    iss, k, c = got
    _, yes, lintyes = f.names()
    cst = rowsio.consts(f, yes, lintyes)
    procs.snaphook(f, "rows")
    with procs.stage("rows"):
        if hasattr(k, "rows"):
            rows = k.rows["cards"] if "cards" in k.rows else rowsio.rows(k.cards, cst)
            old = k.rows["retried"] if "retried" in k.rows else rowsio.rows(k.retried, cst)
        elif k.export is None:
            arch, rows, archive = rowsio.from_records(k.archat, k.cards, cst)
            older, recent, _ = rowsio.from_records(k.retryat, k.retried, cst)
            old = older + recent
        else:
            arch, rows, old, archive = k.export
    pool, ts = machine(f)
    host = snapshot_host(f, c, err)
    if host is None:
        return None
    lv = {"live": livefiles.live(f.cards), "proof": livefiles.proofs(f.cards), "testout": livefiles.testouts(f.cards)}
    k.daily = functools.cache(functools.partial(healthin.dayspent, f, k.cards + k.retried))
    h, says = healthrun.health_(f, k, c, iss, host, lv, pool)
    models = h.get("models")
    acct = c.get("account") if isinstance(c, dict) and isinstance(c.get("account"), str) else ""
    ended = records.loads((k.ended or "").split("\n"))
    ht = int(fromdate(h["time"]))
    day, since, prev, t0d, t0w, t0p = parts.days(ht)
    opened = {x["number"] for x in iss or []}
    if hasattr(k, "rows"):
        keep = {r["card"] for r in k.arch if r.get("issue") in opened}
        allrows, apushes, ajudged = k.arch + rows, k.apushes, k.ajudged
    else:
        with procs.stage("archive"):
            allrows = arch + rows
            apushes, ajudged = rowsio.archpush(archive), rowsio.judgedline(archive)
            keep = {r["card"] for r in allrows if r.get("issue") in opened}
    # The parked cards' limit is at the cap the running loop counts at (turnsay(), lib/run.sh), which a run's own limit
    # can set below the control record's. With no loop, or none that has counted yet, it is at the control record's; with
    # no control record that reads, health says so and has no cap: the parked cards then get the least limit. says is
    # health's own read of loop.json: a second read here could give the cap of a later turn than its builder count.
    aways, offcaps = livefiles.aways(f.cards), livefiles.offcaps(f.cards, (says or {}).get("cap") or h.get("builderCap") or 0)
    redtitles = livefiles.redtitles(k.reds)
    movedout = f.o.get("movedout") or ""
    al = rowsio.withlive(allrows, old, models, lv["live"], lv["proof"], aways, offcaps, redtitles, movedout)
    every, wait = f.tun("sample"), closewait(f)
    if not isnum(every) or not isnum(wait):
        print(f"conveyor pack: {f.pack}: the tunables sample and closeWait do not read", file=err)
        return None
    with procs.stage("pricing"):
        if live:
            # A push leaves the card's step at landed. An open PR may carry it past both rate windows.
            keep.update(x["card"] for x in h.get("unpushed") or [])
            keep.update(r["card"] for r in al if r.get("issue") in opened)
            lp = h.get("landingPr")
            if lp:
                keep.update(lp["carried"])
                keep.update(x["card"] for x in health.pushedpr(healthrun.recs(f, k)[0]) if x["pr"] == lp["number"])
            al = [r for r in al if not jqv.g(r, "x", "endAt") or fromdate(r["x"]["endAt"]) >= t0p
                  or r.get("step") == "blocked" and not jqv.g(r, "x", "retried") or r["card"] in keep]
            # The median changes when a step leaves the rolling window. Estimates also name its UTC date.
            since30 = ht - 30 * 86400
            lane_counts = live_lane_counts(f, k, since30)
            inforce = healthin.prices(f)
            pricekey = (ht // 86400, al, lane_counts, inforce, parts.pricelists(f, inforce),
                        sum(fromdate(s["time"]) >= since30 for r in al for s in r.get("steps") or [] if s.get("time")))
            pc, pr, pricedok = livepart(k, "prices", pricekey, lambda: parts.priced(f, al, lane_counts=lane_counts))
            if not pricedok:
                k.livecache.pop("prices")
        else:
            pc, pr, pricedok = parts.priced(f, al)
    # Price standalone calls with the same table, then keep them out of card counts and the belt.
    asks = [r for r in pc if r.get("steps") and r["steps"][0]["step"] == "ask"]
    if asks:
        pc = [r for r in pc if r not in asks]
    cf, cp = far(f)
    area, fu, builtl = f.text("labels.areaPrefix"), f.text("labels.followup"), f.text("labels.built")
    current, picks = pickrecords(f, c, k, ended, h["only"], iss, area, fu, builtl)
    # A progress write changes neither the ledger nor the Board's key for asking for it.
    history = k.revs["history"] if k.revs else ([x for x in current if x.get("step") in records.ENDSTEPS
                                               and x["step"] != "picked"], k.retried, k.archat)
    k.ledger = tabs.digest(day, history, k.pushes, k.declined, healthin.prices(f), jqv.g(pr, "builtIn"))
    lines = current + picks["old"]
    onm, soff = parts.onmain(f, rows, ended)
    # The keys of the kept Tests parts, read before any of them reads its inputs (testkeys.py); the test owners, kept
    # under theirs: the tests part and the flaky list read them.
    compact = live or f.o.get("panel") == "base"
    summary = {}
    if compact:
        summary, defs, refs = tabs.live(f, k, c, day)
    else:
        ks = testkeys.keys(f, k, c, since)
        defs, refs = parts.keyed(f, "owners", ks.owners, lambda: list(testowners(f)))
    np_, pnm = parts.noprice(f)
    folder, pn = writenotes(f, pnm)
    ww = f.text("foreman.waitWake")
    if live:
        runkey = pc, k.samples, every, yes
        k.runs_at, cs, waits = livepart(k, "runs", runkey, lambda: (ht, *metrics.cardruns(pc, ht, k.samples, every, yes, live=True)))
    else:
        procs.snaphook(f, "cardruns")
        cs, waits = metrics.cardruns(pc, ht, k.samples, every, yes)
    tp, sp = None, {}
    if compact:
        rem = (summary["testSummary"] or {}).get("removed", ())
    else:
        with procs.stage("tests"):
            k.actions = acts.actrecords(os.path.join(f.st, "testactions"))
            tp = tests.parts(f, ks, c, since, defs, refs, k.actions)
        rem = {x["file"] for x in (tp[0].get("files") or []) if isinstance(x, dict) and x.get("removed") is True} if isinstance(tp[0], dict) else ()
        sp = suite.parts(f, k, c, pool)
    tt = tacards(f)
    guardargs = k.readings, k.samples, k.guardlog, lines, every
    windows = livepart(k, "guards", guardargs, lambda: guardwindows(*guardargs)) if live else guardwindows(*guardargs)
    issues_read_at = cards.readat(iss, f.path("ISSUESREAD"))
    ft_cards = ftcards(f, tt)
    i = ({"hs": h, "control": c, "all": [cs, waits], "asks": asks, "max": f.maxreviews, "lim": limits(f, acct), "iss": iss, "tt": tt,
            "readings": k.readings, **picks, "live": lv["live"], "others": h.pop("others"),
            "fuch": parts.fufiles(f, tt["queued"]),
            "foreman": {"delivery": wakes.status(folder, ht)},
            "pn": pn, "day": day, "since": since, "prev": prev, "cap0": f.cap0, "lmax": f.lanesmax,
            "shuts": [f.shut, f.ownshut, f.engshut], "bwhy": f.bwhy, "fu": fu, "builtl": builtl, "yes": yes, "lintyes": lintyes,
            "privshut": f.o.get("privshut") or "",
            "prio": parts.pk(f, "labels.priorities", []), "cf": cf, "cp": cp,
            # The issues still filing follow-ups as the open issues were read (filingnow(), DEPS), each with its state
            # (filingstates()), from the card lines health read (health_() read them above): the queue's cards with no
            # GitHub issue wait on them.
            "fn": cards.filingstates(healthrun.recs(f, k)[0], issues_read_at),
            "rb": release.relbodies(f, c),
            "mt": parts.maintest(f, iss),
            "ft": parts.fulltest(f, iss, read_at=issues_read_at, card_lines=ended + healthrun.recs(f, k)[0], cards=ft_cards),
            "su": alt(release.suites(f, f.clock()), []), "rl": release.releasemain(f),
            "dr": release.driftof(f, *(k.drift or (k.cards, k.retried))),
            "fl": parts.flaky(f, ht, iss, defs, refs, c, rem), "eng": parts.engrefused(f), "wh": parts.wholefailed(f), "hd": parts.dropped(f),
            "tr": parts.testrulesburst(f), "np": np_, "smp": k.samples, "pu": k.pushes + apushes, "every": every,
            "t0d": t0d, "t0w": t0w, "t0p": t0p, "priced": pricedok, "m": models, "ow": parts.pk(f, "owners", []),
            "wait": wait, "nobenefit": f.nobenefit, "area": area, "settings": hostcli.modelsettings(host),
            "accts": cards.accounts(f.host), "ga": [x for x in hostcli.guardaccts(host) if x.get("cli") != "codex"], "pla": f.text("push.landAs"),
            "ppm": f.text("push.prMerge"), "pef": f.text("pick", "{}"), "efforts": f.efforts, "rr": parts.reports(f), "psp": parts.splitset(f), "prv": parts.reviewset(f),
            "pst": parts.presetlist(f), "sd": parts.suitedefaults(f), "ww": int(ww) if re.fullmatch("[1-9][0-9]*", ww) else 10, "ts": ts,
            "cr": release.checkrun(f), "soff": soff, "acts": acts.acts(f, current), "allp": parts.yespaths(f, k.yes),
            "reds": k.reds, "rp": growwaits.replaced(lines, iss, f.get("owners") or []), "unrec": cards.unrecorded(lines),
            "guardWindows": windows,
            "shots": parts.yesshots(f, k.yes), "onm": onm, "landable": parts.landable(f, rows)})
    i["summary"] = summary
    i["oldChoices"] = getattr(k, "oldChoices", {})
    return i, k, pr, ajudged, tp, {**sp, **bench.parts(f, host)}
