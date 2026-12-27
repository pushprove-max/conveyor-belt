# SPDX-License-Identifier: Apache-2.0
"""The snapshot's copy of the card records and what it reads beside them (snapcopy(), lib/snapshot.sh), the check of
that copy and the set-aside of a bad line (check(), quarantine(), putback(), lib/views.sh), and the hold of new
issues before the copy (adopt(), adopted(), lib/control.sh).

The copy is the state database's answer to one call (pylib.state, in this process): the card lines added since the
copy kept between builds (`since cards`), the retried lines, the pushes, the cards waiting for the owner's yes, the
samples and the declined list, read in one transaction under the lock on <state>/cards.jsonl.checked.lock, as
snapcopy() reads them. The main-red record's push entries are read with it, under that record's lock (redheld(),
lib/views.sh). The kept copy is the shell's, in its names and formats: cards.jsonl.copy, .copy.at (`<end> <mark>
<lineage> <bytes>`) and .copy.counts (`<count> TAB <card>`), so a bash build and a Python build can follow each
other. An append replaces the file only when another reader holds a link. This build
reads it through its own link, cards.jsonl.copy.r<pid> (link()), which assemble.build() removes when the build ends."""
import contextlib
import contextvars
import fcntl
import glob
import gzip
import json
import os
import re
import shutil
import sqlite3
import sys
import time

from .. import locks, pickhist, state, summaries, tables
from ..control import core
from . import testhist
from .cards import readat
from .facts import readjson, readtext
from .jqv import fromdate_or, todate, unique
from .jqv import loads as jload
from .release import cksum


def _schema():
    from .. import schema
    return schema


@contextlib.contextmanager
def waited(path, limit, shared=False):
    """The lock on path, waited for at most limit seconds (TimeoutError past it), as the engine's readers do."""
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o666)
    try:
        end = time.monotonic() + limit
        while True:
            try:
                fcntl.flock(fd, (fcntl.LOCK_SH if shared else fcntl.LOCK_EX) | fcntl.LOCK_NB)
                if os.path.samestat(os.fstat(fd), os.stat(path)):
                    break
                old = fd
                fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CLOEXEC)
                os.close(old)
            except BlockingIOError:
                if time.monotonic() >= end:
                    raise TimeoutError(path) from None
                time.sleep(0.05)
        yield fd
    finally:
        os.close(fd)


_ASK_EXPORT: contextvars.ContextVar[tuple | None] = contextvars.ContextVar("_ASK_EXPORT", default=None)


def ask(folder, qs):
    """The state database's answers to the questions qs ([(question, args)]) in one transaction, each a list of
    lines, as `stdb ask` gives them."""
    with tables.turn(folder):
        cfg, extra = _ASK_EXPORT.get() or (None, None)
        return state.answers(folder, [(None, q, a) for q, a in qs], config=cfg, extra=extra)


def append(folder, t, line):
    """stdb append <t>: the line added to the table's file, and the table brought up to date with it."""
    with tables.turn(folder):
        db = tables.opened(folder, [t], write=True)
        try:
            with open(os.path.join(folder, tables.TABLES[t]), "ab") as fh:
                fh.write((line + "\n").encode("utf-8"))
            tables.sync(db, folder, t)
            db.commit()
        finally:
            db.close()


def keep(folder, t, over, n):
    """stdb keep <t> <over> <n>."""
    with tables.turn(folder):
        return state.keep(folder, t, over, n)


def rewrite(folder, t, data):
    """stdb rewrite <t> of data, in the folder's turn."""
    with tables.turn(folder):
        return state.rewrite(folder, t, data)


def loads(lines):
    """Each line that reads as a JSON object, in order."""
    out = []
    for l in lines:
        try:
            o = jload(l)
        except ValueError:
            continue
        if isinstance(o, dict):
            out.append(o)
    return out


@contextlib.contextmanager
def redheld(f):
    """redheld(), lib/views.sh: the main-red record, read under its lock held shared, which
    stays held until the with ends. redpick() (lib/mainred.sh) names a fix card in the record and appends its picked
    line under that lock, so the card records read in the with show both or neither. A lock not had in locklimit
    seconds (a pick stopped while it held it) reads the record as it is."""
    p = f.path("MAINRED")
    with contextlib.ExitStack() as s:
        with contextlib.suppress(TimeoutError):
            s.enter_context(waited(p + ".lock", f.locklimit, shared=True))
        yield readjson(p)


def redpush(v):
    """The push entries [{check, card}] of the main-red record v: each push entry's check, and the file of each case
    of every entry (cut at 100 characters), the check of a failed run before the push, as redheld() writes them."""
    out = []
    try:
        for r in (v or {}).get("reds") or []:
            if not isinstance(r, dict):
                continue
            if r.get("push") is not None:
                out.append({"check": r["push"].get("check"), "card": r.get("card")})
            out += [{"check": c["file"][:100], "card": r.get("card")} for c in r.get("cases") or []
                    if isinstance(c, dict) and isinstance(c.get("file"), str)]
    except (AttributeError, TypeError):
        return []
    return out


def checked(lines):
    """schema.check() of the lines: (bad line numbers, unknown line numbers), from 1."""
    out = _schema().check(lines, jload)
    return {n for n, _, k in out if k == "bad"}, [(n, w) for n, w, k in out if k == "unknown"]


