# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: repo-matched local CLI transcript discovery (Claude, Codex, OpenCode,
# and Antigravity) for Session History search (GET /api/terms/history/search?scope=all).
import glob
import json
import os
import re
import sqlite3
import subprocess
import time
import urllib.parse
from contextlib import closing
from pathlib import Path

import dashboard_server_term_chat_msg as _chat_msg
import dashboard_server_term_chat_norm as _chat_norm
import dashboard_server_term_file as _term_file
import dashboard_server_term_lane as _term_lane
from dashboard_term_state import _sanitize_agent_text

HISTORY_MAX_SCAN_CANDIDATES = 60


def _lane_run_mod():
    import dashboard_lane_run
    return dashboard_lane_run


def _transcript_roots():
    home = os.path.expanduser('~')
    claude_cfg = _chat_norm._claude_config_dir()
    codex_root = Path(os.environ.get('CODEX_HOME') or os.path.join(home, '.codex'))
    opencode_root = Path(os.environ.get('XDG_DATA_HOME') or os.path.join(home, '.local', 'share')) / 'opencode'
    agy_roots = [str(f) for f in _lane_run_mod().antigravity_folders(Path(home), time.time())]
    return {
        'home': home,
        'claudeCfg': claude_cfg,
        'claudeRoots': [os.path.join(claude_cfg, 'projects')],
        'codexRoot': codex_root,
        'opencodeRoot': opencode_root,
        'agyRoots': agy_roots,
    }


def _repo_checkout_map(repo_filter=None):
    """Map repo -> set of real checkout/worktree paths via local_checkout.py."""
    _, checkouts = _term_lane._term_local_repo_checkouts()
    out = {}
    for repo, main in checkouts:
        if repo_filter and repo != repo_filter:
            continue
        paths = {main}
        try:
            run = subprocess.run(
                ['git', '-C', main, 'worktree', 'list', '--porcelain'],
                capture_output=True, text=True, timeout=3, check=False,
            )
            if run.returncode == 0:
                for line in run.stdout.splitlines():
                    if line.startswith('worktree '):
                        wt = line[len('worktree '):].strip()
                        if wt and os.path.isdir(wt):
                            paths.add(os.path.realpath(wt))
        except (OSError, subprocess.TimeoutExpired):
            pass
        out[repo] = paths
    return out


def _match_repo_for_cwd(cwd, repo_map):
    if not (isinstance(cwd, str) and os.path.isabs(cwd)):
        return None
    real = os.path.realpath(cwd)
    for repo, paths in repo_map.items():
        if real in paths:
            return repo
    return None


def _encode_claude_project(path):
    return re.sub(r'[^A-Za-z0-9]', '-', path)


