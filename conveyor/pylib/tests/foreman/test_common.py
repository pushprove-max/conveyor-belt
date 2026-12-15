# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/common.py, the Python twins of conveyor/foreman/lib.sh's functions that the ported Foreman scripts use
(issue 2681): a case for each, with the missing or unreadable file its bash twin handles. Each case runs in a folder of
its own and puts back the module's globals, the environment and the working folder. Run by conveyor/unit/unit.sh when
pylib/foreman/common.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import io
import json
import multiprocessing
import os
import shutil
import signal
import subprocess
import time
import unittest
from contextlib import nullcontext, redirect_stderr
from unittest import mock

from pylib.foreman import (
    actions,
    common,
    common_claim,
    context,
    live,
    main,
    note,
    picker,
    run,
    start,
    step,
    terminal,
)
from pylib.tests import snapfix
from pylib.tests.foreman.common_fixture import Base


class GitMain(Base):
    def test_git_main(self):
        # Bug caught: CONVEYOR_MAIN of a worktree taken as the worktree, not the main checkout (lib.sh's sed of /.git).
        wt = self.t + "/wt"
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "-c", "user.email=t@example.com", "-c", "user.name=t", "commit",
                        "-q", "--allow-empty", "-m", "one"], check=True)
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "worktree", "add", "-q", "--detach", wt], check=True)
        here = os.getcwd()
        self.addCleanup(os.chdir, here)
        os.chdir(wt)
        self.assertEqual(common.git_main(), common.CONVEYOR_MAIN)
        os.makedirs(self.t + "/none")
        os.chdir(self.t + "/none")
        with mock.patch.dict(os.environ, {"GIT_CEILING_DIRECTORIES": self.t}):
            self.assertEqual(common.git_main(), "")


class Init(Base):
    def test_init_names_and_folder(self):
        # Bug caught: the Foreman's name or folder read from another place than lib.sh's (foreman.name, its default,
        # and CONVEYOR_FOREMAN_DIR), so a wake went to another Foreman's pending folder.
        os.environ.update(XDG_CONFIG_HOME=self.t + "/cfg", CONVEYOR_FOREMAN_DIR=self.t + "/fd2", CONVEYOR_MAIN=self.t + "/alpha")
        os.makedirs(self.t + "/cfg/conveyor")
        common.init()
        self.assertEqual((common.HOSTF, common.FD, common.NAME, common.PENDING, common.MARK),
                         (self.t + "/cfg/conveyor/host.json", self.t + "/fd2", "Foreman", self.t + "/fd2/pending", self.t + "/fd2/session"))
        with open(self.t + "/cfg/conveyor/host.json", "w", encoding="utf-8") as f:
            json.dump({"foreman": {"name": "Gaffer"}}, f)
        common.init()
        self.assertEqual(common.NAME, "Gaffer")
        with open(self.t + "/cfg/conveyor/host.json", "w", encoding="utf-8") as f:
            f.write('{"foreman": "x"}')
        common.init()
        self.assertEqual(common.NAME, "Foreman", "a foreman key that is no object names no Foreman, as jq's // reads it")

    def test_init_state_folder(self):
        # Bug caught: with no CONVEYOR_FOREMAN_DIR, a folder other than `foreman` in the state folder the host file names.
        os.environ.update(XDG_CONFIG_HOME=self.t + "/cfg", CONVEYOR_MAIN=self.t + "/alpha")
        os.makedirs(self.t + "/cfg/conveyor")
        with open(self.t + "/cfg/conveyor/host.json", "w", encoding="utf-8") as f:
            json.dump({"stateDir": self.t + "/state"}, f)
        common.init()
        self.assertEqual(common.FD, self.t + "/state/foreman")


