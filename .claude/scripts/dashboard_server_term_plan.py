# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: a Markdown spec of a terminal session sent to the planner. The session's machine (this one,
# or the build host over isolated SSH) holds the spec; the Conveyor host holds the plans (dashboard_server_plans.py).
#   POST /api/terms/<id>/plan-seed {preview: true, path | fromSession: true[, repo]}   200, nothing changed: {repo, repos,
#       title, spec, siblingMockups, matchingPlans}. repo is the session's own unless one is given, and null when the host
#       file has no such record: no plan matches then. fromSession takes the newest .md file of the session's folder.
#   POST /api/terms/<id>/plan-seed {repo, path | markdown[, title, includeMockupPath]}  201 {plan, repo, rev, updated, url}: a new plan
#   POST /api/terms/<id>/plan-seed {repo, path | markdown, targetPlanId, targetRev}     the same for that plan's spec, with changed
#       Either form with a path also takes specSha256, the preview's spec.sha256: a file that changed since is refused (409).
# It also reads a plan's source file again for POST /api/plans/<id>/spec-sync (term_plan_sync()).
import hashlib
import inspect
import json
import os
import shlex
import subprocess

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_plans as _plans
import dashboard_server_term as _term
import dashboard_server_term_file as _term_file
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_upload as _term_upload

TERM_PLAN_PATH_MAX = 4096  # characters of a file's path
TERM_PLAN_EXCERPT = 2000   # characters of the spec that a preview shows
TERM_PLAN_TITLE_LIMIT = 10  # seconds the title of a spec may take
TERM_PLAN_SESSION_FMT = '#{@conveyor_owner}\t#{@conveyor_repo}\t#{pane_dead}'
TERM_PLAN_SOURCE_GONE = 'Source session is no longer live; upload the revised .md file or sync from Chat.'
TERM_PLAN_SPEC_EXTS = ('.md', '.markdown')
_NO_STORE = {'Cache-Control': 'no-store'}


def _term_plan_files(folder, *exts):
    """The files of folder with one of the extensions, the newest first: {name, path, bytes} each. A link is none. It also
    runs on the build host, by its source text."""
    found = []
    with os.scandir(folder) as entries:
        for entry in entries:
            if entry.name.lower().endswith(exts) and entry.is_file(follow_symlinks=False):
                st = entry.stat(follow_symlinks=False)
                found.append((st.st_mtime_ns, entry.name, st.st_size))
    return [{'name': name, 'path': os.path.join(folder, name), 'bytes': size} for _, name, size in sorted(found, reverse=True)]


# Taken as the server starts, so an update of the checkout under a running server does not change it.
_TERM_PLAN_FILES_PY = ('import json, os, sys\n' + inspect.getsource(_term_plan_files)
                       + '\nprint(json.dumps(_term_plan_files(*sys.argv[1:])))\n')


def _folder_files(session_id, folder, *exts):
    """_term_plan_files() of a folder on the session's machine."""
    if not _term_host.term_is_remote_session_id(session_id):
        try:
            return _term_plan_files(folder, *exts)
        except OSError as e:
            raise _term_file._term_file_map_os_error(e) from None
    _, target, _, _ = _term_host._term_require_remote_host()
    argv = _term_host.term_ssh_argv(target, f'exec python3 -c {shlex.join([_TERM_PLAN_FILES_PY, folder, *exts])}', tty=False)
    run = _term_host._term_run_isolated_ssh(argv, _term_host.TERM_SSH_TIMEOUT, 'remote spec folder listing')
    _term_host._term_host_check_rc(run, None, target, f'could not list the folder {folder}')
    try:
        return json.loads(run.stdout)
    except ValueError:
        raise _term_grants._term_refuse('unexpected remote folder listing', 502, 'tmux-failed') from None


def _siblings(handler, session_id, real):
    """The mockups beside the spec <stem>.md at real: <stem>-mockup.html and <stem>.html, or with neither the newest .html
    file. Each has oversize: whether the Conveyor host refuses it for its size. None when the reply has been sent."""
    folder, name = os.path.split(real)
    stem = os.path.splitext(name)[0]
    pages = _folder_files(session_id, folder, '.html')
    if not pages:
        return []
    most = handler.plan_mockup_max()
    if most is None:
        return None
    named = [p for n in (stem + '-mockup.html', stem + '.html') for p in pages if p['name'] == n]
    return [{**p, 'oversize': p['bytes'] > most} for p in named or pages[:1]]


