# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: lazy wsproto import, local tmux session lifecycle (via
# dashboard_term_service.sh ensure / term_tmux()), and the Terms HTTP mixin (/api/terms*, /ws/term*). Policy storage,
# origin checks, and CLI enrollment live in dashboard_server_term_policy.py.
import functools
import importlib
import json
import os
import re
import secrets
import shlex
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from collections import deque

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_term_browser as _term_browser
import dashboard_server_term_browser_files as _term_browser_files
import dashboard_server_term_browser_ws as _term_browser_ws
import dashboard_server_term_chat as _term_chat
import dashboard_server_term_chat_io as _term_chat_io
import dashboard_server_term_create as _term_create
import dashboard_server_term_file as _term_file
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_frame as _term_frame
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_image as _term_image
import dashboard_server_term_lane as _term_lane
import dashboard_server_term_plan as _term_plan
import dashboard_server_term_policy as _term_policy
import dashboard_server_term_prune as _term_prune
import dashboard_server_term_state as _term_state
import dashboard_server_term_upload as _term_upload
import dashboard_server_term_ws as _term_ws
from dashboard_term_state import (
    _TERM_TMUX_ABSENT,
    TERM_SESSION_ID,
    TERM_TMUX_CLOCK_FMT,
    TERM_TMUX_PANES_STATE_FMT,
    term_apply_dead_sessions,
    term_parse_session_fields,
)
from dashboard_term_state import TERM_TMUX_LIST_FMT as _BASE_TERM_TMUX_LIST_FMT

TERM_LOCK_BODY = 256      # POST /api/terms/lock: empty or {}; POST /api/terms/models: {}
TERM_TICKET_BODY = 1024   # POST /api/terms/ticket: {sessionId}
TERM_CREATE_BODY = 1024   # POST /api/terms: {kind, repo, cli?, mode?, model?, effort?, takeover?, new?}
TERM_KILL_BODY = 1024     # POST /api/terms/kill: {sessionId}
TERM_PRUNE_BODY = 16384   # POST /api/terms/prune: {sessionIds: [...]}
TERM_POLICY_BODY = 1024   # POST /api/terms/policy: {mode, owner?, origin?, code?}
TERM_HISTORY_LINES = frozenset({'2000', '10000'})
TERM_TMUX_TIMEOUT = 10    # seconds for a local conveyor-term tmux control command
TERM_SERVICE_SCRIPT = os.path.join(_base.HERE, 'dashboard_term_service.sh')
TERM_TMUX_LIST_FMT = (
    _BASE_TERM_TMUX_LIST_FMT + '\t'
    '#{pane_id}\t#{@conveyor_agent_session}\t#{@conveyor_foreman_session}\t#{@conveyor_foreman_cli}\t#{@conveyor_foreman_dir}\t'
    + TERM_TMUX_CLOCK_FMT + '\t#{@conveyor_background}\t#{@conveyor_agent_transcript}\t#{pane_current_path}'
)
# One tmux command for the sessions and all their panes. list-sessions reads only the active pane, but a session marked dead
# can have a live pane, and a split session can wait, work or have a finished turn in a background pane. A pane's line starts
# with a tab, so it is no session's line.
TERM_TMUX_LIST_ARGS = ('list-sessions', '-F', TERM_TMUX_LIST_FMT, ';', 'list-panes', '-a', '-F', '\t' + TERM_TMUX_PANES_STATE_FMT)
TERM_TMUX_PANES_FMT = '#{session_name}\t#{pane_dead}'
TERM_TMUX_DEAD_FMT = '#{pane_dead}\t#{pane_dead_status}\t#{window_active}\t#{pane_active}'
TERM_TMUX_PASSIVE_FMT = TERM_TMUX_DEAD_FMT + '\t#{window_width}\t#{window_height}\t#{status}'
TERM_TMUX_COPY_MODE_FMT = '#{pane_mode}\t#{mouse_any_flag}'

# Serializes local session creation and kill against the conveyor-term tmux server.
TERM_LOCAL_SESSIONS_LOCK = threading.Lock()


def term_wsproto():
    """Import wsproto lazily so an older Board venv missing wsproto still starts and serves ordinary Board pages.
    Returns the wsproto module, or None when wsproto (or h11) is not installed."""
    try:
        importlib.import_module('h11')
        return importlib.import_module('wsproto')
    except ImportError:
        return None


_TERM_TMUX_NOT_FOUND = (
    "can't find session",
    'no such session',
    'session not found',
    'no current target',
)
_TERM_SERVICE_ABSENT_MSG = (
    'conveyor-term service is not running (auto-starts on session create, or run dashboard_term_service.sh ensure)'
)


def _term_tmux_matches(stderr, needles):
    low = (stderr or '').lower()
    return any(n in low for n in needles)


def term_tmux_run(*args, timeout=TERM_TMUX_TIMEOUT, action='tmux', stdin=None):
    """Run a dashboard_term_service.sh subcommand (default `tmux`) and map TimeoutExpired/OSError to Refused."""
    refuse = _term_grants._term_refuse
    argv = ['bash', TERM_SERVICE_SCRIPT, action, *args]
    try:
        if stdin is not None:
            return _control.run_script(argv, timeout, stdin=stdin)
        return _control.run_script(argv, timeout)
    except subprocess.TimeoutExpired:
        raise refuse('conveyor-term tmux did not finish in time', 504, 'service-unavailable') from None
    except OSError as e:
        raise refuse(f'could not run conveyor-term tmux helper: {e}', 503, 'service-unavailable') from None
    except UnicodeDecodeError:
        raise refuse('could not decode conveyor-term tmux output', 502, 'tmux-failed') from None


