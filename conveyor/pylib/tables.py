# SPDX-License-Identifier: Apache-2.0
"""The tables of the state database (<state folder>/state.db) and their files, for pylib/state.py; foreman/archive.py uses syncerror() alone, the daemon and the snapshot turn().

The history files of the state folder (TABLES below) are
tables of one SQLite database there: one row per line, in the file's order, with the fields the engine asks by as
columns (card, issue, step, time; indexed) and the whole line kept as it is in the file. The table cardlast holds the
latest row of each card in cards (its n, columns and line), written by triggers on cards in the same transaction as
the cards rows.

For the transition (a later card ends it, once no reader reads the files): every append goes to the file too, and the
files stay the truth. Each call first brings the tables it touches up to date with their files: the lines past what
the table holds are added (a first run imports every file whole), and a file shorter than that part, or whose first
or last bytes of that part changed (sync), was rewritten by hand and is imported anew, whole; the engine's own rewrites
(`retry`, the declined list, the samples' and readings' trims) go through `rewrite` and `keep`. So an edit by hand,
and a database lost or broken (it is made anew from the files), lose nothing. Only whole lines are read: a line
being written is read once it ends.
"""
import contextlib
import fcntl
import hashlib
import json
import os
import sqlite3
import sys

from . import cardruns, pickhist, reviewindex

TABLES = {"cards": "cards.jsonl", "retried": "retried.jsonl", "declined": "declined.jsonl",
          "samples": "samples.jsonl", "limit": "limit.jsonl", "guardlog": "guard-transitions.jsonl"}
# The end of an insert into cardlast: a card's row is replaced only by a later row (a higher n) of that card.
LATER = ("ON CONFLICT (card) DO UPDATE SET n = excluded.n, issue = excluded.issue, step = excluded.step, "
         "time = excluded.time, line = excluded.line WHERE excluded.n > cardlast.n")
# Per-folder request state [idle WAL connection, lock, requests, record cache],
# the folder used least lately first. MEMLOCK guards it and NEWLOCK makes each folder's lock: Free in a call of its
# own, which runs in one thread; FolderTurn in the daemon (pylib/daemon.py, its state module's setup).
MEMMAX = 32
MEMS: "dict[str, list]" = {}


class Free:
    """A lock that never waits, for one thread alone: no call of its own pays for the threading module."""
    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False


MEMLOCK, NEWLOCK = Free(), Free


def memory(folder, use=0):
    """folder's entry of MEMS, made if missing and moved last (used most lately), its count of requests changed by use;
    then the entries used least lately and by no request are dropped while MEMS holds more than MEMMAX."""
    with MEMLOCK:
        e = MEMS.pop(folder, None) or [None, NEWLOCK(), 0, {}]
        MEMS[folder] = e
        e[2] += use
        for k in [k for k, v in MEMS.items() if v[2] == 0 and k != folder][:max(0, len(MEMS) - MEMMAX)]:
            old = MEMS.pop(k)
            if old[0]:
                old[0].close()
        return e


@contextlib.contextmanager
def turn(folder):
    """The state module, record server and snapshot take turns under the folder's lock. Yield the folder's
    record cache for the record server. Never nested."""
    e = memory(folder, 1)
    try:
        with e[1]:
            if e[0] and pickhist.stat_key(os.path.join(folder, "state.db"))[2] != e[3]["inode"]:
                e[0].close()
                e[0] = None
            yield e[3]
    finally:
        memory(folder, -1)


