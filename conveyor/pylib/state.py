#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""The engine's state database: the only reader and writer of <state folder>/state.db. Its tables, one for each
history file of the state folder, and how each call brings them up to date with their files, are in pylib/tables.py.

Usage: state.py <state folder> <command> ...
  priced-steps [prices]           priced card steps for the SWE benchmark
  kept-prices [prices]            mean session costs from finished summaries (JSON model list on stdin)
  --rebuild                 sync stale live and retried cursors and rebuild summaries including archives
  old-rules                 exit 0 when snapshots can use the present summaries while newer rules replace them, else 1
  append <table>            the lines on stdin, appended to the file and the table. The caller holds the file's lock,
                            as before. Exit 1 only when the file could not be written; a database that could not
                            take them takes them from the file at its next call. Card lines (append cards) are
                            read first (refused(), pylib/schema.py): a line that is not JSON, or has a field the
                            schema does not know (misspelled) or a known field not of its type, is refused, its
                            line and field named, with exit 2 and nothing written.
  check <table>             the record check: each line of the card lines (cards or retried) that check()
                            (pylib/schema.py) refuses, as `<line number> TAB <field> TAB <kind>`, kind unknown (a
                            field or step only a newer engine knows, #2015) or bad. Exit 1 when a line is bad.
  check -                   the same check of the card lines on stdin (each line up to a newline, and a last one with
                            none), the database not read. Exit 0 whatever it refuses, as its caller reads the kinds.
  rewrite <table> [sync]    the file holds the lines on stdin alone, rewritten in place (a lock held on the file
                            itself finds the same file), and the table is made from it anew. The caller holds the
                            file's lock. Exit 1 when the file could not be written whole. With sync, the file and its
                            folder are on disk before it returns, and exit 3 when that sync failed.
  rewrite <cards|retried> archive
                            mark the archived cards, then replace the trimmed file under the archive lock
  keep <table> <over> <n>   when the table holds more than <over> lines, the file and the table keep the last <n>
  last                      each card's latest line in the card records (the cardlast table), one a line, in the
                            records' order
  vacuum                    clean up snapshots, compact if over a quarter free and truncate the WAL
  findings <first> <last> <paths json> <unknown lines>
                            matching review findings with their rounds, under the caller's shared checked lock
  sync <file>               the file, a regular file, and its folder are on disk (ondisk()); exit 3 when that sync
                            failed, 1 when the file is not a regular file or cannot be opened. The control record's
                            hold of a split's umbrella uses it (ctlput(), lib/control.sh). A folder: it and the
                            folder it is in (its own entry), as block()'s kept folder (keptsync(), lib/push.sh).
  pickindex <retried|ended|all> [append|rewrite|rebuild]
                            maintain the compact pick history index in state.db (pylib/pickhist.py): append reads the
                            newly appended lines of one source (retried or ended) on stdin and updates its rows;
                            rewrite and rebuild rebuild from the file.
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
  issue <table> <issue>     the table's lines of that issue, excluding manual seat charges from card histories
  issuecards <issue> <nums> live lines of that issue, rechecking the comma-separated unknown line numbers
  declined <card> <issue> <repo>
                            the declined list's lines of that card, and of that issue (not 0) in that repo, in order:
                            the earlier declines the review's judge is given (judged(), lib/review.sh)
  tail <table> <n>          the table's last n lines
  card <card>               the card's lines in the card records
  retriedcard <card>        the card's lines in the retried lines
  last <card>               the card's last line in the card records
  lastreview <card>         the card's last review line in the card records
  ended <card>              true when the card records hold a landed, closed or blocked line of the card, else false
  tested <card>             true when the card has a test line, excluding steps stopped by project checks
                            or with no test file selected
  pushes                    {step, time, sec[, head]} of each push and pushed line, of the card records then retried
  yes <reason start> <st>   card<TAB><st>/<kept> of each blocked line of the card records whose reason starts so and
                            that names a kept folder
  samples                   the samples of the last 20160 lines that have a time and a slots count
  limit <account>           the readings of the last 4000 lines with a percent and a time, of that account ("" the
                            default login's)
  pickhist <source>         projected pick-relevant lines of retried or ended from the state.db pick history index
  hascard <source> <card>   true when the pickhist index of <source> (retried or ended) holds <card>, else false
  pickcard <source> <card>  JSON list of pickhist row fields for <card> in <source> (retried or ended), [] when absent
  splitparts <parent>       JSON values of split-part issue numbers and card IDs for <parent> across ended, retried,
                            and cards
  usdsplits <repo> <issues_json>
                            a JSON line {filed, cards} of each split or grown line in <repo> with the result split, of
                            the issues in the JSON array <issues_json>, across ended, retried, and cards
  issue0picked <repo> <issues_json>
                            JSON list of the card IDs of the picked lines of issue 0 in <repo>, of cards and retried,
                            whose rootIssue (parent when that is no number) is in the JSON array <issues_json>
  landedrefs <refs_json>    compact landed JSON lines ({card, issue, sha, time, step}) matching integer issue numbers
                            or string card IDs in <refs_json>, ordered ended, retried, then cards
  failedtests [--unknown=<n,...>]  raw test lines eligible for failedrun, ordered retried then cards; less the cards
                            lines of those line numbers that is_unknown() still refuses, as skipunknown() drops them

state.py --daemon <sock>    serves the commands above on the Unix socket <sock>, as pylib/daemon.py does (see its
                            usage): the module state of that daemon, each call one connection in the stdb_rpc wire
                            format, its answer the call's stdout, its stderr and its exit code, as a call of its own
                            gives them. It prints "ready" on stdout once it listens.
"""
import contextlib
import json
import os
import sqlite3
import sys
import types
from datetime import datetime

try:
    from . import cardruns, pickhist, tables
except ImportError:
    if __package__:
        raise
    # Run as a file (python3 pylib/state.py): the folder above this one goes on the end of the path, and this file's
    # relative imports (here and in schema() and the daemon's start) are the package's.
    sys.path.append(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    __package__ = "pylib"
    from . import cardruns, pickhist, tables
TABLES, MEMS, connect, opened = tables.TABLES, tables.MEMS, tables.connect, tables.opened
sync, mark, ondisk, syncfile = tables.sync, tables.mark, tables.ondisk, tables.syncfile
QUESTIONS = {"lines": 1, "since": 3, "issue": 2, "declined": 3, "tail": 2, "card": 1, "retriedcard": 1, "last": 1, "lastreview": 1, "ended": 1, "tested": 1, "pushes": 0, "yes": 2,
             "samples": 0, "limit": 1, "issuecards": 2, "pickhist": 1, "hascard": 2, "pickcard": 2,
             "splitparts": 1, "usdsplits": 2, "issue0picked": 2, "landedrefs": 1, "failedtests": 0}
# The daemon module (pylib/daemon.py) when it serves this one's calls (its state module's setup sets it), else None.
DAEMON: "types.ModuleType | None" = None


def fail(msg):
    print("state.py: " + msg, file=sys.stderr)
    sys.exit(2)


def stdin():
    """The call's stdin: the request's in the daemon (DAEMON.stdin()), else this process's."""
    return DAEMON.stdin() if DAEMON else sys.stdin.buffer.read()


def mine(path):
    """path, which in the daemon must be absolute and not under /dev or /proc (DAEMON.mine())."""
    return DAEMON.mine(path) if DAEMON else path


def schema():
    """pylib.schema, imported at its first use: building its dataclasses takes some 40 ms, which a call that appends
    no card line and checks none does not pay."""
    from . import schema

    return schema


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
    """state.py check: schema.check() of the table's lines (of stdin's with t "-"), one `<line> TAB <field> TAB <kind>`
    each."""
    if t not in ("-", "cards", "retried"):
        fail(f"check reads the card lines (cards, retried) alone: {t}")
    if t == "-":
        lines = stdin().decode("utf-8", "replace").split("\n")
        if lines[-1] == "":
            lines.pop()
    else:
        db = opened(folder, [t])
        lines = answer(db, "lines", [t])
        db.commit()
    out = schema().check(lines)
    sys.stdout.write("".join(f"{n}\t{f}\t{k}\n" for n, f, k in out))
    return 1 if t != "-" and any(k == "bad" for _, _, k in out) else 0


def _write_append(path, folder, t, data, durable):
    pre_key = pickhist.stat_key(path) if t == "retried" else None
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
        else:
            f.flush()
            synced = True
        post_st = os.fstat(f.fileno()) if t == "retried" else None
    return synced, pre_key, post_st


def _sync_after_append(db, folder, t, pre_key, post_st, data):
    if not db:
        return
    try:
        sync(db, folder, t)
        if t == "retried" and pre_key is not None and post_st is not None:
            pickhist.on_append(db, folder, "retried", pre_key, post_st, data)
        db.commit()
    except sqlite3.Error as e:
        print(f"state.py: the database did not take the lines ({e}); it takes them from the file next", file=sys.stderr)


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
        db = opened(folder, [t], write=True)
    except (sqlite3.Error, OSError) as e:
        print(f"state.py: the database could not be read ({e}); the lines go to the file alone", file=sys.stderr)
    path = os.path.join(folder, TABLES[t])
    try:
        synced, pre_key, post_st = _write_append(path, folder, t, data, durable)
    except OSError as e:
        print(f"state.py: cannot write {path}: {e}", file=sys.stderr)
        if db:
            db.rollback()
        return 1
    try:
        _sync_after_append(db, folder, t, pre_key, post_st, data)
        # Closing the last connection checkpoints the entire WAL after each append.
        if db and DAEMON and not db.in_transaction:
            entry = tables.memory(folder)
            if entry[0] is None:
                db.execute("PRAGMA shrink_memory")
                entry[3]["inode"] = os.stat(os.path.join(folder, "state.db")).st_ino
                entry[0], db = db, None
    finally:
        if db:
            db.close()
    return 0 if synced else 3


def rewrite(folder, t, data, durable=False, archive=False):
    """The file of t holds data (whole lines) alone, written in place (a lock held on the file itself must find the
    same file), and the table is made from it anew. Exit 1 when the file could not be written whole. With durable, the
    file is on disk after its truncation (ondisk()), and exit 3 when that sync failed: a retry's rollback of the retried
    file (moveout(), lib/issues.sh) that a power cut lost would keep the moved lines there, and review-retry would see
    the blocked card as given back. Bug: the rollback's truncation was left in the page cache."""
    if data and not data.endswith(b"\n"):
        data += b"\n"
    db = None
    try:
        db = opened(folder, [t], write=True, archive=archive)
        if archive:
            # Publish the durable gzip rows before either live file can disappear.
            db.commit()
            db.execute("BEGIN IMMEDIATE")
    except (sqlite3.Error, OSError) as e:
        if archive:
            print(f"state.py: cannot mark archived cards before trimming {t}: {e}", file=sys.stderr)
            return 1
        print(f"state.py: the database could not be read ({e}); the file alone is rewritten", file=sys.stderr)
    path, synced = os.path.join(folder, TABLES[t]), True
    post_st = None
    try:
        if archive:
            from . import nofollow
            with nofollow.directory(folder) as directory:
                nofollow.replace_atomic(directory, TABLES[t], data, sync=tables.flushed, check_existing=True)
            post_st = os.stat(path)
        else:
            with open(path, "r+b" if os.path.exists(path) else "wb") as f:
                f.write(data)
                f.truncate()
                if durable:
                    synced = ondisk(f, folder, path)
                else:
                    f.flush()
                if t == "retried":
                    post_st = os.fstat(f.fileno())
    except OSError as e:
        print(f"state.py: cannot write {path} whole: {e}", file=sys.stderr)
        if db:
            db.rollback()
        return 1
    if db:
        try:
            db.execute("DELETE FROM files WHERE name = ?", (t,))
            sync(db, folder, t)
            if t == "retried" and post_st is not None:
                pickhist.on_rewrite(db, folder, "retried", post_st, data)
            db.commit()
        except sqlite3.Error as e:
            print(f"state.py: the database did not take the file ({e}); it takes it from the file next", file=sys.stderr)
        finally:
            db.close()
    return 0 if synced else 3


def keep(folder, t, over, n):
    """When the table holds more than over lines, the file and the table keep its last n."""
    db = opened(folder, [t])
    lines = None
    if db.execute(f'SELECT count(*) FROM "{t}"').fetchone()[0] > over:
        lines = [r[0] for r in db.execute(f'SELECT line FROM (SELECT n, line FROM "{t}" ORDER BY n DESC LIMIT ?) ORDER BY n', (n,))]
    db.commit()
    return 0 if lines is None else rewrite(folder, t, "".join(l + "\n" for l in lines).encode("utf-8"))


def objects(rows, raw=False, decode=json.loads):
    """The lines that are JSON objects, as objects (or, raw, as (line, object): the line keeps its numbers as written,
    31.70 say, as jq prints them)."""
    for (line,) in rows:
        try:
            o = decode(line)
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


class HistoryChanged(OSError):
    """A rewrite overtook the database snapshot during a file read."""


def since(db, folder, a):
    """The answer to `since <table> <size> <mark>` (see the usage), from the table's file itself: the table was
    brought up to date with it in this transaction (sync). Check that the file still matches the snapshot.
    A reader that keeps what it read before asks for the rest
    alone, and is told when its part was rewritten (mark, as sync tells it)."""
    t, size, mk = a
    if t not in TABLES or not size.isdigit():
        fail(f"not a table, a size and a mark: {' '.join(a)}")
    end, sm = db.execute("SELECT size, sum FROM files WHERE name = ?", (t,)).fetchone()
    start = int(size)
    with tables.tablefile(folder, t) as f:
        before = os.fstat(f.fileno()).st_mtime_ns
        if not (0 < start <= end and mark(f, start) == mk):
            start = 0
        f.seek(start)
        data = f.read(end - start)
        if len(data) != end - start or mark(f, end) != sm or os.fstat(f.fileno()).st_mtime_ns != before:
            raise HistoryChanged(f"{TABLES[t]} changed during since")
    lines = data.decode("utf-8", "replace").split("\n")[:-1]
    return [f"{start} {end} {sm} {len(''.join(l + chr(10) for l in lines).encode('utf-8'))}"] + lines


def is_unknown(line):
    return any(kind == "unknown" for _, _, kind in schema().check([line]))


def _part_items(obj, out):
    if obj.get("result") != "split":
        return
    src = obj.get("split")
    if src is None or src is False:
        src = obj.get("grown")
    if not isinstance(src, dict):
        return
    for k in ("filed", "cards"):
        vals = src.get(k)
        if isinstance(vals, list):
            for v in vals:
                if v is not None:
                    out.append(dumps(v))


def _splitlines(db, p):
    """The split and grown lines of issue p, as objects: ended's (as pickhist keeps them), retried's, then cards'."""
    events = []
    for (extra,) in db.execute(
        "SELECT extra FROM pickhist WHERE source = 'ended' AND issue = ? AND extra IS NOT NULL", (p,)
    ):
        for ev_n, ev in json.loads(extra):
            if isinstance(ev, dict) and ev.get("step") in ("split", "grown"):
                events.append((ev_n, ev))
    events.sort(key=lambda x: x[0])
    for _, ev in events:
        yield ev
    for t in ("retried", "cards"):
        rows = db.execute(f"SELECT line FROM \"{t}\" WHERE issue = ? AND step IN ('split', 'grown') ORDER BY n", (p,))
        yield from objects(rows, decode=cardruns.record)


def _splitparts(db, a):
    if not a[0].isdigit():
        fail(f"not an issue number: {a[0]}")
    out = []
    for o in _splitlines(db, int(a[0])):
        _part_items(o, out)
    return out


def _issuenums(text):
    try:
        nums = json.loads(text)
    except ValueError:
        nums = None
    if isinstance(nums, list) and all(type(n) is int and n >= 0 for n in nums):
        return set(nums)
    fail(f"not a JSON array of issue numbers: {text}")


def _usdsplits(db, a):
    out = []
    for p in sorted(_issuenums(a[1])):
        for o in _splitlines(db, p):
            src = o.get(o["step"])
            if o.get("repo") == a[0] and o.get("result") == "split" and isinstance(src, dict):
                out.append(dumps({k: src[k] if isinstance(src.get(k), list) else [] for k in ("filed", "cards")}))
    return out


def _issue0picked(db, a):
    issues, cards = _issuenums(a[1]), {}
    for t in ("retried", "cards"):
        # Unary + keeps SQLite on the issue index: the step index holds the pick of every card there is.
        rows = db.execute(f"SELECT line FROM \"{t}\" WHERE issue = 0 AND +step = 'picked' ORDER BY n")
        for o in objects(rows, decode=cardruns.record):
            root = o.get("rootIssue") if cardruns.isnum(o.get("rootIssue")) else o.get("parent")
            if o.get("repo") == a[0] and cardruns.isnum(root) and root in issues and isinstance(o.get("card"), str):
                cards[o["card"]] = True
    return [dumps(list(cards))]


def _landedrefs(db, a):
    try:
        refs = json.loads(a[0])
    except ValueError:
        fail(f"not a JSON array of refs: {a[0]}")
    if not isinstance(refs, list):
        fail(f"not a JSON array of refs: {a[0]}")
    issues, cards = [], []
    for r in refs:
        if isinstance(r, int) and not isinstance(r, bool):
            issues.append(r)
        elif isinstance(r, str):
            cards.append(r)
        else:
            fail(f"ref must be an integer issue or string card id: {r!r}")
    issues = list(dict.fromkeys(issues))
    cards = list(dict.fromkeys(cards))
    if not issues and not cards:
        return []
    pick_branches, pick_params = [], []
    conds, params = [], []
    if issues:
        ph = ",".join("?" * len(issues))
        pick_branches.append(f"SELECT card, issue, extra FROM pickhist WHERE source = 'ended' AND issue IN ({ph}) AND extra IS NOT NULL")
        pick_params.extend(issues)
        conds.append(f"issue IN ({ph})")
        params.extend(issues)
    if cards:
        ph = ",".join("?" * len(cards))
        pick_branches.append(f"SELECT card, issue, extra FROM pickhist WHERE source = 'ended' AND card IN ({ph}) AND extra IS NOT NULL")
        pick_params.extend(cards)
        conds.append(f"card IN ({ph})")
        params.extend(cards)
    events = []
    for card, issue, extra in db.execute(" UNION ".join(pick_branches), pick_params):
        for ev_n, ev in json.loads(extra):
            if isinstance(ev, dict) and ev.get("step") == "landed":
                events.append((ev_n, {
                    "card": card or None,
                    "issue": issue if issue >= 0 else None,
                    "sha": ev.get("sha"),
                    "time": ev.get("time"),
                    "step": "landed",
                }))
    events.sort(key=lambda x: x[0])
    out = [dumps(ev) for _, ev in events]
    where = " OR ".join(conds)
    # Unary + keeps SQLite on the issue/card indexes (MULTI-INDEX OR) instead of scanning every landed row via *_step.
    for t in ("retried", "cards"):
        rows = db.execute(f'SELECT line FROM "{t}" WHERE +step = \'landed\' AND ({where}) ORDER BY n', params)
        for o in objects(rows, decode=cardruns.record):
            out.append(dumps({
                "card": o.get("card"),
                "issue": o.get("issue"),
                "sha": o.get("sha"),
                "time": o.get("time"),
                "step": "landed",
            }))
    return out


def answer(db, q, a):
    if q == "splitparts":
        return _splitparts(db, a)
    if q == "usdsplits":
        return _usdsplits(db, a)
    if q == "issue0picked":
        return _issue0picked(db, a)
    if q == "landedrefs":
        return _landedrefs(db, a)
    one = lambda sql, *p: [r[0] for r in db.execute(sql, p)]
    if q == "lines":
        if a[0] not in TABLES:
            fail(f"no table {a[0]}")
        return one(f'SELECT line FROM "{a[0]}" ORDER BY n')
    if q == "issue":
        if a[0] not in TABLES or not a[1].isdigit():
            fail(f"not a table and an issue number: {' '.join(a)}")
        if a[0] in ("cards", "retried"):
            from .rowsview import issuepick
            issue = int(a[1])
            rows = db.execute(f'SELECT card, line FROM "{a[0]}" WHERE issue = ? ORDER BY n', (issue,))
            return [line for card, line in rows if not issuepick(card, issue)]
        return one(f'SELECT line FROM "{a[0]}" WHERE issue = ? ORDER BY n', int(a[1]))
    if q == "issuecards":
        nums = set(a[1].split(","))
        if not a[0].isdigit() or not all(n.isdigit() for n in nums):
            fail(f"not an issue and line numbers: {' '.join(a)}")
        # A rewrite can move a known line into a slot the last check marked unknown.
        rows = db.execute("SELECT n, line FROM cards WHERE issue = ? ORDER BY n", (int(a[0]),))
        return [line for n, line in rows if str(n) not in nums or not is_unknown(line)]
    if q == "declined":
        if not a[1].isdigit():
            fail(f"not a card, an issue number and a repo: {' '.join(a)}")
        # The card and issue indexes find the rows; the repo is read from the line of another card alone (a line of
        # the card counts with no repo: one written before the list kept it).
        n = int(a[1])
        rows = db.execute("SELECT line, card FROM declined WHERE card = ? OR (issue = ? AND ? != 0) ORDER BY n", (a[0], n, n))
        return [l for l, c in rows if c == a[0] or next(objects([(l,)]), {}).get("repo") == a[2]]
    if q == "tail":
        if a[0] not in TABLES or not a[1].isdigit():
            fail(f"not a table and a count: {' '.join(a)}")
        return one(f'SELECT line FROM (SELECT n, line FROM "{a[0]}" ORDER BY n DESC LIMIT ?) ORDER BY n', int(a[1]))
    if q == "card":
        return one("SELECT line FROM cards WHERE card = ? ORDER BY n", a[0])
    if q == "retriedcard":
        return one("SELECT line FROM retried WHERE card = ? ORDER BY n", a[0])
    if q == "last":
        return one("SELECT line FROM cards WHERE card = ? ORDER BY n DESC LIMIT 1", a[0])
    if q == "lastreview":
        return one("SELECT line FROM cards WHERE card = ? AND step = 'review' ORDER BY n DESC LIMIT 1", a[0])
    if q == "ended":
        return [str(bool(one("SELECT 1 FROM cards WHERE card = ? AND step IN ('landed', 'closed', 'blocked') LIMIT 1",
                            a[0]))).lower()]
    if q == "tested":
        rows = db.execute("SELECT line FROM cards WHERE card = ? AND step = 'test'", (a[0],))
        return [str(any(o.get("checks") is not True and o.get("list", {}).get("files") != 0
                        for o in objects(rows))).lower()]
    if q == "pushes":
        out = []
        for t in ("cards", "retried"):
            for o in objects(db.execute(f"SELECT line FROM {t} WHERE step IN ('push', 'pushed') ORDER BY n"), decode=cardruns.record):
                p = {"step": o.get("step"), "time": o.get("time"), "sec": o.get("sec")}
                if isinstance(o.get("head"), str) and o["head"] != "":
                    p["head"] = o["head"]
                out.append(dumps(p))
        return out
    if q == "yes":
        out = []
        for o in objects(db.execute("SELECT line FROM cards WHERE step = 'blocked' ORDER BY n"), decode=cardruns.record):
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
                if any(isinstance(o.get(k), (int, float)) and not isinstance(o.get(k), bool) for k in ("pct", "fiveHourPct"))
                and isinstance(o.get("time"), str) and (o.get("account") or "") == a[0]]
    if q == "failedtests":
        marked = set(map(int, a[0].split(","))) if a else set()
        out = []
        for t in ("retried", "cards"):
            for n, raw in db.execute(f"SELECT n, line FROM {t} WHERE step = 'test' ORDER BY n"):
                for o in objects([(raw,)]):
                    r = o.get("rerun")
                    if (o.get("result") == "fail" or (
                        o.get("result") == "pass" and isinstance(r, dict) and isinstance(r.get("failures"), dict)
                    )) and not (t == "cards" and n in marked and is_unknown(raw)):
                        out.append(raw)
        return out


def say(text):
    """text on stdout. A reader that stopped reading (`| head -1`) is no error: the rest is dropped, with no traceback,
    and stdout is pointed at /dev/null so Python's flush at exit does not raise it again."""
    try:
        sys.stdout.write(text)
        sys.stdout.flush()
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())