def term_ensure_service():
    """Auto-start the detached conveyor-term tmux server via dashboard_term_service.sh ensure."""
    run = term_tmux_run(action='ensure')
    if run.returncode == 0:
        return
    print(f'dashboard: term_ensure_service failed: {(run.stderr or "").strip()}', file=sys.stderr, flush=True)
    refuse = _term_grants._term_refuse
    if _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
        raise refuse('could not start conveyor-term tmux server: install tmux 3.2+ and check XDG_RUNTIME_DIR',
                     503, 'service-unavailable')
    raise refuse('could not start conveyor-term tmux server', 502, 'tmux-failed')


def _term_shell_quote(value):
    """Wrap value in POSIX single quotes (safe in sh, bash, and zsh, including leading '=' and single quotes)."""
    return "'" + value.replace("'", "'\"'\"'") + "'"


def term_attach_command(sock_path, session_name, *, no_start=True):
    """Build a shell-safe `env -u TMUX tmux [-N] -S '<sock>' attach-session -t '=<session>'` command for sharing with
    a native terminal, or None when either input fails validation."""
    if not (isinstance(sock_path, str) and sock_path.startswith('/')
            and not _base.CONTROL_CHAR.search(sock_path)):
        return None
    if not (isinstance(session_name, str) and TERM_SESSION_ID.fullmatch(session_name)):
        return None
    prefix = 'env -u TMUX tmux -N -S' if no_start else 'env -u TMUX tmux -S'
    return f'{prefix} {_term_shell_quote(sock_path)} attach-session -t {_term_shell_quote("=" + session_name)}'


def _term_parse_session_line(line, *, panes=None, background=None):
    parts = line.split('\t')
    parts += [''] * (33 - len(parts))
    item, sock_path = term_parse_session_fields(
        '\t'.join(parts[:24]), panes=panes, stamp_fn=_auth.stamp,
        state_fn=functools.partial(_term_state.term_agent_state, clock=parts[29]),
    )
    if item is None:
        return None
    pane_id, agent_sid, fm_sid, fm_cli, fm_dir = parts[24:29]
    item['attachedCount'] = item['attached']
    item['chatSupported'] = _term_chat._resolve_chat_source(
        {'kind': item['kind'], 'cli': item.get('cli', ''), 'foremanCli': fm_cli, 'foremanDir': fm_dir}
    ) is not None
    if re.fullmatch(r'%[0-9]+', pane_id):
        item['paneId'] = pane_id
    if agent_sid or fm_sid:
        item['agentSessionId'] = agent_sid or fm_sid
    if item['chatSupported'] and not item['dead']:
        _term_state.queue_background(background, item, parts)
    attach_cmd = term_attach_command(sock_path, item['id']) if sock_path else None
    if attach_cmd:
        item['attachCommand'] = attach_cmd
    return item


def _term_reconcile_sessions(sessions, stdout, *, id_prefix=''):
    """Apply the pane lines of a TERM_TMUX_LIST_ARGS read (stdout) to its sessions."""
    panes = ''.join(line[1:] + '\n' for line in stdout.splitlines() if line.startswith('\t'))
    # What the last activity poll saw on the screen of an active pane holds here too (term_reuse_panes()).
    observed = {s['id'].removeprefix(id_prefix): {k: v for k, v in s.items() if k.startswith('agent')}
                for s in sessions if s.get('agentSource') == 'pane'}
    return _term_apply_dead_sessions(sessions, panes, id_prefix, active_overrides=observed)


def _term_apply_dead_sessions(sessions, stdout, id_prefix='', *, active_overrides=None):
    return term_apply_dead_sessions(
        sessions, stdout, id_prefix=id_prefix, active_overrides=active_overrides,
        aggregate_fn=_term_state.aggregate_session_panes,
    )


def _term_list_error(run, require_service=False):
    # 'no current target': the server runs with no session, so list-sessions gives nothing and list-panes fails.
    if run.returncode == 1 and _term_tmux_matches(run.stderr, ('no sessions', 'no current target')):
        return []
    if _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
        if not require_service:
            return []
        raise _term_grants._term_refuse(_TERM_SERVICE_ABSENT_MSG, 503, 'service-unavailable')
    print(f'dashboard: term_list_sessions failed: {(run.stderr or "").strip()}', file=sys.stderr, flush=True)
    raise _term_grants._term_refuse('could not list terminal sessions', 502, 'tmux-failed')


def term_list_sessions(*, require_service=False, auto_start=False):
    """List active tmux sessions on the conveyor-term socket via term_tmux() (`tmux -N -S`).
    When require_service is False (GET /api/terms), returns [] only when the conveyor-term service is absent;
    when True (POST /api/terms), fails closed with 503 unless auto_start starts the server once first.
    Other failures (timeout, helper error, socket checks, tmux errors) raise Refused in both modes."""
    def _handle_rc(run):
        return _term_list_error(run, require_service)

    run = term_tmux_run(*TERM_TMUX_LIST_ARGS)
    if run.returncode != 0:
        if auto_start and _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
            term_ensure_service()
            return term_list_sessions(require_service=True, auto_start=False)
        return _handle_rc(run)
    panes = {}
    background = {}
    sessions = _term_file.term_local_sessions(run.stdout, lambda line: _term_parse_session_line(
        line, panes=panes, background=background))
    _term_state.term_reuse_panes(panes)
    result = _term_reconcile_sessions(sessions, run.stdout)
    _term_state.update_background(result, background)
    return result


def term_local_targets():
    """Validated local shell launch targets from the host file reader (only repos with a local checkout directory)."""
    try:
        _, _, _, records = _control.conveyor_host()
    except ValueError:
        return []
    out = []
    for repo, main in sorted(records.items()):
        if isinstance(main, str) and os.path.isabs(main) and not _base.CONTROL_CHAR.search(main) and os.path.isdir(main):
            out.append({'kind': 'shell-local', 'repo': repo, 'label': f'{repo} shell'})
    return out


