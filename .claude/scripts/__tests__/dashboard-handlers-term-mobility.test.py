# SPDX-License-Identifier: Apache-2.0
"""Tests for /terminal mobility server APIs: file/skill suggest, session history search & verified native resume,
per-user synced quick commands, and editable CLI handoff."""
import json
import os
import re
import shutil
import socket
import sqlite3
import stat
import subprocess
import tempfile
import threading
import time
import unittest
from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
import dashboard_server_term_command_menu as _menu
import dashboard_server_term_history as _hist
import dashboard_server_term_suggest as _suggest
from dashboard_handlers import AU, H, ds
from term_menu_helpers import STUB_MENU, MenuCliTestCase

PW2 = 'ana horse battery'


def _ok_tmux(stdout=''):
    return subprocess.CompletedProcess(['tmux'], 0, stdout, '')


def _pane_meta_line(kind='lane-fast', repo='sample', cli='claude', agent_sid='', transcript='',
                    foreman_dir='', foreman_cli='', foreman_sid='', cwd='', dead='0', pane='%1'):
    return f'{pane}\t{kind}\t{repo}\t{cli}\t{agent_sid}\t{transcript}\t{foreman_dir}\t{foreman_cli}\t{foreman_sid}\t{cwd}\t{dead}'


def _mutate_meta_line(owner='max', command='claude', pid='1234', **kw):
    return f'{_pane_meta_line(**kw)}\t{owner}\t{command}\t{pid}'


def _init_git_repo(path: Path, files: dict[str, str], *, ignored: dict[str, str] | None = None):
    path.mkdir(parents=True, exist_ok=True)
    env = {
        **os.environ,
        'GIT_AUTHOR_NAME': 'Test',
        'GIT_AUTHOR_EMAIL': 'test@example.com',
        'GIT_COMMITTER_NAME': 'Test',
        'GIT_COMMITTER_EMAIL': 'test@example.com',
    }
    subprocess.run(['git', 'init', '-q', str(path)], check=True, env=env)
    subprocess.run(['git', '-C', str(path), 'config', 'user.email', 'test@example.com'], check=True, env=env)
    subprocess.run(['git', '-C', str(path), 'config', 'user.name', 'Test'], check=True, env=env)
    for rel, content in files.items():
        fp = path / rel
        fp.parent.mkdir(parents=True, exist_ok=True)
        fp.write_text(content, encoding='utf-8')
        subprocess.run(['git', '-C', str(path), 'add', rel], check=True, env=env)
    if ignored:
        (path / '.gitignore').write_text('\n'.join(ignored.keys()) + '\n', encoding='utf-8')
        subprocess.run(['git', '-C', str(path), 'add', '.gitignore'], check=True, env=env)
        for rel, content in ignored.items():
            fp = path / rel
            fp.parent.mkdir(parents=True, exist_ok=True)
            fp.write_text(content, encoding='utf-8')
    subprocess.run(['git', '-C', str(path), 'commit', '-q', '-m', 'init'], check=True, env=env)
    sha = subprocess.run(['git', '-C', str(path), 'rev-parse', 'HEAD'], check=True, capture_output=True, text=True).stdout.strip()
    return sha


def _write_claude_transcript(claude_cfg: Path, cwd: str, sid: str, turns: list[tuple[str, str]]):
    enc = re.sub(r'[^A-Za-z0-9]', '-', cwd)
    pdir = claude_cfg / 'projects' / enc
    pdir.mkdir(parents=True, exist_ok=True)
    path = pdir / f'{sid}.jsonl'
    lines = []
    for idx, (role, text) in enumerate(turns, 1):
        lines.append(json.dumps({
            'type': role,
            'uuid': f'{sid}-{idx}',
            'timestamp': f'2026-12-30T12:00:0{min(idx, 9)}Z',
            'cwd': cwd,
            'message': {'role': role, 'content': text},
        }))
    path.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    return path


def _write_codex_rollout(codex_home: Path, cwd: str, sid: str, turns: list[tuple[str, str]]):
    rdir = codex_home / 'sessions' / '2026' / '12' / '30'
    rdir.mkdir(parents=True, exist_ok=True)
    path = rdir / f'rollout-2026-12-30T12-00-00-{sid}.jsonl'
    lines = [json.dumps({
        'type': 'session_meta',
        'timestamp': '2026-12-30T12:00:00Z',
        'payload': {'id': sid, 'cwd': cwd, 'timestamp': '2026-12-30T12:00:00Z'},
    })]
    for role, text in turns:
        lines.append(json.dumps({
            'type': 'response_item',
            'timestamp': '2026-12-30T12:00:05Z',
            'payload': {
                'type': 'message',
                'role': role,
                'content': [{'type': 'input_text' if role == 'user' else 'output_text', 'text': text}],
            },
        }))
    path.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    return path


def _write_opencode_db(xdg_data: Path, cwd: str, sid: str, title: str, text: str, *, updated_ms: int = 1767096000000):
    oc_dir = xdg_data / 'opencode'
    oc_dir.mkdir(parents=True, exist_ok=True)
    db_path = oc_dir / 'opencode.db'
    with closing(sqlite3.connect(db_path)) as db:
        db.executescript("""
            CREATE TABLE IF NOT EXISTS session_v2 (
                id TEXT PRIMARY KEY, parent_id TEXT, directory TEXT,
                time_created INTEGER, time_updated INTEGER, time_busy INTEGER, time_idle INTEGER, title TEXT
            );
            CREATE TABLE IF NOT EXISTS session_message (
                id TEXT PRIMARY KEY, session_id TEXT, type TEXT, seq INTEGER,
                time_updated INTEGER, data TEXT
            );
            CREATE TABLE IF NOT EXISTS session_part (
                message_id TEXT, session_id TEXT, ordinal INTEGER, type TEXT,
                call_id TEXT, time_updated INTEGER, data TEXT
            );
        """)
        db.execute(
            'INSERT OR REPLACE INTO session_v2 VALUES (?, NULL, ?, ?, ?, 0, ?, ?)',
            (sid, cwd, updated_ms - 1000, updated_ms, updated_ms, title),
        )
        db.execute(
            'INSERT OR REPLACE INTO session_message VALUES (?, ?, ?, 1, ?, ?)',
            (f'{sid}-m1', sid, 'user', updated_ms, json.dumps({'text': text})),
        )
        db.execute(
            'INSERT OR REPLACE INTO session_part VALUES (?, ?, 0, ?, NULL, ?, ?)',
            (f'{sid}-m1', sid, 'text', updated_ms, json.dumps({'text': text})),
        )
        db.commit()
    return db_path


