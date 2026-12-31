# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: fail-closed POST /api/terms/prune bulk removal of wholly dead tmux sessions.
import dashboard_server_auth as _auth
import dashboard_server_term as _term
import dashboard_server_term_browser as _term_browser
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host

TERM_PRUNE_MAX_SIDS = 128


def parse_prune_body(body):
    """Validate POST /api/terms/prune {sessionIds: [...]} and return deduplicated session IDs in order, or None."""
    if not isinstance(body, dict) or set(body) != {'sessionIds'}:
        return None
    raw_ids = body.get('sessionIds')
    if not isinstance(raw_ids, list) or len(raw_ids) > TERM_PRUNE_MAX_SIDS:
        return None
    out = []
    seen = set()
    for sid in raw_ids:
        if not (isinstance(sid, str) and _term.TERM_SESSION_ID.fullmatch(sid)):
            return None
        if sid not in seen:
            seen.add(sid)
            out.append(sid)
    return out


def classify_panes_dead(stdout, expected_sid):
    """Classify tmux list-panes output ('<session_name>\\t<pane_dead>') for expected_sid.
    Returns 'dead' only when at least one row is present and every row is '<expected_sid>\\t1';
    returns 'mixed', 'live', or 'unverifiable' otherwise (fail closed)."""
    lines = stdout.splitlines()
    if not lines:
        return 'unverifiable'
    saw_dead = False
    saw_live = False
    for line in lines:
        parts = line.split('\t')
        if len(parts) != 2 or parts[0] != expected_sid or parts[1] not in ('0', '1'):
            return 'unverifiable'
        if parts[1] == '1':
            saw_dead = True
        else:
            saw_live = True
    if saw_dead and saw_live:
        return 'mixed'
    if saw_live:
        return 'live'
    return 'dead' if saw_dead else 'unverifiable'


def _prune_one_local(session_id):
    with _term.TERM_LOCAL_SESSIONS_LOCK:
        chk = _term.term_tmux_run('list-panes', '-s', '-t', f'={session_id}', '-F', _term.TERM_TMUX_PANES_FMT)
        _term._term_check_tmux_rc(chk, session_id, 'could not inspect terminal panes')
        verdict = classify_panes_dead(chk.stdout, session_id)
        if verdict != 'dead':
            return False, verdict
        run = _term.term_tmux_run('kill-session', '-t', f'={session_id}')
        _term._term_check_tmux_rc(run, session_id, 'could not end terminal session')
    _term_browser.release_local_browser(session_id)
    _term_grants._term_drop_tickets_for_session(session_id)
    return True, None


def _prune_one_remote(session_id):
    raw_sid = _term_host.term_strip_remote_session_id(session_id)
    if raw_sid is None:
        return False, 'bad-body'
    _, target, engine, _ = _term_host._term_require_remote_host()
    remote_sock = _term_host.term_host_socket_path(target)
    with _term_host.TERM_HOST_SESSIONS_LOCK:
        chk = _term_host.term_tmux_host_run(
            target, remote_sock, ['list-panes', '-s', '-t', f'={raw_sid}', '-F', _term.TERM_TMUX_PANES_FMT],
        )
        _term_host._term_host_check_rc(
            chk, session_id, target, f'could not inspect remote terminal panes on {target}', cached_sock=remote_sock,
        )
        verdict = classify_panes_dead(chk.stdout, raw_sid)
        if verdict != 'dead':
            return False, verdict
        run = _term_host.term_tmux_host_run(target, remote_sock, ['kill-session', '-t', f'={raw_sid}'])
        _term_host._term_host_check_rc(
            run, session_id, target, f'could not end remote terminal session on {target}', cached_sock=remote_sock,
        )
    _term_browser.release_remote_browser(target, remote_sock, raw_sid, '', engine)
    _term_grants._term_drop_tickets_for_session(session_id)
    return True, None


def term_prune_sessions(session_ids):
    """Recheck every pane immediately before kill-session and remove only wholly dead sessions."""
    killed = []
    skipped = []
    for sid in session_ids:
        try:
            is_remote = _term_host.term_is_remote_session_id(sid)
            ok, reason = _prune_one_remote(sid) if is_remote else _prune_one_local(sid)
        except _auth.Refused as e:
            skipped.append({'sessionId': sid, 'reason': _term._term_refusal_reason(e)})
            continue
        if ok:
            killed.append(sid)
        else:
            skipped.append({'sessionId': sid, 'reason': reason})
    return {'killed': killed, 'skipped': skipped}


def handle_prune(handler, user, store, max_bytes):
    """Read, validate, authorize, execute, and audit POST /api/terms/prune {sessionIds}."""
    body = handler._term_read_json(max_bytes, 'term-prune', user)
    if body is None:
        return None
    session_ids = parse_prune_body(body)
    if session_ids is None:
        handler._term_audit('term-prune', user, result='refused', status=400, reason='bad-body')
        return handler.send_error(400)
    try:
        _, grant = handler._term_post_grant(store)
    except _auth.Refused as e:
        handler._term_audit('term-prune', user, '-', result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e))
        return handler.reply(e.code, str(e))
    res = term_prune_sessions(session_ids)
    handler._term_audit(
        'term-prune', user, grant['user'], result='ok', mode=grant['mode'],
        killedCount=len(res['killed']), skippedCount=len(res['skipped']),
        killed=res['killed'], skipped=[item['sessionId'] for item in res['skipped']],
    )
    return handler.json_reply(200, res, {'Cache-Control': 'no-store'})
