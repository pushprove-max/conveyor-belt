# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: CLI version status route (GET /api/clis), run on the Conveyor host over ssh
# (two-machine) or locally (one machine). Handler (dashboard_server_handler.py) inherits Clis.
#   GET /api/clis   any signed-in user: `conveyor.sh clis status --json` across host (and local in parallel on
#                   two-machine SSH setups), returning {twoMachine, checkedAt, host, local, drift, history}.
#                   Strips outputTail from every history entry and worker object for non-admins and when writing
#                   sanitized $OUT/cli-versions.json after a completed worker refresh.
import concurrent.futures
import json
import os
import subprocess
import sys
import threading

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_pages as _pages
import dashboard_server_projects_pending as _projects_pending
import dashboard_server_update as _update

CLIS_READ_LIMIT = 30
CLIS_PUBLISH_LIMIT = 60
CLI_VERSIONS_FILE = 'cli-versions.json'
_COMPLETED_WORKER_STATES = frozenset({'done', 'failed'})
_PUBLISH_LOCK = threading.Lock()


def _strip_tail(obj):
    if isinstance(obj, dict) and 'outputTail' in obj:
        return {k: v for k, v in obj.items() if k != 'outputTail'}
    return dict(obj) if isinstance(obj, dict) else obj


def _sanitize_machine(raw, include_tail, label):
    """Validate a `clis status --json` object and copy it, stripping outputTail unless include_tail is True."""
    clis = raw.get('clis')
    if not isinstance(clis, dict):
        return None, f'{label} gave an unexpected JSON shape: clis must be an object'
    worker = raw.get('worker')
    if worker is not None and not isinstance(worker, dict):
        return None, f'{label} gave an unexpected JSON shape: worker must be an object or null'
    history = raw.get('history')
    if history is None:
        history = []
    elif not isinstance(history, list) or not all(isinstance(item, dict) for item in history):
        return None, f'{label} gave an unexpected JSON shape: history must be a list of objects'
    out = dict(raw)
    out['worker'] = (dict(worker) if include_tail else _strip_tail(worker)) if isinstance(worker, dict) else None
    out['history'] = [dict(item) if include_tail else _strip_tail(item) for item in history]
    return out, None


def _merge_history(host_obj, local_obj):
    """Merge host and local history entries, tagging each with machine, sorted newest-first by ts."""
    merged = []
    for name, obj in (('host', host_obj), ('local', local_obj)):
        if not isinstance(obj, dict):
            continue
        for item in obj.get('history') or ():
            entry = dict(item)
            entry['machine'] = name
            merged.append(entry)
    merged.sort(key=lambda e: e.get('ts') if isinstance(e.get('ts'), str) else '', reverse=True)
    return merged


def _compute_drift(host_obj, local_obj, local_err=None):
    """Compare installed CLI versions between host and local machines."""
    if local_obj is None:
        return {'hasDrift': False, 'clis': {}}
    if local_err is not None:
        return {'hasDrift': False, 'clis': {}, 'error': local_err[1]}
    host_clis = host_obj.get('clis') if isinstance(host_obj.get('clis'), dict) else {}
    local_clis = local_obj.get('clis') if isinstance(local_obj.get('clis'), dict) else {}
    diffs = {}
    for cli in sorted(set(host_clis) | set(local_clis)):
        h_info = host_clis.get(cli)
        l_info = local_clis.get(cli)
        hv = h_info.get('version') if isinstance(h_info, dict) else None
        lv = l_info.get('version') if isinstance(l_info, dict) else None
        if hv != lv:
            diffs[cli] = {'host': hv, 'local': lv}
    return {'hasDrift': bool(diffs), 'clis': diffs}


def _newest_checked_at(host_obj, local_obj):
    stamps = [
        obj.get('checkedAt')
        for obj in (host_obj, local_obj)
        if isinstance(obj, dict) and isinstance(obj.get('checkedAt'), str) and obj['checkedAt']
    ]
    return max(stamps) if stamps else None


