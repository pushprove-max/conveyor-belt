# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: transactional tmux send, stop, and reply transport
# (POST /api/terms/<id>/chat/{send,stop,reply}) with per-session serialization, unique stdin-loaded
# named buffers, bracketed paste, delayed Enter cancellation, and live pane/owner revalidation. After Enter, send reads
# the CLI's input box (dashboard_term_chat_box.py) and sends Enter again while the message's text is still in it.
import contextlib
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
import dashboard_term_chat_box as _box
from dashboard_server_term_chat_codex import codex_needs_focus
from dashboard_server_term_chat_norm import (
    TERM_CHAT_PANE_FMT,
    _parse_pane_meta,
    _resolve_chat_source,
)
from dashboard_server_term_chat_paste import (
    _compose_pastes,
    _has_image_attachment,
    _is_image_attachment,
)
from dashboard_server_term_prompt import (
    TERM_CHAT_PROMPT_META_FMT,
    TERM_PANE_ID_RE,
    PromptReplyError,
    _parse_reply_body,
    claude_editing,
    claude_question_page,
    codex_question_prompt,
    needs_prompt_screen,
    parse_prompt_meta,
    plan_prompt_steps,
    prompt_asks,
    resolve_active_prompt,
)
from dashboard_term_state import (
    _SHELL_COMMAND,
    TERM_CLI_BINARY,
    TERM_PANE_PS_ARGV,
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
TERM_CHAT_ENTER_WAIT_MAX = 2.0  # seconds for the text to leave the input box after an Enter
TERM_CHAT_ENTER_RETRIES = 2
TERM_CHAT_MUTATE_PANE_FMT = TERM_CHAT_PANE_FMT + '\t#{@conveyor_owner}\t#{pane_current_command}\t#{pane_pid}'
TERM_CHAT_CLI_NOT_RUNNING_MSG = 'The CLI of this session is not running. Open Term, or start a new session.'
TERM_CHAT_BUF_RE = re.compile(r'^conveyor-chat-[0-9a-f]{16}$')


class _SessionChatState:
    def __init__(self):
        self.lock = threading.Lock()
        self.meta_lock = threading.Lock()
        self.enter_lock = threading.Lock()  # held while an allowed Enter goes out; taken before meta_lock
        self.gen = 0
        self.pending_enter = 0
        self.cancel_event = threading.Event()
        self.consumed_prompts = deque(maxlen=TERM_CHAT_MAX_CONSUMED_PROMPTS)
        self.partial_codex = {}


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


def attach_chat_prompt(session_id, page, prompt):
    call = page.pop('codexQuestion', None)
    if call and not prompt:
        prompt = codex_question_prompt(call)
    if prompt and is_prompt_consumed(session_id, page.get('paneId'), prompt['id'], prompt['rev']):
        prompt = None
    page['prompt'] = prompt


def _mark_prompt_consumed(state, pane_id, prompt_id, rev):
    with state.meta_lock:
        key = (pane_id, prompt_id, rev)
        if key not in state.consumed_prompts:
            state.consumed_prompts.append(key)


def _cancel_pending_enter(state):
    """Cancel the send that runs now, after an Enter that is already allowed went out. Returns False when none runs."""
    with state.enter_lock, state.meta_lock:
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


def _valid_attachment_path(path):
    if not isinstance(path, str) or not path or len(path) > TERM_CHAT_MAX_PATH_LEN:
        return False
    if not path.startswith('/'):
        return False
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in path):
        return False
    return '..' not in path.split('/')


def _parse_send_body(body):
    if not isinstance(body, dict) or not (set(body) <= {'text', 'attachments', 'paneId', 'boxId'}):
        return None
    box_id = body.get('boxId', '')
    # Send again names the box and the pane that the first send reported: Enter goes to no other.
    if 'boxId' in body and not (isinstance(box_id, str) and _box.BOX_ID_RE.fullmatch(box_id) and body.get('paneId')):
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
    return {'text': text, 'attachments': list(attachments), 'paneId': pane_id, 'boxId': box_id}


