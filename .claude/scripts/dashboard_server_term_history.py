# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: owner-scoped SQLite session registry, cross-CLI Session History search
# (GET /api/terms/history/search), and verified native resume (POST /api/terms/history/<ref>/resume).
import hashlib
import os
import re
import shlex
import shutil
import sqlite3
import stat
import sys
import threading
import time
import urllib.parse
from contextlib import closing

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_project_checkout as _project_checkout
import dashboard_server_term as _term
import dashboard_server_term_chat_msg as _chat_msg
import dashboard_server_term_chat_norm as _chat_norm
import dashboard_server_term_create as _term_create
import dashboard_server_term_file as _term_file
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_history_scan as _scan
import dashboard_server_term_lane as _term_lane
import dashboard_server_term_policy as _term_policy
import dashboard_server_term_suggest as _term_suggest
from dashboard_term_state import _sanitize_agent_text

HISTORY_RESUME_RE = re.compile(r'^/api/terms/history/([A-Za-z0-9_-]{6,64})/resume$')
HISTORY_REF_RE = re.compile(r'^[A-Za-z0-9_-]{6,64}$')
HISTORY_RESUME_BODY_MAX = 1024
HISTORY_MAX_QUERY_LEN = 200
HISTORY_DEFAULT_LIMIT = 50
HISTORY_MAX_LIMIT = 100
HISTORY_MAX_SCAN_CANDIDATES = _scan.HISTORY_MAX_SCAN_CANDIDATES
HISTORY_MAX_SCAN_SECONDS = 5.0
HISTORY_MAX_CHAT_BYTES = 128 * 1024
_RESUME_ALLOWED_KEYS = frozenset({'mode', 'model', 'effort'})
_DB_LOCK = threading.Lock()
_SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS managed_sessions (
    ref TEXT PRIMARY KEY,
    owner TEXT NOT NULL,
    host TEXT NOT NULL,
    project TEXT NOT NULL,
    lane TEXT NOT NULL,
    cli TEXT NOT NULL,
    native_session_id TEXT,
    worktree TEXT,
    term_session_id TEXT,
    last_seen REAL NOT NULL,
    status TEXT NOT NULL,
    title TEXT
);
CREATE INDEX IF NOT EXISTS idx_managed_owner_project
    ON managed_sessions (owner, project, last_seen DESC);
