# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: editable CLI handoff (POST /api/terms/<id>/handoff) extracting a deterministic
# context packet, enforcing busy-pane and Fast-lane writer exclusivity, warning when Research startup moves to a
# newer main, and launching the target lane with the brief staged in its composer (without Enter). A remote session has
# only the preview, whose brief the Plan page of Continue in… sends; a launch from one is refused.
import os
import secrets
import shlex
import subprocess

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_chat_io as _chat_io
import dashboard_server_term_chat_norm as _chat_norm
import dashboard_server_term_create as _term_create
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_history as _term_history
import dashboard_server_term_host as _term_host
import dashboard_server_term_lane as _term_lane
import dashboard_server_term_plan as _term_plan
import dashboard_server_term_upload as _term_upload

HANDOFF_BODY_MAX = 64 * 1024
HANDOFF_BRIEF_MAX = 32 * 1024
HANDOFF_RECENT_TURNS = 6
HANDOFF_TURN_MAX_CHARS = 800
HANDOFF_TASK_MAX_CHARS = 1200
HANDOFF_MAX_CHANGED_FILES = 60
_HANDOFF_ALLOWED_KEYS = frozenset({'targetCli', 'targetLane', 'mode', 'model', 'effort', 'preview', 'brief'})


def _git_run(cwd, args):
    """The output of a git command in cwd, None when it failed, and its error text."""
    try:
        res = subprocess.run(
            ['git', '-C', cwd, *args],
            capture_output=True, text=True, timeout=5,
            env={**os.environ, 'LC_ALL': 'C', 'GIT_OPTIONAL_LOCKS': '0'},
            check=False,
        )
        return (res.stdout if res.returncode == 0 else None), res.stderr
    except subprocess.TimeoutExpired:
        return None, 'git did not finish in time'
    except OSError as e:
        return None, f'could not run git: {e}'


def _git_output(cwd, args):
    return _git_run(cwd, args)[0]


def _remote_git_outputs(session_id, cwd):
    """The HEAD and the status lines of cwd on the build host, over one SSH call, and the error text. The HEAD is empty
    when git gave none, and the status is None when it failed."""
    _, target, _, _ = _term_host._term_require_remote_host()
    git = f'git -C {shlex.quote(cwd)}'
    # The second mark comes only after a status that succeeded; `|| true` keeps the exit status for SSH's own errors.
    script = (f'export LC_ALL=C GIT_OPTIONAL_LOCKS=0; {git} rev-parse HEAD 2>/dev/null; printf "\\036"; '
              f'{git} status --porcelain --untracked-files=normal && printf "\\036" || true')
    run = _term_host._term_run_isolated_ssh(_term_host.term_ssh_argv(target, script, tty=False), _term_host.TERM_SSH_TIMEOUT,
                                            'remote session git state')
    _term_host._term_host_check_rc(run, session_id, target, 'could not read the git state of the remote session')
    sha_out, sep, rest = run.stdout.partition('\x1e')
    if not sep:
        raise _term_grants._term_refuse('unexpected remote git reply', 502, 'tmux-failed')
    st_out, done, _ = rest.partition('\x1e')
    return sha_out, (st_out if done else None), run.stderr


def _status_warning(stderr):
    """Why the changed files are missing after a git status that failed; empty for a folder outside a repository."""
    lines = [line.strip() for line in stderr.splitlines() if line.strip()]
    # SSH can add lines of its own, so git's last fatal line comes first. '(or any' is not in the error of a broken worktree.
    why = next((line for line in reversed(lines) if line.startswith('fatal: ')), lines[-1] if lines else 'git gave no reason')
    if why.startswith('fatal: not a git repository (or any'):
        return ''
    return f'Git could not read the changed files, so their list is missing: {why}'


def _remote_chat(session_id):
    """The newest messages of a remote session; None for a session with no transcript, as _read_transcript_preview()."""
    try:
        return _term_host.term_host_capture_chat(session_id, tail=True)
    except _auth.Refused as e:
        if _term._term_refusal_reason(e) in ('no-transcript', 'chat-unsupported'):
            return None
        raise


