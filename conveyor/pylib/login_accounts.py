# SPDX-License-Identifier: Apache-2.0
"""Host account inventory, safe $HOST.lock updates, identity checks, and fail-closed `conveyor.sh account` CLI."""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import stat
import sys
import time

from . import local_checkout, nofollow, tables
from .control import routes
from .control.jq import Fails
from .login_common import (
    MULTI_ACCOUNT_CLIS,
    SUPPORTED_CLIS,
    HostPaths,
    LoginError,
    acquire_flock,
    emit_json,
    host_paths,
    normalize_cli,
    read_private_json,
    write_private_json,
)

TERMINAL_CARD_STEPS = frozenset(("landed", "closed", "blocked"))


def _sha16(raw: str) -> str:
    return hashlib.sha256(raw.strip().lower().encode("utf-8")).hexdigest()[:16]


def _host_lock_name(host_path: str) -> str:
    return os.path.basename(host_path) + ".lock"


@contextlib.contextmanager
def host_lock(host_path: str, timeout: float = 30.0):
    """Hold exclusive flock on $HOST.lock (matching lib/machine.sh) and yield (dir_fd, fname)."""
    parent = os.path.dirname(host_path) or "."
    fname = os.path.basename(host_path)
    if os.path.islink(parent):
        raise LoginError("invalid_input", f"refusing symlink host config directory {parent}")
    os.makedirs(parent, mode=0o700, exist_ok=True)
    lock_name = _host_lock_name(host_path)
    flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
    try:
        with nofollow.directory(parent) as dir_fd:
            lock_fd = os.open(lock_name, flags, 0o600, dir_fd=dir_fd)
            try:
                lst = os.fstat(lock_fd)
                if not stat.S_ISREG(lst.st_mode):
                    raise LoginError("invalid_input", f"host lock {lock_name} is not a regular file")
                if lst.st_uid != os.getuid():
                    raise LoginError("invalid_input", f"host lock {lock_name} is not owned by you")
                if not acquire_flock(lock_fd, blocking=True, timeout=timeout):
                    raise LoginError("worker_busy", f"timed out acquiring lock on {host_path}.lock")
                yield dir_fd, fname
            finally:
                os.close(lock_fd)
    except OSError as exc:
        raise LoginError("invalid_input", f"cannot lock host file {host_path}: {exc.strerror or exc}") from exc


def read_host_doc_locked(dir_fd: int, fname: str, host_path: str) -> tuple[dict, int, bool]:
    """Read host.json under $HOST.lock without following symlinks. Returns (doc, mode, existed)."""
    try:
        st = os.lstat(fname, dir_fd=dir_fd)
    except FileNotFoundError:
        return {}, 0o600, False
    if stat.S_ISLNK(st.st_mode):
        raise LoginError("invalid_input", f"host file {host_path} must not be a symlink")
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
        raise LoginError("invalid_input", f"host file {host_path} must be a single-link regular file")
    if st.st_uid != os.getuid():
        raise LoginError("invalid_input", f"host file {host_path} is not owned by you")
    try:
        raw = nofollow.read_regular_file(dir_fd, fname, 4 * 1024 * 1024, label="host file")
        doc = json.loads(raw.decode("utf-8"))
    except (ValueError, UnicodeDecodeError) as exc:
        raise LoginError("invalid_input", f"host file {host_path} is not valid JSON: {exc}") from exc
    if not isinstance(doc, dict):
        raise LoginError("invalid_input", f"host file {host_path} must be a JSON object")
    return doc, stat.S_IMODE(st.st_mode) or 0o600, True


def write_host_doc_locked(dir_fd: int, fname: str, doc: dict, mode: int, host_path: str) -> None:
    """Atomically replace host.json under $HOST.lock using nofollow.replace_atomic + tables.flushed."""
    body = (json.dumps(doc, indent=2) + "\n").encode("utf-8")
    try:
        nofollow.replace_atomic(
            dir_fd, fname, body, sync=tables.flushed,
            prefix=f".{fname}.", mode=mode, check_existing=True, label="host file",
        )
    except (OSError, ValueError) as exc:
        raise LoginError("invalid_input", f"cannot write host file {host_path}: {exc}") from exc


