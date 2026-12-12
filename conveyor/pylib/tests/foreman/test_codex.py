# SPDX-License-Identifier: Apache-2.0
"""Qualify the Codex exec JSON stream against the terminal turn reader."""
import io
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import (
    actions,
    common,
    common_claim,
    files,
    history,
    main,
    note,
    picker,
    run,
    step,
    terminal,
)
from pylib.tests.foreman.common_fixture import Base

# stub: only a separate CLI sees the resumed argv, private cwd and EOF after the picker answer.
CLI = r'''
import json, os, sys
from pathlib import Path

args = sys.argv[1:]
if args == ["--version"]:
    print("codex-cli 0.177.3")
    sys.exit()
if args == ["login", "status"]:
    sys.exit()
home = Path(os.environ["CODEX_HOME"])
assert home == Path.home() / ".codex" and home.parent.name == "codex"
assert "OPENAI_API_KEY" not in os.environ
assert args[0] == "exec" and args[args.index("--sandbox")+1] == "read-only"
assert "--ignore-user-config" in args and "--dangerously-bypass-hook-trust" not in args
assert "shell_tool" in args and "hooks" in args and "mcp_servers={}" in args
schema = json.loads(Path(args[args.index("--output-schema")+1]).read_text())
assert schema["properties"]["request"]["anyOf"]
prompt = sys.stdin.read()
sid = "01931234-abcd-7000-8000-000000000001"
print(json.dumps({"type":"thread.started", "thread_id":sid}))
print('{"type":"turn.started"}')
def message(request):
    print(json.dumps({"type":"item.completed", "item":{"type":"agent_message",
                     "text":json.dumps({"request":request})}}))
message({"reply":{"text":"progress"}})
if "resume" in args:
    assert args[-4:] == ["resume", "--json", sid, "-"]
    assert json.loads(prompt.splitlines()[-1])["pick"]["answer"] == "Wait"
    message({"reply":{"text":"Waiting"}})
else:
    assert args[-2:] == ["--json", "-"]
    folder = home / "sessions/2026/01/01"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / f"rollout-2026-01-01T00-00-00-{sid}.jsonl").touch()
    message({"ask":{"header":"Timing", "question":"Used 500,000 reasoning tokens. Start now?", "multiple":False,
                    "options":[{"label":"Start","description":"Begin now"},
                               {"label":"Wait","description":"Begin later"}]}})
if prompt.endswith("fail"):
    print('{"type":"turn.failed","error":{"message":"failed"}}')
elif prompt.endswith("tool"):
    print('{"type":"item.completed","item":{"type":"command_execution"}}')
    print('{"type":"turn.completed"}')
elif not prompt.endswith("unfinished"):
    print('{"type":"turn.completed"}')
'''


class Codex(Base):
    def test_note_and_reply(self):
        """Token counts must survive actions, edits, notes and replies, while a credential pauses the turn."""
        os.environ["XDG_STATE_HOME"] = self.t
        self.host({})
        card = "c20261212T063917-project-7"
        line = "Checking reasoning token usage."
        text = "Card c1 landed. It used 12,000 tokens."
        edit = {"path": "state.md", "old": "", "new": text}
        act = {"project": "project", "verb": "procedures", "args": ["Reasoning tokens"], "rulingId": None}
        requests = [{"act": act}, {"edit": edit},
                    {"note": {"card": card, "ask": False, "text": line}}, {"reply": {"text": text}},
                    {"note": {"card": card, "ask": False, "text": "token=private-value"}}]
        events = [[{"id": "a-1", "finished": True, "error": False, "text": json.dumps(r)}] for r in requests]
        driver = mock.Mock(cli="codex")
        driver.events.side_effect = events
        with common_claim.terminal_claim("codex", ""), mock.patch.object(step, "_next"), \
                mock.patch.object(main, "member", return_value=common.CONVEYOR_MAIN), \
                mock.patch.object(actions, "guard"), mock.patch.object(actions, "procedures", return_value=(0, "ok")) as read, \
                mock.patch.object(files, "edit", return_value="saved") as save, \
                mock.patch.object(note, "write", return_value=0) as write, \
                mock.patch("sys.stdout", io.StringIO()) as out, mock.patch("sys.stderr", io.StringIO()) as err:
            self.assertEqual(step.turn(driver, "go", lambda request: None), "a-1")
            self.assertEqual(out.getvalue().strip(), text)
            read.assert_called_once_with(act["args"])
            save.assert_called_once_with(edit)
            self.assertIsNone(step.turn(driver, "next", lambda request: None))
            self.assertIn("Remove credentials", err.getvalue())
            write.assert_called_once_with(common_claim.terminal_sid, card, "--does", line)

    def test_question_and_failure(self):
        """Only a completed question, even about reasoning tokens, may resume through the picker."""
        os.environ.update(XDG_STATE_HOME=self.t, OPENAI_API_KEY="inherited")
        binary = Path(self.t, "codex")
        binary.write_text(f"#!{sys.executable}\n" + CLI)
        binary.chmod(0o700)
        with mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN), common_claim.terminal_claim("codex", "") as mark:
            driver, reader = terminal.DRIVERS["codex"](str(binary))
            with mock.patch.object(history.History, "dispatch") as dispatch:
                for prompt in ("fail", "tool", "unfinished"):
                    self.assertIsNone(step.turn(driver, prompt, reader))
                dispatch.assert_not_called()
            record = {"mark": mark, "root": run.MAIN, "cli": "codex", "nativeId": None}
            decision = {"question": "Used 500,000 reasoning tokens. Start now?", "answeredAt": None, "id": "q", "askedAt": "today"}
            ruling = {"id": "r", "answer": "Wait", "annotations": None}
            with mock.patch.object(picker, "_call", side_effect=["", json.dumps(decision), json.dumps(ruling)]), \
                    mock.patch.object(picker, "_input", return_value=(["Wait"], "")) as pick:
                sid = step.turn(driver, "start", reader, confirmed=lambda value: terminal._save(record, value))
            pick.assert_called_once()
            self.assertEqual(sid, "01931234-abcd-7000-8000-000000000001")
            saved = json.loads(Path(common.FD, "client.json").read_text())["nativeId"]
            self.assertEqual(saved, sid)
            profile = terminal.client.profile("codex")
            self.assertTrue(driver.exists(saved, profile))
            self.assertFalse(driver.exists(saved[:-1] + "2", profile))


if __name__ == "__main__":
    unittest.main()
