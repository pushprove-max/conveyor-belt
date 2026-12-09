# SPDX-License-Identifier: Apache-2.0
"""The running summaries of the records, kept beside them so that a build parses only the lines added since the last
one: the one reader of them (linesum() of lib/records.sh runs this module for the shell's readers).

A summary (kept()) is a line `<offset> <sum> <key>`, then what a form makes of each line of the record, one a line, in
the record's order. offset: how many of the record's bytes it has read; sum: the record's lineage (the snapshot's
copy, records.keepcopy(): its first bytes stay the same while the lineage is the same), else the sha256 of those
bytes; key: the form and a hash of the code that makes it. Only the bytes past the offset are parsed. The summary is
made again from the start when it is missing, has another key or another first line, or the record is shorter than
its offset or no longer begins with the bytes it read (`retry` rewrote it).

The snapshot's summaries: health() (<state>/cards.jsonl.health.copy and retried.jsonl.health.copy), testlines()
(cards.jsonl.tests.copy and retried.jsonl.tests.copy) and runs() (cards.jsonl.cardruns: the card runs, by issue).

linesum() keeps a summary in the file format of linesum() of lib/records.sh: what a reader of the snapshot needs of
each line of a records file (health's view of each card line, HEALTHLINE; the Tests part's, TESTLINE). Its sum is the
crc of POSIX cksum of the bytes read, or the copy's lineage (records.Copy), so the copy is not read to check it; its
key the reader's code; then one JSON line of each record line the reader keeps. It is made anew from the whole file
when it is missing, has another key, a line of it does not read, or its bytes are no longer the file's first bytes.
Each summary it keeps is kept apart from the shell readers' (`conveyor.sh health`, `history test`), in <kept>.copy:
its key is this build's own (the sum of the reader's code), not the shell's filter text, and in one file each reader
would make the other's summary anew from the whole file.

Usage: python3 -S -m pylib.snapshot.linesum <record> <kept> <to> health|tests|jq [<jq filter>]
  what the form makes of each line of <record>, written to <to>, from the summary <kept>; exit 1 when a line does
  not read, 2 for a call of another shape."""
import bisect
import contextlib
import functools
import hashlib
import json
import os
import subprocess
import sys

from .. import schema, views
from ..cardruns import epoch, isnum
from . import jqv, metrics, testhist
from .jqv import enc, loads
from .rowsio import crc


class SummaryError(Exception):
    """A record line the form cannot read."""


def _code(*mods):
    h = hashlib.sha256()
    for m in mods:
        with open(m.__file__, "rb") as fh:
            h.update(fh.read())
    return h


def key(form, prog=""):
    """The summary key of a form: its name and a hash of the code that makes it (a jq form: its filter)."""
    h = _code(sys.modules[__name__], *FORMS[form][1]) if form in FORMS else hashlib.sha256(b"jq\n" + prog.encode())
    return f"{form}-{h.hexdigest()[:16]}"


def healthof(b):
    """The view health of pylib.views (what health reads of each line) of the record bytes b."""
    try:
        return [enc(x) for x in views.health(views.records(b))]
    except views.Refused as e:
        raise SummaryError(str(e)) from e


def testsof(b):
    """testhist.testline() (what the Tests part reads of each line) of the record bytes b."""
    out = []
    for y in b.decode("utf-8", "replace").split("\n"):
        t = testhist.testline(y)
        if t is not None:
            out.append(enc(t))
    return out


def jqof(prog):
    def make(b):
        r = subprocess.run(["jq", "-cR", prog], input=b, capture_output=True, check=False)
        if r.returncode:
            raise SummaryError(f"jq -cR exited {r.returncode}: {r.stderr.decode('utf-8', 'replace')[:300]}")
        return r.stdout.decode("utf-8", "surrogateescape").split("\n")[:-1]
    return make


FORMS = {"health": (healthof, (views, schema)), "tests": (testsof, (testhist, jqv))}


def sha(b):
    return hashlib.sha256(b).hexdigest()


