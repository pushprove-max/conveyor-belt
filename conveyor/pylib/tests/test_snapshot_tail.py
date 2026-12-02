# SPDX-License-Identifier: Apache-2.0
"""What the snapshot adds to its record before it prints it (pylib/snapshot/snaptail.py, declined.py, heals.py), each
against the shell's own program (lib/snapshot.sh, lib/control.sh) run on the same fixture: the Declined part,
reviewerRates, the self-heals part, moved.json's sight, HISTORY's sum and the cuts of the lists; and the parts read
from the pack, the since of each column's issue and the lanes' keys. Run by conveyor/unit/unit.sh when a module named
below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_tail.py."""
# unit: conveyor/pylib/snapshot/snaptail.py
# unit: conveyor/pylib/snapshot/declined.py
# unit: conveyor/pylib/snapshot/heals.py
import importlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snaptail = importlib.import_module("pylib.snapshot.snaptail")
declined = importlib.import_module("pylib.snapshot.declined")
heals = importlib.import_module("pylib.snapshot.heals")
facts = importlib.import_module("pylib.snapshot.facts")
snapfix = importlib.import_module("pylib.tests.snapfix")

NOW = snapfix.NOW
T = "2026-11-10T12:00:00Z"


class F:
    """The facts the tail reads: the state folder, the clock, the lists' cuts and the pack (pack: field -> value)."""

    def __init__(self, st, pack=None, **kw):
        self.st, self.cards, self.snapkeep, self.pushkeep, self.pack_ = st, os.path.join(st, "cards"), 1, 1, pack or {}
        self.__dict__.update(kw)

    def clock(self):
        return NOW

    def path(self, n):
        return os.path.join(self.st, facts.FILES[n])

    def get(self, k):
        if k == "broken":
            raise facts.PackError("x")
        return self.pack_.get(k)

    def text(self, k, d=""):
        v = self.pack_.get(k)
        return d if v is None else v if isinstance(v, str) else json.dumps(v)


def shfn(name, file="lib/snapshot.sh"):
    return snapfix.shfn(name, file)


bash = snapfix.bash


def grab(rx, src):
    """The first group of the program the pattern finds in the engine's source; a test that cannot find it fails."""
    m = re.search(rx, src)
    if m is None:
        raise AssertionError(f"no {rx} in the source")
    return m[1]


def jq(program, data, *args):
    """snapfix.jq at the fixture's clock (CONVEYOR_NOW), as the snapshot's jq reads now."""
    with mock.patch.dict(os.environ, {"CONVEYOR_NOW": str(NOW)}):
        return snapfix.jq(program, data, *args)


def read(path):
    """The file's text, None when it is missing."""
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except FileNotFoundError:
        return None


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def lines(*xs):
    return [x if isinstance(x, str) else json.dumps(x) for x in xs]


DL = lines({"card": "c1", "finding": "F1  bad\nthing", "by": "judge", "kind": "nit", "time": "2026-11-10T05:00:00Z",
            "was": [{"by": "judge", "kind": "harm", "time": "2026-11-10T01:00:00Z"}, 3]},
           {"card": "c1", "finding": "F2 x", "by": "owner", "kind": "harm", "time": "2026-11-10T02:00:00Z", "dismissed": "2026-11-10T02:00:00Z"},
           {"card": "c2", "finding": "other", "by": "judge", "time": "2026-11-10T07:00:00Z"},
           {"card": "c9", "finding": "F9", "by": "judge", "time": "2026-11-10T08:00:00Z"},
           {"card": "r1", "finding": "red", "by": "owner", "time": "2026-11-01T00:00:00Z"}, {"card": "c2", "finding": 7}, 5)
REC = [{"card": "c1", "step": "review", "time": "2026-11-10T03:00:00Z", "model": "m1", "effort": "high",
        "judge": {"accepted": [{"n": 1, "finding": "F0"}], "declined": [{"n": 2, "finding": "F1 bad thing", "kind": "x"}], "outside": [{}],
                  "selfheals": [{"outside": True}, {"outside": False}, 5]}},
       {"card": "c2", "step": "review", "time": "2026-11-10T06:00:00Z", "model": "m1", "effort": "high",
        "judge": {"accepted": [], "declined": [{"finding": "other"}]}},
       {"card": "c4", "step": "review", "time": "2026-11-09T00:00:00Z", "model": "m2", "judge": {"failed": "x"}},
       {"card": "c6", "step": "review", "time": "2026-11-09T00:00:00Z", "model": "", "judge": {"accepted": [], "declined": []}},
       {"card": "r1", "step": "picked", "mainRed": "abcdef0123456789"}]
