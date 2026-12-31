# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/note.py and the watcher's renewal: the Foreman's question on a blocked card, with the answers that do
the whole job, and the owner's own words back to the Foreman. test_step.py has the plain notes."""
import contextlib
import copy
import io
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

from pylib.foreman import (
    common,
    common_claim,
    common_wake,
    history,
    note,
    picker,
    run,
)

CARD = "c20261212T063917-project-7"
CARD2 = "c20261212T063917-beta-7"
GOOD: dict[str, Any] = {"does": "Adds a report.", "wrong": "The build changed nothing.", "answers": [
    {"label": "Use the old table", "does": "Builds again.", "step": "retry", "instruction": 'Say "x";\n$(id)', "recommended": True},
    {"label": "Stop", "does": "Closes the card.", "step": "stop"}]}


class Question(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.err = io.StringIO()
        for cm in (mock.patch.multiple(common, FD=tmp.name, MARK=tmp.name + "/session", HOSTF=tmp.name + "/host.json",
                                       CONVEYOR_MAIN=tmp.name + "/project"),
                   mock.patch.dict(os.environ, XDG_STATE_HOME=tmp.name),
                   contextlib.redirect_stderr(self.err), contextlib.redirect_stdout(io.StringIO()),
                   common_claim.terminal_claim("codex", "")):
            cm.__enter__()
            self.addCleanup(cm.__exit__, None, None, None)
        Path(common.HOSTF).write_text(json.dumps({
            "records": [{"repo": r, "main": f"{common.FD}/{r}"} for r in ("project", "beta")], "ssh": "build.example.com",
            "foreman": {"groups": [["project", "beta"]]}}))

    def test_bad_options(self):
        """Bug: a file that breaks a rule reached the engine, or was refused with no word of the rule it breaks."""
        def bad(**answer):
            v = copy.deepcopy(GOOD)
            v["answers"][0].update(answer)
            return v
        one, five = (dict(GOOD, answers=[dict(GOOD["answers"][1], label=str(i), recommended=i == 0) for i in range(n)]) for n in (1, 5))
        path = Path(common.FD, "options.json")
        with mock.patch.object(common, "ask") as ask:
            for value, why in ((one, "two to four answers, not 1"), (five, "two to four answers, not 5"),
                               (bad(recommended=False), "recommended one, not none"),
                               (dict(GOOD, answers=[dict(a, recommended=True) for a in GOOD["answers"]]), "recommended one, not 2"),
                               (bad(step="deploy"), "unknown step"), (bad(instruction=" \n"), "no instruction"),
                               (bad(step="fresh", instruction=None), "no instruction"), (bad(label="Stop"), "same label"),
                               (bad(label="Go (Recommended)"), "does not end with (Recommended)")):
                with self.subTest(why):
                    path.write_text(json.dumps(value))
                    self.err.truncate(0)
                    self.assertEqual(note.main([CARD, "--ask", "Which", "table?", "--options", str(path)]), 2)
                    self.assertIn(why, self.err.getvalue())
                    self.assertIn(why, note.dispatch({"card": CARD, "ask": True, "text": "Which table?", "options": value}))
            ask.assert_not_called()

    def test_question_and_answer(self):
        """Bugs: an instruction went to the host as a word of a command line; and the Foreman answered for the owner."""
        seen = []

        def ask(*args, infile=None, **kw):
            seen.append((args[-5:], json.loads(Path(infile).read_text()) if infile else None))
            return 0, ""

        answer = {"card": CARD, "ask": False, "text": "Stop", "answer": True}
        with mock.patch.object(common, "ask", side_effect=ask):
            self.assertIn("waits for the owner", note.dispatch({"card": CARD, "ask": True, "text": "Which table?", "options": GOOD}))
            self.assertIn("ruling log has no", note.dispatch(answer))
            (args, sent), = seen
            self.assertEqual(args, (CARD, "--ask", "Which table?", "--options", "-"))
            self.assertEqual(sent["answers"][0]["instruction"], GOOD["answers"][0]["instruction"])
            Path(common.FD, "rulings.jsonl").write_text(json.dumps(
                {"id": "r-1", "source": "ask", "question": "Which table?", "answer": "Stop"}) + "\n")
            self.assertIn("is kept", note.dispatch(answer))
            self.assertEqual(seen[-1][0], (CARD, "--answer", "Stop (r-1)", "--question", "Which table?"))

    def belt(self):
        """The record of the project beta, whose blocked card CARD2 is: common.ask runs the engine's own foreman-note.sh there."""
        beta = Path(common.FD, "beta")
        for root in (beta, Path(common.CONVEYOR_MAIN)):
            subprocess.run(["git", "init", "-q", root], check=True)
        (beta / "cards").write_text(json.dumps({"card": CARD2, "step": "blocked"}) + "\n")
        self.ledger = str(beta / "ledger.jsonl")

        def ask(repo, main, *args, infile=None, **kw):
            self.assertEqual(repo, "beta")
            with open(infile or os.devnull, encoding="utf-8") as stdin:
                r = subprocess.run(["bash", "-c", 'ST=$1 MAIN=$1 STATE=$1/cards HERE=$2; shift 4; locked() { "$@"; }; . "$HERE/commands/foreman-note.sh"',
                                    "_", str(beta), common.CODE, *args], stdin=stdin, capture_output=True, text=True, check=False,
                                   env=dict(os.environ, CONVEYOR_LEDGER=self.ledger))
            return r.returncode, r.stdout + r.stderr

        for cm in (mock.patch.object(common, "ask", side_effect=ask), mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN)):
            cm.__enter__()
            self.addCleanup(cm.__exit__, None, None, None)

    def decide(self, *args):
        r = subprocess.run(["bash", common.CODE + "/../.claude/scripts/decision.sh", *args], capture_output=True, text=True, check=True,
                           env=dict(os.environ, CONVEYOR_MAIN=str(Path(common.FD, "beta")), CONVEYOR_LEDGER=self.ledger))
        return json.loads(r.stdout)

    def post(self, step="retry"):
        answers = [dict(GOOD["answers"][0], step=step, instruction="Go" if step == "retry" else None), GOOD["answers"][1]]
        self.assertIn("waits for the owner", note.dispatch({"card": CARD2, "ask": True, "text": "Which table?", "options": dict(GOOD, answers=answers)}))

    def pick(self, first=lambda: None):
        """The owner takes the recommended answer in the terminal's picker; first runs while it is open."""
        h = history.History(common_claim.terminal_sid)
        h._load()
        h._open_turn(None, None)
        ask = {"header": "Card", "question": "Which table?", "multiple": False, "options": [
            {"label": "Use the old table (Recommended)", "description": "Builds again."}, {"label": "Stop", "description": "Closes the card."}]}
        call = h.dispatch(None, {"ask": ask})

        def choose(*_, **kw):
            first()
            return ["Use the old table (Recommended)"], ""

        with mock.patch.object(picker, "_input", side_effect=choose):
            out = json.loads(picker.answer(h, call))
        h._put("accepted", {"interrupted": True})
        return out

    def test_picker_of_another_project(self):
        """Bugs: the picker opened a second decision in the project the Foreman was launched in; and the owner's answer to an
        earlier question with the same words stood for the new step of those words."""
        self.belt()
        self.post()
        out = self.pick()
        self.assertIn("taken", out)
        self.assertFalse(Path(common.CONVEYOR_MAIN, ".claude").exists(), "a decision was opened in the launch checkout")
        row, = self.decide("list")
        self.assertEqual((row["id"], row["answer"]), ("blocked-" + CARD2, f"Use the old table (Recommended) ({out['pick']['rulingId']})"))
        answer = {"card": CARD2, "ask": False, "text": "Use the old table", "answer": True}
        self.assertIn("is kept", note.dispatch(answer), "the same answer again")
        # The engine took the answer and the card blocked again: the Foreman asks the same words, for another step.
        self.decide("reopen", row["id"])
        Path(common.FD, "beta/auto/asked", f"blocked-{CARD2}.ask.json").unlink()
        self.post("land")
        self.assertIn("ruling log has no", note.dispatch(answer))
        self.assertIsNone(self.decide("list")[0]["answer"])

    def test_board_answers_first(self):
        """Bug: a picker answer after the Board's was taken, or refused with no word of who answered first and when."""
        self.belt()
        self.post()
        out = self.pick(lambda: self.decide("answer", "blocked-" + CARD2, "Stop", "--by", "owner"))
        said = r'already: "Stop", by the owner on the Board at 20[0-9TZ:-]+'
        self.assertRegex(out["notTaken"], said)
        self.assertEqual(self.decide("list")[0]["answer"], "Stop")
        self.assertRegex(note.dispatch({"card": CARD2, "ask": False, "text": "Use the old table", "answer": True}), said)

    def test_owner_words_wake_once(self):
        """Bug: the owner's own words woke the Foreman at each poll, or never reached the next holder of the role."""
        row = json.dumps({"card": CARD, "at": "2026-12-31T00:00:00Z", "question": "Which?", "answer": "Use\nmine"})
        with mock.patch.object(common_wake, "ask", side_effect=lambda repo, *a, **kw: (0, row if repo == "project" else "")), \
                mock.patch.object(common, "pending_put", return_value=True) as wake:
            common_wake.renewnotes(common.mine())
            common_wake.renewnotes(common.mine())
            wake.assert_called_once()
            self.assertIn('"Use\\nmine"', wake.call_args.args[0])
            Path(common.FD, "answered").write_text("another-session\n")
            common_wake.renewnotes(common.mine())
            self.assertEqual(wake.call_count, 2)


if __name__ == "__main__":
    unittest.main()