def _newest_spec(session_id):
    """The path of the newest .md file in the session's folder."""
    refuse = _term_grants._term_refuse
    folder = _session_show(session_id, '#{pane_current_path}').removesuffix('\n')
    if not os.path.isabs(folder):
        raise refuse('Could not find the terminal folder.', 500, 'file-error')
    found = _folder_files(session_id, folder, *TERM_PLAN_SPEC_EXTS)
    if not found:
        raise refuse(f"The session's folder {folder} has no .md file; choose one by its path.", 404, 'file-not-found')
    return found[0]['path']


def _session_show(session_id, fmt):
    """The tmux format fmt of the session's pane, from the session's machine. Refused when there is no such session."""
    remote = _term_host.term_is_remote_session_id(session_id)
    sid = _term_host.term_strip_remote_session_id(session_id) if remote else session_id
    if sid is None:
        raise _term_grants._term_refuse('invalid terminal session id', 400, 'bad-body')
    args = ['has-session', '-t', f'={sid}', ';', 'display-message', '-p', '-t', f'={sid}:', fmt]
    if remote:
        _, target, _, _ = _term_host._term_require_remote_host()
        sock = _term_host.term_host_socket_path(target)
        run = _term_host.term_tmux_host_run(target, sock, args)
        _term_host._term_host_check_rc(run, session_id, target, 'could not inspect terminal session', cached_sock=sock)
    else:
        run = _term.term_tmux_run(*args)
        _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
    return run.stdout


def _session_repo(session_id, user, *, live=False):
    """The project of the session, once it is one that user may read. Refused when it is gone or another's, and with live
    also when its process has exited: the terminal service keeps the pane of such a session (remain-on-exit)."""
    refuse = _term_grants._term_refuse
    parts = _session_show(session_id, TERM_PLAN_SESSION_FMT).removesuffix('\n').split('\t')
    if len(parts) != 3 or parts[2] not in ('0', '1'):
        raise refuse('could not inspect terminal session', 502, 'tmux-failed')
    owner, repo, dead = parts
    if not _term_upload._term_upload_allowed(owner or None, user, _base.LOCAL):
        raise refuse('only the session owner can send its files to Plan', 403, 'not-owner')
    if live and dead == '1':
        raise refuse(f'the process of terminal session {session_id} has exited', 409, 'session-ended')
    return repo


def _read_text(session_id, path, what, limit):
    """(the file's absolute path, its text) from the session's machine, as plan_text_check() takes it. A link is refused."""
    refuse = _term_grants._term_refuse
    try:
        if _term_host.term_is_remote_session_id(session_id):
            real, data = _term_file._term_file_read_remote(session_id, path, limit, follow=False)
        else:
            real, data, _ = _term_file._term_file_read_bytes(_term_file._term_file_local_path(session_id, path), limit, follow=False)
    except _auth.Refused as e:
        size = getattr(e, 'file_size', None)
        if e.code != 413 or size is None:
            raise
        raise refuse(f'{what} is {size} bytes, over the {limit} byte limit.', 413, 'file-too-large') from None
    try:
        text = data.decode('utf-8')
    except UnicodeDecodeError:
        raise refuse(f'{what} is not UTF-8 text.', 400, 'file-not-text') from None
    _plans.plan_text_check(text, what, limit)
    return real, text


def term_plan_sync(handler, user, spec, save):
    """What save(text) gives for the text of a plan's spec, read again from its sourcePath in its sourceSessionId; None when
    save has sent a refusal. Refused with 409 when that session has ended or cannot be reached, and as a file read when the
    file itself is refused. The audit line is written after the save, so a save that is refused is not logged as a sync."""
    refuse = _term_grants._term_refuse
    path, sid = spec['sourcePath'], spec['sourceSessionId']
    try:
        if not path:
            raise refuse('This spec has no source file; upload the revised .md file or sync from Chat.', 409, 'no-source')
        if not (isinstance(sid, str) and _term.TERM_SESSION_ID.fullmatch(sid)):
            raise refuse(TERM_PLAN_SOURCE_GONE, 409, 'not-found')
        _, grant = handler._term_post_grant(_auth.read_store())
        try:
            _session_repo(sid, grant['user'], live=True)
            _, text = _read_text(sid, path, 'The spec', _plans.plan_spec_max())
        except _auth.Refused as e:
            reason = _term._term_refusal_reason(e)
            if reason in ('not-owner', 'refused') or reason.startswith('file-'):
                raise
            raise refuse(f'{TERM_PLAN_SOURCE_GONE} ({e})', 409, reason) from None
    except _auth.Refused as e:
        handler._term_audit('term-plan-sync', user, result='refused', status=e.code, reason=_term._term_refusal_reason(e),
                            sessionId=sid)
        raise
    got = save(text)
    handler._term_audit('term-plan-sync', user, grant['user'], sessionId=sid,
                        **({'result': 'refused', 'reason': 'host-refused'} if got is None else {'result': 'ok', 'mode': grant['mode']}))
    return got