def _term_create_session(*, kind, repo, label, owner, cwd, command=None, extra_options=(), before_create=None,
                         extra_fields=None, engine_main=None):
    """Under TERM_LOCAL_SESSIONS_LOCK: inspect existing sessions via before_create(existing), allocate a unique ct-<hex> id, spawn a detached tmux session
    with optional command and @conveyor_* options, map tmux errors, and return the session dict."""
    refuse = _term_grants._term_refuse
    with TERM_LOCAL_SESSIONS_LOCK:
        existing = term_list_sessions(require_service=True, auto_start=True)
        extra = dict(extra_fields or {})
        if before_create is not None:
            extra.update(before_create(existing) or {})
        existing_ids = {s['id'] for s in existing}
        sid = f'ct-{secrets.token_hex(6)}'
        while sid in existing_ids:
            sid = f'ct-{secrets.token_hex(6)}'
        command = _term_create.term_prepend_path_cmd(
            _term_create.term_engine_bin_dir(engine_main or cwd), command,
        )
        sock_path = ''
        try:
            sr = term_tmux_run(action='socket-path')
        except _auth.Refused as e:
            print(f'dashboard: term socket-path failed: {e}', file=sys.stderr, flush=True)
        else:
            if sr.returncode == 0:
                sock_path = sr.stdout.strip()
            else:
                print(f'dashboard: term socket-path failed: {(sr.stderr or "").strip()}',
                      file=sys.stderr, flush=True)
        browser_url = _term_browser.reserve_local_browser(sid, repo, tmux_socket=sock_path)
        args = _term_host._term_new_session_args(sid, cwd, kind, repo, owner, label, command=command,
                                                 extra_options=extra_options, browser_url=browser_url)
        run = term_tmux_run(*args)
    if run.returncode != 0:
        if browser_url:
            _term_browser.release_local_browser(sid)
        if _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
            raise refuse(_TERM_SERVICE_ABSENT_MSG, 503, 'service-unavailable')
        raise refuse('could not create terminal session', 502, 'tmux-failed')
    created_s = (run.stdout.strip().splitlines() or [''])[-1].strip()
    created_at = _auth.stamp(int(created_s)) if created_s.isdigit() else _auth.stamp(time.time())
    session = {
        'id': sid,
        'kind': kind,
        'repo': repo,
        'label': label,
        'owner': owner,
        'createdAt': created_at,
        'attached': 0,
        'attachedCount': 0,
    }
    if browser_url:
        session['browserUrl'] = browser_url
    session.update({'host': _term_file.term_local_host(), **extra})
    session['chatSupported'] = _term_chat._resolve_chat_source(session) is not None
    if sock_path:
        attach_cmd = term_attach_command(sock_path, sid)
        if attach_cmd:
            session['attachCommand'] = attach_cmd
    return session


def term_create_local_shell(repo, owner):
    """Validate repo from conveyor/host.json and create
    a detached shell-local tmux session via term_tmux() (`tmux -N -S`)."""
    refuse = _term_grants._term_refuse
    try:
        _, _, _, records = _control.conveyor_host()
    except ValueError as e:
        raise refuse(str(e), 503, 'invalid-repo') from None
    cwd = records.get(repo)
    if cwd is None:
        raise refuse(f'conveyor/host.json has no record {repo}; nothing changed', 409, 'invalid-repo')
    if not (isinstance(cwd, str) and os.path.isabs(cwd) and not _base.CONTROL_CHAR.search(cwd) and os.path.isdir(cwd)):
        raise refuse(f'local checkout for {repo} does not exist on this machine', 409, 'invalid-repo')
    return _term_create_session(kind='shell-local', repo=repo, label=f'{repo} shell', owner=owner, cwd=cwd)


def term_kill_session(session_id):
    """End a tmux session on the conveyor-term socket via term_tmux() (`tmux -N -S`) and drop its tickets."""
    refuse = _term_grants._term_refuse
    if not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id)):
        raise refuse('invalid terminal session id', 400, 'bad-body')
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_kill_session(session_id)
    with TERM_LOCAL_SESSIONS_LOCK:
        run = term_tmux_run('kill-session', '-t', f'={session_id}')
    _term_check_tmux_rc(run, session_id, 'could not end terminal session')
    _term_browser.release_local_browser(session_id)
    _term_grants._term_drop_tickets_for_session(session_id)
    return {'killed': True, 'sessionId': session_id}


def _host_time_headers():
    """This host's time in ms, by which /terminal stamps a wait it sees before the next read (readHostTime())."""
    return {'Cache-Control': 'no-store', 'X-Host-Time': str(int(time.time() * 1000))}


def _term_subpath_session_id(path, suffix):
    """Extract <id> from /api/terms/<id><suffix> (single segment), or return None for other paths."""
    prefix = '/api/terms/'
    if not (path.startswith(prefix) and path.endswith(suffix)):
        return None
    session_id = path[len(prefix):-len(suffix)]
    return session_id if (session_id and '/' not in session_id) else None


def _term_parse_history_lines(query):
    """Strict allowlist parser for GET /api/terms/<id>/history query string (?lines=2000|10000).
    Empty query defaults to 2000; any other key, duplicate, empty value, or size returns None."""
    if not query:
        return 2000
    q = urllib.parse.parse_qs(query, keep_blank_values=True)
    if set(q) != {'lines'} or len(q['lines']) != 1 or q['lines'][0] not in TERM_HISTORY_LINES:
        return None
    return int(q['lines'][0])