def validate_account_name(cli: str, name: str, intent: str) -> str:
    """Validate account name against routes.NAME and provider reserved names."""
    canon = normalize_cli(cli)
    if not isinstance(name, str) or not name:
        raise LoginError("invalid_input", "account name must not be empty", exit_code=2)
    if intent == "reauth" and name == "default":
        return "default"
    if canon not in MULTI_ACCOUNT_CLIS:
        raise LoginError("unsupported", f"{canon} supports only the 'default' account", exit_code=2)
    if not routes.NAME.fullmatch(name):
        raise LoginError("invalid_input", f"invalid account name '{name}'", exit_code=2)
    low = name.lower()
    if low == "default":
        raise LoginError("invalid_input", "'default' is a reserved account name", exit_code=2)
    if canon == "codex" and low in routes.CODEX_RESERVED:
        raise LoginError("invalid_input", f"'{name}' is a reserved Codex account name", exit_code=2)
    return name


def derive_account_dir(cli: str, name: str, paths: HostPaths, doc: dict | None = None) -> tuple[str, str]:
    """Derive (expanded_abs_path, display_path) strictly on the host for Claude or Codex."""
    if not paths.home:
        raise LoginError("invalid_input", "HOME is not set; cannot derive account directory")
    canon = normalize_cli(cli)
    if canon == "claude":
        if name == "default":
            p = os.path.join(paths.home, ".claude")
            return p, "~/.claude"
        p = os.path.join(paths.home, f".claude-{name}")
        return p, f"~/.claude-{name}"
    if canon == "codex":
        if name == "default":
            raw = doc.get("codexAuthHome") if isinstance(doc, dict) else None
            if isinstance(raw, str) and raw:
                return routes._expand_dir(raw, paths.home).rstrip("/") or "/", raw
            return os.path.join(paths.home, ".codex"), "~/.codex"
        p = os.path.join(paths.home, f".codex-{name}")
        return p, f"~/.codex-{name}"
    raise LoginError("unsupported", f"{canon} has no directory-based named accounts")


def _claude_entries(doc: dict, home: str) -> list[tuple[str, str]]:
    raw = doc.get("accounts")
    if raw is None:
        return []
    if isinstance(raw, list):
        items = raw
    elif isinstance(raw, dict):
        items = list(raw.values())
    else:
        raise LoginError("invalid_input", "host.json accounts must be a JSON array or object")
    out = []
    for i, entry in enumerate(items):
        if not isinstance(entry, dict):
            raise LoginError("invalid_input", f"accounts[{i}] must be a JSON object")
        name = entry.get("name")
        cdir = entry.get("configDir")
        if not isinstance(name, str) or not name:
            continue
        if isinstance(cdir, str) and cdir:
            expanded = routes._expand_dir(cdir, home) if (home or cdir.startswith("/")) else cdir
            out.append((name, expanded.rstrip("/") or "/"))
    return out


def _codex_entries(doc: dict, paths: HostPaths) -> list[tuple[str, str]]:
    try:
        return routes.codex_validate(doc, paths.home, routes.codex_protected(paths.host, paths.data_dir, paths.st_dir))
    except Fails as exc:
        raise LoginError("invalid_input", str(exc)) from exc


def check_account_dir(
    path: str,
    *,
    paths: HostPaths,
    is_default: bool = False,
    require_empty_if_exists: bool = False,
    allow_codex_creds_only: bool = False,
) -> str:
    """Validate target account directory safety: no symlink, right owner, not protected, empty on add."""
    clean = path.rstrip("/") or "/"
    if clean == "/":
        raise LoginError("invalid_input", "account directory must not be /")
    if os.path.islink(clean):
        raise LoginError("invalid_input", f"account directory {path} must not be a symlink")
    # Protect Conveyor config/data/state dirs (and HOME itself for named accounts).
    prot = routes.codex_protected(paths.host, paths.data_dir, paths.st_dir)
    real = os.path.realpath(clean)
    for root in prot:
        if routes._is_inside(real, root):
            raise LoginError("invalid_input", f"account directory {path} must not be inside {root}")
    if not is_default and paths.home and real == os.path.realpath(paths.home):
        raise LoginError("invalid_input", f"account directory {path} must not be HOME")
    if os.path.lexists(clean):
        st = os.lstat(clean)
        if stat.S_ISLNK(st.st_mode):
            raise LoginError("invalid_input", f"account directory {path} must not be a symlink")
        if not stat.S_ISDIR(st.st_mode):
            raise LoginError("invalid_input", f"account directory {path} is not a directory")
        if st.st_uid != os.getuid():
            raise LoginError("invalid_input", f"account directory {path} is not owned by you")
        entries = os.listdir(clean)
        if require_empty_if_exists and entries:
            raise LoginError("invalid_input", f"account directory {path} must be empty for add")
        if allow_codex_creds_only:
            for entry in entries:
                if entry not in ("auth.json", "auth.json.lock"):
                    raise LoginError("invalid_input", f"Codex account directory {path} contains non-credential entry '{entry}'")
    return clean


