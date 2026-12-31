# SPDX-License-Identifier: Apache-2.0
"""A Board with a remote build host that has the project shop, for the dashboard-terminal-remote-*.test.py files."""
import importlib.util
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_lane_helpers import add_worktree, init_main_repo, write_fake_login_shell

URL = 'git@git.example.com:acme/shop.git'
MODELS = {'claude': ['claude-fable-5-2'], 'codex': ['gpt-c'], 'opencode': None, 'antigravity': ['gemini-4-neon-low']}


class RemoteProjectsCase(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        top = tempfile.mkdtemp(prefix='rp.')
        self.addCleanup(shutil.rmtree, top, True)
        self.parent = os.path.join(top, 'checkouts')
        self.board = init_main_repo(os.path.join(self.parent, 'board'))
        self.dest = os.path.join(self.parent, 'shop')
        self.origin = os.path.join(top, 'origin.git')
        source = init_main_repo(os.path.join(top, 'source'))
        subprocess.run(['git', 'clone', '-q', '--bare', source, self.origin], check=True)
        # git's ssh transport runs this in place of ssh: a real clone from the bare repository, with no network.
        self.ssh = os.path.join(top, 'fake-ssh')
        self._transport(f'exec git-upload-pack {self.origin}')
        shell = os.path.join(top, 'bash')
        write_fake_login_shell(shell, '"$HOME/.bash_profile"')
        self.enterContext(mock.patch.dict(os.environ, {
            'CONVEYOR_MAIN': self.board, 'XDG_DATA_HOME': os.path.join(top, 'data'), 'GIT_SSH_COMMAND': self.ssh,
            'SHELL': shell,
        }))
        self.enterContext(mock.patch.dict(ds._TERM_CATALOG_RUN, {'ended': float('-inf'), 'error': ''}))
        self.hosts = {'host': 'buildbox', 'ssh': 'buildbox', 'main': '/srv/shop',
                      'records': [{'repo': 'shop', 'main': '/srv/shop'}]}
        self._write_hosts()
        self.remote_answer = (0, URL + '\n', '')
        self.clis_answer = (0, '')
        self.clis_doc = {'clis': MODELS, 'faults': {'opencode': 'opencode did not give its models: timed out'}}
        # The conveyor-term service: its variables besides HOME and PATH, its login shell, why a read of them fails, and
        # its option update-environment and tmux version.
        self.term_runs, self.term_env, self.term_shell, self.term_fault = True, {}, shell, ''
        self.term_update, self.term_version = ['DISPLAY', 'SSH_AUTH_SOCK'], '3.6'
        self.filesystem_ids = {}  # path -> the whole ID that `stat -f` prints for it, where it is not the usual one
        self.ran = []
        self.sessions = []
        self.real_run = ds.run_script
        self.enterContext(mock.patch.object(ds, 'run_script', side_effect=self._run))
        self.enterContext(mock.patch.object(ds, 'term_list_sessions', return_value=[]))
        self.enterContext(mock.patch.object(ds._term_host, 'term_host_status_sessions', return_value=([], None)))
        self.enterContext(mock.patch.object(ds._term, '_term_create_session', side_effect=self._session))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, self.jar = dh.login()
        self.assertEqual(dh.call('POST', '/api/terms/unlock', {}, dh.page(), self.jar, self.jar).status, 200)

    def _write_hosts(self):
        dh.write(os.path.join(self.board, 'conveyor', 'host.json'), json.dumps(self.hosts))

    def _transport(self, line):
        dh.write(self.ssh, f'#!/bin/sh\n{line}\n', mode=0o755)

    def _run(self, args, timeout, env=None, stdin=None):
        """run_script() with the build host's address and `conveyor.sh clis` answered here. git runs for real."""
        self.ran.append(list(args))
        if args[0] == 'ssh':
            # Only shop's own folder has shop's address: a read of another folder finds no remote there.
            if args[-1] != ds._term_local_checkout_mod().remote_url_command('/srv/shop'):
                return subprocess.CompletedProcess(args, 2, '', "error: No such remote 'origin'")
            return subprocess.CompletedProcess(args, *self.remote_answer)
        if ds.TERM_SERVICE_SCRIPT in args:
            if args[2] == 'ensure':
                self.term_runs = True
                return subprocess.CompletedProcess(args, 0, '', '')
            self.assertEqual(args[2:], ['tmux', '-u', 'show-environment', '-g', '-s', ';',
                                        'display-message', '-p', '#{version}', ';',
                                        'show-options', '-gv', 'default-shell', ';',
                                        'show-options', '-gv', 'update-environment'])
            absent = 'conveyor-term: tmux socket absent: /run/tmux.sock (conveyor-term service is not running)\n'
            fault = self.term_fault if self.term_runs else absent
            return subprocess.CompletedProcess(args, 1 if fault else 0, '' if fault else self._tmux_env(), fault)
        if args[0] == 'stat':
            self.assertEqual(args[1:-1], ['-f', '-c', '%i', '--'])
            return subprocess.CompletedProcess(args, 0, self.filesystem_ids.get(args[-1], 'cbde79246adc2106') + '\n', '')
        if args[-1] == 'clis':
            self.assertEqual(env['CONVEYOR_MAIN'], self.board)
            if self.clis_answer[0] == 0:
                self._report(time.time(), self.clis_doc)
            return subprocess.CompletedProcess(args, self.clis_answer[0], '', self.clis_answer[1])
        if 'create' in args:
            main, fast = env['CONVEYOR_MAIN'], 'fast' in args
            add_worktree(main, main + ('-fast-lane' if fast else '-research'), 'fast-lane', detach=not fast)
            return subprocess.CompletedProcess(args, 0, '', '')
        return self.real_run(args, timeout, env=env, stdin=stdin)

    def _tmux_env(self):
        """What tmux 3.6 prints for that read: a backslash before each of $ ` " and \\, and a removed variable as unset."""
        env = {'HOME': os.environ['HOME'], 'PATH': os.environ['PATH'], **self.term_env}
        quoted = {k: re.sub(r'([$`"\\])', r'\\\1', v) for k, v in env.items()}
        lines = [f'{k}="{v}"; export {k};\n' for k, v in quoted.items()]
        return ''.join(['unset GONE;\n', *lines, *(f'{x}\n' for x in (self.term_version, self.term_shell, *self.term_update))])

    def _report(self, at, doc):
        dh.write(os.path.join(self.board, 'conveyor', 'state', 'clis.json'), json.dumps({**doc, 'at': at}))

    def _session(self, **kw):
        self.sessions.append(kw)
        return {'id': 'ct-0123456789ab', 'kind': kw['kind'], 'repo': kw['repo'], 'label': kw['label'],
                'owner': kw['owner'], **kw['extra_fields']}

    def _claude_home(self, doc):
        """A user's home with a signed-in Claude Code whose settings are doc. Returns the settings file."""
        home = os.path.join(os.path.dirname(self.parent), 'claude-home')
        os.makedirs(os.path.join(home, '.claude'))
        self.enterContext(mock.patch.dict(os.environ, {'HOME': home}))
        path = os.path.join(home, '.claude.json')
        dh.write(path, json.dumps(doc))
        return path

    @staticmethod
    def _json(path):
        with open(path, encoding='utf-8') as f:
            return json.load(f)

    def _restarted_checkout(self):
        """The module that saves the trust, as a restarted Board loads it."""
        spec = importlib.util.spec_from_file_location('restarted_project_checkout', ds._project_checkout.__file__)
        restarted = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(restarted)
        return restarted

    def _start(self, **more):
        return dh.post('/api/terms', {'kind': 'foreman', 'repo': 'shop', 'cli': 'claude', **more}, self.jar)

    def _open(self):
        r = dh.post('/api/terms/models', {}, self.jar)
        self.assertEqual(r.status, 200, r.body)
        return r.json()

    def _count(self, word):
        return sum(1 for args in self.ran if word in args)

    def _refused(self, status):
        """A refused start: its one-line text. No session, no temporary folder."""
        r = self._start()
        text = r.body.decode()
        self.assertEqual((r.status, self.sessions, text.strip().count('\n')), (status, [], 0), text)
        self.assertEqual([n for n in os.listdir(self.parent) if n.startswith('.')], [])
        return text