def quarantine(f, err):
    """Under the records' lock (the caller's): each bad line of the card records moved to QUARANTINE, the records
    rewritten without them; False when it could not be done."""
    try:
        (lines,) = ask(f.st, [("lines", ["cards"])])
    except Exception:  # noqa: BLE001 - the database could not be read: nothing is set aside
        print("conveyor: cannot read the card records to set a bad line aside; nothing changed", file=err)
        return False
    out = _schema().check(lines)
    bad = {n: w for n, w, k in out if k == "bad"}
    if not bad:
        return True
    at = todate(time.time())
    try:
        with open(f.path("QUARANTINE"), "a", encoding="utf-8") as q:
            q.writelines(qline({"line": n, "field": bad[n], "time": at, "record": lines[n - 1]}) + "\n" for n in sorted(bad))
    except OSError:
        print(f"conveyor: cannot write {f.path('QUARANTINE')}; the card records are unchanged", file=err)
        return False
    rest = "".join(l + "\n" for i, l in enumerate(lines, 1) if i not in bad).encode("utf-8")
    with locks.held(f.state + ".checked.lock"):
        if rewrite(f.st, "cards", rest) not in (0, None):
            print("conveyor: the card records were not rewritten whole", file=err)
            return False
    for n in sorted(bad):
        print(f"conveyor: {f.state} line {n} is not a whole record of a known step (the check refused {bad[n]}); "
              f"it is set aside in {f.path('QUARANTINE')}", file=err)
    return True


def qsplit(f):
    """QUARANTINE's entries, each (keep, back, retried, cards-YYYY-MM or moved, the entry), as qsplit() reads them
    (lib/qsplit.sh)."""
    es = []
    for l in (readtext(f.path("QUARANTINE")) or "").split("\n"):
        if l.strip():
            es.append(json.loads(l))
    bad = {n for n, _, _ in _schema().check([e.get("record") for e in es])}
    (ret,) = ask(f.st, [("lines", ["retried"])])
    a = os.path.join(f.st, "archive")
    ret, end = qcards(ret), qcards((readtext(os.path.join(a, "ended.jsonl")) or "").split("\n"))
    out = []
    for i, e in enumerate(es, 1):
        c = json.loads(e["record"]).get("card") if i not in bad else None
        out.append(("keep" if i in bad else "retried" if c in ret else "moved" if c in end else "back", e))
    return qarch(a, out)


def qcards(lines):
    """qcards(): the cards of the lines (a line that is not a JSON object with a card is skipped)."""
    out = set()
    for l in lines:
        try:
            c = json.loads(l).get("card")
        except (ValueError, AttributeError):
            continue
        if isinstance(c, str):
            out.add(c)
    return out


def archnames(a, src="cards"):
    """The names of folder a's archive files (cards-YYYY-MM.jsonl.gz: ARCHIVE, lib/records.sh), oldest month first;
    none when the folder cannot be read."""
    try:
        return sorted(n for n in os.listdir(a) if re.fullmatch(rf"{src}-[0-9]{{4}}-[0-9]{{2}}\.jsonl\.gz", n))
    except FileNotFoundError:
        return []


def archstat(path):
    st = os.stat(path)
    return path, st.st_size, st.st_ino, st.st_mtime_ns


def qarch(a, s):
    """qarch(): the split s with each moved entry's kind made the name, with no .jsonl.gz, of the newest archive file
    in folder a that holds a line of its card; an entry whose card no archive file holds stays moved."""
    want = {c for w, e in s if w == "moved" and isinstance(c := json.loads(e["record"]).get("card"), str)}
    if not want:
        return s
    pats, home = ['{"card":' + json.dumps(c, ensure_ascii=False) + "," for c in want], {}
    for p in (os.path.join(a, n) for n in archnames(a)):
        with gzip.open(p, "rt", encoding="utf-8", errors="replace") as g:
            for l in g:
                if any(x in l for x in pats):
                    try:
                        c = json.loads(l).get("card")
                    except (ValueError, AttributeError):
                        continue
                    if isinstance(c, str) and c in want:
                        home[c] = os.path.basename(p)[:-len(".jsonl.gz")]
    return [(home.get(json.loads(e["record"]).get("card"), "moved") if w == "moved" else w, e) for w, e in s]


def qline(e):
    """An entry as qsplit()'s line gives it (jq tojson)."""
    return state.dumps(e)


def qsay(f, s, err):
    """qsay(): a moved entry's note is said once; QUARANTINE.said holds the cksum of each entry's line said, read and
    added under that file's lock. To an err of /dev/null nothing is marked said, as no one reads it; nor with the fact
    quiet (snapkeep's caller's stderr is /dev/null, where err is its pipe to KEPT.err)."""
    try:
        quiet = os.path.samestat(os.fstat(err.fileno()), os.stat(os.devnull))
    except (AttributeError, OSError, ValueError):
        quiet = False
    quiet = quiet or f.o.get("quiet") == "1"
    with contextlib.ExitStack() as x:
        q = said = None
        if not quiet and any(w == "moved" for w, _ in s):
            with contextlib.suppress(OSError):
                q = x.enter_context(open(f.path("QUARANTINE") + ".said", "a+", encoding="utf-8"))
                fcntl.flock(q, fcntl.LOCK_EX)
                q.seek(0)
                said = set(q.read().split("\n"))
        for what, e in s:
            if what != "keep":
                qnote(f, what, e, q, said, err)


def qnote(f, what, e, q, said, err):
    """One entry's line of qsay(): a moved one's note only when said (its keys, under q's lock) does not hold it."""
    c = json.loads(e["record"]).get("card")
    if what == "moved" and said is not None:
        k = cksum((qline(e) + "\n").encode("utf-8"))
        if k in said:
            return
        said.add(k)
        with contextlib.suppress(OSError):
            q.write(k + "\n")
            q.flush()
    p = f"conveyor: a set-aside record of card {c} passes the record check now"
    if what == "back":
        print(f"{p}; it is back in {f.state}", file=err)
    elif what == "retried":
        print(f"{p}; it is back with the card's lines in {f.path('RETRIED')}", file=err)
    elif what == "moved":
        print(f"{p}, but the card's lines have left {f.state} and no file of {os.path.join(os.path.dirname(f.state), 'archive')} "
              f"holds them; it stays in {f.path('QUARANTINE')}", file=err)
    else:
        print(f"{p}; it is back with the card's lines in {os.path.join(os.path.dirname(f.state), 'archive', what)}.jsonl.gz", file=err)