def _parse_stop_body(body):
    if not isinstance(body, dict) or not (set(body) <= {'paneId'}):
        return None
    pane_id = body.get('paneId')
    if pane_id is not None and not (isinstance(pane_id, str) and TERM_PANE_ID_RE.fullmatch(pane_id)):
        return None
    return {'paneId': pane_id}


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


@contextlib.contextmanager
def _enter_slot(state, cancelled):
    """Gives a function that says if one Enter may go out. From that answer to the end of the block a Stop cannot cancel:
    no cancel can reach an Enter that is on its way to a build host."""
    claimed = []

    def claim():
        state.enter_lock.acquire()
        claimed.append(True)
        return not cancelled()
    try:
        yield claim
    finally:
        if claimed:
            state.enter_lock.release()


def _check_error(error):
    """The result field that names a failed read of the input box."""
    return {'checkError': error} if error else {}


def _ended_result(session_id, target_pane, source, buf_name, delay_ms, unread, reason='stopped'):
    return {
        'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
        'buffer': buf_name, 'enterDelayMs': delay_ms,
        'submitted': False, 'cancelled': True, 'reason': reason, **_check_error(unread),
    }


def _new_buffer_name():
    return f'conveyor-chat-{secrets.token_hex(8)}'


def _wait_box(look, cancel_ev, seen):
    """Read the input box until the text left it, TERM_CHAT_ENTER_WAIT_MAX passed, or cancel_ev is set. With no box before
    Enter and none after it, one read is enough. Returns (last read, whether the text was ever seen in the box, whether
    a later read was cut short, so that the last one can be out of date)."""
    remaining = TERM_CHAT_ENTER_WAIT_MAX
    deadline = time.monotonic() + remaining
    last, stale = None, False
    while last is None or remaining > 0:
        read = look(timeout=remaining)
        remaining = deadline - time.monotonic()
        # A later read that fails at the deadline was cut short by it, so the read before it is the last one.
        stale = last is not None and remaining <= 0 and bool(read[2])
        if not stale:
            last = read
        seen = seen or last[0] == 'held'
        if (last[0] == ('gone' if seen else 'none') or remaining <= 0
                or cancel_ev.wait(timeout=min(TERM_CHAT_PASTE_POLL_INTERVAL, remaining))):
            break
        remaining = deadline - time.monotonic()
    return last, seen, stale


def _settle_enter(look, may_enter, cancelled, cancel_ev, *, box, unread=''):
    """Confirm that the CLI took a message, and send Enter again while its text is still in the input box.
    box: its state before the Enter that just went out, or None when none did (Send again). unread: the error of the read
    before the paste. Returns the result fields. An error is named in `checkError`, never raised: the owner would paste a
    send that looks failed again."""
    enters, entered = (TERM_CHAT_ENTER_RETRIES, True) if box else (TERM_CHAT_ENTER_RETRIES + 1, False)
    seen, stale = box == 'held', False
    while True:
        if entered:
            (box, box_id, error), seen, stale = _wait_box(look, cancel_ev, seen)
        else:
            box, box_id, error = look(timeout=TERM_CHAT_ENTER_WAIT_MAX)
        if box != 'held' or enters == 0 or cancelled():
            break
        try:
            allowed, reason = may_enter()
        except _auth.Refused as exc:
            error = str(exc)
            break
        if reason is not None:
            return {'submitted': False, 'cancelled': True, 'reason': reason, **_check_error(error or unread)}
        if not allowed or cancelled():
            break
        box, box_id, error = look(press=True)
        if box != 'held':
            break
        enters, entered, seen = enters - 1, True, True
    if stale and box == 'held':
        # The CLI can have taken the text since that read, so the answer needs one more.
        box, box_id, read_error = look(timeout=TERM_CHAT_ENTER_WAIT_MAX)
        error = error or read_error
    failed = _check_error(error or unread)
    if box in ('held', 'unsure'):
        if box == 'unsure':
            failed['unsure'] = True  # Chat asks the owner to check the line breaks before the next Send again
        return {'submitted': False, 'cancelled': False, 'reason': 'still-in-box', 'boxId': box_id, **failed}
    if box in ('none', 'menu') and not entered:
        return {'submitted': False, 'cancelled': False, 'reason': 'box-not-readable', **failed}
    # A box that never showed the text proves nothing: the CLI may not have drawn the paste yet.
    return {'submitted': True, 'cancelled': False, 'confirmed': box == 'gone' and seen and entered, **failed}


