# SPDX-License-Identifier: Apache-2.0
"""Codex exec in the Foreman's private profile."""
import json
import os
import subprocess
import tempfile
import uuid
from pathlib import Path

from . import client, step

# Add an exact version only after the fixtures and owner-authorized live run in docs/foreman.md pass.
QUALIFIED: tuple[bytes, ...] = ()


def _object(**fields):
    return {"type": "object", "properties": fields, "required": list(fields), "additionalProperties": False}


def _array(item):
    return {"type": "array", "items": item}


_TEXT = {"type": "string"}
_INT = {"type": "integer"}
_BOOL = {"type": "boolean"}
_OPTIONAL = {"type": ["string", "null"]}
_FILE = _object(kind=_TEXT, title=_TEXT, body=_TEXT, labels=_array(_TEXT), parent=_OPTIONAL, version=_OPTIONAL)
# Structured outputs require an object at the root and all its properties to be required.
_SCHEMA = _object(request={"anyOf": [
    _object(read=_object(root=_TEXT, path=_TEXT, offset=_INT, length=_INT)),
    _object(edit=_object(path=_TEXT, old=_TEXT, new=_TEXT)),
    _object(act=_object(project=_TEXT, verb=_TEXT, args=_array({"anyOf": [_TEXT, _INT, _FILE]}), rulingId=_OPTIONAL)),
    _object(note=_object(card=_TEXT, ask=_BOOL, text=_TEXT)),
    _object(ask=_object(header=_TEXT, question=_TEXT, options=_array(_object(label=_TEXT, description=_TEXT)),
                        multiple=_BOOL)),
    _object(reply=_object(text=_TEXT)),
]})
_OFF = ("shell_tool", "unified_exec", "hooks", "plugins", "apps", "multi_agent", "view_image",
        "image_generation", "computer_use", "browser_use", "code_mode_host", "sleep_tool")
_POLICY = ["exec", "--ignore-user-config", "--ignore-rules", "--strict-config", "--skip-git-repo-check",
           "--sandbox", "read-only", "-c", 'approval_policy="never"', "-c", 'web_search="disabled"',
           "-c", "mcp_servers={}", *(arg for feature in _OFF for arg in ("--disable", feature)),
           "--output-schema", "request.json"]


def _id(value):
    if not step.valid_id(value) or str(uuid.UUID(value)) != value:
        raise step.Pause("Invalid Codex thread ID")
    return value


def _message(item):
    if not isinstance(item, dict) or "error" in item or item.get("type") not in ("reasoning", "agent_message"):
        raise step.Pause("Unexpected Codex tool or item")
    if item["type"] == "reasoning" or item.get("phase") == "commentary":
        return None
    if item.get("phase") not in (None, "final_answer") or not isinstance(item.get("text"), str):
        raise step.Pause("Invalid Codex message")
    return item["text"]


class Codex:
    cli = "codex"

    def __init__(self, path):
        bindir = client._outside_checkout(os.path.dirname(path))
        client._outside_checkout(path)
        self.path = path
        self.command = ["/usr/bin/env", f"PATH={os.defpath}{os.pathsep}{bindir}", path]

    def _check(self, cwd, env):
        try:
            for args in (["--version"], ["login", "status"]):
                result = subprocess.run([*self.command, *args], cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                                        capture_output=True, timeout=10, check=True)
                if args == ["--version"] and result.stdout.removesuffix(b"\n") not in QUALIFIED:
                    raise step.Pause("Codex Foreman unavailable for this version. Use conveyor.sh foreman --cli claude.")
        except (OSError, subprocess.SubprocessError) as exc:
            raise step.Pause("codex cannot start. Sign in to the private profile with\n"
                             + client.login(self.cli, self.path)) from exc

    def exists(self, native, env):
        sid = _id(native)
        return any(p.is_file() and not p.is_symlink() for p in
                   Path(env["CODEX_HOME"], "sessions").glob(f"*/*/*/rollout-*-{sid}.jsonl"))

    def argv(self, native):
        tail = ["resume", "--json", _id(native), "-"] if native is not None else ["--json", "-"]
        return [*self.command, *_POLICY, *tail]

    def inspect(self, argv, cwd, env):
        if argv != self.argv(None if argv[-2] == "--json" else argv[-2]):
            raise step.Pause("Unexpected Codex command")
        self._check(cwd, env)
        with open(Path(cwd, "request.json"), "x", encoding="utf-8") as f:
            json.dump(_SCHEMA, f)
        return {"authenticated": True, "deny_all": True, "tools": [], "cwd": cwd, "env": env}

    def events(self, output):
        sid = final = None
        started = completed = False
        for line in output.splitlines():
            event = json.loads(line, object_pairs_hook=step._unique, parse_constant=step._invalid_number)
            if not isinstance(event, dict) or completed or "error" in event:
                raise step.Pause("Invalid Codex event")
            kind = event.get("type")
            if sid is None and kind == "thread.started":
                sid = _id(event.get("thread_id"))
            elif not sid or event.get("thread_id", sid) != sid:
                raise step.Pause("Unexpected Codex thread")
            elif not started and kind == "turn.started":
                started = True
            elif started and kind == "item.completed":
                final = _message(event.get("item"))
            elif started and kind == "turn.completed":
                completed = True
            else:
                raise step.Pause("Failed or unexpected Codex event")
        if not completed or not isinstance(final, str):
            raise step.Pause("Incomplete Codex turn")
        data = json.loads(final, object_pairs_hook=step._unique, parse_constant=step._invalid_number)
        if not isinstance(data, dict) or data.keys() != {"request"}:
            raise step.Pause("Expected one Codex request")
        yield {"id": sid, "finished": True, "text": json.dumps(data["request"]), "error": False}


def connect(path):
    driver = Codex(path)
    with tempfile.TemporaryDirectory(dir=client.scratch_root()) as cwd:
        driver._check(cwd, client.profile(driver.cli))
    return driver, lambda request: None