def _write_skill(root: Path, skill_name: str, description: str):
    d = root / skill_name
    d.mkdir(parents=True, exist_ok=True)
    (d / 'SKILL.md').write_text(f'---\nname: {skill_name}\ndescription: {description}\n---\n\nBody.\n', encoding='utf-8')


def _write_cmd_md(root: Path, cmd_name: str, description: str):
    root.mkdir(parents=True, exist_ok=True)
    (root / f'{cmd_name}.md').write_text(f'---\ndescription: {description}\n---\n\nRun it.\n', encoding='utf-8')


class TerminalMobilityTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.repo = self.tmp / 'repo'
        self.repo_sha = _init_git_repo(
            self.repo,
            {
                '.conveyor/project.json': '{}\n',
                'src/app.py': 'print("hi")\n',
                'src/helper.py': 'x = 1\n',
                'README.md': '# Sample\n',
            },
            ignored={'.env': 'SECRET=do-not-leak\n'},
        )
        # Drop any leftover sqlite registry / commands file from previous test cases in shared temp auth dir.
        for fname in ('dashboard-term-history.sqlite3', 'dashboard-term-commands.json'):
            p = os.path.join(os.path.dirname(dh.AUTH), fname)
            if os.path.lexists(p):
                os.unlink(p)
        self.claude_cfg = self.tmp / 'claude-cfg'
        self.codex_home = self.tmp / 'codex-home'
        self.xdg_data = self.tmp / 'xdg-data'
        self.xdg_cfg = self.tmp / 'xdg-cfg'
        self.fake_home = self.tmp / 'home'
        for d in (self.claude_cfg, self.codex_home, self.xdg_data, self.xdg_cfg, self.fake_home):
            d.mkdir(parents=True, exist_ok=True)
        env_patch = mock.patch.dict(os.environ, {
            'HOME': str(self.fake_home),
            'CLAUDE_CONFIG_DIR': str(self.claude_cfg),
            'CODEX_HOME': str(self.codex_home),
            'XDG_DATA_HOME': str(self.xdg_data),
            'XDG_CONFIG_HOME': str(self.xdg_cfg),
        })
        env_patch.start()
        self.addCleanup(env_patch.stop)
        short_host = socket.gethostname().split('.')[0]
        host_data = {'host': short_host, 'main': str(self.repo), 'records': [{'repo': 'sample', 'main': str(self.repo)}]}
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(host_data))

    def test_suggest_files_and_commands_under_auth_and_cli_native_flags(self):
        # Bug: suggest leaking ignored secrets, accepting control-char filenames, omitting terminal auth,
        # or failing to distinguish native vs plain-prose fallback commands per CLI.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)

        self.assertEqual(dh.get('/api/terms/ct-1/suggest?kind=file').status, 401)
        self.assertEqual(dh.get('/api/terms/ct-1/suggest?kind=file', ana).status, 403)
        self.assertEqual(dh.get('/api/terms/ct-1/suggest?kind=bogus', jar).status, 400)
        self.assertEqual(dh.get('/api/terms/ct-1/suggest?kind=file&extra=1', jar).status, 400)
        self.assertEqual(dh.get('/api/terms/host-ct-1/suggest?kind=file', jar).status, 400)

        # Put a control-char filename test through list_tracked_files directly (git ls-files -z output).
        with mock.patch.object(_suggest, '_git_run', return_value=(b'src/app.py\x00bad\nname.py\x00../escape.py\x00.env\x00', False)):
            items, _ = _suggest.list_tracked_files(str(self.repo), '', 20)
            self.assertEqual([i['path'] for i in items], ['.env', 'src/app.py'])

        # Real git ls-files in self.repo must exclude ignored .env and untracked files.
        (self.repo / 'untracked.txt').write_text('secret', encoding='utf-8')
        meta_claude = _pane_meta_line(kind='lane-fast', repo='sample', cli='claude', cwd=str(self.repo))
        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(meta_claude + '\n')):
            r_all = dh.get('/api/terms/ct-1/suggest?kind=file', jar)
            self.assertEqual((r_all.status, r_all.headers.get('Cache-Control')), (200, 'no-store'))
            paths = [it['path'] for it in r_all.json()['items']]
            self.assertIn('src/app.py', paths)
            self.assertNotIn('.env', paths)
            self.assertNotIn('untracked.txt', paths)
            r_q = dh.get('/api/terms/ct-1/suggest?kind=file&q=app', jar)
            self.assertEqual([it['path'] for it in r_q.json()['items']], ['src/app.py'])

        # Create project & CLI skills/commands and verify native: true|false per active CLI.
        _write_cmd_md(self.repo / '.claude' / 'commands', 'ship-it', 'Ship the release')
        _write_skill(self.repo / '.agents' / 'skills', 'shared-skill', 'Shared across CLIs')
        _write_skill(self.codex_home / 'skills', 'codex-only', 'Codex skill')
        _write_skill(self.xdg_cfg / 'opencode' / 'skills', 'oc-only', 'OpenCode skill')

        for cli, expected_native, expected_fallback, expected_trigger in (
            ('claude', 'ship-it', None, '/shared-skill'),
            ('codex', 'codex-only', 'ship-it', '$shared-skill'),
            ('opencode', 'oc-only', 'ship-it', '/shared-skill'),
            ('antigravity', 'shared-skill', 'ship-it', '/shared-skill'),
        ):
            meta = _pane_meta_line(kind='lane-fast', repo='sample', cli=cli, cwd=str(self.repo))
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(meta + '\n')), \
                    mock.patch.object(_menu, 'kept_commands', return_value=[['plan', 'Plan first']]):
                r_cmd = dh.get('/api/terms/ct-1/suggest?kind=command', jar)
                self.assertEqual(r_cmd.status, 200)
                body = r_cmd.json()
                self.assertEqual(body['cli'], cli)
                by_name = {it['name']: it for it in body['items']}
                self.assertTrue(by_name[expected_native]['native'], f'{cli}: {expected_native} must be native')
                self.assertEqual(by_name['shared-skill']['insert'], expected_trigger)
                if expected_fallback:
                    self.assertFalse(by_name[expected_fallback]['native'], f'{cli}: {expected_fallback} must be fallback')
                    self.assertNotEqual(by_name[expected_fallback]['insert'], f'/{expected_fallback}')
                # Bug (E7): plugin commands must carry the conveyor-belt: namespace prefix and never overwrite builtin /plan.
                if cli == 'claude':
                    self.assertIn('conveyor-belt:setup', by_name)
                    self.assertEqual(by_name['conveyor-belt:setup']['source'], 'plugin')
                    self.assertEqual(by_name['conveyor-belt:setup']['trigger'], '/conveyor-belt:setup')
                    self.assertTrue(by_name['conveyor-belt:setup']['native'])
                    self.assertIn('plan', by_name)
                    self.assertEqual(by_name['plan']['source'], 'builtin')
                    self.assertEqual(by_name['plan']['trigger'], '/plan')

    def test_history_search_scoping_capabilities_transcript_search_and_resume(self):
        # Bug: history search leaking another user's managed sessions, allowing non-admins scope=all,
        # skipping OpenCode/Codex/Claude transcript search, misclassifying capabilities, or resuming from client paths.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)

        # Unauthenticated / non-admin refusals.
        self.assertEqual(dh.get('/api/terms/history/search').status, 401)
        self.assertEqual(dh.get('/api/terms/history/search?scope=all', ana).status, 403)
        self.assertEqual(dh.get('/api/terms/history/search?scope=bogus', jar).status, 400)

        # Record managed sessions: max resumable, max live, max folder-missing, max research (fresh-only), ana's own.
        missing_dir = str(self.tmp / 'deleted-wt')
        # Create a real linked fast-lane worktree and research worktree for E3/E4 checks.
        lanes_dir = self.tmp / 'lanes'
        lanes_dir.mkdir(parents=True, exist_ok=True)
        fast_wt = lanes_dir / 'repo-fast-lane'
        res_wt = self.tmp / 'repo-research'
        subprocess.run(['git', '-C', str(self.repo), 'worktree', 'add', '-q', '-b', 'fast-lane', str(fast_wt), 'HEAD'], check=True)
        subprocess.run(['git', '-C', str(self.repo), 'worktree', 'add', '-q', '--detach', str(res_wt), 'HEAD'], check=True)
        # Configure lanesDir in host.json and verify missing lane folder does not fall back to main (E3).
        short_host = socket.gethostname().split('.')[0]
        empty_lanes = self.tmp / 'empty-lanes'
        empty_lanes.mkdir(parents=True, exist_ok=True)
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host, 'main': str(self.repo), 'lanesDir': str(empty_lanes),
            'records': [{'repo': 'sample', 'main': str(self.repo)}],
        }))
        self.assertIsNone(_hist._default_worktree_for('sample', 'lane-fast'))
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host, 'main': str(self.repo), 'lanesDir': str(lanes_dir),
            'records': [{'repo': 'sample', 'main': str(self.repo)}],
        }))
        # Provide clis.json offering claude-opus-4-6 for E5 model/effort validation.
        dh.write(os.path.join(str(self.repo), 'conveyor', 'state', 'clis.json'), json.dumps({
            'clis': {'claude': ['claude-opus-4-6'], 'codex': ['gpt-5']},
        }))

        _write_claude_transcript(self.claude_cfg, str(fast_wt), 'cl-resumable', [('user', 'fix flaky cache bug')])
        _write_claude_transcript(self.claude_cfg, str(res_wt), 'cl-res-disc', [('user', 'research worktree needle')])
        _write_claude_transcript(self.claude_cfg, str(self.repo), 'cl-live', [('user', 'live session task')])
        _write_codex_rollout(self.codex_home, str(self.repo), 'cx-disc', [('user', 'codex quantum search needle')])
        _write_opencode_db(self.xdg_data, str(self.repo), 'oc-disc', 'OpenCode refactor', 'opencode sqlite needle')

        ref_res = _hist.record_session(
            {'id': 'ct-old', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'claude', 'agentSessionId': 'cl-resumable', 'label': 'Old Fast'},
            owner='max', worktree=str(fast_wt), status='dead', last_seen=time.time() - 10,
        )
        ref_live = _hist.record_session(
            {'id': 'ct-live', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'claude', 'agentSessionId': 'cl-live', 'label': 'Live Fast'},
            owner='max', worktree=str(fast_wt), status='live', last_seen=time.time(),
        )
        ref_missing = _hist.record_session(
            {'id': 'ct-gone', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'claude', 'agentSessionId': 'cl-gone', 'label': 'Gone Folder'},
            owner='max', worktree=missing_dir, status='dead', last_seen=time.time() - 20,
        )
        ref_research = _hist.record_session(
            {'id': 'ct-res', 'kind': 'lane-research', 'repo': 'sample', 'cli': 'claude', 'agentSessionId': 'cl-res', 'label': 'Research Only'},
            owner='max', worktree=str(res_wt), status='dead', last_seen=time.time() - 30,
        )
        _hist.record_session(
            {'id': 'ct-ana', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'claude', 'agentSessionId': 'cl-ana', 'label': 'Ana Private'},
            owner='ana', worktree=str(fast_wt), status='dead', last_seen=time.time() - 5,
        )
        # Bug (E3): POST /api/terms records without agentSessionId, then term_status_read observes agentSessionId
        # without cwd; both must merge into a single row keeping the configured lanesDir fast-lane worktree.
        _hist.record_session(
            {'id': 'ct-obs', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'codex', 'label': 'Observed'},
            owner='max', status='live', last_seen=time.time() - 2,
        )
        _hist.record_observed_sessions([
            {'id': 'ct-obs', 'kind': 'lane-fast', 'repo': 'sample', 'owner': 'max', 'cli': 'codex', 'agentSessionId': 'cx-obs', 'dead': False, 'label': 'Observed'},
        ])

        live_sessions = [{'id': 'ct-live', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'claude', 'agentSessionId': 'cl-live', 'dead': False}]
        with mock.patch.object(ds, 'term_list_sessions', return_value=live_sessions):
            # Default scope=managed returns only max's managed sessions (not ana's, not discovered).
            r_man = dh.get('/api/terms/history/search?repo=sample', jar)
            self.assertEqual((r_man.status, r_man.headers.get('Cache-Control')), (200, 'no-store'))
            items_man = {it['ref']: it for it in r_man.json()['items']}
            self.assertEqual(items_man[ref_live]['capability'], 'live')
            self.assertEqual(items_man[ref_res]['capability'], 'resumable')
            self.assertEqual(items_man[ref_missing]['capability'], 'folder-missing')
            self.assertEqual(items_man[ref_research]['capability'], 'fresh-only')
            obs_rows = [it for it in items_man.values() if it['nativeSessionId'] == 'cx-obs']
            self.assertEqual(len(obs_rows), 1)
            self.assertEqual(obs_rows[0]['worktree'], os.path.realpath(fast_wt))
            self.assertEqual(obs_rows[0]['capability'], 'resumable')
            self.assertEqual([it for it in items_man.values() if it['title'] == 'Observed' and not it['nativeSessionId']], [])
            self.assertFalse(any(it['nativeSessionId'] == 'cl-ana' for it in items_man.values()))
            self.assertFalse(any(it['nativeSessionId'] == 'cx-disc' for it in items_man.values()))

            # scope=all finds Codex rollout & OpenCode SQLite and searches transcript text via read_chat_from_meta().
            r_all_cx = dh.get('/api/terms/history/search?repo=sample&scope=all&q=quantum+search+needle', jar)
            self.assertEqual(r_all_cx.status, 200)
            cx_items = r_all_cx.json()['items']
            self.assertEqual([it['nativeSessionId'] for it in cx_items], ['cx-disc'])
            self.assertEqual(cx_items[0]['source'], 'discovered')

            r_all_oc = dh.get('/api/terms/history/search?repo=sample&scope=all&q=opencode+sqlite+needle', jar)
            self.assertEqual(r_all_oc.status, 200)
            oc_items = r_all_oc.json()['items']
            self.assertEqual([it['nativeSessionId'] for it in oc_items], ['oc-disc'])

            # Bug (E4): discovered transcript in Research worktree must be classified fresh-only and refused on resume.
            r_all_res = dh.get('/api/terms/history/search?repo=sample&scope=all&q=research+worktree+needle', jar)
            self.assertEqual(r_all_res.status, 200)
            res_disc_items = r_all_res.json()['items']
            self.assertEqual([it['nativeSessionId'] for it in res_disc_items], ['cl-res-disc'])
            self.assertEqual(res_disc_items[0]['lane'], 'lane-research')
            self.assertEqual(res_disc_items[0]['capability'], 'fresh-only')
            self.assertEqual(dh.post(f"/api/terms/history/{res_disc_items[0]['ref']}/resume", {}, jar).status, 409)

            # Managed transcript search matches inside Claude JSONL too.
            r_cl_q = dh.get('/api/terms/history/search?repo=sample&q=flaky+cache+bug', jar)
            self.assertEqual([it['nativeSessionId'] for it in r_cl_q.json()['items']], ['cl-resumable'])

            # Resume validation: reject client paths/fields, effort without model (E5), missing folder, live session, fresh-only, unknown ref.
            self.assertEqual(dh.post(f'/api/terms/history/{ref_res}/resume', {'worktree': '/etc'}, jar).status, 400)
            self.assertEqual(dh.post(f'/api/terms/history/{ref_res}/resume', {'effort': 'high'}, jar).status, 400)
            self.assertEqual(dh.post('/api/terms/history/ms-doesnotexist00000000/resume', {}, jar).status, 404)
            self.assertEqual(dh.post(f'/api/terms/history/{ref_missing}/resume', {}, jar).status, 409)
            self.assertEqual(dh.post(f'/api/terms/history/{ref_live}/resume', {}, jar).status, 409)
            self.assertEqual(dh.post(f'/api/terms/history/{ref_research}/resume', {}, jar).status, 409)
            # Bug (E4): resuming a discovered ref (lane='local') as kind='lane-fast' must refuse when a fast-lane writer is live.
            self.assertEqual(dh.post(f"/api/terms/history/{oc_items[0]['ref']}/resume", {}, jar).status, 409)

        # Resume a valid resumable session when no fast-lane writer is live -> 201 with verified CLI resume flag,
        # lane fast check wrapper (E4), and validated model/effort flags (E5).
        created = {}

        def _fake_create(**kw):
            created.clear()
            created.update(kw)
            return {'id': 'ct-resumed1', 'kind': kw['kind'], 'repo': kw['repo'], 'owner': kw['owner'],
                    'cli': kw['extra_fields']['cli'], 'agentSessionId': kw['extra_fields']['agentSessionId'],
                    'resumedFrom': kw['extra_fields']['resumedFrom'], 'label': kw['label']}

        with (
            mock.patch.object(ds, 'term_list_sessions', return_value=[]),
            mock.patch.object(_hist.shutil, 'which', return_value='/usr/bin/claude'),
            mock.patch.object(ds, '_term_create_session', side_effect=_fake_create),
        ):
            # Bug (E5): invalid model must be refused by term_validate_model.
            self.assertEqual(dh.post(f'/api/terms/history/{ref_res}/resume', {'model': 'claude-bogus-9'}, jar).status, 400)
            r_ok = dh.post(f'/api/terms/history/{ref_res}/resume', {'model': 'claude-opus-4-6', 'effort': 'high'}, jar)
            self.assertEqual(r_ok.status, 201, r_ok.text)
            self.assertEqual(r_ok.json()['resumedFrom'], ref_res)
            self.assertIn('--resume cl-resumable', created['command'])
            self.assertIn('--model claude-opus-4-6', created['command'])
            self.assertIn('--effort high', created['command'])
            self.assertIn('lane fast check --cli claude', created['command'])
            self.assertIn('CONVEYOR_MAIN=', created['command'])
            self.assertEqual(created['cwd'], os.path.realpath(fast_wt))

        # Resume a discovered OpenCode session -> uses --session flag and CONVEYOR_MAIN env (E4).
        oc_ref = oc_items[0]['ref']
        with (
            mock.patch.object(ds, 'term_list_sessions', return_value=[]),
            mock.patch.object(_hist.shutil, 'which', return_value='/usr/bin/opencode'),
            mock.patch.object(ds, '_term_create_session', side_effect=_fake_create),
        ):
            r_oc = dh.post(f'/api/terms/history/{oc_ref}/resume', {}, jar)
            self.assertEqual(r_oc.status, 201, r_oc.text)
            self.assertIn('--session oc-disc', created['command'])
            self.assertIn('CONVEYOR_MAIN=', created['command'])

        # SQLite registry file mode must stay private (0600).
        db_mode = stat.S_IMODE(os.lstat(_hist._registry_path()).st_mode)
        self.assertEqual(db_mode, 0o600)

    def test_quick_commands_crud_persistence_and_user_isolation(self):
        # Bug: quick commands missing auth/own_page checks, dropping repo scope, or storing world-readable state.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)

        self.assertEqual(dh.get('/api/terms/commands').status, 401)
        self.assertEqual(dh.call('PUT', '/api/terms/commands', {'global': []}, dh.page(origin='https://evil.example.com:8443', host=H), jar).status, 403)
        self.assertEqual(dh.call('PUT', '/api/terms/commands', {'repoCommands': []}, dh.page(), jar).status, 400)
        self.assertEqual(dh.call('PUT', '/api/terms/commands?repo=sample', {'global': [{'id': 'bad id!', 'label': 'x', 'text': 'y'}]}, dh.page(), jar).status, 400)
        self.assertEqual(dh.call('PUT', '/api/terms/commands?repo=sample', {'global': [{'id': 'ok', 'label': 'bad\nlabel', 'text': 'y'}]}, dh.page(), jar).status, 400)
        self.assertEqual(dh.get('/api/terms/commands', ana).status, 403)

        payload = {
            'global': [{'id': 'tests', 'label': 'Run checks', 'text': 'bash .conveyor/checks.sh'}],
            'repoCommands': [{'id': 'deploy', 'label': 'Check status', 'text': 'git status -s', 'cli': 'codex'}],
        }
        r_put = dh.call('PUT', '/api/terms/commands?repo=sample', payload, dh.page(), jar)
        self.assertEqual((r_put.status, r_put.headers.get('Cache-Control')), (200, 'no-store'))
        self.assertEqual(r_put.json()['global'], payload['global'])
        self.assertEqual(r_put.json()['repoCommands'], payload['repoCommands'])

        r_get = dh.get('/api/terms/commands?repo=sample', jar)
        self.assertEqual(r_get.status, 200)
        self.assertEqual(r_get.json()['global'], payload['global'])
        self.assertEqual(r_get.json()['repoCommands'], payload['repoCommands'])

        # File must exist with mode 0600.
        cmd_path = os.path.join(os.path.dirname(dh.AUTH), 'dashboard-term-commands.json')
        self.assertEqual(stat.S_IMODE(os.lstat(cmd_path).st_mode), 0o600)

        # Updating only global preserves repoCommands.
        r_put2 = dh.call('PUT', '/api/terms/commands?repo=sample', {'global': []}, dh.page(), jar)
        self.assertEqual(r_put2.status, 200)
        self.assertEqual(r_put2.json()['global'], [])
        self.assertEqual(r_put2.json()['repoCommands'], payload['repoCommands'])

        # Audit logs never leak snippet text.
        audit_text = '\n'.join(dh.lines(AU))
        self.assertNotIn('bash .conveyor/checks.sh', audit_text)

    def test_handoff_extracts_context_refuses_busy_and_stages_brief(self):
        # Bug: handoff failing to extract deterministic context, launching over a busy pane or active Fast-lane writer,
        # skipping Research newer-main warning, or pressing Enter when staging the brief.
        _, jar = dh.login()
        _write_claude_transcript(self.claude_cfg, str(self.repo), 'cl-src', [
            ('user', 'Implement mobility server APIs'),
            ('assistant', 'Added suggest endpoint and tests.'),
        ])
        (self.repo / 'src' / 'app.py').write_text('print("modified")\n', encoding='utf-8')
        res_wt = self.tmp / 'research-wt'
        _init_git_repo(res_wt, {'src/app.py': 'print("old")\n'})

        idle_out = (
            _mutate_meta_line(owner='max', command='claude', kind='lane-fast', repo='sample',
                              cli='claude', agent_sid='cl-src', cwd=str(self.repo), pane='%1')
            + '\nidle\t\n'
        )
        busy_out = (
            _mutate_meta_line(owner='max', command='claude', kind='lane-fast', repo='sample',
                              cli='claude', agent_sid='cl-src', cwd=str(self.repo), pane='%1')
            + '\nworking\tthinking\n'
        )

        # Preview extracts deterministic task, recent turns, git SHA, changed files, and Research newer-main warning.
        res_preview_out = (
            _mutate_meta_line(owner='max', command='claude', kind='lane-research', repo='sample',
                              cli='claude', agent_sid='cl-src', cwd=str(res_wt), pane='%2')
            + '\nidle\t\n'
        )
        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(res_preview_out)):
            r_prev = dh.post('/api/terms/ct-res1/handoff', {'targetCli': 'codex', 'targetLane': 'lane-research', 'preview': True}, jar)
            self.assertEqual(r_prev.status, 200)
            pkt = r_prev.json()['packet']
            self.assertEqual(pkt['gitSha'], subprocess.run(['git', '-C', str(res_wt), 'rev-parse', 'HEAD'], check=True, capture_output=True, text=True).stdout.strip())
            self.assertTrue(any('newer than' in w for w in r_prev.json()['warnings']))

        # Busy source pane refused with 409.
        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(busy_out)):
            r_busy = dh.post('/api/terms/ct-src1/handoff', {'targetCli': 'codex', 'targetLane': 'lane-fast'}, jar)
            self.assertEqual(r_busy.status, 409)

        # Fast-lane writer exclusivity refused when another live lane-fast exists.
        with (
            mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(idle_out)),
            mock.patch.object(ds, 'term_list_sessions', return_value=[{'id': 'ct-other', 'kind': 'lane-fast', 'repo': 'sample', 'dead': False}]),
        ):
            r_excl = dh.post('/api/terms/ct-src1/handoff', {'targetCli': 'codex', 'targetLane': 'lane-fast'}, jar)
            self.assertEqual(r_excl.status, 409)

        # Missing target CLI refused with 409 (with live source session excluded from Fast-lane exclusivity per E2).
        live_self = [{'id': 'ct-src1', 'kind': 'lane-fast', 'repo': 'sample', 'dead': False}]
        with (
            mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(idle_out)),
            mock.patch.object(ds, 'term_list_sessions', return_value=live_self),
            mock.patch.object(_hist.shutil, 'which', return_value=None),
        ):
            r_miss = dh.post('/api/terms/ct-src1/handoff', {'targetCli': 'codex', 'targetLane': 'lane-fast'}, jar)
            self.assertEqual(r_miss.status, 409)
            self.assertIn('target CLI not available', r_miss.text)

        # Bug (E1/E2): successful handoff passes str (not bytes) to load-buffer stdin, excludes the live source
        # session from Fast-lane exclusivity, closes the old Fast-lane source session after launch, and does not send Enter.
        tmux_calls = []

        def _fake_tmux(*args, **kw):
            tmux_calls.append((args, kw))
            if args and args[0] == 'display-message':
                return _ok_tmux(idle_out)
            return _ok_tmux('')

        new_sess = {'id': 'ct-next1', 'paneId': '%9', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'codex', 'owner': 'max', 'label': 'sample fast lane (codex)'}
        with (
            mock.patch.object(ds, 'term_tmux_run', side_effect=_fake_tmux),
            mock.patch.object(ds, 'term_list_sessions', return_value=live_self),
            mock.patch.object(_hist.shutil, 'which', return_value='/usr/bin/codex'),
            mock.patch.object(_hist._term_lane, 'term_create_lane_fast', return_value=new_sess) as mock_launch,
        ):
            r_ok = dh.post(
                '/api/terms/ct-src1/handoff',
                {'targetCli': 'codex', 'targetLane': 'lane-fast', 'brief': 'Edited handoff brief'},
                jar,
            )
            self.assertEqual(r_ok.status, 201, r_ok.text)
            body = r_ok.json()
            self.assertTrue(body['staged'])
            self.assertTrue(body['sourceClosed'])
            self.assertEqual(body['brief'], 'Edited handoff brief')
            self.assertEqual(body['packet']['originalTask'], 'Implement mobility server APIs')
            self.assertTrue(any('src/app.py' in f for f in body['packet']['changedFiles']))
            mock_launch.assert_called_once()
        verbs = [c[0][0] for c in tmux_calls if c[0]]
        self.assertIn('load-buffer', verbs)
        self.assertIn('paste-buffer', verbs)
        self.assertIn('kill-session', verbs)
        self.assertNotIn('send-keys', verbs)
        load_call = next(c for c in tmux_calls if c[0] and c[0][0] == 'load-buffer')
        self.assertIsInstance(load_call[1].get('stdin'), str)
        self.assertEqual(load_call[1].get('stdin'), 'Edited handoff brief')
        kill_call = next(c for c in tmux_calls if c[0] and c[0][0] == 'kill-session')
        self.assertIn('=ct-src1', kill_call[0])

    def _post_with_fast_writers(self, path, body, jar, *, early, locked, pane=''):
        """POST path while the early check lists the sessions early and the create under its lock lists locked.
        Returns the response and the tmux verbs run."""
        verbs = []

        def tmux(*args, **_kw):
            verbs.append(args[0] if args else 'socket-path')
            return _ok_tmux(pane if verbs[-1] == 'display-message' else '')

        def listed(**_kw):
            return locked if ds.TERM_LOCAL_SESSIONS_LOCK.locked() else early

        with (
            mock.patch.object(ds, 'term_tmux_run', side_effect=tmux),
            mock.patch.object(ds, 'term_list_sessions', side_effect=listed),
            mock.patch.object(_hist.shutil, 'which', return_value='/usr/bin/cli'),
        ):
            return dh.post(path, body, jar), verbs

    def _add_fast_lane(self):
        fast_wt = self.tmp / 'repo-fast-lane'
        subprocess.run(['git', '-C', str(self.repo), 'worktree', 'add', '-q', '-b', 'fast-lane', str(fast_wt), 'HEAD'], check=True)
        return fast_wt

    def _assert_one_fast_writer(self, jar, first, second, *, live=(), pane=''):
        """POST first and hold it at its tmux new-session, or where it lets the create lock go with no spawn (the gap
        between list and spawn), then POST second. first goes on once second waits for the lock, or once second lets
        the lock go, spawns or ends, which is the bug. One new session must be live at the end."""
        sessions = list(live)
        held, moved = threading.Event(), threading.Event()
        waited_at_spawn = []

        def hold_first():
            if held.is_set():
                moved.set()
            else:
                held.set()
                moved.wait(10)

        class WatchedLock:
            """The create lock, which also says when a request has to wait for it or lets it go with no spawn."""
            def __init__(self):
                self.lock, self.waited, self.spawned = threading.Lock(), threading.Event(), False

            def __enter__(self):
                if not self.lock.acquire(blocking=False):
                    self.waited.set()
                    moved.set()
                    self.lock.acquire()
                self.spawned = False

            def __exit__(self, *_exc):
                spawned = self.spawned
                self.lock.release()
                if not spawned:
                    hold_first()

        lock = WatchedLock()

        def tmux(*args, **_kw):
            verb = args[0] if args else 'socket-path'
            if verb == 'new-session':
                hold_first()
                waited_at_spawn.append(lock.waited.is_set())
                lock.spawned = True
                sessions.append({'id': args[args.index('-s') + 1], 'kind': 'lane-fast', 'repo': 'sample'})
            elif verb == 'kill-session':
                sessions[:] = [s for s in sessions if f"={s['id']}" not in args]
            return _ok_tmux(pane if verb == 'display-message' else '')

        with (
            mock.patch.object(_hist._term, 'TERM_LOCAL_SESSIONS_LOCK', lock),
            mock.patch.object(ds, 'term_tmux_run', side_effect=tmux),
            mock.patch.object(ds, 'term_list_sessions', side_effect=lambda **_kw: list(sessions)),
            mock.patch.object(_hist.shutil, 'which', return_value='/usr/bin/cli'),
            ThreadPoolExecutor(2) as pool,
        ):
            one = pool.submit(dh.post, *first, jar)
            self.assertTrue(held.wait(10), 'the first start did not reach the create lock or tmux new-session')
            two = pool.submit(dh.post, *second, jar)
            two.add_done_callback(lambda _done: moved.set())
            r1, r2 = one.result(), two.result()
        self.assertEqual(r1.status, 201, r1.text)
        new_id = (r1.json().get('session') or r1.json())['id']
        self.assertEqual([s['id'] for s in sessions], [new_id], 'two starts must leave one live Fast lane session')
        self.assertEqual((r2.status, r2.text), (409, f'Fast lane for sample already has an active session ({new_id})'))
        self.assertEqual(waited_at_spawn, [True], 'the second start must wait for the create lock while the first spawns')

    def test_two_fresh_fast_starts_at_once_leave_one_writer(self):
        # Bug (#4822): with the create lock released before the spawn, or released after the list and taken again for the
        # spawn, two fresh starts read the same empty list and both launch.
        _, jar = dh.login()
        self._add_fast_lane()
        start = ('/api/terms', {'kind': 'lane-fast', 'repo': 'sample', 'cli': 'codex'})
        self._assert_one_fast_writer(jar, start, start)

    def test_resume_during_a_fresh_fast_start_leaves_one_writer(self):
        # Bug (#4822): resume checked the Fast lane before the create lock only, so it missed a writer that was starting.
        _, jar = dh.login()
        fast_wt = self._add_fast_lane()
        ref = _hist.record_session(
            {'id': 'ct-old', 'kind': 'lane-fast', 'repo': 'sample', 'cli': 'claude', 'agentSessionId': 'cl-old', 'label': 'Old'},
            owner='max', worktree=str(fast_wt), status='dead',
        )
        self._assert_one_fast_writer(
            jar, ('/api/terms', {'kind': 'lane-fast', 'repo': 'sample', 'cli': 'codex'}),
            (f'/api/terms/history/{ref}/resume', {}))

    def test_two_handoffs_of_one_fast_source_at_once_leave_one_writer(self):
        # Bug (#4822): both handoffs exclude the same source, so without one lock over check and spawn both replace it.
        _, jar = dh.login()
        fast_wt = self._add_fast_lane()
        pane = _mutate_meta_line(agent_sid='cl-src', cwd=str(fast_wt)) + '\nidle\t\n'
        handoff = ('/api/terms/ct-src1/handoff', {'targetCli': 'codex', 'targetLane': 'lane-fast', 'brief': 'Go on'})
        self._assert_one_fast_writer(
            jar, handoff, handoff, live=[{'id': 'ct-src1', 'kind': 'lane-fast', 'repo': 'sample'}], pane=pane)

    def test_fast_handoff_replaces_its_source_and_refuses_a_later_third_writer(self):
        # Bug (#4822): the locked check must let a Fast to Fast handoff replace its live source, and must still refuse
        # a third writer that started after the early check, with the source left open.
        _, jar = dh.login()
        fast_wt = self._add_fast_lane()
        pane = _mutate_meta_line(agent_sid='cl-src', cwd=str(fast_wt)) + '\nidle\t\n'
        source = {'id': 'ct-src1', 'kind': 'lane-fast', 'repo': 'sample'}
        third = {'id': 'ct-third', 'kind': 'lane-fast', 'repo': 'sample'}
        body = {'targetCli': 'codex', 'targetLane': 'lane-fast', 'brief': 'Go on'}
        r, verbs = self._post_with_fast_writers(
            '/api/terms/ct-src1/handoff', body, jar, early=[source], locked=[source, third], pane=pane)
        self.assertEqual((r.status, r.text), (409, 'Fast lane for sample already has an active session (ct-third)'))
        self.assertNotIn('new-session', verbs)
        self.assertNotIn('kill-session', verbs)

        r, verbs = self._post_with_fast_writers(
            '/api/terms/ct-src1/handoff', body, jar, early=[source], locked=[source], pane=pane)
        self.assertEqual(r.status, 201, r.text)
        self.assertTrue(r.json()['sourceClosed'])
        self.assertLess(verbs.index('new-session'), verbs.index('kill-session'))

    def test_restart_files_includes_mobility_modules(self):
        # Bug: dashboard_service.sh RESTART_FILES omitting new server modules imported by dashboard_server_handler.py.
        svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        tracked = set(res.stdout.splitlines())
        self.assertIn('.claude/scripts/dashboard_server_term_suggest.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term_command_menu.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term_history.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term_history_scan.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term_handoff.py', tracked)

    def test_suggest_builtin_lists_all_cli_commands_and_typed_slash_never_starts_a_read(self):
        # Bug: the builtin kind skipping the access checks, cutting the list at 50, showing scanned skills, answering a
        # failed read with a list; or the typed / picker starting the CLI or using the list of a replaced CLI.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)
        url = '/api/terms/ct-1/suggest?kind=builtin'
        self.assertEqual(dh.get(url).status, 401)
        self.assertEqual(dh.get(url, ana).status, 403)
        self.assertEqual(dh.get(url + '&limit=5', jar).status, 400)
        self.assertEqual(dh.get('/api/terms/host-ct-1/suggest?kind=builtin', jar).status, 400)

        cli = self.tmp / 'claude'
        cli.write_text('one', encoding='utf-8')
        self.addCleanup(shutil.rmtree, _menu._state_dir(), ignore_errors=True)
        _write_skill(self.claude_cfg / 'skills', 'my-skill', 'A skill of the user')
        # A project's file never hides the CLI's command of the same name.
        project_cmd = self.repo / '.claude' / 'commands' / 'cmd-7.md'
        project_cmd.parent.mkdir(parents=True, exist_ok=True)
        project_cmd.write_text('Do seven things\n', encoding='utf-8')
        self.addCleanup(project_cmd.unlink)
        menu = [['model', 'Switch model'], ['my-skill', 'A skill of the user'], ['add-dir', 'Add a model folder'],
                *([f'cmd-{i}', ''] for i in range(60))]
        meta = _ok_tmux(_pane_meta_line(cwd=str(self.repo)) + '\n')
        with mock.patch.object(ds, 'term_tmux_run', return_value=meta), \
                mock.patch.object(_menu, '_cli_binary', return_value=str(cli)), \
                mock.patch.object(_menu, '_cli_version', return_value='1.0') as version, \
                mock.patch.object(_menu, 'read_menu', side_effect=_menu._refuse('the CLI ended <early>')) as read:
            def builtin_names(kind):
                items = dh.get(f'/api/terms/ct-1/suggest?kind={kind}&q=model', jar).json()['items']
                return [it['name'] for it in items if it['source'] == 'builtin']

            failed = dh.get(url, jar)
            self.assertEqual((failed.status, failed.text), (502, 'the CLI ended <early>'))
            self.assertEqual(builtin_names('command'), [])
            self.assertEqual((read.call_count, version.call_count), (1, 1), 'the typed / picker started a process')

            read.side_effect = None
            read.return_value = menu
            body = dh.get(url, jar).json()
            self.assertEqual((body['kind'], body['cli'], body['truncated']), ('builtin', 'claude', False))
            self.assertEqual([it['label'] for it in body['items']],
                             ['/model', '/add-dir', *(f'/cmd-{i}' for i in range(60))])
            self.assertEqual(builtin_names('builtin'), ['model', 'add-dir'])
            self.assertEqual((read.call_count, version.call_count), (2, 2), 'the filter started a process')
            self.assertEqual(builtin_names('command'), ['model', 'add-dir'])
            cli.write_text('two, a new version', encoding='utf-8')
            self.assertEqual(builtin_names('command'), [])
            self.assertEqual((read.call_count, version.call_count), (2, 2), 'the typed / picker started a process')

            # Bug: a damaged saved list taken for none, or ending the request with no reason for the picker.
            # Bug: a record with an incomplete file identity or no command taken as good, so the picker shows an empty or
            # old list and saves it again with a valid identity.
            mark = _menu._binary_mark(str(cli))
            good = {'version': '1.0', 'path': str(cli), 'binary': mark, 'commands': menu}
            bad_fields = ({'binary': [], 'commands': []}, {'binary': []}, {'binary': mark[:-1]},
                          {'binary': [*mark[:-1], None]}, {'path': 'claude'}, {'commands': []})
            for damaged in ('', '{"version": "1.0"}', *(json.dumps({**good, **bad}) for bad in bad_fields)):
                Path(_menu._kept_path('claude')).write_text(damaged, encoding='utf-8')
                for kind in ('builtin', 'command'):
                    with self.subTest(damaged=damaged, kind=kind):
                        reply = dh.get(f'/api/terms/ct-1/suggest?kind={kind}', jar)
                        self.assertEqual(reply.status, 500)
                        self.assertIn('the saved command list of claude is damaged. Delete ', reply.text)
            self.assertEqual((read.call_count, version.call_count), (2, 2), 'a damaged list started a process')