def _chat_send_with(session_id, actor, *, text='', attachments=(), pane_id=None, box_id='',
                    inspect_fn, inspect_prompt_fn, procs_fn, capture_fn, paste_fn, send_keys_fn, look_fn):
    """Serialize send on session lock: paste each image alone with a trailing space, wait for screen
    change up to 1 s between pastes, paste text/non-images, wait settle delay, re-verify, Enter, and check that the
    text left the input box. box_id: the input box as an earlier send left it, with the text in it. Only Enter is sent
    then, and only while the box still has that content."""
    delay = TERM_CHAT_ENTER_DELAY_IMAGE if _has_image_attachment(attachments) else TERM_CHAT_ENTER_DELAY_TEXT
    delay_ms = round(delay * 1000)
    pastes = _compose_pastes(text, attachments)
    want = _box.wanted(next(part for part in reversed(pastes) if part.strip()),
                       is_image=not text.strip() and all(map(_is_image_attachment, attachments)), box_id=box_id)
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

        def cancelled():
            return _is_send_cancelled(state, my_gen, cancel_ev)

        def look(press=False, timeout=None, want=want):
            # Stop can cancel the send while the box is read, so an Enter asks after the read.
            try:
                with _enter_slot(state, cancelled) as claim:
                    return look_fn(target_pane, source, want, claim if press else None, timeout)
            except _auth.Refused as exc:
                return 'none', '', str(exc)

        def may_enter():
            """(no prompt is open, the reason to end the send or None) before one more Enter."""
            seen = []

            def inspect():
                seen.extend(inspect_prompt_fn())
                return seen[0]
            reason = _recheck_before_enter(inspect, actor, target_pane, orig_agent, source, procs_fn=procs_fn)
            if reason is not None:
                return False, reason
            meta, prompt_meta, screen, now_ts = seen
            prompt = resolve_active_prompt(
                prompt_meta, {'cli': source, 'kind': meta.get('kind') or ''}, screen=screen, now=now_ts)
            return prompt is None or is_prompt_consumed(session_id, target_pane, prompt['id'], prompt['rev']), None

        try:
            if box_id:
                return {
                    'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
                    **_settle_enter(look, may_enter, cancelled, cancel_ev, box=None),
                }
            # After the paste, a line break at the end of the owner's text can look like a wrap. An image path ends in ' '.
            first = pastes[0] == want['text']
            before, join, unread = look(timeout=TERM_CHAT_ENTER_WAIT_MAX, want=None)
            if before == 'menu':
                import dashboard_server_term_grants as _term_grants
                raise _term_grants._term_refuse('Answer the question before sending a message.', 409, 'screen-mismatch')
            want['join'] = join if first else ' '
            unread = unread and f'could not read the input box before the paste: {unread}'
            screen = capture_fn(target_pane) if len(pastes) > 1 else None
            for idx, part in enumerate(pastes):
                buf_name = _new_buffer_name()
                paste_fn(target_pane, buf_name, part)
                if idx + 1 < len(pastes):
                    stopped, screen = _wait_for_screen_change(capture_fn, target_pane, screen, cancel_ev)
                    if stopped or cancelled():
                        return _ended_result(session_id, target_pane, source, buf_name, delay_ms, unread)
            if cancel_ev.wait(timeout=delay) or cancelled():
                return _ended_result(session_id, target_pane, source, buf_name, delay_ms, unread)
            box = look(timeout=TERM_CHAT_ENTER_WAIT_MAX)[0]
            abort_reason = _recheck_before_enter(inspect_fn, actor, target_pane, orig_agent, source, procs_fn=procs_fn)
            if abort_reason is not None:
                return _ended_result(session_id, target_pane, source, buf_name, delay_ms, unread, abort_reason)
            with _enter_slot(state, cancelled) as claim:
                if box == 'menu':
                    return _ended_result(session_id, target_pane, source, buf_name, delay_ms, unread, 'prompt-open')
                if not claim():
                    return _ended_result(session_id, target_pane, source, buf_name, delay_ms, unread)
                send_keys_fn(target_pane, [('named', 'Enter')])
            return {
                'ok': True, 'sessionId': session_id, 'paneId': target_pane, 'source': source,
                'buffer': buf_name, 'enterDelayMs': delay_ms,
                **_settle_enter(look, may_enter, cancelled, cancel_ev, box=box, unread=unread),
            }
        finally:
            with state.meta_lock:
                state.pending_enter -= 1