def _parse_asks(argv):
    asks, cur = [], []
    for x in argv + ["--"]:
        # The word after these questions is a repo name, and a host record may name its repo "--".
        if x != "--" or (cur[2:] if cur[:1] == ["-o"] else cur) in (["usdsplits"], ["issue0picked"]):
            cur.append(x)
            continue
        out = None
        if cur[:1] == ["-o"]:
            if len(cur) < 2:
                fail("-o names no file")
            out, cur = mine(cur[1]), cur[2:]
        marks = []
        if cur[:1] == ["failedtests"] and len(cur) == 2 and cur[1].startswith("--unknown="):
            marks = [cur.pop().split("=", 1)[1]]
            if not all(m.isascii() and m.isdigit() for m in marks[0].split(",")):
                fail(f"not line numbers: {marks[0]}")
        if not cur or cur[0] not in QUESTIONS or len(cur) - 1 != QUESTIONS[cur[0]]:
            fail(f"not a question: {' '.join(cur)}")
        asks.append((out, cur[0], cur[1:] + marks))
        cur = []
    if cur:
        fail(f"not a question: {' '.join(cur)}")
    return asks


def _needed_tables(asks):
    need = set()
    picks = set()
    by_q = {"pushes": {"cards", "retried"}, "failedtests": {"cards", "retried"}, "samples": {"samples"},
            "limit": {"limit"}, "declined": {"declined"}, "retriedcard": {"retried"},
            "issue0picked": {"cards", "retried"}}
    for _, q, a in asks:
        if q in ("pickhist", "hascard", "pickcard"):
            if a[0] not in pickhist.SOURCES:
                fail(f"no pick history source {a[0]}")
            picks.add(a[0])
            continue
        if q in ("splitparts", "usdsplits", "landedrefs"):
            need |= {"cards", "retried"}
            picks.add("ended")
            continue
        need |= set(a[:1]) if q in ("lines", "since", "issue", "tail") else by_q.get(q, {"cards"})
    return sorted(t for t in need if t in TABLES), sorted(picks)


