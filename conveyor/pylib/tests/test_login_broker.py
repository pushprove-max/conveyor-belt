# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/login_common.py
# unit: conveyor/pylib/login_accounts.py
# unit: conveyor/pylib/login_providers.py
# unit: conveyor/pylib/login_worker.py
# unit: conveyor/pylib/login_pty.py
"""Focused unit and host-fixture tests for the sign-in broker and account CLI.

Run with: PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_login_broker
"""
from __future__ import annotations

import concurrent.futures
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

from pylib import login_accounts, login_common, login_providers, login_worker


def _make_paths(root: str) -> login_common.HostPaths:
    home = os.path.join(root, "home")
    xdg_cfg = os.path.join(root, "xdg-cfg")
    xdg_data = os.path.join(root, "xdg-data")
    os.makedirs(home, mode=0o700, exist_ok=True)
    os.makedirs(os.path.join(xdg_cfg, "conveyor"), mode=0o700, exist_ok=True)
    os.makedirs(os.path.join(xdg_data, "conveyor"), mode=0o700, exist_ok=True)
    paths = login_common.host_paths({
        "HOME": home,
        "XDG_CONFIG_HOME": xdg_cfg,
        "XDG_DATA_HOME": xdg_data,
    })
    os.makedirs(paths.mach, mode=0o700, exist_ok=True)
    os.makedirs(paths.login_jobs, mode=0o700, exist_ok=True)
    return paths


def _write_json(path: str, obj: object, mode: int = 0o600) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(obj, fh)
    os.chmod(path, mode)


class TestValidatorsAndParsers(unittest.TestCase):
    # Bug caught: Claude rejected shortened stdout URLs or accepted loopback/stderr redirects.
    def test_claude_url_full_short_and_loopback_reject(self):
        full = (
            "Open this URL:\n"
            "https://claude.ai/oauth/authorize?client_id=abc&response_type=code&scope=user%3Aprofile\n"
        )
        self.assertEqual(
            login_common.parse_claude_auth_url(full),
            "https://claude.ai/oauth/authorize?client_id=abc&response_type=code&scope=user%3Aprofile",
        )
        short = "Visit https://claude.com/cai/oauth/authorize?s=opaqueToken123."
        self.assertEqual(
            login_common.parse_claude_auth_url(short),
            "https://claude.com/cai/oauth/authorize?s=opaqueToken123",
        )
        with self.assertRaises(login_common.LoginError) as ctx:
            login_common.parse_claude_auth_url(
                "https://claude.ai/oauth/authorize?client_id=abc&redirect_uri=http%3A%2F%2Flocalhost%3A54321%2Fcb"
            )
        self.assertEqual(ctx.exception.code, "invalid_url")
        with self.assertRaises(login_common.LoginError):
            login_common.parse_claude_auth_url(
                "https://claude.ai/oauth/authorize?client_id=abc&redirect_uri=http://127.0.0.1:9999/cb"
            )
        for bad_host in (
            "127.0.0.2",
            "localhost.",
            "sub.localhost",
            "[::ffff:127.0.0.1]",
            "[::1]",
            "[::]",
            "0.0.0.0",
            "0x7f000001",
            "127.1",
        ):
            enc_host = bad_host.replace("[", "%5B").replace("]", "%5D").replace(":", "%3A")
            with self.assertRaises(login_common.LoginError, msg=f"expected reject for {bad_host}") as ctx:
                login_common.validate_claude_auth_url(
                    f"https://claude.ai/oauth/authorize?client_id=abc&redirect_uri=http%3A%2F%2F{enc_host}%3A8080%2Fcb"
                )
            self.assertEqual(ctx.exception.code, "invalid_url")
        with self.assertRaises(login_common.LoginError):
            login_common.parse_claude_auth_url("http://localhost:8080/oauth/callback?code=1")
        with self.assertRaises(login_common.LoginError):
            login_common.validate_claude_auth_url("https://user:pass@claude.ai/oauth/authorize?s=1")
        with self.assertRaises(login_common.LoginError):
            login_common.validate_claude_auth_url("https://claude.ai:443/oauth/authorize?s=1")
        with self.assertRaises(login_common.LoginError):
            login_common.validate_claude_auth_url("https://claude.ai/oauth/authorize?s=1#frag")

    # Bug caught: Codex failed to strip ANSI escapes or missed device code after "one-time code".
    def test_codex_prompt_parser(self):
        raw = (
            "\x1b[1mOpen\x1b[0m https://auth.openai.com/codex/device\n"
            "Enter your one-time code:\n\x1b[32mABCD-98765\x1b[0m\n"
        )
        parsed = login_common.parse_codex_prompt(raw)
        self.assertEqual(parsed, {"url": "https://auth.openai.com/codex/device", "code": "ABCD-98765"})
        self.assertIsNone(login_common.parse_codex_prompt("https://evil.example.com/codex/device one-time code ABCD-1234"))
        self.assertIsNone(login_common.parse_codex_prompt("https://auth.openai.com/codex/device?x=1 one-time code ABCD-1234"))

    # Bug caught: Antigravity accepted non-exact callback URLs or unvalidated VALIDATION_REQUIRED URLs.
    def test_antigravity_callback_and_challenge(self):
        good = (
            "https://accounts.google.com/o/oauth2/v2/auth?"
            "client_id=test&redirect_uri=https%3A%2F%2Fantigravity.google%2Foauth-callback&response_type=code"
        )
        self.assertEqual(login_common.parse_agy_output(good), ("url", good))
        bad_cb = (
            "https://accounts.google.com/o/oauth2/auth?"
            "client_id=test&redirect_uri=http%3A%2F%2Flocalhost%3A8080%2Fcb"
        )
        with self.assertRaises(login_common.LoginError) as ctx:
            login_common.parse_agy_output(bad_cb)
        self.assertEqual(ctx.exception.code, "invalid_url")
        dup_cb = (
            "https://accounts.google.com/o/oauth2/auth?"
            "redirect_uri=https%3A%2F%2Fantigravity.google%2Foauth-callback"
            "&redirect_uri=https%3A%2F%2Fevil.example.com"
        )
        with self.assertRaises(login_common.LoginError):
            login_common.parse_agy_output(dup_cb)

        challenge = (
            "VALIDATION_REQUIRED: please verify at "
            "https://accounts.google.com/v3/signin/continue?sarp=1&scc=1"
            "&continue=https%3A%2F%2Fantigravity.google%2F&flowName=GlifWebSignIn"
        )
        kind, url = login_common.parse_agy_output(challenge)
        self.assertEqual(kind, "verification_required")
        self.assertTrue(url and url.startswith("https://accounts.google.com/v3/signin/continue?"))

        bad_param = "VALIDATION_REQUIRED https://accounts.google.com/signin/continue?sarp=1&evil=1"
        self.assertEqual(login_common.parse_agy_output(bad_param), ("verification_required", None))

        bad_cont = (
            "VALIDATION_REQUIRED https://accounts.google.com/signin/continue?"
            "continue=https%3A%2F%2Fevil.example.com%2Fphish"
        )
        self.assertEqual(login_common.parse_agy_output(bad_cont), ("verification_required", None))

    # Bug caught: pasted code accepted multi-line, control chars, empty, or oversized inputs.
    def test_pasted_code_validation_and_osc52_strip(self):
        self.assertEqual(login_common.validate_pasted_code(b"abc-123\n"), "abc-123")
        self.assertEqual(login_common.validate_pasted_code(b"abc-123\r\n"), "abc-123")
        for bad in (b"", b"\n", b"a\nb\n", b"a\x00b\n", b"a\x1bb\n", b"x" * 600, b"\xff\xfe"):
            with self.assertRaises(login_common.LoginError) as ctx:
                login_common.validate_pasted_code(bad)
            self.assertEqual(ctx.exception.code, "code_rejected")
        cleaned = login_common.strip_osc52_bytes(b"hi \x1b]52;c;c2VjcmV0\x07\x1b[32mok\x1b[0m")
        self.assertEqual(cleaned, b"hi \x1b[32mok\x1b[0m")