def _chat_stop_with(session_id, actor, *, pane_id=None, inspect_fn, procs_fn, send_keys_fn):
    """Validate pane and ownership before cancelling pending Enter, then send single Escape (CLI) or C-c (Foreman).
    An Enter that was allowed first goes out before the cancel, and that key then ends its turn."""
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
        key = (target_pane, prompt_id, rev)
        if key in state.partial_codex:
            raise refuse(state.partial_codex[key], 409, 'screen-mismatch')
        active = resolve_active_prompt(
            prompt_meta, meta, screen=screen, now=now_ts,
        )
        if not active and prompt_id.startswith('codex:q:') and _session_cli(meta) == 'codex':
            import dashboard_server_term_chat as chat
            page = chat.term_capture_chat(session_id, tail=True)
            if page.get('paneId') == target_pane:
                active = page['prompt']
        if active is None or active['id'] != prompt_id or active['rev'] != rev:
            raise refuse('The prompt changed or is no longer active. Answer in Terminal.', 409, 'prompt-stale')
        try:
            steps = plan_prompt_steps(active, action=action, choices=choices, text=text, answers=answers)
        except PromptReplyError as exc:
            raise refuse(str(exc), exc.status, exc.reason) from None
        key_labels = []
        menu = 'marked' in active
        codex = not menu and active['cli'] == 'codex' and active['kind'] == 'question'
        claude = active['cli'] == 'claude' and action == 'submit' and bool(active.get('questions'))
        baseline = screen if menu else None
        if not menu and (len(steps) > 1 or steps[0][1]):
            baseline = capture_fn(target_pane) if capture_fn else None
            if baseline is None:
                raise refuse('Could not read the terminal before sending answers.', 409, 'screen-mismatch')
        if claude:
            questions = active['questions']
            start = next((i for i, (_, (_, match)) in enumerate(steps) if match(baseline)), None)
            if start is None:
                raise refuse('Chat cannot tell where to continue. Answer in Terminal.', 409, 'screen-mismatch')
            steps = steps[start:]
            received = claude_question_page(questions, baseline)

        def send(specs, last):
            if send_step_fn is not None:
                send_step_fn(target_pane, specs, last)
            else:
                send_keys_fn(target_pane, specs)
            key_labels.extend(v for _, v in specs)

        def wait_for_step(match):
            # SSH command substitution drops trailing newlines. Check the first real
            # redraw of a startup menu so a different question stops the answer.
            def redrawn(screen):
                return screen.rstrip() != baseline.rstrip()

            return _wait_for_screen_change(
                capture_fn, target_pane, baseline, threading.Event(), match_fn=redrawn if menu else match,
                timeout=4 if claude else TERM_CHAT_PASTE_WAIT_MAX,
            )[1]

        sent = 0
        try:
            for idx, (specs, expect) in enumerate(steps):
                if expect is not None:
                    label, match = expect
                    current = baseline
                    if idx or not match(current):
                        if codex and not idx and codex_needs_focus(baseline):
                            send([('named', 'S-Left')], False)
                        current = wait_for_step(match)
                        if (claude and current == baseline and steps[idx - 1][0] == [('named', 'Enter')]
                                and claude_editing(baseline)):
                            # A timeout returns the old baseline. Check the live row before retrying Enter.
                            current = capture_fn(target_pane)
                            if current and claude_editing(current) and steps[idx - 1][1][1](current):
                                send([('named', 'Enter')], False)
                                baseline = current
                                current = wait_for_step(match)
                    if not current or (idx and current == baseline) or not match(current):
                        raise refuse(f'Expected "{label}" did not appear. Stopped sending keys. Answer in Terminal.',
                                     409, 'screen-mismatch')
                    baseline = current
                    if claude:
                        received = claude_question_page(questions, current)
                send(specs, idx + 1 == len(steps))
                if codex and specs[-1] == ('named', 'Enter'):
                    sent += 1
        except _auth.Refused as exc:
            if not ((claude and received) or (codex and sent)):
                raise
            if claude:
                numbers = [str(i + 1) for i in range(received)]
                label = 'answer 1' if received == 1 else 'answers ' + ', '.join(numbers[:-1]) + ' and ' + numbers[-1]
                message = f'Claude has your {label}. Press Submit answer to send the rest. {exc}'
            else:
                numbers = ', '.join(str(i + 1) for i in range(sent))
                noun = 'answer' if sent == 1 else 'answers'
                message = f'Codex already received {noun} {numbers}. {exc}'
                state.partial_codex = {key: message}
            import dashboard_server_term as _term
            raise refuse(message, exc.code, _term._term_refusal_reason(exc)) from exc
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

    def _look(target_pane, cli, want, press, timeout):
        def run(*args):
            return _term.term_tmux_run(*args, timeout=timeout or _term.TERM_TMUX_TIMEOUT)
        return _box.look(run, target_pane, cli, want, press=press)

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

    return _inspect, _inspect_prompt, _procs, _capture, _paste, _send_keys, _consume_prompt, _look


