# SPDX-License-Identifier: Apache-2.0
"""The snapshot's metrics.blockedSpend, metrics.splitOutcome and the h24 and d7 byOrigin of metrics.rates made in
Python (blockedspend(), splitoutcome() of pylib/snapshot/metrics.py, splitgroups() of snapcost.py, byorigin() of
timerates.py), against the values the bash snapshot gave (snapshot(), lib/snapshot.sh, with jq/metrics.jq) on the
same state folder: field by field the same JSON text; and the HISTORY file and historySum of history() (snaptail.py)
against the bash snapshot's: byte for byte the same (by its sha256). Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_blockspend.py."""
# unit: conveyor/pylib/snapshot/metrics.py
# unit: conveyor/pylib/snapshot/snaptail.py
# unit: conveyor/pylib/snapshot/timerates.py
# unit: conveyor/pylib/snapshot/snapcost.py
# unit: conveyor/pylib/snapshot/snapdefs.py
# unit: conveyor/pylib/snapshot/facts.py
# unit: conveyor/pylib/snapshot/assemble.py
import calendar
import contextlib
import hashlib
import importlib
import io
import json
import os
import re
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
assemble = importlib.import_module("pylib.snapshot.assemble")
facts = importlib.import_module("pylib.snapshot.facts")
jqv = importlib.import_module("pylib.snapshot.jqv")
metrics = importlib.import_module("pylib.snapshot.metrics")
snapcost = importlib.import_module("pylib.snapshot.snapcost")
snapdefs = importlib.import_module("pylib.snapshot.snapdefs")
timerates = importlib.import_module("pylib.snapshot.timerates")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc, write, gitdo = jqv.enc, snapfix.write, snapfix.gitdo

PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "true"}, "push": {"env": {}}, "models": {}}
CONTROL = {"model": {"model": "claude-sonnet-5-5"}, "reviewer": {"model": "gpt-6.1-sol"}}
# stub: gh that gives nothing, first on PATH, so the snapshot asks no real GitHub: no network in a test.
GH = "#!/bin/sh\nexit 1\n"
# A priced build ($2), review ($1), a failed session's spent or a fix ($1), and a split line's fields.
B = {"tokens": {"claude": 1000000, "codex": 0}, "usage": {"input": 1000000, "write": 0, "write1h": 0, "read": 0, "output": 0}, "model": "claude-sonnet-5-5"}
V = {"tokens": {"claude": 0, "codex": 500000}, "usage": {"input": 500000, "read": 0, "output": 0}, "counts": {"P0": 0, "P1": 0, "P2": 0, "P3": 0},
     "model": "gpt-6.1-sol"}
F = {"tokens": {"claude": 500000, "codex": 0}, "usage": {"input": 500000, "write": 0, "write1h": 0, "read": 0, "output": 0}, "model": "claude-sonnet-5-5"}
SP = {"mode": "on", "hash": "h", "why": "", "filed": [], "size": {"areas": 1, "chars": 100, "doneWhen": 2, "files": 2}}
CV = {"covers": [1], "dependsOn": []}
TODAY, DAYS3, DAYS9 = "2026-11-10", "2026-11-07", "2026-11-01"


def at(day, c, i, hm, step, result, **x):
    return {"card": c, "issue": i, "step": step, "time": f"{day}T{hm}:00Z", "tokens": {"claude": 0, "codex": 0}, "result": result, "sha": "",
            "reason": "", **x}


def ln(c, i, hm, step, result, **x):
    return at(TODAY, c, i, hm, step, result, **x)


def pk(c, i, origin="github-issue", hm="07:00", **x):
    return ln(c, i, hm, "picked", "ok", title=c, origin=origin, **x)


def bl(c, i, hm, why, **x):
    return ln(c, i, hm, "blocked", "fail", reason=why, **x)


def slices(*names):
    return [{"title": n, "doneWhen": [n.lower()], **CV} for n in names]


