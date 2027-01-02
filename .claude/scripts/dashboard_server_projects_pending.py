# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: persistent pending project registrations (0600 atomic JSON file beside AUTH),
# background poller thread (30 s interval while pending, idle with no SSH calls when empty), shared `project status`
# runner, locked idempotent host.json record updates, and the copy of a registered project to the Board's machine with
# its engine and the Conveyor plugin on (on one machine the plugin alone). An entry stays in the file until that is done,
# so the next server does it again when it failed or was cut off.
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

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_pages as _pages
import dashboard_server_project_checkout as _project_checkout
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_lane as _term_lane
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
FAILED_POLL_SEC = 300.0  # a failed job waits for a retry, which can come from a terminal
_PENDING_ENTRY_KEYS = frozenset({'job', 'host', 'at'})

_HOST_RECORD_LOCK = threading.Lock()
_PENDING_LOCK = threading.Lock()
_REGISTER_LOCK = threading.Lock()  # one press of Add it to the Board at a time: see handle_register()
POLLER = [None]

COPY_RUNNING = {'state': 'running', 'reason': None}
COPY_DONE = {'state': 'done', 'reason': None}
# Wizard job -> COPY_RUNNING, COPY_DONE or the failed state of its last copy. In memory only: after a restart the poller
# makes the copy again and gets the reason that holds then.
_COPIES = {}
_COPIES_LOCK = threading.Lock()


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


def _json_text(doc):
    """The content of a file that _write_json_atomic() writes."""
    return json.dumps(doc, indent=2) + '\n'


def _write_json_atomic(path, doc, mode, prefix, check=None):
    """check() runs when the new file is complete, just before it takes path's place. If it raises, path stays as it is."""
    _tracker._tracker_auth_mod()  # ensures PLUGIN_ROOT/conveyor is on sys.path
    from pylib.tables import flushed
    tfd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=prefix)
    try:
        with os.fdopen(tfd, 'w', encoding='utf-8') as fh:
            fh.write(_json_text(doc))
            fh.flush()
            flushed(fh.fileno())
        os.chmod(tmp, mode)
        if check:
            check()
        os.replace(tmp, path)
    except (OSError, ValueError):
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
    """Return ('registered', None), ('conflict', reason), or ('missing', None) for (repo_name, target_dir).
    A name that another folder has is a conflict also when target_dir has a record with another name: what opens
    repo_name would open the other folder's project."""
    want_main = _term_lane._term_clean_abs_dir(target_dir)
    mains = [(r.get('repo'), _term_lane._term_clean_abs_dir(r.get('main'))) for r in records if isinstance(r, dict)]
    named = [main for repo, main in mains if repo == repo_name]
    if named and want_main not in named:
        return 'conflict', f'conveyor/host.json already has a different record named {repo_name}'
    if any(main == want_main for _, main in mains):
        return 'registered', None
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
    """Read-only: attach registered, registrationPending, and optional registrationError to a project status dict.
    registrationPending: the poller still has the job to register, also when a conflict stops it now."""
    data['registered'] = False
    data['registrationPending'] = False
    if data.get('state') != 'done':
        return
    status, reason = host_record_state(data.get('name'), data.get('targetDir'))
    if status == 'registered':
        data['registered'] = True
        return
    jid = data.get('id') if job_id is None else job_id
    try:
        data['registrationPending'] = any(e['job'] == jid and 'copy' not in e for e in read_pending(pending_path))
    except (OSError, ValueError) as e:
        fault = f'could not read pending registrations: {e}'
        reason = f'{reason}; {fault}' if reason else fault
    if not reason and not data['registrationPending']:
        reason = 'The setup is done, but the project is not on the Board yet.'
    if reason:
        data['registrationError'] = reason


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
    if not isinstance(item, dict) or set(item) - {'copy', 'failedRead'} != _PENDING_ENTRY_KEYS:
        raise ValueError(f'{path}: entry {idx} must be an object with keys job, host, at, copy once registered, and failedRead while failed')
    job_id, host, at = item['job'], item['host'], item['at']
    if not isinstance(job_id, str) or not JOB_ID_RE.fullmatch(job_id):
        raise ValueError(f'{path}: entry {idx} has invalid job id')
    if not isinstance(host, str) or not host or host.startswith('-') or _tracker._has_ctrl(host):
        raise ValueError(f'{path}: entry {idx} has invalid host')
    if _parse_utc(at) is None:
        raise ValueError(f'{path}: entry {idx} has invalid at timestamp')
    if 'failedRead' in item and _parse_utc(item['failedRead']) is None:
        raise ValueError(f'{path}: entry {idx} has invalid failedRead timestamp')
    if 'copy' in item and (not isinstance(item['copy'], str) or not HOST_PATH_RE.fullmatch(item['copy'])):
        raise ValueError(f'{path}: entry {idx} has invalid copy folder')
    return dict(item)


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


