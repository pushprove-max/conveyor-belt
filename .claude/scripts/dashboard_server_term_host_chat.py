# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server_term_host.py: remote build-host Chat transcript capture,
# prompt inspection/consume, and transactional send/stop/reply over isolated SSH.
import json
import shlex
import threading
from concurrent.futures import Future

import dashboard_term_chat_box as _box
from dashboard_term_state import _AGENTS, TERM_PANE_PS_ARGV, TERM_QUIET_PANE_SEC

_OPENS_LOCK = threading.Lock()
_OPENS = {}  # (session id, tail) -> the Future of the Chat open that runs now

_PROMPT_NEED_SCR_PY = (
    'import sys,time;p=sys.argv[1].split("\\t");m=sys.argv[2].split("\\t");'
    'eff=(m[7] if len(m)>7 and m[7] else (m[3] if len(m)>3 else ""));'
    'kind=m[1] if len(m)>1 else "";'
    'st=p[0] if p else "";det=p[1] if len(p)>1 else "";cmd=p[4] if len(p)>4 else "";'
    f'start=not st and kind in {_AGENTS!r} and len(p)>3 and p[3].isdigit() and time.time()-int(p[3])>={TERM_QUIET_PANE_SEC};'
    'print("1" if (st=="waiting" and det=="permission") or '
    '((len(p)<7 or not p[6]) and (start or (st and eff=="codex") or '
    '(st=="working" and (cmd=="codex" or cmd.startswith("codex-"))))) else "0")'
)
_PROMPT_PACK_PY = (
    'import json,sys,time;'
    'm=sys.argv[2].split("\\t");'
    'raw=sys.stdin.read();'
    'cut=len(json.dumps(raw))>32000;'
    's="\\n".join([l.encode("utf-8")[:500].decode("utf-8","ignore") '
    'for l in raw.splitlines() if l.strip()][-12:]) if cut else raw or None;'
    'print(json.dumps({"pmeta":sys.argv[1],"screen":s,"cut":cut,"now":time.time(),'
    '"kind":m[1],"cli":m[7] or m[3]},separators=(",",":")))'
)
_CONSUME_GUARD_PY = (
    'import json,sys;'
    'raw=sys.stdin.read().strip();'
    'pid,rev=sys.argv[1],int(sys.argv[2]);'
    'obj=json.loads(raw) if raw else None;'
    'print("1" if isinstance(obj,dict) and obj.get("id")==pid and obj.get("rev")==rev else "0")'
)


def _unpack_prompt_info(prompt_raw, prompt_mod):
    import dashboard_server_term_grants as _term_grants
    refuse = _term_grants._term_refuse
    try:
        pinfo = json.loads(prompt_raw)
    except ValueError:
        raise refuse('invalid remote chat prompt response', 502, 'transcript-failed') from None
    if (not isinstance(pinfo, dict) or not isinstance(pinfo.get('pmeta'), str)
            or (pinfo.get('screen') is not None and not isinstance(pinfo.get('screen'), str))
            or ('cli' in pinfo and not isinstance(pinfo['cli'], str))
            or ('cut' in pinfo and not isinstance(pinfo['cut'], bool))
            or not isinstance(pinfo.get('kind'), str)
            or not isinstance(pinfo.get('now'), (int, float)) or isinstance(pinfo.get('now'), bool)):
        raise refuse('invalid remote chat prompt response', 502, 'transcript-failed')
    meta = prompt_mod.parse_prompt_meta(pinfo['pmeta'])
    if meta:
        meta['screenCut'] = pinfo.get('cut')
    return pinfo, meta


def _remote_prompt_capture_snippet(q_sock, q_target, prompt_fmt):
    return (
        f'tab=$(printf "\\t") && '
        f'pmeta=$("$t" -N -S {q_sock} display-message -p -t {q_target} {shlex.quote(prompt_fmt)}) && '
        f'pane_id=${{meta%%"$tab"*}} && scr="" && '
        f'need_scr=$(python3 -IS -c {shlex.quote(_PROMPT_NEED_SCR_PY)} "$pmeta" "$meta") && '
        f'if [ "$need_scr" = 1 ]; then '
        f'case $pane_id in %?*) case ${{pane_id#%}} in *[!0-9]*) ;; *) '
        f'scr=$("$t" -u -N -S {q_sock} capture-pane -p -J -t "$pane_id");; esac;; esac; fi'
    )


