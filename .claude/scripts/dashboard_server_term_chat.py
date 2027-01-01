# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: HTTP handler, query parser, local root resolution, and remote dispatch
# for GET /api/terms/<id>/chat (normalization lives in dashboard_server_term_chat_norm.py).
import json
import os
import sqlite3
import sys
import time
import urllib.parse
from pathlib import Path

from dashboard_server_term_chat_norm import (
    TERM_CHAT_CLIS,
    TERM_CHAT_CURSOR_RE,
    TERM_CHAT_HEAD_BYTES,
    TERM_CHAT_MAX_BYTES,
    TERM_CHAT_MAX_LINE_BYTES,
    TERM_CHAT_OPENCODE_OVERLAP_MS,
    TERM_CHAT_PANE_FMT,
    TERM_CHAT_TAIL_EVENTS,
    TERM_CHAT_TAIL_SEEK_BYTES,
    _cap_chat_response,
    _decode_cursor,
    _encode_cursor,
    _find_codex_rollout,
    _normalize_antigravity,
    _normalize_claude,
    _normalize_codex,
    _parse_pane_meta,
    _read_foreman,
    _read_jsonl_incremental,
    _read_opencode,
    _resolve_chat_source,
    chat_envelope,
    codex_question_visible,
    open_validated_regular,
    read_chat_from_meta,
    read_chat_media_from_meta,
)

__all__ = [
    'TERM_CHAT_CLIS', 'TERM_CHAT_CURSOR_RE', 'TERM_CHAT_HEAD_BYTES', 'TERM_CHAT_MAX_BYTES',
    'TERM_CHAT_MAX_LINE_BYTES', 'TERM_CHAT_OPENCODE_OVERLAP_MS', 'TERM_CHAT_PANE_FMT',
    'TERM_CHAT_TAIL_EVENTS', 'TERM_CHAT_TAIL_SEEK_BYTES', '_cap_chat_response', '_decode_cursor',
    '_encode_cursor', '_normalize_antigravity', '_normalize_claude', '_normalize_codex',
    '_parse_chat_media_query', '_parse_chat_query', '_parse_pane_meta', '_read_foreman',
    '_read_jsonl_incremental', '_read_opencode', '_resolve_chat_source', 'open_validated_regular',
    'read_chat_from_meta', 'read_chat_media_from_meta', 'term_capture_chat', 'term_capture_chat_media',
    'term_chat_get', 'term_chat_media_get',
]


def _parse_chat_media_query(query):
    """Strict allowlist parser for GET /api/terms/<id>/chat/media?ref=<ref>."""
    import dashboard_server_base as _base
    if not query:
        return None
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return None
    if set(q) != {'ref'} or len(q['ref']) != 1:
        return None
    raw = q['ref'][0]
    if not raw or _base.CONTROL_CHAR.search(raw):
        return None
    return raw


def _parse_chat_query(query):
    """Strict allowlist parser for GET /api/terms/<id>/chat?cursor=<tok>&tail=<0|1>&before=<tok>."""
    if not query:
        return None, False, None, True
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return None, False, None, False
    if not set(q) <= {'cursor', 'tail', 'before'}:
        return None, False, None, False
    cursor, tail, before = None, False, None
    if 'cursor' in q:
        if len(q['cursor']) != 1 or not q['cursor'][0] or not TERM_CHAT_CURSOR_RE.fullmatch(q['cursor'][0]):
            return None, False, None, False
        cursor = q['cursor'][0]
    if 'tail' in q:
        if len(q['tail']) != 1 or q['tail'][0] not in ('0', '1'):
            return None, False, None, False
        tail = q['tail'][0] == '1'
    if 'before' in q:
        if len(q['before']) != 1 or not q['before'][0] or not TERM_CHAT_CURSOR_RE.fullmatch(q['before'][0]):
            return None, False, None, False
        before = q['before'][0]
    if before is not None and (cursor is not None or tail):
        return None, False, None, False
    return cursor, tail, before, True


def _watch_idle_mod():
    import dashboard_server_control as _control
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib.foreman import watch_idle
    return watch_idle


def _lane_run_mod():
    import dashboard_lane_run
    return dashboard_lane_run


def _allowed_foreman_roots(*, remote=False):
    import dashboard_server_term_foreman as _term_foreman
    roots = []
    try:
        meta = _term_foreman._term_host_meta()
    except ValueError:
        return roots
    for repo, main in meta['records']:
        if not remote:
            fdir = _term_foreman._term_local_foreman_dir(repo, main, meta)
            if fdir:
                roots.append(fdir)
        roots.append(_term_foreman._term_foreman_dir_for(main, meta))
    return list(dict.fromkeys(roots))


