# SPDX-License-Identifier: Apache-2.0
"""Antigravity and Codex filing hook hold, adopt, background and shared guard tests."""
# unit: hooks/agy-hook.sh
# unit: hooks/codex-hook.sh
# unit: hooks/hooks.json
# unit: conveyor/pylib/foreman/filing.py
# unit: conveyor/pylib/foreman/main.py
import json
import os
import re
import subprocess
import unittest
from pathlib import Path

from pylib.foreman import common, common_claim, main
from pylib.tests.foreman.interactive_fixture import Interactive, limit


class DeliveryFiling(Interactive):
    def _filing_setup(self):
        """Set up a start: queue project alpha with a valid issue body and a recording CONVEYOR_FOREMAN_ASK stub."""
        self.interactive_engine()
        Path(self.t, "conveyor/host.json").write_text(
            json.dumps({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}]})
        )
        Path(common.CONVEYOR_MAIN, "body.md").write_text(
            "Benefit: holds filed issues.\n## Done when\n- The issue starts held.\n"
        )
        Path(common.FD).mkdir(exist_ok=True)
        Path(common.MARK).write_text("s1\n")
        start_file = Path(self.t, "start")
        calls_file = Path(self.t, "calls")
        start_file.write_text("queue\n")
        os.environ["CONVEYOR_FOREMAN_ASK"] = (
            f'echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> {calls_file}; '
            f'case $CONVEYOR_CMD in '
            f'control) printf \'{{"start":"%s"}}\\n\' "$(cat {start_file})" ;; '
            f"'control start '*) set -- $CONVEYOR_CMD; echo \"$3\" > {start_file} ;; "
            f"'control adopt'*) echo '{{\"held\":[41]}}' ;; "
            f"'plugin-issue --judge') echo 'project: own code' ;; esac"
        )
        return start_file, calls_file, "gh issue create -R example/alpha --title Example --body-file body.md"

    def test_antigravity_filing_hold_daemon_and_background(self):
        """Antigravity Pre/PostToolUse must deny IsDaemon filings, adopt output-dict URLs, and hold on backgrounded runs."""
        # Bug caught (#3674): agy-hook.sh dropped IsDaemon, _linked() ignored toolResponse.output dicts, filed() ran
        # queue_again() on backgrounded run_command responses, and agy-hook.sh discarded filed() output to /dev/null.
        start_file, calls_file, cmd = self._filing_setup()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)

        # Only the installed agy hook exercises toolCall/toolResponse translation and filing-hook dispatch end-to-end.
        def hook(event, **fields):
            payload = dict(conversationId="s1", cwd=common.CONVEYOR_MAIN, transcriptPath="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        # 1. IsDaemon: true must be refused in PreToolUse before setting start: held.
        daemon_tool = {"name": "run_command", "id": "bg1", "args": {"CommandLine": cmd, "IsDaemon": True}}
        denied = hook("PreToolUse", toolCall=daemon_tool)
        self.assertEqual(denied["decision"], "deny")
        self.assertIn("in the background", denied["reason"])
        self.assertEqual(start_file.read_text().strip(), "queue")

        # 2. Foreground filing with toolResponse: {"output": "...issues/41..."} adopts 41 and restores queue.
        fg_tool = {"name": "run_command", "id": "fg1", "args": {"CommandLine": cmd, "IsDaemon": False}}
        self.assertEqual(hook("PreToolUse", toolCall=fg_tool), {"decision": "allow"})
        self.assertEqual(start_file.read_text().strip(), "held")
        adopted = hook("PostToolUse", toolCall=fg_tool,
                       toolResponse={"output": "Created\nhttps://github.com/example/alpha/issues/41\n"})
        calls = calls_file.read_text().splitlines()
        self.assertIn("alpha control adopt 41", calls)
        self.assertEqual(calls[-1], "alpha control start queue filed")
        self.assertEqual(start_file.read_text().strip(), "queue")
        self.assertIn("Held in Conveyor (alpha: 41)", adopted["injectSteps"][0]["systemMessage"]["systemMessage"])

        # 3. Backgrounded PostToolUse must keep start: held (no queue_again) and surface the block warning.
        slow_tool = {"name": "run_command", "id": "slow1", "args": {"CommandLine": cmd}}
        self.assertEqual(hook("PreToolUse", toolCall=slow_tool), {"decision": "allow"})
        self.assertEqual(start_file.read_text().strip(), "held")
        calls_file.write_text("")
        bg_reply = hook("PostToolUse", toolCall=slow_tool,
                        toolResponse={"output": "Tool is running as a background task (task_id: t1)"})
        post_calls = calls_file.read_text().splitlines()
        self.assertFalse(any("control start queue" in c or "control filing off" in c for c in post_calls), post_calls)
        self.assertEqual(start_file.read_text().strip(), "held")
        bg_msg = bg_reply["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn("still running in the background", bg_msg)
        self.assertIn("control hold", bg_msg)
        self.assertIn("control filing off", bg_msg)
        # 4. Bug caught (#3674 E1): once the Foreman clears the manual hold, a follow-up foreground filing within 600 s
        # must still restore start: queue rather than getting stuck Held on slow1's stale $SF/in row.
        start_file.write_text("queue\n")
        calls_file.write_text("")
        fg2_tool = {"name": "run_command", "id": "fg2", "args": {"CommandLine": cmd, "IsDaemon": False}}
        self.assertEqual(hook("PreToolUse", toolCall=fg2_tool), {"decision": "allow"})
        self.assertEqual(start_file.read_text().strip(), "held")
        after_bg = hook("PostToolUse", toolCall=fg2_tool,
                        toolResponse={"output": "Created\nhttps://github.com/example/alpha/issues/41\n"})
        self.assertEqual(start_file.read_text().strip(), "queue")
        self.assertIn("alpha control start queue filed", calls_file.read_text().splitlines())
        self.assertIn("Held in Conveyor (alpha: 41)", after_bg["injectSteps"][0]["systemMessage"]["systemMessage"])

    def test_codex_post_tool_use_surfaces_filing_output(self):
        """Codex PostToolUse must forward filed() context and block warnings instead of discarding them to /dev/null."""
        # Bug caught (#3674): codex-hook.sh ran `filing_hook filed >/dev/null`, hiding both adopt context and blocks.
        start_file, calls_file, cmd = self._filing_setup()
        os.environ["CONVEYOR_CODEX_CMD"] = str(Path(self.t, "missing"))
        launcher, error = common_claim.codex_hook_launcher()
        self.assertFalse(error)

        # Only the installed Codex hook exercises Bash PostToolUse passthrough end-to-end.
        def hook(event, **fields):
            payload = dict(session_id="s1", cwd=common.CONVEYOR_MAIN, transcript_path="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        self.assertEqual(hook("PreToolUse", tool_name="Bash", tool_use_id="c1", tool_input={"command": cmd}), {})
        self.assertEqual(start_file.read_text().strip(), "held")
        held_reply = hook("PostToolUse", tool_name="Bash", tool_use_id="c1", tool_input={"command": cmd},
                          tool_response={"output": "https://github.com/example/alpha/issues/41\n"})
        self.assertIn("Held in Conveyor (alpha: 41)", held_reply["hookSpecificOutput"]["additionalContext"])
        self.assertIn("alpha control adopt 41", calls_file.read_text().splitlines())
        self.assertEqual(start_file.read_text().strip(), "queue")

        self.assertEqual(hook("PreToolUse", tool_name="Bash", tool_use_id="c2", tool_input={"command": cmd}), {})
        calls_file.write_text("")
        block_reply = hook("PostToolUse", tool_name="Bash", tool_use_id="c2", tool_input={"command": cmd},
                           tool_response={"output": "Tool is running as a background task (task_id: t2)"})
        self.assertEqual(block_reply["decision"], "block")
        self.assertIn("still running in the background", block_reply["reason"])
        self.assertEqual(start_file.read_text().strip(), "held")
        self.assertEqual(calls_file.read_text().splitlines(), [])
        self.assertEqual(hook("PostToolUse", tool_name="Bash", tool_use_id="c3", tool_input={"command": "echo hi"}), {})

    def _guard_repo(self):
        """Prepare tracked source, manifest and rule files so shared hooks.json guards exercise real checks."""
        root = Path(common.CONVEYOR_MAIN)
        (root / "src").mkdir(exist_ok=True)
        (root / "src/app.sh").write_text("echo a\n")
        (root / "package.json").write_text('{"name":"alpha","dependencies":{"existing":"1.0.0"}}\n')
        (root / ".claude/rules").mkdir(parents=True, exist_ok=True)
        (root / ".claude/rules/sample.md").write_text("# Sample\n")
        subprocess.run(["git", "-C", str(root), "add", "src/app.sh", "package.json", ".claude/rules/sample.md"], check=True)
        return root

    def test_antigravity_shared_guards_and_failed_filing(self):
        """Antigravity PreToolUse must enforce shared hooks.json guards and PostToolUse must handle failed filings."""
        # Bug caught (#3677): agy-hook.sh skipped hooks.json Bash and Edit/Write guards and only ran filing-hook.sh.
        start_file, calls_file, cmd = self._filing_setup()
        root = self._guard_repo()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)

        # Only the installed agy hook exercises tool mapping, hooks.json reading, shim dispatch and filing cleanup.
        def call(event, **fields):
            payload = dict(conversationId="s1", cwd=common.CONVEYOR_MAIN, transcriptPath="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        denied_cases = [
            ({"name": "run_command", "args": {"CommandLine": "git push --force"}}, "force push"),
            ({"name": "run_command", "args": {"CommandLine": "sed -i 's/a/b/' src/app.sh"}}, "in-place write"),
            ({"name": "run_command", "args": {"CommandLine": "systemctl --user restart conveyor-machine.service"}}, "conveyor-machine"),
            ({"name": "run_command", "args": {"CommandLine": "npm install left-pad"}}, "dependency"),
            ({"name": "write_to_file", "args": {"TargetFile": str(root / "package.json"),
                                                "CodeContent": '{"dependencies":{"existing":"1.0.0","left-pad":"1.0.0"}}\n'}}, "left-pad"),
            ({"name": "replace_file_content", "args": {"TargetFile": str(root / "package.json"),
                                                       "TargetContent": '"existing":"1.0.0"',
                                                       "ReplacementContent": '"existing":"1.0.0","left-pad":"1.0.0"'}}, "left-pad"),
            ({"name": "multi_replace_file_content", "args": {
                "TargetFile": str(root / ".claude/rules/sample.md"),
                "ReplacementChunks": [{"TargetContent": "# Sample", "ReplacementContent": "# Sample\nRule (ruling:fake-id)"}]}}, "ruling id"),
        ]
        for tool_call, needle in denied_cases:
            reply = call("PreToolUse", toolCall=tool_call)
            self.assertEqual(reply["decision"], "deny", f"{tool_call} -> {reply}")
            self.assertIn(needle, reply["reason"], f"{tool_call} -> {reply}")

        for ok_call in (
            {"name": "run_command", "args": {"CommandLine": "echo ok"}},
            {"name": "write_to_file", "args": {"TargetFile": str(root / "notes.txt"), "CodeContent": "hi\n"}},
            {"name": "read_file", "args": {"Path": str(root / "package.json")}},
        ):
            self.assertEqual(call("PreToolUse", toolCall=ok_call), {"decision": "allow"}, ok_call)

        # A failed run_command filing response must still adopt a linked issue and restore start: queue.
        fg_tool = {"name": "run_command", "id": "fail1", "args": {"CommandLine": cmd}}
        self.assertEqual(call("PreToolUse", toolCall=fg_tool), {"decision": "allow"})
        self.assertEqual(start_file.read_text().strip(), "held")
        adopted = call("PostToolUse", toolCall=fg_tool,
                       toolResponse={"exitCode": 1, "output": "https://github.com/example/alpha/issues/41\nfailed after create"})
        self.assertIn("alpha control adopt 41", calls_file.read_text().splitlines())
        self.assertEqual(start_file.read_text().strip(), "queue")
        self.assertIn("Held in Conveyor (alpha: 41)", adopted["injectSteps"][0]["systemMessage"]["systemMessage"])

    def test_codex_shared_guards_and_failed_filing(self):
        """Codex PreToolUse must match file-edit tools, enforce shared hooks.json guards, and handle failed filings."""
        # Bug caught (#3677, E1): codex-hook.sh skipped shared guards and setup registered PreToolUse with ^Bash$ only.
        start_file, calls_file, cmd = self._filing_setup()
        root = self._guard_repo()
        codex_dir = Path(self.t, ".codex")
        codex_dir.mkdir(exist_ok=True)
        os.environ.update(CONVEYOR_CODEX_CMD=str(Path(self.t, "missing")), CODEX_HOME=str(codex_dir))
        os.environ.pop("CONVEYOR_CODEX_HOOKS", None)
        self.assertTrue(main._codex_hooks())
        codex_hooks = json.loads((codex_dir / "hooks.json").read_text())["hooks"]["PreToolUse"]
        pretool_matcher = re.compile(codex_hooks[0]["matcher"])
        launcher, error = common_claim.codex_hook_launcher()
        self.assertFalse(error)

        # Only the installed Codex hook exercises hooks.json reading, shim dispatch, apply_patch and filing cleanup.
        def call(event, **fields):
            payload = dict(session_id="s1", cwd=common.CONVEYOR_MAIN, transcript_path="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        dep_patch = ("*** Begin Patch\n*** Update File: package.json\n@@\n"
                     '-{"name":"alpha","dependencies":{"existing":"1.0.0"}}\n'
                     '+{"name":"alpha","dependencies":{"existing":"1.0.0","left-pad":"1.0.0"}}\n*** End Patch\n')
        ruling_patch = ("*** Begin Patch\n*** Update File: .claude/rules/sample.md\n@@\n"
                        "-# Sample\n+# Sample\n+Rule (ruling:fake-id)\n*** End Patch\n")
        denied_cases = [
            ("Bash", {"command": "git push --force"}, "force push"),
            ("Bash", {"command": "sed -i 's/a/b/' src/app.sh"}, "in-place write"),
            ("Bash", {"command": "systemctl --user restart conveyor-machine.service"}, "conveyor-machine"),
            ("Bash", {"command": "npm install left-pad"}, "dependency"),
            ("Write", {"file_path": str(root / "package.json"),
                       "content": '{"dependencies":{"existing":"1.0.0","left-pad":"1.0.0"}}\n'}, "left-pad"),
            ("Edit", {"file_path": ".claude/rules/sample.md",
                      "old_string": "# Sample", "new_string": "# Sample\nRule (ruling:fake-id)"}, "ruling id"),
            ("apply_patch", {"input": dep_patch}, "left-pad"),
            ("apply_patch", {"input": ruling_patch}, "ruling id"),
        ]
        for tool_name, tool_input, needle in denied_cases:
            self.assertIsNotNone(pretool_matcher.search(tool_name), f"Codex PreToolUse matcher skipped {tool_name}")
            reply = call("PreToolUse", tool_name=tool_name, tool_input=tool_input)
            info = reply.get("hookSpecificOutput", {})
            self.assertEqual(info.get("permissionDecision"), "deny", f"{tool_name} {tool_input} -> {reply}")
            self.assertIn(needle, info.get("permissionDecisionReason", ""), f"{tool_name} {tool_input} -> {reply}")
        self.assertIsNone(pretool_matcher.search("Read"))

        for tool_name, tool_input in (
            ("Bash", {"command": "echo ok"}),
            ("Write", {"file_path": str(root / "notes.txt"), "content": "hi\n"}),
            ("Read", {"file_path": str(root / "package.json")}),
        ):
            self.assertEqual(call("PreToolUse", tool_name=tool_name, tool_input=tool_input), {}, (tool_name, tool_input))

        # A failed Bash filing response must still adopt a linked issue and restore start: queue.
        self.assertEqual(call("PreToolUse", tool_name="Bash", tool_use_id="cf1", tool_input={"command": cmd}), {})
        self.assertEqual(start_file.read_text().strip(), "held")
        adopted = call("PostToolUse", tool_name="Bash", tool_use_id="cf1", tool_input={"command": cmd},
                       tool_response={"exitCode": 1, "output": "https://github.com/example/alpha/issues/41\n"},
                       error="command failed")
        self.assertIn("alpha control adopt 41", calls_file.read_text().splitlines())
        self.assertEqual(start_file.read_text().strip(), "queue")
        self.assertIn("Held in Conveyor (alpha: 41)", adopted["hookSpecificOutput"]["additionalContext"])

    def _two_project_filing_setup(self):
        """Set up alpha (session cwd) and beta (per-command target) with a beta-only body file."""
        self.interactive_engine()
        alpha = Path(common.CONVEYOR_MAIN)
        beta = Path(alpha.parent, "beta")
        beta.mkdir()
        beta.chmod(0o755)
        subprocess.run(["git", "init", "-q", str(beta)], check=True)
        (beta / ".conveyor").mkdir()
        (beta / ".conveyor/project.json").write_text("{}\n")
        (beta / "beta-body.md").write_text(
            "Benefit: targets beta from command cwd.\n## Done when\n- The issue targets beta.\n"
        )
        Path(self.t, "conveyor/host.json").write_text(json.dumps({
            "records": [{"repo": "alpha", "main": str(alpha)}, {"repo": "beta", "main": str(beta)}],
        }))
        Path(common.FD).mkdir(exist_ok=True)
        Path(common.MARK).write_text("s1\n")
        starts = {name: Path(self.t, f"start-{name}") for name in ("alpha", "beta")}
        for path in starts.values():
            path.write_text("queue\n")
        calls_file = Path(self.t, "calls")
        os.environ["CONVEYOR_FOREMAN_ASK"] = (
            f'echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> {calls_file}; '
            f'sf={self.t}/start-"$CONVEYOR_REPO"; '
            f'case $CONVEYOR_CMD in '
            f'control) printf \'{{"start":"%s"}}\\n\' "$(cat "$sf")" ;; '
            f"'control start queue'*) [ \"$CONVEYOR_REPO\" = beta ] && exit 1; echo queue > \"$sf\" ;; "
            f"'control start '*) set -- $CONVEYOR_CMD; echo \"$3\" > \"$sf\" ;; "
            f"'control adopt'*) echo '{{\"held\":[42]}}' ;; "
            f"'plugin-issue --judge') echo 'project: own code' ;; esac"
        )
        return starts, calls_file, "gh issue create --title Example --body-file beta-body.md"

    def test_antigravity_filing_cwd_propagation(self):
        """Antigravity PreToolUse and PostToolUse must propagate resolved per-command Cwd into filing payloads."""
        # Bug caught (#3778): agy-hook.sh dropped resolved Cwd before filing_hook, holding the wrong project and
        # failing relative --body-file lookup in PreToolUse, and misclassifying left-held records in PostToolUse.
        starts, calls_file, cmd = self._two_project_filing_setup()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)

        # Only the installed agy hook exercises Cwd->workdir mapping and filing-hook dispatch end-to-end.
        def hook(event, **fields):
            payload = dict(conversationId="s1", cwd=common.CONVEYOR_MAIN, transcriptPath="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        tool = {"name": "run_command", "id": "wd1", "args": {"CommandLine": cmd, "Cwd": "../beta"}}
        self.assertEqual(hook("PreToolUse", toolCall=tool), {"decision": "allow"})
        self.assertEqual(starts["alpha"].read_text().strip(), "queue")
        self.assertEqual(starts["beta"].read_text().strip(), "held")

        reply = hook("PostToolUse", toolCall=tool,
                     toolResponse={"output": "Created\nhttps://github.com/example/beta/issues/42\n"})
        self.assertIn("beta control adopt 42", calls_file.read_text().splitlines())
        msg = reply["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn("The filing left beta as it set them", msg)
        self.assertNotIn("another filing set held", msg)
        self.assertIn("control start queue", msg)

    def test_codex_filing_cwd_propagation(self):
        """Codex PreToolUse and PostToolUse must propagate resolved per-command workdir into filing payloads."""
        # Bug caught (#3778): codex-hook.sh dropped resolved workdir before research_filing_hook, holding the wrong
        # project and failing relative --body-file lookup in PreToolUse, and misclassifying left-held records in PostToolUse.
        starts, calls_file, cmd = self._two_project_filing_setup()
        os.environ["CONVEYOR_CODEX_CMD"] = str(Path(self.t, "missing"))
        launcher, error = common_claim.codex_hook_launcher()
        self.assertFalse(error)

        # Only the installed Codex hook exercises workdir resolution and filing-hook dispatch end-to-end.
        def hook(event, **fields):
            payload = dict(session_id="s1", cwd=common.CONVEYOR_MAIN, transcript_path="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        ti = {"command": cmd, "workdir": "../beta"}
        self.assertEqual(hook("PreToolUse", tool_name="Bash", tool_use_id="wd1", tool_input=ti), {})
        self.assertEqual(starts["alpha"].read_text().strip(), "queue")
        self.assertEqual(starts["beta"].read_text().strip(), "held")

        reply = hook("PostToolUse", tool_name="Bash", tool_use_id="wd1", tool_input=ti,
                     tool_response={"output": "Created\nhttps://github.com/example/beta/issues/42\n"})
        self.assertIn("beta control adopt 42", calls_file.read_text().splitlines())
        self.assertEqual(reply["decision"], "block")
        msg = reply["reason"]
        self.assertIn("The filing left beta as it set them", msg)
        self.assertNotIn("another filing set held", msg)
        self.assertIn("control start queue", msg)


if __name__ == "__main__":
    unittest.main()