OLD = [{"card": "c3", "step": "review", "time": "2026-10-01T00:00:00Z", "model": "m1", "judge": {"accepted": [1], "declined": []}},
       {"card": "c3", "step": "review", "time": "2026-11-09T00:00:00Z", "model": "m2", "judge": {"accepted": [1, 2], "declined": []}}]
ARCH = [{"card": "c9", "step": "review", "time": "2026-10-01T00:00:00Z", "model": "m1", "judge": {"accepted": [], "declined": [{"n": 1, "finding": "F9"}]}}]


class Declined(unittest.TestCase):
    def jq(self, dl, rec, old, arch):
        """The Declined part's jq of lib/snapshot.sh on the files, with the shell's fallback."""
        prog = grab(r"--slurpfile arch \"\$d/ajudged\" '([^']*)'", snapfix.source("lib/snapshot.sh"))
        with tempfile.TemporaryDirectory() as d:
            for n, xs in (("dl", dl), ("rec", lines(*rec)), ("old", lines(*old)), ("arch", lines(*arch))):
                write(os.path.join(d, n), "".join(x + "\n" for x in xs))
            r = subprocess.run(["jq", "-cs", "--slurpfile", "rec", f"{d}/rec", "--slurpfile", "old", f"{d}/old", "--slurpfile", "arch",
                                f"{d}/arch", prog, f"{d}/dl"], env={**os.environ, "CONVEYOR_NOW": str(NOW)}, capture_output=True, text=True,
                               check=False)
        return json.loads(r.stdout) if r.returncode == 0 and r.stdout.strip() else {"shown": [], "rest": []}

    def test_declined_as_the_shell(self):
        """Bug caught: the Python snapshot has no Declined part, or reads it otherwise than the shell: a judge's line
        must carry the round and numbered findings of the review it was declined in (the archive's reviews count, a
        finding with no number gives null), a main-red card's line its name, and dismissed or old lines go to rest."""
        got = declined.declined(F("/nonexistent"), DL, REC, OLD, ARCH)
        self.assertEqual(got, self.jq(DL, REC, OLD, ARCH))
        c1 = next(x for x in got["shown"] if x["card"] == "c1")
        self.assertEqual((c1["round"], [x["n"] for x in c1["findings"]]), (1, [1, 2]))
        self.assertEqual([x["card"] for x in got["rest"]], ["c1", "r1", "c2"])

    def test_a_line_that_does_not_read(self):
        """Bug caught: a declined list with a line that is not JSON gives part of the list in place of none, as the
        shell's jq stops on it."""
        bad = [*DL[:2], "{bad"]
        self.assertEqual(declined.declined(F("/x"), bad, REC, OLD, ARCH), {"shown": [], "rest": []})
        self.assertEqual(self.jq(bad, REC, OLD, ARCH), {"shown": [], "rest": []})
        self.assertEqual(declined.declined(F("/x"), [], [], [], []), {"shown": [], "rest": []})

    def test_reviewer_rates_as_the_shell(self):
        """Bug caught: reviewerRates is left out, or counted otherwise than reviewerrates(): a declined finding takes
        the kind its declined line held at the review's time (its was, before a later ruling), self-heals findings
        count as accepted or outside, reviews older than 30 days, with no model or whose judge ruled nothing are not
        counted, and a declined list cut by a bad line is read up to it."""
        dl = [*DL, "{bad", lines({"card": "c2", "finding": "other", "by": "judge", "kind": "late", "time": "2026-11-10T01:00:00Z"})[0]]
        with tempfile.TemporaryDirectory() as d:
            write(os.path.join(d, "dl"), "".join(x + "\n" for x in dl))
            write(os.path.join(d, "rec"), "".join(x + "\n" for x in lines(*REC)))
            write(os.path.join(d, "old"), "".join(x + "\n" for x in lines(*OLD)))
            rc, out, err = bash(shfn("reviewerrates") + '\nreviewerrates "$0/dl" "$0/rec" "$0/old"', d,
                                HEALSONE=snapfix.quoted("lib/paths.sh", "HEALSONE"))
        self.assertEqual(rc, 0, err)
        got = declined.reviewerrates(F("/x"), dl, [*REC, *OLD])
        self.assertEqual(got, json.loads(out))
        self.assertEqual([(r["key"], r["byKind"]) for r in got], [("m1/high", {"harm": 1, "none": 1}), ("m2/", {})])
        self.assertEqual(declined.reviewerrates(F("/x"), [], [{"step": "review", "model": "m", "time": T, "judge": "x"}]), [])
        self.assertIsNone(declined.reviewerrates(F("/x"), [], [{"step": "review", "model": "m", "time": T, "judge": {"accepted": [], "declined": ["s"]}}]))


