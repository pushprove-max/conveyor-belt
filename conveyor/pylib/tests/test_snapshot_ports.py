# SPDX-License-Identifier: Apache-2.0
"""The ports of the snapshot's jq (pylib/snapshot/): each on fixtures, against the jq it ports run on the same fixtures
(jq/track.jq, jq/metrics.jq with CARDRUNS of lib/snapshot.sh, jq's own sort, group and round), so a card's track, its
metrics and the order of a list are what the Board reads today when Python makes them. jq runs once a case: what the
port must give is what jq gives, not a copy of it kept here. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_ports.py."""
# unit: conveyor/pylib/snapshot/track.py
# unit: conveyor/pylib/snapshot/metrics.py
# unit: conveyor/pylib/snapshot/jqv.py
# unit: conveyor/pylib/snapshot/onmain.py
import importlib
import json
import os
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
track = importlib.import_module("pylib.snapshot.track")
metrics = importlib.import_module("pylib.snapshot.metrics")
jqv = importlib.import_module("pylib.snapshot.jqv")
onmain = importlib.import_module("pylib.snapshot.onmain")
cardruns = importlib.import_module("pylib.cardruns")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc = jqv.enc
NOW, ln, RUNS, SAMPLES = snapfix.NOW, snapfix.ln, snapfix.RUNS, snapfix.SAMPLES


jq, source, quoted = snapfix.jq, snapfix.source, snapfix.quoted


# Cards whose logs take each branch of the two reduces of the track (Seventeen and Six): a card landed, pushed and its
# issue closed after a failed review and its fix; one running after a failed test before the review (pretest), a lint
# gate's fix of the review, a Done-when fix, a rebase and a grown change; one blocked at its dependencies; one of issue
# 0 closed with its follow-ups filed and a test run that reused and ran files again; and a card with no log.
CARDS = [
    {"card": "cA", "issue": 7, "step": "landed", "result": "landed", "title": "t", "x": {"after": "issue", "log": [
        ln("picked", "01:00:00", created="2026-11-09T01:00:00Z"), ln("worktree", "01:01:00", took=5), ln("deps", "01:02:00", took=2),
        ln("brief", "01:03:00", took=1), ln("start", "01:03:01", of="build"), ln("build", "01:20:00", took=900),
        ln("start", "01:20:01", of="review"), ln("review", "01:30:00", took=500, result="fail"), ln("start", "01:30:01", of="fix"),
        ln("fix", "01:40:00", took=400), ln("start", "01:40:01", of="review"), ln("review", "01:50:00", took=300, result="pass"),
        ln("start", "01:50:01", of="test"), ln("test", "02:00:00", took=600, result="pass", wait=10, run=590),
        ln("landed", "02:05:00", took=60), ln("pushed", "02:06:00", took=20, flaky={"files": ["a.test.sh"]}),
        ln("issue", "02:07:00", took=3, result="ok")]}},
    {"card": "cB", "issue": 8, "step": "start", "result": "", "title": "t", "live": {"at": "2026-11-10T03:00:00Z", "files": 3},
     "x": {"log": [
         ln("picked", "02:00:00", created="2026-11-10T01:00:00Z"), ln("worktree", "02:01:00", took=5, reason="kept from cZ"),
         ln("build", "02:10:00", took=500), ln("start", "02:10:01", of="test", before="review"),
         ln("test", "02:20:00", took=600, result="fail", before="review", again=[{"file": "a.test.sh"}]),
         ln("start", "02:20:01", of="fix"), ln("fix", "02:30:00", took=300),
         ln("test", "02:35:00", took=200, result="pass", before="review", ranFiles=["b.test.sh"]),
         ln("start", "02:35:01", of="review"), ln("review", "02:40:00", took=200, result="pass"),
         ln("lint", "02:41:00", result="findings", gate="review"), ln("start", "02:41:01", of="fix"), ln("fix", "02:45:00", took=100),
         ln("fix", "02:46:00", took=50, reason="the Done-when check failed: D2"), ln("start", "02:47:00", of="rebase", took=4),
         ln("rebase", "02:50:00", took=100), ln("grown", "02:51:00", result="split", grown={"files": 30, "after": 12}),
         ln("start", "02:52:00", of="test")]}},
    {"card": "cC", "issue": 9, "step": "blocked", "result": "blocked", "title": "t", "x": {"log": [
        ln("picked", "03:00:00", created="bad"), ln("worktree", "03:01:00", took=5), ln("blocked", "03:02:00", took=7, stop="deps")]}},
    {"card": "cD", "issue": 0, "step": "closed", "result": "closed", "title": "t", "x": {"shut": True, "log": [
        ln("picked", "04:00:00", created="2026-11-10T03:00:00Z"), ln("build", "04:10:00", took=100),
        ln("test", "04:20:00", took=10, result="pass", reused=True, rerun={"n": 1}), ln("filed", "04:30:00", took=9, n=2),
        ln("landed", "04:31:00", took=5), ln("closed", "04:32:00"), ln("issue", "04:33:00", took=1, result="no")]}},
    {"card": "cE", "issue": 10, "step": "picked", "result": "", "title": "t", "x": {"log": [], "at": "landing"}},
]


