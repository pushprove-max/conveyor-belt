# SPDX-License-Identifier: Apache-2.0
"""The "waits for a lane" line, from the snapshot's queue.laneBusy, in `conveyor.sh foreman status`
(watch_conveyor.status_needs(), pylib/foreman/watch_conveyor.py) and in the Foreman's live summary (live.belt(),
pylib/foreman/live.py). Bug it catches: queued cards whose lanes are all busy shown with no reason, so a Foreman reports
the project's own lane setting as a plugin fault. Run by conveyor/unit/unit.sh when live.py or watch_conveyor.py
changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/live.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
import contextlib
import io
import json
import os
import shutil
import tempfile
import unittest

from pylib.foreman import common, live, watch_conveyor, watch_jq
from pylib.foreman import watch_record as R
from pylib.snapshot import snapbelt

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# The live case: 8 lanes, Card 1 to Card 4 take follow-ups, Card 5 to Card 8 do not; lending off; a follow-up on each
# of Card 1 to Card 4 and 5 follow-ups queued. queue.laneBusy is what lanebusy() writes for it.
LANES = [["followup", "issue"]] * 4 + [["release", "heal", "test", "issue"]] * 2 + [["red", "hand", "issue"]] * 2
ON = [{"card": f"c{n}", "result": "", "x": {"lane": n, "cardKind": "followup"}} for n in range(1, 5)]
QUEUED = [{"id": f"f{n}", "kind": "followup"} for n in range(1, 6)]
BUSY = snapbelt.lanebusy({"cap": 8, "lanes": LANES, "laneLend": False}, 6, 100, QUEUED, ON, [])
LINE = ("acme waits for a lane: 5 followup card(s); Card 1, Card 2, Card 3, Card 4 take followup and are busy; "
        "lending is off")
# A card that waits for the owner's yes (health.waiting) and an issue that waits for it before its build (health.before).
YES = {"waiting": [{"card": "c9", "issue": 9, "since": "2026-12-03T22:00:00Z", "reason": "a test it changed"}],
       "before": [{"issue": 8, "since": "2026-12-03T22:00:00Z", "title": "a new kind"}]}
NOW = 1796338200  # 2026-12-03T22:50:00Z: a fixed clock, so no card counts as blocked for two polls


def snap(queue, yes=None, **top):
    h = {"loop": True, "gh": True, "time": "2026-12-03T22:48:00Z", "pushFailingSince": None, "state": "running",
         "blocked": [], "waiting": [], "stuck": [], **(yes or {})}
    return json.dumps({"snapshotAt": "2026-12-03T22:48:00Z", "health": h, "belt": [], "queue": queue, **top})


def lane(out):
    return [x for x in out if "waits for a lane" in x or "waited for a lane" in x]


# What must not print a line (or crash): an empty list, an older engine's snapshot with no laneBusy or no queue, or an
# item of a shape the line does not know.
EMPTY = ({"laneBusy": []}, {}, None, {"laneBusy": None}, {"laneBusy": ["followup"]})
TWO = BUSY + [{"kind": "test", "count": 1, "cards": ["t1"], "lanes": [5, 6]}]
TWOLINE = "acme waits for a lane: 1 test card(s); Card 5, Card 6 take test and are busy; lending is off"
# The line of a kept snapshot built before the control record's last change (controlNewer), and of a saved fallback.
STALELINE = ("acme waited for a lane when the snapshot was made: 5 followup card(s); "
             "Card 1, Card 2, Card 3, Card 4 took followup and were busy; lending was off")
BEHINDLINE = STALELINE + "; the control record changed after it"


class ForemanStatus(unittest.TestCase):
    """`conveyor.sh foreman status`: watch_conveyor.status_one() prints status_needs() after the belt's lines."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (common, "PENDING"), (R, "KINDS"), (R, "PROBLEMS"), (R, "SEEN")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        # What watch_conveyor.setup() sets at the watcher's start, the Foreman folder an empty one; PENDING in it, as
        # unreported() globs its wakes (left empty, the glob reads the host's root).
        common.FD, common.PENDING, R.SEEN = self.t, self.t + "/pending", self.t + "/conveyor-reported.txt"
        R.KINDS, R.PROBLEMS = CODE + "/../.claude/scripts/dashboard_needs.json", watch_jq.problems()

    def status(self, queue, yes=None):
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_needs("acme", snap(queue, yes), NOW)
        return o.getvalue().splitlines()

    # Bug it catches: `foreman status` names no reason for a queue that does not start while lanes are free (#2738's
    # live case), or prints the line before the owner's-yes lines, where the issue puts it after them.
    def test_live_case_prints_the_line_after_the_owners_yes(self):
        out = self.status({"laneBusy": BUSY}, YES)
        self.assertEqual(lane(out), [LINE], out)
        yes = [i for i, x in enumerate(out) if "the owner's yes" in x]
        self.assertEqual(len(yes), 2, f"the waiting and the before-its-build lines: {out}")
        self.assertLess(max(yes), out.index(LINE), out)

    # Bug it catches: a "waits for a lane" line, or a crash, in `foreman status` with no busy kind.
    def test_empty_or_missing_list_prints_none(self):
        for q in EMPTY:
            self.assertEqual(lane(self.status(q)), [], q)

    # Bug it catches: a snapshot with no health record drops the line, though queue.laneBusy still names the wait.
    def test_no_health_record_still_prints_the_line(self):
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_needs("acme", json.dumps({"belt": [], "queue": {"laneBusy": BUSY}}), NOW)
        self.assertEqual(o.getvalue().splitlines(), ["needs you: unknown, the snapshot holds no health record", LINE])

    # Bug it catches: two busy kinds merged into one line, or the second one dropped.
    def test_two_kinds_one_line_each(self):
        self.assertEqual(lane(self.status({"laneBusy": TWO})), [LINE, TWOLINE])

    # Bug it catches (self-heals h5ab5ebf588f3): after `control lanes lend on`, a status read from the kept snapshot
    # built before it (controlNewer) still said "waits for a lane" as current, and a failed ask falling back to a saved
    # snapshot with controlNewer false still said "waits for a lane" and "lending is off".
    def test_control_changed_since_does_not_say_lending_is_off(self):
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_needs("acme", snap({"laneBusy": BUSY}, controlNewer=True), NOW)
        self.assertEqual(lane(o.getvalue().splitlines()), [BEHINDLINE])

    def test_fallback_saved_snapshot_does_not_report_current_wait_or_lending_off(self):
        from unittest import mock
        with open(self.t + "/conveyor-snapshot-acme.json", "w", encoding="utf-8") as f:
            f.write(snap({"laneBusy": BUSY}, controlNewer=False) + "\n")
        with mock.patch.object(R, "ask", return_value=(1, "")), \
                mock.patch.object(R, "now_of", return_value=NOW), \
                contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_one("acme", self.t, self.t + "/err")
        self.assertEqual(lane(o.getvalue().splitlines()), [STALELINE])


