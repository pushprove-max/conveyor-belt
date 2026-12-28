# SPDX-License-Identifier: Apache-2.0
"""The snapshot's builders (pylib/snapshot/): each part on fixtures, against the part the jq of lib/snapshot.sh and
lib/views.sh made of the same fixtures (EXPECT, written as jq -c writes it), so the Board, watch.py and `foreman status`
read the same fields, in the same order, when the snapshot takes them from Python. Run by conveyor/unit/unit.sh when a
module named below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_parts.py."""
# unit: conveyor/pylib/snapshot/__init__.py
# unit: conveyor/pylib/snapshot/cards.py
import importlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snap = importlib.import_module("pylib.snapshot")
cards = importlib.import_module("pylib.snapshot.cards")
views = importlib.import_module("pylib.views")
control = importlib.import_module("pylib.control")
snapfix = importlib.import_module("pylib.tests.snapfix")
metrics = importlib.import_module("pylib.snapshot.metrics")
snapmain = importlib.import_module("pylib.snapshot.snapmain")
upnext = importlib.import_module("pylib.snapshot.upnext")
enc = views.enc

YES, LINTYES = "needs yes:", "lint yes:"


def up(n, **kw):
    """An issue of the pick list (snapshot/upnext/ ... all) that pick would take, kw over it."""
    return {"number": n, "title": f"issue {n}", "p": "P2", "later": True, "again": False, "createdAt": "2026-11-01T00:00:00Z",
            "labels": [], "hold": False, "rule": None, "waits": [], "before": False, "forced": False, **kw}


# Each kind of entry of the pick list: taken (a title past 200 characters, area labels out of order), forced past its
# wait, held, skipped by a rule, waiting, waiting for a yes, a release fix with no title; then 8 more taken, so next cuts at 10.
UPALL = [up(10, title="t" * 250, p="P1", labels=[{"name": "area:x"}, {"name": "bug"}, {"name": "area:a"}]),
         up(11, later=False, waits=[3], forced=True, labels=[{"name": "follow-up"}]),
         up(12, hold=True, waits=[4]), up(13, rule="area:old"), up(14, waits=[5]), up(15, before=True),
         up(16, title=None, body="x\n  Release fix: 1.2", again=True)] + [up(n) for n in range(20, 28)]
RW = {"issues": [10], "cards": [], "version": "1.4.0"}
ISSUES = [{"number": 3, "title": "b", "labels": [{"name": "built"}]}, {"number": 1, "title": "a", "labels": [{"name": "built"}, {"name": "x"}]},
          {"number": 2, "title": "c", "labels": []}]
SINCE = {"3": "2026-11-02T00:00:00Z"}
# A split of #50 recorded twice (the last line counts), entry e2 given back once (p2old), whose grown change was cut into e4.
TID = {"e1": {"card": "p1", "all": ["e1", "p1"]}, "e2": {"card": "p2", "all": ["e2", "p2", "p2old"]}, "e3": {"card": None, "all": ["e3"]},
       "e4": {"card": "p4", "all": ["e4", "p4"]}}
ROWS = [{"card": "u0", "issue": 50, "x": {"split": {"cards": ["e1"]}}}, {"card": "u1", "issue": 50, "x": {"split": {"cards": ["e1", "e2", "e3"]}}},
        {"card": "u2", "issue": 60, "x": {"split": {"cards": []}}}, {"card": "p1", "issue": 0, "x": {"log": []}}]
EVERY = [*ROWS, {"card": "p2old", "issue": 0, "x": {"log": [{"step": "start"}, {"step": "grown", "grown": {"cards": ["e4", "e4"]}}]}}]
PARTS = [({"card": "p2"}, "Split part of #50"), ({"card": "p2old"}, "Split part of #50"), ({"card": "p4"}, "Split part of #50"),
         ({"card": "p9"}, "Split part of #50"), ({"card": "p1"}, "Split part of #51"), ({"card": "p1"}, None), ({"card": 7}, "Split part of #50")]
INROWS = [{"card": "a", "issue": 1, "result": "", "x": {"at": "build", "accounts": {"account": None, "reviewAccount": "r"}}},
          {"card": "b", "issue": 2, "result": "", "x": {"at": "review", "accounts": None}},
          {"card": "c", "issue": 3, "result": "landed", "x": {"at": "push", "accounts": {"account": "w", "reviewAccount": None}}}]

SHUTS = ["the issue was closed by hand while the card was blocked", "shut by the owner", "shut by the engine"]
PRIO = ["P0", "P1", "P2", "P3"]
TCROWS = [{"card": "cL", "issue": 7, "step": "landed", "result": "landed", "reason": "", "x": {"followups": [9]}},
          {"card": "c20261101T000000-sample-3", "issue": 3, "step": "landed", "result": "landed", "reason": "", "x": {}},
          {"card": "cX", "issue": 31, "step": "closed", "result": "closed", "reason": "shut by the owner", "x": {}},
          {"card": "p9", "issue": 0, "step": "build", "result": "", "reason": "", "x": {}}]
TCISS = [{"number": 2, "parts": [{"number": 30}]}, {"number": 8, "umbrella": 1}, {"number": 9},
         {"number": 11, "far": {"o/r#5": {"open": False}}}]
