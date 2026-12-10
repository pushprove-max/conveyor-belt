# SPDX-License-Identifier: Apache-2.0
"""The Foreman's reply Stop hook (pylib/foreman/stop.py): which deferrals undone_hit() refuses, and which wake lines
unreported() (pylib/foreman/unreported.py) still holds when the build host does not read. Run by conveyor/unit/unit.sh
when stop.py or unreported.py changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone:
python3 conveyor/pylib/tests/foreman/test_stop.py."""
# unit: conveyor/pylib/foreman/stop.py
# unit: conveyor/pylib/foreman/unreported.py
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
watch_conveyor = importlib.import_module("pylib.foreman.watch_conveyor")
MINE = common.mine  # the real reader, for a case whose setUp mocks it


class Undone(unittest.TestCase):
    def test_a_reason_for_the_deferred_work_lets_the_stop_pass(self):
        # Bug caught, each: a deferral that gives the owner's reason in the same sentence was refused: the reason after
        # "but only because" or after ";" was split from it, a "since" whose subject is the work itself, or "which"
        # right after the work, was no reason, and an inch mark (5") cancelled the "When" before it.
        for r in ("I haven't filed the follow-up, but only because it needs your approval.",
                  "I haven't sent it; it needs your yes.",
                  "I haven't sent the release notice since sending the notice needs your approval.",
                  "I haven't filed the follow-up, which needs your approval.",
                  "I haven't filed the follow-up, which is your call.",
                  'When the 5" pipe arrives, I\'ll file the report.'):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "")

    def test_an_offer_in_a_compact_list_or_a_single_quote_with_a_comma_is_quoted_text(self):
        # Bug caught, each: a closing quote followed by "," and the next quote did not close, so the quoted "want me to"
        # of a list stayed in; a single quote with ", " inside, though it closes after "?", stayed in too. Both
        # replies name a phrase and leave no work undone, and the stop refused them.
        for r in ('The hook checks ["want me to","shall I"].',
                  "The hook checks ['want me to','shall I'].",
                  "The hook matches 'Yes, but want me to file it?' in this reply."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "")

    def test_a_single_quote_with_a_comma_and_no_sentence_end_is_quoted_text(self):
        # Bug caught (self-heals list): a single quote with ", " inside that closes with no sentence end before its mark
        # stayed in, so the stop refused a reply that only names the phrase. One whose mark may be a possessive's
        # (after "s") still stays in: it may close nothing, and the offer after it is the reply's own.
        self.assertEqual(stop.undone_hit("The hook matches 'Yes, but want me to file it' in this reply."), "")
        self.assertNotEqual(stop.undone_hit("I read 'the docs, want me to update the owners' notes?"), "")

    def test_a_reason_for_another_card_or_after_a_quote_is_still_refused(self):
        # Bug caught: a fix above that let any reason in the sentence, any "which" or any "since", or any "when" with a
        # quote left in excuse the deferral: a wait on #7 is no reason to leave this follow-up, and a "when" or
        # "because" after a quote that did not come out may be quoted text.
        for r, hit in (("I haven't filed the follow-up, but #7 waits for your yes.", "haven't filed"),
                       ("I haven't filed the follow-up; #7 waits for your yes.", "haven't filed"),
                       ("I haven't filed the follow-up, and #7, which waits for your yes, is still open.", "haven't filed"),
                       ("I haven't filed the follow-up since your last message.", "haven't filed"),
                       ('I haven\'t filed it "because it needs your yes.', "haven't filed"),
                       ('"When the queue empties, I\'ll file the report.', "I'll file")):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), hit)

    def test_a_reason_for_one_task_does_not_excuse_a_task_joined_by_alongside(self):
        # Bug caught: a work of any words but "and" or "or" ("notices alongside the report") passed as one task, so the
        # report's approval, after "since" or "which", excused the notices too.
        for r in ("I haven't sent notices alongside the report since sending the report needs your approval.",
                  "I haven't sent notices alongside the report, which needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "haven't sent")

    def test_a_reason_for_another_action_on_the_same_work_does_not_excuse_it(self):
        # Bug caught: the "since" check compared only the work, so approval for sending excused the unfixed notice.
        r = ("I haven't fixed the final quarterly release notice since sending the final quarterly release notice needs"
             " your approval.")
        self.assertEqual(stop.undone_hit(r), "haven't fixed")

    def test_a_reason_naming_a_long_task_whole_still_excuses_it(self):
        # Bug caught: the one-task check above refusing a reason that names the same long work again in full or in
        # short, or a "which" after a work of three words (a word limit), or counting the verb of "I still need to
        # send ..." as a word of the work.
        for r in (("I haven't sent the quarterly release notice for the acme team since sending the quarterly release"
                   " notice for the acme team needs your approval."),
                  "I haven't sent the quarterly release notice since sending the notice needs your approval.",
                  "I haven't sent the quarterly release notice, which needs your approval.",
                  "I still need to send the release notice, which needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "")

    def test_a_reason_for_a_task_named_inside_another_does_not_excuse_it(self):
        # Bug caught: "that" was dropped as an article and the "since" object matched the work's last words, so approval
        # for the notice the report mentions excused the unsent report.
        for r in ("I haven't sent the report that mentions the notice since sending the notice needs your approval.",
                  "I haven't sent the report that mentions the notice, which needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "haven't sent")

    def test_a_reason_for_a_task_after_a_participle_or_in_addition_to_does_not_excuse_both(self):
        # Bug caught: a participle ("mentioning") or "in addition to" was in no word set, so the head ran past it and
        # approval for the notice, after "since" or "which", excused the unsent report too.
        for r in ("I haven't sent the report mentioning the notice since sending the notice needs your approval.",
                  "I haven't sent the report mentioning the notice, which needs your approval.",
                  ("I haven't sent the release notice in addition to the test report since sending the release notice"
                   " needs your approval."),
                  "I haven't sent the release notice in addition to the test report, which needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "haven't sent")

    def test_a_reason_for_a_task_after_a_particle_still_excuses_it(self):
        # Bug caught: "out" after the verb was read as a preposition that ends the head, so the head was empty and no
        # reason could name the notice: a valid approval reason was refused.
        for r in ("I haven't sent out the notice since sending the notice needs your approval.",
                  "I haven't sent out the notice since sending out the notice needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "")

    def test_a_task_with_an_ing_word_is_named_only_whole_or_from_the_ing_word(self):
        # Bug caught: an -ing word ended the head, so "the release" was read as the head of "the release testing report"
        # and its approval excused the unsent report. Only the whole task or the words from the -ing word name it.
        for r, hit in (("I haven't sent the release testing report since sending the release needs your approval.",
                        "haven't sent"),
                       ("I haven't sent the release testing report since sending the testing report needs your approval.",
                        "")):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), hit)

    def test_a_reason_for_a_described_task_or_a_subject_task_still_excuses_it(self):
        # Bug caught: a preposition that describes the task ("for QA") counted as a second task, and a deferral whose
        # work is the sentence's subject ("The follow-up is not filed yet") had no work, so valid reasons were refused.
        for r in ("I haven't sent the notice for QA, which needs your approval.",
                  "I haven't sent the notice for QA since sending the notice needs your approval.",
                  "The follow-up is not filed yet since filing the follow-up needs your approval."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "")


WAKE = "acme: #7 (card c20261201T000000-acme-7) is blocked since 2026-12-01T00:00:00Z: review failed"
LINE = "acme: not yet reported: blocked #7 (card c20261201T000000-acme-7)"


class HostDown(unittest.TestCase):
    """unreported() with the build host not reached (health gives nothing) and a kept snapshot with no blocked card:
    the card the wake named was retried in another session, and `foreman status` saved that snapshot."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        for name, value in (("FD", self.t), ("PENDING", self.t + "/pending")):
            p = mock.patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)
        for name, value in (("mine", [("acme", "")]), ("blocked_now", {}), ("recmain", None),
                            ("filing_now", 1796083200)):
            p = mock.patch.object(common, name, mock.Mock(return_value=value))
            p.start()
            self.addCleanup(p.stop)
        with open(self.t + "/last-wake.txt", "w", encoding="utf-8") as f:
            f.write(WAKE + "\n")
        with open(self.t + "/conveyor-snapshot-acme.json", "w", encoding="utf-8") as f:
            f.write(json.dumps({"health": {"blocked": []}}) + "\n")
        self.turn = {"meta": True, "opening": WAKE, "asks": []}

    def run_at(self, snap_after_wake):
        os.utime(self.t + "/last-wake.txt", (1796083000, 1796083000))
        t = 1796083100 if snap_after_wake else 1796082900
        os.utime(self.t + "/conveyor-snapshot-acme.json", (t, t))
        return unreported.unreported(self.turn, WAKE)

    def test_a_snapshot_saved_after_the_wake_without_the_card_lets_the_stop_pass(self):
        # Bug caught (stop.sh:275 finding): the wake's line was kept while the host was down, though a snapshot saved
        # after the wake no longer held the card, so the hook refused "Idle" until the host read again.
        self.assertEqual(self.run_at(True), "")

    def test_a_snapshot_saved_before_the_wake_still_holds_the_card(self):
        # Bug caught: a fix that read any kept snapshot would drop a card that blocked after the snapshot was saved.
        self.assertIn(LINE, self.run_at(False))

    def stop_reason(self, r, item, waked=True, rec=None):
        """The reason the reply Stop hook gives for "Idle" to the wake watch_conveyor.wake() makes of one blocked item
        of record r, with #7 still blocked and its block already in conveyor-reported.txt; "" when the stop passes.
        With waked False no wake was put: the owner's prompt opens the turn, and only `foreman status` names #7, blocked
        10 minutes before now (it names a card blocked 2 minutes or more). With rec, #7 is blocked in the health of
        record rec, and mine is read from the host file, not given."""
        card = "c20261201T000000-acme-7"
        for name, value in ((("mine", [(r, "")]),) if rec is None else ()) + (
                            ("blocked_now", {rec or r: [{"ref": "#7", "card": card, "since": "2026-12-01T00:00:00Z",
                                                         "why": "tests failed"}]}),
                            ("filing_now", 1796083200 + (0 if waked else 600))):
            p = mock.patch.object(common, name, mock.Mock(return_value=value))
            p.start()
            self.addCleanup(p.stop)
        wake = watch_conveyor.wake([f"{r}\tblocked:{card}\tblocked\t#7\t{item}"]) if waked else ""
        for name, text in (("last-wake.txt", wake), ("conveyor-reported.txt", f"{r}/blocked:{card}\n" if waked else ""),
                           ("t.jsonl", json.dumps({"type": "user", "isMeta": waked, "uuid": "u1",
                                                   "message": {"content": wake or "status?"}}) + "\n"
                            + json.dumps({"type": "assistant", "message": {"content": [{"type": "text",
                                                                                         "text": "Idle"}]}}) + "\n")):
            with open(f"{self.t}/{name}", "w", encoding="utf-8") as f:
                f.write(text)
        hook = stop.Hook(json.dumps({"transcript_path": self.t + "/t.jsonl"}))
        hook.block = mock.Mock(side_effect=SystemExit)
        try:
            stop.reply(hook)
        except SystemExit:
            return hook.block.call_args[0][0]
        return ""

    def test_a_blocked_wake_from_a_checkout_with_a_space_is_held(self):
        # Bug caught: NYR, wake_lines() and Cards.cleared() read only [A-Za-z0-9._-] project names, so the line of a
        # checkout named "Alpha Work" was dropped and Stop let "Idle" pass while #7 was still blocked.
        self.assertIn("Alpha Work: not yet reported: blocked #7",
                      self.stop_reason("Alpha Work", "#7 is blocked since 2026-12-01T00:00:00Z: tests failed"))

    def test_a_not_yet_reported_line_from_a_checkout_with_a_space_is_held(self):
        # Bug caught: NYR read only [A-Za-z0-9._-] project names, so the explicit form was dropped for "Alpha Work".
        self.assertIn("Alpha Work: not yet reported: blocked #7",
                      self.stop_reason("Alpha Work", "not yet reported: blocked #7"))

    def test_a_checkout_name_holding_the_blocked_phrase_is_held(self):
        # Bug caught: wake_lines() looked for " is blocked since " from the line's start, found it in the checkout's
        # own name, before its ": ", and dropped the line, so Stop let "Idle" pass.
        r = "Work is blocked since archive"
        self.assertIn(f"{r}: not yet reported: blocked #7",
                      self.stop_reason(r, "#7 is blocked since 2026-12-01T00:00:00Z: tests failed"))

    def test_a_status_line_from_a_checkout_with_a_colon_is_held(self):
        # Bug caught (review finding): with no host file, `foreman status` named "Alpha: Work: not yet reported:
        # blocked #7 (card ...)", but Cards.cleared() read the project only up to its first ": ", did not match the
        # line, counted it cleared, and Stop let "Idle" pass while #7 was still blocked.
        self.assertIn("Alpha: Work: not yet reported: blocked #7 (card c20261201T000000-acme-7)",
                      self.stop_reason("Alpha: Work", "", waked=False))

    def test_a_blocked_wake_from_a_checkout_with_a_colon_is_held(self):
        # Bug caught (review finding): wake_lines() and wake_left() read the project only up to its first ": ", so the
        # wake's line of the checkout "Alpha: Work" was read as Alpha's, left out, and Stop let "Idle" pass.
        self.assertIn("Alpha: Work: not yet reported: blocked #7",
                      self.stop_reason("Alpha: Work", "#7 is blocked since 2026-12-01T00:00:00Z: tests failed"))

    def test_a_wake_queued_under_the_folder_name_before_registration_is_held(self):
        # Bug caught (F1, F2): the checkout "Alpha: Work" queued the wake of #7, then a record Work, its main a link to
        # the checkout, was added. Stop read only mine's name Work, dropped the "Alpha: Work" line, and `foreman status`
        # names #7 only 2 minutes after it blocked, so "Idle" passed while #7 was blocked in Work's health.
        m = self.t + "/Alpha: Work"
        os.makedirs(m)
        os.makedirs(self.t + "/alpha")
        os.symlink(m, self.t + "/work")
        with open(self.t + "/host.json", "w", encoding="utf-8") as f:
            f.write(json.dumps({"records": [{"repo": "Alpha", "main": self.t + "/alpha"},
                                            {"repo": "Work", "main": self.t + "/work"}]}))
        for name, value in (("mine", MINE), ("HOSTF", self.t + "/host.json"), ("CONVEYOR_MAIN", m)):
            p = mock.patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)
        self.assertIn("Work: not yet reported: blocked #7",
                      self.stop_reason("Alpha: Work", "#7 is blocked since 2026-12-01T00:00:00Z: tests failed",
                                       rec="Work"))

    def test_a_records_read_is_dated_by_its_recordsreadat_to_the_millisecond(self):
        # Bug caught (E1): the status's records read was dated by snapshotAt + snapshotAge, up to 999 ms early, as
        # snapshotAt is cut to the second: a kept file of 23:55:00.800 read at 1796083000.400 printed 23:55:00
        # (1796082900) and 99.600, 1796082999.600, not after the wake at 1796083000, so "Idle" stayed refused. Its recordsReadAt, 1796083000.4, lets it pass; 1796082999.9, a read before the wake
        # (the card may not have blocked yet), still holds the card.
        for read, held in ((1796083000.4, False), (1796082999.9, True)):
            with self.subTest(read=read):
                with open(self.t + "/conveyor-snapshot-acme.json", "w", encoding="utf-8") as f:
                    f.write(json.dumps({"snapshotAt": "2026-11-30T23:55:00Z", "snapshotAge": 99.6, "recordsNewer": True,
                                        "recordsNow": {"blocked": [], "waiting": []}, "recordsReadAt": read,
                                        "health": {"time": "2026-11-30T23:55:00Z", "blocked": []}}) + "\n")
                self.assertEqual(LINE in self.run_at(True), held, read)


if __name__ == "__main__":
    unittest.main()
