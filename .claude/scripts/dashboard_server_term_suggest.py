# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: GET /api/terms/<id>/suggest?kind=file|command|builtin&q=... for tracked-file (@)
# and CLI-aware command/skill (/) autocomplete, and the CLI's own commands (/ Commands), behind terminal grant
# authorization.
import os
import re
import stat
import subprocess
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_term as _term
import dashboard_server_term_chat_norm as _chat_norm
import dashboard_server_term_command_menu as _menu
import dashboard_server_term_host as _term_host
import dashboard_server_term_lane as _term_lane
from dashboard_term_state import _sanitize_agent_text

SUGGEST_MAX_QUERY_LEN = 200
SUGGEST_DEFAULT_LIMIT = 50
SUGGEST_MAX_LIMIT = 100
SUGGEST_GIT_TIMEOUT = 5
SUGGEST_GIT_MAX_BYTES = 4 * 1024 * 1024
SUGGEST_MAX_FILE_CANDIDATES = 20000
SUGGEST_MAX_SKILL_BYTES = 4096
SUGGEST_MAX_SKILL_FILES = 500
_CMD_NAME_RE = re.compile(_menu.CMD_NAME)
_FRONTMATTER_KV_RE = re.compile(r'^([a-zA-Z0-9_-]+)\s*:\s*(.*)$')

_SKILL_TRIGGER_PREFIX = {
    'claude': '/',
    'codex': '$',
    'opencode': '/',
    'antigravity': '/',
}


def _parse_suggest_query(query):
    """Strict allowlist parser for GET /api/terms/<id>/suggest?kind=file|command[&q=...][&limit=1..100] and
    ?kind=builtin[&q=...], whose list is never cut."""
    if not query:
        return None
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return None
    keys = set(q)
    if not ({'kind'} <= keys <= {'kind', 'q', 'limit'}):
        return None
    if len(q['kind']) != 1 or q['kind'][0] not in ('file', 'command', 'builtin'):
        return None
    if q['kind'][0] == 'builtin' and 'limit' in q:
        return None
    raw_q = ''
    if 'q' in q:
        if len(q['q']) != 1:
            return None
        raw_q = q['q'][0]
        if len(raw_q) > SUGGEST_MAX_QUERY_LEN or _base.CONTROL_CHAR.search(raw_q):
            return None
    limit = SUGGEST_DEFAULT_LIMIT
    if 'limit' in q:
        if len(q['limit']) != 1:
            return None
        raw_lim = q['limit'][0]
        if not (raw_lim.isascii() and raw_lim.isdigit()):
            return None
        limit = int(raw_lim)
        if limit < 1 or limit > SUGGEST_MAX_LIMIT:
            return None
    return {'kind': q['kind'][0], 'q': raw_q, 'limit': limit}


def _git_run(cwd, args, *, timeout=SUGGEST_GIT_TIMEOUT, max_bytes=SUGGEST_GIT_MAX_BYTES):
    """Run a bounded read-only git command in cwd and return stdout bytes."""
    env = {**os.environ, 'LC_ALL': 'C', 'GIT_OPTIONAL_LOCKS': '0'}
    proc = subprocess.run(
        ['git', '-C', cwd, *args],
        capture_output=True,
        timeout=timeout,
        env=env,
        check=False,
    )
    if proc.returncode != 0:
        return None
    if max_bytes is not None and len(proc.stdout) > max_bytes:
        return proc.stdout[:max_bytes], True
    return proc.stdout, False


def _is_ancestor_dir(parent_path, child_path):
    """Verify parent_path is an ancestor (or same directory) of child_path by walking dir_fd inodes with O_NOFOLLOW."""
    flags = os.O_RDONLY | getattr(os, 'O_DIRECTORY', 0) | getattr(os, 'O_NOFOLLOW', 0)
    try:
        target_fd = os.open(parent_path, flags)
    except OSError:
        return False
    try:
        target_st = os.fstat(target_fd)
        target_id = (target_st.st_dev, target_st.st_ino)
        cur_fd = os.open(child_path, flags)
        try:
            while True:
                cur_st = os.fstat(cur_fd)
                cur_id = (cur_st.st_dev, cur_st.st_ino)
                if cur_id == target_id:
                    return True
                parent_fd = os.open('..', flags, dir_fd=cur_fd)
                parent_st = os.fstat(parent_fd)
                os.close(cur_fd)
                cur_fd = parent_fd
                if (parent_st.st_dev, parent_st.st_ino) == cur_id:
                    return False
        finally:
            os.close(cur_fd)
    except OSError:
        return False
    finally:
        os.close(target_fd)


