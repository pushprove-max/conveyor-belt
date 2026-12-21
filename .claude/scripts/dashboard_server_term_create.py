# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: single-entry POST /api/terms body validation and dispatch.
import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_lane as _term_lane


def _parse_model(body):
    """Validate optional body['model'] (omitted or '' -> None; else must match seats.MODEL)."""
    if 'model' not in body:
        return True, None
    raw = body['model']
    if raw == '':
        return True, None
    if isinstance(raw, str) and _term_foreman._term_seats_mod().MODEL.fullmatch(raw):
        return True, raw
    return False, None


def _parse_effort(body):
    """Validate optional body['effort'] (omitted or '' -> None; else must be a known effort string)."""
    if 'effort' not in body:
        return True, None
    raw = body['effort']
    if raw == '':
        return True, None
    if isinstance(raw, str) and any(raw in effs for effs in _term_foreman._patterns.PS_EFFORTS_LIST.values()):
        return True, raw
    return False, None


def parse_create_body(body):
    """Validate POST /api/terms body once (including optional mode 'auto'|'yolo', default 'auto', model, and effort).
    Returns (parsed_dict, None) on success, or (None, message_or_None) for a 400 bad-body refusal."""
    kind, repo, cli = body.get('kind'), body.get('repo'), body.get('cli')
    repo_ok = isinstance(repo, str) and bool(_base.REPO.fullmatch(repo))
    shell_ok = kind in ('shell-local', 'shell-host') and set(body) == {'kind', 'repo'} and repo_ok
    foreman_ok = kind == 'foreman' and repo_ok and _term_foreman.term_foreman_body_ok(body)
    lane = _term_lane.TERM_LANE_LAUNCHERS.get(kind) if isinstance(kind, str) else None
    lane_allow = {'kind', 'repo', 'cli'} if cli == 'shell-local' else {'kind', 'repo', 'cli', 'mode', 'model', 'effort'}
    lane_ok = (lane is not None and {'kind', 'repo', 'cli'} <= set(body) <= lane_allow and repo_ok
               and isinstance(cli, str) and cli in lane[0])
    need_opts = foreman_ok or (lane_ok and cli != 'shell-local')
    mode_ok, perm_mode = _term_foreman._term_mode_mod().parse_mode(body) if need_opts else (True, None)
    model_ok, model = _parse_model(body) if need_opts else (True, None)
    effort_ok, effort = _parse_effort(body) if need_opts else (True, None)
    if not ((shell_ok or foreman_ok or lane_ok) and mode_ok and model_ok and effort_ok):
        return None, None
    if effort and not model:
        return None, 'effort requires a selected model'
    # Non-Claude Foremen run terminal.launch (deny_all) with no interactive permission prompts, so yolo is a no-op.
    if foreman_ok and cli != 'claude' and perm_mode == 'yolo':
        return None, f'foreman on {cli} runs with deny_all and does not support mode=yolo; use auto or claude'
    return {
        'kind': kind, 'repo': repo, 'cli': cli, 'lane': lane, 'mode': perm_mode, 'model': model, 'effort': effort,
    }, None


def handle_create(handler, user, store, max_bytes, create_local_shell):
    """Read, validate, authorize, dispatch, and audit POST /api/terms."""
    body = handler._term_read_json(max_bytes, 'term-create', user)
    if body is None:
        return None
    parsed, err_msg = parse_create_body(body)
    if parsed is None:
        handler._term_audit('term-create', user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, err_msg) if err_msg else handler.send_error(400)
    kind, repo, cli, lane, perm_mode, model, effort = (
        parsed['kind'], parsed['repo'], parsed['cli'], parsed['lane'],
        parsed['mode'], parsed['model'], parsed['effort'],
    )
    more = {'cli': cli} if (kind == 'foreman' or lane is not None) else {}
    if model:
        more['model'] = model
    if effort:
        more['effort'] = effort
    if kind == 'foreman':
        more.update({k: True for k in ('takeover', 'new') if body.get(k) is True})
    try:
        _, grant = _term_grants.term_require_grant(
            handler.headers.get('Cookie', ''),
            peer_ip=handler.client_address[0],
            host=handler.headers.get('Host', ''),
            server_port=handler.server.server_address[1],
            origin=handler.headers.get('Origin'),
            store=store,
        )
        if kind == 'foreman':
            takeover, new = body.get('takeover') is True, body.get('new') is True
            session = _term_foreman.term_create_foreman(repo, cli, grant['user'], takeover=takeover, new=new,
                                                        mode=perm_mode, model=model, effort=effort)
        elif lane is not None:
            session = lane[1](repo, cli, grant['user'], mode=perm_mode, model=model, effort=effort)
        elif kind == 'shell-host':
            session = _term_host.term_create_host_shell(repo, grant['user'])
        else:
            session = create_local_shell(repo, grant['user'])
    except _auth.Refused as e:
        reason = getattr(e, 'reason', None) or 'refused'
        handler._term_audit('term-create', user, '-', result='refused', status=e.code,
                            reason=reason, kind=kind, repo=repo, **more)
        return handler.reply(e.code, str(e))
    handler._term_audit('term-create', user, grant['user'], result='ok', mode=grant['mode'],
                        kind=kind, repo=session['repo'], sessionId=session['id'], **more)
    return handler.json_reply(201, session, {'Cache-Control': 'no-store'})