def _extract_handoff_packet(session_id, pane_meta, target_cli, target_lane):
    """Build deterministic context packet (originalTask, recentTurns, gitSha, changedFiles, warnings). changedFiles is None
    when git could not read them, and a warning then says why."""
    remote = _term_host.term_is_remote_session_id(session_id)
    repo = pane_meta.get('repo') or ''
    cwd = pane_meta.get('cwd') or ''
    git_sha = ''
    short_sha = ''
    changed_files = []
    warnings = []
    if cwd and (remote or _term_history._valid_dir(cwd)):
        if remote:
            sha_out, st_out, st_err = _remote_git_outputs(session_id, cwd)
        else:
            sha_out = _git_output(cwd, ['rev-parse', 'HEAD'])
            st_out, st_err = _git_run(cwd, ['status', '--porcelain', '--untracked-files=normal'])
        if sha_out:
            git_sha = sha_out.strip()
            short_sha = git_sha[:12]
        if st_out is None:
            unread = _status_warning(st_err)
            if unread:
                changed_files = None  # not read, which is not the same as no changed files
                warnings.append(unread)
        else:
            for line in st_out.splitlines()[:HANDOFF_MAX_CHANGED_FILES]:
                if len(line) > 3 and not _base.CONTROL_CHAR.search(line[3:]):
                    changed_files.append(line.rstrip())
    chat_row = {
        'ref': session_id,
        'termSessionId': session_id,
        'project': repo,
        'lane': pane_meta.get('kind') or 'lane-fast',
        'cli': pane_meta.get('foremanCli') or pane_meta.get('cli') or '',
        'nativeSessionId': pane_meta.get('agentSessionId'),
        'transcriptPath': pane_meta.get('transcriptPath'),
        'worktree': cwd,
    }
    chat_res = _remote_chat(session_id) if remote else _term_history._read_transcript_preview(chat_row, _term_history._transcript_roots())
    original_task = ''
    recent_turns = []
    if chat_res:
        events = [ev for ev in (chat_res.get('events') or []) if ev.get('kind') in ('user', 'assistant') and ev.get('text')]
        for ev in events:
            if ev.get('kind') == 'user':
                original_task = str(ev['text'])[:HANDOFF_TASK_MAX_CHARS]
                break
        for ev in events[-HANDOFF_RECENT_TURNS:]:
            recent_turns.append({
                'role': ev['kind'],
                'text': str(ev['text'])[:HANDOFF_TURN_MAX_CHARS],
            })
    if target_lane == 'lane-research' and repo and not remote:  # no lane starts from a remote session
        _, checkouts = _term_lane._term_local_repo_checkouts()
        main_dir = dict(checkouts).get(repo)
        if main_dir:
            main_sha_out = _git_output(main_dir, ['rev-parse', 'HEAD'])
            main_sha = main_sha_out.strip() if main_sha_out else ''
            if main_sha and git_sha and main_sha != git_sha:
                warnings.append(
                    f'Research startup moves to main at {main_sha[:12]} (newer than {short_sha or git_sha[:12]}).'
                )
    packet = {
        'repo': repo,
        'sourceSessionId': session_id,
        'sourceCli': chat_row['cli'],
        'targetCli': target_cli,
        'targetLane': target_lane,
        'gitSha': git_sha,
        'changedFiles': changed_files,
        'originalTask': original_task,
        'recentTurns': recent_turns,
        'warnings': warnings,
    }
    return packet, warnings


def _render_handoff_brief(packet):
    lines = [
        f"# Handoff to {packet['targetCli']} ({packet['targetLane']})",
        f"Project: {packet['repo']}",
    ]
    if packet['gitSha']:
        lines.append(f"Git SHA: {packet['gitSha']}")
    if packet['changedFiles']:
        lines.append('Changed files:')
        lines.extend(f'- {f}' for f in packet['changedFiles'])
    if packet['warnings']:
        lines.append('Warnings:')
        lines.extend(f'- {w}' for w in packet['warnings'])
    if packet['originalTask']:
        lines.extend(['', '## Original task', packet['originalTask']])
    if packet['recentTurns']:
        lines.extend(['', '## Recent turns'])
        for turn in packet['recentTurns']:
            lines.append(f"- {turn['role']}: {turn['text']}")
    return '\n'.join(lines)