def timeplace(lines, back, bycard=False):
    """timeplace(): the lines with each record of back put before the first line whose time is later than its own;
    bycard, before the first later line of its own card."""
    def f(l, k):
        try:
            v = json.loads(l).get(k)
            return v if k == "card" or isinstance(v, str) else None
        except (ValueError, AttributeError):
            return None
    p = sorted(({"r": r, "t": f(r, "time"), "c": f(r, "card")} for r in back), key=lambda x: (x["t"] is not None, x["t"] or ""))
    out = []
    for l in lines:
        lt, lc = f(l, "time"), f(l, "card")
        if lt is not None:
            here = [(x["t"] is None or x["t"] < lt) and (not bycard or x["c"] == lc) for x in p]
            out += [x["r"] for x, h in zip(p, here) if h]
            p = [x for x, h in zip(p, here) if not h]
        out.append(l)
    return out + [x["r"] for x in p]


def putback(f, err):
    """putback(): each set-aside record the check accepts now goes back into the records at its time's place, or, when
    its card's lines have left them, to the retried file or the archive file that holds them, before its card's first
    later line there, and from the archive to the ended list (qhome())."""
    try:
        s = qsplit(f)
    except (ValueError, KeyError, TypeError, AttributeError, OSError, EOFError):
        print(f"conveyor: cannot read {f.path('QUARANTINE')}, the retried file or the ended list to test the set-aside "
              "records again; nothing put back", file=err)
        return True
    if all(w in ("keep", "moved") for w, _ in s):
        qsay(f, s, err)
        return True
    with waited(f.state, f.locklimit), locks.held(f.state + ".checked.lock"):
        s = qsplit(f)
        if not all(w in ("keep", "moved") for w, _ in s):
            if any(w == "back" for w, _ in s):
                (lines,) = ask(f.st, [("lines", ["cards"])])
                rest = timeplace(lines, [e["record"] for w, e in s if w == "back"])
                if rewrite(f.st, "cards", "".join(l + "\n" for l in rest).encode("utf-8")) not in (0, None):
                    print("conveyor: the set-aside records could not be put back", file=err)
                    return False
            if not qhome(f, s):
                print("conveyor: the set-aside records could not be put back", file=err)
                return False
            keep = [e for w, e in s if w in ("keep", "moved")]
            sp = f.path("QUARANTINE") + ".said"
            if keep:
                with open(f.path("QUARANTINE"), "w", encoding="utf-8") as q:
                    q.write("".join(qline(e) + "\n" for e in keep))
                ks = {cksum((qline(e) + "\n").encode("utf-8")) for e in keep}
                if os.path.exists(sp):
                    with open(sp, "a+", encoding="utf-8") as q:
                        fcntl.flock(q, fcntl.LOCK_EX)
                        q.seek(0)
                        said = [k for k in q.read().split("\n") if k in ks]
                        q.truncate(0)
                        q.write("".join(k + "\n" for k in said))
            else:
                os.unlink(f.path("QUARANTINE"))
                with contextlib.suppress(FileNotFoundError):
                    os.unlink(sp)
    qsay(f, s, err)
    return True


def qhome(f, s):
    """The records of the split s whose card's lines have left the card records: in the retried file before the first
    later line of their card (timeplace()), or in each archive file the same way (qarchput(): written whole beside
    itself, as one gzip member, and moved over it) and in the ended list (qended()). False when the retried file could
    not be written."""
    r = [e["record"] for w, e in s if w == "retried"]
    if r:
        (lines,) = ask(f.st, [("lines", ["retried"])])
        if rewrite(f.st, "retried", "".join(l + "\n" for l in timeplace(lines, r, True)).encode("utf-8")) not in (0, None):
            return False
    a = os.path.join(f.st, "archive")
    for m in sorted({w for w, _ in s if w.startswith("cards-")}):
        rs = [e["record"] for w, e in s if w == m]
        p = os.path.join(a, m + ".jsonl.gz")
        # Its bytes as they are: a line that is not UTF-8 is written back unchanged.
        with gzip.open(p, "rt", encoding="utf-8", errors="surrogateescape", newline="") as g:
            lines = [l for l in g.read().split("\n") if l != ""]
        with open(p + ".qput", "wb") as g:
            g.write(gzip.compress("".join(x + "\n" for x in timeplace(lines, rs, True)).encode("utf-8", "surrogateescape")))
        os.replace(p + ".qput", p)
        qended(a, rs)
    return True


ENDSTEPS = ("picked", "landed", "pushed", "closed", "blocked", "split", "amend")


def qended(a, rs):
    """qended(): the form the archive run keeps in the ended list (ENDSEL, then TESTLINE | ENDTEST: lib/archive.sh) of
    each record of rs, put in folder a's ended.jsonl before the first later line of its card (timeplace()); the list
    is written beside itself and moved over it."""
    add = []
    for r in rs:
        try:
            l = json.loads(r)
        except ValueError:
            l = None
        if isinstance(l, dict) and (l.get("step") in (*ENDSTEPS, "issue") or l.get("followups") is not None or l.get("grown") is not None):
            add.append(qline(l))
        elif (t := testhist.testline(r)) is not None and t.get("step") in ("test", "bugproof", "review"):
            add.append(qline(t))
    if not add:
        return
    p = os.path.join(a, "ended.jsonl")
    lines = [l for l in (readtext(p) or "").split("\n") if l != ""]
    with open(p + ".qput", "w", encoding="utf-8") as o:
        o.write("".join(l + "\n" for l in timeplace(lines, add, True)))
    os.replace(p + ".qput", p)
    folder = os.path.dirname(a)
    try:
        with tables.turn(folder):
            db = tables.opened(folder, [], write=True)
            try:
                pickhist.rebuild(db, folder, "ended", log=False)
                db.commit()
            finally:
                db.close()
    except (sqlite3.Error, OSError, ValueError):
        print("conveyor: putback could not update the ended pick index in state.db", file=sys.stderr)


