# SPDX-License-Identifier: Apache-2.0
"""Build a second generation in state.db. Only copy prepared batches under the WAL writer lock."""
import contextlib
import gzip
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
import zlib

from . import cardruns, locks, pickhist, rowsview, tables, views
from . import summaries as s

NAMES = re.findall(r"CREATE TABLE (\w+)", s.SCHEMA)
OUTPUT = ("card", "step", "test", "link", "hour", "invalid")
BATCH = 128


def discard(db, prefix):
    # DROP of a large table frees all its pages in one transaction.
    for name in NAMES:
        table = prefix + name
        columns = list(db.execute(f"PRAGMA main.table_info({table})"))
        if not columns:
            continue
        pk = ",".join(r[1] for r in sorted(columns, key=lambda r: r[5]) if r[5])
        while db.execute(f"DELETE FROM main.{table} WHERE ({pk}) IN "
                         f"(SELECT {pk} FROM main.{table} LIMIT {BATCH})").rowcount:
            pass
        db.execute(f"DROP TABLE main.{table}")


def setup(db, goal):
    discard(db, "old_")
    db.execute("CREATE TABLE IF NOT EXISTS building(k TEXT PRIMARY KEY,v TEXT)")
    saved = dict(db.execute("SELECT k,v FROM building"))
    key = json.dumps([goal["version"], goal["code"]])
    if saved.get("goal") == key:
        return saved
    # Once cleanup starts, a stopped build can no longer resume the superseded generation.
    db.execute("DELETE FROM building")
    discard(db, "next_")
    with db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("INSERT INTO building VALUES ('goal',?)", (key,))
        db.execute("CREATE TABLE IF NOT EXISTS pending(id INTEGER PRIMARY KEY AUTOINCREMENT,src TEXT,card TEXT,UNIQUE(src,card))")
        db.execute("DELETE FROM pending")
        # Index names stay with a generation across ALTER TABLE RENAME.
        tag = f"g{time.time_ns()}_"
        for sql in s.SCHEMA.split(";"):
            sql = sql.replace("CREATE TABLE ", "CREATE TABLE next_").replace("CREATE INDEX ", "CREATE INDEX " + tag)
            db.execute(sql.replace(" ON ", " ON next_"))
        db.execute("CREATE INDEX IF NOT EXISTS last_step ON cardlast(step)")
        db.executemany("INSERT INTO next_meta VALUES (?,?)", goal.items())
        for src in s.SOURCES:
            for event, row in (("INSERT", "new"), ("DELETE", "old")):
                db.execute(f"""CREATE TRIGGER IF NOT EXISTS build_{src}_{event} AFTER {event} ON {src}
                    WHEN {row}.card IS NOT NULL BEGIN
                    INSERT OR REPLACE INTO pending(src,card) VALUES ('{src}',{row}.card); END""")
    return {}


def checkpoint(db, name, pos):
    db.execute("INSERT OR REPLACE INTO building VALUES (?,?)", (name, str(pos)))


class MemberRange(io.FileIO):
    """Keep a concurrent gzip append for the next pass, even if it starts before EOF."""
    end: int

    def read(self, size=-1):
        remaining = self.end - self.tell()
        return super().read(remaining if size < 0 else min(size, remaining))

    def readinto(self, buf):
        return super().readinto(memoryview(buf)[:self.end - self.tell()])


