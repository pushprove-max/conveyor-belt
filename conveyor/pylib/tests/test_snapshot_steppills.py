# SPDX-License-Identifier: Apache-2.0
"""The model, effort, dollars and CLI of each step the Card Inspector's rows read (#3053): a whole snapshot, assembled
from a state folder and a cards folder (asmfix.py, the fixture it shares with test_snapshot_assemble.py), gives them on the track's records of a
belt card. Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_steppills.py."""
# unit: conveyor/pylib/snapshot/track.py
# unit: conveyor/pylib/snapshot/metrics.py
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/cardruns.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/rowsview.py
import importlib
import json
import os
import shutil
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
OPEN, line = asm.OPEN, asm.line

FOUR = ("model", "effort", "usd", "cli")
FIVE = (*FOUR, "tokens")
# This card's dollars and track records as the snapshot gives them, the Board test's input. Its name holds `fixture`, so
# the test selector reads it as shared data of the tests, not a test file (SHAREDJQ, lib/testrun.sh).
CARD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "steppills-card.fixture.json")


def used(n):
    """A session's tokens and usage of n input and n output tokens."""
    return {"tokens": {"claude": 2 * n, "codex": 0}, "usage": {"input": n, "write": 0, "write1h": 0, "read": 0, "output": n}}


# The open card's lines after its worktree: a Claude build, the tests, a Claude judge and a Codex review of the
# review, its lint, and a fix that runs now (its start line; its live record below).
LINES = [line(OPEN, 5, "brief", "02:02:00"), line(OPEN, 5, "start", "02:02:01", of="build"),
         line(OPEN, 5, "build", "02:20:00", model="claude-opus-5-5", effort="medium", cli="claude", **used(100000)),
         line(OPEN, 5, "test", "02:25:00", result="pass", before="review"), line(OPEN, 5, "start", "02:25:01", of="review"),
         line(OPEN, 5, "judge", "02:29:50", of="review", sec=19, judgedAt="2026-11-10T02:29:40Z", model="claude-opus-5-5",
              effort="medium", cli="claude", **used(1000)),
         line(OPEN, 5, "review", "02:30:00", result="NO-GO", model="gpt-5.6-terra", effort="high", cli="codex",
              tokens={"claude": 0, "codex": 9000}, usage={"input": 8000, "write": 0, "write1h": 0, "read": 0, "output": 1000}),
         line(OPEN, 5, "lint", "02:31:00", result="findings", lint={"asInstalled": True, "commands": [], "gate": "review"}),
         line(OPEN, 5, "start", "02:31:01", of="fix")]
LIVE = {"step": "fix", "at": "2026-11-10T02:31:01Z", "last": "2026-11-10T02:40:00Z", "turns": 3, "model": "claude-opus-5-5",
        "effort": "medium", "seatCli": "claude", "usage": {"input": 5000, "write": 0, "write1h": 0, "read": 0, "output": 500}}


