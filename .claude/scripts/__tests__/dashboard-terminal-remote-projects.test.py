# SPDX-License-Identifier: Apache-2.0
"""New terminal for a project of a remote build host: the Board's model list and the project copy a start makes."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_lane_helpers import add_worktree, init_main_repo

URL = 'git@git.example.com:acme/shop.git'
MODELS = {'claude': ['claude-fable-5-2'], 'codex': ['gpt-c'], 'opencode': None, 'antigravity': ['gemini-4-neon-low']}


class RemoteProjects(unittest.TestCase):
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
        self.enterContext(mock.patch.dict(os.environ, {
            'CONVEYOR_MAIN': self.board, 'XDG_DATA_HOME': os.path.join(top, 'data'), 'GIT_SSH_COMMAND': self.ssh,
        }))
        self.enterContext(mock.patch.dict(ds._TERM_CATALOG_RUN, {'ended': float('-inf'), 'error': ''}))
        self.hosts = {'host': 'buildbox', 'ssh': 'buildbox', 'main': '/srv/shop',
                      'records': [{'repo': 'shop', 'main': '/srv/shop'}]}
        self._write_hosts()
        self.remote_answer = (0, URL + '\n', '')
        self.clis_answer = (0, '')
        self.clis_doc = {'clis': MODELS, 'faults': {'opencode': 'opencode did not give its models: timed out'}}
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
            return subprocess.CompletedProcess(args, *self.remote_answer)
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

    def _report(self, at, doc):
        dh.write(os.path.join(self.board, 'conveyor', 'state', 'clis.json'), json.dumps({**doc, 'at': at}))

    def _session(self, **kw):
        self.sessions.append(kw)
        return {'id': 'ct-0123456789ab', 'kind': kw['kind'], 'repo': kw['repo'], 'label': kw['label'],
                'owner': kw['owner'], **kw['extra_fields']}

    def _start(self, **more):
        return dh.post('/api/terms', {'kind': 'foreman', 'repo': 'shop', 'cli': 'claude', **more}, self.jar)

    def _count(self, word):
        return sum(1 for args in self.ran if word in args)

    def _refused(self, status):
        """A refused start: its one-line text. No session, no temporary folder."""
        r = self._start()
        text = r.body.decode()
        self.assertEqual((r.status, self.sessions, text.strip().count('\n')), (status, [], 0), text)
        self.assertEqual([n for n in os.listdir(self.parent) if n.startswith('.')], [])
        return text

    def test_foreman_start_copies_the_project_once_and_starts_in_it(self):
        # Bug: with no checkout on the Board's machine, the start failed with "no verified local checkout".
        self.assertEqual(dh.get('/api/terms', self.jar).json()['copyRepos'], ['shop'])
        r = self._start(model='claude-fable-5-2')
        self.assertEqual(r.status, 201, r.body)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(self.dest))
        self.assertEqual(sorted(os.listdir(self.parent)), ['board', 'shop'])
        state = os.path.join(self.dest, 'conveyor', 'state')
        dh.write(os.path.join(state, 'x'), '')
        status = subprocess.run(['git', '-C', self.dest, 'status', '--porcelain'], capture_output=True, text=True, check=True)
        self.assertEqual(status.stdout, '', 'conveyor/state/ is not excluded')
        self.assertEqual(self._start().status, 201)
        self.assertEqual(self.sessions[1]['cwd'], self.sessions[0]['cwd'])
        self.assertEqual(self._count('clone'), 1)
        self.assertEqual(dh.get('/api/terms', self.jar).json()['copyRepos'], [])

    def test_two_starts_at_once_make_one_copy(self):
        # Bug: a second tab's start cloned beside the first one, and lost at the rename.
        gate = threading.Barrier(2)
        real_copy = ds._project_checkout.remote_project_checkout
        got = []

        def start():
            meta = ds._term_host_meta()
            gate.wait(timeout=10)
            got.append(real_copy('shop', meta, copy=True)[0])

        threads = [threading.Thread(target=start) for _ in range(2)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=30)
        self.assertEqual(got, [os.path.realpath(self.dest)] * 2)
        self.assertEqual(self._count('clone'), 1)

    def test_project_with_another_name_than_its_repository_is_not_copied_again(self):
        # Bug: GET /api/terms matches a checkout by the repository's name, so the page said "Copying" at every start.
        self.hosts['records'] = [{'repo': 'web-shop', 'main': '/srv/shop'}]
        self._write_hosts()
        self.assertEqual(self._start(repo='web-shop').status, 201)
        copy = os.path.realpath(os.path.join(self.parent, 'web-shop'))
        self.assertEqual(self.sessions[0]['cwd'], copy)
        self.assertEqual(dh.get('/api/terms', self.jar).json()['copyRepos'], [])
        # Bug: the session closed at once, as the launcher found the project's record by the repository's name alone.
        self.assertRegex(*self._launch_check(copy, f'echo {URL}'))

    def test_projects_of_two_git_hosts_with_one_owner_and_name_stay_apart(self):
        # Bug: the saved repository had no Git host, so web-shop's Foreman watched shop's records, and the copy of one
        # project counted as the other's.
        other = URL.replace('git.example.com', 'git.example.org')
        self.hosts['records'].append({'repo': 'web-shop', 'main': '/srv/web'})
        self._write_hosts()
        with self._addresses({'/srv/shop': URL, '/srv/web': other}):
            self.assertEqual(self._start().status, 201)
            self.assertEqual(self._open()['copyRepos'], ['web-shop'])
            self.assertEqual(self._start(repo='web-shop').status, 201)
            self.assertEqual(self._open()['copyRepos'], [])
        copy = os.path.realpath(os.path.join(self.parent, 'web-shop'))
        self.assertEqual([s['cwd'] for s in self.sessions], [os.path.realpath(self.dest), copy])
        ssh = f'case "$*" in *"cd /srv/web "*) echo {other} ;; *) echo {URL} ;; esac'
        self.assertRegex(*self._launch_check(copy, ssh, '/srv/web'))

    def test_changed_remote_of_the_build_checkout_shows_the_copy(self):
        # Bug: the saved repository was never read again, so after the build checkout moved from the fork to upstream,
        # the fork beside the Board still counted as the project's checkout and the copy ran with no notice.
        fork_url = URL.replace('acme', 'other')
        fork = init_main_repo(os.path.join(self.parent, 'a-fork'))
        subprocess.run(['git', '-C', fork, 'remote', 'add', 'origin', fork_url], check=True)
        with self._addresses({'/srv/shop': fork_url}):
            self.assertEqual(self._open()['copyRepos'], [])
        with self._addresses({'/srv/shop': URL}):
            self.assertEqual(self._open()['copyRepos'], ['shop'])
            self.assertEqual(self._start().status, 201)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(self.dest))

    def _addresses(self, urls):
        """The build host with a git address for each project's folder."""
        def run(args, timeout, env=None, stdin=None):
            if args[0] == 'ssh':
                main = next(m for m in urls if f'cd {m} ' in args[-1])
                return subprocess.CompletedProcess(args, 0, urls[main] + '\n', '')
            return self._run(args, timeout, env=env, stdin=stdin)
        return mock.patch.object(ds, 'run_script', side_effect=run)

    def _launch_check(self, copy, ssh, main='/srv/shop'):
        """(what the launcher printed, the answer it must give for web-shop, its errors)."""
        # CLI smoke of the launcher's own check: it runs in another process than the Board, with its own host file.
        dh.write(os.path.join(copy, '.conveyor', 'project.json'), json.dumps({'plugin': {'commit': 'a' * 40}}))
        config = os.path.join(os.path.dirname(self.parent), 'config')
        dh.write(os.path.join(config, 'conveyor', 'host.json'), json.dumps(self.hosts))
        # stub: ssh answers with the project's address, as the build host does.
        dh.write(os.path.join(config, 'bin', 'ssh'), f'#!/bin/sh\n{ssh}\n', mode=0o755)
        check = ('from pylib.foreman import common, main, run; common.init(); run.MAIN = common.CONVEYOR_MAIN; '
                 'print(main._launch_ok("git"), common.mine())')
        env = {**os.environ, 'CONVEYOR_MAIN': copy, 'XDG_CONFIG_HOME': config, 'PYTHONPATH': os.path.join(dh.ROOT, 'conveyor'),
               'PATH': os.path.join(config, 'bin') + os.pathsep + os.environ['PATH']}
        for name in ('CONVEYOR_CARD', 'CONVEYOR_LANE', 'CONVEYOR_FOREMAN_DIR'):
            env.pop(name, None)
        got = subprocess.run([sys.executable, '-c', check], cwd=copy, env=env, capture_output=True, text=True, check=False)
        return got.stdout, rf"/git \[\('web-shop', '{main}'\)\]", got.stderr

    def test_lookup_uses_the_remote_the_pack_names(self):
        # Bug: with no jq on the PATH of the build host's ssh shell, origin (a fork) was copied in place of the remote
        # that the pack names.
        build = init_main_repo(os.path.join(os.path.dirname(self.parent), 'build'))
        dh.write(os.path.join(build, '.conveyor', 'project.json'), '{"remote": "upstream"}')
        for name, url in (('origin', URL.replace('acme', 'fork')), ('upstream', URL)):
            subprocess.run(['git', '-C', build, 'remote', 'add', name, url], check=True)
        self.hosts.update(main=build, records=[{'repo': 'shop', 'main': build}])
        self._write_hosts()
        bin_dir = os.path.join(os.path.dirname(self.parent), 'bin')

        def on_host(args, timeout, env=None, stdin=None):
            if args[0] != 'ssh':
                return self._run(args, timeout, env=env, stdin=stdin)
            return subprocess.run(['sh', '-c', args[-1]], env={**os.environ, 'PATH': bin_dir + os.pathsep + os.environ['PATH']},
                                  capture_output=True, text=True, check=False)

        with mock.patch.object(ds, 'run_script', side_effect=on_host):
            # stub: jq as a shell that does not find it answers.
            dh.write(os.path.join(bin_dir, 'jq'), '#!/bin/sh\necho "jq: command not found" >&2\nexit 127\n', mode=0o755)
            self.assertIn('jq: command not found', self._refused(409))
            self.assertEqual(self._count('clone'), 0)
            os.unlink(os.path.join(bin_dir, 'jq'))
            self.assertEqual(self._start().status, 201)
        self.assertIn(URL, next(a for a in self.ran if 'clone' in a))

    def test_fork_beside_the_board_does_not_hide_the_copy(self):
        # Bug: the lookup without ssh took a fork of the same name for the project, so the copy ran with no notice.
        fork = init_main_repo(os.path.join(self.parent, 'a-fork'))
        subprocess.run(['git', '-C', fork, 'remote', 'add', 'origin', URL.replace('acme', 'other')], check=True)
        # The fork's Fast lane in the host file is not the project's checkout either.
        self.hosts['records'][0]['lanes'] = {'fast': {'worktree': add_worktree(fork, fork + '-fast-lane', 'fast-lane')}}
        self._write_hosts()
        self.assertEqual(self._open()['copyRepos'], ['shop'])
        self.assertEqual(self._start().status, 201)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(self.dest))
        self.assertEqual(self._open()['copyRepos'], [])

    def test_fast_lane_start_makes_a_missing_lane_once(self):
        # Bug: a Fast lane start was refused when a Foreman's start had copied the project before, as only the start
        # that copied it made the lane.
        self.assertEqual(self._start().status, 201)
        for _ in range(2):
            r = self._start(kind='lane-fast')
            self.assertEqual(r.status, 201, r.body)
        self.assertEqual(self.sessions[2]['cwd'], os.path.realpath(self.dest) + '-fast-lane')
        self.assertEqual(self._count('create'), 1)

    def _research_start(self, lane, **more):
        """The flags of `lane research create` and the command of a start of the configured lane."""
        self.hosts['records'][0]['lanes'] = {'research': lane}
        self._write_hosts()
        self._report(time.time(), {'clis': MODELS})
        r = self._start(kind='lane-research', cli='codex', **more)
        self.assertEqual(r.status, 201, r.body)
        self.assertEqual(self.sessions[-1]['cwd'], os.path.realpath(self.dest) + '-research')
        create = next(a for a in self.ran if 'create' in a)
        return create[create.index('create') + 1:], self.sessions[-1]['command']

    def test_research_start_makes_the_missing_lane_of_a_configured_project(self):
        # Bug: a configured lane has no setup in the dialog, and its start was refused as the folder was missing.
        self.assertEqual(self._start().status, 201)
        flags, _ = self._research_start({'cli': 'codex', 'model': 'gpt-c', 'effort': 'high'}, model='gpt-c')
        self.assertEqual(flags, [])

    def test_lane_path_the_board_refuses_makes_no_worktree(self):
        # Bug: the engine made the worktree at a relative path, and only then the Board refused that path.
        self.assertEqual(self._start().status, 201)
        self._report(time.time(), {'clis': MODELS})
        research = {'cli': 'codex', 'model': 'gpt-c', 'worktree': '../shop-research'}
        for kind, change in (('lane-research', {'records': [{**self.hosts['records'][0], 'lanes': {'research': research}}]}),
                             ('lane-fast', {'lanesDir': '../lanes'})):
            with self.subTest(kind=kind):
                dh.write(os.path.join(self.board, 'conveyor', 'host.json'), json.dumps({**self.hosts, **change}))
                r = self._start(kind=kind, cli='codex')
                self.assertEqual((r.status, self._count('create')), (409, 0), r.body)
                self.assertIn(b'conveyor/host.json is invalid', r.body)
        # The setup of a lane with no CLI yet makes its worktree at the registered path too.
        self.hosts['records'][0]['lanes'] = {'research': {'worktree': '../shop-research'}}
        self._write_hosts()
        with self.assertRaisesRegex(ds.Refused, 'Research lane path for shop'):
            ds._term_prepare_research_setup('shop', 'codex', 'gpt-c', 'high')

    def test_research_starts_with_the_default_of_the_cli(self):
        # Bug: a Research lane needed a model, so a CLI whose models could not be read had no lane.
        flags, command = self._research_start({'cli': 'codex'})
        self.assertEqual(flags, ['--cli', 'codex', '--default-model'])
        self.assertIn('exec --cli codex --default-model --mode auto', command)
        parsed, _ = ds._term_lane.parse_research_setup_body({'repo': 'shop', 'cli': 'opencode', 'model': ''})
        shutil.rmtree(self.dest + '-research')
        argv = ds._term_prepare_research_setup('shop', parsed['cli'], parsed['model'], parsed['effort'])[2]
        self.assertEqual(argv[2:], ['lane', 'research', 'create', '--cli', 'opencode', '--default-model'])

    def test_research_lane_can_be_set_up_before_the_project_is_here(self):
        # Bug: Research lane had no setup without a checkout, so a start could not copy the project. A copied pack
        # that names the lane was then refused as "already configured", with no lane folder.
        self._report(time.time(), {'clis': MODELS})
        setup = dh.get('/api/terms', self.jar).json()['researchSetup']['shop']
        self.assertEqual((setup['copy'], setup['folder'], setup['defaultModel']),
                         (True, self.dest + '-research', 'claude-fable-5-2'))
        with mock.patch.object(ds._term_lane, '_term_read_research_cli', return_value=('claude', None)):
            main, _, argv = ds._term_prepare_research_setup('shop', 'claude', 'claude-fable-5-2', None)
            self.assertEqual((main, argv[2:5]), (os.path.realpath(self.dest), ['lane', 'research', 'create']))
            os.mkdir(self.dest + '-research')
            with self.assertRaisesRegex(ds.Refused, 'already configured'):
                ds._term_prepare_research_setup('shop', 'claude', 'claude-fable-5-2', None)

    def test_failed_copy_leaves_no_folder_and_gives_the_reason(self):
        # Bug: a clone that stopped was taken for the project's checkout by the next start.
        self._transport('echo "Permission denied (publickey)." >&2; exit 255')
        self.assertIn('Permission denied (publickey).', self._refused(502))
        self.assertFalse(os.path.lexists(self.dest))
        self._transport(f'exec git-upload-pack {self.origin}')
        self.assertEqual(self._start().status, 201)

    def test_copy_in_progress_is_not_a_checkout(self):
        # Bug: the lookup reads every folder beside the Board's checkout, so a clone made there under a temporary name
        # was a checkout as soon as its files were written, also after the Board was killed.
        seen = []
        real_exclude = ds._exclude_state

        def during(clone):
            self.assertIsNotNone(ds._term_local_checkout_mod().owned_main_checkout(clone))
            seen.append(dict(ds._term_local_repo_checkouts()[1]))
            real_exclude(clone)

        with mock.patch.object(ds, '_exclude_state', side_effect=during):
            self.assertEqual(self._start().status, 201)
        self.assertEqual(seen, [{}])

    def test_copy_with_no_pack_is_refused(self):
        # Bug: a copy with no .conveyor/project.json is no checkout, so it blocked its own name at the next start.
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(['git', 'init', '-q', '--bare', tmp], check=True)
            self._transport(f'exec git-upload-pack {tmp}')
            self.assertIn('.conveyor/project.json', self._refused(502))
        self.assertFalse(os.path.lexists(self.dest))

    def test_occupied_folder_is_left_as_it_is(self):
        # Bug: a copy wrote in, or replaced, a folder that is not the project's checkout. rename() takes an empty one.
        os.mkdir(self.dest)
        before = os.stat(self.dest).st_ino
        self.assertIn(self.dest, self._refused(409))
        self.assertEqual(os.stat(self.dest).st_ino, before)
        dh.write(os.path.join(self.dest, 'notes.txt'), 'mine')
        self.assertIn(self.dest, self._refused(409))
        self.assertEqual(dh.read(os.path.join(self.dest, 'notes.txt')), 'mine')
        self.assertEqual(self._count('clone'), 0)

    def test_folder_made_during_the_copy_is_left_as_it_is(self):
        # Bug: another program's empty folder, made after the last look at the name, was replaced by rename(). The
        # other program acts between that look and the step that takes the name.
        made = []
        real_mkdir, real_lexists = os.mkdir, os.path.lexists

        def other():
            if not made and self._count('clone'):
                real_mkdir(self.dest)
                made.append(os.stat(self.dest).st_ino)

        def mkdir(path, *a, **kw):
            if path == self.dest:
                other()
            return real_mkdir(path, *a, **kw)

        def lexists(path):
            there = real_lexists(path)
            if path == self.dest:
                other()
            return there

        with mock.patch.object(os, 'mkdir', mkdir), mock.patch.object(os.path, 'lexists', lexists):
            self.assertIn(self.dest, self._refused(409))
        self.assertEqual([os.stat(self.dest).st_ino], made)
        self.assertEqual(os.listdir(self.dest), [])

    def test_project_with_no_remote_is_only_on_the_build_machine(self):
        # Bug: a project with no git address said "could not verify git remote identity".
        for answer in ((2, '', "error: No such remote 'origin'"), (0, '/srv/git/shop.git\n', '')):
            self.remote_answer = answer
            self.assertEqual(self._refused(409), 'This project is only on the build machine, so a Foreman cannot start here.')
        # Bug: a remote whose host only the build machine can reach gave git's error as a failed copy.
        self.remote_answer = (0, URL + '\n', '')
        self._transport('echo "ssh: Could not resolve hostname git.example.com: Name or service not known" >&2; exit 255')
        self.assertRegex(self._refused(502), '^This project is only on the build machine, so a Foreman cannot start here. '
                                             'Git: ssh: Could not resolve hostname')
        # An unreachable build machine is another fault, and says so.
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        self.assertIn('No route to host', self._refused(409))

    def test_credentials_stay_on_the_build_machine(self):
        # Bug: a token in the build host's address went to git's arguments, the new .git/config and the dialog.
        self.remote_answer = (0, 'https://bot:s3cr3t-token@git.example.com/acme/shop.git\n', '')
        err = "fatal: unable to access 'https://bot:s3cr3t-token@git.example.com/acme/shop.git/': Could not resolve host"
        with mock.patch.object(ds._project_checkout._control, 'run_script', side_effect=lambda args, *a, **kw: (
                self.ran.append(args) or subprocess.CompletedProcess(args, 128, '', err)
                if args[0] == 'git' else self._run(args, *a, **kw))):
            text = self._refused(502)
        self.assertIn('Could not resolve host', text)
        self.assertNotIn('s3cr3t', text)
        self.assertNotIn('s3cr3t', json.dumps([a for a in self.ran if a[0] == 'git']))

    def test_other_callers_never_copy(self):
        # Bug: sending a message to a Foreman must not clone a project.
        with self.assertRaisesRegex(ds.Refused, 'no verified local checkout'):
            ds._term_resolve_foreman_checkout('shop')
        self.assertEqual(self._count('clone'), 0)

    def _open(self):
        r = dh.post('/api/terms/models', {}, self.jar)
        self.assertEqual(r.status, 200, r.body)
        return r.json()

    def test_model_list_is_the_boards_and_is_read_again_after_ten_minutes(self):
        # Bug: a project with no checkout had no models and no reason, and an old checkout had an old list.
        self.assertEqual(dh.get('/api/terms', self.jar).json()['models']['shop']['claude'], [])
        self.assertEqual(self._count('clis'), 0, 'GET /api/terms ran the CLIs')
        got = self._open()
        self.assertEqual(got['models']['shop']['claude'], ['claude-fable-5-2'])
        self.assertEqual(got['models']['shop']['antigravity'], ['gemini-4-neon'])
        self.assertEqual(got['modelFaults'], {'opencode': 'opencode did not give its models: timed out'})
        self._open()
        self.assertEqual(self._count('clis'), 1)
        self._report(time.time() - 601, self.clis_doc)
        self._open()
        self.assertEqual(self._count('clis'), 2)

    def test_start_checks_the_model_in_the_boards_list(self):
        # Bug: the start read the project's own clis.json, which a new checkout does not have.
        self._report(time.time() - 3600, {'clis': MODELS})
        self.assertEqual(self._start(model='claude-old').status, 400)
        self.assertEqual(self._start(model='claude-fable-5-2', effort='nope').status, 400)
        self.assertEqual(self._start(model='claude-fable-5-2').status, 201)
        self.assertEqual(self._count('clis'), 0, 'a start needs a list, not a new one')

    def test_failed_read_gives_the_reason_and_cli_default_starts(self):
        # Bug: a list that could not be read showed only "CLI default", with no reason.
        self.clis_answer = (1, 'conveyor: the control record cannot be read\n')
        faults = self._open()['modelFaults']
        self.assertEqual(sorted(faults), ['antigravity', 'claude', 'codex', 'opencode'])
        self.assertIn('the control record cannot be read', faults['claude'])
        self.assertEqual(self._start().status, 201)
        self.clis_answer = (0, '')
        self.clis_doc = {'clis': {'claude': ['claude-fable-5-2']}}
        faults = self._open()['modelFaults']
        self.assertNotIn('claude', faults)
        self.assertIn('not installed on this machine', faults['codex'])

    def test_board_on_the_build_host_works_as_before(self):
        # Bug: the copy or the Board's list was used on one machine, where each checkout has its own report.
        shop = init_main_repo(os.path.join(self.parent, 'local-shop'))
        dh.write(os.path.join(shop, 'conveyor', 'state', 'clis.json'), json.dumps({'clis': {'claude': ['claude-opus-5-5']}}))
        self._report(time.time(), {'clis': MODELS})
        self.hosts = {'local': True, 'main': self.board, 'records': [
            {'repo': 'shop', 'main': shop}, {'repo': 'gone', 'main': os.path.join(self.parent, 'gone')}]}
        self._write_hosts()
        got = self._open()
        self.assertEqual(got, {k: v for k, v in dh.get('/api/terms', self.jar).json().items() if k in got})
        self.assertEqual(got['models'], {'shop': {'claude': ['claude-opus-5-5'], 'codex': [], 'opencode': [], 'antigravity': []}})
        self.assertEqual(set(got), {'models', 'efforts', 'researchSetup'})
        self.assertEqual(self._start(model='claude-opus-5-5').status, 201)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(shop))
        self.assertEqual(self._start(repo='gone').status, 409)
        self.assertEqual((self._count('clis'), self._count('clone'), self._count('ssh')), (0, 0, 0))

    def test_models_route_needs_terminal_access_and_an_empty_body(self):
        # Bug: a user with no terminal access could make the Board run every CLI.
        self.assertEqual(dh.post('/api/terms/models', {'x': 1}, self.jar).status, 400)
        self.assertEqual(dh.post('/api/terms/models', {}, {}).status, 401)
        self.assertIsNone(dh.cli_add('viewer', dh.PW + '!', admin=False))
        _, viewer = dh.login(user='viewer', password=dh.PW + '!')
        self.assertEqual(dh.post('/api/terms/models', {}, viewer).status, 403)
        self.assertEqual(self._count('clis'), 0)


if __name__ == '__main__':
    unittest.main()
