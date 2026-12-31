# SPDX-License-Identifier: Apache-2.0
"""Local checkout resolution for remote-SSH Foreman records with git remote identity caching.

Delegates remote-vs-local classification, candidate discovery, ownership verification, and canonical git remote
parsing to conveyor/pylib/local_checkout.py. Adds only the persisted remote-identities.json cache under
$XDG_DATA_HOME/conveyor/ so ambiguous fork siblings are disambiguated via host_identity(main) once and later
calls (including hooks and offline runs) stay pinned to the same local checkout without calling SSH. An identity has
the Git host in it: two hosts can serve one owner/name.
"""
import fcntl
import json
import os
import sys

from .. import local_checkout as _local_checkout
from .. import nofollow
from ..tables import flushed
from . import common

CACHE_NAME = _local_checkout.CACHE_NAME
CACHE_LOCK = "remote-identities.lock"
CACHE_MAX = _local_checkout.CACHE_MAX

_cache_dir = _local_checkout.cache_dir
_cache_key = _local_checkout.cache_key
_read_cache_at = _local_checkout.read_identity_cache_at
_cached_identity = _local_checkout.cached_identity


def host_identity(main):
    """The git remote identity of a main checkout on the host file's ssh target; None when it names none, or the host
    does not answer."""
    return _local_checkout.expected_remote(main, common.host_ssh())


def _remember_identity(target, repo, main, identity):
    cdir = _cache_dir()
    if not cdir:
        return
    saved = "/".join(identity)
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
        if data.get(key) == saved:
            return
        data[key] = saved
        payload = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
        if len(payload) > CACHE_MAX:
            raise ValueError(f"{CACHE_NAME}: exceeds {CACHE_MAX}-byte cap")
        nofollow.replace_atomic(
            dir_fd,
            CACHE_NAME,
            payload,
            sync=flushed,
            prefix=".remote-identities-",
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


def saved_here(recs):
    """The names of recs, [(repo, main)], whose saved identity is that of the checkout this runs for. A project of the
    build host can have another name than its repository, and common.repo_name() finds only the repository's."""
    target = common.host_ssh()
    saved = {repo: _cached_identity(target, repo, main) for repo, main in recs} if target else {}
    here = _local_checkout.checkout_remote(common.CONVEYOR_MAIN) if any(saved.values()) else None
    return set() if here is None else {r for r, identity in saved.items() if identity == here}


def remote_record_ok(own):
    """Whether a remote-SSH host record matched by repo name or saved identity may stand for this local checkout."""
    if not common.host_ssh() or os.path.lexists(os.path.join(own["main"], ".git")):
        return False
    local = _local_checkout.parse_git_remote(common._remote_url(common.CONVEYOR_MAIN))
    remote = host_identity(own["main"]) if local else None
    return not (local and remote and local != remote)


def _host_cfg():
    try:
        cfg = common._hostjson()
    except (OSError, ValueError):
        return {}
    return cfg if isinstance(cfg, dict) else {}


def _record_list(cfg, repo, main):
    try:
        recs = _local_checkout.records_from_host(cfg, checkout=common.CONVEYOR_MAIN)
    except (TypeError, ValueError):
        recs = []
    rec = next((r for r in recs if r.get("repo") == repo), None)
    if rec is None:
        rec = {"repo": repo, "main": main}
        recs = [*recs, rec]
    return recs, rec


def _matching_checkouts(repo, rec):
    want = repo.lower()
    matches = []
    for cand in _local_checkout.candidate_checkouts(rec, fallback_main=common.CONVEYOR_MAIN):
        real = _local_checkout.owned_main_checkout(cand)
        if real is None:
            continue
        remote = _local_checkout.checkout_remote(real)
        if remote is not None and remote[2] == want:
            matches.append((real, remote))
    return matches


def local_checkout(repo, main):
    """Resolve record (repo, main) to a local main checkout, or None.

    In local mode, delegates to common.ledger(repo, main) so local checkouts without .conveyor/project.json keep
    working. In remote-SSH mode (pylib.local_checkout.is_remote_host), honors a cached identity in
    remote-identities.json first so removing a matched clone never flips to a remaining fork clone; otherwise delegates
    resolution to pylib.local_checkout.local_checkout(), calling host_identity(main) only to disambiguate multiple
    distinct matching identities and caching the match under remote-identities.lock.
    """
    cfg = _host_cfg()
    if not _local_checkout.is_remote_host(cfg):
        return common.ledger(repo, main)
    target = _local_checkout.ssh_target(cfg)
    if not repo or not target:
        return None
    recs, rec = _record_list(cfg, repo, main)
    rec_main = rec.get("main") or main
    cached = _cached_identity(target, repo, rec_main)
    found = _local_checkout.local_checkout(repo, recs, cfg, fallback_main=common.CONVEYOR_MAIN)
    if cached or found is not None:
        return found
    matches = _matching_checkouts(repo, rec)
    if len({identity for _, identity in matches}) <= 1 or not rec_main:
        return None
    want = host_identity(rec_main)
    if want:
        exact = [real for real, identity in matches if identity == want]
        if exact:
            _remember_identity(target, repo, rec_main, want)
            return exact[0]
    return None
