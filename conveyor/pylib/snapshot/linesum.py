# SPDX-License-Identifier: Apache-2.0
"""The running summaries of the records, kept beside them so that a build parses only the lines added since the last
one: the one reader of them (linesum() of lib/records.sh runs this module for the shell's readers).

A summary (kept()) is a line `<offset> <sum> <key>`, then what a form makes of each line of the record, one a line, in
the record's order. offset: how many bytes it has read; sum: the sha256 of those bytes; key: the form and
a hash of the code that makes it. Only the bytes past the offset are parsed. The summary is
made again from the start when it is missing, has another key or another first line, or the record is shorter than
its offset or no longer begins with the bytes it read (`retry` rewrote it).

Usage: python3 -S -m pylib.snapshot.linesum <record> <kept> <to> health|tests|jq [<jq filter>]
  what the form makes of each line of <record>, written to <to>, from the summary <kept>; exit 1 when a line does
  not read, 2 for a call of another shape."""
import contextlib
import hashlib
import os
import subprocess
import sys

from .. import schema, views
from . import jqv, testhist
from .jqv import enc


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


def kept(path, k, make, size, part):
    """Read the shell summary and apply make to the remaining bytes from part(start, end)."""
    if size == 0:
        return []
    n, lines = 0, []
    with contextlib.suppress(OSError), open(path, "rb") as fh:
        head, body = fh.readline(), fh.read()
        h = head.removesuffix(b"\n").decode("utf-8", "replace").split(" ")
        if (head.endswith(b"\n") and len(h) == 3 and h[0].isascii() and h[0].isdigit() and len(h[0]) <= len(str(size))
                and h[2] == k and int(h[0]) <= size
                and (not body or body.endswith(b"\n"))
                and h[1] == sha(part(0, int(h[0])))):
            n, lines = int(h[0]), body.decode("utf-8", "surrogateescape").split("\n")[:-1]
    if n == size:
        return lines
    lines = lines + make(part(n, size))
    body = "".join(x + "\n" for x in lines).encode("utf-8", "surrogateescape")
    _put(path, f"{size} {sha(part(0, size))} {k}\n".encode() + body)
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
