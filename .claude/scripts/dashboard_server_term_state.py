# SPDX-License-Identifier: Apache-2.0
"""Activity from tmux session options and, when supplied, a visible pane."""
import json
import os
import re
import subprocess
import threading
import time
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_ssh as _ssh
import dashboard_server_term as _term
import dashboard_server_term_file as _file
import dashboard_server_term_grants as _grants
import dashboard_server_term_host as _host
import dashboard_server_term_policy as _policy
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


def term_agent_state(kind, state, detail, at, command, activity, *, screen=None, now=None, done_at='', note='',
                     clock=''):
    """List reads pass only tmux fields. A pane read also supplies the screen and observation time."""
    return _core.term_agent_state(
        kind, state, detail, at, command, activity,
        screen=screen, now=now, done_at=done_at, note=note, stamp_fn=_auth.stamp, clock=clock,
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


def _term_batch_state(deadline, argv, parse, on_error, *, prefix='', capture=True, on_clock=None,
                      marker=None, on_trailer=None, on_bg=None, on_bg_error=None, bg_timeout=2.0,
                      reuse_previous=False):
    def on_cleanup(args, timed_out, returncode):
        if prefix and (timed_out or returncode == 255):
            # Match run_script without charging SSH liveness checks to the activity deadline.
            threading.Thread(target=_ssh.ssh_mux_clear, args=(args,), kwargs={'probe': timed_out}, daemon=True).start()

    return _core.term_batch_state(
        deadline, argv, parse, on_error, prefix=prefix, capture=capture, marker=marker, on_trailer=on_trailer,
        on_bg=on_bg, on_bg_error=on_bg_error, bg_timeout=bg_timeout, reuse_previous=reuse_previous,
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
        on_clock=on_clock,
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


def queue_background(background, item, fields):
    if background is None or not (item.get('agentSessionId') or fields[30]):
        return
    background[item['id']] = {
        'kind': item['kind'], 'repo': item['repo'], 'cli': fields[27] or item.get('cli'),
        'agentSessionId': item.get('agentSessionId'),
        'foremanSession': fields[26], 'foremanCli': fields[27], 'foremanDir': fields[28],
        'transcriptPath': fields[30], 'cwd': fields[31],
    }


_REMOTE_BG_WRAP_PY = (
    'import os,subprocess,sys,threading\n'
    'm=sys.argv[1]\n'
    'def rn(n):\n'
    ' out=bytearray()\n'
    ' while len(out)<n:\n'
    '  b=sys.stdin.buffer.read(n-len(out))\n'
    '  if not b: raise EOFError("short frame")\n'
    '  out.extend(b)\n'
    ' return bytes(out)\n'
    'p=subprocess.Popen(sys.argv[2:],stdin=subprocess.PIPE)\n'
    'def feed():\n'
    ' try:\n'
    '  h=sys.stdin.buffer.readline()\n'
    '  if h: p.stdin.write(rn(int(h)))\n'
    '  p.stdin.close()\n'
    ' except (BrokenPipeError,OSError,ValueError,EOFError):\n'
    '  try: p.stdin.close()\n'
    '  except OSError: pass\n'
    't=threading.Thread(target=feed,daemon=True)\n'
    't.start()\n'
    'rc=p.wait()\n'
    'if rc!=0:\n'
    ' sys.stdout.flush(); sys.stderr.flush(); os._exit(rc if rc>0 else 128-rc)\n'
    't.join()\n'
    'def run_py(code,tag,end=""):\n'
    ' sys.stdout.write(m+tag+"\\n"); sys.stdout.flush()\n'
    ' subprocess.run([sys.executable,"-IS","-",""],input=code,check=False)\n'
    ' if end: sys.stdout.write(end)\n'
    ' sys.stdout.flush()\n'
    'while True:\n'
    ' h=sys.stdin.buffer.readline()\n'
    ' if not h: break\n'
    ' kind,_,num=h.decode("ascii",errors="replace").strip().partition(" ")\n'
    ' try: n=int(num or "0")\n'
    ' except ValueError: sys.exit(2)\n'
    ' if kind=="end" or n<=0: break\n'
    ' if kind not in ("chk","run"): sys.exit(2)\n'
    ' try: code=rn(n)\n'
    ' except EOFError: sys.exit(2)\n'
    ' if kind=="chk": run_py(code,"chk",m+"chkend\\n")\n'
    ' else:\n'
    '  run_py(code,"bg")\n'
    '  break\n'
    'sys.exit(rc)\n'
)


def remote_bg_command(cmd, marker):
    import shlex

    import dashboard_server_term_browser as _browser
    cands = ' '.join(shlex.quote(c) for c in _browser._PYTHON_CANDIDATES)
    return (
        f'py=""; for c in {cands}; do '
        'command -v "$c" >/dev/null 2>&1 || continue; '
        '"$c" -IS -c "import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)" </dev/null >/dev/null 2>&1 || continue; '
        'py=$c; break; done; '
        'if [ -n "$py" ]; then '
        f'exec "$py" -IS -c {shlex.quote(_REMOTE_BG_WRAP_PY)} '
        f'{shlex.quote(marker)} sh -c {shlex.quote(cmd)}; '
        'fi; '
        '(IFS= read -r _h || exit 0; case "$_h" in ""|*[!0-9]*) exit 0;; esac; '
        f'[ "$_h" -gt 0 ] && head -c "$_h" 2>/dev/null) | sh -c {shlex.quote(cmd)}'
    )


def parse_remote_bg_stats(trailer):
    if not trailer:
        return {}
    try:
        data = json.loads(trailer)
    except ValueError:
        return {}
    if not isinstance(data, dict) or not all(
            isinstance(k, str) and type(v) is int and v in (0, 1) for k, v in data.items()):
        return {}
    return data


def _apply_background_counts(rows, counts):
    for item in rows:
        count = counts.get(item['id'])
        if item.get('dead') or count == 0:
            item.pop('agentBackground', None)
        elif isinstance(count, str):
            item['agentBackgroundError'] = count
        elif count:
            item['agentBackground'] = count


def _remote_bg_opts(background, target, chat, norm, tasks):
    roots = chat._allowed_foreman_roots(remote=True) if any(
        norm._resolve_chat_source(m) == 'foreman' for m in background.values()) else []
    meta_keys = {sid: tasks.task_cache_key(norm._resolve_chat_source(meta), meta)
                 for sid, meta in background.items()}
    opts = {'action': 'background', 'sessions': background, 'foremanRoots': roots}
    done_in = tasks.child_done_for(background.keys())
    if done_in:
        opts['childDone'] = done_in
    cache_in = tasks.task_cache_for(target, meta_keys)
    if cache_in:
        opts['taskCache'] = cache_in
    return opts, meta_keys, cache_in


def _parse_remote_bg_reply(stdout, background, target, meta_keys, cache_in, tasks):
    reply = json.loads(stdout)
    if (not isinstance(reply, dict) or set(reply) != {'counts', 'childDone', 'taskCache'}
            or not isinstance(reply['counts'], dict) or reply['counts'].keys() != background.keys()
            or not all(type(c) is int and c >= 0 or isinstance(c, str) for c in reply['counts'].values())
            or tasks._valid_child_done_map(reply['childDone']) is None
            or not reply['childDone'].keys() <= background.keys()
            or tasks._valid_task_cache_map(reply['taskCache'], tasks._valid_task_cache_out) is None
            or not reply['taskCache'].keys() <= background.keys()
            or any(v['unchanged'] and k not in cache_in for k, v in reply['taskCache'].items())):
        raise ValueError('invalid remote background task counts')
    counts = reply['counts']
    for sid, sigs in reply['childDone'].items():
        tasks.remember_child_done(sid, sigs)
    for sid, count in counts.items():
        entry = reply['taskCache'].get(sid)
        if isinstance(count, str) or entry is None:
            tasks.drop_task_cache(sid)
        else:
            tasks.remember_task_cache(target, sid, meta_keys[sid], count, entry)
    return counts


def make_remote_bg_handler(background, target):
    """Build callbacks that check/read remote background counts inside the tmux batch SSH call."""
    import dashboard_server_term_chat as chat
    import dashboard_server_term_chat_norm as norm
    import dashboard_server_term_chat_tasks as tasks
    state = {'cached': {}, 'counts': {}, 'pending': None}

    def start_run(subset):
        opts, meta_keys, cache_in = _remote_bg_opts(subset, target, chat, norm, tasks)
        state['pending'] = (subset, meta_keys, cache_in)
        return norm.remote_script(opts=opts).encode('utf-8')

    def on_bg(_sessions):
        if not background:
            return None
        checks = tasks.eligible_task_cache_checks(background, target, norm._resolve_chat_source)
        if checks is None:
            return ('run', start_run(background))

        def on_chk(chk_stdout):
            stats = parse_remote_bg_stats(chk_stdout)
            if not stats or not (background.keys() <= stats.keys()):
                return start_run(background)
            cached_counts, dirty = tasks.apply_task_cache_checks(
                background, target, norm._resolve_chat_source, stats)
            state['cached'] = cached_counts
            if not dirty:
                return None
            return start_run(dirty)

        return ('chk', tasks.remote_bg_check_script(checks, norm).encode('utf-8'), on_chk)

    def on_trailer(trailer):
        pending = state['pending']
        if pending is None:
            return
        subset, meta_keys, cache_in = pending
        state['pending'] = None
        if not trailer:
            for sid in subset:
                tasks.drop_task_cache(sid)
            state['counts'].update(dict.fromkeys(subset, 'Could not read remote background tasks: empty response'))
            return
        try:
            state['counts'].update(_parse_remote_bg_reply(trailer, subset, target, meta_keys, cache_in, tasks))
        except ValueError as exc:
            for sid in subset:
                tasks.drop_task_cache(sid)
            state['counts'].update(dict.fromkeys(subset, f'Could not read remote background tasks: {exc}'))

    def on_bg_error(msg):
        pending = state['pending']
        state['pending'] = None
        if pending is not None:
            subset = pending[0]
        elif state['cached'] and state['cached'].keys() == background.keys():
            return
        else:
            subset = background
        for sid in subset:
            tasks.drop_task_cache(sid)
        state['counts'].update(dict.fromkeys(subset, f'Could not read remote background tasks: {msg}'))

    def apply_to(rows):
        if state['cached']:
            _apply_background_counts(rows, state['cached'])
        if state['counts']:
            _apply_background_counts(rows, state['counts'])

    return on_bg, on_trailer, on_bg_error, apply_to


def update_background(rows, background, target=None, *, timeout=2):
    """Read all counts after the tmux batch, with one trip to a build host."""
    if not background:
        return
    import dashboard_server_term_chat as chat
    import dashboard_server_term_chat_norm as norm
    import dashboard_server_term_chat_tasks as tasks
    if target:
        opts, meta_keys, cache_in = _remote_bg_opts(background, target, chat, norm, tasks)
        cmd = "python3 -IS - ''"
        try:
            run = _host._term_run_isolated_ssh(_host.term_ssh_argv(target, cmd, poll=True), timeout,
                                               'remote background tasks', stdin=norm.remote_script(opts=opts))
            _host._term_host_check_rc(run, None, target, 'could not read remote background tasks')
            counts = _parse_remote_bg_reply(run.stdout, background, target, meta_keys, cache_in, tasks)
        except (_auth.Refused, ValueError) as exc:
            counts = dict.fromkeys(background, f'Could not read remote background tasks: {exc}')
    else:
        roots = chat._allowed_foreman_roots(remote=False) if any(
            norm._resolve_chat_source(m) == 'foreman' for m in background.values()) else []
        for meta in background.values():
            if norm._resolve_chat_source(meta) == 'foreman' and not meta['foremanDir']:
                meta['foremanDir'] = chat._local_resolve_foreman_dir(meta)
        counts = tasks.background_counts(norm, background, roots)
    _apply_background_counts(rows, counts)


def term_status_read(fresh=False):
    """The state of all sessions. fresh: read them now, never from the cache. /terminal asks for it after a report that the
    program itself gave, so that the rows are never of the time before that report."""
    with _STATE_LOCK:
        if not fresh and time.monotonic() < _STATE_CACHE.get('expires', 0):
            return _STATE_CACHE['response']
        deadline = time.monotonic() + 2
        background = {}
        try:
            sessions, panes = _term_batch_state(
                deadline, lambda args: ['bash', _term.TERM_SERVICE_SCRIPT, 'tmux', *args],
                lambda rows, items: _file.term_local_sessions(
                    rows, lambda line: _term._term_parse_session_line(line, panes=items, background=background)),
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
        update_background(sessions, background)
        all_rows = sessions + remote
        import dashboard_server_term_history as _term_history
        _term_history.record_observed_sessions(all_rows)
        # doneSec: the page uses it for a finished turn that only the program in the terminal reported (OSC 7501).
        response = {'doneSec': _core.TERM_DONE_SEC, 'sessions': [{k: v for k, v in row.items()
                                 if k in ('id', 'label', 'dead', 'paneCount', 'mode', 'model', 'effort', 'browserUrl',
                                          'waitingSince', 'waitingBy')
                                 or (k.startswith('agent') and k != 'agentSessionId')}
                                 for row in ordered_sessions(all_rows)]}
        if error:
            response['hostError'] = error
        _STATE_CACHE.update(expires=time.monotonic() + 4, response=response, panes=panes)
        return response


_COMMANDS_LOCK = threading.Lock()
_COMMANDS_BODY_MAX = 65536
_COMMANDS_MAX_PER_SCOPE = 50
_COMMANDS_ID_RE = re.compile(r'^[A-Za-z0-9._-]{1,64}$')
_COMMANDS_LABEL_MAX = 80
_COMMANDS_TEXT_MAX = 4096
_COMMANDS_TEXT_CTRL_RE = re.compile(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]')
_COMMANDS_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity'})


def _commands_path():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-term-commands.json')


def _read_commands_store():
    try:
        data = _grants._term_read_json_strict(_commands_path(), None)
    except FileNotFoundError:
        return {'users': {}}
    except OSError as exc:
        raise _grants._term_refuse(f'Cannot read quick commands: {exc.strerror}', 500, 'commands-read') from exc
    if not isinstance(data, dict) or not isinstance(data.get('users'), dict):
        raise _grants._term_refuse('Invalid quick commands file.', 500, 'commands-read')
    return data


def _validate_command_items(items):
    """Validate a quick-commands list strictly (id, label, text, optional cli)."""
    if not isinstance(items, list) or len(items) > _COMMANDS_MAX_PER_SCOPE:
        return None
    out = []
    seen_ids = set()
    for item in items:
        if not isinstance(item, dict):
            return None
        keys = set(item)
        if not ({'id', 'label', 'text'} <= keys <= {'id', 'label', 'text', 'cli'}):
            return None
        cid, label, text = item.get('id'), item.get('label'), item.get('text')
        if not (isinstance(cid, str) and _COMMANDS_ID_RE.fullmatch(cid)) or cid in seen_ids:
            return None
        if not (isinstance(label, str) and 1 <= len(label.strip()) <= _COMMANDS_LABEL_MAX
                and not _base.CONTROL_CHAR.search(label)):
            return None
        if not (isinstance(text, str) and 1 <= len(text) <= _COMMANDS_TEXT_MAX
                and not _COMMANDS_TEXT_CTRL_RE.search(text)):
            return None
        entry = {'id': cid, 'label': label.strip(), 'text': text}
        if 'cli' in item and item['cli'] is not None:
            if not (isinstance(item['cli'], str) and item['cli'] in _COMMANDS_CLIS):
                return None
            entry['cli'] = item['cli']
        seen_ids.add(cid)
        out.append(entry)
    return out


def _parse_commands_repo_query(query):
    """Strict allowlist parser for optional ?repo=<repo> on /api/terms/commands."""
    if not query:
        return True, None
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return False, None
    if set(q) != {'repo'} or len(q['repo']) != 1:
        return False, None
    val = q['repo'][0]
    if val == '':
        return True, None
    if not _base.REPO.fullmatch(val):
        return False, None
    return True, val


def _commands_response(owner, user_data, repo):
    glob_items = list(user_data.get('global') or [])
    repos_map = user_data.get('repos') if isinstance(user_data.get('repos'), dict) else {}
    if repo is not None:
        return {
            'user': owner,
            'repo': repo,
            'global': glob_items,
            'repoCommands': list(repos_map.get(repo) or []),
        }
    return {
        'user': owner,
        'global': glob_items,
        'repos': {k: list(v) for k, v in repos_map.items() if isinstance(k, str) and isinstance(v, list)},
    }


def get_quick_commands(handler):
    """GET /api/terms/commands[?repo=<repo>]: return per-user global and project-scoped quick commands."""
    action = 'term-commands-get'
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler._term_audit(action, '-', result='refused', status=401, reason='unauthenticated')
        return handler.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
    grant = _grants.term_check_grant(
        handler.headers.get('Cookie', ''), peer_ip=handler.client_address[0],
        host=handler.headers.get('Host', ''), server_port=handler.server.server_address[1],
        origin=handler.headers.get('Origin'), require_origin=False, store=store,
    )
    if grant is None:
        state = _policy.term_policy_state(store, _policy.read_term_policy())
        if state['enabled'] and state['mode'] == 'local' and _auth.role_of(store, user) != 'admin':
            handler._term_audit(action, user, result='refused', status=403, reason='admin-required')
            return handler.reply(403, 'admin access is required to use terminals', {'Cache-Control': 'no-store'})
        handler._term_audit(action, user, result='refused', status=403, reason='grant-required')
        return handler.reply(403, 'terminal access is locked: unlock terminals first', {'Cache-Control': 'no-store'})
    ok, repo = _parse_commands_repo_query(urllib.parse.urlsplit(handler.path).query)
    if not ok:
        handler._term_audit(action, user, grant['user'], result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'invalid repo query parameter', {'Cache-Control': 'no-store'})
    owner = grant['user']
    try:
        with _COMMANDS_LOCK:
            data = _read_commands_store()
    except _auth.Refused as exc:
        handler._term_audit(action, user, owner, result='error', status=exc.code, reason=_term._term_refusal_reason(exc))
        return handler.reply(exc.code, str(exc), {'Cache-Control': 'no-store'})
    user_data = data['users'].get(owner) if isinstance(data['users'].get(owner), dict) else {}
    resp = _commands_response(owner, user_data, repo)
    handler._term_audit(action, user, owner, result='ok', mode=grant['mode'], repo=repo or '-')
    return handler.json_reply(200, resp, {'Cache-Control': 'no-store'})


def put_quick_commands(handler):
    """PUT /api/terms/commands[?repo=<repo>]: save per-user global and/or project-scoped quick commands."""
    action = 'term-commands-put'
    if not handler.own_page():
        handler._term_audit(action, '-', result='refused', status=403, reason='own-page')
        return handler.send_error(403)
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler._term_audit(action, '-', result='refused', status=401, reason='unauthenticated')
        return handler.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
    body = handler._term_read_json(_COMMANDS_BODY_MAX, action, user)
    if body is None:
        return None
    ok, q_repo = _parse_commands_repo_query(urllib.parse.urlsplit(handler.path).query)
    if not ok:
        handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'invalid repo query parameter', {'Cache-Control': 'no-store'})
    keys = set(body)
    if not keys <= {'repo', 'global', 'repoCommands'} or not (keys & {'global', 'repoCommands'}):
        handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'provide global and/or repoCommands lists', {'Cache-Control': 'no-store'})
    b_repo = body.get('repo')
    if 'repo' in body and not (isinstance(b_repo, str) and _base.REPO.fullmatch(b_repo)):
        handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'invalid repo name', {'Cache-Control': 'no-store'})
    if q_repo and b_repo and q_repo != b_repo:
        handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'repo query and body do not match', {'Cache-Control': 'no-store'})
    repo = q_repo or b_repo
    if 'repoCommands' in body and not repo:
        handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'repoCommands requires a repo', {'Cache-Control': 'no-store'})
    new_global = None
    if 'global' in body:
        new_global = _validate_command_items(body['global'])
        if new_global is None:
            handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
            return handler.reply(400, 'invalid global quick commands', {'Cache-Control': 'no-store'})
    new_repo_cmds = None
    if 'repoCommands' in body:
        new_repo_cmds = _validate_command_items(body['repoCommands'])
        if new_repo_cmds is None:
            handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
            return handler.reply(400, 'invalid repo quick commands', {'Cache-Control': 'no-store'})
    try:
        _, grant = handler._term_post_grant(store)
        owner = grant['user']
        with _COMMANDS_LOCK:
            data = _read_commands_store()
            users = data['users']
            entry = users.get(owner)
            if not isinstance(entry, dict):
                entry = {'global': [], 'repos': {}}
            else:
                entry = {
                    'global': list(entry.get('global') or []),
                    'repos': dict(entry.get('repos') or {}) if isinstance(entry.get('repos'), dict) else {},
                }
            if new_global is not None:
                entry['global'] = new_global
            if new_repo_cmds is not None and repo:
                entry['repos'][repo] = new_repo_cmds
            users[owner] = entry
            _grants._term_write_json_atomic(_commands_path(), {'users': users})
    except _auth.Refused as exc:
        handler._term_audit(action, user, '-', result='refused', status=exc.code, reason=_term._term_refusal_reason(exc))
        return handler.reply(exc.code, str(exc), {'Cache-Control': 'no-store'})
    except OSError as exc:
        handler._term_audit(action, user, '-', result='error', status=500, reason=exc.strerror)
        return handler.reply(500, f'Cannot save quick commands: {exc.strerror}', {'Cache-Control': 'no-store'})
    resp = _commands_response(owner, entry, repo)
    handler._term_audit(action, user, owner, result='ok', mode=grant['mode'], repo=repo or '-',
                        globalCount=len(entry['global']),
                        repoCount=len(entry['repos'].get(repo) or []) if repo else 0)
    return handler.json_reply(200, resp, {'Cache-Control': 'no-store'})
