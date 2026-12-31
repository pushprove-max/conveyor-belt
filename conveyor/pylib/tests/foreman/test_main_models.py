# SPDX-License-Identifier: Apache-2.0
"""Foreman setup and launch checks for the subagent model."""
# unit: conveyor/pylib/foreman/main.py
# unit: conveyor/pylib/foreman/common.py
import io
import json
import os
import shlex
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import common, main, run


class SubagentModel(unittest.TestCase):
    """foreman.subagentModel and CLAUDE_CODE_SUBAGENT_MODEL (issue 3134): the Foreman's subagents ran on its own top
    model. Each case runs main.setup or main.launch (os.execvp caught) on a scratch Foreman folder and main checkout,
    with the host file's value given."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fd, self.sl = os.path.join(self.tmp.name, "fd"), os.path.join(self.tmp.name, ".claude/settings.local.json")
        self.addCleanup(os.chdir, os.getcwd())  # launch goes to the main checkout
        for p in (mock.patch.dict(os.environ), mock.patch.object(common, "FD", self.fd),
                  mock.patch.object(common, "HOSTF", "/host.json"), mock.patch.object(run, "MAIN", self.tmp.name),
                  mock.patch.object(common, "marked", return_value=""),
                  mock.patch.object(main, "_launch_ok", return_value=True),
                  mock.patch.object(main.claudeplugin, "turn_on"),  # test_claude_plugin.py has its cases
                  mock.patch.object(common, "mine", return_value=[("alpha", self.tmp.name)]),
                  mock.patch.object(common, "ask", return_value=(1, "")),
                  mock.patch.object(main, "_pinned", return_value=True)):
            p.start()
            self.addCleanup(p.stop)

        os.environ.pop("CONVEYOR_OPENCODE_PLUGINS", None)
        os.environ.update(HOME=self.tmp.name, XDG_DATA_HOME=self.tmp.name, XDG_CONFIG_HOME=self.tmp.name,
                          CONVEYOR_AGY_HOOKS=self.tmp.name + "/hooks.json")
        # Ensure _local() stays exercised on hosts without claude on PATH.
        which = mock.patch("shutil.which", side_effect=lambda name: f"/bin/{name}" if name == "claude" else None)
        which.start()
        self.addCleanup(which.stop)

    def test_codex_hooks(self):
        """Setup missed interactive OpenCode. Installing both twice must preserve other handlers."""
        oc = Path(self.tmp.name, "opencode")
        folder = Path(self.tmp.name, ".codex")
        os.environ["CODEX_HOME"] = str(folder)
        os.environ.pop("CONVEYOR_CODEX_HOOKS", None)
        with mock.patch.object(main.shutil, "which", return_value=None):
            self.assertEqual(self.setup(...)[0], 0)
            self.assertFalse(folder.exists())
            self.assertFalse(oc.exists())
        oc.mkdir()
        plugins = oc / "custom"
        os.environ["CONVEYOR_OPENCODE_PLUGINS"] = str(plugins)
        folder.mkdir()
        hooks = folder / "custom.json"
        os.environ["CONVEYOR_CODEX_HOOKS"] = str(hooks)
        other = {"hooks": [{"type": "command", "command": "echo ok"}]}
        hooks.write_text(json.dumps({"hooks": {"Stop": [other]}, "keep": True}))
        for _ in range(2):
            self.assertEqual(self.setup(...)[0], 0)
        launcher = Path(self.tmp.name, "conveyor/codex-hook.sh")
        self.assertTrue(os.access(launcher.with_name("opencode-hook.sh"), os.X_OK))
        self.assertEqual((plugins / "conveyor-foreman.js").read_bytes(),
                         (Path(__file__).resolve().parents[4] / "hooks/opencode-foreman.js").read_bytes())
        self.assertTrue(os.access(launcher, os.X_OK))
        config = json.loads(hooks.read_text())
        self.assertTrue(config["keep"])
        for event in ("SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"):
            entry = {"hooks": [{"type": "command", "command": f"{launcher} {event}", "timeout": 30}]}
            if event == "PreToolUse":
                entry["matcher"] = "^(Bash|Edit|Write|MultiEdit|apply_patch)$"
            self.assertEqual(config["hooks"][event], [other, entry] if event == "Stop" else [entry])
        # Bug caught (#3677 E1): re-running setup must upgrade a legacy ^Bash$ PreToolUse entry in place without duplicates.
        legacy = {"matcher": "^Bash$", "hooks": [{"type": "command", "command": f"{launcher} PreToolUse", "timeout": 30}]}
        hooks.write_text(json.dumps({"hooks": {"PreToolUse": [other, legacy]}, "keep": True}))
        self.assertEqual(self.setup(...)[0], 0)
        upgraded = json.loads(hooks.read_text())["hooks"]["PreToolUse"]
        self.assertEqual(upgraded, [
            other,
            {"matcher": "^(Bash|Edit|Write|MultiEdit|apply_patch)$",
             "hooks": [{"type": "command", "command": f"{launcher} PreToolUse", "timeout": 30}]},
        ])
        for bad in ("[]", "{", '{"hooks":{"Stop":{}}}', '{"hooks":{"Stop":[null]}}'):
            hooks.write_text(bad)
            self.assertIn(str(hooks), self.setup(...)[1])
            self.assertEqual(hooks.read_text(), bad)

    def test_interactive_hooks(self):
        # Setup left interactive Antigravity without hooks. It must also keep other groups and unreadable settings.
        hooks = Path(os.environ["CONVEYOR_AGY_HOOKS"])
        hooks.write_text('{"other-status":{}}')
        self.assertEqual(self.setup(...)[0], 0)
        launcher = Path(self.tmp.name, "conveyor", "agy-hook.sh")
        self.assertTrue(os.access(launcher, os.X_OK))
        config = json.loads(hooks.read_text())
        self.assertEqual(config["other-status"], {})
        payload = json.dumps({"cwd": self.tmp.name, "conversationId": "s1", "invocationNum": 0})
        # Antigravity rejects matcher groups on non-tool events and leaves the session without hooks.
        expected = {}
        for event in ("SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"):
            handler = {"type": "command", "timeout": 30, "command": shlex.join([str(launcher), event])}
            expected[event] = [handler] if event in ("SessionStart", "PreInvocation", "Stop") else [
                {"matcher": "*", "hooks": [handler]}]
        self.assertEqual(config["conveyor"], expected)
        for event, entries in config["conveyor"].items():
            handler = entries[0].get("hooks", entries)[0]
            out = subprocess.check_output(handler["command"], shell=True, input=payload, text=True)
            self.assertEqual(json.loads(out), {"Stop": {"decision": ""}, "PreToolUse": {"decision": "allow"}}.get(event, {}))
        self.assertFalse(Path(self.fd, "session").exists())
        hooks.write_text("[]")
        self.assertIn(str(hooks), self.setup(...)[1])
        self.assertEqual(hooks.read_text(), "[]")

    def setup(self, value):
        """(rc, stderr, the env of $FD/settings.json or None, the env of settings.local.json or None) of a setup with
        foreman.subagentModel <value> (... for none)."""
        host = {"foreman": {} if value is ... else {"subagentModel": value}}
        err = io.StringIO()
        with mock.patch.object(common, "_hostjson", return_value=host), mock.patch("sys.stderr", err), \
                mock.patch("sys.stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")):
            rc = main.setup([])
        got = []
        for p in (self.fd + "/settings.json", self.sl):
            with open(p, encoding="utf-8") if os.path.exists(p) else io.StringIO("null") as f:
                d = json.loads(f.read())
            got.append(d["env"] if d else None)
        return rc, err.getvalue(), *got

    def test_default_model(self):
        # Bug it catches: a setup with no setting leaving the subagents on the Foreman's own top model.
        with open(os.path.join(common.CODE, "lib", "control-defaults.json"), encoding="utf-8") as f:
            default = json.load(f)["defaults"]["foremanSubagent"]
        self.assertEqual(default, "claude-sonnet-5-6")
        for v, reply in ((..., (124, "")), (None, (0, json.dumps({"claude": ["other", default]})))):
            with mock.patch.object(common, "ask", return_value=reply):
                rc, err, fs, ls = self.setup(v)
            # A timed out model check previously passed in silence.
            if reply[0]:
                self.assertIn("cannot check the subagent model: clis exited with 124", err)
            else:
                self.assertNotIn("cannot check the subagent model", err)
            self.assertNotIn("is not in force", err)
            self.assertEqual((rc, fs.get("CLAUDE_CODE_SUBAGENT_MODEL"), ls.get("CLAUDE_CODE_SUBAGENT_MODEL")),
                             (0, default, default), f"foreman.subagentModel {v!r}")

    def test_stale_default(self):
        # A removed default used to reach both settings files and fail at launch.
        with mock.patch.object(common, "ask", return_value=(0, json.dumps({"claude": ["first", "second"]}))):
            rc, err, fs, ls = self.setup(...)
        self.assertIn("is not in force; first is used", err)
        self.assertEqual((rc, fs["CLAUDE_CODE_SUBAGENT_MODEL"], ls["CLAUDE_CODE_SUBAGENT_MODEL"]),
                         (0, "first", "first"))

    def test_failed_claude_probe_cannot_reject_a_model_from_an_old_list(self):
        def clis(repo, main, *args, err):
            err("claude did not give its models: unavailable")
            return 0, json.dumps({"claude": ["old"]})

        with mock.patch.object(common, "ask", clis):
            rc, warning, fs, ls = self.setup("new")
        self.assertIn("claude did not give its models: unavailable", warning)
        key = "CLAUDE_CODE_SUBAGENT_MODEL"
        self.assertEqual((rc, fs[key], ls[key]), (0, "new", "new"))

    def test_custom_model(self):
        # Bug it catches: the host file's model ignored for the default one.
        with mock.patch.object(common, "ask", return_value=(0, json.dumps({"claude": ["other", "claude-haiku-5-5"]}))):
            rc, _, fs, ls = self.setup("claude-haiku-5-5")
        self.assertEqual((rc, fs["CLAUDE_CODE_SUBAGENT_MODEL"], ls["CLAUDE_CODE_SUBAGENT_MODEL"]),
                         (0, "claude-haiku-5-5", "claude-haiku-5-5"))

    def test_missing_model_inherits_and_warns_only_with_readable_list(self):
        # A stale name reached Claude, but an offline setup must still keep a configured name.
        model = "old-model"
        report = {"claude": ["other"]}
        key = "CLAUDE_CODE_SUBAGENT_MODEL"
        ctx = main.context

        def records(quiet=False, own_only=False):
            own = [("alpha", self.tmp.name)]
            return own if own_only else [("peer", "/peer"), *own]

        with mock.patch.object(common, "ask", return_value=(0, json.dumps(report))) as ask, \
                mock.patch.object(common, "mine", records), \
                mock.patch.object(common, "_hostjson", return_value={"foreman": {"subagentModel": model}}), \
                mock.patch.object(ctx, "launcher", return_value=""), mock.patch.object(ctx, "context_head", return_value=""), \
                mock.patch.object(ctx, "context_mid", return_value=""):
            rc, _, fs, ls = self.setup(model)
            self.assertEqual(ask.call_args.args, ("alpha", self.tmp.name, "clis"))
            self.assertEqual(rc, 0)
            self.assertNotIn(key, fs)
            self.assertNotIn(key, ls)
            head, _ = ctx._start_parts(None)
            self.assertEqual(len(head.splitlines()), 1)
            self.assertIn(model, head)
            self.assertIn("Subagents use the Foreman's model", head)

            # A host edit after inherit setup must not blame the project for rejecting a valid model.
            self.assertEqual(self.setup("inherit")[0], 0)
            report["claude"].append(model)
            ask.return_value = (0, json.dumps(report))
            self.assertNotIn(model, ctx._start_parts(None)[0])

            ask.return_value = (1, "")
            self.assertNotIn(model, ctx._start_parts(None)[0])
            rc, _, fs, ls = self.setup(model)
            self.assertEqual((rc, fs[key], ls[key]), (0, model, model))
            self.assertNotIn(model, ctx._start_parts(None)[0])

    def test_inherit_removes_prior_key(self):
        # Bug it catches: "inherit" leaving an earlier setup's model in settings.local.json, or dropping its other keys.
        os.makedirs(os.path.dirname(self.sl))
        with open(self.sl, "w", encoding="utf-8") as f:
            f.write('{"model": "x", "env": {"CLAUDE_CODE_SUBAGENT_MODEL": "sonnet", "OTHER": "1"}}')
        rc, _, fs, ls = self.setup("inherit")
        self.assertEqual(rc, 0)
        self.assertNotIn("CLAUDE_CODE_SUBAGENT_MODEL", fs)
        self.assertEqual(ls, {"OTHER": "1", "CLAUDE_CODE_PROMPT_CACHE_TTL": "1h"})
        with open(self.sl, encoding="utf-8") as f:
            self.assertEqual(json.loads(f.read())["model"], "x")

    def test_bad_values_fail_setup_with_no_file_changed(self):
        # Bug it catches: a bad value written into the settings, so claude gets a model name it cannot use.
        os.makedirs(os.path.dirname(self.sl))
        before = '{"env": {"CLAUDE_CODE_SUBAGENT_MODEL": "sonnet"}}'
        for v in (True, 3, [], {}, "", "claude sonnet", "a/b"):
            with open(self.sl, "w", encoding="utf-8") as f:
                f.write(before)
            rc, err, fs, _ = self.setup(v)
            self.assertEqual((rc, fs), (1, None), f"foreman.subagentModel {v!r}")
            self.assertIn("foreman.subagentModel in /host.json is " + json.dumps(v, separators=(",", ":")), err)
            with open(self.sl, encoding="utf-8") as f:
                self.assertEqual(f.read(), before, f"foreman.subagentModel {v!r} changed settings.local.json")

    def test_launch_exports_setup_model(self):
        # Bug it catches: a claude started by conveyor.sh foreman without the model setup chose, as when the
        # settings.json env does not reach it; and "inherit" (no key) setting one.
        for env, want in (({"CLAUDE_CODE_SUBAGENT_MODEL": "claude-haiku-5-5"}, "claude-haiku-5-5"), ({}, None)):
            os.environ.pop("CLAUDE_CODE_SUBAGENT_MODEL", None)
            os.makedirs(self.fd, exist_ok=True)
            with open(self.fd + "/settings.json", "w", encoding="utf-8") as f:
                f.write(json.dumps({"env": env}))
            seen = []
            with mock.patch.object(common, "_hostjson", return_value={}), \
                    mock.patch.object(main, "_strict_ok", return_value=True), \
                    mock.patch("os.execvp", side_effect=lambda f, a, s=seen: s.append(os.environ.get(
                        "CLAUDE_CODE_SUBAGENT_MODEL"))):
                main.launch([])
            self.assertEqual(seen, [want], f"settings.json env {env}")
