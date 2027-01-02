# SPDX-License-Identifier: Apache-2.0
"""What the snapshot adds to its record before it prints it (pylib/snapshot/snaptail.py, declined.py, heals.py), each
against the values the bash snapshot gave on the same fixture: the Declined part, reviewerRates, the self-heals
part, moved.json's sight, HISTORY's sum and the cuts of the lists; and the parts read
from the pack, the since of each column's issue and the lanes' keys. Run by conveyor/unit/unit.sh when a module named
below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_tail.py."""
# unit: conveyor/pylib/snapshot/snaptail.py
# unit: conveyor/pylib/snapshot/declined.py
# unit: conveyor/pylib/snapshot/heals.py
import fcntl
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from typing import Any
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snaptail = importlib.import_module("pylib.snapshot.snaptail")
declined = importlib.import_module("pylib.snapshot.declined")
heals = importlib.import_module("pylib.snapshot.heals")
facts = importlib.import_module("pylib.snapshot.facts")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc = importlib.import_module("pylib.snapshot.jqv").enc

NOW = snapfix.NOW
T = "2026-11-10T12:00:00Z"


class F:
    """The facts the tail reads: the state folder, the clock, the lists' cuts and the pack (pack: field -> value)."""

    healsdefault = None  # the fact healsdefault left out, unless a case gives it
    # The facts healsfixre and healsfixest as snapfacts() (lib/snapshot.sh) gives them, unless a case leaves them out.
    healsfixre, healsfixest = "comment|header says|doc says|docs say|describes", 0.10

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
    def test_late_review_changes_declined_component(self):
        # A late review must invalidate an old finding even though the declined file did not change.
        f = F("/x", clock=lambda: NOW + 8 * 86400)
        base = declined.declined(f, DL, [], OLD, ARCH, parsed=[])
        late = declined.declined(f, DL, REC, OLD, ARCH, parsed=[])
        self.assertNotEqual(base["version"], late["version"])
        self.assertNotEqual(base["rest"], late["rest"])

    def test_declined(self):
        """Bug caught: the Python snapshot has no Declined part, or reads it otherwise: a judge's line must carry the
        round and numbered findings of the review it was declined in (the archive's reviews count, a finding with no
        number gives null), a main-red card's line its name, and dismissed or old lines go to rest. The value is the
        one the bash snapshot's Declined jq (lib/snapshot.sh) gave, with review added: the time of the review the
        judge declined it in, without which the Board's "Reviewed lines" fold of a declined finding could not show."""
        got = declined.declined(F("/nonexistent"), DL, REC, OLD, ARCH)
        judge = {"by": "judge"}
        self.assertEqual(got, {
            "shown": [{"card": "c9", "finding": "F9", **judge, "time": "2026-11-10T08:00:00Z", "round": 1, "findings": [{"n": 1, "finding": "F9"}],
                       "review": "2026-10-01T00:00:00Z"},
                      {"card": "c2", "finding": "other", **judge, "time": "2026-11-10T07:00:00Z", "round": None, "findings": None,
                       "review": "2026-11-10T06:00:00Z"},
                      {"card": "c1", "finding": "F1  bad\nthing", **judge, "kind": "nit", "time": "2026-11-10T05:00:00Z",
                       "was": [{"by": "judge", "kind": "harm", "time": "2026-11-10T01:00:00Z"}, 3], "round": 1,
                       "findings": [{"n": 1, "finding": "F0"}, {"n": 2, "finding": "F1 bad thing"}], "review": "2026-11-10T03:00:00Z"}],
            "rest": [{"card": "c1", "finding": "F2 x", "by": "owner", "kind": "harm", "time": "2026-11-10T02:00:00Z", "dismissed": "2026-11-10T02:00:00Z"},
                     {"card": "r1", "finding": "red", "by": "owner", "time": "2026-11-01T00:00:00Z", "name": "Main is red (abcdef012345)"},
                     {"card": "c2", "finding": 7}]})

    def test_a_line_that_does_not_read(self):
        """Bug caught: a declined list with a line that is not JSON gives part of the list in place of none, as the
        bash snapshot's jq stopped on it."""
        bad = [*DL[:2], "{bad"]
        self.assertEqual(declined.declined(F("/x"), bad, REC, OLD, ARCH), {"shown": [], "rest": []})
        self.assertEqual(declined.declined(F("/x"), [], [], [], []), {"shown": [], "rest": []})

    def test_reviewer_rates(self):
        """Bug caught: reviewerRates is left out, or counted otherwise: a declined finding takes the kind its declined
        line held at the review's time (its was, before a later ruling), self-heals findings count as accepted or
        outside, reviews older than 30 days, with no model or whose judge ruled nothing are not counted, and a
        declined list cut by a bad line is read up to it. The values are the ones the bash reviewerrates()
        (lib/snapshot.sh) gave."""
        dl = [*DL, "{bad", lines({"card": "c2", "finding": "other", "by": "judge", "kind": "late", "time": "2026-11-10T01:00:00Z"})[0]]
        got = declined.reviewerrates(F("/x"), dl, [*REC, *OLD])
        self.assertEqual(enc(got), '[{"key":"m1/high","model":"m1","effort":"high","reviews":2,"accepted":2,"declined":2,"outside":2,'
                                   '"byKind":{"harm":1,"none":1},"findings":6,"declinedPct":33},{"key":"m2/","model":"m2","effort":null,'
                                   '"reviews":1,"accepted":2,"declined":0,"outside":0,"byKind":{},"findings":2,"declinedPct":0}]')
        self.assertEqual(declined.reviewerrates(F("/x"), [], [{"step": "review", "model": "m", "time": T, "judge": "x"}]), [])
        self.assertIsNone(declined.reviewerrates(F("/x"), [], [{"step": "review", "model": "m", "time": T, "judge": {"accepted": [], "declined": ["s"]}}]))

    def test_reviewer_rates_two_models(self):
        """Bug caught: nothing added up the judge's rulings by reviewer, so no one could see which reviewer model's
        findings the judge declines most. Two reviewer models: each gets its own reviews, findings, accepted, declined,
        outside, declined share and declined kinds. The kind is the judge's ruling that the declined list's line for
        the card and finding (matched with the finding's spaces made one) held at the review's time, else the judge
        line's own, else "none"; a line of the list that the judge did not write gives no kind. Not counted: a review
        older than 30 days, one whose judge failed, one with no model, and a line that is no review. Bug caught too:
        the findings the judge sent to the self-heals list or the docs list (judge.selfheals) were dropped, so c2's two
        (one accepted, one OUTSIDE) were in no count; and a ruling made after the review (c1's z, ruled again as claim
        wrong at 12:00) replaced the kind the review was counted with (cannot happen, kept in was)."""
        def rev(card, t, model, effort, judge):
            return {"card": card, "issue": int(card[1:]), "step": "review", "time": f"2026-{t}Z", "model": model, "effort": effort, "judge": judge}
        op, gx = "claude-opus-5-5", "gpt-5.5-codex"
        recs = [{"card": "c1", "issue": 1, "step": "picked", "time": "2026-11-30T09:00:00Z", "model": op},
                rev("c1", "11-30T10:00:00", op, "high", {"model": "gpt-5.5", "accepted": [{"n": 1, "finding": "[P1] a.sh:1 x"}],
                    "declined": [{"n": 2, "finding": "[P2] a.sh:2 y", "reason": "claim wrong: no", "kind": "claim wrong"},
                                 {"n": 3, "finding": "[P3]  a.sh:3   z", "reason": "rare case: rare", "kind": "rare case"}],
                    "outside": [{"n": 4, "finding": "[P2] b.sh:1 old"}]}),
                rev("c2", "11-29T10:00:00", op, "high", {"accepted": [{"n": 1, "finding": "[P1] c.sh:1 a"}, {"n": 2, "finding": "[P2] c.sh:2 b"}],
                    "declined": [], "selfheals": [{"n": 3, "finding": "[P3] c.sh:3 h", "effect": "self-heals"},
                                                  {"n": 4, "finding": "[P3] c.sh:4 d", "effect": "docs drift", "outside": True}]}),
                rev("c3", "11-28T10:00:00", gx, "xhigh", {"accepted": [], "declined": [{"n": 1, "finding": "[P2] d.sh:1 w", "reason": "no reason kind"}],
                                                          "outside": []}),
                rev("c4", "10-01T10:00:00", op, "high", {"accepted": [{"n": 1, "finding": "[P1] e.sh:1 old"}], "declined": []}),
                rev("c5", "11-30T11:00:00", gx, "xhigh", {"failed": "the judge call failed"}),
                {k: v for k, v in rev("c6", "11-30T11:00:00", op, "", {"accepted": [{"n": 1, "finding": "[P1] f.sh:1 q"}], "declined": []}).items()
                 if k not in ("model", "effort")}]
        dl = lines({"id": "a", "time": "2026-11-30T09:59:59Z", "card": "c1", "issue": 1, "finding": "[P3] a.sh:3 z", "by": "judge",
                    "why": "claim wrong: ruled again", "kind": "claim wrong", "repo": "r", "ruled": "2026-11-30T12:00:00Z",
                    "was": [{"time": "2026-11-30T09:59:59Z", "by": "judge", "why": "cannot happen: guarded", "kind": "cannot happen"}]},
                   {"id": "b", "time": "2026-11-28T10:00:01Z", "card": "c3", "issue": 3, "finding": "[P2] d.sh:1 w", "by": "code", "why": "fixed: x",
                    "kind": "fixed", "repo": "r"})
        dec1 = F("/x", clock=lambda: 1796083200)  # 2026-12-01T00:00:00Z
        self.assertEqual(enc(declined.reviewerrates(dec1, dl, recs)),
                         '[{"key":"claude-opus-5-5/high","model":"claude-opus-5-5","effort":"high","reviews":2,"accepted":4,"declined":2,"outside":2,'
                         '"byKind":{"claim wrong":1,"cannot happen":1},"findings":8,"declinedPct":25},{"key":"gpt-5.5-codex/xhigh",'
                         '"model":"gpt-5.5-codex","effort":"xhigh","reviews":1,"accepted":0,"declined":1,"outside":0,"byKind":{"none":1},'
                         '"findings":1,"declinedPct":100}]')
        # With no judged review the part is an empty list (none yet), never null (unknown); with no declined list the
        # kinds are the judge's lines' own.
        self.assertEqual(declined.reviewerrates(dec1, [], []), [])
        one = [{"card": "c1", "step": "review", "time": "2026-11-30T10:00:00Z", "model": "m",
                "judge": {"accepted": [], "declined": [{"finding": "f", "kind": "cannot happen"}]}}]
        self.assertEqual([(r["key"], r["byKind"]) for r in declined.reviewerrates(dec1, [], one)], [("m/", {"cannot happen": 1})])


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