class Records(Base):
    def test_records(self):
        # Bug caught: the records read out of their order, or a host file with no records giving none, not this checkout.
        self.host({"records": [{"repo": "alpha", "main": "/a"}, {"repo": "beta", "main": "/b"}]})
        self.assertEqual(common.records(), [("alpha", "/a"), ("beta", "/b")])
        self.host({})
        self.assertEqual(common.records(), [("alpha", common.CONVEYOR_MAIN)], "no records: this checkout, named for its folder")

    def test_records_no_host_file(self):
        # Bug caught: no host file taken as records not understood, so `foreman.sh off` (mine, via the claim) failed and
        # left the waiter on, where the engine's projects() (lib/machine.sh) reads it as this checkout alone.
        self.assertFalse(os.path.exists(common.HOSTF))
        self.assertEqual(common.records(), [("alpha", common.CONVEYOR_MAIN)])
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)])

    def test_records_empty_list(self):
        # Bug caught: {"records": []} (the last project's record removed) taken as records not understood, so
        # `foreman.sh off` (mine, via the claim) failed and left the waiter on, where projects() reads it as no projects.
        self.host({"records": []})
        self.assertEqual(common.records(), [])
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)], "a checkout no record names is its own")

    def test_records_no_host_file_space_in_path(self):
        # Bug caught: with no host file, a checkout path with a space refused as if a host record named it, so
        # `foreman.sh off` failed where projects() takes any path that starts with /.
        common.CONVEYOR_MAIN = self.main("work projects/alpha")
        self.assertEqual(common.records(), [("alpha", common.CONVEYOR_MAIN)])
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)])

    def test_records_folder_name_with_a_space(self):
        # Bug caught: the record a checkout gets with no host file, or one with no records key, was named for its folder
        # and refused for the space in `alpha project`, by records() and by its bash twin in lib.sh, so `foreman.sh off`
        # failed and left the waiter on. A host record's name still has no space (test_records_not_understood).
        common.CONVEYOR_MAIN = self.main("alpha project")
        self.assertEqual(common.records(), [("alpha project", common.CONVEYOR_MAIN)], "no host file")
        self.host({})
        self.assertEqual(common.records(), [("alpha project", common.CONVEYOR_MAIN)], "a host file with no records key")
        os.makedirs(self.t + "/cfg/conveyor")
        shutil.copy(common.HOSTF, self.t + "/cfg/conveyor/host.json")
        lib = os.path.join(os.path.dirname(os.path.dirname(common.__file__)), "..", "foreman", "lib.sh")
        run = subprocess.run(["bash", "-c", '. "$1" && records', "_", lib], capture_output=True, text=True, timeout=60, check=False,
                             env={**os.environ, "XDG_CONFIG_HOME": self.t + "/cfg", "CONVEYOR_MAIN": common.CONVEYOR_MAIN})
        self.assertEqual((run.stdout, run.stderr), (f"alpha project\t{common.CONVEYOR_MAIN}\n", ""), "lib.sh records")

    def test_records_not_understood(self):
        # Bug caught: a host file that does not read, or a record of a bad shape, taken as no record (a Foreman of
        # nothing) where lib.sh says the records are not understood.
        for h in ("{broken", {"records": [{"repo": "a b", "main": "/a"}]}, {"records": [{"repo": "a", "main": "/a"}] * 2},
                  {"records": [{"repo": "a", "main": "/a b"}]}, {"records": [{"repo": "a", "main": "rel"}]}):
            with self.subTest(host=h):
                self.host(h)
                err = io.StringIO()
                with redirect_stderr(err):
                    self.assertIsNone(common.records())
                self.assertIn("are not understood", err.getvalue())


class RepoName(Base):
    def test_repo_name(self):
        # Bug caught: a pack that does not read, or a missing checkout, failing the name in place of origin's or none.
        m = self.main("beta", "git@example.com:owner/gamma.git")
        self.assertEqual(common.repo_name(m), "gamma")
        os.makedirs(m + "/.conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{broken")
        self.assertEqual(common.repo_name(m), "gamma", "a pack that does not read names origin")
        self.assertEqual(common.repo_name(self.t + "/missing"), "", "no checkout there: no name")


class Ledger(Base):
    def test_ledger(self):
        # Bug caught: a main with no checkout here given as the ledger, or this checkout's own repo not found by origin.
        beta = self.main("beta")
        self.assertEqual(common.ledger("beta", beta), beta)
        self.assertIsNone(common.ledger("beta", self.t + "/elsewhere"), "a main with no checkout here, of another repo")
        self.main("alpha", "https://example.com/owner/delta")
        self.assertEqual(common.ledger("delta", self.t + "/elsewhere"), common.CONVEYOR_MAIN, "a record of this checkout's repo")


