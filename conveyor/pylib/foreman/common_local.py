# SPDX-License-Identifier: Apache-2.0
"""Local checkout resolution for remote-SSH Foreman records.

When host.json sets "ssh", records[].main holds build-host paths that may not exist on this machine.
local_checkout() resolves a record to its verified local main checkout, matching the candidate order and ownership
checks of dashboard.sh checkout_of and dashboard_server_term_foreman.py _term_local_foreman_dir. When multiple distinct
repo_slug() values match repo, it checks the persisted slug cache under $XDG_DATA_HOME/conveyor/ before calling
common.host_slug(main), and persists matching slugs so hooks do not depend on SSH reachability.
"""
import fcntl
import json
import os
import re
import stat
import sys

from .. import nofollow
from ..tables import flushed
from . import common

SLUG_RE = re.compile(r"[a-z0-9._-]+/[a-z0-9._-]+")
CACHE_NAME = "remote-checkouts.json"
CACHE_LOCK = "remote-checkouts.lock"
CACHE_MAX = 65536


def _cache_dir():
    data = common._env("XDG_DATA_HOME")
    if not data:
        home = common._home()
        data = os.path.join(home, ".local", "share") if home else ""
    return os.path.join(data, "conveyor") if data else ""


def _cache_key(target, repo, main):
    return json.dumps([target, repo, main], separators=(",", ":"))


def _read_cache_at(dir_fd):
    try:
        raw = nofollow.read_regular_file(dir_fd, CACHE_NAME, CACHE_MAX, label=CACHE_NAME)
    except FileNotFoundError:
        return {}
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict) or not all(
        isinstance(k, str) and isinstance(v, str) and SLUG_RE.fullmatch(v) for k, v in data.items()
    ):
        raise ValueError(f"{CACHE_NAME}: expected an object mapping keys to owner/name slugs")
    return data


