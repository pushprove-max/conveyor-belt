# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: transactional tmux send, stop, and reply transport
# (POST /api/terms/<id>/chat/{send,stop,reply}) with per-session serialization, unique stdin-loaded
# named buffers, bracketed paste, delayed Enter cancellation, and live pane/owner revalidation.
import json
import os
import re
import secrets
import shlex
import subprocess
import threading
import time
from collections import deque

import dashboard_server_auth as _auth
import dashboard_server_base as _base
from dashboard_server_term_chat_norm import (
    TERM_CHAT_PANE_FMT,
    _parse_pane_meta,
    _resolve_chat_source,
)
from dashboard_server_term_prompt import (
    TERM_CHAT_CHOICE_ID_RE,
    TERM_CHAT_PROMPT_ACTIONS,
    TERM_CHAT_PROMPT_CHOICES_MAX,
    TERM_CHAT_PROMPT_ID_RE,
    TERM_CHAT_PROMPT_META_FMT,
    TERM_CHAT_PROMPT_QUESTIONS_MAX,
    TERM_CHAT_PROMPT_TEXT_MAX_BYTES,
    PromptReplyError,
    needs_prompt_screen,
    parse_prompt_meta,
    plan_prompt_steps,
    resolve_active_prompt,
)
from dashboard_term_state import (
    _SHELL_COMMAND,
    _UNSAFE_TEXT_RE,
    TERM_CLI_BINARY,
    TERM_PANE_PS_ARGV,
    _sanitize_agent_text,
    _tmux_escape_arg,
    pane_has_foreground_cli,
)

TERM_CHAT_SEND_BODY = 256 * 1024
TERM_CHAT_STOP_BODY = 1024
TERM_CHAT_REPLY_BODY = 8192
TERM_CHAT_MAX_TEXT_BYTES = 128 * 1024
TERM_CHAT_MAX_ATTACHMENTS = 20
TERM_CHAT_MAX_PATH_LEN = 4096
TERM_CHAT_MAX_CONSUMED_PROMPTS = 64
TERM_CHAT_ENTER_DELAY_TEXT = 0.08
TERM_CHAT_ENTER_DELAY_IMAGE = 0.30
TERM_CHAT_PASTE_WAIT_MAX = 1.0
TERM_CHAT_PASTE_POLL_INTERVAL = 0.05
TERM_CHAT_MUTATE_PANE_FMT = TERM_CHAT_PANE_FMT + '\t#{@conveyor_owner}\t#{pane_current_command}\t#{pane_pid}'
TERM_CHAT_CLI_NOT_RUNNING_MSG = 'The CLI of this session is not running. Open Term, or start a new session.'
TERM_PANE_ID_RE = re.compile(r'^%[0-9]+$')
TERM_CHAT_BUF_RE = re.compile(r'^conveyor-chat-[0-9a-f]{16}$')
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
        self.consumed_prompts = deque(maxlen=TERM_CHAT_MAX_CONSUMED_PROMPTS)


_CHAT_IO_REGISTRY_LOCK = threading.Lock()
_CHAT_IO_STATES = {}


def _session_chat_state(session_id):
    with _CHAT_IO_REGISTRY_LOCK:
        state = _CHAT_IO_STATES.get(session_id)
        if state is None:
            state = _SessionChatState()
            _CHAT_IO_STATES[session_id] = state
        return state


def is_prompt_consumed(session_id, pane_id, prompt_id, rev):
    """Return True if (pane_id, prompt_id, rev) was already delivered via chat/reply."""
    with _CHAT_IO_REGISTRY_LOCK:
        state = _CHAT_IO_STATES.get(session_id)
    if state is None:
        return False
    with state.meta_lock:
        return (pane_id, prompt_id, rev) in state.consumed_prompts


def _mark_prompt_consumed(state, pane_id, prompt_id, rev):
    with state.meta_lock:
        key = (pane_id, prompt_id, rev)
        if key not in state.consumed_prompts:
            state.consumed_prompts.append(key)


def _cancel_pending_enter(state):
    with state.meta_lock:
        if state.pending_enter <= 0:
            return False
        state.gen += 1
        state.cancel_event.set()
        return True


