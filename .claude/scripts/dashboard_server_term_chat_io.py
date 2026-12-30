# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: transactional tmux send, stop, and reply transport
# (POST /api/terms/<id>/chat/{send,stop,reply}) with per-session serialization, unique stdin-loaded
# named buffers, bracketed paste, delayed Enter cancellation, and live pane/owner revalidation.
import os
import re
import secrets
import threading

import dashboard_server_auth as _auth
import dashboard_server_base as _base
from dashboard_server_term_chat_norm import (
    TERM_CHAT_PANE_FMT,
    _parse_pane_meta,
    _resolve_chat_source,
)
from dashboard_term_state import _SHELL_COMMAND, _tmux_escape_arg

TERM_CHAT_SEND_BODY = 256 * 1024
TERM_CHAT_STOP_BODY = 1024
TERM_CHAT_REPLY_BODY = 4096
TERM_CHAT_MAX_TEXT_BYTES = 128 * 1024
TERM_CHAT_MAX_ATTACHMENTS = 20
TERM_CHAT_MAX_PATH_LEN = 4096
TERM_CHAT_MAX_REPLY_KEYS = 16
TERM_CHAT_ENTER_DELAY_TEXT = 0.08
TERM_CHAT_ENTER_DELAY_IMAGE = 0.30
TERM_CHAT_MUTATE_PANE_FMT = TERM_CHAT_PANE_FMT + '\t#{@conveyor_owner}\t#{pane_current_command}'
TERM_PANE_ID_RE = re.compile(r'^%[0-9]+$')
TERM_CHAT_BUF_RE = re.compile(r'^conveyor-chat-[0-9a-f]{16}$')
TERM_CHAT_PROMPT_ID_RE = re.compile(r'^[A-Za-z0-9._:-]{1,128}$')
TERM_CHAT_REPLY_KEYS = frozenset({
    'Enter', 'Escape', 'Tab', 'BTab', 'BSpace', 'Up', 'Down', 'Left', 'Right', 'Space', 'C-c',
})
TERM_CHAT_IMAGE_EXTS = (
    frozenset(f'.{ext}' for ext in _base.SHOT_TYPES)
    | frozenset({'.jpeg', '.bmp', '.tif', '.tiff', '.svg', '.heic', '.heif'})
)


class _SessionChatState:
    def __init__(self):
        self.lock = threading.Lock()
        self.meta_lock = threading.Lock()
        self.gen = 0
        self.pending_enter = 0
        self.cancel_event = threading.Event()


_CHAT_IO_REGISTRY_LOCK = threading.Lock()
_CHAT_IO_STATES = {}


def _session_chat_state(session_id):
    with _CHAT_IO_REGISTRY_LOCK:
        state = _CHAT_IO_STATES.get(session_id)
        if state is None:
            state = _SessionChatState()
            _CHAT_IO_STATES[session_id] = state
        return state


def _cancel_pending_enter(state):
    with state.meta_lock:
        if state.pending_enter <= 0:
            return False
        state.gen += 1
        state.cancel_event.set()
        return True


def _parse_mutate_pane_meta(stdout):
    """Strict 13-field parser extending TERM_CHAT_PANE_FMT with @conveyor_owner and pane_current_command."""
    raw = (stdout or '').removesuffix('\n')
    if not raw or '\n' in raw or '\r' in raw:
        return None
    parts = raw.split('\t')
    if len(parts) != 13 or parts[10] not in ('0', '1'):
        return None
    meta = _parse_pane_meta('\t'.join(parts[:11]))
    if meta is None or meta['paneId'] is None:
        return None
    meta['owner'] = parts[11] or None
    meta['command'] = parts[12] or None
    return meta


def _has_image_attachment(attachments):
    return any(os.path.splitext(p)[1].lower() in TERM_CHAT_IMAGE_EXTS for p in attachments)


