# SPDX-License-Identifier: Apache-2.0
"""The snapshot's builders (pylib/snapshot/): each part on fixtures, against the part the jq of lib/snapshot.sh and
lib/views.sh made of the same fixtures (EXPECT, written as jq -c writes it), so the Board, watch.py and `foreman status`
read the same fields, in the same order, when the snapshot takes them from Python. Run by conveyor/unit/unit.sh when a
module named below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_parts.py."""
# unit: conveyor/pylib/snapshot/__init__.py
# unit: conveyor/pylib/snapshot/cards.py
# unit: conveyor/pylib/snapshot/health.py
# unit: conveyor/pylib/snapshot/parts.py
# unit: conveyor/pylib/snapshot/stuck.py
import calendar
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
health = importlib.import_module("pylib.snapshot.health")
stuck = importlib.import_module("pylib.snapshot.stuck")
views = importlib.import_module("pylib.views")
control = importlib.import_module("pylib.control")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc = views.enc

NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))
DAY0 = "2026-11-10T"
YES, LINTYES = "needs yes:", "lint yes:"


def up(n, **kw):
    """An issue of the pick list (upnext.jq ... all) that pick would take, kw over it."""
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


def ln(card, issue, step, at, **kw):
    """A line as health reads it (HEALTHLINE)."""
    return {"card": card, "issue": issue, "step": step, "of": None, "time": f"{DAY0}{at}Z", "result": "ok", "followups": None, **kw}


# Card records: cA landed and not pushed, its lint skipped, and two failed pushes after it, the last a failed check whose
# fix is cE; cB blocked for a yes; cC blocked by its review, given back by review-retry (in OLD); cD blocked, then landed;
# cH blocked, then a pushed line (no block: rows.jq's closing line);
# cE a main-red fix building; cF a Tests page card; tests refused and run untimed; two cards the split rule checked; pushes
# into pull requests.
REC = [ln("cA", 1, "picked", "01:00:00"), ln("cA", 1, "lint", "01:30:00", skipped=True), ln("cA", 1, "landed", "02:00:00", sha="s1"),
       ln("cA", 1, "push", "02:10:00", result="fail", sha="s1", reason="r1", kind=None, check=None, log=None),
       ln("cA", 1, "push", "02:20:00", result="fail", sha="s1", reason="r2", kind="check", check="lint", log="/l"),
       ln("cB", 2, "blocked", "03:00:00", reason="needs yes: a visible change"),
       ln("cC", 3, "blocked", "04:00:00", reason="the fix for [P1] x did not hold after 3 rounds"),
       ln("cD", 4, "blocked", "05:00:00", reason="x"), ln("cD", 4, "landed", "06:00:00", sha="s0"),
       ln("cE", 0, "picked", "07:00:00", mainRed="abcdef0123456789"), ln("cE", 0, "start", "07:01:00", of="build"),
       ln("cF", 0, "picked", "07:10:00", testFile="t/x.test.sh"),
       ln("cG", 5, "test", "08:00:00", refused="too big"), {**ln("cG", 5, "test", "x", refused="old"), "time": "2026-11-08T08:00:00Z"},
       ln("cG", 5, "test", "08:30:00", result="pass", times=None), ln("cG", 5, "test", "08:40:00", result="fail", selected={"files": 2}),
       ln("cG", 5, "test", "08:50:00", result="pass", selected={"files": 0}),
       ln("cS", 9, "split", "09:00:00", result="kept"), ln("cS", 9, "worktree", "09:01:00"),
       ln("cS", 9, "review", "09:30:00", result="NO-GO", accepted=0), ln("cS", 9, "fix", "09:40:00"),
       ln("cT", 10, "split", "09:50:00", result="split"),
       ln("cA", 1, "pushed", "10:00:00", pr=40, flaky={"files": ["a.test.sh"], "issues": [7, 8]}),
       ln("cD", 4, "pushed", "10:10:00", pr=41), ln("cX", 6, "pushed", "10:20:00", pr=39),
       ln("cH", 7, "blocked", "11:00:00", reason="z"), ln("cH", 7, "pushed", "11:05:00")]
OLD = [ln("cC0", 3, "blocked", "00:30:00", reason="y", retriedAt="2026-11-10T03:30:00Z", retriedBy="review-retry"),
       ln("cF0", 0, "picked", "00:10:00", noIssue="Card: tidy")]