def _migrate(db, version):
    if version == 0:
        db.execute("PRAGMA journal_mode=WAL")
    db.execute("BEGIN IMMEDIATE")
    # Another caller may have upgraded the database while we waited for the lock.
    version = db.execute("PRAGMA user_version").fetchone()[0]
    if version >= 5:
        db.commit()
        return
    if version < 3:
        # Version 3 adds guardlog to existing history tables.
        db.execute("CREATE TABLE IF NOT EXISTS files (name TEXT PRIMARY KEY, size INTEGER NOT NULL, sum TEXT NOT NULL)")
        for t in TABLES:
            db.execute(f'CREATE TABLE IF NOT EXISTS "{t}" (n INTEGER PRIMARY KEY, card TEXT, issue INTEGER, step TEXT, '
                       'time TEXT, line TEXT NOT NULL)')
            for c in ("card", "issue", "step", "time"):
                db.execute(f'CREATE INDEX IF NOT EXISTS "{t}_{c}" ON "{t}" ({c})')
        if version < 2:
            db.execute("CREATE TABLE IF NOT EXISTS cardlast (card TEXT PRIMARY KEY, n INTEGER NOT NULL, issue INTEGER, "
                       "step TEXT, time TEXT, line TEXT NOT NULL)")
            db.execute("CREATE INDEX IF NOT EXISTS cardlast_n ON cardlast (n)")
            db.execute("INSERT INTO cardlast (card, n, issue, step, time, line) SELECT card, n, issue, step, time, line "
                       "FROM cards WHERE card IS NOT NULL ORDER BY n " + LATER)
            # Triggers, not the code of this file: they live in state.db, so a step still on an engine from before
            # cardlast keeps it right when it adds cards rows or deletes them for a rebuild.
            db.execute("CREATE TRIGGER IF NOT EXISTS cards_last AFTER INSERT ON cards WHEN new.card IS NOT NULL BEGIN "
                       "INSERT INTO cardlast (card, n, issue, step, time, line) VALUES (new.card, new.n, new.issue, "
                       f"new.step, new.time, new.line) {LATER}; END")
            # A deleted latest row gives its card the latest row left, or none.
            db.execute("CREATE TRIGGER IF NOT EXISTS cards_unlast AFTER DELETE ON cards WHEN old.card IS NOT NULL BEGIN "
                       "DELETE FROM cardlast WHERE card = old.card AND n = old.n; "
                       "INSERT OR IGNORE INTO cardlast (card, n, issue, step, time, line) SELECT card, n, issue, step, "
                       "time, line FROM cards WHERE card = old.card ORDER BY n DESC LIMIT 1; END")
    if version < 4:
        pickhist.create_schema(db)
    db.execute("CREATE TABLE IF NOT EXISTS unfolded (src TEXT PRIMARY KEY, stamp TEXT NOT NULL, after_n INTEGER)")
    db.execute("PRAGMA user_version=5")
    db.commit()


def connect(folder):
    db = sqlite3.connect(os.path.join(folder, "state.db"), timeout=60, isolation_level=None, check_same_thread=False)
    # No wait for the disk on each commit: a commit lost to a crash is taken from the files again at the next call.
    db.execute("PRAGMA synchronous=NORMAL")
    version = db.execute("PRAGMA user_version").fetchone()[0]
    if version < 5:
        _migrate(db, version)
    return db


def row(line, decode=json.loads):
    """The columns of one line: each null when the line is not an object or the field is not of its type."""
    try:
        o = decode(line)
    except ValueError:
        o = None
    if not isinstance(o, dict):
        return (None, None, None, None, line)
    def s(k):
        v = o.get(k)
        return v if isinstance(v, str) else None
    i = o.get("issue")
    return (s("card"), i if isinstance(i, int) and not isinstance(i, bool) else None, s("step"), s("time"), line)


def insert(db, t, data):
    """The whole lines of data (bytes ending at a newline) as rows of t; of cards, each card's latest in cardlast too
    (by its triggers)."""
    if data:
        decode = cardruns.record if t in ("cards", "retried") else json.loads
        db.executemany(f'INSERT INTO "{t}" (card, issue, step, time, line) VALUES (?, ?, ?, ?, ?)',
                       (row(l, decode) for l in data.decode("utf-8", "replace").split("\n")[:-1]))


# The bytes of a file that mark the part a table was made from: its first and its last EDGE bytes. A call reads them
# and the bytes past that part, never the whole file again: each call costs what was added since, not the history.
EDGE = 4096


def mark(f, size):
    """The hash of the first and last EDGE bytes of the first size bytes of the open file f."""
    h = hashlib.sha1()
    f.seek(0)
    h.update(f.read(min(size, EDGE)))
    f.seek(max(0, size - EDGE))
    h.update(f.read(min(size, EDGE)))
    return h.hexdigest()