SIGHT = {"1": {"col": "held", "other": False, "nodep": False, "alone": True, "by": {"labels": [], "fu": False, "p": "P2"}},
         "2": {"col": "held", "other": False, "nodep": False, "alone": True, "by": {"labels": [], "fu": False, "p": "P2"}},
         "3": {"col": "queue", "other": False, "nodep": False, "alone": False, "by": {"labels": [], "fu": False, "p": "P2"}},
         "4": {"col": "held", "other": True, "nodep": True, "alone": False, "by": {"labels": [], "fu": False, "p": "P2"}},
         "5": {"col": "held", "other": False, "nodep": True, "alone": False, "by": {"labels": [], "fu": True, "p": "P2"}},
         "6": {"col": "held", "other": False, "nodep": False, "alone": False, "by": {"labels": ["wip"], "fu": False, "p": "P2"}},
         "9": {"col": "held", "other": False, "nodep": False, "alone": False, "by": {"labels": [], "fu": False, "p": "P3"}}}
MOVED = {"2": {"col": "queue", "at": "2026-11-01T00:00:00Z", "seen": "2026-11-01T00:00:00Z"},
         "3": {"col": "held", "at": "2026-11-02T00:00:00Z", "left": "2026-11-05T00:00:00Z", "seen": "2026-11-05T00:00:00Z"},
         "4": {"col": "held", "at": "2026-11-03T00:00:00Z", "left": "2026-11-06T00:00:00Z", "rules": {"never": ["x"]}, "seen": "2026-11-06T00:00:00Z"},
         "5": {"col": "held", "at": "2026-11-03T00:00:00Z", "left": "2026-11-06T00:00:00Z", "rules": {"followups": False}, "dep": True},
         "6": {"left": "2026-11-06T00:00:00Z", "rules": {"never": ["wip"]}},
         "7": {"col": "held", "at": "2026-11-04T00:00:00Z", "seen": "2099-01-01T00:00:00Z"},
         "8": {"col": "held", "at": "2026-11-04T00:00:00Z", "seen": "2026-11-04T00:00:00Z"},
         "9": {"col": "held", "at": "2026-11-04T00:00:00Z", "left": "2026-11-07T00:00:00Z", "rules": {"P3": False}}}


class Moved(unittest.TestCase):
    def both(self, moved, control):
        """(the shell's sight and moved.json, the port's) of the same state folder."""
        out = []
        for side in ("sh", "py"):
            with tempfile.TemporaryDirectory() as st:
                if moved is not None:
                    write(os.path.join(st, "moved.json"), moved)
                write(os.path.join(st, "control.json"), control)
                if side == "sh":
                    rc, o, _ = bash("\n".join([f"RULED='{snapfix.quoted('lib/control.sh', 'RULED')}'", shfn("movedwrite", "lib/control.sh"),
                                                 shfn("movedsaw", "lib/control.sh"), 'movedsaw "$0" "$1"']),
                                      json.dumps(SIGHT), T, MOVED=os.path.join(st, "moved.json"), STATE=os.path.join(st, "cards.jsonl"))
                    sight = json.loads(o) if rc == 0 else None
                else:
                    sight = snaptail.moved(F(st), SIGHT, T)
                out.append((sight, read(os.path.join(st, "moved.json"))))
        return out

    def test_sight_as_the_shell(self):
        """Bug caught: the Python snapshot writes no moved.json, or dates the columns otherwise than movedsaw(): a
        release a rule or something besides the owner's hold kept in Held keeps its time (dep: its dependencies do
        not count), one released and seen in Queue came there when it left, an alone hold the record no longer has
        leaves its entry as it was, a newer entry is kept and an old one of a closed issue dropped."""
        (ssh, msh), (spy, mpy) = self.both(json.dumps(MOVED), json.dumps({"held": [1]}))
        self.assertEqual((spy, json.loads(mpy)), (ssh, json.loads(msh)))
        self.assertEqual(json.loads(mpy)["2"], MOVED["2"])
        self.assertEqual([spy[k]["at"] for k in ("3", "4", "9")], ["2026-11-05T00:00:00Z", "2026-11-03T00:00:00Z", "2026-11-04T00:00:00Z"])
        self.assertEqual(("7" in json.loads(mpy), "8" in json.loads(mpy)), (True, False))

    def test_unreadable_files(self):
        """Bug caught: a moved.json or control record that does not read stops the sight, or an entry that is not an
        object is written over: none reads as {}, a control record that does not read keeps no hold out, and a
        moved.json entry the shell's jq stops on leaves moved.json as it was and no since."""
        for moved, control in ((None, ""), ("[1]", "{"), ('{"5": 3}', "{}")):
            (ssh, msh), (spy, mpy) = self.both(moved, control)
            self.assertEqual((spy, mpy and json.loads(mpy)), (ssh, msh and json.loads(msh)), (moved, control))
        self.assertEqual((spy, json.loads(mpy)), (None, {"5": 3}))