def resolve_target(
    cli: str,
    name: str,
    intent: str,
    paths: HostPaths,
    doc: dict,
) -> tuple[str, str, bool]:
    """Validate intent/name/collisions/directory and return (target_dir, display_dir, is_registered)."""
    canon = normalize_cli(cli)
    validate_account_name(canon, name, intent)
    if canon in ("antigravity", "opencode"):
        return "", "default", True
    if name == "default":
        target, display = derive_account_dir(canon, "default", paths, doc)
        check_account_dir(
            target,
            paths=paths,
            is_default=True,
            require_empty_if_exists=False,
            allow_codex_creds_only=False,
        )
        return target, display, True

    entries = _claude_entries(doc, paths.home) if canon == "claude" else _codex_entries(doc, paths)
    existing_match = None
    for ename, epath in entries:
        if ename.lower() == name.lower():
            if intent == "add":
                raise LoginError("invalid_input", f"account '{name}' collides with existing '{ename}'")
            if ename != name:
                raise LoginError("invalid_input", f"account '{name}' does not match existing '{ename}' (case-sensitive)")
            existing_match = epath
            break
    if intent == "reauth":
        if existing_match is None:
            raise LoginError("invalid_input", f"account '{name}' is not registered in {paths.host}")
        check_account_dir(
            existing_match,
            paths=paths,
            is_default=False,
            require_empty_if_exists=False,
            allow_codex_creds_only=(canon == "codex"),
        )
        return existing_match, f"~/.{canon}-{name}", True

    target, display = derive_account_dir(canon, name, paths, doc)
    check_account_dir(
        target,
        paths=paths,
        is_default=False,
        require_empty_if_exists=True,
        allow_codex_creds_only=False,
    )
    return target, display, False


def identity_sig(cli: str, dir_path: str, home: str) -> str:
    """16-hex sha256 identity matching acctsig() (lib/paths.sh) and acctstate_sig() (lib/accounts.sh)."""
    canon = normalize_cli(cli)
    if not dir_path:
        return ""
    if canon == "claude":
        real_dir = os.path.realpath(dir_path)
        real_home_claude = os.path.realpath(os.path.join(home, ".claude")) if home else ""
        meta = os.path.join(home, ".claude.json") if (real_home_claude and real_dir == real_home_claude) else os.path.join(dir_path, ".claude.json")
        data = read_private_json(meta, max_bytes=16 * 1024 * 1024, label="Claude metadata")
        if not isinstance(data, dict):
            return ""
        oa = data.get("oauthAccount")
        if not isinstance(oa, dict):
            return ""
        email = oa.get("emailAddress")
        if isinstance(email, str) and email.strip():
            return _sha16(email)
        acct_uuid = oa.get("accountUuid")
        if isinstance(acct_uuid, str) and acct_uuid.strip():
            return _sha16(acct_uuid)
        return ""
    if canon == "codex":
        auth = os.path.join(dir_path, "auth.json")
        data = read_private_json(auth, max_bytes=2 * 1024 * 1024, label="Codex auth.json")
        if not isinstance(data, dict):
            return ""
        raw_tokens = data.get("tokens")
        tokens = raw_tokens if isinstance(raw_tokens, dict) else {}
        acct_id = tokens.get("account_id") or data.get("account_id")
        if isinstance(acct_id, str) and acct_id.strip():
            return _sha16(acct_id)
        return ""
    return ""


