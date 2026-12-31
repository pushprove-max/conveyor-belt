# SPDX-License-Identifier: Apache-2.0
"""Per-provider command building, loop-service credential env, verification, and credential promotion."""
from __future__ import annotations

import os
import plistlib
import re
import shutil
import sys

from . import nofollow, tables
from .login_accounts import (
    _has_creds,
    check_duplicate_identity,
    check_reauth_identity,
    clear_login_mark,
    host_lock,
    identity_sig,
    read_host_doc_locked,
    register_account_locked,
)
from .login_common import (
    HostPaths,
    LoginError,
    ensure_private_dir,
    read_private_json,
    safe_unlink,
)

_AGY_FALLBACK_RE = re.compile(
    r"(unknown|unrecognized|invalid|unexpected)\s+(flag|option|command|subcommand)|--no-browser|no such option",
    re.IGNORECASE,
)
_KEYRING_ERR_RE = re.compile(
    r"(keyring|secret\s*service|credential\s*store|dbus|org\.freedesktop\.secrets|keychain).{0,60}(unavailable|denied|failed|cannot|error|not\s+found|missing)",
    re.IGNORECASE,
)


def _sd_unescape(value: str, quoted: bool) -> str:
    """Single-pass systemd unescape matching lib/installsystemd.sh service_sd_unescape()."""
    out: list[str] = []
    i = 0
    n = len(value)
    while i < n:
        ch = value[i]
        nxt = value[i + 1] if i + 1 < n else ""
        if quoted and ch == "\\" and nxt in ("\\", '"'):
            out.append(nxt)
            i += 2
        elif ch == "%" and nxt == "%":
            out.append("%")
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def _parse_systemd_env_line(line: str, env: dict[str, str]) -> bool:
    """Apply one systemd Environment= line to env. Returns True if any key was modified."""
    s = line.strip()
    if not s.startswith("Environment="):
        return False
    rhs = s[len("Environment="):]
    if not rhs:
        return False
    changed = False
    i = 0
    n = len(rhs)
    while i < n:
        while i < n and rhs[i].isspace():
            i += 1
        if i >= n:
            break
        if rhs[i] == '"':
            i += 1
            start = i
            while i < n:
                if rhs[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if rhs[i] == '"':
                    break
                i += 1
            raw = rhs[start:i]
            if i < n and rhs[i] == '"':
                i += 1
            token = _sd_unescape(raw, True)
        else:
            start = i
            while i < n and not rhs[i].isspace():
                i += 1
            token = _sd_unescape(rhs[start:i], False)
        if "=" in token:
            key, val = token.split("=", 1)
            if key and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
                env[key] = val
                changed = True
    return changed


def loop_service_env(paths: HostPaths, base_env: dict[str, str] | None = None) -> tuple[dict[str, str], str]:
    """Build environment matching the Conveyor loop service's credential backend.

    Reads systemd user unit + drop-ins on Linux, or launchd plist on macOS.
    Returns (env_dict, source_name) where source_name is 'service_unit' or 'inherited'.
    """
    env = dict(os.environ if base_env is None else base_env)
    source = "inherited"
    if sys.platform == "darwin":
        plist_path = os.path.join(paths.home, "Library", "LaunchAgents", "conveyor-machine.plist") if paths.home else ""
        if plist_path and os.path.isfile(plist_path) and not os.path.islink(plist_path):
            try:
                with open(plist_path, "rb") as fh:
                    data = plistlib.load(fh)
            except Exception as exc:
                raise LoginError("credential_store_unavailable", f"cannot read loop service plist: {exc}") from exc
            ev = data.get("EnvironmentVariables") if isinstance(data, dict) else None
            if isinstance(ev, dict):
                for k, v in ev.items():
                    if isinstance(k, str) and isinstance(v, str):
                        env[k] = v
                source = "service_unit"
        return env, source

    unit_dir = os.path.join(paths.xdg_config, "systemd", "user")
    unit_files: list[str] = []
    main_unit = os.path.join(unit_dir, "conveyor-machine.service")
    if os.path.isfile(main_unit) and not os.path.islink(main_unit):
        unit_files.append(main_unit)
    dropin_dir = os.path.join(unit_dir, "conveyor-machine.service.d")
    if os.path.isdir(dropin_dir) and not os.path.islink(dropin_dir):
        for name in sorted(os.listdir(dropin_dir)):
            if name.endswith(".conf"):
                p = os.path.join(dropin_dir, name)
                if os.path.isfile(p) and not os.path.islink(p):
                    unit_files.append(p)
    for uf in unit_files:
        try:
            with open(uf, encoding="utf-8") as fh:
                for line in fh:
                    if _parse_systemd_env_line(line, env):
                        source = "service_unit"
        except OSError as exc:
            raise LoginError("credential_store_unavailable", f"cannot read loop service unit: {exc}") from exc
    return env, source


def write_noop_browser(path: str) -> None:
    """Write a mode-0700 trusted no-op BROWSER script that discards its URL argument."""
    parent = os.path.dirname(path)
    ensure_private_dir(parent)
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags, 0o700)
    try:
        os.write(fd, b"#!/bin/sh\nexit 0\n")
        os.fchmod(fd, 0o700)
    finally:
        os.close(fd)