TCCF = {"o/r#6": {"open": True}}
TCCP = {"8": "Depends on: #9", "12": None}
TCRULES = {"never": ["area:infra", "area:a"], "followups": False}
# The cards with no GitHub issue: a held Foreman order; a review follow-up that waits on two card ids (one landed) and on
# its parent's lines, with a From line; a split part that waits on #7 (landed: its open follow-up #9 counts), on other
# repositories (one read closed) and on a named repo, over two lines; a skipped area; a Tests page card the release
# takes; a follow-up whose parent's lines do not read, skipped by follow-ups off; a near form of the Depends on line; a
# card already on the belt (left out); one waiting on a card id with no issue number and on a line of no #N.
TCE = [{"id": "c20261102T000001-sample-0", "card": None, "title": "Held one", "time": "2026-11-02T00:00:01Z", "body": "b", "held": True, "label": "Foreman order"},
       {"id": "c20261102T000002-sample-0", "card": None, "title": "Waits on a card", "time": "2026-11-02T00:00:02Z", "labels": ["P1"],
        "body": "b\nDepends on: c20261101T000000-sample-3 c20261101T000001-sample-4\nFrom: some-one, who opened the issue this follows up.",
        "label": "Review follow-up of #8", "parent": 8},
       {"id": "e1", "card": None, "title": "Waits on an issue", "time": "2026-11-02T00:00:03Z", "label": "Split part of #50", "parent": 30,
        "body": "Depends on: #7 o/r#5 o/r#6\r\nDepends on: tools #2, #7"},
       {"id": "c20261102T000004-sample-0", "card": None, "title": "Skipped", "time": "t4", "body": "b", "label": "Docs sweep: area:infra", "labels": ["area:infra", "area:a"]},
       {"id": "c20261102T000005-sample-0", "card": "cW2", "was": ["cW"], "title": "Ready", "time": "t5", "body": None, "file": "f.test.sh"},
       {"id": "c20261102T000006-sample-0", "card": None, "title": "t" * 210, "time": "t6", "body": "", "label": "Review follow-up of #12", "parent": 12, "labels": ["follow-up"]},
       {"id": "c20261102T000007-sample-0", "card": None, "title": "Bad", "time": "t7", "body": "x\n  - depends on: #4\nDepends on: #12 13", "labels": []},
       {"id": "c20261102T000008-sample-0", "card": "p9", "title": "On the belt", "time": "t8", "body": "b"},
       {"id": "c20261102T000009-sample-0", "card": None, "title": "Card dep", "time": "t9", "body": "Depends on: c20261101T000000-sample-0\nDepends on: cX"}]
TCRW = {"issues": [], "cards": ["cW"], "version": "2.0"}
# waitsOn: an issue that waits on an issue of each state (building, shut, held by the control record, blocked for a yes,
# for a lint yes, blocked, closed by hand, built, open, a rule, a yes before its build, its own wait, a forced wait,
# queued, no card), on a far issue (no state) and on none.
WROWS = [{"card": "cR", "issue": 4, "step": "build", "result": "", "reason": ""},
         {"card": "cO", "issue": 6, "step": "closed", "result": "closed", "reason": "shut by the owner"},
         {"card": "cB", "issue": 5, "step": "blocked", "result": "blocked", "reason": "needs yes: x"},
         {"card": "cB0", "issue": 21, "step": "blocked", "result": "blocked", "reason": "lint yes: y"},
         {"card": "cB1", "issue": 22, "step": "blocked", "result": "blocked", "reason": "z"},
         {"card": "cP", "issue": 23, "step": "closed", "result": "closed", "reason": SHUTS[0]}]
WUP = [{"number": 13, "rule": "area:old"}, {"number": 15, "rule": None, "before": True}, {"number": 14, "rule": None, "waits": [5, "o/r#2"], "forced": False},
       {"number": 16, "rule": None, "waits": [5], "forced": True}, {"number": 10, "rule": None}]
WOPEN = [{"number": 8, "labels": [{"name": "built"}]}, {"number": 9, "labels": [{"name": "x"}]}]
WQ = {"order": [{"issue": 10}], "holding": [], "skipped": [], "waiting": [
    {"issue": 1, "waitsFor": [4, 6, 20, 5, 21, 22, 23, 8, 9, 13, 15, 14, 16, 10, 99, "o/r#1"]}, {"issue": 2, "waitsFor": []}]}


def pick(**kw):
    """A card row whose pick asked the Judge, kw over the pick."""
    return {"card": "s", "x": {"pick": {"asked": {"builder": {"model": "m1", "effort": "high"}, "reviewer": {"model": "r1"}, "mode": "x"},
                                        "mode": "on", "choice": {"model": "m2", "effort": "medium", "other": 1}, **kw}}}


# The owner's builder, the judge's choices with and without judged, and picks with no usable answer.
SEATROWS = [pick(by="owner"), pick(choice={"model": "m1", "effort": "high"}), pick(judged=True), pick(judged=False),
            pick(mode="off"), pick(), pick(choice={"model": "m1", "effort": "high"}, asked={"builder": {"model": "m1", "effort": "high"}, "failed": "x"}),
            {"card": "n", "x": {}}, pick(asked=None), pick(choice=None),
            pick(choice={"effort": "x"})]

