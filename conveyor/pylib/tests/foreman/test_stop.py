# SPDX-License-Identifier: Apache-2.0
"""The Foreman's reply Stop hook (pylib/foreman/stop.py): which deferrals undone_hit() refuses, and which wake lines
unreported() (pylib/foreman/unreported.py) still holds when the build host does not read. Run by conveyor/unit/unit.sh
when stop.py or unreported.py changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone:
python3 conveyor/pylib/tests/foreman/test_stop.py."""
# unit: conveyor/pylib/foreman/stop.py
# unit: conveyor/pylib/foreman/plugin_notes.py
# unit: conveyor/pylib/foreman/history.py
# unit: conveyor/pylib/foreman/step.py
# unit: conveyor/pylib/foreman/unreported.py
# unit: conveyor/pylib/foreman/relheld.py
# unit: conveyor/pylib/foreman/common_health.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
import importlib
import io
import json
import os
import shlex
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
step = importlib.import_module("pylib.foreman.step")
picker = importlib.import_module("pylib.foreman.picker")
claim = importlib.import_module("pylib.foreman.common_claim")
unreported = importlib.import_module("pylib.foreman.unreported")
relheld = importlib.import_module("pylib.foreman.relheld")
HOSTREAD, FRESHWAITS = relheld.hostread, relheld.freshwaits  # the real readers, for a case whose setUp mocks them
BLOCKED_NOW = common.blocked_now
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
        # Bug caught (self-heals he8aed0539248, h93a2dc5cc149): a single quote with ", " inside that closes with no
        # sentence end before its mark stayed in, including when its last word ends in s, x or z (standalone or last in
        # a compact list), so the stop refused a reply that only names the phrase. One whose mark may be a possessive's
        # before a noun ("owners' notes?", "owners' in-progress notes?") still stays in.
        for r in ("The hook matches 'Yes, but want me to file it' in this reply.",
                  "The hook matches 'Yes, but want me to file the changes' in this reply.",
                  "The hook matches 'Yes, but want me to file the box' in this reply.",
                  "The hook matches 'Yes, but want me to file the quiz'.",
                  "The hook matches 'Yes, but want me to file the changes'",
                  "The hook checks ['x','Yes, but want me to file the changes']."):
            with self.subTest(reply=r):
                self.assertEqual(stop.undone_hit(r), "")
        for r in ("I read 'the docs, want me to update the owners' notes?",
                  "I read 'the docs, want me to update the owners' in-progress notes?"):
            with self.subTest(reply=r):
                self.assertNotEqual(stop.undone_hit(r), "")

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

    def test_rewritten_stop_replaces_only_this_turns_refused_notes(self):
        path = self.t + "/t.jsonl"
        hook = stop.Hook(json.dumps({"transcript_path": path}))
        hook.block = mock.Mock(side_effect=SystemExit)
        tracking = self.t + "/plugin-bugs-turn.json"
        prefix = "Plugin problem (for the conveyor-belt repo): "

        def reply(uuid, *problems):
            text = "\n".join(prefix + p for p in problems) or "Idle"
            with open(path, "w", encoding="utf-8") as f:
                f.write(json.dumps({"type": "user", "uuid": uuid, "message": {"content": "status?"}}) + "\n"
                        + json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}}) + "\n")
            return stop.reply(hook)

        with mock.patch.object(common, "plugin_home", return_value=False), \
                mock.patch.object(stop, "unreported", side_effect=["missing", "missing", "", "missing", "missing"]):
            with self.assertRaises(SystemExit):
                reply("u1", "setup fails")
            with self.assertRaises(SystemExit):
                reply("u2", "watch hangs", "list stalls")
            self.assertEqual(reply("u2", "board shows stale data"), 0)
            saved = common._read(self.t + "/plugin-bugs.md", whole=True)
            self.assertEqual([line.split(" · ")[2] for line in saved.splitlines() if " · card " in line],
                             ["setup fails", "board shows stale data"])
            self.assertFalse(os.path.exists(tracking))
            with self.assertRaises(SystemExit):
                reply("u3", "release fails")
            with open(tracking, encoding="utf-8") as f:
                self.assertEqual(json.load(f)["uuid"], "u3")
            with self.assertRaises(SystemExit):
                reply("u4")
            self.assertFalse(os.path.exists(tracking))

    def run_at(self, snap_after_wake):
        os.utime(self.t + "/last-wake.txt", (1796083000, 1796083000))
        t = 1796083100 if snap_after_wake else 1796082900
        os.utime(self.t + "/conveyor-snapshot-acme.json", (t, t))
        return unreported.unreported(self.turn, WAKE)

    def test_terminal_blocked_wake(self):
        """Neither Idle nor a cancelled question clears the block. A matching logged act clears it on retry."""
        os.utime(self.t + "/conveyor-snapshot-acme.json", (1796082900, 1796082900))
        # The watcher's next message must not erase the block from this turn.
        with open(self.t + "/last-wake.txt", "w", encoding="utf-8") as f:
            f.write("A later wake")
        driver, reader = mock.Mock(), mock.Mock(return_value=None)
        ask = {"header": "Review", "question": "Retry acme #7?", "multiple": False,
               "options": [{"label": "Retry", "description": "Run again"}, {"label": "Wait", "description": "Hold"}]}
        decision = json.dumps({"question": ask["question"], "answeredAt": None, "id": "one", "askedAt": "today"})
        idle = {"reply": {"text": "Idle"}}
        requests = iter([idle, {"ask": ask}, idle, idle, idle, idle, idle, idle])

        def events(_):
            return [{"id": "one", "finished": True, "error": False, "text": json.dumps(next(requests))}]

        driver.events = events
        output, errors = io.StringIO(), io.StringIO()
        with mock.patch.object(common, "holds", return_value=True), \
                mock.patch.object(picker.run, "MAIN", self.t), \
                mock.patch.object(claim, "terminal_sid", "fm-codex-" + "a" * 32), \
                mock.patch.object(stop, "_run", return_value=(0, "")), mock.patch.object(step, "_run") as paid, \
                mock.patch.object(picker, "_input", return_value=None), \
                mock.patch.object(picker, "_call", side_effect=["", decision, ""]), \
                mock.patch("sys.stdout", output), mock.patch("sys.stderr", errors):
            self.assertIsNone(step.turn(driver, WAKE, reader, wake=WAKE))
            self.assertIn(LINE, paid.call_args.args[-1])
            self.assertIsNone(step.turn(driver, WAKE, reader, wake=WAKE))
            self.assertEqual(paid.call_count, 6)
            self.assertIn("pending", errors.getvalue())
            reader.assert_not_called()
            self.assertNotIn("Idle", output.getvalue())

            def record(*args):
                if LINE in args[-1]:
                    with open(self.t + "/rulings.jsonl", "w", encoding="utf-8") as f:
                        f.write(json.dumps({"source": "standing", "answer": "retried acme #7",
                                            "utc": "2026-12-01T00:01:00Z"}))

            paid.side_effect = record
            self.assertEqual(step.turn(driver, WAKE, reader, wake=WAKE), "one")
        reader.assert_called_once_with(idle)
        self.assertEqual(output.getvalue().splitlines().count("Idle"), 1)
        rows = map(json.loads, common._read(self.t + "/turns.jsonl").splitlines())
        self.assertEqual(sum(r["kind"] == "accepted" and not r["data"] for r in rows), 1)

    def test_a_snapshot_saved_after_the_wake_without_the_card_lets_the_stop_pass(self):
        # Bug caught (stop.sh:275 finding): the wake's line was kept while the host was down, though a snapshot saved
        # after the wake no longer held the card, so the hook refused "Idle" until the host read again.
        self.assertEqual(self.run_at(True), "")

    def test_a_snapshot_saved_before_the_wake_still_holds_the_card(self):
        # Bug caught: a fix that read any kept snapshot would drop a card that blocked after the snapshot was saved.
        self.assertIn(LINE, self.run_at(False))

    def stop_reason(self, r, item, waked=True, rec=None, ask=None, act=None):
        """The reason the reply Stop hook gives for "Idle" to the wake watch_conveyor.wake() makes of one blocked item
        of record r, with #7 still blocked and its block already in conveyor-reported.txt; "" when the stop passes.
        With waked False no wake was put: the owner's prompt opens the turn, and only `foreman status` names #7, blocked
        10 minutes before now (it names a card blocked 2 minutes or more). With rec, #7 is blocked in the health of
        record rec, and mine is read from the host file, not given. With ask, the turn asks the owner that question via
        AskUserQuestion before replying Idle; with act, a standing act with that answer is logged after the block."""
        card = "c20261201T000000-acme-7"
        for name, value in ((("mine", [(r, "")]),) if rec is None else ()) + (
                            ("blocked_now", {rec or r: [{"ref": "#7", "card": card, "since": "2026-12-01T00:00:00Z",
                                                         "why": "tests failed"}]}),
                            ("filing_now", 1796083200 + (0 if waked else 600))):
            p = mock.patch.object(common, name, mock.Mock(return_value=value))
            p.start()
            self.addCleanup(p.stop)
        wake = watch_conveyor.wake([f"{r}\tblocked:{card}\tblocked\t#7\t{item}"]) if waked else ""
        mid = ""
        if ask:
            mid = (json.dumps({"type": "assistant", "message": {"content": [
                       {"type": "tool_use", "id": "tu1", "name": "AskUserQuestion",
                        "input": {"questions": [{"question": ask}]}}]}}) + "\n"
                   + json.dumps({"type": "user", "message": {"content": [
                       {"type": "tool_result", "tool_use_id": "tu1", "is_error": False, "content": "ok"}]}}) + "\n")
        if act:
            with open(f"{self.t}/rulings.jsonl", "w", encoding="utf-8") as f:
                f.write(json.dumps({"source": "standing", "answer": act, "utc": "2026-12-01T00:01:00Z"}) + "\n")
        for name, text in (("last-wake.txt", wake), ("conveyor-reported.txt", f"{r}/blocked:{card}\n" if waked else ""),
                           ("t.jsonl", json.dumps({"type": "user", "isMeta": waked, "uuid": "u1",
                                                   "message": {"content": wake or "status?"}}) + "\n"
                            + mid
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
        # Bug caught (review finding): wake_lines() read the project only up to its first ": ", so the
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

    def test_a_checkout_name_holding_asks_phrase_is_not_listed_as_asks(self):
        # Self-heals entry hed527f47c3e9. Bug caught: unreported() split keep into blocked and asks by substring
        # (": not yet reported: asks " in x), so a checkout named "Alpha: not yet reported: asks Work" with a blocked
        # card #7 was listed in both refusal messages and asked the Foreman to handle a decision that does not exist.
        r = "Alpha: not yet reported: asks Work"
        reason = self.stop_reason(r, "#7 is blocked since 2026-12-01T00:00:00Z: tests failed")
        self.assertIn(f"A blocked card is not yet reported: {r}: not yet reported: blocked #7", reason)
        self.assertNotIn("A card that asks the owner a decision is not yet reported:", reason)

    def test_a_question_or_act_naming_the_aliased_wake_project_clears_the_card(self):
        # Self-heals entry h549a93062f1a. Bug caught: wake_lines() rewrote a folder-aliased wake ("Alpha: Desk") to
        # the registered record name ("Work"), and Cards.cleared() passed only "Work" to names(), so an AskUserQuestion
        # or standing act naming "Alpha: Desk #7" (the name the relayed wake showed) failed to clear the card.
        m = self.t + "/Alpha: Desk"
        os.makedirs(m)
        os.symlink(m, self.t + "/work")
        with open(self.t + "/host.json", "w", encoding="utf-8") as f:
            f.write(json.dumps({"records": [{"repo": "Work", "main": self.t + "/work"}]}))
        for name, value in (("mine", MINE), ("HOSTF", self.t + "/host.json"), ("CONVEYOR_MAIN", m)):
            p = mock.patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)
        item = "#7 is blocked since 2026-12-01T00:00:00Z: tests failed"
        self.assertEqual(self.stop_reason("Alpha: Desk", item, rec="Work",
                                          ask="Should I retry Alpha: Desk #7?"), "")
        self.assertEqual(self.stop_reason("Alpha: Desk", item, rec="Work",
                                          act="Retried Alpha: Desk #7"), "")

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


PART = "c20261210T182707-acme-0"
RELLINE = f"acme: not yet reported: released but held {PART} (issue #7)"


class ReleasedHeld(unittest.TestCase):
    """unreported() with split part PART of #7 filed held at 2026-12-10T18:27:07Z, and #7 released at 23:00 (the
    owner's release of #7 did not reach its part, #3230): the reply is refused until a step on the part."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        self.part = {"id": PART, "card": None, "title": "Slice 1", "body": "Follow-up of #7: slice 1 of 3.",
                     "held": True, "filedheld": True, "label": "Split part of #7", "parent": 7,
                     "time": "2026-12-10T18:27:07Z"}
        self.waiting = []
        for name, value in (("FD", self.t), ("PENDING", self.t + "/pending")):
            p = mock.patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)
        for name, value in (("mine", mock.Mock(return_value=[("acme", "")])), ("recmain", mock.Mock(return_value="/m")),
                            ("filing_now", mock.Mock(return_value=1796083200)), ("host_ssh", mock.Mock(return_value=None)),
                            ("repo_slug", mock.Mock(return_value="example/acme")),
                            ("blocked_now", lambda repos, both=False: {"blocked": {}, "waiting": {"acme": self.waiting}}
                             if both else {})):
            p = mock.patch.object(common, name, value)
            p.start()
            self.addCleanup(p.stop)
        self.ctl, self.moved, self.splits, self.waits = {"released": {"7": "2026-12-10T23:00:00Z"}}, None, [], None
        for name, value in (("hostread", lambda main: {"cards": {"cards": [self.part]}, "ctl": self.ctl,
                                                       "moved": self.moved, "splits": self.splits}),
                            ("freshwaits", lambda repo, main: self.waits)):
            p = mock.patch.object(relheld, name, value)
            p.start()
            self.addCleanup(p.stop)

    def reason(self, asks=()):
        return unreported.unreported({"meta": False, "opening": "", "asks": list(asks)}, "")

    def test_the_reply_is_refused_naming_the_part(self):
        # Bug caught (#3233 D1): no check read held parts, so "Idle" passed while the owner's release of #7 left its
        # part held for hours. The Stop hook now refuses the reply and names the card id.
        with open(self.t + "/t.jsonl", "w", encoding="utf-8") as f:
            f.write(json.dumps({"type": "user", "uuid": "u1", "message": {"content": "status?"}}) + "\n"
                    + json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "Idle"}]}}) + "\n")
        hook = stop.Hook(json.dumps({"transcript_path": self.t + "/t.jsonl"}))
        hook.block = mock.Mock(side_effect=SystemExit)
        with self.assertRaises(SystemExit):
            stop.reply(hook)
        self.assertIn(RELLINE, hook.block.call_args[0][0])

    def test_a_step_on_the_part_lets_the_reply_pass(self):
        # Bug it catches (#3233 D2, D3): a check that kept refusing after the Foreman's step would block every turn.
        # The release takes held away; the owner's new hold stamps heldat after the release; the question names it.
        was = dict(self.part)
        for name, part, asks in (("released", {k: v for k, v in was.items() if k not in ("held", "filedheld")}, ()),
                                 ("held again", {**was, "heldat": "2026-12-10T23:30:00Z"}, ()),
                                 ("asked", was, (f"Hold or release {PART}?",))):
            with self.subTest(name):
                self.part = part
                self.assertEqual(self.reason(asks), "")
        # A question that names another card id is no step on this one.
        self.part = was
        self.assertIn(RELLINE, self.reason(("Hold or release c20261210T182707-acme-01?",)))

    def test_a_part_held_for_its_own_reason_does_not_refuse(self):
        # Bug it catches (#3233 D5): a part whose card waits for the owner's yes to a visible change, or that waits on
        # another card, is held for its own reason; refusing on it would ask the Foreman to release what must wait.
        self.waiting = [{"ref": "Slice 1", "card": PART, "since": "2026-12-10T23:10:00Z", "why": "Visible change"}]
        self.assertEqual(self.reason(), "")
        self.waiting = []
        self.part["body"] = "Follow-up of #7: slice 1 of 3.\nDepends on: c20261210T182707-acme-1"
        self.waits = {"cards": {PART: ["c20261210T182707-acme-1"]}, "issues": {}}
        self.assertEqual(self.reason(), "")
        # Bug it catches (review E1): a wait read from the part's own `Depends on:` line outlived the card it named.
        # The current queue is the one source. If it names no wait or cannot be read, the part is named.
        for waits in ({"cards": {PART: []}, "issues": {}}, None):
            with self.subTest(waits=waits):
                self.waits = waits
                self.assertIn(RELLINE, self.reason())

    def test_slow_health_does_not_refuse_a_part_waiting_for_approval(self):
        def read(cmd, limit, *args, **kw):
            if limit < 16:
                return 124, ""
            return 0, json.dumps({"blocked": [], "waiting": [{"card": PART}]})

        with mock.patch.dict(os.environ, CONVEYOR_FOREMAN_ASK=""), \
                mock.patch.object(common, "blocked_now", BLOCKED_NOW), mock.patch.object(common, "askrun", read):
            self.assertEqual(self.reason(), "")

    def test_stop_reuses_current_wait_without_rebuilding(self):
        snap = {"controlNewer": False, "recordsNewer": False,
                "queue": {"cards": [{"card": PART, "waitsFor": ["c20261210T182707-acme-1"]}]}}
        with mock.patch.object(relheld, "freshwaits", FRESHWAITS), \
                mock.patch.object(common, "ask", return_value=(0, json.dumps(snap))) as ask:
            self.assertEqual(self.reason(), "")
            self.assertEqual([c.args[2:] for c in ask.call_args_list], [("snapshot",)])

    def test_stop_honors_live_wait_after_slow_fresh_snapshot(self):
        # The ordinary ask timed out before a minute-long build could show the dependency.
        def ask(repo, main, *args, limit=45):
            if limit < 60:
                return 124, ""
            return 0, json.dumps({"queue": {"cards": [{"card": PART, "waitsFor": ["c20261210T182707-acme-1"]}],
                                            "holding": []}})

        with mock.patch.object(relheld, "freshwaits", FRESHWAITS), mock.patch.object(common, "ask", ask), \
                mock.patch.object(common, "ask_limit", return_value=45):
            self.assertEqual(self.reason(), "")

    def test_freshwaits_rebuilds_when_freshness_is_unknown(self):
        # Bug it catches (review E7): the kept snapshot's waits, built before `control depends 12 remove 11`, still
        # kept #12 out. The waits come from `snapshot --fresh`; one that fails or does not read gives no waits.
        snap = {"queue": {"cards": [{"card": PART, "waitsFor": ["c20261210T182707-acme-1"]}, {"card": None}],
                          "holding": [{"issue": 12, "waitsFor": [11]}, {"issue": 13, "waitsFor": []}]}}
        got = []

        def ask(repo, main, *args, **kw):
            got.append(args)
            return 0, json.dumps(snap)
        with mock.patch.object(common, "ask", ask):
            self.assertEqual(FRESHWAITS("acme", "/m"), {"cards": {PART: ["c20261210T182707-acme-1"]},
                                                         "issues": {"12": [11], "13": []}})
            self.assertEqual(got, [("snapshot",), ("snapshot", "--fresh")])
        # Bug it catches (review E9): after `control dep-guard off` and `control force 12` the snapshot keeps #12's
        # waitsFor with forced: true, but the pick no longer waits on #11, so #12 must count as waiting on nothing.
        snap = {"queue": {"cards": [{"card": PART, "forced": True, "waitsFor": ["c20261210T182707-acme-1"]}],
                          "holding": [{"issue": 12, "forced": True, "waitsFor": [11]}]}}
        with mock.patch.object(common, "ask", mock.Mock(return_value=(0, json.dumps(snap)))):
            self.assertEqual(FRESHWAITS("acme", "/m"), {"cards": {PART: []}, "issues": {"12": []}})
        for rc, out in ((124, json.dumps(snap)), (0, "not json"), (0, "[]"), (0, '{"queue": null}')):
            with self.subTest(rc=rc, out=out), mock.patch.object(common, "ask", mock.Mock(return_value=(rc, out))):
                self.assertIsNone(FRESHWAITS("acme", "/m"))

    def test_a_part_filed_as_a_github_issue_is_released_held(self):
        # Bug it catches (review E2): with rules.splitissues on, a split part is GitHub issue #12 that the control
        # record holds (splitplace()), not a card; a check of the cards alone never named it.
        self.part = {}
        self.ctl = {"held": [12], "released": {"7": "2026-12-10T23:00:00Z"}}
        self.splits = [{"issue": 7, "filed": [11, 12]}]
        self.moved = {"12": {"col": "held", "at": "2026-12-10T18:27:07Z", "seen": "2026-12-10T23:50:00Z"}}
        line = "acme: not yet reported: released but held #12 (issue #7)"
        self.assertIn(line, self.reason())
        # Bug it catches (review E6): a question that names a bare #12, or #12 of another project, is no step on acme's
        # #12; one that names it with its project or repository is.
        for ask in ("Hold or release #12?", "Should I release beta #12?", "Release other/acme#12?"):
            with self.subTest(ask):
                self.assertIn(line, self.reason((ask,)))
        # Inline code around the project used to hide an otherwise exact release question.
        for ask in ("Should I release acme #12?", "Should I release `acme` #12?", "Release example/acme#12?"):
            with self.subTest(ask):
                self.assertEqual(self.reason((ask,)), "")
        # Released and held again by the owner after #7's release: its time in Held is the new hold's.
        self.moved = {"12": {"col": "held", "at": "2026-12-10T23:30:00Z"}}
        self.assertEqual(self.reason(), "")
        # Bug it catches (review E5): `control hold 12` of #12 held already keeps its time in Held; the owner's hold
        # is dated in its entry's owned (movedhold()).
        self.moved = {"12": {"col": "held", "at": "2026-12-10T18:27:07Z", "owned": "2026-12-10T23:30:00Z"}}
        self.assertEqual(self.reason(), "")
        self.moved = {"12": {"col": "held", "at": "2026-12-10T18:27:07Z", "owned": "2026-12-10T22:00:00Z"}}
        self.assertIn(line, self.reason())
        # Held for its own reason: it waits on #11, or on the owner's yes to a visible change.
        self.moved = {"12": {"col": "held", "at": "2026-12-10T18:27:07Z"}}
        self.waits = {"cards": {}, "issues": {"12": [11]}}
        self.assertEqual(self.reason(), "")
        self.waits, self.waiting = None, [{"ref": "#12", "card": None, "since": "2026-12-10T23:10:00Z", "why": "Visible change"}]
        self.assertEqual(self.reason(), "")

    def test_foreman_status_names_the_part_above_the_held_list(self):
        # Bug it catches (#3233 D3): `foreman status` named the part only in its long "held cards" list, with nothing
        # to say the owner's release of #7 had not reached it, so it sat held for hours. Run through status_needs(),
        # the status's real caller of the line.
        watch_record = importlib.import_module("pylib.foreman.watch_record")
        watch_jq = importlib.import_module("pylib.foreman.watch_jq")
        for k, v in (("SEEN", self.t + "/conveyor-reported.txt"), ("PROBLEMS", watch_jq.problems()),
                     ("KINDS", CODE + "/../.claude/scripts/dashboard_needs.json")):
            p = mock.patch.object(watch_record, k, v)
            p.start()
            self.addCleanup(p.stop)
        h = {"loop": True, "gh": True, "time": "2026-12-10T23:30:00Z", "pushFailingSince": None, "state": "running",
             "blocked": [], "waiting": [], "stuck": []}
        q = [{"card": PART, "kind": "Split part of #7", "cardKind": "issue", "created": "2026-12-10T18:27:07Z",
              "held": True, "waitsFor": [], "rule": None}]
        snap = json.dumps({"snapshotAt": "2026-12-10T23:30:00Z", "health": h, "belt": [], "queue": {"cards": q},
                           "open": {"held": []}})

        def status():
            with mock.patch("sys.stdout", new_callable=io.StringIO) as o:
                watch_conveyor.status_needs("acme", snap, 1796083200)
            return [x for x in o.getvalue().splitlines() if x.startswith("acme ")]
        got = status()
        self.assertEqual(got[0], f"acme released but held: {PART}", got)
        self.assertTrue(got[1].startswith(f"acme held cards: {PART} "), got)
        # Bug it catches (slice D2): a part held for its own reason (here: it waits for the owner's yes to a visible
        # change) on the line would ask the owner to release what must wait; it stays in the held list alone.
        self.waiting = [{"ref": "Slice 1", "card": PART, "since": "2026-12-10T23:10:00Z", "why": "Visible change"}]
        got = status()
        self.assertEqual([x for x in got if "released but held" in x], [], got)
        self.assertTrue(got[0].startswith(f"acme held cards: {PART} "), got)

    def test_foreman_status_names_the_part_when_no_snapshot_reads(self):
        # Bug it catches (self-heals hd5fb4f1ef15c): status_one() returned on "no snapshot" before relheld.lines(), so
        # `foreman status` omitted the released-but-held line even though relheld reads state files without a snapshot.
        watch_record = importlib.import_module("pylib.foreman.watch_record")
        errf = self.t + "/status.err"
        open(errf, "w", encoding="utf-8").close()
        with mock.patch.object(watch_record, "ask", return_value=(124, "")), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as o:
            watch_conveyor.status_one("acme", "/m", errf)
        lines = o.getvalue().splitlines()
        self.assertTrue(any(x.startswith("acme: no snapshot (") for x in lines), lines)
        self.assertIn(f"acme released but held: {PART}", lines)

    def test_a_release_before_the_hold_or_none_is_not_released_held(self):
        # Bug it catches: a part filed held after its issue's release (held for another cause), or an issue never
        # released, has no release that failed to reach it.
        self.assertEqual(relheld.released_held({"cards": [self.part]}, {"released": {"7": {"at": "2026-12-10T18:00:00Z"}}}), [])
        self.assertEqual(relheld.released_held({"cards": [self.part]}, {"released": {}}), [])
        self.assertEqual(relheld.released_held({"cards": [self.part]}, {"released": {"7": {"at": "2026-12-10T19:00:00Z"}}}),
                         [(PART, 7)])

    def test_hostread_reads_the_records_of_the_state_folder(self):
        # Bug it catches: a record read in the wrong order, or from the wrong folder, would find no part ever; a split
        # line older than the last one of its issue, or one a line that does not read hides, would name the wrong
        # parts. It runs the real shell command against a stub engine that only answers state-dir.
        m, st = self.t + "/main", self.t + "/state"
        os.makedirs(m + "/.conveyor")
        os.makedirs(m + "/conveyor")
        os.makedirs(st + "/testactions")
        os.makedirs(st + "/archive")
        files = {"/control.json": json.dumps(self.ctl), "/testactions/cards.json": json.dumps({"cards": [self.part]}),
                 "/moved.json": json.dumps({"12": {"col": "held", "at": "2026-12-10T18:27:07Z"}}),
                 "/archive/ended.jsonl": "\n".join(json.dumps(x) for x in (
                     {"card": "c0", "step": "picked", "issue": 11, "entry": "c20261210T182707-acme-1"},
                     {"card": "c1", "step": "split", "issue": 7, "split": {"filed": [9]}},
                     {"card": "c3", "step": "split", "issue": 8, "split": {"filed": [10]}},
                     {"card": "c0", "step": "landed", "issue": 11})) + "\nnot json\n",
                 "/cards.jsonl": "\n".join(json.dumps(x) for x in (
                     {"card": "c1", "step": "picked", "issue": 7},
                     # A cards-only split must not revive the archived filing of #10.
                     {"card": "c4", "step": "split", "issue": 8, "split": {"cards": ["part"]}},
                     {"card": "c2", "step": "split", "issue": 7, "split": {"filed": [11, 12]}})) + "\n"}
        for k, v in files.items():
            with open(st + k, "w", encoding="utf-8") as f:
                f.write(v)
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        with open(m + "/conveyor/conveyor.sh", "w", encoding="utf-8") as f:
            f.write(f'[ "$1" = state-dir ] && echo {shlex.quote(st)}\n')
        with mock.patch.object(common, "host_ssh", mock.Mock(return_value=None)):
            self.assertEqual(HOSTREAD(m), {"ctl": self.ctl, "cards": {"cards": [self.part]},
                                           "moved": {"12": {"col": "held", "at": "2026-12-10T18:27:07Z"}},
                                           "splits": [{"issue": 7, "filed": [11, 12]}]})


if __name__ == "__main__":
    unittest.main()