def _valid_attachment_path(path):
    if not isinstance(path, str) or not path or len(path) > TERM_CHAT_MAX_PATH_LEN:
        return False
    if not path.startswith('/'):
        return False
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in path):
        return False
    return '..' not in path.split('/')


def _parse_send_body(body):
    if not isinstance(body, dict) or not (set(body) <= {'text', 'attachments', 'paneId'}):
        return None
    text = body.get('text', '')
    if not isinstance(text, str) or '\x00' in text:
        return None
    text = text.replace('\r\n', '\n').replace('\r', '\n')
    if len(text.encode('utf-8')) > TERM_CHAT_MAX_TEXT_BYTES:
        return None
    attachments = body.get('attachments', [])
    if not isinstance(attachments, list) or len(attachments) > TERM_CHAT_MAX_ATTACHMENTS:
        return None
    if not all(_valid_attachment_path(p) for p in attachments):
        return None
    if not text.strip() and not attachments:
        return None
    pane_id = body.get('paneId')
    if pane_id is not None and not (isinstance(pane_id, str) and TERM_PANE_ID_RE.fullmatch(pane_id)):
        return None
    return {'text': text, 'attachments': list(attachments), 'paneId': pane_id}


def _parse_stop_body(body):
    if not isinstance(body, dict) or not (set(body) <= {'paneId'}):
        return None
    pane_id = body.get('paneId')
    if pane_id is not None and not (isinstance(pane_id, str) and TERM_PANE_ID_RE.fullmatch(pane_id)):
        return None
    return {'paneId': pane_id}


def _classify_reply_key(key):
    if not isinstance(key, str):
        return None
    if key in TERM_CHAT_REPLY_KEYS:
        return ('named', key)
    if len(key) == 1 and 0x20 <= ord(key) <= 0x7E:
        return ('lit', key)
    return None


def _parse_reply_body(body):
    if not isinstance(body, dict) or set(body) != {'paneId', 'promptId', 'keys'}:
        return None
    pane_id, prompt_id, keys = body['paneId'], body['promptId'], body['keys']
    if not (isinstance(pane_id, str) and TERM_PANE_ID_RE.fullmatch(pane_id)):
        return None
    if not (isinstance(prompt_id, str) and TERM_CHAT_PROMPT_ID_RE.fullmatch(prompt_id)):
        return None
    if not isinstance(keys, list) or not (1 <= len(keys) <= TERM_CHAT_MAX_REPLY_KEYS):
        return None
    specs = [_classify_reply_key(k) for k in keys]
    if any(s is None for s in specs):
        return None
    return {'paneId': pane_id, 'promptId': prompt_id, 'keys': list(keys), 'specs': specs}


def _key_spec_argv(pane_id, spec):
    kind, val = spec
    if kind == 'named':
        return ['send-keys', '-t', pane_id, val]
    return ['send-keys', '-t', pane_id, '-l', '--', _tmux_escape_arg(val)]


def _validate_target_pane(meta, actor, *, expected_pane_id=None):
    import dashboard_server_term_grants as _term_grants
    import dashboard_server_term_upload as _term_upload
    refuse = _term_grants._term_refuse
    if meta is None:
        raise refuse('invalid terminal pane metadata', 502, 'tmux-failed')
    if meta['dead']:
        raise refuse('terminal session has exited', 409, 'session-exited')
    source = _resolve_chat_source(meta)
    if source is None:
        raise refuse('chat input is not supported for plain shell sessions', 409, 'chat-unsupported')
    if _SHELL_COMMAND.fullmatch(meta.get('command') or ''):
        raise refuse('chat input is not supported for raw shell panes', 409, 'chat-unsupported')
    if expected_pane_id is not None and meta['paneId'] != expected_pane_id:
        raise refuse(f'target pane changed (expected {expected_pane_id}, found {meta["paneId"]})', 409, 'pane-changed')
    if not _term_upload._term_upload_allowed(meta.get('owner'), actor, _base.LOCAL):
        raise refuse('terminal session belongs to another user', 403, 'not-owner')
    return source