def check_duplicate_identity(doc: dict, cli: str, target_name: str, new_sig: str, paths: HostPaths) -> None:
    """Reject add when new_sig matches default or any registered account for the same CLI."""
    if not new_sig:
        return
    canon = normalize_cli(cli)
    candidates: list[tuple[str, str]] = []
    def_dir, _ = derive_account_dir(canon, "default", paths, doc)
    candidates.append(("default", def_dir))
    if canon == "claude":
        candidates.extend(_claude_entries(doc, paths.home))
    elif canon == "codex":
        candidates.extend(_codex_entries(doc, paths))
    for ename, edir in candidates:
        if ename.lower() == target_name.lower():
            continue
        try:
            esig = identity_sig(canon, edir, paths.home)
        except LoginError as exc:
            raise LoginError(
                exc.code,
                f"cannot verify identity of existing account '{ename}': {exc.message}",
                exit_code=exc.exit_code,
            ) from exc
        if esig and esig == new_sig:
            raise LoginError("duplicate_identity", f"identity is already registered as '{ename}'")


def check_reauth_identity(old_sig: str, new_sig: str) -> None:
    """Verify re-auth identity matches prior identity before changing account state or promoting credentials."""
    if old_sig and (not new_sig or new_sig != old_sig):
        raise LoginError("identity_mismatch", "signed-in account does not match the existing account identity")


def register_account_locked(
    dir_fd: int,
    fname: str,
    paths: HostPaths,
    cli: str,
    name: str,
    display: str,
    new_sig: str,
    *,
    skip_empty_check: bool = False,
) -> None:
    """Register a newly verified Claude or Codex account in host.json under held $HOST.lock."""
    canon = normalize_cli(cli)
    doc, mode, _ = read_host_doc_locked(dir_fd, fname, paths.host)
    if skip_empty_check:
        validate_account_name(canon, name, "add")
        entries = _claude_entries(doc, paths.home) if canon == "claude" else _codex_entries(doc, paths)
        for ename, _ in entries:
            if ename.lower() == name.lower():
                raise LoginError("invalid_input", f"account '{name}' collides with existing '{ename}'")
        target, derived_display = derive_account_dir(canon, name, paths, doc)
        check_account_dir(target, paths=paths, is_default=False, require_empty_if_exists=False)
    else:
        target, derived_display, _ = resolve_target(canon, name, "add", paths, doc)
    check_duplicate_identity(doc, canon, name, new_sig, paths)
    if canon == "claude":
        raw = doc.get("accounts")
        if raw is None:
            items = []
        elif isinstance(raw, list):
            items = list(raw)
        else:
            raise LoginError("invalid_input", "host.json accounts must be a JSON array to add a new account")
        items.append({"name": name, "configDir": display or derived_display})
        doc["accounts"] = items
    elif canon == "codex":
        items = list(doc.get("codexAccounts") or [])
        items.append({"name": name, "home": display or derived_display})
        doc["codexAccounts"] = items
        try:
            routes.codex_validate(doc, paths.home, routes.codex_protected(paths.host, paths.data_dir, paths.st_dir))
        except Fails as exc:
            raise LoginError("invalid_input", str(exc)) from exc
    else:
        raise LoginError("unsupported", f"{canon} does not support named account registration")
    _ = target
    write_host_doc_locked(dir_fd, fname, doc, mode, paths.host)


def register_codex_account(host_path: str, name: str, target_dir: str) -> None:
    """Shared helper for interactive `conveyor.sh login codex --account <name>` using $HOST.lock."""
    env = dict(os.environ)
    paths = host_paths(env)
    if os.path.abspath(host_path) != os.path.abspath(paths.host):
        mach = os.path.join(os.path.dirname(host_path), "machine")
        paths = HostPaths(
            home=paths.home, xdg_config=os.path.dirname(os.path.dirname(host_path)),
            xdg_data=paths.xdg_data, host=host_path, mach=mach, data_dir=paths.data_dir,
            st_dir=paths.st_dir, login_lock=os.path.join(mach, "login.lock"),
            login_state=os.path.join(mach, "login.json"),
            login_jobs=os.path.join(mach, "login-jobs"),
            acct_state=os.path.join(mach, "account-state.json"),
        )
    target = target_dir.rstrip("/") or "/"
    display = f"~/.codex-{name}" if paths.home and target == os.path.join(paths.home, f".codex-{name}") else target
    with host_lock(paths.host) as (dir_fd, fname):
        doc, mode, _ = read_host_doc_locked(dir_fd, fname, paths.host)
        entries = _codex_entries(doc, paths)
        for ename, _ in entries:
            if ename.lower() == name.lower():
                if ename != name:
                    raise LoginError("invalid_input", f"Codex account '{name}' duplicates existing '{ename}' (case-insensitive) in {paths.host}")
                return
        items = list(doc.get("codexAccounts") or [])
        items.append({"name": name, "home": display})
        doc["codexAccounts"] = items
        try:
            routes.codex_validate(doc, paths.home, routes.codex_protected(paths.host, paths.data_dir, paths.st_dir))
        except Fails as exc:
            raise LoginError("invalid_input", str(exc)) from exc
        write_host_doc_locked(dir_fd, fname, doc, mode, paths.host)