def ingest(db, folder, goal, saved):
    for src in s.SOURCES:
        pos = int(saved.get(src, 0))
        while pos >= 0:
            rows = db.execute(f"SELECT n,card FROM {src} WHERE n>? ORDER BY n LIMIT ?", (pos, BATCH)).fetchall()
            pos = rows[-1][0] if rows else -1
            with db:
                db.execute("BEGIN IMMEDIATE")
                db.executemany("INSERT OR IGNORE INTO pending(src,card) VALUES (?,?)",
                               ((src, cid) for _, cid in rows if cid is not None))
                checkpoint(db, src, pos)
    files = json.loads(goal["months"])
    if any(k.endswith(".gz") and k not in files for k in saved):
        db.execute("DELETE FROM building WHERE k='goal'")
        raise OSError("cannot resume build after removal of a monthly archive")
    files["ended.jsonl"] = json.loads(goal["ended"])
    for name, stamp in files.items():
        path = os.path.join(folder, "archive", name)
        ended = name == "ended.jsonl"
        src = name.split("-")[0]
        before, start, offset, n = json.loads(saved.get(name, "[null,0,0,0]"))
        if before and before != stamp:
            if before[2] == stamp[2] and before[1] < stamp[1]:
                if offset == -1:
                    start, offset = before[1], 0
            elif ended:
                while db.execute("DELETE FROM next_ended WHERE n IN (SELECT n FROM next_ended LIMIT ?)", (BATCH,)).rowcount:
                    pass
                start = offset = n = 0
            else:
                db.execute("DELETE FROM building WHERE k='goal'")
                raise OSError(f"cannot resume replaced archive {path}")
        if offset == -1:
            continue
        if not stamp[0]:
            checkpoint(db, name, json.dumps([stamp, 0, -1, 0]))
            continue
        try:
            with MemberRange(path, "rb") as raw:
                raw.end = stamp[1]
                raw.seek(start)
                with (io.BufferedReader(raw) if ended else gzip.open(raw, "rb")) as stream:
                    stream.seek(start + offset if ended else offset)
                    for rows, pos in batches(stream, name, n):
                        with db:
                            db.execute("BEGIN IMMEDIATE")
                            if ended:
                                db.executemany("INSERT INTO next_ended VALUES (?,?,?,?,?,?)", rows)
                            else:
                                db.executemany("INSERT INTO next_archived VALUES (?,?,?,?,?,?)", rows)
                                db.executemany("INSERT OR IGNORE INTO pending(src,card) VALUES (?,?)",
                                               ((src, r[3]) for r in rows if r[3] is not None))
                            checkpoint(db, name, json.dumps([stamp, 0 if ended else start, *pos]))
        except (OSError, EOFError, zlib.error, ValueError, TypeError) as exc:
            raise OSError(f"cannot index {path}: {exc}") from exc


def batches(stream, name, n):
    ended = name == "ended.jsonl"
    src = name.split("-")[0]
    while True:
        rows = []
        done = False
        for _ in range(BATCH):
            raw = stream.readline()
            if not raw or ended and not raw.endswith(b"\n"):
                done = True
                break
            n += 1
            if not raw.strip():
                continue
            x = json.loads(raw)
            if not isinstance(x, dict):
                raise TypeError(f"line {n}: expected a card record")
            line = raw.decode().rstrip("\n")
            if ended:
                rows.append((n, x.get("card"), x.get("issue"), cardruns.epoch(x.get("time")), line, x.get("step")))
            else:
                rows.append((src, name, n, x.get("card"), x.get("step"), line))
        yield rows, (-1 if done else stream.tell(), n)
        if done:
            break


def extend(db, folder):
    """archwrite holds the archive lock and has synced the appended gzip members before the trim."""
    with db:
        db.execute("BEGIN IMMEDIATE")
        old = s.meta(db)
        if old.get("version") != s.SCHEMA_VERSION or not s.owns(folder, old):
            return
        before = json.loads(old["months"])
        files = s.months(folder)
        changed = [name for name in files if files[name] != before.get(name)]
        if before.keys() - files.keys() or any(name in before and (before[name][2] != files[name][2]
                                              or before[name][1] >= files[name][1]) for name in changed):
            return
        for name in changed:
            path = os.path.join(folder, "archive", name)
            n, = db.execute("SELECT coalesce(max(n),0) FROM archived WHERE month=?", (name,)).fetchone()
            touched = set()
            try:
                with open(path, "rb") as raw:
                    if name in before:
                        raw.seek(before[name][1])
                    with gzip.GzipFile(fileobj=raw) as stream:
                        for rows, _ in batches(stream, name, n):
                            db.executemany("INSERT INTO archived VALUES (?,?,?,?,?,?)", rows)
                            touched.update((r[3],) for r in rows if r[3] is not None)
            except (OSError, EOFError, zlib.error, ValueError, TypeError) as exc:
                raise OSError(f"cannot index {path}: {exc}") from exc
            s.refresh(db, name.split("-")[0], None, touched)
        db.execute("UPDATE meta SET v=? WHERE k='months'", (json.dumps(files, sort_keys=True),))