def fresh(at=None):
    """The sight of SIGHT at T as moved() gives it: each column's entry seen now, dated at (each key's, else now)."""
    return {k: {"col": v["col"], "other": v["other"], "by": v["by"], "seen": T, "at": (at or {}).get(k, T)} for k, v in SIGHT.items()}


class Moved(unittest.TestCase):
    def run_moved(self, moved, control):
        """The sight and moved.json of a state folder holding moved.json (None: no file) and the control record."""
        with tempfile.TemporaryDirectory() as st:
            if moved is not None:
                write(os.path.join(st, "moved.json"), moved)
            write(os.path.join(st, "control.json"), control)
            sight = snaptail.moved(F(st), SIGHT, T)
            return sight, read(os.path.join(st, "moved.json"))

    def test_sight(self):
        """Bug caught: the Python snapshot writes no moved.json, or dates the columns otherwise: a release a rule or
        something besides the owner's hold kept in Held keeps its time (dep: its dependencies do not count), one
        released and seen in Queue came there when it left, an alone hold the record no longer has leaves its entry as
        it was, a newer entry is kept and an old one of a closed issue dropped. The values are the ones the bash
        movedsaw() (lib/control.sh) gave."""
        sight, moved = self.run_moved(json.dumps(MOVED), json.dumps({"held": [1]}))
        want = fresh({"3": "2026-11-05T00:00:00Z", "4": "2026-11-03T00:00:00Z", "5": "2026-11-03T00:00:00Z", "9": "2026-11-04T00:00:00Z"})
        self.assertEqual(sight, want)
        self.assertEqual(json.loads(moved), {**want, "2": MOVED["2"], "7": MOVED["7"]})

    def test_owned_stays_while_the_issue_stays_in_held(self):
        """Bug caught (#3233, review E5): the snapshot wrote each entry anew and dropped owned, the owner's last hold of
        an issue held already (movedhold()), so the Foreman's released-but-held check refused again on the owner's
        hold after the next snapshot. An issue seen out of Held (#3, in Queue) loses it; the sight never shows it."""
        was = {k: {"col": "held", "at": "2026-11-01T00:00:00Z", "owned": "2026-11-02T00:00:00Z", "seen": "2026-11-02T00:00:00Z"}
               for k in ("1", "3")}
        sight, kept = self.run_moved(json.dumps(was), json.dumps({"held": [1]}))
        want = fresh({"1": "2026-11-01T00:00:00Z"})
        self.assertEqual(sight, want)
        # #2, an alone hold the record no longer has, with no entry, is not written (test_sight).
        self.assertEqual(json.loads(kept), {**{k: v for k, v in want.items() if k != "2"}, "1": {**want["1"], "owned": "2026-11-02T00:00:00Z"}})

    def test_unreadable_files(self):
        """Bug caught: a moved.json or control record that does not read stops the sight, or an entry that is not an
        object is written over: none reads as {}, a control record that does not read keeps no hold out, and a
        moved.json entry that does not read leaves moved.json as it was and no since (as the bash movedsaw() did)."""
        for moved, control in ((None, ""), ("[1]", "{")):
            sight, kept = self.run_moved(moved, control)
            self.assertEqual((sight, json.loads(kept)), (fresh(), fresh()), (moved, control))
        self.assertEqual(self.run_moved('{"5": 3}', "{}"), (None, '{"5": 3}'))


AREAMAP = {"paths": {"src/": "area:core", "README.md": "area:docs"}, "other": "area:misc"}
TESTMAP = {"sources": {"src/a.py": ["tests/test_a.py"]}, "shared": ["src/b.py"]}