AHEAD = {"s1"}
CTL = {"held": [8], "rules": {"push": True}}
RED = [{"check": "lint", "card": "cE"}, {"check": "other", "card": None}]
# The fix of the failed check not picked yet, while the loop is paused: the owner must act.
RED2 = [{"check": "lint", "card": None}]
CTX = {"loop": True, "state": "running", "ctl": CTL}
LP = {"number": 41, "url": "u", "merge": "m", "carried": ["cZ", "cD"]}
LM = {"number": 40, "merged": "2026-11-10T10:30:00Z", "carried": ["cD"]}
STOPTEXT = "100\t\t1793000000\n100\tcA\t1793000000\n200\tcA\t1793000100\n300\tcB\t1793000200\n"
TREES = {"100": [100, 101], "200": [200, 201], "300": [300]}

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


# The seats of each kind of pick: the owner's builder (with a promoted judge), a trial at its own effort and at the
# choice's, a promoted builder, the Judge's own choice with judged unset, judged, not judged, the rule off, a choice the
# Judge did not make, a failed pick, a promoted reviewer with the rule off; then the rows with no seats: no pick, no
# asked, no choice, a choice with no model.
SEATROWS = [pick(by="owner", seats={"judge": {"model": "jp", "effort": "x"}}), pick(trial=True, trialEffort="low"), pick(trial=True),
            pick(promoted=True), pick(choice={"model": "m1", "effort": "high"}), pick(judged=True), pick(judged=False),
            pick(mode="off"), pick(), pick(choice={"model": "m1", "effort": "high"}, asked={"builder": {"model": "m1", "effort": "high"}, "failed": "x"}),
            pick(seats={"reviewer": {"model": "rp"}}, mode="off"), {"card": "n", "x": {}}, pick(asked=None), pick(choice=None),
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
    "lineparts": ('{"blocked":[{"card":"cC","issue":3,"reason":"the fix for [P1] x did not hold after 3 rounds","since":"2026-1'
        '1-10T04:00:00Z","reviewRetried":true}],"waiting":[{"card":"cB","issue":2,"reason":"needs yes: a visible chan'
        'ge","since":"2026-11-10T03:00:00Z"}],"unpushed":[{"card":"cA","issue":1,"sha":"s1","since":"2026-11-10T02:00'
        ':00Z"}],"pushFailingSince":"2026-11-10T02:10:00Z","pushFails":2,"pushFlaky":{"time":"2026-11-10T10:00:00Z","'
        'card":"cA","issue":1,"files":["a.test.sh"],"issues":[7,8],"held":[8]},"refused":[{"card":"cG","issue":5,"rea'
        'son":"too big","since":"2026-11-10T08:00:00Z"}],"untimed":2,"split":{"kept":{"cards":1,"reviewed":1,"go":1,"'
        'fixes":1},"wouldSplit":{"cards":0,"reviewed":0,"go":0,"fixes":0},"split":1},"unchecked":1}'),
    "lineparts0": ('{"blocked":[],"waiting":[],"unpushed":[],"pushFailingSince":null,"pushFails":0,"pushFlaky":null,"refused":[]'
        ',"untimed":0,"split":null,"unchecked":0}'),
    "pusherror": ('{"time":"2026-11-10T02:20:00Z","sha":"s1","reason":"r2","kind":"check","check":"lint","card":"cA","issue":1,'
        '"log":"/l","fix":{"card":"cE","issue":0,"state":"build","needsYou":false}}'),
    "pusherror2": ('{"time":"2026-11-10T02:20:00Z","sha":"s1","reason":"r2","kind":"check","check":"lint","card":"cA","issue":1,'
        '"log":"/l","fix":{"card":null,"state":"queued","needsYou":true}}'),
    "landing": ('[{"number":41,"url":"u","merge":"m","carried":["cZ","cD"],"cards":2},{"number":40,"merged":"2026-11-10T10:30'
        ':00Z","issues":[1,4,6],"cards":["cA","cD","cX"]}]'),
    "names": '[{"card":"cE","x":[{"card":"cF0","name":"Card: tidy"}],"name":"Main is red (abcdef012345)"},{"card":"cA"}]',
    "stopped": ('{"engine":{"pid":100,"since":"2026-10-26T07:33:20Z","pids":[100,101]},"cards":{"cA":{"pid":100,"of":"engine"'
        ',"since":"2026-10-26T07:33:20Z","own":{"pid":200,"since":"2026-10-26T07:35:00Z","pids":[200,201]}},"cB":{"pi'
        'd":300,"of":"card","since":"2026-10-26T07:36:40Z","pids":[300]}}}'),
    "cores": ('[{"reserved":[2,3],"slots":6,"unavailable":null},{"reserved":[],"slots":null,"unavailable":"taskset (util-li'
        'nux) is not installed"},{"used":1,"of":4},null]'),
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
    "seats": ('[{"builder":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"on","run":{"builder":{"model":"'
        'm2","effort":"medium","by":"card"},"reviewer":{"model":"r1","effort":null,"by":"judge"},"judge":{"model":"jp'
        '","effort":"x","by":"promoted"}}},{"builder":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode"'
        ':"on","run":{"builder":{"model":"m2","effort":"low","by":"trial"},"reviewer":null,"judge":null}},{"builder":'
        '{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"on","run":{"builder":{"model":"m2","effort"'
        ':"medium","by":"trial"},"reviewer":null,"judge":null}},{"builder":{"model":"m1","effort":"high"},"reviewer":'
        '{"model":"r1"},"mode":"on","run":{"builder":{"model":"m2","effort":"medium","by":"promoted"},"reviewer":{"mo'
        'del":"r1","effort":null,"by":"judge"},"judge":null}},{"builder":{"model":"m1","effort":"high"},"reviewer":{"'
        'model":"r1"},"mode":"on","run":{"builder":{"model":"m1","effort":"high","by":"judge"},"reviewer":{"model":"r'
        '1","effort":null,"by":"judge"},"judge":null}},{"builder":{"model":"m1","effort":"high"},"reviewer":{"model":'
        '"r1"},"mode":"on","run":{"builder":{"model":"m2","effort":"medium","by":"judge"},"reviewer":{"model":"r1","e'
        'ffort":null,"by":"judge"},"judge":null}},{"builder":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"}'
        ',"mode":"on","run":{"builder":null,"reviewer":{"model":"r1","effort":null,"by":"judge"},"judge":null}},{"bui'
        'lder":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"off","run":{"builder":null,"reviewer"'
        ':null,"judge":null}},{"builder":{"model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"on","run":{'
        '"builder":null,"reviewer":{"model":"r1","effort":null,"by":"judge"},"judge":null}},{"builder":{"model":"m1",'
        '"effort":"high"},"failed":"x","mode":"on","run":{"builder":null,"reviewer":null,"judge":null}},{"builder":{"'
        'model":"m1","effort":"high"},"reviewer":{"model":"r1"},"mode":"off","run":{"builder":null,"reviewer":{"model'
        '":"rp","effort":null,"by":"promoted"},"judge":null}},null,null,null,null]'),
}
EXPECT = {k: v.replace("T200", "t" * 200) for k, v in EXPECT.items()}