def fold(db):
    # The regular fold writes to connection-local tables. It can take arbitrarily long without a main write.
    for name in (*OUTPUT, "meta", "foreign_fold", "revisions"):
        db.execute(f"CREATE TEMP TABLE {name} AS SELECT * FROM next_{name} LIMIT 0")
    db.execute("INSERT INTO temp.meta SELECT * FROM next_meta")
    db.execute("CREATE TEMP VIEW archived AS SELECT * FROM next_archived")
    while True:
        with db:
            db.execute("BEGIN")
            batch = db.execute("SELECT id,src,card FROM pending ORDER BY id LIMIT 16").fetchall()
            if not batch:
                break
            for name in OUTPUT:
                db.execute(f"DELETE FROM temp.{name}")
            for src in s.SOURCES:
                s.refresh(db, src, None, [(cid,) for _, t, cid in batch if t == src], replay=True)
        with db:
            db.execute("BEGIN IMMEDIATE")
            # A concurrent change replaces the queue id. Keep that new id for another pass.
            for name in OUTPUT:
                db.executemany(f"DELETE FROM next_{name} WHERE src=? AND card=?", ((t, c) for _, t, c in batch))
                db.execute(f"INSERT INTO next_{name} SELECT * FROM temp.{name}")
            db.executemany("DELETE FROM pending WHERE id=?", ((i,) for i, _, _ in batch))
    db.execute("DROP VIEW temp.archived")
    for name in (*OUTPUT, "meta", "foreign_fold", "revisions"):
        db.execute(f"DROP TABLE temp.{name}")


def build(db, folder, goal, force=False):
    saved = setup(db, goal)
    while True:
        ingest(db, folder, goal, saved)
        fold(db)
        with db:
            db.execute("BEGIN IMMEDIATE")
            # Lines a foreign writer left unfolded would fail the check below at the end of each build.
            for src, in db.execute("SELECT src FROM unfolded").fetchall():
                tables.sync(db, folder, src)
            old = s.meta(db)
            if not force and not s.owns(folder, old):
                return False
            latest = s.target(folder, old, json.loads(goal["settings"] or "null"))
            if (latest["months"] != goal["months"] or latest["ended"] != goal["ended"]
                    or db.execute("SELECT 1 FROM pending LIMIT 1").fetchone()):
                goal = latest
                saved = dict(db.execute("SELECT k,v FROM building"))
                continue
            if goal != latest:
                return False
            db.executemany("UPDATE next_meta SET v=? WHERE k=?", [(goal[k], k) for k in ("months", "ended")])
            if not all(tables.sync(db, folder, src, check=True) for src in s.SOURCES):
                return False
            prev = s.revisions(db) if old else {}
            epoch = max(time.time_ns(), max(prev.values(), default=0) + 1)
            db.executemany("INSERT INTO next_revisions VALUES (?,?,'')", [(k, epoch) for k in s.SECTIONS])
            for src in s.SOURCES:
                for event in ("INSERT", "DELETE"):
                    db.execute(f"DROP TRIGGER build_{src}_{event}")
                stamp = pickhist.stat_key(os.path.join(folder, tables.TABLES[src]))
                db.execute("INSERT INTO next_meta VALUES (?,?)", (src, json.dumps(stamp)))
                db.execute("DELETE FROM unfolded WHERE src=?", (src,))
            for name in NAMES:
                if old:
                    db.execute(f"ALTER TABLE {name} RENAME TO old_{name}")
                db.execute(f"ALTER TABLE next_{name} RENAME TO {name}")
            db.execute("DROP TABLE pending")
            db.execute("DROP TABLE building")
        if old:
            discard(db, "old_")
        return True


def project(db, settings):
    """Apply snapshot settings to stored folds. Writers use the new settings from the first batch."""
    old = s.meta(db)
    if not settings:
        return
    config = json.loads(settings)
    pos = json.loads(old.get("project", '["",""]'))
    if old["settings"] != settings:
        pos = ["", ""]
        with db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("UPDATE meta SET v=? WHERE k='settings'", (settings,))
            db.execute("INSERT OR REPLACE INTO meta VALUES ('project',?)", (json.dumps(pos),))
    elif "project" not in old:
        return
    for name in ("step", "hour"):
        db.execute(f"CREATE TEMP TABLE {name} AS SELECT * FROM main.{name} LIMIT 0")
    while True:
        batch = db.execute("SELECT src,card,fold,ended FROM card WHERE (src,card)>(?,?) ORDER BY src,card LIMIT 16", pos).fetchall()
        if not batch:
            break
        changes = []
        for src, cid, raw, ended in batch:
            state = views.loads(raw)
            for entry in state["log"]:
                if entry.get("step") == "blocked":
                    entry.pop("stop", None)
                    stop = rowsview._stop(entry, config["consts"])
                    if stop:
                        entry["stop"] = stop
            row = rowsview.row(state, config["consts"])
            changes.append((views.enc(state), views.enc(row), src, cid, raw))
            s.costs(db, (src, row["issue"], cid), row, ended, config)
        with db:
            db.execute("BEGIN IMMEDIATE")
            # An append can extend a still unclassified fold. Retry that batch with the new lines.
            if db.executemany("UPDATE card SET fold=?,row=? WHERE src=? AND card=? AND fold=?", changes).rowcount != len(batch):
                db.rollback()
            else:
                for name in ("step", "hour"):
                    db.executemany(f"DELETE FROM main.{name} WHERE src=? AND card=?", (r[:2] for r in batch))
                    db.execute(f"INSERT INTO main.{name} SELECT * FROM temp.{name}")
                pos = batch[-1][:2]
                db.execute("UPDATE meta SET v=? WHERE k='project'", (json.dumps(pos),))
        for name in ("step", "hour"):
            db.execute(f"DELETE FROM temp.{name}")
    for name in ("step", "hour"):
        db.execute(f"DROP TABLE temp.{name}")
    with db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("DELETE FROM meta WHERE k='project'")
        s.bump(db, s.SECTIONS, "settings")


