# SPDX-License-Identifier: Apache-2.0
"""Interactive Foreman parity across supported CLIs."""
import fcntl
import json
import os
import subprocess
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import common, note, start
from pylib.tests.foreman.interactive_fixture import Interactive, limit


class CliParity(Interactive):
    def test_no_cli_loses_its_interactive_foreman(self):
        """A CLI could install unusable hooks, claim a worker or lose notes and wakes."""
        self.install()
        for cli in ("claude", "codex", "opencode", "antigravity"):
            with self.subTest(cli=cli):
                self.lifecycle(cli, self.commands(cli))

    def lifecycle(self, cli, commands):
        sid = "ses_one" if cli == "opencode" else cli
        agy = cli == "antigravity"
        payload = {"conversationId": sid} if agy else {"session_id": sid, "source": "startup"}
        if cli == "opencode":
            payload["session_pid"] = os.getpid()

        # Only the installed commands exercise the CLI's input translation and wake response.
        def hook(event, **fields):
            data = dict(payload, cwd=common.CONVEYOR_MAIN, **fields)
            result = subprocess.run(commands[event], input=json.dumps(data), cwd=common.CONVEYOR_MAIN,
                                    capture_output=True, text=True, timeout=limit(20), check=False)
            if event == "Stop":
                self.assertEqual(result.returncode, 2, result.stderr)
                return result.stderr
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout

        card = "c20261212T063917-alpha-7"
        with mock.patch.dict(os.environ, CONVEYOR_CARD=card):
            hook("SessionStart")
            self.assertFalse(common.marked(), "headless card claimed the role")
        # OpenCode filters parentID in the plugin, before calling the bridge.
        if cli != "opencode":
            parent = {"claude": "agent_id", "codex": "parent_session_id", "antigravity": "parentConversationId"}
            hook("SessionStart", **{parent[cli]: "other"})
            self.assertFalse(common.marked(), "subagent claimed the role")
        self.assertIn("Foreman", hook("SessionStart"))
        self.assertEqual(common.marked(), sid)
        if cli == "claude":
            Path(self.t, "sessions").mkdir()
            Path(self.t, f"sessions/{os.getpid()}.json").write_text(json.dumps({"sessionId": sid}))
        with mock.patch.object(common, "init"), mock.patch.object(os, "getppid", return_value=os.getpid()), \
                mock.patch.object(common, "mine", return_value=[("alpha", common.CONVEYOR_MAIN)]), \
                mock.patch.object(common, "ask", return_value=(0, "")) as ask:
            self.assertEqual(note.main([card, "Checking"]), 0)
            self.assertEqual(ask.call_args.args[2:], ("foreman", "note", sid, card, "--does", "Checking"))

        if cli == "claude":
            Path(self.t, f"sessions/{os.getpid()}.json").unlink()
        self.assertTrue(common.pending_put("matrix wake\n"))
        if agy:
            reply = json.loads(hook("PreInvocation", invocationNum=0, lastUserInput="hello"))
            wake = reply["injectSteps"][0]["systemMessage"]["systemMessage"]
        else:
            reply = hook("UserPromptSubmit", prompt="hello")
            if cli == "codex":
                wake = json.loads(reply)["hookSpecificOutput"]["additionalContext"]
            elif cli == "opencode":
                wake = reply
            else:
                # Claude delivers pending wakes at turn end through its async Stop waiter.
                wake = hook("Stop")
        self.assertEqual(wake.count("matrix wake"), 1)
        self.assertFalse(list(Path(common.PENDING).glob("*.wake")))
        self.assertEqual(start.off(sid), 0)
        self.assertFalse(common.marked())
        with Path(common.FD, "waiter.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)


if __name__ == "__main__":
    unittest.main()