class Cards(unittest.TestCase):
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

    def test_waitson(self):
        """Each waiting issue says why each issue it waits on does not move (waitsOn), one of every state; with no pick
        list, control record, open issues or order only the card states remain (bug: the port left waitsOn out)."""
        self.assertEqual(enc(cards.waitson(WQ, WROWS, WUP, {"held": [20]}, WOPEN, "built", SHUTS, YES, LINTYES)), EXPECT["waitson"])
        bare = cards.waitson({**WQ, "order": None}, WROWS, None, None, None, "built", SHUTS, YES, LINTYES)
        self.assertEqual(enc([x["state"] for x in bare["waiting"][0]["waitsOn"]]), EXPECT["waitsonnull"])
        self.assertIsNone(cards.waitson(None, WROWS, WUP, None, WOPEN, "built", SHUTS, YES, LINTYES))
        self.assertEqual(cards.waitson({**WQ, "waiting": None}, WROWS, WUP, None, WOPEN, "built", SHUTS, YES, LINTYES), {**WQ, "waiting": None})

    def test_seats(self):
        """A card row's seats name each seat the rule set and who set it: card for the owner's builder, trial, promoted
        and judge; None with no pick, asked or chosen builder; a row the jq stops on stops the builder (bug: the port
        had no seats, so the Board lost who chose a card's builder)."""
        self.assertEqual(enc([cards.seatsof(r) for r in SEATROWS]), EXPECT["seats"])
        for r in (pick(seats="x"), {"card": "y", "x": "s"}):
            with self.assertRaises(snap.JqError, msg=r):
                cards.seatsof(r)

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