def follow(db, folder):
    """Add the new lines of the ended list to the present summaries."""
    path = os.path.join(folder, pickhist.SOURCES["ended"])
    try:
        with db:
            db.execute("BEGIN IMMEDIATE")
            before, stamp = json.loads(s.meta(db)["ended"]), list(pickhist.stat_key(path))
            if before != stamp:
                s.endlog(db, path, before, stamp)
    except (ValueError, OSError) as exc:
        raise OSError(f"cannot index {path}: {exc}") from exc


def ensure(db, folder, config, *, strict=True, force=False):
    try:
        older = s.old_rules(db, folder)
        if older:
            follow(db, folder)
        with locks.held(os.path.join(folder, "state.db.build.lock"), wait=False) as fd:
            old = s.meta(db)
            if not force and not s.owns(folder, old):
                return False
            goal = s.target(folder, old, config)
            if not force and old and "project" not in old and all(old.get(k) == v for k, v in goal.items() if k != "ended"):
                if old.get("ended") != goal["ended"]:
                    follow(db, folder)
                if config and db.execute("SELECT 1 FROM foreign_fold LIMIT 1").fetchone():
                    with db:
                        db.execute("BEGIN IMMEDIATE")
                        for src in s.SOURCES:
                            dirty = db.execute("SELECT card FROM foreign_fold WHERE src=?", (src,)).fetchall()
                            if dirty:
                                s.refresh(db, src, None, dirty, replay=True)
                return True
            # Empty and single-batch databases can initialize in the opening call.
            size = sum(pickhist.stat_key(os.path.join(folder, tables.TABLES[t]))[1] for t in s.SOURCES)
            size += json.loads(goal["ended"])[1]
            size += sum(x[1] * 32 for x in json.loads(goal["months"]).values())
            if not force and size > 16384:
                # The child inherits the nonblocking flock, never the caller's record locks or RPC pipes.
                log = os.path.join(folder, "state.db.build.log")
                with tempfile.TemporaryFile() as data, open(log, "a") as err:
                    data.write(json.dumps(goal).encode())
                    data.seek(0)
                    worker = subprocess.Popen([sys.executable, "-S", "-m", "pylib.summarybuild", os.path.abspath(folder)],
                                              cwd=os.path.dirname(os.path.dirname(__file__)), pass_fds=(fd,),
                                              start_new_session=True, stdin=data, stdout=subprocess.DEVNULL, stderr=err)
                    threading.Thread(target=worker.wait, daemon=True).start()
                using = "the summaries of the older rules" if older else "records"
                print(f"state.py: building summaries in background, using {using} (see {log})", file=sys.stderr)
                return False
            return rebuild(db, folder, goal, force)
    except BlockingIOError:
        return False
    except OSError as exc:
        if strict:
            raise
        print(f"state.py: {exc}", file=sys.stderr)
        return False


def rebuild(db, folder, goal, force=False):
    old = s.meta(db)
    if not force and old and all(old.get(k) == v for k, v in goal.items() if k != "settings"):
        project(db, goal["settings"])
        return True
    # A missing database needs the live cursors too. Never replay a current file just to change folds.
    for src in s.SOURCES:
        while True:
            with db:
                db.execute("BEGIN IMMEDIATE")
                if tables.sync(db, folder, src, check=True):
                    break
                tables.sync(db, folder, src, limit=BATCH)
    if not build(db, folder, goal, force):
        return False
    project(db, goal["settings"])
    return True


if __name__ == "__main__":
    with contextlib.closing(tables.connect(sys.argv[1])) as conn:
        if not rebuild(conn, sys.argv[1], json.load(sys.stdin)):
            sys.exit("The records changed during the build. The next read will update the summaries.")