def kept(path, k, make, size, part, sig=None):
    """The summary at path (key k) of a record of size bytes, brought up to its end, as its lines. part(a, b): the
    record's bytes a to b; make(bytes): the lines the form makes of whole lines; sig: the record's lineage, else None.
    An empty record makes no line and leaves the summary as it is."""
    if size == 0:
        return []
    n, lines = 0, []
    with contextlib.suppress(OSError), open(path, "rb") as fh:
        head, body = fh.readline(), fh.read()
        h = head.removesuffix(b"\n").decode("utf-8", "replace").split(" ")
        if (head.endswith(b"\n") and len(h) == 3 and h[0].isdigit() and h[2] == k and int(h[0]) <= size
                and (not body or body.endswith(b"\n"))
                and h[1] == (sig if sig is not None else sha(part(0, int(h[0]))))):
            n, lines = int(h[0]), body.decode("utf-8", "surrogateescape").split("\n")[:-1]
    if n == size:
        return lines
    lines = lines + make(part(n, size))
    _put(path, (f"{size} {sig if sig is not None else sha(part(0, size))} {k}\n" + "".join(x + "\n" for x in lines)).encode("utf-8", "surrogateescape"))
    return lines


def values(path, k, make, size, part, sig=None):
    """kept() as values; a summary line that does not read is a summary made again from the start."""
    try:
        return [loads(x) for x in kept(path, k, make, size, part, sig)]
    except ValueError:
        with contextlib.suppress(OSError):
            os.unlink(path)
        return [loads(x) for x in kept(path, k, make, size, part, sig)]


def inmem(lines):
    """(size, part) of record lines held in memory."""
    data = "".join(x + "\n" for x in lines).encode("utf-8")
    return len(data), lambda a, b: data[a:b]


def copyof(k):
    """(size, part, sig) of the snapshot's copy k: read from its link to the kept copy, up to the bytes its lineage
    names; with no lineage (check() dropped a line), its lines in memory."""
    if k.lineage is None:
        return (*inmem(k.cards), None)

    def part(a, b):
        with open(k.link, "rb") as fh:
            fh.seek(a)
            return fh.read(b - a)
    return k.lineage[1], part, k.lineage[0]


def summary(f, k, form):
    """(the copy's lines, the retried lines) as the form makes them, from their summaries."""
    make, ky = FORMS[form][0], key(form)
    try:
        return (values(f"{f.state}.{form}.copy", ky, make, *copyof(k)),
                values(f"{f.path('RETRIED')}.{form}", ky, make, *inmem(k.retried)))
    except SummaryError as e:
        raise views.Refused(str(e)) from e


def health(f, k):
    """(the card records, the retried lines) of the copy k as health reads them."""
    return summary(f, k, "health")


def testlines(f, k):
    """The retried lines, the ended list's and the card records', each as the Tests part reads it."""
    rec, old = summary(f, k, "tests")
    return old + [loads(x) for x in testsof((k.ended or "").encode("utf-8"))] + rec


def runs(f, cs, now, smp, every, yes):
    """metrics.cardruns() of the priced cards cs, made again only for the issues whose figures can have changed: their
    cards, now (only while a card of the issue is open, or blocked and not retried) or the samples in a card's queue
    time; the rest from the summary in <state>/cards.jsonl.cardruns, a line `<key> <sha256 of the rest>`, then
    `<the issue's key>\t<card>\t<waits>\t<waits>` a card. When two issues share a card name, every card is one issue."""
    kp = f.state + ".cardruns"
    ky = sha((_code(sys.modules[__name__], metrics, jqv).hexdigest() + json.dumps([every, yes])).encode())
    rows, groups = _rows(cs, _samples(smp), smp)
    gkey = {}
    for g, ix in groups.items():
        h = hashlib.sha256(ky.encode())
        if any(rows[i][3] for i in ix):
            h.update(f"now {now}".encode())
        for i in ix:
            h.update(("\n" + rows[i][1] + "\n" + json.dumps(rows[i][2])).encode("utf-8", "surrogateescape"))
        gkey[g] = h.hexdigest()
    was = _was(kp, ky)
    todo = sorted(i for g, ix in groups.items() if gkey[g] not in was or len(was[gkey[g]]) != len(ix) for i in ix)
    made = {}
    for i, (c, w1, w2) in zip(todo, metrics.cardruns_each([cs[i] for i in todo], now, smp, every, yes) if todo else []):
        made.setdefault(gkey[rows[i][0]], []).append((enc(c), enc(w1), enc(w2)))
    now_ = {gkey[g]: made.get(gkey[g]) or was[gkey[g]] for g in groups}
    left = {g: iter(v) for g, v in now_.items()}
    got = [next(left[gkey[g]]) for g, _, _, _ in rows]
    if made or set(was) != set(now_):
        body = "".join(f"{g}\t{c}\t{w1}\t{w2}\n" for g, v in now_.items() for c, w1, w2 in v).encode("utf-8", "surrogateescape")
        _put(kp, f"{ky} {sha(body)}\n".encode() + body)
    return [loads(c) for c, _, _ in got], [w for _, w1, _ in got for w in loads(w1)] + [w for _, _, w2 in got for w in loads(w2)]


