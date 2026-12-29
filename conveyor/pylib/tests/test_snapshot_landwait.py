# SPDX-License-Identifier: Apache-2.0
"""A belt card's done.step (beltrow(), pylib/snapshot/snapbelt.py): the step it has begun that Stop now lets it finish
(halt(), lib/runjobs.sh), which the Board's and Pulse's Stop now count reads (stays). A whole snapshot, assembled from a
state folder and a cards folder (asmfix.py). Run by conveyor/unit/unit.sh when a module named below changes, or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_landwait.py."""
# unit: conveyor/pylib/snapshot/snapbelt.py
# unit: conveyor/pylib/snapshot/snapdefs.py
# unit: conveyor/pylib/snapshot/assemble.py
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
LANDS, SEAT = "c20261110T030000-ex-11", "c20261110T031000-ex-12"

# OPEN waits for another card's landing turn (an old land start line marked waitFor turn); LANDS
# has begun its landing; SEAT began its landing and then waits for its seat's CLI (seatwait(), lib/control.sh: its
# live record names the CLI).
LINES = [line(OPEN, 5, "start", "02:30:00", of="land", waitFor="turn"),
         line(LANDS, 11, "picked", "03:00:00", title="eleven"), line(LANDS, 11, "start", "03:30:00", of="land"),
         line(SEAT, 12, "picked", "03:10:00", title="twelve"), line(SEAT, 12, "start", "03:40:00", of="land")]