def _run_ask(db, folder, q, a):
    if q in ("pickhist", "hascard", "pickcard"):
        if q == "pickhist":
            return pickhist.query_lines(db, a[0])
        if q == "hascard":
            return pickhist.has_card(db, a[0], a[1])
        return pickhist.card_sum(db, a[0], a[1])
    return since(db, folder, a) if q == "since" else answer(db, q, a)


def answers(folder, asks, *, config=None, extra=None):
    """Read all answers in one snapshot, including any file bytes read by since."""
    need, picks = _needed_tables(asks)
    for write in (False, True):
        db = opened(folder, need, write=write, picks=picks, config=config)
        try:
            # The summary export checks live file stamps. Do that before reading the
            # lines, while a later append can only affect the next snapshot.
            if extra is not None:
                extra(db)
            result = [_run_ask(db, folder, q, a) for _, q, a in asks]
            db.commit()
            return result
        except HistoryChanged:
            db.rollback()
            if write:
                raise
        finally:
            db.close()


def ask(folder, argv):
    asks = _parse_asks(argv)
    # The lock is let go before any answer is written: a reader of one call's pipe may wait on another call (two
    # process substitutions of one jq), and a call that held the lock while its pipe was full would hold that other
    # call back until its lock wait ran out.
    for (out, _, _), lines in zip(asks, answers(folder, asks)):
        text = "".join(l + "\n" for l in lines)
        if out is None:
            say(text)
        else:
            with open(out, "w", encoding="utf-8") as f:
                f.write(text)
    return 0


