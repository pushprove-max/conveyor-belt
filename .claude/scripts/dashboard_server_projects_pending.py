# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: persistent pending remote project registrations (0600 atomic JSON file beside AUTH),
# background poller thread (30 s interval while pending, idle with no SSH calls when empty), shared `project status`
# runner, and locked idempotent host.json record updates.
import datetime
import errno
import fcntl
import json
import os
import re
import shlex
import stat
import sys
import tempfile
import threading

import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_pages as _pages
import dashboard_server_tracker as _tracker
import dashboard_server_update as _update

PROJECTS_READ_LIMIT = 30
JOB_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$')
HOST_NAME_RE = re.compile(r'^[A-Za-z0-9._-]+$')
HOST_PATH_RE = re.compile(r'^/[^\x00-\x1f\x7f]*$')
_ISO_UTC_RE = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{6})?Z$')

PENDING_PROJECTS_FILE = os.path.join(os.path.dirname(_base.AUTH), 'dashboard-pending-projects.json')
PENDING_POLL_SEC = 30.0
PENDING_MAX_AGE_SEC = 7 * 86400
_PENDING_ENTRY_KEYS = frozenset({'job', 'host', 'at'})

_HOST_RECORD_LOCK = threading.Lock()
_PENDING_LOCK = threading.Lock()
POLLER = [None]


def _now_utc():
    return datetime.datetime.now(datetime.timezone(datetime.timedelta(0)))  # Python 3.9+; ruff 0.17 enables UP017 by default


def _format_utc(dt):
    return dt.astimezone(datetime.timezone(datetime.timedelta(0))).isoformat(timespec='microseconds').replace('+00:00', 'Z')  # Python 3.9+; ruff 0.17 enables UP017 by default


def _parse_utc(raw):
    if not isinstance(raw, str) or not _ISO_UTC_RE.fullmatch(raw):
        return None
    fmt = '%Y-%m-%dT%H:%M:%S.%fZ' if '.' in raw else '%Y-%m-%dT%H:%M:%SZ'
    try:
        return datetime.datetime.strptime(raw, fmt).replace(tzinfo=datetime.timezone(datetime.timedelta(0)))  # Python 3.9+; ruff 0.17 enables UP017 by default
    except ValueError:
        return None


def _host_records_list(doc):
    raw_records = doc.get('records')
    if 'records' in doc and raw_records is not None:
        if not isinstance(raw_records, list):
            raise TypeError('conveyor/host.json records must be a list')
        return list(raw_records)
    if isinstance(doc.get('main'), str) and doc['main']:
        return [{'repo': 'project', 'main': doc['main']}]
    return []