def _scan_local_transcripts(repo_map, roots, owner, *, valid_dir_fn, host_config_fn, classify_lane_fn):
    """Discover repo-matched local CLI transcripts across Claude, Codex, OpenCode, and Antigravity."""
    found = []
    local_host = _term_file.term_local_host() or 'local'
    _, checkouts = _term_lane._term_local_repo_checkouts()
    main_map = dict(checkouts)
    raw_host, host_path = host_config_fn()

    def _lane_for(repo, wt):
        return classify_lane_fn(
            repo, wt, main_real=main_map.get(repo), raw_host=raw_host, host_path=host_path,
        )

    # Claude JSONL transcripts
    claude_projects = roots['claudeRoots'][0]
    for repo, paths in repo_map.items():
        for wt in paths:
            enc = _encode_claude_project(wt)
            if len(enc) <= 200:
                dirs = [os.path.join(claude_projects, enc)]
            else:
                dirs = sorted(glob.glob(f'{glob.escape(claude_projects)}/{enc[:200]}-*'))
            for d in dirs:
                if not valid_dir_fn(d):
                    continue
                try:
                    with os.scandir(d) as it:
                        for entry in it:
                            if entry.is_symlink() or not entry.name.endswith('.jsonl'):
                                continue
                            if not entry.is_file(follow_symlinks=False):
                                continue
                            sid = entry.name[:-6]
                            if not _chat_msg._safe_session_id(sid):
                                continue
                            st = entry.stat(follow_symlinks=False)
                            found.append({
                                'owner': owner, 'host': local_host, 'project': repo, 'lane': _lane_for(repo, wt),
                                'cli': 'claude', 'nativeSessionId': sid, 'worktree': wt,
                                'transcriptPath': entry.path, 'lastSeen': st.st_mtime,
                                'title': '', 'source': 'discovered',
                            })
                except OSError:
                    continue
    # Codex rollout JSONL files
    codex_root = roots['codexRoot']
    codex_sessions = str(codex_root / 'sessions')
    if valid_dir_fn(codex_sessions):
        for mtime, p in sorted(_lane_run_mod().rollouts(codex_root), reverse=True)[:HISTORY_MAX_SCAN_CANDIDATES]:
            try:
                fd, _ = _chat_msg.open_validated_regular(str(p), [codex_sessions])
            except (OSError, ValueError):
                continue
            try:
                with os.fdopen(fd, 'rb') as f:
                    meta_line = f.readline(65536)
                meta = json.loads(meta_line.decode('utf-8'))
            except (OSError, ValueError, UnicodeDecodeError):
                continue
            if not isinstance(meta, dict) or meta.get('type') != 'session_meta':
                continue
            payload = meta.get('payload') if isinstance(meta.get('payload'), dict) else {}
            cwd, sid = payload.get('cwd'), payload.get('id')
            repo = _match_repo_for_cwd(cwd, repo_map)
            if repo and _chat_msg._safe_session_id(sid):
                wt_real = os.path.realpath(cwd)
                found.append({
                    'owner': owner, 'host': local_host, 'project': repo, 'lane': _lane_for(repo, wt_real),
                    'cli': 'codex', 'nativeSessionId': sid, 'worktree': wt_real,
                    'transcriptPath': str(p), 'lastSeen': mtime, 'title': '', 'source': 'discovered',
                })
    # OpenCode SQLite
    oc_db = roots['opencodeRoot'] / 'opencode.db'
    if os.path.isfile(oc_db) and not os.path.islink(oc_db):
        try:
            fd, _ = _chat_msg.open_validated_regular(str(oc_db), [str(roots['opencodeRoot'])])
            os.close(fd)
            uri = oc_db.resolve().as_uri() + '?mode=ro'
            with closing(sqlite3.connect(uri, uri=True, timeout=1.0)) as db:
                rows = db.execute(
                    """
                    SELECT id, directory, time_updated / 1000.0, title
                    FROM session_v2
                    WHERE parent_id IS NULL
                    ORDER BY time_updated DESC
                    LIMIT ?
                    """,
                    (HISTORY_MAX_SCAN_CANDIDATES,),
                ).fetchall()
        except (OSError, ValueError, sqlite3.Error):
            rows = []
        for sid, cwd, updated, title in rows:
            repo = _match_repo_for_cwd(cwd, repo_map)
            if repo and _chat_msg._safe_session_id(sid):
                wt_real = os.path.realpath(cwd)
                found.append({
                    'owner': owner, 'host': local_host, 'project': repo, 'lane': _lane_for(repo, wt_real),
                    'cli': 'opencode', 'nativeSessionId': sid, 'worktree': wt_real,
                    'transcriptPath': str(oc_db), 'lastSeen': float(updated or 0),
                    'title': _sanitize_agent_text(title or '', max_bytes=120), 'source': 'discovered',
                })
    # Antigravity conversation summaries
    lane_run = _lane_run_mod()
    for folder in lane_run.antigravity_folders(Path(roots['home']), time.time()):
        for cid, workspaces, modified, title, preview in lane_run.rows(
            folder / 'conversation_summaries.db',
            """SELECT conversation_id, workspace_uris, last_modified_time, title, preview
               FROM conversation_summaries WHERE coalesce(parent_conversation_id, '') = ''""",
        ):
            try:
                uris = json.loads(workspaces)
                last = lane_run.timestamp(modified)
            except (TypeError, ValueError, OverflowError, OSError):
                continue
            if not (isinstance(uris, list) and _chat_msg._safe_session_id(cid)):
                continue
            for uri in uris:
                if not (isinstance(uri, str) and uri.startswith('file://')):
                    continue
                cwd = urllib.parse.unquote(uri[7:])
                repo = _match_repo_for_cwd(cwd, repo_map)
                if repo:
                    topic = title or preview or ''
                    wt_real = os.path.realpath(cwd)
                    found.append({
                        'owner': owner, 'host': local_host, 'project': repo, 'lane': _lane_for(repo, wt_real),
                        'cli': 'antigravity', 'nativeSessionId': cid, 'worktree': wt_real,
                        'transcriptPath': None, 'lastSeen': float(last),
                        'title': _sanitize_agent_text(str(topic), max_bytes=120), 'source': 'discovered',
                    })
                    break
    return found