def _parse_mutate_pane_meta(stdout):
    """Strict 14-field parser extending TERM_CHAT_PANE_FMT with @conveyor_owner, pane_current_command, and pane_pid."""
    raw = (stdout or '').removesuffix('\n')
    if not raw or '\n' in raw or '\r' in raw:
        return None
    parts = raw.split('\t')
    if len(parts) != 14 or parts[10] not in ('0', '1'):
        return None
    meta = _parse_pane_meta('\t'.join(parts[:11]))
    if meta is None or meta['paneId'] is None:
        return None
    pid_s = parts[13]
    if pid_s:
        if not (pid_s.isascii() and pid_s.isdigit() and int(pid_s) > 0):
            return None
        meta['panePid'] = int(pid_s)
    else:
        meta['panePid'] = None
    meta['owner'] = parts[11] or None
    meta['command'] = parts[12] or None
    return meta


def _is_image_attachment(path):
    return os.path.splitext(path)[1].lower() in TERM_CHAT_IMAGE_EXTS


def _has_image_attachment(attachments):
    return any(_is_image_attachment(p) for p in attachments)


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


def _parse_reply_choices_and_text(raw_choices, raw_text):
    if not isinstance(raw_choices, list) or len(raw_choices) > TERM_CHAT_PROMPT_CHOICES_MAX:
        return None
    choices = []
    seen = set()
    for cid in raw_choices:
        if not (isinstance(cid, str) and TERM_CHAT_CHOICE_ID_RE.fullmatch(cid)) or cid in seen:
            return None
        seen.add(cid)
        choices.append(cid)
    if not isinstance(raw_text, str):
        return None
    if raw_text and (len(raw_text.encode('utf-8')) > TERM_CHAT_PROMPT_TEXT_MAX_BYTES or _UNSAFE_TEXT_RE.search(raw_text)):
        return None
    return choices, raw_text.strip()


def _parse_reply_body(body):
    """Strict semantic allowlist parser for POST /api/terms/<id>/chat/reply (rejects raw keys)."""
    if not isinstance(body, dict):
        return None
    if not (set(body) <= {'promptId', 'rev', 'action', 'choices', 'text', 'answers', 'paneId'}):
        return None
    prompt_id = body.get('promptId')
    rev = body.get('rev')
    action = body.get('action')
    if not (isinstance(prompt_id, str) and TERM_CHAT_PROMPT_ID_RE.fullmatch(prompt_id)):
        return None
    if type(rev) is not int or rev < 1:
        return None
    if not (isinstance(action, str) and action in TERM_CHAT_PROMPT_ACTIONS):
        return None
    has_answers = 'answers' in body
    if has_answers and ('choices' in body or 'text' in body):
        return None
    answers = None
    choices = []
    text = ''
    if has_answers:
        raw_answers = body.get('answers')
        if not isinstance(raw_answers, list) or not (1 <= len(raw_answers) <= TERM_CHAT_PROMPT_QUESTIONS_MAX):
            return None
        answers = []
        for item in raw_answers:
            if not isinstance(item, dict) or not (set(item) <= {'choices', 'text'}):
                return None
            parsed_item = _parse_reply_choices_and_text(item.get('choices', []), item.get('text', ''))
            if parsed_item is None:
                return None
            ic, it = parsed_item
            answers.append({'choices': ic, 'text': it})
    else:
        parsed_ct = _parse_reply_choices_and_text(body.get('choices', []), body.get('text', ''))
        if parsed_ct is None:
            return None
        choices, text = parsed_ct
    pane_id = body.get('paneId')
    if pane_id is not None and not (isinstance(pane_id, str) and TERM_PANE_ID_RE.fullmatch(pane_id)):
        return None
    return {
        'promptId': prompt_id,
        'rev': rev,
        'action': action,
        'choices': choices,
        'text': text,
        'answers': answers,
        'paneId': pane_id,
    }


def _key_spec_argv(pane_id, spec):
    kind, val = spec
    if kind == 'named':
        return ['send-keys', '-t', pane_id, val]
    return ['send-keys', '-t', pane_id, '-l', '--', _tmux_escape_arg(val)]


def _session_cli(meta):
    fcli = meta.get('foremanCli')
    if fcli in TERM_CLI_BINARY:
        return fcli
    cli = meta.get('cli')
    return cli if cli in TERM_CLI_BINARY else None


