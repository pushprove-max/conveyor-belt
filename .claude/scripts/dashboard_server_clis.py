# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: CLI version monitor and updater routes (/api/clis, /api/clis/check, /api/clis/update),
# run on the Conveyor host over ssh (two-machine) or locally (one machine). Handler (dashboard_server_handler.py)
# inherits Clis.
#   GET  /api/clis         any signed-in user: `conveyor.sh clis status --json` across host (and local in parallel on
#                          two-machine SSH setups), returning {twoMachine, checkedAt, host, local, drift, history}.
#                          Strips outputTail from every history entry and worker object for non-admins and when writing
#                          sanitized $OUT/cli-versions.json after a completed worker refresh.
#   POST /api/clis/check   admin, own_page: `conveyor.sh clis check [--force] --json` in parallel on two-machine SSH
#                          setups, atomically writes sanitized $OUT/cli-versions.json, runs `dashboard.sh --publish`,
#                          and returns the full updated JSON.
#   POST /api/clis/update  admin, own_page: logs ruling via log_ruling() BEFORE invoking `conveyor.sh clis update
#                          <cli> [--force] --json`, forwarding exit 3/4 as 409, exit 2 as 400, SSH 255 as 502, timeout
#                          as 504, and exit 0 as HTTP 202 {status: "started", machine, cli, jobId, worker}.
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
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_update as _update

MAX_CLIS_BODY = 4096
CLIS_READ_LIMIT = 30
CLIS_CHECK_LIMIT = 90
CLIS_LAUNCH_LIMIT = 30
CLIS_PUBLISH_LIMIT = 60
CLIS_LOGIN_MSG = 'log in to manage CLIs'
CLIS_ADMIN_MSG = 'only an admin manages CLI updates'
CLIS_MACHINES = ('host', 'local')
CLI_VERSIONS_FILE = 'cli-versions.json'
_CLIS_LAUNCH_META_KEYS = ('ok', 'lockFile', 'stateFile', 'historyFile')
_COMPLETED_WORKER_STATES = frozenset({'done', 'failed'})
_PUBLISH_LOCK = threading.Lock()


def _validate_clis_check(body):
    err = _base.check_extra(body, ('force',))
    if err:
        return None, err
    force = body.get('force', True)
    if not isinstance(force, bool):
        return None, 'force must be a boolean'
    return {'force': force}, None


def _format_update_reply(run, run_host, machine, cli):
    """Map a completed `conveyor.sh clis update --json` process into (status, payload) or (None, (code, msg))."""
    if run.returncode != 0:
        code = 409 if run.returncode in (3, 4) else (400 if run.returncode == 2 else 502)
        try:
            err_obj = json.loads(run.stdout)
        except ValueError:
            err_obj = None
        if not isinstance(err_obj, dict):
            msg = _update._last_err_line(run.stderr, f'{run_host} refused CLI update (exit {run.returncode})')
            err_obj = {'ok': False, 'error': msg}
        return (code, err_obj), None
    try:
        obj = json.loads(run.stdout)
    except ValueError:
        return None, (502, f'{run_host} gave invalid JSON')
    if not isinstance(obj, dict) or obj.get('ok') is False:
        return None, (502, f'{run_host} gave an unexpected JSON shape')
    job_id = obj.get('jobId')
    if not (isinstance(job_id, str) and job_id):
        return None, (502, f'{run_host} gave an unexpected JSON shape: missing jobId')
    worker = {k: v for k, v in obj.items() if k not in _CLIS_LAUNCH_META_KEYS}
    return (202, {'status': 'started', 'machine': machine, 'cli': cli, 'jobId': job_id, 'worker': worker}), None


