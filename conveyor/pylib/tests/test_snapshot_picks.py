# SPDX-License-Identifier: Apache-2.0
"""The Board and the record question must agree on the same turn."""
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/snapbelt.py
# unit: conveyor/pylib/snapshot/upnext/__init__.py
# unit: conveyor/pylib/recordserver.py
import contextlib
import importlib
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
healthin = importlib.import_module("pylib.snapshot.healthin")
server = importlib.import_module("pylib.recordserver")
builder = importlib.import_module("pylib.summarybuild")
upnext = importlib.import_module("pylib.snapshot.upnext")


class Picks(unittest.TestCase):
    def test_pick_for_me_does_not_remove_queued_issue_from_up_next(self):
        asm.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asm.fixture(d)
            issue = {**asm.ISSUES[-1], "number": 7, "title": "seven"}
            asm.write(os.path.join(d, "github", "issues"), json.dumps([*asm.ISSUES[:2], issue]))
            with open(os.path.join(st, "cards.jsonl"), "a") as fh:
                print(asm.line("seats-7", 7, "seats", "03:00:00"), file=fh)
            rc, board, err = asm.run_in(st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual([x["issue"] for x in json.loads(board)["queue"]["order"]], [7])

    def test_rebuild_cannot_force_an_archive_scan_or_hide_a_new_pick(self):
        with tempfile.TemporaryDirectory() as st:
            path = os.path.join(st, "cards.jsonl")
            asm.write(path, asm.CARDS[0] + "\n")
            asm.write(server.pickhist.source_path(st, "ended"), asm.line("legacy", 5, "closed", "00:00:01") + "\n")
            asm.write(server.pickhist.source_path(st, "retried"), asm.line("retry", 11, "picked", "00:00:00") + "\n")
            labels = asm.PACK["labels"]
            assert isinstance(labels, dict)
            opts = {"ctl": {}, "issues": asm.ISSUES, "own": [], "live": {}, "reds": [], "entries": [],
                    "now": asm.NOW, "nowMax": 3, "cap0": 1, "lmax": 100, "mode": "", "release": None,
                    "sh": 1, "fu": labels["followup"], "prio": labels["priorities"], "area": labels["areaPrefix"],
                    "np": labels["nonProductAreas"], "guarded": [], "ow": [], "built": labels["built"],
                    "nobenefit": "benefit", "shuts": [], "off": [], "far": {}, "parents": {}}

            def ask():
                out = io.StringIO()
                with contextlib.redirect_stdout(out):
                    self.assertEqual(server.run(st, ["upnext"], json.dumps(opts)), 0)
                return json.loads(out.getvalue())["ready"]

            raw = ask()
            self.assertEqual([(r["id"], r["again"]) for r in raw], [(11, True)])
            with contextlib.closing(server.tables.opened(st, builder.s.SOURCES, picks=server.pickhist.SOURCES)) as db:
                db.commit()
                with mock.patch.object(server, "read", wraps=server.read) as reads:
                    with builder.locks.held(os.path.join(st, "state.db.build.lock")):
                        self.assertEqual(ask(), raw)
                        with mock.patch.object(builder.s, "RULE_VERSION", builder.s.RULE_VERSION + 1):
                            self.assertEqual(ask(), raw)
                    self.assertTrue(all(call.args[2] == "cards" for call in reads.call_args_list))
                self.assertTrue(builder.ensure(db, st, None, force=True))
                self.assertEqual(ask(), raw)
                with open(path, "a") as fh:
                    print(asm.line("new", 11, "picked", "03:00:00"), file=fh)
                self.assertEqual(ask(), [])

    def dependency_picks(self, *steps):
        landed, active = "c20261110T010000-ex-0", "c20261110T020000-ex-0"
        lines = [{"card": landed, "issue": 0, "step": step} for step in ("picked", "landed", *steps)]
        lines.append({"card": active, "issue": 0, "step": "picked"})
        dependency = f"Depends on: {landed}"
        entries = [{"id": "part", "body": dependency},
                   {"id": "review", "label": "Review follow-up of #7", "parent": 7},
                   {"id": "blocked", "body": f"Depends on: {active}"}]
        labels = asm.PACK["labels"]
        assert isinstance(labels, dict)
        opts = {"ctl": {}, "issues": [], "entries": entries, "parents": {"7": dependency},
                "now": asm.NOW, "sh": 1, "cap0": 3, "lmax": 100, "mode": "", "release": None,
                "fu": labels["followup"], "prio": labels["priorities"], "nobenefit": "benefit",
                "ow": [], "shuts": [], "off": [], "far": {}}
        return upnext.pickanswer(lines, [], opts, [], {"held": set(), "urgent": [], "repair": None, "building": 0}), active

    def test_relnotes_and_pushed_do_not_reopen_card_dependencies(self):
        picks, active = self.dependency_picks("relnotes", "pushed")
        self.assertCountEqual([x["id"] for x in picks["ready"]], ["part", "review"])
        self.assertEqual([(x["id"], x["reason"], x["waitsFor"]) for x in picks["waiting"]],
                         [("blocked", "dependencies", [active])])

    def test_later_steps_keep_dependency_landed_until_picked_again(self):
        for step in ("whole", "unknown"):
            with self.subTest(step=step):
                picks, _ = self.dependency_picks(step)
                self.assertIn("part", [x["id"] for x in picks["ready"]])
        picks, _ = self.dependency_picks("picked")
        self.assertIn(("part", "dependencies"), [(x["id"], x["reason"]) for x in picks["waiting"]])

    def test_full_turn(self):
        """Landing keeps its lane, outside builds fill slots, and only the matching, unarchived repair goes first."""
        asm.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asm.fixture(d)
            card = os.path.join(d, "cards", asm.OPEN)
            # A saved lane above the cap must not block starts while the landing holds lane one.
            ctl = {"cap": 1, "lanes": [[], ["followup"]]}
            asm.write(os.path.join(st, "control.json"), json.dumps(ctl))
            asm.write(os.path.join(st, "cards.jsonl"), "\n".join([
                asm.CARDS[0], asm.line(asm.LANDED, 4, "grown", "01:30:00", result="split",
                                       grown={"files": 3, "limit": 2, "mode": "on", "verdict": "split", "why": "size", "filed": [11]}),
                asm.CARDS[1], asm.line(asm.OPEN, 5, "picked", "02:00:00", title="five", lane=1), asm.CARDS[3]]) + "\n")
            asm.write(os.path.join(st, "retried.jsonl"), asm.line("old-11", 11, "picked", "00:00:00", title="eleven") + "\n")
            asm.write(os.path.join(st, "archive", "ended.jsonl"), asm.line("ended", 0, "closed", "00:00:01") + "\n")
            reds = [{"sha": sha, "card": owner, "cases": [{"case": case}]} for sha, owner, case in
                    (("a", asm.OPEN, "w"), ("b", "ended", "x"), ("c", None, "y"), ("d", None, "x"))]
            asm.write(os.path.join(st, "mainred.json"), json.dumps({"reds": reds}))
            live = {"mainWait": {"cases": ["x"]}, "waits": {"on": "old-4"}}
            asm.write(card + ".live", json.dumps(live))
            asm.write(card + ".nocap", "land\n")
            labels = asm.PACK["labels"]
            assert isinstance(labels, dict)
            opts = {"ctl": ctl, "issues": asm.ISSUES, "own": [asm.OPEN], "offCap": [asm.OPEN], "live": {asm.OPEN: live},
                    "reds": reds, "entries": [], "now": asm.NOW, "nowMax": 3, "cap0": 6, "lmax": 100, "mode": "", "release": None,
                    "sh": 1, "fu": labels["followup"], "prio": labels["priorities"], "area": labels["areaPrefix"],
                    "np": labels["nonProductAreas"], "guarded": [], "ow": [], "built": labels["built"],
                    "nobenefit": "benefit", "shuts": [], "off": [], "far": {}, "parents": {}}

            def ask(**turn):
                out = io.StringIO()
                with contextlib.redirect_stdout(out):
                    self.assertEqual(server.run(st, ["upnext"], json.dumps({**opts, **turn})), 0)
                with mock.patch.object(healthin, "loopruns", return_value=True), mock.patch.object(healthin, "says", return_value=turn):
                    rc, board, err = asm.run_in(st, args)
                self.assertEqual(rc, 0, err)
                queue = json.loads(board)["queue"]
                self.assertEqual(queue["picks"], json.loads(out.getvalue()))
                return queue

            free = ask()["picks"]["ready"]
            self.assertEqual([x["id"] for x in free], ["d", 11, "c"])
            self.assertTrue(all("lane" not in x for x in free))
            full = ask(others=["outside"])["picks"]
            self.assertEqual([x["id"] for x in full["ready"]], ["d", 11])
            self.assertEqual([(x["id"], x["reason"]) for x in full["waiting"]], [("c", "no free slot")])
            # A health summary drops grown.filed, losing both the urgent retry above and the --only slice.
            self.assertEqual([x["issue"] for x in ask(only=[4])["order"]], [11])


if __name__ == "__main__":
    unittest.main()