def _pane_cli_ready(meta, procs_fn):
    """When tmux reports a shell command, verify the session's CLI is running in the pane's foreground group."""
    if not _SHELL_COMMAND.fullmatch(meta.get('command') or ''):
        return True
    pane_pid = meta.get('panePid')
    cli = _session_cli(meta)
    if type(pane_pid) is not int or pane_pid <= 0 or cli is None:
        return False
    ps_out = procs_fn()
    try:
        return pane_has_foreground_cli(pane_pid, cli, ps_out)
    except ValueError as exc:
        import dashboard_server_term_grants as _term_grants
        raise _term_grants._term_refuse(f'could not parse pane process list: {exc}', 502, 'process-check-failed') from None


def _validate_target_pane(meta, actor, *, expected_pane_id=None, procs_fn):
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
    if expected_pane_id is not None and meta['paneId'] != expected_pane_id:
        raise refuse(f'target pane changed (expected {expected_pane_id}, found {meta["paneId"]})', 409, 'pane-changed')
    if not _term_upload._term_upload_allowed(meta.get('owner'), actor, _base.LOCAL):
        raise refuse('terminal session belongs to another user', 403, 'not-owner')
    if not _pane_cli_ready(meta, procs_fn):
        raise refuse(TERM_CHAT_CLI_NOT_RUNNING_MSG, 409, 'chat-unsupported')
    return source


def _recheck_before_enter(inspect_fn, actor, orig_pane, orig_agent, orig_source, *, procs_fn):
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
    import dashboard_server_term_upload as _term_upload
    if not _term_upload._term_upload_allowed(meta.get('owner'), actor, _base.LOCAL):
        return 'not-owner'
    if _resolve_chat_source(meta) != orig_source or not _pane_cli_ready(meta, procs_fn):
        return 'chat-unsupported'
    return None


def _compose_payload(text, attachments):
    parts = []
    if text:
        parts.append(text)
    parts.extend(attachments)
    return '\n'.join(parts)


def _compose_pastes(text, attachments):
    """Split image paths into standalone pastes with a trailing space (matching Term), before text/files."""
    images = [p for p in attachments if _is_image_attachment(p)]
    files = [p for p in attachments if not _is_image_attachment(p)]
    pastes = [f'{path} ' for path in images]
    body = _compose_payload(text, files)
    if body:
        pastes.append(body)
    return pastes


def _wait_for_screen_change(capture_fn, target_pane, baseline, cancel_ev,
                            *, timeout=TERM_CHAT_PASTE_WAIT_MAX,
                            interval=TERM_CHAT_PASTE_POLL_INTERVAL,
                            match_fn=None):
    """Wait until capture_fn output differs from baseline (and satisfies match_fn if given),
    timeout expires, or cancel_ev is set."""
    if baseline is None:
        return cancel_ev.is_set(), None
    deadline = time.monotonic() + timeout
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return cancel_ev.is_set(), baseline
        if cancel_ev.wait(timeout=min(interval, remaining)):
            return True, baseline
        current = capture_fn(target_pane)
        if current is None:
            return cancel_ev.is_set(), None
        if current != baseline and (match_fn is None or match_fn(current)):
            return cancel_ev.is_set(), current


def _is_send_cancelled(state, my_gen, cancel_ev):
    with state.meta_lock:
        return state.gen != my_gen or cancel_ev.is_set()


def _stopped_result(session_id, target_pane, source, buf_name, delay_ms):
    return {
        'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
        'buffer': buf_name, 'enterDelayMs': delay_ms,
        'submitted': False, 'cancelled': True, 'reason': 'stopped',
    }


def _new_buffer_name():
    return f'conveyor-chat-{secrets.token_hex(8)}'


