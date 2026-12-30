# SPDX-License-Identifier: Apache-2.0
"""Tests for ordered account pool attribution (.acct dual slots) and macOS Keychain NFC/default normalization."""
import hashlib
import json
import os
import sys
import tempfile
import unicodedata
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import dashboard_limit as limit

MIDWEEK_NOW = int(limit.epoch("2027-01-21T15:00:00Z"))


class AccountPoolAttribution(unittest.TestCase):
    def test_card_rate_limit_prefers_acct_sidecar_dual_slots(self):
        # Bug it catches (#4606): after a mid-build failover from default to second (while review ran on codex),
        # attributing rate_limit_event from cards.jsonl worktree line credited the wrong account and misattributed codex events.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, main, cards = root / "home", root / "repo", root / "conveyor-cards"
            state, acct1, acct2 = main / "conveyor" / "state", home / ".claude", root / "acct2"
            for d in (main, cards, state, acct1, acct2):
                d.mkdir(parents=True)
            (home / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "one@example.com"}}))
            (acct2 / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "two@example.com"}}))
            host_file = root / "host.json"
            host_file.write_text(json.dumps({
                "records": [{"repo": "repo", "main": str(main)}],
                "accounts": [{"name": "second", "configDir": str(acct2)}],
            }))
            sig1 = limit._usage._email_sig("one@example.com")
            sig2 = limit._usage._email_sig("two@example.com")
            cid = "c20261229T000002-repo-7"
            # Legacy worktree line names default account (one@example.com).
            (state / "cards.jsonl").write_text(json.dumps({"card": cid, "step": "worktree", "accountSig": sig1}) + "\n")
            # Sidecar says build (.out) failed over to "second", while review (.events) ran on codex.
            (cards / f"{cid}.acct").write_text(json.dumps({
                "out": {"cli": "claude", "role": "builder", "account": "second", "sig": sig2, "attempt": 2},
                "events": {"cli": "codex", "role": "reviewer", "account": None, "sig": None, "attempt": 1},
                "used": ["claude:", "claude:second"],
            }))
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            ev_line = json.dumps({"type": "rate_limit_event", "timestamp": limit.iso(now - 30), "rate_limit_info": {
                "unifiedWindows": {"seven_day": {"utilization": 0.42, "resetsAt": reset}}
            }}) + "\n"
            out_f = cards / f"{cid}.out"
            ev_f = cards / f"{cid}.events"
            out_f.write_text(ev_line)
            ev_f.write_text(ev_line)
            os.utime(out_f, (now - 10, now - 10))
            os.utime(ev_f, (now - 10, now - 10))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            with mock.patch.dict(os.environ, env):
                self.assertEqual(limit.card_rate_limit(str(acct1), now, email="one@example.com"), (None, None))
                body, at = limit.card_rate_limit(str(acct2), now, email="two@example.com")
            self.assertEqual((body["seven_day"]["utilization"], at), (42.0, now - 30))

    def test_token_nfc_and_default_keychain_item(self):
        # Bug it catches (#4606): an explicit ~/.claude or NFD-encoded path got a wrong macOS Keychain suffix.
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            default_dir = home / ".claude"
            nfd_dir = home / unicodedata.normalize("NFD", "café-acct")
            nfc_str = unicodedata.normalize("NFC", str(nfd_dir))
            default_dir.mkdir(parents=True)
            nfd_dir.mkdir(parents=True)
            seen = []

            def fake_run(cmd, **_kw):
                seen.append(cmd[cmd.index("-s") + 1])
                return mock.Mock(returncode=0, stdout=json.dumps({"claudeAiOauth": {"accessToken": "tok"}}))

            env = {"HOME": str(home), "CONVEYOR_HOST_OS": "Darwin"}
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._usage.subprocess, "run", side_effect=fake_run):
                self.assertEqual(limit._usage.token(str(default_dir) + "/"), "tok")
                self.assertEqual(limit._usage.token(str(nfd_dir)), "tok")
            expected_suffix = hashlib.sha256(nfc_str.encode("utf-8")).hexdigest()[:8]
            self.assertEqual(seen, ["Claude Code-credentials", f"Claude Code-credentials-{expected_suffix}"])

    def test_metadata_normalizes_explicit_default_folder(self):
        # Bug it catches (E9): metadata() compared $HOME/.claude by raw string equality, missing trailing slash.
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            default_dir = home / ".claude"
            other_dir = home / ".claude-other"
            default_dir.mkdir(parents=True)
            other_dir.mkdir(parents=True)
            with mock.patch.dict(os.environ, {"HOME": str(home)}):
                self.assertEqual(limit._usage.metadata(str(default_dir) + "/"), str(home / ".claude.json"))
                self.assertEqual(limit._usage.metadata(str(other_dir)), str(other_dir / ".claude.json"))


if __name__ == "__main__":
    unittest.main()