AREAMAP = {"paths": {"src/": "area:core", "README.md": "area:docs"}, "other": "area:misc"}
TESTMAP = {"sources": {"src/a.py": ["tests/test_a.py"]}, "shared": ["src/b.py"]}


class Heals(unittest.TestCase):
    def test_selfheals_as_the_shell(self):
        """Bug caught: the Python snapshot has no selfheals, or points an entry elsewhere than healspos(): the first
        file:line of the finding wins, a path in a card's worktree reads as the repository's, a path out of it or
        with .. is none, a line is given only for a file the map names; batched entries are left out, the newest
        first, and a list cut by a bad line is read up to it. Each entry of both lists has its way of healing as
        healof() (HEALOFJQ) gives it: a heal of the five ways wins, else the first way (in their order) its why
        names, case aside, else null. Issue 2619: each harm mark (dropped, or expired on a list entry) has ended as
        healsended() gives it: an issue whose every card landed or closed in the card lines or the ended list, a
        card of no GitHub issue (testactions/cards.json) whose card did; else false, with no filed too."""
        with tempfile.TemporaryDirectory() as st:
            cards = os.path.join(st, "cards")
            es = [{"time": "2026-11-10T01:00:00Z", "area": "area:core", "finding": "src/a.py:12 broke `x`", "heal": "docs", "why": "a retry"},
                  {"time": "2026-11-10T02:00:00Z", "area": "area:core", "finding": "see `README.md` and src/c.py:3",
                   "heal": "bogus", "why": "The LABEL is shown again"},
                  {"time": "2026-11-10T03:00:00Z", "area": "area:docs", "finding": f"{cards}/c1/src/b.py:9 x", "why": ["wait"]},
                  {"time": "2026-11-10T04:00:00Z", "batched": "x", "finding": "src/a.py:1"},
                  {"time": "2026-11-10T05:00:00Z", "finding": "plain words hooks/x.ts here"},
                  {"time": "2026-11-10T06:00:00Z", "finding": "../etc/passwd:1 or /etc/x.py:2"}, {"time": "2026-11-10T07:00:00Z", "finding": 42},
                  {"time": "2026-11-10T08:00:00Z", "finding": "f", "expired": {"time": "x", "why": "harm", "filed": 100202}}]
            write(os.path.join(st, "selfheals.jsonl"), "".join(json.dumps(e) + "\n" for e in es) + "{bad\n" + json.dumps(es[0]) + "\n")
            write(os.path.join(st, "docsdrift.jsonl"), '{"time":"b","area":"d","why":"fix the guide later"}\n{"time":"a","area":"d"}\n7\n')
            write(os.path.join(st, "healsdropped.jsonl"), '{"dropped":{"time":"a"}}\n{"dropped":{"time":"b"}}\n{}\n'
                  '{"dropped":{"time":"c","why":"harm","filed":100201}}\n{"dropped":{"time":"d","why":"harm","filed":"t-1"}}\n'
                  '{"dropped":{"time":"e","why":"harm"}}\n{"dropped":{"time":"f","why":"harm","filed":100203}}\n')
            recs = [json.dumps({"card": "c1", "issue": 100201, "step": s}) for s in ("picked", "landed")] \
                + ["{bad", json.dumps({"card": "c2", "issue": 100202, "step": "picked"}), json.dumps({"card": "ct1", "issue": None, "step": "closed"})]
            ended = '{"card":"c3","issue":100203,"step":"closed"}\n'
            write(os.path.join(st, "recs"), "".join(x + "\n" for x in recs))
            write(os.path.join(st, "ended"), ended)
            write(os.path.join(st, "testactions", "cards.json"), '{"cards":[{"id":"t-1","card":"ct1"},{"id":"t-2"}]}')
            write(os.path.join(st, "healssort.jsonl"), 'x\n{"time":"t","ended":"e","items":[{"moved":null},{"effect":"x","done":true,"moved":1},{}],'
                  '"judge":{"failed":"why"}}\n')
            env = {"SELFHEALS": f"{st}/selfheals.jsonl", "DOCSDRIFT": f"{st}/docsdrift.jsonl", "HEALSDROPPED": f"{st}/healsdropped.jsonl",
                   "HEALSSORT": f"{st}/healssort.jsonl", "CARDS": cards, "TACARDS": f"{st}/testactions/cards.json",
                   "HEALSENDEDJQ": snapfix.quoted("lib/healsharmbatch.sh", "HEALSENDEDJQ"), "AREAJQ": snapfix.quoted("lib/areas.sh", "AREAJQ"),
                   "HEALSPOSJQ": snapfix.quoted("lib/healspos.sh", "HEALSPOSJQ"), "HEALOFJQ": snapfix.quoted("lib/heals.sh", "HEALOFJQ"), "M": json.dumps(AREAMAP), "TM": json.dumps(TESTMAP)}
            rc, out, err = bash(f'areamap() {{ echo "$M"; }}; healsmap() {{ echo "$TM"; }}; recs() {{ cat "{st}/recs"; }}; endedrecs() {{ cat "{st}/ended"; }}\n'
                                + shfn("healsended") + "\n" + shfn("healssnap") + "\nhealssnap", **env)
            self.assertEqual(rc, 0, err)
            with mock.patch.object(heals, "areamap", lambda f: AREAMAP), mock.patch.object(heals, "healsmap", lambda f: TESTMAP):
                got = heals.healssnap(F(st), recs, ended)
        self.assertEqual(got, json.loads(out))
        self.assertEqual([(e["file"], e["line"], e["tests"]) for e in got["entries"]][-3:],
                         [("src/b.py", 9, []), ("src/c.py", None, []), ("src/a.py", 12, ["tests/test_a.py"])])
        self.assertEqual([e["heal"] for e in got["entries"]][-3:], [None, "again", "docs"])
        self.assertEqual([e["heal"] for e in got["docs"]["entries"]], ["wait", None])
        self.assertEqual(got["sorted"], {"time": "t", "ended": "e", "items": 2, "moved": 1, "failed": "why"})
        self.assertEqual([[(x.get("dropped") or {}).get("ended") for x in got["dropped"]], got["entries"][0]["expired"]["ended"]],
                         [[True, False, True, True, None, None, None], False])

    def test_harm_ended_after_the_queue_trim(self):
        """Bug caught: a move up to harm of an entry with no GitHub issue whose card landed read as not ended once
        tcput() trimmed the entry out of testactions/cards.json, as healsended() found its card there alone; the
        card's picked line names its entry too. t-9's first card was given back and its second landed (in the
        ended list); t-8's card is open; t-7's picked line has no landed line of its card; t-6 has no picked line;
        t-1 is still in the queue, its card closed."""
        with tempfile.TemporaryDirectory() as st:
            harm = lambda k, i: json.dumps({k: {"time": "a", "why": "harm", "filed": i}}) + "\n"
            write(os.path.join(st, "healsdropped.jsonl"), harm("dropped", "t-1") + harm("dropped", "t-9") + harm("dropped", "t-8") + harm("dropped", "t-6"))
            write(os.path.join(st, "selfheals.jsonl"), json.dumps({"time": "b", "finding": "f"}) + "\n" + harm("expired", "t-7"))
            write(os.path.join(st, "testactions", "cards.json"), '{"cards":[{"id":"t-1","card":"ct1"}]}')
            line = lambda c, s, **k: json.dumps({"card": c, "issue": None, "step": s, **k})
            recs = [line("ct9a", "picked", entry="t-9"), line("ct9a", "retry"), line("ct9b", "picked", entry="t-9"), line("ct8", "picked", entry="t-8"),
                    line("ct7", "picked", entry="t-7"), line("cx", "landed"), line("ct6x", "picked", entry=6), line("ct6x", "landed"), "{bad", line("ct1", "closed")]
            ended = line("ct9b", "landed") + "\n"
            write(os.path.join(st, "recs"), "".join(x + "\n" for x in recs))
            write(os.path.join(st, "ended"), ended)
            env = {"SELFHEALS": f"{st}/selfheals.jsonl", "HEALSDROPPED": f"{st}/healsdropped.jsonl", "TACARDS": f"{st}/testactions/cards.json",
                   "HEALSENDEDJQ": snapfix.quoted("lib/healsharmbatch.sh", "HEALSENDEDJQ")}
            rc, out, err = bash(f'recs() {{ cat "{st}/recs"; }}; endedrecs() {{ cat "{st}/ended"; }}\n' + shfn("healsended") + "\nhealsended", **env)
            self.assertEqual(rc, 0, err)
            es = [{"dropped": {"time": "a", "why": "harm", "filed": i}} for i in ("t-1", "t-9", "t-8", "t-6")] + [{"expired": {"time": "a", "why": "harm", "filed": "t-7"}}]
            got = heals.healsended(F(st), es, recs, ended)
        self.assertEqual(json.loads(out), {"t-1": True, "t-9": True}, "the shell's healsended()")
        self.assertEqual(got, {"t-1": True, "t-9": True}, "the Python healsended()")

    def test_map_read(self):
        """Bug caught: the test map a batch reads is taken otherwise than mapread(): lines of areas give each source
        its area's tests (a test named alone is the one tracked test of that name), a source of an area with tests
        all is shared, so is one more than half the tests touch; a line of no known kind, or a name that is no one
        tracked test, reads as no map; test.map off reads as none."""
        with tempfile.TemporaryDirectory() as d:
            m = [{"area": "a", "file": "src/x.py"}, {"area": "a", "test": "t1.test.sh"}, {"area": "b", "file": "src/y.py"},
                 {"area": "b", "tests": "all"}, {"area": "b", "test": "tests/t2.test.sh"}, {"outside": "docs/"}, {"area": "b", "why": "w"}]
            write(os.path.join(d, ".conveyor", "areas.jsonl"), "".join(json.dumps(x) + "\n" for x in m))
            f = mock.Mock(main=d, pack=os.path.join(d, ".conveyor", "project.json"), get=lambda k: {"test.map": ".conveyor/areas.jsonl"}[k])
            with mock.patch.object(heals, "tracked", lambda f: ["tests/t1.test.sh", "tests/t2.test.sh"]), \
                    mock.patch.object(heals, "testpaths", lambda f, p, r: p), mock.patch.object(heals, "runnerfiles", lambda f, p: []):
                self.assertEqual(heals.healsmap(f), {"sources": {"src/x.py": ["tests/t1.test.sh"], "src/y.py": ["tests/t2.test.sh"]},
                                                     "shared": ["src/y.py"]})
                write(os.path.join(d, ".conveyor", "areas.jsonl"), json.dumps({"area": "a", "test": "t9.test.sh"}) + "\n")
                self.assertIsNone(heals.healsmap(f))
                write(os.path.join(d, ".conveyor", "areas.jsonl"), json.dumps({"area": "a", "x": 1}) + "\n")
                self.assertIsNone(heals.healsmap(f))
            write(os.path.join(d, ".conveyor", "test-map.json"), json.dumps({"sources": {"s": ["t"]}, "tests": ["t"]}))
            f.get = lambda k: None
            self.assertEqual(heals.healsmap(f), {"sources": {"s": ["t"]}, "shared": ["s"]})
            f.get = lambda k: "off"
            self.assertIsNone(heals.healsmap(f))