def tablefile(folder, t):
    """The file of table t, open to read; an empty one (/dev/null) when there is none."""
    try:
        return open(os.path.join(folder, TABLES[t]), "rb")
    except FileNotFoundError:
        return open(os.devnull, "rb")


def sync(db, folder, t, *, check=False, limit=None):
    """Brings table t up to date with its file, in the open transaction: the whole lines past the part the table holds
    are added; a file shorter than that part, or whose marked bytes (mark) changed, was rewritten and is read anew.
    cardlast is made anew with cards then (by its triggers): a card the rewrite took out keeps no latest line.
    With check, only report whether the table is current."""
    with tablefile(folder, t) as f:
        kept = db.execute("SELECT size, sum FROM files WHERE name = ?", (t,)).fetchone()
        current = kept and f.seek(0, 2) >= kept[0] and mark(f, kept[0]) == kept[1]
        cards = t in ("cards", "retried")
        active = False
        pending = None
        if cards:
            from . import summaries
            stamp = json.dumps(pickhist.stat_key(os.path.join(folder, TABLES[t])))
            info = summaries.meta(db)
            active = info.get("version") == summaries.SCHEMA_VERSION and summaries.owns(folder, info)
            # A foreign writer advances the raw cursor only. Keep the first row boundary for the owner.
            pending = db.execute("SELECT stamp, after_n FROM unfolded WHERE src=?", (t,)).fetchone()
            previous = pending[0] if pending else info.get(t)
            if previous and previous != stamp:
                old, new = json.loads(previous), json.loads(stamp)
                current = current and old[2] == new[2] and old[1] < new[1]
        start = kept[0] if current else 0
        f.seek(start)
        if check:
            return bool(current and not (active and pending) and b"\n" not in f.readline())
        if current and not f.peek(1) and not (active and pending):
            return
        if not current:
            db.execute(f'DELETE FROM "{t}"')
        last = db.execute(f'SELECT coalesce(max(n),0) FROM "{t}"').fetchone()[0]
        size = start
        for count, line in enumerate(f, 1):
            if not line.endswith(b"\n"):
                break
            insert(db, t, line)
            size += len(line)
            if count == limit:
                break
        db.execute("INSERT OR REPLACE INTO files (name, size, sum) VALUES (?, ?, ?)", (t, size, mark(f, size)))
        if cards:
            # A rewrite invalidates row numbers, including any earlier pending append.
            after = (pending[1] if pending else last) if current else None
            if active:
                db.execute("INSERT OR REPLACE INTO meta VALUES (?,?)", (t, stamp))
                if after is not None and info["code"] == summaries.version():
                    summaries.refresh(db, t, after)
                elif after is not None:
                    # Never extend a fold made by older rules. Fold each card with new lines again from its first line.
                    touched = db.execute(f"SELECT DISTINCT card FROM {t} WHERE n>? AND card IS NOT NULL", (after,)).fetchall()
                    summaries.refresh(db, t, None, touched)
                else:
                    removed = set(db.execute("SELECT card FROM card WHERE src=? UNION SELECT card FROM invalid WHERE src=?", (t, t)))
                    removed.update(db.execute(f"SELECT DISTINCT card FROM {t} WHERE card IS NOT NULL"))
                    summaries.refresh(db, t, None, removed)
                if pending:
                    db.execute("DELETE FROM unfolded WHERE src=?", (t,))
            elif info:
                db.execute("INSERT OR REPLACE INTO unfolded VALUES (?,?,?)", (t, stamp, after))
            reviewindex.create(db)
            reviewindex.live(db, t, kept if current else None, rebuild=not current)