def _build_payload(two_machine, host_obj, local_obj, local_err=None):
    return {
        'twoMachine': two_machine,
        'checkedAt': _newest_checked_at(host_obj, local_obj),
        'host': host_obj,
        'local': local_obj,
        'drift': _compute_drift(host_obj, local_obj, local_err),
        'history': _merge_history(host_obj, local_obj),
    }


def _has_completed_worker(obj):
    if not isinstance(obj, dict):
        return False
    w = obj.get('worker')
    return (isinstance(w, dict)
            and w.get('state') in _COMPLETED_WORKER_STATES
            and isinstance(w.get('completedAt'), str)
            and bool(w['completedAt']))


def _machine_sig(obj):
    if not isinstance(obj, dict):
        return None
    w = obj.get('worker')
    w_sig = (w.get('jobId'), w.get('state'), w.get('completedAt')) if isinstance(w, dict) else None
    clis = obj.get('clis') if isinstance(obj.get('clis'), dict) else {}
    c_sig = {
        cli: (info.get('version'), info.get('state'), info.get('latest'), info.get('belowMinimum'))
        for cli, info in sorted(clis.items())
        if isinstance(info, dict)
    }
    return (w_sig, c_sig)


def _needs_versions_refresh(existing, candidate):
    """True when at least one machine has a completed worker whose signature differs from cli-versions.json."""
    existing_dict = existing if isinstance(existing, dict) else {}
    for name in ('host', 'local'):
        cur = candidate.get(name)
        if not _has_completed_worker(cur):
            continue
        prev = existing_dict.get(name)
        if _machine_sig(prev) != _machine_sig(cur):
            return True
    return False


def _read_cli_versions(directory):
    """Return (parsed_dict_or_None, writable_bool). Refuses symlinks and non-regular files."""
    path = os.path.join(directory, CLI_VERSIONS_FILE)
    if os.path.islink(path):
        print(f'dashboard: refusing symlink {path}', file=sys.stderr, flush=True)
        return None, False
    if not os.path.exists(path):
        return None, True
    if not os.path.isfile(path):
        print(f'dashboard: refusing non-regular {path}', file=sys.stderr, flush=True)
        return None, False
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
        with os.fdopen(fd, encoding='utf-8') as f:
            obj = json.loads(f.read())
    except OSError as e:
        print(f'dashboard: could not read {path}: {e}', file=sys.stderr, flush=True)
        return None, False
    except ValueError:
        print(f'dashboard: {path} had invalid JSON; replacing on refresh', file=sys.stderr, flush=True)
        return None, True
    return (obj if isinstance(obj, dict) else None), True


def _write_cli_versions(directory, payload):
    """Atomically write sanitized cli-versions.json (mode 0644), refusing symlinks."""
    path = os.path.join(directory, CLI_VERSIONS_FILE)
    if os.path.islink(path):
        raise PermissionError(f'{CLI_VERSIONS_FILE} must not be a symlink')
    os.makedirs(directory, exist_ok=True)
    _projects_pending._write_json_atomic(path, payload, 0o644, f'.{CLI_VERSIONS_FILE}.')