class Track(unittest.TestCase):
    def test_track_is_jq_track(self):
        # A card's track (the six steps, the 17 of its detail, its label and records) as jq/track.jq gives it: a
        # step read into the wrong place, phase or state shows the Board a step the card did not take.
        prog = source("jq/track.jq") + " map(track($of; $perr))"
        for perr in (None, "main's push failed"):
            want = jq(prog, CARDS, "--argjson", "of", "2", "--argjson", "perr", json.dumps(perr))
            self.assertEqual(enc([track.track(c, 2, perr) for c in CARDS]), want, f"perr={perr!r}")

    def test_reviews_is_jq_reviews(self):
        # The review rounds of a card's log, as the cost rows and the landed rows read them.
        want = jq(source("jq/track.jq") + " map(reviews)", CARDS)
        self.assertEqual(enc([track.reviews(c) for c in CARDS]), want)




class Runs(unittest.TestCase):
    def test_cardruns_is_jq_cardruns(self):
        # Each card with its metrics and its runs' sums, and every wait, as pylib/cardruns.py gets them from jq (METRICS
        # and CARDRUNS): the snapshot's cost, metrics and rates rows are all made of these.
        with tempfile.TemporaryDirectory() as d:
            p = {k: os.path.join(d, k) for k in ("cards", "kept", "out", "prog", "smp")}
            with open(p["cards"], "w", encoding="utf-8") as f:
                f.write("".join(json.dumps(c) + "\n" for c in RUNS))
            with open(p["prog"], "w", encoding="utf-8") as f:
                f.write(source("jq/metrics.jq") + "\n" + quoted("lib/snapshot.sh", "CARDRUNS"))
            with open(p["smp"], "w", encoding="utf-8") as f:
                f.write("".join(json.dumps(s) + "\n" for s in SAMPLES))
            cardruns.main(p["cards"], p["kept"], p["out"], p["prog"], p["smp"], str(NOW), "60", "needs yes:")
            with open(p["out"], encoding="utf-8") as f:
                want = f.read().split("\n")
        out, waits = metrics.cardruns(RUNS, NOW, SAMPLES, 60, "needs yes:")
        self.assertEqual(enc(out), want[0])
        self.assertEqual(enc(waits), want[1])