def _begin(db, folder, tables, write, picks, config, archive):
    cards = any(t in ("cards", "retried") for t in tables)
    if cards:
        from . import summaries, summarybuild
        db.execute("BEGIN")
        ready = summaries.current(db, folder, config)
        if not ready:
            db.rollback()
            if archive:
                summarybuild.extend(db, folder)
            summarybuild.ensure(db, folder, config, strict=archive or config is not None)
    if not write:
        if not db.in_transaction:
            db.execute("BEGIN")
        if (all(sync(db, folder, t, check=True) for t in tables)
                and all(pickhist.ensure(db, folder, s, check=True) for s in picks)):
            return
    db.rollback()
    db.execute("BEGIN IMMEDIATE")
    for t in tables:
        sync(db, folder, t)
    for s in picks:
        pickhist.ensure(db, folder, s)


def opened(folder, tables, *, write=False, picks=(), config=None, archive=False):
    """Open a snapshot, taking the writer lock only for updates. Rebuild an unreadable database from the files."""
    for again in (False, True):
        try:
            db = connect(folder)
            try:
                _begin(db, folder, tables, write, picks, config, archive)
                return db
            except BaseException:
                db.close()
                raise
        except sqlite3.DatabaseError as e:
            # A lock not given in time (OperationalError) is no broken database.
            if again or isinstance(e, (sqlite3.OperationalError, sqlite3.IntegrityError, sqlite3.ProgrammingError)):
                raise
            e = memory(folder)
            if e[0]:
                e[0].close()
                e[0] = None
            for x in ("", "-wal", "-shm"):
                try:
                    os.remove(os.path.join(folder, "state.db" + x))
                except FileNotFoundError:
                    pass


def flushed(fd):
    """fd's data written by the drive, not only handed to it. On macOS os.fsync leaves it in the drive's own cache, which
    a power cut loses; F_FULLFSYNC asks the drive to write that cache. Where F_FULLFSYNC is there, its error is the
    sync's error (OSError), never an os.fsync after it: a drive or file system that refuses it may still hold the data
    in its cache, so an os.fsync that then succeeds proves nothing. Where it is not there (Linux), os.fsync writes the
    drive's cache. Bugs: on macOS, a synced line of the retried file could be lost in a power cut after the records'
    rewrite reached the drive, and a split's plan was in neither file; then a refused F_FULLFSYNC fell back to os.fsync
    and `retry` took the plan out of the records on that sync alone."""
    full = getattr(fcntl, "F_FULLFSYNC", None)
    if full is None:
        os.fsync(fd)
    else:
        fcntl.fcntl(fd, full)


def dirflushed(folder):
    """The folder written to disk (flushed()); raises OSError when it cannot be opened or synced."""
    d = os.open(folder, os.O_RDONLY)
    try:
        flushed(d)
    finally:
        os.close(d)


def syncerror(f, folder):
    """The OSError of writing the open file f, then its folder, to disk (flushed()); None when both are on disk."""
    f.flush()
    try:
        flushed(f.fileno())
        dirflushed(folder)
    except OSError as e:
        return e
    return None


def ondisk(f, folder, path):
    """Whether the open file f, then its folder, could be written to disk (syncerror()); a failure is said on stderr."""
    e = syncerror(f, folder)
    if e is not None:
        print(f"state.py: {path} or its folder could not be synced to disk: {e}", file=sys.stderr)
        return False
    return True


def syncfile(path):
    """The regular file at path, then its folder, on disk (ondisk()): 0, 3 when that sync failed, 1 when path is not a
    regular file or cannot be opened. A folder at path: it, then the folder it is in, so its own entry is on disk too
    (bug: block()'s new kept/<card> folder was synced, but not its entry in kept/, which a power cut could lose)."""
    if os.path.isdir(path):
        try:
            dirflushed(path)
            dirflushed(os.path.dirname(os.path.abspath(path)))
        except OSError as e:
            print(f"state.py: {path} or its folder could not be synced to disk: {e}", file=sys.stderr)
            return 3
        return 0
    if not os.path.isfile(path):
        print(f"state.py: {path} is not a regular file, so it was not synced", file=sys.stderr)
        return 1
    try:
        with open(path, "rb") as f:
            return 0 if ondisk(f, os.path.dirname(os.path.abspath(path)), path) else 3
    except OSError as e:
        print(f"state.py: {path} could not be opened to sync it: {e}", file=sys.stderr)
        return 1