def _term_check_tmux_rc(run, session_id, fallback_msg):
    """Raise the mapped Refused error when a session-targeted term_tmux_run() command fails."""
    if run.returncode == 0:
        return
    refuse = _term_grants._term_refuse
    if _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
        raise refuse(_TERM_SERVICE_ABSENT_MSG, 503, 'service-unavailable')
    if _term_tmux_matches(run.stderr, _TERM_TMUX_NOT_FOUND):
        raise refuse(f'terminal session not found: {session_id}', 404, 'not-found')
    raise refuse(fallback_msg, 502, 'tmux-failed')


def term_capture_history(session_id, line_count):
    """Query #{history_size} and #{alternate_on} and capture plain-text scrollback (omitting -e) via term_tmux()
    or isolated remote SSH. Caller validates session_id and line_count."""
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_capture_history(session_id, line_count)
    return _term_host._term_capture_history_with(
        term_tmux_run, session_id, line_count,
        lambda run, msg: _term_check_tmux_rc(run, session_id, msg),
    )


def _term_parse_pane_dead(stdout):
    """Parse `#{pane_dead}\\t#{pane_dead_status}` output strictly.
    Returns (is_dead, exit_status_or_None), or None for any unexpected shape."""
    line = (stdout or '').rstrip('\r\n')
    if not line or '\n' in line or '\r' in line:
        return None
    parts = line.split('\t')
    if len(parts) != 2 or parts[0] not in ('0', '1'):
        return None
    if parts[0] == '0':
        return False, None
    exit_status = int(parts[1]) if parts[1].isdigit() else None
    return True, exit_status


def _term_parse_session_panes_dead(stdout):
    """Parse `#{pane_dead}\\t#{pane_dead_status}\\t#{window_active}\\t#{pane_active}` lines from `list-panes -s`.
    Returns (False, None) if any pane is alive, (True, active_exit_status) if all panes are dead,
    or None if output is empty, does not have exactly one active pane, or any line is malformed."""
    if not stdout or stdout.endswith('\r'):
        return None
    rows = []
    for line in stdout.splitlines():
        parts = line.split('\t')
        if len(parts) != 4 or parts[2] not in ('0', '1') or parts[3] not in ('0', '1'):
            return None
        parsed = _term_parse_pane_dead(f'{parts[0]}\t{parts[1]}')
        if parsed is None:
            return None
        rows.append((parsed[0], parsed[1], parts[2] == '1' and parts[3] == '1'))
    active = [st for _, st, is_active in rows if is_active]
    if not rows or len(active) != 1:
        return None
    if any(not is_dead for is_dead, _, _ in rows):
        return False, None
    return True, active[0]


def _term_parse_passive_status(stdout):
    """Parse TERM_TMUX_PASSIVE_FMT lines from `list-panes -s` into (dead_status, window_size).
    Reuses _term_parse_session_panes_dead and _term_parse_window_size; returns (None, None) on bad shape."""
    if not stdout or stdout.endswith('\r'):
        return None, None
    dead_lines = []
    active_size = None
    for line in stdout.splitlines():
        parts = line.split('\t')
        if len(parts) != 7:
            return None, None
        dead_lines.append('\t'.join(parts[:4]))
        if parts[2] == '1' and parts[3] == '1':
            active_size = '\t'.join(parts[4:7])
    dead = _term_parse_session_panes_dead('\n'.join(dead_lines))
    if dead is None:
        return None, None
    size = _term_ws._term_ws_proto._term_parse_window_size(active_size)
    return dead, size


def term_pane_dead_status(session_id):
    """Check #{pane_dead} and #{pane_dead_status} across all panes of a local or remote session.
    Returns (True, active_exit_status_or_None) when all panes are dead, (False, None) when any pane is alive,
    or None if unavailable/unprobed."""
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_pane_dead_status(session_id)
    try:
        run = term_tmux_run('list-panes', '-s', '-t', f'={session_id}', '-F', TERM_TMUX_DEAD_FMT, timeout=2)
    except _auth.Refused:
        return None
    if run.returncode != 0:
        return None
    return _term_parse_session_panes_dead(run.stdout)


def term_passive_status(session_id):
    """Check pane-dead state and active window (cols, pty_rows) including status rows for a passive view.
    Returns (dead_status_or_None, size_or_None)."""
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_passive_status(session_id)
    try:
        run = term_tmux_run('list-panes', '-s', '-t', f'={session_id}', '-F', TERM_TMUX_PASSIVE_FMT, timeout=2)
    except _auth.Refused:
        return None, None
    if run.returncode != 0:
        return None, None
    dead, size = _term_parse_passive_status(run.stdout)
    if dead is not None and size is None:
        print(f'dashboard: could not parse window size for {session_id}', file=sys.stderr, flush=True)
    return dead, size


def _term_parse_copy_mode_status(stdout):
    """Parse TERM_TMUX_COPY_MODE_FMT into (in_copy_mode, mouse_any) or None on unexpected output."""
    line = (stdout or '').rstrip('\r\n')
    if '\n' in line or '\r' in line:
        return None
    parts = line.split('\t')
    if len(parts) != 2 or parts[1] not in ('0', '1'):
        return None
    return parts[0] == 'copy-mode', parts[1] == '1'


def _term_copy_mode_exit_args(tmux_sid):
    """Build tmux args cancelling copy mode only when active and printing the resulting copy-mode status."""
    target = f'={tmux_sid}:'
    return [
        'if-shell', '-F', '-t', target, '#{==:#{pane_mode},copy-mode}',
        shlex.join(['send-keys', '-X', '-t', target, 'cancel']),
        ';', 'display-message', '-p', '-t', target, TERM_TMUX_COPY_MODE_FMT,
    ]


def term_copy_mode_status(session_id):
    """Read active-pane copy-mode and mouse-reporting flags for a local or remote session.
    Returns (in_copy_mode, mouse_any), or None if unavailable/unprobed."""
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_copy_mode_status(session_id)
    try:
        run = term_tmux_run('display-message', '-p', '-t', f'={session_id}:', TERM_TMUX_COPY_MODE_FMT, timeout=2)
    except _auth.Refused:
        return None
    return _term_parse_copy_mode_status(run.stdout) if run.returncode == 0 else None