def _recheck_before_enter(inspect_fn, actor, orig_pane, orig_agent, orig_source):
    try:
        meta = inspect_fn()
    except _auth.Refused as exc:
        if getattr(exc, 'reason', None) == 'not-found':
            return 'not-found'
        raise
    if meta is None:
        return 'pane-replaced'
    if meta['dead']:
        return 'session-exited'
    if meta['paneId'] != orig_pane or meta.get('agentSessionId') != orig_agent:
        return 'pane-replaced'
    if _resolve_chat_source(meta) != orig_source or _SHELL_COMMAND.fullmatch(meta.get('command') or ''):
        return 'chat-unsupported'
    import dashboard_server_term_upload as _term_upload
    if not _term_upload._term_upload_allowed(meta.get('owner'), actor, _base.LOCAL):
        return 'not-owner'
    return None


def _compose_payload(text, attachments):
    parts = []
    if text:
        parts.append(text)
    parts.extend(attachments)
    return '\n'.join(parts)


def _new_buffer_name():
    return f'conveyor-chat-{secrets.token_hex(8)}'


def _chat_send_with(session_id, actor, *, text='', attachments=(), pane_id=None,
                    inspect_fn, paste_fn, send_keys_fn):
    """Serialize send on session lock: load/paste unique buffer via stdin, wait settle delay, re-verify, Enter."""
    delay = TERM_CHAT_ENTER_DELAY_IMAGE if _has_image_attachment(attachments) else TERM_CHAT_ENTER_DELAY_TEXT
    delay_ms = round(delay * 1000)
    payload = _compose_payload(text, attachments)
    state = _session_chat_state(session_id)
    with state.lock:
        meta = inspect_fn()
        source = _validate_target_pane(meta, actor, expected_pane_id=pane_id)
        target_pane = meta['paneId']
        orig_agent = meta.get('agentSessionId')
        buf_name = _new_buffer_name()
        with state.meta_lock:
            state.gen += 1
            my_gen = state.gen
            cancel_ev = threading.Event()
            state.cancel_event = cancel_ev
            state.pending_enter += 1
        try:
            paste_fn(target_pane, buf_name, payload)
            if cancel_ev.wait(timeout=delay):
                return {
                    'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
                    'buffer': buf_name, 'enterDelayMs': delay_ms,
                    'submitted': False, 'cancelled': True, 'reason': 'stopped',
                }
            with state.meta_lock:
                if state.gen != my_gen or cancel_ev.is_set():
                    return {
                        'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
                        'buffer': buf_name, 'enterDelayMs': delay_ms,
                        'submitted': False, 'cancelled': True, 'reason': 'stopped',
                    }
            abort_reason = _recheck_before_enter(inspect_fn, actor, target_pane, orig_agent, source)
            if abort_reason is not None:
                return {
                    'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
                    'buffer': buf_name, 'enterDelayMs': delay_ms,
                    'submitted': False, 'cancelled': True, 'reason': abort_reason,
                }
            send_keys_fn(target_pane, [('named', 'Enter')])
            return {
                'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
                'buffer': buf_name, 'enterDelayMs': delay_ms,
                'submitted': True, 'cancelled': False,
            }
        finally:
            with state.meta_lock:
                state.pending_enter -= 1


def _chat_stop_with(session_id, actor, *, pane_id=None, inspect_fn, send_keys_fn):
    """Validate pane and ownership before cancelling pending Enter, then send single Escape (CLI) or C-c (Foreman)."""
    state = _session_chat_state(session_id)
    acquired = state.lock.acquire(blocking=False)
    cancelled = False
    if not acquired:
        pre_meta = inspect_fn()
        _validate_target_pane(pre_meta, actor, expected_pane_id=pane_id)
        cancelled = _cancel_pending_enter(state)
        state.lock.acquire()
    try:
        meta = inspect_fn()
        source = _validate_target_pane(meta, actor, expected_pane_id=pane_id)
        target_pane = meta['paneId']
        key = 'C-c' if source == 'foreman' else 'Escape'
        send_keys_fn(target_pane, [('named', key)])
        return {
            'ok': True, 'sessionId': session_id, 'paneId': target_pane,
            'source': source, 'key': key, 'cancelledPendingEnter': cancelled,
        }
    finally:
        state.lock.release()