def _title(text, name):
    """The title a plan of the spec shows, by the engine's own planspectitle() (conveyor/lib/plantitle.sh), else, with no
    heading in the spec, its file name."""
    lib = os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'lib')
    script = '. "$1/issueform.sh" && . "$1/plantitle.sh" && planspectitle "$(cat)"'
    refuse = _term_grants._term_refuse
    try:
        run = _control.run_script(['bash', '-c', script, '_', lib], TERM_PLAN_TITLE_LIMIT, stdin=text)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise refuse(f'could not read the title of the spec: {e}', 500, 'title-failed') from None
    if run.returncode != 0:
        raise refuse(f'could not read the title of the spec: {run.stderr.strip()}', 500, 'title-failed')
    return json.loads(run.stdout) if run.stdout.strip() else os.path.splitext(name)[0][:80].strip()


def _matching_plans(handler, repo, paths, name, sha):
    """repo's plans whose spec came from one of paths, first, or has the file name, with inSync: whether its text is the one
    of sha. A plan that is archived or has started filing is left out. None when the reply has been sent."""
    rec = handler.plan_record(repo)
    if rec is None:
        return None
    run = handler.plan_host(rec[0], rec[1], f'{rec[2]} plan list', _plans.PLAN_READ_LIMIT)
    if run is None:
        return None
    try:
        found = [{'id': p['id'], 'rev': p['planRev'], 'title': p.get('name') or p['title'], 'state': p['state'],
                  'name': p['spec']['name'], 'sourcePath': p['spec']['sourcePath'], 'inSync': p['spec']['sha256'] == sha}
                 for p in json.loads(run.stdout) if p['spec'] and not p['frozen'] and not p['archivedAt']]
    except (KeyError, TypeError, ValueError):
        return handler.reply(502, 'the host gave no list of plans')
    return sorted((p for p in found if p['sourcePath'] in paths or p['name'] == name), key=lambda p: p['sourcePath'] not in paths)


def _sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def _preview(handler, user, session_id, body):
    """The answer of a preview. None when the reply has been sent."""
    own_repo = _session_repo(session_id, user)
    try:
        records = _control.conveyor_host()[3]
    except ValueError as e:
        raise _term_grants._term_refuse(str(e), 503, 'invalid-repo') from None
    repo = body.get('repo', own_repo if own_repo in records else None)
    path = body['path'] if 'path' in body else _newest_spec(session_id)
    real, text = _read_text(session_id, path, 'The spec', _plans.plan_spec_max())
    name, mockups = os.path.basename(real), _siblings(handler, session_id, real)
    if mockups is None:
        return None
    sha = _sha(text)
    plans = [] if repo is None else _matching_plans(handler, repo, {real, path}, name, sha)
    if plans is None:
        return None
    return {'repo': repo, 'repos': sorted(records), 'title': _title(text, name),
            'spec': {'name': name, 'path': real, 'bytes': len(text.encode()), 'lines': text.count('\n') + (not text.endswith('\n')),
                     'sha256': sha, 'excerpt': text[:TERM_PLAN_EXCERPT]},
            'siblingMockups': mockups, 'matchingPlans': plans}


