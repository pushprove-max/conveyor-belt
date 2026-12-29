# SPDX-License-Identifier: Apache-2.0
"""The "held cards" lines, from the snapshot's queue.cards held (cards with no GitHub issue), in `conveyor.sh foreman
status` (watch_conveyor.status_needs(), pylib/foreman/watch_conveyor.py) and in the Foreman's live summary
(live.belt(), pylib/foreman/live.py). Bug it catches: a held review follow-up with no issue stayed held for days with
no line of the Foreman's status or start naming it, as only the Board counted it. Run by conveyor/unit/unit.sh when
live.py or watch_conveyor.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/live.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
# unit: conveyor/pylib/snapshot/snapbelt.py
import contextlib
import io
import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, idle, live, run, watch_conveyor, watch_jq
from pylib.foreman import watch_record as R
from pylib.snapshot import assemble
from pylib.tests import snapfix

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
NOW = 1796338200  # 2026-12-03T22:50:00Z: a fixed clock, so each card's age is known
# A review follow-up held 3 days (made 2026-11-30T20:00:00Z), as tcqueue (snapshot/cards.py) lists it.
FU = {"card": "c20261130T200000-acme-0", "kind": "Review follow-up of #12", "cardKind": "followup",
      "created": "2026-11-30T20:00:00Z", "held": True, "waitsFor": [], "rule": None}
LINE = "acme held cards: c20261130T200000-acme-0 (followup, held 3 d)"
# The same card whose `Where:` file has a commit on main after it was made (fileChanged: parts.fufiles()).
CHANGED = {**FU, "fileChanged": {"file": "conveyor/tests/watch.test.sh", "commit": "a" * 40, "date": "2026-12-01T09:30:00Z"}}
PACK = {"owner": {"name": "ex-owner"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "true"}, "push": {"env": {}}, "models": {}}


def realsnap(d):
    """The snapshot text assemble.run() gives (at snapfix.NOW, 2026-11-10T12:00:00Z) of a fixture main in d: a.sh and
    b.sh made 2026-11-01, two held review follow-ups made on 2026-11-05 naming them, then a.sh changed 2026-11-07."""
    main = os.path.join(d, "main")
    st = os.path.join(main, "conveyor", "state")
    snapfix.write(os.path.join(main, ".conveyor", "project.json"), json.dumps(PACK))
    snapfix.write(os.path.join(main, ".gitignore"), "conveyor/\n")
    env = {"PATH": f"{d}/bin:{os.environ.get('PATH', '')}", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
    with mock.patch.dict(os.environ, env):
        snapfix.gitdo(d, "init", "-q", "-b", "main", main)
        for at, files in (("2026-11-01T00:00:00Z", {"a.sh": "a\n", "b.sh": "b\n"}), ("2026-11-07T08:00:00Z", {"a.sh": "a fixed\n"})):
            for p, t in files.items():
                snapfix.write(os.path.join(main, p), t)
            with mock.patch.dict(os.environ, {"GIT_AUTHOR_DATE": at, "GIT_COMMITTER_DATE": at}):
                snapfix.gitdo(main, "add", "-A")
                snapfix.gitdo(main, "commit", "-qm", "c")
    fus = [{"id": f"c20261105T{h}0000-ex-0", "label": "Review follow-up of #12", "time": f"2026-11-05T{h}:00:00Z", "held": True,
            "labels": ["follow-up"], "title": f"follow-up {h}", "body": f"Finding: x\nWhere: {p}:3\n"} for h, p in (("12", "a.sh"), ("13", "b.sh"))]
    snapfix.write(os.path.join(st, "testactions", "cards.json"), json.dumps({"cards": fus}))
    snapfix.write(os.path.join(st, "control.json"), "{}\n")
    os.makedirs(os.path.join(d, "cards"))
    # stub: the snapshot may ask gh about GitHub; this machine's gh must never be asked, so a gh that always fails.
    snapfix.write(os.path.join(d, "bin", "gh"), "#!/bin/sh\nexit 1\n")
    os.chmod(os.path.join(d, "bin", "gh"), 0o755)
    out, err = io.StringIO(), io.StringIO()
    with mock.patch.dict(os.environ, env), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = assemble.run(st, snapfix.snapargs(main, d, {"fd": 7, "tam": 3, "tdx": 3, "tdl": 2700}))
    if rc != 0:
        raise AssertionError(err.getvalue()[-2000:])
    return out.getvalue()


def snap(cards, belt=(), held=()):
    h = {"loop": True, "gh": True, "time": "2026-12-03T22:48:00Z", "pushFailingSince": None, "state": "running",
         "blocked": [], "waiting": [], "stuck": []}
    return json.dumps({"snapshotAt": "2026-12-03T22:48:00Z", "health": h, "belt": list(belt),
                       "queue": {"cards": cards}, "open": {"held": list(held)}})


def heldline(out):
    return [x for x in out if " held cards: " in x]


class ForemanStatus(unittest.TestCase):
    """`conveyor.sh foreman status`: watch_conveyor.status_needs() prints the line after the lane lines."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (common, "PENDING"), (R, "KINDS"), (R, "PROBLEMS"), (R, "SEEN")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        # What watch_conveyor.setup() sets at the watcher's start, the Foreman folder an empty one; PENDING in it, as
        # unreported() globs its wakes (left empty, the glob reads the host's root).
        common.FD, common.PENDING, R.SEEN = self.t, self.t + "/pending", self.t + "/conveyor-reported.txt"
        R.KINDS, R.PROBLEMS = CODE + "/../.claude/scripts/dashboard_needs.json", watch_jq.problems()

    def status(self, text, repo="acme", now=NOW):
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_needs(repo, text, now)
        return o.getvalue().splitlines()

    # Bug it catches: a held follow-up with no issue that `foreman status` never names (the three days of #2974).
    def test_one_held_followup_names_card_kind_and_age(self):
        self.assertEqual(heldline(self.status(snap([FU]))), [LINE])

    # Bug it catches: a "held cards" line with nothing held, or one naming a card that is not held.
    def test_no_held_card_no_line(self):
        for cards in ([], None, [{**FU, "held": False}]):
            self.assertEqual(heldline(self.status(snap(cards))), [], cards)

    # Bug it catches: the file part lost between the cards record and `foreman status`: no git read of the held
    # follow-up's file, the read's result not put on its queued card (snapbelt.queue()), or the status not showing it;
    # and a file part on a held follow-up whose file did not change. A real snapshot of a fixture repository, as no
    # direct check of one part shows that the parts join; the live summary reads the same snapshot.
    def test_real_snapshot_file_changed_on_main_gives_the_commit_date(self):
        with tempfile.TemporaryDirectory() as d:
            text = realsnap(d)
        want = ["ex held cards: c20261105T120000-ex-0 (followup, held 5 d, its file changed on main 2026-11-07)",
                "ex held cards: c20261105T130000-ex-0 (followup, held 4 d)"]
        self.assertEqual(heldline(self.status(text, "ex", snapfix.NOW)), want)
        self.assertEqual(heldline(live.belt("ex", text, snapfix.NOW)), want)


