# SPDX-License-Identifier: Apache-2.0
"""The running summaries of the records, kept beside them so that a build parses only the lines added since the last
one: the one reader of them (linesum() of lib/records.sh runs this module for the shell's readers).

A summary (kept()) is a line `<offset> <sum> <key>`, then what a form makes of each line of the record, one a line, in
the record's order. offset: how many of the record's bytes it has read; sum: the record's lineage (the snapshot's
copy, records.keepcopy(): its first bytes stay the same while the lineage is the same), else the sha256 of those
bytes; key: the form and a hash of the code that makes it. Only the bytes past the offset are parsed. The summary is
made again from the start when it is missing, has another key or another first line, or the record is shorter than
its offset or no longer begins with the bytes it read (`retry` rewrote it).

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
import contextlib
import functools
import hashlib
import os
import subprocess
import sys

from .. import schema, views
from . import jqv, testhist
from .jqv import enc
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
