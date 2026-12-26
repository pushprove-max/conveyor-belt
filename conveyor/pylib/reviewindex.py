# SPDX-License-Identifier: Apache-2.0
"""Review positions and accepted finding candidates for willcheck, in the state transaction."""
import gzip
import json
import os
import re
import sqlite3
import sys
import zlib

from . import cardruns, pickhist


def create(db):
    if db.execute("SELECT count(*) FROM sqlite_master WHERE type='table' AND "
                  "name IN ('review_sources','reviews','review_findings')").fetchone()[0] == 3:
        return
    db.execute("CREATE TABLE IF NOT EXISTS review_sources (src TEXT PRIMARY KEY, stamp TEXT, n INTEGER)")
    db.execute("CREATE TABLE IF NOT EXISTS reviews (src TEXT, n INTEGER, card TEXT, time TEXT, PRIMARY KEY(src,n))")
    db.execute("CREATE INDEX IF NOT EXISTS review_order ON reviews(card,time,src,n)")
    db.execute("CREATE TABLE IF NOT EXISTS review_findings (src TEXT, n INTEGER, pos INTEGER, path TEXT, "
               "time TEXT, finding TEXT)")
    db.execute("CREATE INDEX IF NOT EXISTS finding_path ON review_findings(path,time)")
    db.execute("CREATE INDEX IF NOT EXISTS finding_source ON review_findings(src)")
    # An emptied or missing index must not leave a current source stamp behind.
    for table in ("reviews", "review_findings"):
        db.execute(f"CREATE TRIGGER IF NOT EXISTS invalidate_{table} AFTER DELETE ON {table} BEGIN "
                   "UPDATE review_sources SET stamp=NULL WHERE src=old.src; END")
        db.execute(f"DELETE FROM {table}")
    db.execute("DELETE FROM review_sources")


def clear(db, src):
    for table in ("review_findings", "reviews", "review_sources"):
        db.execute(f"DELETE FROM {table} WHERE src=?", (src,))


def findings(items):
    if isinstance(items, list):
        for item in items:
            if isinstance(item, dict) and isinstance(item.get("finding"), str):
                yield item["finding"]


def accepted(record):
    judge = record.get("judge")
    if not isinstance(judge, dict):
        judge = {}

    if isinstance(judge.get("accepted"), list):
        yield from findings(judge["accepted"])
    elif not isinstance(record.get("reused"), str):
        tail = record.get("tail")
        if tail is None or tail is False:
            tail = record.get("reason")
        if isinstance(tail, str):
            declined = set(findings(judge.get("declined")))
            for line in tail.split("\n"):
                if re.match(r"^\s*\[P[0-9]+\]", line) and line not in declined:
                    yield line


# Index every possible location, including the one after a LIMIT CONFLICT prefix.
# shown() chooses the first after limitcut and validates absolute worktree paths with repopath.
LOCATION = re.compile(r"(?<![A-Za-z0-9_./-])([A-Za-z0-9_./-]+):[0-9]")


def add(db, src, n, record):
    card = record.get("card")
    if record.get("step") != "review" or not isinstance(card, str):
        return
    time = record.get("time")
    if not isinstance(time, str):
        time = ""
    db.execute("INSERT INTO reviews VALUES (?,?,?,?)", (src, n, card, time))
    for pos, finding in enumerate(accepted(record)):
        paths = set()
        for path in LOCATION.findall(finding):
            path = path.removeprefix("./")
            paths.add("/" + path.rsplit("/", 1)[-1] if path.startswith("/") else path)
        db.executemany("INSERT INTO review_findings VALUES (?,?,?,?,?,?)",
                       ((src, n, pos, path, time, finding) for path in paths))


def live(db, table, previous=None, *, rebuild=False):
    # Source prefixes break ties in the old scan order, including equal timestamps across a retry.
    src = "2" if table == "retried" else "3"
    stamp = json.dumps(db.execute("SELECT size,sum FROM files WHERE name=?", (table,)).fetchone())
    old = db.execute("SELECT stamp,n FROM review_sources WHERE src=?", (src,)).fetchone()
    if not rebuild and old and old[0] == stamp:
        return
    if old and previous and old[0] == json.dumps(previous):
        start = old[1]
    else:
        clear(db, src)
        start = 0
    for n, line in db.execute(f"SELECT n,line FROM {table} WHERE n>? AND step='review'", (start,)):
        add(db, src, n, cardruns.record(line))
    db.execute(f"INSERT OR REPLACE INTO review_sources SELECT ?,?,coalesce(max(n),0) FROM {table}", (src, stamp))