def term_exit_copy_mode(session_id):
    """Cancel tmux copy mode (if active) on a local or remote session.
    Returns (in_copy_mode, mouse_any), or None if unavailable/unprobed."""
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_exit_copy_mode(session_id)
    try:
        run = term_tmux_run(*_term_copy_mode_exit_args(session_id), timeout=2)
    except _auth.Refused:
        return None
    return _term_parse_copy_mode_status(run.stdout) if run.returncode == 0 else None


def _term_refusal_reason(err):
    """Return a Refused error's fixed audit reason code (never matching client input in message text)."""
    return getattr(err, 'reason', None) or 'refused'


_PERF_LOCK = threading.Lock()
_PERF_TIMES = deque(maxlen=6)
_PERF_NUMBERS = {'gapMs', 'fits', 'resizes', 'bytes', 'oldWidth', 'oldHeight', 'width', 'height', 'embedded'}
_PERF_BROWSER = re.compile(r'Unknown|(?:Chrome|Firefox|Safari|Edge|Opera)/[0-9]{1,6}(?:\.[0-9]{1,6}){0,3}')


def _valid_perf(body):
    numbers = _PERF_NUMBERS | (body.keys() & {'longTaskMs'})
    return (body.keys() == numbers | {'renderer', 'browser'}
            and all(type(body[k]) is int and 0 <= body[k] <= 2**53 - 1 for k in numbers)
            and body['gapMs'] >= 1000 and body['embedded'] <= 1
            and all(body[k] > 0 for k in ('oldWidth', 'oldHeight', 'width', 'height'))
            and body['renderer'] in ('dom', 'webgl')
            and isinstance(body['browser'], str) and _PERF_BROWSER.fullmatch(body['browser']))


def _save_perf(body):
    folder = os.path.dirname(_base.AUTH)
    path = os.path.join(folder, 'term-perf.jsonl')
    with _PERF_LOCK:
        now = time.monotonic()
        if len(_PERF_TIMES) == _PERF_TIMES.maxlen and now - _PERF_TIMES[0] < 60:
            return False
        _PERF_TIMES.append(now)
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        except FileNotFoundError:
            lines = []
        else:
            with os.fdopen(fd, 'rb') as log:
                lines = deque(log, maxlen=199)
        with tempfile.NamedTemporaryFile(dir=folder, delete=False) as tmp:
            try:
                tmp.writelines(lines)
                tmp.write((json.dumps({'time': time.time(), **body}) + '\n').encode())
                tmp.close()
                os.replace(tmp.name, path)
            except OSError:
                os.unlink(tmp.name)
                raise
    return True


_TERM_POST_ROUTES = {
    '/api/terms/order': ('term-order', lambda s, u, st: _term_state.save_order(s, u, st)),
    '/api/terms/rename': ('term-rename', lambda s, u, st: _term_state.rename_session(s, u, st)),
    '/api/terms/perf': ('term-perf', lambda s, u, st: s.terms_perf(u, st)),
    '/api/terms': ('term-create', lambda s, u, st: s.terms_create(u, st)),
    '/api/terms/kill': ('term-kill', lambda s, u, st: s.terms_kill(u, st)),
    '/api/terms/prune': ('term-prune', lambda s, u, st: s.terms_prune(u, st)),
    '/api/terms/unlock': ('term-unlock', lambda s, u, _st: s.terms_unlock(u)),
    '/api/terms/lock': ('term-lock', lambda s, u, _st: s.terms_lock(u)),
    '/api/terms/ticket': ('term-ticket', lambda s, u, _st: s.terms_ticket(u)),
    '/api/terms/policy': ('term-policy', lambda s, u, st: s.terms_policy(u, st)),
    '/api/terms/models': ('term-models', lambda s, u, st: _term_foreman.handle_models(s, u, st, TERM_LOCK_BODY)),
    '/api/terms/research/setup': ('term-research-setup', lambda s, u, st: s.terms_research_setup(u, st)),
}


