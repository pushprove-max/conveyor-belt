# SPDX-License-Identifier: Apache-2.0
"""The keys of the Tests page's kept parts (the shell's snapkeys()): the tests part (tests.testspart()), the Test map
part (testmap.mapboard()) and the test owners they read (testfiles.testowners()) are each kept in <state>/snapparts
(parts.keyed()) under a key made of what that part reads. A build whose key of a part is the same takes the kept
part and computes nothing; another key computes the part and keeps it. Each part read every input again on every
build, 7 to 16 seconds of it, though nothing it read had changed.

What must stay true: a part is never kept under a key newer than what it read. keys() reads every key before the
parts read their inputs, so a record, flaky entry or pack written while a part is computed gives the next build
another key, and that build computes the part again. The other writers: flaky() (lib/flaky.sh) and every writer of
the card records, the pack and main's checkout.

A file is keyed by its size, mtime and ctime to the nanosecond and inode, a link's by its target's (stats(); no line
when it is not there): written again, even to the same size in the same second, it gives another key.
- owners: tracked test paths and file stamps, the pack's test settings and the engine.
- tests: <since> and TZ with /etc/localtime, the test-speed survey, history start and testskip;
  the end offset and sum of the test lines (a card's start leaves the key as it was); the flaky entries inside the flaky days of
  now (flakyAgain counts them from the clock, so an entry that ages out changes the part with no file written); and
  the files flaky.json, slow.json, suiteruns.jsonl, testrules.json and .jsonl, and the test actions' and mutation
  checks' records. testactions/neverloads is not keyed: it holds parse results by each file's content, which main's
  key already names.
- map: the pack's test.map; the made map, the progress of a run that makes it, the record of a build by hand and
  suiteruns.jsonl; with test.map unset, main's language and its coverage tool's check, run as mapboard() runs it (a
  tool installed, as a gem with no Gemfile, changes no file the key could name); with a map the project keeps itself,
  that file. None, so the part is not kept, when the pack cannot be read, or while the progress or the build record
  names a pid: whether that process still runs changes the part with no file written."""
import glob
import os

from .. import summaries
from . import testhist
from .facts import PackError, readtext
from .jqv import enc, fromdate_or, loads
from .linesum import TESTS, linesum, sha
from .parts import git
from .testfiles import testtracked
from .testmap import maplang, maptool


class Keys:
    """owners, tests and map: the key texts of the three parts (map None: not kept); lines: the test lines the tests
    part reads (lines()); tool: the (tool, why) of maptool() the map's key holds, None when the key ran none (mapkey())."""

    def __init__(self, owners, tests, tmap, lines, tool=None):
        self.owners, self.tests, self.map, self.lines, self.tool = owners, tests, tmap, lines, tool


def stats(paths):
    """`<size> <mtime ns> <ctime ns> <inode> <path>` of each file of paths that is there, a link's of its target."""
    out = []
    for p in paths:
        try:
            s = os.stat(p)
        except OSError:
            continue
        out.append(f"{s.st_size} {s.st_mtime_ns} {s.st_ctime_ns} {s.st_ino} {p}\n")
    return "".join(out)


def files(d, pattern):
    return sorted(glob.glob(os.path.join(glob.escape(d), pattern)))


def signatures(data):
    """Small live revision inputs. Keep the full test lines in the separate Tests reader."""
    for x in TESTS[1](data):
        yield {"step": x["step"], "card": x["card"], "issue": x["issue"],
               "rev": sha(enc(x).encode("utf-8", "surrogateescape"))}


def timings(db):
    # A card may run the same file twice in one second. Match the exact step, including across archive moves.
    out = {}
    for key, path, timing in db.execute("SELECT linekey,file,timing FROM test"):
        cpu, sec = loads(timing)
        times, clocks = out.setdefault(key, ({}, {}))
        if cpu is not None:
            times[path] = cpu
        if sec is not None:
            clocks[path] = sec
    return out


def indexed(k, ended):
    for name, source in (("retried", k.retried), ("ended", ended), ("cards", k.cards)):
        for group in (k.testhistory.get(name, ()), source):
            for line in group:
                t = testhist.testline(line)
                if t is None:
                    continue
                if t["step"] == "test" and hasattr(k, "timings") and isinstance(t.get("times"), dict):
                    runs = k.timings.get(summaries.testkey(t))
                    if runs is not None:
                        t["times"], t["clocks"] = runs
                    # Legacy ended entries without monthly records have no summary rows.
                    elif name in k.rows and testhist.testruns([t], []):
                        raise OSError(f"missing indexed test runs for {name} card {t['card']} at {t['time']}")
                yield enc(t)


def lines(f, k, *, compact=False):
    """testlines(): JSON text, parsed only on a miss. The retried lines, the ended list's, then the copy's records from
    their running summaries (linesum.py: retried.jsonl.tests.copy, archive/ended.jsonl.tests.copy, <state>.tests.copy)."""
    ended = [x for x in (k.ended or "").split("\n") if x]
    if hasattr(k, "rows"):
        return indexed(k, ended)
    reader = ("testRevs", signatures, TESTS[2]) if compact else TESTS
    suffix = "." + reader[0]
    return (linesum(f.path("RETRIED") + suffix, k.retried, reader, raw=True)
            + linesum(os.path.join(f.st, "archive", "ended.jsonl") + suffix, ended, reader, raw=True)
            + linesum(f.state + suffix, k.cards, reader, k.lineage, k.link, raw=True))