class CommandMenuTests(MenuCliTestCase):
    def test_reads_each_command_of_a_scrolling_menu_once_and_ends_the_tmux_server(self):
        # Bug: rows below the first view or a row the CLI adds late lost, a row read twice, a wrapped description taken
        # for a command, Enter pressed on a command or on `No, exit`, a parent session's variables passed on, or the
        # tmux server left behind.
        with mock.patch.dict(os.environ, {'CLAUDE_CODE_SESSION_ID': 'parent'}):
            commands = _menu.read_menu('claude', self.cli)
        self.assertEqual(commands, STUB_MENU)
        log = self.stub_log()
        self.assertEqual([line for line in log if line.startswith(('enter', 'ran', 'env'))], ['enter on trust'])
        self.assert_server_gone(log)

    def test_a_failed_read_gives_the_reason_keeps_nothing_and_ends_the_tmux_server(self):
        # Bug: the tmux server left behind when the CLI ends early, its last line lost, or a failed read kept as a list.
        self.write_stub_file('fail', 'Not signed in')
        with self.assertRaisesRegex(ds.Refused, r'the CLI ended before its menu was read\. Its last line: Not signed in'):
            _menu.builtin_commands('claude')
        self.assert_server_gone(self.stub_log())
        self.assertEqual(_menu.kept_commands('claude'), [])

    def test_a_foreman_session_reads_the_menu_in_its_private_profile(self):
        # Bug: the read of a Foreman's session starting the CLI in the user's own profile, which can be signed out.
        os.symlink(self.cli, os.path.join(self.stub_dir, 'codex'))
        repo, foreman_dir = Path(self.stub_dir) / 'repo', os.path.join(os.path.realpath(self.stub_dir), 'foreman')
        _init_git_repo(repo, {'README.md': '# Sample\n'})
        os.mkdir(foreman_dir)
        _, jar = dh.login()
        meta = _pane_meta_line(kind='foreman', repo='', cli='codex', foreman_dir=foreman_dir, foreman_cli='codex', cwd=str(repo))
        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(meta + '\n')):
            reply = dh.get('/api/terms/ct-1/suggest?kind=builtin', jar)
        self.assertEqual(reply.status, 200, reply.text)
        self.assertEqual([(it['name'], it['description']) for it in reply.json()['items']], STUB_MENU)
        log = self.stub_log()
        self.assertIn(f'home {foreman_dir}/clients/codex', log)
        self.assert_server_gone(log)

    def test_a_login_shell_that_fails_gives_its_own_error(self):
        # Bug: a login profile that ends with an error shown as a missing CLI alone, with the profile's error lost.
        dh.write(os.path.join(os.environ['HOME'], '.profile'), 'echo "tools.sh: syntax error" >&2\nexit 1\n')
        with self.assertRaisesRegex(ds.Refused, r'did not find claude on its PATH\. It printed: tools\.sh: syntax error'):
            _menu.builtin_commands('claude')

    def test_requests_at_the_same_time_share_one_read_and_a_new_version_starts_one(self):
        # Bug: a second request, during a read or after it, starting the CLI again (also for `--version` alone), an
        # update never read, a reinstall of the same version read again, or the Board's own `claude` started in place
        # of the one a session runs. The stub logs each `--version` start.
        repo = Path(self.stub_dir) / 'repo'
        _init_git_repo(repo, {'README.md': '# Sample\n'})
        _, jar = dh.login()
        meta = _ok_tmux(_pane_meta_line(repo='', cwd=str(repo)) + '\n')

        def request():
            reply = dh.get('/api/terms/ct-1/suggest?kind=builtin', jar)
            self.assertEqual(reply.status, 200, reply.text)
            return [(it['name'], it['description']) for it in reply.json()['items']]

        reading, second, release = threading.Event(), threading.Event(), threading.Event()
        reads = []

        class WatchedFuture(Future):
            def result(self, timeout=None):
                second.set()
                return super().result(timeout)

        def read_menu(cli, binary, foreman_dir):
            reads.append(cli)
            (second if reading.is_set() else reading).set()
            self.assertTrue(release.wait(10))
            return [['model', f'read {len(reads)}']]

        with mock.patch.object(_menu, 'read_menu', read_menu), mock.patch.object(_menu, 'Future', WatchedFuture), \
                mock.patch.object(ds, 'term_tmux_run', return_value=meta), ThreadPoolExecutor(2) as pool:
            try:
                one = pool.submit(request)
                self.assertTrue(reading.wait(10))
                two = pool.submit(request)
                self.assertTrue(second.wait(10))
            finally:
                release.set()
            first = [('model', 'read 1')]
            self.assertEqual((one.result(10), two.result(10), len(reads)), (first, first, 1))
            self.assertEqual((request(), len(reads)), (first, 1))
            self.assertEqual(self.stub_log(), ['version'])
            self.install_stub('1.0.0', ' reinstalled')
            for _ in range(2):
                self.assertEqual((request(), len(reads)), (first, 1))
            self.assertEqual(self.stub_log(), ['version'] * 2)
            self.install_stub('2.0.0')
            for _ in range(2):
                self.assertEqual((request(), len(reads)), ([('model', 'read 2')], 2))
            self.assertEqual(self.stub_log(), ['version'] * 3)

    def test_menu_rows_reads_only_the_menu_beside_the_composer(self):
        # Bug: start-screen tips, a count such as `70 more` or a box border read as a command or a description.
        for name, lines, y, want in (
            ('menu above, tips on the start screen', [
                '  /init - create a file', '', '› /model   choose model', '  /mcp     list tools', '─────', '› /', '─────',
            ], 5, [('model', 'choose model'), ('mcp', 'list tools')]),
            ('menu below, with a count', [
                '─────', '> /', '─────', '> /agents   Inspect subagents', '  /btw      Ask a side question', '   ↓ 70 more',
            ], 1, [('agents', 'Inspect subagents'), ('btw', 'Ask a side question')]),
            ('menu in a box', [
                '   ┃ /cd      Change folder  ┃', '   ┃ /exit (quit)  Exit     ┃', '   ┃', '   ┃  /', '   ┃',
            ], 3, [('cd', 'Change folder'), ('exit', 'Exit')]),
        ):
            with self.subTest(name):
                self.assertEqual(_menu.menu_rows(lines, y)[0], want)
        self.assertIsNone(_menu.menu_rows(['  /init - create a file', '', '› /'], 2))


if __name__ == '__main__':
    unittest.main()
