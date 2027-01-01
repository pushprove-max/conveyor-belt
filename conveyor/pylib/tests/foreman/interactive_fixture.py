# SPDX-License-Identifier: Apache-2.0
"""Installed Foreman hook contracts for the delivery matrix."""
import json
import os
import shlex
import subprocess
from pathlib import Path
from unittest import mock

from pylib.foreman import common, common_claim, main, run
from pylib.tests.foreman.common_fixture import Base


def limit(seconds):
    """Scale the timeout by the test run's load factor."""
    factor = subprocess.check_output(
        ["bash", "-ec", ". lib/portable.sh; . lib/loadfactor.sh; loadfactor"], cwd=common.CODE, text=True
    )
    return seconds * float(factor)


class Interactive(Base):
    def setUp(self):
        super().setUp()
        os.environ.update(XDG_CONFIG_HOME=self.t, XDG_DATA_HOME=self.t, XDG_STATE_HOME=self.t,
                          CONVEYOR_FOREMAN_WATCHERS="exec sleep 120", CONVEYOR_FOREMAN_LOOK="1",
                          CONVEYOR_FOREMAN_ASK="exit 1")

    def interactive_engine(self):
        os.environ.update(HOME=self.t, CLAUDE_CONFIG_DIR=self.t, CONVEYOR_FOREMAN_DIR=common.FD,
                          CLAUDE_PLUGIN_OPTION_boardAutoOpen="false")
        for key in ("CONVEYOR_FOREMAN_SESSION_PID", "CONVEYOR_CARD", "CONVEYOR_LANE"):
            os.environ.pop(key, None)
        pack = Path(common.CONVEYOR_MAIN, ".conveyor/project.json")
        pack.parent.mkdir()
        pin = "a" * 40
        pack.write_text(json.dumps({"plugin": {"commit": pin}}))
        engine = Path(self.t, "conveyor/versions", pin)
        engine.parent.mkdir(parents=True)
        engine.symlink_to(Path(common.FHERE).parents[1])
        self.addCleanup(common_claim._waiter_stop, "")

    def install(self):
        self.interactive_engine()
        self.host({})
        os.environ.update(CONVEYOR_CODEX_CMD=self.t + "/missing",
                          CODEX_HOME=self.t + "/.codex", CONVEYOR_AGY_HOOKS=self.t + "/agy.json",
                          CLAUDE_PLUGIN_ROOT=str(Path(common.FHERE).parents[1]), CONVEYOR_TEST_SHM=self.t,
                          CLAUDE_PROJECT_DIR=common.CONVEYOR_MAIN, CONVEYOR_MAIN=common.CONVEYOR_MAIN)
        for key in ("CONVEYOR_FOREMAN", "CONVEYOR_CODEX_HOOKS", "CONVEYOR_OPENCODE_PLUGINS",
                    "ANTIGRAVITY_ROOT_CONVERSATION_ID", "ANTIGRAVITY_APP_DATA_DIR"):
            os.environ.pop(key, None)
        Path(self.t, ".codex").mkdir()
        Path(self.t, "opencode").mkdir()
        with mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN), \
                mock.patch.object(common, "mine", return_value=[("alpha", common.CONVEYOR_MAIN)]):
            self.assertEqual(main.setup([]), 0)

    def commands(self, cli):
        if cli == "claude":
            env = json.loads(Path(common.FD, "settings.json").read_text())["env"]
            self.assertEqual((env["CONVEYOR_FOREMAN"], env["CONVEYOR_FOREMAN_DIR"]), ("1", common.FD))
            hooks = json.loads(Path(os.environ["CLAUDE_PLUGIN_ROOT"], "hooks/hooks.json").read_text())["hooks"]
            commands = {}
            for event, part in (("SessionStart", "foreman.sh start"), ("UserPromptSubmit", "foreman.sh words"),
                                ("Stop", "foreman/waiter.sh")):
                handler, = [h for group in hooks[event] if "matcher" not in group for h in group["hooks"]
                            if part in h["command"]]
                self.assertEqual(handler["type"], "command")
                if event == "Stop":
                    self.assertTrue(handler["asyncRewake"])
                commands[event] = ["bash", "-c", handler["command"]]
            return commands
        if cli == "opencode":
            plugin = Path(self.t, "opencode/plugins/conveyor-foreman.js")
            # Exercise the installed plugin's subscriptions without starting its background listener.
            calls = subprocess.check_output(["node", "--input-type=module", "-e", """
import cp from 'node:child_process'
import {pathToFileURL} from 'node:url'
const {default: plugin} = await import(pathToFileURL(process.argv[1]))
const calls = [], hooks = {}
cp.execFile = (file, args, options, done) => ({stdin: {on() {}, end(input) {
  calls.push([file, ...args, JSON.parse(input).session_id])
  done(null, '')
}}})
async function* subscribe() {
  yield {type:'session.created', info:{id:'ses_child', parentID:'ses_one'}}
  yield {type:'session.created', info:{id:'ses_one'}}
  await hooks.context({sessionID:'ses_one', system:[]})
  await hooks.prompt({sessionID:'ses_one', text:'hello'})
  yield {type:'session.idle', sessionID:'ses_one'}
  console.log(JSON.stringify([plugin.id, calls]))
}
await plugin.setup({signal:AbortSignal.abort(), event:{subscribe}, session:{hook(k,v){hooks[k]=v}}})
""", plugin], text=True, timeout=limit(10), env=dict(os.environ, TMUX="/tmp/ct/tmux.sock,1,0", TMUX_PANE="%1"))
            launcher = self.t + "/conveyor/opencode-hook.sh"
            self.assertEqual(json.loads(calls), ["conveyor-foreman", [
                [launcher, action, "ses_one"] for action in ("state", "start", "state", "prompt", "drain", "state")]])
            return {"SessionStart": [launcher, "start"], "UserPromptSubmit": [launcher, "prompt"]}

        agy = cli == "antigravity"
        path = Path(self.t, "agy.json" if agy else ".codex/hooks.json")
        launcher = self.t + "/conveyor/" + ("agy" if agy else "codex") + "-hook.sh"
        expected, commands = {}, {}
        for event in ("SessionStart", "PreInvocation" if agy else "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"):
            commands[event] = [launcher, event]
            handlers = [{"type": "command", "timeout": 30, "command": shlex.join(commands[event])}]
            if agy:
                expected[event] = [{"matcher": "*", "hooks": handlers}] if event.endswith("ToolUse") else handlers
            else:
                expected[event] = [{"matcher": "^(Bash|Edit|Write|MultiEdit|apply_patch)$", "hooks": handlers}
                                   if event == "PreToolUse" else {"hooks": handlers}]
        self.assertEqual(json.loads(path.read_text()), {("conveyor" if agy else "hooks"): expected})
        return commands