def _local_resolve_foreman_dir(meta):
    if meta.get('foremanDir'):
        return meta['foremanDir']
    repo = meta.get('repo')
    if not repo:
        return None
    import dashboard_server_term_foreman as _term_foreman
    try:
        hmeta = _term_foreman._term_host_meta()
    except ValueError:
        return None
    if repo not in hmeta['recordsMap']:
        return None
    primary = _term_foreman._term_group_for_repo(hmeta, repo)[0]
    return _term_foreman._term_local_foreman_dir(primary, hmeta['recordsMap'][primary], hmeta)


def term_capture_chat(session_id, *, cursor=None, tail=False, before=None):
    """Read normalized chat transcript incrementally for a local or remote host-* terminal session."""
    import dashboard_server_term as _term
    import dashboard_server_term_grants as _term_grants
    import dashboard_server_term_host as _term_host
    import dashboard_server_term_prompt as _prompt
    if _term_host.term_is_remote_session_id(session_id):
        rem_kw = {'cursor': cursor, 'tail': tail}
        if before is not None:
            rem_kw['before'] = before
        return _term_host.term_host_capture_chat(session_id, **rem_kw)
    run = _term.term_tmux_run(
        'display-message', '-p', '-t', f'={session_id}:', TERM_CHAT_PANE_FMT,
        ';', 'display-message', '-p', '-t', f'={session_id}:', _prompt.TERM_CHAT_PROMPT_META_FMT,
    )
    _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
    lines = (run.stdout or '').splitlines()
    meta = _parse_pane_meta(lines[0] if lines else '')
    prompt_meta = _prompt.parse_prompt_meta(lines[1] if len(lines) > 1 else '')
    refuse = _term_grants._term_refuse
    if meta is None:
        raise refuse(f'terminal session not found: {session_id}', 404, 'not-found')
    source = _resolve_chat_source(meta)
    if source is None:
        raise refuse('chat transcript is not supported for this session', 400, 'chat-unsupported')
    now = time.time()
    screen = None
    codex = _prompt._effective_codex(prompt_meta, meta) and not (prompt_meta or {}).get('promptRaw')
    if meta.get('paneId') and ((codex and prompt_meta and prompt_meta['state'])
                               or _prompt.needs_prompt_screen(prompt_meta, meta, now)):
        cap = _term.term_tmux_run('capture-pane', '-p', '-J', '-t', meta['paneId'])
        _term._term_check_tmux_rc(cap, session_id, 'could not read the terminal screen')
        screen = cap.stdout
    meta['questionVisible'] = codex and codex_question_visible(screen)
    active_prompt = _prompt.resolve_active_prompt(prompt_meta, meta, screen=screen, now=now)
    prompt_bytes = len(json.dumps({'prompt': active_prompt}, separators=(',', ':')).encode('utf-8'))
    wi = _watch_idle_mod()
    lane_run = _lane_run_mod()
    claude_cfg = wi.config_dir()
    claude_roots = [os.path.join(claude_cfg, 'projects')]
    agy_roots = [str(f) for f in lane_run.antigravity_folders(Path.home(), now)]
    foreman_roots = _allowed_foreman_roots()
    if source == 'foreman' and not meta.get('foremanDir'):
        meta = dict(meta, foremanDir=_local_resolve_foreman_dir(meta))
    import dashboard_server_base as _base
    try:
        res = read_chat_from_meta(
            session_id, meta, cursor=cursor, tail=tail, before=before,
            claude_roots=claude_roots, claude_config_dir=claude_cfg,
            agy_roots=agy_roots, foreman_roots=foreman_roots,
            claude_candidates_fn=lambda sid, cwd: wi.transcripts(sid, project_dir=cwd),
            codex_find_fn=lambda root, sid: _find_codex_rollout(root, sid, lane_run.rollouts),
            max_bytes=max(0, _term_host.TERM_HISTORY_MAX_BYTES - prompt_bytes),
            max_media_bytes=_base.TERM_MEDIA_MAX_BYTES,
        )
    except FileNotFoundError as exc:
        if not active_prompt or 'marked' not in active_prompt:
            raise refuse(str(exc), 404, 'no-transcript') from None
        res = _cap_chat_response(chat_envelope(session_id, meta, source), [])
    except ValueError as exc:
        msg = str(exc)
        code = 403 if 'outside allowed roots' in msg or 'symlink' in msg or 'not a regular file' in msg else 400
        reason = 'invalid-path' if code == 403 else 'bad-transcript'
        raise refuse(msg, code, reason) from None
    except sqlite3.Error as exc:
        raise refuse(f'could not read OpenCode transcript database: {exc}', 502, 'transcript-failed') from None
    import dashboard_server_term_chat_io as _io
    _io.attach_chat_prompt(session_id, res, active_prompt)
    return res


def _map_media_value_error(exc, refuse):
    msg = str(exc)
    if 'too large' in msg.lower():
        size = None
        if '|' in msg:
            m_msg, m_sz = msg.rsplit('|', 1)
            if m_sz.isascii() and m_sz.isdigit():
                msg, size = m_msg, int(m_sz)
        err = refuse(msg, 413, 'file-too-large')
        if size is not None:
            err.file_size = size
        return err
    code = 403 if 'outside allowed roots' in msg or 'symlink' in msg or 'not a regular file' in msg else 400
    reason = 'invalid-path' if code == 403 else 'bad-transcript'
    return refuse(msg, code, reason)