class TestHostJsonAndAccountRules(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="conveyor-login-test-")
        self.paths = _make_paths(self.tmp)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    # Bug caught: concurrent host.json writes lost sibling keys or did not share $HOST.lock.
    def test_concurrent_host_json_writes_lose_no_keys(self):
        _write_json(self.paths.host, {"unrelated": {"keep": True}, "dayUsd": 42})

        def update(idx: int) -> None:
            with login_accounts.host_lock(self.paths.host) as (dir_fd, fname):
                doc, mode, _ = login_accounts.read_host_doc_locked(dir_fd, fname, self.paths.host)
                doc[f"k{idx}"] = idx
                login_accounts.write_host_doc_locked(dir_fd, fname, doc, mode, self.paths.host)

        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            futs = [pool.submit(update, i) for i in range(16)]
            for f in futs:
                f.result()

        with open(self.paths.host, encoding="utf-8") as fh:
            final = json.load(fh)
        self.assertEqual(final["unrelated"], {"keep": True})
        self.assertEqual(final["dayUsd"], 42)
        for i in range(16):
            self.assertEqual(final[f"k{i}"], i)
        self.assertTrue(os.path.exists(self.paths.host + ".lock"))
        self.assertFalse(os.path.exists(os.path.join(os.path.dirname(self.paths.host), ".host.json.lock")))

    # Bug caught: reserved names, case collisions, symlinks, wrong owner, protected dirs, non-empty add, or duplicate identities passed.
    def test_registration_and_path_rejections(self):
        # Reserved names
        for cli, name in (("claude", "default"), ("claude", "Default"), ("codex", "default"), ("codex", "review"), ("codex", "Review")):
            with self.assertRaises(login_common.LoginError):
                login_accounts.validate_account_name(cli, name, "add")

        # Existing account for case collision & duplicate identity
        work_dir = os.path.join(self.paths.home, ".claude-work")
        os.makedirs(work_dir, mode=0o700)
        _write_json(os.path.join(work_dir, ".claude.json"), {"oauthAccount": {"emailAddress": "alice@example.com"}})
        _write_json(self.paths.host, {"accounts": [{"name": "work", "configDir": "~/.claude-work"}], "keep": 1})

        with self.assertRaises(login_common.LoginError):
            login_accounts.resolve_target("claude", "Work", "add", self.paths, {"accounts": [{"name": "work", "configDir": "~/.claude-work"}]})

        # Symlink target dir (including trailing slash)
        real_sym = os.path.join(self.tmp, "real-sym")
        os.makedirs(real_sym, mode=0o700)
        sym_dir = os.path.join(self.paths.home, ".claude-sym")
        os.symlink(real_sym, sym_dir)
        with self.assertRaises(login_common.LoginError):
            login_accounts.check_account_dir(sym_dir + "/", paths=self.paths, require_empty_if_exists=True)

        # Wrong owner
        other_dir = os.path.join(self.paths.home, ".claude-other")
        os.makedirs(other_dir, mode=0o700)
        real_lstat = os.lstat

        def fake_lstat(p, *a, **kw):
            st = real_lstat(p, *a, **kw)
            if p == other_dir:
                return os.stat_result((st.st_mode, st.st_ino, st.st_dev, st.st_nlink, st.st_uid + 1, st.st_gid, st.st_size, st.st_atime, st.st_mtime, st.st_ctime))
            return st

        with mock.patch("os.lstat", side_effect=fake_lstat), self.assertRaises(login_common.LoginError):
            login_accounts.check_account_dir(other_dir, paths=self.paths, require_empty_if_exists=True)

        # Protected dir inside HOSTDIR
        prot_dir = os.path.join(os.path.dirname(self.paths.host), "bad-acct")
        os.makedirs(prot_dir, mode=0o700)
        with self.assertRaises(login_common.LoginError):
            login_accounts.check_account_dir(prot_dir, paths=self.paths, require_empty_if_exists=True)

        # Non-empty add dir
        dirty = os.path.join(self.paths.home, ".claude-dirty")
        os.makedirs(dirty, mode=0o700)
        _write_json(os.path.join(dirty, "extra.json"), {"x": 1})
        with self.assertRaises(login_common.LoginError):
            login_accounts.check_account_dir(dirty, paths=self.paths, require_empty_if_exists=True)

        # Symlinked host.json rejected under host_lock
        sym_host = os.path.join(self.tmp, "sym-host.json")
        os.symlink(self.paths.host, sym_host)
        with login_accounts.host_lock(sym_host) as (dir_fd, fname), self.assertRaises(login_common.LoginError):
            login_accounts.read_host_doc_locked(dir_fd, fname, sym_host)

        # Duplicate identity rejected
        dup_sig = login_accounts.identity_sig("claude", work_dir, self.paths.home)
        with self.assertRaises(login_common.LoginError) as ctx:
            login_accounts.check_duplicate_identity(
                {"accounts": [{"name": "work", "configDir": "~/.claude-work"}]},
                "claude", "second", dup_sig, self.paths,
            )
        self.assertEqual(ctx.exception.code, "duplicate_identity")

    # Bug caught: re-auth cleared account-state.json on identity mismatch or wiped active quota limits.
    def test_reauth_identity_check_and_selective_login_mark_clear(self):
        old_sig = "1111222233334444"
        with self.assertRaises(login_common.LoginError) as ctx:
            login_accounts.check_reauth_identity(old_sig, "aaaabbbbccccdddd")
        self.assertEqual(ctx.exception.code, "identity_mismatch")

        future = int(time.time()) + 3600
        _write_json(self.paths.acct_state, {
            "claude:work": {"sig": old_sig, "why": "login", "until": future, "observedAt": future - 10, "count": 1},
            "claude:limited": {"sig": "aaaabbbbccccdddd", "why": "limit", "until": future, "observedAt": future - 10, "count": 2},
        })
        # Mismatched sig must NOT clear claude:work
        login_accounts.clear_login_mark(self.paths, "claude", "work", "9999888877776666")
        with open(self.paths.acct_state, encoding="utf-8") as fh:
            self.assertIn("claude:work", json.load(fh))
        # Matching sig clears why=='login' but preserves why=='limit'
        login_accounts.clear_login_mark(self.paths, "claude", "work", old_sig)
        login_accounts.clear_login_mark(self.paths, "claude", "limited", "aaaabbbbccccdddd")
        with open(self.paths.acct_state, encoding="utf-8") as fh:
            st = json.load(fh)
        self.assertNotIn("claude:work", st)
        self.assertIn("claude:limited", st)
        self.assertEqual(st["claude:limited"]["why"], "limit")

    # Bug caught: account list leaked emails, or account remove allowed default/referenced/uninspectable removal or deleted creds.
    def test_account_list_and_safe_remove(self):
        proj_a = os.path.join(self.tmp, "proj-a")
        proj_b = os.path.join(self.tmp, "proj-b")
        os.makedirs(os.path.join(proj_a, "conveyor", "state"), exist_ok=True)
        os.makedirs(os.path.join(proj_b, "conveyor", "state"), exist_ok=True)
        work_dir = os.path.join(self.paths.home, ".claude-work")
        os.makedirs(work_dir, mode=0o700)
        _write_json(os.path.join(work_dir, ".claude.json"), {"oauthAccount": {"emailAddress": "canary@example.com"}})
        _write_json(self.paths.host, {
            "records": [{"repo": "proj-a", "main": proj_a}, {"repo": "proj-b", "main": proj_b}],
            "accounts": [{"name": "work", "configDir": "~/.claude-work"}],
            "unrelated": "keep",
        })

        # list never leaks emails
        inv = login_accounts.list_accounts(self.paths)
        self.assertNotIn("canary@example.com", json.dumps(inv))
        self.assertEqual([x["name"] for x in inv["accounts"]["claude"]], ["default", "work"])

        # Cannot remove default
        with self.assertRaises(login_common.LoginError) as ctx:
            login_accounts.remove_account(self.paths, "claude", "default")
        self.assertEqual(ctx.exception.code, "reserved_name")

        # Referenced by control.json accountOrder -> refused, lists affected project
        _write_json(os.path.join(proj_a, "conveyor", "state", "control.json"), {"accountOrder": {"claude": ["work"]}})
        res = login_accounts.remove_account(self.paths, "claude", "work")
        self.assertFalse(res["ok"])
        self.assertEqual(res["error"], "account_in_use")
        self.assertEqual(res["affectedProjects"], ["proj-a"])

        # Clear control.json, add resumable blocked card with kept/<card>
        _write_json(os.path.join(proj_a, "conveyor", "state", "control.json"), {})
        os.makedirs(os.path.join(proj_b, "conveyor", "state", "kept", "c1"), exist_ok=True)
        with open(os.path.join(proj_b, "conveyor", "state", "cards.jsonl"), "w", encoding="utf-8") as fh:
            fh.write(json.dumps({"card": "c1", "step": "worktree", "account": "work"}) + "\n")
            fh.write(json.dumps({"card": "c1", "step": "blocked"}) + "\n")
        res = login_accounts.remove_account(self.paths, "claude", "work")
        self.assertFalse(res["ok"])
        self.assertEqual(res["affectedProjects"], ["proj-b"])

        # Corrupt control.json fails closed
        with open(os.path.join(proj_a, "conveyor", "state", "control.json"), "w", encoding="utf-8") as fh:
            fh.write("{bad json")
        res = login_accounts.remove_account(self.paths, "claude", "work")
        self.assertFalse(res["ok"])
        self.assertEqual(res["error"], "inspection_failed")
        self.assertEqual(res["uninspectableProjects"][0]["repo"], "proj-a")

        # After clearing refs and fixing JSON, removal succeeds and preserves cred dir + unrelated keys
        _write_json(os.path.join(proj_a, "conveyor", "state", "control.json"), {})
        shutil.rmtree(os.path.join(proj_b, "conveyor", "state", "kept", "c1"))
        res = login_accounts.remove_account(self.paths, "claude", "work")
        self.assertTrue(res["ok"])
        self.assertTrue(os.path.isdir(work_dir))
        with open(self.paths.host, encoding="utf-8") as fh:
            doc = json.load(fh)
        self.assertEqual(doc["accounts"], [])
        self.assertEqual(doc["unrelated"], "keep")

    # Bug caught: Antigravity ignored loop service systemd Environment= lines.
    def test_antigravity_loop_service_env(self):
        unit_dir = os.path.join(self.paths.xdg_config, "systemd", "user")
        dropin = os.path.join(unit_dir, "conveyor-machine.service.d")
        os.makedirs(dropin, exist_ok=True)
        with open(os.path.join(unit_dir, "conveyor-machine.service"), "w", encoding="utf-8") as fh:
            fh.write('[Service]\nEnvironment="DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/999/bus"\nEnvironment="XDG_DATA_HOME=/svc/data"\n')
        with open(os.path.join(dropin, "10-keyring.conf"), "w", encoding="utf-8") as fh:
            fh.write('[Service]\nEnvironment=GNOME_KEYRING_CONTROL=/svc/keyring\n')
        env, src = login_providers.loop_service_env(self.paths, {"DBUS_SESSION_BUS_ADDRESS": "ssh-bus", "PATH": "/usr/bin"})
        self.assertEqual(src, "service_unit")
        self.assertEqual(env["DBUS_SESSION_BUS_ADDRESS"], "unix:path=/run/user/999/bus")
        self.assertEqual(env["XDG_DATA_HOME"], "/svc/data")
        self.assertEqual(env["GNOME_KEYRING_CONTROL"], "/svc/keyring")

    # Bug caught: identity_sig capped .claude.json at 256 KiB, start_login/check_duplicate_identity
    # swallowed LoginError (disabling identity checks), and list_accounts crashed on corrupt default metadata.
    def test_identity_sig_large_claude_json_and_fail_closed(self):
        def_claude = os.path.join(self.paths.home, ".claude")
        os.makedirs(def_claude, mode=0o700)
        large_meta = os.path.join(self.paths.home, ".claude.json")
        _write_json(large_meta, {
            "oauthAccount": {"emailAddress": "large@example.com"},
            "padding": "x" * 300_000,
        })
        sig = login_accounts.identity_sig("claude", def_claude, self.paths.home)
        self.assertEqual(len(sig), 16)
        inv = login_accounts.list_accounts(self.paths)
        self.assertEqual(inv["accounts"]["claude"][0]["sig"], sig)

        # Corrupt default Codex auth.json must not crash list_accounts; surfaces identityError.
        def_codex = os.path.join(self.paths.home, ".codex")
        os.makedirs(def_codex, mode=0o700)
        bad_auth = os.path.join(def_codex, "auth.json")
        with open(bad_auth, "w", encoding="utf-8") as fh:
            fh.write("{corrupt")
        inv2 = login_accounts.list_accounts(self.paths)
        codex_def = inv2["accounts"]["codex"][0]
        self.assertIsNone(codex_def["sig"])
        self.assertIn("identityError", codex_def)

        # check_duplicate_identity must fail closed when an existing account's metadata is unreadable/corrupt.
        with self.assertRaises(login_common.LoginError) as ctx:
            login_accounts.check_duplicate_identity({}, "codex", "second", "1111222233334444", self.paths)
        self.assertEqual(ctx.exception.code, "invalid_input")
        self.assertIn("default", ctx.exception.message)

        # start_login reauth must fail closed when target account's auth.json is a symlink or invalid JSON.
        cx_dir = os.path.join(self.paths.home, ".codex-cx")
        os.makedirs(cx_dir, mode=0o700)
        os.symlink(os.path.join(self.tmp, "missing-target"), os.path.join(cx_dir, "auth.json"))
        _write_json(self.paths.host, {"codexAccounts": [{"name": "cx", "home": "~/.codex-cx"}]})
        fake_bin = os.path.join(self.tmp, "bin")
        os.makedirs(fake_bin, mode=0o700)
        # stub: placeholder codex binary so start_login reaches identity_sig before launching.
        codex_stub = os.path.join(fake_bin, "codex")
        with open(codex_stub, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\nexit 0\n")
        os.chmod(codex_stub, 0o700)
        with mock.patch.dict(os.environ, {"PATH": fake_bin}), self.assertRaises(login_common.LoginError) as ctx2:
            login_worker.start_login(self.paths, "codex", intent="reauth", account="cx")
        self.assertEqual(ctx2.exception.code, "invalid_input")


class TestBrokerStateGuards(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="conveyor-broker-test-")
        self.paths = _make_paths(self.tmp)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    # Bug caught: prompt remained persisted in login.json after leaving waiting phase.
    def test_prompt_erased_outside_waiting(self):
        st = {"jobId": "lg-1-abcdef12", "cli": "claude", "phase": "waiting", "prompt": {"url": "https://claude.ai/oauth/authorize?s=secret"}}
        saved = login_common.save_login_state(self.paths, st)
        self.assertIsNotNone(saved["prompt"])
        for phase in ("verifying", "committing", "succeeded", "failed", "cancelled", "expired"):
            st["phase"] = phase
            st["prompt"] = {"url": "https://claude.ai/oauth/authorize?s=secret"}
            login_common.save_login_state(self.paths, st)
            disk = login_common.read_private_json(self.paths.login_state)
            self.assertIsNotNone(disk)
            assert disk is not None
            self.assertIsNone(disk["prompt"])
            self.assertEqual(stat.S_IMODE(os.lstat(self.paths.login_state).st_mode), 0o600)

    # Bug caught: cancel succeeded during committing or corrupted active commit.
    def test_cancel_during_committing_returns_conflict(self):
        job_id = "lg-100-abcdef12"
        login_common.save_login_state(self.paths, {
            "jobId": job_id, "cli": "codex", "intent": "add", "account": "second",
            "phase": "committing", "prompt": None, "workerPid": os.getpid(),
            "workerStarted": login_common.proc_started(os.getpid()),
        })
        res = login_worker.cancel_login(self.paths, job_id=job_id)
        self.assertFalse(res["ok"])
        self.assertEqual(res["error"], "conflict_committing")

    # Bug caught: pasted code accepted twice, wrote to non-FIFO, or allowed wrong mode.
    def test_send_code_once_via_0600_fifo(self):
        job_id = "lg-200-abcdef12"
        login_common.save_login_state(self.paths, {
            "jobId": job_id, "cli": "claude", "intent": "add", "account": "work",
            "phase": "waiting", "prompt": {"url": "https://claude.ai/oauth/authorize?s=1"},
            "codeAccepted": False,
        })
        fifo = self.paths.code_fifo(job_id)
        login_worker._create_code_fifo(fifo)
        self.assertEqual(stat.S_IMODE(os.lstat(fifo).st_mode), 0o600)
        received: list[bytes] = []
        ready = threading.Event()

        def reader():
            fd = os.open(fifo, os.O_RDONLY)
            try:
                ready.set()
                received.append(os.read(fd, 128))
            finally:
                os.close(fd)

        t = threading.Thread(target=reader)
        t.start()
        ready.wait(timeout=2)
        # Invalid input rejected before opening FIFO or burning the one-shot slot.
        with self.assertRaises(login_common.LoginError) as ctx:
            login_worker.send_code(self.paths, job_id, b"bad\nline\n")
        self.assertEqual(ctx.exception.code, "code_rejected")
        # Valid code accepted once.
        res = login_worker.send_code(self.paths, job_id, b"canary-code-42\n")
        self.assertTrue(res["ok"])
        t.join(timeout=2)
        self.assertEqual(received, [b"canary-code-42\n"])
        # Second attempt rejected.
        with self.assertRaises(login_common.LoginError) as ctx2:
            login_worker.send_code(self.paths, job_id, b"second-code\n")
        self.assertEqual(ctx2.exception.code, "code_already_used")
        # Code never persisted in login.json.
        with open(self.paths.login_state, encoding="utf-8") as fh:
            self.assertNotIn("canary-code-42", fh.read())

    # Bug caught: start_login resolved agy from caller PATH instead of loop service unit PATH.
    def test_antigravity_start_uses_service_path(self):
        svc_bin = os.path.join(self.tmp, "svc-bin")
        os.makedirs(svc_bin, mode=0o700)
        agy_stub = os.path.join(svc_bin, "agy")
        with open(agy_stub, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\nexit 0\n")
        os.chmod(agy_stub, 0o700)
        unit_dir = os.path.join(self.paths.xdg_config, "systemd", "user")
        os.makedirs(unit_dir, mode=0o700)
        with open(os.path.join(unit_dir, "conveyor-machine.service"), "w", encoding="utf-8") as fh:
            fh.write(f'[Service]\nEnvironment="PATH={svc_bin}:/usr/bin:/bin"\n')
        empty_bin = os.path.join(self.tmp, "empty-bin")
        os.makedirs(empty_bin, mode=0o700)
        with mock.patch.dict(os.environ, {"PATH": empty_bin}), \
             mock.patch.object(login_worker, "_launch_detached_worker") as mlaunch:
            res = login_worker.start_login(self.paths, "antigravity", intent="reauth")
        self.assertTrue(res["ok"])
        self.assertEqual(res["cli"], "antigravity")
        mlaunch.assert_called_once()

    # Bug caught: launch-time LoginError in prepare_provider_launch left login.json stuck in starting
    # and lost the credential_store_unavailable error code.
    def test_run_worker_records_launch_login_error(self):
        job_id = "lg-250-abcdef12"
        unit_dir = os.path.join(self.paths.xdg_config, "systemd", "user")
        os.makedirs(unit_dir, mode=0o700)
        unit_file = os.path.join(unit_dir, "conveyor-machine.service")
        with open(unit_file, "w", encoding="utf-8") as fh:
            fh.write("[Service]\n")
        os.chmod(unit_file, 0o000)
        try:
            login_common.write_private_json(self.paths.job_file(job_id), {
                "jobId": job_id, "cli": "antigravity", "intent": "reauth", "account": "default",
                "targetDir": "", "displayDir": "default", "oldSig": "",
                "deadlineSeconds": 30, "expiresAtEpoch": time.time() + 30,
            })
            login_common.save_login_state(self.paths, {
                "jobId": job_id, "cli": "antigravity", "intent": "reauth", "account": "default",
                "phase": "starting", "prompt": None, "expiresAtEpoch": time.time() + 30,
            })
            if os.geteuid() == 0:
                with mock.patch.object(
                    login_worker,
                    "prepare_provider_launch",
                    side_effect=login_common.LoginError("credential_store_unavailable", "cannot read loop service unit"),
                ):
                    rc = login_worker.run_worker(self.paths, job_id)
            else:
                rc = login_worker.run_worker(self.paths, job_id)
        finally:
            os.chmod(unit_file, 0o600)
        self.assertEqual(rc, 1)
        disk = login_common.read_private_json(self.paths.login_state)
        self.assertIsNotNone(disk)
        assert disk is not None
        self.assertEqual(disk["phase"], "failed")
        self.assertEqual(disk["error"], "credential_store_unavailable")
        self.assertIsNone(disk["prompt"])

    # Bug caught: streaming prompt parser matched partial URLs/codes before line boundary,
    # allowing split loopback redirects to pass validation or emitting truncated Codex codes.
    def test_streaming_split_write_waits_for_boundary(self):
        fake_bin = os.path.join(self.tmp, "split-bin")
        os.makedirs(fake_bin, mode=0o700)
        # stub: splits a Claude loopback redirect URL across two flushed stdout writes.
        claude_stub = os.path.join(fake_bin, "claude")
        with open(claude_stub, "w", encoding="utf-8") as fh:
            fh.write(
                f"#!{sys.executable}\n"
                "import sys, time\n"
                "sys.stdout.write('https://claude.ai/oauth/authorize?client_id=abc')\n"
                "sys.stdout.flush()\n"
                "time.sleep(0.15)\n"
                "sys.stdout.write('&redirect_uri=http%3A%2F%2Flocalhost%3A54321%2Fcb\\n')\n"
                "sys.stdout.flush()\n"
                "time.sleep(5)\n"
            )
        os.chmod(claude_stub, 0o700)
        # stub: splits a Codex one-time code across two flushed stdout writes.
        codex_stub = os.path.join(fake_bin, "codex")
        with open(codex_stub, "w", encoding="utf-8") as fh:
            fh.write(
                f"#!{sys.executable}\n"
                "import sys, time\n"
                "sys.stdout.write('Open https://auth.openai.com/codex/device\\nEnter your one-time code: AB')\n"
                "sys.stdout.flush()\n"
                "time.sleep(0.15)\n"
                "sys.stdout.write('CD-9876\\n')\n"
                "sys.stdout.flush()\n"
                "sys.exit(1)\n"
            )
        os.chmod(codex_stub, 0o700)
        # stub: splits an Antigravity OAuth callback URL across two flushed stdout writes.
        agy_stub = os.path.join(fake_bin, "agy")
        with open(agy_stub, "w", encoding="utf-8") as fh:
            fh.write(
                f"#!{sys.executable}\n"
                "import sys, time\n"
                "sys.stdout.write('https://accounts.google.com/o/oauth2/v2/auth?client_id=x')\n"
                "sys.stdout.flush()\n"
                "time.sleep(0.15)\n"
                "sys.stdout.write('&redirect_uri=http%3A%2F%2Flocalhost%3A8080%2Fcb\\n')\n"
                "sys.stdout.flush()\n"
                "time.sleep(5)\n"
            )
        os.chmod(agy_stub, 0o700)

        self.assertEqual(login_common.complete_stream_text("https://claude.ai/oauth/authorize?a=1"), "")
        self.assertEqual(
            login_common.complete_stream_text("line1\npartial"),
            "line1\n",
        )
        self.assertEqual(
            login_common.complete_stream_text("line1\r"),
            "",
        )
        self.assertEqual(
            login_common.complete_stream_text("https://claude.ai/oauth/authorize?a=1", eof=True),
            "https://claude.ai/oauth/authorize?a=1",
        )

        with mock.patch.dict(os.environ, {"PATH": f"{fake_bin}:{os.environ.get('PATH', '')}"}):
            jid = "lg-260-abcdef12"
            st = {"jobId": jid, "cli": "claude", "intent": "add", "account": "work", "phase": "starting", "prompt": None}
            spec = {"jobId": jid, "cli": "claude", "intent": "add", "account": "work", "targetDir": os.path.join(self.paths.home, ".claude-work"), "displayDir": "~/.claude-work", "oldSig": "", "expiresAtEpoch": time.time() + 10}
            login_common.save_login_state(self.paths, st)
            phase, err, _, _, meta = login_worker._run_subprocess_worker(self.paths, st, spec)
            login_providers.cleanup_provider_artifacts(meta, remove_created_target=True, target_dir=spec["targetDir"])
            self.assertEqual(phase, "failed")
            self.assertEqual(err, "invalid_url")

            jid2 = "lg-261-abcdef12"
            st2 = {"jobId": jid2, "cli": "codex", "intent": "add", "account": "second", "phase": "starting", "prompt": None}
            spec2 = {"jobId": jid2, "cli": "codex", "intent": "add", "account": "second", "targetDir": os.path.join(self.paths.home, ".codex-second"), "displayDir": "~/.codex-second", "oldSig": "", "expiresAtEpoch": time.time() + 10}
            saved_prompts: list[dict] = []
            real_save = login_worker.save_login_state

            def record_save(p, s):
                if s.get("phase") == "waiting" and s.get("prompt"):
                    saved_prompts.append(dict(s["prompt"]))
                return real_save(p, s)

            login_common.save_login_state(self.paths, st2)
            with mock.patch.object(login_worker, "save_login_state", side_effect=record_save):
                _, _, _, _, meta2 = login_worker._run_subprocess_worker(self.paths, st2, spec2)
            login_providers.cleanup_provider_artifacts(meta2)
            self.assertEqual(saved_prompts, [{"url": "https://auth.openai.com/codex/device", "code": "ABCD-9876"}])

            jid3 = "lg-262-abcdef12"
            st3 = {"jobId": jid3, "cli": "antigravity", "intent": "reauth", "account": "default", "phase": "starting", "prompt": None}
            spec3 = {"jobId": jid3, "cli": "antigravity", "intent": "reauth", "account": "default", "targetDir": "", "displayDir": "default", "oldSig": "", "expiresAtEpoch": time.time() + 10}
            login_common.save_login_state(self.paths, st3)
            phase3, err3, _, _, meta3 = login_worker._run_subprocess_worker(self.paths, st3, spec3)
            login_providers.cleanup_provider_artifacts(meta3)
            self.assertEqual(phase3, "failed")
            self.assertEqual(err3, "invalid_url")

    def _spawn_group_with_descendant(self, pid_file: str) -> tuple[subprocess.Popen, int]:
        script = (
            "import os, subprocess, sys, time\n"
            "child = subprocess.Popen(['sleep', '30'])\n"
            "with open(sys.argv[1] + '.tmp', 'w', encoding='utf-8') as f:\n"
            "    f.write(str(child.pid))\n"
            "os.replace(sys.argv[1] + '.tmp', sys.argv[1])\n"
            "time.sleep(30)\n"
        )
        proc = subprocess.Popen(["python3", "-c", script, pid_file], start_new_session=True)
        end = time.monotonic() + 5.0
        # Poll the real subprocess until it publishes its grandchild PID file; process-group kill tests need a live OS child session with no shared in-process barrier.
        while time.monotonic() < end and not os.path.exists(pid_file):
            time.sleep(0.02)
        self.assertTrue(os.path.exists(pid_file), "descendant pid file was not written")
        with open(pid_file, encoding="utf-8") as fh:
            child_pid = int(fh.read().strip())
        return proc, child_pid

    def _pid_dead(self, pid: int, timeout: float = 3.0) -> bool:
        end = time.monotonic() + timeout
        # Poll os.kill(pid, 0) until the kernel removes the grandchild PID; this test process cannot wait() on a non-child process.
        while time.monotonic() < end:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return True
            time.sleep(0.02)
        try:
            os.kill(pid, 0)
            return False
        except ProcessLookupError:
            return True

    # Bug caught: dead-worker recovery through status_login signalled a reused PID whose lstart did not match,
    # left stale prompt/artifacts behind, or failed to kill descendant processes in the job process group.
    def test_status_login_dead_worker_recovery_and_pgroup_cleanup(self):
        job_id = "lg-300-abcdef12"
        pid_file = os.path.join(self.tmp, "desc-recover.pid")
        leader, child_pid = self._spawn_group_with_descendant(pid_file)
        try:
            # 1. Mismatched childStarted: status_login recovers state without killing the unrelated process group.
            login_common.save_login_state(self.paths, {
                "jobId": job_id, "cli": "claude", "intent": "add", "account": "work",
                "phase": "waiting", "prompt": {"url": "https://claude.ai/oauth/authorize?s=stale"},
                "pgid": leader.pid, "childStarted": "Mon Jan  1 00:00:00 1999",
                "expiresAtEpoch": time.time() + 60,
            })
            res = login_worker.status_login(self.paths, job_id=job_id)
            self.assertEqual(res["job"]["phase"], "failed")
            self.assertEqual(res["job"]["error"], "login_failed")
            self.assertIsNone(res["job"]["prompt"])
            self.assertIsNone(leader.poll(), "status_login killed a process group with mismatched lstart")

            # 2. Matching childStarted + expired deadline: status_login marks expired, removes job artifacts,
            # and kills both leader and descendant in the process group.
            fifo = self.paths.code_fifo(job_id)
            stage = self.paths.stage_dir(job_id)
            os.makedirs(stage, mode=0o700)
            login_common.save_login_state(self.paths, {
                "jobId": job_id, "cli": "codex", "intent": "add", "account": "second",
                "phase": "waiting", "prompt": {"url": "https://auth.openai.com/codex/device", "code": "ABCD-1234"},
                "pgid": leader.pid, "childStarted": login_common.proc_started(leader.pid),
                "expiresAtEpoch": time.time() - 5,
            })
            res2 = login_worker.status_login(self.paths, job_id=job_id)
            self.assertEqual(res2["job"]["phase"], "expired")
            self.assertEqual(res2["job"]["error"], "login_expired")
            self.assertIsNone(res2["job"]["prompt"])
            self.assertFalse(os.path.exists(fifo))
            self.assertFalse(os.path.exists(stage))
            leader.wait(timeout=5)
            self.assertTrue(self._pid_dead(child_pid), "descendant process survived dead-worker recovery")
        finally:
            try:
                os.killpg(leader.pid, 9)
            except OSError:
                pass
            if leader.poll() is None:
                leader.wait(timeout=5)

    # Bug caught: worker did not enforce bounded deadlines, left prompt persisted on expiry,
    # or left descendant processes running in the child process group.
    def test_run_worker_deadline_expiry_cleans_process_group(self):
        job_id = "lg-301-abcdef12"
        pid_file = os.path.join(self.tmp, "desc-deadline.pid")
        fake_bin = os.path.join(self.tmp, "deadline-bin")
        os.makedirs(fake_bin, mode=0o700)
        # stub: emits a valid Claude URL, spawns a descendant sleep, and blocks past expiresAtEpoch.
        claude_stub = os.path.join(fake_bin, "claude")
        with open(claude_stub, "w", encoding="utf-8") as fh:
            fh.write(
                f"#!{sys.executable}\n"
                "import os, subprocess, sys, time\n"
                f"child = subprocess.Popen(['sleep', '30'])\n"
                f"with open({pid_file!r} + '.tmp', 'w', encoding='utf-8') as f:\n"
                "    f.write(str(child.pid))\n"
                f"os.replace({pid_file!r} + '.tmp', {pid_file!r})\n"
                "sys.stdout.write('https://claude.ai/oauth/authorize?s=waitDeadline\\n')\n"
                "sys.stdout.flush()\n"
                "time.sleep(30)\n"
            )
        os.chmod(claude_stub, 0o700)
        exp = time.time() + 0.6
        login_common.write_private_json(self.paths.job_file(job_id), {
            "jobId": job_id, "cli": "claude", "intent": "add", "account": "work",
            "targetDir": os.path.join(self.paths.home, ".claude-work"), "displayDir": "~/.claude-work",
            "oldSig": "", "deadlineSeconds": 1, "expiresAtEpoch": exp,
        })
        login_common.save_login_state(self.paths, {
            "jobId": job_id, "cli": "claude", "intent": "add", "account": "work",
            "phase": "starting", "prompt": None, "expiresAtEpoch": exp,
        })
        t0 = time.monotonic()
        with mock.patch.dict(os.environ, {"PATH": f"{fake_bin}:{os.environ.get('PATH', '')}"}):
            rc = login_worker.run_worker(self.paths, job_id)
        elapsed = time.monotonic() - t0
        self.assertEqual(rc, 1)
        self.assertLess(elapsed, 6.0)
        disk = login_common.read_private_json(self.paths.login_state)
        self.assertIsNotNone(disk)
        assert disk is not None
        self.assertEqual(disk["phase"], "expired")
        self.assertEqual(disk["error"], "login_expired")
        self.assertIsNone(disk["prompt"])
        self.assertTrue(os.path.exists(pid_file), "stub did not spawn descendant before expiry")
        with open(pid_file, encoding="utf-8") as fh:
            child_pid = int(fh.read().strip())
        self.assertTrue(self._pid_dead(child_pid), "descendant process survived deadline expiry")


if __name__ == "__main__":
    unittest.main()