def term_chat_send(session_id, actor, *, text='', attachments=(), pane_id=None, box_id=''):
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_send(
            session_id, actor, text=text, attachments=attachments, pane_id=pane_id, box_id=box_id)
    inspect_fn, inspect_prompt_fn, procs_fn, capture_fn, paste_fn, send_keys_fn, _, look_fn = _local_ops(session_id)
    return _chat_send_with(
        session_id, actor, text=text, attachments=attachments, pane_id=pane_id, box_id=box_id,
        inspect_fn=inspect_fn, inspect_prompt_fn=inspect_prompt_fn, procs_fn=procs_fn, capture_fn=capture_fn,
        paste_fn=paste_fn, send_keys_fn=send_keys_fn, look_fn=look_fn,
    )


def term_chat_stop(session_id, actor, *, pane_id=None):
    import dashboard_server_term_host as _term_host
    if _term_host.term_is_remote_session_id(session_id):
        return _term_host.term_host_chat_stop(session_id, actor, pane_id=pane_id)
    inspect_fn, _, procs_fn, _, _, send_keys_fn, _, _ = _local_ops(session_id)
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
    _, inspect_prompt_fn, procs_fn, capture_fn, _, send_keys_fn, consume_fn, _ = _local_ops(session_id)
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


def _another_asked(projects, decision_id, active):
    """Whether another blocked card of the projects has ever asked that picker's question. An ended or reworded
    question counts: its old picker can still be open. ValueError when a ledger cannot be read or its host does not answer."""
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
               and prompt_asks(active, row['question'])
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
    return decision_id in named and not _another_asked(projects, decision_id, active)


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
    for session in _term.term_list_sessions() + host_sessions:
        if (session.get('repo') not in projects or session.get('dead') or session.get('agentState') != 'waiting'
                or not session.get('chatSupported')):
            continue
        try:
            pane_id, active = _prompt_of(session['id'])
            if (active is None or active['kind'] == 'permission' or 'questions' in active or 'marked' in active
                    or not prompt_asks(active, question)):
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
            box_id=parsed['boxId'],
        )
    except _auth.Refused as e:
        handler._term_audit('term-chat-send', user, grant['user'], result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e), sessionId=session_id)
        return handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
    handler._term_audit('term-chat-send', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, paneId=res['paneId'], submitted=res['submitted'],
                        cancelled=res['cancelled'], attachments=len(parsed['attachments']),
                        **{key: res[key] for key in ('confirmed', 'reason', 'checkError') if key in res})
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