def _submit(handler, user, session_id, body):
    """The plan made or updated from the session's spec. None when the reply has been sent."""
    _session_repo(session_id, user)
    if 'path' in body:
        real, text = _read_text(session_id, body['path'], 'The spec', _plans.plan_spec_max())
        if body.get('specSha256', _sha(text)) != _sha(text):
            raise _term_grants._term_refuse('The spec changed after the preview, so nothing was saved. Check the new preview, then confirm again.',
                                            409, 'spec-changed')
        spec = {'name': os.path.basename(real), 'markdown': text, 'sourcePath': real, 'sourceSessionId': session_id}
    else:
        spec = {'name': f'session-{session_id}.md', 'markdown': body['markdown'], 'sourceSessionId': session_id}
    seed = {'repo': body['repo'], 'spec': spec, **({'title': body['title']} if 'title' in body else {})}
    most = None
    if 'includeMockupPath' in body:
        most = handler.plan_mockup_max()
        if most is None:
            return None
        page, html = _read_text(session_id, body['includeMockupPath'], 'The mockup', most)
        seed['mockup'] = {'name': os.path.basename(page), 'html': html}
    target = body.get('targetPlanId')
    _plans.plan_spec_check('spec' if target else 'seed', seed, most)
    rec = handler.plan_record(body['repo'])
    if rec is None:
        return None
    if target is None:
        got = handler.plan_seed(rec, seed)
        return got and {**got, 'updated': False}
    got = handler.plan_spec_put(rec, target, body['targetRev'], spec)
    return got and {'plan': target, 'repo': body['repo'], 'rev': got['rev'], 'updated': True, 'changed': got['changed'],
                    'url': _plans.plan_url(body['repo'], target)}


def _path_ok(path, *exts):
    return _plans.plan_line_ok(path, TERM_PLAN_PATH_MAX) and path.lower().endswith(exts)


def _body_ok(body):
    """Whether body is one of the two forms of a preview or the two of a submission (the head of this file)."""
    preview = body.get('preview', False)
    source = body.keys() & ({'path', 'fromSession'} if preview else {'path', 'markdown'})
    if (not isinstance(preview, bool) or len(source) != 1 or body.get('fromSession', True) is not True
            or 'path' in body and not _path_ok(body['path'], *TERM_PLAN_SPEC_EXTS)
            or 'repo' in body and not (isinstance(body['repo'], str) and _base.REPO.fullmatch(body['repo']))):
        return False
    keys = body.keys() - source - {'preview', 'repo'}
    if preview:
        return not keys
    if 'specSha256' in keys:
        if 'path' not in body or not isinstance(body['specSha256'], str) or not _plans.PLAN_SHA.fullmatch(body['specSha256']):
            return False
        keys -= {'specSha256'}
    if 'targetPlanId' in keys:
        rev = body.get('targetRev')
        return ('repo' in body and keys == {'targetPlanId', 'targetRev'} and isinstance(body['targetPlanId'], str)
                and _plans.PLAN_ID.fullmatch(body['targetPlanId']) is not None
                and type(rev) is int and 0 <= rev <= _plans.PLAN_REV_MAX)
    return 'repo' in body and keys <= {'title', 'includeMockupPath'} and _path_ok(body.get('includeMockupPath', '.html'), '.html')


def term_plan_seed_post(handler, user, _store, session_id):
    """POST /api/terms/<id>/plan-seed, once terms_post() has checked own_page() and the login."""
    action, refuse = 'term-plan-seed', _term_grants._term_refuse
    try:
        if not _auth.is_admin(user):
            raise refuse('only an admin sends a spec to Plan', 403, 'admin-required')
        if not _term.TERM_SESSION_ID.fullmatch(session_id):
            raise refuse('invalid terminal session id', 400, 'bad-body')
        body = handler._term_read_json(_plans.plan_spec_body(), action, user)
        if body is None:
            return None
        store = _auth.read_store()  # as it is after the body: a logout or a removal can come while it is on its way
        if handler.authed(store) != user:
            raise refuse('log in to use terminals', 401, 'unauthenticated')
        if _auth.role_of(store, user) != 'admin':
            raise refuse('only an admin sends a spec to Plan', 403, 'admin-required')
        _, grant = handler._term_post_grant(store)
        if not _body_ok(body):
            raise refuse('Check the project, the .md file or text, and the plan and its revision.', 400, 'bad-body')
        preview = body.get('preview', False)
        got = (_preview if preview else _submit)(handler, grant['user'], session_id, body)
    except _auth.Refused as e:
        handler._term_audit(action, user, result='refused', status=e.code, reason=_term._term_refusal_reason(e), sessionId=session_id)
        return handler.reply(e.code, str(e), _NO_STORE)
    if got is None:  # the host's own refusal, sent by plan_record() or plan_host()
        handler._term_audit(action, user, grant['user'], result='refused', reason='host-refused', sessionId=session_id)
        return None
    handler._term_audit(action, user, grant['user'], result='ok', mode=grant['mode'], sessionId=session_id, preview=preview,
                        **({} if preview else {'repo': got['repo'], 'plan': got['plan'], 'rev': got['rev'], 'updated': got['updated']}))
    return handler.json_reply(200 if preview else 201, got, _NO_STORE)