class Health(unittest.TestCase):
    def test_lineparts(self):
        """The parts of health made of the card lines: a block for a yes apart from the others, review-retry's give-back
        read from the retried lines, a block a landing followed left out, the unpushed landing and the failed pushes
        after it, the refusals and flaky pushes of the 24 hours alone, untimed, split and unchecked."""
        self.assertEqual(enc(health.lineparts(REC, OLD, AHEAD, NOW, CTL, YES, LINTYES)), EXPECT["lineparts"])

    def test_push_after_failed_filing_stays_blocked(self):
        """Bug caught: a card that landed, then failed to file its follow-ups (a blocked line with filing: landfile(),
        lib/cardland.sh), then pushed was read as landed, so the Foreman's blocked list dropped it. A blocked line with
        no filing before a push (a loop restart blocked a card that had landed) still does not count. Bug caught too: a
        filing failure recorded before blocked lines had filing (cH: no filing, the filing failure's reason) was dropped."""
        why = {5: "r5", 6: "r6", 7: "the card landed, but the engine could not file its follow-ups. The findings are in the kept review: x"}
        rec = [ln(c, n, s, at, **kw) for c, n in (("cF", 5), ("cG", 6), ("cH", 7)) for s, at, kw in
               (("landed", "01:00:00", {"sha": "s", "filing": True}), ("blocked", "01:01:00", {"reason": why[n], "filing": True if n == 5 else None}),
                ("pushed", "01:02:00", {}))]
        self.assertEqual([[b["card"], b["reason"]] for b in health.blocks(health.cards(rec), rec, [])], [["cF", "r5"], ["cH", why[7]]])

    def test_holder_state_skips_fit_and_land(self):
        """Bug caught: holder() took a card's state from its raw last line, so a main-red fix card given a
        fit line (or a refused land line) showed as "fit" or "land" in pushError.fix and in a stuck card's waitsOn until
        its next line. Those lines leave the card at its stage (rowsview.NOTL), as the rows readers read it: the state
        is that stage. A card of NOTL lines alone keeps its last line's step."""
        rec = [ln("cR", 9, "picked", "01:00:00"), ln("cR", 9, "start", "01:01:00", of="build"),
               ln("cR", 9, "fit", "01:02:00", fitKind="clean"), ln("cR", 9, "land", "01:03:00", result="refused"),
               ln("cS", 8, "build", "01:00:00"), ln("cS", 8, "loopend", "01:01:00"),
               ln("cT", 7, "fit", "01:00:00", fitKind="clean")]
        for name, cs in (("health.cards", health.cards(rec)), ("stuck.opencards", stuck.opencards(rec, {}, {}, {}))):
            with self.subTest(name):
                self.assertEqual([health.holder(c, cs, [])["state"] for c in ("cR", "cS", "cT")], ["build", "build", "fit"])

    def test_lineparts_empty(self):
        """No card lines: every list empty, split null (bug: a builder that reads the first line of none)."""
        self.assertEqual(enc(health.lineparts([], [], set(), NOW, None, YES, LINTYES)), EXPECT["lineparts0"])

    def test_pusherror(self):
        """pushError names the last failed push and, for a failed check, the main-red card that fixes it (building: the
        loop acts) or that it is queued while the loop is paused (the owner must act); none while every landing is pushed."""
        self.assertEqual(enc(health.pusherror(REC, OLD, AHEAD, RED, CTX)), EXPECT["pusherror"])
        self.assertEqual(enc(health.pusherror(REC, OLD, AHEAD, RED2, {**CTX, "state": "paused"})), EXPECT["pusherror2"])
        self.assertIsNone(health.pusherror(REC, OLD, set(), RED, CTX))

    def test_landing(self):
        """landingPr counts its cards once each, its pushes and those it carries; landingMerged closes the issues of the
        pushes up to it and of the cards it carried, and names those cards (a fix card with no issue has only its ID)."""
        self.assertEqual(enc([health.landingpr(REC, LP), health.landingmerged(REC, LM)]), EXPECT["landing"])
        self.assertEqual([health.landingpr(REC, None), health.landingmerged(REC, None)], [None, None])

    def test_names(self):
        """A card with no issue is named from its picked line, the retried lines' too, on every object that names it."""
        nm = health.names(REC, OLD)
        self.assertEqual(enc(health.withnames([{"card": "cE", "x": [{"card": "cF0", "name": "old"}]}, {"card": "cA"}], nm)), EXPECT["names"])

    def test_stopped(self):
        """The stopped engine, a card under it with its own process stopped too, and a card stopped alone, each with the
        stopped processes under it; none stopped is the empty record."""
        self.assertEqual(enc(health.stopped(STOPTEXT, "100", TREES)), EXPECT["stopped"])
        self.assertEqual(enc(health.stopped("", "", {})), '{"engine":null,"cards":{}}')

    def test_cores_and_slots(self):
        """cores and testSlots, read or not."""
        self.assertEqual(enc([health.cores(["2", "3", ""], 6, ""), health.cores([], None, "taskset (util-linux) is not installed"),
                              health.testslots(1, 4), health.testslots(None, None)]), EXPECT["cores"])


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
                     lambda: cards.accounts(os.path.join(self.dir, "host.json")),
                     lambda: health.lineparts(REC, OLD, AHEAD, NOW, CTL, YES, LINTYES), lambda: health.pusherror(REC, OLD, AHEAD, RED, CTX),
                     lambda: health.landingpr(REC, LP), lambda: health.landingmerged(REC, LM),
                     lambda: health.withnames([{"card": "cE"}], health.names(REC, OLD)), lambda: health.stopped(STOPTEXT, "100", TREES),
                     lambda: health.cores(["2"], 6, ""), lambda: health.testslots(1, 4)]
            got = [f() for f in calls]
        self.assertTrue(all(x is not None for x in got), got)
        self.assertEqual([[x["step"] for x in t] for t in got[0]], [["picked"], ["blocked"]])