def _is_pending(job_id):
    """Whether the job has an entry: it waits to be registered, or its copy is not made yet or failed."""
    return any(e['job'] == job_id for e in read_pending())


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


def enqueue_pending(job_id, host, *, at=None, copy=None, path=None):
    """Record {job, host, at} in the 0600 pending file (replacing any existing entry for job_id) and wake the poller.
    copy: the folder of a project that is on the Board already, so that only its copy is left."""
    if not isinstance(job_id, str) or not JOB_ID_RE.fullmatch(job_id):
        raise ValueError('invalid project job id')
    if not isinstance(host, str) or not host or host.startswith('-') or _tracker._has_ctrl(host):
        raise ValueError('invalid remote host name')
    stamp = _format_utc(_now_utc()) if at is None else at
    if _parse_utc(stamp) is None:
        raise ValueError('invalid timestamp')

    def _add(entries):
        kept = [e for e in entries if e['job'] != job_id]
        kept.append({'job': job_id, 'host': host, 'at': stamp, **({'copy': copy} if copy else {})})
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


def _replace_entry(entry, new, path=None):
    """Put new in the place of entry, and return new. An entry that a retry replaced since it was read stays."""
    if new != entry:
        _mutate_pending(lambda entries: ([new if e == entry else e for e in entries], entry in entries), path=path)
    return new


def _mark_registered(entry, target_dir, path=None):
    """Record in the entry that its project is on the Board and that only the copy of target_dir is left, so that the
    next server does not add a project that was taken off the Board since then."""
    _replace_entry(entry, {**entry, 'copy': target_dir}, path=path)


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


def _repo_at(records, main):
    """The repo in records (repo -> build host folder) whose folder is main, or None."""
    want = _term_lane._term_clean_abs_dir(main)
    return next((r for r, m in records.items() if _term_lane._term_clean_abs_dir(m) == want), None)


def _board_checkout(main, *, copy):
    """Verify and return the checkout on the Board's machine of the project whose build host folder is main.
    Verify that the Conveyor plugin is on there for a Claude Code Foreman that New terminal starts, and that a copy has
    the engine that the hooks of each CLI run from. copy makes the checkout when there is none, takes the engine and turns
    the plugin on. On one machine the checkout is main itself. Refused, ValueError or OSError gives the reason."""
    from pylib import claudeplugin, foremanclone
    meta = _term_foreman._term_host_meta()
    repo = _repo_at(meta['recordsMap'], main)
    if repo is None:
        raise ValueError(f'conveyor/host.json has no record for {main}')
    if _term_foreman._term_is_remote(meta):
        checkout, _ = _project_checkout.remote_project_checkout(repo, meta, copy=copy, wizard=True)
    else:
        checkout = _term_foreman.term_own_checkout(repo, meta)
    # That of New terminal's login shell: its data folder, where the engine goes, can be another than this service's.
    env = _project_checkout.terminal_claude_env(checkout)
    if _term_foreman._term_is_remote(meta):
        if copy:
            # A take can start an old Board again, which would end this copy. The loop and the hooks do that later.
            foremanclone.take(checkout, env={**env, 'CONVEYOR_SETUP_NO_RENEW': '1'})
        else:
            foremanclone.check(checkout, env=env)
    if copy:
        claudeplugin.turn_on(checkout, board=_control.board_main(), env=env)
    else:
        claudeplugin.check(checkout, env=env)
    return checkout