class Mine(Base):
    def test_mine_group(self):
        # Bug caught: a Foreman's group read in the records' order, or with a record of no group in it.
        b = self.main("beta")
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}, {"repo": "beta", "main": b}, {"repo": "c", "main": "/c"}],
                   "foreman": {"groups": [["beta", "alpha"]]}})
        self.assertEqual(common.mine(), [("beta", b), ("alpha", common.CONVEYOR_MAIN)], "the group, in its order")

    def test_mine_own_by_link(self):
        # Bug caught: a record naming this checkout by a link not taken as its own, or a checkout no record names given none.
        os.symlink(common.CONVEYOR_MAIN, self.t + "/link")
        self.host({"records": [{"repo": "alpha", "main": self.t + "/link"}]})
        self.assertEqual(common.mine(), [("alpha", self.t + "/link")], "a record naming this checkout by a link")
        self.host({"records": [{"repo": "z", "main": "/z"}]})
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)], "a checkout no record names: its own")

    def test_mine_not_understood(self):
        # Bug caught: a project in two groups (two Foremen) or a host file that does not read, taken as a Foreman of
        # its own checkout alone.
        for h in ({"records": [{"repo": "alpha", "main": "/a"}], "foreman": {"groups": [["alpha"], ["alpha"]]}},
                  {"records": [{"repo": "alpha", "main": "/a"}], "foreman": {"groups": "alpha"}}, "{broken"):
            with self.subTest(host=h):
                self.host(h)
                with redirect_stderr(io.StringIO()):
                    self.assertIsNone(common.mine())


class Marked(Base):
    def test_marked(self):
        # Bug caught: a missing or empty session file (the role off) failing, or the mark read with its time.
        self.assertEqual(common.marked(), "", "no session file: no mark")
        os.makedirs(common.FD)
        with open(common.MARK, "w", encoding="utf-8") as f:
            f.write("sess-1 2026-11-25T11:00:00Z\n")
        self.assertEqual(common.marked(), "sess-1")
        with open(common.MARK, "w", encoding="utf-8") as f:
            f.write("")
        self.assertEqual(common.marked(), "", "an empty session file (the role off): no mark")