def openedby(i, owners):
    """openedby($owners) (OPENEDBY, lib/paths.sh): who opened the issue i: {login, role, pastContributor}."""
    a = i.get("authorAssociation")
    au = i.get("author")
    login = au.get("login") if isinstance(au, dict) and isinstance(au.get("login"), str) else None
    if a == "OWNER" or (isinstance(a, str) and login is not None and login in owners):
        r = "you"
    elif a in ("COLLABORATOR", "MEMBER"):
        r = "collaborator"
    else:
        r = "outside"
    return {"login": login, "role": r, "pastContributor": r == "outside" and a in ("CONTRIBUTOR", "FIRST_TIME_CONTRIBUTOR")}


def adopted(c, issues, fu, owners, landed, tc, fresh=False, fp=(), orderfresh=False):
    """adopted(): the control record c with adopt's holds added (landed: the landed issues, None when they cannot be
    read; tc: the names of TACARDS' entries while now lists a card id, else None; fresh: the list's read began after c
    was last written (listnewer()) or after its last write of held, startSeen or released (listsseen()), as adopt()
    gives it; fp: the issues whose pins stay, fuparents(): those TACARDS' entries not picked yet follow up,
    and those whose card still files its follow-ups, filingissues(); orderfresh: listnewer(), so order has not changed
    since the list's read began and a closed pin above every open issue drops too)."""
    def heldnew(i):
        r = openedby(i, owners)["role"]
        return r == "outside" or (r == "collaborator" and c.get("startCollaborator") != "queue")

    def ownstart(i):
        return not isinstance(i.get("authorAssociation"), str) or openedby(i, owners)["role"] != "collaborator"

    seen = c.get("startSeen") or []
    n = []
    for i in issues:
        num = i.get("number")
        if num in seen:
            continue
        fuh = any(isinstance(lb, dict) and lb.get("name") == fu for lb in i.get("labels") or [])
        span = any(num > s.get("from") and (s.get("to") is None or num <= s.get("to")) for s in c.get("startHeld") or [])
        if ((not fuh and ownstart(i) and span) or (c.get("filing") is not None and num > c["filing"])
                or (isinstance(i.get("authorAssociation"), str) and heldnew(i)) or i.get("stateReason") == "REOPENED"):
            n.append(num)
    c = dict(c)
    opn = [i.get("number") for i in issues]
    top = max(opn) if opn else 0
    if n:
        c["held"] = unique((c.get("held") or []) + n)
        c["startSeen"] = unique((c.get("startSeen") or []) + n)
    # A number that is not an open issue and is at most the highest open one is a closed issue: it leaves both lists,
    # only from a fresh list. Else it may be an issue reopened and held or released after the list was read.
    for k in ("held", "startSeen") if fresh else ():
        c[k] = [x for x in c.get(k) or [] if x in opn or x > top]
    if landed is not None:
        c["forced"] = [x for x in c.get("forced") or [] if x in opn and x not in landed]
        c["order"] = [x for x in c.get("order") or [] if isinstance(x, str) or x in fp or ((x in opn or (not orderfresh and x > top)) and x not in landed)]
    if tc is not None:
        c["now"] = [x for x in c.get("now") or [] if not isinstance(x, str) or x in tc]
    return c


def landedissues(f, cards):
    """The landed issues (landedissues()): those of the landed lines of the records, then of the landed list."""
    return [o.get("issue") for o in loads(cards) if o.get("step") == "landed"] + [o["issue"] for o in landedtsv(f)]


def landedtsv(f):
    """landedall() as the server reads it: each card of the landed list as its landed line."""
    try:
        with open(os.path.join(f.st, "landed.tsv"), encoding="utf-8", errors="surrogateescape") as stream:
            text = stream.read()
    except FileNotFoundError:
        return []
    out = []
    for y in text.split("\n"):
        p = y.split("\t")
        if len(p) >= 2 and re.fullmatch("[0-9]+", p[1]):
            out.append({"card": p[0], "issue": int(p[1]), "step": "landed", "sha": p[2] if len(p) > 2 else "",
                        "time": p[3] if len(p) > 3 else ""})
    return out


def filingissues(cards):
    """The issues whose card still files its follow-ups (filingissues()): their last landed, filed or blocked line is a
    landed line with filing."""
    last = {}
    for o in loads(cards):
        i = o.get("issue")
        if isinstance(i, int) and not isinstance(i, bool) and o.get("step") in ("landed", "filed", "blocked"):
            last[i] = o.get("step") == "landed" and o.get("filing") is True
    return [i for i, f in last.items() if f]