def term_host_capture_chat(session_id, *, cursor=None, tail=False, before=None):
    """Read normalized chat transcript and active pane prompt from a remote session in one isolated SSH call.

    An open (no cursor) that comes while the same open runs makes no call of its own: it gets that one's page or its
    error. So the build host does not search a Codex Foreman's rollout twice, however long the first takes."""
    if cursor is not None or before is not None:
        return _capture_chat(session_id, cursor=cursor, tail=tail, before=before)
    key = (session_id, bool(tail))
    with _OPENS_LOCK:
        read = _OPENS.get(key)
        mine = read is None
        if mine:
            read = _OPENS[key] = Future()
    if not mine:
        return read.result()
    try:
        page = _capture_chat(session_id, tail=tail)
        read.set_result(page)
        return page
    except BaseException as exc:
        read.set_exception(exc)
        raise
    finally:
        with _OPENS_LOCK:
            del _OPENS[key]


def _capture_chat(session_id, *, cursor=None, tail=False, before=None):
    import dashboard_server_term_chat as _term_chat
    import dashboard_server_term_chat_io as _io
    import dashboard_server_term_chat_norm as _term_chat_norm
    import dashboard_server_term_chat_tasks as _term_chat_tasks
    import dashboard_server_term_grants as _term_grants
    import dashboard_server_term_host as _host
    import dashboard_server_term_prompt as _prompt
    refuse = _term_grants._term_refuse
    raw_sid = _host.term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _host._term_require_remote_host()
    remote_sock = _host.term_host_socket_path(target)
    pane_fmt = _term_chat_norm.TERM_CHAT_PANE_FMT
    prompt_fmt = _prompt.TERM_CHAT_PROMPT_META_FMT
    import dashboard_server_base as _base
    foreman_roots = _term_chat._allowed_foreman_roots(remote=True)
    opts = {'sessionId': session_id, 'cursor': cursor, 'tail': bool(tail), 'foremanRoots': foreman_roots,
            'maxMediaBytes': _base.TERM_MEDIA_MAX_BYTES}
    if before is not None:
        opts['before'] = before
    known_running = _term_chat_norm.codex_running_entry(session_id)
    if known_running is not None:
        opts['codexRunning'] = known_running
    known_done = _term_chat_tasks.child_done_entry(session_id)
    opts_json = json.dumps(opts, separators=(',', ':'))
    q_sock = shlex.quote(remote_sock)
    q_target = shlex.quote('=' + raw_sid + ':')
    remote_cmd = (
        f'{_host._TERM_REMOTE_TMUX_RESOLVE} && '
        f'meta=$("$t" -N -S {q_sock} display-message -p -t {q_target} {shlex.quote(pane_fmt)}) && '
        f'{_remote_prompt_capture_snippet(q_sock, q_target, prompt_fmt)} && '
        f'info=$(printf "%s" "$scr" | python3 -IS -c {shlex.quote(_PROMPT_PACK_PY)} "$pmeta" "$meta") && '
        f'python3 -IS - "$meta" {shlex.quote(opts_json)} "$info" && '
        f'printf "\\n\\036\\n" && '
        f'printf "%s" "$info"'
    )
    script = _term_chat_norm.remote_script(max_media_bytes=_base.TERM_MEDIA_MAX_BYTES, child_done=known_done)
    argv = _host.term_ssh_argv(target, remote_cmd, tty=False)
    run = _host._term_run_isolated_ssh(argv, _host.TERM_SSH_TIMEOUT, 'remote conveyor-term chat', stdin=script)
    _host._term_host_check_rc(run, session_id, target, 'could not read remote chat transcript', cached_sock=remote_sock)
    chat_raw, sep, prompt_raw = run.stdout.partition(_prompt.TERM_CHAT_PROMPT_SEP)
    if not sep:
        raise refuse('invalid remote chat transcript response', 502, 'transcript-failed')
    chat_raw, has_done, done_raw = chat_raw.partition(_term_chat_tasks.CHILD_DONE_SEP)
    if len(chat_raw.encode('utf-8')) > _host.TERM_HISTORY_MAX_BYTES:
        raise refuse('remote chat response exceeded size limit', 502, 'transcript-failed')
    if len(prompt_raw.encode('utf-8')) > _prompt.TERM_CHAT_PROMPT_WIRE_MAX_BYTES:
        raise refuse('remote chat prompt exceeded size limit', 502, 'transcript-failed')
    child_done = None
    if has_done:
        if len(done_raw.encode('utf-8')) > _host.TERM_HISTORY_MAX_BYTES:
            raise refuse('remote chat response exceeded size limit', 502, 'transcript-failed')
        try:
            child_done = json.loads(done_raw)
        except ValueError:
            raise refuse('invalid remote chat transcript response', 502, 'transcript-failed') from None
        if _term_chat_tasks._valid_child_done_list(child_done) is None:
            raise refuse('invalid remote chat transcript response', 502, 'transcript-failed')
    try:
        data = json.loads(chat_raw)
    except ValueError:
        raise refuse('invalid remote chat transcript response', 502, 'transcript-failed') from None
    if not isinstance(data, dict):
        raise refuse('invalid remote chat transcript response', 502, 'transcript-failed')
    pinfo, pmeta = _unpack_prompt_info(prompt_raw, _prompt)
    active_prompt = _prompt.resolve_active_prompt(
        pmeta, {'cli': pinfo.get('cli') or data.get('source'), 'kind': pinfo['kind']},
        screen=pinfo.get('screen'), now=pinfo['now'],
    )
    if (data.get('error') == 'not-found' and data.get('paneId') and active_prompt and 'marked' in active_prompt):
        del data['error'], data['message']
        data = _term_chat_norm._cap_chat_response(data, [])
    if 'error' in data:
        err = data.get('error')
        msg = str(data.get('message') or 'could not read remote chat transcript')
        if err == 'not-found':
            reason = 'not-found' if msg == 'terminal session not found' else 'no-transcript'
            raise refuse(msg, 404, reason)
        if 'outside allowed roots' in msg or 'symlink' in msg or 'not a regular file' in msg:
            raise refuse(msg, 403, 'invalid-path')
        if msg == 'chat transcript is not supported for this session':
            raise refuse(msg, 400, 'chat-unsupported')
        raise refuse(msg, 400, 'bad-transcript')
    _term_chat_norm.remember_codex_running(session_id, data, opened=cursor is None and before is None)
    if child_done is not None:
        _term_chat_tasks.remember_child_done(session_id, child_done)
    _io.attach_chat_prompt(session_id, data, active_prompt)
    return data


