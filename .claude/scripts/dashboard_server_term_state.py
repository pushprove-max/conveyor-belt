# SPDX-License-Identifier: Apache-2.0
"""Activity from tmux session options and, when supplied, a visible pane."""
import os
import re
import secrets
import selectors
import signal
import subprocess
import tempfile
import threading
import time
from collections import deque

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_ssh as _ssh
import dashboard_server_term as _term
import dashboard_server_term_file as _file
import dashboard_server_term_grants as _grants
import dashboard_server_term_host as _host
import dashboard_server_term_ws as _ws

TERM_QUIET_PANE_SEC = 3
TERM_STALE_WORKING_SEC = 60
_STATE_LOCK = threading.Lock()
_STATE_CACHE = {}
_AGENTS = ('foreman', 'lane-fast', 'lane-research')
_SHELL_COMMAND = re.compile(r'-?(?:sh|bash|zsh|fish|dash|ksh|tcsh|csh)')
_PERMISSION = re.compile(r'\b(?:Allow once|Allow always|Yes, allow|Yes, proceed|Press enter to confirm or esc to cancel)\b'
                         r'|\bDo you want to proceed\?')
_PROMPT = re.compile(r'\[Y/n\]|\[y/N\]|\(y/n\)|\b(?:Esc to cancel|Enter to confirm|Press Enter to continue|Take over / Leave it)\b')


def _term_epoch(value):
    if re.fullmatch(r'[0-9]{1,12}', value):
        seconds = int(value)
        if seconds <= 253402300799:  # Last UTC second representable by datetime.
            return seconds
    return None


def _term_permission_output(item, updated, active):
    return (item.get('agentState') == 'waiting' and item.get('agentDetail') == 'permission'
            and updated is not None and active is not None and active > updated)


def term_agent_state(kind, state, detail, at, command, activity, *, screen=None, now=None):
    """List reads pass only tmux fields. A pane read also supplies the screen and observation time."""
    shell = kind in ('shell-local', 'shell-host')
    interactive = shell and _SHELL_COMMAND.fullmatch(command)
    updated = _term_epoch(at)
    active = _term_epoch(activity)
    if interactive and updated is not None and active is not None and active > updated:
        return {'agentState': 'idle', 'agentSource': 'shell'}
    if state in ('idle', 'working', 'waiting'):
        result = {'agentState': state, 'agentSource': 'hook'}
        if detail in ('permission', 'question', 'auth', 'prompt'):
            result['agentDetail'] = detail
        if updated is not None:
            result['agentUpdatedAt'] = _auth.stamp(updated)
    elif shell and command:
        result = {'agentState': 'idle' if interactive else 'working', 'agentSource': 'shell'}
    elif now is not None and kind in _AGENTS:
        result = {'agentState': 'working', 'agentSource': 'pane'}
    else:
        return {}

    if screen is None or active is None or now is None:
        return result
    return _term_pane_state(result, screen, updated, active, now)


def _term_pane_state(result, screen, updated, active, now):
    # A permission redraw can be the prompt itself. Keep the hook timestamp until it disappears.
    permission_wait = _term_permission_output(result, updated, active)
    if not permission_wait and (result['agentState'] != 'working' or now - active < TERM_QUIET_PANE_SEC):
        return result
    lines = deque((line.strip() for line in screen.splitlines() if line.strip()), maxlen=12)
    for line in reversed(lines):
        permission = _PERMISSION.search(line)
        if permission or _PROMPT.search(line):
            if permission_wait:
                return result
            return {'agentState': 'waiting', 'agentSource': 'pane',
                    'agentDetail': 'permission' if permission else 'prompt'}
    if (result['agentSource'] == 'hook' and updated is not None
            and now - max(updated, active) > TERM_STALE_WORKING_SEC):
        return {'agentState': 'idle', 'agentSource': 'pane'}
    if permission_wait:
        return {'agentState': 'working', 'agentSource': 'pane'}
    return result


def _term_previous_panes(panes):
    cached = _STATE_CACHE.get('panes', {})
    # New window output confirms working, but invalidates a quiet prompt or idle result.
    working = {key[:-1]: state for key, state in cached.items() if state['agentState'] == 'working'}
    previous = {}
    for key in panes:
        state = cached.get(key) or working.get(key[:-1])
        if state:
            previous[key] = state
    return previous


def term_reuse_panes(panes, observations=None):
    if observations is None:
        observations = _term_previous_panes(panes)
    for key, item in panes.items():
        if key in observations:
            item.pop('agentDetail', None)
            item.update(observations[key])