def _stage_brief_in_composer(session, brief):
    """Paste brief into the launched session's tmux composer via named bracketed paste (without Enter)."""
    sid = session.get('id')
    target = session.get('paneId') or f'={sid}:'
    buf_name = f'conveyor-chat-{secrets.token_hex(8)}'
    payload = brief
    try:
        load = _term.term_tmux_run('load-buffer', '-b', buf_name, '-', stdin=payload)
        _term._term_check_tmux_rc(load, sid, 'could not load handoff brief buffer')
        paste = _term.term_tmux_run('paste-buffer', '-d', '-b', buf_name, '-p', '-t', target)
        if paste.returncode != 0:
            try:
                _term.term_tmux_run('delete-buffer', '-b', buf_name)
            except _auth.Refused:
                pass
            _term._term_check_tmux_rc(paste, sid, 'could not paste handoff brief')
    except _auth.Refused as exc:
        return False, str(exc)
    return True, None


def handle_handoff(handler, path):
    """POST /api/terms/<id>/handoff: extract deterministic context packet, refuse busy panes, launch target lane."""
    session_id = _term._term_subpath_session_id(path, '/handoff')
    if session_id is None:
        return handler.send_error(404)
    if not handler.own_page():
        handler._term_audit('term-handoff', '-', result='refused', status=403, reason='own-page')
        return handler.send_error(403)
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler._term_audit('term-handoff', '-', result='refused', status=401, reason='unauthenticated')
        return handler.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
    if not _term.TERM_SESSION_ID.fullmatch(session_id):
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'invalid terminal session id', {'Cache-Control': 'no-store'})
    body = handler._term_read_json(HANDOFF_BODY_MAX, 'term-handoff', user)
    if body is None:
        return None
    if not (set(body) <= _HANDOFF_ALLOWED_KEYS):
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'unexpected handoff field', {'Cache-Control': 'no-store'})
    target_cli = body.get('targetCli')
    if not (isinstance(target_cli, str) and target_cli in _chat_norm.TERM_CHAT_CLIS):
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'targetCli must be claude, codex, opencode, or antigravity', {'Cache-Control': 'no-store'})
    preview = body.get('preview', False)
    if not isinstance(preview, bool):
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'preview must be a boolean', {'Cache-Control': 'no-store'})
    brief_override = body.get('brief')
    if brief_override is not None and not (
        isinstance(brief_override, str) and len(brief_override.encode('utf-8')) <= HANDOFF_BRIEF_MAX
    ):
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'brief must be a string up to 32 KiB', {'Cache-Control': 'no-store'})
    target_lane = body.get('targetLane')
    if target_lane is not None and target_lane not in ('lane-fast', 'lane-research'):
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'targetLane must be lane-fast or lane-research', {'Cache-Control': 'no-store'})
    mode_mod = _term_lane._term_foreman._term_mode_mod()
    mode_ok, perm_mode = mode_mod.parse_mode(body)
    model_ok, model = _term_create._parse_model(body)
    effort_ok, effort = _term_create._parse_effort(body)
    if not (mode_ok and model_ok and effort_ok):
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body', sessionId=session_id)
        return handler.send_error(400)
    if effort and not model:
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'effort requires a selected model', {'Cache-Control': 'no-store'})
    remote = _term_host.term_is_remote_session_id(session_id)
    if remote and not preview:
        handler._term_audit('term-handoff', user, result='refused', status=400, reason='remote-unsupported', sessionId=session_id)
        return handler.reply(400, 'handoff is not supported for remote sessions', {'Cache-Control': 'no-store'})
    try:
        _, grant = handler._term_post_grant(store)
        if remote:
            lines = _term_plan._session_show(session_id, _chat_io.TERM_CHAT_MUTATE_PANE_FMT).splitlines()
        else:
            run = _term.term_tmux_run(
                'display-message', '-p', '-t', f'={session_id}:', _chat_io.TERM_CHAT_MUTATE_PANE_FMT,
                ';', 'display-message', '-p', '-t', f'={session_id}:', '#{@conveyor_agent_state}\t#{@conveyor_agent_detail}',
            )
            _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
            lines = (run.stdout or '').splitlines()
        pane_meta = _chat_io._parse_mutate_pane_meta(lines[0] if lines else '')
        if pane_meta is None:
            raise _term_grants._term_refuse(f'terminal session not found: {session_id}', 404, 'not-found')
        if not _term_upload._term_upload_allowed(pane_meta.get('owner'), grant['user'], _base.LOCAL):
            raise _term_grants._term_refuse('only the session owner can hand off this pane', 403, 'not-owner')
        state_parts = (lines[1] if len(lines) > 1 else '').split('\t', 1)
        agent_state = state_parts[0] if state_parts else ''
        repo = pane_meta.get('repo') or ''
        source_is_fast = pane_meta.get('kind') == 'lane-fast'
        eff_lane = target_lane or (
            pane_meta['kind'] if pane_meta.get('kind') in ('lane-fast', 'lane-research') else 'lane-fast'
        )
        if not preview:
            if agent_state == 'working':
                raise _term_grants._term_refuse('source session is busy; wait until it finishes before handing off',
                                                409, 'pane-busy')
            if eff_lane == 'lane-fast':
                _term_history._check_fast_lane_free(repo, exclude_sid=session_id if source_is_fast else None)
            if not _term_history._resolve_cli_binary(target_cli):
                raise _term_grants._term_refuse(f'target CLI not available on this machine: {target_cli}',
                                                409, 'cli-missing')
        packet, warnings = _extract_handoff_packet(session_id, pane_meta, target_cli, eff_lane)
        brief = brief_override if brief_override is not None else _render_handoff_brief(packet)
        if preview:
            handler._term_audit('term-handoff', user, grant['user'], result='ok', mode=grant['mode'],
                                sessionId=session_id, preview=True, targetCli=target_cli, targetLane=eff_lane)
            return handler.json_reply(200, {
                'preview': True,
                'targetCli': target_cli,
                'targetLane': eff_lane,
                'packet': packet,
                'brief': brief,
                'warnings': warnings,
            }, {'Cache-Control': 'no-store'})
        if eff_lane == 'lane-research':
            new_session = _term_lane.term_create_lane_research(
                repo, target_cli, grant['user'], mode=perm_mode, model=model, effort=effort,
            )
        else:
            new_session = _term_lane.term_create_lane_fast(
                repo, target_cli, grant['user'], mode=perm_mode, model=model, effort=effort,
                exclude_sid=session_id if source_is_fast else None,
            )
        staged, stage_err = _stage_brief_in_composer(new_session, brief)
    except _auth.Refused as exc:
        handler._term_audit('term-handoff', user, '-', result='refused', status=exc.code,
                            reason=_term._term_refusal_reason(exc), sessionId=session_id)
        return handler.reply(exc.code, str(exc), {'Cache-Control': 'no-store'})
    source_closed = False
    source_close_err = None
    if source_is_fast and eff_lane == 'lane-fast':
        try:
            _term.term_kill_session(session_id)
            source_closed = True
            _term_history.record_session(
                {
                    'id': session_id,
                    'kind': 'lane-fast',
                    'repo': repo,
                    'cli': pane_meta.get('cli') or '',
                    'agentSessionId': pane_meta.get('agentSessionId'),
                },
                owner=grant['user'],
                worktree=pane_meta.get('cwd') or None,
                status='dead',
            )
        except _auth.Refused as exc:
            source_close_err = str(exc)
    _term_history.record_session(new_session, owner=grant['user'], status='live')
    handler._term_audit('term-handoff', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, targetSessionId=new_session['id'],
                        targetCli=target_cli, targetLane=eff_lane, staged=staged, sourceClosed=source_closed)
    resp = {
        'session': new_session,
        'packet': packet,
        'brief': brief,
        'warnings': warnings,
        'staged': staged,
    }
    if source_is_fast and eff_lane == 'lane-fast':
        resp['sourceClosed'] = source_closed
        if source_close_err:
            resp['sourceCloseError'] = source_close_err
    if stage_err:
        resp['stageError'] = stage_err
    return handler.json_reply(201, resp, {'Cache-Control': 'no-store'})