class Priced(unittest.TestCase):
    def test_price_table_that_cannot_run_leaves_every_dollar_out(self):
        """Bug: when the price table (dashboard_limit.py, loaded by healthin.dashboard) cannot be run, the snapshot
        failed, or kept the dollars a card's line or its running step carried. priced() gives each row with no dollars
        (the card's, each step's and live's) and no prices part, and says it priced nothing, so the totals are null.
        Here, not in views.test.sh: the snapshot loads the script in its own process, so no stub on PATH can stop it."""
        parts = importlib.import_module("pylib.snapshot.parts")
        rows = [{"card": "c1", "usd": 2.0, "steps": [{"step": "build", "usd": 1.5}, {"step": "review", "usd": 0.5}]},
                {"card": "c2", "usd": 1.0, "steps": [], "live": {"step": "build", "usd": 1.0}},
                {"card": "c3", "usd": None}]
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(get=lambda k: None, clock=lambda: NOW, host=os.path.join(d, "host.json"), main=d, home=d,
                          state=os.path.join(d, "STATE"))
            with mock.patch.object(parts.healthin, "dashboard", side_effect=OSError("dashboard_limit.py does not load")):
                got = parts.priced(f, rows)
        self.assertEqual(got, ([{"card": "c1", "usd": None, "steps": [{"step": "build", "usd": None}, {"step": "review", "usd": None}]},
                                {"card": "c2", "usd": None, "steps": [], "live": {"step": "build", "usd": None}},
                                {"card": "c3", "usd": None, "steps": []}], None, False))


