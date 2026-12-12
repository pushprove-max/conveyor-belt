# SPDX-License-Identifier: Apache-2.0
"""Only a complete answer from the right Foreman conversation can reach the action reader."""
import io
import json
import os
import signal
import sys
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, common_claim, step


def event(text='{"act":"approve"}', **changes):
    return {"id": "a-1", "text": text, "finished": True, "error": False, **changes}


class Turn(unittest.TestCase):
    def setUp(self):
        self.driver = mock.Mock()
        self.driver.cli = "codex"
        self.policy = {"authenticated": True, "deny_all": True, "tools": []}
        self.driver.inspect.side_effect = lambda argv, cwd, env: {"cwd": cwd, "env": env, **self.policy}
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        roots = mock.patch.multiple(common, FD=tmp.name, MARK=tmp.name + "/session", HOSTF=tmp.name + "/host.json",
                                    CONVEYOR_MAIN=tmp.name + "/project")
        roots.start()
        self.addCleanup(roots.stop)
        env = mock.patch.dict(os.environ, XDG_STATE_HOME=tmp.name)
        env.start()
        self.addCleanup(env.stop)
        holder = common_claim.terminal_claim("codex", "")
        holder.__enter__()
        self.addCleanup(holder.__exit__, None, None, None)
        self.driver.events = json.loads
        self.reader = mock.Mock(return_value=None)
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
        answers = [[event(finished=False), event('{"read":"file"}')], [event('{"reply":"done"}')]]
        with mock.patch.object(step, "_run", side_effect=list(map(json.dumps, answers))):
            self.assertEqual(step.turn(self.driver, "prompt", self.reader), "a-1")
        self.assertEqual(self.driver.argv.call_args_list, [mock.call(None), mock.call("a-1")])
        self.assertEqual(self.reader.call_args_list, [mock.call({"read": "file"}), mock.call({"reply": "done"})])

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

    def test_action_excludes_takeover(self):
        """A claimant must not be able to move the mark while the checked action starts."""
        def act(request):
            self.assertEqual(request, {"act": "approve"})
            self.assertFalse(common_claim._free(common.FD + "/claim.lock", 0))

        with mock.patch.object(step, "_run", return_value=json.dumps([event()])):
            self.assertEqual(step.turn(self.driver, "prompt", act), "a-1")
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
        """A real child catches inherited credentials, MCP settings and checkout discovery at spawn."""
        # With default state, the profile is below .git's parent but scratch must be outside.
        with open(os.path.join(common.FD, ".git"), "w", encoding="utf-8") as git:
            git.write("gitdir: elsewhere")
        code = """import os, sys
from pathlib import Path
assert Path(os.environ["HOME"]).parents[1] not in Path.cwd().parents
assert os.stat(".").st_mode & 0o777 == 0o700
assert os.umask(0o077) == 0o077
assert not set(os.environ).intersection({"OPENAI_API_KEY", "OPENCODE_CONFIG_CONTENT", "CONVEYOR_MAIN"})
assert sys.stdin.read().endswith("prompt")
"""
        self.driver.argv.return_value = [sys.executable, "-c", code + f"print({json.dumps([event()])!r})"]
        with mock.patch.dict(os.environ, OPENAI_API_KEY="secret", OPENCODE_CONFIG_CONTENT="host", CONVEYOR_MAIN="project"):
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