def _copy_here(job_id, main):
    result = {'state': 'failed', 'reason': "The copy stopped on an error that the Board's log shows."}
    try:
        _board_checkout(main, copy=True)
        result = COPY_DONE
    except (_auth.Refused, ValueError, OSError) as e:
        result = {'state': 'failed', 'reason': str(e)}
        print(f'dashboard: could not make {main} ready on this machine: {e}', file=sys.stderr, flush=True)
    finally:
        with _COPIES_LOCK:
            _COPIES[job_id] = result
    if result is COPY_DONE:
        try:
            remove_pending(job_id)
        except (OSError, ValueError) as e:
            # The next server finds the checkout and tries again.
            print(f'dashboard: could not remove pending project {job_id}: {e}', file=sys.stderr, flush=True)


def _last_copy(job_id):
    with _COPIES_LOCK:
        return _COPIES.get(job_id)


def start_copy(job_id, target_dir):
    """Copy the job's registered project to the Board's machine, and turn the Conveyor plugin on there, in the background,
    unless its copy runs already."""
    with _COPIES_LOCK:
        if _COPIES.get(job_id) is COPY_RUNNING:
            return
        _COPIES[job_id] = COPY_RUNNING
    threading.Thread(target=_copy_here, args=(job_id, target_dir), name=f'board-copy {job_id}', daemon=True).start()


def _copy_state(target_dir, job_id):
    """The state of the copy, from the address that the project has on the build host now. After a failed copy the reason
    has the copy's error and the error of this check. BuildHostSilent when no copy failed and the address is not known:
    neither done nor failed would be true, and the wizard reads the job again. A done copy has a reason when Claude Code
    still asks to trust it."""
    fault = None
    queued = False
    try:
        queued = _is_pending(job_id)
    except (OSError, ValueError) as e:
        fault = f'could not read pending registrations: {e}'
    last = _last_copy(job_id)
    if last is COPY_RUNNING or (queued and last is None):
        return COPY_RUNNING
    failed = last if last is not COPY_DONE else None
    try:
        checkout = _board_checkout(target_dir, copy=False)
    except (_auth.Refused, ValueError, OSError) as e:
        if failed is None and isinstance(e, _project_checkout.BuildHostSilent):
            raise
        earlier, reason = failed['reason'] if failed else fault, str(e)
        if earlier and earlier.startswith(reason):
            reason = earlier  # the same fault, with what to do
        elif earlier:
            reason = f'{earlier.rstrip(".")}. A new check of the checkout also failed: {reason}'
        return {'state': 'failed', 'reason': reason}
    return {**COPY_DONE, 'reason': _project_checkout.trust_fault(checkout)}


def read_job(host, target, engine, job_id, exec_fn):
    """The job's status with its registration and, for a registered project, the Board's own last step: the copy to the
    Board's machine with the plugin on, or only the plugin when the build host is this machine (target, its ssh target,
    is None). Returns as run_project_status() does."""
    data, err = run_project_status(host, target, engine, job_id, exec_fn=exec_fn)
    if err:
        return None, err
    annotate_registered(data, job_id=job_id)
    if data['registered']:
        try:
            state = _copy_state(data['targetDir'], job_id)
        except _project_checkout.BuildHostSilent as e:
            return None, (502, str(e))
        name = 'board-plugin' if target is None else 'board-copy'
        data['steps'] = [*(data.get('steps') or []), {'name': name, 'lastLine': '', **state}]
    return data, None