class LandWait(unittest.TestCase):
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)
        self.cards = os.path.join(d, "cards")

    def test_live_review_keeps_finished_build_safety_tokens(self):
        stream = importlib.import_module("pylib.watch").Stream
        part = {"model": "gpt-6.3-astra", "checks": 1, "usage": {"input": 1000, "output": 10, "write": 0, "read": 9000}}
        build = line(OPEN, 5, "build", "02:02:00", model=part["model"], tokens={"claude": 0, "codex": 1100},
                     usage={"input": 1000, "output": 100, "write": 0, "read": 0},
                     stats={"approvals": {"checks": 1, "parts": [part]}})
        start = line(OPEN, 5, "start", "02:03:00", of="review")
        asm.write(os.path.join(self.st, "cards.jsonl"), "\n".join(asm.CARDS + [build, start]) + "\n")
        live = {"step": "review", "at": "2026-11-10T02:03:00Z", "model": part["model"], "usage": {"input": 20, "output": 5}}
        asm.write(os.path.join(self.cards, OPEN + ".live"), json.dumps(live) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        row = next(c for c in json.loads(out)["belt"] if c["card"] == OPEN)
        self.assertEqual(row["tokens"]["codex"], 2135)
        self.assertEqual(stream.lay(live, row["done"], {})["tokens"], row["tokens"])

    def test_a_card_waiting_at_its_land_step_has_no_done_step(self):
        """Bug caught: a card that waits at its land step for the landing turn (or for its seat's CLI) had done.step
        land, so the Board and Pulse counted it among the cards Stop now leaves running, though halt() stops it and
        puts its issue back in the queue: `Stop now: requeue N` named too few cards. A card that lands, not waiting,
        keeps done.step land."""
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + LINES))
        asm.write(os.path.join(self.cards, SEAT + ".live"), json.dumps({"step": "land", "at": "2026-11-10T03:40:00Z", "cli": "codex"}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        got = {c["card"]: c["done"]["step"] for c in json.loads(out)["belt"]}
        self.assertEqual(got, {OPEN: None, LANDS: "land", SEAT: None}, out[:800])

    def test_a_stale_wait_on_a_card_that_waits_on_it_shows_as_none(self):
        """Bug caught: LANDS waited on SEAT at its claim; SEAT then began to wait on LANDS (its live at 03:45) after
        LANDS last wrote its live record (03:44). Each card writes only its own record, so `foreman status` read both
        waits and showed the two cards waiting on each other. LANDS's stale wait shows as none; SEAT's stays."""
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + LINES))
        live = {LANDS: ("2026-11-10T03:35:00Z", "2026-11-10T03:44:00Z", SEAT), SEAT: ("2026-11-10T03:45:00Z", "2026-11-10T03:46:00Z", LANDS)}
        for c, (at, last, on) in live.items():
            asm.write(os.path.join(self.cards, c + ".live"), json.dumps({"step": "land", "at": at, "last": last, "turns": 0,
                                                                         "waits": {"on": on, "paths": ["a.txt"]}}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        got = {c["card"]: (c["step"], (c["waitsOn"] or {}).get("card")) for c in json.loads(out)["belt"] if c["card"] in live}
        self.assertEqual(got, {LANDS: ("landing", None), SEAT: ("waiting", LANDS)}, out[:800])

    def test_lint_and_tests_after_fix_do_not_show_a_second_review(self):
        lines = []
        for card, issue in [(LANDS, 11), (SEAT, 12)]:
            lines.extend([line(card, issue, "picked", "03:00:00"), line(card, issue, "review", "03:01:00", result="NO-GO"),
                          line(card, issue, "start", "03:02:00", of="fix"), line(card, issue, "fix", "03:03:00"),
                          line(card, issue, "start", "03:04:00", of="lint", before="review")])
        lines.extend([line(SEAT, 12, "lint", "03:05:00", result="pass"),
                      line(SEAT, 12, "start", "03:06:00", of="test", before="review")])
        asm.write(os.path.join(self.st, "cards.jsonl"), "\n".join(asm.CARDS + lines) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        got = {c["card"]: (c["step"], c["review"], c["track"]["label"], c["track"]["steps"][1]["n"])
               for c in json.loads(out)["belt"] if c["card"] in (LANDS, SEAT)}
        self.assertEqual(got, {LANDS: ("lint", None, "lint", 1), SEAT: ("tests", None, "tests", 1)})

    def test_lint_start_without_live_output_is_not_build_and_landing_lint_shows_its_wait(self):
        lines = [line(LANDS, 11, "picked", "03:00:00", title="eleven"),
                 line(LANDS, 11, "start", "03:30:00", of="lint", before="review"),
                 line(SEAT, 12, "picked", "03:10:00", title="twelve"),
                 line(SEAT, 12, "start", "03:40:00", of="lint")]
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + lines))
        action = "waiting for a test slot (1 of 1 in use)"
        asm.write(os.path.join(self.cards, SEAT + ".live"), json.dumps({
            "step": "lint", "last": "2026-11-10T03:44:00Z",
            "turns": 0, "waitFor": "slot", "action": action}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        rows = {c["card"]: c for c in json.loads(out)["belt"]}
        row = rows[SEAT]
        self.assertIsNone((rows[LANDS]["live"] or {}).get("action"))
        self.assertEqual(rows[LANDS]["stepAt"], "2026-11-10T03:30:00Z")
        self.assertEqual((rows[LANDS]["step"], row["step"], row["live"]["action"]), ("lint", "lint", action))
        # A later command's wait must not restart either clock.
        self.assertEqual((row["stepAt"], row["track"]["since"]), ("2026-11-10T03:40:00Z",) * 2)

    def test_lint_findings_do_not_jump_to_land_before_the_fix(self):
        lines = [line(SEAT, 12, "picked", "03:10:00", title="twelve"), line(SEAT, 12, "review", "03:30:00", result="GO"),
                 line(SEAT, 12, "start", "03:40:00", of="lint"),
                 line(SEAT, 12, "lint", "03:40:05", result="findings", lint={"asInstalled": True, "commands": [], "gate": "land"})]
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + lines))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        t = next(c["track"] for c in json.loads(out)["belt"] if c["card"] == SEAT)
        self.assertEqual((t["label"], t["at"], t["steps"][3].get("ready"), t["steps"][4]["state"]),
                         ("Lint: fix starts", 3, True, "todo"))

    def test_skip_rule_keeps_post_review_fit_off_test(self):
        # A lost control rule makes the track prepare for a Test step that will never run.
        lines = [line(SEAT, 12, "picked", "03:10:00", title="twelve"), line(SEAT, 12, "review", "03:30:00", result="GO"),
                 line(SEAT, 12, "start", "03:40:00", of="fit")]
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + lines))
        asm.write(os.path.join(self.st, "control.json"), json.dumps({"rules": {"testskip": True}}))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        t = next(c["track"] for c in json.loads(out)["belt"] if c["card"] == SEAT)
        self.assertEqual((t["at"], t["steps"][4].get("ready")), (4, True))

    def test_fix_wait_names_the_run_instead_of_a_generic_turn(self):
        wait = line(LANDS, 11, "start", "03:31:00", of="land", waitFor="turn", healsFix=True)
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + LINES + [wait]))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        card = next(c for c in json.loads(out)["belt"] if c["card"] == LANDS)
        self.assertEqual(card["track"]["label"], "waits for the Self-heals fix run to land")
        self.assertIsNone(card["done"]["step"])

    def test_a_wait_at_the_claim_is_named_on_the_track(self):
        """Bug caught: a card that waits on another card at its claim (settle(), lib/claim.sh: a plain land start line,
        the wait in its live record) drew Land running as "landing", not getting ready with the wait named."""
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + LINES))
        asm.write(os.path.join(self.cards, SEAT + ".live"), json.dumps({"step": "land", "at": "2026-11-10T03:40:00Z", "last": "2026-11-10T03:41:00Z",
                                                                        "turns": 0, "waits": {"on": LANDS, "paths": ["a.txt"]}}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        t = next(c["track"] for c in json.loads(out)["belt"] if c["card"] == SEAT)
        self.assertEqual([t["label"], t["steps"][4]["state"], t["steps"][4].get("ready")],
                         ["waiting on a card that changes the same files", "now", True], out[:800])

    def test_retried_card_keeps_earlier_run_dollars_before_live_usage(self):
        """Self-heals entry h0ab42d298c2c. Bug caught: when a retried card starts a new run before reporting live
        usage, its own steps list is empty while runSteps holds the earlier run's finished/estimated review; sofar()
        and beltrow()['done']['reading'] checked steps alone and hid the earlier run's dollars."""
        old, new = "c20261110T013000-ex-5", "c20261110T020000-ex-5"
        retried = [line(old, 5, "picked", "01:30:00", title="five"),
                   line(old, 5, "review", "01:45:00", result="NO-GO", model="claude-opus-5-5",
                        tokens={"claude": 2000, "codex": 0}, usage={"input": 1000, "output": 1000, "write": 0, "read": 0}),
                   line(old, 5, "blocked", "01:46:00", result="blocked", reason="review: no-go")]
        asm.write(os.path.join(self.st, "retried.jsonl"), "".join(x + "\n" for x in retried))
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        row = next(c for c in json.loads(out)["belt"] if c["card"] == new)
        self.assertTrue(row["reading"], row)
        self.assertTrue(row["done"]["reading"], row)
        self.assertIsNotNone(row["usd"], row)
        self.assertGreater(row["usd"], 0, row)


if __name__ == "__main__":
    unittest.main()