class Heals(unittest.TestCase):
    def test_selfheals(self):
        """Bug caught: the Python snapshot has no selfheals, or points an entry elsewhere than healspos(): the first
        file:line of the finding wins, a path in a card's worktree reads as the repository's, a path out of it or
        with .. is none, a line is given only for a file the map names; batched entries are left out, the newest
        first, and a list cut by a bad line is read up to it. Issue 3139: each list's batched gives the card that holds
        each batched entry by its id, so the Board's batch sheet can count the cards a filing with no answer filed. Each entry of both lists has its way of healing as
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
                  {"id": "hb", "time": "2026-11-10T04:00:00Z", "batched": "x", "finding": "src/a.py:1"},
                  {"time": "2026-11-10T05:00:00Z", "finding": "plain words hooks/x.ts here"},
                  {"time": "2026-11-10T06:00:00Z", "finding": "../etc/passwd:1 or /etc/x.py:2"}, {"time": "2026-11-10T07:00:00Z", "finding": 42},
                  {"time": "2026-11-10T08:00:00Z", "finding": "f", "expired": {"time": "x", "why": "harm", "filed": 100202}}]
            write(os.path.join(st, "selfheals.jsonl"), "".join(json.dumps(e) + "\n" for e in es) + "{bad\n" + json.dumps(es[0]) + "\n")
            write(os.path.join(st, "docsdrift.jsonl"), '{"time":"b","area":"d","why":"fix the guide later"}\n{"time":"a","area":"d"}\n'
                  '{"id":"d1","time":"c","batched":100300}\n7\n')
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
            with mock.patch.object(heals, "areamap", lambda f: AREAMAP), mock.patch.object(heals, "healsmap", lambda f: TESTMAP):
                got = heals.healssnap(F(st), recs, ended)
        # The value the bash healssnap() (lib/snapshot.sh) gave: the newest first, each with its file, line, tests and heal.
        none = {"file": None, "line": None, "tests": [], "heal": None}
        self.assertEqual(got, {
            "entries": [{**es[7], "expired": {**es[7]["expired"], "ended": False, "state": "no record"}, **none}, {**es[6], **none}, {**es[5], **none},
                        {**es[4], **none, "file": "hooks/x.ts"}, {**es[2], **none, "file": "src/b.py", "line": 9},
                        {**es[1], "heal": "again", "file": "src/c.py", "line": None, "tests": []},
                        {**es[0], "file": "src/a.py", "line": 12, "tests": ["tests/test_a.py"]}],
            "areas": [{"area": None, "count": 4}, {"area": "area:core", "count": 2}, {"area": "area:docs", "count": 1}], "batched": {"hb": "x"},
            "docs": {"entries": [{"time": "b", "area": "d", "why": "fix the guide later", "heal": "wait"}, {"time": "a", "area": "d", "heal": None}],
                     "areas": [{"area": "d", "count": 2}], "batched": {"d1": 100300}},
            "dropped": [{"dropped": {"time": "f", "why": "harm", "filed": 100203, "ended": True, "state": "closed"}},
                        {"dropped": {"time": "e", "why": "harm", "ended": False, "state": "no record"}},
                        {"dropped": {"time": "d", "why": "harm", "filed": "t-1", "ended": True, "state": "closed"}},
                        {"dropped": {"time": "c", "why": "harm", "filed": 100201, "ended": True, "state": "landed"}},{"dropped": {"time": "b"}}, {"dropped": {"time": "a"}}, {}],
            "droppedTotal": 6,
            "droppedByReason": {"harm": 4},
            "sorted": {"time": "t", "ended": "e", "items": 2, "moved": 1, "failed": "why"}, "check": None, "fix": None,
            "fixable": {"ids": [], "estimate": 0.10}, "stepModels": None,
            "patternScan": {"running": None, "latest": None, "watermarkSha": None, "commitsSinceWatermark": None,
                            "lastScanId": None, "lastScanAt": None, "patterns": [], "tracked": []},
            **{key: {"run": None, "coverage": None, "open": [], "dismissed": [], "filed": [],
                     "unjudged": [], "watermarkHeld": False, "expectedPairs": None, "decidedPairs": None,
                     "filedCounts": {"Filed": 0, "Landed": 0, "Verified": 0, "Still present": 0, "Could not verify": 0},
                     "priorities": heals.auditprio.load_priorities(required=heals.AUDITS.values())[key]}
               for key in ("ssot", "fallbacks", "guards", "deadcode", "contracts", "leaks", "concurrency")},
            "perf": {"run": None, "coverage": None, "open": [], "dismissed": [], "filed": [],
                     "unjudged": [], "watermarkHeld": False, "expectedPairs": None, "decidedPairs": None,
                     "filedCounts": {"Filed": 0, "Landed": 0, "Verified": 0, "Still present": 0, "Could not verify": 0},
                     "priorities": heals.auditprio.load_priorities(required=heals.AUDITS.values())["perf"],
                     "resourceCounts": {"CPU": 0, "RAM": 0, "Disk I/O": 0, "Responsiveness": 0},
                     "signalCounts": {"hot": 0, "stale": 0, "disputed": 0}},
            "security": {"run": None, "coverage": None, "open": [], "dismissed": [], "filed": [],
                         "unjudged": [], "watermarkHeld": False, "expectedPairs": None, "decidedPairs": None,
                         "filedCounts": {"Filed": 0, "Landed": 0, "Verified": 0, "Still present": 0, "Could not verify": 0},
                         "priorities": heals.auditprio.load_priorities(required=heals.AUDITS.values())["security"],
                         "repoVisibility": "public"}})

    def test_dropped_bound(self):
        """Bug caught (#3820): healssnap() returned all of healsdropped.jsonl unbounded, bloating live snapshots
        past 25 MB, dropped 30d harm marks (including re-listed expired harm marks, matching harmMark()) or latest
        fix-run rows when capping, dropped fixed-by-batch {id: filed} entries from selfheals.batched (breaking
        clusterState()), or misreported droppedTotal."""
        import time

        def iso(ts):
            return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts))
        rid, other = "abcdef012345", "000000000000"
        with tempfile.TemporaryDirectory() as st:
            write(os.path.join(st, "selfheals.jsonl"), json.dumps({
                "id": "batch-fixed-live", "time": iso(NOW - 10 * 86400), "batched": "c-batch-live", "finding": "f",
            }) + "\n")
            write(os.path.join(st, "healsfix.json"), json.dumps({"id": rid, "state": "done"}))
            # 250 regular dropped entries, newest at NOW - 1..250 minutes (outside 30d harm/fix rules).
            rows = [{"id": f"r{i:03d}", "dropped": {"time": iso(NOW - (i + 1) * 60), "why": "expired"}} for i in range(250)]
            # Older than the newest 200 regular entries, exercised against every keep/drop boundary:
            rows += [
                {"id": "harm-5d", "dropped": {"time": iso(NOW - 5 * 86400), "why": "harm", "filed": 100201}},
                {"id": "harm-30d", "dropped": {"time": iso(NOW - 30 * 86400), "why": "harm"}},
                {"id": "harm-30d-old", "dropped": {"time": iso(NOW - 30 * 86400 - 1), "why": "harm"}},
                {"id": "harm-bad-time", "dropped": {"time": "not-a-date", "why": "harm"}},
                {"id": "expired-harm-10d", "dropped": {"time": iso(NOW - 45 * 86400), "why": "expired"},
                 "expired": {"time": iso(NOW - 10 * 86400), "why": "harm", "filed": 100201}},
                {"id": "harm-old-then-expired-harm", "dropped": {"time": iso(NOW - 45 * 86400), "why": "harm"},
                 "expired": {"time": iso(NOW - 10 * 86400), "why": "harm"}},
                {"id": "fix-latest", "dropped": {"time": iso(NOW - 45 * 86400), "why": "fixed"}, "fix": {"run": rid, "result": "fixed"}},
                {"id": "fix-other", "dropped": {"time": iso(NOW - 45 * 86400), "why": "fixed"}, "fix": {"run": other, "result": "fixed"}},
                {"id": "both-harm-fix", "dropped": {"time": iso(NOW - 6 * 86400), "why": "harm"}, "fix": {"run": rid, "result": "fixed"}},
                {"id": "batch-fixed-old", "dropped": {"time": iso(NOW - 45 * 86400), "why": "fixed", "batch": "c-batch-old", "filed": "c-batch-old"}},
                {"id": "batch-fixed-live", "dropped": {"time": iso(NOW - 45 * 86400), "why": "fixed", "batch": "c-batch-old", "filed": "c-batch-old"}},
                {"id": "fixed-not-batch", "dropped": {"time": iso(NOW - 45 * 86400), "why": "fixed", "batch": False, "filed": None}},
                {"id": "fixed-no-filed", "dropped": {"time": iso(NOW - 45 * 86400), "why": "fixed", "batch": "c-batch-old"}},
                {"id": "batch-fixed-dup", "dropped": {"time": iso(NOW - 50 * 86400), "why": "fixed", "batch": "c-batch-older", "filed": "c-batch-older"}},
                {"id": "batch-fixed-dup", "dropped": {"time": iso(NOW - 40 * 86400), "why": "fixed", "batch": "c-batch-newer", "filed": "c-batch-newer"}},
                {},  # malformed line without dropped object: must not count in droppedTotal
            ]
            write(os.path.join(st, "healsdropped.jsonl"), "".join(json.dumps(r) + "\n" for r in rows))
            recs = [json.dumps({"card": "c1", "issue": 100201, "step": s}) for s in ("picked", "landed")]
            with mock.patch.object(heals, "areamap", lambda f: None), mock.patch.object(heals, "healsmap", lambda f: None):
                got = heals.healssnap(F(st), recs)
        ids = [x.get("id") for x in got["dropped"]]
        self.assertEqual(got["droppedTotal"], 265)
        # Counting only loaded rows hid older fixes from the reason chips.
        self.assertEqual(got["droppedByReason"], {"expired": 251, "harm": 6, "fixed": 8})
        self.assertEqual(len(got["dropped"]), 205)  # 200 newest regular + harm-5d + harm-30d + expired-harm-10d + fix-latest + both-harm-fix
        for must_keep in ("r000", "r199", "harm-5d", "harm-30d", "expired-harm-10d", "fix-latest", "both-harm-fix"):
            self.assertIn(must_keep, ids)
        for must_drop in ("r200", "r249", "harm-30d-old", "harm-bad-time", "harm-old-then-expired-harm", "fix-other",
                          "batch-fixed-old", "fixed-not-batch", "fixed-no-filed", None):
            self.assertNotIn(must_drop, ids)
        self.assertEqual(got["batched"], {
            "batch-fixed-old": "c-batch-old",
            "batch-fixed-live": "c-batch-live",
            "batch-fixed-dup": "c-batch-newer",
        })
        times = [x["dropped"]["time"] for x in got["dropped"]]
        self.assertEqual(times, sorted(times, reverse=True))
        harm_5d = next(x for x in got["dropped"] if x.get("id") == "harm-5d")
        self.assertEqual((harm_5d["dropped"]["ended"], harm_5d["dropped"]["state"]), (True, "landed"))
        exp_harm = next(x for x in got["dropped"] if x.get("id") == "expired-harm-10d")
        self.assertEqual((exp_harm["expired"]["ended"], exp_harm["expired"]["state"]), (True, "landed"))

    def test_audits_share_one_scan_and_bound_each_store(self):
        """Catch repeated action reads, cross-audit card joins and unbounded findings or run previews."""
        with tempfile.TemporaryDirectory() as st:
            acts = os.path.join(st, "testactions")
            audits = (("ssot", "ssot-audit", "canonical", "copy"),
                      ("fallbacks", "fallback-audit", "site", "caller"),
                      ("guards", "guard-audit", "guard", "conflict"),
                      ("deadcode", "deadcode-audit", "site", "caller"),
                      ("contracts", "contract-audit", "producer", "consumer"),
                      ("security", "security-audit", "site", "context"),
                      ("leaks", "leak-audit", "acquire", "lifecycle"),
                      ("concurrency", "concurrency-audit", "site", "contender"),
                      ("perf", "perf-audit", "site", "context"))
            body = "b" * 3001
            quote = "q" * 1024
            for n, (folder, action, left, right) in enumerate(audits, 1):
                root = os.path.join(acts, folder)
                os.makedirs(root)
                rid = f"{n:012x}"
                cards = [{"n": i, "pairId": str(i)} for i in range(1, 201)]
                cards[0]["body"] = body
                cards.append({"n": 201, "pairId": "opaque", "body": body})
                write(os.path.join(acts, rid + ".json"), json.dumps({
                    "action": action, "id": rid, "state": "running", "pid": os.getpid(), "cards": cards,
                    "skipped": [{"line": i} for i in range(201)], "filed": {str(i): "ref" for i in range(201)}}))
                write(os.path.join(root, rid + ".facts"), json.dumps({"scannedFiles": n}))
                findings = [{"pairId": "opaque", "scanId": rid, "status": "Open", "writtenAt": T,
                             left: {"quote": quote}, right: {"quote": quote + "x"}, "card": {"body": body},
                             "measured": {"state": "hot", "text": "1 s", "freshUntil": "2026-11-10T11:59:59Z"}}]
                # Filing an old finding must move it ahead of the filed cap.
                findings.append({"pairId": "just-filed", "status": "Filed", "writtenAt": "2026-09-01T00:00:00Z",
                                 "filedAt": T})
                findings.extend({"pairId": status + str(i), "status": status, "writtenAt": "2026-10-01T00:00:00Z"}
                                for status, count in (("Open", 200), ("Dismissed", 101), ("Verified", 100))
                                for i in range(count))
                write(os.path.join(root, "findings.json"), json.dumps({"findings": findings}))
            with mock.patch.object(heals, "actrecords", wraps=heals.actrecords) as scan:
                snap = heals.healssnap(F(st))
            scan.assert_called_once_with(acts)
            for n, (folder, _, left, right) in enumerate(audits, 1):
                part = snap[folder]
                run = part["run"]
                self.assertEqual(run["coverage"]["scannedFiles"], n)
                self.assertEqual(run["cards"][0]["body"], body[:2999] + "…")
                self.assertTrue(run["cards"][0]["bodyCut"])
                self.assertEqual(part["filed"][0]["pairId"], "just-filed")
                for key in ("cards", "skipped", "filed"):
                    self.assertEqual((len(run[key]), run[key + "Total"]), (200, 201))
                for key, cap in (("open", 200), ("dismissed", 100), ("filed", 100)):
                    self.assertEqual((len(part[key]), part[key + "Total"]), (cap, cap + 1))
                first = part["open"][0]
                self.assertEqual((first["pairId"], first["cardN"]), ("opaque", 201))
                # The snapshot's clock, one second later, makes the cost stale. Only perf reads it.
                self.assertEqual(first.get("profileState"), "stale" if folder == "perf" else None)
                self.assertEqual(first[left]["quote"], quote)
                self.assertEqual(first[right]["quote"], quote[:-1] + "…")
                self.assertEqual(first["card"]["body"], body[:2999] + "…")
                self.assertTrue(first["card"]["bodyCut"])

    def test_audit_preview_caps_every_span_quote(self):
        """Bug caught: _audit_preview() left non-SSOT span quotes (site/caller, guard/conflict, arbitrary spans) uncapped."""
        exact = "q" * 1024
        long = "x" * 1025
        capped = long[:1023] + "…"
        item = {
            "pairId": "p1",
            "status": "Open",
            "quote": long,
            "tags": ["a"],
            "empty": None,
            "canonical": {"path": "a.py", "symbol": "f", "quote": exact},
            "copy": {"path": "b.py", "quote": long},
            "site": {"path": "c.py", "quote": long},
            "caller": {"path": "d.py", "quote": "short"},
            "guard": {"path": "e.py", "quote": long},
            "conflict": {"path": "f.py", "quote": long},
            "extraSpan": {"path": "g.py", "line": 7, "quote": long},
            "nonStrQuote": {"quote": 42},
            "meta": {"note": "keep"},
        }
        got = heals._audit_preview(item)
        self.assertEqual(got["quote"], capped)
        self.assertEqual(got["canonical"], {"path": "a.py", "symbol": "f", "quote": exact})
        self.assertEqual(got["copy"], {"path": "b.py", "quote": capped})
        self.assertEqual(got["site"], {"path": "c.py", "quote": capped})
        self.assertEqual(got["caller"], {"path": "d.py", "quote": "short"})
        self.assertEqual(got["guard"], {"path": "e.py", "quote": capped})
        self.assertEqual(got["conflict"], {"path": "f.py", "quote": capped})
        self.assertEqual(got["extraSpan"], {"path": "g.py", "line": 7, "quote": capped})
        self.assertEqual(got["nonStrQuote"], {"quote": 42})
        self.assertEqual((got["pairId"], got["status"], got["tags"], got["empty"], got["meta"]),
                         ("p1", "Open", ["a"], None, {"note": "keep"}))
        self.assertNotIn("bodyCut", got)

    def test_ssot_wave_progress(self):
        """Bug caught (#3690): selfheals.ssot.run dropped multi-wave batch/batches integers or leaked non-integer
        batch/batches values, or dropped optional handledGroups/batchCount coverage counts from the manifest."""
        with tempfile.TemporaryDirectory() as st:
            ta = os.path.join(st, "testactions")
            os.makedirs(os.path.join(ta, "ssot"), exist_ok=True)
            live = {"id": "abcdef012345", "action": "ssot-audit", "state": "running", "start": T,
                    "pid": os.getpid(), "batch": 2, "batches": 3}
            write(os.path.join(ta, "abcdef012345.json"), json.dumps(live))
            write(os.path.join(ta, "ssot", "abcdef012345.facts"), json.dumps({
                "scannedFiles": 20, "skipped": {}, "candidateGroupsTotal": 55,
                "handledGroups": 10, "includedGroups": 45, "batchCount": 2,
                "truncated": False, "truncationReason": None,
            }))
            got = heals.healssnap(F(st))["ssot"]
            self.assertEqual((got["run"]["batch"], got["run"]["batches"]), (2, 3))
            self.assertEqual((got["run"]["coverage"]["handledGroups"], got["run"]["coverage"]["batchCount"]), (10, 2))
            write(os.path.join(ta, "abcdef012345.json"), json.dumps({**live, "batch": True, "batches": "3"}))
            bad = heals.healssnap(F(st))["ssot"]["run"]
            self.assertNotIn("batch", bad)
            self.assertNotIn("batches", bad)

    def test_check(self):
        """Bug caught: the snapshot did not give the last `heals check`'s record (selfheals.check) or an entry's own
        check (its line's, open and dropped alike), so the Board could not show the run or its verdicts; or a record
        that says running whose runner has ended (the machine restarted) still said running, so the Board showed a
        check running for ever, also when its pid now names another process (one whose start is not pidStarted). A
        record that is no object gives None."""
        with tempfile.TemporaryDirectory() as st:
            mark = {"run": "r1", "time": T, "sha": "abc", "verdict": "fixed-unchanged", "why": "w", "by": "second", "file": "a.sh"}
            write(os.path.join(st, "selfheals.jsonl"), json.dumps({"time": T, "finding": "f", "check": mark}) + "\n")
            write(os.path.join(st, "healsdropped.jsonl"), json.dumps({"finding": "g", "check": {"run": "r1", "time": T, "why": "x"},
                                                                      "dropped": {"time": T, "why": "fixed"}}) + "\n")
            rec = {"id": "r1", "state": "done", "sha": "abc", "counts": {"fixedDropped": 1}}
            p = subprocess.Popen(["true"])
            p.wait()  # a pid whose process has ended and been reaped: a runner gone
            got = []
            me = {**rec, "state": "running", "pid": os.getpid(), "pidStarted": heals.procs.started(os.getpid())}
            reused = {**me, "pidStarted": "Thu Jan  1 00:00:00 2026"}  # a live pid that another process holds now
            for v in (rec, me, reused, {**rec, "state": "running", "pid": p.pid}, [rec]):
                write(os.path.join(st, "healscheck.json"), json.dumps(v))
                with mock.patch.object(heals, "areamap", lambda f: None), mock.patch.object(heals, "healsmap", lambda f: None):
                    got.append(heals.healssnap(F(st)))
        self.assertEqual(([x["check"] for x in got[0]["entries"]], [x["check"] for x in got[0]["dropped"]]), ([mark], [{"run": "r1", "time": T, "why": "x"}]))
        why = "its runner ended with no record of how: the machine or the engine stopped it"
        self.assertEqual([g["check"] for g in got], [rec, me, {**reused, "state": "failed", "reason": why},
                                                     {**rec, "state": "failed", "pid": p.pid, "reason": why}, None])

    def test_check_old_names(self):
        """Bug caught: a check record written before its steps were named first and second (steps[].name, models and an
        entry's check.by of haiku and sonnet) lost its steps, its split and its reader on the Board, which reads only
        first and second; its counts must stay as they were."""
        with tempfile.TemporaryDirectory() as st:
            old = {"id": "r1", "state": "done", "sha": "abc", "usd": 0.06,
                   "steps": [{"name": "haiku", "done": 9, "of": 9}, {"name": "sonnet", "done": 4, "of": 4}, {"name": "files", "done": 2, "of": 2}],
                   "counts": {"fixedDropped": 1, "fixedUnchanged": 1, "open": 6, "unsure": 1},
                   "models": {"haiku": {"entries": 9, "usd": 0.02, "open": 5}, "sonnet": {"entries": 4, "usd": 0.04, "open": 1}}}
            mark = {"run": "r1", "time": T, "sha": "abc", "verdict": "open", "why": "w"}
            write(os.path.join(st, "selfheals.jsonl"), "".join(json.dumps({"time": T, "finding": "f", "check": {**mark, "by": b}}) + "\n" for b in ("haiku", "sonnet")))
            write(os.path.join(st, "healscheck.json"), json.dumps(old))
            with mock.patch.object(heals, "areamap", lambda f: None), mock.patch.object(heals, "healsmap", lambda f: None):
                got = heals.healssnap(F(st))
        new = {**old, "steps": [{"name": "first", "done": 9, "of": 9}, {"name": "second", "done": 4, "of": 4}, {"name": "files", "done": 2, "of": 2}],
               "models": {"first": old["models"]["haiku"], "second": old["models"]["sonnet"]}}
        self.assertEqual(got["check"], new)
        self.assertEqual(sorted(x["check"]["by"] for x in got["entries"]), ["first", "second"])

    def test_fix(self):
        """Bug caught: the snapshot did not give the last `heals fix`'s record with the lines of its run's file
        (selfheals.fix), took the lines of another run's file, read a path built from an id that is no run id, kept a
        record whose runner ended as running, or gave a record that is no object. A missing run file gives no entries;
        a line that is no object is left out."""
        with tempfile.TemporaryDirectory() as st:
            rid, other = "a1b2c3d4e5f6", "0f0f0f0f0f0f"
            e1, e2 = {"id": "h-a", "result": "fixed", "old": ["# x"], "new": ["# y"]}, {"id": "h-b", "result": "open"}
            write(os.path.join(st, f"healsfix-{rid}.jsonl"), json.dumps(e1) + "\n[1]\n" + json.dumps(e2) + "\n")
            write(os.path.join(st, f"healsfix-{other}.jsonl"), json.dumps({"id": "h-z"}) + "\n")
            rec = {"id": rid, "state": "done", "counts": {"judgeLanded": 1}}
            p = subprocess.Popen(["true"])
            p.wait()  # a pid whose process has ended: a runner gone
            got = []
            for v in (rec, {**rec, "id": "../x"}, {**rec, "id": "c0c0c0c0c0c0"}, {**rec, "state": "running", "pid": p.pid}, [rec]):
                write(os.path.join(st, "healsfix.json"), json.dumps(v))
                got.append(heals.fixpart(F(st)))
            os.remove(os.path.join(st, "healsfix.json"))
            got.append(heals.fixpart(F(st)))
        why = "its runner ended with no record of how: the machine or the engine stopped it"
        self.assertEqual(got, [{**rec, "entries": [e1, e2]}, {**rec, "id": "../x", "entries": []}, {**rec, "id": "c0c0c0c0c0c0", "entries": []},
                               {**rec, "state": "failed", "pid": p.pid, "reason": why, "entries": [e1, e2]}, None, None])

    def test_fix_old_noop_landing_marked_nothing(self):
        """Bug caught (self-heals entry h06ec9af65e04): a pre-update (#3130) no-op heals fix landing saved landed: true
        with main's tip SHA (such as an earlier run's commit) and no nothing flag, so the Board counted it as 1 commit
        on main. fixpart() marks a landing whose commit in main is not of this run as nothing: true and drops its sha,
        while keeping a real landing of this run untouched."""
        with tempfile.TemporaryDirectory() as d:
            subprocess.run(["git", "init", "-q", "-b", "main", d], check=True)
            write(os.path.join(d, "a.sh"), "# x\n")
            subprocess.run(["git", "-C", d, "add", "-A"], check=True)
            msg = "Self-heals fix bbbbbbbbbbbb: comment and doc text the judge passed\n\nConveyor card c1, branch heals-fix/bbbbbbbbbbbb/judge"
            subprocess.run(["git", "-C", d, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", msg], check=True)
            sha = subprocess.check_output(["git", "-C", d, "rev-parse", "--short", "HEAD"], text=True).strip()
            noop = {"id": "cccccccccccc", "state": "done", "landing": [{"step": "judge", "branch": "heals-fix/cccccccccccc/judge", "landed": True, "sha": sha}]}
            real = {"id": "bbbbbbbbbbbb", "state": "done", "landing": [{"step": "judge", "branch": "heals-fix/bbbbbbbbbbbb/judge", "landed": True, "sha": sha}]}
            write(os.path.join(d, "healsfix.json"), json.dumps(noop))
            got_noop = heals.fixpart(F(d, main=d))
            write(os.path.join(d, "healsfix.json"), json.dumps(real))
            got_real = heals.fixpart(F(d, main=d))
        self.assertEqual(got_noop["landing"], [{"step": "judge", "branch": "heals-fix/cccccccccccc/judge", "landed": True, "nothing": True}])
        self.assertEqual(got_real["landing"], real["landing"])

    def test_fix_kept_branch_disappears_after_prune(self):
        with tempfile.TemporaryDirectory() as d:
            rid = "123456789abc"
            ref = f"refs/heads/heals-fix/{rid}/judge"
            subprocess.run(["git", "init", "-q", "-b", "main", d], check=True)
            subprocess.run(["git", "-C", d, "-c", "user.name=t", "-c", "user.email=t@example.com",
                            "commit", "-qm", "saved", "--allow-empty"], check=True)
            subprocess.run(["git", "-C", d, "update-ref", ref, "HEAD"], check=True)
            reason = "rebase it on main first. Nothing recorded: 100644 abcdef123456 1\ta.sh\n"
            write(os.path.join(d, "healsfix.json"), json.dumps({"id": rid, "state": "done", "landing": [
                {"step": "judge", "landed": False, "reason": reason}]}))
            write(os.path.join(d, f"healsfix-{rid}.jsonl"), json.dumps({"file": "a.sh", "why": reason}) + "\n")
            got = heals.fixpart(F(d, main=d))
            self.assertTrue(got["landing"][0]["kept"])
            self.assertEqual(got["landing"][0]["changed"], ["a.sh"])
            self.assertNotIn("abcdef123456", json.dumps(got))
            subprocess.run(["git", "-C", d, "update-ref", "-d", ref], check=True)
            self.assertNotIn("kept", heals.fixpart(F(d, main=d))["landing"][0])

    def test_dead_runner_does_not_hide_a_saved_pass_without_a_landing_result(self):
        with tempfile.TemporaryDirectory() as d:
            rid = "123456789abc"
            subprocess.run(["git", "init", "-q", "-b", f"heals-fix/{rid}/retry1", d], check=True)
            subprocess.run(["git", "-C", d, "-c", "user.name=t", "-c", "user.email=t@example.com",
                            "commit", "-qm", "saved", "--allow-empty"], check=True)
            write(os.path.join(d, f"healsfix-{rid}.jsonl"), json.dumps({"step": "retry1", "result": "open"}))
            write(os.path.join(d, "healsfix.json"), json.dumps({"id": rid, "state": "running", "pid": 123, "landing": []}))
            with mock.patch.object(heals.procs, "alive", return_value=False):
                got = heals.fixpart(F(d, main=d))
            self.assertEqual(got["state"], "failed")
            self.assertEqual([x["step"] for x in got["landing"] if x.get("kept")], [got["entries"][0]["step"]])

    def test_saved_launch_without_pid_is_running_only_while_locked(self):
        with tempfile.TemporaryDirectory() as d:
            rid = "123456789abc"
            write(os.path.join(d, f"healsfix-{rid}.jsonl"), json.dumps({"step": "retry", "result": "open"}))
            with open(os.path.join(d, "healscheck.lock"), "a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                write(os.path.join(d, "healsfix.json"), json.dumps({"id": rid, "state": "running", "landing": []}))
                self.assertEqual(heals.fixpart(F(d, main=d))["state"], "running")
            self.assertEqual(heals.fixpart(F(d, main=d))["state"], "failed")

    def test_fixable(self):
        """Bug caught: the Board's Fix comments with Haiku counted an entry `heals fix` does not take (its file is not
        on main, it is no cleanup, its finding has no comment word, a batch card holds it), or priced a run at 10 cents
        an entry when the pack's heals.fix.estimate says another price. With no entry to take, git is not asked; a
        main that git cannot list gives no ids; an estimate that is no number gives none."""
        with tempfile.TemporaryDirectory() as d:
            subprocess.run(["git", "init", "-q", "-b", "main", d], check=True)
            write(os.path.join(d, "src", "a.sh"), "x\n")
            write(os.path.join(d, "src", "b.py"), "x\n")
            subprocess.run(["git", "-C", d, "add", "-A"], check=True)
            subprocess.run(["git", "-C", d, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "x"], check=True)
            write(os.path.join(d, "src", "new.js"), "x\n")  # on disk, not on main
            es = [{"id": "h-1", "time": "1", "effect": "cleanup", "finding": "src/a.sh:3 the Comment says x"},
                  {"id": "h-2", "time": "2", "effect": "cleanup", "finding": "src/b.py:9 the header says y"},
                  {"id": "h-3", "time": "3", "effect": "cleanup", "finding": "src/new.js:1 the comment says z"},
                  {"id": "h-4", "time": "4", "effect": "harm", "finding": "src/a.sh:3 the comment says x"},
                  {"id": "h-5", "time": "5", "effect": "cleanup", "finding": "src/a.sh:3 the loop is slow"},
                  {"id": "h-6", "time": "6", "effect": "cleanup", "batched": "c1", "finding": "src/a.sh:3 the comment says x"},
                  {"id": 7, "time": "7", "effect": "cleanup", "finding": "src/a.sh:3 the comment says x"}]
            got = [heals.fixable(F(d, pack=p, main=d, o={"branch": "main"}), es, None)
                   for p in ({}, {"heals.fix.estimate": 0.25}, {"heals.fix.estimate": "x"})]
            got.append(heals.fixable(F(d, main=d, o={"branch": "gone"}), es, None))
            with mock.patch.object(heals, "git", lambda *a: self.fail(f"git asked {a}")):
                got.append(heals.fixable(F(d, main=d, o={"branch": "main"}), es[3:], None))
                # A snapshot not given the facts healsfixre and healsfixest (HEALSFIXRE, HEALSFIXEST: their one source,
                # lib/control.sh) offers no entry and no price, in place of a copy of the shell's rule that can drift.
                got.append(heals.fixable(F(d, main=d, o={"branch": "main"}, healsfixre=None, healsfixest=None), es, None))
            # CLI mode used by healsfixentries() (lib/healsfix.sh) shares fixentries() and preserves file order.
            sf = os.path.join(d, "selfheals.jsonl")
            write(sf, "".join(json.dumps(x) + "\n" for x in es))
            buf, err = io.StringIO(), io.StringIO()
            with mock.patch("sys.stdout", buf), mock.patch("sys.stderr", err):
                rc = heals.main(["fixentries", sf, d, "HEAD", "null", F.healsfixre])
                bad_arg = heals.main(["fixentries", sf, d, "--bad", "null", F.healsfixre])
                write(sf, "{bad\n")
                bad_json = heals.main(["fixentries", sf, d, "HEAD", "null", F.healsfixre])
            self.assertEqual((rc, bad_arg, bad_json), (0, 2, 1))
            self.assertEqual([json.loads(ln) for ln in buf.getvalue().splitlines()],
                             [{"id": "h-1", "file": "src/a.sh", "finding": "src/a.sh:3 the Comment says x"},
                              {"id": "h-2", "file": "src/b.py", "finding": "src/b.py:9 the header says y"}])
        self.assertEqual(got, [{"ids": ["h-2", "h-1"], "estimate": 0.10}, {"ids": ["h-2", "h-1"], "estimate": 0.25},
                               {"ids": ["h-2", "h-1"], "estimate": None}, {"ids": None, "estimate": 0.10}, {"ids": [], "estimate": 0.10},
                               {"ids": None, "estimate": None}])

    def test_stepmodels(self):
        """Bug caught: the Board names the default fixer, judge or larger model of Fix comments as claude-haiku-5-5 or
        claude-opus-5-5 when the pack's heals.fix.<step> names another, which healsmodel() runs on; or takes a pack
        key the check does not read (heals.check.first) or one that names no model (an empty text, a number); or names
        defaults of its own in place of the engine's (the fact healsdefault, control-defaults.json)."""
        pack = {"heals.fix.fixer": "gpt-5.5-mini", "heals.fix.judge": "", "heals.fix.second": 3, "heals.check.first": "x-model"}
        hd = {"check.first": "m-1", "check.second": "m-2", "fix.fixer": "m-3", "fix.judge": "m-4", "fix.second": "m-5"}
        self.assertEqual(heals.stepmodels(F("/nonexistent", pack=pack, healsdefault=hd)), {**hd, "fix.fixer": "gpt-5.5-mini"})
        self.assertIsNone(heals.stepmodels(F("/nonexistent", pack=pack)))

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
            es = [{"dropped": {"time": "a", "why": "harm", "filed": i}} for i in ("t-1", "t-9", "t-8", "t-6")] + [{"expired": {"time": "a", "why": "harm", "filed": "t-7"}}]
            got = heals.healsended(F(st), es, recs, ended)
        self.assertEqual(got, {"t-1": "closed", "t-9": "landed", "t-8": "no record", "t-6": "no record", "t-7": "no record"},
                         "the ones the bash healsended() (lib/snapshot.sh) gave as ended, landed or closed; no snapshot rows: no record")

    def test_harm_state(self):
        """Issue #3052: healsended() gives each harm mark's card one of six states, so the Board's Moved up to harm
        rows can say which did not land and offer Queue again. Bug caught: it said only ended or not, so a card that
        blocked read as one in flight. Issues: #100301 landed, #100302 closed, #100303 on the belt (inFlight),
        #100304 in the queue's order, #100305 blocked (needsYou), #100306 none of these. Entries of no GitHub issue:
        t-3's picked card on the belt, t-4 in the queue's cards, t-5's picked card waiting for a yes (needsYou), t-6
        none; a row of another issue or card, or of issue 0, names none of them."""
        with tempfile.TemporaryDirectory() as st:
            line = lambda c, n, s, **k: json.dumps({"card": c, "issue": n, "step": s, **k})
            recs = [line("c1", 100301, "picked"), line("c1", 100301, "landed"), line("c2", 100302, "picked"), line("c2", 100302, "closed"),
                    line("c3", 100303, "picked"), line("c5", 100305, "blocked"), line("ct3", None, "picked", entry="t-3"),
                    line("ct5", None, "picked", entry="t-5")]
            snap = {"inFlight": [{"card": "c3", "issue": 100303}, {"card": "ct3", "issue": None}, {"card": "c0", "issue": 0}],
                    "needsYou": {"blocked": [{"card": "c5", "issue": 100305}, {"card": "c9", "issue": 100399}], "waiting": [{"card": "ct5", "issue": None}]},
                    "queue": {"order": [{"issue": 100304}], "holding": None, "cards": [{"card": "t-4"}, {"card": "t-9"}]}}
            ids = [100301, 100302, 100303, 100304, 100305, 100306, "t-3", "t-4", "t-5", "t-6"]
            es = [{"dropped": {"time": "a", "why": "harm", "filed": i}} for i in ids]
            got = heals.healsended(F(st), es, recs, "", snap)
        self.assertEqual(got, {"100301": "landed", "100302": "closed", "100303": "in flight", "100304": "queued", "100305": "blocked",
                               "100306": "no record", "t-3": "in flight", "t-4": "queued", "t-5": "blocked", "t-6": "no record"})

    def test_harm_ended_whole_review(self):
        """Bug caught (#3541): cardsended() (the Python sibling of HEALSENDEDJQ) checked only landed/closed, so a
        completed whole-<issue> review card (kept, none or failed) read as not ended while an unfiled one stayed open."""
        with tempfile.TemporaryDirectory() as st:
            line = lambda c, n, s, **k: json.dumps({"card": c, "issue": n, "step": s, **k})
            recs = [line("whole-11", 11, "whole", result="kept"), line("whole-12", 12, "whole", result="none"),
                    line("whole-13", 13, "whole", result="failed"), line("whole-14", 14, "whole", result="unfiled")]
            # A Pick for me press neither keeps a finished issue busy nor closes one with no cards.
            recs.extend(line(f"seats-{i}", i, "seats", result="ok") for i in (11, 15))
            es = [{"dropped": {"time": "a", "why": "harm", "filed": i}} for i in (11, 12, 13, 14, 15)]
            got = heals.healsended(F(st), es, recs, "")
        self.assertEqual(got, {"11": "closed", "12": "closed", "13": "closed", "14": "no record", "15": "no record"})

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


FULL: dict[str, Any] = {"landed": [{"card": "a", "usd": 1.5, "estimate": True}, {"card": "b", "usd": 2}, {"card": "c", "usd": 0.25}],
        "belt": [{"card": "c", "landed": True}, {"card": "d"}],
        "branches": [{"card": "b1", "issue": 7, "title": "t", "time": "2026-11-01T00:00:00Z"},
                     {"card": "b2", "issue": 8, "title": "u", "time": "2026-11-09T00:00:00Z"},
                     {"card": "b3", "issue": 0, "title": "lane", "time": "2026-11-02T00:00:00Z"},
                     {"card": "b4", "issue": 0, "title": "other", "time": "2026-11-03T00:00:00Z"}],
        "pushedCards": [{"card": "p1", "time": "2026-11-09T00:00:00Z"}, {"card": "p2", "time": "2026-11-08T00:00:00Z", "inPr": True},
                        {"card": "p3", "time": "2026-11-07T00:00:00Z"}],
        "metrics": {"cards": [{"card": "a", "issue": 4, "name": "n", "metrics": {"timeline": [
            {"step": "build", "time": "2026-11-09T00:00:00Z"}, {"step": "review", "time": "2026-11-10T06:00:00Z", "writes": 3, "judgeWrites": None},
            {"step": "x", "time": 5}], "waitMaxSec": 9, "runs": [{"runSec": 4, "k": 1}]}}, {"card": "b", "issue": 5, "metrics": {}}],
            "rates": {"h24": {"byOrigin": {"o": 1}}, "d7": {"byOrigin": {"o": 2}}},
            "blockedSpend": {"usd": 3, "byWhy": [{"why": "w", "n": 1}]}, "splitOutcome": {"split": {"n": 2}}},
        "cost": {"cards": [1, 2], "unpriced": [3, 4]}, "declinedRest": [5, 6]}
LK = [{"issue": 7, "title": "t"}, {"issue": 0, "title": "lane"}, {"issue": 9, "title": "none"}]


class Nightly(unittest.TestCase):
    def test_nightly_notice(self):
        """Bug caught: the Tests page's chip (tests.nightlyOff) shown with the rule nightly on or with no test.main, or
        missing with both; or the loop start's note (needsYou.nightly) kept once the rule is on."""
        w, note = "the words", {"at": T, "reason": "r"}

        def tests(pack, ctl):
            r = {"tests": {"files": []}, "control": ctl}
            snaptail.nightlyin(F("", pack=pack, o={"nightlyoff": w}), r)  # it reads no state folder
            return r["tests"].get("nightlyOff")
        off = {"rules": {"nightly": False}, "nightlyNote": note}
        self.assertEqual([tests({"test.main": "make test"}, off), tests({"test.main": "make test"}, {"rules": {"nightly": True}}),
                          tests({}, off)], [w, None, None])
        nightly = importlib.import_module("pylib.snapshot.snapneeds").nightly
        self.assertEqual([nightly(mock.Mock(ctl=off)), nightly(mock.Mock(ctl={"rules": {"nightly": True}, "nightlyNote": note})),
                          nightly(mock.Mock(ctl={"rules": {}}))],
                         [{"title": "The nightly run is off", "reason": "r", "since": T, "time": T}, None, None])


class Cuts(unittest.TestCase):
    def test_cuts(self):
        """Bug caught: the Python snapshot prints the lists whole, or cuts them otherwise: landed keeps a card still on
        the belt, branches the newest row of each lane's change past the cut, pushedCards one in the landing pull
        request; metrics.steps holds the last 25 hours' steps, landedUsd and landedEstimate their sums. The values are
        the ones the bash snapshot's cut (lib/snapshot.sh) gave."""
        m = FULL["metrics"]
        for hs in ("123-4", ""):
            got = snaptail.cuts(F("/x"), json.loads(json.dumps(FULL)), hs or None, LK)
            self.assertEqual([x["card"] for x in got.pop("landedBrief")], ["a", "b", "c"])
            self.assertEqual(got, {
                "landed": [FULL["landed"][0], FULL["landed"][2]], "belt": FULL["belt"],
                "branches": [FULL["branches"][i] for i in (1, 2, 0)], "pushedCards": FULL["pushedCards"][:2],
                "metrics": {"cards": m["cards"][:1], "rates": m["rates"], "blockedSpend": m["blockedSpend"], "splitOutcome": m["splitOutcome"],
                            "steps": [{"card": "a", "issue": 4, "steps": [{"step": "review", "time": "2026-11-10T06:00:00Z", "writes": 3}], "name": "n"}]},
                "cost": {"cards": [1], "unpriced": [3]}, "declinedRest": [5], "historySum": hs or None, "landedUsd": 3.75, "landedEstimate": 1}, hs)

    def test_landed_brief(self):
        """Bug caught: the day's landings past the cut are not in the snapshot, or come with the large fields (4.9 MB for
        235 cards); and a row that says another count, verdict or push state than the whole card."""
        rounds = [{"verdict": "NO-GO", "judge": {"ran": True, "accepted": 2, "declined": 1}},
                  {"verdict": "NO-GO", "judge": {"ran": False, "accepted": 9}}, {"verdict": "GO", "judge": None}]
        row = {"issue": 7, "title": "t" * 110, "step": "landed", "time": T, "usd": 1.5, "estimate": False, "usdKnown": 1.5, "notPriced": 0, "reviews": 3,
               "followups": [8], "parent": 5, "fixes": 2, "sha": "d" * 40, "pushed": False, "split": None, "batch": None, "rollout": [], "start": T,
               "pickedAt": T, "priorSec": 0, "totalSec": 900, "issueKey": "#7", "issueUrl": "https://example.com/issues/7", "name": "#7",
               "rounds": rounds, "track": {"steps": [{}] * 5 + [{"state": "failed"}], "reason": "GitHub did not close the issue", "detail": ["x" * 9000]},
               "metrics": {"x": "y" * 3000}, "earlier": [{"x": "y" * 3000}], "body": "b" * 2000, "releaseNotes": {"built": ["n" * 900]},
               "doneWhen": {"items": 2}, "seats": {"builder": 1}, "stalls": [1]}
        full = {**FULL, "landed": [{**row, "card": f"c20261110T{i:06d}-sample-7"} for i in range(235)]}
        got = snaptail.cuts(F("/x"), full, None, LK)["landedBrief"]
        self.assertEqual(len(got), 235)
        self.assertLess(len(json.dumps(got)), 200_000)
        self.assertEqual({k: got[0][k] for k in ("accepted", "declined", "verdict", "pushStep", "pushWhy")},
                         {"accepted": 2, "declined": 1, "verdict": "GO", "pushStep": "failed", "pushWhy": "GitHub did not close the issue"})
        # Notes written after the landing must change the brief row, or the page keeps the details it read before them.
        self.assertNotEqual(snaptail.brief({**row, "releaseNotes": None})["rev"], got[0]["rev"])

    def test_history(self):
        """Catch rereading the declined file on warm calls, missing history changes and clock-only invalidations."""
        m = FULL["metrics"]
        with tempfile.TemporaryDirectory() as st:
            # Bug caught: HISTORY had no day, so the Board laid a next day's landings into a record of the day before.
            hs = snaptail.history(F(st), dict(FULL, day="2026-11-10"), io.StringIO())
            path = os.path.join(st, "history.json")
            joined = json.loads(read(path))
            version = joined["declinedRest"]
            sidecar = path + ".declined-" + version
            joined["declinedRest"] = json.loads(read(sidecar))
            self.assertEqual(joined, {
                "day": "2026-11-10", "landed": FULL["landed"], "metrics": {"cards": m["cards"], "origins": {"h24": {"o": 1}, "d7": {"o": 2}},
                                                      "blockedSpend": m["blockedSpend"], "splitOutcome": m["splitOutcome"]},
                "cost": FULL["cost"], "declinedRest": FULL["declinedRest"], "pushedCards": FULL["pushedCards"]})
            self.assertEqual(hs, "2456832737-746")
            moved = json.loads(json.dumps(FULL))
            moved["metrics"]["cards"][0]["metrics"]["waitMaxSec"] = 99
            moved["metrics"]["cards"][0]["metrics"]["runs"][0]["runSec"] = 90
            moved["metrics"]["rates"]["h24"]["byOrigin"]["o"] = 3
            with mock.patch("builtins.open", wraps=open) as opened:
                self.assertEqual(snaptail.history(F(st), moved, io.StringIO(), version=version), hs)
            self.assertNotIn(sidecar, [call.args[0] for call in opened.call_args_list])
            for key, value in (("landed", FULL["landed"][1:]), ("metrics", dict(m, cards=[])),
                               ("cost", dict(FULL["cost"], cards=[])), ("pushedCards", []), ("declinedRest", [5])):
                with self.subTest(key=key):
                    changed = snaptail.history(F(st), {**FULL, key: value}, io.StringIO())
                    self.assertIsNotNone(changed)
                    self.assertNotEqual(changed, hs)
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
        self.assertEqual((got["packPushCi"], got["ciWorkflowProtected"], got["remoteCi"]["state"]), (None, False, "unknown"))

    def test_ciparts_workflow_protection(self):
        """Bug caught: ciWorkflowProtected misreported single-file specs, negated pathspecs, or unreadable packs as protected."""
        with tempfile.TemporaryDirectory() as st:
            for policy, want in (
                ([".github/workflows"], True),
                ([".github/workflows/"], True),
                ([".github/workflows/**"], True),
                ([".github/workflows/*"], True),
                ([":(glob).github/workflows/**"], True),
                ([":(glob).github/workflows/*"], False),
                ([".github/workflows/**", ":(exclude).github/workflows/deploy.yml"], False),
                ([".github/workflows", ":!*.yml"], False),
                ([".github/workflows", ":/!.github/workflows"], False),
                ([".github/workflows", ":^/.github/workflows"], False),
                ([".github/workflows", ":(exclude,icase).GITHUB/workflows/ci.yml"], False),
                ([".github/workflows", ":(exclude,glob)**/*.yml"], False),
                ([".github/workflows", ":(exclude,glob).github/w*"], False),
                ([".github/workflows", ":(literal,exclude).github/workflows"], False),
                ([".github/workflows", ":!"], False),
                ([".github/workflows", ":(exclude,attr:text)x"], False),
                ([".github/workflows", ":(exclude,glob)*.yml"], True),
                ([".github/workflows", ":!docs/**"], True),
                ([".github/workflows", ":^foo"], True),
                ([".github/workflows/ci.yml"], False),
                ([":!.github/workflows"], False),
                ([], False),
            ):
                f = F(st, pack={"push.ci": ["Gate"], "lint.policy": policy})
                self.assertEqual(snaptail.ciparts(f), (["Gate"], want), policy)
            bad = F(st, pack={})
            with mock.patch.object(bad, "get", side_effect=snaptail.PackError("unreadable")):
                self.assertEqual(snaptail.ciparts(bad), (None, False))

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
            # Ordinary worktrees used to start git even with no lane marker in their config.
            run("config", "--worktree", "protocol.file.allow", "never", cwd=os.path.join(d, "w3"))
            run("config", "protocol.allow", "never")
            with mock.patch.object(snaptail, "git", wraps=snaptail.git) as git_calls:
                self.assertEqual(snaptail.lanekeys(f), [{"issue": 7, "title": "lane one"}, {"issue": 0, "title": "w2 change"}])
            cfg_calls = [c.args for c in git_calls.call_args_list if c.args[1] == "config"]
            self.assertCountEqual([os.path.basename(a[0]) for a in cfg_calls], ["w2", "w4"])
            self.assertTrue(all("--file" in a and "--worktree" not in a for a in cfg_calls), cfg_calls)
            write(os.path.join(d, "host.json"), json.dumps({"lanesDir": "~/elsewhere"}))
            self.assertEqual(snaptail.lanekeys(f), [{"issue": 0, "title": "w2 change"}])


if __name__ == "__main__":
    unittest.main()