class LiveSummary(unittest.TestCase):
    """The live summary at the Foreman's start: live.belt()."""

    def test_slow_snapshot_still_names_the_held_card_at_start(self):
        def read(cmd, limit, *args, **kw):
            return (124, "") if limit < 25 else (0, snap([FU]))

        with mock.patch.dict(os.environ, CONVEYOR_FOREMAN_ASK=""), \
                mock.patch.object(common, "mine", return_value=[("acme", "/remote/main")]), \
                mock.patch.object(common, "askrun", read), mock.patch.object(live, "_ledgers"):
            os.environ.pop("ASK_LIMIT", None)
            self.assertIn(FU["card"], "\n".join(live.live()))

    # Bug it catches: the Foreman's start names no held card with no issue.
    def test_one_held_followup_names_card_kind_and_age(self):
        self.assertEqual(heldline(live.belt("acme", snap([FU]), NOW)), [LINE])

    # Bug it catches: a "held cards" line in the summary with no held card.
    def test_no_held_card_no_line(self):
        self.assertEqual(heldline(live.belt("acme", snap([]), NOW)), [])

    # Bug it catches: the summary's byte cap hiding every held card when all of them are on one line too long for it
    # (20 cards with file dates are over the cap): with a line a card, the cap cuts the newest and the oldest shows.
    def test_byte_cap_keeps_the_oldest_held_cards(self):
        cs = [{**CHANGED, "card": f"c202611{n + 1:02d}T200000-conveyor-belt-{n}", "created": f"2026-11-{n + 1:02d}T20:00:00Z"}
              for n in range(20)]
        lines = heldline(live.belt("acme", snap(cs), NOW))
        self.assertGreater(sum(map(len, lines)), run.LIVE_CAP, "the fixture must be over the cap to test it")
        shown = live._capped(lines, set(), run.LIVE_CAP)
        self.assertTrue(shown[0].startswith("acme held cards: c20261101T200000-conveyor-belt-0 (followup, held 32 d, "), shown)
        self.assertEqual(shown[-1], f"[live summary cut at {run.LIVE_CAP} bytes]")


class IdleHolds(unittest.TestCase):
    def test_idle_counts_the_held_slice_but_excludes_split_parents_with_owner_holds(self):
        issues = [{"issue": 7, "reasons": [{"kind": "split", "cards": ["c1"], "waiting": 1}, {"kind": "you"}]},
                  {"issue": 8, "umbrella": [9], "reasons": [{"kind": "card", "step": "closed"}, {"kind": "you"}]}]
        v = {"belt": [], "queue": {"next": []}, "needsYou": {"heldCards": [{"card": "c1"}]}, "open": {"held": issues}}
        self.assertEqual(idle.idleline(json.dumps(v)), idle.IDLETEXT + "; 1 held card(s) waiting for release")


class Line(unittest.TestCase):
    """live.heldcards(), the one builder of both."""

    # Bug it catches: a held issue (open.held) or a held card already on the belt named as a held card with no issue.
    def test_held_issue_and_card_on_the_belt_are_not_named(self):
        v = json.loads(snap([FU, {**FU, "card": "c9"}], belt=[{"card": "c9", "issue": 0, "step": "build"}],
                            held=[{"issue": 40, "reasons": [{"kind": "you"}]}]))
        self.assertEqual(live.heldcards("acme", v, NOW), [LINE])

    # Bug it catches: cards not oldest first, more than 20 named, or the rest not counted.
    def test_oldest_first_twenty_then_and_more(self):
        cs = [{**FU, "card": f"k{n:02d}", "created": f"2026-11-{30 - n:02d}T20:00:00Z"} for n in range(23)]
        lines = live.heldcards("acme", {"belt": [], "queue": {"cards": cs}}, NOW)
        self.assertEqual(len(lines), 21, lines)
        self.assertEqual(lines[:2], ["acme held cards: k22 (followup, held 25 d)", "acme held cards: k21 (followup, held 24 d)"])
        self.assertEqual(lines[-2:], ["acme held cards: k03 (followup, held 6 d)", "acme held cards: and 3 more"])


if __name__ == "__main__":
    unittest.main()
