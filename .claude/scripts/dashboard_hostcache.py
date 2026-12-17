# SPDX-License-Identifier: Apache-2.0
"""Thread-safe stat-keyed cache helpers shared by dashboard_server_control.py and dashboard_stream.py."""
import errno
import os
import socket
import threading

STAT_ERR = object()
_GIT_ENV_KEYS = (
    'GIT_DIR',
    'GIT_COMMON_DIR',
    'GIT_WORK_TREE',
    'GIT_CEILING_DIRECTORIES',
    'GIT_DISCOVERY_ACROSS_FILESYSTEM',
)


def stat_sig(path):
    """Return a stat identity tuple for path, None when absent, or STAT_ERR on any other error."""
    try:
        st = os.stat(path)
    except (OSError, ValueError) as e:
        return None if isinstance(e, OSError) and e.errno in (errno.ENOENT, errno.ENOTDIR) else STAT_ERR
    return (st.st_dev, st.st_ino, st.st_mtime_ns, st.st_ctime_ns, st.st_size, st.st_mode)


def xdg_host_path():
    """Return hostfile.sh's XDG host file path (${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json)."""
    xdg = os.environ.get('XDG_CONFIG_HOME')
    if xdg:
        base = xdg
    else:
        home = os.environ.get('HOME')
        base = os.path.join(home, '.config') if home else '/.config'
    return os.path.abspath(os.path.join(base, 'conveyor', 'host.json'))


def host_cache_key(main, here):
    """Build the stat-keyed cache tuple for hostfile.sh lookups, or None when caching must be bypassed."""
    if not isinstance(main, str) or not main.startswith('/'):
        return None
    try:
        xdg_path = xdg_host_path()
        hostname = socket.gethostname()
    except OSError:
        return None
    repo_path = os.path.join(main, 'conveyor', 'host.json')
    reader_path = os.path.join(here, 'hostfile.sh')
    xdg_sig, repo_sig, reader_sig = stat_sig(xdg_path), stat_sig(repo_path), stat_sig(reader_path)
    if STAT_ERR in (xdg_sig, repo_sig, reader_sig) or reader_sig is None:
        return None
    return (main, xdg_path, repo_path, xdg_sig, repo_sig, hostname, (reader_path, reader_sig))


def _git_ancestors(start):
    sigs, cur = [], start
    while True:
        dot_git = os.path.join(cur, '.git')
        sig = stat_sig(dot_git)
        cd_sig = stat_sig(os.path.join(dot_git, 'commondir')) if sig not in (None, STAT_ERR) else None
        if STAT_ERR in (sig, cd_sig):
            return None
        sigs.append((cur, sig, cd_sig))
        parent = os.path.dirname(cur)
        if parent == cur:
            return tuple(sigs)
        cur = parent


def board_main_key(here):
    """Build the stat-keyed cache tuple for git common-dir discovery from here, or None to bypass."""
    if any(os.environ.get(k) for k in _GIT_ENV_KEYS):
        return None
    here_sig = stat_sig(here)
    if here_sig in (None, STAT_ERR):
        return None
    try:
        start = os.path.abspath(here)
    except OSError:
        return None
    sigs = _git_ancestors(start)
    return None if sigs is None else (here, here_sig, sigs)


class StatCache:
    """Bounded thread-safe stat-keyed cache that never caches failures or mid-read mutations."""

    def __init__(self, limit=64):
        self._lock = threading.Lock()
        self._entries = {}
        self._limit = limit

    def clear(self):
        with self._lock:
            self._entries.clear()

    def get_or_load(self, key_fn, slot_fn, loader, copy_fn):
        with self._lock:
            key = key_fn()
            slot = slot_fn(key) if key is not None else None
            kept = self._entries.get(slot) if slot is not None else None
            if kept is not None and kept[0] == key:
                return copy_fn(kept[1])
            try:
                ok, value = loader()
            except BaseException:
                self._entries.pop(slot, None)
                raise
            if not ok:
                self._entries.pop(slot, None)
                return value
            if key is not None and key_fn() == key:
                if len(self._entries) >= self._limit:
                    self._entries.clear()
                self._entries[slot] = (key, copy_fn(value))
            else:
                self._entries.pop(slot, None)
            return copy_fn(value)