def agy_should_fallback(stderr_and_stdout: str) -> bool:
    """True only when `agy login --no-browser` failed pre-link due to unsupported command/flag."""
    return bool(_AGY_FALLBACK_RE.search(stderr_and_stdout or ""))


def is_credential_store_error(text: str) -> bool:
    """True when CLI output indicates a keyring/credential backend error."""
    return bool(_KEYRING_ERR_RE.search(text or ""))


def find_cli_bin(cli: str, env: dict[str, str] | None = None) -> str:
    """Locate provider binary on PATH; raises LoginError('cli_missing') when absent."""
    binary = "agy" if cli == "antigravity" else cli
    path_arg = (env or os.environ).get("PATH")
    found = shutil.which(binary, path=path_arg)
    if not found:
        raise LoginError("cli_missing", f"{binary} is not installed or not on PATH", exit_code=1)
    return found


def prepare_provider_launch(
    cli: str,
    intent: str,
    target_dir: str,
    job_id: str,
    paths: HostPaths,
    *,
    agy_fallback: bool = False,
) -> tuple[list[str], dict[str, str], dict]:
    """Build (argv, env, meta) for spawning the CLI sign-in subprocess."""
    env = dict(os.environ)
    meta: dict = {"stageDir": None, "noopBrowser": None, "createdTarget": False, "backendSource": "inherited"}

    if cli == "claude":
        bin_path = find_cli_bin("claude", env)
        noop = paths.noop_browser(job_id)
        write_noop_browser(noop)
        meta["noopBrowser"] = noop
        env["BROWSER"] = noop
        if not target_dir or (paths.home and os.path.realpath(target_dir) == os.path.realpath(os.path.join(paths.home, ".claude"))):
            env.pop("CLAUDE_CONFIG_DIR", None)
        else:
            if intent == "add" and not os.path.lexists(target_dir):
                ensure_private_dir(target_dir)
                meta["createdTarget"] = True
            env["CLAUDE_CONFIG_DIR"] = target_dir
        return [bin_path, "auth", "login", "--claudeai"], env, meta

    if cli == "codex":
        bin_path = find_cli_bin("codex", env)
        stage = paths.stage_dir(job_id)
        if os.path.lexists(stage):
            shutil.rmtree(stage, ignore_errors=True)
        ensure_private_dir(stage)
        meta["stageDir"] = stage
        env["CODEX_HOME"] = stage
        return [bin_path, "-c", "cli_auth_credentials_store=file", "login", "--device-auth"], env, meta

    if cli == "antigravity":
        svc_env, source = loop_service_env(paths, env)
        meta["backendSource"] = source
        bin_path = find_cli_bin("antigravity", svc_env)
        if agy_fallback:
            return [bin_path, "acp", "--login"], svc_env, meta
        return [bin_path, "login", "--no-browser"], svc_env, meta

    raise LoginError("unsupported", f"provider '{cli}' uses the PTY helper", exit_code=2)