def clear_login_mark(paths: HostPaths, cli: str, account: str, sig: str) -> None:
    """Clear only why=='login' in account-state.json for matching sig; preserve active why=='limit' marks."""
    canon = normalize_cli(cli)
    suffix = "" if account == "default" else account
    key = f"{canon}:{suffix}"
    state_path = paths.acct_state
    parent = os.path.dirname(state_path)
    if not os.path.lexists(state_path):
        return
    if os.path.islink(parent):
        raise LoginError("invalid_input", f"refusing symlink account state directory {parent}")
    lock_path = state_path + ".lock"
    if os.path.islink(lock_path):
        raise LoginError("invalid_input", f"refusing symlink account state lock {lock_path}")
    flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
    with nofollow.directory(parent) as dir_fd:
        lfd = os.open(os.path.basename(lock_path), flags, 0o600, dir_fd=dir_fd)
        try:
            if not acquire_flock(lfd, blocking=True, timeout=10.0):
                raise LoginError("worker_busy", "could not acquire account-state.json.lock")
            cur = read_private_json(state_path, label="account state file")
            if not isinstance(cur, dict):
                return
            ent = cur.get(key)
            if not isinstance(ent, dict):
                return
            if ent.get("why") != "login":
                return
            old_sig = ent.get("sig") or ""
            if sig and old_sig and old_sig != sig:
                return
            del cur[key]
            write_private_json(state_path, cur, prefix=".account-state.", label="account state file")
        finally:
            os.close(lfd)


def _read_account_state(paths: HostPaths) -> dict:
    if not os.path.lexists(paths.acct_state):
        return {}
    data = read_private_json(paths.acct_state, label="account state file")
    return data if isinstance(data, dict) else {}


def _active_state_entry(acct_state: dict, cli: str, name: str, sig: str) -> dict | None:
    suffix = "" if name == "default" else name
    ent = acct_state.get(f"{cli}:{suffix}")
    if not isinstance(ent, dict):
        return None
    until = ent.get("until")
    if not isinstance(until, (int, float)) or isinstance(until, bool) or until <= time.time():
        return None
    old_sig = ent.get("sig") or ""
    if sig and old_sig and old_sig != sig:
        return None
    return {
        "why": ent.get("why"),
        "until": until,
        "observedAt": ent.get("observedAt"),
        "count": ent.get("count"),
    }


def _has_creds(cli: str, dir_path: str, home: str) -> bool:
    if not dir_path:
        return False
    if cli == "claude":
        real_dir = os.path.realpath(dir_path)
        real_hc = os.path.realpath(os.path.join(home, ".claude")) if home else ""
        meta = os.path.join(home, ".claude.json") if (real_hc and real_dir == real_hc) else os.path.join(dir_path, ".claude.json")
        creds = os.path.join(dir_path, ".credentials.json")
        return os.path.isfile(creds) or os.path.isfile(meta)
    if cli == "codex":
        return os.path.isfile(os.path.join(dir_path, "auth.json"))
    return False


def _projects_from_host(doc: dict) -> list[tuple[str, str]]:
    """Extract registered (repo, main) pairs from host.json; raise LoginError if malformed."""
    recs = doc.get("records")
    if recs is None:
        main = doc.get("main")
        if isinstance(main, str) and main.startswith("/"):
            return [(os.path.basename(main.rstrip("/")) or "project", main)]
        return []
    if not isinstance(recs, list):
        raise LoginError("invalid_input", "host.json records must be a JSON array")
    out = []
    for i, r in enumerate(recs):
        if not isinstance(r, dict):
            raise LoginError("invalid_input", f"host.json records[{i}] must be a JSON object")
        repo = r.get("repo")
        main = r.get("main")
        if not isinstance(repo, str) or not repo or not isinstance(main, str) or not main.startswith("/"):
            raise LoginError("invalid_input", f"host.json records[{i}] has invalid repo or main")
        out.append((repo, main))
    return out