def verify_pane_worktree(cwd, repo=None):
    """Verify cwd is a real non-symlink directory inside a git worktree matching repo when recorded locally.
    Returns the canonical worktree root path, or raises Refused."""
    import dashboard_server_term_grants as _grants
    refuse = _grants._term_refuse
    if not (isinstance(cwd, str) and os.path.isabs(cwd) and not _base.CONTROL_CHAR.search(cwd)):
        raise refuse('session has no valid working directory', 409, 'invalid-worktree')
    clean = cwd.rstrip('/') or '/'
    if '..' in clean.split('/'):
        raise refuse('session working directory cannot contain ".."', 409, 'invalid-worktree')
    try:
        st = os.lstat(clean)
    except FileNotFoundError:
        raise refuse(f'session folder does not exist: {clean}', 409, 'folder-missing') from None
    except OSError:
        raise refuse('session folder could not be read', 409, 'invalid-worktree') from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise refuse('session folder is not a regular directory', 409, 'invalid-worktree')
    try:
        top_res = _git_run(clean, ['rev-parse', '--show-toplevel'])
        cd_res = _git_run(clean, ['rev-parse', '--path-format=absolute', '--git-common-dir'])
    except (OSError, subprocess.TimeoutExpired):
        raise refuse('could not verify session git worktree', 502, 'git-failed') from None
    if top_res is None or cd_res is None:
        raise refuse('session folder is not a git worktree', 409, 'invalid-worktree')
    toplevel = top_res[0].decode('utf-8', errors='strict').strip()
    common_dir = cd_res[0].decode('utf-8', errors='strict').strip()
    if not toplevel or not os.path.isabs(toplevel) or not os.path.isdir(toplevel):
        raise refuse('could not resolve git worktree root', 409, 'invalid-worktree')
    if not _is_ancestor_dir(toplevel, clean):
        raise refuse('session folder escapes git worktree root', 403, 'invalid-worktree')
    if repo:
        _, checkouts = _term_lane._term_local_repo_checkouts()
        main_dir = dict(checkouts).get(repo)
        if main_dir:
            try:
                main_cd = _git_run(main_dir, ['rev-parse', '--path-format=absolute', '--git-common-dir'])
            except (OSError, subprocess.TimeoutExpired):
                main_cd = None
            if main_cd is not None:
                expected_cd = main_cd[0].decode('utf-8', errors='strict').strip()
                if expected_cd and os.path.realpath(common_dir) != os.path.realpath(expected_cd):
                    raise refuse('session worktree does not match the project repository', 403, 'invalid-worktree')
    return toplevel


def _safe_rel_tracked_path(raw_path):
    if not raw_path or raw_path.startswith(('/', '\\')):
        return False
    if _base.CONTROL_CHAR.search(raw_path):
        return False
    return '..' not in raw_path.replace('\\', '/').split('/')


def _rank_match(text, q_low):
    low = text.lower()
    base = os.path.basename(low)
    if not q_low:
        return (0, low)
    if base == q_low:
        return (0, low)
    if base.startswith(q_low):
        return (1, low)
    if low.startswith(q_low):
        return (2, low)
    return (3, low)


def list_tracked_files(toplevel, query='', limit=SUGGEST_DEFAULT_LIMIT):
    """Return bounded, ranked tracked-only files from `git ls-files -z --cached` in toplevel."""
    import dashboard_server_term_grants as _grants
    try:
        res = _git_run(toplevel, ['ls-files', '-z', '--cached'])
    except subprocess.TimeoutExpired:
        raise _grants._term_refuse('tracked-file search timed out', 504, 'git-timeout') from None
    except OSError as exc:
        raise _grants._term_refuse(f'could not list tracked files: {exc}', 502, 'git-failed') from None
    if res is None:
        raise _grants._term_refuse('could not list tracked files in worktree', 502, 'git-failed')
    raw, bytes_cut = res
    if bytes_cut:
        last_nul = raw.rfind(b'\x00')
        raw = raw[:last_nul] if last_nul >= 0 else b''
    q_low = query.lower()
    matches = []
    seen = set()
    truncated = bytes_cut
    for idx, entry in enumerate(raw.split(b'\x00')):
        if idx >= SUGGEST_MAX_FILE_CANDIDATES:
            truncated = True
            break
        if not entry:
            continue
        try:
            rel = entry.decode('utf-8')
        except UnicodeDecodeError:
            continue
        if not _safe_rel_tracked_path(rel) or rel in seen:
            continue
        seen.add(rel)
        if q_low and q_low not in rel.lower():
            continue
        matches.append(rel)
    matches.sort(key=lambda p: _rank_match(p, q_low))
    if len(matches) > limit:
        truncated = True
        matches = matches[:limit]
    items = [{'value': p, 'label': p, 'path': p} for p in matches]
    return items, truncated


