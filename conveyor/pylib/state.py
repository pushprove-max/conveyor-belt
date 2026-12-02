#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""The engine's state database: the only reader and writer of <state folder>/state.db.

The history files of the state folder (cards.jsonl, retried.jsonl, declined.jsonl, samples.jsonl, limit.jsonl) are
tables of one SQLite database there: one row per line, in the file's order, with the fields the engine asks by as
columns (card, issue, step, time; indexed) and the whole line kept as it is in the file.

For the transition (a later card ends it, once no reader reads the files): every append goes to the file too, and the
files stay the truth. Each call first brings the tables it touches up to date with their files: the lines past what
the table holds are added (a first run imports every file whole), and a file shorter than that part, or whose first
or last bytes of that part changed (sync), was rewritten by hand and is imported anew, whole; the engine's own rewrites
(`retry`, the declined list, the samples' and readings' trims) go through `rewrite` and `keep`. So an edit by hand,
and a database lost or broken (it is made anew from the files), lose nothing. Only whole lines are read: a line
being written is read once it ends.

Usage: state.py <state folder> <command> ...
  append <table>            the lines on stdin, appended to the file and the table. The caller holds the file's lock,
                            as before. Exit 1 only when the file could not be written; a database that could not
                            take them takes them from the file at its next call. Card lines (append cards) are
                            read first (refused(), pylib/schema.py): a line that is not JSON, or has a field the
                            schema does not know (misspelled) or a known field not of its type, is refused, its
                            line and field named, with exit 2 and nothing written.
  check <table>             each line of the card lines (cards or retried) that jq/check.jq refuses, as check.jq
                            prints it: `<line number> TAB <field> TAB <kind>`, kind unknown (a field or step only a
                            newer engine knows, #2015) or bad. Exit 1 when a line is bad.
  rewrite <table> [sync]    the file holds the lines on stdin alone, rewritten in place (a lock held on the file
                            itself finds the same file), and the table is made from it anew. The caller holds the
                            file's lock. Exit 1 when the file could not be written whole. With sync, the file and its
                            folder are on disk before it returns, and exit 3 when that sync failed.
  keep <table> <over> <n>   when the table holds more than <over> lines, the file and the table keep the last <n>
  vacuum                    the database file made anew at its size now (after the archive run's rewrite)
  sync <file>               the file, a regular file, and its folder are on disk (ondisk()); exit 3 when that sync
                            failed, 1 when the file is not a regular file or cannot be opened. The control record's
                            hold of a split's umbrella uses it (ctlput(), lib/control.sh).
  ask [-o <file>] <question> [<arg>...] [-- [-o <file>] <question> ...]
                            several questions in one call, answered from one reading of the database: each answer's
                            lines go to its -o file, else to stdout, in order.
Questions (cards is the card records, retried the lines `retry` took out of them):
  lines <table>             every whole line of the table, as in its file
  since <table> <size> <mark>
                            a line `<from> <end> <mark> <bytes>`, then the whole lines of the table's file from byte
                            <from> to byte <end>: <from> is <size> when the file's first <size> bytes still have that
                            mark (lines were only added since), else 0 (the file was rewritten, or <size> is 0: every
                            line); <end> and the new <mark> are the part the table holds now, to ask with next time;
                            <bytes> is how many bytes the lines after the first line take
  issue <table> <issue>     the table's lines of that issue
  tail <table> <n>          the table's last n lines
  card <card>               the card's lines in the card records
  last <card>               the card's last line in the card records
  lastreview <card>         the card's last review line in the card records
  ended <card>              true when the card records hold a landed, closed or blocked line of the card, else false
  tested <card>             true when the card records hold a test line of the card, else false; a line of a Test
                            step that the project's checks ended before any test ran ("checks":true) does not count
  pushes                    {step, time, sec[, head]} of each push and pushed line, of the card records then retried
  yes <reason start> <st>   card<TAB><st>/<kept> of each blocked line of the card records whose reason starts so and
                            that names a kept folder
  samples                   the samples of the last 20160 lines that have a time and a slots count
  limit <account>           the readings of the last 4000 lines with a percent and a time, of that account ("" the
                            default login's)

state.py --daemon <sock>    serves the commands above on the Unix socket <sock>, each call one connection in the
                            stdb_rpc wire format (tools/sh-accel/conveyor_builtins.c): the state folder, then the
                            command and its args, then stdin; the answer is the call's stdout, its stderr and its exit
                            code, as a call of its own gives them. It prints "ready" on stdout once it listens. Its
                            databases are in memory (CONVEYOR_STDB_MEM=1, which it sets): one for each of the last
                            MEMMAX state folders it served, made from the files at their first call, as a lost
                            state.db is. The files stay the truth, written as a call of its own writes them. The calls
                            of one folder run one at a time; a path it is given (the folder, an -o file, a sync file)
                            must be absolute, and not under /dev or /proc: it has not the caller's working folder or
                            files.
"""
import fcntl
import hashlib
import importlib
import io
import json
import os
import sqlite3
import struct
import sys
from datetime import datetime

TABLES = {"cards": "cards.jsonl", "retried": "retried.jsonl", "declined": "declined.jsonl",
          "samples": "samples.jsonl", "limit": "limit.jsonl"}
QUESTIONS = {"lines": 1, "since": 3, "issue": 2, "tail": 2, "card": 1, "last": 1, "lastreview": 1, "ended": 1, "tested": 1, "pushes": 0, "yes": 2,
             "samples": 0, "limit": 1}
# The databases in memory (CONVEYOR_STDB_MEM=1): state folder -> [database or None, lock or None, requests using it],
# the folder used least lately first. In the daemon (serve()) MEMLOCK guards it, NEWLOCK makes each folder's lock, and
# REQ is each request's own (threading.local): its stdin (data), stdout (out) and stderr (err).
MEMMAX = 32
MEMS = {}
MEMLOCK = NEWLOCK = REQ = None


def fail(msg):
    print("state.py: " + msg, file=sys.stderr)
    sys.exit(2)


def memory(folder, use=0):
    """folder's entry of MEMS, made if missing and moved last (used most lately), its count of requests changed by use;
    then the entries used least lately and by no request are dropped while MEMS holds more than MEMMAX."""
    if MEMLOCK:
        MEMLOCK.acquire()
    try:
        e = MEMS.pop(folder, None) or [None, NEWLOCK() if NEWLOCK else None, 0]
        MEMS[folder] = e
        e[2] += use
        for k in [k for k, v in MEMS.items() if v[2] == 0 and k != folder][:max(0, len(MEMS) - MEMMAX)]:
            old = MEMS.pop(k)
            if old[0]:
                old[0].close()
        return e
    finally:
        if MEMLOCK:
            MEMLOCK.release()


def connect(folder):
    if os.environ.get("CONVEYOR_STDB_MEM") == "1":
        e = memory(folder)
        if e[0] is None:
            e[0] = sqlite3.connect(":memory:", isolation_level=None, check_same_thread=False)
        db = e[0]
        # A request that failed in its transaction left it open: the next one starts from the last commit.
        if db.in_transaction:
            db.rollback()
    else:
        db = sqlite3.connect(os.path.join(folder, "state.db"), timeout=60, isolation_level=None)
    # No wait for the disk on each commit: a commit lost to a crash is taken from the files again at the next call.
    db.execute("PRAGMA synchronous=NORMAL")
    if db.execute("PRAGMA user_version").fetchone()[0] == 0:
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("BEGIN IMMEDIATE")
        db.execute("CREATE TABLE IF NOT EXISTS files (name TEXT PRIMARY KEY, size INTEGER NOT NULL, sum TEXT NOT NULL)")
        for t in TABLES:
            db.execute(f'CREATE TABLE IF NOT EXISTS "{t}" (n INTEGER PRIMARY KEY, card TEXT, issue INTEGER, step TEXT, '
                       'time TEXT, line TEXT NOT NULL)')
            for c in ("card", "issue", "step", "time"):
                db.execute(f'CREATE INDEX IF NOT EXISTS "{t}_{c}" ON "{t}" ({c})')
        db.execute("PRAGMA user_version=1")
        db.commit()
    return db


def row(line):
    """The columns of one line: each null when the line is not an object or the field is not of its type."""
    try:
        o = json.loads(line)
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
    """The whole lines of data (bytes ending at a newline) as rows of t."""
    if data:
        db.executemany(f'INSERT INTO "{t}" (card, issue, step, time, line) VALUES (?, ?, ?, ?, ?)',
                       (row(l) for l in data.decode("utf-8", "replace").split("\n")[:-1]))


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


def sync(db, folder, t):
    """Brings table t up to date with its file, in the open transaction: the whole lines past the part the table holds
    are added; a file shorter than that part, or whose marked bytes (mark) changed, was rewritten and is read anew."""
    try:
        f = open(os.path.join(folder, TABLES[t]), "rb")
    except FileNotFoundError:
        f = None
    with f if f else open(os.devnull, "rb") as f:
        kept = db.execute("SELECT size, sum FROM files WHERE name = ?", (t,)).fetchone()
        start = kept[0] if kept and f.seek(0, 2) >= kept[0] and mark(f, kept[0]) == kept[1] else 0
        f.seek(start)
        data = f.read()
        data = data[:data.rfind(b"\n") + 1]
        if start == 0:
            db.execute(f'DELETE FROM "{t}"')
        insert(db, t, data)
        size = start + len(data)
        db.execute("INSERT OR REPLACE INTO files (name, size, sum) VALUES (?, ?, ?)", (t, size, mark(f, size)))


def opened(folder, tables):
    """The database, brought up to date for those tables, in an open write transaction. A database that cannot be
    read is made anew from the files."""
    for again in (False, True):
        try:
            db = connect(folder)
            db.execute("BEGIN IMMEDIATE")
            for t in tables:
                sync(db, folder, t)
            return db
        except sqlite3.DatabaseError as e:
            # A lock not given in time (OperationalError) is no broken database.
            if again or isinstance(e, sqlite3.OperationalError):
                raise
            if os.environ.get("CONVEYOR_STDB_MEM") == "1":
                m = memory(folder)
                if m[0]:
                    m[0].close()
                m[0] = None
                continue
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


def ondisk(f, folder, path):
    """Whether the open file f, then its folder, could be written to disk (flushed()); a failure is said on stderr."""
    f.flush()
    try:
        flushed(f.fileno())
        d = os.open(folder, os.O_RDONLY)
        try:
            flushed(d)
        finally:
            os.close(d)
    except OSError as e:
        print(f"state.py: {path} or its folder could not be synced to disk: {e}", file=sys.stderr)
        return False
    return True


def syncfile(path):
    """The regular file at path, then its folder, on disk (ondisk()): 0, 3 when that sync failed, 1 when path is not a
    regular file or cannot be opened."""
    if not os.path.isfile(path):
        print(f"state.py: {path} is not a regular file, so it was not synced", file=sys.stderr)
        return 1
    try:
        with open(path, "rb") as f:
            return 0 if ondisk(f, os.path.dirname(os.path.abspath(path)), path) else 3
    except OSError as e:
        print(f"state.py: {path} could not be opened to sync it: {e}", file=sys.stderr)
        return 1


def schema():
    """pylib.schema, imported at its first use: building its dataclasses takes some 40 ms, which a call that appends
    no card line and checks none does not pay. Run as a file (python3 pylib/state.py), the folder above this one goes
    on the end of the path, to import it as the package's."""
    if not __package__:
        top = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
        if top not in sys.path:
            sys.path.append(top)
    return importlib.import_module(f"{__package__ or 'pylib'}.schema")


def unfit(data):
    """Why the card lines of data (bytes ending at a newline) must not be appended: the first line refused, by its
    number among them, and why (schema.refused(): the field it names); None when each may be."""
    s = schema()
    for n, line in enumerate(data.decode("utf-8", "replace").split("\n")[:-1], 1):
        try:
            why = s.refused(json.loads(line))
        except ValueError:
            why = "not JSON"
        if why:
            return f"line {n} of the card lines to append: {why}"
    return None


def check(folder, t):
    """state.py check: schema.check() of the table's lines, printed as check.jq prints them."""
    db = opened(folder, [t])
    lines = answer(db, "lines", [t])
    db.commit()
    out = schema().check(lines)
    sys.stdout.write("".join(f"{n}\t{f}\t{k}\n" for n, f, k in out))
    return 1 if any(k == "bad" for _, _, k in out) else 0


def append(folder, t, durable=False):
    data = stdin()
    if not data:
        return 0
    if not data.endswith(b"\n"):
        data += b"\n"
    # A card line is refused before the file or the database is touched: a misspelled or mistyped field written now
    # would be set aside unread later (quarantine(), lib/views.sh), and what it records lost.
    why = unfit(data) if t == "cards" else None
    if why:
        print(f"state.py: {why}; nothing was written", file=sys.stderr)
        return 2
    db = None
    try:
        db = opened(folder, [t])
    except (sqlite3.Error, OSError) as e:
        print(f"state.py: the database could not be read ({e}); the lines go to the file alone", file=sys.stderr)
    path, synced = os.path.join(folder, TABLES[t]), True
    try:
        with open(path, "ab") as f:
            f.write(data)
            # With <durable>, on disk before the append returns: the line comes just before an action outside that
            # only it records (a split's plan before its slices are filed on GitHub, lib/slices.sh), and a power cut
            # that lost it would leave that action unknown. A sync that fails fails the append with 3, not 1: the
            # line is in the file, so the caller must not write it again (record(), lib/records.sh), and it must not
            # act on it as kept. Bug: the line was left in the page cache, and the next card filed the slices again.
            # A move to the retried file is synced too (moveout(), lib/issues.sh): the records lose the moved lines
            # next, and those can be synced ones. Other lines are not synced: their callers (a pick) act on the append's 0,
            # and a sync error that failed them would leave a line with nothing done for it.
            # The state folder is synced after the file: a file made just now (a retried file that was not there) is
            # reached through the folder's entry, and a power cut that lost that entry would lose the synced lines with
            # it. Bug: a retry synced the new retried file alone, and a power cut that kept the records' rewrite lost
            # the split's plan from both files.
            if durable:
                synced = ondisk(f, folder, path)
    except OSError as e:
        print(f"state.py: cannot write {path}: {e}", file=sys.stderr)
        if db:
            db.rollback()
        return 1
    if db:
        try:
            sync(db, folder, t)
            db.commit()
        except sqlite3.Error as e:
            print(f"state.py: the database did not take the lines ({e}); it takes them from the file next", file=sys.stderr)
    return 0 if synced else 3


def rewrite(folder, t, data, durable=False):
    """The file of t holds data (whole lines) alone, written in place (a lock held on the file itself must find the
    same file), and the table is made from it anew. Exit 1 when the file could not be written whole. With durable, the
    file is on disk after its truncation (ondisk()), and exit 3 when that sync failed: a retry's rollback of the retried
    file (moveout(), lib/issues.sh) that a power cut lost would keep the moved lines there, and review-retry would see
    the blocked card as given back. Bug: the rollback's truncation was left in the page cache."""
    if data and not data.endswith(b"\n"):
        data += b"\n"
    db = None
    try:
        db = opened(folder, [])
    except (sqlite3.Error, OSError) as e:
        print(f"state.py: the database could not be read ({e}); the file alone is rewritten", file=sys.stderr)
    path, synced = os.path.join(folder, TABLES[t]), True
    try:
        with open(path, "r+b" if os.path.exists(path) else "wb") as f:
            f.write(data)
            f.truncate()
            if durable:
                synced = ondisk(f, folder, path)
    except OSError as e:
        print(f"state.py: cannot write {path} whole: {e}", file=sys.stderr)
        if db:
            db.rollback()
        return 1
    if db:
        try:
            db.execute("DELETE FROM files WHERE name = ?", (t,))
            sync(db, folder, t)
            db.commit()
        except sqlite3.Error as e:
            print(f"state.py: the database did not take the file ({e}); it takes it from the file next", file=sys.stderr)
    return 0 if synced else 3


def keep(folder, t, over, n):
    """When the table holds more than over lines, the file and the table keep its last n."""
    db = opened(folder, [t])
    lines = None
    if db.execute(f'SELECT count(*) FROM "{t}"').fetchone()[0] > over:
        lines = [r[0] for r in db.execute(f'SELECT line FROM (SELECT n, line FROM "{t}" ORDER BY n DESC LIMIT ?) ORDER BY n', (n,))]
    db.commit()
    return 0 if lines is None else rewrite(folder, t, "".join(l + "\n" for l in lines).encode("utf-8"))


def objects(rows, raw=False):
    """The lines that are JSON objects, as objects (or, raw, as (line, object): the line keeps its numbers as written,
    31.70 say, as jq prints them)."""
    for (line,) in rows:
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if isinstance(o, dict):
            yield (line.strip(), o) if raw else o


def fromdate(v):
    try:
        datetime.strptime(v, "%Y-%m-%dT%H:%M:%SZ")
        return True
    except (TypeError, ValueError):
        return False


def dumps(o):
    return json.dumps(o, ensure_ascii=False, separators=(",", ":"))


def since(db, folder, a):
    """The answer to `since <table> <size> <mark>` (see the usage), from the table's file itself: the table was
    brought up to date with it in this transaction (sync), an append adds only past <end>, and a rewrite through this
    database waits for that transaction, so the file's first <end> bytes are the table's lines. A reader that keeps what it read before asks for the rest
    alone, and is told when its part was rewritten (mark, as sync tells it)."""
    t, size, mk = a
    if t not in TABLES or not size.isdigit():
        fail(f"not a table, a size and a mark: {' '.join(a)}")
    end, sm = db.execute("SELECT size, sum FROM files WHERE name = ?", (t,)).fetchone()
    start = int(size)
    try:
        with open(os.path.join(folder, TABLES[t]), "rb") as f:
            if not (0 < start <= end and mark(f, start) == mk):
                start = 0
            f.seek(start)
            data = f.read(end - start)
    except FileNotFoundError:
        start, data = 0, b""
    lines = data.decode("utf-8", "replace").split("\n")[:-1]
    return [f"{start} {end} {sm} {len(''.join(l + chr(10) for l in lines).encode('utf-8'))}"] + lines


def answer(db, q, a):
    one = lambda sql, *p: [r[0] for r in db.execute(sql, p)]
    if q == "lines":
        if a[0] not in TABLES:
            fail(f"no table {a[0]}")
        return one(f'SELECT line FROM "{a[0]}" ORDER BY n')
    if q == "issue":
        if a[0] not in TABLES or not a[1].isdigit():
            fail(f"not a table and an issue number: {' '.join(a)}")
        return one(f'SELECT line FROM "{a[0]}" WHERE issue = ? ORDER BY n', int(a[1]))
    if q == "tail":
        if a[0] not in TABLES or not a[1].isdigit():
            fail(f"not a table and a count: {' '.join(a)}")
        return one(f'SELECT line FROM (SELECT n, line FROM "{a[0]}" ORDER BY n DESC LIMIT ?) ORDER BY n', int(a[1]))
    if q == "card":
        return one("SELECT line FROM cards WHERE card = ? ORDER BY n", a[0])
    if q == "last":
        return one("SELECT line FROM cards WHERE card = ? ORDER BY n DESC LIMIT 1", a[0])
    if q == "lastreview":
        return one("SELECT line FROM cards WHERE card = ? AND step = 'review' ORDER BY n DESC LIMIT 1", a[0])
    if q == "ended":
        return [str(bool(one("SELECT 1 FROM cards WHERE card = ? AND step IN ('landed', 'closed', 'blocked') LIMIT 1",
                            a[0]))).lower()]
    if q == "tested":
        return [str(bool(one("SELECT 1 FROM cards WHERE card = ? AND step = 'test' AND instr(line, '\"checks\":true') = 0 LIMIT 1",
                             a[0]))).lower()]
    if q == "pushes":
        out = []
        for t in ("cards", "retried"):
            for o in objects(db.execute(f"SELECT line FROM {t} WHERE step IN ('push', 'pushed') ORDER BY n")):
                p = {"step": o.get("step"), "time": o.get("time"), "sec": o.get("sec")}
                if isinstance(o.get("head"), str) and o["head"] != "":
                    p["head"] = o["head"]
                out.append(dumps(p))
        return out
    if q == "yes":
        out = []
        for o in objects(db.execute("SELECT line FROM cards WHERE step = 'blocked' ORDER BY n")):
            r, k = o.get("reason"), o.get("kept") or ""
            if isinstance(r, str) and r.startswith(a[0]) and k != "":
                out.append(f"{o.get('card')}\t{a[1]}/{k}")
        return out
    if q == "samples":
        rows = db.execute("SELECT line FROM (SELECT n, line FROM samples ORDER BY n DESC LIMIT 20160) ORDER BY n")
        return [l for l, o in objects(rows, True)
                if isinstance(o.get("time"), str) and isinstance(o.get("slots"), (int, float))
                and not isinstance(o.get("slots"), bool) and fromdate(o["time"])]
    if q == "limit":
        rows = db.execute('SELECT line FROM (SELECT n, line FROM "limit" ORDER BY n DESC LIMIT 4000) ORDER BY n')
        return [l for l, o in objects(rows, True)
                if isinstance(o.get("pct"), (int, float)) and not isinstance(o.get("pct"), bool)
                and isinstance(o.get("time"), str) and (o.get("account") or "") == a[0]]


def ask(folder, argv):
    asks, cur = [], []
    for x in argv + ["--"]:
        if x != "--":
            cur.append(x)
            continue
        out = None
        if cur[:1] == ["-o"]:
            if len(cur) < 2:
                fail("-o names no file")
            out, cur = mine(cur[1]), cur[2:]
        if not cur or cur[0] not in QUESTIONS or len(cur) - 1 != QUESTIONS[cur[0]]:
            fail(f"not a question: {' '.join(cur)}")
        asks.append((out, cur[0], cur[1:]))
        cur = []
    # The tables the questions read, and no other: each is brought up to date with its file.
    need = set()
    for _, q, a in asks:
        need |= set(a[:1]) if q in ("lines", "since", "issue", "tail") else {"pushes": {"cards", "retried"}, "samples": {"samples"},
                                                 "limit": {"limit"}}.get(q, {"cards"})
    # Every answer is read in the transaction that brought the tables up to date: one reading for all.
    db = opened(folder, sorted(t for t in need if t in TABLES))
    texts = [(out, "".join(l + "\n" for l in (since(db, folder, a) if q == "since" else answer(db, q, a)))) for out, q, a in asks]
    # The lock is let go before any answer is written: a reader of one call's pipe may wait on another call (two
    # process substitutions of one jq), and a call that held the lock while its pipe was full would hold that other
    # call back until its lock wait ran out.
    db.commit()
    for out, text in texts:
        if out is None:
            # A reader that stopped reading (`| head -1`) is no error: the rest is dropped, with no traceback, and
            # stdout is pointed at /dev/null so Python's flush at exit does not raise it again.
            try:
                sys.stdout.write(text)
                sys.stdout.flush()
            except BrokenPipeError:
                os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        else:
            with open(out, "w", encoding="utf-8") as f:
                f.write(text)
    return 0


def main(argv):
    if len(argv) < 3:
        fail("usage: state.py <state folder> append <table> [sync] | ask <question> [<arg>...] [-- ...]")
    folder, cmd = argv[1], argv[2]
    if cmd == "append" and len(argv) in (4, 5) and argv[3] in TABLES and argv[4:] in ([], ["sync"]):
        return append(folder, argv[3], argv[4:] == ["sync"])
    if cmd == "rewrite" and len(argv) in (4, 5) and argv[3] in TABLES and argv[4:] in ([], ["sync"]):
        return rewrite(folder, argv[3], stdin(), argv[4:] == ["sync"])
    if cmd == "keep" and len(argv) == 6 and argv[3] in TABLES and argv[4].isdigit() and argv[5].isdigit():
        return keep(folder, argv[3], int(argv[4]), int(argv[5]))
    if cmd == "check" and len(argv) == 4:
        if argv[3] not in ("cards", "retried"):
            fail(f"check reads the card lines (cards, retried) alone: {argv[3]}")
        return check(folder, argv[3])
    if cmd == "sync" and len(argv) == 4:
        return syncfile(mine(argv[3]))
    if cmd == "vacuum" and len(argv) == 3:
        connect(folder).execute("VACUUM")
        return 0
    if cmd == "ask":
        return ask(folder, argv[3:])
    fail(f"unknown command: {' '.join(argv[2:])}")


def stdin():
    """The call's stdin: the request's in the daemon, else this process's."""
    return REQ.data if REQ is not None else sys.stdin.buffer.read()


def mine(path):
    """path; in the daemon it must be absolute and not under /dev or /proc, as a relative path or a /dev/fd/<n> names
    the caller's own working folder or open file, which the daemon has not: another path is refused (fail())."""
    if REQ is not None and (not os.path.isabs(path) or path.split("/")[1] in ("dev", "proc")):
        fail(f"the daemon has not the caller's working folder or open files: not an absolute path outside /dev and /proc: {path}")
    return path


class Stream:
    """sys.stdout or sys.stderr in the daemon: the request's own (REQ.out, REQ.err) in a request's thread, else real."""
    def __init__(self, name, real):
        self.name, self.real = name, real

    def __getattr__(self, a):
        s = getattr(REQ, self.name, None)
        return getattr(self.real if s is None else s, a)


def frame(c):
    """The next frame of the connection c, as (type, payload); (None, b"") when it ends first."""
    got = []
    for n in (5, None):
        b = bytearray()
        n = n or struct.unpack(">I", got[0][1:])[0]
        while len(b) < n:
            x = c.recv(min(n - len(b), 1 << 20))
            if not x:
                return None, b""
            b += x
        got.append(bytes(b))
    return got[0][:1], got[1]


def frames(c, more, end, what):
    """The payloads of the frames of type more that come next on c, up to the frame of type end; another frame (or
    the end of the connection) is refused (fail()), what naming the part of the call that belongs there."""
    got = []
    t, p = frame(c)
    while t == more:
        got.append(p)
        t, p = frame(c)
    if t != end:
        fail(f"the daemon got the frame {t!r} where {what} belongs")
    return got


def called(c):
    """The call read from the connection c (the stdb_rpc wire format), as (folder, args): 'F' <folder>, 'A' <arg> for
    each arg, 'D'; then, for append and rewrite alone, 'I' <stdin bytes> until 'E' (REQ.data). Other commands read no
    stdin, and answer without waiting for its end. Any other frame order is refused (fail())."""
    t, folder = frame(c)
    if t != b"F":
        fail(f"the daemon got the frame {t!r} where the state folder belongs")
    args = [os.fsdecode(p) for p in frames(c, b"A", b"D", "an arg or the end of the args")]
    folder = mine(os.fsdecode(folder))
    if args[:1] in (["append"], ["rewrite"]):
        REQ.data = b"".join(frames(c, b"I", b"E", "stdin or its end"))
    return folder, args


def run(folder, args):
    """The exit of main() on args, in folder's turn (one call of a folder at a time): its database's transaction is
    never left open."""
    e = memory(folder, 1)
    try:
        with e[1]:
            try:
                return main(["state.py", folder] + args)
            finally:
                if e[0] and e[0].in_transaction:
                    e[0].rollback()
    finally:
        memory(folder, -1)


def request(c):
    """One call on the connection c (called()), answered as state.py on its own answers it: 'O' <stdout>, 'R' <stderr>,
    'X' <exit code>. A database or file error that would end state.py with a traceback ends the call with 1."""
    REQ.data, REQ.out, REQ.err = None, io.StringIO(), io.StringIO()
    try:
        code = run(*called(c))
    except SystemExit as x:
        code = x.code if isinstance(x.code, int) else 0 if x.code is None else 1
    except (sqlite3.Error, OSError, ValueError, LookupError):
        import traceback
        traceback.print_exc(file=sys.stderr)
        code = 1
    try:
        for t, s in ((b"O", REQ.out), (b"R", REQ.err)):
            b = s.getvalue().encode("utf-8", "surrogateescape")
            if b:
                c.sendall(t + struct.pack(">I", len(b)) + b)
        c.sendall(b"X" + struct.pack(">I", 4) + struct.pack(">I", code))
    except OSError:
        pass  # the caller is gone: no one reads the answer
    finally:
        c.close()


def serve(path):
    """The daemon (see the usage), on the Unix socket path, until a SIGTERM or SIGINT; the socket file is removed then."""
    global MEMLOCK, NEWLOCK, REQ
    import signal
    import socket
    import threading
    os.environ["CONVEYOR_STDB_MEM"] = "1"
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        s.bind(path)
    except OSError:
        # A socket file no daemon listens on (one killed) is taken; one a daemon listens on, or a file of another
        # kind, is not.
        import stat
        if not stat.S_ISSOCK(os.stat(path).st_mode):
            fail(f"{path} is there and is not a socket")
        try:
            socket.socket(socket.AF_UNIX, socket.SOCK_STREAM).connect(path)
            fail(f"a daemon already listens on {path}")
        except ConnectionRefusedError:
            os.remove(path)
            s.bind(path)
    s.listen(64)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    MEMLOCK, NEWLOCK, REQ = threading.Lock(), threading.Lock, threading.local()
    sys.stdout, sys.stderr = Stream("out", sys.stdout), Stream("err", sys.stderr)
    print("ready", file=sys.__stdout__, flush=True)
    try:
        while True:
            c, _ = s.accept()
            threading.Thread(target=request, args=(c,), daemon=True).start()
    except KeyboardInterrupt:
        return 0
    finally:
        s.close()
        os.remove(path)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--daemon"]:
        if len(sys.argv) != 3:
            fail("usage: state.py --daemon <sock>")
        sys.exit(serve(sys.argv[2]))
    sys.exit(main(sys.argv))