# What the jq of lib/snapshot.sh and lib/views.sh gave on the fixtures above (jq 1.8.1); T200 stands for the 200
# characters the long title is cut to.
EXPECT = {
    "queue": ('{"order":[{"issue":10,"title":"T200","priority":"P1","followup":false,"retried":false,"created":"2026-11-01T'
        '00:00:00Z","areas":["area:a","area:x"],"cardKind":"issue"},{"issue":11,"title":"issue 11","priority":"P2","f'
        'ollowup":true,"retried":false,"created":"2026-11-01T00:00:00Z","areas":[],"cardKind":"issue","forced":true,"'
        'waitsFor":[3],"release":"1.4.0"},{"issue":16,"title":"","priority":"P2","followup":false,"retried":true,"cre'
        'ated":"2026-11-01T00:00:00Z","areas":[],"cardKind":"release","release":"1.4.0"},{"issue":20,"title":"issue 2'
        '0","priority":"P2","followup":false,"retried":false,"created":"2026-11-01T00:00:00Z","areas":[],"cardKind":"'
        'issue","release":"1.4.0"},{"issue":21,"title":"issue 21","priority":"P2","followup":false,"retried":false,"c'
        'reated":"2026-11-01T00:00:00Z","areas":[],"cardKind":"issue","release":"1.4.0"},{"issue":22,"title":"issue 2'
        '2","priority":"P2","followup":false,"retried":false,"created":"2026-11-01T00:00:00Z","areas":[],"cardKind":"'
        'issue","release":"1.4.0"},{"issue":23,"title":"issue 23","priority":"P2","followup":false,"retried":false,"c'
        'reated":"2026-11-01T00:00:00Z","areas":[],"cardKind":"issue","release":"1.4.0"},{"issue":24,"title":"issue 2'
        '4","priority":"P2","followup":false,"retried":false,"created":"2026-11-01T00:00:00Z","areas":[],"cardKind":"'
        'issue","release":"1.4.0"},{"issue":25,"title":"issue 25","priority":"P2","followup":false,"retried":false,"c'
        'reated":"2026-11-01T00:00:00Z","areas":[],"cardKind":"issue","release":"1.4.0"},{"issue":26,"title":"issue 2'
        '6","priority":"P2","followup":false,"retried":false,"created":"2026-11-01T00:00:00Z","areas":[],"cardKind":"'
        'issue","release":"1.4.0"},{"issue":27,"title":"issue 27","priority":"P2","followup":false,"retried":false,"c'
        'reated":"2026-11-01T00:00:00Z","areas":[],"cardKind":"issue","release":"1.4.0"}],"holding":[{"issue":12,"tit'
        'le":"issue 12","priority":"P2","followup":false,"retried":false,"created":"2026-11-01T00:00:00Z","cardKind":'
        '"issue","waitsFor":[4]}],"skipped":[{"issue":13,"title":"issue 13","rule":"area:old"}],"waiting":[{"issue":1'
        '1,"title":"issue 11","priority":"P2","followup":true,"retried":false,"created":"2026-11-01T00:00:00Z","cardK'
        'ind":"issue","forced":true,"waitsFor":[3]},{"issue":14,"title":"issue 14","priority":"P2","followup":false,"'
        'retried":false,"created":"2026-11-01T00:00:00Z","cardKind":"issue","forced":false,"waitsFor":[5]}]}'),
    "next": ('[{"issue":10,"title":"T200","priority":"P1","followup":false,"retried":false},{"issue":11,"title":"issue 11"'
        ',"priority":"P2","followup":true,"retried":false,"forced":true,"waitsFor":[3],"release":"1.4.0"},{"issue":16'
        ',"title":"","priority":"P2","followup":false,"retried":true,"release":"1.4.0"},{"issue":20,"title":"issue 20'
        '","priority":"P2","followup":false,"retried":false,"release":"1.4.0"},{"issue":21,"title":"issue 21","priori'
        'ty":"P2","followup":false,"retried":false,"release":"1.4.0"},{"issue":22,"title":"issue 22","priority":"P2",'
        '"followup":false,"retried":false,"release":"1.4.0"},{"issue":23,"title":"issue 23","priority":"P2","followup'
        '":false,"retried":false,"release":"1.4.0"},{"issue":24,"title":"issue 24","priority":"P2","followup":false,"'
        'retried":false,"release":"1.4.0"},{"issue":25,"title":"issue 25","priority":"P2","followup":false,"retried":'
        'false,"release":"1.4.0"},{"issue":26,"title":"issue 26","priority":"P2","followup":false,"retried":false,"re'
        'lease":"1.4.0"}]'),
    "nextoff": ('[{"issue":10,"title":"T200","priority":"P1","followup":false,"retried":false},{"issue":11,"title":"issue 11"'
        ',"priority":"P2","followup":true,"retried":false,"forced":true,"waitsFor":[3]},{"issue":16,"title":"","prior'
        'ity":"P2","followup":false,"retried":true},{"issue":20,"title":"issue 20","priority":"P2","followup":false,"'
        'retried":false},{"issue":21,"title":"issue 21","priority":"P2","followup":false,"retried":false},{"issue":22'
        ',"title":"issue 22","priority":"P2","followup":false,"retried":false},{"issue":23,"title":"issue 23","priori'
        'ty":"P2","followup":false,"retried":false},{"issue":24,"title":"issue 24","priority":"P2","followup":false,"'
        'retried":false},{"issue":25,"title":"issue 25","priority":"P2","followup":false,"retried":false},{"issue":26'
        ',"title":"issue 26","priority":"P2","followup":false,"retried":false}]'),
    "built": '[{"issue":1,"title":"a","since":null},{"issue":3,"title":"b","since":"2026-11-02T00:00:00Z"}]',
    "part": '[{"part":{"n":2,"of":4}},{"part":{"n":2,"of":4}},{"part":{"n":4,"of":4,"grown":true}},{},{},{},{}]',
    "inflight": '[{"card":"a","issue":1,"step":"build","account":null,"reviewAccount":"r"}]',
    "queuecards": ('[{"card":"c20261102T000001-sample-0","title":"Held one","kind":"Foreman order","cardKind":"issue","priority"'
        ':"P3","created":"2026-11-02T00:00:01Z","held":true,"file":null,"pins":["c20261102T000001-sample-0"],"waitsFo'
        'r":[],"rule":null,"release":"2.0"},{"card":"c20261102T000002-sample-0","title":"Waits on a card","kind":"Rev'
        'iew follow-up of #8","cardKind":"issue","priority":"P1","created":"2026-11-02T00:00:02Z","held":false,"file"'
        ':null,"pins":[1,8,"c20261102T000002-sample-0"],"waitsFor":[4,9],"rule":"the line \\"Depends on: c20261101T000'
        '000-sample-3 c20261101T000001-sample-4\\", not a list of issues in the form #N","from":"some-one","fromParent'
        '":{"parent":8,"waitsFor":[9]},"release":"2.0"},{"card":"e1","title":"Waits on an issue","kind":"Split part o'
        'f #50","cardKind":"issue","priority":"P3","created":"2026-11-02T00:00:03Z","held":false,"file":null,"pins":['
        '2,30,"e1"],"waitsFor":[9,"o/r#6","tools #2"],"rule":null,"release":"2.0","part":{"n":1,"of":4}},{"card":"c20'
        '261102T000004-sample-0","title":"Skipped","kind":"Docs sweep: area:infra","cardKind":"issue","priority":"P3"'
        ',"created":"t4","held":false,"file":null,"pins":["c20261102T000004-sample-0"],"waitsFor":[],"rule":"area:a",'
        '"release":"2.0"},{"card":"c20261102T000005-sample-0","title":"Ready","kind":"Tests page","cardKind":"test","'
        'priority":"P3","created":"t5","held":false,"file":"f.test.sh","pins":["c20261102T000005-sample-0","cW","cW2"'
        '],"waitsFor":[],"rule":null},{"card":"c20261102T000006-sample-0","title":"T200","kind":"Review follow-up of '
        '#12","cardKind":"followup","priority":"P3","created":"t6","held":false,"file":null,"pins":[12,"c20261102T000'
        '006-sample-0"],"waitsFor":[12],"rule":"follow-ups","fromParent":{"parent":12,"waitsFor":[],"unread":true},"r'
        'elease":"2.0"},{"card":"c20261102T000007-sample-0","title":"Bad","kind":"Card","cardKind":"issue","priority"'
        ':"P3","created":"t7","held":false,"file":null,"pins":["c20261102T000007-sample-0"],"waitsFor":[],"rule":"the'
        ' line \\"- depends on: #4\\", not a list of issues in the form #N","release":"2.0"},{"card":"c20261102T000009-'
        'sample-0","title":"Card dep","kind":"Card","cardKind":"issue","priority":"P3","created":"t9","held":false,"f'
        'ile":null,"pins":["c20261102T000009-sample-0"],"waitsFor":["c20261101T000000-sample-0"],"rule":"the line \\"D'
        'epends on: cX\\", not a list of issues in the form #N","release":"2.0"}]'),
    # Of each card, with the open issues not listed: [waitsFor, pins, fromParent, rule].
    "tcnoiss": ('[[[],["c20261102T000001-sample-0"],null,null],[[4],[8,"c20261102T000002-sample-0"],null,"the line \\"Depends '
        'on: c20261101T000000-sample-3 c20261101T000001-sample-4\\", not a list of issues in the form #N"],[[9,"o/r#5"'
        ',"o/r#6","tools #2"],[30,"e1"],null,null],[[],["c20261102T000004-sample-0"],null,null],[[],["c20261102T00000'
        '5-sample-0","cW","cW2"],null,null],[[],[12,"c20261102T000006-sample-0"],null,null],[[12],["c20261102T000007-'
        'sample-0"],null,"the line \\"- depends on: #4\\", not a list of issues in the form #N"],[["c20261101T000000-sa'
        'mple-0"],["c20261102T000009-sample-0"],null,"the line \\"Depends on: cX\\", not a list of issues in the form #'
        'N"]]'),
    "waitson": ('{"order":[{"issue":10}],"holding":[],"skipped":[],"waiting":[{"issue":1,"waitsFor":[4,6,20,5,21,22,23,8,9,13'
        ',15,14,16,10,99,"o/r#1"],"waitsOn":[{"issue":4,"state":"building"},{"issue":6,"state":"shut"},{"issue":20,"s'
        'tate":"held"},{"issue":5,"state":"waiting for a yes"},{"issue":21,"state":"waiting for a yes"},{"issue":22,"'
        'state":"blocked"},{"issue":23,"state":"open, no card"},{"issue":8,"state":"held"},{"issue":9,"state":"open, '
        'no card"},{"issue":13,"state":"skipped by a rule"},{"issue":15,"state":"waiting for a yes"},{"issue":14,"sta'
        'te":"waiting for #5, o/r#2"},{"issue":16,"state":"open, no card"},{"issue":10,"state":"queued"},{"issue":99,'
        '"state":"open, no card"}]},{"issue":2,"waitsFor":[],"waitsOn":[]}]}'),
    # The states of the same waitsOn with no pick list, no control record, no open issues and no order.
    "waitsonnull": ('["building","shut","open, no card","waiting for a yes","waiting for a yes","blocked","open, no card","open, '
        'no card","open, no card","open, no card","open, no card","open, no card","open, no card","open, no card","op'
        'en, no card"]'),
    "seats": ('[{"builder":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"on","run":{"builder":{"model":"m2'
        '","effort":"medium","by":"card"},"reviewer":{"model":"r1","effort":null,"by":"judge"},"judge":null}},{"builder'
        '":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"on","run":{"builder":{"model":"m1","effort"'
        ':"high","by":"judge"},"reviewer":{"model":"r1","effort":null,"by":"judge"},"judge":null}},{"builder":{"model":'
        '"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"on","run":{"builder":{"model":"m2","effort":"medium","'
        'by":"judge"},"reviewer":{"model":"r1","effort":null,"by":"judge"},"judge":null}},{"builder":{"model":"m1","eff'
        'ort":"high"},"reviewer":{"model":"r1"},"mode":"on","run":{"builder":null,"reviewer":{"model":"r1","effort":nul'
        'l,"by":"judge"},"judge":null}},{"builder":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"off'
        '","run":{"builder":null,"reviewer":null,"judge":null}},{"builder":{"model":"m1","effort":"high"},"reviewer":{"'
        'model":"r1"},"mode":"on","run":{"builder":null,"reviewer":{"model":"r1","effort":null,"by":"judge"},"judge":nu'
        'll}},{"builder":{"model":"m1","effort":"high"},"failed":"x","mode":"on","run":{"builder":null,"reviewer":null,'
        '"judge":null}},null,null,null,null]'),
}
EXPECT = {k: v.replace("T200", "t" * 200) for k, v in EXPECT.items()}