def _read_frontmatter_info(path):
    """Read bounded YAML frontmatter name/description from a regular non-symlink markdown file."""
    nofollow = getattr(os, 'O_NOFOLLOW', 0)
    try:
        fd = os.open(path, os.O_RDONLY | nofollow)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None
        with os.fdopen(fd, 'rb') as f:
            fd = -1
            raw = f.read(SUGGEST_MAX_SKILL_BYTES)
    except OSError:
        return None
    finally:
        if fd >= 0:
            os.close(fd)
    text = raw.decode('utf-8', errors='replace')
    info = {}
    lines = text.splitlines()
    if lines and lines[0].strip() == '---':
        for line in lines[1:]:
            if line.strip() == '---':
                break
            m = _FRONTMATTER_KV_RE.match(line)
            if not m:
                continue
            key, val = m.group(1).lower(), m.group(2).strip()
            if key in ('name', 'description') and val:
                if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
                    val = val[1:-1]
                info[key] = _sanitize_agent_text(val, max_bytes=160)
    elif lines:
        for line in lines[:5]:
            s = line.strip()
            if s and not s.startswith('#'):
                info['description'] = _sanitize_agent_text(s, max_bytes=160)
                break
    return info


def _iter_safe_dir_entries(folder):
    """Yield DirEntry objects only if folder itself is an existing non-symlink directory."""
    try:
        st = os.lstat(folder)
    except OSError:
        return
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        return
    try:
        with os.scandir(folder) as it:
            yield from it
    except OSError:
        return


def _scan_command_md_dir(folder, *, source, native_clis, cli, prefix=''):
    """Discover *.md command definitions inside folder (non-symlink regular files)."""
    out = []
    if not folder:
        return out
    for entry in sorted(_iter_safe_dir_entries(folder), key=lambda e: e.name):
        if len(out) >= SUGGEST_MAX_SKILL_FILES:
            break
        if entry.is_symlink() or not entry.name.endswith('.md'):
            continue
        if not entry.is_file(follow_symlinks=False):
            continue
        stem = entry.name[:-3]
        name = f'{prefix}{stem}' if prefix else stem
        if not _CMD_NAME_RE.fullmatch(name) or _base.CONTROL_CHAR.search(name):
            continue
        info = _read_frontmatter_info(entry.path)
        if info is None:
            continue
        desc = info.get('description') or ''
        native = cli in native_clis
        trigger = f'/{name}'
        insert = trigger if native else (f'{name}: {desc}' if desc else name)
        out.append({
            'name': name,
            'label': trigger if native else name,
            'kind': 'command',
            'source': source,
            'description': desc,
            'native': native,
            'trigger': trigger,
            'insert': insert,
        })
    return out


def _scan_skills_dir(folder, *, source, native_clis, cli):
    """Discover <skill>/SKILL.md entries inside folder (non-symlink regular files)."""
    out = []
    if not folder:
        return out
    for entry in sorted(_iter_safe_dir_entries(folder), key=lambda e: e.name):
        if len(out) >= SUGGEST_MAX_SKILL_FILES:
            break
        if entry.is_symlink() or not entry.is_dir(follow_symlinks=False):
            continue
        skill_md = os.path.join(entry.path, 'SKILL.md')
        info = _read_frontmatter_info(skill_md)
        if info is None:
            continue
        name = info.get('name') or entry.name
        if not _CMD_NAME_RE.fullmatch(name) or _base.CONTROL_CHAR.search(name):
            continue
        desc = info.get('description') or ''
        native = cli in native_clis
        trig_prefix = _SKILL_TRIGGER_PREFIX.get(cli, '/') if native else '/'
        trigger = f'{trig_prefix}{name}'
        insert = trigger if native else (f'Use skill {name}: {desc}' if desc else f'Use skill {name}')
        out.append({
            'name': name,
            'label': trigger if native else name,
            'kind': 'skill',
            'source': source,
            'description': desc,
            'native': native,
            'trigger': trigger,
            'insert': insert,
        })
    return out