class Holder(Base):
    def setUp(self):
        super().setUp()
        os.environ.update(XDG_STATE_HOME=self.t, CLAUDE_CONFIG_DIR=self.t)

    def test_simultaneous(self):
        """Two terminals observing no holder cannot both win. A reused PID cannot revive the winner."""
        ctx = multiprocessing.get_context("fork")
        ready = ctx.Barrier(2, timeout=10)
        release = ctx.Event()
        reader, writer = ctx.Pipe(False)

        def compete(cli):
            ready.wait()
            try:
                with common_claim.terminal_claim(cli, "") as sid:
                    writer.send(sid)
                    release.wait(10)
            except RuntimeError:
                writer.send("")

        # Separate processes exercise the OS lock and its release on exit.
        workers = [ctx.Process(target=compete, args=(cli,)) for cli in ("codex", "opencode")]
        for worker in workers:
            worker.start()
        writer.close()
        try:
            results = [reader.recv(), reader.recv()]
            sid = common.marked()
            self.assertRegex(sid, r"^fm-(codex|opencode)-[0-9a-f]{32}$")
            self.assertCountEqual(results, [sid, ""])
            self.assertTrue(common.foreman(sid))
        finally:
            reader.close()
            release.set()
            for worker in workers:
                worker.join()
        self.assertEqual([w.exitcode for w in workers], [0, 0])
        os.mkdir(self.t + "/sessions")
        with open(f"{self.t}/sessions/{os.getpid()}.json", "w", encoding="utf-8") as f:
            json.dump({"sessionId": sid, "pid": os.getpid()}, f)
        self.assertFalse(common.foreman(sid))
        with mock.patch.object(common, "ask", return_value=(0, "")) as ask:
            self.assertEqual(note.put(sid, "card", "", "text", common.mine()), 1)
            ask.assert_not_called()
        self.assertEqual(os.stat(f"{common.FD}/{sid}.lock").st_size, 0)
        self.assertEqual(common.locked(start.auto_, "next"), (0, ""))
        self.assertEqual(common.marked(), "next")
        self.assertFalse(os.path.exists(f"{common.FD}/{sid}.lock"))

    def test_child_cannot_keep_role(self):
        """A child still running after its terminal exits must not keep the holder lock alive."""
        ctx = multiprocessing.get_context("fork")
        started = ctx.Event()
        release = ctx.Event()

        def wait():
            started.set()
            release.wait(10)

        # Only a fork without an exec exposes an inherited open lock descriptor.
        child = ctx.Process(target=wait)
        try:
            with common_claim.terminal_claim("codex", "") as sid:
                child.start()
                self.assertTrue(started.wait(10))
            self.assertTrue(child.is_alive())
            self.assertFalse(common.holds(sid))
            with common_claim.terminal_claim("codex", sid) as new:
                self.assertNotEqual(new, sid)
                self.assertTrue(common.holds(new))
        finally:
            release.set()
            child.join()

    def test_picker(self):
        """An explicit launch cannot bypass the question or apply its answer to a third holder."""
        os.environ.update(CONVEYOR_FOREMAN="1", CONVEYOR_PIN="1")
        with common_claim.terminal_claim("antigravity", "") as sid:
            with mock.patch.multiple(run, SID="new", VALS=[{"source": "startup"}]), mock.patch.object(run, "say") as say:
                self.assertEqual(start.start(), 0)
            question = say.call_args.args[0]["hookSpecificOutput"]["additionalContext"]
            self.assertIn("Leave it", question)
            self.assertIn(f"claim new {sid}`", question)
            self.assertTrue(common.foreman(sid))
            self.assertEqual(common.locked(start.auto_, "ordinary"), (0, sid))
            self.assertEqual(common_claim.claim("third", sid), 0)
            self.assertFalse(common.foreman(sid))
            self.assertTrue(os.path.exists(f"{common.FD}/{sid}.lock"))
            self.assertIn(sid, common._read(common.FD + "/former").splitlines())
            self.assertFalse(os.path.exists(common_claim.markfile(sid)))
            with mock.patch.object(common, "init"), mock.patch.object(run, "out"), mock.patch.object(run, "MAIN"), \
                    mock.patch.multiple(main.common_filing, SF="", TID=""):
                self.assertEqual(main.main(["claim", "new", sid]), 1)
            self.assertEqual(common.marked(), "third")
        self.assertFalse(os.path.exists(f"{common.FD}/{sid}.lock"))

    def test_off_session(self):
        """Off must pass the caller's ID, protect a successor even after notice and allow a new session to stop it."""
        self.assertEqual(common_claim.claim("old"), 0)
        self.assertEqual(common_claim.claim("dead"), 0)
        self.assertEqual(common_claim.told("old"), 0)
        with mock.patch.object(common, "init"), mock.patch.object(run, "out") as out, mock.patch.object(run, "MAIN"), \
                mock.patch.multiple(main.common_filing, SF="", TID=""), mock.patch("sys.stderr", io.StringIO()) as err:
            for args in (["bad/id"], ["new", "extra"]):
                self.assertEqual(main.main(["off", *args]), 2)
            self.assertIn("usage: foreman.sh off", err.getvalue())
            self.assertEqual(main.main(["off", "old"]), 1)
            self.assertEqual(common.marked(), "dead")
            self.assertEqual(main.main(["off", "new"]), 0)
            self.assertEqual(common.marked(), "")
            self.assertEqual(main.main(["off", "new"]), 0)
            self.assertIn("Foreman mode is off", out.call_args.args[0])

    def test_group_pin(self):
        """A mixed group cannot publish a terminal mark. An unrelated pin must not block or lose its holder."""
        beta = self.main("beta")
        other = self.main("other")
        records = [{"repo": os.path.basename(m), "main": m} for m in (common.CONVEYOR_MAIN, beta, other)]
        self.host({"records": records, "foreman": {"groups": [["alpha", "beta"]]}})
        for rec in records:
            os.mkdir(rec["main"] + "/.conveyor")
            with open(rec["main"] + "/.conveyor/project.json", "w", encoding="utf-8") as f:
                json.dump({}, f)
        with mock.patch.multiple(common, FD=other, MARK=other + "/session", CONVEYOR_MAIN=other):
            self.assertEqual(common_claim.claim("separate"), 0)
        os.symlink(common.CODE, common.CONVEYOR_MAIN + "/conveyor")
        with self.assertRaises(RuntimeError), common_claim.terminal_claim("codex", ""):
            self.fail("mixed engines claimed")
        self.assertFalse(os.path.exists(common.MARK))
        os.symlink(common.CODE, beta + "/conveyor")
        with common_claim.terminal_claim("codex", "") as sid:
            self.assertTrue(common.holds(sid))
            self.assertEqual(common._read(common_claim.markfile(sid)), common.FD)
        self.assertEqual(common._read(other + "/session").split()[0], "separate")