def term_host_capture_chat_media(session_id, ref):
    """Read one transcript image referenced by ref from a remote build-host session in one isolated SSH call."""
    import base64
    import binascii

    import dashboard_server_base as _base
    import dashboard_server_term_chat_media as _media
    import dashboard_server_term_chat_norm as _term_chat_norm
    import dashboard_server_term_file as _term_file
    import dashboard_server_term_grants as _term_grants
    import dashboard_server_term_host as _host
    refuse = _term_grants._term_refuse
    raw_sid = _host.term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _host._term_require_remote_host()
    remote_sock = _host.term_host_socket_path(target)
    lim = _base.TERM_MEDIA_MAX_BYTES
    opts_json = json.dumps(
        {'action': 'media', 'sessionId': session_id, 'ref': ref, 'maxMediaBytes': lim},
        separators=(',', ':'),
    )
    q_sock = shlex.quote(remote_sock)
    q_target = shlex.quote('=' + raw_sid + ':')
    pane_fmt = _term_chat_norm.TERM_CHAT_PANE_FMT
    remote_cmd = (
        f'{_host._TERM_REMOTE_TMUX_RESOLVE} && '
        f'meta=$("$t" -N -S {q_sock} display-message -p -t {q_target} {shlex.quote(pane_fmt)}) && '
        f'python3 -IS - "$meta" {shlex.quote(opts_json)}'
    )
    script = _term_chat_norm.remote_script(max_media_bytes=lim)
    argv = _host.term_ssh_argv(target, remote_cmd, tty=False)
    run = _host._term_run_isolated_ssh(argv, _term_file.TERM_FILE_SSH_TIMEOUT, 'remote conveyor-term chat media', stdin=script)
    _host._term_host_check_rc(run, session_id, target, 'could not read remote chat media', cached_sock=remote_sock)
    out = run.stdout
    if '\n' not in out:
        raise refuse('unexpected remote media reply', 502, 'transcript-failed')
    head, rest = out.split('\n', 1)
    head = head.removesuffix('\r')
    if head.startswith('ERR '):
        parts = head.split(' ', 2)
        if len(parts) != 3 or not (parts[1].isascii() and parts[1].isdigit()) or not parts[2] or rest:
            raise refuse('unexpected remote media reply', 502, 'transcript-failed')
        code = int(parts[1])
        if code not in (400, 403, 404, 413, 500):
            raise refuse('unexpected remote media reply', 502, 'transcript-failed')
        msg = parts[2]
        file_size = None
        if code == 413 and '|' in msg:
            m_msg, m_sz = msg.rsplit('|', 1)
            if m_sz.isascii() and m_sz.isdigit():
                msg, file_size = m_msg, int(m_sz)
        reason = {403: 'invalid-path', 404: 'not-found', 413: 'file-too-large'}.get(code, 'transcript-failed')
        exc = refuse(msg, code, reason)
        if file_size is not None:
            exc.file_size = file_size
        raise exc
    if not head.startswith('OK '):
        raise refuse('unexpected remote media reply', 502, 'transcript-failed')
    try:
        meta = json.loads(head[3:])
    except ValueError:
        raise refuse('unexpected remote media reply', 502, 'transcript-failed') from None
    mime = meta.get('mime') if isinstance(meta, dict) else None
    if mime not in _media.TERM_CHAT_MEDIA_TYPES:
        raise refuse('unexpected remote media reply', 502, 'transcript-failed')
    try:
        data = base64.b64decode(''.join(rest.split()).encode('ascii'), validate=True)
    except (UnicodeEncodeError, binascii.Error, ValueError):
        raise refuse('unexpected remote media reply', 502, 'transcript-failed') from None
    if len(data) > lim:
        raise _term_file._term_file_too_large(len(data))
    return mime, data