class Terms:
    """Handler's methods for terminal routes (/api/terms*, /ws/term*). Handler puts Terms after Pages and before
    Plans so POST /api/terms* reaches Terms before Plans' unknown-POST 403 fallback."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/terms' or path.startswith('/api/terms/'):
            return self.terms_get(path)
        if path == '/ws/term' or path.startswith('/ws/term/'):
            return self.terms_ws(path)
        return super().do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/terms' or path.startswith('/api/terms/'):
            return self.terms_post(path)
        return super().do_POST()

    def _term_audit(self, action, by, target='-', **more):
        _auth.audit(by or '-', action, target or '-', peer=self.client_address[0], **more)

    def _term_read_json(self, limit, action, user, *, allow_empty=False):
        """Read a JSON object body up to limit bytes via Handler.json_body(), auditing any refusal."""
        if allow_empty and self.headers.get('Content-Length', '') in ('', '0'):
            return {}
        body = self.json_body(limit)
        if body is None:
            self._term_audit(action, user, result='refused', reason='bad-body')
        return body

    def term_sessions(self):
        """Active terminal sessions on the conveyor-term tmux socket."""
        return term_list_sessions(require_service=False)

    def term_targets(self):
        """Available terminal launch targets (local checkouts and remote build-host SSH targets)."""
        return term_local_targets() + _term_host.term_host_targets()

    def terms_ws(self, path):
        """GET /ws/term/<id>: lazily imports wsproto so older venvs still start and serve ordinary Board routes,
        returning 503 only on terminal WebSocket upgrades when wsproto is missing."""
        store = _auth.read_store()
        user = self.authed(store)
        if not user:
            self._term_audit('term-ws', '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals')
        if not self.own_origin():
            self._term_audit('term-ws', user, result='refused', status=403, reason='own-origin')
            return self.send_error(403)
        wsproto_mod = term_wsproto()
        if wsproto_mod is None:
            self._term_audit('term-ws', user, result='refused', status=503, reason='wsproto-missing')
            return self.reply(503, 'terminal WebSockets require wsproto: run /conveyor-belt:setup',
                              {'Cache-Control': 'no-store'})
        if path.startswith('/ws/term/') and path.endswith('/browser'):
            return _term_browser_ws.term_browser_ws_serve(self, path, user, store, wsproto_mod)
        return _term_ws.term_ws_serve(self, path, user, store, wsproto_mod)

    def terms_get(self, path):
        """GET /api/terms, /api/terms/frame-check, /api/terms/<id>/history, /api/terms/<id>/chat, /api/terms/<id>/chat/media, and /api/terms/<id>/file."""
        if path == _term_frame.FRAME_CHECK_PATH:
            return _term_frame.term_frame_check_get(self)
        if _term_file.term_is_file_path(path):
            return _term_file.term_file_get(self, path)
        if _term_browser_files.parse_browser_download_path(path) is not None:
            return _term_browser_files.term_browser_download_get(self, path)
        if _term_subpath_session_id(path, '/chat/media') is not None:
            return _term_chat.term_chat_media_get(self, path)
        chat_sid = _term_subpath_session_id(path, '/chat')
        history_sid = _term_subpath_session_id(path, '/history')
        action = 'term-chat' if chat_sid is not None else ('term-history' if history_sid is not None else 'term-status')
        store = _auth.read_store()
        user = self.authed(store)
        if not user:
            self._term_audit(action, '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
        if chat_sid is not None:
            return _term_chat.term_chat_get(self, user, store, chat_sid)
        if history_sid is not None:
            return self.terms_history(user, store, history_sid)
        if path != '/api/terms':
            self._term_audit('term-status', user, result='refused', status=404, reason='not-found')
            return self.send_error(404)
        state = _term_policy.term_policy_state(store, _term_policy.read_term_policy())
        if state['enabled'] and state['mode'] == 'local' and _auth.role_of(store, user) != 'admin':
            self._term_audit('term-status', user, result='refused', status=403, reason='admin-required')
            return self.reply(403, 'admin access is required to use terminals', {'Cache-Control': 'no-store'})
        grant = _term_grants.term_check_grant(
            self.headers.get('Cookie', ''),
            peer_ip=self.client_address[0],
            host=self.headers.get('Host', ''),
            server_port=self.server.server_address[1],
            origin=self.headers.get('Origin'),
            require_origin=False,
            store=store,
        )
        if grant is None:
            return self.json_reply(200, {'mode': state['mode'], 'enrolled': bool(state['enabled']), 'unlocked': False},
                                   {'Cache-Control': 'no-store'})
        try:
            query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query, keep_blank_values=True)
            if query.get('state') == ['1']:
                fresh = query.get('fresh')
                if fresh not in (None, ['1']):
                    self._term_audit('term-status', user, result='refused', status=400, reason='bad-body')
                    return self.reply(400, 'fresh must be 1', {'Cache-Control': 'no-store'})
                rows = _term_state.term_status_read(fresh=fresh is not None)
                return self.json_reply(200, {'mode': state['mode'], 'unlocked': True, **rows}, _host_time_headers())
            sessions = self.term_sessions()
            host_sessions, host_error = _term_host.term_host_status_sessions()
            ordered = _term_state.ordered_sessions(sessions + host_sessions)
        except _auth.Refused as e:
            self._term_audit('term-status', user, result='refused', status=e.code,
                             reason=_term_refusal_reason(e))
            return self.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        return self.json_reply(200, {
            'mode': state['mode'],
            'enrolled': True,
            'unlocked': True,
            'sessions': ordered,
            'targets': self.term_targets(),
            **_term_foreman.term_foreman_status_fields(sessions),
            **({'hostError': host_error} if host_error else {}),
            'researchClis': _term_lane.term_research_clis(),
            'researchModels': _term_lane.term_research_models(),
            **_term_foreman.term_models_fields(),
        }, _host_time_headers())

    def _terms_check_read_auth(self, action, user, store, session_id):
        """Shared policy, admin/grant, origin, session-id, and audit gate for /history and /chat."""
        grant = _term_grants.term_check_grant(
            self.headers.get('Cookie', ''), peer_ip=self.client_address[0], host=self.headers.get('Host', ''),
            server_port=self.server.server_address[1], origin=self.headers.get('Origin'),
            require_origin=False, store=store,
        )
        if grant is None:
            state = _term_policy.term_policy_state(store, _term_policy.read_term_policy())
            if state['enabled'] and state['mode'] == 'local' and _auth.role_of(store, user) != 'admin':
                self._term_audit(action, user, result='refused', status=403, reason='admin-required')
                self.reply(403, 'admin access is required to use terminals', {'Cache-Control': 'no-store'})
                return None
            self._term_audit(action, user, result='refused', status=403, reason='grant-required')
            self.reply(403, 'terminal access is locked: unlock terminals first', {'Cache-Control': 'no-store'})
            return None
        if not TERM_SESSION_ID.fullmatch(session_id):
            self._term_audit(action, user, result='refused', status=400, reason='bad-body')
            self.reply(400, 'invalid terminal session id', {'Cache-Control': 'no-store'})
            return None
        return grant

    def terms_history(self, user, store, session_id):
        """GET /api/terms/<id>/history?lines=2000|10000: read-only plain-text tmux scrollback behind terminal auth."""
        grant = self._terms_check_read_auth('term-history', user, store, session_id)
        if grant is None:
            return None
        line_count = _term_parse_history_lines(urllib.parse.urlsplit(self.path).query)
        if line_count is None:
            self._term_audit('term-history', user, result='refused', status=400, reason='bad-body',
                             sessionId=session_id)
            return self.reply(400, 'lines must be 2000 or 10000', {'Cache-Control': 'no-store'})
        try:
            res = term_capture_history(session_id, line_count)
        except _auth.Refused as e:
            self._term_audit('term-history', user, grant['user'], result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        self._term_audit('term-history', user, grant['user'], result='ok', mode=grant['mode'],
                         sessionId=session_id, lines=len(res['lines']), historySize=res['historySize'],
                         alternateOn=res['alternateOn'])
        return self.json_reply(200, res, {'Cache-Control': 'no-store'})

    def _term_post_target(self, path):
        image_sid = _term_subpath_session_id(path, '/image')
        if image_sid is not None:
            return ('term-image', self.own_origin(), 'own-origin',
                    lambda user, store: _term_image.term_image_handle(self, user, store, image_sid))
        for suffix, action, fn in (
            ('/chat/send', 'term-chat-send', _term_chat_io.term_chat_send_post),
            ('/chat/stop', 'term-chat-stop', _term_chat_io.term_chat_stop_post),
            ('/chat/reply', 'term-chat-reply', _term_chat_io.term_chat_reply_post),
            ('/plan-seed', 'term-plan-seed', _term_plan.term_plan_seed_post),
        ):
            chat_sid = _term_subpath_session_id(path, suffix)
            if chat_sid is not None:
                return (action, self.own_page(), 'own-page',
                        lambda user, store, f=fn, s=chat_sid: f(self, user, store, s))
        route = _TERM_POST_ROUTES.get(path)
        action = route[0] if route else 'term-post'
        run_fn = (lambda user, store: route[1](self, user, store)) if route else None
        return (action, self.own_page(), 'own-page', run_fn)

    def terms_post(self, path):
        """POST /api/terms[/{kill,unlock,lock,ticket,policy,perf,order,models,research/setup}] and /api/terms/<id>/{image,upload,plan-seed,chat/{send,stop,reply}}:
        requires own_page() (own_origin() for raw image/file uploads) and authed(); audits every action and
        refusal."""
        upload_sid = _term_subpath_session_id(path, '/upload')
        if upload_sid is not None:
            return _term_upload.term_upload_post(self, upload_sid)
        action, ok_origin, origin_reason, run_fn = self._term_post_target(path)
        if not ok_origin:
            self._term_audit(action, '-', result='refused', status=403, reason=origin_reason)
            return self.send_error(403)
        store = _auth.read_store()
        user = self.authed(store)
        if not user:
            self._term_audit(action, '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals')
        if run_fn is None:
            self._term_audit(action, user, result='refused', status=404, reason='not-found')
            return self.send_error(404)
        return run_fn(user, store)

    def terms_create(self, user, store):
        """POST /api/terms {kind: 'shell-local'|'shell-host', repo} or {kind: 'foreman'|'lane-fast'|'lane-research', repo, cli, mode?, model?, effort?}."""
        return _term_create.handle_create(self, user, store, TERM_CREATE_BODY, term_create_local_shell)

    def terms_research_setup(self, user, store):
        """POST /api/terms/research/setup {repo, cli, model, effort?, newFolder?}: run lane research create and stream progress."""
        return _term_lane.handle_research_setup(self, user, store, TERM_CREATE_BODY)

    def _term_post_grant(self, store):
        return _term_grants.term_require_grant(
            self.headers.get('Cookie', ''),
            peer_ip=self.client_address[0],
            host=self.headers.get('Host', ''),
            server_port=self.server.server_address[1],
            origin=self.headers.get('Origin'),
            store=store,
        )

    def terms_perf(self, user, store):
        body = self._term_read_json(2048, 'term-perf', user)
        if body is None:
            return None
        try:
            _, grant = self._term_post_grant(store)
        except _auth.Refused as e:
            self._term_audit('term-perf', user, result='refused', status=e.code, reason=_term_refusal_reason(e))
            return self.reply(e.code, str(e))
        if not _valid_perf(body):
            self._term_audit('term-perf', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        try:
            saved = _save_perf(body)
        except OSError as e:
            self._term_audit('term-perf', user, result='error', status=500, reason=e.strerror)
            return self.reply(500, f'cannot save term-perf.jsonl: {e.strerror}')
        if not saved:
            self._term_audit('term-perf', user, result='refused', status=429, reason='rate-limited')
            return self.reply(429, 'too many terminal performance reports')
        self._term_audit('term-perf', user, grant['user'], result='ok')
        return self.json_reply(200, {'ok': True}, {'Cache-Control': 'no-store'})

    def terms_kill(self, user, store):
        """POST /api/terms/kill {sessionId}: end a tmux session on conveyor-term via term_tmux()."""
        body = self._term_read_json(TERM_KILL_BODY, 'term-kill', user)
        if body is None:
            return None
        session_id = body.get('sessionId')
        if set(body) != {'sessionId'} or not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id)):
            self._term_audit('term-kill', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        try:
            _, grant = self._term_post_grant(store)
            res = term_kill_session(session_id)
        except _auth.Refused as e:
            self._term_audit('term-kill', user, '-', result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e))
        self._term_audit('term-kill', user, grant['user'], result='ok', mode=grant['mode'], sessionId=session_id)
        return self.json_reply(200, res, {'Cache-Control': 'no-store'})

    def terms_prune(self, user, store):
        """POST /api/terms/prune {sessionIds}: remove only wholly dead tmux sessions after pane recheck."""
        return _term_prune.handle_prune(self, user, store, TERM_PRUNE_BODY)

    def terms_unlock(self, user):
        """POST /api/terms/unlock {code?}: in local mode confirms Board auth; in admin-mfa validates
        credentials and issues HttpOnly pp_term cookie."""
        body = self._term_read_json(_base.MAX_LOGIN_BODY, 'term-unlock', user)
        if body is None:
            return None
        if not (set(body) <= {'code'} and all(isinstance(body[k], str) for k in body)):
            self._term_audit('term-unlock', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        state = _term_policy.term_policy_state()
        try:
            res = _term_grants.term_unlock(
                peer_ip=self.client_address[0],
                host=self.headers.get('Host', ''),
                server_port=self.server.server_address[1],
                origin=self.headers.get('Origin'),
                cookies=self.headers.get('Cookie', ''),
                code=body.get('code'),
            )
        except _auth.Refused as e:
            self._term_audit('term-unlock', user, state.get('owner') or '-', result='refused',
                             status=e.code, reason=_term_refusal_reason(e))
            return self.reply(e.code, str(e))
        grant = res['grant']
        self._term_audit('term-unlock', user, grant['user'], result='ok', mode=grant['mode'])
        headers = {'Cache-Control': 'no-store'}
        if res['cookie']:
            headers['Set-Cookie'] = res['cookie']
        return self.json_reply(200, {
            'mode': grant['mode'],
            'enrolled': True,
            'unlocked': True,
        }, headers)

    def terms_lock(self, user):
        """POST /api/terms/lock: revoke the caller's pp_term grant and tickets, and clear the pp_term cookie."""
        body = self._term_read_json(TERM_LOCK_BODY, 'term-lock', user, allow_empty=True)
        if body is None:
            return None
        if body != {}:
            self._term_audit('term-lock', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        clear_cookie, revoked = _term_grants._term_revoke_grant_info(self.headers.get('Cookie', ''))
        target = revoked['user'] if revoked else user
        self._term_audit('term-lock', user, target, result='ok', hadGrant=bool(revoked))
        return self.json_reply(200, {'unlocked': False},
                               {'Set-Cookie': clear_cookie, 'Cache-Control': 'no-store'})

    def terms_ticket(self, user):
        """POST /api/terms/ticket {sessionId}: issue a 15-second single-use opaque ticket bound to grant,
        session, origin, and peer IP."""
        body = self._term_read_json(TERM_TICKET_BODY, 'term-ticket', user)
        if body is None:
            return None
        session_id = body.get('sessionId')
        if (set(body) != {'sessionId'}
                or not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id))):
            self._term_audit('term-ticket', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        req_kw = {
            'peer_ip': self.client_address[0],
            'host': self.headers.get('Host', ''),
            'server_port': self.server.server_address[1],
            'origin': self.headers.get('Origin'),
        }
        cookies = self.headers.get('Cookie', '')
        try:
            issued = _term_grants.term_issue_ticket(cookies, session_id, **req_kw)
        except _auth.Refused as e:
            self._term_audit('term-ticket', user, '-', result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e))
        self._term_audit('term-ticket', user, issued['user'], result='ok',
                         mode=issued['mode'], sessionId=session_id)
        return self.json_reply(200, {
            'ticket': issued['ticket'],
            'sessionId': issued['sessionId'],
            'expiresIn': issued['expiresIn'],
            'expiresAt': issued['expiresAt'],
        }, {'Cache-Control': 'no-store'})

    def terms_policy(self, user, store):
        """POST /api/terms/policy {mode, owner?, origin?, code?}: update terminal policy atomically as an admin."""
        body = self._term_read_json(TERM_POLICY_BODY, 'term-policy', user)
        if body is None:
            return None
        mode = body.get('mode')
        keys = set(body)
        if mode == 'off':
            shape_ok = keys == {'mode'}
        elif mode == 'local':
            shape_ok = {'mode'} <= keys <= {'mode', 'owner', 'origin'}
        elif mode == 'admin-mfa':
            shape_ok = {'mode', 'origin', 'code'} <= keys <= {'mode', 'owner', 'origin', 'code'}
        else:
            shape_ok = False
        if (not shape_ok or not all(isinstance(body[k], str) for k in body)
                or ('owner' in body and not _base.USER.fullmatch(body['owner']))):
            self._term_audit('term-policy', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        try:
            res = _term_policy.term_set_policy(
                mode,
                cookies=self.headers.get('Cookie', ''),
                peer_ip=self.client_address[0],
                host=self.headers.get('Host', ''),
                server_port=self.server.server_address[1],
                is_this_device=self.this_device(store),
                owner=body.get('owner'),
                origin=body.get('origin'),
                code=body.get('code'),
                store=store,
            )
        except _auth.Refused as e:
            self._term_audit('term-policy', user, body.get('owner') or '-', result='refused',
                             status=e.code, reason=_term_refusal_reason(e), mode=mode)
            return self.reply(e.code, str(e))
        except OSError:
            self._term_audit('term-policy', user, body.get('owner') or '-', result='refused',
                             status=500, reason='write-failed', mode=mode)
            return self.reply(500, 'could not update terminal policy')
        pol = res['policy']
        actor = res['actor'] or user
        more = {'origin': pol['origin']} if pol.get('origin') else {}
        self._term_audit('term-policy', actor, pol.get('owner') or '-', result='ok',
                         mode=pol['mode'], prevMode=res['prevMode'], revoked=res['revoked'], **more)
        headers = {'Cache-Control': 'no-store'}
        if res['revoked']:
            headers['Set-Cookie'] = _auth.cookie('pp_term', '', 0)
        return self.json_reply(200, {
            'mode': pol['mode'],
            'enrolled': pol['mode'] != 'off',
            'owner': pol.get('owner'),
            'origin': pol.get('origin'),
            'revoked': res['revoked'],
        }, headers)