class Reports(unittest.TestCase):
    def test_index_is_no_report_and_gives_what_each_found(self):
        """Bugs: the research lane's reports/INDEX.md, which each session adds its report to, listed as a report, so
        Start plan's Research report could fill the brief from the index; and a report with no word of what it found,
        so its brief carried only a path the planner's worktree of main has not. found is the report's index line; a
        report the index has no line for, or a line of another shape, has none."""
        parts = importlib.import_module("pylib.snapshot.parts")
        index = ("2026-12-05 reports/2026-12-05/queue.md Reduce queue snapshot latency on 500-issue repos.\n"
                 "2026-12-05 2026-12-05/plain.md\nnot a line of the index\n")
        with tempfile.TemporaryDirectory() as d:
            rw = os.path.join(d, "research")
            os.makedirs(os.path.join(rw, "reports", "2026-12-05"))
            for rel, text, t in (("2026-12-05/queue.md", "# Queue latency\n", NOW - 60), ("2026-12-05/plain.md", "x\n", NOW - 30),
                                 ("INDEX.md", index, NOW)):
                with open(os.path.join(rw, "reports", rel), "w", encoding="utf-8") as fh:
                    fh.write(text)
                os.utime(os.path.join(rw, "reports", rel), (t, t))
            with open(os.path.join(d, "host.json"), "w", encoding="utf-8") as fh:
                fh.write(json.dumps({"records": [{"repo": "ex", "main": d, "lanes": {"research": {"worktree": rw}}}]}))
            got = parts.reports(mock.Mock(host=os.path.join(d, "host.json"), main=d, home=d))
        self.assertEqual(got, [{"path": "reports/2026-12-05/plain.md", "title": ""},
                               {"path": "reports/2026-12-05/queue.md", "title": "Queue latency",
                                "found": "Reduce queue snapshot latency on 500-issue repos."}])

    def test_every_report_is_listed(self):
        """Bug: the list was cut to the newest 50, so after the lane wrote 51 reports in its dated folders the oldest
        could not be picked in Start plan's Research report (the old text field took its path)."""
        parts = importlib.import_module("pylib.snapshot.parts")
        with tempfile.TemporaryDirectory() as d:
            rw = os.path.join(d, "research")
            for i in range(51):
                p = os.path.join(rw, "reports", f"2026-11-{1 + i % 30:02d}", f"r{i:02d}.md")
                os.makedirs(os.path.dirname(p), exist_ok=True)
                with open(p, "w", encoding="utf-8") as fh:
                    fh.write(f"# Report {i}\n")
                os.utime(p, (NOW - 1000 + i, NOW - 1000 + i))
            with open(os.path.join(d, "host.json"), "w", encoding="utf-8") as fh:
                fh.write(json.dumps({"records": [{"repo": "ex", "main": d, "lanes": {"research": {"worktree": rw}}}]}))
            got = parts.reports(mock.Mock(host=os.path.join(d, "host.json"), main=d, home=d))
        self.assertEqual(len(got), 51)
        self.assertEqual(got[-1], {"path": "reports/2026-11-01/r00.md", "title": "Report 0"})


class WholeRuns(unittest.TestCase):
    def test_runs_are_the_last_ten_newest_first(self):
        """Bug (#3062): the snapshot gave no list of whole-suite runs, so the Board could show only one starter's last
        run. fullTest.runs is the 10 latest runs of CARDS/suite-runs.jsonl by their end (time), newest first, and of lines
        of one time the last in the file comes first: of 12 lines with no time (a bad one among them, left out), runs 12
        down to 3; the oldest ones, or the file's order, would fail it."""
        parts = importlib.import_module("pylib.snapshot.parts")
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "suite-runs.jsonl"), "w", encoding="utf-8") as fh:
                fh.write("".join(f'{{"n": {i}, "kind": "release"}}\n' for i in range(1, 7)) + "not json\n"
                         + "".join(f'{{"n": {i}, "kind": "full test"}}\n' for i in range(7, 13)))
            f = mock.Mock(cards=d, path=lambda k: os.path.join(d, "fulltest.jsonl"), get=lambda k: None)
            with mock.patch.object(parts, "pk", return_value="true"):
                runs = parts.fulltest(f)["runs"]
        self.assertEqual([r["n"] for r in runs], list(range(12, 2, -1)))

    def test_no_file_gives_an_empty_list(self):
        """Bug (#3062): a project with no suite-runs.jsonl yet (an engine before it) must get [], not None or an error,
        so the Board falls back to fullTest.last."""
        parts = importlib.import_module("pylib.snapshot.parts")
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(cards=d, path=lambda k: os.path.join(d, "fulltest.jsonl"), get=lambda k: None)
            with mock.patch.object(parts, "pk", return_value=""):
                self.assertEqual(parts.fulltest(f)["runs"], [])

    def test_a_run_found_late_goes_by_its_end(self):
        """Bug (#3062 follow-up review E1): a release killed in its suite, recorded when release-prep ran again after a
        full test had ended, is appended after that later run; the file's order put the older end first. Newest end
        first: the full test (12:00), then the recovered release (11:00), then the oldest (10:00)."""
        parts = importlib.import_module("pylib.snapshot.parts")
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "suite-runs.jsonl"), "w", encoding="utf-8") as fh:
                fh.write('{"n": 1, "time": "2026-12-07T10:00:00Z"}\n{"n": 2, "time": "2026-12-07T12:00:00Z"}\n'
                         '{"n": 3, "time": "2026-12-07T11:00:00Z"}\n')
            self.assertEqual([r["n"] for r in parts.wholeruns(d)], [2, 3, 1])


if __name__ == "__main__":
    unittest.main()