def _samples(smp):
    """(the sample times, those of the full samples, {issue: [[time, wait cause]]}) when each sample reads and they are
    in order; else None: each card's figures then depend on every sample."""
    st, sf, sw = [], [], {}
    for s in smp:
        t = epoch(s.get("time")) if isinstance(s, dict) else None
        if t is None or (isnum(s.get("cap")) and not isnum(s.get("slots"))):
            return None
        st.append(t)
        if isnum(s.get("cap")) and s["slots"] >= s["cap"]:
            sf.append(t)
        for i, v in (s["wait"].items() if isinstance(s.get("wait"), dict) else ()):
            if isinstance(v, str):
                sw.setdefault(i, []).append([t, v])
    return (st, sf, sw) if st == sorted(st) else None


def _slot(c, x, sm, smp):
    """What the card's figures read of the samples (sm: _samples()): nothing with no queue time; else the counts and
    its issue's wait causes in that time (every sample when its issue is not a whole number, or sm is None)."""
    log = x.get("log") if isinstance(x.get("log"), list) else []
    p = log[0] if log and isinstance(log[0], dict) else {}
    if p.get("created") is None:
        return None
    cr, pk = epoch(p.get("created")), epoch(c.get("startedAt"))
    if sm is None or cr is None or pk is None:
        return sha(enc(smp).encode())
    if cr > pk:
        return None
    st, sf, sw = sm
    i = c.get("issue")
    return [_count(st, cr, pk), _count(sf, cr, pk),
            [w for w in sw.get(str(i), []) if cr <= w[0] <= pk] if isinstance(i, int) and not isinstance(i, bool) else sha(enc(smp).encode())]


def _rows(cs, sm, smp):
    """([(issue key, the card's line, its samples, open)], {issue key: [row]}): one issue of every card when two issues
    share a card name."""
    rows, groups, names = [], {}, {}
    for c in cs:
        g = ("n", float(c["issue"])) if isnum(c.get("issue")) else ("v", enc(c.get("issue")))
        x = c.get("x") if isinstance(c.get("x"), dict) else {}
        opened = not isinstance(c.get("x"), dict) or x.get("endAt") is None or (c.get("step") == "blocked" and x.get("retried") in (None, False))
        rows.append((g, enc(c), _slot(c, x, sm, smp), opened))
        groups.setdefault(g, []).append(len(rows) - 1)
        names.setdefault(enc(c.get("card")), set()).add(g)
    if any(len(v) > 1 for v in names.values()):
        return [(("all",), ln, slot, o) for _, ln, slot, o in rows], {("all",): list(range(len(rows)))}
    return rows, groups


def _was(kp, ky):
    """The kept card runs by issue key, when the summary kp has the key ky and the body its first line names; else {}."""
    was = {}
    try:
        with open(kp, "rb") as fh:
            head, body = fh.readline().split(), fh.read()
        if head != [ky.encode(), sha(body).encode()]:
            return {}
        for ln in body.decode("utf-8", "surrogateescape").split("\n")[:-1]:
            g, c, w1, w2 = ln.split("\t")
            was.setdefault(g, []).append((c, w1, w2))
    except (OSError, ValueError):
        return {}
    return was


def _put(path, data):
    """data written to path through a file of its own and one rename: a reader beside this one never reads half."""
    tmp = f"{path}.{os.getpid()}"
    try:
        with open(tmp, "wb") as o:
            o.write(data)
        os.replace(tmp, path)
    except OSError:
        with contextlib.suppress(OSError):
            os.unlink(tmp)


def _count(ts, a, b):
    """How many of the sorted times ts are from a to b."""
    return bisect.bisect_left(ts, b + 0.5) - bisect.bisect_left(ts, a - 0.5)


