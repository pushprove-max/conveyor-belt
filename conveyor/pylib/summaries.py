# SPDX-License-Identifier: Apache-2.0
"""Derived card facts. Live updates share tables.sync's transaction. Builds commit in batches."""
import hashlib
import json
import os
import sys
import threading
from pathlib import Path
from types import SimpleNamespace

from . import cardruns, pickhist, rowsview, tables, views

SOURCES = ("cards", "retried")
SECTIONS = ("live", "history", "tests", "selfheals")
SCHEMA = """
CREATE TABLE meta(k TEXT PRIMARY KEY,v TEXT);
CREATE TABLE foreign_fold(src TEXT,card TEXT,PRIMARY KEY(src,card)) WITHOUT ROWID;
CREATE TABLE revisions(section TEXT PRIMARY KEY,rev INTEGER,pos TEXT);
CREATE TABLE card(src TEXT,issue INTEGER,card TEXT,archived INTEGER,open INTEGER,started INTEGER,ended INTEGER,
 linesum TEXT,fold TEXT,row TEXT,chosen INTEGER,branch INTEGER,PRIMARY KEY(src,card)) WITHOUT ROWID;
CREATE INDEX card_issue ON card(issue,started);
CREATE INDEX card_id ON card(card);
CREATE INDEX card_open ON card(src,card) WHERE open=1;
CREATE INDEX card_ended ON card(ended);
CREATE INDEX card_chosen ON card(issue,card) WHERE chosen=1;
CREATE INDEX card_branch ON card(ended) WHERE branch=1;
CREATE TABLE step(src TEXT,issue INTEGER,card TEXT,seq INTEGER,at INTEGER,kind TEXT,model TEXT,usd REAL,
 tokens INTEGER,estimated INTEGER,detail TEXT,PRIMARY KEY(src,card,seq)) WITHOUT ROWID;
CREATE INDEX step_at ON step(at);
CREATE TABLE hour(src TEXT,issue INTEGER,card TEXT,hour INTEGER,usd REAL,runsec REAL,landed INTEGER,
 PRIMARY KEY(src,card,hour)) WITHOUT ROWID;
CREATE INDEX hour_at ON hour(hour);
CREATE TABLE test(src TEXT,issue INTEGER,card TEXT,seq INTEGER,at INTEGER,file TEXT,ok INTEGER,sec REAL,
 linekey BLOB,timing TEXT,
 PRIMARY KEY(src,card,seq,file)) WITHOUT ROWID;
CREATE INDEX test_file ON test(file,at);
CREATE INDEX test_at ON test(at);
CREATE TABLE link(kind TEXT,a,b,card TEXT,src TEXT,PRIMARY KEY(src,card,kind,a,b)) WITHOUT ROWID;
CREATE INDEX link_a ON link(a);
CREATE INDEX link_b ON link(b);
CREATE TABLE archived(src TEXT,month TEXT,n INTEGER,card TEXT,step TEXT,line TEXT,
 PRIMARY KEY(month,n)) WITHOUT ROWID;
CREATE INDEX archived_card ON archived(src,card,month,n);
CREATE TABLE ended(n INTEGER PRIMARY KEY,card TEXT,issue INTEGER,at INTEGER,line TEXT,step TEXT);
CREATE INDEX ended_step ON ended(step);
CREATE INDEX ended_at ON ended(at);
CREATE INDEX ended_card ON ended(card);
CREATE INDEX ended_issue ON ended(issue);
CREATE TABLE invalid(src TEXT,card TEXT,why TEXT,PRIMARY KEY(src,card)) WITHOUT ROWID
"""
SCHEMA_VERSION = hashlib.sha256(SCHEMA.encode()).hexdigest()
RULE_VERSION = 23
PRICE_SCRIPT = Path(__file__).resolve().parents[2] / ".claude/scripts/dashboard_limit_pricing.py"
PRICE_LOCK = threading.RLock()


def version():
    return f"{SCHEMA_VERSION}:{RULE_VERSION}:{hashlib.sha256(PRICE_SCRIPT.read_bytes()).hexdigest()}"