class Cards(unittest.TestCase):
    def test_preview_keeps_p0_ahead_of_test_when_saved_lane_is_busy(self):
        run = snapfix.card("busy", 4, "build", "2026-11-10T05:00:00Z", None, lane=1)
        i = snapfix.inputs(*metrics.cardruns([run], snapfix.NOW, [], 60, YES))
        i["control"] = {"cap": 2, "lanes": [["issue"], ["test"]]}
        i["lmax"] = 2
        i["pickRecords"] = {"busy": [{"step": "picked", "lane": 1}]}
        i["ua"] = [up(5, p="P0"), up(9, title="Flaky test: x")]
        i["q"] = cards.queue(i["ua"], None, i["area"], i["fu"])
        queue = snapmain.out(i)["queue"]
        self.assertEqual([(x["issue"], x["pick"], x["previewPick"]) for x in queue["order"]], [(9, 0, 1), (5, 1, 0)])

    def test_queue(self):
        """queue's four lists keep each field and its order: a forced issue's waitsFor, a held one's waitsFor, the
        release only on order, areas sorted, the title cut at 200 characters (bug: a field moved or dropped is a schema
        drift the Board reads as missing)."""
        self.assertEqual(enc(cards.queue(UPALL, RW, "area:", "follow-up")), EXPECT["queue"])
        self.assertIsNone(cards.queue(None, RW, "area:", "follow-up"))

    def test_next(self):
        """next holds the first 10 issues pick would take, a forced one with forced and waitsFor (bug: a cap or a
        field off from upnext's order)."""
        self.assertEqual(enc(cards.nextup(UPALL, RW)), EXPECT["next"])
        self.assertEqual(enc(cards.nextup(UPALL, None)), EXPECT["nextoff"])
        self.assertEqual(cards.nextup([], None), [])

    def test_next_unread(self):
        """With the pick list not read (the snapshot's null), next is None (bug: nextup(None) stopped the snapshot
        with a TypeError, where the shell leaves queue.next null)."""
        self.assertIsNone(cards.nextup(None, RW))
        self.assertIsNone(cards.nextup(None, None))

    def test_next_release_fix_past_ten_held(self):
        """Bug: next cut the pick list to ten before it marked the release holds, so with ten issues held for the
        release ahead of the release fix, next held those ten alone and PICK ORDER said `0+ ready` with no row for the
        fix pick takes. Through its caller, picklists (assemble.py), with the pick list and release given."""
        assemble = importlib.import_module("pylib.snapshot.assemble")
        upall = [up(n) for n in range(20, 31)]
        rw = {"issues": [30], "cards": [], "version": "1.4.0"}
        nx = assemble.picklists(upall, rw, "area:", "follow-up", [], "built", {})[3]
        self.assertEqual([(x["issue"], x.get("release")) for x in nx], [*((n, "1.4.0") for n in range(20, 29)), (30, None)])

    def test_queue_cards(self):
        """queue.cards lists each card with no GitHub issue that waits to be picked, field for field: a held one, one
        waiting on a card or on an issue, one a rule skips, the Tests page card the release takes, one whose parent's
        lines do not read, each with its release and split part; none on the belt; None with no record (bug: the
        port left these cards out of the queue)."""
        place = cards.places(ROWS, EVERY, TID)
        tc = cards.tcqueue(TCE, TCROWS, TCISS, TCCF, TCCP, SHUTS, "follow-up", TCRULES, PRIO)
        self.assertEqual(enc(cards.queuecards(tc, TCRW, place)), EXPECT["queuecards"])
        off = cards.queuecards(tc, None, place)
        self.assertEqual([("release" in o, o.get("part")) for o in off], [(False, {"n": 1, "of": 4} if o["card"] == "e1" else None) for o in tc])
        self.assertIsNone(cards.tcqueue(None, [], None, None, None, SHUTS, "follow-up", {}, PRIO))
        self.assertIsNone(cards.queuecards(None, TCRW, place))

    def test_queue_cards_unlisted(self):
        """With the open issues not listed, an issue a card waits on counts as open and no parent's lines are read
        (bug: a card shown ready while what it waits on was never read)."""
        tc = cards.tcqueue(TCE, TCROWS, None, None, None, SHUTS, "follow-up", {}, PRIO)
        self.assertEqual(enc([[o["waitsFor"], o["pins"], o.get("fromParent"), o["rule"]] for o in tc]), EXPECT["tcnoiss"])

    def test_queue_cards_empty_read(self):
        """Bug caught (#3050): with no open issue left, readat was None, so a card with no GitHub issue that depends
        on #7 waited on the Board for good once #7's one follow-up #9 closed without landing. The time of the last
        read (ISSUESREAD, issuesread.json) is readat of an empty list, as the snapshot's "fn" reads it; with no file,
        or one that does not read, the card waits as before; while #9 is open it waits on #9. DEPS readat
        (lib/prompts.sh) gives the same of $ENV.ISSUESREADAT."""
        cs = [{"card": "k7", "issue": 7, "step": s, "time": t, **x} for s, t, x in
              (("picked", "2026-11-01T00:00:00Z", {}), ("landed", "2026-11-01T00:00:01Z", {"filing": True}),
               ("filed", "2026-11-01T00:00:02Z", {"followups": [9]}))]
        rows = [{"card": "k7", "issue": 7, "step": "filed", "result": "", "reason": "", "x": {"followups": [9]}},
                {"card": "k7", "issue": 7, "step": "landed", "result": "", "reason": "", "x": {}}]
        e = [{"id": "e1", "card": None, "title": "Needs 7", "time": "2026-11-01T00:00:00Z", "body": "Do it.\nDepends on: #7"}]

        def waits(iss, read):
            fn = cards.filingnow(cs, cards.readat(iss, read))
            return cards.tcqueue(e, rows, iss, None, None, SHUTS, "follow-up", {}, PRIO, fn)[0]["waitsFor"]
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "issuesread.json")
            self.assertEqual(waits([], p), [7], "no file: the card waits as before")
            with open(p, "w", encoding="utf-8") as fh:
                fh.write('{"readAt":"2026-11-01T00:00:05Z"}\n')
            self.assertEqual(cards.readat([], p), "2026-11-01T00:00:05Z")
            self.assertEqual(waits([], p), [], "read after #9 closed, none open: the card waits on nothing")
            self.assertEqual(waits([{"number": 9, "readAt": "2026-11-01T00:00:05Z"}], p), [9], "#9 open: the card waits on it")
            prog = snapfix.quoted("lib/prompts.sh", "DEPS") + " readat"
            with mock.patch.dict(os.environ, {"ISSUESREADAT": "2026-11-01T00:00:05Z"}):
                self.assertEqual(snapfix.jq(prog, []), '"2026-11-01T00:00:05Z"')
                self.assertEqual(snapfix.jq(prog, [{"number": 9, "readAt": "2026-11-01T00:00:03Z"}]), '"2026-11-01T00:00:03Z"')
            with open(p, "w", encoding="utf-8") as fh:
                fh.write("not json")
            self.assertEqual(waits([], p), [7], "a file that does not read: the card waits as before")

    def test_queue_cards_split_part(self):
        """Bug caught (#3119): a review follow-up of #7 showed ready on the Board while a split part of #7 was on the
        belt, or queued and ready, though the pick holds it for that part. Its waitsFor names the part's card id while
        the part is in flight or ready, and not once the part landed or was blocked, nor for a part of another issue."""
        fu = {"id": "f1", "card": None, "title": "F", "time": "t1", "body": "Fix it.", "label": "Review follow-up of #7", "parent": 7}
        sp = {"id": "s1", "card": None, "title": "S", "time": "t2", "body": "Do it.", "label": "Split part of #7"}

        def waits(step, e=()):
            rows = [{"card": "cP", "issue": 0, "name": "Split part of #7", "step": step, "result": "", "reason": "", "x": {}},
                    {"card": "cQ", "issue": 0, "name": "Split part of #8", "step": "build", "result": "", "reason": "", "x": {}}]
            return cards.tcqueue([fu, *e], rows, [], None, None, SHUTS, "follow-up", {}, PRIO)[0]["waitsFor"]
        self.assertEqual(waits("build"), ["cP"], "in flight")
        self.assertEqual(waits("landed"), [], "landed")
        self.assertEqual(waits("blocked"), [], "blocked")
        self.assertEqual(waits("landed", [sp]), ["s1"], "a part of #7 queued and ready")
        self.assertEqual(waits("landed", [{**sp, "held": True}]), [], "a held part")
        # Bug caught: a part whose `Depends on:` card landed with a commit main lacks (push off, defaultBranch from
        # before it landed) was read as ready, though testpick() holds it, so the follow-up's row named a part the pick
        # cannot take. The landed row is not done while its sha is off main.
        dep = {**sp, "body": "Depends on: c20261201T000000-ex-1"}
        land = {"card": "c20261201T000000-ex-1", "issue": 0, "name": "Split part of #7", "step": "landed", "sha": "a" * 40,
                "result": "", "reason": "", "x": {}}
        out = cards.tcqueue([fu, dep], [land], [], None, None, SHUTS, "follow-up", {}, PRIO, (), ["a" * 40])
        self.assertEqual([out[0]["waitsFor"], out[1]["waitsFor"]], [[], [1]], "a part waiting on a commit off main (its card shown by number)")
        out = cards.tcqueue([fu, dep], [land], [], None, None, SHUTS, "follow-up", {}, PRIO)
        self.assertEqual([out[0]["waitsFor"], out[1]["waitsFor"]], [["s1"], []], "the same part once main holds the commit")

    def test_queue_cards_unrecorded_split(self):
        """The first slice card of #7, whose split card cX was given back before a split line recorded its plan
        (SPLITUNREC, lib/splithelpers.sh). Bug caught: testpick() holds it, but the Board listed it ready, as its row had no
        wait; it waits on #7 until a card of #7 records the plan (a split line of cX)."""
        sl = {"id": "s1", "card": None, "title": "S", "time": "t1", "label": "Split part of #7",
              "body": "Follow-up of #7: slice 1 of 2. Conveyor card cX split #7.\nDo it."}
        start = {"card": "cX", "issue": 7, "step": "start", "plan": {"parts": 2}}

        def waits(lines):
            return cards.tcqueue([sl], [], [], None, None, SHUTS, "follow-up", {}, PRIO, unrec=cards.unrecorded(lines))[0]["waitsFor"]
        self.assertEqual(waits([start]), [7], "the plan no split line records")
        self.assertEqual(waits([start, {"card": "cX", "issue": 7, "step": "split", "result": "split"}]), [], "the plan recorded")

    def test_waitson(self):
        """Each waiting issue says why each issue it waits on does not move (waitsOn), one of every state; with no pick
        list, control record, open issues or order only the card states remain (bug: the port left waitsOn out)."""
        self.assertEqual(enc(cards.waitson(WQ, WROWS, WUP, {"held": [20]}, WOPEN, "built", SHUTS, YES, LINTYES)), EXPECT["waitson"])
        bare = cards.waitson({**WQ, "order": None}, WROWS, None, None, None, "built", SHUTS, YES, LINTYES)
        self.assertEqual(enc([x["state"] for x in bare["waiting"][0]["waitsOn"]]), EXPECT["waitsonnull"])
        self.assertIsNone(cards.waitson(None, WROWS, WUP, None, WOPEN, "built", SHUTS, YES, LINTYES))
        self.assertEqual(cards.waitson({**WQ, "waiting": None}, WROWS, WUP, None, WOPEN, "built", SHUTS, YES, LINTYES), {**WQ, "waiting": None})

    def test_waitson_filing(self):
        """#8 waits on #7, whose card landed with follow-ups to file (filingstates()), and whose issue a push closed: the
        pick list has no entry for it. Bugs caught: the Board labelled #7 "open, no card"; and once #7's filed line came
        after the open issues' read began, it still said #7 was filing, not that the list must be read again."""
        q = {"order": [], "holding": [], "skipped": [], "waiting": [{"issue": 8, "waitsFor": [7]}]}
        lines = [{"card": "c7", "issue": 7, "step": "landed", "time": "2026-11-10T05:00:00Z", "filing": True, "result": "ok", "reason": ""}]
        filed = {"card": "c7", "issue": 7, "step": "filed", "time": "2026-11-10T05:00:02Z", "followups": [9], "result": "ok", "reason": ""}

        def state(rows):
            now = cards.filingstates(rows, "2026-11-10T05:00:01Z")
            return cards.waitson(q, rows, [], None, [], "built", SHUTS, YES, LINTYES, now)["waiting"][0]["waitsOn"]
        self.assertEqual(state(lines), [{"issue": 7, "state": "filing its follow-ups"}])
        self.assertEqual(state(lines + [filed]), [{"issue": 7, "state": "waiting for a fresh issue list"}])

    def test_wontclose_asked_filed_does_not_hold_dependents(self):
        """Bug caught (h0845c170b29f): wontclose() writes a filed line with only {asked: [...]} before closed.
        filingnow() (jq and Python) and filingstates() treated that line as a recent landing filing and held dependents
        of #7 until a fresher open-issue read, even though no review follow-ups were filed."""
        cs = [
            {"card": "k7", "issue": 7, "step": "picked", "time": "2026-11-01T00:00:00Z"},
            {"card": "k7", "issue": 7, "step": "filed", "time": "2026-11-01T00:00:05Z", "asked": [20]},
            {"card": "k7", "issue": 7, "step": "closed", "time": "2026-11-01T00:00:06Z", "reason": "Won't fix"},
        ]
        iss = [{"number": 8, "body": "Depends on: #7", "readAt": "2026-11-01T00:00:04Z"}]
        args = ("--argjson", "cards", json.dumps(cs))
        self.assertEqual(snapfix.jq(snapfix.quoted("lib/prompts.sh", "DEPS") + " filingnow($cards; readat)", iss, *args), "[]")
        self.assertEqual(cards.filingnow(cs, cards.readat(iss)), [])
        self.assertEqual(cards.filingstates(cs, cards.readat(iss)), {})
        self.assertEqual(snapfix.jq(snapfix.quoted("lib/prompts.sh", "DEPS") + " graph($cards)", iss, *args), '{"8":[]}')
        self.assertEqual(enc(upnext.graph(cs, iss)), '{"8":[]}')

    def test_only_named_shut_dependencies_can_be_removed(self):
        """Offering Remove for a follow-up fails because it is absent from the waiting issue's Depends on line."""
        runs = [snapfix.card(f"s{n}", n, "closed", "2026-11-10T01:00:00Z", "2026-11-10T02:00:00Z", reason="closed by you")
                for n in (80, 82)]
        i = snapfix.inputs(*metrics.cardruns(runs, snapfix.NOW, [], 60, YES))
        i["iss"].append({"number": 81, "title": "waiting", "labels": [], "body": "Depends on: #80, #83"})
        i["q"]["waiting"] = [{"issue": 81, "title": "waiting", "waitsFor": [82, 80]}]
        rows = snapmain.out(i)["needsYou"]["shutDeps"]
        self.assertEqual({x["dependency"]: x["direct"] for x in rows}, {80: True, 82: False})

    def test_shut_dep_parent_part_waits_on_a_chain(self):
        """#81 waits for parent #80, whose card the owner shut; #82, the only open part of #80, is released and waits
        for #86, which waits for #85. Bug caught (review): while #85 builds the chain moves with no step of the owner,
        but shutDeps (snapmain.out()) said #80 cannot land, as #86's state is "waiting for #85". A chain that ends in a
        held #83 does not move: the line stays."""
        runs = [snapfix.card("s80", 80, "closed", "2026-11-10T01:00:00Z", "2026-11-10T02:00:00Z", reason="closed by you"),
                snapfix.card("b85", 85, "build", "2026-11-10T05:00:00Z", None)]
        i = snapfix.inputs(*metrics.cardruns(runs, snapfix.NOW, [], 60, YES))
        i["iss"] += [{"number": 80, "title": "eighty", "labels": [], "body": "", "parts": [{"number": 82, "open": True}]},
                     {"number": 81, "title": "eighty-one", "labels": [], "body": "Depends on: #80"}]

        def deps(end, ctl):
            i["q"]["waiting"] = [{"issue": n, "title": str(n), "waitsFor": [d]} for n, d in ((81, 80), (82, 86), (86, end))]
            i["ua"] = [up(86, waits=[end])]  # the pick list's entry, whose waits give #86's state
            return [(x["issue"], x["dependency"]) for x in snapmain.out({**i, "control": ctl})["needsYou"]["shutDeps"]]
        self.assertEqual(deps(85, {}), [], "a chain that ends in a build")
        self.assertEqual(deps(83, {"held": [83]}), [(81, 80)], "a chain that ends in a held issue")

    def test_shut_dep_parent_part_waits_on_card_id(self):
        """Self-heals entry hcad1a81f56fd. Bug caught: a released part waiting on a running card by ID (Depends on:
        <card>) had that card ID in waitsFor while waitson() puts only issue numbers in waitsOn; moving() dropped the
        part so shutDeps still reported a false dependency-cannot-land line for #81. A blocked card ID does not move."""
        cid = "c20261110T050000-ex-84"
        runs = [snapfix.card("s80", 80, "closed", "2026-11-10T01:00:00Z", "2026-11-10T02:00:00Z", reason="closed by you"),
                snapfix.card(cid, 84, "build", "2026-11-10T05:00:00Z", None),
                snapfix.card("c20261110T050500-ex-87", 87, "blocked", "2026-11-10T05:05:00Z", "2026-11-10T05:10:00Z", reason="failed")]
        i = snapfix.inputs(*metrics.cardruns(runs, snapfix.NOW, [], 60, YES))
        i["iss"] += [{"number": 80, "title": "eighty", "labels": [], "body": "", "parts": [{"number": 82, "open": True}]},
                     {"number": 81, "title": "eighty-one", "labels": [], "body": "Depends on: #80"}]

        def direct(dep):
            i["q"]["waiting"] = [{"issue": 81, "title": "81", "waitsFor": [80]}, {"issue": 82, "title": "82", "waitsFor": [dep]}]
            i["ua"] = []
            return [(x["issue"], x["dependency"]) for x in snapmain.out(i)["needsYou"]["shutDeps"]]

        self.assertEqual(direct(cid), [], "a released part waiting directly on a running card ID")
        self.assertEqual(direct("c20261110T050500-ex-87"), [(81, 80)], "a part waiting on a blocked card ID")
        # Also a chain through #86 waiting on a running card ID (depstate is "waiting for <card-id>", not "#...").
        i["q"]["waiting"] = [{"issue": 81, "title": "81", "waitsFor": [80]}, {"issue": 82, "title": "82", "waitsFor": [86]},
                             {"issue": 86, "title": "86", "waitsFor": [cid]}]
        i["ua"] = [up(86, waits=[cid])]
        self.assertEqual([(x["issue"], x["dependency"]) for x in snapmain.out(i)["needsYou"]["shutDeps"]], [],
                         "a chain ending in a running card ID")

    def test_seats(self):
        """A card row's seats name each seat the rule set and who set it: card for the owner's builder, judge otherwise.
        None with no pick, asked or chosen builder; a row the jq stops on stops the builder (bug: the port
        had no seats, so the Board lost who chose a card's builder)."""
        self.assertEqual(enc([cards.seatsof(r) for r in SEATROWS]), EXPECT["seats"])
        with self.assertRaises(snap.JqError):
            cards.seatsof({"card": "y", "x": "s"})

    def test_built(self):
        """built lists only the labelled issues, by number, each with the time it got the label or null."""
        self.assertEqual(enc(cards.built(ISSUES, "built", SINCE)), EXPECT["built"])
        self.assertEqual(cards.built([], "built", SINCE), [])

    def test_part(self):
        """part: {n, of} counts the slices of the split's last line with the cards a grown part was cut into, and finds
        a part by the card `retry` gave back too; a card no split names, another issue's label, no label or a card that
        is no text get none (bug: a part shown in the wrong place, or out of the grown cards). A part cut from a grown
        change (p4) has grown: true and one the split line names has none (bug: the Board offered Change Done-when on a
        grown part, which partamendon() refuses as no split line names it)."""
        place = cards.places(ROWS, EVERY, TID)
        self.assertEqual(enc([cards.partof(r, label, place) for r, label in PARTS]), EXPECT["part"])
        self.assertEqual(cards.places([], [], {}), {})

    def test_inflight(self):
        """inFlight names only the open cards whose worktree line names its accounts, with those accounts."""
        self.assertEqual(enc(cards.inflight(INROWS)), EXPECT["inflight"])

    def test_accounts(self):
        """accounts: the host file's account names; [] for a file that is missing or whose accounts is no list."""
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        host = os.path.join(d, "host.json")
        self.assertEqual(cards.accounts(host), [])
        for text, want in (('{"accounts":[{"name":"one"},{"name":2},"x",{"name":"two"}]}', ["one", "two"]),
                           ('{"accounts":"x"}', []), ('[]', []), ('{}', []), ("{", [])):
            with open(host, "w", encoding="utf-8") as f:
                f.write(text)
            self.assertEqual(cards.accounts(host), want, text)