def _term_capture_targets(panes, now):
    targets = []
    for key, item in panes.items():
        active = _term_epoch(key[-1])
        working = item.get('agentState') == 'working' or ('agentState' not in item and item['kind'] in _AGENTS)
        if ((working and active is not None and now - active >= TERM_QUIET_PANE_SEC
             or _term_permission_output(item, _term_epoch(key[-3]), active))
                and _term.TERM_SESSION_ID.fullmatch(item['id'])):
            targets.append(key)
    return targets


def _term_read_lists(proc, marker, deadline):
    data = bytearray()
    with selectors.DefaultSelector() as selector:
        selector.register(proc.stdout, selectors.EVENT_READ)
        while not data.endswith(marker):
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not selector.select(remaining):
                raise subprocess.TimeoutExpired(proc.args, 2)
            chunk = os.read(proc.stdout.fileno(), 65536)
            if not chunk:
                return data.decode(errors='replace'), False
            data.extend(chunk)
    return data[:-len(marker)].decode(errors='replace'), True


def _term_batch_state(deadline, argv, parse, on_error, *, prefix='', capture=True):
    # source-file waits for stdin after flushing both lists. No client attaches to a session.
    marker = secrets.token_hex(16)
    separator = marker + '\n'
    args = argv(['list-sessions', '-F', _term.TERM_TMUX_LIST_FMT,
            ';', 'display-message', '-p', marker, ';', 'list-panes', '-a', '-F', _term.TERM_TMUX_PANES_FMT,
            ';', 'display-message', '-p', marker + 'end', ';', 'source-file', '-'])
    with tempfile.TemporaryFile() as err, subprocess.Popen(
            args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err, start_new_session=True) as proc:
        timed_out = False
        try:
            data, complete = _term_read_lists(proc, (marker + 'end\n').encode(), deadline)
            if not complete:
                proc.wait(timeout=max(0, deadline - time.monotonic()))
                err.seek(0)
                run = subprocess.CompletedProcess(args, proc.returncode, data, err.read().decode(errors='replace'))
                return on_error(run), {}
            rows, dead = data.split(separator)
            panes = {}
            sessions = parse(rows, panes)
            _term._term_apply_dead_sessions(sessions, dead, prefix)
            previous = _term_previous_panes(panes)
            now = time.time()
            targets = _term_capture_targets(panes, now) if capture else []
            commands = ''.join(f"capture-pane -p -J -t ={key[0]}:\ndisplay-message -p {marker}\n" for key in targets)
            # One batch deadline bounds every capture, even if the first pane stalls.
            try:
                remaining = deadline - time.monotonic()
                out, _ = proc.communicate(commands.encode(), timeout=remaining if prefix else min(1, remaining))
            except subprocess.TimeoutExpired:
                timed_out = True
                return sessions, previous
            except OSError:
                return sessions, previous
            if proc.returncode or time.monotonic() >= deadline:
                return sessions, previous
        except subprocess.TimeoutExpired:
            timed_out = True
            raise
        finally:
            if proc.poll() is None:
                _ws._term_kill_attach_pg(proc, signal.SIGKILL)
            if prefix and (timed_out or proc.returncode == 255):
                # Match run_script without charging SSH liveness checks to the activity deadline.
                threading.Thread(target=_ssh.ssh_mux_clear, args=(args,), kwargs={'probe': timed_out}, daemon=True).start()

    screens = out.decode(errors='replace').split(separator)
    if len(screens) != len(targets) + 1 or screens[-1]:
        return sessions, previous
    observations = {}
    captured = dict(zip(targets, screens))
    for key in panes:
        state = term_agent_state(*key[2:], screen=captured.get(key), now=now)
        if state.get('agentSource') == 'pane':
            prior = previous.get(key, {})
            state['agentUpdatedAt'] = (prior['agentUpdatedAt'] if prior.get('agentState') == state['agentState']
                                       else _auth.stamp(now))
            observations[key] = state
    term_reuse_panes(panes, observations)
    if not capture:
        observations.update(previous)
    return sessions, observations


def _order_path():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-term-order.json')


_RESTARTABLE = ('foreman', 'lane-research')


def _order_keys(rows, order):
    # Prefer the live agent for the restartable slot. Retained exits have their own IDs.
    keys = {row['id']: (row.get('repo') or 'other', 'id:' + row['id']) for row in rows}
    claimed = set()
    for row in sorted(rows, key=lambda r: (bool(r.get('dead')), keys[r['id']] in order, r['id'])):
        sid = row['id']
        key = (keys[sid][0], row.get('kind'))
        if key[1] not in _RESTARTABLE or key in claimed:
            continue
        if row.get('dead') and keys[sid] in order:
            continue
        keys[sid] = key
        claimed.add(key)
    return keys


