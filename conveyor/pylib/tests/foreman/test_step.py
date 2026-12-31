# SPDX-License-Identifier: Apache-2.0
"""Only a complete answer from the right Foreman conversation can reach the action reader."""
import hashlib
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import (
    actions,
    common,
    common_claim,
    common_filing,
    common_wake,
    files,
    filing,
    history,
    note,
    picker,
    run,
    step,
    terminal_filing,
)

EDIT = '{"edit":{"path":"state.md","old":"","new":"started"}}'


def event(text='{"reply":"done"}', **changes):
    return {"id": "a-1", "text": text, "finished": True, "error": False, **changes}


class Turn(unittest.TestCase):
    def setUp(self):
        self.driver = mock.Mock(model=None)
        self.driver.cli = "codex"
        self.policy = {"authenticated": True, "deny_all": True, "tools": []}
        self.driver.inspect.side_effect = lambda argv, cwd, env: {"cwd": cwd, "env": env, **self.policy}
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        roots = mock.patch.multiple(common, FD=tmp.name, MARK=tmp.name + "/session", HOSTF=tmp.name + "/host.json",
                                    CONVEYOR_MAIN=tmp.name + "/project")
        roots.start()
        self.addCleanup(roots.stop)
        env = mock.patch.dict(os.environ, XDG_STATE_HOME=tmp.name, CODEX_HOME=tmp.name, XDG_DATA_HOME=tmp.name)
        env.start()
        self.addCleanup(env.stop)
        holder = common_claim.terminal_claim("codex", "")
        holder.__enter__()
        self.addCleanup(holder.__exit__, None, None, None)
        self.driver.events = json.loads
        self.reader = mock.Mock(return_value=None)
        send = mock.patch.object(history.stop, "_run", return_value=(0, ""))
        self.send = send.start()
        self.addCleanup(send.stop)
        self.err = io.StringIO()
        patch = mock.patch("sys.stderr", self.err)
        patch.start()
        self.addCleanup(patch.stop)

    def refused(self, reason):
        self.assertIsNone(step.turn(self.driver, "prompt", self.reader, "a-1"))
        self.reader.assert_not_called()
        self.driver.argv.assert_called_once_with("a-1")
        self.assertIn(reason, self.err.getvalue())
        self.assertIn("pending", self.err.getvalue())

    def test_uncertain_answer_never_acts_or_retries(self):
        """A plausible action in progress, a second answer or a changed ID could pass a first-match reader."""
        for events in (
            [event(finished=False)], [event(), event()], [event('{"act":1} {"act":2}')], [event('{"act":1,"act":2}')],
            [event('{"read":1,"act":2}')], [event('{"shell":"echo"}')], [event(error=True)],
            [event(id="")], [event(id="a" * 129)], [event(id="bad/id")], [event(finished=1)],
            [event(finished=False), event(id="other")], [event(id="other")], [], None,
        ):
            with self.subTest(events=events), mock.patch.object(step, "_run", return_value=json.dumps(events)):
                self.driver.reset_mock()
                self.err.seek(0)
                self.err.truncate()
                self.refused("conversation" if events and events[-1]["id"] == "other" else "paused")

    def test_only_final_text_reaches_reader(self):
        """Ignoring progress must still allow a real answer and bind the repair to the first ID."""
        self.reader.side_effect = ["repair", None]
        answers = [[event(finished=False), event('{"reply":"status"}')], [event('{"reply":"done"}')]]
        with mock.patch.object(step, "_run", side_effect=list(map(json.dumps, answers))):
            self.assertEqual(step.turn(self.driver, "prompt", self.reader), "a-1")
        self.assertEqual(self.driver.argv.call_args_list, [mock.call(None), mock.call("a-1")])
        self.assertEqual(self.reader.call_args_list, [mock.call({"reply": "status"}), mock.call({"reply": "done"})])

    def test_takeover_during_reply(self):
        """A verified answer from a displaced terminal must never reach the reader or start another wake."""
        def replace(*args):
            self.assertEqual(common_claim.claim("other"), 0)
            return json.dumps([event('{"reply":"done"}')])

        with mock.patch.object(step, "_run", side_effect=replace) as run:
            self.assertIsNone(step.turn(self.driver, "prompt", self.reader))
            self.assertIsNone(step.turn(self.driver, "wake", self.reader))
        run.assert_called_once()
        self.reader.assert_not_called()

    def test_reply_needs_stop_checks(self):
        """An offline host must neither excuse a progress wake reply nor hold the corrected reply."""
        self.send.return_value = (1, "build.example.com offline")
        progress = event('{"reply":"Still running."}')
        answers = [progress, progress, event('{"reply":"Idle"}')]
        with mock.patch.object(step, "_run", side_effect=[json.dumps([a]) for a in answers]) as run:
            self.assertEqual(step.turn(self.driver, "go", self.reader, wake="Conveyor: acme: idle"), "a-1")
        self.assertEqual(self.send.call_count, 3)
        self.assertIn("A reply to a wake", run.call_args.args[-1])
        self.reader.assert_called_once_with({"reply": "Idle"})

    def test_stop_retries_profile_and_rechecks_work(self):
        """A failed send must reach the CLI, and the reply repair must not excuse a progress wake reply."""
        self.send.side_effect = [(1, "build.example.com offline"), (0, ""), (0, "")]
        reply = json.dumps([event('{"reply":{"text":"Still running."}}')])
        with mock.patch.object(step, "_run", return_value=reply) as paid:
            self.assertIsNone(step.turn(self.driver, "go", self.reader, wake="Conveyor: acme: idle"))
        self.assertIn("build.example.com offline", paid.call_args_list[1].args[-1])
        self.assertIn("build.example.com offline", self.err.getvalue())
        self.assertIn("A reply to a wake", paid.call_args_list[2].args[-1])
        self.assertNotIn("Still running", self.err.getvalue())
        self.assertEqual(self.send.call_count, 3)
        self.reader.assert_not_called()
        self.assertIn("pending", self.err.getvalue())
        self.assertFalse(Path(common.FD, "reply-mark").exists())

    def test_damaged_result_blocks_dispatch(self):
        """A result for another call must not make a pending write look safe to repeat."""
        path = common.FD + "/turns.jsonl"
        with mock.patch.object(step, "_run", return_value=json.dumps([event(EDIT)])) as run, \
                mock.patch.object(files, "edit", side_effect=OSError("lost connection")):
            with self.assertRaises(OSError):
                step.turn(self.driver, "go", self.reader)
            row = json.loads(common._read(path).splitlines()[-1])
            row.update(seq=3, kind="result", data={"call": 1, "status": "returned"})
            with open(path, "a", encoding="utf-8") as f:
                f.write(json.dumps(row) + "\n")
            with self.assertRaisesRegex(step.Pause, "turns.jsonl line 3"):
                step.turn(self.driver, "retry", self.reader)
            run.assert_called_once()

    def test_reconcile_before_retry(self):
        """A confirmed remote effect settles the original call without a second driver step."""
        with mock.patch.object(step, "_run", return_value=json.dumps([event(EDIT)])) as run, \
                mock.patch.object(files, "edit", side_effect=OSError("lost connection")):
            with self.assertRaises(OSError):
                step.turn(self.driver, "go", self.reader)
            self.reader.reconcile.return_value = True
            self.assertIsNone(step.turn(self.driver, "retry", self.reader))
            run.assert_called_once()
            rows = common._read(common.FD + "/turns.jsonl").splitlines()
            self.assertEqual(json.loads(rows[2])["data"], {"call": 2, "status": "done"})

    def test_compact_before_next_turn(self):
        """A full journal must keep the plan read and high sequence without keeping private prompts."""
        path = common.FD + "/turns.jsonl"
        subprocess.run(["git", "init", "-q", common.CONVEYOR_MAIN], check=True)
        Path(common.CONVEYOR_MAIN, "plan.md").write_text("private tool output")
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "add", "plan.md"], check=True)
        answers = [event('{"read":{"root":"project","path":"plan.md","offset":0,"length":32}}'),
                   event(json.dumps({"reply": "x" * 1500})), event(EDIT), event(), event()]
        with mock.patch.object(step, "_run", side_effect=[json.dumps([a]) for a in answers]) as run, \
                mock.patch.object(files, "edit", return_value="receipt"):
            with mock.patch.object(history, "LIMIT", 1024):
                with mock.patch.object(picker, "owner"):
                    step.turn(self.driver, "private input", self.reader, owner="Read plan.md")
                self.assertIn("private tool output", run.call_args.args[2])
                self.assertNotIn("private", common._read(path))
                step.turn(self.driver, "next", self.reader)
            rows = list(map(json.loads, common._read(path).splitlines()))
            self.assertEqual([r["seq"] for r in rows], [2, 4, 5, 6, 7, 8, 9])
            # An edit receipt cannot close the turn before a checked reply.
            self.assertEqual([r["kind"] for r in rows[-3:]], ["result", "reply", "accepted"])
            self.assertIn("plan.md", str(rows[0]))
            with mock.patch.object(history, "LIMIT", 1), self.assertRaisesRegex(step.Pause, "turns.jsonl"):
                step.turn(self.driver, "full", self.reader)
            step.turn(self.driver, "next", self.reader)
            self.assertEqual(run.call_count, 5)
            self.assertEqual(json.loads(common._read(path).splitlines()[-1])["turn"], 10)

    def test_retry_after_result(self):
        """A repeated step and a lost connection after a result must not dispatch the write again."""
        answer = json.dumps([event(EDIT)])
        with mock.patch.object(step, "_run", side_effect=[answer, answer, OSError("offline")]) as run, \
                mock.patch.object(files, "edit", return_value="receipt") as edit:
            step.turn(self.driver, "go", self.reader)
            step.turn(self.driver, "retry", self.reader)
        edit.assert_called_once_with(json.loads(EDIT)["edit"])
        self.assertEqual(run.call_count, 3)
        self.assertIn("Call 2 already returned", self.err.getvalue())

    def test_compact_interrupted_wake(self):
        """A failed wake and its plan check must survive compaction until the wake is acknowledged."""
        path = common.FD + "/turns.jsonl"
        check = {"act": {"project": "project", "verb": "check-issue", "args": ["plan-drop.md"], "rulingId": None}}
        answers = [json.dumps([event(json.dumps(check))]), OSError("offline"),
                   json.dumps([event()]), json.dumps([event()])]
        self.group()
        with mock.patch.object(step, "_run", side_effect=answers), mock.patch.object(actions, "guard"), \
                mock.patch.object(history.stop, "check_reply"), \
                mock.patch.object(common_filing, "ask", return_value=(0, "")):
            step.turn(self.driver, "wake", self.reader, wake="waiting")
            step.turn(self.driver, "retry", self.reader)
            with mock.patch.object(history, "LIMIT", os.path.getsize(path)):
                step.turn(self.driver, "wake", self.reader, wake="waiting")
                rows = list(map(json.loads, common._read(path).splitlines()))
                self.assertIn("waiting", str(rows[0]))
                self.assertIn("plan-drop", str(rows[1]))
                step.turn(self.driver, "next", self.reader)
            self.assertNotIn("waiting", common._read(path))
            self.assertIn("plan-drop", common._read(path))

    def group(self):
        Path(common.CONVEYOR_MAIN).mkdir()
        records = [{"repo": repo, "main": str(Path(common.FD, repo))} for repo in ("project", "beta", "third")]
        Path(common.HOSTF).write_text(json.dumps({"records": records, "ssh": "build.example.com",
                                                 "foreman": {"groups": [["project", "beta"]]}}))

    def test_blocked_note_lease(self):
        """An idle poll used to lose terminal notes. A late tick must not revive an expired one."""
        self.group()
        card = "c20261212T063917-project-7"
        sid = common_claim.terminal_sid
        host = Path(common.FD, "foreman-notes")
        Path(common.FD, "state").write_text(json.dumps({"card": card, "step": "blocked"}) + "\n")
        # Drive the host lease with a virtual clock. Only the shell wait tick exercises the idle renewal path.
        ask = """
        unset EPOCHSECONDS
        EPOCHSECONDS=$NOW
        ST=$CONVEYOR_FOREMAN_DIR MAIN=$CONVEYOR_MAIN STATE=$ST/state HERE=$ENGINE_DIR
        locked() { "$@"; }
        read -r _ _ holder card kind text <<< "$CONVEYOR_CMD"
        set -- "$holder" "$card"
        if [ "$card" != renew ]; then set -- "$@" "$kind" "$text"; fi
        . "$ENGINE_DIR/commands/foreman-note.sh"
        """
        with mock.patch.dict(os.environ, CONVEYOR_FOREMAN_ASK=ask, CONVEYOR_FOREMAN_DIR=common.FD,
                             XDG_CONFIG_HOME=common.FD, ENGINE_DIR=common.CODE, NOW="1000"):
            value = {"card": card, "ask": True, "text": "Which?\n" + "x" * 300}
            prompts = self.files([{"note": dict(value, ask="false")}, {"note": value}])
            self.assertIn("boolean", prompts[0])
            self.assertIn("owner's answer", prompts[1])
            row = json.loads(host.read_text().splitlines()[1])[card]
            self.assertEqual((row["ask"], row["note"]), (True, "Which? " + "x" * 293))
            subprocess.run(["bash", "-c", """
                . "$1/lib.sh" && . "$1/pollwait.sh" || exit 1
                RECS=$2
                for NOW in 1060 1120 1180 1240 1300 1360; do waittick || exit 1; done
            """, "_", common.FHERE, "project\t" + common.CONVEYOR_MAIN], check=True)
            self.assertEqual(host.read_text().splitlines()[0], sid + " 1360")
            os.environ["NOW"] = "1661"
            common_wake.renewnotes(common.mine())
            self.assertFalse(host.exists())

    def test_note_takeover(self):
        """A displaced terminal must neither overwrite a note nor renew it with the old mark."""
        self.group()
        value = {"card": "c20261212T063917-project-7", "ask": False, "text": "Checking the block"}

        def takeover(*args):
            self.assertEqual(common_claim.claim("other"), 0)
            return json.dumps([event(json.dumps({"note": value}))])

        with mock.patch.object(common, "ask", return_value=(0, "")) as put:
            self.files([{"note": value}])
            put.assert_any_call("project", common.CONVEYOR_MAIN, "foreman", "note", common_claim.terminal_sid,
                                value["card"], "--does", value["text"], limit=20, merge=True)
            with mock.patch.object(common_wake, "ask") as renew:
                renew.side_effect = lambda *a, **kw: (self.assertFalse(common_claim._free(common.FD + "/claim.lock", 0)) or 0, "")
                common_wake.renewnotes(common.mine())
                self.assertEqual([c.args[0] for c in renew.call_args_list], ["project", "beta"])
                put.reset_mock()
                with mock.patch.object(step, "_run", side_effect=takeover):
                    self.assertIsNone(step.turn(self.driver, "again", self.reader))
                put.assert_not_called()
                common_wake.renewnotes(common.mine())
                self.assertEqual(renew.call_count, 2)

    def test_claude_note_process(self):
        """A Claude session file cannot impersonate a terminal or renew after a different session resumes."""
        self.group()
        pid = str(os.getpid())
        session = Path(common.FD, "sessions", pid + ".json")
        session.parent.mkdir()
        args = ["c20261212T063917-project-7", "Checking"]
        with mock.patch.dict(os.environ, CLAUDE_CONFIG_DIR=common.FD), mock.patch.object(common, "init"), \
                mock.patch.object(common, "cc_pid", return_value=pid), mock.patch.object(common, "ask", return_value=(0, "")), \
                mock.patch.object(common_wake, "ask", return_value=(0, "")) as renew:
            session.write_text(json.dumps({"sessionId": common_claim.terminal_sid}))
            self.assertEqual(note.main(args), 1)
            self.assertEqual(common_claim.claim("claude"), 0)
            session.write_text('{"sessionId":"claude"}')
            self.assertEqual(note.main(args), 0)
            common_wake.renewnotes(common.mine())
            self.assertEqual(renew.call_count, 2)
            session.write_text('{"sessionId":"other"}')
            common_wake.renewnotes(common.mine())
            self.assertEqual(renew.call_count, 2)

    def open_plan(self, name="work.md"):
        self.group()
        root = Path(common.CONVEYOR_MAIN)
        subprocess.run(["git", "init", "-q", root], check=True)
        # Bug caught (release 1.60.0): remote-SSH local_checkout() skips records[].main and requires
        # .conveyor/project.json plus a canonical owner/repo remote, so a bare git init fails read_evidence().
        (root / ".conveyor").mkdir()
        (root / ".conveyor" / "project.json").write_text("{}")
        subprocess.run(["git", "-C", root, "remote", "add", "origin", "https://example.com/org/project.git"], check=True)
        plan = root / name
        plan.parent.mkdir(exist_ok=True)
        plan.write_text("## Done when\n- First\n## Done when\n- Second")
        turn = history.History(common.marked())
        with mock.patch.object(picker, "owner"):
            turn._open_turn(f"Read plan {name} view.html", None)

        self.read_evidence(turn, plan)
        return turn, plan

    def read_evidence(self, turn, path):
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "add", "--", path], check=True)
        request = {"root": "project", "path": str(path.relative_to(common.CONVEYOR_MAIN)), "offset": 0, "length": 1}
        self.assertIn("evidence", json.loads(turn.dispatch(self.reader, {"read": request})))

    def restart(self, turn):
        turn._put("accepted", {})
        turn._compact()
        fresh = history.History(common.marked())
        self.assertEqual(fresh.begin(self.reader, None, None), 0)
        return fresh

    def test_incomplete_plan_read(self):
        """An incomplete read blocks plan filing but must not block an unrelated card."""
        self.group()
        turn = history.History(common.marked())
        turn._open_turn(None, None)
        turn._put("read", {"text": "unavailable"})
        turn = self.restart(turn)
        card = {"project": "project", "verb": "card", "args": ["Title", "Feature"], "rulingId": None}
        with self.assertRaisesRegex(step.Pause, "Incomplete read history"):
            turn.dispatch(self.reader, {"act": dict(card, verb="planissues", args=["work.md", *card["args"]])})
        with mock.patch.object(actions, "guard"), mock.patch.object(picker, "open_question", return_value="ready"):
            self.assertEqual(turn.dispatch(self.reader, {"act": card}), "ready")

    def test_plan_arguments(self):
        """An extra issue or an invalid prefix could bypass the host's plan coverage check."""
        pairs = ["Title", "Body"] * 40
        plan = {"project": "project", "verb": "planissues", "args": ["work.md", *pairs], "rulingId": None}
        self.assertTrue(actions.valid(plan))
        for rest in (pairs + ["Extra", "Body"], ["--filed", "1,1", *pairs], ["--filed", "1", *pairs[:2]],
                     ["--check", "--filed", "1", *pairs], ["--mockup", "-", *pairs], ["--check"]):
            self.assertFalse(actions.valid(dict(plan, args=["work.md", *rest])), rest[:3])

    def test_plan_drop(self):
        """A nested plan needs a valid drop ruling. A separate card stays independent if the ruling is void."""
        with mock.patch.object(history.time, "time", return_value=100):
            name = "docs/work.md"
            turn, _ = self.open_plan(name)
        rid = str(turn.seq)
        drop = {"project": "project", "verb": "plan-drop", "args": [name], "rulingId": rid}
        card = dict(drop, verb="card", args=["Title", "Feature"], rulingId=None)
        row = {"id": rid, "session": turn.mark, "source": "ask", "question": "Drop work.md?",
               "answer": "Drop", "utc": "1970-01-01T00:01:41Z"}
        log = Path(common.FD, "rulings.jsonl")
        with mock.patch.object(actions, "guard"), mock.patch.object(picker, "open_question", return_value="ready"):
            for change in ({"void": True}, {"session": "other"}, {"question": "Drop next.md?"},
                           {"utc": "1970-01-01T00:01:40Z"}):
                log.write_text(json.dumps(row | change))
                with self.assertRaisesRegex(step.Pause, "Drop"):
                    turn.dispatch(self.reader, {"act": drop})
            log.write_text(json.dumps(row))
            self.assertIn("Exit 0", turn.dispatch(self.reader, {"act": drop}))
            turn = self.restart(turn)
            log.write_text(json.dumps(dict(row, void=True)))
            self.assertEqual(turn.dispatch(self.reader, {"act": card}), "ready")

    def test_mockup_limit(self):
        """A changed or ambiguous storage limit must not let the terminal offer an oversized upload."""
        turn, plan = self.open_plan()
        html = plan.with_name("view.html")
        html.write_bytes(b"<html>")
        self.read_evidence(turn, html)
        act = {"project": "project", "verb": "mockup", "args": [1, html.name], "rulingId": None}
        limit_file = Path(common.FD, "lib", "mockup-max.json")
        limit_file.parent.mkdir()
        with mock.patch.object(common, "CODE", common.FD), mock.patch.object(actions, "guard"), \
                mock.patch.object(picker, "open_question", return_value="ready"):
            cases = ((None, "Cannot read mockup limit"), ('{"bytes": 4}', "4 byte limit"),
                     ('{"bytes": 6, "extra": 1}', "positive integer"), ('{"bytes": true}', "positive integer"),
                     ('{"bytes": 6.5}', "positive integer"), ('{"bytes": 0}', "positive integer"),
                     ('{bad}', "Cannot read mockup limit"))
            for source, reason in cases:
                if source is not None:
                    limit_file.write_text(source)
                with self.assertRaisesRegex(step.Pause, reason):
                    turn.dispatch(self.reader, {"act": act})
            limit_file.write_text('{"bytes": 6}')
            self.assertEqual(turn.dispatch(self.reader, {"act": act}), "ready")

    def test_plan_resume(self):
        """Resuming a plan must keep mockup coverage and reject changes to the approved bodies."""
        turn, plan = self.open_plan()
        html = plan.with_name("view.html")
        html.write_bytes(b"x" * 102401)
        self.read_evidence(turn, html)
        html.write_text("<html>Small</html>")
        self.read_evidence(turn, html)
        body = "Benefit: Both changes land.\n## Done when\n- First\n- Second"
        pairs = ["One", body, "Two", body]
        # Missing --umbrella in the option scan hides both --check and --filed.
        base = [plan.name, "--mockup", html.name, "--umbrella"]
        filing = {"project": "project", "verb": "planissues", "args": base + pairs, "rulingId": None}
        link = "https://github.com/example/project/issues/"
        digest = hashlib.sha256(plan.read_bytes()).hexdigest()[:12]
        results = iter([(0, "checked"), (1, link + "7\n"), (0, f"{link}8\nPlan filed: {plan} {digest}\n")])

        def host(cmd, limit, **kwargs):
            self.assertEqual(Path(kwargs["infile"]).read_bytes(), html.read_bytes())
            self.assertIn("--mockup -", cmd)
            return next(results)

        with mock.patch.object(actions, "guard"), mock.patch.object(common, "askrun", side_effect=host) as ask, \
                mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.object(run, "MAIN", str(plan.parent)), mock.patch.object(picker, "_input", return_value=(["Approve"], "")), \
                mock.patch.dict(os.environ, CONVEYOR_LEDGER=common.FD + "/decisions.jsonl", XDG_CONFIG_HOME=common.FD,
                                XDG_DATA_HOME=common.FD, CONVEYOR_FOREMAN_ASK=""):
            turn = self.restart(turn)
            with self.assertRaisesRegex(step.Pause, "--mockup"):
                turn.dispatch(self.reader, {"act": dict(filing, args=[plan.name, *pairs])})
            self.assertIn("checked", turn.dispatch(self.reader, {"act": dict(filing, args=base + ["--check"] + pairs)}))
            turn.dispatch(self.reader, {"act": filing})
            pick = json.loads(picker.answer(turn, turn.active[-1]))["pick"]
            approved = dict(filing, rulingId=pick["rulingId"])
            self.assertIn(link + "7", turn.dispatch(self.reader, {"act": approved}))
            turn = self.restart(turn)
            rest = base + ["--filed", "7"] + pairs
            resume = dict(approved, args=rest)
            with self.assertRaises(step.Pause):
                turn.dispatch(self.reader, {"act": dict(resume, args=rest[:-1] + ["changed"])})
            self.assertIn("Exit 0", turn.dispatch(self.reader, {"act": resume}))
            self.assertIn("--umbrella --filed 7 One", ask.call_args.args[0])

    def test_filing_guard_timeout(self):
        """A guard timeout must leave no request for recovery to mistake for a launched issue."""
        self.group()
        turn = history.History(common.marked())
        turn._open_turn(None, None)
        item = {"kind": "issue", "title": "Show errors", "body": "Check the display"}
        act = {"project": "project", "verb": "file", "args": [item], "rulingId": "approved"}
        before = Path(turn.path).read_bytes()
        with mock.patch.object(actions, "approved", return_value=True), \
                mock.patch.object(common, "repo_slug", return_value="example/project"), \
                mock.patch.object(picker, "_call", side_effect=subprocess.TimeoutExpired("guard", 1)), \
                self.assertRaisesRegex(step.Pause, "shell guard"):
            step._respond(turn, self.reader, {"act": act}, None, None)
        self.assertEqual(Path(turn.path).read_bytes(), before)
        self.assertFalse(terminal_filing._body({"mark": turn.mark, "seq": 2}).exists())

    def test_failed_filing(self):
        """A failure after the link must adopt it without undoing a release or ending a parallel filing."""
        self.group()
        subprocess.run(["git", "init", "-q", common.CONVEYOR_MAIN], check=True)
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "remote", "add", "origin",
                        "https://github.com/example/project"], check=True)
        folder = Path(common.FD, "filing")
        folder.mkdir()
        parallel = f"other\t{common.FD}\t2\t{common.filing_now()}\n"
        (folder / "in").write_text(parallel)
        (folder / "kept-2").write_text("earlier\nproject\n")
        body = "Benefit: See the error.\n## Cause\nThe display skips the error check.\n## Done when\n- An error appears."
        item = {"kind": "issue", "title": "Show errors", "body": body, "labels": ["bug", "area:server"]}
        act = {"project": "project", "verb": "file", "args": [item], "rulingId": "approved"}
        link = "https://github.com/example/project/issues/"
        launched = []
        controls = []

        def control(_, main, *args, **kw):
            controls.append(args)
            return 0, '{"start":"queue","held":[7],"startSeen":[6,7]}'

        def transfer(timeout):
            self.assertTrue(common_claim._free(common.FD + "/claim.lock", 0))
            self.assertTrue(common.locked(common_claim._remark, "other"))
            self.assertFalse(turn.current())
            return (link + "7").encode(), (link + "6").encode()

        def launch(argv, *_):
            self.assertEqual(argv[:5], ["gh", "issue", "create", "-R", "example/project"])
            self.assertFalse(common_claim._free(common.FD + "/claim.lock", 0))
            self.assertEqual(controls, [("control",), ("control", "filing", "on"), ("control", "start", "held")])
            self.assertIn(f"{turn.mark}\t{common.FD}\t{turn.seq}\t", (folder / "in").read_text())
            path = Path(argv[argv.index("--body-file") + 1])
            self.assertEqual(path.read_text(), body)
            self.assertFalse(path.stat().st_mode & 0o077)
            launched.append(path)
            child = mock.MagicMock(returncode=1)
            child.communicate.side_effect = transfer
            return child

        turn = history.History(common.marked())
        turn._open_turn(None, None)
        with mock.patch.object(actions, "approved", return_value=True), mock.patch.object(actions, "guard"), \
                mock.patch.object(common, "_start", side_effect=launch), mock.patch.object(common_filing, "ask", control), \
                mock.patch.object(filing, "ask", control), mock.patch.object(filing.plugin_issue, "refusal", return_value=("", "")):
            output = step._respond(turn, self.reader, {"act": act}, None, None)
            self.assertIn("Held in Conveyor (project: 7)", output)
            self.assertIn("released already (project: 6)", output)
            self.assertIn(("control", "adopt", "6", "7"), controls)
            self.assertEqual((folder / "in").read_text(), parallel)
            self.assertTrue((folder / "kept-2").exists())
            self.assertEqual((folder / "held").read_text(), "project\n")
            self.assertEqual(turn.active[-1]["data"], {"call": 2, "exit": 1, "error": "command failed",
                                                       "refs": [link + "7", link + "6"]})
            self.assertTrue(common.locked(common_claim._remark, turn.mark))
            self.assertEqual(history.History(turn.mark).begin(self.reader, "retry", None), 1)
            self.assertIn("already returned", self.err.getvalue())
            self.assertEqual(len(launched), 1)
            self.assertFalse(launched[0].exists())

    def test_interrupted_filing(self):
        """A new holder must settle the dead terminal's ID without launching another create."""
        turn = history.History(common.marked())
        turn._open_turn(None, None)
        item = {"kind": "issue", "title": "Show errors", "body": "Check the display"}
        act = {"project": "project", "verb": "file", "args": [item], "rulingId": "approved"}
        call = turn._put("request", actions.receipt(act, target="example/project"))
        folder = Path(common.FD, "filing")
        folder.mkdir()
        entry = f"{turn.mark}\t{common.FD}\t2\t{common.filing_now()}\n"
        (folder / "in").write_text(entry)
        path = terminal_filing._body(call)
        path.touch(exist_ok=False)
        self.addCleanup(path.unlink, missing_ok=True)
        with mock.patch.object(common_claim, "terminal_sid", "fm-codex-" + "a" * 32), \
                mock.patch.object(common, "holds", return_value=True), mock.patch.object(common, "_start") as launch, \
                mock.patch.object(common, "terminal_live", return_value=False), \
                mock.patch.object(common, "records", return_value=[]), mock.patch("sys.stdout", io.StringIO()):
            self.assertEqual(history.History(common_claim.terminal_sid).begin(self.reader, "retry", None), 1)
            self.assertIn("/settle 2", self.err.getvalue())
            self.assertEqual((folder / "in").read_text(), entry)
            fresh = history.History(common_claim.terminal_sid)
            self.assertEqual(fresh.begin(self.reader, "/settle 2 done", None), 1)
            launch.assert_not_called()
        self.assertFalse(path.exists())
        self.assertEqual((folder / "in").read_text(), "")
        self.assertIsNone(fresh.pending)

    def test_file_kinds(self):
        """A test file or version must reach its own held helper and cannot supply extra flags."""
        item = {"kind": "card", "title": "Show errors",
                "body": "Guards: Errors.\n## Cause\nThe display skips the error check.\n## Done when\n- An error appears."}
        proposal = {"act": {"project": "project"}, "main": common.CONVEYOR_MAIN}
        for draft, argv in ((item, ["card"]), (dict(item, kind="testissue", parent="test.py"), ["testissue", "test.py"]),
                            (dict(item, kind="release-fix", version="1.0"), ["card", "--release", "1.0"])):
            self.assertTrue(terminal_filing.valid(draft))
            self.assertEqual(terminal_filing.prepare(proposal, draft), [*argv, item["title"], item["body"]])
            self.assertFalse(terminal_filing.valid(dict(draft, labels=["bug"])))
        with self.assertRaisesRegex(step.Pause, "Cause"):
            terminal_filing.prepare(proposal, dict(item, kind="testissue", parent="test.py", body="Fix"))

    def test_standing_retry(self):
        """A review retry needs its own project's live permission and a receipt even with auto off, a split part's too."""
        self.group()
        card, part, other = (f"c20260101T00000{n}-beta-{i}" for n, i in ((0, 7), (1, 0), (2, 0)))
        block = {"card": card, "issue": 7, "reason": "the fix for [P2] wrong count did not hold after 2 rounds"}
        parts = [dict(block, card=c, issue=0, name="Split part of #7", reviewRetried=False) for c in (part, other)]
        acts = [{"project": "beta", "verb": "retry", "args": [target], "rulingId": None} for target in (7, part)]
        line = "Done without asking (review-retry): retried #7; logged as example."
        with mock.patch.object(actions, "guard"), mock.patch.object(history.stop, "check_reply"), \
                mock.patch.object(common, "askrun", side_effect=[
                    (0, json.dumps({"blocked": [block, *parts]})), (0, "- review-retry: once"),
                    (0, '["password"]'), (0, "retried"), (0, line)] * 2) as ask, mock.patch("sys.stdout", io.StringIO()) as out:
            self.files([{"act": act} for act in acts])
        self.assertEqual(out.getvalue().count(line), 2)
        rows = list(map(json.loads, common._read(common.FD + "/turns.jsonl").splitlines()))
        self.assertNotIn("ask", [row["kind"] for row in rows])
        requests = [row["data"] for row in rows if row["kind"] == "request"]
        self.assertEqual([(r["standing"], r["act"]) for r in requests], [("review-retry", act) for act in acts])
        history.History(common.marked())._load()
        commands = [call.args[0] for call in ask.call_args_list]
        for n, c, target, did in ((3, card, "7", f"#7: its card {card}"), (8, part, part, rf"Split part of #7 \(card {part}\): it")):
            self.assertRegex(commands[n], rf"(?s)CONVEYOR_REVIEWRETRY={c}\b.* retry {target}\b")
            self.assertRegex(commands[n + 1], rf"(?s)CONVEYOR_REVIEWRETRY={c}\b.*auto act review-retry 'retried {did} was blocked by its review'")
        self.assertTrue(all(call.kwargs["host"] == "build.example.com" for call in ask.call_args_list))

    def test_retry_by_card(self):
        """A card ID must not bypass another block of the issue or a failed reservation lookup."""
        self.group()
        card = "c20260101T000000-project-7"
        block = {"card": card, "issue": 7, "reason": "the fix for [P2] missing row did not hold after 1 round"}
        act = {"project": "project", "verb": "retry", "args": [card], "rulingId": None}
        one = json.dumps({"blocked": [block]})
        two = json.dumps({"blocked": [block, dict(block, reason="password")]})
        standing = (0, "- review-retry: once")
        with mock.patch.object(actions, "guard"), mock.patch.object(history.stop, "check_reply"), \
                mock.patch.object(picker, "open_question", return_value="waiting") as question, \
                mock.patch.object(common, "askrun", side_effect=[
                    (0, two), (0, one), standing, (1, "[]"), (0, one), standing, (0, "[]"),
                    (0, "retried"), (1, "log unavailable")]) as ask, mock.patch("sys.stdout", io.StringIO()) as out:
            self.files([{"act": act}] * 3)
        self.assertEqual(question.call_count, 2)
        for call in question.call_args_list:
            self.assertEqual([o["label"] for o in call.args[1]["options"]], ["Approve", "Decline"])
        self.assertIn("retry 7", ask.call_args_list[-2].args[0])
        self.assertIn("was retried but the act was not logged", out.getvalue())

    def test_checked_actions(self):
        """Local guards must let status and one approved retry reach a checkout that exists only over ssh."""
        self.group()
        self.assertFalse(Path(common.FD, "beta").exists())
        subprocess.run(["git", "init", "-q", common.CONVEYOR_MAIN], check=True)
        status = {"project": "project", "verb": "status", "args": [], "rulingId": None}
        retry = dict(status, project="beta", verb="retry", args=[7])
        requests = iter([status, dict(status, project="beta"), retry, "approved", "again", None])

        def answer(*_):
            action = next(requests)
            if not action:
                return json.dumps([event()])
            if isinstance(action, str):
                action = dict(retry, rulingId=json.loads(Path(common.FD, "rulings.jsonl").read_text())["id"])
            return json.dumps([event(json.dumps({"act": action}))])

        card = "c20260101T000000-beta-7"
        link = "https://github.com/example/beta/issues/7"
        with mock.patch.dict(os.environ, XDG_CONFIG_HOME=common.FD, XDG_DATA_HOME=common.FD,
                             CONVEYOR_LEDGER=common.FD + "/decisions.jsonl", CONVEYOR_HOOK_FIRE_LOG=common.FD + "/fires"), \
                mock.patch.object(step, "_run", side_effect=answer) as paid, mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN), \
                mock.patch.object(picker, "_input", return_value=(["Approve"], "")), \
                mock.patch.object(history.stop, "check_reply"), \
                mock.patch.object(picker, "_call", wraps=picker._call) as guards, \
                mock.patch.object(common, "askrun", side_effect=[(0, ""), (0, ""), (1, ""), (0, "界" * 12000 + " " + link + " " + card)]) as ask:
            self.assertEqual(step.turn(self.driver, "go", self.reader), "a-1", self.err.getvalue())
        self.assertEqual([c.args[0].split('bash "$e" ')[1] for c in ask.call_args_list],
                         ["foreman status project", "foreman status beta", "health", "retry 7"])
        self.assertIn("CONVEYOR_MAIN=" + common.FD + "/beta ", ask.call_args.args[0])
        self.assertEqual(ask.call_args.args[1], 45)
        self.assertEqual(ask.call_args.kwargs["host"], "build.example.com")
        self.assertEqual([c.kwargs["timeout"] for c in guards.call_args_list if "timeout" in c.kwargs],
                         [30, 30, 30, 120, 60] * 3)
        self.assertNotIn(link, paid.call_args_list[-2].args[2])
        self.assertIn(link, paid.call_args.args[2])
        rows = list(map(json.loads, Path(common.FD, "turns.jsonl").read_text().splitlines()))
        self.assertEqual(rows[-3]["data"]["refs"], [link, card])
        self.assertEqual(rows[-3]["data"]["call"], rows[-4]["seq"])
        saved = history.History(common.marked())
        saved._load()
        self.assertEqual(saved.last, rows[-1])

    def test_wrong_approval(self):
        """Neither a typed option name nor a selection for a neighboring record authorizes a release."""
        self.group()
        subprocess.run(["git", "init", "-q", common.CONVEYOR_MAIN], check=True)
        proposal = {"project": "project", "verb": "release", "args": [7], "rulingId": None}

        def answer(_, __, prompt):
            act = proposal
            if '"pick":' in prompt:
                pick = json.loads(prompt.splitlines()[-1])["pick"]
                act = dict(proposal, project=target, rulingId=pick["rulingId"])
            return json.dumps([event(json.dumps({"act": act}))])

        with mock.patch.dict(os.environ, XDG_CONFIG_HOME=common.FD, CONVEYOR_LEDGER=common.FD + "/decisions.jsonl",
                             CONVEYOR_HOOK_FIRE_LOG=common.FD + "/fires"), mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN), \
                mock.patch.object(step, "_run", side_effect=answer), mock.patch.object(common_filing, "ask") as ask:
            for target, choice in (("project", ([], "Approve")), ("beta", (["Approve"], ""))):
                with mock.patch.object(picker, "_input", return_value=choice), self.assertRaisesRegex(step.Pause, "Select Approve"):
                    step.turn(self.driver, "go", self.reader)
                proposal = dict(proposal, args=[8])
            ask.assert_not_called()

    def test_hold_authority(self):
        """An owner hold cannot lift a hold or survive a guard crash and reach the engine."""
        self.group()
        subprocess.run(["git", "init", "-q", common.CONVEYOR_MAIN], check=True)
        with mock.patch.dict(os.environ, XDG_CONFIG_HOME=common.FD, CONVEYOR_HOOK_FIRE_LOG=common.FD + "/fires"), \
                mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN), mock.patch.object(common_filing, "ask") as ask:
            turn = history.History(common.marked())
            self.assertEqual(turn.begin(self.reader, "hold project 7", None), 0)
            order = {"project": "project", "verb": "hold", "args": [7], "rulingId": turn.prompt_id}
            with self.assertRaisesRegex(step.Pause, "Select Approve"):
                turn.dispatch(self.reader, {"act": dict(order, verb="release")})
            with mock.patch.object(picker, "_call", side_effect=OSError("crash")), self.assertRaisesRegex(step.Pause, "guard"):
                turn.dispatch(self.reader, {"act": order})
            ask.assert_not_called()

    def test_inspection(self):
        """Pack inspection cannot commit, and an invalid SSH target cannot route an action locally."""
        self.group()
        act = {"project": "project", "verb": "pack-commit", "args": [], "rulingId": None}
        with mock.patch.object(actions, "guard"), mock.patch.object(history.stop, "check_reply"), \
                mock.patch.object(common_filing, "ask", return_value=(0, "inspection")) as ask:
            prompts = self.files([{"act": act}, {"act": dict(act, verb="diag", args=[7])},
                                  {"act": dict(act, verb="pitfalls")}, {"act": dict(act, verb="procedures", args=["Filing a plan"])}])
            self.assertIn("## Filing a plan", prompts[-1])
            self.assertEqual([c.args[2:] for c in ask.call_args_list], [("setup", "pack-commit"), ("diag", "7"), ("pitfalls",)])
            host = Path(common.HOSTF)
            host.write_text(json.dumps(dict(json.loads(host.read_text()), ssh="-o")))
            with self.assertRaisesRegex(ValueError, "ssh"):
                self.files([{"act": act}])
            self.assertEqual(ask.call_count, 3)

    def test_rejected_actions(self):
        """Shell input, stale authority, foreign records and broken guards must never reach ask."""
        self.group()
        status = {"project": "project", "verb": "status", "args": [], "rulingId": None}
        with mock.patch.object(common_filing, "ask") as ask:
            for value in ("retry 7", dict(status, project="third"), dict(status, cwd="/tmp"),
                          dict(status, verb="retry", args=["7; echo"]), dict(status, verb="sh", args=["echo"]),
                          dict(status, verb="retry", args=[7], rulingId="old"), dict(status, verb="hold", args=[True]),
                          dict(status, verb="diag", args=["c20260101T000000-beta-7"])):
                with self.subTest(value=value), self.assertRaises(step.Pause):
                    self.files([{"act": value}])
            for output in (step.Pause("crash"), '{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{"command":"sh"}}}'):
                with mock.patch.object(picker, "_call", side_effect=[output]), self.assertRaises(step.Pause):
                    self.files([{"act": status}])
            ask.assert_not_called()

    def files(self, requests, owner="Read src/file.py"):
        answers = [json.dumps([event(json.dumps(req))]) for req in [*requests, {"reply": "done"}]]
        with mock.patch.object(step, "_run", side_effect=answers) as paid, mock.patch.object(picker, "owner"), \
                mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN):
            self.assertEqual(step.turn(self.driver, owner, self.reader, owner=owner), "a-1", self.err.getvalue())
        self.reader.assert_called_once_with({"reply": "done"})
        return [call.args[2] for call in paid.call_args_list[1:]]

    def test_evidence_swap(self):
        """A tracked path swapped for a symlink after the index check must not expose its target."""
        root = Path(common.CONVEYOR_MAIN)
        src = root / "src"
        src.mkdir(parents=True)
        (src / "file.py").write_text("0123456789")
        subprocess.run(["git", "init", "-q", root], check=True)
        subprocess.run(["git", "-C", root, "add", "src/file.py"], check=True)
        Path(common.FD, "file.py").write_text("xxleak")
        read = {"root": "project", "path": "src/file.py", "offset": 2, "length": 4}
        real = subprocess.run
        checks = 0

        def swap(*args, **kw):
            nonlocal checks
            result = real(*args, **kw)
            if "ls-files" in args[0]:
                checks += 1
                if checks == 2:
                    src.rename(root / "saved")
                    src.symlink_to(common.FD)
            return result

        with mock.patch.object(subprocess, "run", side_effect=swap):
            good, big, other, bad = self.files([{"read": r} for r in (
                read, dict(read, length=65537), dict(read, root="other"), read)])
        self.assertIn('"2345"', good)
        self.assertIn("byte range", big)
        self.assertIn("Cannot read", other)
        self.assertIn("Cannot read", bad)
        rows = list(map(json.loads, common._read(common.FD + "/turns.jsonl").splitlines()))
        opened, = [r["data"] for r in rows if r["kind"] == "read"]
        self.assertGreater(opened.pop("utc"), 0)
        self.assertEqual(opened, {"root": "project", "path": "src/file.py", "size": 10})

    def test_tracked_board_source(self):
        """The CLI directory filter must not hide tracked Board source or expose untracked plans."""
        root = Path(common.CONVEYOR_MAIN)
        path = ".claude/dashboard/parts/plan-page.js"
        plan = ".claude/plan.md"
        (root / path).parent.mkdir(parents=True)
        (root / path).write_text("Board source")
        (root / plan).write_text("private plan")
        subprocess.run(["git", "init", "-q", root], check=True)
        subprocess.run(["git", "-C", root, "add", "--", path], check=True)
        with mock.patch.object(common, "mine", return_value=[("conveyor-belt", str(root))]):
            source, private = self.files([
                {"read": {"root": "conveyor-belt", "path": p, "offset": 0, "length": 4096}}
                for p in (path, plan)], f"Read {path} and plan {plan}")
        self.assertIn("Board source", source)
        self.assertNotIn("private plan", private)

    def test_project_evidence(self):
        """Unnamed tracked files allow a full read, but naming an untracked plan cannot grant access."""
        root = Path(common.CONVEYOR_MAIN)
        paths = ["conveyor/foreman/foreman.sh", ".github/workflows/check build.yml", ".codex/config.toml",
                 ".env", ".ssh/config", "private.key"]
        for path in paths:
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).write_text("tracked evidence")
        (root / paths[0]).write_text("x" * 65536)
        subprocess.run(["git", "init", "-q", root], check=True)
        subprocess.run(["git", "-C", root, "add", "--", *paths], check=True)
        outside = Path(common.FD, "plan.md")
        outside.write_text("outside")
        (root / "plan.md").write_text("untracked")
        paths.extend([".git/config", "plan.md", str(outside)])
        owner = f"Read the owner's plan plan.md and {outside}"
        with mock.patch.object(step.client, "scratch_root", return_value=common.FD):
            script, workflow, *denied = self.files([
                {"read": {"root": "project", "path": p, "offset": 0, "length": 65536}} for p in paths], owner)
        self.assertIn("x" * 65536, script)
        self.assertIn("tracked evidence", workflow)
        for path, prompt in zip(paths[2:], denied, strict=True):
            self.assertRegex(prompt, "byte range|Cannot read", path)

    def test_attachment(self):
        """A driver without attachments must not claim to have inspected an image."""
        root = Path(common.CONVEYOR_MAIN)
        subprocess.run(["git", "init", "-q", root], check=True)
        image = root / "screen.png"
        image.write_bytes(b"\x89PNG\r\n\x1a\n")
        subprocess.run(["git", "-C", root, "add", image], check=True)
        request = {"read": {"root": "project", "path": image.name, "offset": 0, "length": 100}}
        self.driver.attach = None
        unsupported, = self.files([request], "Read screen.png")
        self.assertIn("not inspected", unsupported)

    def test_note_edits(self):
        """Stale text, a checkout alias and a false citation cannot change a note or the source."""
        root = Path(common.CONVEYOR_MAIN)
        root.mkdir()
        source = root / "state.md"
        source.write_text("original")
        folder = Path(common.FD)
        (folder / "state.md").write_text("original")
        (folder / "rules.md").symlink_to(source)
        row = {"id": "example", "source": "prompt", "answer": "Ask first"}
        (folder / "rulings.jsonl").write_text(json.dumps(row))
        edits = [("state.md", "original", "updated note"), ("state.md", "original", "stale"),
                 ("rules.md", "original", "Ask first ruling:example"), ("../project/state.md", "original", "bad"),
                 ("owner-way.md", "", "Ask first ruling:missing"), ("owner-way.md", "", "Approve ruling:example"),
                 ("owner-way.md", "", "Ask first ruling:example"), ("await-project.txt", "", "42"),
                 ("await-project.txt", "", "-42"), ("await-project.txt", "", "1\n2")]
        with mock.patch.object(picker, "_call", wraps=picker._call) as guards:
            prompts = self.files([{"edit": {"path": p, "old": o, "new": n}} for p, o, n in edits])
        self.assertEqual([c.args[0] for c in guards.call_args_list[:2]],
                         ["conveyor/guards/dependency-addition-guard.sh", "conveyor/guards/ruling-cite-gate.sh"])
        self.assertIn("exactly once", prompts[1])
        self.assertIn("only the file name", prompts[3])
        self.assertEqual((folder / "state.md").read_text(), "updated note")
        self.assertTrue((folder / "rules.md").is_symlink())
        self.assertEqual(source.read_text(), "original")
        self.assertEqual((folder / "owner-way.md").read_text(), "Ask first ruling:example")
        self.assertEqual((folder / "await-project.txt").read_text(), "42\n-42\n")
        self.assertNotIn("updated note", (folder / "turns.jsonl").read_text())

    def test_void_ruling_cannot_delete_rule(self):
        folder = Path(common.FD)
        note = folder / "rules.md"
        note.write_text("A ruling:A")
        (folder / "rulings.jsonl").write_text(json.dumps({"id": "A", "source": "prompt", "answer": "A", "void": True}))
        self.files([{"edit": {"path": "rules.md", "old": "A ruling:A", "new": ""}}])
        self.assertEqual(note.read_text(), "A ruling:A")

    def test_neighbor_ruling(self):
        """A fresh ruling needs no special question, but a neighboring citation cannot replace a rule."""
        folder = Path(common.FD)
        rows = [{"id": key, "source": "prompt", "answer": key} for key in "AB"]
        rows.append({"id": "C", "source": "ask", "answer": "C",
                     "question": "Which option?"})
        (folder / "rulings.jsonl").write_text("\n".join(map(json.dumps, rows)))
        a, b, c = [f"{key} ruling:{key}\n" for key in "ABC"]
        (folder / "rules.md").write_text(a + b)
        (folder / "owner-way.md").write_text(a + b)
        requests = [{"edit": {"path": path, "old": old, "new": new}} for path, old, new in (
            ("owner-way.md", a, b), ("rules.md", a + b, b + b),
            ("owner-way.md", a, ""), ("rules.md", a, c), ("rules.md", b, ""))]
        prompts = self.files(requests)
        for prompt in prompts[:2]:
            self.assertIn("Cannot edit", prompt)
        self.assertEqual((folder / "rules.md").read_text(), c)
        self.assertEqual((folder / "owner-way.md").read_text(), b)

    def test_missing_answer(self):
        """An incomplete ruling must not authorize a rule by converting a missing answer to text."""
        folder = Path(common.FD)
        (folder / "rulings.jsonl").write_text(json.dumps({"id": "example", "source": "ask"}))
        self.files([{"edit": {"path": "rules.md", "old": "", "new": "- None ruling:example"}}])
        self.assertFalse((folder / "rules.md").exists())

    def test_partial_citation(self):
        """Changing only the end of a ruling ID must not slip a fabricated citation into state."""
        note = Path(common.FD, "state.md")
        note.write_text("Keep ruling:example")
        Path(common.FD, "rulings.jsonl").write_text(json.dumps({"id": "example", "source": "prompt", "answer": "Keep"}))
        self.files([{"edit": {"path": "state.md", "old": "example", "new": "invented"}}])
        self.assertEqual(note.read_text(), "Keep ruling:example")

    def test_procedure_and_control(self):
        """A procedure read stops at the next heading and manual paths cannot climb to controls."""
        requests = [{"read": {"root": root, "path": path, "offset": 0, "length": 32768}} for root, path in (
            ("procedures", "Filing an issue"), ("manual", "docs/../README.md"), ("D", "settings.json"))]
        section, climb, control = self.files(requests)
        self.assertIn("## Filing an issue", section)
        self.assertNotIn("## A mockup issue", section)
        self.assertIn("byte range", climb)
        self.assertIn("byte range", control)

    def test_unsafe_write_never_logged(self):
        """A credential inside a proposed edit must not enter the log even on refusal."""
        answer = json.dumps([event('{"edit":{"path":"x","new":"Bearer private-value"}}')])
        with mock.patch.object(step, "_run", return_value=answer), self.assertRaises(step.Pause):
            step.turn(self.driver, "go", self.reader)
        self.reader.assert_not_called()
        self.assertNotIn("private-value", common._read(common.FD + "/turns.jsonl"))

    def test_action_excludes_takeover(self):
        """A claimant must not be able to move the mark while the checked action starts."""
        def act(request):
            self.assertEqual(request, json.loads(EDIT)["edit"])
            self.assertFalse(common_claim._free(common.FD + "/claim.lock", 0))
            return "receipt"

        with mock.patch.object(step, "_run", side_effect=[json.dumps([event(EDIT)]), json.dumps([event()])]), \
                mock.patch.object(files, "edit", side_effect=act):
            self.assertEqual(step.turn(self.driver, "prompt", self.reader), "a-1")
        self.assertTrue(common_claim._free(common.FD + "/claim.lock", 0))

    def test_repairs_cannot_restart_budget(self):
        """An endless repair must stop before the 33rd launch."""
        self.reader.return_value = "repair"
        with mock.patch.object(step, "_run", return_value=json.dumps([event()])) as run:
            self.assertIsNone(step.turn(self.driver, "prompt", self.reader))
        self.assertEqual(run.call_count, 32)
        self.assertIn("pending", self.err.getvalue())

    def test_no_prompt_without_native_policy(self):
        """A missing guard or even one unknown tool must stop the child before it sees project text."""
        self.driver.argv.return_value = [sys.executable, "-c", "pass"]
        with mock.patch.object(step.subprocess, "Popen", side_effect=AssertionError("unsafe launch")) as spawn:
            for change in ({"deny_all": False}, {"tools": ["unknown"]}, {"authenticated": False}, {"env": {}}):
                with mock.patch.dict(self.policy, change):
                    self.assertIsNone(step.turn(self.driver, "secret", self.reader))
            self.driver.inspect = None
            self.assertIsNone(step.turn(self.driver, "secret", self.reader))
            spawn.assert_not_called()

    def test_child_isolated(self):
        """Only the spawned child can show which keys and config overrides reach the CLI."""
        # With default state, the profile is below .git's parent but scratch must be outside.
        with open(os.path.join(common.FD, ".git"), "w", encoding="utf-8") as git:
            git.write("gitdir: elsewhere")
        code = """import os, sys
from pathlib import Path
assert Path(os.environ["HOME"]).parents[1] not in Path.cwd().parents
assert os.stat(".").st_mode & 0o777 == 0o700
assert os.umask(0o077) == 0o077
assert not set(os.environ).intersection({"OPENCODE_CONFIG_CONTENT", "CONVEYOR_MAIN", "OPENCODE_CONFIG_DIR"})
assert all(os.environ[key] == key for key in KEYS)
assert os.stat(os.environ["HOME"]).st_mode & 0o777 == 0o700
assert sys.stdin.read().endswith("prompt")
"""
        keys = ("OPENAI_API_KEY", "ANTHROPIC_API_KEY", "GEMINI_API_KEY", "OPENROUTER_API_KEY",
                "DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "SECURITYSESSIONID")
        self.driver.argv.return_value = [sys.executable, "-c", f"KEYS = {keys!r}\n" + code + f"print({json.dumps([event()])!r})"]
        with mock.patch.dict(os.environ, {k: k for k in keys}, OPENCODE_CONFIG_CONTENT="host",
                             OPENCODE_CONFIG_DIR="host", CONVEYOR_MAIN="project"):
            for cli in ("codex", "opencode", "antigravity"):
                self.driver.cli = cli
                self.assertEqual(step.turn(self.driver, "prompt", self.reader), "a-1", self.err.getvalue())
                _, cwd, env = self.driver.inspect.call_args.args
                self.assertFalse(os.path.exists(cwd))
                self.assertTrue(env["HOME"].endswith("/clients/" + cli))
                if cli == "codex":
                    self.assertTrue(env["CODEX_HOME"].startswith(env["HOME"] + "/"))
                if cli == "opencode":
                    for key in ("CONFIG", "DATA", "CACHE", "STATE"):
                        self.assertTrue(env[f"XDG_{key}_HOME"].startswith(env["HOME"] + "/"))

    def test_failed_exit_discards_valid_answer(self):
        """A real pipe and exit prove the prompt goes to stdin and EOF alone cannot authorize an action."""
        code = f"import sys; assert sys.stdin.read().endswith('prompt'); print({json.dumps([event()])!r}); sys.exit(7)"
        self.driver.argv.return_value = [sys.executable, "-c", code]
        self.refused("status 7")

    def test_timeout_rechecks_identity(self):
        """A different leader at the end of the grace period must not receive KILL."""
        self.driver.argv.return_value = [sys.executable, "-c", "import signal; signal.pause()"]
        with mock.patch.object(step, "SECONDS", 0), mock.patch.object(step, "started", side_effect=["a", "a", "b"]), \
                mock.patch.object(step.time, "sleep") as grace, mock.patch.object(step.os, "killpg", wraps=step.os.killpg) as send:
            self.refused("timed out")
            grace.assert_called_once_with(5)
            send.assert_called_once_with(mock.ANY, signal.SIGTERM)

    def test_overflow_discards_complete_prefix(self):
        """A valid answer padded past the byte limit must be discarded even when the child ignores TERM."""
        code = (f"import signal, sys; signal.signal(signal.SIGTERM, signal.SIG_IGN); sys.stdin.read(); "
                f"print({json.dumps([event()])!r} + ' ' * 4096, flush=True); signal.pause()")
        self.driver.argv.return_value = [sys.executable, "-c", code]
        with mock.patch.object(step, "MAX_BYTES", 4096), mock.patch.object(step.time, "sleep"), \
                mock.patch.object(step.os, "killpg", wraps=step.os.killpg) as send:
            self.refused("output limit")
            self.assertEqual([call.args[1] for call in send.call_args_list], [signal.SIGTERM, signal.SIGKILL])


if __name__ == "__main__":
    unittest.main()