CREATE TABLE IF NOT EXISTS discovered_refs (
    ref TEXT PRIMARY KEY,
    owner TEXT NOT NULL,
    host TEXT NOT NULL,
    project TEXT NOT NULL,
    lane TEXT NOT NULL,
    cli TEXT NOT NULL,
    native_session_id TEXT,
    worktree TEXT,
    transcript_path TEXT,
    discovered_at REAL NOT NULL,
    source TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_discovered_owner
    ON discovered_refs (owner, discovered_at DESC);
"""


def _registry_path():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-term-history.sqlite3')


def _open_registry():
    """Open (and initialize if needed) the private 0600 SQLite session registry, refusing symlinks."""
    path = _registry_path()
    parent = os.path.dirname(path)
    os.makedirs(parent, mode=0o700, exist_ok=True)
    if os.path.lexists(path):
        st = os.lstat(path)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise ValueError('session registry path must be a regular file')
    db = sqlite3.connect(path, timeout=5.0)
    db.row_factory = sqlite3.Row
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass
    db.executescript(_SCHEMA_SQL)
    return db


def _make_ref(prefix, *parts):
    h = hashlib.sha256('\0'.join(str(p or '') for p in parts).encode('utf-8')).hexdigest()[:20]
    return f'{prefix}-{h}'


def _valid_dir(path):
    if not (isinstance(path, str) and os.path.isabs(path) and not _base.CONTROL_CHAR.search(path)):
        return False
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return not stat.S_ISLNK(st.st_mode) and stat.S_ISDIR(st.st_mode)


def _normalize_lane(kind):
    return kind if kind in ('lane-fast', 'lane-research', 'foreman', 'shell-local', 'shell-host') else (kind or 'external')


def _normalize_cli(cli):
    if cli in _chat_norm.TERM_CHAT_CLIS:
        return cli
    return cli if cli in ('shell-local', 'shell-host') else (cli or 'shell')


_lane_run_mod = _scan._lane_run_mod


def _host_config():
    try:
        raw_host = _term_lane._control.host_file()
        host_path = _term_lane._control.host_path()
    except ValueError:
        return {}, ''
    return (raw_host if isinstance(raw_host, dict) else {}), (host_path or '')


def _lane_paths_for_repo(repo, main_real, raw_host, host_path):
    """Return (fast_real_or_None, research_real_or_None) honoring host.json lane overrides and lanesDir."""
    fast_cand = None
    try:
        fast_cand = _term_lane._term_lane_override(raw_host, repo, 'fast', 'Fast lane')
    except _auth.Refused:
        fast_cand = None
    if not fast_cand and main_real:
        d = raw_host.get('lanesDir') if isinstance(raw_host, dict) else None
        m = main_real.rstrip('/') or '/'
        if isinstance(d, str) and d:
            parent = _term_lane._term_foreman._term_expand_tilde(d)
        else:
            parent = os.path.dirname(m) or '/'
        fast_cand = os.path.join(parent, f'{os.path.basename(m)}-fast-lane')
    res_cand = None
    try:
        res_cand = _term_lane._term_lane_override(raw_host, repo, 'research', 'Research lane')
    except _auth.Refused:
        res_cand = None
    if not res_cand and main_real:
        res_cand, _ = _term_lane._term_research_folder(raw_host, host_path, main_real, repo)
    fast_real = os.path.realpath(fast_cand) if _valid_dir(fast_cand) else None
    res_real = os.path.realpath(res_cand) if _valid_dir(res_cand) else None
    return fast_real, res_real


def _classify_discovered_lane(repo, worktree, *, main_real=None, raw_host=None, host_path=None):
    """Classify a discovered transcript's worktree as lane-research, lane-fast, or local."""
    if not worktree:
        return 'local'
    if raw_host is None or host_path is None:
        raw_host, host_path = _host_config()
    if main_real is None:
        _, checkouts = _term_lane._term_local_repo_checkouts()
        main_real = dict(checkouts).get(repo)
    fast_real, res_real = _lane_paths_for_repo(repo, main_real, raw_host, host_path)
    if res_real and _term_suggest._is_ancestor_dir(res_real, worktree):
        return 'lane-research'
    if fast_real and _term_suggest._is_ancestor_dir(fast_real, worktree):
        return 'lane-fast'
    return 'local'


def _upsert_managed(db, *, owner, host, project, lane, cli, native_session_id, worktree, term_session_id,
                    last_seen, status, title, default_wt_fn=None):
    existing_native = None
    orphan = None
    if native_session_id:
        existing_native = db.execute(
            """SELECT ref, worktree, title FROM managed_sessions
               WHERE owner = ? AND host = ? AND project = ? AND lane = ? AND cli = ? AND native_session_id = ?""",
            (owner, host, project, lane, cli, native_session_id),
        ).fetchone()
    if term_session_id:
        orphan = db.execute(
            """SELECT ref, worktree, title FROM managed_sessions
               WHERE owner = ? AND host = ? AND project = ? AND lane = ? AND cli = ?
                 AND term_session_id = ? AND (native_session_id IS NULL OR native_session_id = '')
               ORDER BY last_seen DESC LIMIT 1""",
            (owner, host, project, lane, cli, term_session_id),
        ).fetchone()
    if existing_native is not None:
        eff_wt = worktree or (orphan['worktree'] if orphan else None) or existing_native['worktree']
        if not eff_wt and default_wt_fn is not None:
            eff_wt = default_wt_fn()
        eff_title = title or (orphan['title'] if orphan else None) or existing_native['title']
        db.execute(
            """UPDATE managed_sessions
               SET term_session_id = COALESCE(NULLIF(?, ''), term_session_id),
                   worktree = COALESCE(NULLIF(?, ''), worktree),
                   last_seen = MAX(last_seen, ?),
                   status = ?,
                   title = COALESCE(NULLIF(?, ''), title)
               WHERE ref = ?""",
            (term_session_id or None, eff_wt or None, float(last_seen), status, eff_title or None,
             existing_native['ref']),
        )
        if orphan is not None and orphan['ref'] != existing_native['ref']:
            db.execute('DELETE FROM managed_sessions WHERE ref = ?', (orphan['ref'],))
        return existing_native['ref']
    if native_session_id and orphan is not None:
        eff_wt = worktree or orphan['worktree']
        if not eff_wt and default_wt_fn is not None:
            eff_wt = default_wt_fn()
        eff_title = title or orphan['title']
        db.execute(
            """UPDATE managed_sessions
               SET native_session_id = ?,
                   worktree = COALESCE(NULLIF(?, ''), worktree),
                   last_seen = MAX(last_seen, ?),
                   status = ?,
                   title = COALESCE(NULLIF(?, ''), title)
               WHERE ref = ?""",
            (native_session_id, eff_wt or None, float(last_seen), status, eff_title or None, orphan['ref']),
        )
        return orphan['ref']
    if not native_session_id and term_session_id:
        existing_term = orphan or db.execute(
            """SELECT ref, worktree, title FROM managed_sessions
               WHERE owner = ? AND host = ? AND project = ? AND lane = ? AND cli = ? AND term_session_id = ?
               ORDER BY last_seen DESC LIMIT 1""",
            (owner, host, project, lane, cli, term_session_id),
        ).fetchone()
        if existing_term is not None:
            eff_wt = worktree or existing_term['worktree']
            if not eff_wt and default_wt_fn is not None:
                eff_wt = default_wt_fn()
            db.execute(
                """UPDATE managed_sessions
                   SET worktree = COALESCE(NULLIF(?, ''), worktree),
                       last_seen = MAX(last_seen, ?),
                       status = ?,
                       title = COALESCE(NULLIF(?, ''), title)
                   WHERE ref = ?""",
                (eff_wt or None, float(last_seen), status, title or None, existing_term['ref']),
            )
            return existing_term['ref']
    eff_wt = worktree
    if not eff_wt and default_wt_fn is not None:
        eff_wt = default_wt_fn()
    ref_key = native_session_id or term_session_id or f'{project}:{lane}:{cli}'
    ref = _make_ref('ms', owner, host, project, lane, cli, ref_key)
    db.execute(
        """
        INSERT INTO managed_sessions
            (ref, owner, host, project, lane, cli, native_session_id, worktree, term_session_id, last_seen, status, title)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(ref) DO UPDATE SET
            native_session_id = COALESCE(NULLIF(excluded.native_session_id, ''), managed_sessions.native_session_id),
            worktree = COALESCE(NULLIF(excluded.worktree, ''), managed_sessions.worktree),
            term_session_id = COALESCE(NULLIF(excluded.term_session_id, ''), managed_sessions.term_session_id),
            last_seen = MAX(managed_sessions.last_seen, excluded.last_seen),
            status = excluded.status,
            title = COALESCE(NULLIF(excluded.title, ''), managed_sessions.title)
        """,
        (ref, owner, host, project, lane, cli, native_session_id or None, eff_wt or None,
         term_session_id or None, float(last_seen), status, title or None),
    )
    return ref


def record_session(session, *, owner=None, worktree=None, status='live', last_seen=None):
    """Record a Conveyor-managed terminal session in the SQLite registry."""
    if not isinstance(session, dict):
        return None
    eff_owner = owner or session.get('owner')
    project = session.get('repo')
    if not (isinstance(eff_owner, str) and eff_owner and isinstance(project, str) and project):
        return None
    host = str(session.get('host') or _term_file.term_local_host() or 'local')
    lane = _normalize_lane(session.get('kind'))
    cli = _normalize_cli(session.get('cli') or ('shell-host' if lane == 'shell-host' else 'shell-local'))
    native_sid = session.get('agentSessionId') or None
    term_sid = session.get('id') or None
    now_ts = time.time() if last_seen is None else float(last_seen)
    title = _sanitize_agent_text(session.get('label') or '', max_bytes=120) or None
    eff_wt = worktree or session.get('cwd') or None
    if not eff_wt:
        eff_wt = _default_worktree_for(project, lane)
    try:
        with _DB_LOCK, closing(_open_registry()) as db:
            ref = _upsert_managed(
                db, owner=eff_owner, host=host, project=project, lane=lane, cli=cli,
                native_session_id=native_sid, worktree=eff_wt, term_session_id=term_sid,
                last_seen=now_ts, status=status, title=title,
            )
            db.commit()
            return ref
    except (sqlite3.Error, OSError, ValueError) as exc:
        print(f'dashboard: session registry write failed: {exc}', file=sys.stderr, flush=True)
        return None


def record_observed_sessions(rows):
    """Record sessions observed during status polling without failing the caller."""
    if not rows:
        return
    now_ts = time.time()
    wt_ctx = {}

    def _lazy_default_wt(project, lane):
        if 'data' not in wt_ctx:
            _, checkouts = _term_lane._term_local_repo_checkouts()
            raw_host, host_path = _host_config()
            wt_ctx['data'] = (dict(checkouts), raw_host, host_path)
        return _default_worktree_for(project, lane, ctx=wt_ctx['data'])

    try:
        with _DB_LOCK, closing(_open_registry()) as db:
            for row in rows:
                if not isinstance(row, dict):
                    continue
                owner = row.get('owner')
                project = row.get('repo')
                if not (isinstance(owner, str) and owner and isinstance(project, str) and project):
                    continue
                host = str(row.get('host') or _term_file.term_local_host() or 'local')
                lane = _normalize_lane(row.get('kind'))
                cli = _normalize_cli(row.get('cli') or 'shell-local')
                status = 'dead' if row.get('dead') else 'live'
                title = _sanitize_agent_text(row.get('label') or '', max_bytes=120) or None
                _upsert_managed(
                    db, owner=owner, host=host, project=project, lane=lane, cli=cli,
                    native_session_id=row.get('agentSessionId') or None,
                    worktree=row.get('cwd') or None,
                    term_session_id=row.get('id') or None,
                    last_seen=now_ts, status=status, title=title,
                    default_wt_fn=lambda p=project, l=lane: _lazy_default_wt(p, l),
                )
            db.commit()
    except (sqlite3.Error, OSError, ValueError) as exc:
        print(f'dashboard: session registry observation write failed: {exc}', file=sys.stderr, flush=True)


def _default_worktree_for(repo, lane, *, ctx=None):
    if ctx is None:
        _, checkouts = _term_lane._term_local_repo_checkouts()
        raw_host, host_path = _host_config()
        main_map = dict(checkouts)
    else:
        main_map, raw_host, host_path = ctx
    main = main_map.get(repo)
    if lane == 'lane-fast':
        fast_real, _ = _lane_paths_for_repo(repo, main, raw_host, host_path)
        return fast_real
    if lane == 'lane-research':
        _, res_real = _lane_paths_for_repo(repo, main, raw_host, host_path)
        return res_real
    return os.path.realpath(main) if main and _valid_dir(main) else None


def _is_owner_or_admin(store, user, policy=None):
    if _auth.role_of(store, user) == 'admin':
        return True
    pol = _term_policy.read_term_policy() if policy is None else policy
    return bool(pol.get('owner') and pol.get('owner') == user)


def _parse_search_query(query):
    """Strict allowlist parser for GET /api/terms/history/search?repo=&q=&scope=managed|all[&limit=N]."""
    if not query:
        return {'repo': None, 'q': '', 'scope': 'managed', 'limit': HISTORY_DEFAULT_LIMIT}
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return None
    if not set(q) <= {'repo', 'q', 'scope', 'limit'}:
        return None
    repo = None
    if 'repo' in q:
        if len(q['repo']) != 1:
            return None
        val = q['repo'][0]
        if val != '':
            if not _base.REPO.fullmatch(val):
                return None
            repo = val
    raw_q = ''
    if 'q' in q:
        if len(q['q']) != 1:
            return None
        raw_q = q['q'][0]
        if len(raw_q) > HISTORY_MAX_QUERY_LEN or _base.CONTROL_CHAR.search(raw_q):
            return None
    scope = 'managed'
    if 'scope' in q:
        if len(q['scope']) != 1 or q['scope'][0] not in ('managed', 'all'):
            return None
        scope = q['scope'][0]
    limit = HISTORY_DEFAULT_LIMIT
    if 'limit' in q:
        if len(q['limit']) != 1:
            return None
        raw_lim = q['limit'][0]
        if not (raw_lim.isascii() and raw_lim.isdigit()):
            return None
        limit = int(raw_lim)
        if limit < 1 or limit > HISTORY_MAX_LIMIT:
            return None
    return {'repo': repo, 'q': raw_q, 'scope': scope, 'limit': limit}


_transcript_roots = _scan._transcript_roots
_repo_checkout_map = _scan._repo_checkout_map
_match_repo_for_cwd = _scan._match_repo_for_cwd
_encode_claude_project = _scan._encode_claude_project


def _scan_local_transcripts(repo_map, roots, owner):
    return _scan._scan_local_transcripts(
        repo_map, roots, owner,
        valid_dir_fn=_valid_dir,
        host_config_fn=_host_config,
        classify_lane_fn=_classify_discovered_lane,
    )


def _live_session_maps():
    by_term_id = {}
    by_native = {}
    try:
        sessions = _term.term_list_sessions(require_service=False)
    except _auth.Refused:
        sessions = []
    for s in sessions:
        if s.get('dead'):
            continue
        sid = s.get('id')
        if sid:
            by_term_id[sid] = s
        nsid = s.get('agentSessionId')
        cli = s.get('cli')
        if nsid and cli:
            by_native[(cli, nsid)] = s
    return by_term_id, by_native


def _cli_supports_native_resume(cli, lane, native_sid):
    if lane in ('lane-research', 'foreman'):
        return False
    if cli not in _chat_norm.TERM_CHAT_CLIS:
        return False
    return bool(native_sid and _chat_msg._safe_session_id(native_sid))


def _classify_capability(row, live_by_term, live_by_native):
    cli = row['cli']
    lane = row['lane']
    native_sid = row.get('nativeSessionId')
    term_sid = row.get('termSessionId')
    live_sess = (live_by_term.get(term_sid) if term_sid else None) or (
        live_by_native.get((cli, native_sid)) if native_sid else None
    )
    is_live = live_sess is not None
    folder_exists = _valid_dir(row.get('worktree'))
    resumable = (not is_live) and folder_exists and _cli_supports_native_resume(cli, lane, native_sid)
    if is_live:
        cap = 'live'
    elif not folder_exists:
        cap = 'folder-missing'
    elif resumable:
        cap = 'resumable'
    else:
        cap = 'fresh-only'
    return {
        'capability': cap,
        'live': is_live,
        'resumable': resumable,
        'freshOnly': (not is_live) and folder_exists and (not resumable),
        'folderMissing': not folder_exists,
        'liveSessionId': live_sess['id'] if is_live else None,
    }


def _read_transcript_preview(row, roots):
    """Read bounded transcript events using dashboard_server_term_chat_norm.read_chat_from_meta()."""
    cli = row.get('cli')
    native_sid = row.get('nativeSessionId')
    if cli not in _chat_norm.TERM_CHAT_CLIS or not native_sid:
        return None
    meta = {
        'paneId': None,
        'kind': row.get('lane') if row.get('lane') in ('foreman', 'lane-fast', 'lane-research') else 'lane-fast',
        'repo': row.get('project'),
        'cli': cli,
        'agentSessionId': native_sid,
        'transcriptPath': row.get('transcriptPath'),
        'foremanDir': None,
        'foremanCli': None,
        'foremanSession': None,
        'cwd': row.get('worktree'),
        'dead': True,
    }
    try:
        return _chat_norm.read_chat_from_meta(
            row.get('termSessionId') or row['ref'],
            meta,
            tail=True,
            claude_roots=roots['claudeRoots'],
            claude_config_dir=roots['claudeCfg'],
            codex_root=roots['codexRoot'],
            opencode_root=roots['opencodeRoot'],
            agy_roots=roots['agyRoots'],
            codex_find_fn=lambda root, sid: _chat_msg._find_codex_rollout(root, sid, _lane_run_mod().rollouts),
            max_bytes=HISTORY_MAX_CHAT_BYTES,
        )
    except (FileNotFoundError, ValueError, sqlite3.Error, OSError):
        return None


def _match_transcript_snippet(chat_res, q_low):
    if not chat_res:
        return False, ''
    events = chat_res.get('events') or []
    for ev in reversed(events):
        if ev.get('kind') not in ('user', 'assistant'):
            continue
        text = str(ev.get('text') or '')
        if not text:
            continue
        if not q_low or q_low in text.lower():
            return True, _sanitize_agent_text(text, max_bytes=160)
    return False, ''


def _save_discovered_refs(rows):
    if not rows:
        return
    now_ts = time.time()
    try:
        with _DB_LOCK, closing(_open_registry()) as db:
            for r in rows:
                db.execute(
                    """
                    INSERT INTO discovered_refs
                        (ref, owner, host, project, lane, cli, native_session_id, worktree, transcript_path, discovered_at, source)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(ref) DO UPDATE SET
                        worktree = excluded.worktree,
                        transcript_path = excluded.transcript_path,
                        discovered_at = excluded.discovered_at
                    """,
                    (r['ref'], r['owner'], r['host'], r['project'], r['lane'], r['cli'],
                     r.get('nativeSessionId'), r.get('worktree'), r.get('transcriptPath'),
                     now_ts, r.get('source') or 'discovered'),
                )
            db.commit()
    except (sqlite3.Error, OSError, ValueError) as exc:
        print(f'dashboard: discovered ref write failed: {exc}', file=sys.stderr, flush=True)


def handle_history_search(handler):
    """GET /api/terms/history/search?repo=&q=&scope=managed|all[&limit=N]."""
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler._term_audit('term-history-search', '-', result='refused', status=401, reason='unauthenticated')
        return handler.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
    grant = _term_grants.term_check_grant(
        handler.headers.get('Cookie', ''), peer_ip=handler.client_address[0],
        host=handler.headers.get('Host', ''), server_port=handler.server.server_address[1],
        origin=handler.headers.get('Origin'), require_origin=False, store=store,
    )
    policy = _term_policy.term_policy_state(store, _term_policy.read_term_policy())
    if grant is None:
        if policy['enabled'] and policy['mode'] == 'local' and _auth.role_of(store, user) != 'admin':
            handler._term_audit('term-history-search', user, result='refused', status=403, reason='admin-required')
            return handler.reply(403, 'admin access is required to use terminals', {'Cache-Control': 'no-store'})
        handler._term_audit('term-history-search', user, result='refused', status=403, reason='grant-required')
        return handler.reply(403, 'terminal access is locked: unlock terminals first', {'Cache-Control': 'no-store'})
    params = _parse_search_query(urllib.parse.urlsplit(handler.path).query)
    if params is None:
        handler._term_audit('term-history-search', user, grant['user'], result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'invalid history search query parameters', {'Cache-Control': 'no-store'})
    scope = params['scope']
    if scope == 'all' and not _is_owner_or_admin(store, user):
        handler._term_audit('term-history-search', user, grant['user'], result='refused', status=403, reason='admin-required')
        return handler.reply(403, 'admin access is required to search all repo sessions', {'Cache-Control': 'no-store'})
    owner = grant['user']
    repo = params['repo']
    q_low = params['q'].lower()
    candidates = []
    seen_native = set()
    try:
        with _DB_LOCK, closing(_open_registry()) as db:
            if repo:
                db_rows = db.execute(
                    """SELECT * FROM managed_sessions WHERE owner = ? AND project = ?
                       ORDER BY last_seen DESC LIMIT ?""",
                    (owner, repo, HISTORY_MAX_SCAN_CANDIDATES),
                ).fetchall()
            else:
                db_rows = db.execute(
                    """SELECT * FROM managed_sessions WHERE owner = ?
                       ORDER BY last_seen DESC LIMIT ?""",
                    (owner, HISTORY_MAX_SCAN_CANDIDATES),
                ).fetchall()
    except (sqlite3.Error, OSError, ValueError) as exc:
        handler._term_audit('term-history-search', user, owner, result='error', status=500, reason='registry-read')
        return handler.reply(500, f'could not read session registry: {exc}', {'Cache-Control': 'no-store'})
    for r in db_rows:
        item = {
            'ref': r['ref'],
            'owner': r['owner'],
            'host': r['host'],
            'project': r['project'],
            'lane': r['lane'],
            'cli': r['cli'],
            'nativeSessionId': r['native_session_id'],
            'worktree': r['worktree'],
            'termSessionId': r['term_session_id'],
            'lastSeen': r['last_seen'],
            'status': r['status'],
            'title': r['title'] or '',
            'source': 'managed',
            'transcriptPath': None,
        }
        candidates.append(item)
        if item['nativeSessionId']:
            seen_native.add((item['cli'], item['nativeSessionId']))
    roots = _transcript_roots()
    to_persist = []
    if scope == 'all':
        repo_map = _repo_checkout_map(repo_filter=repo)
        for disc in _scan_local_transcripts(repo_map, roots, owner):
            key = (disc['cli'], disc['nativeSessionId'])
            if key in seen_native:
                continue
            seen_native.add(key)
            disc['ref'] = _make_ref('ds', owner, disc['host'], disc['project'], disc['cli'], disc['nativeSessionId'])
            candidates.append(disc)
            to_persist.append(disc)
    if to_persist:
        _save_discovered_refs(to_persist)
    candidates.sort(key=lambda c: float(c.get('lastSeen') or 0), reverse=True)
    truncated = len(candidates) > HISTORY_MAX_SCAN_CANDIDATES
    candidates = candidates[:HISTORY_MAX_SCAN_CANDIDATES]
    live_by_term, live_by_native = _live_session_maps()
    deadline = time.monotonic() + HISTORY_MAX_SCAN_SECONDS
    results = []
    scanned = 0
    for cand in candidates:
        if time.monotonic() >= deadline:
            truncated = True
            break
        scanned += 1
        meta_hay = ' '.join([
            cand.get('title') or '',
            cand.get('project') or '',
            cand.get('lane') or '',
            cand.get('cli') or '',
            cand.get('nativeSessionId') or '',
        ]).lower()
        meta_hit = (not q_low) or (q_low in meta_hay)
        snippet = ''
        matched = meta_hit
        if q_low and not meta_hit:
            chat_res = _read_transcript_preview(cand, roots)
            matched, snippet = _match_transcript_snippet(chat_res, q_low)
        elif not q_low and not cand.get('title'):
            chat_res = _read_transcript_preview(cand, roots)
            _, snippet = _match_transcript_snippet(chat_res, '')
        if not matched:
            continue
        cap = _classify_capability(cand, live_by_term, live_by_native)
        results.append({
            'ref': cand['ref'],
            'source': cand['source'],
            'host': cand['host'],
            'project': cand['project'],
            'lane': cand['lane'],
            'cli': cand['cli'],
            'nativeSessionId': cand.get('nativeSessionId'),
            'worktree': cand.get('worktree'),
            'title': cand.get('title') or snippet or cand.get('project'),
            'snippet': snippet,
            'lastSeen': _auth.stamp(cand.get('lastSeen') or 0),
            'status': cap['capability'],
            **cap,
        })
        if len(results) >= params['limit']:
            if scanned < len(candidates):
                truncated = True
            break
    handler._term_audit('term-history-search', user, owner, result='ok', mode=grant['mode'],
                        scope=scope, repo=repo or '-', count=len(results), scanned=scanned)
    return handler.json_reply(200, {
        'scope': scope,
        'repo': repo,
        'query': params['q'],
        'items': results,
        'truncated': truncated,
        'scanned': scanned,
    }, {'Cache-Control': 'no-store'})


def _lookup_ref_for_owner(ref, owner):
    with _DB_LOCK, closing(_open_registry()) as db:
        row = db.execute(
            'SELECT * FROM managed_sessions WHERE ref = ? AND owner = ?',
            (ref, owner),
        ).fetchone()
        if row is not None:
            return {
                'ref': row['ref'], 'owner': row['owner'], 'host': row['host'],
                'project': row['project'], 'lane': row['lane'], 'cli': row['cli'],
                'nativeSessionId': row['native_session_id'], 'worktree': row['worktree'],
                'termSessionId': row['term_session_id'], 'source': 'managed',
            }
        row = db.execute(
            'SELECT * FROM discovered_refs WHERE ref = ? AND owner = ?',
            (ref, owner),
        ).fetchone()
        if row is not None:
            return {
                'ref': row['ref'], 'owner': row['owner'], 'host': row['host'],
                'project': row['project'], 'lane': row['lane'], 'cli': row['cli'],
                'nativeSessionId': row['native_session_id'], 'worktree': row['worktree'],
                'termSessionId': None, 'source': row['source'],
            }
    return None


def _cli_binary(cli):
    return 'agy' if cli == 'antigravity' else cli


def _cli_resume_argv(cli, native_sid, mode_args, model_args=()):
    binary = _cli_binary(cli)
    if cli == 'claude':
        return [binary, '--resume', native_sid, *model_args, *mode_args]
    if cli == 'codex':
        return [binary, 'resume', native_sid, *model_args, *mode_args]
    if cli == 'opencode':
        return [binary, '--session', native_sid, *model_args, *mode_args]
    if cli == 'antigravity':
        return [binary, '--conversation', native_sid, *model_args, *mode_args]
    return None


def _resolve_cli_binary(cli, engine_main=None):
    binary = _cli_binary(cli)
    bin_dir = _term_create.term_engine_bin_dir(engine_main) if engine_main else None
    search_path = f'{bin_dir}:{os.environ.get("PATH", "")}' if bin_dir else os.environ.get('PATH', '')
    return shutil.which(binary, path=search_path)


def _check_fast_lane_free(repo, exclude_sid=None):
    """Refuse when another live lane-fast session already holds the Fast lane writer slot for repo."""
    sessions = _term.term_list_sessions(require_service=False)
    for s in sessions:
        if s.get('dead'):
            continue
        if s.get('kind') == 'lane-fast' and s.get('repo') == repo:
            if exclude_sid and s.get('id') == exclude_sid:
                continue
            raise _term_grants._term_refuse(
                f"Fast lane for {repo} already has an active session ({s['id']})",
                409, 'pane-busy',
            )


def handle_history_resume(handler, path):
    """POST /api/terms/history/<ref>/resume: resume strictly from a server-issued session ref."""
    if not handler.own_page():
        handler._term_audit('term-history-resume', '-', result='refused', status=403, reason='own-page')
        return handler.send_error(403)
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler._term_audit('term-history-resume', '-', result='refused', status=401, reason='unauthenticated')
        return handler.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
    m = HISTORY_RESUME_RE.fullmatch(path)
    if not m:
        handler._term_audit('term-history-resume', user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'invalid session history reference', {'Cache-Control': 'no-store'})
    ref = m.group(1)
    body = handler._term_read_json(HISTORY_RESUME_BODY_MAX, 'term-history-resume', user, allow_empty=True)
    if body is None:
        return None
    if not (set(body) <= _RESUME_ALLOWED_KEYS):
        handler._term_audit('term-history-resume', user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'resume accepts only optional mode, model, and effort', {'Cache-Control': 'no-store'})
    mode_mod = _term_lane._term_foreman._term_mode_mod()
    mode_ok, perm_mode = mode_mod.parse_mode(body)
    model_ok, model = _term_create._parse_model(body)
    effort_ok, effort = _term_create._parse_effort(body)
    if not (mode_ok and model_ok and effort_ok):
        handler._term_audit('term-history-resume', user, result='refused', status=400, reason='bad-body')
        return handler.send_error(400)
    if effort and not model:
        handler._term_audit('term-history-resume', user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, 'effort requires a selected model', {'Cache-Control': 'no-store'})
    try:
        _, grant = handler._term_post_grant(store)
        entry = _lookup_ref_for_owner(ref, grant['user'])
        if entry is None:
            raise _term_grants._term_refuse('session history reference not found', 404, 'not-found')
        worktree = entry.get('worktree')
        if not _valid_dir(worktree):
            raise _term_grants._term_refuse(
                f"original folder is missing: {worktree or '(unknown)'}",
                409, 'folder-missing',
            )
        repo = entry['project']
        eff_lane = entry['lane']
        if eff_lane == 'local':
            eff_lane = _classify_discovered_lane(repo, worktree)
            entry = {**entry, 'lane': eff_lane}
        live_by_term, live_by_native = _live_session_maps()
        cap = _classify_capability(entry, live_by_term, live_by_native)
        if cap['live']:
            raise _term_grants._term_refuse(
                f"session is already live ({cap['liveSessionId']})",
                409, 'already-live',
            )
        if not cap['resumable']:
            why = ('Research lane sessions start fresh via conveyor.sh lane research exec'
                   if eff_lane == 'lane-research'
                   else 'this session does not support native resume; start a fresh session')
            raise _term_grants._term_refuse(why, 409, 'fresh-only')
        cli = entry['cli']
        native_sid = entry['nativeSessionId']
        kind = eff_lane if eff_lane in ('lane-fast', 'shell-local') else 'lane-fast'
        env_args = ()
        engine_main = None
        main_real = None
        launch_cwd = os.path.realpath(worktree)
        conveyor_sh = None
        if kind == 'lane-fast':
            _check_fast_lane_free(repo)
            _, checkouts = _term_lane._term_local_repo_checkouts()
            main_real = dict(checkouts).get(repo)
            if eff_lane == 'lane-fast':
                main_real, lane_real = _term_lane._term_resolve_fast_lane(repo)
                if os.path.realpath(worktree) != os.path.realpath(lane_real):
                    raise _term_grants._term_refuse(
                        f'Fast lane folder for {repo} does not match the recorded session worktree.',
                        409, 'invalid-repo',
                    )
                launch_cwd = lane_real
                conveyor_sh = _term_lane._term_foreman._term_foreman_script()
                if conveyor_sh is None:
                    raise _term_grants._term_refuse('conveyor.sh not found: run /conveyor-belt:setup.',
                                                    503, 'service-unavailable')
            if main_real:
                env_args = tuple(_term_lane._term_lane_env_args(main_real))
                engine_main = main_real
        elif model or effort:
            _, checkouts = _term_lane._term_local_repo_checkouts()
            main_real = dict(checkouts).get(repo)
        model_args = []
        if model or effort:
            if not main_real:
                raise _term_grants._term_refuse(
                    f'Local checkout for {repo} is missing, so model/effort cannot be validated.',
                    409, 'invalid-repo',
                )
            raw_agy = _term_lane._term_foreman.term_validate_model(
                repo, cli, model, main_real, _term_lane._term_foreman._term_host_meta(), effort=effort,
            )
            model_args = _term_lane._term_fast_model_effort_args(cli, model, effort, raw_agy)
        if not _resolve_cli_binary(cli, engine_main=engine_main):
            raise _term_grants._term_refuse(f'CLI not available on this machine: {cli}', 409, 'cli-missing')
        if cli == 'claude':
            _project_checkout.take_trust_back(os.path.realpath(main_real or launch_cwd))
        mode_args = mode_mod.cli_mode_args(cli, perm_mode)
        resume_argv = _cli_resume_argv(cli, native_sid, mode_args, model_args=model_args)
        cmd = shlex.join([*env_args, *resume_argv])
        if eff_lane == 'lane-fast' and conveyor_sh is not None:
            check = shlex.join([*env_args, *_term_lane._term_foreman.term_board_env(cli),
                                'bash', conveyor_sh, 'lane', 'fast', 'check', '--cli', cli])
            cmd = f'{check} || {{ echo "Press Enter to close."; read -r reply; exit 1; }}; exec {cmd}'
        extra_options = (
            ('@conveyor_cli', cli),
            ('@conveyor_mode', perm_mode),
            ('@conveyor_agent_session', native_sid),
        )
        extra_fields = {'cli': cli, 'mode': perm_mode, 'agentSessionId': native_sid, 'resumedFrom': ref}
        if model:
            extra_options += (('@conveyor_model', model),)
            extra_fields['model'] = model
        if effort:
            extra_options += (('@conveyor_effort', effort),)
            extra_fields['effort'] = effort
        session = _term._term_create_session(
            kind=kind,
            repo=repo,
            label=f'{repo} ({cli} resumed)',
            owner=grant['user'],
            cwd=launch_cwd,
            command=cmd,
            extra_options=extra_options,
            extra_fields=extra_fields,
            engine_main=engine_main,
        )
    except _auth.Refused as exc:
        handler._term_audit('term-history-resume', user, '-', result='refused', status=exc.code,
                            reason=_term._term_refusal_reason(exc), ref=ref)
        return handler.reply(exc.code, str(exc), {'Cache-Control': 'no-store'})
    except (sqlite3.Error, OSError, ValueError) as exc:
        handler._term_audit('term-history-resume', user, '-', result='error', status=500, reason='resume-failed', ref=ref)
        return handler.reply(500, f'could not resume session: {exc}', {'Cache-Control': 'no-store'})
    record_session(session, owner=grant['user'], worktree=os.path.realpath(worktree), status='live')
    handler._term_audit('term-history-resume', user, grant['user'], result='ok', mode=grant['mode'],
                        ref=ref, sessionId=session['id'], cli=cli, repo=repo)
    return handler.json_reply(201, session, {'Cache-Control': 'no-store'})