FULL = {"landed": [{"card": "a", "usd": 1.5, "estimate": True}, {"card": "b", "usd": 2}, {"card": "c", "usd": 0.25}],
        "belt": [{"card": "c", "landed": True}, {"card": "d"}],
        "branches": [{"card": "b1", "issue": 7, "title": "t", "time": "2026-11-01T00:00:00Z"},
                     {"card": "b2", "issue": 8, "title": "u", "time": "2026-11-09T00:00:00Z"},
                     {"card": "b3", "issue": 0, "title": "lane", "time": "2026-11-02T00:00:00Z"},
                     {"card": "b4", "issue": 0, "title": "other", "time": "2026-11-03T00:00:00Z"}],
        "pushedCards": [{"card": "p1", "time": "2026-11-09T00:00:00Z"}, {"card": "p2", "time": "2026-11-08T00:00:00Z", "landed": {"card": "p2"}},
                        {"card": "p3", "time": "2026-11-07T00:00:00Z"}],
        "metrics": {"cards": [{"card": "a", "issue": 4, "name": "n", "metrics": {"timeline": [
            {"step": "build", "time": "2026-11-09T00:00:00Z"}, {"step": "review", "time": "2026-11-10T06:00:00Z", "writes": 3, "judgeWrites": None},
            {"step": "x", "time": 5}], "waitMaxSec": 9, "runs": [{"runSec": 4, "k": 1}]}}, {"card": "b", "issue": 5, "metrics": {}}],
            "rates": {"h24": {"byOrigin": {"o": 1}}, "d7": {"byOrigin": {"o": 2}}},
            "blockedSpend": {"usd": 3, "byWhy": [{"why": "w", "n": 1}]}, "splitOutcome": {"split": {"n": 2}}},
        "cost": {"cards": [1, 2], "unpriced": [3, 4]}, "declinedRest": [5, 6]}