def _read_order():
    try:
        data = _grants._term_read_json_strict(_order_path(), None)
    except FileNotFoundError:
        return []
    except OSError as exc:
        raise _grants._term_refuse(f'Cannot read terminal order: {exc.strerror}', 500, 'order-read') from exc
    order = data and data.get('order')
    if not isinstance(order, list) or not all(isinstance(pair, list) and len(pair) == 2 and
            all(isinstance(s, str) and s for s in pair) for pair in order):
        raise _grants._term_refuse('Invalid terminal order file.', 500, 'order-read')
    return [tuple(pair) for pair in order]


def ordered_sessions(rows):
    order = _read_order()
    if not order:
        return rows
    places = {pair: i for i, pair in enumerate(order)}
    keys = _order_keys(rows, places)
    projects = {}
    for repo, _ in order:
        projects.setdefault(repo, len(projects))
    for repo, _ in keys.values():
        projects.setdefault(repo, len(projects))
    return sorted(rows, key=lambda row: (projects[keys[row['id']][0]], places.get(keys[row['id']], len(order))))


def _saved_order(rows, ids):
    previous = _read_order()
    keys = _order_keys(rows, set(previous))
    groups = {}
    for sid in ids:
        groups.setdefault(keys[sid][0], []).append(keys[sid])
    projects = list(groups)
    current = set(keys.values())
    offsets = {}
    for repo, kind in previous:
        if kind not in _RESTARTABLE and (repo, kind) not in current:
            continue
        index = offsets.get(repo, 0)
        offsets[repo] = index + 1
        if kind not in _RESTARTABLE:
            continue
        if repo not in groups:
            projects.insert(len(offsets) - 1, repo)
            groups[repo] = []
        if (repo, kind) not in groups[repo]:
            groups[repo].insert(index, (repo, kind))
    return [key for repo in projects for key in groups[repo]]


def save_order(handler, user, store):
    action = 'term-order'
    body = handler._term_read_json(65536, action, user)
    if body is None:
        return None
    try:
        _, grant = handler._term_post_grant(store)
        ids = body.get('order')
        if (set(body) != {'order'} or not isinstance(ids, list) or not ids or
                not all(isinstance(s, str) and _term.TERM_SESSION_ID.fullmatch(s) for s in ids) or
                len(set(ids)) != len(ids)):
            raise _grants._term_refuse('Invalid terminal order.', 400, 'bad-body')
        local = handler.term_sessions()
        remote, error = _host.term_host_status_sessions()
        if error:
            raise _grants._term_refuse(error, 503, 'host-error')
        rows = {row['id']: row for row in local + remote}
        if set(ids) != rows.keys():
            raise _grants._term_refuse('The terminal list changed. Refresh it and try again.', 409, 'sessions-changed')
        _grants._term_write_json_atomic(_order_path(), {'order': _saved_order(rows.values(), ids)})
    except _auth.Refused as exc:
        handler._term_audit(action, user, result='refused', status=exc.code, reason=_term._term_refusal_reason(exc))
        return handler.reply(exc.code, str(exc))
    except OSError as exc:
        handler._term_audit(action, user, result='error', status=500, reason=exc.strerror)
        return handler.reply(500, f'Cannot save terminal order: {exc.strerror}')
    with _STATE_LOCK:
        _STATE_CACHE.pop('expires', None)
    handler._term_audit(action, user, grant['user'], result='ok')
    return handler.json_reply(200, body, {'Cache-Control': 'no-store'})


def term_status_read():
    with _STATE_LOCK:
        if time.monotonic() < _STATE_CACHE.get('expires', 0):
            return _STATE_CACHE['response']
        deadline = time.monotonic() + 2
        try:
            sessions, panes = _term_batch_state(
                deadline, lambda args: ['bash', _term.TERM_SERVICE_SCRIPT, 'tmux', *args],
                lambda rows, items: _file.term_local_sessions(
                    rows, lambda line: _term._term_parse_session_line(line, panes=items)),
                _term._term_list_error)
        except subprocess.TimeoutExpired:
            raise _grants._term_refuse('conveyor-term tmux did not finish in time', 504, 'service-unavailable') from None
        except OSError as exc:
            raise _grants._term_refuse(f'could not run conveyor-term tmux helper: {exc}', 503, 'service-unavailable') from exc
        remote, error = _host.term_host_status_sessions(deadline=deadline, observations=panes)
        if not remote:
            # A missing host list cannot end a wait. Only remote keys include (target, socket, created).
            panes.update((key, state) for key, state in _STATE_CACHE.get('panes', {}).items()
                         if isinstance(key[1], tuple))
        response = {'sessions': [{k: v for k, v in row.items() if k in ('id', 'label', 'dead') or k.startswith('agent')}
                                 for row in ordered_sessions(sessions + remote)]}
        if error:
            response['hostError'] = error
        _STATE_CACHE.update(expires=time.monotonic() + 4, response=response, panes=panes)
        return response
