# SPDX-License-Identifier: Apache-2.0
"""Run one Fast lane command through the interactive CLI's PreToolUse hook."""

import json
import os
import subprocess
import sys
from pathlib import Path

cli, command = sys.argv[1:]
root = Path(__file__).resolve().parents[2]
hooks = root / "hooks"
cwd = os.getcwd()
sid = f"fast-check-{os.getpid()}"
event = {"cwd": cwd, "session_id": sid, "hook_event_name": "PreToolUse",
         "tool_name": "Bash", "tool_input": {"command": command}}
if cli == "claude":
    os.environ.update(CLAUDE_PLUGIN_ROOT=str(root), CONVEYOR_PROJECT_DIR=cwd)
    args = [root / "conveyor/opencode/guard.sh", hooks / "hooks.json"]
elif cli == "antigravity":
    event = {"cwd": cwd, "conversationId": sid,
             "toolCall": {"name": "run_command", "args": {"CommandLine": command}}}
    args = [hooks / "agy-hook.sh", "PreToolUse"]
elif cli == "opencode":
    args = [hooks / "opencode-hook.sh", "pretool"]
else:
    args = [hooks / "codex-hook.sh", "PreToolUse"]

result = subprocess.run(["bash", *args], input=json.dumps(event), capture_output=True, text=True, check=False)
if result.returncode and not (result.returncode == 2 and cli in ("claude", "opencode")):
    sys.exit(result.stderr or f"{cli} hook exited with {result.returncode}")
reply = json.loads(result.stdout or "{}")
answer = reply.get("hookSpecificOutput", reply)
decision = answer.get("permissionDecision", answer.get("decision"))
if result.returncode or decision in ("deny", "block"):
    reason = answer.get("permissionDecisionReason") or answer.get("reason") or result.stderr
    if command == "git push" and "never pushes" in reason:
        sys.exit(0)
    sys.exit(reason or f"{cli} hook refused the command")
if command == "git push":
    sys.exit(f"{cli} hook did not refuse git push")
if decision not in (None, "allow"):
    sys.exit(f"{cli} hook returned {decision}")
if "updatedInput" in answer:
    command = answer["updatedInput"]["command"]
elif "overwrite" in answer:
    command = answer["overwrite"]["CommandLine"]
os.execlp("bash", "bash", "-eo", "pipefail", "-c", command)