def _project_state_dir(doc: dict, main: str) -> str:
    """Resolve a project's state directory via shared local_checkout.state_dir_for_main()."""
    return local_checkout.state_dir_for_main(main, doc)


def _sidecar_matches(sidecar: dict, cli: str, target_acct: str) -> bool:
    used = sidecar.get("used")
    if isinstance(used, list) and f"{cli}:{target_acct}" in used:
        return True
    for slot in ("out", "events"):
        ent = sidecar.get(slot)
        if not isinstance(ent, dict) or ent.get("cli") != cli:
            continue
        raw = ent.get("account")
        acct = "" if raw is None else str(raw)
        if acct == target_acct:
            return True
    return False


def _project_uses_account(
    doc: dict,
    repo: str,
    main: str,
    cli: str,
    name: str,
    *,
    live_cards_only: bool = False,
) -> tuple[list[str], str | None]:
    """Inspect a project for references to (cli, name).

    Returns (reasons, inspect_error). Fails closed on any unreadable checkout, control.json, or cards.jsonl.
    """
    reasons: list[str] = []
    if not os.path.isdir(main):
        return [], f"project directory missing or inaccessible: {main}"
    st_dir = _project_state_dir(doc, main)
    if os.path.lexists(st_dir) and not os.path.isdir(st_dir):
        return [], f"state directory is not a directory: {st_dir}"
    target_acct = "" if name == "default" else name

    # 1. control.json (only for removal checks, not live-card re-auth checks)
    ctl_path = os.path.join(st_dir, "control.json")
    if not live_cards_only and os.path.lexists(ctl_path):
        try:
            with open(ctl_path, encoding="utf-8") as fh:
                ctl = json.load(fh)
        except (OSError, ValueError, UnicodeDecodeError) as exc:
            return [], f"cannot read control.json: {exc}"
        if not isinstance(ctl, dict):
            return [], "control.json must be a JSON object"
        if cli == "claude":
            if ctl.get("account") == name:
                reasons.append("control.account")
            if ctl.get("reviewAccount") == name:
                reasons.append("control.reviewAccount")
        order = ctl.get("accountOrder")
        if isinstance(order, dict):
            pool = order.get(cli)
            if isinstance(pool, list) and name in pool:
                reasons.append(f"control.accountOrder.{cli}")

    # 2. Active and resumable cards
    cards_dir = ""
    cf_path = os.path.join(st_dir, "cards-folder")
    if os.path.lexists(cf_path):
        try:
            with open(cf_path, encoding="utf-8") as fh:
                folder_name = fh.read().strip()
            if folder_name:
                cards_dir = os.path.join(os.path.dirname(main.rstrip("/")), folder_name)
        except (OSError, UnicodeDecodeError) as exc:
            return [], f"cannot read cards-folder: {exc}"

    kept_dir = os.path.join(st_dir, "kept")
    if os.path.lexists(kept_dir) and not os.path.isdir(kept_dir):
        return [], f"kept path is not a directory: {kept_dir}"

    cards_log = os.path.join(st_dir, "cards.jsonl")
    if os.path.lexists(cards_log):
        groups: dict[str, list[dict]] = {}
        try:
            with open(cards_log, encoding="utf-8") as fh:
                for lineno, line in enumerate(fh, 1):
                    s = line.strip()
                    if not s:
                        continue
                    row = json.loads(s)
                    if not isinstance(row, dict):
                        return [], f"cards.jsonl line {lineno} is not a JSON object"
                    cid = row.get("card")
                    if isinstance(cid, str) and cid:
                        groups.setdefault(cid, []).append(row)
        except (OSError, ValueError, UnicodeDecodeError) as exc:
            return [], f"cannot read cards.jsonl: {exc}"

        for cid, rows in groups.items():
            is_active = all(r.get("step") not in TERMINAL_CARD_STEPS for r in rows)
            last_step = rows[-1].get("step") if rows else None
            is_resumable = (not live_cards_only) and last_step == "blocked" and os.path.isdir(os.path.join(kept_dir, cid))
            if not (is_active or is_resumable):
                continue
            kind = "active" if is_active else "resumable"
            for r in rows:
                if cli == "claude" and (r.get("account") == name or r.get("reviewAccount") == name):
                    reasons.append(f"{kind} card {cid}")
                    break
                if cli == "codex" and (r.get("codexAccount") == name or (target_acct == "" and r.get("codexAccount") is None and r.get("step") == "worktree" and r.get("cli") == "codex")):
                    reasons.append(f"{kind} card {cid}")
                    break
            else:
                sidecar_paths = []
                if cards_dir:
                    sidecar_paths.append(os.path.join(cards_dir, f"{cid}.acct"))
                sidecar_paths.append(os.path.join(kept_dir, cid, f"{cid}.acct"))
                for sp in sidecar_paths:
                    if not os.path.lexists(sp):
                        continue
                    try:
                        sc = read_private_json(sp, label="card account sidecar")
                    except LoginError as exc:
                        return [], f"cannot read {sp}: {exc.message}"
                    if isinstance(sc, dict) and _sidecar_matches(sc, cli, target_acct):
                        reasons.append(f"{kind} card {cid}")
                        break

    return reasons, None


