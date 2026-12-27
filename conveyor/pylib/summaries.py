# SPDX-License-Identifier: Apache-2.0
"""Derived card facts. All writes share the transaction of tables.sync."""
import functools
import gzip
import hashlib
import json
import os
import sys
import threading
import time
import zlib
from types import SimpleNamespace

from . import cardruns, pickhist, rowsview, views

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
 PRIMARY KEY(src,card,seq,file)) WITHOUT ROWID;
CREATE INDEX test_file ON test(file,at);
CREATE INDEX test_at ON test(at);
CREATE TABLE link(kind TEXT,a,b,card TEXT,src TEXT,PRIMARY KEY(src,card,kind,a,b)) WITHOUT ROWID;
CREATE INDEX link_a ON link(a);
CREATE INDEX link_b ON link(b);
CREATE TABLE archived(src TEXT,month TEXT,n INTEGER,card TEXT,step TEXT,line TEXT,
 PRIMARY KEY(src,month,n)) WITHOUT ROWID;
CREATE INDEX archived_card ON archived(src,card,month,n);
CREATE TABLE ended(n INTEGER PRIMARY KEY,card TEXT,issue INTEGER,at INTEGER,line TEXT,step TEXT);
CREATE INDEX ended_step ON ended(step);
CREATE INDEX ended_at ON ended(at);
CREATE INDEX ended_card ON ended(card);
CREATE INDEX ended_issue ON ended(issue);
CREATE INDEX IF NOT EXISTS last_step ON cardlast(step);
CREATE TABLE invalid(src TEXT,card TEXT,why TEXT,PRIMARY KEY(src,card)) WITHOUT ROWID
"""
SCHEMA_VERSION = hashlib.sha256(SCHEMA.encode()).hexdigest()
PRICE_LOCK = threading.RLock()


@functools.lru_cache(maxsize=1)
def version():
    from .snapshot import testhist
    h = hashlib.sha256(SCHEMA.encode())
    for path in (__file__, rowsview.__file__, views.__file__, views.schema.__file__, testhist.__file__):
        with open(path, "rb") as f:
            h.update(f.read())
    return h.hexdigest()


def revisions(db):
    return dict(db.execute("SELECT section,rev FROM revisions"))


def window(db, since, issues, previous=None):
    """The previous live revision is reusable within the same window and open issue set."""
    rev = revisions(db)
    if previous == rev["live"]:
        return rev, None
    query = """SELECT src,card FROM card WHERE open=1
               UNION SELECT src,card FROM card WHERE ended>=?
               UNION SELECT src,card FROM step WHERE at>=?
               UNION SELECT src,card FROM test WHERE at>=?"""
    ids = set(db.execute(query, (since, since, since)))
    for issue in issues:
        ids.update(db.execute("SELECT src,card FROM card WHERE issue=?", (issue,)))
        ids.update(db.execute("SELECT src,card FROM card WHERE card IN (SELECT b FROM link WHERE a=?)", (issue,)))
        ids.update(db.execute("SELECT src,card FROM link WHERE b=?", (issue,)))
    return rev, ids


def settings(db):
    row = db.execute("SELECT v FROM meta WHERE k='settings'").fetchone()
    return json.loads(row[0]) if row else None


def months(folder):
    from .snapshot.records import archnames
    arch = os.path.join(folder, "archive")
    return {name: list(pickhist.stat_key(os.path.join(arch, name)))
            for src in SOURCES for name in archnames(arch, src)}


def meta(db):
    if db.execute("SELECT 1 FROM sqlite_master WHERE name='meta'").fetchone():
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


def ensure(db, folder, config, check, *, strict=True):
    old = meta(db)
    key = json.dumps(config, sort_keys=True) if config else old.get("settings")
    files = months(folder)
    # Only snapshot consumers select the fold code. Raw clients can outlive an engine upgrade.
    changed = old.get("version") != SCHEMA_VERSION or (config and old.get("code") != version()) or old.get("settings") != key
    repair = config and not changed and db.execute("SELECT 1 FROM foreign_fold LIMIT 1").fetchone()
    before = json.loads(old.get("months", "{}"))
    path = os.path.join(folder, pickhist.SOURCES["ended"])
    stamp = list(pickhist.stat_key(path))
    prior = json.loads(old.get("ended", "null"))
    current = not changed and not repair and files == before and prior == stamp
    if check or current:
        return current
    if changed:
        previous = revisions(db) if old else {}
        for table in ("meta", "foreign_fold", "revisions", "card", "step", "hour", "test", "link", "archived", "invalid", "ended"):
            db.execute(f"DROP TABLE IF EXISTS {table}")
        for sql in SCHEMA.split(";"):
            db.execute(sql)
        epoch = max(time.time_ns(), max(previous.values(), default=0) + 1)
        db.executemany("INSERT INTO revisions VALUES (?,?,'')", [(s, epoch) for s in SECTIONS])
        db.execute("INSERT INTO meta VALUES ('version',?)", (SCHEMA_VERSION,))
        db.execute("INSERT INTO meta VALUES ('code',?)", (version(),))
        if key:
            db.execute("INSERT INTO meta VALUES ('settings',?)", (key,))
        before = {}
        prior = None
    # A damaged archive must not prevent raw card reads and writes. Never publish a partial month.
    db.execute("SAVEPOINT archives")
    try:
        if prior != stamp:
            endlog(db, path, prior, stamp)
        if files != before:
            for name in sorted(files.keys() | before.keys()):
                if files.get(name) == before.get(name):
                    continue
                path = os.path.join(folder, "archive", name)
                src = name.split("-")[0]
                db.execute("DELETE FROM archived WHERE src=? AND month=?", (src, name))
                if name in files:
                    loadmonth(db, src, name, path)
            db.execute("INSERT OR REPLACE INTO meta VALUES ('months',?)", (json.dumps(files),))
    except (OSError, EOFError, zlib.error, ValueError) as exc:
        db.execute("ROLLBACK TO archives")
        problem = f"cannot index {path}: {exc}"
        if strict:
            raise OSError(problem) from exc
        print(f"state.py: {problem}", file=sys.stderr)
        files = before
    db.execute("RELEASE archives")
    if changed or files != before:
        for src in SOURCES:
            refresh(db, src, None)
    if repair:
        for src in SOURCES:
            dirty = db.execute("SELECT card FROM foreign_fold WHERE src=?", (src,)).fetchall()
            if dirty:
                refresh(db, src, None, dirty)


def loadmonth(db, src, name, path):
    with gzip.open(path, "rt", encoding="utf8") as stream:
        for n, line in enumerate(stream, 1):
            if not line.strip():
                continue
            try:
                x = json.loads(line)
                if not isinstance(x, dict):
                    raise TypeError("expected a card record")
            except (TypeError, ValueError) as exc:
                raise ValueError(f"line {n}: {exc}") from exc
            db.execute("INSERT INTO archived VALUES (?,?,?,?,?,?)",
                       (src, name, n, x.get("card"), x.get("step"), line.rstrip("\n")))


def bump(db, sections, src):
    db.executemany("UPDATE revisions SET rev=rev+1,pos=? WHERE section=?", [(src, s) for s in sections])


def keys(db, src, start):
    if start is not None:
        return db.execute(f"SELECT DISTINCT card FROM {src} WHERE n>? AND card IS NOT NULL", (start,))
    return db.execute(f"SELECT card FROM {src} WHERE card IS NOT NULL UNION SELECT card FROM card WHERE src=? "
                      "UNION SELECT card FROM archived WHERE src=? AND card IS NOT NULL UNION SELECT card FROM invalid WHERE src=?",
                      (src, src, src))


def refresh(db, src, start, dirty=None):
    config = settings(db)
    foreign = meta(db)["code"] != version()
    sections = set()
    touched = keys(db, src, start) if dirty is None else dirty
    for (cid,) in touched:
        prior = db.execute("SELECT linesum,archived FROM card WHERE src=? AND card=?", (src, cid)).fetchone()
        # Never extend a fold made with different code. The snapshot owner replays just these cards.
        if foreign or dirty is not None or db.execute("SELECT 1 FROM foreign_fold WHERE src=? AND card=?", (src, cid)).fetchone():
            prior = None
            if foreign:
                db.execute("INSERT OR IGNORE INTO foreign_fold VALUES (?,?)", (src, cid))
            else:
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
                from .snapshot.rowsio import movedout
                archive = True
                # A restart before the trim can publish the same picked run twice.
                if raw[0] in raw[1:] and json.loads(raw[0]).get("step") == "picked":
                    n = raw.index(raw[0], 1)
                    while raw[:n] == raw[n:2 * n]:
                        raw = raw[n:]
                lines = movedout(raw, set(lines)) + lines
        digest = prior[0] if partial else ""
        for line in lines:
            digest = hashlib.sha256((digest + line).encode()).hexdigest()
        if prior == (digest, archive):
            continue
        if prior and prior[0] == digest:
            db.execute("UPDATE card SET archived=? WHERE src=? AND card=?", (archive, src, cid))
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


def materialize(db, src, cid, fold, lines, digest, archive, config, sections):
    from .snapshot.records import ENDSTEPS
    from .snapshot.testhist import Owners, testruns
    # Until the first snapshot supplies project reasons, leave those classifications unset.
    consts = config["consts"] if config else {"max": float("inf"), "shut": [], "nodeps": "\0", "yes": "\0", "lintyes": "\0"}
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
            for run in testruns([x], []):
                db.execute("INSERT INTO test VALUES (?,?,?,?,?,?,?,?)",
                           (src, x.get("issue"), cid, seq, cardruns.epoch(run["time"]), run["file"],
                            run["file"] not in failed if failed else x.get("result") in ("ok", "pass"),
                            run["sec"] if run["sec"] is not None else run["cpu"]))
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


def costs(db, key, row, ended, config):
    from .snapshot import healthin
    hours = {}
    def bucket(at):
        return hours.setdefault(at // 3600 * 3600, [0., 0., 0])
    if ended is not None and row["step"] == "landed":
        bucket(ended)[2] = 1
    if row["steps"]:
        code = os.path.dirname(os.path.dirname(__file__))
        with PRICE_LOCK:
            healthin.dashboard(SimpleNamespace(code=code)).card_costs(
                {"cards": [row], "prices": config["prices"] if config else {}})
    for seq, s in enumerate(row["steps"]):
        at = cardruns.epoch(s["time"])
        tokens = sum((s.get("tokens") or {}).values())
        db.execute("INSERT INTO step VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                   (*key, seq, at, s["step"], s.get("model"), s.get("usd"), tokens, bool(s.get("estimate")), views.enc(s)))
        if at is not None:
            h = bucket(at)
            h[0] += s.get("usd") or 0
            h[1] += s.get("ran", s.get("sec")) or 0
    db.executemany("INSERT INTO hour VALUES (?,?,?,?,?,?,?)", [(*key, at, *v) for at, v in hours.items()])
