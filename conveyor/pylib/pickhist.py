# SPDX-License-Identifier: Apache-2.0
"""Compact pick history index in state.db for retried.jsonl and archive/ended.jsonl.

One row per (source, issue, card) keeps the last step, result, time, latest picked time and entry, and a compact JSON
list of pick-relevant events (split, followups, replaces, landed, pushed, closed, blocked, filed, whole, grown, start).
When pickmeta matches os.stat() of the file (exists, size, inode, mtime_ns) and INDEX_VERSION, picks read state.db
without opening the history files; when the index is missing (deleted rows or dropped tables), its version changed, or
the file changed externally, ensure() rebuilds that source once from the file and logs to stderr.
"""
import json
import os
import sqlite3
import sys

SOURCES = {
    "retried": "retried.jsonl",
    "ended": os.path.join("archive", "ended.jsonl"),
}
ENDED_EVENTS = ("landed", "pushed", "closed", "blocked", "filed", "whole")
# Bump whenever the projected row shape changes so existing pickhist rows rebuild once.
INDEX_VERSION = 2


def dumps(o):
    return json.dumps(o, ensure_ascii=False, separators=(",", ":"))


def create_schema(db):
    db.execute(
        "CREATE TABLE IF NOT EXISTS pickmeta ("
        "source TEXT PRIMARY KEY, exists_flag INTEGER NOT NULL, "
        "size INTEGER NOT NULL, ino INTEGER NOT NULL, mtime_ns INTEGER NOT NULL, "
        "lines INTEGER NOT NULL, next_seq INTEGER NOT NULL, "
        "version INTEGER NOT NULL DEFAULT 0)"
    )
    cols = {r[1] for r in db.execute("PRAGMA table_info(pickmeta)")}
    if "version" not in cols:
        db.execute("ALTER TABLE pickmeta ADD COLUMN version INTEGER NOT NULL DEFAULT 0")
    db.execute(
        "CREATE TABLE IF NOT EXISTS pickhist ("
        "source TEXT NOT NULL, issue INTEGER NOT NULL, card TEXT NOT NULL, "
        "first_n INTEGER NOT NULL, last_n INTEGER NOT NULL, "
        "step TEXT, result TEXT, time TEXT, picked_time TEXT, entry TEXT, main_red TEXT, "
        "extra TEXT, PRIMARY KEY (source, issue, card))"
    )
    db.execute("CREATE INDEX IF NOT EXISTS pickhist_card ON pickhist (source, card)")
    db.execute("CREATE INDEX IF NOT EXISTS pickhist_order ON pickhist (source, first_n)")


def source_path(folder, source):
    return os.path.join(folder, SOURCES[source])


def stat_key(path):
    try:
        st = os.stat(path)
    except FileNotFoundError:
        return (0, 0, 0, 0)
    return (1, st.st_size, st.st_ino, st.st_mtime_ns)


def _str(v):
    return v if isinstance(v, str) else None


def _issue(v):
    return v if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else -1


def _project_split(s):
    if not isinstance(s, dict):
        return None
    out = {}
    if "cards" in s:
        out["cards"] = s["cards"]
    filed = s.get("filed")
    if isinstance(filed, list):
        out["filed"] = [x for x in filed if isinstance(x, (int, float)) and not isinstance(x, bool)]
    resumed = s.get("resumed")
    if isinstance(resumed, str):
        out["resumed"] = resumed
        slices = s.get("slices")
        if isinstance(slices, list):
            out["slices"] = [
                {"dependsOn": sl.get("dependsOn") if isinstance(sl, dict) else None}
                for sl in slices
            ]
    return out


def _ended_event(step, o):
    ev = {"step": step}
    t = _str(o.get("time"))
    if t is not None:
        ev["time"] = t
    if step == "landed":
        ev["sha"] = o.get("sha") if isinstance(o.get("sha"), str) else ""
        if o.get("filing") is True:
            ev["filing"] = True
    elif step == "closed":
        ev["reason"] = o.get("reason") if isinstance(o.get("reason"), str) else ""
    return ev


def _start_event(source, o):
    of_file = source == "ended" and o.get("of") == "file"
    has_plan = o.get("plan") is not None
    handed = o.get("handed") if isinstance(o.get("handed"), list) else None
    has_replaces = isinstance(o.get("replaces"), list)
    if not (of_file or has_plan or handed is not None or has_replaces):
        return None
    ev = {"step": "start"}
    t = _str(o.get("time"))
    if t is not None:
        ev["time"] = t
    if of_file:
        ev["of"] = "file"
    if has_plan:
        ev["plan"] = True
    if handed is not None:
        ev["handed"] = handed
    return ev


