# SPDX-License-Identifier: Apache-2.0
"""The Add a project wizard's last step takes the engine for a copy, and turns the Conveyor plugin on for the Claude Code
that New terminal starts."""
import concurrent.futures
import contextlib
import json
import os
import shutil
import subprocess
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from remote_projects_helpers import JOB, PLUGIN, RemoteProjectsCase
from term_lane_helpers import init_main_repo


class RemoteProjectsPlugin(RemoteProjectsCase):
    def _try_again(self):
        self.assertEqual(dh.post('/api/projects/copy', {'id': JOB}, self.jar).status, 202)
        self._copy_ends()

    def _board_plugin_on(self):
        dh.write(os.path.join(self.board, '.claude', 'settings.local.json'), json.dumps({'enabledPlugins': {PLUGIN: True}}))

    def _settings(self, checkout):
        with open(os.path.join(checkout, '.claude', 'settings.local.json'), encoding='utf-8') as f:
            return json.load(f)

    def _one_machine(self, shop):
        """Make the Board's machine the build host too, with the wizard's job pending for its checkout shop."""
        ds.enqueue_pending(JOB, 'onebox')  # as the wizard's start does
        self.hosts = {'host': 'onebox', 'local': True, 'main': self.board, 'records': [{'repo': 'shop', 'main': shop}]}
        self._write_hosts()

    def _failed(self, step):
        """The reason of the wizard's last step, which failed."""
        registered, [(_, state, reason)] = step()
        self.assertEqual((registered, state), (True, 'failed'), reason)
        return reason

    def test_copy_is_done_only_with_the_plugin_on(self):
        # Bug: the wizard was done with no Conveyor plugin in the copy, so the first Foreman there was a plain session.
        self._plugin_records({'id': PLUGIN, 'projectPath': self.board})
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            reason = self._failed(step)
            self.assertIn(f"the Board's own project {self.board} has no Conveyor plugin on either. "
                          f'Run /plugin install {PLUGIN}', reason)
            self.assertNotIn('A new check', reason, 'one fault is told twice')
            self._board_plugin_on()
            self._try_again()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            self.assertEqual(self._settings(self.dest), {'enabledPlugins': {PLUGIN: True}})
            self.assertEqual(self._start().status, 201)
        # A Board that no service runs gives its project to the start's own check.
        self.assertIn(f'CONVEYOR_BOARD_MAIN={self.board} ', self.sessions[0]['command'])

    def test_copy_is_done_only_with_the_engine(self):
        # Bug: the copy had no engine, so the hooks of the first Codex, OpenCode or Antigravity Foreman there did nothing.
        source = os.path.join(os.path.dirname(self.parent), 'source')
        dh.write(os.path.join(source, '.conveyor', 'project.json'), '{"plugin": {"follow": "main"}}')
        for args in (['commit', '-qam', 'follow'], ['push', '-q', self.origin, 'main']):
            subprocess.run(['git', '-C', source, *args], check=True)
        # stub: `conveyor.sh take wait`, whose real run installbootstrap.test.sh has (foremanengine).
        engine, commit = os.path.join(os.path.dirname(self.parent), 'conveyor.sh'), 'c' * 40
        # New terminal's data folder is not the Board service's. Bug: the engine was taken into the service's own.
        data = self.term_env['XDG_DATA_HOME'] = os.path.join(os.path.dirname(self.parent), 'terminal-data')
        installed = os.path.join(data, 'conveyor', 'versions', commit, 'conveyor', 'conveyor.sh')
        dh.write(engine, 'echo "the plugin\'s main could not be read" >&2\nexit 1\n')
        with mock.patch('pylib.foremanclone.ENGINE_SH', engine), self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            # The step's own later check must not turn the failed take into a done copy.
            self.assertIn("the plugin's main could not be read", self._failed(step))
            versions = '$XDG_DATA_HOME/conveyor/versions'
            dh.write(engine, f'[ "$*:$CONVEYOR_SETUP_NO_RENEW" = "take wait:1" ] || exit 1\n'
                             f'mkdir -p "{versions}/{commit}/conveyor" && : > "{versions}/{commit}/conveyor/conveyor.sh"\n'
                             f'echo \'{{"commit": "{commit}"}}\' > "$CONVEYOR_MAIN/.git/conveyor-engine.json"\n')
            self._try_again()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            self.assertEqual(self._json(os.path.join(self.dest, '.git', 'conveyor-engine.json')), {'commit': commit})
            self.assertTrue(os.path.isfile(installed))

    def test_plugin_is_checked_in_the_account_of_the_login_profile(self):
        # Bug: the terminal service's Claude account had the plugin and the wizard was done, but New terminal starts the
        # Foreman in a login shell, whose profile names an account without it. That start was refused.
        home = os.path.dirname(self._claude_home({}))
        profile, records = os.path.join(home, '.bash_profile'), os.path.join(home, 'profile', 'records.json')
        self.term_env = {'CLAUDE_CONFIG_DIR': os.path.join(home, 'service')}
        dh.write(records, '[]')
        dh.write(profile, 'echo welcome\nexport CLAUDE_CONFIG_DIR="$HOME/profile"\n')
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.assertIn('the Conveyor plugin is not on in', self._failed(step))
            dh.write(records, json.dumps([{'id': PLUGIN}]))
            self._try_again()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            # A later check reads the same account.
            dh.write(records, '[]')
            self.assertIn('the Conveyor plugin is not on in', self._failed(step))
            dh.write(profile, 'echo "no network drive" >&2\nexit 3\n')
            self.assertIn("Could not read the login shell's Claude account: no network drive", self._failed(step))
            self.term_fault = 'conveyor-term: refusing symlink socket: /run/tmux.sock\n'
            self.assertIn("Could not read the terminal service's Claude account: conveyor-term: refusing", self._failed(step))

    def test_login_profile_is_read_in_the_checkout(self):
        # Bug: the profile was read in the Board's own folder. One that chooses the account by the folder gave that
        # folder's account, so the wizard was done, and New terminal, which starts in the checkout, refused the Foreman.
        home = os.path.dirname(self._claude_home({}))
        records, trust = (os.path.join(home, 'profile', name) for name in ('records.json', '.claude.json'))
        dh.write(records, '[]')
        dh.write(os.path.join(home, '.bash_profile'),
                 f'case "$PWD" in */{os.path.basename(self.dest)}) export CLAUDE_CONFIG_DIR="$HOME/profile" ;; esac\n')
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.assertIn('the Conveyor plugin is not on in', self._failed(step))
            with open(trust, encoding='utf-8') as f:  # the copy is trusted in that account too
                self.assertTrue(json.load(f)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])
            dh.write(records, json.dumps([{'id': PLUGIN}]))
            self._try_again()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))

    def test_login_greeting_with_no_newline_hides_no_account(self):
        # Bug: a greeting with no newline joined the line of the account's environment. The wizard failed with the
        # plugin on, and the copy was not trusted in that account.
        home = os.path.dirname(self._claude_home({}))
        records, trust = (os.path.join(home, 'profile', name) for name in ('records.json', '.claude.json'))
        dh.write(records, json.dumps([{'id': PLUGIN}]))
        dh.write(os.path.join(home, '.bash_profile'), 'printf \'Welcome \'\nexport CLAUDE_CONFIG_DIR="$HOME/profile"\n')
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
            self.assertTrue(self._json(trust)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])

    def test_board_on_the_build_host_turns_the_plugin_on(self):
        # Bug: with one machine the wizard was done with the plugin off. It has no copy to show: that can never run.
        shop = init_main_repo(os.path.join(self.parent, 'shop-here'))
        self._plugin_records({'id': PLUGIN, 'projectPath': self.board})
        with self._finished_job(shop) as (poll, step):
            self._one_machine(shop)
            self.assertEqual(step(), (True, [('board-plugin', 'running', None)]))
            poll()
            self._copy_ends()
            self.assertIn(f"the Board's own project {self.board} has no Conveyor plugin", self._failed(step))
            self._board_plugin_on()
            self._try_again()
            self.assertEqual(step(), (True, [('board-plugin', 'done', None)]))
            self.assertEqual(ds.read_pending(), [])
            self.assertEqual(self._settings(shop), {'enabledPlugins': {PLUGIN: True}})
            # Bug: the wizard wrote in the checkout behind a link and was done, and New terminal refuses the link.
            other = os.path.join(self.parent, 'other')
            os.rename(shop, other)
            os.remove(os.path.join(other, '.claude', 'settings.local.json'))
            os.symlink(other, shop)
            self._try_again()
            self.assertIn('verified local checkout for shop is missing', self._failed(step))
            self.assertFalse(os.path.exists(os.path.join(other, '.claude', 'settings.local.json')))
        self.assertEqual(self._count('clone'), 0)

    @contextlib.contextmanager
    def _unqueued_job_whose_plugin_cannot_be_turned_on(self):
        """A finished job that is not on the Board and does not wait, for a checkout whose git tracks the settings file
        that the last step must write. Yields (press, step, copies): press() is Add it to the Board, copies counts the
        runs of the last step."""
        shop = os.path.join(self.parent, 'shop-here')
        dh.write(os.path.join(shop, '.claude', 'settings.local.json'), '{}')
        init_main_repo(shop)  # commits the settings file
        self._plugin_records({'id': PLUGIN, 'projectPath': self.board})
        self._board_plugin_on()
        pending = ds._projects_pending
        with mock.patch.object(pending, '_copy_here', side_effect=pending._copy_here) as copies, \
                self._finished_job(shop) as (_, step):
            self._one_machine(shop)
            self.hosts['records'] = [{'repo': 'board', 'main': self.board}]
            self._write_hosts()
            ds.remove_pending(JOB)
            yield lambda: dh.post('/api/projects/register', {'id': JOB}, self.jar), step, copies

    def test_second_add_it_to_the_board_does_not_repeat_a_failed_last_step(self):
        # Bug: a press in a second tab replaced the pending entry and ran the failed last step again.
        with self._unqueued_job_whose_plugin_cannot_be_turned_on() as (press, step, copies):
            self.assertEqual(press().status, 200)
            self._copy_ends()
            self.assertIn('git tracks it', self._failed(step))
            entries = ds.read_pending()
            self.assertEqual([e['job'] for e in entries], [JOB])
            self.assertEqual(press().status, 200)
            self._copy_ends()
            self.assertEqual((copies.call_count, ds.read_pending()), (1, entries))
            self.assertIn('git tracks it', self._failed(step))
            self._try_again()
            self.assertEqual(copies.call_count, 2, 'Try again must still repeat it')

    def test_add_it_to_the_board_in_two_tabs_at_once_runs_the_last_step_once(self):
        # Bug: a press that came after the other one added the record, but before it saved the last step, took that step
        # for one that could not be saved. Each press then ran it.
        pending = ds._projects_pending
        added, second_waits_or_ended, go_on = threading.Event(), threading.Event(), threading.Event()
        lock, enqueue = pending._REGISTER_LOCK, pending.enqueue_pending

        class Watched:
            """The real lock, which tells when a press has to wait for it."""
            def __enter__(self):
                if not lock.acquire(blocking=False):
                    second_waits_or_ended.set()
                    lock.acquire()

            def __exit__(self, *_exc):
                lock.release()

        def held(*args, **kw):
            if not added.is_set():
                added.set()
                go_on.wait(timeout=30)
            return enqueue(*args, **kw)

        with self._unqueued_job_whose_plugin_cannot_be_turned_on() as (press, _, copies), \
                mock.patch.object(pending, '_REGISTER_LOCK', Watched()), \
                mock.patch.object(pending, 'enqueue_pending', side_effect=held), \
                concurrent.futures.ThreadPoolExecutor(2) as pool:
            try:
                first = pool.submit(press)
                self.assertTrue(added.wait(timeout=30))
                second = pool.submit(press)
                second.add_done_callback(lambda _: second_waits_or_ended.set())
                self.assertTrue(second_waits_or_ended.wait(timeout=30))
                self._copy_ends()
            finally:
                go_on.set()
            self.assertEqual([first.result(timeout=30).status, second.result(timeout=30).status], [200, 200])
            self._copy_ends()
            self.assertEqual(copies.call_count, 1)

    def test_wizard_starts_no_session_in_a_checkout_that_is_not_trusted(self):
        # Bug: the wizard made the plugin's first record with `claude -p --init-only`. Print mode trusts the folder, so
        # the repository's Setup hook ran as the Board's user where managed settings keep the hooks on.
        shop, managed = os.path.join(self.parent, 'shop-here'), os.path.join(self.parent, 'managed')
        hook = {'hooks': [{'type': 'command', 'command': 'touch hook-ran'}]}
        dh.write(os.path.join(shop, '.claude', 'settings.json'), json.dumps({'hooks': {'Setup': [hook]}}))
        init_main_repo(shop)  # commits the hook
        dh.write(os.path.join(managed, 'managed-settings.json'), '{"disableAllHooks": false}')
        self._plugin_records({'id': PLUGIN, 'projectPath': self.board})
        self._board_plugin_on()
        # A configuration profile of the Mac that runs this test would outrank that file.
        with mock.patch.multiple('pylib.claudeplugin', MANAGED=managed, PROFILES=()), self._finished_job(shop) as (poll, step):
            self._one_machine(shop)
            poll()
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-plugin', 'done', None)]))
        self.assertEqual(self._settings(shop), {'enabledPlugins': {PLUGIN: True}})
        with open(os.path.join(self.bin, 'calls'), encoding='utf-8') as f:
            calls = [json.loads(line) for line in f]
        self.assertIn(os.path.realpath(shop), [folder for folder, _ in calls])
        # The list runs no hook. Any other command can start a session.
        self.assertEqual([args for _, args in calls if args != ['plugin', 'list', '--json']], [])

    def test_copy_fails_with_no_claude_code(self):
        # Bug: with no Claude Code on the Board's machine the copy was shown as done, with the plugin off.
        os.remove(os.path.join(self.bin, 'claude'))
        tools = os.path.join(os.path.dirname(self.bin), 'tools')  # the PATH without a claude of the host
        os.mkdir(tools)
        for tool in ('bash', 'dirname', 'env', 'git', 'grep', 'jq', 'mkdir', 'python3', 'sh', 'tail', 'uname', 'hostname', 'sed'):
            if shutil.which(tool):
                os.symlink(shutil.which(tool), os.path.join(tools, tool))
        with mock.patch.dict(os.environ, {'PATH': tools}), self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.assertIn('Claude Code (claude) is not installed on this machine', self._failed(step))


if __name__ == '__main__':
    unittest.main()