class Values(unittest.TestCase):
    def test_order_and_numbers_are_jq(self):
        # sort_by, group_by, unique_by and round in jq's order of types and its rounding, tostring as jq writes a
        # number: a list in another order moves the Board's rows, a number written otherwise changes a key.
        xs = [3, None, "b", True, [1], {"a": 1}, 2.5, -2.5, False, "a", 10**15, 0.1 + 0.2, [0], {"a": 0}, -0.5, 1.25]
        want = jq("[sort, (group_by(type) | map(length)), unique_by(type), map(numbers | round), map(tostring)]", xs)
        got = [jqv.sort_by(xs), [len(g) for g in jqv.group_by(xs, lambda v: jqv.jtype(v))], jqv.unique_by(xs, lambda v: jqv.jtype(v)),
               [jqv.jround(v) for v in xs if jqv.isnum(v)], [jqv.tostring(v) for v in xs]]
        self.assertEqual(enc(got), want)

    def test_regex_is_jq(self):
        # test, capture and sub as jq 1.8 reads a regular expression: ^ at the text's start only (a port that read it
        # at each line took a later line of an issue's body for its first), $ and \Z also before a last newline, \z
        # the end, (?m) at each line, and the flags x, i, s (single line) and p (. takes a newline too).
        pats = [("^from: Bo$", ""), ("(?m)^from: (?<l>[A-Za-z]+)$", ""), ("^FROM", "i"), ("Bo\\Z", ""), ("Bo\\z", ""),
                ("Bo$", ""), ("opened.from", "s"), ("opened.from", "p"), ("ann - b", "x"), ("(?s)opened.from", "")]
        for s in ("From: ann-b, who opened\nfrom: Bo\n", "from: Bo"):
            want = jq("[" + ", ".join(f"test({json.dumps(p)}; {json.dumps(fl)})" for p, fl in pats)
                      + ', (capture("(?m)^from: (?<l>[A-Za-z]+)$") // {} | .l), sub("\\\\s+"; "_")]', s)
            got = [jqv.test(s, p, fl) for p, fl in pats] + [(jqv.capture(s, r"(?m)^from: (?<l>[A-Za-z]+)$") or {}).get("l"),
                                                             jqv.sub(s, r"\s+", "_")]
            self.assertEqual(enc(got), want, s)


def diff(path, *hunks, head=()):
    return "\n".join([f"diff --git a/{path} b/{path}", *head, *[y for h in hunks for y in h]]) + "\n"


# The branch added line 2 of a.txt and took out line 5 ("gone") of b.txt, and renamed c.txt to d.txt.
BRANCH = diff("a.txt", ["@@ -1,0 +2 @@", "+new"]) + diff("b.txt", ["@@ -5 +4,0 @@", "-gone"]) + \
    "diff --git a/c.txt b/d.txt\nsimilarity index 90%\nrename from c.txt\nrename to d.txt\n" + diff("e.bin", head=["Binary files a/e.bin and b/e.bin differ"])


class OnMain(unittest.TestCase):
    def test_held(self):
        # Whether main still holds a branch's change (branchon(), lib/snapshot.sh): a card is said to be on main, and
        # Needs you offers to shut it, only while no change of main's undid it.
        cases = {
            "main changed another file": (diff("z.txt", ["@@ -1 +1 @@", "-a", "+b"]), True),
            "main took out the line the branch added": (diff("a.txt", ["@@ -2 +1,0 @@", "-new"]), False),
            "main put back the line the branch took out": (diff("b.txt", ["@@ -4,0 +5 @@", "+gone"]), False),
            "main added the same line elsewhere": (diff("b.txt", ["@@ -9,0 +10 @@", "+gone"]), True),
            "main deleted the renamed file": (diff("d.txt", head=["deleted file mode 100644"]), False),
            "main changed the mode of the file the branch renamed away": (diff("c.txt", head=["old mode 100644", "new mode 100755"]), False),
            "main changed the mode of the renamed file, whose mode the branch kept": (
                diff("d.txt", head=["old mode 100644", "new mode 100755"]), True),
            "main changed the branch's binary file": (diff("e.bin", head=["Binary files a/e.bin and b/e.bin differ"]), False),
            "main is empty": ("", True),
        }
        for name, (mn, want) in cases.items():
            self.assertEqual(onmain.held(BRANCH, mn), want, name)


if __name__ == "__main__":
    unittest.main()
