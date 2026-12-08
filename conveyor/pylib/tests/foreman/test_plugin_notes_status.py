# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/plugin_notes.py through note_lines(), the one call the stop hook makes (stop.py): a filed note removes
its own note but never the note of the same command that saw another exit status. Beside test_plugin_notes.py, whose
cases this card may not change. Run as test_plugin_notes.py is: python3 conveyor/pylib/tests/foreman/<this file>."""
# unit: conveyor/pylib/foreman/plugin_notes.py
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
plugin_notes = importlib.import_module("pylib.foreman.plugin_notes")

LINE = "Plugin problem (for the conveyor-belt repo): "


class FiledStatus(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        fd = mock.patch.object(common, "FD", self.t)
        fd.start()
        self.addCleanup(fd.stop)
        self.notes = plugin_notes.Notes()
        self.addCleanup(self.notes.unlock)

    def filed(self, seen):
        """Notes the status-1 and status-2 forms of SEEN ({n} is the status), files the saved status-1 note word for word,
        and returns (the notes, the notes left)."""
        for n in (1, 2):
            plugin_notes.note_lines(f"{LINE}{seen.format(n=n)}", self.notes)
        with open(self.t + "/plugin-bugs.md", encoding="utf-8") as f:
            notes = [x for x in f.read().splitlines() if x.startswith("- ")]
        # Bug it catches (self-heals entry h92cd84b41268): with the status-2 note not saved, filing the status-1 note
        # left nothing, and notes[1:] was empty too, so each case passed.
        self.assertEqual(len(notes), 2, notes)
        plugin_notes.note_lines(f"{LINE}{notes[0].split(' · ')[2]}, filed as #5", self.notes)
        with open(self.t + "/plugin-bugs.md", encoding="utf-8") as f:
            return notes, [x for x in f.read().splitlines() if x.startswith("- ")]

    def test_semicolon_after_the_command_keeps_the_other_status(self):
        # Bug caught: both notes were split on "; " before the command was read, so the status-2 note had the command
        # "setup fails" too and went with the filed status-1 note. The command is the text before the first comma.
        notes, left = self.filed("setup fails; exits with status {n}, it should pass, card -, evidence -")
        self.assertEqual(left, notes[1:])

    def test_last_clause_before_a_tagged_expected_result_must_match(self):
        # Bug caught: "it should pass [likely]" goes into the cause part, so "exits with status N" is the last clause
        # before it; the matcher took the last of two clauses as the expected result in other words, and the status-2
        # note went with the filed status-1 note.
        notes, left = self.filed("setup fails, prints an error, exits with status {n}, it should pass [likely], cause not "
                                 "checked: make all runs twice, card -, evidence -")
        self.assertEqual(left, notes[1:])


if __name__ == "__main__":
    unittest.main()