def adoptnow(f, c, issues, err, fresh=False, orderfresh=False):
    """adopted() of the control record c, with what it reads of the records and of TACARDS (fresh, orderfresh: adopted()'s)."""
    landed, fp = None, []
    if c.get("forced") != [] or c.get("order") != []:
        try:
            (cards,) = ask(f.st, [("lines", ["cards"])])
            landed = landedissues(f, cards)
            fp = filingissues(cards) if c.get("order") != [] else []
        except Exception:  # noqa: BLE001 - the records do not read: forced and order keep every issue
            print("conveyor: the landed issues cannot be read from the card records; forced and order keep every issue they list until they can", file=err)
    else:
        landed = []
    tc = None
    p = os.path.join(f.st, "testactions", "cards.json")
    if c.get("order") != [] and os.path.exists(p):
        v = readjson(p)
        fp += [] if not isinstance(v, dict) else [e.get("parent") for e in v.get("cards") or [] if isinstance(e, dict)
                                                  and e.get("card") is None and isinstance(e.get("parent"), int)
                                                  and not isinstance(e.get("parent"), bool)]
    if any(isinstance(x, str) for x in c.get("now") or []):
        if os.path.exists(p):
            v = readjson(p)
            tc = None if v is None else [x for e in v.get("cards") or [] if isinstance(e, dict)
                                         for x in [e.get("id"), e.get("card"), *(e.get("was") or [])] if isinstance(x, str)]
        else:
            tc = []
    new = adopted(c, issues, f.text("labels.followup"), f.get("owners") or [], landed, tc, fresh, fp, orderfresh)
    core.migrate_parents(new, f.st, f.repo, issues)
    return new


def ctlfacts(f):
    """The engine's facts the control record is read with (ctlread(), lib/control.sh)."""
    return {"repo": f.repo, "lanekinds": f.lanekinds, "lanesmax": f.lanesmax, "nowmax": f.nowmax, "cardidre": f.cardidre}


def listnewer(path, issues):
    """Whether the read of the open issues began after the last write of the control record at path: the list's
    readAt (readat(), whole seconds of the engine's clock) is later than the file's time. A list kept by the feed, the
    loop (ISSUES) or SNAPGH can be older than a `control hold` or `release`; False with no readAt, or no file. Read the
    file's time after the record: a write between them then counts as after the list."""
    at = readat(issues)
    t = fromdate_or(at) if at else None
    try:
        return t is not None and os.stat(path).st_mtime < t
    except OSError:
        return False


def listsseen(path, issues, err):
    """Whether the last write of held, startSeen or released of the control record at path (its stamp, core.heldat(),
    read after the record) was before the read of the open issues began (the list's readAt, readat()), in whole
    seconds. Bug: listnewer() alone took any write after the read (`control cap`) as a hold or release, so a closed
    issue stayed in startSeen and showed queued once reopened. A stamp of the list's own second is after the read: each
    read of the list begins in a later second than a stamp made before it, and is read again when a stamp is made before
    GitHub answers (readstart() and openissues(), issues.py; openissues(), lib/issues.sh).
    False with no readAt or no stamp; a stamp that does not read is said on err, and is False too."""
    at = readat(issues)
    t = fromdate_or(at) if at else None
    try:
        h = core.heldat(path)
    except ValueError as e:
        print(e, file=err)
        return False
    return t is not None and h is not None and h < t


def adopt(f, issues, err):
    """The snapshot's adopt: new issues held in the control record before the copy (under the records' lock); False
    when the hold could not be saved, said on err when the lock was not free within its limit (as lockedfor() says
    a step that ran out of time). Its list is fresh (adopted()) when the record's file (listnewer()) or its last
    write of held, startSeen or released (listsseen()) is older than the list, each read after the record (make())."""
    d = core.defaults(os.path.join(f.code, "lib", "control-defaults.json"))
    facts = ctlfacts(f)
    ctl = f.path("CONTROL")

    def make(c):
        newer = listnewer(ctl, issues)
        return adoptnow(f, c, issues, err, newer or listsseen(ctl, issues, err), newer)

    try:
        c, _ = core.read(ctl, d, facts)
        if core.dump(make(c)) == core.dump(c):
            return True
        with waited(f.state, f.locklimit):
            c, held = core.read(ctl, d, facts)
            new = make(c)
            core.write(ctl, core.dump(c), new, held, (os.path.join(f.st, "holds-dropped.jsonl"), "adopt", core.clock(f.now)), err)
        return True
    except TimeoutError:
        print(f"conveyor: the snapshot's adopt ran out of time: the card records' lock was not free within {f.locklimit} s; "
              "the new issues are not held, and the next snapshot tries again", file=err)
        return False
    except core.Refused as e:
        print(e, file=err)
        return False


class Copy:
    """What the snapshot reads of the state folder at one time: cards and retried (the lines, as text), pushes,
    yes ([(card, kept folder)]), samples, declined (the lines), redpush, ended (the ended list's text), archat (the
    archive files, each (path, size, inode, mtime_ns)) and control (the control record's bytes, read before the card records; b"" when
    there is none, None when it cannot be read). link is this build's link to the kept copy (link()); lineage is
    (lineage, bytes) of it, None once check() dropped a line from cards (cards is then no longer the kept copy: the
    shell's READG='', check()). health is what health reads of cards and retried (healthrun.recs()), None until it is
    read. Assembly sets daily to the lazy spend reading shared by health and the issue guards."""

    def __init__(self):
        self.cards, self.retried, self.declined, self.pushes, self.yes, self.samples = [], [], [], [], [], []
        self.readings, self.guardlog = [], []
        self.redpush, self.ended, self.control = None, None, None
        self.reds = []
        self.archat = []
        self.retryat = []
        self.revs = {}
        self.export = None
        self.livecache = {}
        self.link, self.lineage, self.health = None, None, None


def link(f):
    """This build's link to the kept copy (the shell's $STATE.copy.r<pid>): one build at a time in a process
    (assemble.LOCK), so the pid names it."""
    return f"{f.state}.copy.r{os.getpid()}"


def keptat(kp):
    """(end, mark, lineage, bytes) of the kept copy's .at, as snapcopy() reads it; (0, "-", "", 0) when it, the copy or
    its counts is missing or the line is not of that shape: the whole records are then read."""
    p = (readtext(kp + ".at") or "").split("\n")[0].split()
    if (len(p) == 4 and p[0].isdigit() and p[3].isdigit() and p[2].startswith("g") and os.path.isfile(kp)
            and os.path.isfile(kp + ".counts")):
        return int(p[0]), p[1], p[2], int(p[3])
    return 0, "-", "", 0