def term_capture_chat_media(session_id, ref):
    """Read one transcript image referenced by ref from a local or remote host-* session."""
    import dashboard_server_base as _base
    import dashboard_server_term as _term
    import dashboard_server_term_grants as _term_grants
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_capture_chat_media(session_id, ref)
    run = _term.term_tmux_run('display-message', '-p', '-t', f'={session_id}:', TERM_CHAT_PANE_FMT)
    _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
    meta = _parse_pane_meta((run.stdout or '').splitlines()[0] if (run.stdout or '').splitlines() else '')
    refuse = _term_grants._term_refuse
    if meta is None:
        raise refuse(f'terminal session not found: {session_id}', 404, 'not-found')
    wi = _watch_idle_mod()
    lane_run = _lane_run_mod()
    claude_roots = [os.path.join(wi.config_dir(), 'projects')]
    agy_roots = [str(f) for f in lane_run.antigravity_folders(Path.home(), time.time())]
    try:
        return read_chat_media_from_meta(
            meta, ref, claude_roots=claude_roots, agy_roots=agy_roots,
            claude_candidates_fn=lambda sid, cwd: wi.transcripts(sid, project_dir=cwd),
            codex_find_fn=lambda root, sid: _find_codex_rollout(root, sid, lane_run.rollouts),
            max_media_bytes=_base.TERM_MEDIA_MAX_BYTES,
        )
    except FileNotFoundError as exc:
        raise refuse(str(exc), 404, 'not-found') from None
    except ValueError as exc:
        raise _map_media_value_error(exc, refuse) from None
    except sqlite3.Error as exc:
        raise refuse(f'could not read OpenCode transcript database: {exc}', 502, 'transcript-failed') from None


def term_chat_media_get(handler, path):
    """GET /api/terms/<id>/chat/media?ref=<ref>: same auth/grant/session/audit/header rules as term_file_get."""
    import dashboard_server_auth as _auth
    import dashboard_server_term as _term
    import dashboard_server_term_file as _term_file
    session_id = _term._term_subpath_session_id(path, '/chat/media')
    user, grant = _term_file._term_file_check_auth(handler, 'term-chat-media', session_id)
    if user is None:
        return None
    ref = _parse_chat_media_query(urllib.parse.urlsplit(handler.path).query)
    if ref is None:
        return _term_file._term_file_reply_err(
            handler, user, 400, 'bad-body', 'invalid media reference query',
            grant_user=grant['user'], session_id=session_id, action='term-chat-media',
        )
    try:
        ctype, data = term_capture_chat_media(session_id, ref)
    except _auth.Refused as e:
        eh = {'X-File-Size': str(e.file_size)} if getattr(e, 'file_size', None) is not None else None
        return _term_file._term_file_reply_err(
            handler, user, e.code, _term._term_refusal_reason(e), str(e),
            grant_user=grant['user'], session_id=session_id, action='term-chat-media', extra_headers=eh,
        )
    headers = dict(_term_file._TERM_FILE_ERR_HEADERS)
    handler._term_audit('term-chat-media', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, contentType=ctype, bytes=len(data))
    return _term_file._term_file_send_raw(handler, 200, ctype, data, headers)


def term_chat_get(handler, user, store, session_id):
    """GET /api/terms/<id>/chat?cursor=<tok>&tail=<0|1>&before=<tok>: same auth/policy/grant/origin/audit as terms_history()."""
    import dashboard_server_auth as _auth
    import dashboard_server_term as _term
    grant = handler._terms_check_read_auth('term-chat', user, store, session_id)
    if grant is None:
        return None
    cursor, tail, before, ok = _parse_chat_query(urllib.parse.urlsplit(handler.path).query)
    if not ok:
        handler._term_audit('term-chat', user, grant['user'], result='refused', status=400,
                            reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'invalid chat query parameters', {'Cache-Control': 'no-store'})
    try:
        res = term_capture_chat(session_id, cursor=cursor, tail=tail, before=before)
    except _auth.Refused as e:
        reason = _term._term_refusal_reason(e)
        handler._term_audit('term-chat', user, grant['user'], result='refused', status=e.code,
                            reason=reason, sessionId=session_id)
        headers = {'Cache-Control': 'no-store'}
        if reason in ('no-transcript', 'chat-unsupported'):
            headers['X-Chat-Error-Reason'] = reason
        return handler.reply(e.code, str(e), headers)
    handler._term_audit('term-chat', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, source=res['source'], events=len(res['events']),
                        reset=res['reset'], truncated=res['truncated'])
    return handler.json_reply(200, res, {'Cache-Control': 'no-store'})