def _grown_event(o):
    g = o.get("grown")
    if not isinstance(g, dict):
        return None
    has_filed = isinstance(g.get("filed"), list)
    has_cards = isinstance(g.get("cards"), list)
    if not (has_filed or has_cards):
        return None
    grown = {}
    if has_filed:
        grown["filed"] = g["filed"]
    if has_cards:
        grown["cards"] = g["cards"]
    slices = g.get("slices")
    if isinstance(slices, list):
        grown["slices"] = [
            {"files": sl["files"]} if isinstance(sl, dict) and isinstance(sl.get("files"), list) else {}
            for sl in slices
        ]
    ev = {"step": "grown", "grown": grown}
    res = _str(o.get("result"))
    if res is not None:
        ev["result"] = res
    return ev


def _step_event(source, step, o):
    if step == "split":
        ev = {"step": "split", "result": _str(o.get("result")), "time": _str(o.get("time"))}
        sp = _project_split(o.get("split"))
        if sp is not None:
            ev["split"] = sp
        return ev
    if step == "start":
        return _start_event(source, o)
    if step == "grown":
        return _grown_event(o)
    if source == "ended" and step in ENDED_EVENTS:
        return _ended_event(step, o)
    return None


def _event_for(source, o, card, issue):
    step = _str(o.get("step"))
    followups = o.get("followups") if source == "ended" and isinstance(o.get("followups"), list) else None
    replaces = o.get("replaces") if isinstance(o.get("replaces"), list) else None
    ev = _step_event(source, step, o)
    if ev is None:
        if followups is None and replaces is None:
            return None
        ev = {}
    # usdparts() (lib/splithelpers.sh) counts the split parts of its own repo alone (state.py usdsplits).
    if step in ("split", "grown") and _str(o.get("repo")) is not None:
        ev["repo"] = o["repo"]
    if card:
        ev["card"] = card
    if issue >= 0:
        ev["issue"] = issue
    if followups is not None:
        ev["followups"] = followups
    if replaces is not None:
        ev["replaces"] = replaces
        t = _str(o.get("time"))
        if t is not None and "time" not in ev:
            ev["time"] = t
    return ev


def _merge_row(rows, source, o, n):
    card = _str(o.get("card")) or ""
    issue = _issue(o.get("issue"))
    step = _str(o.get("step"))
    result = _str(o.get("result"))
    tm = _str(o.get("time"))
    picked_t = tm if step == "picked" else None
    entry = _str(o.get("entry")) if step == "picked" else None
    main_red = _str(o.get("mainRed")) if source == "retried" and step == "picked" else None
    ev = _event_for(source, o, card, issue)
    key = (issue, card)
    rec = rows.get(key)
    if rec is None:
        rows[key] = [n, n, step, result, tm, picked_t, entry, main_red, [[n, ev]] if ev is not None else []]
        return
    rec[1], rec[2], rec[3], rec[4] = n, step, result, tm
    if picked_t is not None and (rec[5] is None or picked_t >= rec[5]):
        rec[5] = picked_t
    if entry is not None:
        rec[6] = entry
    if main_red is not None:
        rec[7] = main_red
    if ev is not None:
        rec[8].append([n, ev])


def _apply_lines(rows, source, data, seq):
    """Parse whole lines of data into rows keyed by (issue, card); returns (line_count, next_seq)."""
    if not data:
        return (0, seq)
    end = data.rfind(b"\n")
    if end < 0:
        return (0, seq)
    lines = data[:end].decode("utf-8", "replace").split("\n")
    for line in lines:
        n = seq
        seq += 1
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if isinstance(o, dict):
            _merge_row(rows, source, o, n)
    return (len(lines), seq)


def _flush_rows(db, source, rows, clear=False):
    if clear:
        db.execute("DELETE FROM pickhist WHERE source = ?", (source,))
        batch = [
            (source, issue, card, r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7], dumps(r[8]) if r[8] else None)
            for (issue, card), r in rows.items()
        ]
        if batch:
            db.executemany(
                "INSERT INTO pickhist (source, issue, card, first_n, last_n, step, result, time, picked_time, entry, main_red, extra) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                batch,
            )
        return
    for (issue, card), r in rows.items():
        old = db.execute(
            "SELECT first_n, picked_time, entry, main_red, extra FROM pickhist WHERE source = ? AND issue = ? AND card = ?",
            (source, issue, card),
        ).fetchone()
        if old is None:
            extra_s = dumps(r[8]) if r[8] else None
            db.execute(
                "INSERT INTO pickhist (source, issue, card, first_n, last_n, step, result, time, picked_time, entry, main_red, extra) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (source, issue, card, r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7], extra_s),
            )
            continue
        first_n = min(old[0], r[0])
        picked_t = r[5] if r[5] is not None and (old[1] is None or r[5] >= old[1]) else old[1]
        entry = r[6] if r[6] is not None else old[2]
        main_red = r[7] if r[7] is not None else old[3]
        if r[8]:
            extra_list = json.loads(old[4]) if old[4] else []
            extra_list.extend(r[8])
            extra_s = dumps(extra_list)
        else:
            extra_s = old[4]
        db.execute(
            "UPDATE pickhist SET first_n = ?, last_n = ?, step = ?, result = ?, time = ?, picked_time = ?, entry = ?, main_red = ?, extra = ? "
            "WHERE source = ? AND issue = ? AND card = ?",
            (first_n, r[1], r[2], r[3], r[4], picked_t, entry, main_red, extra_s, source, issue, card),
        )