# A line counts for the card its text begins with (RECCOUNT, lib/snapshot.sh).
CARDAT = re.compile(r'\{"card":"([^"]*)"')


def recount(text, lines):
    """RECCOUNT: the counts text (`<count> TAB <card>` a line) with each line's card added in."""
    n = {}
    for l in text.split("\n"):
        c, tab, k = l.partition("\t")
        if tab:
            n[k] = n.get(k, 0) + (int(c) if c.isdigit() else 0)
    for l in lines:
        m = CARDAT.match(l)
        if m:
            n[m.group(1)] = n.get(m.group(1), 0) + 1
    return "".join(f"{v}\t{c}\n" for c, v in n.items())


def dropended(kp, r):
    """The links to the kept copy kp of builds that ended (their process gone) removed, with what the shell's check left
    beside one (<link>.kept); this build's own link r is kept."""
    for l in glob.glob(glob.escape(kp) + ".r*"):
        q = l.rsplit(".r", 1)[1].removesuffix(".kept")
        if q.isdigit() and l != r:
            try:
                os.kill(int(q), 0)
            except ProcessLookupError:
                with contextlib.suppress(OSError):
                    os.unlink(l)
            except OSError:
                pass


# In-process cache of kept copies: {abspath(kp): (lineage, bytes, inode, lines)}, bounded so multi-project daemons stay
# small. Avoids re-reading and decoding the whole kept copy from disk on initial and incremental builds.
_COPIES: dict[str, tuple[str, int, int, list[str]]] = {}


def readcopy(path):
    """Read and decode all lines of the kept copy link at path."""
    with open(path, "rb") as fh:
        return fh.read().decode("utf-8", "replace").split("\n")[:-1]


def _writecopy(kp, frm, new, e, m, g, b):
    """Invalidate .at before changing any bytes. A reader's link pins the old inode."""
    for x in (kp + ".at", kp + ".new"):
        with contextlib.suppress(FileNotFoundError):
            os.unlink(x)
    direct = frm > 0 and os.stat(kp, follow_symlinks=False).st_nlink == 1 and not os.path.islink(kp)
    if frm == 0:
        counts = ""
        with open(kp + ".new", "wb"):
            pass
    else:
        counts = readtext(kp + ".counts") or ""
        if not direct:
            shutil.copyfile(kp, kp + ".new")
    with open(kp if direct else kp + ".new", "ab") as o:
        o.write("".join(x + "\n" for x in new).encode("utf-8"))
    if not direct:
        os.replace(kp + ".new", kp)
    with open(kp + ".counts.new", "w", encoding="utf-8") as o:
        o.write(recount(counts, new))
    os.replace(kp + ".counts.new", kp + ".counts")
    with open(f"{kp}.at.{os.getpid()}", "w", encoding="utf-8") as o:
        o.write(f"{e} {m} {g} {b}\n")
    os.replace(f"{kp}.at.{os.getpid()}", kp + ".at")


def _cachedlines(akp, r, kp, frm, n, g, old_b, old_ino, b, new):
    """Return the kept copy's lines from the in-process cache when valid, otherwise read from r, and refresh _COPIES."""
    r_st, kp_st = os.stat(r), os.stat(kp)
    cached = _COPIES.get(akp)
    if frm == 0 and r_st.st_size == b:
        lines = list(new)
    elif frm > 0 and r_st.st_size == b and cached is not None and cached[0] == g and cached[1] == old_b and cached[2] == old_ino:
        lines = list(cached[3]) if n == 0 else cached[3] + list(new)
    else:
        lines = readcopy(r)
    if len(_COPIES) >= 16 and akp not in _COPIES:
        _COPIES.pop(next(iter(_COPIES)))
    _COPIES[akp] = (g, b, kp_st.st_ino, list(lines))
    return lines


def keepcopy(f, since):
    """snapcopy()'s kept copy brought up to date with the database's `since` answer (its first line `<from> <end> <mark>
    <bytes>`, then the lines), under the records' checked lock (the caller's). Append only without reader links.
    The lines of the link and (lineage, bytes); ValueError when the answer does not read."""
    kp, r = f.state + ".copy", link(f)
    akp = os.path.abspath(kp)
    _, _, g, b = keptat(kp)
    old_b = b
    p = since[0].split() if since else []
    if len(p) != 4 or not p[0].isdigit() or not p[3].isdigit():
        raise ValueError(f"the state database's since answer does not read: {since[:1]}")
    frm, e, m, n = int(p[0]), p[1], p[2], int(p[3])
    old_ino = None
    if frm > 0:
        with contextlib.suppress(OSError):
            old_ino = os.stat(kp).st_ino
    dropended(kp, r)
    new = since[1:] if frm == 0 or n != 0 else []
    if frm == 0:
        g, b = f"g{time.time_ns() // 1000}-{os.getpid()}", 0
    if frm == 0 or n != 0:
        b += n
        _writecopy(kp, frm, new, e, m, g, b)
    with contextlib.suppress(FileNotFoundError):
        os.unlink(r)
    try:
        os.link(kp, r)
    except OSError:
        shutil.copyfile(kp, r)
    lines = _cachedlines(akp, r, kp, frm, n, g, old_b, old_ino, b, new)
    return lines, (g, b)


