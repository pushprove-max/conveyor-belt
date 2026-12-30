# SPDX-License-Identifier: Apache-2.0
"""Activity from tmux session options and, when supplied, a visible pane."""
import os
import subprocess
import threading
import time

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_ssh as _ssh
import dashboard_server_term as _term
import dashboard_server_term_file as _file
import dashboard_server_term_grants as _grants
import dashboard_server_term_host as _host
import dashboard_server_term_ws_attach as _ws_attach
import dashboard_term_state as _core
from dashboard_term_state import (
    _sanitize_agent_text,
    _tmux_escape_arg,
)


def _term_read_lists(proc, marker, deadline):
    return _core._term_read_lists(proc, marker, deadline, monotonic_fn=time.monotonic)

_STATE_LOCK = threading.Lock()
_STATE_CACHE = {}
_TERM_RENAME_BODY = 1024


def _term_iso_epoch(value):
    return _core._term_iso_epoch(value, stamp_time_fn=_auth.stamp_time)


def term_agent_state(kind, state, detail, at, command, activity, *, screen=None, now=None, done_at='', note=''):
    """List reads pass only tmux fields. A pane read also supplies the screen and observation time."""
    return _core.term_agent_state(
        kind, state, detail, at, command, activity,
        screen=screen, now=now, done_at=done_at, note=note, stamp_fn=_auth.stamp,
    )


def aggregate_session_panes(sessions, pane_rows, *, id_prefix='', active_overrides=None):
    """Aggregate pane-scoped @conveyor_agent_* across all live panes of each session."""
    return _core.aggregate_session_panes(
        sessions, pane_rows, id_prefix=id_prefix, active_overrides=active_overrides,
        state_fn=term_agent_state, stamp_time_fn=_auth.stamp_time,
    )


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
    return _core.term_reuse_panes(panes, observations)


def _term_batch_state(deadline, argv, parse, on_error, *, prefix='', capture=True):
    def on_cleanup(args, timed_out, returncode):
        if prefix and (timed_out or returncode == 255):
            # Match run_script without charging SSH liveness checks to the activity deadline.
            threading.Thread(target=_ssh.ssh_mux_clear, args=(args,), kwargs={'probe': timed_out}, daemon=True).start()

    return _core.term_batch_state(
        deadline, argv, parse, on_error, prefix=prefix, capture=capture,
        list_fmt=_term.TERM_TMUX_LIST_FMT,
        panes_fmt=_term.TERM_TMUX_PANES_STATE_FMT,
        apply_dead_fn=_term._term_apply_dead_sessions,
        previous_fn=_term_previous_panes,
        read_lists_fn=_term_read_lists,
        reuse_panes_fn=term_reuse_panes,
        state_fn=term_agent_state,
        stamp_fn=_auth.stamp,
        kill_pg_fn=_ws_attach._term_kill_attach_pg,
        on_cleanup=on_cleanup,
        time_fn=time.time,
        monotonic_fn=time.monotonic,
    )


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


def rename_session(handler, user, store):
    action = 'term-rename'
    body = handler._term_read_json(_TERM_RENAME_BODY, action, user)
    if body is None:
        return None
    session_id = body.get('sessionId')
    raw_label = body.get('label')
    label = _sanitize_agent_text(raw_label) if isinstance(raw_label, str) else ''
    if (set(body) != {'sessionId', 'label'}
            or not (isinstance(session_id, str) and _term.TERM_SESSION_ID.fullmatch(session_id))
            or not (1 <= len(label) <= 64)):
        handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
        return handler.send_error(400)
    try:
        _, grant = handler._term_post_grant(store)
        if _host.term_is_remote_session_id(session_id):
            _host.term_host_rename_session(session_id, label)
        else:
            with _term.TERM_LOCAL_SESSIONS_LOCK:
                run = _term.term_tmux_run(
                    'has-session', '-t', f'={session_id}', ';',
                    'set-option', '-t', f'={session_id}:', '@conveyor_label', _tmux_escape_arg(label),
                )
            _term._term_check_tmux_rc(run, session_id, 'could not rename terminal session')
    except _auth.Refused as exc:
        handler._term_audit(action, user, '-', result='refused', status=exc.code,
                            reason=_term._term_refusal_reason(exc), sessionId=session_id)
        return handler.reply(exc.code, str(exc))
    with _STATE_LOCK:
        _STATE_CACHE.pop('expires', None)
    handler._term_audit(action, user, grant['user'], result='ok', mode=grant['mode'], sessionId=session_id)
    return handler.json_reply(200, {'sessionId': session_id, 'label': label}, {'Cache-Control': 'no-store'})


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
        response = {'sessions': [{k: v for k, v in row.items()
                                 if k in ('id', 'label', 'dead', 'paneCount', 'mode', 'model', 'effort')
                                 or (k.startswith('agent') and k != 'agentSessionId')}
                                 for row in ordered_sessions(sessions + remote)]}
        if error:
            response['hostError'] = error
        _STATE_CACHE.update(expires=time.monotonic() + 4, response=response, panes=panes)
        return response