LK = [{"issue": 7, "title": "t"}, {"issue": 0, "title": "lane"}, {"issue": 9, "title": "none"}]


class Cuts(unittest.TestCase):
    def test_cuts_as_the_shell(self):
        """Bug caught: the Python snapshot prints the lists whole, or cuts them otherwise than the shell: landed keeps
        a card still on the belt, branches the newest row of each lane's change past the cut, pushedCards one in the
        landing pull request; metrics.steps holds the last 25 hours' steps, landedUsd and landedEstimate their sums."""
        prog = grab(r"--arg hs \"\$hs\" '([^']*)' \"\$d/full\"", snapfix.source("lib/snapshot.sh"))
        for hs in ("123-4", ""):
            want = jq(prog, FULL, "--argjson", "k", "1", "--argjson", "p", "1", "--argjson", "lk", json.dumps(LK), "--arg", "hs", hs)
            got = snaptail.cuts(F("/x"), json.loads(json.dumps(FULL)), hs or None, LK)
            self.assertEqual(got, json.loads(want), hs)
        self.assertEqual(([x["card"] for x in got["landed"]], [x["card"] for x in got["branches"]], [x["card"] for x in got["pushedCards"]]),
                         (["a", "c"], ["b2", "b3", "b1"], ["p1", "p2"]))
        self.assertEqual((got["landedUsd"], got["landedEstimate"], got["historySum"]), (3.75, 1, None))

    def test_history_as_the_shell(self):
        """Bug caught: HISTORY is not written, or historySum is another sum than the shell's: it is the cksum of the
        lists written less every waitMaxSec and runSec and the origins, so it moves with an entry and not with the
        clock; a history that cannot be written gives none and says so."""
        src = snapfix.source("lib/snapshot.sh")
        pick = grab(r"hf=\$\(mktemp \"\$HISTORY\.XXXXXX\"\) && jq -c '([^']*)'", src)
        less = grab(r"hs=\$\(jq -c '([^']*)' \"\$hf\"\)", src)
        with tempfile.TemporaryDirectory() as st:
            hs = snaptail.history(F(st), FULL, io.StringIO())
            want = jq(pick, FULL)
            self.assertEqual(json.loads(read(os.path.join(st, "history.json"))), json.loads(want))
            r = subprocess.run(["bash", "-c", 'jq -c "$0" | cksum | tr " " -', less], input=want, capture_output=True, text=True, check=True)
            self.assertEqual(hs, r.stdout.strip())
            moved = json.loads(json.dumps(FULL))
            moved["metrics"]["cards"][0]["metrics"]["waitMaxSec"] = 99
            self.assertEqual(snaptail.history(F(st), moved, io.StringIO()), hs)
            moved["landed"][0]["usd"] = 9
            self.assertNotEqual(snaptail.history(F(st), moved, io.StringIO()), hs)
        err = io.StringIO()
        self.assertIsNone(snaptail.history(F("/nonexistent/st"), FULL, err))
        self.assertIn("cannot write /nonexistent/st/history.json", err.getvalue())