class LiveSummary(unittest.TestCase):
    """The Foreman's live summary (foreman.sh live, and the start's text): live.belt() of each record's snapshot."""

    # Bug it catches: the live summary names no reason for the live case, or prints the line before the owner's-yes
    # lines (both health.waiting and health.before), where the issue puts it after them.
    def test_live_case_prints_the_line_after_the_owners_yes(self):
        out = live.belt("acme", snap({"laneBusy": BUSY}, YES))
        self.assertEqual(lane(out), [LINE], out)
        yes = [i for i, x in enumerate(out) if "owner's yes" in x]
        self.assertEqual(len(yes), 2, f"the waiting and the before-its-build lines: {out}")
        self.assertLess(max(yes), out.index(LINE), out)

    # Bug it catches: a "waits for a lane" line, or a crash, in the live summary with no busy kind.
    def test_empty_or_missing_list_prints_none(self):
        for q in EMPTY:
            self.assertEqual(lane(live.belt("acme", snap(q))), [], q)

    # Bug it catches: two busy kinds merged into one line, or the second one dropped.
    def test_two_kinds_one_line_each(self):
        self.assertEqual(lane(live.belt("acme", snap({"laneBusy": TWO}))), [LINE, TWOLINE])

    # Bug it catches: the live summary, the second caller of live.lanebusy(), not passing it the snapshot, so a kept
    # snapshot built before `control lanes lend on` (controlNewer) still said "lending is off".
    def test_control_changed_since_does_not_say_lending_is_off(self):
        self.assertEqual(lane(live.belt("acme", snap({"laneBusy": BUSY}, controlNewer=True))), [BEHINDLINE])


if __name__ == "__main__":
    unittest.main()