def find_live_cards_using(paths: HostPaths, cli: str, name: str) -> list[str]:
    """Return list of repos with active cards using (cli, name). Fails closed on inspection errors."""
    if not os.path.lexists(paths.host):
        return []
    with host_lock(paths.host) as (dir_fd, fname):
        doc, _, existed = read_host_doc_locked(dir_fd, fname, paths.host)
    if not existed:
        return []
    projects = _projects_from_host(doc)
    busy: list[str] = []
    for repo, main in projects:
        reasons, err = _project_uses_account(doc, repo, main, cli, name, live_cards_only=True)
        if err is not None:
            raise LoginError("account_busy", f"cannot inspect project '{repo}' for live cards: {err}")
        if reasons:
            busy.append(repo)
    return busy


def _inspect_account_creds(cli: str, edir: str, home: str) -> tuple[bool, str, str | None]:
    has_c = _has_creds(cli, edir, home)
    if not has_c:
        return False, "", None
    try:
        return True, identity_sig(cli, edir, home), None
    except LoginError as exc:
        return True, "", exc.message


def _inventory_entry(
    acct_state: dict,
    cli: str,
    name: str,
    is_default: bool,
    dir_key: str,
    display: str,
    edir: str,
    home: str,
) -> dict:
    has_c, sig, err = _inspect_account_creds(cli, edir, home)
    item = {
        "name": name,
        "isDefault": is_default,
        dir_key: display,
        "hasCredentials": has_c,
        "sig": sig or None,
        "state": _active_state_entry(acct_state, cli, name, sig),
    }
    if err is not None:
        item["identityError"] = err
    return item


def list_accounts(paths: HostPaths) -> dict:
    """Return host account inventory across all four CLIs (never exposing emails)."""
    doc: dict = {}
    if os.path.lexists(paths.host):
        with host_lock(paths.host) as (dir_fd, fname):
            doc, _, _ = read_host_doc_locked(dir_fd, fname, paths.host)
    acct_state = _read_account_state(paths)
    inv: dict[str, list[dict]] = {c: [] for c in SUPPORTED_CLIS}

    # Claude
    c_def, c_disp = derive_account_dir("claude", "default", paths, doc)
    inv["claude"].append(_inventory_entry(acct_state, "claude", "default", True, "configDir", c_disp, c_def, paths.home))
    for ename, edir in _claude_entries(doc, paths.home):
        disp = f"~/.claude-{ename}" if paths.home and edir == os.path.join(paths.home, f".claude-{ename}") else edir
        inv["claude"].append(_inventory_entry(acct_state, "claude", ename, False, "configDir", disp, edir, paths.home))

    # Codex
    x_def, x_disp = derive_account_dir("codex", "default", paths, doc)
    inv["codex"].append(_inventory_entry(acct_state, "codex", "default", True, "home", x_disp, x_def, paths.home))
    for ename, edir in _codex_entries(doc, paths):
        disp = f"~/.codex-{ename}" if paths.home and edir == os.path.join(paths.home, f".codex-{ename}") else edir
        inv["codex"].append(_inventory_entry(acct_state, "codex", ename, False, "home", disp, edir, paths.home))

    for single in ("antigravity", "opencode"):
        inv[single].append({
            "name": "default", "isDefault": True,
            "sig": None,
            "state": _active_state_entry(acct_state, single, "default", ""),
        })

    return {"ok": True, "accounts": inv}


