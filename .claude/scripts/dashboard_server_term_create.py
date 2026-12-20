# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: single-entry POST /api/terms body and permission-mode validation.
import dashboard_server_base as _base
import dashboard_server_term_foreman as _term_foreman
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


def parse_create_body(body):
    """Validate POST /api/terms body once (including optional mode 'auto'|'yolo', default 'auto', and optional model).
    Returns (parsed_dict, None) on success, or (None, message_or_None) for a 400 bad-body refusal."""
    kind, repo, cli = body.get('kind'), body.get('repo'), body.get('cli')
    repo_ok = isinstance(repo, str) and bool(_base.REPO.fullmatch(repo))
    shell_ok = kind in ('shell-local', 'shell-host') and set(body) == {'kind', 'repo'} and repo_ok
    foreman_ok = kind == 'foreman' and repo_ok and _term_foreman.term_foreman_body_ok(body)
    lane = _term_lane.TERM_LANE_LAUNCHERS.get(kind) if isinstance(kind, str) else None
    lane_allow = {'kind', 'repo', 'cli'} if cli == 'shell-local' else {'kind', 'repo', 'cli', 'mode', 'model'}
    lane_ok = (lane is not None and {'kind', 'repo', 'cli'} <= set(body) <= lane_allow and repo_ok
               and isinstance(cli, str) and cli in lane[0])
    need_opts = foreman_ok or (lane_ok and cli != 'shell-local')
    mode_ok, perm_mode = _term_foreman._term_mode_mod().parse_mode(body) if need_opts else (True, None)
    model_ok, model = _parse_model(body) if need_opts else (True, None)
    if not ((shell_ok or foreman_ok or lane_ok) and mode_ok and model_ok):
        return None, None
    # Non-Claude Foremen run terminal.launch (deny_all) with no interactive permission prompts, so yolo is a no-op.
    if foreman_ok and cli != 'claude' and perm_mode == 'yolo':
        return None, f'foreman on {cli} runs with deny_all and does not support mode=yolo; use auto or claude'
    return {'kind': kind, 'repo': repo, 'cli': cli, 'lane': lane, 'mode': perm_mode, 'model': model}, None
