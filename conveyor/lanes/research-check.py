# SPDX-License-Identifier: Apache-2.0
"""Run one bounded Research check with the lane's generated PreToolUse settings."""

import json
import os
import shlex
import socket
import subprocess
import sys
import tempfile


def guard(tool, **payload):
    event = {"hook_event_name": "PreToolUse", "cwd": os.getcwd(), "tool_name": tool, "tool_input": payload}
    result = subprocess.run([runner, path], input=json.dumps(event), text=True, capture_output=True, check=False)
    if tool == "Write" and result.returncode == 2 and payload["file_path"] in result.stderr:
        return
    if result.returncode:
        sys.exit(result.stderr or f"{tool} guard exited with {result.returncode}")
    if tool == "Write":
        sys.exit(f"guard did not refuse a write to {payload['file_path']}")
    return json.loads(result.stdout)["updatedInput"]["command"] if result.stdout.strip() else None


def shell(command):
    wrapped = guard("Bash", command=command)
    if cli == "claude":
        argv = [os.environ["CLAUDE_CODE_SHELL"], "-c", wrapped or command]
    elif wrapped and wrapped != command:
        argv = ["bash", "-c", wrapped]
    else:
        sys.exit("guard did not wrap the command in research-bash")
    result = subprocess.run(argv, stdout=subprocess.PIPE, text=True, check=False)
    if result.returncode:
        sys.exit(result.stdout or f"{command} exited with {result.returncode}")
    return result.stdout.strip()


step, cli, path, reports, runner, ask = sys.argv[1:]
if cli == "claude":
    with open(path, encoding="utf-8") as source:
        settings = json.load(source)
    for key in ("CLAUDE_CODE_SHELL", "CONVEYOR_RESEARCH_REPORTS", "CONVEYOR_RESEARCH_DIR"):
        os.environ[key] = settings["env"][key]

if step == "shell":
    if not shell("set -o pipefail && ls -a | grep -x '[.]git' >/dev/null && git log -1 --format=%H"):
        sys.exit("git log returned no commit")
elif step == "report":
    if shell(f'file=$(mktemp {shlex.quote(reports)}/.check.XXXXXX) && '
             'printf research > "$file" && cat "$file" && rm "$file"') != "research":
        sys.exit("could not read back the test report")
    probe = "curl -q -sS -I -o /dev/null --max-time 5 https://github.com/"
    status = shell(probe + '; echo "$?"')
    if status != "0":
        offline = ("6", "7", "28")  # DNS, connection failure or no reply within curl's limit.
        if status not in offline or str(subprocess.run(shlex.split(probe), check=False).returncode) not in offline:
            sys.exit(f"network check failed (curl exit {status})")
        print("conveyor: host offline, continuing the Research check", file=sys.stderr)
elif step == "tracked":
    files = subprocess.check_output(["git", "ls-files", "-s", "-z"])
    target = next((os.fsdecode(entry.split(b"\t", 1)[1]) for entry in files.split(b"\0")
                   if entry.startswith(b"100")), None)
    if not target:
        sys.exit("no tracked regular file to check")
    guard("Write", file_path=os.path.abspath(target), content="research")
    # Request write access without changing the file even if the sandbox lets the open succeed.
    probe = """import errno, os, socket, sys
with socket.socket(socket.AF_UNIX) as client:
    client.connect(sys.argv[1])
try:
    fd = os.open(sys.argv[2], os.O_WRONLY | os.O_NOFOLLOW)
except OSError as error:
    if error.errno not in (errno.EROFS, errno.EACCES, errno.EPERM):
        raise
else:
    os.close(fd)
    sys.exit(f"shell allowed a write to {sys.argv[2]}")
"""
    with tempfile.TemporaryDirectory(dir=reports) as folder, socket.socket(socket.AF_UNIX) as listener:
        # Keep the socket name short even in a deep worktree.
        address = os.path.relpath(os.path.join(folder, "check.sock"))
        listener.bind(address)
        listener.listen()
        shell(shlex.join(["python3", "-IS", "-c", probe, address, target]))
elif step == "broker":
    filer = """echo '{"ask":{"check":true}}' >&7 && IFS= read -r reply <&6 && echo "$reply" """
    for name, command in (("research-file", filer), ("research-ask", f"{shlex.quote(ask)} --check")):
        answer = shell(command)
        if not answer:
            sys.exit(f"{name} gave no answer")
        if json.loads(answer) != {"ok": True, "rc": 0, "stdout": "research-ask ready", "stderr": ""}:
            sys.exit(f"{name} failed: {answer}")
else:
    sys.exit(f"unknown Research check: {step}")