# The snapshot at 12:00 of 2026-11-10 (snapfix.NOW). Blocked: b1 (#1) its build session failed with a spent, then shut
# by the owner, then retried (owner-shut, retried); b2 (#2) its process gone (process-gone); b4 (#4) asked the owner
# (askfile); b5 (#5) a failed session with a spent (cli-crash); b11 (#11) a review stall (timeout); b7 (#7) timed out,
# then its issue shut by hand (SHUT: timeout); b8 (#8) no change; b9 (#9) its worktree (other); b10 (#10) blocked 9
# days ago (left out); b1r, the retry of #1 after b1, blocked again (no-change): its metrics sum both runs, so its
# spend is its own run's alone (metrics.thisRun), $2, not the $5 of both. Split: s1 (#20) a priced split call into the
# entries e1 and e2, whose cards c1 (landed) and c2 (a build with no price, on the belt) are split-slice (each card
# found by its entry, testactions/cards.json); c1's grown change cut into the entry e3, whose card c3 is a slice of
# that split too; s1 retried, and its next run s1r (#20, no split line of its own) a parent under s1's split; s2 (#24)
# filed #25, whose card f1 landed; k1 (#21) kept, landed; k2 (#22) kept 9 days ago (left out). Origins: github-issue
# and split-slice in the 24 hours, o1 (no origin: other) and g2 3 days ago for d7.
LINES = [
    pk("b1", 1), ln("b1", 1, "08:00", "build", "ok", **B), bl("b1", 1, "09:20", "build: session failed (exit 1)", spent={"step": "build", **F}),
    ln("b1", 1, "09:30", "closed", "ok", reason="@OWNSHUT"),
    pk("b1r", 1, hm="09:40"), ln("b1r", 1, "10:00", "build", "ok", **B), bl("b1r", 1, "10:20", "build: the session made no change"),
    pk("b2", 2), ln("b2", 2, "08:00", "build", "ok", **B), bl("b2", 2, "08:30", "@GONE"),
    pk("b4", 4), bl("b4", 4, "08:00", "build: the session changed nothing and asks the owner: which file?"),
    pk("b5", 5, "review-followup"), bl("b5", 5, "08:00", "build: session failed (exit 1)", spent={"step": "build", **F}),
    pk("b11", 11), ln("b11", 11, "07:30", "review", "NO-GO", **V), bl("b11", 11, "08:00", "review 1: stalled twice at review: no progress since 07:30"),
    pk("b7", 7), bl("b7", 7, "08:00", "build: session failed (exit 124 after 3600s)"), ln("b7", 7, "08:10", "closed", "ok", reason="@SHUT"),
    pk("b8", 8), bl("b8", 8, "08:00", "build: the session made no change"),
    pk("b9", 9), bl("b9", 9, "07:10", "worktree: the worktree could not be made"),
    at(DAYS9, "b10", 10, "07:00", "picked", "ok", title="b10"), at(DAYS9, "b10", 10, "08:00", "build", "ok", **B),
    at(DAYS9, "b10", 10, "08:30", "blocked", "fail", reason="build: the session made no change"),
    pk("s1", 20), ln("s1", 20, "10:00", "split", "split", **F, sec=30, split={**SP, "verdict": "split", "slices": slices("A", "B"), "cards": ["e1", "e2"]}),
    ln("s1", 20, "10:01", "closed", "ok"),
    pk("s1r", 20, hm="10:40"), ln("s1r", 20, "11:00", "build", "ok", **B),
    pk("c1", 0, "split-slice", "10:30", noIssue="Split part of #20", entry="e1"), ln("c1", 0, "11:00", "build", "ok", **B),
    ln("c1", 0, "11:10", "grown", "split", grown={"files": 9, "limit": 6, "mode": "on", "verdict": "split", "why": "", "cards": ["e3"]}),
    ln("c1", 0, "11:30", "landed", "ok", sha="a2", product=False),
    pk("c2", 0, "split-slice", "10:30", noIssue="Split part of #20", entry="e2"), ln("c2", 0, "11:00", "build", "ok", tokens={"claude": 500000, "codex": 0}),
    pk("c3", 0, "split-slice", "11:20", noIssue="Split part of #20", entry="e3"), ln("c3", 0, "11:40", "build", "ok", **B),
    pk("s2", 24), ln("s2", 24, "10:00", "split", "split", **F, sec=30, split={**SP, "verdict": "split", "slices": slices("C"), "filed": [25]}),
    ln("s2", 24, "10:01", "closed", "ok"),
    pk("f1", 25, "split-slice", "10:30"), ln("f1", 25, "11:00", "build", "ok", **B), ln("f1", 25, "11:30", "landed", "ok", sha="a4", product=False),
    pk("k1", 21), ln("k1", 21, "07:30", "split", "kept", split={**SP, "verdict": "keep"}), ln("k1", 21, "08:00", "build", "ok", **B),
    ln("k1", 21, "09:00", "landed", "ok", sha="a3", product=False), ln("k1", 21, "09:10", "pushed", "ok"),
    at(DAYS9, "k2", 22, "07:00", "picked", "ok", title="k2"), at(DAYS9, "k2", 22, "07:30", "split", "kept", split={**SP, "verdict": "keep"}),
    at(DAYS9, "k2", 22, "08:00", "build", "ok", **B),
    at(DAYS3, "o1", 0, "10:00", "picked", "ok", title="O1", noIssue="Suite plan"), at(DAYS3, "o1", 0, "10:10", "build", "ok", **B),
    at(DAYS3, "g2", 3, "11:00", "picked", "ok", title="G2", origin="github-issue"), at(DAYS3, "g2", 3, "11:10", "build", "ok", **B),
    at(DAYS3, "g2", 3, "11:30", "landed", "ok", sha="a5", product=False),
]
RETRIED = ("b1", "s1")
# The cards with no GitHub issue by entry (TACARDS): each slice's entry and the card it has now.
TAC = {"cards": [{"id": f"e{n}", "card": f"c{n}"} for n in (1, 2, 3)]}
# A declined line 9 days old (DECLINED): it goes to declinedRest, so the history holds one; k1's pushed line above
# puts k1 in pushedCards.
DECLINED = {"id": "d1", "time": f"{DAYS9}T00:00:00Z", "card": "k1", "issue": 21, "finding": "[P2] a.txt:1 a nit", "by": "judge",
            "why": "claim wrong: guarded", "kind": "claim wrong", "repo": "main"}