def _write_meta(db, source, key, lines, next_seq):
    db.execute(
        "INSERT OR REPLACE INTO pickmeta (source, exists_flag, size, ino, mtime_ns, lines, next_seq, version) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        (source, key[0], key[1], key[2], key[3], lines, next_seq, INDEX_VERSION),
    )


def _get_meta(db, source):
    try:
        return db.execute(
            "SELECT exists_flag, size, ino, mtime_ns, lines, next_seq, version FROM pickmeta WHERE source = ?",
            (source,),
        ).fetchone()
    except sqlite3.OperationalError:
        return None


def rebuild(db, folder, source, reason=None, log=True):
    create_schema(db)
    path = source_path(folder, source)
    prev = _get_meta(db, source)
    key = stat_key(path)
    if key[0] == 0:
        db.execute("DELETE FROM pickhist WHERE source = ?", (source,))
        _write_meta(db, source, key, 0, 0)
        if log and prev is not None and prev[0] == 1:
            print(f"state.py: rebuilt the {source} pick index in state.db from {path} (0 lines; file removed)", file=sys.stderr)
        return
    with open(path, "rb") as f:
        data = f.read()
        st = os.fstat(f.fileno())
    key = (1, st.st_size, st.st_ino, st.st_mtime_ns)
    rows = {}
    lines, next_seq = _apply_lines(rows, source, data, 0)
    _flush_rows(db, source, rows, clear=True)
    _write_meta(db, source, key, lines, next_seq)
    if log and (lines > 0 or prev is not None or reason is not None):
        detail = reason or (
            "index was missing" if prev is None
            else f"index version changed from {prev[6]} to {INDEX_VERSION}" if prev[6] != INDEX_VERSION
            else f"indexed {prev[4]} lines" if prev[4] != lines
            else "file changed since indexed"
        )
        print(f"state.py: rebuilt the {source} pick index in state.db from {path} ({lines} lines; {detail})", file=sys.stderr)


def ensure(db, folder, source, *, check=False):
    if source not in SOURCES:
        raise ValueError(f"unknown pick history source: {source}")
    meta = _get_meta(db, source)
    path = source_path(folder, source)
    key = stat_key(path)
    if meta is not None and meta[6] == INDEX_VERSION and (meta[0], meta[1], meta[2], meta[3]) == key:
        try:
            row = db.execute("SELECT 1 FROM pickhist WHERE source = ? LIMIT 1", (source,)).fetchone()
        except sqlite3.OperationalError:
            if check:
                return False
            rebuild(db, folder, source, reason="index table was missing", log=True)
            return
        if check:
            return row is not None or meta[4] == 0
        if row is None and meta[4] > 0:
            rebuild(db, folder, source, reason="index rows were missing", log=True)
        return
    if check:
        return False
    rebuild(db, folder, source, log=True)


def on_append(db, folder, source, pre_key, post_st, data):
    """Update pickhist incrementally inside the caller's open transaction after appending data."""
    create_schema(db)
    meta = _get_meta(db, source)
    post_key = (1, post_st.st_size, post_st.st_ino, post_st.st_mtime_ns)
    if pre_key[1] == 0:
        rows = {}
        added, next_seq = _apply_lines(rows, source, data, 0)
        _flush_rows(db, source, rows, clear=True)
        _write_meta(db, source, post_key, added, next_seq)
        return
    if meta is not None and meta[6] == INDEX_VERSION and (meta[0], meta[1], meta[2], meta[3]) == pre_key:
        rows = {}
        added, next_seq = _apply_lines(rows, source, data, meta[5])
        _flush_rows(db, source, rows, clear=False)
        _write_meta(db, source, post_key, meta[4] + added, next_seq)
        return
    if meta is not None:
        db.execute("DELETE FROM pickmeta WHERE source = ?", (source,))


def on_rewrite(db, folder, source, post_st, data):
    """Rebuild pickhist for source directly from the rewritten bytes inside the caller's open transaction."""
    create_schema(db)
    post_key = (1, post_st.st_size, post_st.st_ino, post_st.st_mtime_ns)
    rows = {}
    lines, next_seq = _apply_lines(rows, source, data, 0)
    _flush_rows(db, source, rows, clear=True)
    _write_meta(db, source, post_key, lines, next_seq)


