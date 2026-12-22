# SPDX-License-Identifier: Apache-2.0
"""Foreman terminal model and effort listing, validation, and CLI flag handoff tests."""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds

REAL_TMUX = shutil.which('tmux')


def unlock_local(jar):
    return dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)


def init_git_repo(path, remote_url, remote_name='origin', with_pack=True, with_conveyor=False):
    os.makedirs(path, exist_ok=True)
    subprocess.run(['git', 'init', '-q', path], check=True)
    if remote_url:
        subprocess.run(['git', '-C', path, 'remote', 'add', remote_name, remote_url], check=True)
    if with_pack:
        pack = {'remote': remote_name} if remote_name != 'origin' else {}
        dh.write(os.path.join(path, '.conveyor', 'project.json'), json.dumps(pack))
    if with_conveyor:
        dh.write(os.path.join(path, 'conveyor', 'conveyor.sh'), '#!/usr/bin/env bash\nread -r _ || true\n', mode=0o755)
    return path


class TerminalForemanModels(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _start_tmux_fixture(self):
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        sock_dir = tempfile.mkdtemp(prefix='ctfm.')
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
            '# Keep spawned Foreman panes alive until /api/terms/kill: the real PLUGIN_ROOT conveyor.sh\n'
            '# exits immediately in a temp repo, inside a card/lane, or without the CLI on PATH.\n'
            'args=()\n'
            'state=0\n'
            'for a in "$@"; do\n'
            '  if (( state == 0 )) && [[ "$a" == "new-session" ]]; then\n'
            '    state=1\n'
            '  elif (( state == 1 )) && [[ "$a" == "-c" ]]; then\n'
            '    state=2\n'
            '  elif (( state == 2 )); then\n'
            '    state=3\n'
            '  elif (( state == 3 )); then\n'
            '    state=4\n'
            '    if [[ "$a" != ";" && "$a" == *" foreman --cli "* ]]; then\n'
            '      args+=("read -r _ || true")\n'
            '      continue\n'
            '    fi\n'
            '  fi\n'
            '  args+=("$a")\n'
            'done\n'
            f'exec "{REAL_TMUX}" "${{args[@]}}"\n',
            mode=0o755,
        )
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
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
        return sock_dir, sock, log

    def _setup_model_repo(self):
        _, _, log = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'model-api'), 'git@github.com:org/model-api.git', with_conveyor=True)
        dh.write(os.path.join(api, '.conveyor', 'project.json'), json.dumps({
            'models': {'allowed': {
                'claude': ['cl-allowed'],
                'codex': ['cx-allowed'],
                'codex-builder': ['cx-allowed'],
                'opencode': ['opencode:p/allowed'],
                'antigravity': ['gem-allowed'],
            }},
        }))
        dh.write(os.path.join(api, 'conveyor', 'state', 'clis.json'), json.dumps({'clis': {
            'claude': None,
            'codex': ['cx-host', 'cx-allowed'],
            'opencode': ['p/host'],
            'antigravity': ['gemini-4-neon-low', 'gemini-4-neon-high', 'gemini-plain'],
        }}))
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'model-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        conveyor_dir = os.path.join(ds.PLUGIN_ROOT, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
        return log, jar

    def _assert_foreman_handoff(self, fm_main, driver_cls, cli, flag_val, flag_eff, want_drv):
        foreman_args = ['--cli', cli, '--model', flag_val]
        if flag_eff:
            foreman_args.extend(['--effort', flag_eff])
        if cli == 'claude':
            foreman_args.extend(['--permission-mode', 'auto'])
            with mock.patch.object(fm_main, '_launch_ok', return_value='/usr/bin/claude'), \
                    mock.patch.object(fm_main, '_claude', return_value=0) as cl_mock, \
                    mock.patch.object(fm_main.run, 'out'):
                self.assertEqual(fm_main.launch(foreman_args), 0)
            cl_mock.assert_called_once_with(
                ['--model', 'claude-opus-5-5', '--effort', 'high', '--permission-mode', 'auto'], False,
            )
            return
        with mock.patch.object(fm_main, '_launch_ok', return_value=f'/usr/bin/{cli}'), \
                mock.patch.object(fm_main, '_state', return_value=True), \
                mock.patch.object(fm_main.terminal, 'launch', return_value=0) as tl_mock, \
                mock.patch.object(fm_main.run, 'out'):
            self.assertEqual(fm_main.launch(foreman_args), 0)
        want_kw = {'model': flag_val, **({'effort': flag_eff} if flag_eff else {})}
        tl_mock.assert_called_once_with(cli, f'/usr/bin/{cli}', False, **want_kw)
        argv = driver_cls[cli](f'/usr/bin/{cli}', **want_kw).argv(None)
        for tok in want_drv:
            self.assertIn(tok, argv, f'{cli} argv missing {tok!r}: {argv!r}')
        if flag_eff is None:
            self.assertNotIn('--effort', argv)

    def test_foreman_model_validation_and_flags(self):
        # Bug (#3861): POST /api/terms restricted Foreman to a legacy pack list instead of clis.json/MODELS0, dropped
        # effort, or did not pass -m / model_reasoning_effort / --effort / -m p/m#e through main.launch + driver argv().
        log, jar = self._setup_model_repo()
        from pylib.foreman import antigravity as fm_agy
        from pylib.foreman import codex as fm_codex
        from pylib.foreman import main as fm_main
        from pylib.foreman import opencode as fm_oc

        # GET /api/terms returns folded Antigravity models and efforts derived from clis.json slugs.
        cap = dh.get('/api/terms', jar).json()
        self.assertEqual(cap['models']['model-api']['antigravity'], ['gemini-4-neon', 'gemini-plain'])
        self.assertEqual(cap['efforts']['antigravity']['gemini-4-neon'], ['low', 'high'])
        self.assertEqual(cap['efforts']['antigravity']['gemini-plain'], ['low', 'medium', 'high', 'xhigh', 'max'])
        self.assertEqual(cap['models']['model-api']['opencode'], ['opencode:p/host'])
        self.assertEqual(cap['models']['model-api']['codex'], ['cx-host', 'cx-allowed'])
        self.assertIn('claude-opus-5-5', cap['models']['model-api']['claude'])

        driver_cls = {'codex': fm_codex.Codex, 'opencode': fm_oc.OpenCode, 'antigravity': fm_agy.Antigravity}
        for cli, model, effort, flag_val, flag_eff, want_tail, want_drv in (
            ('claude', 'claude-opus-5-5', 'high', 'claude-opus-5-5', 'high',
             '--model claude-opus-5-5 --effort high --permission-mode auto', None),
            ('codex', 'cx-host', 'high', 'cx-host', 'high',
             '--model cx-host --effort high', ['-m', 'cx-host', '-c', 'model_reasoning_effort="high"']),
            ('opencode', 'opencode:p/host', 'high', 'p/host', 'high',
             '--model p/host --effort high', ['-m', 'p/host#high']),
            ('antigravity', 'gemini-4-neon', 'high', 'gemini-4-neon-high', None,
             '--model gemini-4-neon-high', ['--model', 'gemini-4-neon-high']),
            ('antigravity', 'gemini-plain', 'high', 'gemini-plain', 'high',
             '--model gemini-plain --effort high', ['--model', 'gemini-plain', '--effort', 'high']),
        ):
            r = dh.post('/api/terms', {
                'kind': 'foreman', 'repo': 'model-api', 'cli': cli, 'model': model, 'effort': effort,
            }, jar)
            self.assertEqual(r.status, 201, f'{cli}/{model}/{effort}: {r.body!r}')
            sess = r.json()
            self.assertEqual((sess['model'], sess['effort']), (model, effort))
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} ' in ln), '')
            self.assertIn(f"foreman --cli {cli} {want_tail}' ; set-option", launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)
            self._assert_foreman_handoff(fm_main, driver_cls, cli, flag_val, flag_eff, want_drv)

    def test_foreman_default_model_and_refusals(self):
        # Bug (#3861): empty/omitted model leaked flags, or invalid model/effort combinations were accepted instead
        # of returning 400 (and exit 2 from main.launch()).
        log, jar = self._setup_model_repo()
        from pylib.foreman import antigravity as fm_agy
        from pylib.foreman import codex as fm_codex
        from pylib.foreman import main as fm_main
        from pylib.foreman import opencode as fm_oc

        driver_cls = {'codex': fm_codex.Codex, 'opencode': fm_oc.OpenCode, 'antigravity': fm_agy.Antigravity}
        for cli in ('claude', 'codex', 'opencode', 'antigravity'):
            for body in (
                {'kind': 'foreman', 'repo': 'model-api', 'cli': cli},
                {'kind': 'foreman', 'repo': 'model-api', 'cli': cli, 'model': '', 'effort': ''},
            ):
                r = dh.post('/api/terms', body, jar)
                self.assertEqual(r.status, 201, f'{cli}/{body!r}: {r.body!r}')
                launch = next((ln for ln in dh.lines(log) if f'-s {r.json()["id"]} ' in ln), '')
                self.assertNotIn('--model', launch)
                self.assertNotIn('--effort', launch)
                self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)
                if cli != 'claude':
                    bare = driver_cls[cli](f'/usr/bin/{cli}').argv(None)
                    self.assertNotIn('-m', bare)
                    self.assertNotIn('--model', bare)

        for body in (
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'claude', 'model': 'cx-host'},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'opencode', 'model': 'p/host'},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'antigravity', 'model': 'gemini-4-neon-high'},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'antigravity', 'model': 'gemini-4-neon', 'effort': 'max'},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'codex', 'model': 'cx-host', 'effort': 'max'},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'codex', 'effort': 'high'},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'claude', 'model': None},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'claude', 'model': 123},
            {'kind': 'foreman', 'repo': 'model-api', 'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'turbo'},
        ):
            r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 400, f'should reject {body!r}: {r.status} {r.body!r}')

        for bad_args in (
            ['--cli', 'codex', '--model'],
            ['--cli', 'codex', '--model', ''],
            ['--cli', 'codex', '--model', '-flag'],
            ['--cli', 'codex', '--model', 'a', '--model', 'b'],
            ['--cli', 'codex', '--model=a'],
            ['--cli', 'codex', '--model', 'a', '--other'],
            ['--cli', 'codex', '--effort', 'max'],
            ['--cli', 'codex', '--effort', ''],
        ):
            with mock.patch('sys.stderr'), mock.patch.object(fm_main.run, 'out'):
                self.assertEqual(fm_main.launch(bad_args), 2, f'should reject {bad_args!r}')

    def test_claude_model_equals_passthrough(self):
        # Bug (E1): _parse_launch() rejected --model=<m> for Claude Foreman launches instead of passing it through
        # as an extra argument unchanged.
        conveyor_dir = os.path.join(ds.PLUGIN_ROOT, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
        from pylib.foreman import main as fm_main
        with mock.patch.object(fm_main, '_launch_ok', return_value='/usr/bin/claude'), \
                mock.patch.object(fm_main, '_claude', return_value=0) as cl_eq_mock, \
                mock.patch.object(fm_main.run, 'out'):
            self.assertEqual(fm_main.launch(['--model=claude-sonnet-5-5']), 0)
        cl_eq_mock.assert_called_once_with(['--model=claude-sonnet-5-5'], False)

    def test_unreadable_pack_still_serves_cli_models(self):
        # Bug (#3861): terminal model listing must come from clis.json / MODELS0 without reading project.json
        # legacy pack lists, so an unreadable project.json does not break New terminal models or Foreman launch.
        self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'badpack-api'), 'git@github.com:org/badpack-api.git', with_conveyor=True)
        pack = os.path.join(api, '.conveyor', 'project.json')
        target = os.path.join(api, '.conveyor', 'real.json')
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'badpack-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        for label, prepare in (
            ('invalid-json', lambda: dh.write(pack, '{not json')),
            ('non-object-json', lambda: dh.write(pack, '[]')),
        ):
            with self.subTest(case=label):
                prepare()
                cap = dh.get('/api/terms', jar).json()
                self.assertIn('claude-opus-5-5', cap['models']['badpack-api']['claude'])
                r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'badpack-api', 'cli': 'claude',
                                           'model': 'claude-opus-5-5'}, jar)
                self.assertEqual(r.status, 201, f'{label} should allow MODELS0 model: {r.status} {r.body!r}')
                self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)

        # Symlinked project.json is still refused by local_checkout's checkout verification.
        os.remove(pack)
        dh.write(target, '{}')
        os.symlink(target, pack)
        self.assertNotIn('badpack-api', dh.get('/api/terms', jar).json()['models'])


if __name__ == '__main__':
    unittest.main()