def _validate_clis_update(body):
    err = _base.check_extra(body, ('cli', 'machine', 'force'))
    if err:
        return None, err
    cli = body.get('cli')
    allowed_clis = ', '.join(sorted(_term_foreman.TERM_FOREMAN_CLIS))
    if not isinstance(cli, str) or cli not in _term_foreman.TERM_FOREMAN_CLIS:
        return None, f'cli must be one of: {allowed_clis}'
    machine = body.get('machine', 'host')
    if not isinstance(machine, str) or machine not in CLIS_MACHINES:
        return None, 'machine must be host or local'
    force = body.get('force', False)
    if not isinstance(force, bool):
        return None, 'force must be a boolean'
    return {'cli': cli, 'machine': machine, 'force': force}, None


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
    """Mixin adding GET /api/clis, POST /api/clis/check, and POST /api/clis/update to Handler."""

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

    def _publish_versions(self, sanitized_payload, force=False):
        """Atomically persist sanitized cli-versions.json (when writable and either force=True or a completed
        worker refreshed versions), invalidate cached reads, and run `dashboard.sh --publish` best-effort."""
        with _PUBLISH_LOCK:
            existing, writable = _read_cli_versions(self.directory)
            if not writable or (not force and not _needs_versions_refresh(existing, sanitized_payload)):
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

    def _maybe_publish_versions(self, sanitized_payload):
        """When a completed worker produced refreshed versions, atomically persist and publish cli-versions.json."""
        return self._publish_versions(sanitized_payload, force=False)

    def _probe_clis(self, host, target, engine, run_main, local_main, subargs=None, limit=CLIS_READ_LIMIT):
        """Run `conveyor.sh <subargs>` on host, and in parallel on local for two-machine SSH setups."""
        if subargs is None:
            subargs = ['clis', 'status', '--json']
        if target is None:
            host_raw, host_err = self._update_read_json(host, None, engine, run_main, subargs, limit)
            return host_raw, host_err, None, None
        local_engine = _update._local_conveyor_root()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            host_fut = pool.submit(self._update_read_json, host, target, engine, run_main, subargs, limit)
            local_fut = pool.submit(self._update_read_json, 'local', None, local_engine, local_main, subargs, limit)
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

    def clis_check_post(self):
        """POST /api/clis/check: admin-only upstream CLI version refresh across host (and local in parallel)."""
        authed = self._authorize_update_post(
            max_body=MAX_CLIS_BODY,
            login_msg=CLIS_LOGIN_MSG,
            admin_msg=CLIS_ADMIN_MSG,
            validator=_validate_clis_check,
        )
        if authed is None:
            return None
        _user, data = authed
        info = self._clis_host()
        if info is None:
            return None
        host, target, engine, run_main, local_main = info
        two_machine = target is not None
        subargs = ['clis', 'check'] + (['--force'] if data['force'] else []) + ['--json']
        host_raw, host_err, local_raw, local_err = self._probe_clis(
            host, target, engine, run_main, local_main, subargs=subargs, limit=CLIS_CHECK_LIMIT
        )
        if host_err:
            return self.reply(*host_err)
        host_san, local_san, shape_err = self._shape_pair(host_raw, local_raw, local_err, two_machine, host, False)
        if shape_err:
            return self.reply(502, shape_err)
        sanitized = _build_payload(two_machine, host_san, local_san, local_err)
        if local_err is None:
            self._publish_versions(sanitized, force=True)
        host_adm, local_adm, _ = self._shape_pair(host_raw, local_raw, local_err, two_machine, host, True)
        return self.json_reply(200, _build_payload(two_machine, host_adm, local_adm, local_err), {'Cache-Control': 'no-store'})

    def clis_update_post(self):
        """POST /api/clis/update: admin-only log-first detached CLI updater launch returning HTTP 202."""
        authed = self._authorize_update_post(
            max_body=MAX_CLIS_BODY,
            login_msg=CLIS_LOGIN_MSG,
            admin_msg=CLIS_ADMIN_MSG,
            validator=_validate_clis_update,
        )
        if authed is None:
            return None
        user, data = authed
        info = self._clis_host()
        if info is None:
            return None
        host, target, engine, run_main, local_main = info
        machine, cli, force = data['machine'], data['cli'], data['force']
        if machine == 'local' and target is None:
            return self.reply(400, 'machine local is only available on a two-machine SSH setup')
        if machine == 'local':
            run_host, run_target, run_engine, run_dir = 'local', None, _update._local_conveyor_root(), local_main
        else:
            run_host, run_target, run_engine, run_dir = host, target, engine, run_main
        subargs = ['clis', 'update', cli] + (['--force'] if force else []) + ['--json']
        answer = f'{cli} on {machine}' + (' (force)' if force else '')
        _, rerr = self._log_update_ruling('Board CLI update', answer, user)
        if rerr:
            return self.reply(*rerr)
        print(f'dashboard: cli update {answer} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        script = _update._conv_cmd(run_dir, run_engine, subargs, remote=run_target is not None)
        err, run = self._update_run(run_host, run_target, script, CLIS_LAUNCH_LIMIT)
        if err:
            return self.reply(*err)
        reply, perr = _format_update_reply(run, run_host, machine, cli)
        if perr:
            return self.reply(*perr)
        return self.json_reply(reply[0], reply[1], {'Cache-Control': 'no-store'})
