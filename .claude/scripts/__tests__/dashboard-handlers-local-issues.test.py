# SPDX-License-Identifier: Apache-2.0
"""Tests for /api/tracker/local/issues* (dashboard_server_tracker.py + dashboard_server_tracker_local.py)
through Handler in-process (dashboard_handlers.py): auth/CSRF/admin gating, issueform() validation,
path-traversal and malformed-path rejection, RESTART_FILES tracking, and real _LOCAL_HOST_DRIVER CRUD
against temp git repos in both storage='state' and storage='repo' modes (including symlink refusal)."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import RULINGS, ds, fresh_control

PW_MEMBER = 'ana horse battery'
ENGINE_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
VALID_BODY = '## Context\nFix offline bug.\n\n## Done when\n- Test passes.\n'


def _cp(argv, rc=0, out='', err=''):
    return subprocess.CompletedProcess(argv, rc, out, err)


def _rulings():
    return [json.loads(line) for line in dh.lines(RULINGS) if line.strip()]


def _patch(path, body, jar=None, origin=None):
    headers = [*dh.page(origin=dh.U if origin is None else origin), ('Content-Type', 'application/json')]
    return dh.call('PATCH', path, body=body, headers=headers, jar=jar)


def _raw_get(raw_path, jar=None):
    """Send GET in-process through Handler with the exact raw path (no URL normalization)."""
    resp = dh.get(raw_path, jar)
    return resp.status, resp.text


def _local_driver_exec(op, payload, repo_root, env_extra=None):
    dst = __import__('dashboard_server_tracker')
    env = dict(os.environ, PYTHONPATH=os.path.join(ENGINE_ROOT, 'conveyor'), CONVEYOR_MAIN=repo_root, CONVEYOR_LOCAL_OP=op)
    if env_extra:
        env.update(env_extra)
    stdin = json.dumps({**payload, 'engine': ENGINE_ROOT, 'root': repo_root}) + '\n'
    return subprocess.run(
        [sys.executable, '-S', '-c', dst._LOCAL_HOST_DRIVER],
        env=env, input=stdin, capture_output=True, text=True, timeout=30, check=False,
    )


def _init_repo(repo_dir, tracker_cfg):
    os.makedirs(os.path.join(repo_dir, '.conveyor'), exist_ok=True)
    subprocess.run(['git', 'init', '-q', repo_dir], check=True)
    pack = {
        'owner': {'name': 'owner'},
        'labels': {
            'built': 'awaiting-deploy',
            'followup': 'conveyor-followup',
            'type': 'bug',
            'priorities': ['P0', 'P1'],
            'areaPrefix': 'area:',
            'nonProductAreas': ['area:engine'],
        },
        'productPaths': ['src/'],
        'linkFromMain': [],
        'push': {'env': {}, 'check': False},
        'remote': 'origin',
        'defaultBranch': 'main',
        'models': {'allowed': {'claude': ['claude-sonnet-5-5'], 'codex': ['gpt-6.1-sol'], 'claude-reviewer': ['claude-sonnet-5-5']}},
        'test': {'command': 'true'},
        'tunables': {'poll': 10},
        'tracker': tracker_cfg,
    }
    with open(os.path.join(repo_dir, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
        json.dump(pack, f, indent=2)


def _read_control(repo_dir):
    path = os.path.join(repo_dir, 'conveyor', 'state', 'control.json')
    if not os.path.exists(path):
        return {}
    with open(path, encoding='utf-8') as f:
        return json.load(f)


class LocalIssueRoutes(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        fresh_control()
        self.adm = dh.login(trust=True, label='loc-admin')[1]
        self.assertIsNone(dh.cli_add('ana', PW_MEMBER, admin=False))
        self.mem = dh.login(user='ana', password=PW_MEMBER, trust=True, label='loc-mem')[1]

    def _mock_host(self):
        p = mock.patch.object(ds, 'conveyor_host', return_value=('buildbox', None, '/remote/main', {'sample': '/remote/sample'}))
        p.start()
        self.addCleanup(p.stop)

    def _mock_run(self, fn):
        p = mock.patch.object(ds, 'run_script', side_effect=fn)
        p.start()
        self.addCleanup(p.stop)

    def test_auth_csrf_and_admin_gating(self):
        # Bug caught: unauthenticated or non-admin reads (GET) or member/cross-origin mutations reaching /api/tracker/local/issues*.
        self._mock_host()
        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))

        self.assertEqual(dh.get('/api/tracker/local/issues?repo=sample').status, 401)
        self.assertEqual(dh.get('/api/tracker/local/issues/1?repo=sample').status, 401)
        self.assertEqual(dh.get('/api/tracker/local/issues?repo=sample', self.mem).status, 403)
        self.assertEqual(dh.get('/api/tracker/local/issues/1?repo=sample', self.mem).status, 403)

        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps({'ok': True, 'issues': [], 'labels': []})))
        ra = dh.get('/api/tracker/local/issues?repo=sample', self.adm)
        self.assertEqual(ra.status, 200, ra.text)
        # Bug caught: dead isAdmin field left on admin-only local-issue GET replies.
        self.assertNotIn('isAdmin', ra.json())

        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))
        check = {'body': VALID_BODY}
        self.assertEqual(dh.post('/api/tracker/local/issues/check', check).status, 401)
        self.assertEqual(dh.post('/api/tracker/local/issues/check', check, self.mem).status, 403)
        self.assertEqual(dh.post('/api/tracker/local/issues/check', check, self.adm, origin='https://evil.example').status, 403)

        create = {'repo': 'sample', 'title': 'Task', 'body': VALID_BODY, 'destination': 'held'}
        self.assertEqual(dh.post('/api/tracker/local/issues', create).status, 401)
        self.assertEqual(dh.post('/api/tracker/local/issues', create, self.mem).status, 403)
        self.assertEqual(dh.post('/api/tracker/local/issues', create, self.adm, origin='https://evil.example').status, 403)

        patch_body = {'repo': 'sample', 'title': 'Updated'}
        self.assertEqual(_patch('/api/tracker/local/issues/1', patch_body).status, 401)
        self.assertEqual(_patch('/api/tracker/local/issues/1', patch_body, self.mem).status, 403)
        self.assertEqual(_patch('/api/tracker/local/issues/1', patch_body, self.adm, origin='https://evil.example').status, 403)

        comment_body = {'repo': 'sample', 'body': 'note'}
        self.assertEqual(dh.post('/api/tracker/local/issues/1/comments', comment_body).status, 401)
        self.assertEqual(dh.post('/api/tracker/local/issues/1/comments', comment_body, self.mem).status, 403)
        self.assertEqual(dh.post('/api/tracker/local/issues/1/comments', comment_body, self.adm, origin='https://evil.example').status, 403)

    def test_post_check_uses_filing_donewhen_issueform(self):
        # Bug caught: live composer check diverging from filing_donewhen.issueform() (e.g. no-break space bullets or fenced items).
        self._mock_host()
        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))

        ok_res = dh.post('/api/tracker/local/issues/check', {'body': VALID_BODY}, self.adm)
        self.assertEqual(ok_res.status, 200, ok_res.text)
        self.assertEqual(ok_res.json(), {'ok': True, 'error': '', 'items': 1})

        for bad_body in (
            'no done when section here',
            '## Done when\n- one\n## Done when\n- two\n',
            '## Done when\n```\n- fenced\n```\n',
            '## Done when\n- \u00a0\n##\u00a0Notes\n- y\n',
        ):
            r = dh.post('/api/tracker/local/issues/check', {'body': bad_body}, self.adm)
            self.assertEqual(r.status, 200, (bad_body, r.text))
            self.assertFalse(r.json()['ok'], bad_body)
            self.assertIn('Done when', r.json()['error'])

        self.assertEqual(dh.post('/api/tracker/local/issues/check', {'body': 123}, self.adm).status, 400)
        self.assertEqual(dh.post('/api/tracker/local/issues/check', {'body': VALID_BODY, 'extra': 1}, self.adm).status, 400)
        self.assertEqual(dh.get('/api/tracker/local/issues/check', self.adm).status, 405)

    def test_post_validates_issueform_and_logs_ruling(self):
        # Bug caught: POST /api/tracker/local/issues bypassing issueform() or accepting invalid destination values.
        self._mock_host()
        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))

        for bad_body in (
            'no done when section here',
            '## Done when\n- one\n## Done when\n- two\n',
            '## Done when\n```\n- fenced\n```\n',
        ):
            r = dh.post('/api/tracker/local/issues', {'repo': 'sample', 'title': 'T', 'body': bad_body}, self.adm)
            self.assertEqual(r.status, 400, (bad_body, r.text))
            self.assertIn('Done when', r.json()['error'])

        r_dest = dh.post('/api/tracker/local/issues', {
            'repo': 'sample', 'title': 'T', 'body': VALID_BODY, 'destination': 'later',
        }, self.adm)
        self.assertEqual(r_dest.status, 400, r_dest.text)

        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps({
            'ok': True, 'destination': 'queue', 'issue': {'number': 3, 'title': 'T'},
        })))
        r_ok = dh.post('/api/tracker/local/issues', {
            'repo': 'sample', 'title': 'T', 'body': VALID_BODY, 'destination': 'queue',
        }, self.adm)
        self.assertEqual(r_ok.status, 201, r_ok.text)
        self.assertEqual(r_ok.json()['issue']['number'], 3)
        self.assertTrue(any('local issue create sample' in x.get('question', '') for x in _rulings()))

    def test_rejects_path_traversal_and_malformed_paths(self):
        # Bug caught: traversal segments, encoded dots, leading-zero numbers, or unknown query keys passing route parsing.
        self._mock_host()
        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))
        for raw_path in (
            '/api/tracker/local/issues/../config?repo=sample',
            '/api/tracker/local/issues/%2e%2e?repo=sample',
            '/api/tracker/local/issues/01?repo=sample',
            '/api/tracker/local/issues/abc?repo=sample',
            '/api/tracker/local/issues/1/extra?repo=sample',
            '/api/tracker/local/issues?repo=sample&state=bogus',
            '/api/tracker/local/issues?repo=sample&extra=1',
        ):
            status, body = _raw_get(raw_path, self.adm)
            self.assertEqual(status, 400, (raw_path, status, body))

        r405 = _patch('/api/tracker/local/issues/1/comments', {'repo': 'sample', 'body': 'x'}, self.adm)
        self.assertEqual(r405.status, 405, r405.text)

    def test_restart_files_tracks_dashboard_server_tracker_local(self):
        # Bug caught: omitting dashboard_server_tracker_local.py from RESTART_FILES leaves running servers stale after update.
        svc = os.path.join(ENGINE_ROOT, '.claude', 'scripts', 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', f'source "{svc}" && printf "%s\\n" "${{RESTART_FILES[@]}}"'],
                             capture_output=True, text=True, check=True)
        self.assertIn('.claude/scripts/dashboard_server_tracker_local.py', res.stdout.splitlines())

    def _seed_stale_wake(self, repo):
        # Bug caught (#3928): creating an issue in the Board did not touch loop.wake when no loop ran, delaying watch.py.
        wake_path = os.path.join(repo, 'conveyor', 'state', 'loop.wake')
        self.assertTrue(os.path.exists(wake_path), 'create did not touch loop.wake with no loop running')
        with open(wake_path, 'w', encoding='utf-8') as f:
            f.write('123456\n')
        os.utime(wake_path, (1_700_000_000, 1_700_000_000))
        return wake_path

    def _assert_wake_advanced(self, wake_path):
        with open(wake_path, encoding='utf-8') as f:
            self.assertEqual(f.read(), '123456\n', 'touch_wake clobbered existing wake timestamp')
        self.assertGreater(os.stat(wake_path).st_mtime, 1_700_000_000, 'second create did not advance loop.wake mtime')

    def test_host_driver_state_storage_lifecycle(self):
        # Bug caught: local-create/list/get/patch/comment failing to persist Markdown, update control.json Held/Queue, or enforce issueform on host.
        with tempfile.TemporaryDirectory() as td:
            repo = os.path.join(td, 'repo')
            env_extra = {'XDG_CONFIG_HOME': os.path.join(td, 'xdg'), 'XDG_DATA_HOME': os.path.join(td, 'data')}
            _init_repo(repo, {'type': 'local', 'storage': 'state', 'forge': 'none'})

            r_bad = _local_driver_exec('create', {'title': 'Bad', 'body': 'missing section', 'destination': 'held'}, repo, env_extra)
            self.assertEqual(r_bad.returncode, 2, r_bad.stdout + r_bad.stderr)
            self.assertFalse(os.path.exists(os.path.join(repo, 'conveyor', 'state', 'local-issues', '0001.md')))

            r_held = _local_driver_exec('create', {
                'title': 'Held item', 'body': VALID_BODY, 'labels': ['bug', 'P1'], 'milestone': 'v1', 'destination': 'held', 'author': 'owner',
            }, repo, env_extra)
            self.assertEqual(r_held.returncode, 0, r_held.stdout + r_held.stderr)
            held_issue = json.loads(r_held.stdout)['issue']
            self.assertEqual(held_issue['number'], 1)
            self.assertEqual(held_issue['milestone'], {'title': 'v1'})
            # A new local issue used to look like an explicit owner hold.
            ctl = _read_control(repo)
            self.assertIn(1, ctl.get('held', []))
            self.assertIn(1, ctl['startSeen'])
            self.assertNotIn(1, ctl.get('handHeld', []))
            wake_path = self._seed_stale_wake(repo)

            r_queue = _local_driver_exec('create', {
                'title': 'Queued item', 'body': VALID_BODY, 'labels': ['P0'], 'destination': 'queue', 'author': 'owner',
            }, repo, env_extra)
            self.assertEqual(r_queue.returncode, 0, r_queue.stdout + r_queue.stderr)
            self.assertEqual(json.loads(r_queue.stdout)['issue']['number'], 2)
            self._assert_wake_advanced(wake_path)
            ctl = _read_control(repo)
            self.assertNotIn(2, ctl.get('held', []))
            self.assertIn(2, ctl.get('startSeen', []))

            r_list = _local_driver_exec('list', {'state': 'open'}, repo, env_extra)
            self.assertEqual(r_list.returncode, 0, r_list.stdout + r_list.stderr)
            self.assertEqual([i['number'] for i in json.loads(r_list.stdout)['issues']], [1, 2])

            # Bug caught: PATCH with milestone=None failing to clear an existing milestone while reporting success (E3).
            r_clear_ms = _local_driver_exec('patch', {'number': 1, 'milestone': None}, repo, env_extra)
            self.assertEqual(r_clear_ms.returncode, 0, r_clear_ms.stdout + r_clear_ms.stderr)
            self.assertIsNone(json.loads(r_clear_ms.stdout)['issue']['milestone'])

            # Bug caught: PATCH combining comment with an edit silently dropping the comment (E4).
            r_edit_cmt = _local_driver_exec('patch', {'number': 1, 'title': 'Renamed with note', 'comment': 'paired comment'}, repo, env_extra)
            self.assertEqual(r_edit_cmt.returncode, 0, r_edit_cmt.stdout + r_edit_cmt.stderr)
            ec_issue = json.loads(r_edit_cmt.stdout)['issue']
            self.assertEqual(ec_issue['title'], 'Renamed with note')
            self.assertEqual(ec_issue['comments'][-1]['body'], 'paired comment')

            r_patch = _local_driver_exec('patch', {
                'number': 1, 'title': 'Renamed', 'labels': ['area:ui'], 'state': 'closed', 'stateReason': 'not planned',
            }, repo, env_extra)
            self.assertEqual(r_patch.returncode, 0, r_patch.stdout + r_patch.stderr)
            patched = json.loads(r_patch.stdout)['issue']
            self.assertEqual(patched['title'], 'Renamed')
            self.assertEqual(patched['state'], 'CLOSED')
            self.assertEqual(patched['stateReason'], 'NOT_PLANNED')
            self.assertEqual([lbl['name'] for lbl in patched['labels']], ['area:ui'])

            r_reopen = _local_driver_exec('patch', {'number': 1, 'state': 'open'}, repo, env_extra)
            self.assertEqual(r_reopen.returncode, 0, r_reopen.stdout + r_reopen.stderr)
            self.assertEqual(json.loads(r_reopen.stdout)['issue']['state'], 'OPEN')

            r_cmt = _local_driver_exec('comment', {'number': 1, 'body': 'checked locally', 'author': 'alice'}, repo, env_extra)
            self.assertEqual(r_cmt.returncode, 0, r_cmt.stdout + r_cmt.stderr)
            cmt_data = json.loads(r_cmt.stdout)
            self.assertEqual(cmt_data['issue']['comments'][-1]['body'], 'checked locally')
            self.assertEqual(cmt_data['issue']['comments'][-1]['author']['login'], 'alice')

    def test_host_driver_repo_storage_and_security_guards(self):
        # Bug caught: local endpoint allowing symlinked storage, path traversal, or non-local repo access.
        with tempfile.TemporaryDirectory() as td:
            outside = os.path.join(td, 'outside')
            os.makedirs(outside)
            env_extra = {'XDG_CONFIG_HOME': os.path.join(td, 'xdg'), 'XDG_DATA_HOME': os.path.join(td, 'data')}

            repo = os.path.join(td, 'repo-ok')
            _init_repo(repo, {'type': 'local', 'storage': 'repo', 'forge': 'none'})
            r_ok = _local_driver_exec('create', {'title': 'Repo task', 'body': VALID_BODY, 'destination': 'held'}, repo, env_extra)
            self.assertEqual(r_ok.returncode, 0, r_ok.stdout + r_ok.stderr)
            self.assertTrue(os.path.isfile(os.path.join(repo, '.conveyor', 'issues', '0001.md')))

            repo_sym = os.path.join(td, 'repo-sym')
            _init_repo(repo_sym, {'type': 'local', 'storage': 'repo', 'path': '.conveyor/link-issues'})
            os.symlink(outside, os.path.join(repo_sym, '.conveyor', 'link-issues'))
            r_sym = _local_driver_exec('list', {'state': 'open'}, repo_sym, env_extra)
            self.assertEqual(r_sym.returncode, 2, r_sym.stdout + r_sym.stderr)
            self.assertIn('symlink', r_sym.stdout.lower())

            repo_trav = os.path.join(td, 'repo-trav')
            _init_repo(repo_trav, {'type': 'local', 'storage': 'repo', 'path': '../escape'})
            r_trav = _local_driver_exec('create', {'title': 'Bad', 'body': VALID_BODY, 'destination': 'held'}, repo_trav, env_extra)
            self.assertEqual(r_trav.returncode, 2, r_trav.stdout + r_trav.stderr)
            self.assertIn('traversal', r_trav.stdout.lower())

            repo_gh = os.path.join(td, 'repo-gh')
            _init_repo(repo_gh, {'type': 'github', 'repo': 'o/r'})
            r_gh = _local_driver_exec('list', {'state': 'open'}, repo_gh, env_extra)
            self.assertEqual(r_gh.returncode, 4, r_gh.stdout + r_gh.stderr)
            self.assertIn('not configured for a local', r_gh.stdout.lower())


if __name__ == '__main__':
    unittest.main()