def _term_host_chat_ops(session_id):
    import dashboard_server_term_chat_io as _io
    import dashboard_server_term_grants as _term_grants
    import dashboard_server_term_host as _host
    import dashboard_server_term_prompt as _prompt
    raw_sid = _host.term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise _term_grants._term_refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _host._term_require_remote_host()
    remote_sock = _host.term_host_socket_path(target)
    q_sock = shlex.quote(remote_sock)
    q_target = shlex.quote('=' + raw_sid + ':')

    def _inspect():
        run = _host.term_tmux_host_run(
            target, remote_sock,
            ['display-message', '-p', '-t', f'={raw_sid}:', _io.TERM_CHAT_MUTATE_PANE_FMT],
        )
        _host._term_host_check_rc(run, session_id, target, 'could not inspect remote terminal session',
                                  cached_sock=remote_sock)
        return _io._parse_mutate_pane_meta(run.stdout)

    def _inspect_prompt():
        pane_fmt = _io.TERM_CHAT_MUTATE_PANE_FMT
        prompt_fmt = _prompt.TERM_CHAT_PROMPT_META_FMT
        script = (
            f'{_host._TERM_REMOTE_TMUX_RESOLVE} && '
            f'meta=$("$t" -N -S {q_sock} display-message -p -t {q_target} {shlex.quote(pane_fmt)}) && '
            f'{_remote_prompt_capture_snippet(q_sock, q_target, prompt_fmt)} && '
            f'printf "%s" "$meta" && '
            f'printf "\\n\\036\\n" && '
            f'printf "%s" "$scr" | python3 -IS -c {shlex.quote(_PROMPT_PACK_PY)} "$pmeta" "$meta"'
        )
        argv = _host.term_ssh_argv(target, script, tty=False)
        run = _host._term_run_isolated_ssh(argv, _host.TERM_SSH_TIMEOUT, 'remote conveyor-term chat prompt inspect')
        _host._term_host_check_rc(run, session_id, target, 'could not inspect remote terminal prompt',
                                  cached_sock=remote_sock)
        meta_raw, sep, prompt_raw = run.stdout.partition(_prompt.TERM_CHAT_PROMPT_SEP)
        if not sep:
            raise _term_grants._term_refuse('invalid remote chat prompt response', 502, 'transcript-failed')
        meta = _io._parse_mutate_pane_meta(meta_raw)
        pinfo, pmeta = _unpack_prompt_info(prompt_raw, _prompt)
        return meta, pmeta, pinfo.get('screen'), pinfo['now']

    def _capture(target_pane):
        if not _io.TERM_PANE_ID_RE.fullmatch(target_pane):
            raise _term_grants._term_refuse('invalid remote chat target', 400, 'bad-body')
        run = _host.term_tmux_host_run(target, remote_sock, ['-u', 'capture-pane', '-p', '-J', '-t', target_pane])
        if run.returncode != 0:
            return None
        return run.stdout

    def _look(target_pane, cli, want, press, timeout):
        """Read the input box, and with press send the Enter that depends on it, in one SSH call. The host asks for that
        Enter after the read, so a Stop since the start of the call counts. A Stop after press() allowed it waits for the
        end of the call (_enter_slot)."""
        if not _io.TERM_PANE_ID_RE.fullmatch(target_pane):
            raise _term_grants._term_refuse('invalid remote chat target', 400, 'bad-body')
        script = _box.remote_script(remote_sock, target_pane, cli, want, press=press is not None)
        argv = _host.term_ssh_argv(
            target, f'{_host._TERM_REMOTE_TMUX_RESOLVE} && {_box.remote_command(script)} "$t"', tty=False)
        answer = {'reply': lambda line: _box.GO if line == _box.ASK and press() else ''} if press else {}
        run = _host._term_run_isolated_ssh(argv, timeout or _host.TERM_SSH_TIMEOUT, 'remote conveyor-term chat input box',
                                           stdin=script, **answer)
        _host._term_host_check_rc(run, session_id, target, 'could not read the remote input box', cached_sock=remote_sock)
        try:
            state, box_id, error = json.loads(run.stdout.removeprefix(_box.ASK))
        except ValueError:
            raise _term_grants._term_refuse('invalid remote input box response', 502, 'tmux-failed') from None
        return state, box_id, error

    def _paste(target_pane, buf_name, payload):
        if not _io.TERM_PANE_ID_RE.fullmatch(target_pane) or not _io.TERM_CHAT_BUF_RE.fullmatch(buf_name):
            raise _term_grants._term_refuse('invalid remote chat target', 400, 'bad-body')
        q_buf, q_pane = shlex.quote(buf_name), shlex.quote(target_pane)
        script = (
            f'{_host._TERM_REMOTE_TMUX_RESOLVE} && '
            f'"$t" -N -S {q_sock} load-buffer -b {q_buf} - && '
            f'{{ "$t" -N -S {q_sock} paste-buffer -d -b {q_buf} -p -t {q_pane} || '
            f'{{ rc=$?; "$t" -N -S {q_sock} delete-buffer -b {q_buf} >/dev/null 2>&1 || true; exit "$rc"; }}; }}'
        )
        argv = _host.term_ssh_argv(target, script, tty=False)
        run = _host._term_run_isolated_ssh(argv, _host.TERM_SSH_TIMEOUT, 'remote conveyor-term chat paste', stdin=payload)
        _host._term_host_check_rc(run, session_id, target, 'could not paste remote chat input', cached_sock=remote_sock)

    def _send_keys(target_pane, specs, *, consume_prompt=None):
        if not _io.TERM_PANE_ID_RE.fullmatch(target_pane):
            raise _term_grants._term_refuse('invalid remote chat target', 400, 'bad-body')
        cmds = [f'"$t" -N -S {q_sock} {shlex.join(_io._key_spec_argv(target_pane, spec))}' for spec in specs]
        script = f'{_host._TERM_REMOTE_TMUX_RESOLVE} && ' + ' && '.join(cmds)
        if consume_prompt is not None:
            pid, rev = consume_prompt
            q_pane = shlex.quote(target_pane)
            q_pid = shlex.quote(pid)
            q_rev = shlex.quote(str(rev))
            # Clear @conveyor_agent_prompt in the same SSH call only when id and rev still match.
            script += (
                f' && cur=$("$t" -N -S {q_sock} show-option -p -t {q_pane} -qv @conveyor_agent_prompt 2>/dev/null || true)'
                f' && match=$(printf "%s" "$cur" | python3 -IS -c {shlex.quote(_CONSUME_GUARD_PY)} {q_pid} {q_rev} 2>/dev/null || echo 0)'
                f' && if [ "$match" = 1 ]; then "$t" -N -S {q_sock} set-option -p -u -t {q_pane} @conveyor_agent_prompt >/dev/null 2>&1 || true; fi'
            )
        argv = _host.term_ssh_argv(target, script, tty=False)
        run = _host._term_run_isolated_ssh(argv, _host.TERM_SSH_TIMEOUT, 'remote conveyor-term chat key')
        _host._term_host_check_rc(run, session_id, target, 'could not deliver remote chat keystroke', cached_sock=remote_sock)

    def _procs():
        argv = _host.term_ssh_argv(target, f'LC_ALL=C {shlex.join(TERM_PANE_PS_ARGV)}', tty=False)
        run = _host._term_run_isolated_ssh(argv, _host.TERM_SSH_TIMEOUT, 'remote conveyor-term pane processes')
        _host._term_host_check_rc(run, session_id, target, 'could not inspect remote pane processes',
                                  cached_sock=remote_sock)
        return run.stdout

    return _io, _inspect, _inspect_prompt, _procs, _capture, _paste, _send_keys, _look