def _register(job_id, data, directory):
    """Put the finished job's project on the Board and drop the Board's kept reads. Returns and raises as
    _ensure_host_record() does."""
    added = _ensure_host_record(data.get('name'), data.get('targetDir'))
    if added:
        if directory:
            _base.drop_history_key(directory)
            _pages.drop_reads()
        print(f'dashboard: registered remote project {data["name"]} ({job_id})', file=sys.stderr, flush=True)
    return added


def validate_job_body(body):
    err = _base.check_extra(body, frozenset({'id'}))
    if err:
        return None, err
    job_id = body.get('id')
    if not isinstance(job_id, str) or not JOB_ID_RE.fullmatch(job_id):
        return None, 'id must be a valid project job id'
    return job_id, None


def handle_copy(handler, job_id, user):
    """POST /api/projects/copy {id}: make the Board's own last step of the finished job again (read_job()). The job stays
    as it is."""
    info = handler._projects_host()
    if info is None:
        return None
    host, target, engine = info
    data, err = run_project_status(host, target, engine, job_id, exec_fn=handler._tracker_exec)
    if err:
        return handler._projects_reply_err(*err)
    annotate_registered(data, job_id=job_id)
    if not data['registered']:
        return handler._projects_reply_err(409, data.get('registrationError') or 'the project is not on the Board yet')
    try:
        # A copy that is not made has an entry, so that the next server makes it and has its reason.
        if not _is_pending(job_id):
            enqueue_pending(job_id, host, copy=data['targetDir'])
    except (OSError, ValueError) as e:
        return handler._projects_reply_err(500, f'the copy did not start: it could not be saved: {e}')
    start_copy(job_id, data['targetDir'])
    print(f'dashboard: project copy {job_id} by {user} from {handler.client_address[0]}', file=sys.stderr, flush=True)
    return handler.json_reply(202, {'id': job_id, 'state': 'running'}, {'Cache-Control': 'no-store'})


def handle_register(handler, job_id, user):
    """POST /api/projects/register {id}: put the finished job's project on the Board, then start the Board's own last
    step, as the poller does. When the project is on the Board already, it only starts that step, if the step is failed
    and the job has no entry: an earlier press that could not save the step leaves it so. A step that was saved and then
    failed keeps its entry, and waits for Try again. _REGISTER_LOCK: a second press must not come between the first one's
    record and its entry, where the step looks like one that could not be saved."""
    info = handler._projects_host()
    if info is None:
        return None
    host, target, engine = info
    data, err = run_project_status(host, target, engine, job_id, exec_fn=handler._tracker_exec)
    if err:
        return handler._projects_reply_err(*err)
    if data.get('state') != 'done':
        return handler._projects_reply_err(409, f'the setup of the project is not done: {data.get("state")}')
    with _REGISTER_LOCK:
        try:
            added = _register(job_id, data, handler.directory)
        except HostRecordConflictError as e:
            return handler._projects_reply_err(409, str(e))
        except (ValueError, TypeError, OSError) as e:
            return handler._projects_reply_err(500, f'could not add the project to the Board: {e}')
        if added:
            print(f'dashboard: project register {job_id} by {user} from {handler.client_address[0]}', file=sys.stderr, flush=True)
        try:
            start = added or (not _is_pending(job_id) and _copy_state(data['targetDir'], job_id)['state'] == 'failed')
        except _project_checkout.BuildHostSilent as e:
            return handler._projects_reply_err(502, f'the project is on the Board, but its last step could not be checked: {e}')
        except (OSError, ValueError) as e:
            return handler._projects_reply_err(500, f'the project is on the Board, but its last step could not be checked: {e}')
        if start:
            try:
                enqueue_pending(job_id, host, copy=data['targetDir'])
            except (OSError, ValueError) as e:
                return handler._projects_reply_err(500, f'the project is on the Board, but its last step did not start: it could not be saved: {e}')
            start_copy(job_id, data['targetDir'])
    return handler.json_reply(200, {'id': job_id, 'registered': True}, {'Cache-Control': 'no-store'})