class Terminal(Base):
    def setUp(self):
        super().setUp()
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
        for patch in (mock.patch.dict(terminal.DRIVERS, {"codex": lambda path: (self.driver, self.reader)}),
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
        self.assertEqual(json.loads(picker._call(picker.DECIDE, "list"))[0]["answer"], "declined: cancelled")
        paid.assert_called_once()
        self.reader.assert_not_called()

    @mock.patch.object(step, "_run")
    def test_picker_race(self, paid):
        """A Board answer during input must prevent even a stray approval in the ruling log."""
        self.question()

        def board(_):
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

        def unavailable(ask):
            path = common.FD + "/rulings.jsonl"
            os.rename(path, path + ".saved")
            os.mkdir(path)
            return read(ask)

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
        for prompt in (first, second):
            self.assertLess(prompt.index("Working with the owner"), prompt.index("Project rule"))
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
        """A later message and its repairs need current standing rules, even after the start overflowed."""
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
        for prompt in (next_turn, repair):
            self.assertIn("Current standing rule", prompt)

    def test_live_claude(self):
        """A transcript must not let the launcher reopen a live Claude session before asking."""
        self.assertEqual(common_claim.claim("live"), 0)
        with open(common.FD + "/settings.json", "w", encoding="utf-8") as f:
            f.write("{}")
        self.addCleanup(os.chdir, os.getcwd())
        with mock.patch.object(start, "holders", return_value=[("1", "")]), \
                mock.patch.object(main, "_mcp_config", return_value=[]), \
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
        self.assertEqual(self.launch("secret\n"), 1)
        self.driver.argv.assert_not_called()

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


class CcPid(Base):
    def test_cc_pid(self):
        # Bug caught: the session's process looked for from this process, not its parent, as lib.sh's $PPID starts.
        os.environ["CLAUDE_CONFIG_DIR"] = self.t + "/claude"
        self.assertIsNone(common.cc_pid(), "no sessions folder: none")
        os.makedirs(self.t + "/claude/sessions")
        with open(f"{self.t}/claude/sessions/{os.getpid()}.json", "w", encoding="utf-8") as f:
            f.write("{}")
        self.assertIsNone(common.cc_pid(), "this process itself is not an ancestor")
        with open(f"{self.t}/claude/sessions/{os.getppid()}.json", "w", encoding="utf-8") as f:
            f.write("{}")
        self.assertEqual(common.cc_pid(), str(os.getppid()))

    def test_cc_pid_one_ps(self):
        # Moved from foreman-title.test.sh (lib.sh cc_pid is gone). Bug caught: one ps for each ancestor, each a read
        # of every process, made a claim or start slow on a busy machine (foreman-size.test.sh ran past its time limit
        # under the test step's strace). The session here is the parent's parent, so the walk passes an ancestor.
        real = shutil.which("ps")
        gp = subprocess.run([real or "ps", "-o", "ppid=", "-p", str(os.getppid())], capture_output=True, text=True, check=False).stdout.strip()
        if not gp.isdigit() or int(gp) <= 1:
            self.skipTest(f"this process's parent has no parent of its own to walk to ({gp!r})")
        os.environ["CLAUDE_CONFIG_DIR"] = self.t + "/claude"
        os.makedirs(self.t + "/claude/sessions")
        with open(f"{self.t}/claude/sessions/{gp}.json", "w", encoding="utf-8") as f:
            f.write("{}")
        # A ps on PATH that counts its calls in calls, then runs the real ps, so the walk is the real one.
        os.makedirs(self.t + "/bin")
        with open(self.t + "/bin/ps", "w", encoding="utf-8") as f:
            f.write(f"#!/bin/sh\necho x >> '{self.t}/calls'\nexec '{real}' \"$@\"\n")
        os.chmod(self.t + "/bin/ps", 0o755)
        os.environ["PATH"] = self.t + "/bin:" + os.environ["PATH"]
        self.assertEqual(common.cc_pid(), gp, f"the session's process, {gp}, the parent of this process's parent")
        with open(self.t + "/calls", encoding="utf-8") as f:
            self.assertEqual(len(f.read().split()), 1, "ps calls for one walk")


class HostSsh(Base):
    def test_host_ssh(self):
        # Bug caught: an ssh value that starts with - (an ssh option) given as the target, or no host file failing.
        self.assertEqual(common.host_ssh(), "", "no host file: no target")
        self.host({"ssh": "user@box.example.com"})
        self.assertEqual(common.host_ssh(), "user@box.example.com")
        self.host({"ssh": "-oProxyCommand=x"})
        self.assertEqual(common.host_ssh(), "", "an option is no host name")


class EngineAt(Base):
    def test_engine_at(self):
        # Bug caught: the main path cut at a space or a quote in the command ask sends.
        m = f"{self.t}/it's a main"
        os.makedirs(m + "/.conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        r = subprocess.run(["bash", "-c", common.engine_at(m) + ' && printf %s "$e"'], capture_output=True, text=True, check=False)
        self.assertEqual((r.returncode, r.stdout), (0, m + "/conveyor/conveyor.sh"))
        os.unlink(m + "/.conveyor/project.json")
        r = subprocess.run(["bash", "-c", common.engine_at(m) + ' && printf %s "$e"'], capture_output=True, text=True, check=False)
        self.assertNotEqual(r.returncode, 0, "a main with no pack names no engine")


class AskRun(Base):
    def test_askrun(self):
        # Bug caught: the ask's exit code lost, or its stderr mixed into the output when the caller did not ask for it.
        self.assertEqual(common.askrun("echo out; echo err >&2; exit 3"), (3, "out\n"))
        self.assertEqual(common.askrun("echo out; echo err >&2", merge=True), (0, "out\nerr\n"))

    def test_askrun_limit(self):
        # Bug caught: an ask past its limit left running (or its child holding the pipe), so the caller waited on it.
        t = time.monotonic()
        rc, _ = common.askrun("sleep 30 & sleep 30", limit=0.3)
        self.assertEqual(rc, 124)
        self.assertLess(time.monotonic() - t, 10)


class Ask(Base):
    def test_ask_seam(self):
        # Bug caught: CONVEYOR_FOREMAN_ASK not run in place of the engine, or run without the repo, main and command.
        os.environ["CONVEYOR_FOREMAN_ASK"] = 'echo "$CONVEYOR_REPO|$CONVEYOR_MAIN|$CONVEYOR_CMD"; exit 4'
        self.assertEqual(common.ask("beta", "/b", "foreman", "note", "two words"), (4, "beta|/b|foreman note two words\n"))

    def test_ask_runs_the_engine(self):
        # Bug caught: an argument with spaces or quotes split, or the record's main not given, on the way to the engine.
        m = self.main("beta")
        os.makedirs(m + "/.conveyor")
        os.makedirs(m + "/conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        with open(m + "/conveyor/conveyor.sh", "w", encoding="utf-8") as f:
            f.write('printf "%s|" "$CONVEYOR_MAIN" "$CONVEYOR_RETRYBY" "$@"\n')
        self.assertEqual(common.ask("beta", m, "retry", "it's \"x\"  y"), (0, f"{m}|foreman|retry|it's \"x\"  y|"))
        rc, _ = common.ask("beta", self.t + "/missing", "control")
        self.assertNotEqual(rc, 0, "a main that is not there: the ask fails")
        with self.assertRaises(ValueError):
            common.ask("beta", m, "card", "title", "body")

    def test_status_ask_sends_the_filed_issues(self):
        # Issue 3294. Bug caught: `foreman.sh ask <record> foreman status` sent no part of this machine's filed.txt, so
        # the status, run where the record is with no filed.txt, named each issue the Foreman filed as one it did not.
        m = self.main("beta")
        os.makedirs(m + "/.conveyor")
        os.makedirs(m + "/conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        with open(m + "/conveyor/conveyor.sh", "w", encoding="utf-8") as f:
            f.write('printf "%s|%s" "${CONVEYOR_FOREMAN_FILED-unset}" "$*"\n')
        os.makedirs(common.FD, exist_ok=True)
        common.filed_put("beta", range(1, 503))  # 502 issues: the newest 500 (3 to 502) go
        common.filed_put("other", [503])  # another record's issue is not beta's
        rc, out = common.ask("beta", m, "foreman", "status")
        # An unqualified status would hide #7 in every other project on beta's host.
        self.assertEqual((rc, out), (0, ",".join(map(str, range(3, 503))) + "|foreman status beta"))
        self.assertEqual(common.ask("beta", m, "foreman", "status", "other"), (0, "unset|foreman status other"))
        self.assertEqual(common.ask("beta", m, "control"), (0, "unset|control"), "only foreman status gets the issues")


class Lock(Base):
    def test_locked(self):
        # Bug caught: the lock not taken when the Foreman's folder is not there yet, or freed with no turn of its own.
        self.assertEqual(common.locked(lambda a: a + 1, 41), 42, "no folder yet: it is made, the lock taken")
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            self.assertEqual(f.read().split()[0], str(os.getpid()), "the free writes this process's turn")

    def test_locked_held(self):
        # Bug caught: a lock held by another (a claim) for the whole wait not waited for, so the note was written
        # while the role moved.
        os.makedirs(common.FD)
        os.environ["CONVEYOR_FOREMAN_LOCK_WAIT"] = "0.3"
        with open(common.FD + "/claim.lock", "a") as other:
            import fcntl
            fcntl.flock(other, fcntl.LOCK_EX)
            ran = []
            self.assertEqual(common.locked(ran.append, 1), 1)
            self.assertEqual(ran, [], "the function ran without the lock")

    def test_lockturn_lockfree(self):
        # Bug caught: a free that leaves the old turn or the lock's file open, or a wait that is not a number taking the lock.
        os.makedirs(common.FD)
        fd = os.open(common.FD + "/claim.lock", os.O_WRONLY | os.O_APPEND | os.O_CREAT)
        self.assertTrue(common.lockturn(fd))
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            first = f.read()
        common.lockfree(fd)
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            self.assertNotEqual(f.read(), first, "the free writes a turn of its own")
        with self.assertRaises(OSError):
            os.close(fd)
        os.environ["CONVEYOR_FOREMAN_LOCK_WAIT"] = "x"
        fd = os.open(common.FD + "/claim.lock", os.O_WRONLY | os.O_APPEND)
        self.addCleanup(os.close, fd)
        self.assertFalse(common.lockturn(fd), "a wait that is not a number takes no lock")

    def test_lockfree_no_turn(self):
        # Bug caught: a free that only writes over a turn already there, so with no claim.turn (bash lockfree's > makes
        # one) a waiter reads no new turn and gives up while the lock changes hands; and the lock's file left open.
        os.makedirs(common.FD)
        fd = os.open(common.FD + "/claim.lock", os.O_WRONLY | os.O_APPEND | os.O_CREAT)
        self.assertFalse(os.path.exists(common.FD + "/claim.turn"))
        common.lockfree(fd)
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            self.assertEqual(f.read().split()[0], str(os.getpid()), "the free makes the missing turn with its own")
        with self.assertRaises(OSError):
            os.close(fd)


class PendingPut(Base):
    def test_pending_put(self):
        # Bug caught: a wake named in another form than <UTC time>-<pid>-<x>.wake (which the waiter sorts by), or its text changed.
        self.assertTrue(common.pending_put("Alert: one\nAlert: two\n"))
        ws = os.listdir(common.PENDING)
        self.assertEqual(len(ws), 1)
        self.assertRegex(ws[0], rf"^\d{{8}}T\d{{6}}Z-{os.getpid()}-.+\.wake$")
        with open(f"{common.PENDING}/{ws[0]}", encoding="utf-8") as f:
            self.assertEqual(f.read(), "Alert: one\nAlert: two\n")

    def test_pending_put_unwritable(self):
        # Bug caught: a wake not written reported as put, so the watcher exited as if it had woken the Foreman.
        os.makedirs(common.FD)
        with open(common.PENDING, "w", encoding="utf-8") as f:
            f.write("a file where the folder goes")
        self.assertFalse(common.pending_put("x\n"))


class RecMain(Base):
    def test_recmain(self):
        # Bug caught: a record looked for among this Foreman's own records alone, or a missing host file failing.
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}, {"repo": "beta", "main": "/b"}]})
        self.assertEqual(common.recmain("beta"), "/b", "a record not of mine is found among all records")
        self.assertIsNone(common.recmain("gamma"))
        os.unlink(common.HOSTF)
        self.assertIsNone(common.recmain("beta"), "no host file: no record")