def term_host_chat_send(session_id, actor, *, text='', attachments=(), pane_id=None, box_id=''):
    """Send chat input to a remote build-host session via the shared transactional runner."""
    (io_mod, inspect_fn, inspect_prompt_fn, procs_fn, capture_fn, paste_fn, send_keys_fn,
     look_fn) = _term_host_chat_ops(session_id)
    return io_mod._chat_send_with(
        session_id, actor, text=text, attachments=attachments, pane_id=pane_id, box_id=box_id,
        inspect_fn=inspect_fn, inspect_prompt_fn=inspect_prompt_fn, procs_fn=procs_fn, capture_fn=capture_fn,
        paste_fn=paste_fn, send_keys_fn=send_keys_fn, look_fn=look_fn,
    )


def term_host_chat_stop(session_id, actor, *, pane_id=None):
    """Cancel pending Enter and send Stop keystroke to a remote build-host session."""
    io_mod, inspect_fn, _, procs_fn, _, _, send_keys_fn, _ = _term_host_chat_ops(session_id)
    return io_mod._chat_stop_with(
        session_id, actor, pane_id=pane_id, inspect_fn=inspect_fn, procs_fn=procs_fn, send_keys_fn=send_keys_fn,
    )


def term_host_chat_reply(session_id, actor, *, prompt_id, rev, action, choices=(), text='',
                         answers=None, pane_id=None):
    """Verify active prompt and revision on a remote build-host session, deliver mapped keys
    (verifying screens between multi-question steps), and consume on the final step."""
    io_mod, _, inspect_prompt_fn, procs_fn, capture_fn, _, send_keys_fn, _ = _term_host_chat_ops(session_id)

    def _deliver_step(target_pane, specs, is_last):
        send_keys_fn(target_pane, specs, consume_prompt=(prompt_id, rev) if is_last else None)

    return io_mod._chat_reply_with(
        session_id, actor, prompt_id=prompt_id, rev=rev, action=action, choices=choices, text=text,
        answers=answers, pane_id=pane_id, inspect_prompt_fn=inspect_prompt_fn, procs_fn=procs_fn,
        send_keys_fn=lambda tp, sp: _deliver_step(tp, sp, True),
        send_step_fn=_deliver_step,
        capture_fn=capture_fn,
        consume_fn=None,
    )