class PendingProjects:
    """Background daemon that registers finished projects and makes the Board's own last step without an open page."""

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
            _register(job_id, data, self.directory)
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
        start_copy(job_id, data['targetDir'])
        _mark_registered(entry, data['targetDir'], path=self.path)

    def _check_entry(self, entry, clock):
        """clock() gives the time now: the host lookup, a write and the read can each take long."""
        job_id, host, at = entry['job'], entry['host'], entry['at']
        if _last_copy(job_id) is not None:
            return  # this server's copy runs or ended: a failed one waits for Try again or for the next server
        try:
            cur_host, target, engine, records = _control.conveyor_host()
        except ValueError as e:
            self._log(f'pending project {job_id} deferred: {e}')
            return
        now = clock()
        elsewhere = cur_host != host
        # A copy of a project on the Board has no time limit: its entry is what gives the next server the reason.
        if (elsewhere or 'copy' not in entry) and (now - _parse_utc(at)).total_seconds() > PENDING_MAX_AGE_SEC:
            self._log(f'dropping expired pending project registration {job_id} on {host} (older than 7 days)')
            remove_pending(job_id, if_at=at, path=self.path)
            return
        if elsewhere:
            self._log(f'pending project {job_id} deferred: configured host is {cur_host!r}, expected {host!r}')
            return
        if 'copy' in entry:
            if _repo_at(records, entry['copy']) is None:
                self._log(f'dropping the copy of {entry["copy"]} ({job_id}): the project is not on the Board')
                remove_pending(job_id, if_at=at, path=self.path)
                return
            start_copy(job_id, entry['copy'])
            return
        # failedRead: when the last read of a failed job started, in the file so that the next server keeps the interval
        # too. A retry from the Board makes a new entry without it, so its job is read at once.
        if 'failedRead' in entry:
            if 0 <= (now - _parse_utc(entry['failedRead'])).total_seconds() < FAILED_POLL_SEC:
                return
            # Before the read: one that the end of this server cuts off counts too.
            entry = _replace_entry(entry, {**entry, 'failedRead': _format_utc(now)}, path=self.path)
        read_at = _format_utc(clock())  # after the lookup and the write, so that it is not earlier than the read
        data, err = run_project_status(cur_host, target, engine, job_id)
        if err:
            self._log(f'pending project {job_id} status check failed ({err[0]}): {err[1]}')
            if 'failedRead' in entry:
                _replace_entry(entry, {**entry, 'failedRead': read_at}, path=self.path)
            return
        state = data.get('state')
        if state == 'failed':
            _replace_entry(entry, {**entry, 'failedRead': read_at}, path=self.path)
            return
        entry = _replace_entry(entry, {k: v for k, v in entry.items() if k != 'failedRead'}, path=self.path)
        if state == 'done':
            self._handle_done(entry, data)

    def poll_once(self, *, now=None):
        """Check all currently pending remote entries once; makes no SSH calls when none exist."""
        try:
            entries = read_pending(self.path)
        except (OSError, ValueError) as e:
            self._log(f'cannot read pending project registrations: {e}')
            return False
        if not entries:
            return False
        for entry in entries:
            with self.cond:
                if self.stopped:
                    return True
            try:
                self._check_entry(entry, _now_utc if now is None else lambda: now)
            except (OSError, ValueError) as e:
                # The pending file could not be changed. This thread is the only one that registers the other jobs.
                self._log(f'could not save the state of pending project {entry["job"]}: {e}')
        try:
            return bool(read_pending(self.path))
        except (OSError, ValueError) as e:
            self._log(f'cannot read pending project registrations after poll: {e}')
            return True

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