class Slugs(Base):
    def test_slug_of(self):
        # Bug caught: a local remote (a path, file://) read as a hosted repository, so a record matched another project.
        for u, want in (("git@github.com:Example/Alpha.git", "example/alpha"), ("https://github.com/example/beta/", "example/beta"),
                        ("https://github.com/example/beta.git", "example/beta"), ("/srv/git/alpha", None),
                        ("file:///srv/alpha", None), ("./alpha", None), ("~/alpha", None), ("alpha", None), ("", None),
                        ("https://github.com/ex ample/a", None)):
            self.assertEqual(common.slug_of(u), want, f"slug_of({u!r})")

    def test_record_of(self):
        # Bug caught: a record named for the repository whose main has another owner's repository of that name was taken
        # (another project), and letter case kept a match apart.
        recs = [("alpha", self.main("alpha", "https://github.com/example/alpha")),
                ("beta", self.main("beta", "https://github.com/other/beta")),
                ("gamma", self.t + "/gamma-not-here"), ("empty", "")]
        self.assertEqual(common.record_of("Example/ALPHA", recs), recs[0], "the record whose main has the repository")
        self.assertIsNone(common.record_of("example/beta", recs), "beta's main has other/beta: another project")
        self.assertEqual(common.record_of("example/gamma", recs), recs[2],
                         "a record whose main cannot be read here (no ssh host) is found by its name")
        self.assertIsNone(common.record_of("example/delta", recs), "no record of that repository or name")
        self.assertIsNone(common.record_of("example/alpha", []), "no records")