# The engine's texts a reason "@NAME" in the records stands for (SHUT and OWNSHUT, lib/issues.sh; GONE, lib/run.sh),
# put in before the run.
NAMES = {"@SHUT": "the issue was closed by hand while the card was blocked", "@OWNSHUT": "shut by the owner",
         "@GONE": "its process was gone: the machine or the loop stopped"}
# The keys the engine's hand-off gave the snapshot from their one source (the shut reasons of lib/issues.sh and
# blockwhy(), lib/snapshot.sh), and the limits it loaded (snapargs()).
BWHY = {"ownshut": "shut by the owner",
        "gone": ["its process was gone: the machine or the loop stopped", "its process was stopped by a signal, so the engine ended the card",
                 "no process of this step ran for "],
        "stall": "stalled twice at ",
        "asks": ["the session changed nothing and asks the owner: ", "the session changed nothing and waits for the owner's decision: ",
                 ".conveyor/decision.json", "asked more than ", "but only a Claude build session can ask"]}
HANDOFF = [f"shut={NAMES['@SHUT']}", f"ownshut={NAMES['@OWNSHUT']}", "engshut=shut by the engine", f"bwhy={json.dumps(BWHY, separators=(',', ':'))}"]
KEYS = ("shut=", "ownshut=", "engshut=", "bwhy=")
LIMITS = {"fd": 7, "tam": 3, "tdx": 3, "tdl": 2700}
# The bash snapshot's four fields of the fixture (metrics.blockedSpend, metrics.splitOutcome and the h24 and d7
# byOrigin of metrics.rates), its historySum, and the sha256 and size of the HISTORY file it wrote.
ZERO = '{"cards":0,"usd":0,"leftOut":0}'
NONE = '{"cards":0,"landed":0,"blocked":0,"usd":0}'
WANT = ('{"blockedSpend":{"owner-shut":{"blocked":' + ZERO + ',"retried":{"cards":1,"usd":3,"leftOut":0}},'
        '"askfile":{"blocked":{"cards":1,"usd":0,"leftOut":0},"retried":' + ZERO + '},'
        '"cli-crash":{"blocked":{"cards":1,"usd":1,"leftOut":0},"retried":' + ZERO + '},'
        '"timeout":{"blocked":{"cards":2,"usd":1,"leftOut":0},"retried":' + ZERO + '},'
        '"no-change":{"blocked":{"cards":2,"usd":2,"leftOut":0},"retried":' + ZERO + '},'
        '"process-gone":{"blocked":{"cards":1,"usd":2,"leftOut":0},"retried":' + ZERO + '},'
        '"other":{"blocked":{"cards":1,"usd":0,"leftOut":0},"retried":' + ZERO + '}},'
        '"splitOutcome":{"split":{"cards":3,"children":4,"parentUsd":4,"childUsd":6,"usd":10,"leftOut":1},'
        '"kept":{"cards":1,"children":0,"parentUsd":2,"childUsd":0,"usd":2,"leftOut":0}},'
        '"h24":{"github-issue":{"cards":12,"landed":1,"blocked":6,"usd":14},"split-slice":{"cards":4,"landed":2,"blocked":0,"usd":6},'
        '"review-followup":{"cards":1,"landed":0,"blocked":1,"usd":1},"main-red":' + NONE + ',"release-fix":' + NONE + ',"other":' + NONE + '},'
        '"d7":{"github-issue":{"cards":13,"landed":2,"blocked":6,"usd":16},"split-slice":{"cards":4,"landed":2,"blocked":0,"usd":6},'
        '"review-followup":{"cards":1,"landed":0,"blocked":1,"usd":1},"main-red":' + NONE + ',"release-fix":' + NONE + ','
        '"other":{"cards":1,"landed":0,"blocked":0,"usd":2}}}')
