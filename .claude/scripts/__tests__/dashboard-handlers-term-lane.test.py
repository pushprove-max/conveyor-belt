# SPDX-License-Identifier: Apache-2.0
"""Fast and Research lane terminal launcher tests (dashboard_server_term_lane.py): host config lookup, symlink/ownership
checks, worktree verification (conveyor/lib/lane.sh for Fast; detached linked worktree for Research), CLI validation
(rejecting bare shells for Research), exclusive `lane research exec --cli` launch, real tmux launch, and RESTART_FILES."""
import json
import os
import shlex
import shutil
import socket
import subprocess
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import AU, ds
from term_lane_helpers import add_worktree, init_main_repo, lane_env_args

REAL_TMUX = shutil.which('tmux')


def wrap_lane_cmd(cmd):
    return ds.term_prepend_path_cmd(os.path.join(ds.PLUGIN_ROOT, 'bin'), cmd)


def checked_fast_cmd(env_prefix, cli, command):
    engine = os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')
    return wrap_lane_cmd(
        f'{env_prefix} bash {engine} lane fast check --cli {cli} || '
        f'{{ echo "Press Enter to close."; read -r reply; exit 1; }}; exec {command}'
    )


def unlock_local(jar):
    return dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)


class TerminalFastLaneLauncher(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _start_tmux_fixture(self, extra_env=None):
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        sock_dir = tempfile.mkdtemp(prefix='ctl.')
        os.chmod(sock_dir, 0o700)
        sock = os.path.join(sock_dir, 'tmux.sock')
        cfg = os.path.join(sock_dir, 'term.conf')
        log = os.path.join(sock_dir, 'tmux.log')
        wrap = os.path.join(sock_dir, 'tmux-wrap')
        dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\n', mode=0o600)
        dh.write(
            wrap,
            '#!/usr/bin/env bash\n'
            f'printf "TMUX=%s\\t" "${{TMUX-<unset>}}" >> "{log}"\n'
            f'printf "%s\\n" "$*" >> "{log}"\n'
            f'exec "{REAL_TMUX}" "$@"\n',
            mode=0o755,
        )
        # stub: keep lane tmux panes from launching real CLIs that write into dh.M/home and race dh.fresh()'s rmtree.
        for cli in ('claude', 'codex', 'opencode', 'agy'):
            dh.write(os.path.join(dh.BIN, cli), '#!/usr/bin/env bash\n[ "$1" != --version ] || exit 0\nexec cat\n', mode=0o755)
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        if extra_env:
            env.update(extra_env)
        res = subprocess.run([REAL_TMUX, '-S', sock, '-f', cfg, 'start-server'],
                             env=env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'tmux start-server failed: {res.stderr!r}')
        saved = {k: os.environ.get(k) for k in ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_TMUX_BIN')}
        os.environ['CONVEYOR_TERM_SOCKET_DIR'] = sock_dir
        os.environ.pop('CONVEYOR_TERM_SOCKET', None)
        os.environ['CONVEYOR_TERM_TMUX_BIN'] = wrap

        def cleanup():
            subprocess.run([REAL_TMUX, '-N', '-S', sock, 'kill-server'],
                           env=env, capture_output=True, check=False)
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            shutil.rmtree(sock_dir, ignore_errors=True)

        self.addCleanup(cleanup)
        return log

    def _write_host(self, records, extra=None):
        short_host = socket.gethostname().split('.')[0]
        data = {'host': short_host, 'main': records[0]['main'], 'records': records}
        if extra:
            data.update(extra)
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(data))

    def _enroll_and_unlock(self):
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        return jar

    def test_fast_start_upgrades_read_block_without_allowing_push(self):
        log = self._start_tmux_fixture()
        main = init_main_repo(os.path.join(dh.M, 'api'))
        lane = add_worktree(main, main + '-fast-lane', 'fast-lane')
        self._write_host([{'repo': 'api', 'main': main}])
        jar = self._enroll_and_unlock()
        request = {'kind': 'lane-fast', 'repo': 'api', 'cli': 'claude'}
        # Run the SSH server command locally so an unblocked push would reach the remote.
        env = dict(os.environ, GIT_SSH_VARIANT='simple', GIT_SSH_COMMAND="""sh -c 'exec sh -c "$2"' sh""")
        url = 'ssh://example.com' + main

        def git(*args, check=True):
            return subprocess.run(['git', '-C', lane, *args], env=env, check=check, capture_output=True, text=True)

        git('config', 'extensions.worktreeConfig', 'true')
        git('config', '--worktree', 'protocol.allow', 'never')
        for protocol in ('git', 'ssh', 'https'):
            git('config', '--worktree', f'protocol.{protocol}.allow', 'never')
        self.assertNotEqual(git('ls-remote', url, check=False).returncode, 0)
        lock = git('rev-parse', '--absolute-git-dir').stdout.strip() + '/config.worktree.lock'
        dh.write(lock, '')
        self.assertEqual(dh.post('/api/terms', request, jar).status, 409)
        if os.path.exists(log):
            self.assertFalse(any('new-session' in line for line in dh.lines(log)))
        os.unlink(lock)
        self.assertEqual(dh.post('/api/terms', request, jar).status, 201)
        self.assertIn('refs/heads/main', git('ls-remote', url).stdout)
        git('fetch', url, 'main')
        self.assertNotEqual(git('push', '--no-verify', url, 'HEAD:refs/heads/leak', check=False).returncode, 0)
        self.assertNotIn('refs/heads/leak', git('ls-remote', url).stdout)

    def test_lane_fast_cli_validation_and_tmux_launch(self):
        # Bug: POST /api/terms refused kind=lane-fast, accepted invalid CLIs or extra keys, or spawned the selected
        # CLI (including agy for antigravity and login shell for shell-local) without unsetting CONVEYOR_FOREMAN* /
        # CONVEYOR_CARD and setting CONVEYOR_MAIN inside the Fast lane.
        log = self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        lanes_dir = os.path.join(dh.M, 'lanes')
        os.makedirs(lanes_dir, exist_ok=True)
        default_wt = add_worktree(api, os.path.join(lanes_dir, 'api-fast-lane'), 'fast-lane')
        self._write_host([{'repo': 'api', 'main': api}], extra={'lanesDir': lanes_dir})
        jar = self._enroll_and_unlock()

        for bad in (
            {'kind': 'lane-fast', 'repo': 'api'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'bash'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'claude', 'extra': '1'},
            {'kind': 'lane-fast', 'repo': '../bad', 'cli': 'claude'},
        ):
            self.assertEqual(dh.post('/api/terms', bad, jar).status, 400, f'should reject {bad!r}')

        real_wt = os.path.realpath(default_wt)
        env_prefix = shlex.join(lane_env_args(os.path.realpath(api)))
        for cli, expect_cmd in (
            ('claude', 'claude --permission-mode auto'),
            ('codex', 'codex --approve-for-me -c sandbox_workspace_write.network_access=true'),
            ('opencode', 'opencode --auto'),
            ('antigravity', 'agy --mode auto'),
            ('shell-local', shlex.join(['sh', '-c', 'exec "${SHELL:-/bin/sh}" -l'])),
        ):
            r = dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'api', 'cli': cli}, jar)
            self.assertEqual((r.status, r.headers.get('Cache-Control')), (201, 'no-store'))
            sess = r.json()
            self.assertEqual(sess['kind'], 'lane-fast')
            self.assertEqual(sess['repo'], 'api')
            self.assertEqual(sess['cli'], cli)
            if cli == 'shell-local':
                self.assertNotIn('mode', sess)
            else:
                self.assertEqual(sess['mode'], 'auto')
            want_label = 'api fast lane (shell)' if cli == 'shell-local' else f'api fast lane ({cli})'
            self.assertEqual(sess['label'], want_label)
            tmux_lines = dh.lines(log)
            launch = next((ln for ln in tmux_lines if f'-s {sess["id"]} -c {real_wt}' in ln), '')
            self.assertTrue(launch, f'expected tmux launch in {real_wt} for {cli}: {tmux_lines!r}')
            self.assertIn('@conveyor_kind lane-fast', launch)
            self.assertIn('@conveyor_repo api', launch)
            self.assertIn(f'@conveyor_cli {cli}', launch)
            if cli == 'shell-local':
                self.assertNotIn('@conveyor_mode', launch)
            else:
                self.assertIn('@conveyor_mode auto', launch)
            if cli == 'shell-local':
                want_shell = ds.term_prepend_path_cmd(
                    os.path.join(ds.PLUGIN_ROOT, 'bin'), None, env_args=lane_env_args(os.path.realpath(api)),
                )
                self.assertIn(f'-c {real_wt} {checked_fast_cmd(env_prefix, cli, want_shell)} ; set-option', launch)
            else:
                self.assertIn(f'-c {real_wt} {checked_fast_cmd(env_prefix, cli, f"{env_prefix} {expect_cmd}")} ; set-option', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # Explicit records[].lanes.fast.worktree is also honored when it is a verified linked worktree on fast-lane.
        custom_wt = add_worktree(api, os.path.join(dh.M, 'custom-fast'), 'fast-lane-alt')
        subprocess.run(['git', '-C', default_wt, 'checkout', '-q', '--detach'], check=True)
        subprocess.run(['git', '-C', custom_wt, 'checkout', '-q', 'fast-lane'], check=True)
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'fast': {'worktree': custom_wt}}}])
        r = dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'api', 'cli': 'codex'}, jar)
        self.assertEqual(r.status, 201, r.body)
        custom_real = os.path.realpath(custom_wt)
        launch = next((ln for ln in dh.lines(log) if f'-s {r.json()["id"]} -c {custom_real}' in ln), '')
        self.assertTrue(launch, f'expected launch in explicit worktree {custom_real}')
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)

    def test_lane_fast_rejects_missing_symlink_wrong_owner_non_worktree_and_wrong_branch(self):
        # Bug: launching kind=lane-fast without checking lstat/ownership/lanefind allowed entering missing,
        # symlinked (including trailing slash), wrong-owner, non-worktree, main-checkout, or non-fast-lane folders.
        self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        other = init_main_repo(os.path.join(dh.M, 'other'))
        good_wt = add_worktree(api, os.path.join(dh.M, 'good-fast'), 'fast-lane')
        other_wt = add_worktree(other, os.path.join(dh.M, 'other-fast'), 'fast-lane')
        wrong_br_wt = add_worktree(api, os.path.join(dh.M, 'wrong-br'), 'topic')
        detached_wt = add_worktree(api, os.path.join(dh.M, 'detached-wt'), 'tmp', detach=True)
        plain_dir = os.path.join(dh.M, 'plain-dir')
        os.makedirs(plain_dir, exist_ok=True)
        plain_file = os.path.join(dh.M, 'plain-file')
        dh.write(plain_file, 'not a dir\n')
        sub_dir = os.path.join(good_wt, 'sub')
        os.makedirs(sub_dir, exist_ok=True)
        symlink_wt = os.path.join(dh.M, 'symlink-fast')
        os.symlink(good_wt, symlink_wt)
        missing_wt = os.path.join(dh.M, 'missing-fast')

        jar = self._enroll_and_unlock()
        # Unknown repo.
        self._write_host([{'repo': 'api', 'main': api}])
        self.assertEqual(dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'nope', 'cli': 'claude'}, jar).status, 409)

        cases = (
            ('missing', missing_wt, 'missing'),
            ('symlink', symlink_wt, 'symlink'),
            ('symlink trailing slash', symlink_wt + '/', 'symlink'),
            ('plain file', plain_file, 'not a folder'),
            ('plain dir', plain_dir, 'not a linked worktree'),
            ('other repo worktree', other_wt, 'not a linked worktree'),
            ('subdirectory', sub_dir, 'not a linked worktree'),
            ('wrong branch', wrong_br_wt, 'not on branch fast-lane'),
            ('detached HEAD', detached_wt, 'not on branch fast-lane'),
            ('relative path', 'relative/fast', 'invalid'),
            ('dotdot path', good_wt + '/../good-fast', '".."'),
        )
        for label, wt, needle in cases:
            self._write_host([{'repo': 'api', 'main': api, 'lanes': {'fast': {'worktree': wt}}}])
            r = dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'api', 'cli': 'claude'}, jar)
            self.assertEqual(r.status, 409, f'{label}: expected 409, got {r.status} {r.body!r}')
            self.assertIn(needle, r.body.decode(), f'{label}: expected {needle!r} in {r.body!r}')

        # Main checkout checked out on fast-lane must also be refused (not a linked worktree).
        main_only = init_main_repo(os.path.join(dh.M, 'main-on-fast'))
        subprocess.run(['git', '-C', main_only, 'checkout', '-q', '-b', 'fast-lane'], check=True)
        self._write_host([{'repo': 'api', 'main': main_only, 'lanes': {'fast': {'worktree': main_only}}}])
        r_main = dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'api', 'cli': 'claude'}, jar)
        self.assertEqual(r_main.status, 409)
        self.assertIn('main checkout', r_main.body.decode())

        # Wrong-owner Fast lane directory must be refused.
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'fast': {'worktree': good_wt}}}])
        real_lstat = os.lstat
        with mock.patch.object(os, 'lstat', side_effect=lambda p: mock.Mock(
            st_mode=real_lstat(p).st_mode, st_uid=os.getuid() + 1 if p == good_wt else real_lstat(p).st_uid
        )):
            with self.assertRaises(ds.Refused) as ctx:
                ds._term_check_lane_dir(good_wt, 'api')
            self.assertEqual(ctx.exception.code, 409)
            self.assertIn('not owned by this user', str(ctx.exception))

        # Verify RESTART_FILES includes the Fast lane terminal server part.
        svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('.claude/scripts/dashboard_server_term_lane.py', set(res.stdout.splitlines()))

    def test_lane_research_checks_pack_cli_and_unhashable_kind(self):
        # Bug: unhashable kind crashed POST /api/terms with TypeError instead of 400 + bad-body audit (E2), and
        # POST /api/terms ignored lanes.research.cli in .conveyor/project.json before spawning tmux (E1).
        self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        add_worktree(api, f'{api}-research', 'unused', detach=True)
        self._write_host([{'repo': 'api', 'main': api}])
        jar = self._enroll_and_unlock()

        for bad in ({'kind': [], 'repo': 'api', 'cli': 'claude'}, {'kind': {}, 'repo': 'api', 'cli': 'claude'}):
            self.assertEqual(dh.post('/api/terms', bad, jar).status, 400, f'should reject {bad!r}')
        audit_pairs = {
            (r['action'], r.get('result'), r.get('status'), r.get('reason'))
            for r in (json.loads(line) for line in dh.lines(AU) if line.strip())
        }
        self.assertIn(('term-create', 'refused', 400, 'bad-body'), audit_pairs)

        pack_path = os.path.join(api, '.conveyor', 'project.json')
        # Missing lanes.research is refused and omitted from GET /api/terms researchClis.
        self.assertEqual(dh.get('/api/terms', jar).json()['researchClis'], {})
        r_missing = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': 'claude'}, jar)
        self.assertEqual(r_missing.status, 409)
        self.assertIn('not configured', r_missing.body.decode())

        # Invalid lanes.research.cli is refused and omitted from researchClis.
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'bash', 'model': 'm', 'effort': 'low'}}}))
        self.assertEqual(dh.get('/api/terms', jar).json()['researchClis'], {})
        r_invalid = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': 'claude'}, jar)
        self.assertEqual(r_invalid.status, 409)
        self.assertIn('invalid', r_invalid.body.decode())

        # Mismatched CLI against lanes.research.cli is now allowed (#3853) rather than refused with 409.
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'codex', 'model': 'm', 'effort': 'low'}}}))
        self.assertEqual(dh.get('/api/terms', jar).json()['researchClis'], {'api': 'codex'})
        r_mismatch = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': 'claude'}, jar)
        self.assertEqual(r_mismatch.status, 201, r_mismatch.body)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r_mismatch.json()['id']}, jar).status, 200)

    def _assert_research_model_catalog(self, api, pack_path, jar):
        # A missing report must not advertise built-in models or their efforts.
        init_cap = dh.get('/api/terms', jar).json()
        self.assertEqual(init_cap['researchModels'], {})
        self.assertEqual(init_cap['models']['api'], {'claude': [], 'codex': [], 'opencode': [], 'antigravity': []})
        self.assertFalse(any(init_cap['efforts'].values()))

        # clis.json drives models and efforts even when project.json has a narrower legacy list.
        dh.write(os.path.join(api, 'conveyor', 'state', 'clis.json'), json.dumps({'clis': {
            'claude': None,
            'codex': ['cx-from-clis', 'cx-build'],
            'opencode': ['p/m', 'missing-slash'],
            'antigravity': ['gemini-4-neon-low', 'gemini-4-neon-high', 'gemini-plain', '-bad-agy'],
        }}))
        dh.write(pack_path, json.dumps({
            'lanes': {'research': {'cli': 'claude', 'model': 'cl-1', 'effort': 'low'}},
            'models': {'allowed': {'claude': ['cl-1'], 'codex-builder': ['cx-only-pack']}},
        }))
        cap = dh.get('/api/terms', jar).json()
        self.assertEqual(cap['researchModels'], {'api': 'cl-1'})
        self.assertEqual(cap['models']['api']['claude'], [])
        self.assertEqual(cap['models']['api']['codex'], ['cx-from-clis', 'cx-build'])
        self.assertEqual(cap['models']['api']['opencode'], ['opencode:p/m'])
        self.assertEqual(cap['models']['api']['antigravity'], ['gemini-4-neon', 'gemini-plain'])
        self.assertEqual(cap['efforts']['antigravity']['gemini-4-neon'], ['low', 'high'])
        self.assertEqual(cap['efforts']['antigravity']['gemini-plain'], ['low', 'medium', 'high', 'xhigh', 'max'])

    def test_repo_models_and_research_lane_cli_model_override(self):
        # Bug (#3861): GET /api/terms returned the legacy pack list instead of clis.json with folded Antigravity
        # models and per-model efforts, or POST /api/terms failed to resolve/validate effort flags for Research lane.
        log = self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        wt = add_worktree(api, f'{api}-research', 'unused', detach=True)
        self._write_host([{'repo': 'api', 'main': api}])
        jar = self._enroll_and_unlock()
        wt_real = os.path.realpath(wt)
        env_prefix = shlex.join(lane_env_args(os.path.realpath(api)))
        conveyor_sh = os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')
        pack_path = os.path.join(api, '.conveyor', 'project.json')

        self._assert_research_model_catalog(api, pack_path, jar)

        # Override CLI + model + effort for lane-research (Antigravity slug folds into --model gemini-4-neon-high;
        # folded Antigravity model with no effort passes --model gemini-4-neon without --effort).
        for cli, model, effort, want_flags in (
            ('codex', 'cx-from-clis', 'high', '--model cx-from-clis --effort high'),
            ('opencode', 'opencode:p/m', 'low', '--model opencode:p/m --effort low'),
            ('antigravity', 'gemini-4-neon', 'high', '--model gemini-4-neon-high'),
            ('antigravity', 'gemini-4-neon', None, '--model gemini-4-neon'),
            ('antigravity', 'gemini-plain', 'max', '--model gemini-plain --effort max'),
        ):
            payload = {'kind': 'lane-research', 'repo': 'api', 'cli': cli, 'model': model}
            if effort is not None:
                payload['effort'] = effort
            r = dh.post('/api/terms', payload, jar)
            self.assertEqual(r.status, 201, f'{cli}/{model}/{effort}: {r.body!r}')
            sess = r.json()
            self.assertEqual(sess['model'], model)
            if effort is not None:
                self.assertEqual(sess['effort'], effort)
            else:
                self.assertNotIn('effort', sess)
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} -c {wt_real}' in ln), '')
            expected = f'{env_prefix} bash {conveyor_sh} lane research exec --cli {cli} {want_flags} --mode auto'
            self.assertIn(f'-c {wt_real} {wrap_lane_cmd(expected)} ; set-option', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # Empty or omitted model passes no --model or --effort flag.
        for body in (
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': '', 'effort': ''},
        ):
            r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 201, r.body)
            sess = r.json()
            self.assertNotIn('model', sess)
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} -c {wt_real}' in ln), '')
            self.assertIn(f"{conveyor_sh} lane research exec --cli codex --mode auto' ; set-option", launch)
            self.assertNotIn('--model', launch)
            self.assertNotIn('--effort', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # Disallowed, cross-CLI, unprefixed opencode, bad effort, effort without model, and malformed values return 400.
        for body in (
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': 'cx-only-pack'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'claude', 'model': 'cx-build'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'opencode', 'model': 'p/m'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'antigravity', 'model': '-bad-agy'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'antigravity', 'model': 'gemini-4-neon', 'effort': 'max'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'effort': 'high'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': '-flag'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': 'has space'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': None},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': 123},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': True},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': []},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex', 'model': {}},
        ):
            r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 400, f'should reject {body!r}: {r.status} {r.body!r}')

        # Invalid lanes.research.model is omitted from researchModels while valid cli stays in researchClis.
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'claude', 'model': '-bad', 'effort': 'low'}}}))
        bad_rm = dh.get('/api/terms', jar).json()
        self.assertEqual(bad_rm['researchClis'], {'api': 'claude'})
        self.assertEqual(bad_rm['researchModels'], {})

        # Antigravity lanes.research.model slug is folded in researchModels so the UI preselects it.
        dh.write(pack_path, json.dumps({
            'lanes': {'research': {'cli': 'antigravity', 'model': 'gemini-4-neon-high', 'effort': 'high'}},
        }))
        self.assertEqual(dh.get('/api/terms', jar).json()['researchModels'], {'api': 'gemini-4-neon'})

    def test_lane_fast_model_validation_and_flags(self):
        # Bug (#3861): lane-fast used the legacy pack list instead of clis.json and dropped effort flags.
        log = self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        fast_wt = add_worktree(api, os.path.join(dh.M, 'fast-wt'), 'fast-lane')
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'fast': {'worktree': fast_wt}}}])
        dh.write(os.path.join(api, 'conveyor', 'state', 'clis.json'), json.dumps({'clis': {
            'claude': ['claude-opus-5-5'],
            'codex': ['cx-build'],
            'opencode': ['p/m'],
            'antigravity': ['gemini-4-neon-low', 'gemini-4-neon-high', 'gemini-plain'],
        }}))
        jar = self._enroll_and_unlock()
        fast_real = os.path.realpath(fast_wt)
        env_prefix = shlex.join(lane_env_args(os.path.realpath(api)))

        for cli, model, effort, want_cmd in (
            ('claude', 'claude-opus-5-5', 'high', 'claude --model claude-opus-5-5 --effort high --permission-mode auto'),
            ('codex', 'cx-build', 'high', "codex -m cx-build -c 'model_reasoning_effort=\"high\"' --approve-for-me -c sandbox_workspace_write.network_access=true"),
            ('opencode', 'opencode:p/m', 'low', "opencode -m 'p/m#low' --auto"),
            ('antigravity', 'gemini-4-neon', 'high', 'agy --model gemini-4-neon-high --mode auto'),
            ('antigravity', 'gemini-plain', 'max', 'agy --model gemini-plain --effort max --mode auto'),
            ('opencode', 'opencode:p/m', None, 'opencode -m p/m --auto'),
        ):
            payload = {'kind': 'lane-fast', 'repo': 'api', 'cli': cli, 'model': model}
            if effort is not None:
                payload['effort'] = effort
            r = dh.post('/api/terms', payload, jar)
            self.assertEqual(r.status, 201, f'{cli}/{model}/{effort}: {r.body!r}')
            sess = r.json()
            self.assertEqual(sess['model'], model)
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} -c {fast_real}' in ln), '')
            self.assertIn(f'-c {fast_real} {checked_fast_cmd(env_prefix, cli, f"{env_prefix} {want_cmd}")} ; set-option', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # CLI default (omitted or empty model) passes no --model / -m / --effort flag.
        for body in (
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'claude'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'claude', 'model': '', 'effort': ''},
        ):
            r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 201, r.body)
            launch = next((ln for ln in dh.lines(log) if f'-s {r.json()["id"]} -c {fast_real}' in ln), '')
            self.assertNotIn('--model', launch)
            self.assertNotIn('--effort', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)

        # Disallowed models, invalid efforts, effort without model, and model/effort on shells are rejected with 400.
        for bad in (
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'codex', 'model': 'claude-opus-5-5'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'opencode', 'model': 'p/m'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'antigravity', 'model': 'gemini-4-neon', 'effort': 'max'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'codex', 'effort': 'high'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'shell-local', 'model': 'claude-opus-5-5'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'shell-local', 'model': ''},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'shell-local', 'effort': 'high'},
            {'kind': 'shell-local', 'repo': 'api', 'model': ''},
            {'kind': 'shell-host', 'repo': 'api', 'model': ''},
            {'kind': 'shell-local', 'repo': 'api', 'effort': 'high'},
        ):
            self.assertEqual(dh.post('/api/terms', bad, jar).status, 400, f'should reject {bad!r}')

    def test_lane_research_rejects_bare_shell_and_launches_via_exec(self):
        # Bug: kind=lane-research allowed bare shell launches (shell-local, bash, extra keys) or spawned a bare CLI
        # instead of launching exclusively through `conveyor.sh lane research exec --cli <cli>`.
        log = self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        default_wt = add_worktree(api, f'{api}-research', 'unused', detach=True)
        self._write_host([{'repo': 'api', 'main': api}])
        jar = self._enroll_and_unlock()

        for bad in (
            {'kind': 'lane-research', 'repo': 'api'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'shell-local'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'bash'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'sh'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'claude', 'command': 'bash'},
            {'kind': 'lane-research', 'repo': '../bad', 'cli': 'claude'},
        ):
            self.assertEqual(dh.post('/api/terms', bad, jar).status, 400, f'should reject {bad!r}')

        with self.assertRaises(ds.Refused) as ctx:
            ds.term_create_lane_research('api', 'shell-local', 'max')
        self.assertEqual(ctx.exception.code, 400)

        pack_path = os.path.join(api, '.conveyor', 'project.json')
        api_real = os.path.realpath(api)
        wt_real = os.path.realpath(default_wt)
        env_prefix = shlex.join(lane_env_args(api_real))
        conveyor_sh = os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')
        for cli in ('claude', 'codex', 'opencode', 'antigravity'):
            research_cfg = {'model': 'm', 'effort': 'low'} if cli == 'claude' else {'cli': cli, 'model': 'm', 'effort': 'low'}
            dh.write(pack_path, json.dumps({'lanes': {'research': research_cfg}}))
            self.assertEqual(dh.get('/api/terms', jar).json()['researchClis'], {'api': cli})
            r = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': cli}, jar)
            self.assertEqual((r.status, r.headers.get('Cache-Control')), (201, 'no-store'))
            sess = r.json()
            self.assertEqual(sess['kind'], 'lane-research')
            self.assertEqual(sess['repo'], 'api')
            self.assertEqual(sess['cli'], cli)
            self.assertEqual(sess['label'], f'api research lane ({cli})')
            tmux_lines = dh.lines(log)
            launch = next((ln for ln in tmux_lines if f'-s {sess["id"]} -c {wt_real}' in ln), '')
            self.assertTrue(launch, f'expected tmux launch in {wt_real} for {cli}: {tmux_lines!r}')
            expected_cmd = f'{env_prefix} bash {conveyor_sh} lane research exec --cli {cli} --mode auto'
            self.assertIn(f'-c {wt_real} {wrap_lane_cmd(expected_cmd)} ; set-option', launch)
            self.assertIn('@conveyor_kind lane-research', launch)
            self.assertIn('@conveyor_repo api', launch)
            self.assertIn(f'@conveyor_cli {cli}', launch)
            self.assertIn('@conveyor_mode auto', launch)
            self.assertEqual(sess['mode'], 'auto')
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # Explicit records[].lanes.research.worktree is also honored when it is a verified detached worktree.
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'opencode', 'model': 'm', 'effort': 'low'}}}))
        custom_wt = add_worktree(api, os.path.join(dh.M, 'custom-research'), 'unused', detach=True)
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'research': {'worktree': custom_wt}}}])
        r = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': 'opencode'}, jar)
        self.assertEqual(r.status, 201, r.body)
        custom_real = os.path.realpath(custom_wt)
        launch = next((ln for ln in dh.lines(log) if f'-s {r.json()["id"]} -c {custom_real}' in ln), '')
        self.assertTrue(launch, f'expected launch in explicit research worktree {custom_real}')
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)

    def test_lane_research_rejects_missing_symlink_non_worktree_main_and_branch(self):
        # Bug: launching kind=lane-research without worktree/symlink/ownership/detached-HEAD checks allowed entering
        # missing, symlinked, wrong-owner, non-worktree, main-checkout, or branch-checked-out folders.
        self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        other = init_main_repo(os.path.join(dh.M, 'other'))
        good_wt = add_worktree(api, os.path.join(dh.M, 'good-research'), 'unused', detach=True)
        other_wt = add_worktree(other, os.path.join(dh.M, 'other-research'), 'unused', detach=True)
        branch_wt = add_worktree(api, os.path.join(dh.M, 'branch-research'), 'topic')
        plain_dir = os.path.join(dh.M, 'plain-dir-r')
        os.makedirs(plain_dir, exist_ok=True)
        plain_file = os.path.join(dh.M, 'plain-file-r')
        dh.write(plain_file, 'not a dir\n')
        sub_dir = os.path.join(good_wt, 'sub')
        os.makedirs(sub_dir, exist_ok=True)
        symlink_wt = os.path.join(dh.M, 'symlink-research')
        os.symlink(good_wt, symlink_wt)
        missing_wt = os.path.join(dh.M, 'missing-research')

        jar = self._enroll_and_unlock()
        self._write_host([{'repo': 'api', 'main': api}])
        self.assertEqual(dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'nope', 'cli': 'claude'}, jar).status, 409)

        cases = (
            ('missing', missing_wt, 'missing'),
            ('symlink', symlink_wt, 'symlink'),
            ('symlink trailing slash', symlink_wt + '/', 'symlink'),
            ('plain file', plain_file, 'not a folder'),
            ('plain dir', plain_dir, 'not a linked worktree'),
            ('other repo worktree', other_wt, 'not a linked worktree'),
            ('subdirectory', sub_dir, 'not a linked worktree'),
            ('main checkout', api, 'main checkout'),
            ('on branch', branch_wt, 'detached HEAD'),
            ('relative path', 'relative/research', 'invalid'),
            ('dotdot path', good_wt + '/../good-research', '".."'),
        )
        for label, wt, needle in cases:
            self._write_host([{'repo': 'api', 'main': api, 'lanes': {'research': {'worktree': wt}}}])
            r = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': 'claude'}, jar)
            self.assertEqual(r.status, 409, f'{label}: expected 409, got {r.status} {r.body!r}')
            self.assertIn(needle, r.body.decode(), f'{label}: expected {needle!r} in {r.body!r}')

        real_lstat = os.lstat
        with mock.patch.object(os, 'lstat', side_effect=lambda p: mock.Mock(
            st_mode=real_lstat(p).st_mode, st_uid=os.getuid() + 1 if p == good_wt else real_lstat(p).st_uid
        )):
            with self.assertRaises(ds.Refused) as ctx:
                ds._term_check_lane_dir(
                    good_wt, 'api', lane_label='Research lane', create_cmd='conveyor.sh lane research create',
                )
            self.assertEqual(ctx.exception.code, 409)
            self.assertIn('Research lane folder', str(ctx.exception))
            self.assertIn('not owned by this user', str(ctx.exception))

    def test_lane_research_uses_plugin_root_script_and_unsets_env(self):
        # Bug (#3862): _term_foreman_script() returned <cwd>/conveyor/conveyor.sh before
        # PLUGIN_ROOT/conveyor/conveyor.sh, so a stale main checkout ran an older conveyor.sh
        # lacking --model/--mode; also verifies CONVEYOR_FOREMAN* / CONVEYOR_CARD are unset.
        log = self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        wt = add_worktree(api, f'{api}-research', 'unused', detach=True)
        self._write_host([{'repo': 'api', 'main': api}])
        dh.write(os.path.join(api, '.conveyor', 'project.json'), json.dumps({
            'lanes': {'research': {'cli': 'codex', 'model': 'm', 'effort': 'low'}},
        }))
        jar = self._enroll_and_unlock()
        api_real = os.path.realpath(api)
        wt_real = os.path.realpath(wt)
        env_prefix = shlex.join(lane_env_args(api_real))
        plugin_conv = os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')

        local_conv = os.path.join(api_real, 'conveyor', 'conveyor.sh')
        dh.write(local_conv, '#!/usr/bin/env bash\nexec cat\n', mode=0o755)
        # Always run PLUGIN_ROOT's script even when the main checkout has its own conveyor/conveyor.sh.
        r = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex'}, jar)
        self.assertEqual(r.status, 201, r.body)
        sess_id = r.json()['id']
        launch = next((ln for ln in dh.lines(log) if f'-s {sess_id} -c {wt_real}' in ln), '')
        self.assertIn(
            f'{wrap_lane_cmd(f"{env_prefix} bash {plugin_conv} lane research exec --cli codex --mode auto")} ; set-option',
            launch,
        )
        self.assertNotIn(local_conv, launch)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess_id}, jar).status, 200)

        # When PLUGIN_ROOT has no conveyor.sh, return 503 even if the main checkout has one.
        fake_plugin = os.path.join(dh.M, 'empty-plugin')
        os.makedirs(fake_plugin, exist_ok=True)
        with mock.patch.object(ds, 'PLUGIN_ROOT', fake_plugin):
            r_miss = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex'}, jar)
            self.assertEqual(r_miss.status, 503)
            self.assertIn('conveyor.sh not found', r_miss.body.decode())

    def test_research_clis_gates_on_owned_main_checkout(self):
        # Bug: term_research_clis() checked only os.path.isdir(main), exposing symlinks (including trailing slash),
        # non-git directories, linked worktrees, and wrong-owner directories in GET /api/terms researchClis.
        valid = init_main_repo(os.path.join(dh.M, 'valid'))
        pack_body = json.dumps({'lanes': {'research': {'cli': 'codex', 'model': 'm', 'effort': 'low'}}})
        dh.write(os.path.join(valid, '.conveyor', 'project.json'), pack_body)

        sym = os.path.join(dh.M, 'sym-valid')
        os.symlink(valid, sym)

        plain_dir = os.path.join(dh.M, 'plain-dir')
        dh.write(os.path.join(plain_dir, '.conveyor', 'project.json'), pack_body)

        linked_wt = add_worktree(valid, os.path.join(dh.M, 'linked-wt'), 'topic')
        dh.write(os.path.join(linked_wt, '.conveyor', 'project.json'), pack_body)

        other_owner = init_main_repo(os.path.join(dh.M, 'other-owner'))
        dh.write(os.path.join(other_owner, '.conveyor', 'project.json'), pack_body)

        self._write_host([
            {'repo': 'valid', 'main': valid},
            {'repo': 'sym', 'main': sym},
            {'repo': 'sym-slash', 'main': sym + '/'},
            {'repo': 'plain', 'main': plain_dir},
            {'repo': 'linked', 'main': linked_wt},
            {'repo': 'other-owner', 'main': other_owner},
        ])
        other_real = os.path.realpath(other_owner)
        real_lstat = os.lstat

        def fake_lstat(p):
            st = real_lstat(p)
            if p in (other_owner, other_real):
                return mock.Mock(st_mode=st.st_mode, st_uid=os.getuid() + 1)
            return st

        with mock.patch.object(os, 'lstat', side_effect=fake_lstat):
            self.assertEqual(ds.term_research_clis(), {'valid': 'codex'})

    def _init_remote_repo(self, path, remote_url, research_cli=None):
        repo = init_main_repo(path)
        subprocess.run(['git', '-C', repo, 'remote', 'add', 'origin', remote_url], check=True)
        if research_cli:
            dh.write(os.path.join(repo, '.conveyor', 'project.json'),
                     json.dumps({'lanes': {'research': {'cli': research_cli, 'model': 'm', 'effort': 'low'}}}))
        return repo

    def test_remote_host_lane_resolution_and_research_clis(self):
        # Bug (#3780): _term_resolve_host_main() and term_research_clis() ran _term_dir_owned_by_me() directly on
        # remote records[].main paths in SSH host.json setups, causing HTTP 409 for lane launches and {} for
        # researchClis.
        log = self._start_tmux_fixture()
        parent = os.path.dirname(dh.M)
        # A start saves the matched repository's slug under XDG_DATA_HOME: keep it out of this machine's own folder.
        self.enterContext(mock.patch.dict(os.environ, {'XDG_DATA_HOME': os.path.join(dh.M, 'xdg-data')}))
        evil = self._init_remote_repo(os.path.join(parent, 'a-evil-app'), 'https://github.com/evil/app.git')
        other_host = self._init_remote_repo(os.path.join(parent, 'b-other-app'), 'https://gitlab.example.com/org/app.git')
        good = self._init_remote_repo(os.path.join(parent, 'c-good-app'), 'git@github.com:org/app.git', 'codex')
        fast_wt = add_worktree(good, f'{good}-fast-lane', 'fast-lane')
        research_wt = add_worktree(good, f'{good}-research', 'unused', detach=True)
        alt_dir = tempfile.mkdtemp(prefix='alt-remote.')
        alt_repo = self._init_remote_repo(os.path.join(alt_dir, 'alt-app'), 'git@github.com:org/alt-app.git', 'opencode')
        alt_fast_wt = add_worktree(alt_repo, f'{alt_repo}-fast-lane', 'fast-lane')
        self.addCleanup(lambda: [shutil.rmtree(p, ignore_errors=True) for p in (evil, other_host, good, fast_wt, research_wt, alt_dir)])

        host_path = os.path.join(dh.M, 'conveyor', 'host.json')
        records = [
            {'repo': 'app', 'main': '/remote/app'},
            {'repo': 'alt-app', 'main': '/remote/alt-app', 'lanes': {'fast': {'worktree': alt_fast_wt}}},
        ]
        dh.write(host_path, json.dumps({'host': 'buildbox', 'ssh': 'buildbox', 'main': '/remote/app', 'records': records}))
        jar = self._enroll_and_unlock()
        orig_run = ds.run_script
        ssh_calls = []

        def fake_ssh(remote_url, fail=False):
            def _run(args, timeout, env=None, stdin=None):
                if args and args[0] == 'ssh':
                    ssh_calls.append(args)
                    return subprocess.CompletedProcess(args, 1, '', 'unreachable') if fail else \
                        subprocess.CompletedProcess(args, 0, f'{remote_url}\n', '')
                return orig_run(args, timeout, env=env, stdin=stdin)
            return _run

        # GET /api/terms researchClis never runs SSH: ambiguous colliding candidates for 'app' omit it, while
        # 'alt-app' resolves via its recorded non-symlink, owned fast-lane worktree git-common-dir.
        with mock.patch.object(ds, 'run_script', side_effect=fake_ssh('https://github.com/org/app.git')):
            self.assertEqual(ds.term_research_clis(), {'alt-app': 'opencode'})
        self.assertEqual(ssh_calls, [])

        # Recording a verified research worktree resolves 'app' in term_research_clis() with zero SSH calls.
        records[0]['lanes'] = {'research': {'worktree': research_wt}}
        dh.write(host_path, json.dumps({'host': 'buildbox', 'ssh': 'buildbox', 'main': '/remote/app', 'records': records}))
        with mock.patch.object(ds, 'run_script', side_effect=fake_ssh('https://github.com/org/app.git')):
            self.assertEqual(ds.term_research_clis(), {'app': 'codex', 'alt-app': 'opencode'})
        self.assertEqual(ssh_calls, [])

        # POST /api/terms lane-fast and lane-research verify exact remote over SSH and pick c-good-app over collisions.
        for body, want_main, want_wt, remote in (
            ({'kind': 'lane-fast', 'repo': 'app', 'cli': 'claude'}, good, fast_wt, 'https://github.com/org/app.git'),
            ({'kind': 'lane-research', 'repo': 'app', 'cli': 'codex'}, good, research_wt, 'https://github.com/org/app.git'),
            ({'kind': 'lane-fast', 'repo': 'alt-app', 'cli': 'codex'}, alt_repo, alt_fast_wt, 'https://github.com/org/alt-app.git'),
        ):
            with mock.patch.object(ds, 'run_script', side_effect=fake_ssh(remote)):
                r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 201, r.body)
            launch = next((ln for ln in dh.lines(log) if f'-s {r.json()["id"]} -c {os.path.realpath(want_wt)}' in ln), '')
            self.assertIn(f'CONVEYOR_MAIN={os.path.realpath(want_main)}', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)

        # SSH failure refuses lane launches with 409 rather than falling back to basename matching or worktree path.
        with mock.patch.object(ds, 'run_script', side_effect=fake_ssh('https://github.com/org/app.git', fail=True)):
            self.assertEqual(dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'app', 'cli': 'claude'}, jar).status, 409)
            self.assertEqual(dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'app', 'cli': 'codex'}, jar).status, 409)

    def test_lane_permission_mode_validation_flags_and_listing(self):
        # Bug (#3839): POST /api/terms ignored or rejected mode ('auto'|'yolo') for lane-fast and lane-research,
        # accepted invalid modes or mode on plain shells, passed hook-bypass flags, or failed to store/echo
        # @conveyor_mode on GET /api/terms.
        log = self._start_tmux_fixture()
        api = init_main_repo(os.path.join(dh.M, 'api'))
        fast_wt = add_worktree(api, os.path.join(dh.M, 'fast-wt'), 'fast-lane')
        res_wt = add_worktree(api, f'{api}-research', 'unused', detach=True)
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'fast': {'worktree': fast_wt}}}])
        jar = self._enroll_and_unlock()
        fast_real = os.path.realpath(fast_wt)
        res_real = os.path.realpath(res_wt)
        env_prefix = shlex.join(lane_env_args(os.path.realpath(api)))
        conveyor_sh = os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')

        for bad_mode in (None, '', 'AUTO', 'auto ', 'manual', 'bypass', True, 1, ['yolo'], {'mode': 'auto'}):
            for kind in ('lane-fast', 'lane-research'):
                r = dh.post('/api/terms', {'kind': kind, 'repo': 'api', 'cli': 'claude', 'mode': bad_mode}, jar)
                self.assertEqual(r.status, 400, f'should reject {kind} mode={bad_mode!r}')
        for shell_body in (
            {'kind': 'shell-local', 'repo': 'api', 'mode': 'auto'},
            {'kind': 'shell-host', 'repo': 'api', 'mode': 'yolo'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'shell-local', 'mode': 'auto'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'shell-local', 'mode': 'yolo'},
        ):
            self.assertEqual(dh.post('/api/terms', shell_body, jar).status, 400, f'should reject {shell_body!r}')

        fast_cases = (
            ('claude', 'auto', 'claude --permission-mode auto'),
            ('claude', 'yolo', 'claude --permission-mode bypassPermissions'),
            ('codex', 'auto', 'codex --approve-for-me -c sandbox_workspace_write.network_access=true'),
            ('codex', 'yolo', 'codex --dangerously-bypass-approvals-and-sandbox'),
            ('opencode', 'auto', 'opencode --auto'),
            ('opencode', 'yolo', 'opencode --auto'),
            ('antigravity', 'auto', 'agy --mode auto'),
            ('antigravity', 'yolo', 'agy --dangerously-skip-permissions'),
        )
        for cli, mode, expect_cmd in fast_cases:
            r = dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'api', 'cli': cli, 'mode': mode}, jar)
            self.assertEqual(r.status, 201, f'{cli}/{mode}: {r.body!r}')
            sess = r.json()
            self.assertEqual(sess['mode'], mode)
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} -c {fast_real}' in ln), '')
            self.assertIn(f'-c {fast_real} {checked_fast_cmd(env_prefix, cli, f"{env_prefix} {expect_cmd}")} ; set-option', launch)
            self.assertIn(f'@conveyor_mode {mode}', launch)
            self.assertNotIn('--dangerously-bypass-hook-trust', launch)
            self.assertNotIn('--bare', launch)
            listed = next(s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == sess['id'])
            self.assertEqual(listed['mode'], mode)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # Plain shell sessions omit mode in GET /api/terms (and legacy 11-field list-sessions lines parse cleanly).
        r_sh = dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'api', 'cli': 'shell-local'}, jar)
        self.assertEqual(r_sh.status, 201)
        listed_sh = next(s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == r_sh.json()['id'])
        self.assertNotIn('mode', listed_sh)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r_sh.json()['id']}, jar).status, 200)
        legacy = ds._term_parse_session_line('ct-1\t1700000000\t0\tforeman\tapi\tmax\tlbl\tclaude\t/tmp/s\t0\t')
        self.assertNotIn('mode', legacy)

        pack_path = os.path.join(api, '.conveyor', 'project.json')
        for cli in ('claude', 'codex', 'opencode', 'antigravity'):
            dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': cli, 'model': 'm', 'effort': 'low'}}}))
            for mode in ('auto', 'yolo'):
                r = dh.post('/api/terms', {'kind': 'lane-research', 'repo': 'api', 'cli': cli, 'mode': mode}, jar)
                self.assertEqual(r.status, 201, f'research {cli}/{mode}: {r.body!r}')
                sess = r.json()
                self.assertEqual(sess['mode'], mode)
                launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} -c {res_real}' in ln), '')
                expected_cmd = f'{env_prefix} bash {conveyor_sh} lane research exec --cli {cli} --mode {mode}'
                self.assertIn(f'-c {res_real} {wrap_lane_cmd(expected_cmd)} ; set-option', launch)
                self.assertIn(f'@conveyor_mode {mode}', launch)
                self.assertNotIn('--dangerously-bypass-hook-trust', launch)
                self.assertNotIn('--bare', launch)
                self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)


    def test_session_prepends_engine_bin_to_path(self):
        # Bug (#3857): /terminal sessions did not prepend the project's engine install bin/ folder to PATH,
        # and tmux 3.6 ignores PATH passed via `new-session -e PATH=...` or `set-environment -t`.
        fifo_dir = tempfile.mkdtemp(prefix='ctp.')
        fifo = os.path.join(fifo_dir, 'path.fifo')
        os.mkfifo(fifo)
        probe_sh = os.path.join(fifo_dir, 'probe-shell')
        dh.write(
            probe_sh,
            f'#!/usr/bin/env sh\n'
            f'if [ "${{1:-}}" = "-c" ]; then shift; exec sh -c "$@"; fi\n'
            f'printf "%s\\n" "$PATH" > "{fifo}"\n'
            f'exec cat\n',
            mode=0o755,
        )
        self.addCleanup(shutil.rmtree, fifo_dir, True)

        log = self._start_tmux_fixture(extra_env={'SHELL': probe_sh})
        api = init_main_repo(os.path.join(dh.M, 'api'))
        lanes_dir = os.path.join(dh.M, 'lanes')
        os.makedirs(lanes_dir, exist_ok=True)
        add_worktree(api, os.path.join(lanes_dir, 'api-fast-lane'), 'fast-lane')
        self._write_host([{'repo': 'api', 'main': api}], extra={'lanesDir': lanes_dir})
        jar = self._enroll_and_unlock()

        def read_path(body):
            # This fixture has only a bin directory for the pinned engine.
            with mock.patch.object(ds._term_foreman, '_term_foreman_script', return_value=os.devnull):
                r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 201, r.body)
            with open(fifo, encoding='utf-8') as f:
                val = f.readline().strip()
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)
            return val

        plugin_bin = os.path.join(ds.PLUGIN_ROOT, 'bin')
        # 1) Default pack (no plugin key) uses PLUGIN_ROOT/bin.
        self.assertEqual(read_path({'kind': 'shell-local', 'repo': 'api'}).split(':')[0], plugin_bin)

        # 2) Explicit plugin.commit and plugin.follow use $XDG_DATA_HOME/conveyor/versions/<commit>/bin (also from lane).
        xdg = os.path.join(dh.M, 'xdg-data')
        commit_a, commit_b = 'a' * 40, 'b' * 40
        bin_a = os.path.join(xdg, 'conveyor', 'versions', commit_a, 'bin')
        bin_b = os.path.join(xdg, 'conveyor', 'versions', commit_b, 'bin')
        os.makedirs(bin_a, exist_ok=True)
        os.makedirs(bin_b, exist_ok=True)
        with mock.patch.dict(os.environ, {'XDG_DATA_HOME': xdg}):
            dh.write(os.path.join(api, '.conveyor', 'project.json'), json.dumps({'plugin': {'commit': commit_a}}))
            self.assertEqual(read_path({'kind': 'shell-local', 'repo': 'api'}).split(':')[0], bin_a)

            dh.write(os.path.join(api, '.conveyor', 'project.json'), json.dumps({'plugin': {'follow': 'main'}}))
            dh.write(os.path.join(api, '.git', 'conveyor-engine.json'), json.dumps({'commit': commit_b}))
            self.assertEqual(read_path({'kind': 'shell-local', 'repo': 'api'}).split(':')[0], bin_b)
            # Fast lane resolves bin/ from main_real, not the linked worktree (which has no .git/conveyor-engine.json).
            self.assertEqual(
                read_path({'kind': 'lane-fast', 'repo': 'api', 'cli': 'shell-local'}).split(':')[0],
                bin_b,
            )

            # 3) Invalid, ambiguous, symlink, or missing-bin pinned packs never fall back to PLUGIN_ROOT/bin.
            for label, payload in (
                ('bad json', '{'),
                ('non-object', '[]'),
                ('bad plugin type', json.dumps({'plugin': 'bad'})),
                ('both commit and follow', json.dumps({'plugin': {'commit': commit_a, 'follow': 'main'}})),
                ('bad commit', json.dumps({'plugin': {'commit': 'short'}})),
                ('bad follow', json.dumps({'plugin': {'follow': 'dev'}})),
                ('missing bin', json.dumps({'plugin': {'commit': 'c' * 40}})),
                ('empty plugin obj', json.dumps({'plugin': {}})),
            ):
                dh.write(os.path.join(api, '.conveyor', 'project.json'), payload)
                self.assertIsNone(ds.term_engine_bin_dir(api), f'{label} must not fall back')

            sym_repo = os.path.join(dh.M, 'sym-repo')
            os.makedirs(os.path.join(sym_repo, '.conveyor'), exist_ok=True)
            os.symlink(os.path.join(api, '.conveyor', 'project.json'),
                       os.path.join(sym_repo, '.conveyor', 'project.json'))
            self.assertIsNone(ds.term_engine_bin_dir(sym_repo), 'symlink pack must not fall back')

        # Path containing ':' would split PATH into bogus segments and must be rejected.
        colon_xdg = os.path.join(dh.M, 'xdg:colon')
        os.makedirs(os.path.join(colon_xdg, 'conveyor', 'versions', commit_a, 'bin'), exist_ok=True)
        dh.write(os.path.join(api, '.conveyor', 'project.json'), json.dumps({'plugin': {'commit': commit_a}}))
        with mock.patch.dict(os.environ, {'XDG_DATA_HOME': colon_xdg}):
            self.assertIsNone(ds.term_engine_bin_dir(api), 'colon in bin dir must be rejected')

        self.assertTrue(any('__cv_bin=' in ln for ln in dh.lines(log)))

    def test_login_zsh_keeps_engine_bin_first_after_profile_rewrite(self):
        # Bug (E2, #3857): login zsh (macOS path_helper + ~/.zprofile brew shellenv) rewrites PATH after env setup.
        # Bug (E5, #3857): /etc/zshrc sets HISTFILE=${ZDOTDIR:-$HOME}/.zsh_history while ZDOTDIR is the temp dir.
        base = tempfile.mkdtemp(prefix='ctl-zsh.')
        self.addCleanup(shutil.rmtree, base, True)
        home_dir, zdot_dir, tmp_dir = (os.path.join(base, n) for n in ('home', 'zdot', 'tmp'))
        fake_brew, out_file = os.path.join(base, 'fake-brew', 'bin'), os.path.join(base, 'probe.out')
        for d in (home_dir, zdot_dir, tmp_dir, fake_brew):
            os.makedirs(d)
        fake_zsh = os.path.join(base, 'zsh')
        dh.write(fake_zsh, '#!/bin/sh\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zshenv" ] && . "${ZDOTDIR:-$HOME}/.zshenv"\n'
                 'PATH="/usr/local/bin:/usr/bin:/bin:$PATH"\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zprofile" ] && . "${ZDOTDIR:-$HOME}/.zprofile"\n'
                 'HISTFILE="${ZDOTDIR:-$HOME}/.zsh_history"\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zshrc" ] && . "${ZDOTDIR:-$HOME}/.zshrc"\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zlogin" ] && . "${ZDOTDIR:-$HOME}/.zlogin"\n'
                 'printf "PATH=%s\\nZDOTDIR=%s\\nHISTFILE=%s\\nRC_HISTFILE=%s\\nMARK=%s\\n" '
                 '"$PATH" "${ZDOTDIR-<unset>}" "${HISTFILE-<unset>}" "${CV_RC_HF-<unset>}" "${CV_MARK:-}" > "$CV_PROBE_OUT"\n',
                 mode=0o755)
        dh.write(os.path.join(zdot_dir, '.zshenv'), 'CV_MARK="env"\n')
        dh.write(os.path.join(zdot_dir, '.zprofile'), f'PATH="{fake_brew}:$PATH"; export PATH; CV_MARK="${{CV_MARK}},prof"\n')
        dh.write(os.path.join(zdot_dir, '.zshrc'), f'CV_RC_HF="${{HISTFILE-<unset>}}"; PATH="{fake_brew}:$PATH"; export PATH; CV_MARK="${{CV_MARK}},rc"\n')
        dh.write(os.path.join(zdot_dir, '.zlogin'), 'CV_MARK="${CV_MARK},login"\n')
        eng_bin = os.path.join(ds.PLUGIN_ROOT, 'bin')
        res = subprocess.run(
            ['/bin/sh', '-c', ds.term_prepend_path_cmd(eng_bin, None)],
            env={'PATH': '/usr/bin:/bin', 'HOME': home_dir, 'ZDOTDIR': zdot_dir,
                 'TMPDIR': tmp_dir, 'SHELL': fake_zsh, 'CV_PROBE_OUT': out_file},
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        with open(out_file, encoding='utf-8') as f:
            kv = dict(line.strip().split('=', 1) for line in f if '=' in line)
        expected_hf = os.path.join(zdot_dir, '.zsh_history')
        self.assertEqual(kv.get('PATH', '').split(':')[0], eng_bin)
        self.assertIn(fake_brew, kv.get('PATH', '').split(':'))
        self.assertEqual(kv.get('ZDOTDIR'), zdot_dir)
        self.assertEqual(kv.get('RC_HISTFILE'), expected_hf)
        self.assertEqual(kv.get('HISTFILE'), expected_hf)
        self.assertEqual(kv.get('MARK'), 'env,prof,rc,login')
        self.assertEqual(os.listdir(tmp_dir), [], 'temporary ZDOTDIR must be removed in .zlogin')

    def test_login_bash_lane_shell_keeps_engine_bin_first(self):
        # Bug (E2, #3857): interactive login bash (~/.bash_profile) rewrites PATH on Fast lane shell-local.
        bash_bin = shutil.which('bash')
        if not (bash_bin and REAL_TMUX):
            self.skipTest('bash or tmux not installed')
        base = tempfile.mkdtemp(prefix='ctl-bash.')
        self.addCleanup(shutil.rmtree, base, True)
        home_dir, bash_tmp, fake_brew = (os.path.join(base, n) for n in ('home', 'tmp', 'fake-brew/bin'))
        for d in (home_dir, bash_tmp, fake_brew):
            os.makedirs(d)
        fifo = os.path.join(base, 'bash.fifo')
        os.mkfifo(fifo)
        dh.write(os.path.join(home_dir, '.bash_profile'),
                 f'PATH="{fake_brew}:$PATH"; export PATH\n'
                 f'PROMPT_COMMAND=\'printf "%s\\n" "$PATH" > "{fifo}"; unset PROMPT_COMMAND\'\n')
        self._start_tmux_fixture(extra_env={'SHELL': bash_bin, 'HOME': home_dir, 'TMPDIR': bash_tmp})
        api = init_main_repo(os.path.join(dh.M, 'api-bash'))
        lanes_dir = os.path.join(dh.M, 'lanes-bash')
        os.makedirs(lanes_dir, exist_ok=True)
        add_worktree(api, os.path.join(lanes_dir, 'api-bash-fast-lane'), 'fast-lane')
        self._write_host([{'repo': 'api-bash', 'main': api}], extra={'lanesDir': lanes_dir})
        jar = self._enroll_and_unlock()
        with mock.patch.object(ds._term_foreman, '_term_foreman_script', return_value=os.devnull):
            r = dh.post('/api/terms', {'kind': 'lane-fast', 'repo': 'api-bash', 'cli': 'shell-local'}, jar)
        self.assertEqual(r.status, 201, r.body)
        with open(fifo, encoding='utf-8') as f:
            got_path = f.readline().strip()
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)
        self.assertEqual(got_path.split(':')[0], os.path.join(ds.PLUGIN_ROOT, 'bin'))
        self.assertIn(fake_brew, got_path.split(':'))
        self.assertEqual(os.listdir(bash_tmp), [], 'temporary bash --rcfile must be removed')


if __name__ == '__main__':
    unittest.main()
