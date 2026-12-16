# SPDX-License-Identifier: Apache-2.0
"""The Foreman's reply Stop hook (pylib/foreman/stop.py): reasons that name other work or sit in a quote, which
undone_hit() must not take as a reason to defer, offers in a quoted list it must not refuse, and the kept snapshot that unreported() (pylib/foreman/unreported.py)
reads when the build host does not read, judged by when the host read it. Run by conveyor/unit/unit.sh when stop.py,
unreported.py or common.py changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone:
python3 conveyor/pylib/tests/foreman/test_stop_reasons.py."""
# unit: conveyor/pylib/foreman/stop.py
# unit: conveyor/pylib/foreman/unreported.py
# unit: conveyor/pylib/foreman/common.py
import importlib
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


class OtherReason(unittest.TestCase):
    def test_a_reason_in_a_quote_or_for_other_work_is_refused(self):
        # Bug caught, each: a ";" inside a quote split it, so the quoted "it needs your approval" excused the deferral;
        # a "since filing" of other work, or a "which" after a second item (#7), was taken as the follow-up's reason.
        for r in ("I haven't filed the follow-up, and the draft says 'hold; it needs your approval'.",
                  "I haven't filed the follow-up since filing the unrelated release notice needs your approval.",
                  "I haven't filed the follow-up or retried #7, which needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "haven't filed")

    def test_a_reason_for_one_task_does_not_excuse_another(self):
        # Bug caught: a "since" object whose words were anywhere before it ("the test report" after "or") excused the
        # release notice too, and a "which" reason for the last deferral excused the whole clause's "haven't filed".
        for r, hit in ((("I haven't sent the release notice or the test report since sending the test report needs"
                         " your approval."), "haven't sent"),
                       ("I haven't filed the follow-up, and I haven't sent the notice, which needs your approval.",
                        "haven't filed")):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), hit)

    def test_an_offer_in_an_earlier_item_of_a_quoted_list_is_quoted_text(self):
        # Bug caught (review E1): an item of a compact list ('a','b') before the last could only be one clause, so a
        # quoted offer that ended in "?" or held ", " stayed in, and the stop refused a reply that only names it.
        for r in ("The hook checks ['Want me to file it?','x'].",
                  "The hook checks ['Yes, but want me to file it?','x']."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "")

    def test_an_offer_with_a_comma_and_no_end_in_an_earlier_list_item_is_quoted_text(self):
        # Bug caught (self-heals list): an item before the last of a compact list that held ", " but no final ".", "!"
        # or "?" fit neither the one-clause nor the sentence form, so its offer stayed in and the stop refused the reply.
        self.assertEqual(stop.undone_hit("The hook checks ['Yes, but want me to file it','x']."), "")
        # The work the reply leaves after the list is still caught.
        self.assertEqual(stop.undone_hit("The hook checks ['Yes, but want me to file it','x']. I haven't filed the issue."),
                         "haven't filed")

    def test_an_offer_with_a_comma_in_the_last_list_item_ending_in_punctuation_is_quoted_text(self):
        # Bug caught (review E1): removing _LE left a compact list whose last item holds ", " and ends in a
        # non-letter/digit (such as ")") unstripped, so the stop refused a reply that only names it.
        self.assertEqual(stop.undone_hit("The hook checks ['x','Yes, but want me to file it (later)']."), "")
        self.assertEqual(stop.undone_hit("The hook checks ['x','Yes, but want me to file it (later)']. I haven't filed it."),
                         "haven't filed")

    def test_a_reason_for_another_particle_or_a_thing_after_a_participle_does_not_excuse_the_task(self):
        # Bug caught, each: a particle after the object ("the report in") was read as a word of the work, so approval to
        # send the report out excused not sending it in; a participle with no article after it ("mentioning notices")
        # was read as part of the head, so approval for the notices, after "since" or "which", excused the report.
        for r in ("I haven't sent the report in since sending out the report needs your approval.",
                  "I haven't sent the report mentioning notices since sending notices needs your approval.",
                  "I haven't sent the report mentioning notices, which needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "haven't sent")

    def test_a_noun_that_ends_in_a_particle_word_is_one_thing_on_both_sides(self):
        # Bug caught (self-heals list): _object() took "up" of the noun "write up" for a particle on the side with no
        # particle before it, and "out" on the other, so a reason that names the same work and action, "sending the
        # write up" for "sent out the write up", did not excuse it. A reason with a particle the deferral lacks
        # ("sending out" for "sent") still does not: the rule above.
        self.assertEqual(stop.undone_hit("I haven't sent out the write up since sending the write up needs your approval."), "")
        self.assertEqual(stop.undone_hit("I haven't sent the write up since sending out the write up needs your approval."),
                         "haven't sent")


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
        hook = stop.Hook(json.dumps({"transcript_path": path}))
        hook.block = mock.Mock(side_effect=SystemExit)
        try:
            stop.reply(hook)
        except SystemExit:
            return hook.block.call_args[0][0]
        return ""

    def test_idle_is_refused_on_push_confirm_wakes_and_confirmation_passes(self):
        # Bug caught (self-heals h6bb62d225b16): Stop let any one-word reply skip the wake check, so "Idle" passed on
        # a wake confirming that the push went through and left the owner without confirmation.
        push_ok = ("Conveyor: acme: push went through\n"
                   "acme: the push went through: the push block of lint failed after #2 (since 2026-12-01T00:00:00Z) is cleared")
        push_flaky = ("Conveyor: acme: push flaky\n"
                      "acme: push went on: the pre-push hook failed naming a.test.sh, flaky: passed alone")
        self.assertIn("Push went through", self.run_reply("u1", push_ok, "Idle"))
        self.assertIn("Push went through", self.run_reply("u2", "Conveyor: acme: push went through", "Idle"))
        self.assertIn("Push went through", self.run_reply("u3", push_flaky, "Idle"))
        self.assertIn("Push went through", self.run_reply("u4", push_ok, "Push blocked: lint failed after #2; cleared by c1."))
        self.assertEqual(self.run_reply("u5", push_ok, "Push went through: lint passes."), "")
        self.assertEqual(self.run_reply("u6", push_flaky,
                                        "Push went through: the pre-push hook was skipped, as its failing tests passed alone."), "")
        # A normal non-push-confirm wake still accepts Idle.
        self.assertEqual(self.run_reply("u7", "Conveyor: acme: idle", "Idle"), "")


if __name__ == "__main__":
    unittest.main()