def _write_json_atomic(path, doc, mode, prefix):
    _tracker._tracker_auth_mod()  # ensures PLUGIN_ROOT/conveyor is on sys.path
    from pylib.tables import flushed
    tfd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=prefix)
    try:
        with os.fdopen(tfd, 'w', encoding='utf-8') as fh:
            json.dump(doc, fh, indent=2)
            fh.write('\n')
            fh.flush()
            flushed(fh.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except OSError:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def _read_host_doc_locked(hpath):
    if os.path.islink(hpath):
        raise ValueError('conveyor/host.json must not be a symlink')
    fd = os.open(hpath, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    with os.fdopen(fd, encoding='utf-8') as fh:
        mode = stat.S_IMODE(os.fstat(fh.fileno()).st_mode)
        doc = json.loads(fh.read())
    if not isinstance(doc, dict):
        raise TypeError('conveyor/host.json must be a JSON object')
    return doc, mode


def _validate_record_identity(repo_name, target_dir):
    if not isinstance(repo_name, str) or not HOST_NAME_RE.fullmatch(repo_name) or repo_name in ('.', '..'):
        return 'finished job returned an invalid project name'
    if not isinstance(target_dir, str) or not HOST_PATH_RE.fullmatch(target_dir):
        return 'finished job returned an invalid targetDir'
    return None


def _match_host_record(records, repo_name, target_dir):
    """Return ('registered', None), ('conflict', reason), or ('missing', None) for (repo_name, target_dir)."""
    want_main = target_dir.rstrip('/') or '/'
    if any(
        isinstance(r, dict) and isinstance(r.get('main'), str) and (r['main'].rstrip('/') or '/') == want_main
        for r in records
    ):
        return 'registered', None
    if any(isinstance(r, dict) and r.get('repo') == repo_name for r in records):
        return 'conflict', f'conveyor/host.json already has a different record named {repo_name}'
    return 'missing', None


def host_record_state(repo_name, target_dir):
    """Read-only check of host.json (no lock file, no writes).
    Returns ('registered'|'missing'|'conflict'|'error', reason_or_None)."""
    err = _validate_record_identity(repo_name, target_dir)
    if err:
        return 'error', err
    try:
        doc, _mode = _read_host_doc_locked(_control.host_path())
        records = _host_records_list(doc)
    except (OSError, ValueError, TypeError) as e:
        return 'error', f'could not read conveyor/host.json: {e}'
    return _match_host_record(records, repo_name, target_dir)


class HostRecordConflictError(ValueError):
    """Raised when host.json already assigns the requested repo name to a different main folder."""


def annotate_registered(data, *, job_id=None, pending_path=None):
    """Read-only: attach registered, registrationPending, and optional registrationError to a project status dict."""
    if data.get('state') != 'done':
        data['registered'] = False
        data['registrationPending'] = False
        return
    status, reason = host_record_state(data.get('name'), data.get('targetDir'))
    data['registered'] = (status == 'registered')
    if reason:
        data['registrationError'] = reason
    if status == 'missing':
        jid = data.get('id') if job_id is None else job_id
        try:
            pending = any(e['job'] == jid for e in read_pending(pending_path))
        except (OSError, ValueError) as e:
            data['registrationPending'] = False
            data['registrationError'] = f'could not read pending registrations: {e}'
            return
        data['registrationPending'] = pending
        if not pending:
            data['registrationError'] = 'not queued to be added to conveyor/host.json; add its record to conveyor/host.json'
    else:
        data['registrationPending'] = False


def _ensure_host_record(repo_name, target_dir):
    """Idempotently append {repo, main} to the Board's own host.json under lock (atomic replace).
    Returns True if added, False if a record for target_dir already exists; raises ValueError/TypeError/OSError on
    unsafe files or conflicting repo names."""
    err = _validate_record_identity(repo_name, target_dir)
    if err:
        raise ValueError(err)
    hpath = _control.host_path()
    os.makedirs(os.path.dirname(hpath), mode=0o700, exist_ok=True)
    with _HOST_RECORD_LOCK:
        lfd = os.open(hpath + '.lock', os.O_CREAT | os.O_WRONLY | getattr(os, 'O_NOFOLLOW', 0), 0o600)
        try:
            fcntl.flock(lfd, fcntl.LOCK_EX)
            doc, mode = _read_host_doc_locked(hpath)
            records = _host_records_list(doc)
            status, reason = _match_host_record(records, repo_name, target_dir)
            if status == 'registered':
                return False
            if status == 'conflict':
                raise HostRecordConflictError(reason)
            records.append({'repo': repo_name, 'main': target_dir})
            doc['records'] = records
            _write_json_atomic(hpath, doc, mode, '.host.json.')
        finally:
            os.close(lfd)
    # Re-read through hostfile.sh so the updated file is verified and cached cleanly.
    _control.read_host_file(_control.board_main())
    return True


def _validate_pending_entry(item, path, idx):
    if not isinstance(item, dict) or set(item) != _PENDING_ENTRY_KEYS:
        raise ValueError(f'{path}: entry {idx} must be an object with keys job, host, at')
    job_id, host, at = item['job'], item['host'], item['at']
    if not isinstance(job_id, str) or not JOB_ID_RE.fullmatch(job_id):
        raise ValueError(f'{path}: entry {idx} has invalid job id')
    if not isinstance(host, str) or not host or host.startswith('-') or _tracker._has_ctrl(host):
        raise ValueError(f'{path}: entry {idx} has invalid host')
    if _parse_utc(at) is None:
        raise ValueError(f'{path}: entry {idx} has invalid at timestamp')
    return {'job': job_id, 'host': host, 'at': at}


def _read_pending_unlocked(path):
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    except OSError as e:
        if e.errno == errno.ENOENT:
            return []
        raise
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError(f'{path} must be a regular file')
        with os.fdopen(fd, 'r', encoding='utf-8') as fh:
            fd = -1
            doc = json.loads(fh.read())
    finally:
        if fd >= 0:
            os.close(fd)
    if not isinstance(doc, dict) or set(doc) != {'entries'} or not isinstance(doc['entries'], list):
        raise ValueError(f'{path} must be a JSON object with an entries list')
    return [_validate_pending_entry(item, path, i) for i, item in enumerate(doc['entries'])]


def read_pending(path=None):
    """Read pending remote registrations strictly; ENOENT returns []."""
    target = PENDING_PROJECTS_FILE if path is None else path
    return _read_pending_unlocked(target)


def _mutate_pending(fn, path=None):
    target = PENDING_PROJECTS_FILE if path is None else path
    os.makedirs(os.path.dirname(target), mode=0o700, exist_ok=True)
    nofollow = getattr(os, 'O_NOFOLLOW', 0)
    with _PENDING_LOCK:
        lfd = os.open(target + '.lock', os.O_CREAT | os.O_RDWR | nofollow, 0o600)
        try:
            os.fchmod(lfd, 0o600)
            fcntl.flock(lfd, fcntl.LOCK_EX)
            entries = _read_pending_unlocked(target)
            updated, changed = fn(entries)
            if changed:
                _write_json_atomic(target, {'entries': updated}, 0o600, '.pending-projects.')
            return updated
        finally:
            os.close(lfd)


def enqueue_pending(job_id, host, *, at=None, path=None):
    """Record {job, host, at} in the 0600 pending file (replacing any existing entry for job_id) and wake the poller."""
    if not isinstance(job_id, str) or not JOB_ID_RE.fullmatch(job_id):
        raise ValueError('invalid project job id')
    if not isinstance(host, str) or not host or host.startswith('-') or _tracker._has_ctrl(host):
        raise ValueError('invalid remote host name')
    stamp = _format_utc(_now_utc()) if at is None else at
    if _parse_utc(stamp) is None:
        raise ValueError('invalid timestamp')

    def _add(entries):
        kept = [e for e in entries if e['job'] != job_id]
        kept.append({'job': job_id, 'host': host, 'at': stamp})
        return kept, True

    _mutate_pending(_add, path=path)
    poller = POLLER[0]
    if poller is not None:
        poller.wake()
    return stamp


def remove_pending(job_id, *, if_at=None, path=None):
    """Remove job_id from the pending file; when if_at is set, keep any newer entry replaced by a retry."""
    def _drop(entries):
        kept = [
            e for e in entries
            if not (e['job'] == job_id and (if_at is None or e['at'] == if_at))
        ]
        return kept, len(kept) != len(entries)

    _mutate_pending(_drop, path=path)


def run_project_status(host, target, engine, job_id, timeout=PROJECTS_READ_LIMIT, exec_fn=None):
    """Run `conveyor.sh project status <job_id> --json`; return (data, None) or (None, (http_code, msg))."""
    q = shlex.quote
    script = f'{_base.portable_path(engine)}env -u CONVEYOR_MAIN bash {q(engine + "/conveyor/conveyor.sh")} project status {q(job_id)} --json'
    runner = _tracker.exec_host_script if exec_fn is None else exec_fn
    err, run = runner(host, target, script, None, timeout)
    if err:
        return None, err
    if run.returncode != 0:
        msg = _update._last_err_line(run.stderr, f'{host} refused it (exit {run.returncode})')
        if 'not found' in msg.lower():
            return None, (404, msg)
        return None, (400 if run.returncode == 2 else 502, msg)
    try:
        data = json.loads(run.stdout)
    except ValueError:
        return None, (502, f'{host} returned invalid JSON')
    if not isinstance(data, dict):
        return None, (502, f'{host} returned an unexpected JSON shape')
    return data, None


class PendingProjects:
    """Background daemon that registers finished remote projects without an open Board page."""

    def __init__(self, directory=None, interval=PENDING_POLL_SEC, path=None):
        self.directory = directory
        self.interval = interval
        self.path = path
        self.cond = threading.Condition()
        self.stopped = False
        self.woken = False

    def wake(self):
        with self.cond:
            self.woken = True
            self.cond.notify_all()

    def stop(self):
        with self.cond:
            self.stopped = True
            self.cond.notify_all()

    def _log(self, msg):
        print(f'dashboard: {msg}', file=sys.stderr, flush=True)

    def _handle_done(self, entry, data):
        job_id = entry['job']
        try:
            added = _ensure_host_record(data.get('name'), data.get('targetDir'))
        except HostRecordConflictError as e:
            # Keep the pending entry so the project registers once the owner resolves the conflict (or expires after 7 days).
            self._log(f'could not register remote project for job {job_id}: {e}; will retry')
            return
        except (ValueError, TypeError) as e:
            self._log(f'could not register remote project for job {job_id}: {e}')
            remove_pending(job_id, if_at=entry['at'], path=self.path)
            return
        except OSError as e:
            self._log(f'could not update host.json for job {job_id}: {e}')
            return
        if added:
            if self.directory:
                _base.drop_history_key(self.directory)
                _pages.drop_reads()
            self._log(f'registered remote project {data.get("name")} ({job_id})')
        remove_pending(job_id, if_at=entry['at'], path=self.path)

    def _check_entry(self, entry, now):
        job_id, host, at = entry['job'], entry['host'], entry['at']
        created = _parse_utc(at)
        if created is None or (now - created).total_seconds() > PENDING_MAX_AGE_SEC:
            self._log(f'dropping expired pending project registration {job_id} on {host} (older than 7 days)')
            remove_pending(job_id, if_at=at, path=self.path)
            return
        try:
            cur_host, target, engine, _records = _control.conveyor_host()
        except ValueError as e:
            self._log(f'pending project {job_id} deferred: {e}')
            return
        if target is None or cur_host != host:
            self._log(f'pending project {job_id} deferred: configured host is {cur_host!r}, expected remote {host!r}')
            return
        data, err = run_project_status(cur_host, target, engine, job_id)
        if err:
            self._log(f'pending project {job_id} status check failed ({err[0]}): {err[1]}')
            return
        state = data.get('state')
        if state == 'done':
            self._handle_done(entry, data)
        elif state == 'failed':
            remove_pending(job_id, if_at=at, path=self.path)

    def poll_once(self, *, now=None):
        """Check all currently pending remote entries once; makes no SSH calls when none exist."""
        try:
            entries = read_pending(self.path)
        except (OSError, ValueError) as e:
            self._log(f'cannot read pending project registrations: {e}')
            return False
        if not entries:
            return False
        cur_now = _now_utc() if now is None else now
        for entry in entries:
            with self.cond:
                if self.stopped:
                    return True
            self._check_entry(entry, cur_now)
        try:
            return bool(read_pending(self.path))
        except (OSError, ValueError):
            return False

    def run(self):
        while True:
            with self.cond:
                if self.stopped:
                    return
                self.woken = False
            has_more = self.poll_once()
            with self.cond:
                if self.stopped:
                    return
                if self.woken:
                    continue
                if has_more:
                    self.cond.wait(timeout=self.interval)
                else:
                    self.cond.wait()
