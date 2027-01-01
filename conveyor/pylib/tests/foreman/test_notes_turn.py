# SPDX-License-Identifier: Apache-2.0
"""One Foreman turn with an action, an edit, notes and a reply."""
import io
import json
import os
import unittest
from unittest import mock

from pylib.foreman import actions, common, common_claim, files, main, note, step
from pylib.tests.foreman.common_fixture import Base


class Notes(Base):
    def test_note_and_reply(self):
        """Token counts must survive actions, edits, notes and replies, while a credential pauses the turn."""
        os.environ["XDG_STATE_HOME"] = self.t
        self.host({})
        card = "c20261212T063917-project-7"
        line = "Checking reasoning token usage."
        text = "Card c1 landed. It used 12,000 tokens."
        edit = {"path": "state.md", "old": "", "new": text}
        act = {"project": "project", "verb": "procedures", "args": ["Reasoning tokens"], "rulingId": None}
        requests = [{"act": act}, {"edit": edit},
                    {"note": {"card": card, "ask": False, "text": line}}, {"reply": {"text": text}},
                    {"note": {"card": card, "ask": False, "text": "token=private-value"}}]
        events = [[{"id": "a-1", "finished": True, "error": False, "text": json.dumps(r)}] for r in requests]
        driver = mock.Mock(cli="codex")
        driver.events.side_effect = events
        with common_claim.terminal_claim("codex", ""), mock.patch.object(step, "_next"), \
                mock.patch.object(main, "member", return_value=common.CONVEYOR_MAIN), \
                mock.patch.object(actions, "guard"), mock.patch.object(actions, "procedures", return_value=(0, "ok")) as read, \
                mock.patch.object(files, "edit", return_value="saved") as save, \
                mock.patch.object(note, "write", return_value=0) as write, \
                mock.patch("sys.stdout", io.StringIO()) as out, mock.patch("sys.stderr", io.StringIO()) as err:
            self.assertEqual(step.turn(driver, "go", lambda request: None), "a-1")
            self.assertEqual(out.getvalue().strip(), text)
            read.assert_called_once_with(act["args"])
            save.assert_called_once_with(edit)
            self.assertIsNone(step.turn(driver, "next", lambda request: None))
            self.assertIn("Remove credentials", err.getvalue())
            # No options, then the list write() fills with refusals. Bug: without that list, a refused note is an IndexError.
            self.assertEqual([c.args for c in write.call_args_list],
                             [(common_claim.terminal_sid, card, "--does", line, None, [])])

    def test_note_on_a_card_of_no_project(self):
        """Bug: dispatch() gave write() no list for the refusal, so a refused plain note ended in an IndexError."""
        os.environ["XDG_STATE_HOME"] = self.t
        self.host({})
        with common_claim.terminal_claim("codex", ""), mock.patch("sys.stderr", io.StringIO()) as err:
            said = note.dispatch({"card": "c20261212T063917-elsewhere-7", "ask": False, "text": "Checking errors."})
        self.assertIn("is a card of none of the", err.getvalue())
        self.assertTrue(said.startswith("No note kept."), said)


if __name__ == "__main__":
    unittest.main()