def _compact(base, pairs):
    out = dict(base)
    for k, v in pairs:
        if v is not None:
            out[k] = v
    return out


def _row_items(source, row):
    issue, card, first_n, step, result, tm, picked_t, entry, main_red, extra = row
    base = {}
    if card:
        base["card"] = card
    if issue >= 0:
        base["issue"] = issue
    extras = json.loads(extra) if extra else []
    items = []
    if picked_t is not None or entry is not None or main_red is not None:
        items.append((first_n, _compact(base, (("step", "picked"), ("time", picked_t), ("entry", entry), ("mainRed", main_red)))))
    elif not extras:
        items.append((first_n, _compact(base, (("step", step), ("result", result), ("time", tm)))))
    elif source == "ended" and extras[0][0] > first_n:
        items.append((first_n, base))
    items.extend(extras)
    return items


def query_lines(db, source):
    """Projected pick history lines for source in original sequence order."""
    return [dumps(record) for record in query_records(db, source)]


def query_records(db, source):
    """Keep the picker's records in memory without a JSON round trip per event."""
    q = db.execute(
        "SELECT issue, card, first_n, step, result, time, picked_time, entry, main_red, extra "
        "FROM pickhist WHERE source = ?",
        (source,),
    )
    items = []
    for row in q:
        items.extend(_row_items(source, row))
    items.sort(key=lambda x: x[0])
    return [record for _, record in items]


def has_card(db, source, card):
    found = db.execute(
        "SELECT 1 FROM pickhist WHERE source = ? AND card = ? LIMIT 1",
        (source, card),
    ).fetchone()
    return ["true" if found else "false"]


def card_sum(db, source, card):
    rows = db.execute(
        "SELECT issue, card, first_n, last_n, step, result, time, picked_time, entry "
        "FROM pickhist WHERE source = ? AND card = ? ORDER BY issue",
        (source, card),
    ).fetchall()
    return [dumps(rows)]


def _cmd_append(db, folder, src, data):
    if data is None:
        raise RuntimeError("pickindex append received no stdin")
    if not data:
        return
    st = os.stat(source_path(folder, src))
    pre_size = st.st_size - len(data)
    create_schema(db)
    meta = _get_meta(db, src)
    if not data.endswith(b"\n"):
        rebuild(db, folder, src, reason="appended data had no trailing newline", log=True)
    elif pre_size == 0:
        rows = {}
        added, next_seq = _apply_lines(rows, src, data, 0)
        _flush_rows(db, src, rows, clear=True)
        _write_meta(db, src, (1, st.st_size, st.st_ino, st.st_mtime_ns), added, next_seq)
    elif meta is not None and meta[6] == INDEX_VERSION and meta[0] == 1 and meta[1] == pre_size and meta[2] == st.st_ino:
        rows = {}
        added, next_seq = _apply_lines(rows, src, data, meta[5])
        _flush_rows(db, src, rows, clear=False)
        _write_meta(db, src, (1, st.st_size, st.st_ino, st.st_mtime_ns), meta[4] + added, next_seq)
    else:
        reason = (
            f"index version changed from {meta[6]} to {INDEX_VERSION}"
            if meta is not None and meta[6] != INDEX_VERSION
            else "index was missing or out of sync"
        )
        rebuild(db, folder, src, reason=reason, log=True)


def cmd(folder, argv, tables_mod, read_stdin):
    """CLI handler for: state.py <folder> pickindex <retried|ended|all> [append|rewrite|rebuild]."""
    if not argv or len(argv) > 2:
        print("state.py: usage: pickindex <retried|ended|all> [append|rewrite|rebuild]", file=sys.stderr)
        return 2
    target = argv[0]
    mode = argv[1] if len(argv) == 2 else "rebuild"
    if target not in ("retried", "ended", "all") or mode not in ("append", "rewrite", "rebuild"):
        print(f"state.py: invalid pickindex arguments: {' '.join(argv)}", file=sys.stderr)
        return 2
    if mode == "append" and target == "all":
        print("state.py: pickindex append takes one source (retried or ended)", file=sys.stderr)
        return 2
    sources = list(SOURCES) if target == "all" else [target]
    db = tables_mod.opened(folder, [], write=True)
    try:
        if mode == "append":
            _cmd_append(db, folder, sources[0], read_stdin())
        elif mode == "rewrite":
            for src in sources:
                rebuild(db, folder, src, log=False)
        else:
            for src in sources:
                rebuild(db, folder, src, reason="explicit rebuild", log=True)
        db.commit()
    except Exception:
        if db.in_transaction:
            db.rollback()
        raise
    return 0