class Full(unittest.TestCase):
    def test_full_parts(self):
        """Bug caught: the parts the shell's last jq adds are left out or read otherwise: each issue in Queue and Held
        gets the since of its moved.json sight (null for none, none at all with no sight), cost.replay is the last
        replay less its calls, cost.unpriced goes newest time first with a time's steps in their order, and standing,
        pushCheck and lintCommands are the pack's (null when push.check or lint does not read)."""
        r = {"cols": {}, "queue": {"order": [{"issue": 1}], "holding": None}, "open": {"held": [{"issue": 2}, {"issue": 3}]},
             "cost": {"unpriced": [{"time": "a", "n": 1}, {"time": "b", "n": 2}, {"time": "a", "n": 3}]}}
        dec = {"shown": [1], "rest": [2]}
        with tempfile.TemporaryDirectory() as st:
            write(os.path.join(st, "replays.jsonl"), '{"old":1}\n{"model":"m","calls":[1]}\n')
            f = F(st, pack={"auto.standing": ["asked-fix"], "push.check": "false", "lint": {"commands": [{"run": "x", "files": ["*.sh"], "size": 1}]}})
            got = snaptail.full(f, r, dec, "rr", "sh", "pr", {"1": {"at": "t1"}, "2": {"at": "t2"}})
            self.assertEqual(snaptail.full(f, r, dec, None, None, None, None)["queue"], r["queue"])
            f.pack_ = {"push.check": "maybe", "lint": "x"}
            self.assertEqual(snaptail.packparts(f), (None, None, None))
        self.assertNotIn("cols", got)
        self.assertEqual((got["queue"], got["open"]["held"]), ({"order": [{"issue": 1, "since": "t1"}], "holding": None, "waiting": None},
                                                               [{"issue": 2, "since": "t2"}, {"issue": 3, "since": None}]))
        self.assertEqual(got["cost"], {"unpriced": [{"time": "b", "n": 2}, {"time": "a", "n": 1}, {"time": "a", "n": 3}], "replay": {"model": "m"}})
        self.assertEqual([got[k] for k in ("declined", "declinedRest", "reviewerRates", "selfheals", "prices", "standing", "pushCheck", "lintCommands")],
                         [[1], [2], "rr", "sh", "pr", ["asked-fix"], False, [{"run": "x", "files": ["*.sh"]}]])

    def test_columns_for_moved(self):
        """Bug caught: the sight moved.json is dated by says nothing of what keeps an issue in Held: other (besides
        the owner's hold and the rules), nodep (the same less its dependencies) and alone (the hold only)."""
        r = {"cols": {"1": {"col": "held"}, "2": {"col": "held"}, "3": {"col": "queue"}},
             "open": {"held": [{"issue": 1, "reasons": [{"kind": "you"}]}, {"issue": 2, "reasons": [{"kind": "rule"}, {"kind": "waits"}]}]}}
        self.assertEqual(snaptail.cols(r), {"1": {"col": "held", "other": False, "nodep": False, "alone": True},
                                            "2": {"col": "held", "other": True, "nodep": False, "alone": False},
                                            "3": {"col": "queue", "other": False, "nodep": False, "alone": False}})
        self.assertIsNone(snaptail.cols({"cols": None}))


