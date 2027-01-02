# SPDX-License-Identifier: Apache-2.0
"""Pending pretool snapshot storage for legacy OpenCode sessions."""
from __future__ import annotations

import json
import os
import sys
import tempfile
import time
from collections.abc import Callable, Iterator, Mapping
from contextlib import contextmanager
from pathlib import Path
from typing import Any

if __package__:
    from ..pylib import locks as _locks
    from . import slots as _slots
else:
    import slots as _slots

    _conveyor_dir = str(Path(__file__).resolve().parents[1])
    if _conveyor_dir not in sys.path:
        sys.path.insert(0, _conveyor_dir)
    from pylib import locks as _locks

LogFn = Callable[[str, Mapping[str, str]], None]


@contextmanager
def pending_lock(aw_dir: Path) -> Iterator[None]:
    """Hold the exclusive pending-snapshot lock via the engine's locks.held() helper."""
    _slots.ensure_private_dir(aw_dir)
    with _locks.held(aw_dir / 'pending.lock'):
        yield


def cleanup_pending_dirs(aw_dir: Path, pending_dir: Path) -> None:
    for d in (pending_dir, aw_dir / 'pending'):
        try:
            d.rmdir()
        except OSError:
            pass


def write_json_private(path: Path, data: dict[str, Any]) -> None:
    fd, tmp_name = tempfile.mkstemp(prefix='.cb-pend-', dir=str(path.parent))
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            os.fchmod(f.fileno(), 0o600)
            json.dump(data, f)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def valid_pid(value: Any) -> int | None:
    if isinstance(value, int) and not isinstance(value, bool) and value > 0:
        return value
    return None


def snapshot_fields(snapshot: dict[str, Any]) -> tuple[str, list[Path], dict[str, dict[str, Any]]] | None:
    base_url = snapshot.get('base_url')
    raw_dirs = snapshot.get('reports_dirs')
    raw_paths = snapshot.get('paths')
    if not isinstance(base_url, str) or not base_url or not isinstance(raw_dirs, list) or not isinstance(raw_paths, dict):
        return None
    reports_dirs = [Path(d) for d in raw_dirs if isinstance(d, str) and d]
    pending = {
        c: spec for c, spec in raw_paths.items()
        if isinstance(c, str) and isinstance(spec, dict)
        and isinstance(spec.get('sha256s'), list)
        and spec['sha256s'] and all(isinstance(s, str) and s for s in spec['sha256s'])
    }
    return base_url, reports_dirs, pending


def save_pending_snapshot(
    info: tuple[Path, Path] | None,
    snapshot: dict[str, Any],
    payload: dict[str, Any],
    env: Mapping[str, str],
    log_error: LogFn,
) -> Path | None:
    """Persist a pretool snapshot so a legacy OpenCode state hook can match it after slow approvals."""
    if info is None or not env.get('TMUX', '').strip() or not env.get('TMUX_PANE', '').strip():
        return None
    sid = payload.get('session_id')
    if not isinstance(sid, str) or not sid:
        return None
    call_id = payload.get('tool_use_id')
    call_id = call_id if isinstance(call_id, str) else ''
    aw_dir, pending_dir = info
    record = {**snapshot, 'session_id': sid, 'tool_use_id': call_id}
    pid = valid_pid(payload.get('session_pid'))
    if pid is not None:
        record['session_pid'] = pid
    try:
        with pending_lock(aw_dir):
            pending_dir.mkdir(parents=True, exist_ok=True)
            os.chmod(aw_dir / 'pending', 0o700)
            os.chmod(pending_dir, 0o700)
            dest = pending_dir / f'{time.time_ns()}-{os.getpid()}-{os.urandom(4).hex()}.json'
            write_json_private(dest, record)
            return dest
    except OSError as exc:
        log_error(f'could not save pending snapshot: {exc}', env)
        return None


def update_pending_file(
    info: tuple[Path, Path] | None,
    pending_file: str,
    matched: list[str],
    env: Mapping[str, str],
    log_error: LogFn,
) -> None:
    if info is None:
        return
    aw_dir, pending_dir = info
    p = Path(pending_file)
    if p.parent != pending_dir:
        return
    try:
        with pending_lock(aw_dir):
            if not p.is_file():
                return
            try:
                data = json.loads(p.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                p.unlink(missing_ok=True)
                cleanup_pending_dirs(aw_dir, pending_dir)
                return
            paths = data.get('paths') if isinstance(data, dict) else None
            if isinstance(paths, dict):
                for cand in matched:
                    paths.pop(cand, None)
            if not isinstance(paths, dict) or not paths:
                p.unlink(missing_ok=True)
                cleanup_pending_dirs(aw_dir, pending_dir)
            else:
                write_json_private(p, data)
    except OSError as exc:
        log_error(f'could not update pending snapshot: {exc}', env)