def alltime(db, ids, movedout):
    """Keep only totals for old picks. A retry spanning the cutoff needs its whole run in the current window."""
    from . import metrics, rowsio, snapcost
    groups = {}
    ids.update(db.execute("SELECT src,card FROM card WHERE branch=1 AND src='cards'"))
    for issue, cid in db.execute("SELECT DISTINCT issue, CASE WHEN issue=0 THEN card END FROM card WHERE chosen=1"):
        where, value = ("issue", issue) if cid is None else ("card", cid)
        keys = set(db.execute(f"SELECT src,card FROM card WHERE {where}=?", (value,)))
        if not keys.isdisjoint(ids):
            ids.update(keys)
            continue
        rows = {"cards": [], "retried": []}
        for key in keys:
            row = jload(db.execute("SELECT row FROM card WHERE src=? AND card=?", key).fetchone()[0])
            row["steps"] = [jload(x) for x, in db.execute("SELECT detail FROM step WHERE src=? AND card=? ORDER BY seq", key)]
            rows[key[0]].append(row)
        cards = rowsio.withlive(rows["cards"], rows["retried"], {}, {}, {}, {}, {}, {}, movedout)
        runs = metrics.runsof(cards)
        snapcost.countpicks(groups, cards, runs, {c["card"]: True for run in runs.values() for c in run[:-1]})
    return groups


def indexed(f, k, issues, yes, config):
    """Read panel inputs under the same checked lock and WAL snapshot as the card rows."""
    from . import heals, parts, rowsio, testkeys
    from .assemble import tacards
    with tables.turn(f.st) as cache, contextlib.closing(tables.opened(f.st, list(tables.TABLES), config=config)) as db, db:
        if not summaries.current(db, f.st, config):
            return
        since = parts.days(f.clock())[3] - 30 * 86400
        opened = {x["number"] for x in issues or []}
        paths = [os.path.join(f.st, n) for n in ("selfheals.jsonl", "healsdropped.jsonl", "testactions/filed.jsonl")]
        stamps = testkeys.stats(paths)
        if cache.get("targets", (None,))[0] != stamps:
            harms = set(heals.harmids(x for path in paths[:2] for x in heals.stream(path)))
            targets = {int(i) for i in harms if re.fullmatch("[0-9]+", i)}
            targets.update(x["issue"] for x in testkeys.filed(f))
            cache["targets"] = stamps, targets, harms
        _, targets, harms = cache["targets"]
        opened.update(targets)
        cursors = {name: (size, mark) for name, size, mark in db.execute("SELECT name,size,sum FROM files")}
        for name, attr in (("samples", "samples"), ("declined", "declined"), ("limit", "readings"), ("guardlog", "guardlog")):
            if name not in cache or cache[name][0] != cursors[name]:
                lines = state.answer(db, "samples", []) if name == "samples" else state.answer(db, "lines", [name])
                cache[name] = cursors[name], lines if name == "declined" else loads(lines)
            setattr(k, attr, cache[name][1])
        pr = readjson(os.path.join(f.st, "landingpr.json"))
        actions = tacards(f)["tid"]
        base = f.o.get("panel") == "base"
        movedout = f.o.get("movedout") or ""
        tests = f.o.get("panel") in ("tests", "full")
        window = "testWindow" if tests else "window"
        key = since, opened, harms, pr, actions, yes, cursors["cards"], cursors["retried"], base, movedout
        old, rev, selected = cache.get(window, (None, None, None))
        k.revs, ids = summaries.window(db, since, opened, rev if key == old else None)
        if ids is None:
            vars(k).update(selected)
            return
        k.rows = {"cards": [], "retried": []}
        k.arch = []
        archive = []
        # Older landings can still be waiting for a push or carried by the open PR.
        for cid, in db.execute("SELECT card FROM cardlast WHERE step IN ('landed','filed','whole')"):
            ids.add(("cards", cid))
        if isinstance(pr, dict) and pr.get("number"):
            for cid, line in db.execute("SELECT card,line FROM cards WHERE step='pushed'"):
                if jload(line).get("pr") == pr["number"]:
                    ids.add(("cards", cid))
        for entry in actions.keys() | harms:
            ids.update(db.execute("SELECT src,card FROM link WHERE kind='entry' AND a=?", (entry,)))
        for item in actions.values():
            for card in item["all"]:
                ids.update(db.execute("SELECT src,card FROM card WHERE card=?", (card,)))
        k.oldChoices = alltime(db, ids, movedout) if base else {}
        for src, cid in sorted(ids):
            result = db.execute("SELECT archived,row FROM card WHERE src=? AND card=?", (src, cid)).fetchone()
            if result is None:
                continue  # Refused lines go through the regular quarantine check below.
            archived, row = result
            if archived and src == "cards":
                k.arch.append(jload(row))
                archive.extend(x for x, in db.execute(
                    "SELECT line FROM archived WHERE src=? AND card=? AND step IN ('push','pushed','review','picked','loopend') ORDER BY month,n",
                    (src, cid)))
            else:
                k.rows[src].append(jload(row))
        for src in summaries.SOURCES:
            # Keep original order and the actual line numbers for quarantine.
            bad = db.execute("SELECT 1 FROM invalid WHERE src=? LIMIT 1", (src,)).fetchone()
            if bad or db.execute(f"SELECT 1 FROM {src} WHERE card IS NULL LIMIT 1").fetchone():
                setattr(k, src, state.answer(db, "lines", [src]))
                del k.rows[src]
                continue
            raw = [r for source, cid in ids if source == src
                   for r in db.execute(f"SELECT n,line FROM {src} WHERE card=?", (cid,))]
            if src == "cards":
                raw.extend((n, line) for n, cid, line in db.execute("SELECT n,card,line FROM cards WHERE step='push'")
                           if (src, cid) not in ids)
            setattr(k, src, [line for _, line in sorted(raw)])
        k.pushes = loads(state.answer(db, "pushes", []))
        k.yes = [tuple(x.split("\t", 1)) for x in state.answer(db, "yes", [yes, f.st])]
        ended = dict(db.execute("SELECT n,line FROM ended WHERE at>=?", (since,)))
        for issue in opened:
            ended.update(db.execute("SELECT n,line FROM ended WHERE issue=?", (issue,)))
        for _, cid in ids:
            ended.update(db.execute("SELECT n,line FROM ended WHERE card=?", (cid,)))
        k.ended = "".join(ended[n] + "\n" for n in sorted(ended))
        # Tests needs all runs and edits, even for closed issues outside the live window.
        k.testhistory = {}
        if tests:
            k.timings = testkeys.timings(db)
            for src in ("retried", "ended", "cards"):
                if src != "ended" and src not in k.rows:
                    continue  # The quarantine path already copied this file in full.
                k.testhistory[src] = [line for n, card, line in db.execute(
                    f"SELECT n,card,line FROM {src} WHERE step IN ('test','landed') ORDER BY n")
                    if (n not in ended if src == "ended" else (src, card) not in ids)]
        k.apushes = rowsio.archpush(archive)
        k.ajudged = rowsio.judgedline(archive)
        if len(k.rows) == len(summaries.SOURCES):
            names = ("rows", "arch", "cards", "retried", "pushes", "yes", "ended", "apushes", "ajudged", "oldChoices", "livecache", "testhistory")
            if tests:
                names += ("timings",)
            cache[window] = key, k.revs["live"], {name: getattr(k, name) for name in names}