def flakynow(f):
    """The count of the flaky entries inside the flaky days of now; "none" when the record is not there or is no
    JSON object."""
    try:
        v = loads(readtext(f.path("FLAKY")) or "")
    except ValueError:
        return "none"
    if not isinstance(v, dict):
        return "none"
    es, t = v.get("entries"), f.clock() - f.flakydays * 86400
    return str(sum(1 for x in es if isinstance(x, dict) and (fromdate_or(x.get("time")) or 0) > t) if isinstance(es, list) else 0)


def engine(f):
    """The engine's code that computes the parts, and the pack schema."""
    c = f.code
    return [f.schemafile, os.path.join(c, "conveyor.sh"), *files(os.path.join(c, "lib"), "*.sh"), *files(os.path.join(c, "jq"), "*"),
            *files(os.path.join(c, "pylib"), "*.py"), *files(os.path.join(c, "pylib", "snapshot"), "*.py")]


def ownerskey(f, paths):
    names = [os.path.join(f.main, p) for p in paths]
    return sha(enc([paths, stats(names), f.get("test"), f.get("tests"), stats(engine(f))]).encode("utf-8", "surrogateescape"))


def controls(ctl):
    c = ctl or {}
    return [c.get("testsFrom"), (c.get("rules") or {}).get("testskip")]


def filed(f):
    from .tests import isnum, jsonl
    path = os.path.join(f.st, "testactions", "filed.jsonl")
    return [x for x in jsonl(readtext(path)) if x.get("event") == "filed" and isnum(x.get("issue"))]


def relevant(f, ls):
    # Picks and reviews affect only Optimize filings, including cards filed without an issue.
    from .tests import tacards
    a = os.path.join(f.st, "testactions")
    issues = {x["issue"] for x in filed(f)}
    cards = {x["card"] for x in tacards(os.path.join(a, "cards.json")) or [] if x["card"]}
    for line in ls:
        if '"step":"test"' in line or '"step":"landed"' in line:
            yield line
        else:
            x = loads(line)
            if x.get("issue") in issues or x.get("card") in cards:
                yield line


def keys(f, k, ctl, since):
    """The Keys of this build's Tests parts, read before any part reads its inputs; ctl the control record (the
    build's copy), since the first of the tests part's 7 days."""
    try:
        m, tm = ownerskey(f, testtracked(f)), f.text("test.map")
    except PackError:
        m, tm = "", None
    a = os.path.join(f.st, "testactions")
    filings = stats([os.path.join(a, "filed.jsonl"), os.path.join(a, "cards.json")])
    ls_ = relevant(f, lines(f, k))
    if hasattr(k, "rows"):
        # tests.parts consumes the generator only on a cache miss.
        linekey = str(k.revs["tests"])
    else:
        ls_ = list(ls_)
        data = "".join(x + "\n" for x in ls_).encode("utf-8", "surrogateescape")
        linekey = f"{len(data)} {sha(data)}"
    tests = (f"{m}since {since}\ntz {os.environ.get('TZ', 'unset')}\n"
             f"inputs {enc(controls(ctl))} {f.which('node')} {f.which('python3')}\n"
             f"survey {git(f, 'log', '-1', '--format=%H', '--', '.conveyor/test-times.json')}\n"
             f"lines {linekey}\nflaky {flakynow(f)}\n{filings}"
             + stats(["/etc/localtime", *(os.path.join(f.st, n) for n in ("flaky.json", "slow.json", "suiteruns.jsonl", "testrules.json", "testrules.jsonl")),
                      *files(a, "*.json"),
                      *files(os.path.join(a, "mutations"), "*.json"), os.path.join(a, "mutations", "asked")]))
    mk, tool = mapkey(f, m, tm)
    return Keys(m, tests if m else None, mk, ls_, tool)


def mapkey(f, m, tm):
    """(the map part's key (keys()), the (tool, why) maptool() gave it): the key None when it is not kept, tm None (the
    pack does not read) or a run or build of the map that names a pid; the tool None when it ran no probe (tm set, or
    the key None). The map part (testmap.mapboard()) takes that tool, so a build on a miss runs the probe (Ruby's or
    cargo's, up to 120 s) once, and the part and its key read one probe."""
    d = os.path.dirname(f.pack)
    if tm is None or any('"pid"' in (readtext(os.path.join(d, n)) or "") for n in ("test-map.run.json", "test-map.build.json")):
        return None, None
    tool = None
    if tm == "":
        lang = maplang(f.main)
        tool = maptool(f, lang)
        own = f"lang {lang}\ntool {tool[0]}|{tool[1]}\n"
    else:
        own = ""
    return f"{m}map {tm} {git(f, 'rev-parse', 'HEAD')}\n{own}" + stats([os.path.join(d, n) for n in ("test-map.json", "test-map.run.json", "test-map.build.json")]
                                         + [os.path.join(f.st, "suiteruns.jsonl")] + ([os.path.join(f.main, tm)] if tm not in ("", "off") else [])), tool