class Loaders(unittest.TestCase):
    # A card record line, with its step and sha to fill.
    LINE = '{"card":"c1","issue":5,"step":"%s","time":"2026-11-01T06:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"%s","reason":"","repo":"r"}\n'

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def put(self, name, text):
        with open(os.path.join(self.dir, name), "w", encoding="utf-8") as f:
            f.write(text)

    def test_healthlines(self):
        """The card records and the retried lines are read from the state database in this process, as health reads
        them; a table with no file is no lines (bug: the builders read the records through jq again)."""
        line = self.LINE
        self.put("cards.jsonl", line % ("picked", "") + line % ("landed", "abc"))
        rec, old = snap.healthlines(self.dir)
        self.assertEqual([x["step"] for x in rec], ["picked", "landed"])
        self.assertEqual(rec[1]["sha"], "abc")
        self.assertEqual(old, [])
        self.put("retried.jsonl", line % ("blocked", ""))
        self.assertEqual([x["step"] for x in snap.healthlines(self.dir)[1]], ["blocked"])

    def test_control(self):
        """The control record as ctlread() reads it, the defaults under it; None for one that does not read."""
        facts = control.options(["cap0=6", "nowmax=3", "lanesmax=100", 'lanekinds=["issue"]', "cardidre=^c.*$", "serena=build"], needed=())
        dpath = os.path.join(CONVEYOR, "lib", "control-defaults.json")
        self.put("control.json", '{"held": [3]}')
        self.assertEqual(snap.control(os.path.join(self.dir, "control.json"), dpath, facts)["held"], [3])
        self.put("control.json", "{")
        self.assertIsNone(snap.control(os.path.join(self.dir, "control.json"), dpath, facts))

    def test_no_program(self):
        """Every builder and reader runs in this process: one that starts a program (jq) fails here (bug: a builder
        or reader left on jq, which this test did not call)."""
        def refuse(*_a, **_k):
            raise AssertionError("a builder started a program")
        # A record in each table, so healthlines() parses one under the guard (bug: a parse path that starts jq only
        # when it has records passes on an empty table).
        self.put("cards.jsonl", self.LINE % ("picked", ""))
        self.put("retried.jsonl", self.LINE % ("blocked", ""))
        self.put("control.json", '{"held": [3]}')
        self.put("host.json", '{"accounts": [{"name": "one"}]}')
        facts = control.options(["cap0=6", "nowmax=3", "lanesmax=100", 'lanekinds=["issue"]', "cardidre=^c.*$", "serena=build"], needed=())
        dpath = os.path.join(CONVEYOR, "lib", "control-defaults.json")
        with mock.patch.object(subprocess.Popen, "__init__", refuse), mock.patch.object(os, "system", refuse), \
                mock.patch.object(os, "posix_spawn", refuse), mock.patch.object(os, "posix_spawnp", refuse), mock.patch.object(os, "fork", refuse):
            calls = [lambda: snap.healthlines(self.dir), lambda: snap.control(os.path.join(self.dir, "control.json"), dpath, facts),
                     lambda: cards.queue(UPALL, RW, "area:", "follow-up"), lambda: cards.nextup(UPALL, RW),
                     lambda: cards.waitson(WQ, WROWS, WUP, {"held": [20]}, WOPEN, "built", SHUTS, YES, LINTYES),
                     lambda: cards.queuecards(cards.tcqueue(TCE, TCROWS, TCISS, TCCF, TCCP, SHUTS, "follow-up", TCRULES, PRIO), TCRW,
                                              cards.places(ROWS, EVERY, TID)),
                     lambda: cards.built(ISSUES, "built", SINCE), lambda: [cards.partof(r, label, {}) for r, label in PARTS],
                     lambda: cards.inflight(INROWS), lambda: [cards.seatsof(r) for r in SEATROWS],
                     lambda: cards.accounts(os.path.join(self.dir, "host.json"))]
            got = [f() for f in calls]
        self.assertTrue(all(x is not None for x in got), got)
        self.assertEqual([[x["step"] for x in t] for t in got[0]], [["picked"], ["blocked"]])


if __name__ == "__main__":
    unittest.main()
