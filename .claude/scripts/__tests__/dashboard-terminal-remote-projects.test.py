# SPDX-License-Identifier: Apache-2.0
"""New terminal for a project of a remote build host: the project copy that a start or the Add a project wizard makes."""
import datetime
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
from remote_projects_helpers import JOB, MODELS, URL, RemoteProjectsCase
from term_lane_helpers import add_worktree, init_main_repo, write_fake_login_shell


class RemoteProjects(RemoteProjectsCase):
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

    def test_foreman_starts_in_the_copy_while_the_build_host_is_silent(self):
        # Bug: with no network the start was refused before the launcher ran, also with the checkout here (#4783).
        self.assertEqual(self._start().status, 201)
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        r = self._start(cli='codex')
        self.assertEqual(r.status, 201, r.body)
        self.assertEqual(self.sessions[1]['cwd'], os.path.realpath(self.dest))
        self.assertIn('No route to host', r.json()['hostFault'])
        self.assertIn('git.example.com/acme/shop', r.json()['hostFault'])
        # A fork in the place of the copy is not the project: it has another address than the saved one.
        subprocess.run(['git', '-C', self.dest, 'remote', 'set-url', 'origin', URL.replace('acme', 'other')], check=True)
        self.assertEqual((self._start(cli='codex').status, len(self.sessions)), (409, 2))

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

    def test_finished_wizard_job_copies_the_project_here(self):
        # Bug: a project added in the wizard was on the build host only, so its Foreman could not start here.
        gate = threading.Event()
        self.addCleanup(gate.set)
        real_exclude = ds._exclude_state

        def held(clone):
            self.assertTrue(gate.wait(timeout=30))
            real_exclude(clone)

        with self._finished_job() as (poll, step), mock.patch.object(ds, '_exclude_state', side_effect=held):
            self.assertEqual(step(), (False, []))
            poll()
            self.assertEqual(step(), (True, [('board-copy', 'running', None)]))
            # Try again in a second tab while the copy runs makes no second one.
            self.assertEqual(dh.post('/api/projects/copy', {'id': JOB}, self.jar).status, 202)
            gate.set()
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            self.assertEqual(self._start().status, 201)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(self.dest))
        self.assertEqual(self._count('clone'), 1)

    def test_wizard_copy_is_trusted_in_each_claude_account(self):
        # Bug: Claude Code asked to trust the new copy with "No, exit" selected, so Enter ended the project's first Foreman.
        doc = {'theme': 'därk', 'projects': {'/srv/yes': {'hasTrustDialogAccepted': True, 'allowedTools': ['x']},
                                             '/srv/no': {'hasTrustDialogAccepted': False}}}
        path = self._claude_home(doc)
        home = os.path.dirname(path)
        files = [path]
        for name in ('work', 'inherited', 'service'):
            files.append(os.path.join(home, name, '.claude.json'))
            dh.write(files[-1], json.dumps(doc))
        # Bug: an account that only the terminal service's unit names was skipped, and its lane asked.
        self.term_env = {'CLAUDE_CONFIG_DIR': os.path.join(home, 'service')}
        # The account "gone" has no folder on this machine. "alias" is the default login by another path.
        os.symlink(os.path.join(home, '.claude'), os.path.join(home, 'alias'))
        self.hosts['accounts'] = [{'name': n, 'configDir': f'~/{n}'} for n in ('work', 'gone', 'alias')]
        with (mock.patch.dict(os.environ, {'CLAUDE_CONFIG_DIR': os.path.join(home, 'inherited')}),
              self._finished_job() as (poll, step)):
            poll()
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
        trusted = {os.path.realpath(self.dest): {'hasTrustDialogAccepted': True}}
        for file in files:
            self.assertEqual(self._json(file), {**doc, 'projects': {**doc['projects'], **trusted}}, file)
            self.assertFalse(os.path.lexists(file + '.lock'), file)
        self.assertFalse(os.path.lexists(os.path.join(home, 'gone')))
        # Bug: the alias got a file of its own, which neither the engine nor Claude Code reads for the default login.
        self.assertEqual(os.listdir(os.path.join(home, '.claude')), [])

    def test_second_start_waits_until_the_copy_is_trusted(self):
        # Bug: a second tab's start found the copy in its place while the first one still waited for Claude Code's lock,
        # and opened Claude Code at the trust question. No session may open in the copy before its trust is saved.
        path = self._claude_home({})
        lock = path + '.lock'
        os.mkdir(lock)
        reached = threading.Event()  # the second start asked for the copy's lock, or opened its session without it
        statuses, trusted = [], []

        class CopyLock:
            def __init__(self):
                self.lock, self.asked = threading.Lock(), 0

            def __enter__(self):
                self.asked += 1
                if self.asked == 2:
                    reached.set()
                self.lock.acquire()

            def __exit__(self, *_):
                self.lock.release()

        def opened(**kw):
            trusted.append(self._json(path).get('projects'))
            reached.set()
            return self._session(**kw)

        second = threading.Thread(target=lambda: statuses.append(self._start().status))

        def claude_ends(_seconds):
            second.start()
            self.assertTrue(reached.wait(timeout=30))
            os.rmdir(lock)

        clock = mock.Mock(monotonic=time.monotonic, sleep=mock.Mock(side_effect=claude_ends))
        with (mock.patch.object(ds._project_checkout, 'time', clock),
              mock.patch.dict(ds._project_checkout._COPY_LOCKS, {'shop': CopyLock()}),
              mock.patch.object(ds._term, '_term_create_session', side_effect=opened)):
            statuses.append(self._start().status)
            second.join(timeout=30)
        self.assertEqual(statuses, [201, 201])
        self.assertEqual(trusted, [{os.path.realpath(self.dest): {'hasTrustDialogAccepted': True}}] * 2)

    def test_terminal_service_that_is_down_is_started_to_read_its_account(self):
        # Bug it catches: the first terminal starts the service, and its account was not known when the copy was made.
        path = self._claude_home({})
        service = os.path.join(os.path.dirname(path), 'service', '.claude.json')
        dh.write(service, '{}')
        self.term_runs, self.term_env = False, {'CLAUDE_CONFIG_DIR': os.path.dirname(service)}
        self.assertNotIn('trustFault', self._start().json())
        self.assertTrue(self._json(service)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])

    def test_default_login_with_no_config_folder_is_trusted(self):
        # Bug it catches: with ~/.claude moved aside, ~/.claude.json was skipped with no word, and Claude Code asked.
        path = self._claude_home({'numStartups': 1})
        os.rmdir(os.path.join(os.path.dirname(path), '.claude'))
        self.assertNotIn('trustFault', self._start().json())
        self.assertEqual(self._json(path), {
            'numStartups': 1, 'projects': {os.path.realpath(self.dest): {'hasTrustDialogAccepted': True}}})

    def test_account_of_the_login_profile_is_trusted(self):
        # Bug it catches: a Fast lane runs in a login shell, and the account that only its profile names was skipped.
        home = os.path.dirname(self._claude_home({}))
        profile = os.path.join(home, 'profile', '.claude.json')
        dh.write(profile, '{}')
        dh.write(os.path.join(home, '.bash_profile'), 'echo welcome\nexport CLAUDE_CONFIG_DIR="$HOME/profile"\n')
        r = self._start(kind='lane-fast')
        self.assertEqual(r.status, 201, r.body)
        self.assertNotIn('trustFault', r.json())
        self.assertTrue(self._json(profile)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])

    def test_login_profile_is_the_one_of_the_terminal_service(self):
        # Bug it catches: the Board read the profile of its own shell and environment. Here the Board has Zsh, whose
        # profile names no account, and the service has Bash and a variable that its profile uses.
        home = os.path.dirname(self._claude_home({}))
        zsh = os.path.join(home, 'zsh')
        write_fake_login_shell(zsh, '"$HOME/.zprofile"')
        profile = os.path.join(home, 'a "$b\\c', '.claude.json')
        dh.write(profile, '{}')
        dh.write(os.path.join(home, '.bash_profile'), 'export CLAUDE_CONFIG_DIR="$ACCOUNT"\n')
        self.term_env = {'ACCOUNT': os.path.dirname(profile), 'TEXT': 'a\nACCOUNT="/wrong"; export ACCOUNT;\n'}
        with mock.patch.dict(os.environ, {'SHELL': zsh}):
            r = self._start(kind='lane-fast')
        self.assertEqual(r.status, 201, r.body)
        self.assertNotIn('trustFault', r.json())
        self.assertTrue(self._json(profile)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])

    def _lane_trusts(self, profile, board_env):
        """The accounts of "board" and "service" that trust the copy after a Fast lane start of a Board with board_env.
        profile is the login profile's text."""
        home = os.path.dirname(self._claude_home({}))
        for name in ('board', 'service'):
            dh.write(os.path.join(home, name, '.claude.json'), '{}')
        dh.write(os.path.join(home, '.bash_profile'), profile)
        with mock.patch.dict(os.environ, board_env):
            r = self._start(kind='lane-fast')
        self.assertEqual(r.status, 201, r.body)
        self.assertNotIn('trustFault', r.json())
        return [n for n in ('board', 'service') if self._json(os.path.join(home, n, '.claude.json'))]

    def test_variable_that_tmux_updates_has_the_value_of_the_board(self):
        # Bug it catches: tmux gives a new session the Board's value of each variable in update-environment, and the
        # trust went to the account that the service's value names.
        self.term_env, self.term_update = {'ACCOUNT': 'service'}, ['DISPLAY', 'ACCOUNT']
        profile = 'export CLAUDE_CONFIG_DIR="$HOME/$ACCOUNT"\n'
        self.assertEqual(self._lane_trusts(profile, {'ACCOUNT': 'board'}), ['board'])

    def _wildcard_trusts(self, version):
        self.term_version = version
        self.term_env, self.term_update = {'ACCOUNT': 'service'}, ['ACC*']
        profile = 'export CLAUDE_CONFIG_DIR="$HOME/$ACCOUNT"\n'
        return self._lane_trusts(profile, {'ACCOUNT': 'board', 'ACCENT': 'x'})

    def test_pattern_gives_each_variable_that_it_matches(self):
        # Bug it catches: a pattern of update-environment was taken for a name, or gave only its first match.
        self.assertEqual(self._wildcard_trusts('3.4'), ['board'])

    def test_pattern_gives_only_its_first_match_before_tmux_3_4(self):
        # Bug it catches: tmux 3.2 and 3.3 copy only ACCENT here and keep the service's ACCOUNT, and the check took both.
        self.assertEqual(self._wildcard_trusts('3.3a'), ['service'])

    def test_pattern_with_a_posix_class_matches_as_in_tmux(self):
        # Bug it catches: Python's fnmatch does not know [[:upper:]], so the trust went to the service's account.
        self.term_env, self.term_update = {'ACCOUNT': 'service'}, ['ACC[[:upper:]]*']
        profile = 'export CLAUDE_CONFIG_DIR="$HOME/$ACCOUNT"\n'
        self.assertEqual(self._lane_trusts(profile, {'ACCOUNT': 'board'}), ['board'])

    def test_variable_that_tmux_removes_and_path_are_those_of_the_session(self):
        # Bug it catches: a variable of update-environment that the Board does not have stayed in the check, or PATH was
        # the service's. tmux removes the first and takes the Board's PATH.
        self.term_env = {'CB_TEST_ACCOUNT': 'service', 'PATH': '/usr/bin:/bin'}
        self.term_update = ['CB_TEST_ACCOUNT']
        profile = ('case "$PATH" in */board-bin) at=board ;; *) at=service ;; esac\n'
                   'export CLAUDE_CONFIG_DIR="$HOME/${CB_TEST_ACCOUNT:-$at}"\n')
        self.assertEqual(self._lane_trusts(profile, {'PATH': os.environ['PATH'] + ':/board-bin'}), ['board'])

    def test_login_profile_that_fails_gives_its_reason(self):
        # Bug it catches: a profile that ends the login shell hid the account it names, and the start said nothing.
        path = self._claude_home({})
        dh.write(os.path.join(os.path.dirname(path), '.bash_profile'), 'echo "no network drive" >&2\nexit 3\n')
        self.assertIn("Could not read the login shell's Claude account: no network drive", self._start().json()['trustFault'])
        self.assertTrue(self._json(path)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])

    def test_start_says_why_claude_code_asks_to_trust_the_copy(self):
        # Bug: only the server's log had the reason, and the person at New terminal saw a question with none.
        path = self._claude_home({})
        os.remove(path)
        os.mkdir(path)  # stops root too
        self.term_fault = 'conveyor-term: refusing symlink socket: /run/tmux.sock\n'
        self.hosts['records'][0]['lanes'] = {'research': {'cli': 'claude', 'model': 'claude-fable-5-2'}}
        self._write_hosts()
        self._report(time.time(), {'clis': MODELS})
        for kind in ('foreman', 'lane-fast', 'lane-research'):
            with self.subTest(kind=kind):
                r = self._start(kind=kind)
                self.assertEqual(r.status, 201, r.body)
                self.assertIn(f'{path}: Is a directory', r.json()['trustFault'])
                self.assertIn('refusing symlink socket', r.json()['trustFault'])
        self.assertNotIn('trustFault', self._start(cli='codex').json())
        # Bug it catches: the reason stayed after its cause was gone.
        os.rmdir(path)
        self.term_fault = ''
        self.assertNotIn('trustFault', self._start().json())
        self.assertTrue(self._json(path)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])

    def test_answer_of_no_is_kept_for_a_copy(self):
        # Bug it catches: a copy at a path that the user did not trust before turned that answer into yes.
        doc = {'projects': {os.path.realpath(self.dest): {'hasTrustDialogAccepted': False}}}
        path = self._claude_home(doc)
        self.assertEqual(self._start().status, 201)
        self.assertEqual(self._json(path), doc)

    def test_checkout_that_was_there_before_is_not_trusted(self):
        # Bug it catches: a folder that Conveyor did not make was trusted without the user's answer.
        path = self._claude_home({'projects': {}})
        subprocess.run(['git', 'clone', '-q', self.origin, self.dest], check=True)
        subprocess.run(['git', '-C', self.dest, 'remote', 'set-url', 'origin', URL], check=True)
        self.assertEqual(self._start().status, 201)
        self.assertEqual(self._count('clone'), 0)
        self.assertEqual(self._json(path), {'projects': {}})

    def test_trust_waits_for_a_claude_code_that_writes_its_settings(self):
        # Bug it catches: the file was read before Claude Code's own write ended, and that change was then lost.
        path = self._claude_home({'numStartups': 1})
        lock = path + '.lock'
        os.mkdir(lock)

        def other_ends(_seconds):
            dh.write(path, json.dumps({'numStartups': 2}))
            os.rmdir(lock)

        clock = mock.Mock(monotonic=time.monotonic, sleep=mock.Mock(side_effect=other_ends))
        with mock.patch.object(ds._project_checkout, 'time', clock):
            self.assertEqual(self._start().status, 201)
        clock.sleep.assert_called_once()
        self.assertEqual(self._json(path), {
            'numStartups': 2, 'projects': {os.path.realpath(self.dest): {'hasTrustDialogAccepted': True}}})

    def test_failed_trust_write_shows_its_reason_and_the_copy_is_done(self):
        # Bug it catches: a setting that cannot be written failed the copy, or was lost with no word to the user.
        path = self._claude_home({})
        os.remove(path)
        os.mkdir(path)  # stops root too
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            registered, [(_, state, reason)] = step()
            self.assertEqual((registered, state), (True, 'done'))
            self.assertIn('Claude Code will ask whether to trust this folder.', reason)
            self.assertIn(f'{path}: Is a directory', reason)
            self.assertEqual(ds.read_pending(), [])
            self.assertEqual(self._start().status, 201)

    def test_restarted_board_still_shows_why_the_copy_is_not_trusted(self):
        # Bug it catches: the reason was in the server's memory, so after a restart the step was done with none.
        path = self._claude_home({})
        dh.write(path, '{')
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            before = step()
            self.assertIn(path, before[1][0][2])
            # A restart: no copy of this server, and a new load of the module that saves the trust.
            ds._COPIES.clear()
            with mock.patch.object(ds._projects_pending, '_project_checkout', self._restarted_checkout()):
                self.assertEqual(step(), before)

    def test_registered_project_waits_for_its_copy_to_start(self):
        # Bug: between the poller's write of the record and its start of the copy, the step showed as failed, and the
        # page then stopped its reads. The page reads the job at that point here.
        seen = []
        real_start = ds.start_copy
        with self._finished_job() as (poll, step):
            def start(job_id, target_dir):
                seen.append(step())
                real_start(job_id, target_dir)
            with mock.patch.object(ds, 'start_copy', side_effect=start):
                poll()
        self.assertEqual(seen, [(True, [('board-copy', 'running', None)])])

    def test_failed_wizard_copy_keeps_the_project_and_try_again_copies_it(self):
        # Bug: a failed copy had no reason and no way to repeat it but the job's own retry, which a finished job refuses.
        self._transport('echo "Permission denied (publickey)." >&2; exit 255')
        with self._finished_job() as (poll, step):
            self.assertEqual(dh.post('/api/projects/copy', {'id': JOB}, self.jar).status, 409, 'not registered yet')
            poll()
            self._copy_ends()
            registered, [(_, state, reason)] = step()
            self.assertEqual((registered, state), (True, 'failed'))
            self.assertIn('Permission denied (publickey).', reason)
            self._transport(f'exec git-upload-pack {self.origin}')
            self.assertEqual(dh.post('/api/projects/copy', {'id': JOB}, self.jar).status, 202)
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
        self.assertTrue(os.path.isdir(self.dest))
        self.assertEqual([a for a in self.ran if 'project retry' in a[-1]], [])

    def test_ended_copy_shows_its_result_while_the_job_stays_queued(self):
        # Bug: when the poller could not take the job out of its file, the step showed as running for good.
        self._transport('echo "Permission denied (publickey)." >&2; exit 255')
        lock = ds.PENDING_PROJECTS_FILE + '.lock'
        with self._finished_job() as (poll, step):
            # A lock file that is a link cannot be opened, also by root, whom a read-only file would not stop.
            os.remove(lock)
            os.symlink('nowhere', lock)
            self.addCleanup(os.remove, lock)
            for _ in range(2):  # the second round finds the job queued again, and makes no second copy
                poll()
                self._copy_ends()
            self.assertEqual([e['job'] for e in ds.read_pending()], [JOB])
            self.assertEqual(self._count('clone'), 1)
            _, [(_, state, reason)] = step()
            self.assertEqual(state, 'failed')
            self.assertIn('Permission denied (publickey).', reason)
            self._transport(f'exec git-upload-pack {self.origin}')
            self.assertEqual(dh.post('/api/projects/copy', {'id': JOB}, self.jar).status, 202)
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))

    def test_failed_write_for_one_job_does_not_stop_the_registration_of_the_next(self):
        # Bug: the failed write ended the Board's only registration thread, so no later job reached the Board.
        later = 'pa-20261231T010000Z-102-1'
        lock = ds.PENDING_PROJECTS_FILE + '.lock'
        later_read = threading.Event()
        with self._finished_job() as (_, step):
            ds.enqueue_pending(later, 'buildbox')
            self.addCleanup(ds.remove_pending, later)
            answer = ds.run_script

            def run(args, timeout, env=None, stdin=None):
                res = answer(args, timeout, env=env, stdin=stdin)
                if args[0] != 'ssh' or 'project status' not in args[-1]:
                    return res
                if later not in args[-1]:
                    # The write that follows this answer fails. A link stops root too.
                    if not os.path.islink(lock):
                        os.remove(lock)
                        os.symlink('nowhere', lock)
                    return res
                os.remove(lock)
                later_read.set()
                doc = {**json.loads(res.stdout), 'id': later, 'name': 'later', 'targetDir': '/srv/later'}
                return subprocess.CompletedProcess(args, 0, json.dumps(doc), '')

            poller = ds.PendingProjects(dh.OUT)
            # The real thread: its end is the bug.
            thread = threading.Thread(target=poller.run, daemon=True)
            with mock.patch.object(ds, 'run_script', side_effect=run):
                try:
                    thread.start()
                    self.assertTrue(later_read.wait(timeout=10), 'the thread ended before the later job')
                finally:
                    poller.stop()
                    thread.join(timeout=10)
                    if os.path.islink(lock):
                        os.remove(lock)
                self._copy_ends()
            self.assertEqual(ds.host_record_state('later', '/srv/later'), ('registered', None))
            self.assertEqual({e['job']: e.get('copy') for e in ds.read_pending()}[later], '/srv/later')
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))

    def test_reopened_job_names_a_failed_check_beside_the_failed_copy(self):
        # Bug: the reason of the old copy stood in for the check's own, so a lost build host or a new address was hidden.
        self._transport('echo "Permission denied (publickey)." >&2; exit 255')
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            for answer, now in (
                ((255, '', 'kex_exchange_identification: Connection closed by remote host'), 'Connection closed by remote host'),
                ((0, 'git@git.example.com:new/shop.git\n', ''), 'matches remote git.example.com/new/shop'),
                # Bug: with the folder moved on the build host, the check said only that it could not verify the project.
                ((1, '', 'sh: 1: cd: /srv/shop: No such file or directory\n'),
                 "Could not read the project's git address on the build machine: sh: 1: cd: /srv/shop: No such file"),
            ):
                with self.subTest(now=now):
                    self.remote_answer = answer
                    _, [(_, state, reason)] = step()
                    self.assertEqual(state, 'failed')
                    self.assertIn('Permission denied (publickey). A new check of the checkout also failed: ', reason)
                    self.assertIn(now, reason)

    def test_made_copy_is_done_only_for_the_address_of_the_build_host_now(self):
        # Bug: one refused ssh showed a made copy as failed, and the page stopped its reads. The address of the copy,
        # used in place of the one that was not read, then showed Done after the project had moved to another address.
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.remote_answer = (255, '', 'kex_exchange_identification: Connection closed by remote host')
            r = dh.get(f'/api/projects/job?id={JOB}', self.jar)
            self.assertEqual(r.status, 502, 'not known: the page keeps its last state and reads again')
            self.assertIn('Connection closed by remote host', r.json()['error'])
            self.remote_answer = (0, URL + '\n', '')
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            self.remote_answer = (0, 'git@git.example.com:new/shop.git\n', '')
            _, [(_, state, reason)] = step()
            self.assertEqual(state, 'failed')
            self.assertIn('matches remote git.example.com/new/shop', reason)

    def test_restarted_board_copies_again_and_gives_the_reason(self):
        # Bug: after a restart the step had no reason, or a wrong one, when the old server could not save its own.
        self._transport('echo "Permission denied (publickey)." >&2; exit 255')
        lock = ds.PENDING_PROJECTS_FILE + '.lock'
        real_git = ds._run_git

        def locked_out(args, url):
            # While git runs, the file can no longer be written. A link stops root too.
            if not os.path.islink(lock):
                os.remove(lock)
                os.symlink('nowhere', lock)
                self.addCleanup(os.remove, lock)
            marked.wait(timeout=30)
            real_git(args, url)

        marked = threading.Event()
        with self._finished_job() as (poll, step), mock.patch.object(ds, '_run_git', side_effect=locked_out):
            poll()
            marked.set()
            self._copy_ends()
            for _ in range(2):  # the second restart finds the job too
                ds._COPIES.clear()  # what a restart loses
                self.assertEqual(step(), (True, [('board-copy', 'running', None)]))
                poll()
                self._copy_ends()
                _, [(_, state, reason)] = step()
                self.assertEqual(state, 'failed')
                self.assertIn('Permission denied (publickey).', reason)

    def test_board_restarted_after_the_registration_limit_still_gives_the_reason(self):
        # Bug: the 7-day limit of a registration dropped a failed copy too, and its reason was lost at a restart.
        self._transport('echo "Permission denied (publickey)." >&2; exit 255')
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            ds._COPIES.clear()  # what a restart loses
            poll(now=ds._now_utc() + datetime.timedelta(days=8))
            self._copy_ends()
            _, [(_, state, reason)] = step()
            self.assertEqual(state, 'failed')
            self.assertIn('Permission denied (publickey).', reason)

    def test_try_again_after_a_made_copy_is_repeated_by_a_restarted_board(self):
        # Bug: a made copy had left the pending file, so the reason of a later failed Try again was lost at a restart.
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.assertEqual(ds.read_pending(), [])
            shutil.rmtree(self.dest)
            self._transport('echo "Permission denied (publickey)." >&2; exit 255')
            self.assertEqual(dh.post('/api/projects/copy', {'id': JOB}, self.jar).status, 202)
            self._copy_ends()
            ds._COPIES.clear()  # what a restart loses
            poll()
            self._copy_ends()
            _, [(_, state, reason)] = step()
            self.assertEqual(state, 'failed')
            self.assertIn('Permission denied (publickey).', reason)

    def test_restarted_board_does_not_add_a_removed_project(self):
        # Bug: the job of a failed copy, still in the pending file, put back a project that was taken off the Board, or
        # stayed in the file for good.
        self._transport('echo "Permission denied (publickey)." >&2; exit 255')
        with self._finished_job() as (poll, _):
            poll()
            self._copy_ends()
            self._write_hosts()  # without shop
            ds._COPIES.clear()
            poll()
            self._copy_ends()
            self.assertEqual(ds.host_record_state('shop', '/srv/shop')[0], 'missing')
            self.assertEqual(ds.read_pending(), [])
            job = dh.get(f'/api/projects/job?id={JOB}', self.jar).json()
            self.assertEqual((job['registered'], job['registrationPending']), (False, False))

    def test_failed_job_that_a_terminal_retry_finished_is_registered(self):
        # Bug: the first read of the failed job dropped its entry, so a retry outside the Board never got it registered.
        # Also: the failed job was read over ssh at each 30-second poll, a read with no answer did not count, or a
        # restarted Board read the job again at once.
        answers = [(0, 'failed'), (255, ''), (0, 'failed'), (0, 'done')]
        reads = []
        with self._finished_job() as (poll, step):
            finished = ds.run_script

            def run(args, timeout, env=None, stdin=None):
                if 'project status' not in args[-1] or len(reads) >= len(answers):
                    return finished(args, timeout, env=env, stdin=stdin)
                rc, state = answers[len(reads)]
                reads.append(state)
                doc = {**json.loads(finished(args, timeout).stdout), 'state': state}
                return subprocess.CompletedProcess(args, rc, json.dumps(doc), 'no answer' if rc else '')

            start = ds._now_utc()
            with mock.patch.object(ds, 'run_script', side_effect=run):
                for sec, count in ((0, 1), (30, 1), (299, 1), (300, 2), (330, 2), (600, 3), (899, 3)):
                    if sec in (299, 330):  # the Board restarts: after a failed read, and after one with no answer
                        poll = ds.PendingProjects(dh.OUT).poll_once
                    self.assertTrue(poll(now=start + datetime.timedelta(seconds=sec)))
                    self.assertEqual(len(reads), count, f'reads at {sec} s')
                self.assertEqual(ds.host_record_state('shop', '/srv/shop')[0], 'missing')
                poll(now=start + datetime.timedelta(seconds=900))
                self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            self.assertEqual(ds.read_pending(), [])

    def test_failed_job_behind_a_slow_read_waits_five_minutes_from_its_own_read(self):
        # Bug: each job got the start of the whole round as its read time. With a slow job before it, a restarted Board
        # read the later job again too early.
        later = 'pa-20261231T010000Z-102-1'
        start = ds._now_utc()
        clock, reads = [0], []
        with self._finished_job():
            ds.enqueue_pending(later, 'buildbox')
            self.addCleanup(ds.remove_pending, later)

            def run(args, timeout, env=None, stdin=None):
                job = later if later in args[-1] else JOB
                reads.append((job, clock[0]))
                if job == JOB:
                    clock[0] += 25 if clock[0] == 0 else 1  # how long the first job takes to answer
                return subprocess.CompletedProcess(args, 0, json.dumps({'id': job, 'state': 'failed'}), '')

            with mock.patch.object(ds, 'run_script', side_effect=run), \
                    mock.patch.object(ds._projects_pending, '_now_utc', side_effect=lambda: start + datetime.timedelta(seconds=clock[0])):
                for sec, expected in ((0, [(JOB, 0), (later, 25)]), (301, [(JOB, 301)]), (325, [(later, 325)])):
                    clock[0] = sec
                    reads.clear()
                    self.assertTrue(ds.PendingProjects(dh.OUT).poll_once())  # a new one each time: the Board restarts
                    self.assertEqual(reads, expected, f'reads of the round at {sec} s')

    def test_failed_job_waits_five_minutes_from_the_start_of_its_read_not_of_the_work_before_it(self):
        # Bug: the read time was taken before the host lookup and the write that come before the read. When those were
        # slow, a restarted Board read the job again too early, also after a read with no answer.
        pending, start = ds._projects_pending, ds._now_utc()
        clock, slow, reads = [0], {}, []

        def slowed(name, real):
            def call(*args, **kw):
                clock[0] += slow.pop(name, 0)
                return real(*args, **kw)
            return call

        def run(args, timeout, env=None, stdin=None):
            reads.append(clock[0])
            rc = 255 if clock[0] == 304 else 0
            return subprocess.CompletedProcess(args, rc, json.dumps({'id': JOB, 'state': 'failed'}), 'no answer' if rc else '')

        with self._finished_job(), mock.patch.object(ds, 'run_script', side_effect=run), \
                mock.patch.object(pending, '_now_utc', side_effect=lambda: start + datetime.timedelta(seconds=clock[0])), \
                mock.patch.object(pending._control, 'conveyor_host', side_effect=slowed('lookup', pending._control.conveyor_host)), \
                mock.patch.object(pending, '_write_json_atomic', side_effect=slowed('write', pending._write_json_atomic)):
            for sec, late, expected in ((0, 'lookup', [2]), (301, '', []), (302, 'write', [304]), (603, '', []), (604, '', [604])):
                clock[0] = sec
                slow.update({late: 2})
                reads.clear()
                self.assertTrue(ds.PendingProjects(dh.OUT).poll_once())  # a new one each time: the Board restarts
                self.assertEqual(reads, expected, f'reads of the round at {sec} s')

    def test_add_it_to_the_board_registers_an_unqueued_job_once(self):
        # Bug: a finished job that no longer waited could get on the Board only by an edit of host.json. Also: a second
        # press added a second record, or ran the copy step again.
        def press():
            return dh.post('/api/projects/register', {'id': JOB}, self.jar)

        copies = self.enterContext(mock.patch.object(ds._projects_pending, '_copy_here', side_effect=ds._projects_pending._copy_here))
        with self._finished_job() as (_, step):
            ds.remove_pending(JOB)
            self.assertEqual(press().status, 200)
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            hosts = self._json(ds.host_path())
            self.assertEqual([r for r in hosts['records'] if r['repo'] == 'shop'], [{'repo': 'shop', 'main': '/srv/shop'}])
            self.assertEqual(press().status, 200)
            self._copy_ends()
            self.assertEqual((self._json(ds.host_path()), copies.call_count, ds.read_pending()), (hosts, 1, []))

    def test_add_it_to_the_board_again_starts_the_step_that_the_first_press_could_not_save(self):
        # Bug: the first press added the record and could not save its last step. The next press found the record, said
        # that all was well, and left the project with no copy.
        with self._finished_job() as (_, step):
            ds.remove_pending(JOB)
            lock = ds.PENDING_PROJECTS_FILE + '.lock'
            os.remove(lock)
            os.mkdir(lock)  # cannot be opened for writing, also by root
            try:
                r = dh.post('/api/projects/register', {'id': JOB}, self.jar)
            finally:
                os.rmdir(lock)
            self.assertEqual(r.status, 500, r.text)
            self.assertIn('its last step did not start', r.json()['error'])
            self.assertEqual(self._count('clone'), 0)
            self.assertEqual(dh.post('/api/projects/register', {'id': JOB}, self.jar).status, 200)
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            self.assertEqual(ds.read_pending(), [])

    def test_add_it_to_the_board_refuses_a_name_in_use_and_a_job_that_is_not_done(self):
        # Bug: a press took the name from another folder's project, left the refused job waiting, or added a project
        # whose setup had failed. Also: with the job's folder on the Board under another name, the page and the press
        # said that shop was added, and its links opened the other folder's project.
        taken = {'repo': 'shop', 'main': '/srv/old-shop'}
        with self._finished_job() as (_, _step):
            ds.remove_pending(JOB)
            for records, state, said in (
                ([taken], 'done', 'already has a different record named shop'),
                ([{'repo': 'web-shop', 'main': '/srv/shop'}, taken], 'done', 'already has a different record named shop'),
                ([{'repo': 'other', 'main': '/srv/other'}], 'failed', 'the setup of the project is not done: failed'),
            ):
                with self.subTest(records=records, state=state):
                    self.hosts.update(main=records[0]['main'], records=records)
                    self._write_hosts()
                    before = self._json(ds.host_path())
                    doc = {'id': JOB, 'name': 'shop', 'targetDir': '/srv/shop', 'state': state, 'steps': []}
                    with mock.patch.object(ds, 'run_script', return_value=subprocess.CompletedProcess([], 0, json.dumps(doc), '')):
                        r = dh.post('/api/projects/register', {'id': JOB}, self.jar)
                        job = dh.get(f'/api/projects/job?id={JOB}', self.jar).json()
                    self.assertFalse(job['registered'])
                    self.assertEqual(r.status, 409, r.text)
                    self.assertIn(said, r.json()['error'])
                    self.assertEqual((self._json(ds.host_path()), ds.read_pending()), (before, []))

    def test_wizard_uses_a_checkout_that_is_here(self):
        # Bug: a project with a checkout on this machine was cloned again, or its step never ended.
        self.assertEqual(self._start().status, 201)
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
        self.assertEqual(self._count('clone'), 1)

    def test_other_callers_never_copy(self):
        # Bug: sending a message to a Foreman must not clone a project.
        with self.assertRaisesRegex(ds.Refused, 'no verified local checkout'):
            ds._term_resolve_foreman_checkout('shop')
        self.assertEqual(self._count('clone'), 0)

    def test_message_to_a_foreman_does_not_say_that_one_cannot_start(self):
        # Bug: with no Git remote on the build host, a message got the wizard's text "a Foreman cannot start here".
        self.remote_answer = (2, '', "error: No such remote 'origin'")
        self.assertEqual(ds._connectors._default_tell_fn('shop', 'hello'),
                         (False, 'could not verify git remote identity for shop'))


if __name__ == '__main__':
    unittest.main()