def cleanup_provider_artifacts(meta: dict, *, remove_created_target: bool = False, target_dir: str = "") -> None:
    """Remove temporary staging dir, no-op browser script, and (on failed add) newly created empty target dir."""
    noop = meta.get("noopBrowser")
    if isinstance(noop, str) and noop:
        safe_unlink(noop)
    stage = meta.get("stageDir")
    if isinstance(stage, str) and stage and os.path.isdir(stage) and not os.path.islink(stage):
        shutil.rmtree(stage, ignore_errors=True)
    if remove_created_target and meta.get("createdTarget") and target_dir:
        try:
            if os.path.isdir(target_dir) and not os.path.islink(target_dir):
                shutil.rmtree(target_dir, ignore_errors=True)
        except OSError:
            pass


def _read_and_validate_staged_auth(stage_dir: str) -> tuple[bytes, dict]:
    """Read staged auth.json without following symlinks and verify it is a non-empty JSON object."""
    if not stage_dir or not os.path.isdir(stage_dir) or os.path.islink(stage_dir):
        raise LoginError("login_failed", "Codex staging directory missing")
    try:
        with nofollow.directory(stage_dir) as dir_fd:
            raw = nofollow.read_regular_file(dir_fd, "auth.json", 2 * 1024 * 1024, label="staged auth.json")
    except FileNotFoundError as exc:
        raise LoginError("login_failed", "Codex login did not write auth.json") from exc
    except (ValueError, OSError) as exc:
        raise LoginError("login_failed", "staged auth.json is invalid") from exc
    if not raw.strip():
        raise LoginError("login_failed", "staged auth.json is empty")
    try:
        doc = read_private_json(os.path.join(stage_dir, "auth.json"), max_bytes=2 * 1024 * 1024, label="staged auth.json")
    except LoginError as exc:
        raise LoginError("login_failed", "staged auth.json is not a valid JSON object") from exc
    if not isinstance(doc, dict) or not doc:
        raise LoginError("login_failed", "staged auth.json must be a non-empty JSON object")
    return raw, doc


def _promote_codex_auth(target_dir: str, raw_auth: bytes) -> None:
    """Atomically promote verified auth.json (mode 0600) into mode-0700 non-symlink target_dir."""
    ensure_private_dir(target_dir)
    try:
        with nofollow.directory(target_dir) as dir_fd:
            nofollow.replace_atomic(
                dir_fd, "auth.json", raw_auth, sync=tables.flushed,
                prefix=".auth.json.", mode=0o600, check_existing=True, label="Codex auth.json",
            )
    except (ValueError, OSError) as exc:
        raise LoginError("login_failed", f"failed to promote auth.json: {exc}") from exc


def commit_provider_login(
    cli: str,
    intent: str,
    account: str,
    target_dir: str,
    display_dir: str,
    old_sig: str,
    meta: dict,
    paths: HostPaths,
) -> None:
    """Verify identity, promote credentials (Codex), update host.json (add), and clear login mark (reauth)."""
    if cli == "antigravity":
        clear_login_mark(paths, "antigravity", "default", "")
        return

    if cli == "claude":
        if not _has_creds("claude", target_dir, paths.home):
            raise LoginError("login_failed", "Claude login exited without writing credentials")
        new_sig = identity_sig("claude", target_dir, paths.home)
        if intent == "reauth":
            check_reauth_identity(old_sig, new_sig)
            clear_login_mark(paths, "claude", account, new_sig or old_sig)
            return
        with host_lock(paths.host) as (dir_fd, fname):
            register_account_locked(
                dir_fd, fname, paths, "claude", account, display_dir, new_sig, skip_empty_check=True
            )
        return

    if cli == "codex":
        stage_dir = meta.get("stageDir") or ""
        raw_auth, _ = _read_and_validate_staged_auth(stage_dir)
        new_sig = identity_sig("codex", stage_dir, paths.home)
        if intent == "reauth":
            check_reauth_identity(old_sig, new_sig)
            _promote_codex_auth(target_dir, raw_auth)
            clear_login_mark(paths, "codex", account, new_sig or old_sig)
            return
        with host_lock(paths.host) as (dir_fd, fname):
            doc, _, _ = read_host_doc_locked(dir_fd, fname, paths.host)
            check_duplicate_identity(doc, "codex", account, new_sig, paths)
            _promote_codex_auth(target_dir, raw_auth)
            register_account_locked(
                dir_fd, fname, paths, "codex", account, display_dir, new_sig, skip_empty_check=True
            )
        return

    raise LoginError("unsupported", f"unexpected commit for {cli}")