def lastlines(folder):
    """Each card's latest line in the card records, from the cardlast table, in the order of the record's n."""
    db = opened(folder, ["cards"])
    text = "".join(r[0] + "\n" for r in db.execute("SELECT line FROM cardlast ORDER BY n"))
    # The lock is let go before the lines are written, as in ask.
    db.commit()
    say(text)
    return 0


def _table_cmd(folder, cmd, args):
    if cmd == "rewrite" and args in (["cards", "archive"], ["retried", "archive"]):
        return rewrite(folder, args[0], stdin(), archive=True)
    if cmd in ("append", "rewrite") and len(args) in (1, 2) and args[0] in TABLES and args[1:] in ([], ["sync"]):
        durable = args[1:] == ["sync"]
        return append(folder, args[0], durable) if cmd == "append" else rewrite(folder, args[0], stdin(), durable)
    if cmd == "keep" and len(args) == 3 and args[0] in TABLES and args[1].isdigit() and args[2].isdigit():
        return keep(folder, args[0], int(args[1]), int(args[2]))
    return None


def main(argv):
    if len(argv) < 3:
        fail("usage: state.py <state folder> append <table> [sync] | ask <question> [<arg>...] [-- ...]")
    folder, cmd, args = argv[1], argv[2], argv[3:]
    if cmd in ("priced-steps", "kept-prices") and len(args) <= 1:
        from . import summaries
        try:
            prices = json.loads(args[0]) if args else None
            if prices is not None and not isinstance(prices, dict):
                fail(f"{cmd} prices must be a JSON object")
            kept = cmd == "kept-prices"
            with contextlib.closing(opened(folder, () if kept else summaries.SOURCES)) as db, db:
                if kept:
                    print(json.dumps(summaries.bench_prices(db, sys.stdin, prices)))
                else:
                    print("[" + ",".join(summaries.priced_steps(db, folder, prices=prices)) + "]")
        except (OSError, ValueError, sqlite3.Error) as exc:
            fail(f"cannot read benchmark session prices: {exc}")
        return 0
    res = _table_cmd(folder, cmd, args)
    if res is not None:
        return res
    if cmd == "--rebuild" and not args:
        from . import summarybuild
        with contextlib.closing(opened(folder, [])) as db:
            db.commit()
            if not summarybuild.ensure(db, folder, None, force=True):
                print("state.py: summary build in progress or archive changed during rebuild", file=sys.stderr)
                return 1
        return 0
    if cmd == "old-rules" and not args:
        from . import summaries
        with contextlib.closing(connect(folder)) as db:
            return 0 if summaries.old_rules(db, folder) else 1
    if cmd == "check" and len(args) == 1:
        return check(folder, args[0])
    if cmd == "sync" and len(args) == 1:
        return syncfile(mine(args[0]))
    if cmd == "last" and not args:
        return lastlines(folder)
    if cmd == "vacuum" and not args:
        from .snapshot.cleanup import cleanup
        cleanup(folder)
        with contextlib.closing(connect(folder)) as db:
            free, pages = db.execute(
                "SELECT freelist_count, page_count FROM pragma_freelist_count, pragma_page_count"
            ).fetchone()
            if free * 4 > pages:
                db.execute("VACUUM")
            # An open daemon connection can keep an earlier rewrite's WAL on disk.
            busy, _, _ = db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            if busy:
                fail("cannot truncate state.db-wal because the database is busy")
        return 0
    if cmd == "ask":
        return ask(folder, args)
    if cmd == "findings" and len(args) == 4:
        return tables.reviewindex.run(folder, args, tables, is_unknown)
    if cmd == "pickindex":
        return pickhist.cmd(folder, args, tables, stdin)
    fail(f"unknown command: {' '.join(argv[2:])}")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--daemon"]:
        if len(sys.argv) != 3:
            fail("usage: state.py --daemon <sock>")
        from . import daemon

        sys.exit(daemon.serve(sys.argv[2]))
    sys.exit(main(sys.argv))