def _cached_slug(target, repo, main):
    cdir = _cache_dir()
    if not cdir:
        return None
    try:
        dir_fd = os.open(cdir, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    except FileNotFoundError:
        return None
    except OSError as e:
        print(f"foreman: could not open {cdir}: {e}", file=sys.stderr)
        return None
    try:
        data = _read_cache_at(dir_fd)
    except (OSError, UnicodeDecodeError, ValueError) as e:
        print(f"foreman: could not read {os.path.join(cdir, CACHE_NAME)}: {e}", file=sys.stderr)
        return None
    finally:
        os.close(dir_fd)
    return data.get(_cache_key(target, repo, main))


def _remember_slug(target, repo, main, slug):
    cdir = _cache_dir()
    if not cdir or not SLUG_RE.fullmatch(slug):
        return
    try:
        os.makedirs(cdir, exist_ok=True)
        dir_fd = os.open(cdir, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    except OSError as e:
        print(f"foreman: could not open {cdir}: {e}", file=sys.stderr)
        return
    lock_fd = -1
    try:
        lock_fd = os.open(CACHE_LOCK, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600, dir_fd=dir_fd)
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        data = _read_cache_at(dir_fd)
        key = _cache_key(target, repo, main)
        if data.get(key) == slug:
            return
        data[key] = slug
        payload = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
        if len(payload) > CACHE_MAX:
            raise ValueError(f"{CACHE_NAME}: exceeds {CACHE_MAX}-byte cap")
        nofollow.replace_atomic(
            dir_fd,
            CACHE_NAME,
            payload,
            sync=flushed,
            prefix=".remote-checkouts-",
            mode=0o600,
            check_existing=True,
            label=CACHE_NAME,
        )
    except (OSError, UnicodeDecodeError, ValueError) as e:
        print(f"foreman: could not update {os.path.join(cdir, CACHE_NAME)}: {e}", file=sys.stderr)
    finally:
        if lock_fd >= 0:
            os.close(lock_fd)
        os.close(dir_fd)


def _has_control(path):
    return any(ord(c) < 32 or ord(c) == 127 for c in path)


def _git_main_of(path):
    cdir = common._out(["git", "-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    return cdir[:-5] if cdir and cdir.endswith("/.git") else None


def _record_ledger(repo):
    try:
        recs = common._field(common._hostjson(), "records")
    except (OSError, ValueError):
        return ""
    if not isinstance(recs, list):
        return ""
    for rec in recs:
        if isinstance(rec, dict) and rec.get("repo") == repo and isinstance(rec.get("ledger"), str):
            led = rec["ledger"]
            if led.startswith("~/"):
                led = os.path.join(common._home(), led[2:])
            return led if os.path.isabs(led) and not _has_control(led) else ""
    return ""


def _registry_candidates():
    reg = os.path.join(common._env("XDG_DATA_HOME", common._home() + "/.local/share"), "conveyor", "foremen")
    active, other = [], []
    for line in common._read(reg, whole=True).splitlines():
        fd = line.strip()
        if not fd or not os.path.isabs(fd) or not os.path.isdir(fd):
            continue
        sess = os.path.join(fd, "session")
        if os.path.isfile(sess) and os.path.getsize(sess) > 0:
            active.append(fd)
        else:
            other.append(fd)
    out = []
    for fd in (*active, *other):
        root = _git_main_of(fd)
        if root:
            out.append(root)
    return out


def _remote_candidates(repo):
    cands = _registry_candidates()
    led = _record_ledger(repo)
    if led:
        root = _git_main_of(os.path.dirname(led))
        if root:
            cands.append(root)
    parent = os.path.dirname(os.path.normpath(common.CONVEYOR_MAIN)) if common.CONVEYOR_MAIN else ""
    if parent and os.path.isdir(parent):
        try:
            for name in sorted(os.listdir(parent)):
                path = os.path.join(parent, name)
                if os.path.isdir(path):
                    cands.append(path)
        except OSError:
            pass
    seen, out = set(), []
    for path in cands:
        key = os.path.realpath(path) if os.path.exists(path) else path
        if key not in seen:
            seen.add(key)
            out.append(path)
    return out


def _owned_main_checkout(path):
    """Realpath iff path is an existing, non-symlink main git checkout owned by this uid with .conveyor/project.json."""
    if not (isinstance(path, str) and os.path.isabs(path) and not _has_control(path)):
        return None
    try:
        st = os.lstat(path)
    except OSError:
        return None
    me = os.getuid()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != me:
        return None
    real = os.path.realpath(path)
    try:
        rst = os.lstat(real)
    except OSError:
        return None
    if not stat.S_ISDIR(rst.st_mode) or rst.st_uid != me:
        return None
    if not os.path.isfile(os.path.join(real, ".conveyor", "project.json")):
        return None
    cdir = common._out(["git", "-C", real, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    if not cdir or os.path.realpath(cdir) != os.path.realpath(os.path.join(real, ".git")):
        return None
    return real


def _matching_checkouts(repo):
    want = repo.lower()
    matches = []
    for cand in _remote_candidates(repo):
        real = _owned_main_checkout(cand)
        if real is None:
            continue
        slug = common.repo_slug(real)
        if slug is not None and slug.split("/", 1)[1] == want:
            matches.append((real, slug))
    return matches


def local_checkout(repo, main):
    """Resolve record (repo, main) to a local main checkout, or None.

    Tries common.ledger(repo, main) first (local .git checkout, or CONVEYOR_MAIN when repo matches repo_name()).
    In remote-SSH mode, also scans registered Foremen, records[].ledger, and CONVEYOR_MAIN siblings for owned main
    checkouts whose hosted repo_slug() matches repo. When a verified slug is cached in remote-checkouts.json for
    (ssh target, repo, main), it picks only a match with that slug without calling SSH. Otherwise, a single distinct
    slug matches directly; when multiple distinct slugs match, calls common.host_slug(main) over SSH once and caches
    the matching slug so later calls and hooks never flip folders when SSH is unreachable.
    """
    found = common.ledger(repo, main)
    if found is not None:
        return found
    target = common.host_ssh()
    if not repo or not target:
        return None
    matches = _matching_checkouts(repo)
    if not matches:
        return None
    cached = _cached_slug(target, repo, main)
    if cached:
        exact = [real for real, slug in matches if slug == cached]
        return exact[0] if exact else None
    if len({slug for _, slug in matches}) == 1:
        return matches[0][0]
    want_slug = common.host_slug(main) if main else None
    if want_slug:
        exact = [real for real, slug in matches if slug == want_slug]
        if exact:
            _remember_slug(target, repo, main, want_slug)
            return exact[0]
    return None