# The history values are the bash snapshot's plus the one declinedRest entry's "review":null (declined.py: the time
# of the review a declined finding came from; none here), 14 bytes. Each landed card's track has "lastReview":null
# and "back":null, as jq/track.jq gives them, and its Build step model, effort, usd and cli (a journal line from
# before cli was written: cli null), as jq/track.jq gives them on each step that ran a model. The file also starts with
# the snapshot's "day" (19 bytes), which historySum leaves out.
# Each landed card with issue > 0 also emits "issueKey":"#<n>" (3 cards * 17 bytes = 51 bytes).
# Each of the four landed cards adds ,"releaseNotes":null (80 bytes in all).
HISTSUM = "1878337505-30939"
HISTSHA, HISTSIZE = "88d696305b86d4591f97799af40eccfa34bee3b8081324dff95cfa38b175d65f", 32310


class SplitGroups(unittest.TestCase):
    def test_split_line_reads(self):
        """Catch rescanning every split for every card, and losing the last matching verdict on a tie."""
        def parent(name, day, hm, result="kept", **fields):
            line = at(day, name, 1, hm, "split", result)
            return {"card": name, "issue": 1, "x": {"log": [line], "split": {"result": result, **fields}}}

        first = parent("first", TODAY, "09:00", filed=[2])
        split = parent("split", TODAY, "09:00", "split", cards=["child", "entry"], filed=[3])
        later = parent("later", TODAY, "10:00")
        child = {"card": "child", "issue": 1, "startedAt": TODAY + "T09:00:00Z"}
        entry = {"card": "retry", "issue": 2, "x": {"entry": "entry"}}
        filed = {"card": "filed", "issue": 3}
        cards = [first, split, later, child, entry, filed]
        cards.extend(parent(f"old{i}", DAYS9, "08:00") for i in range(997))
        cards.extend({"card": f"run{i}", "issue": 1, "startedAt": DAYS3 + "T08:00:00Z"} for i in range(997))
        state = SimpleNamespace(all0=cards, i={"since": DAYS3}, tid={}, grown=[])
        reads = 0

        class Line(dict):
            def __getitem__(self, key):
                nonlocal reads
                reads += 1
                return super().__getitem__(key)

        splitlines = snapcost.splitlines

        def counted(s, run):
            lines = splitlines(s, run)
            self.assertEqual(len(lines), 1000)
            return [Line(line) for line in lines]

        with mock.patch.object(snapcost, "splitlines", counted):
            groups = snapcost.splitgroups(state)
        self.assertEqual(groups, [
            {"result": "kept", "parents": [first], "kids": []},
            {"result": "split", "parents": [split], "kids": []},
            {"result": "kept", "parents": [later], "kids": []},
            {"result": "split", "parents": [child], "kids": []},
            {"result": "split", "parents": [], "kids": [child]},
            {"result": "split", "parents": [], "kids": [entry]},
            {"result": "split", "parents": [], "kids": [filed]},
        ])
        self.assertLess(reads, 20 * len(cards))