def _chat_reply_with(session_id, actor, *, pane_id, prompt_id, keys, specs, inspect_fn, send_keys_fn):
    """Revalidate target pane and ownership under session lock, then deliver mapped reply keystrokes."""
    state = _session_chat_state(session_id)
    with state.lock:
        meta = inspect_fn()
        source = _validate_target_pane(meta, actor, expected_pane_id=pane_id)
        send_keys_fn(meta['paneId'], specs)
        return {
            'ok': True, 'sessionId': session_id, 'paneId': meta['paneId'],
            'source': source, 'promptId': prompt_id, 'keys': list(keys),
        }


def _local_ops(session_id):
    import dashboard_server_term as _term

    def _inspect():
        run = _term.term_tmux_run('display-message', '-p', '-t', f'={session_id}:', TERM_CHAT_MUTATE_PANE_FMT)
        _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
        return _parse_mutate_pane_meta(run.stdout)

    def _paste(target_pane, buf_name, payload):
        load = _term.term_tmux_run('load-buffer', '-b', buf_name, '-', stdin=payload)
        _term._term_check_tmux_rc(load, session_id, 'could not load chat input buffer')
        paste = _term.term_tmux_run('paste-buffer', '-d', '-b', buf_name, '-p', '-t', target_pane)
        if paste.returncode != 0:
            try:
                _term.term_tmux_run('delete-buffer', '-b', buf_name)
            except _auth.Refused:
                pass
            _term._term_check_tmux_rc(paste, session_id, 'could not paste chat input buffer')

    def _send_keys(target_pane, specs):
        for spec in specs:
            run = _term.term_tmux_run(*_key_spec_argv(target_pane, spec))
            _term._term_check_tmux_rc(run, session_id, 'could not deliver chat keystroke')

    return _inspect, _paste, _send_keys


def term_chat_send(session_id, actor, *, text='', attachments=(), pane_id=None):
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_send(session_id, actor, text=text, attachments=attachments, pane_id=pane_id)
    inspect_fn, paste_fn, send_keys_fn = _local_ops(session_id)
    return _chat_send_with(
        session_id, actor, text=text, attachments=attachments, pane_id=pane_id,
        inspect_fn=inspect_fn, paste_fn=paste_fn, send_keys_fn=send_keys_fn,
    )


def term_chat_stop(session_id, actor, *, pane_id=None):
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_stop(session_id, actor, pane_id=pane_id)
    inspect_fn, _, send_keys_fn = _local_ops(session_id)
    return _chat_stop_with(session_id, actor, pane_id=pane_id, inspect_fn=inspect_fn, send_keys_fn=send_keys_fn)


def term_chat_reply(session_id, actor, *, pane_id, prompt_id, keys):
    import dashboard_server_term_host as _term_host
    specs = [_classify_reply_key(k) for k in keys]
    if any(s is None for s in specs):
        import dashboard_server_term_grants as _term_grants
        raise _term_grants._term_refuse('invalid reply key sequence', 400, 'bad-body')
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_reply(
            session_id, actor, pane_id=pane_id, prompt_id=prompt_id, keys=keys, specs=specs,
        )
    inspect_fn, _, send_keys_fn = _local_ops(session_id)
    return _chat_reply_with(
        session_id, actor, pane_id=pane_id, prompt_id=prompt_id, keys=keys, specs=specs,
        inspect_fn=inspect_fn, send_keys_fn=send_keys_fn,
    )