class Sections(unittest.TestCase):
    def test_sections(self):
        # Bug caught: a `###` subheading ended a section; a heading after a quote in prose, indented four spaces, in a
        # quote block or with no space after `##` was read as one; a second section of the same name was not read.
        text = ("intro\n## Cause\nc1\n### Sub\nc2\nSee \"## Notes\n    ## Design\n> ## Design\n##Design\n  ## Design  \nd1\n"
                "# Title\nt1\n## Design\nd2\n##\nz\n")
        self.assertEqual(common.sections(text),
                         [(None, ["intro"]), ("Cause", ["c1", "### Sub", "c2", "See \"## Notes", "    ## Design", "> ## Design",
                                                        "##Design"]),
                          ("Design", ["d1"]), (None, ["t1"]), ("Design", ["d2"]), (None, ["z", ""])])
        self.assertTrue(common.has_heading(text, "Design"))
        self.assertFalse(common.has_heading(text, "design"), "the title is read in its letter case")
        self.assertFalse(common.has_heading(text, "Notes"), "a heading after a quote in prose is none")
        self.assertEqual(common.sections(""), [(None, [""])], "an empty text has no section")

    def test_unfenced_why_twin(self):
        # Bug caught: the Python twin of lib/issueform.sh UNFENCED_WHY drifted from it, so check-issue and the hook named
        # a body the fence reader refuses in other words than gh_write and conveyor.sh parts.
        r = subprocess.run(["bash", "-c", '. "$1" && printf %s "$UNFENCED_WHY"', "_", f"{common.CODE}/lib/issueform.sh"],
                           capture_output=True, text=True, check=False)
        self.assertEqual((r.returncode, r.stdout), (0, common.UNFENCED_WHY), f"lib/issueform.sh UNFENCED_WHY: {r.stderr}")


if __name__ == "__main__":
    unittest.main()
