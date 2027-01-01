# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/foreman/common.py
"""Terminal client session tests split from test_common.py to keep both files under the size limit."""
import io
import json
import multiprocessing
import os
import signal
import subprocess
import unittest
from contextlib import nullcontext
from unittest import mock

from pylib.foreman import (
    actions,
    common,
    common_claim,
    context,
    files,
    live,
    main,
    picker,
    run,
    start,
    step,
    terminal,
)
from pylib.tests import snapfix
from pylib.tests.foreman.common_fixture import Base


class Terminal(Base):
    def setUp(self):
        super().setUp()
        self.host({})
        os.environ.update(CLAUDE_CONFIG_DIR=self.t, XDG_STATE_HOME=self.t, XDG_DATA_HOME=self.t)
        self.ledger = self.t + "/decisions.jsonl"
        os.environ.update(XDG_CONFIG_HOME=self.t, CONVEYOR_HOOK_FIRE_LOG=self.t + "/fires", CONVEYOR_LEDGER=self.ledger)
        self.driver = mock.Mock(cli="codex")
        self.driver.exists.return_value = True
        self.driver.argv.side_effect = lambda native: [native]
        self.reader = mock.Mock(return_value=None)
        self.output = io.StringIO()
        self.real_shell = shell = context._sh

        def local(argv, merge=False):
            return shell(argv, merge) if argv[0] == "python3" else (0, "")

        self.board = mock.Mock(return_value="Board unavailable")
        self.standing = mock.Mock(return_value=(0, ""))
        self.shell = mock.Mock(side_effect=local)
        for patch in (mock.patch.dict(terminal.DRIVERS, {"codex": lambda path, tokens: (self.driver, self.reader)}),
                      mock.patch.object(start, "board_open", self.board),
                      mock.patch.object(context, "_sh", self.shell),
                      mock.patch.object(context, "ask", self.standing),
                      mock.patch.object(live, "ask", return_value=(255, "")),
                      mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN),
                      mock.patch.object(main, "_launch_ok", return_value="codex"),
                      mock.patch("sys.stdout", self.output), mock.patch("sys.stderr", self.output)):
            patch.start()
            self.addCleanup(patch.stop)
        self.path = common.FD + "/client.json"

    def launch(self, lines, *args):
        with mock.patch("sys.stdin", io.StringIO(lines)), mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
            return main.launch(["--cli", "codex", *args])

    def question(self, multiple=False, question="Publish now?"):
        ask = {"header": "Release", "question": question, "multiple": multiple,
               "options": [{"label": "Yes (Recommended)", "description": "Publish"},
                           {"label": "No", "description": "Wait"}]}
        self.driver.events.side_effect = [[{"id": "one", "finished": True, "error": False, "text": json.dumps(req)}]
                                          for req in ({"ask": ask}, {"reply": "OK"})]
        return ask

    def rows(self, name):
        return [json.loads(line) for line in common._read(common.FD + "/" + name + ".jsonl", whole=True).splitlines()]

    @mock.patch.object(step, "_run")
    def test_picker_restart(self, paid):
        """A new day and a reused header must not move a typed answer to the other question."""
        ask = self.question()
        wake = "<task-notification>ready</task-notification>"
        with mock.patch.dict(os.environ, TZ="UTC+12"):
            self.assertEqual(self.launch(wake + "\n"), 0, self.output.getvalue())
        first = json.loads(common._read(self.ledger))
        self.assertEqual(first["proposedDefault"], "Yes")
        with mock.patch.dict(os.environ, TZ="UTC-12"):
            ask["question"] = "Check docs?"
            other = json.loads(picker._call(".claude/hooks/ask-records-decision.sh", "--terminal",
                                            tool_input={"questions": [ask]}))
            self.assertEqual(self.launch("\tWait for tests\n"), 0, self.output.getvalue())
        owner, ruling = self.rows("rulings")
        self.assertEqual((owner["pick"], owner["answer"]), ("prompt", wake))
        self.assertEqual((ruling["pick"], ruling["answer"]), ("typed", "Wait for tests"))
        rows = self.rows("turns")
        self.assertEqual(rows[0]["data"], {"text": wake})
        pick = rows[2]["data"]
        self.assertEqual(pick, {"call": 2, "answer": ruling["answer"], "annotations": None,
                                "rulingId": ruling["id"], "decisionId": first["id"]})
        self.assertIn(ruling["id"], paid.call_args.args[2])
        closed, untouched = json.loads(picker._call(picker.DECIDE, "list"))
        self.assertEqual(closed["answer"], f"Wait for tests ({ruling['id']})")
        self.assertEqual(untouched, other)

    @mock.patch.object(step, "_run")
    def test_picker_cancel(self, paid):
        """Escape after selecting Yes must grant no release or further model step."""
        self.question()
        self.assertEqual(self.launch("ask\n1\x1b"), 0, self.output.getvalue())
        self.assertEqual([r["source"] for r in self.rows("rulings")], ["prompt"])
        self.assertEqual(json.loads(picker._call(picker.DECIDE, "list"))[0]["answer"], "declined: canceled")
        paid.assert_called_once()
        self.reader.assert_not_called()

    @mock.patch.object(step, "_run")
    def test_picker_race(self, paid):
        """A Board answer during input must prevent even a stray approval in the ruling log."""
        self.question()

        def board(_, decision_id=None):
            row = json.loads(common._read(self.ledger))
            picker._call(picker.DECIDE, "answer", row["id"], "No", "--asked-at", row["askedAt"])
            return ["Yes (Recommended)"], ""

        with mock.patch.object(picker, "_input", board):
            self.assertEqual(self.launch("ask\n"), 1, self.output.getvalue())
        self.assertIn("already answered", self.output.getvalue())
        self.assertEqual([r["source"] for r in self.rows("rulings")], ["prompt"])
        self.assertEqual(json.loads(picker._call(picker.DECIDE, "list"))[0]["answer"], "No")
        paid.assert_called_once()

    @mock.patch.object(step, "_run")
    def test_picker_notes(self, paid):
        """Multi-select notes must stay attached to the selected labels, never become another prompt."""
        self.question(True)
        self.assertEqual(self.launch("ask\n12\tboth\n"), 0, self.output.getvalue())
        _, row = self.rows("rulings")
        self.assertEqual((row["pick"], row["answer"]), ("recommended", "Yes (Recommended), No"))
        self.assertEqual(self.rows("turns")[2]["data"]["annotations"], {"notes": "both"})

    @mock.patch.object(step, "_run")
    def test_picker_message(self, paid):
        """A separate instruction declines even a picker opened in the same second."""
        self.question()
        self.assertEqual(self.launch("ask\ncheck docs\n"), 0, self.output.getvalue())
        self.assertEqual([r["pick"] for r in self.rows("rulings")], ["prompt", "prompt"])
        self.assertEqual(self.rows("turns")[3]["data"], {"text": "check docs"})
        self.assertIn("declined", json.loads(picker._call(picker.DECIDE, "list"))[0]["answer"])

    @mock.patch.object(step, "_run")
    def test_picker_log_failure(self, paid):
        """A failed ruling append must leave the Board open and the driver without approval."""
        self.question()
        read = picker._input

        def unavailable(ask, decision_id=None):
            path = common.FD + "/rulings.jsonl"
            os.rename(path, path + ".saved")
            os.mkdir(path)
            return read(ask, decision_id=decision_id)

        with mock.patch.object(picker, "_input", unavailable):
            self.assertEqual(self.launch("ask\n1\n"), 1, self.output.getvalue())
        self.assertIn("ruling NOT logged", self.output.getvalue())
        self.assertIsNone(json.loads(picker._call(picker.DECIDE, "list"))[0]["answer"])
        paid.assert_called_once()

    @mock.patch.object(step, "_run")
    def test_picker_same_header(self, paid):
        """Reusing today's header for another question must not pause or replace the first answer."""
        self.question()
        self.assertEqual(self.launch("ask\n2\n"), 0, self.output.getvalue())
        self.question(question="Check docs?")
        self.assertEqual(self.launch("again\n1\n"), 0, self.output.getvalue())
        first, second = json.loads(picker._call(picker.DECIDE, "list"))
        self.assertTrue(first["answer"].startswith("No ("))
        self.assertTrue(second["answer"].startswith("Yes (Recommended) ("))

    @mock.patch.object(step, "_run")
    def test_picker_repeat(self, paid):
        """A second request cannot reopen a recent answer, even if the typed answer matches a label."""
        self.question()
        self.assertEqual(self.launch("ask\n\tNo\n"), 0, self.output.getvalue())
        self.question()
        self.assertEqual(self.launch("again\n"), 1, self.output.getvalue())
        self.assertIn("this repeats", self.output.getvalue())
        self.assertEqual([r["pick"] for r in self.rows("rulings")], ["prompt", "typed", "prompt"])
        self.assertEqual(len(common._read(self.ledger).splitlines()), 2)

    def test_picker_shape(self):
        """A duplicate button or two defaults make the owner's selection ambiguous."""
        ask = self.question()
        self.assertTrue(picker.valid(ask))
        for label in ("Yes", "No (Recommended)", ""):
            ask["options"][1]["label"] = label
            self.assertFalse(picker.valid(ask), ask)
        self.assertFalse(picker.valid([ask, ask]))

    def test_write_survives_killed_terminal(self):
        """A replacement must not resend a remote write whose result died with the holder."""
        ctx = multiprocessing.get_context("fork")
        writes = ctx.RawValue("i", 0)
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}]})

        def order(_):
            act = {"project": "alpha", "verb": "hold", "args": [7], "rulingId": self.rows("rulings")[0]["id"]}
            return [{"id": "one", "finished": True, "error": False, "text": json.dumps({"act": act})}]

        self.driver.events.side_effect = order

        def write(*args, **kwargs):
            self.assertIn('bash "$e" control hold 7', args[0])
            writes.value += 1
            if writes.value == 1:
                os.kill(os.getpid(), signal.SIGKILL)

        self.reader.reconcile.return_value = None
        path = common.FD + "/turns.jsonl"
        with mock.patch.object(step, "_run") as run_step, mock.patch.object(actions, "guard"), \
                mock.patch.object(terminal.procedures, "weekly"), mock.patch.object(common, "askrun", side_effect=write):
            # Only process death drops the holder lock without running the terminal's cleanup.
            child = ctx.Process(target=self.launch, args=("hold alpha 7\n",))
            child.start()
            try:
                child.join(10)
                self.assertEqual(child.exitcode, -signal.SIGKILL)
            finally:
                if child.is_alive():
                    child.kill()
                    child.join()
            before = common._read(path)
            rows = list(map(json.loads, before.splitlines()))
            self.assertEqual([r["kind"] for r in rows], ["owner", "request"])
            request = rows[1]["data"]
            self.assertEqual(request["act"]["verb"], "hold")
            self.assertEqual(self.launch("/clear\nretry\n"), 0, self.output.getvalue())
            self.reader.reconcile.assert_called_once_with(2, request)
            self.assertIn(json.dumps(request), self.output.getvalue())
            self.assertEqual(common._read(path), before)
            self.assertEqual(self.launch("/settle 2 done\n", "--new"), 0, self.output.getvalue())
            after = list(map(json.loads, common._read(path).splitlines()))
            self.assertEqual(after[2]["data"], {"call": 2, "status": "done"})
            self.assertNotEqual(after[2]["mark"], rows[1]["mark"])
            self.assertEqual(writes.value, 1)
            run_step.assert_not_called()

    def test_group_start(self):
        """A new conversation must see only its group's current state, even when one snapshot fails."""
        beta = self.main("beta")
        records = [{"repo": os.path.basename(m), "main": m} for m in (common.CONVEYOR_MAIN, beta, self.main("third"))]
        self.host({"records": records, "foreman": {"groups": [["alpha", "beta"]]}})
        for m in (common.CONVEYOR_MAIN, beta):
            os.mkdir(m + "/.conveyor")
            with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
                json.dump({}, f)
            os.symlink(common.CODE, m + "/conveyor")
        os.mkdir(common.FD)
        with open(common.FD + "/state.md", "w", encoding="utf-8") as f:
            f.write("- DONE obsolete\n- 2001-01-01 still open\n" + "界" * 3100 + "\n")
        with open(common.FD + "/rules.md", "w", encoding="utf-8") as f:
            f.write("Project rule\n")

        def snapshot(repo, main, *args, **kwargs):
            if repo == "alpha":
                return 0, "{}"
            with open(kwargs["err"], "w", encoding="utf-8") as f:
                f.write("ssh failed")
            return 255, ""

        def standing(repo, main, *args, **kwargs):
            self.assertEqual((args[:2], kwargs["limit"]), (("auto", "standing"), 10))
            return 0, "standing for " + repo

        self.reader.side_effect = ["next step", None]
        self.driver.events.return_value = [{"id": "one", "finished": True, "error": False, "text": '{"reply":"ok"}'}]
        with mock.patch.object(common, "NAME", "Lead"), mock.patch.object(live, "ask", snapshot), \
                mock.patch.object(context, "ask", standing), mock.patch.object(step, "_run") as paid:
            self.assertEqual(self.launch("\nwork\n"), 0, self.output.getvalue())
        first, second = [call.args[2] for call in paid.call_args_list]
        self.assertLess(first.index("Working with the owner"), first.index("Project rule"))
        self.assertIn("bytes of open lines", second)
        self.assertNotIn("Working with the owner", second)
        self.assertNotIn("Project rule", second)
        for text in ("standing for alpha", "standing for beta", "still open", "older than 7 days",
                     "Read the rest from state.md", "picker (ask)", "read for procedures", "with edit",
                     "append its number to await-<project>.txt", "Your saved state is state.md"):
            self.assertIn(text, first)
        for text in ("obsolete", "third", "界", "AskUserQuestion", "read for files and checks"):
            self.assertNotIn(text, first)
        self.assertIn("alpha - foreman (Lead)", self.output.getvalue())
        for text in (first, self.output.getvalue()):
            self.assertIn("beta: unavailable: ssh failed", text)
        self.board.assert_called_once()
        for check in ("stale", "ast-grep.sh", "stale.sh"):
            self.assertEqual(sum(os.path.basename(c.args[0][-1]) == check for c in self.shell.call_args_list), 1)

    def test_auto_modes(self):
        """Narrow must leave new questions open and full must still hold a reserved one."""
        root = common.CONVEYOR_MAIN
        snapfix.write(root + "/.conveyor/project.json", json.dumps(snapfix.PACK))
        os.environ.update(CONVEYOR_MAIN=root, CONVEYOR_RERAN="1", CONVEYOR_RULING_LOG=common.FD + "/rulings.jsonl")
        for key, question in (("new", "Use the shorter heading?"), ("held", "Change the password?")):
            picker._call(picker.DECIDE, "add", key, question, "Yes", "Foreman", main=root)
        local = self.shell.side_effect
        self.shell.side_effect = lambda argv, merge=False: (
            self.real_shell(argv, merge) if argv[:3] == ["bash", common.ENGINE, "auto"] else local(argv, merge))
        with mock.patch.object(step, "_run") as paid:
            self.assertEqual(self.launch("/auto\n/auto on extra\n/auto narrow\n/auto\n/auto on\n/auto off\n/auto on\n/auto off\n"), 0)
            paid.assert_not_called()
        out = self.output.getvalue()
        # Claude commands in status or refusal text would send the owner's next command to the model.
        self.assertNotIn("/conveyor-belt:auto", out)
        for text in ("Use /auto [", "auto is OFF. Use /auto on", "run /auto off first, then /auto on",
                     "Auto narrow · 0 decisions\n", "auto is NARROW", "decided 0, left 2",
                     "Auto full · 1 decision\n", "auto OFF after 1 decided, 1 waiting"):
            self.assertIn(text, out)
        rows = json.loads(picker._call(picker.DECIDE, "list", main=root))
        self.assertEqual({r["id"]: r.get("answer") for r in rows}, {"new": "Yes", "held": None})

    def test_away(self):
        """Only a readable file requested by the owner can change the current turn's away rules."""
        self.host({"foreman": {"away": "~/rules"}})
        os.environ["HOME"] = self.t
        self.driver.events.return_value = [{"id": "one", "finished": True, "error": False, "text": '{"reply":"/away"}'}]

        def answer(driver, argv, prompt):
            snapfix.write(self.t + "/rules", "Report only urgent questions.")

        with mock.patch.object(step, "_run", side_effect=answer) as paid:
            self.assertEqual(self.launch("/away\nfirst\nnext\n/away\nthird\n/back\nlast\n/away\n/auto off\nend\n"), 0)
        self.assertIn("No away rules", self.output.getvalue())
        self.assertEqual(["Report only urgent questions." in c.args[2] for c in paid.call_args_list],
                         [False, False, True, False, False])

    def test_turn_refresh(self):
        """After a start overflow, refresh rules on the next turn without repeating them on repair."""
        self.reader.side_effect = [None, "repair", None]
        self.driver.events.return_value = [{"id": "one", "finished": True, "error": False, "text": '{"reply":"ok"}'}]
        prompts = []

        def answer(driver, argv, prompt):
            prompts.append(prompt)
            self.standing.return_value = (0, "Current standing rule")

        self.standing.return_value = (0, "Long rule " * run.CTX_LIMIT)
        with mock.patch.object(step, "_run", side_effect=answer):
            self.assertEqual(self.launch("first\nnext\n"), 0, self.output.getvalue())
        first, next_turn, repair = prompts
        self.assertIn("start-rest.md", first)
        self.assertNotIn("Claude Code cuts", first)
        self.assertIn("Long rule", common._read(common.FD + "/start-rest.md"))
        self.assertIn("Current standing rule", next_turn)
        self.assertEqual(repair, "repair")

    def test_live_claude(self):
        """A transcript must not let the launcher reopen a live Claude session before asking."""
        self.assertEqual(common_claim.claim("live"), 0)
        with open(common.FD + "/settings.json", "w", encoding="utf-8") as f:
            f.write("{}")
        self.addCleanup(os.chdir, os.getcwd())
        with mock.patch.object(start, "holders", return_value=[("1", "")]), \
                mock.patch.object(main, "_mcp_config", return_value=[]), \
                mock.patch.object(main.claudeplugin, "turn_on"), \
                mock.patch.object(main.glob, "glob", return_value=[common.MARK]), \
                mock.patch.object(os, "execvp") as execute, \
                mock.patch.multiple(run, SID="fresh", VALS=[{"source": "startup"}]), mock.patch.object(run, "say") as say:
            main.launch([])
            self.assertNotIn("--resume", execute.call_args.args[1])
            self.assertEqual(start.start(), 0)
            question = say.call_args.args[0]["hookSpecificOutput"]["additionalContext"]
            self.assertIn('"Leave it" (default)', question)
            self.assertEqual(common.marked(), "live")

    def test_other_group_root(self):
        """A group shares a role, but another checkout must not receive its native history."""
        with common_claim.terminal_claim("codex", "") as sid:
            record = {"mark": sid, "root": self.t + "/other", "cli": "codex", "nativeId": "private"}
            self.assertTrue(common_claim._rewrite(self.path, [json.dumps(record)]))
        self.assertEqual(self.launch(""), 0)
        self.driver.exists.assert_not_called()
        self.assertIsNone(json.loads(common._read(self.path))["nativeId"])

    def test_restart_clear_off(self):
        """Resume the confirmed ID, reload changed state on clear and never revive an off conversation."""
        os.mkdir(common.FD)
        self.assertEqual(common_claim.claim("claude-id"), 0)
        seen = []

        def answer(driver, argv, prompt):
            record = json.loads(common._read(self.path))
            self.assertEqual(record["mark"], common.marked())
            self.assertEqual(record["nativeId"], argv[0])
            seen.append((record["mark"], argv[0], prompt))
            if len(seen) == 2:
                for file in ("state.md", "rules.md"):
                    with open(common.FD + "/" + file, "w", encoding="utf-8") as f:
                        f.write("updated " + file)

        self.driver.events.side_effect = [
            [{"id": native, "finished": True, "error": False, "text": '{"reply":"ok"}'}]
            for native in ("one", "one", "two", "three")]
        with mock.patch.object(step, "_run", side_effect=answer):
            self.assertEqual(self.launch("first\n"), 0)
            self.assertFalse(common.holds(common.marked()))
            self.assertEqual(self.launch("next\n/clear\nagain\n"), 0)
            self.assertIn("Resume", self.output.getvalue())
            self.driver.exists.assert_called_once_with("one", terminal.client.profile("codex"))
            self.assertEqual(json.loads(common._read(self.path))["nativeId"], "two")
            self.assertEqual(self.launch("/foreman off\n"), 0)
            self.assertFalse(os.path.exists(self.path))
            # Clearing or turning off the Foreman lost the threads needed for today's cost.
            self.assertEqual(common._read(common.FD + "/threads").splitlines(), ["one", "two"])
            self.assertEqual(common.marked(), "")
            self.assertEqual(self.launch("fresh\n"), 0)
        self.assertEqual([native for _, native, _ in seen], [None, "one", None, None])
        self.assertNotEqual(seen[0][0], seen[1][0])
        self.assertEqual(self.board.call_count, 2)
        self.assertIn("Working with the owner", seen[1][2])
        self.assertEqual(seen[1][0], seen[2][0])
        for file in ("state.md", "rules.md"):
            self.assertIn("updated " + file, seen[2][2])

    def test_missing_conversation(self):
        """A missing profile entry must stop before the prompt or a new claim."""
        with common_claim.terminal_claim("codex", "") as sid:
            record = {"mark": sid, "root": run.MAIN, "cli": "codex", "nativeId": "missing"}
            self.assertTrue(common_claim._rewrite(self.path, [json.dumps(record)]))
        self.driver.exists.return_value = False
        self.assertEqual(self.launch("secret\n"), 1)
        self.assertIn("--new", self.output.getvalue())
        self.assertEqual(common.marked(), sid)
        self.driver.argv.assert_not_called()
        self.assertEqual(self.launch("", "--new"), 0)
        self.assertIsNone(json.loads(common._read(self.path))["nativeId"])
        # After an early exit with nativeId: null, relaunching without --new starts a fresh conversation.
        self.driver.events.return_value = [{"id": "fresh-1", "finished": True, "error": False, "text": '{"reply":"ok"}'}]
        with mock.patch.object(step, "_run") as paid:
            self.assertEqual(self.launch("hello\n"), 0, self.output.getvalue())
        self.driver.argv.assert_called_once_with(None)
        paid.assert_called_once()
        self.assertEqual(json.loads(common._read(self.path))["nativeId"], "fresh-1")

    def test_previous_null_and_invalid_native_id(self):
        """Cleanly stored nativeId: null starts fresh without --new (early exit or /clear); bad values still pause."""
        with common_claim.terminal_claim("codex", "") as sid:
            good_null = {"mark": sid, "root": run.MAIN, "cli": "codex", "nativeId": None}
            self.assertTrue(common_claim._rewrite(self.path, [json.dumps(good_null)]))
        # Outside the claim lock, simulate relaunching after exit with nativeId: null or malformed client.json.
        self.assertEqual(terminal._previous("codex", run.MAIN, False), (sid, False, None))
        for bad_id in ("", 123, False, "bad id"):
            bad = {"mark": sid, "root": run.MAIN, "cli": "codex", "nativeId": bad_id}
            self.assertTrue(common_claim._rewrite(self.path, [json.dumps(bad)]))
            with self.assertRaises(step.Pause):
                terminal._previous("codex", run.MAIN, False)
        self.assertTrue(common_claim._rewrite(self.path, ["{not-json"]))
        with self.assertRaises(step.Pause):
            terminal._previous("codex", run.MAIN, False)
        # Simulate /clear followed by exit before another turn, then relaunch without --new.
        self.assertTrue(common_claim._rewrite(self.path, [json.dumps(good_null)]))
        self.driver.events.return_value = [{"id": "after-clear", "finished": True, "error": False, "text": '{"reply":"ok"}'}]
        with mock.patch.object(step, "_run"):
            self.assertEqual(self.launch("first\n/clear\n"), 0, self.output.getvalue())
            self.assertIsNone(json.loads(common._read(self.path))["nativeId"])
            self.assertEqual(self.launch("after\n"), 0, self.output.getvalue())
        self.assertEqual(json.loads(common._read(self.path))["nativeId"], "after-clear")

    def test_in_checkout_note_edits(self):
        """Bug #3776: files.edit() rejected every note edit when common.FD was <MAIN>/conveyor/state/foreman."""
        fd = os.path.join(common.CONVEYOR_MAIN, "conveyor", "state", "foreman")
        os.makedirs(fd, exist_ok=True)
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}]})
        with mock.patch.multiple(common, FD=fd, MARK=fd + "/session", PENDING=fd + "/pending"):
            oversize = "open line\n" * 900
            self.assertGreater(len(oversize), run.CAP)
            with open(fd + "/state.md", "w", encoding="utf-8") as f:
                f.write(oversize)
            with open(fd + "/rules.md", "w", encoding="utf-8") as f:
                f.write("old rule")
            with open(fd + "/owner-way.md", "w", encoding="utf-8") as f:
                f.write("")
            with open(fd + "/rulings.jsonl", "w", encoding="utf-8") as f:
                f.write(json.dumps({"id": "r1", "source": "prompt", "answer": "Ask first"}) + "\n")
            self.assertEqual(files.edit({"path": "state.md", "old": oversize, "new": "trimmed\n"}),
                             "Foreman file updated.")
            self.assertEqual(files.edit({"path": "rules.md", "old": "old rule", "new": "Ask first ruling:r1"}),
                             "Foreman file updated.")
            self.assertEqual(files.edit({"path": "owner-way.md", "old": "", "new": "Ask first ruling:r1"}),
                             "Foreman file updated.")
            self.assertEqual(files.edit({"path": "await-alpha.txt", "old": "", "new": "3776"}),
                             "Foreman file updated.")
            self.assertEqual(common._read(fd + "/state.md", whole=True), "trimmed\n")
            self.assertEqual(common._read(fd + "/rules.md", whole=True), "Ask first ruling:r1")
            self.assertEqual(common._read(fd + "/owner-way.md", whole=True), "Ask first ruling:r1")
            self.assertEqual(common._read(fd + "/await-alpha.txt", whole=True), "3776\n")
            # Symlink guard remains enforced inside the checkout.
            target = os.path.join(common.CONVEYOR_MAIN, "target.md")
            with open(target, "w", encoding="utf-8") as f:
                f.write("outside")
            os.remove(fd + "/rules.md")
            os.symlink(target, fd + "/rules.md")
            self.assertIn("Cannot edit", files.edit({"path": "rules.md", "old": "outside", "new": "bad"}))
            self.assertEqual(common._read(target), "outside")

    def test_takeover(self):
        """Leave a live holder alone by default. A displaced terminal cannot save a reply or turn off its successor."""
        self.assertEqual(common_claim.claim("live"), 0)
        with mock.patch.object(start, "running", return_value=True):
            self.assertEqual(self.launch("\n", "--new"), 0)
            self.assertEqual(common.marked(), "live")
            self.assertIn("Leave it", self.output.getvalue())

            def replace(*args):
                self.assertEqual(common_claim.claim("successor"), 0)

            self.driver.events.return_value = [{"id": "late", "finished": True, "error": False, "text": '{"reply":"ok"}'}]
            with mock.patch.object(step, "_run", side_effect=replace):
                self.assertEqual(self.launch("Take over\ngo\n/foreman off\n"), 1)
        self.driver.argv.assert_called_once_with(None)
        self.reader.assert_not_called()
        record = json.loads(common._read(self.path))
        self.assertIsNone(record["nativeId"])
        self.assertIn(record["mark"] + " told", common._read(common.FD + "/former").splitlines())
        self.assertEqual(start.off("live"), 1)
        self.assertEqual(common.marked(), "successor")

    def test_model_handoff_and_reload(self):
        # Bug (E3): terminal.launch() passed model to neither _connect() nor _reload(), dropping --model on launch
        # (including post-login retry) and across install reloads.
        new_id = "b" * 40
        folder = os.path.join(self.t, "conveyor", "versions", new_id, "conveyor", "foreman")
        os.makedirs(folder, exist_ok=True)
        for name in ("waiter.sh", "foreman.sh"):
            with open(os.path.join(folder, name), "w", encoding="utf-8") as f:
                f.write("#!/usr/bin/env bash\n")

        for extra, expected_model, expected_tail in (
            (("--model", "cx-1"), "cx-1", [os.path.join(folder, "foreman.sh"), "launch", "--cli", "codex", "--model", "cx-1"]),
            ((), None, [os.path.join(folder, "foreman.sh"), "launch", "--cli", "codex"]),
        ):
            with self.subTest(extra=extra):
                if os.path.exists(common.MARK):
                    os.remove(common.MARK)
                seen = []

                def fake_driver(path, tokens, model=None, _seen=seen, _expected=expected_model):
                    _seen.append(model)
                    if _expected is not None and len(_seen) == 1:
                        raise step.LoginRequired("codex", "login needed")
                    return self.driver, self.reader

                def fake_exec(_bash, argv, _env, _tail=expected_tail):
                    self.assertEqual(argv[1:], _tail)
                    raise EOFError

                tty_in = mock.Mock(isatty=lambda: True)
                tty_out = io.StringIO()
                tty_out.isatty = lambda: True
                with mock.patch.dict(terminal.DRIVERS, {"codex": fake_driver}), \
                        mock.patch("sys.stdin", tty_in), mock.patch("sys.stdout", tty_out), \
                        mock.patch("builtins.input", return_value="y"), \
                        mock.patch.object(terminal.client, "run_login", return_value=0), \
                        mock.patch.object(terminal, "_session", side_effect=terminal._Reload(new_id)), \
                        mock.patch("os.execvpe", side_effect=fake_exec) as exec_mock:
                    self.assertEqual(main.launch(["--cli", "codex", *extra]), 0)
                exec_mock.assert_called_once()
                if expected_model is not None:
                    self.assertEqual(seen, [expected_model, expected_model])
                else:
                    self.assertEqual(seen, [None])


    def test_report_term_state(self):
        """Missing TMUX guards avoid subprocess overhead, and hook errors/timeouts must not break the REPL."""
        expected_script = os.path.join(os.path.dirname(common.CODE), "hooks", "term-state.sh")
        self.assertTrue(os.path.isfile(expected_script))
        with mock.patch("subprocess.run") as run_mock:
            for env in ({}, {"TMUX": "/tmp/ct-1/tmux.sock,1,0"}, {"TMUX_PANE": "%1"}, {"TMUX": "", "TMUX_PANE": "%1"}):
                with mock.patch.dict(os.environ, env, clear=True):
                    common.report_term_state("idle")
            run_mock.assert_not_called()
            with mock.patch.dict(os.environ, {"TMUX": "/tmp/ct-1/tmux.sock,1,0", "TMUX_PANE": "%1"}, clear=True):
                common.report_term_state("idle")
                common.report_term_state("waiting", "question")
                self.assertEqual(run_mock.call_args_list, [
                    mock.call(["bash", expected_script, "set", "idle"],
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              timeout=2, check=False),
                    mock.call(["bash", expected_script, "set", "waiting", "question"],
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              timeout=2, check=False),
                ])
                for exc in (OSError("missing bash"), subprocess.TimeoutExpired(["bash"], 2)):
                    run_mock.side_effect = exc
                    common.report_term_state("working")

    def test_base_clears_tmux_env(self):
        """E2: Base.setUp() must strip inherited tmux variables so tests never write to the caller's pane."""
        inherited = {"TMUX": "/tmp/ct-host/tmux.sock,1,0", "TMUX_PANE": "%1",
                     "CONVEYOR_TERM": "1", "CONVEYOR_TERM_SOCKET": "/tmp/ct-host/tmux.sock"}
        case = Base("runTest")
        with mock.patch.dict(os.environ, inherited):
            case.setUp()
            try:
                for key in inherited:
                    self.assertNotIn(key, os.environ)
                with mock.patch("subprocess.run") as run_mock:
                    common.report_term_state("idle")
                    run_mock.assert_not_called()
            finally:
                case.doCleanups()

    def test_term_state_prompt_and_turns(self):
        """E1/E3: Foreman REPL must report idle at prompt, working around step.turn(), and clear on exit."""
        events = []

        def report(state, detail=""):
            events.append(("state", state, detail))

        def fake_band():
            events.append(("band",))

        def fake_turn(*args, **kwargs):
            events.append(("turn",))

        prompts = iter(["go", EOFError()])

        def fake_input(*args):
            events.append(("input",))
            value = next(prompts)
            if isinstance(value, BaseException):
                raise value
            return value

        with mock.patch.object(common, "report_term_state", side_effect=report), \
                mock.patch.object(terminal, "_band", side_effect=fake_band), \
                mock.patch.object(step, "turn", side_effect=fake_turn), \
                mock.patch("builtins.input", side_effect=fake_input), \
                mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
            self.assertEqual(main.launch(["--cli", "codex"]), 0, self.output.getvalue())
        self.assertEqual(events, [
            ("band",),
            ("state", "idle", ""),
            ("input",),
            ("state", "clear", ""),
            ("state", "working", ""),
            ("turn",),
            ("state", "clear", ""),
            ("band",),
            ("state", "idle", ""),
            ("input",),
            ("state", "clear", ""),
        ])

        events.clear()
        prompts = iter(["go"])

        def fail_turn(*args, **kwargs):
            events.append(("turn",))
            raise step.Pause("turn failed")

        with mock.patch.object(common, "report_term_state", side_effect=report), \
                mock.patch.object(terminal, "_band", side_effect=fake_band), \
                mock.patch.object(step, "turn", side_effect=fail_turn), \
                mock.patch("builtins.input", side_effect=fake_input), \
                mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
            self.assertEqual(main.launch(["--cli", "codex"]), 1, self.output.getvalue())
        self.assertEqual(events, [
            ("band",),
            ("state", "idle", ""),
            ("input",),
            ("state", "clear", ""),
            ("state", "working", ""),
            ("turn",),
            ("state", "clear", ""),
        ])

    def test_term_state_prompt_exits(self):
        """E3: Exiting _prompt() via /foreman off or lost role must clear idle state before returning."""
        events = []

        def report(state, detail=""):
            events.append(("state", state, detail))

        with mock.patch.object(common, "report_term_state", side_effect=report), \
                mock.patch.object(terminal, "_band", side_effect=lambda: events.append(("band",))), \
                mock.patch.object(start, "off", side_effect=lambda sid: (events.append(("off",)), 0)[1]), \
                mock.patch("builtins.input", side_effect=lambda *a: (events.append(("input",)), "/foreman off")[1]), \
                mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
            self.assertEqual(main.launch(["--cli", "codex"]), 0, self.output.getvalue())
        self.assertEqual(events, [
            ("band",),
            ("state", "idle", ""),
            ("input",),
            ("state", "clear", ""),
            ("off",),
        ])

        events.clear()
        real_holds = common.holds
        lost = []

        def lose_on_select(_rlist, *_args):
            lost.append(True)
            return ([], [], [])

        def holds_then_lose(sid):
            return False if lost else real_holds(sid)

        with mock.patch.object(common, "report_term_state", side_effect=report), \
                mock.patch.object(terminal, "_band", side_effect=lambda: events.append(("band",))), \
                mock.patch.object(terminal, "_health"), \
                mock.patch.object(common, "holds", side_effect=holds_then_lose), \
                mock.patch.object(terminal.select, "select", side_effect=lose_on_select), \
                mock.patch.object(terminal.delivery, "listen", return_value=nullcontext(object())):
            self.assertEqual(main.launch(["--cli", "codex"]), 1, self.output.getvalue())
        self.assertEqual(events, [
            ("band",),
            ("state", "idle", ""),
            ("state", "clear", ""),
        ])

    def test_term_state_connect(self):
        """E1: Interactive login prompt must report waiting auth and clear state on every exit."""
        events = []

        def report(state, detail=""):
            events.append(("state", state, detail))

        def need_login(path):
            if not any(e[0] == "login" for e in events):
                raise step.LoginRequired("codex", "login needed")
            return self.driver, self.reader

        tty_in = mock.Mock(isatty=lambda: True)
        tty_out = io.StringIO()
        tty_out.isatty = lambda: True
        with mock.patch.dict(terminal.DRIVERS, {"codex": need_login}), \
                mock.patch.object(common, "report_term_state", side_effect=report), \
                mock.patch.object(terminal.client, "run_login", side_effect=lambda cli, path: (events.append(("login", cli)), 0)[1]), \
                mock.patch("builtins.input", side_effect=lambda prompt="": (events.append(("input", prompt)), "y")[1]):
            with mock.patch("sys.stdin", mock.Mock(isatty=lambda: False)), \
                    mock.patch("sys.stdout", tty_out), \
                    self.assertRaises(step.LoginRequired):
                terminal._connect("codex", "codex")
            self.assertEqual(events, [])
            with mock.patch("sys.stdin", tty_in), mock.patch("sys.stdout", tty_out):
                terminal._connect("codex", "codex")
        self.assertEqual(events, [
            ("state", "waiting", "auth"),
            ("input", "Sign in now? [Y/n] "),
            ("login", "codex"),
            ("state", "clear", ""),
        ])

        for reply, login_rc, expected_exc, expected in (
            ("n", 0, step.LoginRequired, [
                ("state", "waiting", "auth"),
                ("input", "Sign in now? [Y/n] "),
                ("state", "clear", ""),
            ]),
            (EOFError(), 0, step.LoginRequired, [
                ("state", "waiting", "auth"),
                ("input", "Sign in now? [Y/n] "),
                ("state", "clear", ""),
            ]),
            ("y", 2, step.Pause, [
                ("state", "waiting", "auth"),
                ("input", "Sign in now? [Y/n] "),
                ("login", "codex"),
                ("state", "clear", ""),
            ]),
        ):
            with self.subTest(reply=reply, login_rc=login_rc):
                events.clear()

                def fail_input(prompt="", _reply=reply):
                    events.append(("input", prompt))
                    if isinstance(_reply, BaseException):
                        raise _reply
                    return _reply

                def fail_login(cli, path, _rc=login_rc):
                    events.append(("login", cli))
                    return _rc

                with mock.patch.dict(terminal.DRIVERS, {"codex": need_login}), \
                        mock.patch.object(common, "report_term_state", side_effect=report), \
                        mock.patch.object(terminal.client, "run_login", side_effect=fail_login), \
                        mock.patch("builtins.input", side_effect=fail_input), \
                        mock.patch("sys.stdin", tty_in), mock.patch("sys.stdout", tty_out), \
                        self.assertRaises(expected_exc):
                    terminal._connect("codex", "codex")
                self.assertEqual(events, expected)

    def test_term_state_takeover(self):
        """E1: Takeover prompt must report waiting question and clear state on leave and take over."""
        events = []

        def report(state, detail=""):
            events.append(("state", state, detail))

        self.assertEqual(common_claim.claim("live"), 0)
        with mock.patch.object(start, "running", return_value=True), \
                mock.patch.object(common, "report_term_state", side_effect=report):
            with mock.patch("builtins.input", side_effect=lambda p="": (events.append(("input", p)), "leave")[1]):
                self.assertEqual(main.launch(["--cli", "codex", "--new"]), 0)
            self.assertEqual(events, [
                ("state", "waiting", "question"),
                ("input", "Take over / Leave it [Leave it] "),
                ("state", "clear", ""),
            ])

            events.clear()
            takeover_inputs = iter(["take over", EOFError()])

            def takeover_input(prompt=""):
                events.append(("input", prompt))
                value = next(takeover_inputs)
                if isinstance(value, BaseException):
                    raise value
                return value

            with mock.patch("builtins.input", side_effect=takeover_input), \
                    mock.patch.object(terminal, "_band", side_effect=lambda: events.append(("band",))), \
                    mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
                self.assertEqual(main.launch(["--cli", "codex", "--new"]), 0)
            self.assertEqual(events, [
                ("state", "waiting", "question"),
                ("input", "Take over / Leave it [Leave it] "),
                ("state", "clear", ""),
                ("band",),
                ("state", "idle", ""),
                ("input", ""),
                ("state", "clear", ""),
            ])

            events.clear()
            self.assertEqual(common_claim.claim("live"), 0)
            with mock.patch.dict(os.environ, CONVEYOR_FOREMAN_TAKEOVER="1"), \
                    mock.patch("sys.stdin", io.StringIO("")), \
                    mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
                self.assertEqual(main.launch(["--cli", "codex", "--new"]), 0)
            self.assertNotIn(("state", "waiting", "question"), events)

    def test_term_state_picker_input(self):
        """picker._input() must report waiting question before reading keys and restore working on every exit."""
        ask = self.question()
        for outcome in ((["Yes (Recommended)"], ""), None, picker.Message("instead"), EOFError()):
            with self.subTest(outcome=outcome):
                events = []

                def report(state, detail="", *, prompt=None, clear_prompt=None, _events=events):
                    _events.append(("state", state, detail))

                def fake_select(labels, multiple, _outcome=outcome, _events=events):
                    _events.append(("select",))
                    if isinstance(_outcome, BaseException):
                        raise _outcome
                    return _outcome

                with mock.patch.object(common, "report_term_state", side_effect=report), \
                        mock.patch.object(picker, "_select", side_effect=fake_select), \
                        mock.patch("sys.stdin", io.StringIO("")):
                    if isinstance(outcome, BaseException):
                        with self.assertRaises(type(outcome)):
                            picker._input(ask)
                    else:
                        self.assertEqual(picker._input(ask), outcome)
                self.assertEqual(events, [
                    ("state", "waiting", "question"),
                    ("select",),
                    ("state", "working", ""),
                ])

    def test_launch_binds_and_unbinds_foreman_pane(self):
        """Bug (#4513): terminal.launch() must bind @conveyor_foreman_dir/cli/session on entry and unbind on exit."""
        calls = []

        def fake_bind(sid, cli=None, foreman_dir=None):
            calls.append(("bind" if cli else "unbind", sid, cli, foreman_dir))

        with mock.patch.object(terminal, "_bind_term", side_effect=fake_bind), \
                mock.patch.object(terminal, "_band"), \
                mock.patch("builtins.input", side_effect=EOFError()), \
                mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
            self.assertEqual(main.launch(["--cli", "codex"]), 0, self.output.getvalue())
        self.assertEqual(len(calls), 2)
        self.assertEqual((calls[0][0], calls[0][2], calls[0][3]), ("bind", "codex", common.FD))
        self.assertEqual((calls[1][0], calls[1][1], calls[1][2], calls[1][3]), ("unbind", calls[0][1], None, None))
        self.assertTrue(calls[0][1].startswith("fm-codex-"))

        expected_script = os.path.join(os.path.dirname(common.CODE), "hooks", "term-state.sh")
        with mock.patch("subprocess.run") as run_mock, \
                mock.patch.dict(os.environ, {"TMUX": "/tmp/ct-1/tmux.sock,1,0", "TMUX_PANE": "%9"}, clear=True):
            terminal._bind_term("fm-codex-1", "codex", "/tmp/fd")
            terminal._bind_term("fm-codex-1")
            self.assertEqual(run_mock.call_args_list, [
                mock.call(["bash", expected_script, "bind", "--session", "fm-codex-1", "--cli", "codex",
                           "--foreman-dir", "/tmp/fd"],
                          stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          timeout=2, check=False),
                mock.call(["bash", expected_script, "unbind", "--session", "fm-codex-1"],
                          stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          timeout=2, check=False),
            ])

    def test_picker_publishes_and_clears_exact_prompt_id(self):
        """Bug (#4515 slice 1): picker._input must publish a structured pick prompt and clear only its own ID on exit/cancel."""
        calls = []
        ask = {
            "header": "Target",
            "question": "Which branch?",
            "options": [{"label": "main", "description": "Default"}, {"label": "dev", "description": "Staging"}],
            "multiple": True,
        }

        def record(state, detail="", *, prompt=None, clear_prompt=None):
            calls.append((state, detail, prompt, clear_prompt))

        with mock.patch.object(common, "report_term_state", side_effect=record), \
                mock.patch.object(picker, "_select", side_effect=EOFError), \
                self.assertRaises(EOFError):
            picker._input(ask, decision_id="dec-42")
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[0][:2], ("waiting", "question"))
        self.assertEqual(calls[0][2], {
            "id": "pick:dec-42",
            "kind": "pick",
            "cli": "foreman",
            "title": "Target",
            "command": "",
            "body": "Which branch?",
            "choices": [
                {"id": "1", "label": "main", "description": "Default"},
                {"id": "2", "label": "dev", "description": "Staging"},
            ],
            "multiSelect": True,
            "allowOther": True,
        })
        self.assertEqual(calls[1], ("working", "", None, "pick:dec-42"))

        # Verify common.report_term_state forwards --prompt and --clear-prompt to term-state.sh.
        expected_script = os.path.join(os.path.dirname(common.CODE), "hooks", "term-state.sh")
        with mock.patch("subprocess.run") as run_mock, \
                mock.patch.dict(os.environ, {"TMUX": "/tmp/ct-1/tmux.sock,1,0", "TMUX_PANE": "%9"}, clear=True):
            common.report_term_state("waiting", "question", prompt={"id": "pick:1", "kind": "pick"})
            common.report_term_state("working", clear_prompt="pick:1")
        self.assertEqual(run_mock.call_args_list, [
            mock.call(["bash", expected_script, "set", "--prompt", '{"id":"pick:1","kind":"pick"}', "waiting", "question"],
                      stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                      timeout=2, check=False),
            mock.call(["bash", expected_script, "set", "--clear-prompt", "pick:1", "working"],
                      stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                      timeout=2, check=False),
        ])


if __name__ == "__main__":
    unittest.main()