def testkey(step):
    """Match a step even after the archive has dropped fields or reordered keys."""
    data = [step.get(k) for k in ("card", "time", "times", "clocks")]
    return hashlib.sha256(json.dumps(data, sort_keys=True).encode()).digest()


def revisions(db):
    return dict(db.execute("SELECT section,rev FROM revisions"))


def window(db, since, issues, previous=None):
    """The previous live revision is reusable within the same window and open issue set."""
    rev = revisions(db)
    if previous == rev["live"]:
        return rev, None
    query = """SELECT src,card FROM card WHERE open=1
               UNION SELECT src,card FROM card WHERE ended>=?
               UNION SELECT src,card FROM step WHERE at>=? AND at<?
               UNION SELECT src,card FROM test WHERE at>=?
               UNION SELECT src,card FROM hour WHERE hour>=?"""
    # Whole hours cover the window except for its first, possibly partial, hour.
    boundary = -(-since // 3600) * 3600
    ids = set(db.execute(query, (since, since, boundary, since, boundary)))
    for issue in issues:
        ids.update(db.execute("SELECT src,card FROM card WHERE issue=?", (issue,)))
        ids.update(db.execute("SELECT src,card FROM card WHERE card IN (SELECT b FROM link WHERE a=?)", (issue,)))
        ids.update(db.execute("SELECT src,card FROM link WHERE b=?", (issue,)))
    return rev, ids


def settings(db, *, building=False):
    table = "next_meta" if building else "meta"
    row = db.execute(f"SELECT v FROM {table} WHERE k='settings'").fetchone()
    return json.loads(row[0]) if row and row[0] is not None else None


def months(folder):
    from .snapshot.records import archnames
    arch = os.path.join(folder, "archive")
    return {name: list(pickhist.stat_key(os.path.join(arch, name)))
            for src in SOURCES for name in archnames(arch, src)}


def meta(db):
    if db.execute("SELECT 1 FROM sqlite_master WHERE name='meta' UNION ALL "
                  "SELECT 1 FROM sqlite_temp_master WHERE name='meta'").fetchone():
        return dict(db.execute("SELECT k,v FROM meta"))
    return {}


def endlog(db, path, before, stamp):
    """Index the compact archive list, including legacy cards with no monthly member."""
    start = before[1] if before and before[2] == stamp[2] and before[1] < stamp[1] else 0
    if not start:
        db.execute("DELETE FROM ended")
    if stamp[0]:
        with open(path, "rb") as stream:
            stream.seek(start)
            for raw in stream:
                if not raw.endswith(b"\n"):
                    stamp[1] = stream.tell() - len(raw)
                    break
                if raw.strip():
                    x = json.loads(raw)
                    if not isinstance(x, dict):
                        raise ValueError("expected an ended card record")
                    db.execute("INSERT INTO ended(card,issue,at,line,step) VALUES (?,?,?,?,?)",
                               (x.get("card"), x.get("issue"), cardruns.epoch(x.get("time")), raw.decode().rstrip("\n"), x.get("step")))
    db.execute("INSERT OR REPLACE INTO meta VALUES ('ended',?)", (json.dumps(stamp),))
    bump(db, SECTIONS, "ended")


def owns(folder, old):
    """The live loop owns the folds. Without one the first builder keeps them."""
    from .snapshot import facts, procs
    from .snapshot.healthin import HEX_COMMIT
    loop = facts.readjson(os.path.join(folder, "loop.json"))
    commit = loop.get("commit") if isinstance(loop, dict) else None
    if (isinstance(commit, str) and HEX_COMMIT.fullmatch(commit) and loop.get("state") != "stopped"
            and isinstance(loop.get("pid"), int) and procs.alive(loop["pid"], loop.get("started"))):
        here = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
        checkout = loop.get("checkout")
        return here == os.path.realpath(checkout) if checkout else os.path.basename(os.path.dirname(here)) == commit
    return not old or old["code"] == version()


def target(folder, old, config):
    return {"version": SCHEMA_VERSION, "code": version(),
            "settings": json.dumps(config, sort_keys=True) if config else old.get("settings"),
            "months": json.dumps(months(folder), sort_keys=True),
            "ended": json.dumps(pickhist.stat_key(os.path.join(folder, pickhist.SOURCES["ended"])))}


def old_rules(db, folder):
    """Whether only the rules changed: the owner extends the present summaries until their replacement is complete."""
    old = meta(db)
    return (old.get("version") == SCHEMA_VERSION and old["code"] != version() and "project" not in old
            and owns(folder, old))


def current(db, folder, config, *, older=False):
    """With older, summaries made by older rules count too. Snapshots read them while the replacement is built."""
    old = meta(db)
    if not old or old.get("version") != SCHEMA_VERSION:
        return False
    goal = target(folder, old, config)
    if old["code"] != goal["code"] and (older or not owns(folder, old)):
        goal["code"] = old["code"]
    # A foreign writer can advance the raw cursor while the folds still describe the previous file.
    if any(old.get(src) != json.dumps(pickhist.stat_key(os.path.join(folder, tables.TABLES[src]))) for src in SOURCES):
        return False
    return ("project" not in old and all(old.get(k) == v for k, v in goal.items())
            and not (config and db.execute("SELECT 1 FROM foreign_fold LIMIT 1").fetchone()))


def bump(db, sections, src):
    db.executemany("UPDATE revisions SET rev=rev+1,pos=? WHERE section=?", [(src, s) for s in sections])


def refresh(db, src, start, touched=None, *, replay=False):
    config = settings(db)
    sections = set()
    if touched is None:
        touched = db.execute(f"SELECT DISTINCT card FROM {src} WHERE n>? AND card IS NOT NULL", (start,))
    for (cid,) in touched:
        prior = db.execute("SELECT linesum,archived FROM card WHERE src=? AND card=?", (src, cid)).fetchone()
        # Never extend a fold made with different code. The snapshot owner replays just these cards.
        if replay or db.execute("SELECT 1 FROM foreign_fold WHERE src=? AND card=?", (src, cid)).fetchone():
            prior = None
            db.execute("DELETE FROM foreign_fold WHERE src=? AND card=?", (src, cid))
            sections.update(SECTIONS)
        partial = start is not None and prior and not prior[1]
        lines = [x for x, in db.execute(f"SELECT line FROM {src} WHERE card=? AND n>? AND step!='push' ORDER BY n",
                                        (cid, start if partial else 0))]
        archive = False
        if not partial:
            raw = [x for x, in db.execute("SELECT line FROM archived WHERE src=? AND card=? AND step!='push' ORDER BY month,n",
                                          (src, cid))]
            if raw:
                from .snapshot.rowsio import joined
                archive = True
                lines = joined(raw, lines)
        digest = prior[0] if partial else ""
        for line in lines:
            digest = hashlib.sha256((digest + line).encode()).hexdigest()
        if prior == (digest, archive):
            continue
        if prior and prior[0] == digest:
            db.execute("UPDATE card SET archived=?,open=0 WHERE src=? AND card=?", (archive, src, cid))
            sections.add("live")
            continue
        sections.add("live")
        if src == "retried" or prior and not partial:
            sections.add("history")
        if prior and not partial:
            sections.update(("tests", "selfheals"))
        if partial:
            fold = views.loads(db.execute("SELECT fold FROM card WHERE src=? AND card=?", (src, cid)).fetchone()[0])
        else:
            fold = rowsview.start(cid)
        for t in ("card", "step", "hour", "link", "invalid") + (() if partial else ("test",)):
            db.execute(f"DELETE FROM {t} WHERE src=? AND card=?", (src, cid))
        if not lines:
            continue
        try:
            materialize(db, src, cid, fold, lines, digest, archive, config, sections)
        except (views.Refused, rowsview.JqError) as exc:
            # Raw tables must still answer check/quarantine for a refused card.
            db.execute("DELETE FROM test WHERE src=? AND card=?", (src, cid))
            db.execute("INSERT INTO invalid VALUES (?,?,?)", (src, cid, str(exc)))
    bump(db, sections, src)


def constants(config):
    # Until the first snapshot supplies project reasons, leave those classifications unset.
    return config["consts"] if config and config.get("consts") else {
        "max": float("inf"), "shut": [], "nodeps": "\0", "yes": "\0", "lintyes": "\0"}


def materialize(db, src, cid, fold, lines, digest, archive, config, sections):
    from .snapshot.records import ENDSTEPS
    from .snapshot.testhist import Owners, testruns
    consts = constants(config)
    for line in lines:
        seq = fold["an"]
        x, = views.records(line.encode(), seq + 1)
        if x.get("step") in ENDSTEPS and x.get("step") != "picked":
            sections.add("history")
        if x.get("step") in ("test", "landed", "picked", "blocked", "review", "bugproof", "closed"):
            sections.add("tests")
        if x.get("step") in ("landed", "picked", "closed", "blocked", "filed", "review"):
            sections.add("selfheals")
        if x.get("step") == "test":
            owners = Owners({}, {})
            failure = owners.failedrun(x)
            failed = owners.failedfiles(failure) if failure else []
            linekey = testkey(x)
            for run in testruns([x], []):
                db.execute("INSERT INTO test VALUES (?,?,?,?,?,?,?,?,?,?)",
                           (src, x.get("issue"), cid, seq, cardruns.epoch(run["time"]), run["file"],
                            run["file"] not in failed if failed else x.get("result") in ("ok", "pass"),
                            run["sec"] if run["sec"] is not None else run["cpu"], linekey,
                            views.enc([run["cpu"], run["sec"]])))
        rowsview.fold(fold, x, consts)
    row = rowsview.row(fold, consts)
    data = row["x"]
    ended = cardruns.epoch(data["endAt"])
    issue = row["issue"]
    db.execute("INSERT INTO card VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
               (src, issue, cid, archive, not archive and src == "cards" and (ended is None or row["step"] == "blocked"),
                cardruns.epoch(row["startedAt"]), ended, digest, views.enc(fold), views.enc(row),
                data["pick"] is not None, data["branch"] is not None))
    if data["entry"]:
        db.execute("INSERT INTO link VALUES ('entry',?,?,?,?)", (data["entry"], cid, cid, src))
    links = [("followup", data["followups"]), ("asked", data["asked"]), ("split", data["split"])]
    links.extend(("grown", x["grown"]) for x in data["log"] if x.get("grown"))
    for kind, group in links:
        if isinstance(group, dict):
            group = (group.get("filed") or []) + (group.get("cards") or [])
        for target in group or []:
            db.execute("INSERT OR IGNORE INTO link VALUES (?,?,?,?,?)", (kind, issue, target, cid, src))
    costs(db, (src, issue, cid), row, ended, config)


def export_rows(db):
    """Keep the full export in archive then card order. Refused lines need the checked copy."""
    if db.execute("SELECT 1 FROM invalid LIMIT 1").fetchone() or any(
            db.execute(f"SELECT 1 FROM {src} WHERE card IS NULL AND step IS NOT 'push' LIMIT 1").fetchone()
            for src in SOURCES):
        return None
    arch, cards, retried = [], [], []
    for src, archived, row in db.execute("SELECT src,archived,row FROM card ORDER BY src,card"):
        target = retried if src == "retried" else arch if archived else cards
        target.append(views.loads(row))
    lines = [line for line, in db.execute(
        "SELECT line FROM archived WHERE src='cards' AND step IN ('push','pushed','review','picked','loopend') ORDER BY month,n")]
    return arch, cards, retried, lines


def priced_steps(db, folder, prices=None):
    from .snapshot import records, rowsio
    ready = current(db, folder, None) and not db.execute("SELECT 1 FROM foreign_fold LIMIT 1").fetchone()
    if ready:
        saved = settings(db)
        if prices is None or (saved["prices"] if saved else {}) == prices:
            if prices is None and saved is None:
                print("conveyor: card summaries have no pack prices yet, using built-in benchmark rates", file=sys.stderr)
            yield from (detail for detail, in db.execute("SELECT detail FROM step WHERE usd>0"))
            return
    if db.execute("SELECT 1 FROM sqlite_master WHERE name='next_meta'").fetchone():
        config = settings(db, building=True)
    else:
        config = settings(db) if meta(db) else None
    if prices is not None:
        config = {**(config or {}), "prices": prices}
    if not ready:
        why = "rebuilding card summaries" + ("" if config is not None else " without pack prices")
    else:
        why = "card summaries lack current pack prices"
    print(f"conveyor: {why}, reading benchmark prices from records", file=sys.stderr)
    arch = os.path.join(folder, "archive")
    for src in SOURCES:
        live = [line for line, in db.execute(f"SELECT line FROM {src} ORDER BY n")]
        paths = [records.archstat(os.path.join(arch, name)) for name in records.archnames(arch, src)]
        older, cards, _ = rowsio.from_records(paths, live, constants(config))
        for row in older + cards:
            price(row, config)
            for step in row["steps"]:
                if (step.get("usd") or 0) > 0:
                    yield views.enc(step)


def bench_prices(db, request, prices):
    """Mean session cost for each requested model, or all sessions for the empty name."""
    # Keep only the usage needed to estimate a model with no priced sessions.
    # Read the requested models after the scan so the shell can resolve the
    # builder and the saved recipes while SQLite reads the published steps.
    totals = {}
    steps = []
    if meta(db):
        # A rebuild writes next_step. Only step has finished prices.
        for usd, detail in db.execute("""
                SELECT usd, json_extract(detail,'$.pricedAs','$.time','$.usage','$.unread','$.step')
                FROM step WHERE usd>0"""):
            model, when, usage, unread, kind = json.loads(detail)
            for key in (("", model) if model else ("",)):
                total, count = totals.get(key, (0, 0))
                totals[key] = total + usd, count + 1
            steps.append((when, usage, unread, kind))
    models = json.load(request)
    if not isinstance(models, list) or not all(isinstance(m, str) for m in models):
        raise ValueError("benchmark models must be a JSON list of strings")
    result = {}
    for model in set(models):
        if model in totals:
            total, count = totals[model]
            result[model] = {"session": total / count}
        elif steps:
            with PRICE_LOCK:
                estimate = trial_mean(steps, model, prices)
            if estimate is not None:
                result[model] = {"session": estimate, "estimate": True}
        result.setdefault(model, {"session": None})
    return result


def trial_mean(steps, model, prices):
    """Reprice a single model's tokens without building a card's per-model report.
    As in work_cost, exclude unread estimates and keep the rate on each step's date."""
    from .snapshot import healthin
    pricing = healthin.dashboard(SimpleNamespace(code=str(Path(__file__).resolve().parents[1])))._pricing
    pricing._reset_builtins()
    pricing.use_prices(prices)
    rate = pricing.known(model)
    calc = pricing._CardPricing(False, None)
    amounts = []
    for when, usage, unread, kind in steps:
        step = {"time": when, "usage": usage, "unread": unread, "step": kind, "model": model}
        if calc.unread(step):
            continue
        counts = calc.nums(usage, ("input", "write", "write1h", "read", "output"))
        if rate and counts:
            usd = calc.single_usd(step, counts, rate)[0]
        else:
            usd = calc.usd(step, None)[0]
        if usd is not None:
            amounts.append(usd)
    return round(sum(amounts), 4) / len(amounts) if amounts else None


def price(row, config):
    from .snapshot import healthin
    if row["steps"]:
        code = os.path.dirname(os.path.dirname(__file__))
        with PRICE_LOCK:
            healthin.dashboard(SimpleNamespace(code=code)).card_costs(
                {"cards": [row], "prices": config["prices"] if config else {}})


def costs(db, key, row, ended, config):
    from .snapshot.metrics import tok
    hours = {}
    def bucket(at):
        return hours.setdefault(at // 3600 * 3600, [0., 0., 0])
    if ended is not None and row["step"] == "landed":
        bucket(ended)[2] = 1
    price(row, config)
    for seq, s in enumerate(row["steps"]):
        at = cardruns.epoch(s["time"])
        tokens = tok(s)
        db.execute("INSERT INTO step VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                   (*key, seq, at, s["step"], s.get("model"), s.get("usd"), tokens, bool(s.get("estimate")), views.enc(s)))
        if at is not None:
            h = bucket(at)
            h[0] += s.get("usd") or 0
            h[1] += s.get("ran", s.get("sec")) or 0
    db.executemany("INSERT INTO hour VALUES (?,?,?,?,?,?,?)", [(*key, at, *v) for at, v in hours.items()])