class Lanes(unittest.TestCase):
    def test_lane_keys(self):
        """Bug caught: branches past the cut lose each lane's change, as no lane is read: the lane's folder (beside
        main, or the host's lanesDir) and a worktree with the lane's push refusal count, each with the issue of a
        branch named as a card of this repository (else 0) and its oldest commit main has not; main itself, another
        worktree and a lane with no change of its own do not."""
        with tempfile.TemporaryDirectory() as d:
            main = os.path.join(d, "proj")
            git = ["git", "-c", "user.name=t", "-c", "user.email=t@example.com"]

            def run(*a, cwd=main):
                subprocess.run([*git, "-C", cwd, *a], check=True, capture_output=True)
            os.makedirs(main)
            run("init", "-q", "-b", "main")
            run("commit", "-q", "--allow-empty", "-m", "base")
            run("worktree", "add", "-q", "-b", "c20261110T010000-example-ex-7", os.path.join(d, "proj-fast-lane"))
            run("commit", "-q", "--allow-empty", "-m", "lane one", cwd=os.path.join(d, "proj-fast-lane"))
            run("commit", "-q", "--allow-empty", "-m", "lane two", cwd=os.path.join(d, "proj-fast-lane"))
            run("config", "extensions.worktreeConfig", "true")
            for n, never in (("w2", True), ("w3", False), ("w4", True)):
                run("worktree", "add", "-q", "--detach", os.path.join(d, n))
                if never:
                    run("config", "--worktree", "protocol.allow", "never", cwd=os.path.join(d, n))
                if n != "w4":
                    run("commit", "-q", "--allow-empty", "-m", f"{n} change", cwd=os.path.join(d, n))
            f = F(d, main=main, host=os.path.join(d, "host.json"), home=d, repo="example/ex", o={"branch": "main"})
            self.assertEqual(snaptail.lanekeys(f), [{"issue": 7, "title": "lane one"}, {"issue": 0, "title": "w2 change"}])
            write(os.path.join(d, "host.json"), json.dumps({"lanesDir": "~/elsewhere"}))
            self.assertEqual(snaptail.lanekeys(f), [{"issue": 0, "title": "w2 change"}])


if __name__ == "__main__":
    unittest.main()
