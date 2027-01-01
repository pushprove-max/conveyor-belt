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
    step,
)

CARD = "c20261212T063917-project-7"
CARD2 = "c20261212T063917-beta-7"
CARD3 = "c20261212T063917-beta-77"
ASK, ASK2 = f"Which table for {CARD}?", f"Which table for {CARD2}?"
ASK23 = f"Should {CARD2} wait for {CARD3}?"
GOOD: dict[str, Any] = {"does": "Adds a report.", "wrong": "The build changed nothing.", "answers": [
    {"label": "Use the old table", "does": "Builds again.", "step": "retry", "instruction": 'Say "x";\n$(id)', "adds": "requirement", "recommended": True},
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
                               (bad(adds="Limit"), "adds of answer 1 is limit or requirement"),
                               (bad(step="land", instruction=None), "goes with an instruction"),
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
            self.assertIn("waits for the owner", note.dispatch({"card": CARD, "ask": True, "text": ASK, "options": GOOD}))
            self.assertIn("ruling log has no", note.dispatch(answer))
            (args, sent), = seen
            self.assertEqual(args, (CARD, "--ask", ASK, "--options", "-"))
            self.assertEqual(sent["answers"][0]["instruction"], GOOD["answers"][0]["instruction"])
            # Bug: the kind of the instruction did not reach the engine, so the Board's receipt could not name it.
            self.assertEqual(sent["answers"][0]["adds"], "requirement")
            Path(common.FD, "rulings.jsonl").write_text(json.dumps(
                {"id": "r-1", "source": "ask", "question": ASK, "answer": "Stop"}) + "\n")
            self.assertIn("is kept", note.dispatch(answer))
            self.assertEqual(seen[-1][0], (CARD, "--answer", "Stop (r-1)", "--question", ASK))

    def test_ask_past_its_limit(self):
        """Bug: a slow host ended note --ask with a traceback, or with "nothing is kept" for a question it may have stored."""
        askrun, send = common.askrun, os.killpg

        def slow(cmd, limit, *a, host=None, **kw):
            self.assertEqual(limit, 20)
            return askrun("sleep 30", 0.1, *a, host="", **kw)

        def killpg(pgid, sig):
            send(pgid, sig)
            raise PermissionError(1, "Operation not permitted")

        path = Path(common.FD, "options.json")
        path.write_text(json.dumps(GOOD))
        sid = common_claim.terminal_sid
        with mock.patch.dict(os.environ), mock.patch.object(common, "init"), mock.patch.object(common, "askrun", side_effect=slow), \
                mock.patch.object(os, "killpg", side_effect=killpg), mock.patch.object(common, "cc_pid", return_value=1), \
                mock.patch.object(note, "session_of", return_value=sid), mock.patch.object(common, "terminal", return_value=False):
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)
            self.assertEqual(note.main([CARD, "--ask", ASK, "--options", str(path)]), 1)
            said = self.err.getvalue()
            self.assertIn("the question may be stored already", said)
            self.assertIn("`conveyor.sh foreman status`", said)
            for more in ({"options": GOOD}, {}):
                out = note.dispatch({"card": CARD, "ask": True, "text": ASK, **more})
                self.assertRegex(out, "^Not confirmed: the question may be stored already.*`conveyor.sh foreman status`")

    def belt(self):
        """The record of the project beta, whose blocked cards CARD2 and CARD3 are: common.ask runs the engine's own foreman-note.sh there."""
        beta = Path(common.FD, "beta")
        for root in (beta, Path(common.CONVEYOR_MAIN)):
            subprocess.run(["git", "init", "-q", root], check=True)
        (beta / "cards").write_text("".join(json.dumps({"card": c, "step": "blocked"}) + "\n" for c in (CARD2, CARD3)))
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

    def post(self, does="retry", card=CARD2, text=ASK2, said="waits for the owner"):
        go = {"instruction": "Go", "adds": "limit"} if does == "retry" else {"instruction": None, "adds": None}
        answers = [dict(GOOD["answers"][0], step=does, **go), GOOD["answers"][1]]
        self.assertIn(said, note.dispatch({"card": card, "ask": True, "text": text, "options": dict(GOOD, answers=answers)}))

    def pick(self, first=lambda: None, choice=(["Use the old table (Recommended)"], ""), question=ASK2):
        """The owner answers CARD2's question in the terminal's picker, by default with the recommended answer; first runs
        while it is open."""
        h = history.History(common_claim.terminal_sid)
        h._load()
        h._open_turn(None, None)
        ask = {"header": "Card", "question": question, "multiple": False, "options": [
            {"label": "Use the old table (Recommended)", "description": "Builds again."}, {"label": "Stop", "description": "Closes the card."}]}
        call = h.dispatch(None, {"ask": ask})

        def choose(*_, **kw):
            first()
            return choice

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
        self.assertEqual((row["id"], row["answer"]), ("blocked-" + CARD2, f"Use the old table ({out['pick']['rulingId']})"))
        answer = {"card": CARD2, "ask": False, "text": "Use the old table", "answer": True}
        self.assertIn("is kept", note.dispatch(answer), "the same answer again")
        # The engine took the answer and the card blocked again: the Foreman asks the same words, for another step.
        self.decide("reopen", row["id"])
        Path(common.FD, "beta/auto/asked", f"blocked-{CARD2}.ask.json").unlink()
        self.post("land")
        self.assertIn("ruling log has no", note.dispatch(answer))
        self.assertIsNone(self.decide("list")[0]["answer"])

    def test_answer_goes_to_its_own_card(self):
        """Bug: with one text on two cards, the picker of the first card sent the owner's answer to the second, whose step of
        the same label can land it. Kept true: a question that names a related card too is taken."""
        self.belt()
        self.post(text=ASK23)
        self.post("land", CARD3, ASK23, said=f"{CARD2} has a question with the same text")
        self.assertEqual([row["id"] for row in self.decide("list")], ["blocked-" + CARD2], "a refused question reached the Board")
        self.post("land", CARD3, f"Which table for {CARD3}?")
        self.assertIn("taken", self.pick(question=ASK23))
        answers = {row["id"]: row["answer"] for row in self.decide("list")}
        self.assertRegex(answers["blocked-" + CARD2], r"^Use the old table \(")
        self.assertIsNone(answers["blocked-" + CARD3])

    def test_text_of_a_closed_card_is_free(self):
        """Bug: a card that was shut kept its text for ever, so another card could not ask the same question. Kept true: a
        host that does not say whether the first question is still open frees no text."""
        self.belt()
        self.post(text="Which table?")
        self.decide("answer", "blocked-" + CARD2, "Stop", "--by", "owner")
        self.post(card=CARD3, text="Which table?", said=f"{CARD2} has a question with the same text")  # its step has not run
        beta = str(Path(common.FD, "beta"))
        # What a shut runs to end the card's question.
        subprocess.run(["bash", "-c", 'ST=$1 MAIN=$1 HERE=$2; . "$HERE/lib/foremanfirst.sh"; foremanclosing "$3" "Closed: the card was shut" true',
                        "_", beta, common.CODE, CARD2], check=True, env=dict(os.environ, CONVEYOR_LEDGER=self.ledger))
        with mock.patch.object(common, "ask", return_value=(255, "ssh: no route\n")):
            self.post(card=CARD3, text="Which table?", said="beta did not say whether it is still open (ssh: no route)")
        self.post(card=CARD3, text="Which table?")
        self.assertIn("taken", self.pick(question="Which table?"))
        answers = {row["id"]: row["answer"] for row in self.decide("list")}
        self.assertEqual(answers["blocked-" + CARD2], "Stop")
        self.assertRegex(answers["blocked-" + CARD3], r"^Use the old table \(")

    def test_answer_of_an_earlier_session(self):
        """Bug: the answer in a picker left open in the session that held the role before stood as the first one to this
        session's question of the same text, so the owner's own answer here was refused."""
        self.belt()
        self.post()
        Path(common.FD, "rulings.jsonl").write_text(json.dumps(
            {"id": "r-1", "source": "ask", "session": "earlier", "question": ASK2, "answer": "Stop", "pick": "option"}) + "\n")
        self.assertIn("ruling log has no", note.dispatch({"card": CARD2, "ask": False, "text": "Stop", "answer": True}))
        self.assertIn("taken", self.pick())

    def test_shared_text_from_an_older_version(self):
        """Bug: two questions with one text, both posted before the update, sent the first card's answer to the second, from
        a picker opened after the update and from one that was open across it."""
        self.belt()
        self.post()
        self.post("land", CARD3, f"Which table for {CARD3}?")
        path = Path(common.FD + note.ASKED)

        def old():
            asked = json.loads(path.read_text())
            path.write_text(json.dumps({card: dict(ask, question=ASK2) for card, ask in asked.items()}))

        out = self.pick(old)
        self.assertIn(f"{CARD3} has a question with the same text", out["notTaken"])
        with self.assertRaisesRegex(step.Pause, "has a question with the same text"):
            self.pick()
        self.assertEqual([row["answer"] for row in self.decide("list")], [None, None])

    def test_typed_words_are_no_label(self):
        """Bug: words typed in the picker went to the engine as the label they read like: "Stop" closed the card."""
        self.belt()
        self.post()
        out = self.pick(choice=([], "Stop"))
        self.assertEqual(self.decide("list")[0]["answer"], f"Stop (typed, {out['pick']['rulingId']})")

    def test_board_answers_first(self):
        """Bug: a picker answer after the Board's was taken, or refused with no word of who answered first and when."""
        self.belt()
        self.post()
        out = self.pick(lambda: self.decide("answer", "blocked-" + CARD2, "Stop", "--by", "owner"))
        said = r'already: "Stop", by the owner on the Board at 20[0-9TZ:-]+'
        self.assertRegex(out["notTaken"], said)
        self.assertEqual(self.decide("list")[0]["answer"], "Stop")
        self.assertRegex(note.dispatch({"card": CARD2, "ask": False, "text": "Use the old table", "answer": True}), said)

    def test_typed_board_answer_is_not_quoted(self):
        """Bug: the Board's note in the open picker was refused with the words the owner typed on the Board, which the wake
        brings too, before the engine's pass took the answer and after it. So was a question posted again meanwhile."""
        self.belt()
        beta = str(Path(common.FD, "beta"))

        def typed(passed):
            asked = json.loads(Path(beta, "auto/asked", f"blocked-{CARD2}.ask.json").read_text())
            rc, out = common.ask("beta", beta, "foreman", "note", "board", CARD2, "--answer", "Stop", "--asked", asked["at"], "--typed")
            self.assertEqual(rc, 0, out)
            words[1] = out.split("\n")[1]
            if passed:  # what the engine's pass runs for an answer that goes to the Foreman
                row, = self.decide("list")
                subprocess.run(["bash", "-c", 'ST=$1 MAIN=$1 HERE=$2; . "$HERE/lib/foremanfirst.sh"; foremanstep "$3" 7 "$4" owner "$5"',
                                "_", beta, common.CODE, CARD2, row["answer"], row["answeredAt"]], check=True,
                               env=dict(os.environ, CONVEYOR_LEDGER=self.ledger))

        for passed in (False, True):
            with self.subTest(passed=passed):
                self.post()
                words: list[Any] = [[], ""]
                out = self.pick(lambda passed=passed: typed(passed), words)
                self.assertRegex(out["notTaken"], r"already, by the owner on the Board at 20[0-9TZ:-]+\. The answer comes to you one time, as a wake")
                self.assertNotIn("Stop", json.dumps(out))
                if not passed:
                    self.post(said="The answer comes to you one time, as a wake")
                    self.assertNotIn('"Stop"', self.err.getvalue())
                    self.decide("reopen", "blocked-" + CARD2)

    def test_words_to_the_engines_question_are_not_quoted(self):
        """Bug: a Foreman that asked while the owner's own words to the engine's question waited got them in the refusal and
        again as the wake, also with an earlier answer's file there. Kept true: an answer whose step the engine runs is named."""
        self.belt()
        earlier = Path(common.FD, "beta/auto/asked", f"blocked-{CARD2}.back.json")
        earlier.parent.mkdir(parents=True)
        earlier.write_text(json.dumps({"card": CARD2, "back": True, "at": "2026-01-01T00:00:00Z", "question": "q", "answer": "a", "seen": False}))
        for answer, said in (("Use mine", "already, by the owner on the Board at 20"), ("Fresh retry", 'already: "Fresh retry", by the owner')):
            with self.subTest(answer):
                subprocess.run(["bash", common.CODE + "/../.claude/scripts/decision.sh", "add", "blocked-" + CARD2, "Retry?", "Fresh retry", "engine",
                                "--options", '["Retry keeping the work", "Fresh retry"]', "--reask", "again"], check=True, capture_output=True,
                               env=dict(os.environ, CONVEYOR_MAIN=str(Path(common.FD, "beta")), CONVEYOR_LEDGER=self.ledger))
                self.decide("answer", "blocked-" + CARD2, answer, "--by", "owner")
                self.post(said=said)
                self.assertNotIn("Use mine", self.err.getvalue())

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