def remove_account(paths: HostPaths, cli: str, name: str) -> dict:
    """Safely remove a named account from host.json under $HOST.lock without deleting credential directories."""
    canon = normalize_cli(cli)
    if not isinstance(name, str) or not name:
        raise LoginError("invalid_input", "account name must not be empty", exit_code=2)
    if name.lower() == "default":
        raise LoginError("reserved_name", "cannot remove the 'default' account", exit_code=2)
    if canon not in MULTI_ACCOUNT_CLIS:
        raise LoginError("unsupported", f"{canon} has no removable named accounts", exit_code=2)
    if not routes.NAME.fullmatch(name):
        raise LoginError("invalid_input", f"invalid account name '{name}'", exit_code=2)

    with host_lock(paths.host) as (dir_fd, fname):
        doc, mode, existed = read_host_doc_locked(dir_fd, fname, paths.host)
        if not existed:
            raise LoginError("account_not_found", f"host file {paths.host} not found", exit_code=1)
        key = "accounts" if canon == "claude" else "codexAccounts"
        raw = doc.get(key)
        if raw is None:
            raise LoginError("account_not_found", f"account '{name}' is not listed in {paths.host}", exit_code=1)
        if not isinstance(raw, list):
            raise LoginError("invalid_input", f"host.json {key} must be a JSON array", exit_code=1)
        idx = next((i for i, x in enumerate(raw) if isinstance(x, dict) and x.get("name") == name), None)
        if idx is None:
            raise LoginError("account_not_found", f"account '{name}' is not listed in {paths.host}", exit_code=1)

        projects = _projects_from_host(doc)
        affected: list[dict] = []
        uninspectable: list[dict] = []
        for repo, main in projects:
            reasons, err = _project_uses_account(doc, repo, main, canon, name, live_cards_only=False)
            if err is not None:
                uninspectable.append({"repo": repo, "error": err})
            elif reasons:
                affected.append({"repo": repo, "reasons": reasons})

        if uninspectable:
            names = ", ".join(x["repo"] for x in uninspectable)
            return {
                "ok": False,
                "error": "inspection_failed",
                "message": f"cannot inspect project(s): {names}",
                "affectedProjects": [x["repo"] for x in affected],
                "uninspectableProjects": uninspectable,
            }
        if affected:
            names = ", ".join(x["repo"] for x in affected)
            return {
                "ok": False,
                "error": "account_in_use",
                "message": f"account '{name}' is referenced by project(s): {names}",
                "affectedProjects": [x["repo"] for x in affected],
                "details": affected,
            }

        updated = list(raw)
        del updated[idx]
        doc[key] = updated
        write_host_doc_locked(dir_fd, fname, doc, mode, paths.host)
        return {"ok": True, "cli": canon, "account": name, "removed": True, "preservedCredentials": True}


def _usage() -> None:
    print(
        "usage: conveyor.sh account list [--json]\n"
        "       conveyor.sh account remove <claude|codex|opencode|antigravity> <name> [--json]",
        file=sys.stderr,
    )


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if not args or args[0] in ("-h", "--help"):
        _usage()
        return 0 if args else 2
    sub = args[0]
    rest = args[1:]
    as_json = False
    if "--json" in rest:
        as_json = True
        rest = [a for a in rest if a != "--json"]
    try:
        paths = host_paths()
        if sub == "list":
            if rest:
                _usage()
                return 2
            res = list_accounts(paths)
            if as_json:
                emit_json(res)
            else:
                for cli, entries in res["accounts"].items():
                    for ent in entries:
                        st = ent.get("state")
                        st_txt = f" [{st['why']}]" if st else ""
                        print(f"{cli}\t{ent['name']}{st_txt}")
            return 0
        if sub == "remove":
            if len(rest) != 2:
                _usage()
                return 2
            res = remove_account(paths, rest[0], rest[1])
            if as_json:
                emit_json(res)
            elif res.get("ok"):
                print(f"removed {res['cli']} account '{res['account']}' from host.json (credential directory preserved)")
            else:
                print(f"conveyor: {res.get('message')}", file=sys.stderr)
                return 1
            return 0 if res.get("ok") else 1
        _usage()
        return 2
    except LoginError as exc:
        if as_json:
            emit_json({"ok": False, "error": exc.code, "message": exc.message})
        else:
            print(f"conveyor: {exc.message}", file=sys.stderr)
        return exc.exit_code


if __name__ == "__main__":
    sys.exit(main())