class Clis:
    """Mixin adding GET /api/clis to Handler."""

    def _clis_host(self):
        """Return (host, target, engine, run_main, local_main) or None after sending 503."""
        try:
            host, target, engine, _records = _control.conveyor_host()
            local_main = _control.board_main()
        except ValueError as e:
            self.reply(503, str(e))
            return None
        run_main = engine if target is not None else local_main
        return host, target, engine, run_main, local_main

    def _maybe_publish_versions(self, sanitized_payload):
        """When a completed worker produced refreshed versions, atomically persist sanitized cli-versions.json,
        invalidate cached reads, and run `dashboard.sh --publish` best-effort."""
        with _PUBLISH_LOCK:
            existing, writable = _read_cli_versions(self.directory)
            if not writable or not _needs_versions_refresh(existing, sanitized_payload):
                return False
            try:
                _write_cli_versions(self.directory, sanitized_payload)
            except (OSError, PermissionError) as e:
                print(f'dashboard: could not write {CLI_VERSIONS_FILE}: {e}', file=sys.stderr, flush=True)
                return False
        _pages.drop_reads()
        cmd = ['bash', os.path.join(_base.HERE, 'dashboard.sh'), '--publish']
        try:
            run = _control.run_script(cmd, CLIS_PUBLISH_LIMIT, env=_control.dash_env(self.directory))
        except subprocess.TimeoutExpired:
            print(f'dashboard: {CLI_VERSIONS_FILE} publish timed out after {CLIS_PUBLISH_LIMIT} s', file=sys.stderr, flush=True)
            return True
        except OSError as e:
            print(f'dashboard: could not run dashboard.sh --publish: {e}', file=sys.stderr, flush=True)
            return True
        if run.returncode != 0:
            why = _update._last_err_line(run.stderr, f'exit {run.returncode}')
            print(f'dashboard: {CLI_VERSIONS_FILE} publish failed (exit {run.returncode}): {why}', file=sys.stderr, flush=True)
        return True

    def _probe_clis(self, host, target, engine, run_main, local_main):
        """Run `conveyor.sh clis status --json` on host, and in parallel on local for two-machine SSH setups."""
        subargs = ['clis', 'status', '--json']
        if target is None:
            host_raw, host_err = self._update_read_json(host, None, engine, run_main, subargs, CLIS_READ_LIMIT)
            return host_raw, host_err, None, None
        local_engine = _update._local_conveyor_root()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            host_fut = pool.submit(self._update_read_json, host, target, engine, run_main, subargs, CLIS_READ_LIMIT)
            local_fut = pool.submit(self._update_read_json, 'local', None, local_engine, local_main, subargs, CLIS_READ_LIMIT)
            host_raw, host_err = host_fut.result()
            local_raw, local_err = local_fut.result()
        return host_raw, host_err, local_raw, local_err

    def _shape_pair(self, host_raw, local_raw, local_err, two_machine, host_label, include_tail):
        """Validate and shape (host, local) payloads for one role (admin includes outputTail; non-admin strips it)."""
        host_obj, err = _sanitize_machine(host_raw, include_tail, host_label)
        if err:
            return None, None, err
        if not two_machine:
            return host_obj, None, None
        if local_err is not None:
            return host_obj, {'error': local_err[1], 'clis': {}, 'worker': None, 'history': []}, None
        local_obj, err = _sanitize_machine(local_raw, include_tail, 'local')
        if err:
            return None, None, err
        return host_obj, local_obj, None

    def clis_get(self):
        """GET /api/clis: read-only CLI version status for any signed-in user; outputTail is admin-only."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see CLI versions')
        is_admin = _auth.is_admin(user)
        info = self._clis_host()
        if info is None:
            return None
        host, target, engine, run_main, local_main = info
        two_machine = target is not None
        host_raw, host_err, local_raw, local_err = self._probe_clis(host, target, engine, run_main, local_main)
        if host_err:
            return self.reply(*host_err)
        host_san, local_san, shape_err = self._shape_pair(host_raw, local_raw, local_err, two_machine, host, False)
        if shape_err:
            return self.reply(502, shape_err)
        sanitized = _build_payload(two_machine, host_san, local_san, local_err)
        if local_err is None:
            self._maybe_publish_versions(sanitized)
        if not is_admin:
            return self.json_reply(200, sanitized, {'Cache-Control': 'no-store'})
        host_adm, local_adm, _ = self._shape_pair(host_raw, local_raw, local_err, two_machine, host, True)
        return self.json_reply(200, _build_payload(two_machine, host_adm, local_adm, local_err), {'Cache-Control': 'no-store'})