def archive(db, path, src, mark):
    key = pickhist.stat_key(path)
    old = db.execute("SELECT stamp,n FROM review_sources WHERE src=?", (src,)).fetchone()
    offset = n = 0
    with open(path, "rb") as raw:
        if old and old[0]:
            before, checksum = json.loads(old[0])
            if before == list(key):
                return
            _, size, inode, _ = before
            if inode == key[2] and size < key[1] and mark(raw, size) == checksum:
                offset, n = size, old[1]
        if not offset:
            clear(db, src)
        stamp = json.dumps((key, mark(raw, key[1])))
        raw.seek(offset)
        with gzip.GzipFile(fileobj=raw) as stream:
            for line in stream:
                if b'"review"' not in line:
                    continue
                try:
                    record = json.loads(line.decode("utf-8", "replace"))
                except ValueError:
                    continue  # The legacy reader uses fromjson? on archive lines.
                if isinstance(record, dict):
                    n += 1
                    add(db, src, n, record)
    db.execute("INSERT OR REPLACE INTO review_sources VALUES (?,?,?)", (src, stamp, n))


def archives(db, folder, month, mark):
    root = os.path.join(folder, "archive")
    try:
        names = os.listdir(root)
    except FileNotFoundError:
        names = []
    current = set()
    for name in names:
        match = re.fullmatch(r"(cards|retried)-([0-9]{4}-[0-9]{2})\.jsonl\.gz", name)
        if match and match[2] >= month:
            src = ("0" if match[1] == "cards" else "1") + name
            current.add(src)
            archive(db, os.path.join(root, name), src, mark)
    for (src,) in db.execute("SELECT src FROM review_sources WHERE src<'2'").fetchall():
        if src not in current:
            clear(db, src)


def query(db, paths, first, last, unknown):
    db.execute("CREATE TEMP TABLE IF NOT EXISTS wanted (path TEXT PRIMARY KEY)")
    db.execute("DELETE FROM wanted")
    db.executemany("INSERT OR IGNORE INTO wanted VALUES (?)",
                   ((key,) for p in paths for key in (p, "/" + p.rsplit("/", 1)[-1])))
    db.execute("CREATE TEMP TABLE IF NOT EXISTS omitted (n INTEGER PRIMARY KEY)")
    db.execute("DELETE FROM omitted")
    db.executemany("INSERT INTO omitted VALUES (?)", ((n,) for n in unknown))
    # Count all rounds before this position, even expired, reused and empty reviews.
    return db.execute("""
        SELECT DISTINCT r.time,r.card,
          (SELECT count(*) FROM reviews a WHERE a.card=r.card
           AND (a.time,a.src,a.n)<=(r.time,r.src,r.n)
           AND (a.src!='3' OR a.n NOT IN omitted)) AS round, f.finding,f.pos
        FROM review_findings f JOIN reviews r USING(src,n)
        WHERE f.path IN wanted AND f.time BETWEEN ? AND ?
          AND (r.src!='3' OR r.n NOT IN omitted)
        ORDER BY f.pos""", (first, last))


def run(folder, args, tables, is_unknown):
    try:
        live_tables = ["cards", "retried"]
        db = tables.opened(folder, live_tables, write=True)
        with db:
            create(db)
            first, last, names, nums = args
            archives(db, folder, first[:7], tables.mark)
            for table in live_tables:
                live(db, table)
            unknown = []
            for n in nums.split(",") if nums else ():
                row = db.execute("SELECT line FROM cards WHERE n=?", (n,)).fetchone()
                if row and is_unknown(row[0]):
                    unknown.append(n)
            for time, card, number, finding, _ in query(db, json.loads(names), first, last, unknown):
                print(json.dumps({"time": time, "card": card, "round": number, "finding": finding}))
    except (OSError, EOFError, sqlite3.Error, zlib.error, ValueError) as e:
        print(f"state.py: cannot read review findings: {e}", file=sys.stderr)
        return 1
    return 0