def copy(f, issues, err, config=None):
    """snapcopy(): the copy, after adopt's holds of the issues (when they are given); (copy, rc): rc 3 when the
    copy was taken and the hold could not be saved. OSError or ValueError when the copy cannot be taken. An empty list
    is a list: adopt reads the control record for it too, as snapcopy does for each list it is given, so a record that
    does not read makes rc 3 there as well."""
    rc = 0
    if issues is not None:
        try:
            ok = adopt(f, issues, err)
        except core.Refused:
            ok = False
        rc = 0 if ok else 3
    k = Copy()
    # The control record before the card records: a split writes its split line first and then holds its umbrella
    # (splitcheck(), lib/slices.sh), so a hold this copy shows has its split line in the records read after it.
    try:
        k.control = core.readfile(f.path("CONTROL"))
    except OSError:
        k.control = None
    _, yes, _ = f.names()
    with locks.held(f.state + ".checked.lock"):
        with redheld(f) as red:
            k.redpush = redpush(red)
            if isinstance(red, dict) and isinstance(red.get("reds"), list):
                k.reds = [x for x in red["reds"] if isinstance(x, dict)]
            panel = f.o.get("panel") in ("live", "base", "tests", "full", "heals")
            if panel:
                indexed(f, k, issues, yes, config)
                if k.revs:
                    return k, rc
                print("conveyor: card summaries are rebuilding, reading the original records", file=err)

            def export(db):
                if summaries.current(db, f.st, config):
                    k.revs = summaries.revisions(db)
                    k.export = summaries.export_rows(db)
                else:
                    print("conveyor: card summaries are rebuilding, reading the original records", file=err)

            e, m, _, _ = keptat(f.state + ".copy")
            token = None if panel or not config else _ASK_EXPORT.set((config, export))
            try:
                since, k.retried, pushes, ys, samples, k.declined, readings, guardlog = ask(
                    f.st, [("since", ["cards", str(e), m]), ("lines", ["retried"]), ("pushes", []), ("yes", [yes, f.st]),
                           ("samples", []), ("lines", ["declined"]), ("lines", ["limit"]), ("lines", ["guardlog"])])
            finally:
                if token is not None:
                    _ASK_EXPORT.reset(token)
        arch = os.path.join(f.st, "archive")
        k.archat = [archstat(os.path.join(arch, n)) for n in archnames(arch)]
        k.retryat = [archstat(os.path.join(arch, n)) for n in archnames(arch, "retried")]
        k.ended = readtext(os.path.join(arch, "ended.jsonl"))
        k.cards, k.lineage = keepcopy(f, since)
        k.link = link(f)
        # The counts of the kept copy, as the shell gives them (snapshot.json.records: SNAPCOUNTS).
        if f.o.get("counts"):
            n = (readtext(f.state + ".copy.counts") or "").rstrip("\n")
            try:
                with open(f.o["counts"], "w", encoding="utf-8") as o:
                    o.write(n + "\n" if n else "")
            except OSError:
                with contextlib.suppress(OSError):
                    os.unlink(f.o["counts"])
    k.pushes = loads(pushes)
    k.yes = [tuple(l.split("\t", 1)) for l in ys if "\t" in l]
    k.samples = loads(samples)
    k.readings, k.guardlog = loads(readings), loads(guardlog)
    return k, rc


def check(f, k, err):
    """check() of the copy: each bad line set aside from the records (quarantine()) and dropped from the copy, then
    each line refused only for a name this engine does not know dropped from it too. Sets k.unknown: {count, newest}
    of those (None for none). False when a bad line is still there after three tries."""
    if k.livecache.get("checked"):
        k.unknown = None
        return True
    for _ in range(3):
        bad, unk = checked(k.cards)
        if not bad:
            drop = {n for n, _ in unk}
            times = [jload(k.cards[n - 1]).get("time") for n in drop]
            k.unknown = {"count": len(drop), "newest": max((t for t in times if isinstance(t, str)), default=None)} if drop else None
            if drop:
                k.export = None
                k.cards = [l for i, l in enumerate(k.cards, 1) if i not in drop]
                k.lineage = None
            else:
                k.livecache["checked"] = True
            return True
        try:
            with waited(f.state, f.locklimit):
                if not quarantine(f, err):
                    return False
        except TimeoutError:
            return False
        k.cards = [l for i, l in enumerate(k.cards, 1) if i not in bad]
        k.export = None
        k.lineage = None
    print(f"conveyor: {f.state} still holds a line that is not a whole record of a known step after it was set aside; stopping", file=err)
    return False
