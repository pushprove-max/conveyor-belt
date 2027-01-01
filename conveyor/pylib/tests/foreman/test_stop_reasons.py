# SPDX-License-Identifier: Apache-2.0
"""The Foreman's reply Stop hook (pylib/foreman/stop.py): push confirmation wakes, and the kept snapshot that
unreported() (pylib/foreman/unreported.py) reads when the build host does not read, judged by when the host read it.
Run by conveyor/unit/unit.sh when stop.py,
unreported.py or common.py changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone:
python3 conveyor/pylib/tests/foreman/test_stop_reasons.py."""
# unit: conveyor/pylib/foreman/stop.py
# unit: conveyor/pylib/foreman/unreported.py
# unit: conveyor/pylib/foreman/common.py
import contextlib
import importlib
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
stop = importlib.import_module("pylib.foreman.stop")
unreported = importlib.import_module("pylib.foreman.unreported")


WAKE = "acme: #7 (card c20261201T000000-acme-7) is blocked since 2026-12-01T00:00:00Z: review failed"
LINE = "acme: not yet reported: blocked #7 (card c20261201T000000-acme-7)"


class SlowStatus(unittest.TestCase):
    """unreported() with the build host not reached (health gives nothing): a slow `foreman status` read the snapshot
    before the card blocked and saved it after the wake."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        for name, value in (("FD", self.t), ("PENDING", self.t + "/pending")):
            p = mock.patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)
        for name, value in (("mine", [("acme", "")]), ("blocked_now", {}), ("recmain", None),
                            ("filing_now", 1796083380)):  # 00:03 UTC
            p = mock.patch.object(common, name, mock.Mock(return_value=value))
            p.start()
            self.addCleanup(p.stop)
        with open(self.t + "/last-wake.txt", "w", encoding="utf-8") as f:
            f.write(WAKE + "\n")
        os.utime(self.t + "/last-wake.txt", (1796083260, 1796083260))  # 00:01, after the midnight block

    def test_a_snapshot_read_before_the_wake_but_saved_after_still_holds_the_card(self):
        # Bug caught (E3): the snapshot was judged by its file's save time, so one the host read before the card
        # blocked (health.time 23:55) let "Idle" pass.
        with open(self.t + "/conveyor-snapshot-acme.json", "w", encoding="utf-8") as f:
            f.write(json.dumps({"health": {"time": "2026-11-30T23:55:00Z", "blocked": []}}) + "\n")
        os.utime(self.t + "/conveyor-snapshot-acme.json", (1796083350, 1796083350))  # 00:02:30
        self.assertIn(LINE, unreported.unreported({"meta": True, "opening": WAKE, "asks": []}, WAKE))

    def test_a_records_read_after_the_wake_is_judged_by_its_own_time(self):
        # Bug caught (self-heals list): a status printed after a retry holds the fresh recordsNow (the card no longer
        # blocked) but the build's older health.time, and the value was dated by that time, so "Idle" stayed refused.
        # An older engine has no recordsReadAt. Both prints are at 00:02 (snapshotAt + snapshotAge).
        # Only the 00:01:40 snapshot proves the read followed the wake. Using print time let "Idle" pass
        # even when the read could predate the block (E3).
        for at, age, held in (("2026-12-01T00:01:40Z", 20, False), ("2026-11-30T23:55:00Z", 420, True)):
            with self.subTest(at=at):
                with open(self.t + "/conveyor-snapshot-acme.json", "w", encoding="utf-8") as f:
                    f.write(json.dumps({"snapshotAt": at, "snapshotAge": age, "recordsNewer": True,
                                        "recordsNow": {"blocked": [], "waiting": []},
                                        "health": {"time": "2026-11-30T23:55:00Z", "blocked": []}}) + "\n")
                os.utime(self.t + "/conveyor-snapshot-acme.json", (1796083350, 1796083350))  # 00:02:30
                got = unreported.unreported({"meta": True, "opening": WAKE, "asks": []}, WAKE)
                self.assertEqual(LINE in got, held, got)


class PushConfirm(unittest.TestCase):
    """stop.reply() on wakes that confirm a push went through (self-heals h6bb62d225b16)."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        for name, value in (("FD", self.t), ("PENDING", self.t + "/pending")):
            p = mock.patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)
        for name, value in (("mine", []), ("plugin_home", False)):
            p = mock.patch.object(common, name, mock.Mock(return_value=value))
            p.start()
            self.addCleanup(p.stop)

    def run_reply(self, uuid, wake, reply_text):
        with open(self.t + "/last-wake.txt", "w", encoding="utf-8") as f:
            f.write(wake + "\n")
        path = self.t + "/t.jsonl"
        with open(path, "w", encoding="utf-8") as f:
            f.write(json.dumps({"type": "user", "uuid": uuid, "isMeta": True,
                                "message": {"content": "Stop hook feedback: " + wake}}) + "\n"
                    + json.dumps({"type": "assistant",
                                  "message": {"content": [{"type": "text", "text": reply_text}]}}) + "\n")
        # The real Hook.block, not a mock. Bug caught: a mock took an argument that the real one did not, so the hook
        # crashed with a TypeError in use, and the false pass report went to the owner.
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.suppress(SystemExit):
            stop.reply(stop.Hook(json.dumps({"transcript_path": path})))
        if not out.getvalue():
            return ""
        said = json.loads(out.getvalue())
        self.assertEqual(said["decision"], "block")
        return said["reason"]

    def test_idle_is_refused_on_push_confirm_wakes_and_confirmation_passes(self):
        # Bug caught (self-heals h6bb62d225b16): Stop let any one-word reply skip the wake check, so "Idle" passed on
        # a wake confirming that the push went through and left the owner without confirmation.
        push_ok = ("Conveyor: acme: push went through\n"
                   "acme: the push went through: the push block of lint failed after #2 (since 2026-12-01T00:00:00Z) is cleared")
        push_flaky = ("Conveyor: acme: push flaky\n"
                      "acme: push went on: failed tests: a.test.sh, flaky: passed alone")
        # Bug caught: the refusal told the Foreman to say "<check> passes", also after Push anyway, which runs no check.
        self.assertIn('"Push went through: the push block of lint is cleared."', self.run_reply("u1", push_ok, "Idle"))
        self.assertIn("Push went through", self.run_reply("u2", "Conveyor: acme: push went through", "Idle"))
        self.assertIn("Push went through", self.run_reply("u3", push_flaky, "Idle"))
        self.assertIn("Push went through", self.run_reply("u4", push_ok, "Push blocked: lint failed after #2; cleared by c1."))
        self.assertEqual(self.run_reply("u5", push_ok, "Push went through: the push block of lint is cleared."), "")
        self.assertEqual(self.run_reply("u6", push_flaky,
                                        "Push went through: the failed tests passed alone."), "")
        # Bug caught: Stop took any "Push went through: <what>", so a Foreman with the old procedure could still say that
        # a check passes, or that failed tests passed alone, when the wake shows only that the block is cleared.
        cleared = "Push went through: the push block of lint is cleared."
        for n, text in enumerate(("Push went through: lint passes.", f"{cleared}\nPush went through: lint passes.",
                                  "Push went through: the failed tests passed alone.")):
            with self.subTest(text=text):
                self.assertIn("Do not say that the check passes", self.run_reply(f"p{n}", push_ok, text))
        # Bug caught: a refusal marked the turn, and the next stop of that turn passed "lint passes" unread. The third reply
        # is refused as narration, which still marks the turn.
        for text, said in (("Idle", "Do not say that the check passes"),
                           ("Push went through: lint passes.", "Do not say that the check passes"),
                           (f"{cleared}\nThe next card is running.", "A reply to a wake"),
                           ("Push went through: lint passes.", "Do not say that the check passes")):
            self.assertIn(said, self.run_reply("one-turn", push_ok, text), text)
        self.assertEqual(self.run_reply("one-turn", push_ok, cleared), "")
        # A normal non-push-confirm wake still accepts Idle.
        self.assertEqual(self.run_reply("u7", "Conveyor: acme: idle", "Idle"), "")

    def test_a_pass_claim_beside_the_confirmation_is_refused(self):
        # Bug caught: only the "Push went through" line was read, so "You can proceed because lint passes." beside a
        # valid one reached the owner after Push anyway, which does not run lint.
        wake = ("Conveyor: acme: push went through\n"
                "acme: the push went through: the push block of lint failed after #2 (since 2026-12-01T00:00:00Z) is cleared")
        line = "Push went through: the push block of lint is cleared."
        for text in ("You can proceed because lint passes.", "You need do nothing: `lint` is green.",
                     "You can proceed, the check passed."):
            with self.subTest(text=text):
                self.assertIn(f'Leave out "{text[:-1]}"', self.run_reply("claim", wake, f"{line}\n{text}"))
        # True words that the owner needs are kept: the check does not pass yet, or another card's tests passed.
        for n, text in enumerate(("You must still fix lint: it does not pass.", "Can you fix lint so that it passes?",
                                  "#7 needs your yes: its checks passed.")):
            with self.subTest(text=text):
                self.assertEqual(self.run_reply(f"true{n}", wake, f"{line}\n{text}"), "")
        # A flaky wake shows that the failed tests passed alone, also where the cleared check is named in that sentence.
        flaky = wake + "\nacme: push went on: failed tests: a.test.sh, flaky: passed alone"
        self.assertEqual(self.run_reply("flaky", flaky, "Push went through: the failed tests passed alone.\n"
                                        "You can read the lint log: its failed tests passed alone."), "")

    def test_the_slow_push_line_passes_alone_and_beside_the_line_of_the_stop(self):
        # Bug caught: the procedure "A slow push" asks for this line, and Stop refused it as a report.
        wake = "Conveyor: acme: slow push\nacme: a push has run for 20 minutes"
        line = "Slow push: a.test.sh hangs; stopped; filed as #42."
        done = "Done without asking (push-stop): Stopped the push of abc1234: not needed; logged as r-1."
        self.assertEqual(self.run_reply("s1", wake, f"{done}\n{line}"), "")
        self.assertEqual(self.run_reply("s2", wake, line), "")
        # Narration beside the line, and a line with no fix named, are still refused.
        self.assertIn("A reply to a wake", self.run_reply("s3", wake, f"{line}\nThe next push is running."))
        self.assertIn("A reply to a wake", self.run_reply("s4", wake, "Slow push: a.test.sh is still running."))
        # The other wake of that procedure takes the line too; a wake with neither kind does not (bug caught: it did).
        late = "Conveyor: acme: blocked: #7; landed work waits: #4 | shop: idle\nacme: #4 landed 60 minutes ago"
        self.assertEqual(self.run_reply("s5", late, line), "")
        blocked = "Conveyor: acme: blocked: #7\nacme: #7 is blocked: a slow push"
        self.assertIn("A reply to a wake", self.run_reply("s6", blocked, line))


if __name__ == "__main__":
    unittest.main()