class Same(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        """One fixture for each case: the Python snapshot of a state folder with no HISTORY, which must write its own."""
        cls.tmp = tempfile.TemporaryDirectory()
        d = cls.tmp.name
        main = os.path.join(d, "main")
        st = os.path.join(main, "conveyor", "state")
        cls.hist = os.path.join(st, "history.json")
        lines = [{**x, "reason": NAMES.get(x["reason"], x["reason"])} for x in LINES]
        write(os.path.join(main, ".conveyor", "project.json"), json.dumps(PACK))
        write(os.path.join(main, ".gitignore"), "conveyor/\n")
        gitdo(d, "init", "-q", "-b", "main", main)
        gitdo(main, "add", "-A")
        gitdo(main, "commit", "-qm", "pack")
        write(os.path.join(st, "control.json"), json.dumps(CONTROL))
        write(os.path.join(st, "cards.jsonl"), "".join(json.dumps(x) + "\n" for x in lines if x["card"] not in RETRIED))
        write(os.path.join(st, "retried.jsonl"), "".join(json.dumps(x) + "\n" for x in lines if x["card"] in RETRIED))
        write(os.path.join(st, "declined.jsonl"), json.dumps(DECLINED) + "\n")
        write(os.path.join(st, "testactions", "cards.json"), json.dumps(TAC))
        os.makedirs(os.path.join(d, "cards"))
        write(os.path.join(d, "bin", "gh"), GH)
        os.chmod(os.path.join(d, "bin", "gh"), 0o755)
        cls.pyrc, cls.py, cls.pyerr, cls.zones = None, None, "", None
        cls.want = jqv.loads(WANT)
        pout, perr = io.StringIO(), io.StringIO()
        args = [a for a in snapfix.snapargs(main, d, LIMITS) if not a.startswith(KEYS)]
        # The tz key (snapargs()) sets UTC for the snapshot itself; the process stays in a zone that is not UTC
        # (awayzone()), so test_clock_zone_put_back sees whether the run put back the zone it found.
        with snapfix.awayzone() as zn, mock.patch.dict(os.environ, {"PATH": f"{d}/bin:{os.environ.get('PATH', '')}"}):
            with contextlib.redirect_stdout(pout), contextlib.redirect_stderr(perr):
                cls.pyrc = assemble.run(st, [*args, *HANDOFF])
            cls.zones = (zn, time.tzname)
        cls.pyerr = perr.getvalue()
        if cls.pyrc == 0:
            cls.py = jqv.loads(pout.getvalue())

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def shared(self):
        """The record the Python snapshot printed, when it ran; else its error."""
        self.assertEqual(self.pyrc, 0, self.pyerr[-2000:])
        rec = self.py
        assert isinstance(rec, dict), rec
        return rec

    def test_blockedspend_splitoutcome_byorigin(self):
        """Bug caught: the Python snapshot never built metrics.blockedSpend, metrics.splitOutcome nor the h24 and d7
        byOrigin of metrics.rates (the bash snapshot built them with blockedspend(), splitoutcome() and rates() of
        jq/metrics.jq; WANT is its own), so they were missing where the bash's give each blocked card's category, each split's spend
        and each origin's cards; a blocked card was sorted with no bwhy, as the snapshot was given none; and history()
        (snaptail.py) failed on a card record with a fraction (the fixture's $0.5 steps: a Num of pylib/views.py, which
        copy.deepcopy could not copy), so the Python snapshot printed no record at all. Also: splitgroups() that
        credits only a parent with a split line of its own (s1r left out) or gives a split no slice its grown change
        was cut into (c3 left out), and a spend of a retried run's summed metrics in place of its own (thisRun)."""
        rec = self.shared()
        want = self.want
        # The bash snapshot reached what the fixture is built for: each category but none, a split and a kept
        # outcome with children and leftOut, and two origins in each window; without it the comparison proves little.
        bs = want["blockedSpend"]
        self.assertEqual({k: (v["blocked"]["cards"], v["retried"]["cards"]) for k, v in bs.items()},
                         {"owner-shut": (0, 1), "askfile": (1, 0), "cli-crash": (1, 0), "timeout": (2, 0), "no-change": (2, 0),
                          "process-gone": (1, 0), "other": (1, 0)}, bs)
        # b1r's own run ($2, b8 has none), not both runs of #1 ($5): a spend of the summed metrics charges b1 again.
        self.assertEqual(bs["no-change"]["blocked"]["usd"], 2, bs)
        # Split parents s1, its retry s1r (no split line of its own) and s2; slices c1, c2, f1 and c3 (by c1's grown line).
        so = want["splitOutcome"]
        self.assertEqual((so["split"]["cards"], so["split"]["children"], so["split"]["leftOut"], so["kept"]["cards"]), (3, 4, 1, 1), so)
        for w in ("h24", "d7"):
            self.assertGreater(want[w]["github-issue"]["cards"], 0, want[w])
            self.assertGreater(want[w]["split-slice"]["usd"], 0, want[w])
        self.assertEqual(want["d7"]["other"]["cards"], 1, want["d7"])
        m = rec["metrics"]
        py = {"blockedSpend": m.get("blockedSpend"), "splitOutcome": m.get("splitOutcome"),
              "h24": jqv.g(m, "rates", "h24", "byOrigin"), "d7": jqv.g(m, "rates", "d7", "byOrigin")}
        for k, v in want.items():
            self.assertIsInstance(py[k], dict, f"the Python snapshot has no {k}")
            self.assertEqual(sorted(py[k]), sorted(v), k)
            for f in v:
                self.assertEqual(enc(py[k][f]), enc(v[f]), f"{k}.{f}: the Python snapshot's is the first, the bash snapshot's the second")

    def test_history_file_and_historysum(self):
        """Bug caught: history() (snaptail.py) wrote another HISTORY than the bash snapshot did (snapshot(),
        lib/snapshot.sh; HISTSHA, HISTSIZE and HISTSUM are its own) for the same state, an entry left out or in another
        order (Python wrote 146 bytes where the bash wrote 981), so historySum differed too and the Board read other
        lists than the bash snapshot gave."""
        rec = self.shared()
        # The state folder had no HISTORY, so a file here is the one the Python snapshot wrote.
        self.assertTrue(os.path.isfile(self.hist), f"the Python snapshot wrote no {self.hist}")
        with open(self.hist, encoding="utf-8") as f:
            py = f.read()
        h = jqv.loads(py)
        with open(self.hist + ".declined-" + h["declinedRest"], encoding="utf-8") as f:
            rest = f.read()
        py = py.replace(json.dumps(h["declinedRest"]), rest)
        h = jqv.loads(py)
        # Each list of the history has an entry, so no part of the file is compared empty.
        for k, v in (("landed", h["landed"]), ("metrics.cards", h["metrics"]["cards"]), ("metrics.origins.h24", h["metrics"]["origins"]["h24"]),
                     ("metrics.origins.d7", h["metrics"]["origins"]["d7"]), ("metrics.blockedSpend", h["metrics"]["blockedSpend"]),
                     ("metrics.splitOutcome", h["metrics"]["splitOutcome"]), ("cost.cards", h["cost"]["cards"]),
                     ("cost.unpriced", h["cost"]["unpriced"]), ("declinedRest", h["declinedRest"]), ("pushedCards", h["pushedCards"])):
            self.assertTrue(v, f"the history has no {k}")
        b = py.encode("utf-8")
        self.assertEqual((hashlib.sha256(b).hexdigest(), len(b)), (HISTSHA, HISTSIZE), "the history file is not the bash snapshot's")
        self.assertEqual(rec["historySum"], HISTSUM, "historySum: the Python snapshot's first, the bash snapshot's second")

    def test_clock_zone_put_back(self):
        """Bug caught: a patch of TZ around the Python snapshot put the variable back but not the process's clock, so
        on a host outside UTC each later test in the process ran at UTC (assemble.zone() put back the UTC it saw)."""
        self.shared()
        z = self.zones
        assert z is not None, "the Python snapshot did not run"
        self.assertEqual(z[1], z[0], "the Python snapshot left the process's clock at another zone than the one it found")

    def test_no_blocked_and_no_split_cards_as_jq(self):
        """Bug caught: with no card that ended blocked or split (no card at all, or one landed card), the port left a
        category out or gave null where blockedspend() and splitoutcome() of jq/metrics.jq list each one with 0 cards."""
        prog = snapfix.source("jq/metrics.jq") + '\n{b: blockedspend(.; $why; "yes:"; ["shut by hand"]), s: splitoutcome([])}'
        one = {"card": "l1", "step": "landed", "reason": "", "x": {"log": []}, "metrics": {"usdKnown": 2, "unpriced": 0}}
        for cs in ([], [one]):
            with self.subTest(cards=len(cs)):
                want = snapfix.jq(prog, cs, "--argjson", "why", json.dumps(snapfix.BWHY))
                py = {"b": metrics.blockedspend(cs, snapfix.BWHY, "yes:", ["shut by hand"]), "s": metrics.splitoutcome([])}
                self.assertEqual(enc(py), want)

    def test_byorigin_splits_a_step_crossing_the_24h_cutoff_as_jq(self):
        """Self-heals entry h35510f9bb869. Bug caught: charging a priced step's full cost to its origin in its end hour
        over-counted h24.byOrigin when the step crossed the start of the 24-hour window (c24 = h0 - 82800). Here a $10
        step runs 20 minutes before c24 and 30 minutes after (50 minutes total): h24.byOrigin gets $6, d7.byOrigin $10,
        in both timerates.rates() and jq/metrics.jq's rates()."""
        now = calendar.timegm((2026, 11, 14, 12, 0, 0))
        c24 = timerates.hstart(now) - 82800
        end = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(c24 + 1800))
        card = {"card": "c1", "issue": 1, "result": "ok", "x": {"log": [], "origin": "github-issue"},
                "steps": [{"step": "build", "sec": 3000, "usd": 10, "time": end}]}
        py = timerates.rates([card], {}, [], [], 60, [], now, now - 604800, now - 1209600, {}, {}, None)
        prog = snapfix.source("jq/metrics.jq") + "\n.now as $n | rates(.cs; {}; []; []; 60; [];" \
            " $n; $n - 604800; $n - 1209600; {}; {}; null)" \
            " | [[.h24.usd, .h24.byOrigin[\"github-issue\"].usd], [.d7.usd, .d7.byOrigin[\"github-issue\"].usd]]"
        want = json.loads(snapfix.jq(prog, {"now": now, "cs": [card]}))
        got = [[py["h24"]["usd"], py["h24"]["byOrigin"]["github-issue"]["usd"]],
               [py["d7"]["usd"], py["d7"]["byOrigin"]["github-issue"]["usd"]]]
        self.assertEqual(want, [[6, 6], [10, 10]], "jq/metrics.jq rates() on a step crossing the 24-hour cutoff")
        self.assertEqual(got, want, "timerates.rates() on a step crossing the 24-hour cutoff")

    def test_bwhy_of_another_shape_refused(self):
        """Bug caught: a bwhy key not of blockwhy()'s one shape (a key missing, a list where a text is, a text "")
        was taken, and blockcat() then sorted every block wrong (a "" in gone matches every reason) with no word of why,
        where the snapshot must refuse the call and name the arg."""
        base = [a for a in snapfix.snapargs("/nonexistent/main", "/nonexistent", {"fd": 7, "tam": 1, "tdx": 1, "tdl": 1}) if not a.startswith("bwhy=")]
        ok = snapfix.BWHY
        for bad in ({k: v for k, v in ok.items() if k != "asks"}, {**ok, "stall": ["stalled twice at "]}, {**ok, "gone": [""]},
                    {**ok, "ownshut": ""}, {**ok, "more": "x"}, [], "text"):
            arg = f"bwhy={json.dumps(bad)}"
            with self.subTest(arg=arg), self.assertRaisesRegex(facts.Refused, "^pylib.snapshot: bwhy is not .*: bwhy="):
                facts.parse([*base, arg])
        self.assertEqual(facts.parse([*base, f"bwhy={json.dumps(ok)}"])["bwhy"], ok)
        with self.assertRaisesRegex(facts.Refused, "needed: bwhy$"):
            facts.parse(base)

    def test_healsdefault_of_another_shape_refused(self):
        """Bug caught: a healsdefault fact not of defaults.heals' one shape (a step missing, one more, a model that is no
        text or is "") was taken, and the Board named a default model of a Self-heals step that the engine does not run
        on, where the snapshot must refuse the call and name the arg."""
        base = snapfix.snapargs("/nonexistent/main", "/nonexistent", {"fd": 7, "tam": 1, "tdx": 1, "tdl": 1})
        ok = {k: f"m-{k}" for k in facts.HEALSSTEPS}
        for bad in ({k: v for k, v in ok.items() if k != "fix.second"}, {**ok, "check.third": "m"}, {**ok, "fix.judge": ""}, {**ok, "fix.judge": 1}, []):
            arg = f"healsdefault={json.dumps(bad)}"
            with self.subTest(arg=arg), self.assertRaisesRegex(facts.Refused, "^pylib.snapshot: healsdefault is not .*: healsdefault="):
                facts.parse([*base, arg])
        self.assertEqual(facts.parse([*base, f"healsdefault={json.dumps(ok)}"])["healsdefault"], ok)

    def test_healsfix_facts_of_another_shape_refused(self):
        """Bug caught: a healsfixre that is empty (it would take every finding) or no pattern, or a healsfixest that is
        no number of usd, was taken, and the Board's Fix comments offered entries or a price that `heals fix` does not
        take; the snapshot must refuse the call and name the arg."""
        base = snapfix.snapargs("/nonexistent/main", "/nonexistent", {"fd": 7, "tam": 1, "tdx": 1, "tdl": 1})
        for arg in ("healsfixre=", "healsfixre=comment|(", "healsfixest=", "healsfixest=x", "healsfixest=-1", "healsfixest=0.1 "):
            with self.subTest(arg=arg), self.assertRaisesRegex(facts.Refused, f"^pylib.snapshot: {arg.split('=')[0]} is not .*: {re.escape(arg)}$"):
                facts.parse([*base, arg])
        got = facts.parse([*base, "healsfixre=comment|doc says", "healsfixest=0.10"])
        self.assertEqual((got["healsfixre"], got["healsfixest"]), ("comment|doc says", 0.10))

    def test_quiet_of_another_value_refused(self):
        """Bug caught: a quiet fact (snapkeep's caller's stderr is /dev/null) of any value but 1 or empty was taken,
        and records.qsay() read it as not quiet with no word of why; the snapshot refuses the call and names the arg."""
        base = snapfix.snapargs("/nonexistent/main", "/nonexistent", {"fd": 7, "tam": 1, "tdx": 1, "tdl": 1})
        for bad in ("yes", "0", "1 ", " 1", "11"):
            with self.subTest(arg=bad), self.assertRaisesRegex(facts.Refused, f"^pylib.snapshot: quiet is not 1 or empty: quiet={bad}$"):
                facts.parse([*base, f"quiet={bad}"])
        self.assertEqual([facts.parse([*base, f"quiet={v}"])["quiet"] for v in ("1", "")], ["1", ""])

    def test_snapdefs_reuses_metrics_runsof(self):
        """Bug caught: snapdefs.py kept its own copy of runsof() instead of importing metrics.runsof(), so a change
        to run splitting in metrics.py would make Snap.runsOf drift from metrics.py's per-card run sums."""
        self.assertIs(snapdefs.runsof, metrics.runsof)


if __name__ == "__main__":
    unittest.main()