def _chat_send_with(session_id, actor, *, text='', attachments=(), pane_id=None,
                    inspect_fn, procs_fn, capture_fn, paste_fn, send_keys_fn):
    """Serialize send on session lock: paste each image alone with a trailing space, wait for screen
    change up to 1 s between pastes, paste text/non-images, wait settle delay, re-verify, Enter."""
    delay = TERM_CHAT_ENTER_DELAY_IMAGE if _has_image_attachment(attachments) else TERM_CHAT_ENTER_DELAY_TEXT
    delay_ms = round(delay * 1000)
    pastes = _compose_pastes(text, attachments)
    state = _session_chat_state(session_id)
    with state.lock:
        meta = inspect_fn()
        source = _validate_target_pane(meta, actor, expected_pane_id=pane_id, procs_fn=procs_fn)
        target_pane = meta['paneId']
        orig_agent = meta.get('agentSessionId')
        buf_name = None
        with state.meta_lock:
            state.gen += 1
            my_gen = state.gen
            cancel_ev = threading.Event()
            state.cancel_event = cancel_ev
            state.pending_enter += 1
        try:
            screen = capture_fn(target_pane) if len(pastes) > 1 else None
            for idx, part in enumerate(pastes):
                buf_name = _new_buffer_name()
                paste_fn(target_pane, buf_name, part)
                if idx + 1 < len(pastes):
                    cancelled, screen = _wait_for_screen_change(capture_fn, target_pane, screen, cancel_ev)
                    if cancelled or _is_send_cancelled(state, my_gen, cancel_ev):
                        return _stopped_result(session_id, target_pane, source, buf_name, delay_ms)
            if cancel_ev.wait(timeout=delay) or _is_send_cancelled(state, my_gen, cancel_ev):
                return _stopped_result(session_id, target_pane, source, buf_name, delay_ms)
            abort_reason = _recheck_before_enter(inspect_fn, actor, target_pane, orig_agent, source, procs_fn=procs_fn)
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


def _chat_stop_with(session_id, actor, *, pane_id=None, inspect_fn, procs_fn, send_keys_fn):
    """Validate pane and ownership before cancelling pending Enter, then send single Escape (CLI) or C-c (Foreman)."""
    state = _session_chat_state(session_id)
    acquired = state.lock.acquire(blocking=False)
    cancelled = False
    if not acquired:
        pre_meta = inspect_fn()
        _validate_target_pane(pre_meta, actor, expected_pane_id=pane_id, procs_fn=procs_fn)
        cancelled = _cancel_pending_enter(state)
        state.lock.acquire()
    try:
        meta = inspect_fn()
        source = _validate_target_pane(meta, actor, expected_pane_id=pane_id, procs_fn=procs_fn)
        target_pane = meta['paneId']
        key = 'C-c' if source == 'foreman' else 'Escape'
        send_keys_fn(target_pane, [('named', key)])
        return {
            'ok': True, 'sessionId': session_id, 'paneId': target_pane,
            'source': source, 'key': key, 'cancelledPendingEnter': cancelled,
        }
    finally:
        state.lock.release()


def _chat_reply_with(session_id, actor, *, prompt_id, rev, action, choices=(), text='',
                     answers=None, pane_id=None, inspect_prompt_fn, procs_fn, send_keys_fn,
                     consume_fn=None, capture_fn=None, send_step_fn=None):
    """Under the per-session lock, verify pane, ownership, unconsumed status, promptId/rev,
    map semantic answer to verified CLI keystrokes, deliver (verifying screens between multi-question
    steps), and consume the prompt."""
    import dashboard_server_term_grants as _term_grants
    refuse = _term_grants._term_refuse
    state = _session_chat_state(session_id)
    with state.lock:
        meta, prompt_meta, screen, now_ts = inspect_prompt_fn()
        source = _validate_target_pane(meta, actor, expected_pane_id=pane_id, procs_fn=procs_fn)
        target_pane = meta['paneId']
        if is_prompt_consumed(session_id, target_pane, prompt_id, rev):
            raise refuse('prompt was already answered', 409, 'prompt-consumed')
        active = resolve_active_prompt(
            prompt_meta, {'cli': source, 'kind': meta.get('kind') or ''}, screen=screen, now=now_ts,
        )
        if active is None or active['id'] != prompt_id or active['rev'] != rev:
            raise refuse('prompt changed or is no longer active', 409, 'prompt-stale')
        try:
            steps = plan_prompt_steps(active, action=action, choices=choices, text=text, answers=answers)
        except PromptReplyError as exc:
            raise refuse(str(exc), exc.status, exc.reason) from None
        key_labels = []
        if len(steps) == 1:
            specs, _ = steps[0]
            if send_step_fn is not None:
                send_step_fn(target_pane, specs, True)
            else:
                send_keys_fn(target_pane, specs)
            key_labels.extend(v for _, v in specs)
        else:
            if capture_fn is None:
                raise refuse('could not verify terminal screen between questions; answer in terminal',
                             409, 'screen-mismatch')
            baseline = capture_fn(target_pane)
            if baseline is None:
                raise refuse('could not capture terminal screen before sending answers; answer in terminal',
                             409, 'screen-mismatch')
            cancel_ev = threading.Event()
            for idx, (specs, expect) in enumerate(steps):
                if expect is not None:
                    label, match_fn = expect
                    _, current = _wait_for_screen_change(
                        capture_fn, target_pane, baseline, cancel_ev, match_fn=match_fn,
                    )
                    if current is None or current == baseline or (match_fn is not None and not match_fn(current)):
                        raise refuse(
                            f'expected screen "{label}" did not appear; stopped sending keys. Answer in Terminal.',
                            409, 'screen-mismatch',
                        )
                    baseline = current
                is_last = idx + 1 == len(steps)
                if send_step_fn is not None:
                    send_step_fn(target_pane, specs, is_last)
                else:
                    send_keys_fn(target_pane, specs)
                key_labels.extend(v for _, v in specs)
        _mark_prompt_consumed(state, target_pane, prompt_id, rev)
        if consume_fn is not None:
            consume_fn(target_pane, prompt_id, rev)
        return {
            'ok': True, 'sessionId': session_id, 'paneId': target_pane,
            'source': source, 'promptId': prompt_id, 'rev': rev,
            'action': action, 'consumed': True, 'keys': key_labels,
        }


