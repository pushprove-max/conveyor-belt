# SPDX-License-Identifier: Apache-2.0
"""One agy stream per Foreman step, with no inherited tools."""
import json
import os
import tempfile
from pathlib import Path

from .. import compact, nofollow
from ..agymodel import EFFORT_SUFFIX
from . import client, step

MIN_VERSION = (1, 5, 25)
_STEPS = {
    "user_input": ("RUNNING", "DONE"),
    "thinking": ("RUNNING", "DONE"),
    "agent_response": ("RUNNING", "ACTIVE", "DONE"),
    "system_message": ("DONE",),
}
_ARGS = ["-p", "", "--input-format", "stream-json", "--output-format", "stream-json",
         "--disable-slash-commands", "--sandbox", "--print-timeout", "300s", "--settings", "settings.json"]
_DENY = """printf '%s\\n' '{"decision":"deny","reason":"Use a Foreman request."}'"""


def _empty_mcp_config(home, path):
    try:
        with nofollow.directory(home, ".gemini/config") as dir_fd:
            raw = nofollow.read_regular_file(dir_fd, path.name, step.MAX_BYTES, label=str(path))
    except FileNotFoundError:
        return True
    except (OSError, ValueError):
        return False
    if not raw.strip(b" \t\r\n"):
        return True
    try:
        data = json.loads(raw.decode("utf-8"), object_pairs_hook=step._unique, parse_constant=step._invalid_number)
    except (ValueError, RecursionError, step.Pause):
        return False
    if not isinstance(data, dict) or set(data) - {"mcpServers"}:
        return False
    servers = data.get("mcpServers", {})
    return isinstance(servers, dict) and all(
        isinstance(entry, dict) and entry.get("disabled") is True for entry in servers.values()
    )


def _isolated(env):
    root = Path(env["HOME"], ".gemini")
    config = root / "config"
    for path in (root, config, root / "antigravity-cli"):
        if path.is_symlink():
            raise step.Pause(f"Use a private directory at {path}.")
    for name in ("hooks.json", "plugins"):
        if os.path.lexists(config / name):
            raise step.Pause(f"Remove {config / name} from the private Foreman profile.")
    mcp = config / "mcp_config.json"
    if os.path.lexists(mcp) and not _empty_mcp_config(env["HOME"], mcp):
        raise step.Pause(f"Remove {mcp} from the private Foreman profile.")


def _event(line, sid):
    event = json.loads(line, object_pairs_hook=step._unique, parse_constant=step._invalid_number)
    if not isinstance(event, dict) or "error" in event:
        raise step.Pause("Invalid agy event")
    kind = event.get("event")
    if kind not in ("init", "step_update", "result"):
        raise step.Pause("Unexpected agy event")
    data = event.get(kind, {})
    if not isinstance(data, dict) or "error" in data:
        raise step.Pause("Invalid agy event data")
    for part in (event, data):
        if "conversation_id" in part:
            value = part["conversation_id"]
            if not step.valid_id(value) or sid is not None and sid != value:
                raise step.Pause("Unexpected agy conversation")
            sid = value
    return kind, data, sid


class Antigravity:
    cli = "antigravity"

    def __init__(self, path, model=None, effort=None):
        self.path = path
        self.model = model
        self.effort = effort
        self.command = client.command(path)

    def _probe(self, cwd, env, *args, auth=False):
        _isolated(env)
        return client.probe(self, cwd, env, *args, auth=auth)

    def _check(self, cwd, env):
        version = self._probe(cwd, env, "--version")
        if not client.version_allowed(self.cli, version, MIN_VERSION):
            raise step.Pause("Antigravity Foreman unavailable for this version. Use conveyor.sh foreman --cli claude.")
        self._probe(cwd, env, "usage", "--json", auth=True)
        _isolated(env)

    def exists(self, native, env):
        with tempfile.TemporaryDirectory(dir=client.scratch_root()) as cwd:
            listing = self._probe(cwd, env, "conversations", "list", "--limit", "0")
        return step.valid_id(native) and any(row.split()[:1] == [native] for row in listing.decode().splitlines())

    def argv(self, native):
        if native is not None and not step.valid_id(native):
            raise step.Pause("Invalid agy conversation ID")
        model = ["--model", self.model] if self.model else []
        effort = []
        if self.effort:
            match = EFFORT_SUFFIX.match(self.model or "")
            if not (match and match.group(1) != self.effort):
                effort = ["--effort", self.effort]
        return [*self.command, *_ARGS, *model, *effort] + (["--conversation", native] if native else [])

    def inspect(self, argv, cwd, env):
        native = argv[-1] if argv[-2] == "--conversation" else None
        if argv != self.argv(native):
            raise step.Pause("Unexpected agy command")
        self._check(cwd, env)
        if native and not self.exists(native, env):
            raise step.Pause("Conversation missing from this profile. Start again with --new.")
        _isolated(env)
        agents = Path(cwd, ".agents")
        agents.mkdir(mode=0o700)
        with (agents / "hooks.json").open("x") as f:
            hook = {"type": "command", "command": _DENY}
            json.dump({"foreman": {"PreToolUse": [{"matcher": "*", "hooks": [hook]}]}}, f)
        with Path(cwd, "settings.json").open("x") as f:
            json.dump({"notifications": False, "historySize": 0}, f)
        return {"authenticated": True, "deny_all": True, "tools": [], "cwd": cwd, "env": env}

    @staticmethod
    def attach(argv, prompt, path):
        return argv, f"{prompt}\n@{Path(path).name}"

    def envelope(self, argv, prompt):
        sid = argv[-1] if argv[-2] == "--conversation" else "new"
        content = f"Antigravity (agy), conversation {sid}.\n{prompt}"
        return json.dumps({"event": "user", "message": {"content": content}}) + "\n"

    @staticmethod
    def events(output):
        sid = final = None
        for line in output.splitlines():
            kind, data, sid = _event(line, sid)
            if kind == "step_update":
                step_type = data.get("step_type")
                if not isinstance(step_type, str) or data.get("state") not in _STEPS.get(step_type, ()):
                    raise step.Pause("Unexpected agy tool or step")
                final = None
            elif kind == "result":
                if data.get("status") != "SUCCESS" or not isinstance(data.get("response"), str):
                    raise step.Pause("Unsuccessful agy result")
                final = data["response"]
            elif final is not None:
                raise step.Pause("Unexpected agy restart")
        if not sid or final is None:
            raise step.Pause("Incomplete agy turn")
        yield {"id": sid, "finished": True, "text": final, "error": False}


def connect(path, model=None, effort=None, tokens=""):
    driver = Antigravity(path, model=model, effort=effort)
    if tokens:
        driver.command.insert(1, f"{compact.AGY}={tokens}")
    with tempfile.TemporaryDirectory(dir=client.scratch_root()) as cwd:
        driver._check(cwd, client.profile(driver.cli))
    return driver, lambda request: None