class StepPills(unittest.TestCase):
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)
        self.cards = os.path.join(d, "cards")

    def test_model_steps_reach_the_track_through_the_snapshot(self):
        """Bug caught (#3053): the Inspector's step rows had no model, effort, dollars or CLI, or had them only when the
        track was called on a hand-made card: here the journal lines, the card's priced steps (cardruns) and its live
        record go through the whole snapshot. The build, judge and review records each carry the line's model, its
        effort, the step's dollars and the CLI the line names (the review's codex, from its cli field, though its model
        is gpt); the running fix carries the live record's model, effort, dollars so far and CLI (its seatCli, which
        watch() writes), so a running row that drops cli reads None and fails; the Tests and Lint records carry none of
        the four."""
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + LINES))
        asm.write(os.path.join(self.cards, OPEN + ".live"), json.dumps(LIVE) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        c = next(c for c in json.loads(out)["belt"] if c["card"] == OPEN)
        recs = c["track"]["records"]
        got = {("running" if r["state"] == "now" else r["name"]): [r.get(k) for k in FOUR] for r in recs if any(k in r for k in FOUR)}
        self.assertEqual(list(got), ["building", "review 1 (NO-GO)", "judge", "running"], recs)
        self.assertEqual([v[0:2] + [v[3]] for v in got.values()],
                         [["claude-opus-5-5", "medium", "claude"], ["gpt-5.6-terra", "high", "codex"], ["claude-opus-5-5", "medium", "claude"],
                          ["claude-opus-5-5", "medium", "claude"]], recs)
        # Each priced: the dollars timeline() gives the step (the card's metrics), the running fix's its live dollars so far.
        usd = {s["step"]: s["usd"] for s in c["metrics"]["timeline"]}
        self.assertTrue(all(isinstance(v[2], float) and v[2] > 0 for v in got.values()), got)
        self.assertEqual([got["building"][2], got["judge"][2], got["review 1 (NO-GO)"][2]], [usd["build"], usd["judge"], usd["review"]])
        rows = {r["name"]: r for r in recs}
        self.assertEqual([rows[n]["tokens"] for n in ("building", "judge", "review 1 (NO-GO)")], [200000, 2000, 9000], recs)
        self.assertEqual([k for n in ("tests passed", "lint") for k in FIVE if k in rows[n]], [], "a Tests or Lint record given model fields")
        # The Board's step-pill test (dashboard-view.ct2-step-pills.test.mjs) draws this card from CARD: it must be what
        # the snapshot gives, or the Board test passes on records the snapshot never writes.
        with open(CARD, encoding="utf-8") as f:
            self.assertEqual({"usd": c["usd"], "tokens": c["tokens"], "done": {"usd": c["done"]["usd"], "tokens": c["done"]["tokens"]}, "records": recs},
                             json.load(f), "steppills-card.fixture.json is not the snapshot's card")

    def test_hidden_runs_reach_the_track_through_the_snapshot(self):
        """Bug caught (#3102): the Board's Hidden tests pill (app-steps.js hiddenPill) had nothing to draw: the card rows
        (rowsview.py LOG) or the track's records (track.py lmore) dropped a test line's hidden run, a blocked line's mark
        that a session read the store (its copy of the run, seen true) or a landed line's landedDiffers. Each goes through
        the whole snapshot: the landed card's Tests record has its run whole (2 files, 1 passed, each says), its Landing
        record landedDiffers; the blocked card's record hiddenSeen; a record of no hidden run carries none of the three."""
        run = {"commit": "a" * 40, "patchId": "b" * 40, "pass": False, "seen": True,
               "files": [{"path": "t/a.test.sh", "rc": 0, "seconds": 1, "says": "A cut line keeps its last word."},
                         {"path": "t/b.test.sh", "rc": 1, "seconds": 2, "says": "An empty list draws no row."}]}
        lines = [line(asm.LANDED, 4, "picked", "01:00:00", title="four"), line(asm.LANDED, 4, "test", "02:00:00", result="fail", hidden=run),
                 line(asm.LANDED, 4, "test", "02:30:00", result="pass"),
                 line(asm.LANDED, 4, "landed", "03:00:00", sha="a" * 40, product=True, landedDiffers=True)] + asm.CARDS[2:] + [
                 line(OPEN, 5, "blocked", "02:30:00", result="blocked", reason="r", hidden=run)]
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in lines))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        snap, three = json.loads(out), ("hidden", "hiddenSeen", "landedDiffers")

        def marks(cs, card):
            c = next(c for c in cs or [] if c.get("card") == card)
            return [[r["name"]] + [r.get(k) for k in three] for r in c["track"]["records"] if any(k in r for k in three)]
        self.assertEqual(marks(snap.get("landed"), asm.LANDED), [["tests failed", run, None, None], ["landing", None, None, True]], snap.get("landed"))
        self.assertEqual(marks((snap.get("needsYou") or {}).get("blocked"), OPEN), [["stopped", None, True, None]], snap.get("needsYou"))


    def test_step_tokens_absent_when_unread_or_missing(self):
        """Bug caught (#4985): track.py lmodel() returned 0 for missing/unread tokens (or dropped recorded non-zero
        tokens when one try was unread, E3); jq/track.jq must match."""
        track = importlib.import_module("pylib.snapshot.track")
        snapfix = importlib.import_module("pylib.tests.snapfix")
        ln = {"step": "build", "time": "2026-11-10T02:20:00Z", "cli": "claude"}
        base = {"step": "build", "time": ln["time"], "model": "claude-opus-5-5", "effort": "medium", "usd": 1.0}
        self.assertEqual(track.lmodel(ln, {**base, "tokens": {"claude": 0, "codex": 0}})["tokens"], 0)
        self.assertIsNone(track.lmodel(ln, {**base, "tokens": None})["tokens"])
        self.assertIsNone(track.lmodel(ln, {**base, "tokens": {"claude": 500, "codex": None}})["tokens"])
        self.assertEqual(track.lmodel(ln, {**base, "tokens": {"claude": 500, "codex": 0}, "unread": "partial"})["tokens"], 500)
        self.assertIsNone(track.lmodel(ln, {**base, "tokens": {"claude": 0, "codex": 0}, "unread": "missing"})["tokens"])
        self.assertEqual(track.lmodel(ln, {**base, "usd": None, "tokens": {"claude": 412000, "codex": 0}})["tokens"], 412000)
        prog = snapfix.source("jq/track.jq") + " lmodel(.; .x.log; 0) | .tokens"
        for st, want in [({**base, "tokens": {"claude": 500, "codex": 0}, "unread": "partial"}, 500),
                         ({**base, "tokens": {"claude": 0, "codex": 0}, "unread": "missing"}, None),
                         ({**base, "tokens": {"claude": 0, "codex": 0}}, 0)]:
            self.assertEqual(json.loads(snapfix.jq(prog, {"steps": [st], "x": {"log": [ln]}})), want, st)

    def test_landed_row_carries_tokens_with_safety_checks(self):
        """Bug caught (#4985 E1, F2): landedrow() omitted tokens (hiding totals for pushed cards opened from Landed)
        and omitted reading (showing 0 tokens for a card closed before any model ran, e.g. greenclose())."""
        closed = "c20261110T015000-ex-0"
        part = {"model": "gpt-6.3-astra", "checks": 1, "usage": {"input": 1000, "output": 10, "write": 0, "read": 9000}}
        lines = [line(asm.LANDED, 4, "picked", "01:00:00", title="four"),
                 line(asm.LANDED, 4, "build", "02:00:00", model=part["model"], tokens={"claude": 200, "codex": 1100},
                      usage={"input": 1000, "output": 100, "write": 0, "read": 0},
                      stats={"approvals": {"checks": 1, "parts": [part]}}),
                 line(asm.LANDED, 4, "landed", "03:00:00", sha="a" * 40, product=True),
                 line(closed, 0, "picked", "01:50:00", title="main red", origin="main-red"),
                 line(closed, 0, "closed", "01:51:00", reason="main-red cases now pass")] + asm.CARDS[2:]
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in lines))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        landed = {c["card"]: c for c in json.loads(out)["landed"]}
        row = landed[asm.LANDED]
        self.assertEqual(row["tokens"], {"claude": 200, "codex": 2110}, row)
        self.assertIs(row["reading"], True, row)
        self.assertIs(landed[closed]["reading"], False, landed[closed])


if __name__ == "__main__":
    unittest.main()