def _skill_roots(toplevel):
    home = os.path.expanduser('~')
    claude_cfg = _chat_norm._claude_config_dir()
    codex_home = os.environ.get('CODEX_HOME') or os.path.join(home, '.codex')
    xdg_cfg = os.environ.get('XDG_CONFIG_HOME') or os.path.join(home, '.config')
    plugin_cmds = os.path.join(_control.PLUGIN_ROOT, 'commands')
    agy_dir = os.environ.get('ANTIGRAVITY_APP_DATA_DIR') or os.path.join(home, '.gemini', 'antigravity-cli')
    return (
        ('cmd', os.path.join(toplevel, '.claude', 'commands'), 'project', frozenset({'claude'})),
        ('cmd', plugin_cmds, 'plugin', frozenset({'claude'})),
        ('cmd', os.path.join(claude_cfg, 'commands'), 'user', frozenset({'claude'})),
        ('cmd', os.path.join(codex_home, 'prompts'), 'user', frozenset({'codex'})),
        ('cmd', os.path.join(xdg_cfg, 'opencode', 'commands'), 'user', frozenset({'opencode'})),
        ('skill', os.path.join(toplevel, '.claude', 'skills'), 'project', frozenset({'claude'})),
        ('skill', os.path.join(toplevel, '.agents', 'skills'), 'project', frozenset({'claude', 'codex', 'opencode', 'antigravity'})),
        ('skill', os.path.join(claude_cfg, 'skills'), 'user', frozenset({'claude'})),
        ('skill', os.path.join(codex_home, 'skills'), 'user', frozenset({'codex'})),
        ('skill', os.path.join(xdg_cfg, 'opencode', 'skills'), 'user', frozenset({'opencode'})),
        ('skill', os.path.join(agy_dir, 'skills'), 'user', frozenset({'antigravity'})),
        ('skill', os.path.join(home, '.agents', 'skills'), 'user', frozenset({'claude', 'codex', 'opencode', 'antigravity'})),
    )


_SOURCE_RANK = {'project': 0, 'plugin': 1, 'user': 2, 'builtin': 3}


def _scan_commands(cli, toplevel):
    """Discover project/plugin/user commands & skills for cli, marking native: true|false."""
    found = []
    for rtype, folder, source, native_clis in _skill_roots(toplevel):
        if rtype == 'cmd':
            prefix = 'conveyor-belt:' if source == 'plugin' else ''
            found.extend(_scan_command_md_dir(folder, source=source, native_clis=native_clis, cli=cli, prefix=prefix))
        else:
            found.extend(_scan_skills_dir(folder, source=source, native_clis=native_clis, cli=cli))
    return found


def _builtin_items(menu, scanned):
    """The rows of the CLI's menu, in its order, without the user's and plugins' skills and command files. The menu is
    read outside each project, so a row with the name of a project's file is the CLI's own command."""
    files = {item['trigger'] for item in scanned if item['native'] and item['source'] != 'project'}
    return [{
        'name': name,
        'label': f'/{name}',
        'kind': 'command',
        'source': 'builtin',
        'description': desc,
        'native': True,
        'trigger': f'/{name}',
        'insert': f'/{name}',
    } for name, desc in menu if f'/{name}' not in files]


def _matches(item, q_low):
    return q_low in f"{item['name']} {item['description']}".lower()


def _session_foreman_dir(meta):
    """The folder of the Foreman whose private profile the session's CLI uses, or None for the user's own profile."""
    if _chat_norm._resolve_chat_source(meta) != 'foreman':
        return None
    import dashboard_server_term_chat as _term_chat
    import dashboard_server_term_grants as _grants
    folder = _term_chat._local_resolve_foreman_dir(meta)
    if not folder:
        raise _grants._term_refuse('could not find the folder of this Foreman, which has its private CLI profile', 502,
                                   'menu-read-failed')
    return folder


def list_builtin_commands(cli, toplevel, query='', foreman_dir=None):
    """All of the CLI's own commands that match query. The first call for a CLI version reads the CLI's menu."""
    q_low = query.lstrip('/').lower()
    menu = _menu.builtin_commands(cli, foreman_dir)
    items = [it for it in _builtin_items(menu, _scan_commands(cli, toplevel)) if _matches(it, q_low)]
    items.sort(key=lambda it: not it['name'].lower().startswith(q_low))
    return items