def _local_ops(session_id):
    import dashboard_server_term as _term

    def _inspect():
        run = _term.term_tmux_run('display-message', '-p', '-t', f'={session_id}:', TERM_CHAT_MUTATE_PANE_FMT)
        _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
        return _parse_mutate_pane_meta(run.stdout)

    def _inspect_prompt():
        run = _term.term_tmux_run(
            'display-message', '-p', '-t', f'={session_id}:', TERM_CHAT_MUTATE_PANE_FMT,
            ';', 'display-message', '-p', '-t', f'={session_id}:', TERM_CHAT_PROMPT_META_FMT,
        )
        _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
        lines = (run.stdout or '').splitlines()
        meta = _parse_mutate_pane_meta(lines[0] if lines else '')
        prompt_meta = parse_prompt_meta(lines[1] if len(lines) > 1 else '')
        now_ts = time.time()
        screen = None
        if meta and meta.get('paneId') and needs_prompt_screen(prompt_meta, meta, now_ts):
            cap = _term.term_tmux_run('capture-pane', '-p', '-J', '-t', meta['paneId'])
            if cap.returncode == 0:
                screen = cap.stdout
        return meta, prompt_meta, screen, now_ts

    def _capture(target_pane):
        cap = _term.term_tmux_run('capture-pane', '-p', '-J', '-t', target_pane)
        if cap.returncode != 0:
            return None
        return cap.stdout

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

    def _consume_prompt(target_pane, prompt_id, rev):
        try:
            cur = _term.term_tmux_run('show-option', '-p', '-t', target_pane, '-qv', '@conveyor_agent_prompt')
            if cur.returncode != 0:
                return
            raw = (cur.stdout or '').strip()
            if not raw:
                return
            obj = json.loads(raw)
            if isinstance(obj, dict) and obj.get('id') == prompt_id and obj.get('rev') == rev:
                _term.term_tmux_run('set-option', '-p', '-u', '-t', target_pane, '@conveyor_agent_prompt')
        except (_auth.Refused, ValueError):
            # Keys were already delivered and the in-memory consumed set prevents duplicate replies.
            return

    def _procs():
        import dashboard_server_term_grants as _term_grants
        try:
            run = subprocess.run(
                TERM_PANE_PS_ARGV,
                env={**os.environ, 'LC_ALL': 'C'},
                capture_output=True, text=True, timeout=5, check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise _term_grants._term_refuse(
                f'could not inspect pane processes: {exc}', 502, 'process-check-failed',
            ) from None
        if run.returncode != 0:
            detail = (run.stderr or '').strip()
            msg = f'could not inspect pane processes: {detail}' if detail else 'could not inspect pane processes'
            raise _term_grants._term_refuse(msg, 502, 'process-check-failed')
        return run.stdout

    return _inspect, _inspect_prompt, _procs, _capture, _paste, _send_keys, _consume_prompt


def term_chat_send(session_id, actor, *, text='', attachments=(), pane_id=None):
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_send(session_id, actor, text=text, attachments=attachments, pane_id=pane_id)
    inspect_fn, _, procs_fn, capture_fn, paste_fn, send_keys_fn, _ = _local_ops(session_id)
    return _chat_send_with(
        session_id, actor, text=text, attachments=attachments, pane_id=pane_id,
        inspect_fn=inspect_fn, procs_fn=procs_fn, capture_fn=capture_fn, paste_fn=paste_fn, send_keys_fn=send_keys_fn,
    )


def term_chat_stop(session_id, actor, *, pane_id=None):
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_stop(session_id, actor, pane_id=pane_id)
    inspect_fn, _, procs_fn, _, _, send_keys_fn, _ = _local_ops(session_id)
    return _chat_stop_with(
        session_id, actor, pane_id=pane_id, inspect_fn=inspect_fn, procs_fn=procs_fn, send_keys_fn=send_keys_fn,
    )


def term_chat_reply(session_id, actor, *, prompt_id, rev, action, choices=(), text='',
                    answers=None, pane_id=None):
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_reply(
            session_id, actor, prompt_id=prompt_id, rev=rev, action=action,
            choices=choices, text=text, answers=answers, pane_id=pane_id,
        )
    _, inspect_prompt_fn, procs_fn, capture_fn, _, send_keys_fn, consume_fn = _local_ops(session_id)
    return _chat_reply_with(
        session_id, actor, prompt_id=prompt_id, rev=rev, action=action,
        choices=choices, text=text, answers=answers, pane_id=pane_id,
        inspect_prompt_fn=inspect_prompt_fn, procs_fn=procs_fn,
        send_keys_fn=send_keys_fn, consume_fn=consume_fn, capture_fn=capture_fn,
    )


def _prompt_of(session_id):
    """(paneId, active prompt or None) of a local or build-host session."""
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        import dashboard_server_term_host_chat as _host_chat
        inspect_fn = _host_chat._term_host_chat_ops(session_id)[2]
    else:
        inspect_fn = _local_ops(session_id)[1]
    meta, prompt_meta, screen, now_ts = inspect_fn()
    if meta is None:
        return None, None
    return meta['paneId'], resolve_active_prompt(
        prompt_meta, {'cli': _resolve_chat_source(meta) or '', 'kind': meta.get('kind') or ''}, screen=screen, now=now_ts)


def _question_lists(projects):
    """(host, argv, env) of each command that lists the questions of the projects' blocked cards, one JSON array a line:
    from each ledger a record names, a file of this machine, and from the one in each checkout, where the engine keeps
    them (foremanrow(), lib/foremanfirst.sh). The checkouts are on the Conveyor host, so the command looks for their
    ledgers there; a checkout with none has asked nothing. host is None for a command that runs here."""
    import dashboard_server_control as _control
    import dashboard_server_ssh as _ssh
    q = shlex.quote
    records = {r['repo'] for r in _control.host_file()['records'] if 'ledger' in r}
    named = {_control.record_ledger(repo) for repo in projects if repo in records}
    for ledger in named:
        yield None, ['bash', os.path.join(_base.HERE, 'decision.sh'), 'list', '--all'], dict(os.environ, CONVEYOR_LEDGER=ledger)
    host, target, engine, mains = _control.conveyor_host()
    own = {os.path.join(mains[repo], '.claude', 'metrics', 'decisions.jsonl') for repo in projects}
    if target is None:
        own -= named
    if own:
        # [ -e ] is also false for a file in a folder this user cannot search, so a ledger is absent only when the nearest
        # parent that is there can be searched.
        script = f'''{_base.portable_path(engine)}for f in {" ".join(map(q, sorted(own)))}; do
  p=$f; until [ -e "$p" ] || [ -L "$p" ]; do p=$(dirname "$p") || exit 1; done
  if [ "$p" = "$f" ]; then
    CONVEYOR_MAIN={q(engine)} CONVEYOR_LEDGER=$f bash {q(engine + "/.claude/scripts/decision.sh")} list --all || exit 1
  elif [ ! -d "$p" ] || [ ! -x "$p" ]; then echo "cannot look in $p for the decision ledger" >&2; exit 1; fi
done'''
        yield host if target else None, _ssh.host_argv(target, script), None


def _another_asked(projects, decision_id, body):
    """Whether another blocked card of the projects has ever asked that question. An ended or reworded question counts:
    its old picker can still be open. ValueError when a ledger cannot be read or its host does not answer."""
    import dashboard_server_control as _control
    for host, argv, env in _question_lists(projects):
        at = f' on {host}' if host else ''
        try:
            run = _control.run_script(argv, 15, env)
        except subprocess.TimeoutExpired:
            raise ValueError(f'decision.sh did not list the questions{at} in 15 s') from None
        if host and run.returncode == 255:
            raise ValueError(f'{host} did not answer, so the questions of its other cards are not known')
        if run.returncode != 0:
            raise ValueError((run.stderr.strip().splitlines() or [f'decision.sh could not list the questions{at}'])[0])
        # Not splitlines(): a question can hold a line separator such as U+2028, which jq leaves as it is.
        if any(row['id'].startswith('blocked-') and row['id'] != decision_id
               and _sanitize_agent_text(row['question'], max_bytes=800, keep_newlines=True) == body
               for line in run.stdout.split('\n') if line for row in json.loads(line)):
            return True
    return False


def _asks_decision(active, decision_id, projects):
    """Whether a picker is the blocked card's own: two cards can ask in the same words. A terminal Foreman's names the
    decision in its prompt id (pylib/foreman/picker.py). A Claude one names it only by the card's id in its question,
    which can be a related card's question: so no other card may have asked in that text, now or before."""
    if active['id'].startswith('pick:'):
        return active['id'] == f'pick:{decision_id}'
    named = {f'blocked-{card}' for card in _base.BELTCARD.findall(active['body'])}
    return decision_id in named and not _another_asked(projects, decision_id, active['body'])


def term_chat_answer_question(actor, repo, decision_id, question, answer):
    """Answer the open picker of each waiting session that asks this blocked card's question, as chat/reply does: with the
    option of that label, else as the owner's own words. Only a session of the project repo or of its Foreman group counts:
    two projects can give one card id. Returns (replies, errors); any other session is left alone."""
    import dashboard_server_term as _term
    import dashboard_server_term_foreman as _term_foreman
    import dashboard_server_term_host as _term_host
    try:
        projects = _term_foreman._term_group_for_repo(_term_foreman._term_host_meta(), repo)
    except ValueError as e:
        return [], [str(e)]
    host_sessions, host_error = _term_host.term_host_status_sessions()
    done, errors = [], [host_error] if host_error else []
    body = _sanitize_agent_text(question, max_bytes=800, keep_newlines=True)
    for session in _term.term_list_sessions() + host_sessions:
        if (session.get('repo') not in projects or session.get('dead') or session.get('agentState') != 'waiting'
                or not session.get('chatSupported')):
            continue
        try:
            pane_id, active = _prompt_of(session['id'])
            if active is None or active['kind'] == 'permission' or 'questions' in active or active['body'] != body:
                continue
            if not _asks_decision(active, decision_id, projects):
                continue
            picks = [c['id'] for c in active['choices'] if c['label'].removesuffix('(Recommended)').rstrip() == answer]
            reply = _parse_reply_body({
                'promptId': active['id'], 'rev': active['rev'], 'action': 'submit', 'paneId': pane_id,
                **({'choices': picks} if len(picks) == 1 else {'text': answer}),
            })
            if reply is None:
                errors.append('the answer does not fit the picker')
                continue
            done.append(term_chat_reply(
                session['id'], actor, prompt_id=reply['promptId'], rev=reply['rev'], action=reply['action'],
                choices=reply['choices'], text=reply['text'], pane_id=reply['paneId'],
            ))
        except (_auth.Refused, ValueError) as e:
            errors.append(str(e))
    return done, errors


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
            prompt_id=parsed['promptId'], rev=parsed['rev'], action=parsed['action'],
            choices=parsed['choices'], text=parsed['text'], answers=parsed['answers'], pane_id=parsed['paneId'],
        )
    except _auth.Refused as e:
        handler._term_audit('term-chat-reply', user, grant['user'], result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e), sessionId=session_id)
        return handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
    handler._term_audit('term-chat-reply', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, paneId=res['paneId'], promptId=parsed['promptId'],
                        rev=parsed['rev'], replyAction=parsed['action'], keys=len(res['keys']))
    return handler.json_reply(200, res, {'Cache-Control': 'no-store'})