def _check_mutate_auth(handler, action, user, store, session_id, limit, *, allow_empty=False):
    import dashboard_server_term as _term
    if not _term.TERM_SESSION_ID.fullmatch(session_id):
        handler._term_audit(action, user, result='refused', status=400, reason='bad-body')
        handler.reply(400, 'invalid terminal session id', {'Cache-Control': 'no-store'})
        return None, None
    body = handler._term_read_json(limit, action, user, allow_empty=allow_empty)
    if body is None:
        return None, None
    try:
        _, grant = handler._term_post_grant(store)
    except _auth.Refused as e:
        handler._term_audit(action, user, '-', result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e), sessionId=session_id)
        handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        return None, None
    return grant, body


def term_chat_send_post(handler, user, store, session_id):
    import dashboard_server_term as _term
    grant, body = _check_mutate_auth(handler, 'term-chat-send', user, store, session_id, TERM_CHAT_SEND_BODY)
    if grant is None:
        return None
    parsed = _parse_send_body(body)
    if parsed is None:
        handler._term_audit('term-chat-send', user, grant['user'], result='refused', status=400,
                            reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'invalid chat send body', {'Cache-Control': 'no-store'})
    try:
        res = term_chat_send(
            session_id, grant['user'],
            text=parsed['text'], attachments=parsed['attachments'], pane_id=parsed['paneId'],
        )
    except _auth.Refused as e:
        handler._term_audit('term-chat-send', user, grant['user'], result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e), sessionId=session_id)
        return handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
    handler._term_audit('term-chat-send', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, paneId=res['paneId'], submitted=res['submitted'],
                        cancelled=res['cancelled'], attachments=len(parsed['attachments']))
    return handler.json_reply(200, res, {'Cache-Control': 'no-store'})


def term_chat_stop_post(handler, user, store, session_id):
    import dashboard_server_term as _term
    grant, body = _check_mutate_auth(handler, 'term-chat-stop', user, store, session_id,
                                     TERM_CHAT_STOP_BODY, allow_empty=True)
    if grant is None:
        return None
    parsed = _parse_stop_body(body)
    if parsed is None:
        handler._term_audit('term-chat-stop', user, grant['user'], result='refused', status=400,
                            reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'invalid chat stop body', {'Cache-Control': 'no-store'})
    try:
        res = term_chat_stop(session_id, grant['user'], pane_id=parsed['paneId'])
    except _auth.Refused as e:
        handler._term_audit('term-chat-stop', user, grant['user'], result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e), sessionId=session_id)
        return handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
    handler._term_audit('term-chat-stop', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, paneId=res['paneId'], key=res['key'],
                        cancelledPendingEnter=res['cancelledPendingEnter'])
    return handler.json_reply(200, res, {'Cache-Control': 'no-store'})


def term_chat_reply_post(handler, user, store, session_id):
    import dashboard_server_term as _term
    grant, body = _check_mutate_auth(handler, 'term-chat-reply', user, store, session_id, TERM_CHAT_REPLY_BODY)
    if grant is None:
        return None
    parsed = _parse_reply_body(body)
    if parsed is None:
        handler._term_audit('term-chat-reply', user, grant['user'], result='refused', status=400,
                            reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'invalid chat reply body', {'Cache-Control': 'no-store'})
    try:
        res = term_chat_reply(
            session_id, grant['user'],
            pane_id=parsed['paneId'], prompt_id=parsed['promptId'], keys=parsed['keys'],
        )
    except _auth.Refused as e:
        handler._term_audit('term-chat-reply', user, grant['user'], result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e), sessionId=session_id)
        return handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
    handler._term_audit('term-chat-reply', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, paneId=res['paneId'], promptId=parsed['promptId'],
                        keys=len(parsed['keys']))
    return handler.json_reply(200, res, {'Cache-Control': 'no-store'})
