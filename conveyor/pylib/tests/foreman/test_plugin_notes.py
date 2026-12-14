# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/plugin_notes.py, the notes of the Foreman's plugin-problem lines in $FD/plugin-bugs.md, through
note_lines(), the one call the stop hook makes (stop.py): what a line notes, and which notes a filed line removes.
Run by conveyor/unit/unit.sh when pylib/foreman/plugin_notes.py changes: PYTHONPATH=conveyor python3 -S -m unittest,
or alone, as the Test step runs it: python3 conveyor/pylib/tests/foreman/test_plugin_notes.py."""
# unit: conveyor/pylib/foreman/plugin_notes.py
# unit: conveyor/pylib/foreman/history.py
import importlib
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
history = importlib.import_module("pylib.foreman.history")
plugin_notes = importlib.import_module("pylib.foreman.plugin_notes")

LINE = "Plugin problem (for the conveyor-belt repo): "


class Notes(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        fd = mock.patch.object(common, "FD", self.t)
        fd.start()
        self.addCleanup(fd.stop)
        self.notes = plugin_notes.Notes()
        self.addCleanup(self.notes.unlock)

    def text(self):
        with open(self.t + "/plugin-bugs.md", encoding="utf-8") as f:
            return f.read()

    def test_reworded_filing_does_not_leave_the_refused_note_unfiled(self):
        plugin_notes.note_lines(LINE + "watch hangs", self.notes, "u1")
        plugin_notes.note_lines(LINE + "idle timer never fires, filed as #5", self.notes, "u1")
        self.assertEqual(self.text(), plugin_notes.NOTE_HEAD)

    def test_partial_filing_keeps_omitted_problem_even_with_a_new_report(self):
        for extra in ("", "board shows stale data"):
            with self.subTest(extra=extra):
                plugin_notes.note_lines(LINE + "watch hangs\n" + LINE + "list stalls", self.notes, "u1")
                reply = LINE + "watch hangs, filed as #5"
                if extra:
                    reply += "\n" + LINE + extra
                plugin_notes.note_lines(reply, self.notes, "u1")
                self.assertEqual([line.split(" · ")[2] for line in self.text().splitlines() if line.startswith("- ")],
                                 ["list stalls", extra] if extra else ["list stalls"])

    def test_terminal_correction_replaces_reworded_problem(self):
        turn = history.History("fm-codex-" + "a" * 32)
        with mock.patch.object(turn, "current", return_value=True), \
                mock.patch.object(history.stop, "state_reason", return_value=""), \
                mock.patch.object(common, "plugin_home", return_value=True):
            turn._open_turn("", None)
            for problem in ("watch hangs", "idle timer never fires"):
                self.assertIn("Not filed: " + problem, turn.dispatch(None, {"reply": LINE + problem}))
            self.assertIsNone(turn._stop("Done."))
        self.assertFalse(os.path.exists(self.notes.tracking))
        self.assertIn("idle timer never fires", self.text())
        self.assertNotIn("watch hangs", self.text())

    def test_identical_reports_on_different_cards_do_not_hide_each_other(self):
        cards = ["c20260101T000000-x", "c20260101T000000-y"]
        for card in cards:
            self.notes.put("setup fails", f"setup fails, card {card}")
        self.assertEqual([x.split(" · ")[1] for x in self.text().splitlines() if x.startswith("- ")],
                         [f"card {card}" for card in cards])

    def test_longer_and_shorter_rewrites_replace_in_place_and_keep_other_turns(self):
        tail = "cause not checked: stale cache, card -"
        short = f"setup fails, {tail}"
        other = "build fails, card -"
        plugin_notes.note_lines(LINE + short, self.notes)
        plugin_notes.note_lines(LINE + other, self.notes)
        for report in (f"setup fails, exits early, {tail}", short):
            plugin_notes.note_lines(LINE + report, self.notes)
            self.assertEqual([x.split(" · ")[2] for x in self.text().splitlines() if x.startswith("- ")],
                             [report, other])

    def test_rewrite_leaves_filed_note_and_replaces_private_file_atomically(self):
        filed = "- earlier · card - · setup fails, filed as #5 · evidence: -"
        with open(self.notes.path, "w", encoding="utf-8") as f:
            f.write(filed)
        os.chmod(self.notes.path, 0o600)
        plugin_notes.note_lines(LINE + "setup fails, old result", self.notes)
        with open(self.notes.path, encoding="utf-8") as before:
            plugin_notes.note_lines(LINE + "setup fails, new result, evidence ~/new.log", self.notes)
            self.assertIn("old result", before.read())
        self.assertEqual(os.stat(self.notes.path).st_mode & 0o777, 0o600)
        first, second = self.text().splitlines()
        self.assertEqual(first, filed)
        self.assertIn("new result, evidence ~/new.log · evidence: ~/new.log", second)

    def test_evidence_is_the_log_not_the_commands_path(self):
        # Bug caught: the note took the first path of the line, the one in its command (conveyor/conveyor.sh), as its
        # evidence in place of the log the Foreman read (~/cards/x.log), with the command tagged [likely] or not.
        for seen in ("bash conveyor/conveyor.sh fails [likely], the log ~/cards/x.log confirms exit status 1, it should pass",
                     "bash conveyor/conveyor.sh stops, the log ~/cards/y.log confirms exit status 1, it should pass"):
            plugin_notes.note_lines(f"{LINE}{seen}, card -, evidence -", self.notes)
        ev = [x.rsplit(" · evidence: ", 1)[1] for x in self.text().splitlines() if x.startswith("- ")]
        self.assertEqual(ev, ["~/cards/x.log", "~/cards/y.log"], self.text())

    def test_evidence_field_wins_over_a_path_in_the_text(self):
        # Bug caught: with an evidence field (~/cards/x.log, the form context.py asks for), the note took the first path
        # after the command (src/pick.sh, the file that did it) as its evidence in place of the field's.
        plugin_notes.note_lines(f"{LINE}bash conveyor/conveyor.sh fails [likely], src/pick.sh rejects the card, it should "
                                "pass, card -, evidence ~/cards/x.log", self.notes)
        ev = [x.rsplit(" · evidence: ", 1)[1] for x in self.text().splitlines() if x.startswith("- ")]
        self.assertEqual(ev, ["~/cards/x.log"], self.text())

    def test_filing_keeps_an_older_note_that_saw_another_exit_status(self):
        # Bug caught: the older hook moved the tagged command and the tagged expected result into the cause, so the
        # clause just before the cause, "exits with status 2", was taken as the expected result in other words and not
        # checked: the filed status-1 line erased that note. The note that saw status 1 still goes.
        cause = "cause not checked: make all runs twice, it should pass, card -, evidence -"
        old = [f"- 2026-12-01T00:00:0{n}Z · card - · setup fails, exits with status {n}, {cause} · evidence: -" for n in (1, 2)]
        with open(self.t + "/plugin-bugs.md", "w", encoding="utf-8") as f:
            f.write(plugin_notes.NOTE_HEAD + "\n".join(old) + "\n")
        plugin_notes.note_lines(f"{LINE}make all runs twice [likely], setup fails, exits with status 1, it should pass "
                                "[likely], card -, evidence -, filed as #5", self.notes)
        self.assertEqual([x for x in self.text().splitlines() if x.startswith("- ")], [old[1]], self.text())

    def test_filing_an_older_note_word_for_word_keeps_the_other_status(self):
        # Bug caught: filing the status-1 note by repeating its text word for word (as context.py asks) erased the
        # status-2 note too, as both start with "setup fails", the clause unnote() took as the command; so did the same
        # filed line read again (the stop hook reads a refused reply again). The same problem's legacy copy that names
        # its issue still goes.
        cause = "cause not checked: make all runs twice, it should pass, card -, evidence -"
        note = "- 2026-12-01T00:00:0{} · card - · setup fails, exits with status {} · evidence: -"
        status2 = note.format(2, f"2, {cause}")
        old = [note.format(1, f"1, {cause}"), status2, note.format(3, f"1, {cause}, filed as #5")]
        with open(self.t + "/plugin-bugs.md", "w", encoding="utf-8") as f:
            f.write(plugin_notes.NOTE_HEAD + "\n".join(old) + "\n")
        for _ in range(2):
            plugin_notes.note_lines(f"{LINE}setup fails, exits with status 1, {cause}, filed as #5", self.notes)
            self.assertEqual([x for x in self.text().splitlines() if x.startswith("- ")], [status2], self.text())

    def saved_then_filed(self, seen):
        """(notes, left): the notes of the lines SEEN, and those left after the first one's saved text is filed word for
        word."""
        for s in seen:
            plugin_notes.note_lines(f"{LINE}{s}", self.notes)
        notes = [x for x in self.text().splitlines() if x.startswith("- ")]
        # Each line is its own note before the filing; else a lost note would leave both sides of a case's check empty.
        self.assertEqual(len(notes), len(seen), self.text())
        saved = notes[0].split(" · ")[2]
        plugin_notes.note_lines(f"{LINE}{saved}, filed as #5", self.notes)
        return notes, [x for x in self.text().splitlines() if x.startswith("- ")]

    def test_filing_a_status_1_note_with_a_tagged_expected_result_keeps_status_2(self):
        # Bug caught: "it should pass [likely]" goes into the cause part, so one clause sits before it; the matcher took
        # that clause, "exits with status N", as the expected result in other words and the status-2 note went too.
        notes, left = self.saved_then_filed([f"setup fails, exits with status {n}, it should pass [likely], card -, "
                                             "evidence -" for n in (1, 2)])
        self.assertEqual(left, notes[1:], self.text())

    def test_filing_matches_the_expected_result_word_for_word_with_a_two_clause_cause(self):
        # Bug caught: a matcher that guesses which clause is the expected result in other words removes notes that saw
        # something else (the F1 case above). Until notes label the expected result, every clause must match word for
        # word, so the "it should succeed" note stays and only the filed note goes.
        cause = "cause not checked: make all runs twice, the retry may reuse the old result, card -, evidence -"
        notes, left = self.saved_then_filed([f"setup fails, exits with status 1, it should {x}, {cause}"
                                             for x in ("pass", "succeed")])
        self.assertEqual(left, notes[1:], self.text())

    def test_filing_a_note_word_for_word_with_a_semicolon_after_the_command(self):
        # Bugs caught: the note's command was read as "setup fails" (split on "; ") but the filed line's as "setup fails;
        # exits with status 1" (split on "," only), so the filed note stayed; and with both notes split on "; " before
        # the command was read, the status-2 note had the command "setup fails" too and went with the filed one. The
        # command is the text before the first comma.
        notes, left = self.saved_then_filed([f"setup fails; exits with status {n}, it should pass, card -, evidence -"
                                             for n in (1, 2)])
        self.assertEqual(left, notes[1:], self.text())

    def test_last_clause_before_a_tagged_expected_result_must_match(self):
        # Bug caught: "it should pass [likely]" goes into the cause part, so "exits with status N" is the last clause
        # before it; the matcher took the last of two clauses as the expected result in other words, and the status-2
        # note went with the filed status-1 note.
        notes, left = self.saved_then_filed([f"setup fails, prints an error, exits with status {n}, it should pass [likely], "
                                             "cause not checked: make all runs twice, card -, evidence -" for n in (1, 2)])
        self.assertEqual(left, notes[1:], self.text())

    def test_a_presumably_hedge_stays_in_the_cause_with_its_clause(self):
        # Bug caught: "presumably" was no hedge word, so the guess was cut at it and "the cache" was left outside
        # the cause part: "the cache, cause not checked: presumably, is stale".
        got = plugin_notes.note_lines(LINE + "the cache, presumably, is stale [likely], card c20260101T000000-x",
                                      self.notes)
        self.assertEqual(got, ["cause not checked: the cache, presumably, is stale, card c20260101T000000-x"])


if __name__ == "__main__":
    unittest.main()
