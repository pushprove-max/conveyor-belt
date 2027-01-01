# SPDX-License-Identifier: Apache-2.0
"""Owner choices through the terminal action reader."""
import io
import json
import os
import unittest
from datetime import date, timedelta
from pathlib import Path
from unittest import mock

from pylib.foreman import (
    actions,
    common,
    common_claim,
    context,
    history,
    picker,
    pushblock,
    run,
    step,
    terminal,
    watch_conveyor,
)
from pylib.tests.foreman.common_fixture import Base


class Procedures(Base):
    def setUp(self):
        super().setUp()
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}]})
        os.environ.update(XDG_CONFIG_HOME=self.t, XDG_STATE_HOME=self.t, XDG_DATA_HOME=self.t,
                          CONVEYOR_LEDGER=self.t + "/decisions.jsonl", CONVEYOR_HOOK_FIRE_LOG=self.t + "/fires")
        self.enterContext(mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN))
        self.enterContext(mock.patch.object(actions, "guard"))
        self.ask = self.enterContext(mock.patch.object(common, "ask"))
        sid = self.enterContext(common_claim.terminal_claim("codex", ""))
        self.turn = history.History(sid)

    def choose(self, verb, args, index=0):
        act = {"project": "alpha", "verb": verb, "args": args, "rulingId": None}
        self.assertEqual(self.turn.begin(None, None, None), 0)
        call = self.turn.dispatch(None, {"act": act})
        return self.answer(act, call, index)

    def answer(self, act, call, index=0):
        self.options = call["data"]["ask"]["options"]
        with mock.patch.object(picker, "_input", return_value=([self.options[index]["label"]], "")):
            pick = json.loads(picker.answer(self.turn, call))["pick"]
        return self.turn.dispatch(None, {"act": dict(act, rulingId=pick["rulingId"])})

    def test_push_stop(self):
        """A stop the standing kind allows must be one call, with no question and no second log command."""
        self.ask.return_value = (0, "Done without asking (push-stop): stopped; logged as example.\n")
        self.assertEqual(self.turn.begin(None, None, None), 0)
        with mock.patch("sys.stdout", io.StringIO()) as out:
            said = self.turn.dispatch(None, {"act": {"project": "alpha", "verb": "push-stop",
                                                     "args": ["41.17", "a revert follows"], "rulingId": None}})
        self.assertIn("Exit 0\nDone without asking", said)
        self.assertIn("Done without asking", out.getvalue())
        self.assertEqual([c.args[2:] for c in self.ask.call_args_list],
                         [("push-stop", "--job", "41.17", "--why", "a revert follows")])
        # The receipt of the stop must read back, or the next turn finds damaged history.
        history.History(self.turn.mark)._load()

    def test_push_anyway(self):
        """The terminal Foreman must be able to push past a test with a reason, in one call, and not without one."""
        self.ask.return_value = (0, "main is being pushed, its tests skipped by the Foreman: the test is wrong\n")
        self.assertEqual(self.turn.begin(None, None, None), 0)
        act = {"project": "alpha", "verb": "push-anyway", "args": ["the test is wrong"], "rulingId": None}
        for args in ([], [" "], ["41.17", "the test is wrong"]):
            with self.subTest(args=args), self.assertRaises(step.Pause):
                self.turn.dispatch(None, {"act": dict(act, args=args)})
        with mock.patch("sys.stdout", io.StringIO()) as out:
            said = self.turn.dispatch(None, {"act": act})
        self.assertIn("Exit 0\nmain is being pushed", said)
        self.assertIn("skipped by the Foreman", out.getvalue())
        self.assertEqual([c.args[2:] for c in self.ask.call_args_list], [("push-anyway", "--why", "the test is wrong")])
        history.History(self.turn.mark)._load()

    def test_push_stop_off(self):
        """With the kind off, the engine's refusal must come back as the result, with no question that asks for a second try."""
        self.ask.return_value = (2, "the standing kind push-stop is off")
        self.assertEqual(self.turn.begin(None, None, None), 0)
        with mock.patch("sys.stdout", io.StringIO()):
            said = self.turn.dispatch(None, {"act": {"project": "alpha", "verb": "push-stop",
                                                     "args": ["41.17", "a revert follows"], "rulingId": None}})
        self.assertEqual(said, "Exit 2\nthe standing kind push-stop is off")
        self.ask.assert_called_once()
        history.History(self.turn.mark)._load()

    def test_engineering_words_are_not_credentials(self):
        text = "Check token usage, password test, reasoning effort, authorization, stdout and stderr."
        secrets = ("password=test", '"api_key": "example"', "Authorization: Basic example",
                   "Bearer example", "ghp_example", "github_pat_example", "sk-example",
                   "https://user@example.com", "-----BEGIN " + "RSA PRIVATE KEY-----")
        for value in secrets:
            with self.subTest(owner=value), self.assertRaisesRegex(step.Pause, "credentials"):
                self.turn.begin(None, value, None)
            with self.subTest(wake=value), self.assertRaisesRegex(step.Pause, "credentials"):
                self.turn.begin(None, None, value)
        with mock.patch.object(picker, "owner"):
            self.assertEqual(self.turn.begin(None, text, None), 0)
        self.turn = history.History(self.turn.mark)
        self.assertEqual(self.turn.begin(None, None, text), 0)

        def edit(line):
            return self.turn.dispatch(None, {"edit": {"path": "state.md", "old": "", "new": line}})

        with mock.patch.object(history.files, "edit", return_value="saved"):
            for value in (*secrets, "reasoning: hidden", "thinking=hidden", "stdout: raw", "stderr: raw"):
                with self.subTest(edit=value), self.assertRaisesRegex(step.Pause, "credentials"):
                    edit(value)
            self.assertEqual(edit(text), "saved")

        self.ask.return_value = (0, "ask: Commit the pack?\n+one")
        call = self.turn.dispatch(None, {"act": {"project": "alpha", "verb": "pack-commit",
                                                "args": [], "rulingId": None}})
        with mock.patch.object(picker, "_input") as choice:
            for value in secrets:
                choice.return_value = ([], value)
                with self.subTest(answer=value), self.assertRaisesRegex(step.Pause, "credentials"):
                    picker.answer(self.turn, call)
            choice.return_value = ([], text)
            self.assertEqual(json.loads(picker.answer(self.turn, call))["pick"]["answer"], text)

    def test_serial(self):
        """Prep must keep the selected order even when the project runs in parallel."""
        def ask(repo, main, *args, **kwargs):
            if args == ("control",):
                return 0, '{"suiteMode":"parallel"}'
            return 0, "6\n"

        self.ask.side_effect = ask
        self.choose("release-run", ["prep", "1.2.3"])
        self.assertEqual(len(self.options), 2)
        self.assertIn("6 at once", self.options[1]["label"])
        self.assertEqual(self.ask.call_args.args[2:], ("release-run", "prep", "1.2.3", "--serial"))
        self.assertIsNone(self.ask.call_args.kwargs["limit"])

    def test_changed_pack(self):
        """An answer for the first diff must never commit a later change to the same path."""
        self.ask.side_effect = [(0, "ask: Commit the pack?\n+one"), (0, "ask: Commit the pack?\n+two")]
        with self.assertRaisesRegex(step.Pause, "pack changed"):
            self.choose("pack-commit", [])
        self.assertEqual([c.args[2:] for c in self.ask.call_args_list], [("setup", "pack-commit")] * 2)

    def test_pack_no(self):
        """No must reach setup unchanged, even when the change still exists."""
        self.ask.return_value = (0, "ask: Commit the pack?\n+one")
        self.choose("pack-commit", [], 1)
        self.assertEqual(self.ask.call_args.args[2:], ("setup", "pack-commit", "no"))

    def test_parallel(self):
        """The recommended label and missing count must still select the parallel flag."""
        self.ask.side_effect = [(1, ""), (0, '{"suiteMode":"parallel"}'), (0, "started")]
        self.choose("release-run", ["1.2.3"], 1)
        self.assertEqual(self.ask.call_args.args[2:], ("release-run", "1.2.3", "--parallel"))

    def test_branch(self):
        """A branch order alone does not consent to a lint change, and waits with no ask limit."""
        self.ask.return_value = (0, "")
        self.choose("land-branch", ["topic"])
        self.assertEqual(self.ask.call_args.args[2:], ("land-branch", "topic"))
        self.assertIsNone(self.ask.call_args.kwargs["limit"])

    def test_policy_order(self):
        """Only the explicit policy order can give the branch runner consent."""
        self.ask.return_value = (0, "")
        self.choose("land-branch", ["topic"], 1)
        self.assertEqual(self.ask.call_args.args[2:], ("land-branch", "topic", "--lint-policy", "yes"))

    def test_push(self):
        """Use the existing fix once even if the driver proposes another card."""
        card = "c20260101T000000-alpha-7"
        wake = f"alpha: push blocked: lint failed after #2; its fix card {card} is blocked\n"
        self.ask.side_effect = [(0, json.dumps({"pushError": {"kind": "check", "fix": {"card": card}}})), (0, "blocked")]
        self.assertEqual(self.turn.begin(None, None, lambda: wake), 0)
        # Integer issue numbers used to crash the push check instead of pausing.
        for verb, args in (("card", ["fix", "body"]), ("parts", [7, 8]),
                           ("parts", [7, "--new", "first", "body", "second", "body"]), ("mockup", [7, "view.html"])):
            with self.subTest(verb=verb, args=args), self.assertRaisesRegex(step.Pause, "Use the existing push fix card"):
                self.turn.dispatch(None, {"act": {"project": "alpha", "verb": verb, "args": args, "rulingId": None}})
        reader = mock.Mock(return_value=None)
        with mock.patch.object(history.stop, "check_reply"):
            self.turn.dispatch(reader, {"reply": "Idle"})
        self.assertEqual([c.args[2:] for c in self.ask.call_args_list], [("health",), ("diag", card)])
        self.assertEqual(reader.call_args.args[0]["reply"]["text"], f"Push blocked: lint failed after #2; cleared by {card}.")

    def test_queued_resume(self):
        """A paused loop needs approval to pick a fix that has no card ID yet."""
        wake = ("alpha: push blocked: lint failed after #2; it will not pass on a retry; "
                "its fix card is not picked yet, and the loop is paused, so it picks no card: resume the loop\n")
        self.ask.side_effect = [(0, '{"pushError":{"kind":"check","fix":{"card":null,"state":"queued"}}}'),
                                (0, "running")]
        self.turn.begin(None, None, lambda: wake)
        act = {"project": "alpha", "verb": "resume", "args": [], "rulingId": None}
        with self.assertRaisesRegex(step.Pause, "named fix"):
            self.turn.dispatch(None, {"act": dict(act, verb="push-now")})
        self.answer(act, self.turn.dispatch(None, {"act": act}))
        self.assertEqual([c.args[2:] for c in self.ask.call_args_list], [("health",), ("control", "resume")])

    def test_timeout_batch(self):
        """A timeout has no fix and must not veto a held filing or retry for another block."""
        card = "c20260101T000000-alpha-8"
        wake = ("alpha: push ran out of time: no fix card is made, and nothing is asked of you\n"
                f"alpha: {card} is blocked since yesterday: lint failed\n")
        self.turn.begin(None, None, lambda: wake)
        act = {"project": "alpha", "verb": "card", "args": ["fix", "body"], "rulingId": None}
        self.ask.return_value = (0, "{}")
        with mock.patch.object(picker, "open_question", return_value="waiting"):
            self.assertEqual(self.turn.dispatch(None, {"act": act}), "waiting")
            self.assertEqual(self.turn.dispatch(None, {"act": dict(act, verb="retry", args=[card])}), "waiting")

    def test_in_flight_batch(self):
        """The in-flight fix must wait, but a separate blocked card can be retried."""
        fix = "c20260101T000000-alpha-7"
        other = "c20260101T000000-alpha-8"
        wake = (f"alpha: push blocked: lint failed after #2; its fix card {fix} is in flight, nothing is asked of you\n"
                f"alpha: {other} is blocked since yesterday: lint failed\n")
        self.turn.begin(None, None, lambda: wake)
        act = {"project": "alpha", "verb": "retry", "args": [other], "rulingId": None}
        self.ask.return_value = (0, "{}")
        with self.assertRaisesRegex(step.Pause, "no new action"):
            self.turn.dispatch(None, {"act": dict(act, args=[fix])})
        self.assertEqual(self.turn.dispatch(None, {"act": act})["kind"], "ask")

    def test_timeout_without_loop(self):
        """A timeout must not hide the separate request to push when the loop is absent."""
        wake = "alpha: push ran out of time: no fix card is made\nalpha: no loop is running\n"
        self.turn.begin(None, None, lambda: wake)
        act = {"project": "alpha", "verb": "push-now", "args": [], "rulingId": None}
        self.assertEqual(self.turn.dispatch(None, {"act": act})["kind"], "ask")
        self.ask.assert_not_called()

    def test_pending_push(self):
        """Reloading at the open picker must preserve the diagnosed fix and the outcome."""
        card = "c20260101T000000-alpha-7"
        wake = f"alpha: push blocked: lint failed after #2; its fix card {card} landed: push main (Push now)\n"
        self.ask.side_effect = [(0, json.dumps({"pushError": {"kind": "check", "fix": {"card": card}}})),
                                (0, "landed"), (0, "pushed")]
        self.turn.begin(None, None, lambda: wake)
        act = {"project": "alpha", "verb": "push-now", "args": [], "rulingId": None}
        self.turn.dispatch(None, {"act": act})
        self.turn = picker.pending(history.History(self.turn.mark))
        self.answer(act, self.turn.active[-1])
        self.assertEqual(self.ask.call_args.args[2:], ("push-now",))
        reader = mock.Mock(return_value=None)
        with mock.patch.object(history.stop, "check_reply"):
            self.turn.dispatch(reader, {"reply": "Idle"})
        self.assertEqual(reader.call_args.args[0]["reply"]["text"], f"Push blocked: lint failed after #2; cleared by {card}.")

    def test_flaky_push_does_not_claim_hook_was_skipped(self):
        """A retry before the push says nothing about the hook."""
        wake = ("alpha: the push went through: the push block of lint failed after #2\n"
                "alpha: push went on: failed tests: test, flaky: passed alone\n")
        self.turn.begin(None, None, lambda: wake)
        self.ask.return_value = (0, '{"blocked":[]}')
        reader = mock.Mock(return_value=None)
        self.turn.dispatch(reader, {"reply": "Push went through: lint passes."})
        self.assertEqual("Push went through: the failed tests passed alone.", reader.call_args.args[0]["reply"]["text"])

    def test_push_cleared(self):
        """The cleared line must survive alongside a separate owner question. Bug caught: after Push anyway, which runs no
        check, the watcher's cleared wake made the reply say that lint passes."""
        Path(common.FD).mkdir(parents=True, exist_ok=True)
        Path(common.FD, "conveyor-pushblock-alpha.json").write_text(json.dumps(
            {"check": "lint", "error": "exit 1", "sha": "abc", "name": "#2", "since": "2026-12-01T00:00:00Z", "woken": True}))
        # No push fails any more, as Push anyway leaves it; the real one is in conveyor/tests/pushanywayforeman.test.sh.
        rec = json.dumps({"health": {"pushError": None, "pushFailingSince": None}})
        row, = pushblock.pushsame("alpha", rec, [], self.t + "/seen")
        self.turn.begin(None, None, lambda: watch_conveyor.wake(["alpha\t" + row]))
        reader = mock.Mock(return_value=None)
        with mock.patch.object(history.stop, "check_reply"):
            self.turn.dispatch(reader, {"reply": "Can you check the other project?"})
        self.assertEqual(reader.call_args.args[0]["reply"]["text"],
                         "Can you check the other project?\nPush went through: the push block of lint is cleared.")

    def test_waiting_filing(self):
        """A push fix must not prevent filing the cause of a separate wait."""
        wake = ("alpha: push blocked: lint failed after #2; its fix card is in flight, nothing is asked of you\n"
                "alpha: #20 has waited 60 minutes on main\n")
        self.turn.begin(None, None, lambda: wake)
        act = {"project": "alpha", "verb": "card", "args": ["Unblock #20", "Fix the wait."], "rulingId": None}
        self.assertEqual(self.turn.dispatch(None, {"act": act})["kind"], "ask")

    def test_resume_rules(self):
        """Quitting mid-batch must preserve the push, prior pick and remaining rule through filing."""
        card = "c20260101T000000-alpha-7"
        self.ask.side_effect = [(0, json.dumps({"pushError": {"kind": "check", "fix": {"card": card}}})), (0, "blocked")]
        rules = [f"Add this rule to alpha/.conveyor/card-rules.md? Example - Keep {n}." for n in range(3)]
        wake = (f"alpha: push blocked: lint failed after #2; its fix card {card} is blocked\n"
                + "".join(f"Pitfalls: {q}\n" for q in rules))
        driver, reader = mock.Mock(), mock.Mock(return_value=None)
        with mock.patch.object(picker, "_input", side_effect=[(["Yes"], ""), EOFError]), self.assertRaises(EOFError):
            step.turn(driver, "", reader, wake=lambda: wake)
        driver.argv.assert_not_called()
        resume = picker.pending(history.History(self.turn.mark))
        item = {"kind": "issue", "title": "Update the rules", "body": "Yes\n- Keep 0."}
        act = {"project": "alpha", "verb": "file", "args": [item], "rulingId": None}
        driver.events.side_effect = [[{"id": "a-1", "text": json.dumps(request), "finished": True, "error": False}]
                                     for request in ({"act": act}, {"reply": "Idle"})]
        with mock.patch.object(step, "_run") as send, mock.patch.object(history.stop, "check_reply"), \
                mock.patch.object(common, "repo_slug", return_value="example/alpha"), \
                mock.patch.object(picker, "_input", side_effect=[(["No"], ""), (["No"], ""), (["Decline"], "")]) as choose:
            self.assertEqual(step.turn(driver, "", reader, resume=resume), "a-1")
        questions = [c.args[0]["question"] for c in choose.call_args_list]
        self.assertEqual(questions[:-1], rules[1:])
        self.assertIn("Run file", questions[-1])
        prompt = send.call_args_list[0].args[2]
        self.assertIn(wake, prompt)
        self.assertEqual([json.loads(s)["pick"]["answer"] for s in prompt.splitlines() if s.startswith('{"pick":')],
                         ["Yes", "No", "No"])

    def test_proposals(self):
        """A failed group must not hide a sibling's proposed rule or get its own question."""
        output = ("a, b: 4 findings from 3 cards\n  no proposed rule: unavailable\n"
                  "c, d: 3 findings from 3 cards\n  card: example\n  proposed rule: - Keep the file.\n")
        self.ask.return_value = (1, output)
        terminal._signal(io.BytesIO(b"pitfalls\n"))
        wake, = Path(common.PENDING).glob("*.wake")
        self.assertIn("3 findings from 3 cards   card: example - Keep the file.", wake.read_text())

    def test_recent_local(self):
        """A recent Claude item covers the checkout, even when a peer is due first."""
        state = Path(common.FD, "state.md")
        yesterday = date.today() - timedelta(days=1)
        item = f"- {yesterday} pitfalls: run conveyor.sh pitfalls again (foreman.sh procedures, Findings that repeat)\n"
        state.write_text(item)
        self.ask.return_value = (0, "")
        group = [("beta", self.t + "/beta"), ("alpha", common.CONVEYOR_MAIN)]
        with mock.patch.object(common, "mine", return_value=group):
            terminal._signal(io.BytesIO(b"pitfalls\n"))
        self.assertEqual([c.args[0] for c in self.ask.call_args_list], ["beta"])
        self.assertIn(item, state.read_text())
        self.assertEqual(state.read_text().count("pitfalls:"), 2)

    def test_week(self):
        """A daily tick must not ask about an empty report or run again before seven days."""
        state = Path(common.FD, "state.md")
        state.write_text(f"- {date.today() - timedelta(days=7)} pitfalls: run conveyor.sh pitfalls again "
                         "(foreman.sh procedures, Findings that repeat)\n")
        self.ask.return_value = (0, "")
        ticks = io.BytesIO(b"pitfalls\npitfalls\n")
        self.assertFalse(terminal._signal(ticks))
        self.assertFalse(terminal._signal(ticks))
        self.ask.assert_called_once()
        self.assertFalse(list(Path(common.PENDING).glob("*.wake")))
        self.assertEqual(state.read_text().count("pitfalls:"), 1)
        self.assertTrue(state.read_text().endswith("Findings that repeat)\n"))

    def test_pitfalls_due_et_over_seven_days(self):
        # Bug caught (E1): context.pitfalls_due() fired when an open pitfalls item was 7 days old in America/New_York
        # instead of older than 7 days, disagreeing with state_old() and procedures.md.
        Path(common.FD, "state.md").write_text(
            "- 2026-12-08 pitfalls: run conveyor.sh pitfalls again (foreman.sh procedures, Findings that repeat)\n",
            encoding="utf-8",
        )
        # 2026-12-15T00:00:00Z = 2026-12-14 19:00 ET (6 days old); 2026-12-15T05:00:00Z = 2026-12-15 00:00 ET (7 days).
        for ts in (1797292800, 1797310800):
            with mock.patch("pylib.foreman.context.time.time", return_value=ts):
                self.assertFalse(context.pitfalls_due(context.state_file()))
                self.assertNotIn('procedures "Findings that repeat"', context.context_head())
        # 2026-12-16T05:00:00Z = 2026-12-16 00:00 ET (8 days old, older than 7 days).
        with mock.patch("pylib.foreman.context.time.time", return_value=1797397200):
            self.assertTrue(context.pitfalls_due(context.state_file()))
            self.assertIn('procedures "Findings that repeat"', context.context_head())


if __name__ == "__main__":
    unittest.main()