@functools.cache
def codekey(name, path):
    """The key of a reader of linesum(): its name and the sum of the code of its module (path) and of this one, so a
    change to either makes every summary anew."""
    h = hashlib.sha256()
    for p in (path, __file__):
        with open(p, "rb") as fh:
            h.update(fh.read())
    return f"py-{name}-{h.hexdigest()[:20]}"


def healthvals(data):
    """HEALTHLINE: what health reads of each card line of data (bytes), as values; views.Refused names a line it
    cannot read."""
    return views.health(views.records(data))


def testvals(data):
    """TESTLINE: what the Tests part reads of each line of data (bytes), as values."""
    out = []
    for y in data.decode("utf-8", "surrogateescape").split("\n"):
        t = testhist.testline(y) if y else None
        if t is not None:
            out.append(t)
    return out


# Each reader of linesum(): its name in the key, what it makes of the bytes of whole lines, and its module's file.
HEALTH = ("health", healthvals, views.__file__)
TESTS = ("tests", testvals, testhist.__file__)


def summed(text, key, size, cs, part):
    """The bytes of the file the summary text has read (its offset) when it fits the file, else -1. cs is the copy's
    lineage, or None with none: the summary's sum is then the crc of the file's first <offset> bytes."""
    h = text.split("\n", 1)[0].split(" ", 2)
    if len(h) != 3 or h[2] != key or not h[0].isdigit() or int(h[0]) > size:
        return -1
    o = int(h[0])
    return o if h[1] == (cs if cs is not None else crc(part(0, o))) else -1


def linesum(kept, lines, reader, lineage=None, link=None):
    """What reader (HEALTH or TESTS) makes of each line of a records file, as a list of values, read from its summary
    kept at <kept>.copy and brought up to the file's end. lines: the file's lines (no newline); with lineage
    ((lineage, bytes), records.Copy.lineage) they are the copy's, whose bytes are read from link up to those bytes. An
    empty file gives none and leaves its summary as it is. Each value is read back from its JSON line, so a build from
    the summary and one from the whole file give the same values."""
    name, fn, path = reader
    kept += ".copy"
    if lineage is not None and link is not None:
        cs, size, data, src = lineage[0], lineage[1], None, link
    elif lineage is not None:
        raise ValueError("linesum: the copy's lineage is given with no link to the copy")
    else:
        data = "".join(x + "\n" for x in lines).encode("utf-8", "surrogateescape")
        cs, size, src = None, len(data), ""
    if size == 0:
        return []

    def part(a, b):
        if data is not None:
            return data[a:b]
        with open(src, "rb") as fh:
            fh.seek(a)
            return fh.read(b - a)
    key = codekey(name, path)
    try:
        with open(kept, encoding="utf-8", errors="surrogateescape") as fh:
            text = fh.read()
    except OSError:
        text = ""
    n = summed(text, key, size, cs, part)
    got = [x for x in text.split("\n")[1:] if x] if n >= 0 else []
    try:
        was = [views.parse(x, f"line {i} of {kept}") for i, x in enumerate(got, 2)]
    except views.Refused:
        n, got, was = -1, [], []
    if n == size:
        return was
    got += [views.enc(v) for v in fn(part(max(n, 0), size))]
    tmp = f"{kept}.{os.getpid()}"
    try:
        with open(tmp, "w", encoding="utf-8", errors="surrogateescape") as o:
            o.write(f"{size} {cs if cs is not None else crc(part(0, size))} {key}\n" + "".join(x + "\n" for x in got))
        os.replace(tmp, kept)
    except OSError:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
    return was + [views.parse(x, f"line {i} of {kept}") for i, x in enumerate(got[len(was):], len(was) + 2)]


def main(argv):
    if len(argv) not in (4, 5) or argv[3] not in (*FORMS, "jq") or (argv[3] == "jq") != (len(argv) == 5):
        print(__doc__.split("Usage: ", 1)[1].split("\n", 1)[0], file=sys.stderr)
        return 2
    rec, kp, to, form = argv[:4]
    try:
        with open(rec, "rb") as fh:
            data = fh.read()
        make = jqof(argv[4]) if form == "jq" else FORMS[form][0]
        lines = kept(kp, key(form, argv[4] if form == "jq" else ""), make, len(data), lambda a, b: data[a:b])
        with open(to, "w", encoding="utf-8", errors="surrogateescape") as o:
            o.write("".join(x + "\n" for x in lines))
    except (OSError, SummaryError) as e:
        print(f"conveyor: linesum {rec}: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