def list_cli_commands(cli, toplevel, query='', limit=SUGGEST_DEFAULT_LIMIT):
    """List project/plugin/user commands & skills for cli, and the CLI's own commands when a list of them is kept."""
    scanned = _scan_commands(cli, toplevel)
    candidates = scanned + _builtin_items(_menu.kept_commands(cli), scanned)
    # Deduplicate by (kind, name), preferring native=True and closer scope.
    best = {}
    for item in candidates:
        key = (item['kind'], item['name'].lower())
        rank = (0 if item['native'] else 1, _SOURCE_RANK.get(item['source'], 9))
        prev = best.get(key)
        if prev is None or rank < prev[0]:
            best[key] = (rank, item)
    q_low = query.lstrip('/$').lower()
    items = [item for _, item in best.values() if _matches(item, q_low)]
    items.sort(key=lambda it: (
        0 if it['native'] else 1,
        0 if (not q_low or it['name'].lower().startswith(q_low)) else 1,
        _SOURCE_RANK.get(it['source'], 9),
        it['name'].lower(),
    ))
    truncated = len(items) > limit
    return items[:limit], truncated


def handle_get_suggest(handler, path):
    """GET /api/terms/<id>/suggest?kind=file|command|builtin[&q=...][&limit=...]."""
    session_id = _term._term_subpath_session_id(path, '/suggest')
    if session_id is None:
        return handler.send_error(404)
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler._term_audit('term-suggest', '-', result='refused', status=401, reason='unauthenticated')
        return handler.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
    grant = handler._terms_check_read_auth('term-suggest', user, store, session_id)
    if grant is None:
        return None
    params = _parse_suggest_query(urllib.parse.urlsplit(handler.path).query)
    if params is None:
        handler._term_audit('term-suggest', user, grant['user'], result='refused', status=400,
                            reason='bad-body', sessionId=session_id)
        return handler.reply(400, 'invalid suggest query parameters', {'Cache-Control': 'no-store'})
    if _term_host.term_is_remote_session_id(session_id):
        handler._term_audit('term-suggest', user, grant['user'], result='refused', status=400,
                            reason='remote-unsupported', sessionId=session_id)
        return handler.reply(400, 'suggestions are not supported for remote sessions', {'Cache-Control': 'no-store'})
    try:
        run = _term.term_tmux_run('display-message', '-p', '-t', f'={session_id}:', _chat_norm.TERM_CHAT_PANE_FMT)
        _term._term_check_tmux_rc(run, session_id, 'could not inspect terminal session')
        meta = _chat_norm._parse_pane_meta(run.stdout)
        if meta is None:
            handler._term_audit('term-suggest', user, grant['user'], result='refused', status=404,
                                reason='not-found', sessionId=session_id)
            return handler.reply(404, f'terminal session not found: {session_id}', {'Cache-Control': 'no-store'})
        toplevel = verify_pane_worktree(meta.get('cwd'), repo=meta.get('repo'))
        if params['kind'] == 'file':
            items, truncated = list_tracked_files(toplevel, params['q'], params['limit'])
            payload = {
                'kind': 'file',
                'sessionId': session_id,
                'query': params['q'],
                'items': items,
                'truncated': truncated,
            }
        else:
            eff_cli = meta.get('foremanCli') or meta.get('cli') or ''
            if eff_cli not in _chat_norm.TERM_CHAT_CLIS:
                handler._term_audit('term-suggest', user, grant['user'], result='refused', status=400,
                                    reason='cli-unsupported', sessionId=session_id)
                return handler.reply(400, 'command suggestions require an AI CLI session', {'Cache-Control': 'no-store'})
            if params['kind'] == 'builtin':
                items = list_builtin_commands(eff_cli, toplevel, params['q'], _session_foreman_dir(meta))
                truncated = False
            else:
                items, truncated = list_cli_commands(eff_cli, toplevel, params['q'], params['limit'])
            payload = {
                'kind': params['kind'],
                'sessionId': session_id,
                'cli': eff_cli,
                'query': params['q'],
                'items': items,
                'truncated': truncated,
            }
    except _auth.Refused as exc:
        handler._term_audit('term-suggest', user, grant['user'], result='refused', status=exc.code,
                            reason=_term._term_refusal_reason(exc), sessionId=session_id)
        return handler.reply(exc.code, str(exc), {'Cache-Control': 'no-store'})
    handler._term_audit('term-suggest', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, kind=params['kind'], count=len(items), truncated=truncated)
    return handler.json_reply(200, payload, {'Cache-Control': 'no-store'})
