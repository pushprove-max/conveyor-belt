# SPDX-License-Identifier: Apache-2.0
"""OpenCode v2 in the Foreman's private profile."""
import json
import tempfile

from . import client, step

MIN_VERSION = (2, 4, 0)
_POLICY = '{"permission":{"*":"deny","question":"deny"},"plugin":[],"autoupdate":false}'


def _id(value):
    if not step.valid_id(value) or not value.startswith("ses_") or len(value) == 4:
        raise step.Pause("Invalid OpenCode session ID")
    return value


def _json(data):
    return json.loads(data, object_pairs_hook=step._unique, parse_constant=step._invalid_number)


class OpenCode:
    cli = "opencode"

    def __init__(self, path, model=None, effort=None):
        self.path = path
        self.model = model
        self.effort = effort
        self.command = client.command(path)
        self.command[-1:-1] = ["OPENCODE_DISABLE_PROJECT_CONFIG=1", "OPENCODE_DISABLE_CLAUDE_CODE=1",
                               f"OPENCODE_CONFIG_CONTENT={_POLICY}"]

    def _check(self, cwd, env):
        version = client.probe(self, cwd, env, "--version")
        if not client.version_allowed(self.cli, version, MIN_VERSION):
            raise step.Pause("OpenCode Foreman unavailable for this version. Use conveyor.sh foreman --cli claude.")
        sources = _json(client.probe(self, cwd, env, "--standalone", "debug", "config"))
        permissions = [{"action": key, "resource": "*", "effect": "deny"} for key in ("*", "question")]
        if sources != [{"type": "directory", "path": env["XDG_CONFIG_HOME"] + "/opencode"},
                       {"type": "document", "info": {"update": "disable", "permissions": permissions, "plugins": []}}]:
            raise step.Pause("Unexpected OpenCode configuration. Use conveyor.sh foreman --cli claude.")
        auth = _json(client.probe(self, cwd, env, "--standalone", "auth", "list", "--format", "json"))
        if not isinstance(auth, list) or not any(
            isinstance(row, dict) and isinstance(row.get("connections"), list)
            and any(isinstance(c, dict) and (
                (c.get("type") == "credential" and c.get("id"))
                or (c.get("type") == "env" and c.get("name") in client.API_KEYS and env.get(c["name"]))
            ) for c in row["connections"])
            for row in auth
        ):
            raise client.login_required(self.cli, env)

    def exists(self, native, env):
        sid = _id(native)
        with tempfile.TemporaryDirectory(dir=client.scratch_root()) as cwd:
            rows = _json(client.probe(self, cwd, env, "--standalone", "session", "list", "--format", "json",
                                      "--max-count", "2147483647"))
        return isinstance(rows, list) and any(isinstance(row, dict) and row.get("id") == sid for row in rows)

    def argv(self, native):
        spec = f"{self.model}#{self.effort}" if (self.model and self.effort) else self.model
        model = ["-m", spec] if spec else []
        tail = [] if native is None else ["--session", _id(native)]
        return [*self.command, "run", "--standalone", "--format", "json", *model, *tail]

    def inspect(self, argv, cwd, env):
        native = argv[-1] if argv[-2] == "--session" else None
        if argv != self.argv(native):
            raise step.Pause("Unexpected OpenCode command")
        self._check(cwd, env)
        # A wake can arrive long after launch. OpenCode can recreate a missing ID.
        if native and not self.exists(native, env):
            raise step.Pause("Conversation missing from this profile. Start again with --new.")
        return {"authenticated": True, "deny_all": True, "tools": [], "cwd": cwd, "env": env}

    def events(self, output):
        sid = None
        parts = []
        completed = False
        for line in output.splitlines():
            event = _json(line)
            if not isinstance(event, dict) or completed or "error" in event:
                raise step.Pause("Invalid OpenCode event")
            kind, part = event.get("type"), event.get("part")
            current = _id(event.get("sessionID"))
            if not isinstance(part, dict) or "error" in part or part.get("sessionID", current) != current:
                raise step.Pause("Invalid OpenCode part")
            if sid is None and kind == "step_start" and part.get("type") == "step-start":
                sid = current
            elif sid != current:
                raise step.Pause("Unexpected OpenCode session")
            elif kind == "text" and part.get("type") == "text" and isinstance(part.get("text"), str):
                parts.append(part["text"])
            elif kind == "step_finish" and part.get("type") == "step-finish" and part.get("reason") == "stop":
                completed = True
            else:
                raise step.Pause("Failed or unexpected OpenCode step")
        if not completed or not parts:
            raise step.Pause("Incomplete OpenCode response")
        yield {"id": sid, "finished": True, "text": "".join(parts), "error": False}


def connect(path, model=None, effort=None):
    driver = OpenCode(path, model=model, effort=effort)
    with tempfile.TemporaryDirectory(dir=client.scratch_root()) as cwd:
        driver._check(cwd, client.profile(driver.cli))
    return driver, lambda request: None
