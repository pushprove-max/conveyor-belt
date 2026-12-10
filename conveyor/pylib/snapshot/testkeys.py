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
- owners, and the start of the other two: main's HEAD, the change of its tracked files since (git diff HEAD: an edit
  not committed is read too) and the list of its tracked files (git ls-files: a deletion or an add staged changes the
  index, not the diff), which give the tracked test files, their text and the test-speed survey; of the pack (left
  out of main's diff), only its test and tests objects, which the parts read, so a change to another key keeps the
  parts; the engine's code and the pack schema; and the tools on PATH that neverwhy() looks for (node, python3).
- tests: <since> and TZ with /etc/localtime (its 7 days are local days); the test history's start and the rule Skip
  the Test step (the control record's testsFrom and rules.testskip: its other fields are not read); the sum of the
  test lines the part reads (lines(): a line the part does not read, such as a card's start, leaves the key as it was); the flaky entries inside the flaky days of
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
import hashlib
import os

from .facts import PackError, readtext
from .jqv import enc, fromdate_or, loads
from .linesum import TESTS, linesum
from .parts import git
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


def lines(f, k):
    """testlines(): the retried lines, the ended list's, then the copy's card records, each as TESTLINE keeps it, from
    their running summaries (linesum.py: retried.jsonl.tests.copy, archive/ended.jsonl.tests.copy, <state>.tests.copy)."""
    ended = [x for x in (k.ended or "").split("\n") if x]
    return (linesum(f.path("RETRIED") + ".tests", k.retried, TESTS) + linesum(os.path.join(f.st, "archive", "ended.jsonl.tests"), ended, TESTS)
            + linesum(f.state + ".tests", k.cards, TESTS, k.lineage, k.link))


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


def keys(f, k, ctl, since):
    """The Keys of this build's Tests parts, read before any part reads its inputs; ctl the control record (the
    build's copy), since the first of the tests part's 7 days."""
    try:
        tv, tsv, tm = enc(f.get("test")), enc(f.get("tests")), f.text("test.map")
    except PackError:
        tv, tsv, tm = "", "", None
    pk = os.path.relpath(f.pack, f.main)
    diff = git(f, "diff", "--no-ext-diff", "--no-textconv", "--binary", "HEAD", "--", f":(exclude,literal){pk}") or ""
    ls = git(f, "ls-files", "-z") or ""
    h = hashlib.sha256("\0".join([diff, "tracked", ls, "pack", tv, tsv, "engine", stats(engine(f))]).encode("utf-8", "surrogateescape"))
    m = f"head {(git(f, 'rev-parse', '-q', '--verify', 'HEAD') or '').strip()}\nmain {h.hexdigest()}\nnode {f.which('node')}\npython3 {f.which('python3')}\n"
    ls_ = lines(f, k)
    a = os.path.join(f.st, "testactions")
    rl = ctl.get("rules") if isinstance(ctl, dict) else None
    tests = (f"{m}since {since}\ntz {os.environ.get('TZ', 'unset')}\nfrom {(ctl.get('testsFrom') if isinstance(ctl, dict) else None) or ''}\n"
             f"skip {(rl.get('testskip') if isinstance(rl, dict) else None) is True}\n"
             f"lines {hashlib.sha256(enc(ls_).encode('utf-8', 'surrogateescape')).hexdigest()}\nflaky {flakynow(f)}\n"
             + stats(["/etc/localtime", *(os.path.join(f.st, n) for n in ("flaky.json", "slow.json", "suiteruns.jsonl", "testrules.json", "testrules.jsonl")),
                      os.path.join(a, "filed.jsonl"), os.path.join(a, "cards.json"), *files(a, "*.json"),
                      *files(os.path.join(a, "mutations"), "*.json"), os.path.join(a, "mutations", "asked")]))
    mk, tool = mapkey(f, m, tm)
    return Keys(m, tests, mk, ls_, tool)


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
    return f"{m}map {tm}\n{own}" + stats([os.path.join(d, n) for n in ("test-map.json", "test-map.run.json", "test-map.build.json")]
                                         + [os.path.join(f.st, "suiteruns.jsonl")] + ([os.path.join(f.main, tm)] if tm not in ("", "off") else [])), tool
