# SPDX-License-Identifier: Apache-2.0
"""Remote session listing cache and backoff tests for term_host_list_sessions() and GET /api/terms."""
import json
import os
import queue
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from fixture_dir import fixture_dir

TARGET = 'ops@buildbox.example.com'
OLD_SOCK = '/run/user/1000/conveyor-term/tmux.sock'
NEW_SOCK = '/run/user/1000/conveyor-term-new/tmux.sock'


def _row(sid='ct-0123456789ab', sock=OLD_SOCK, dead=0, exit_status=''):
    return f'{sid}\t1700000000\t0\tshell-host\tapi\tmax\tapi (buildbox shell)\t\t{sock}\t{dead}\t{exit_status}\n'


class RemoteHostListCacheBackoff(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        remote_cwd = os.path.join(dh.M, 'remote-api')
        os.makedirs(remote_cwd)
        data = {'host': 'buildbox', 'ssh': TARGET, 'main': remote_cwd, 'records': [{'repo': 'api', 'main': remote_cwd}]}
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(data))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, self.jar = dh.login()
        self.assertEqual(dh.call('POST', '/api/terms/unlock', {}, dh.page(), self.jar, self.jar).status, 200)

    def _fake_ssh(self, rc=0, stdout='', stderr='', *, cold_sock='', log_path=None):
        import sys
        log_path = log_path or os.path.join(dh.M, 'ssh-calls.log')
        ssh = os.path.join(dh.BIN, 'ssh')
        spec = json.dumps({'rc': rc, 'stdout': stdout, 'stderr': stderr, 'cold_sock': cold_sock, 'log': log_path})
        dh.write(ssh, f"""#!{sys.executable}
import json, re, sys
spec = json.loads({spec!r})
cmd = sys.argv[-1]
with open(spec['log'], 'a', encoding='utf-8') as f:
    f.write(json.dumps(cmd) + '\\n')
if spec['rc'] != 0:
    sys.stdout.write(spec['stdout'])
    sys.stderr.write(spec['stderr'])
    sys.exit(spec['rc'])
m = re.search(r'display-message -p ([0-9a-f]{{32}})', cmd)
if not m:
    sys.stdout.write(spec['stdout'])
    sys.exit(0)
mk = m.group(1)
prefix = (spec['cold_sock'] + '\\n') if spec['cold_sock'] else ''
sys.stdout.write(f"{{prefix}}{{spec['stdout']}}{{mk}}\\n\\n{{mk}}end\\n")
sys.stdout.flush()
sys.stdin.read()
""", mode=0o755)
        return log_path

    def _ssh_calls(self, log_path):
        if not os.path.exists(log_path):
            return []
        with open(log_path, 'r', encoding='utf-8') as f:
            return [json.loads(line) for line in f if line.strip()]

    def test_remote_list_sessions_cold_probe_caches_and_reuses_socket(self):
        # Bug (#3780 D3): term_host_list_sessions() made two uncached SSH calls per GET /api/terms instead of
        # combining probe+list when cold and reusing _TERM_HOST_SOCK_CACHE when warm.
        row = _row()
        now = [100.0]
        log = os.path.join(dh.M, 'cold-warm.log')
        with mock.patch('time.monotonic', side_effect=lambda: now[0]):
            self._fake_ssh(0, row, cold_sock=OLD_SOCK, log_path=log)
            r_cold = dh.get('/api/terms', self.jar)
            self.assertEqual(r_cold.status, 200)
            self.assertEqual([s['id'] for s in r_cold.json()['sessions']], ['host-ct-0123456789ab'])
            calls = self._ssh_calls(log)
            self.assertEqual(len(calls), 1)
            self.assertIn('CONVEYOR_TERM_SOCKET', calls[0])
            self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get(TARGET), OLD_SOCK)

            open(log, 'w', encoding='utf-8').close()
            self._fake_ssh(0, row, log_path=log)
            self.assertEqual([s['id'] for s in dh.get('/api/terms', self.jar).json()['sessions']],
                             ['host-ct-0123456789ab'])
            calls = self._ssh_calls(log)
            self.assertEqual(len(calls), 1)
            self.assertNotIn('CONVEYOR_TERM_SOCKET', calls[0])
            self.assertIn(OLD_SOCK, calls[0])

            # Cold rc=1 with 'no sessions' still caches the discovered socket and clears backoff.
            ds._TERM_HOST_SOCK_CACHE.pop(TARGET, None)
            ds._TERM_HOST_PROBE_BACKOFF[TARGET] = (2, now[0] - 1.0, None)
            open(log, 'w', encoding='utf-8').close()
            self._fake_ssh(1, f'{NEW_SOCK}\n', 'no sessions\n', log_path=log)
            self.assertEqual(dh.get('/api/terms', self.jar).json()['sessions'], [])
            self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get(TARGET), NEW_SOCK)
            self.assertNotIn(TARGET, ds._TERM_HOST_PROBE_BACKOFF)

    def test_a_fresh_state_poll_gets_no_rows_from_the_cache(self):
        # Bug: a poll sent after a new turn was answered from the cache with rows from before it, so /terminal took the old
        # finish as proof that the turn was over. The clock stands still: no time has to go by for a row to be old.
        with mock.patch.object(ds, '_STATE_CACHE', {}), \
                mock.patch.object(ds, 'term_host_status_sessions', return_value=([], None)), \
                mock.patch.object(ds._term_state, '_term_batch_state', side_effect=lambda *_args: ([], {})) as read, \
                mock.patch.object(ds._term_state, 'time', wraps=time) as clock:
            clock.monotonic.side_effect = lambda: 100.0
            for query, reads in (('', 1), ('', 0), ('&fresh=1', 1), ('', 0)):
                with self.subTest(query=query, reads=reads):
                    read.reset_mock()
                    self.assertEqual(dh.get('/api/terms?state=1' + query, self.jar).status, 200)
                    self.assertEqual(read.call_count, reads)
            # Bug: a wrong value that counts as none gives the rows from before the report again.
            for query in ('&fresh=', '&fresh=0', '&fresh=1&fresh=1'):
                with self.subTest(query=query):
                    self.assertEqual(dh.get('/api/terms?state=1' + query, self.jar).status, 400)

    def test_both_session_reads_give_the_hosts_time(self):
        # Bug (#4733): /terminal stamped a wait it saw itself by the browser's clock, as no answer gave it the host's.
        local = fixture_dir(self.addCleanup, 'local.', 24)
        with mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=local), mock.patch.object(ds, '_STATE_CACHE', {}), \
                mock.patch.object(ds, 'term_host_status_sessions', return_value=([], None)):
            for path in ('/api/terms', '/api/terms?state=1'):
                before = int(time.time() * 1000)
                reply = dh.get(path, self.jar)
                self.assertTrue(before <= int(reply.headers['X-Host-Time']) <= time.time() * 1000, path)

    def _real_host_tmux(self, **options):
        """A tmux with one session and these @conveyor_ options, reached by an ssh that runs the command here. Gives its socket."""
        sock = os.path.join(fixture_dir(self.addCleanup, 'clk.', 24), 'tmux.sock')
        dh.write(os.path.join(dh.BIN, 'ssh'), '#!/bin/sh\nfor cmd; do :; done\nexec sh -c "$cmd"\n', mode=0o755)
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        args = ['tmux', '-S', sock, '-f', '/dev/null', 'new-session', '-d', '-s', 'busy', 'cat']
        for name, value in options.items():
            args += [';', 'set-option', '-t', '=busy:', f'@conveyor_{name}', str(value)]
        subprocess.run(args, env=env, check=True)
        self.addCleanup(subprocess.run, ['tmux', '-S', sock, 'kill-server'], env=env, capture_output=True, check=False)
        return sock

    @unittest.skipUnless(shutil.which('tmux'), 'tmux not installed')
    def test_a_build_hosts_finished_turn_becomes_idle_by_the_build_hosts_clock(self):
        # Bug (#4762): the age came from the clock of this machine, so a build host whose clock is 10 minutes ahead said
        # "Finished turn" for 11 minutes, or until a later read after a Board restart, and Chat showed 0 seconds since the
        # end. A real tmux answers here: its own clock is what each first read must use.
        real_time = time.time
        ended = int(real_time()) - 120
        sock = self._real_host_tmux(agent_state='done', agent_at=ended, agent_done_at=ended)
        with mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=fixture_dir(self.addCleanup, 'local.', 24)), \
                mock.patch.object(ds, '_STATE_CACHE', {}), \
                mock.patch.dict(ds._TERM_HOST_SOCK_CACHE, {TARGET: sock}), \
                mock.patch.dict(ds._term_host._TERM_HOST_CLOCK_AHEAD, clear=True), \
                mock.patch.object(ds._term_state._core, 'time', wraps=time) as core_clock, \
                mock.patch.object(ds._term_state, 'time', wraps=time) as clock:
            core_clock.time.side_effect = clock.time.side_effect = lambda: real_time() - 600
            for path in ('/api/terms', '/api/terms?state=1'):  # The state poll is what fills _TERM_HOST_CLOCK_AHEAD.
                row, = dh.get(path, self.jar).json()['sessions']
                self.assertEqual((row['agentState'], row['agentDoneAt']), ('idle', ds.stamp(ended)), path)
                self.assertAlmostEqual(ds.stamp_time(row['agentDoneSince']), ended - 600, delta=5, msg=path)

    @unittest.skipUnless(shutil.which('tmux'), 'tmux not installed')
    def test_both_session_reads_give_a_build_hosts_wait_by_the_boards_clock(self):
        # Bug (#4733): a hook wait had only the stamp of its build host, whose clock can be ahead, so an earlier wait there
        # was the newest of a group. A real tmux answers here: its own clock is what the poll must read.
        began = int(time.time())
        sock = self._real_host_tmux(agent_state='waiting', agent_detail='question', agent_at=began)
        real_time = time.time
        with mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=fixture_dir(self.addCleanup, 'local.', 24)), \
                mock.patch.object(ds, '_STATE_CACHE', {}), \
                mock.patch.dict(ds._TERM_HOST_SOCK_CACHE, {TARGET: sock}), \
                mock.patch.dict(ds._term_host._TERM_HOST_CLOCK_AHEAD, clear=True), \
                mock.patch.object(ds._term_state, 'time', wraps=time) as clock:
            clock.time.side_effect = lambda: real_time() - 30  # The build host is 30 seconds ahead.
            for path in ('/api/terms?state=1', '/api/terms'):
                row, = dh.get(path, self.jar).json()['sessions']
                self.assertEqual((row['agentState'], row['agentUpdatedAt']), ('waiting', ds.stamp(began)), path)
                # Both clocks are read in whole seconds, so the time can be one second off.
                self.assertAlmostEqual(ds.stamp_time(row['waitingSince']), began - 30, delta=1, msg=path)

            # Bug: a second reading that tmux does not answer. Without the first one, only the second gives the time.
            read = ds._term_state._term_read_lists

            def no_first_clock(proc, marker, deadline):
                data, complete = read(proc, marker, deadline)
                return (data[:data.rstrip('\n').rfind('\n') + 1] + '-\n' if proc.args[0] == 'ssh' else data), complete

            ds._STATE_CACHE.clear()
            with mock.patch.object(ds._term_state, '_term_read_lists', no_first_clock):
                row, = dh.get('/api/terms?state=1', self.jar).json()['sessions']
            self.assertAlmostEqual(ds.stamp_time(row['waitingSince']), began - 30, delta=1)

    def _wait_since(self, stamped, polls, key='waitingSince'):
        """The key of the wait, in seconds after 12:00:00 or None, after each poll: (sent, build host's clock, received, its clock
        again, received again). A second clock of None never comes. The one wait is stamped by the build host's clock."""
        noon = 1798718400
        dh.write(os.path.join(dh.BIN, 'ssh'), '#!/bin/sh\nexec cat >/dev/null\n', mode=0o755)
        read = ds._term_state._term_read_lists
        row = _row().rstrip('\n') + f'\t\twaiting\tquestion\t{noon + stamped}\tclaude\t{noon}\t80\t24\t\t\t\t\t\n'
        since = []
        with mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=fixture_dir(self.addCleanup, 'local.', 24)), \
                mock.patch.object(ds, '_STATE_CACHE', {}) as cache, \
                mock.patch.dict(ds._TERM_HOST_SOCK_CACHE, {TARGET: OLD_SOCK}), \
                mock.patch.dict(ds._term_host._TERM_HOST_CLOCK_AHEAD, clear=True), \
                mock.patch.object(ds._term_state._ssh, 'ssh_mux_clear'), \
                mock.patch.object(ds._term_state, 'time', wraps=time) as clock, \
                mock.patch.object(ds._term_host, 'time', clock):
            for sent, *first, again, received_again in polls:
                def reply(proc, marker, deadline, first=first, again=again, received_again=received_again):
                    if proc.args[0] != 'ssh':
                        return read(proc, marker, deadline)
                    end = marker.decode()[:-4]
                    communicate = proc.communicate

                    def second_reply(commands, timeout):
                        communicate(commands, timeout=timeout)
                        clock.time.return_value = noon + received_again
                        if again is None:
                            raise subprocess.TimeoutExpired(proc.args, timeout)
                        return f'{noon + again}\n{end}\n'.encode(), None

                    proc.communicate = second_reply
                    clock.time.return_value = noon + first[1]
                    return f'{row}{end}\n{noon + first[0]}\n', True

                clock.time.return_value = noon + sent
                cache.clear()
                with mock.patch.object(ds._term_state, '_term_read_lists', reply):
                    wait, = dh.get('/api/terms?state=1', self.jar).json()['sessions']
                since.append(ds.stamp_time(wait[key]) - noon if key in wait else None)
        return since

    def test_a_slow_reply_does_not_make_a_build_hosts_wait_look_later(self):
        # Bug (#4733): the reply's delay was taken off the offset of the build host's clock (30 seconds here), so its wait
        # from second 10 got second 12, that of a later local wait, and was named the newest.
        self.assertEqual(self._wait_since(40, [(13.7, 43, 15.3, 45, 15.4)]), [10])

    def test_a_slow_request_does_not_make_a_build_hosts_wait_look_earlier(self):
        # Bug: half of the request's delay went into the offset (-30 seconds here), so a wait from second 12 got second 11,
        # that of an earlier local wait, which was then named the newest.
        self.assertEqual(self._wait_since(-18, [(10.2, -18, 12.05, -18, 12.15)]), [12])

    def test_an_offset_from_before_a_clock_change_is_not_used(self):
        # Bug: the first poll's offset (28 seconds) was kept, as the slow second poll allows it too; the clock had moved on
        # to 30 seconds ahead, so the wait from second 10 got second 12.
        self.assertEqual(self._wait_since(40, [(5.45, 33, 5.55, 33, 5.65), (13.7, 43, 15.3, 45, 15.4)])[1], 10)

    def test_a_wait_has_no_time_when_only_a_slow_reading_came(self):
        # Bug: a guess from one slow reading, over a second off, could put the wait before or after a local one wrongly.
        self.assertEqual(self._wait_since(40, [(13.7, 43, 15.3, None, 15.7)]), [None])

    def test_a_wait_with_no_time_says_by_when_it_had_begun(self):
        # Bug: the Board could not tell that an alert after a slow reading (it ended at 12.2) is newer than the wait in it.
        # A wait with a known time has no such bound, which would hide the order of the two.
        polls = [(10.2, -18, 12.05, None, 12.2), (20.2, -10, 20.3, -10, 20.4)]
        self.assertEqual(self._wait_since(-18, polls, key='waitingBy'), [13, None])

    def test_remote_state_empty_tmux_has_no_host_error_but_refused_ssh_does(self):
        # tmux 3.6 lists no sessions, then list-panes fails on the running, empty server.
        ssh = os.path.join(dh.BIN, 'ssh')
        dh.write(ssh, f"""#!/bin/sh
case "$*" in
  *list-sessions*'list-panes -a'*)
    echo '{NEW_SOCK}'
    echo 'no current target' >&2
    exit 1 ;;
  *) exit 2 ;;
esac
""", mode=0o755)
        ds._TERM_HOST_PROBE_BACKOFF[TARGET] = (2, 0, None)
        local = fixture_dir(self.addCleanup, 'local.', 24)
        with mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=local), \
                mock.patch.object(ds, '_STATE_CACHE', {}) as cache:
            state = dh.get('/api/terms?state=1', self.jar).json()
            self.assertEqual(state['sessions'], [])
            self.assertIsNone(state.get('hostError'))
            self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get(TARGET), NEW_SOCK)
            self.assertNotIn(TARGET, ds._TERM_HOST_PROBE_BACKOFF)

            cache.clear()
            dh.write(ssh, "#!/bin/sh\necho 'ssh: Connection refused' >&2\nexit 255\n", mode=0o755)
            # Batch SSH bypasses run_script. A dead master must not stall successive activity polls.
            clears = queue.Queue()
            with mock.patch.object(ds, 'ssh_mux_clear', side_effect=lambda argv, probe: clears.put((argv, probe))):
                _, error = ds.term_host_status_sessions(deadline=0, observations={})
                self.assertIn('timed out', error)
                timed, probe = clears.get(timeout=2)
                self.assertTrue(probe, 'a slow command alone must not evict a healthy master')
                self.assertIn('SSH', dh.get('/api/terms?state=1', self.jar).json()['hostError'])
                failed, probe = clears.get(timeout=2)
                self.assertFalse(probe, 'exit 255 must clear the failed master')
                for argv in (timed, failed):
                    self.assertEqual(argv[-2], TARGET)
                    self.assertEqual(ds._ssh_control_path(argv), f'{ds.ssh_mux_dir(terminal_poll=True)}/%C')

    def test_remote_list_sessions_backs_off_and_preserves_host_error(self):
        # Bug (#3780 D3): unreachable build hosts blocked every GET /api/terms poll/focus event with no backoff,
        # and silent backoff returns would drop hostError from the Board banner.
        row = _row()
        now = [100.0]
        log = os.path.join(dh.M, 'backoff.log')
        ds._TERM_HOST_SOCK_CACHE[TARGET] = OLD_SOCK
        with mock.patch('time.monotonic', side_effect=lambda: now[0]):
            # Exit 255 -> 5s backoff.
            self._fake_ssh(255, '', 'ssh: connect to host failed', log_path=log)
            r_err = dh.get('/api/terms', self.jar)
            self.assertEqual(r_err.status, 200)
            self.assertIn('SSH', r_err.json().get('hostError', ''))
            self.assertEqual(len(self._ssh_calls(log)), 1)
            self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get(TARGET), OLD_SOCK)
            now[0] += 4.5
            r_hold = dh.get('/api/terms', self.jar)
            self.assertEqual(len(self._ssh_calls(log)), 1, 'expected 5.0s backoff for SSH 255')
            self.assertIn('SSH', r_hold.json().get('hostError', ''))
            now[0] += 0.6

            # Timeout -> 10s backoff.
            open(log, 'w', encoding='utf-8').close()
            with mock.patch.object(ds._term_state, '_term_batch_state',
                                   side_effect=subprocess.TimeoutExpired(['ssh'], 2)) as batch:
                r_to = dh.get('/api/terms', self.jar)
                self.assertEqual(r_to.status, 200)
                self.assertIn('timed out', r_to.json().get('hostError', ''))
                self.assertEqual(batch.call_count, 1)
                now[0] += 9.5
                r_hold = dh.get('/api/terms', self.jar)
                self.assertEqual(batch.call_count, 1, 'expected 10.0s backoff for timeout')
                self.assertIn('timed out', r_hold.json().get('hostError', ''))
                now[0] += 0.6

            # Explicit remote_sock / require_service=True bypasses active backoff and recovery resets backoff to 5s.
            open(log, 'w', encoding='utf-8').close()
            self._fake_ssh(255, '', 'ssh: connect to host failed', log_path=log)
            self.assertIn('SSH', dh.get('/api/terms', self.jar).json().get('hostError', ''))
            with mock.patch.object(ds, '_term_run_isolated_ssh',
                                   return_value=subprocess.CompletedProcess([], 0, row, '')) as run_ssh:
                self.assertEqual(len(ds.term_host_list_sessions(TARGET, 'buildbox', OLD_SOCK, require_service=True)), 1)
                self.assertEqual(run_ssh.call_count, 1)
            self.assertNotIn(TARGET, ds._TERM_HOST_PROBE_BACKOFF)

            open(log, 'w', encoding='utf-8').close()
            self._fake_ssh(255, '', 'ssh: connect to host failed', log_path=log)
            self.assertIn('SSH', dh.get('/api/terms', self.jar).json().get('hostError', ''))
            now[0] += 4.5
            self.assertIn('SSH', dh.get('/api/terms', self.jar).json().get('hostError', ''))
            self.assertEqual(len(self._ssh_calls(log)), 1)
            now[0] += 0.6
            dh.get('/api/terms', self.jar)
            self.assertEqual(len(self._ssh_calls(log)), 2, 'recovery should have reset backoff to base 5s')

    def test_remote_list_sessions_invalidates_socket_on_absent_errors(self):
        # Bug (#3780 D3): socket-absent errors left a stale remote_sock cached or wiped backoff.
        now = [100.0]
        log = os.path.join(dh.M, 'absent.log')
        ds._TERM_HOST_SOCK_CACHE[TARGET] = OLD_SOCK
        with mock.patch('time.monotonic', side_effect=lambda: now[0]):
            self._fake_ssh(1, '', f'error connecting to {OLD_SOCK}', log_path=log)
            r_abs = dh.get('/api/terms', self.jar)
            self.assertEqual((r_abs.json().get('sessions'), r_abs.json().get('hostError')), ([], None))
            self.assertNotIn(TARGET, ds._TERM_HOST_SOCK_CACHE)
            now[0] += 4.5
            self.assertIsNone(dh.get('/api/terms', self.jar).json().get('hostError'))
            self.assertEqual(len(self._ssh_calls(log)), 1)

            now[0] += 0.6
            open(log, 'w', encoding='utf-8').close()
            self._fake_ssh(1, '', f'error connecting to {NEW_SOCK}', log_path=log)
            r_panes = dh.get('/api/terms', self.jar)
            self.assertEqual((r_panes.json().get('sessions'), r_panes.json().get('hostError')), ([], None))
            self.assertNotIn(TARGET, ds._TERM_HOST_SOCK_CACHE)
            self.assertIn(TARGET, ds._TERM_HOST_PROBE_BACKOFF)
            self.assertEqual(len(self._ssh_calls(log)), 1)
            # The second failure in a row makes the backoff 10s.
            now[0] += 9.5
            self.assertEqual(dh.get('/api/terms', self.jar).json()['sessions'], [])
            self.assertEqual(len(self._ssh_calls(log)), 1, 'a second absent error must give a 10s backoff')

            now[0] += 0.6
            open(log, 'w', encoding='utf-8').close()
            self._fake_ssh(0, '', cold_sock=NEW_SOCK, log_path=log)
            self.assertEqual(dh.get('/api/terms', self.jar).json()['sessions'], [])
            self.assertIn('CONVEYOR_TERM_SOCKET', self._ssh_calls(log)[0])
            self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get(TARGET), NEW_SOCK)

    def test_remote_pane_dead_backoff_preserves_host_error_and_ignores_not_found(self):
        # Bug (E1): pane_dead probe wrote error=None into shared _TERM_HOST_PROBE_BACKOFF, so GET /api/terms
        # dropped remote tabs with hostError=None on SSH failures and on per-session not-found/parse failures.
        remote_sid = 'host-ct-0123456789ab'
        row = _row()
        now = [100.0]
        ds._TERM_HOST_SOCK_CACHE[TARGET] = OLD_SOCK
        with mock.patch('time.monotonic', side_effect=lambda: now[0]), \
                mock.patch.object(ds, '_term_run_isolated_ssh') as run_ssh:
            # Host-level probe failures (SSH 255, Refused timeout, generic rc=1) keep hostError during backoff.
            for outcome, wait_s, want_err in (
                (subprocess.CompletedProcess([], 255, '', 'ssh: connect to host failed'), 5.0, 'SSH'),
                (ds._term_refuse('remote conveyor-term pane_dead probe timed out', 504, 'service-unavailable'),
                 10.0, 'timed out'),
                (subprocess.CompletedProcess([], 1, '', 'unexpected tmux error'), 20.0, 'could not probe'),
            ):
                run_ssh.reset_mock()
                run_ssh.side_effect = outcome if isinstance(outcome, Exception) else None
                run_ssh.return_value = None if isinstance(outcome, Exception) else outcome
                self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
                self.assertEqual(run_ssh.call_count, 1)
                now[0] += wait_s - 0.5
                r_poll = dh.get('/api/terms', self.jar)
                self.assertEqual(r_poll.status, 200)
                self.assertEqual(r_poll.json()['sessions'], [])
                self.assertIn(want_err, r_poll.json().get('hostError') or '')
                self.assertEqual(run_ssh.call_count, 1, f'expected {wait_s}s backoff for {outcome!r}')
                now[0] += 0.6

            # Per-session probe failures (not-found, unparseable output) back off pane_dead only; /api/terms still lists.
            for probe_out in (
                subprocess.CompletedProcess([], 1, '', "can't find session: ct-0123456789ab"),
                subprocess.CompletedProcess([], 0, 'bad\n', ''),
            ):
                run_ssh.reset_mock()
                run_ssh.side_effect = None
                run_ssh.return_value = probe_out
                self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
                self.assertEqual(run_ssh.call_count, 1)
                self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
                self.assertEqual(run_ssh.call_count, 1, f'pane_dead must back off on {probe_out!r}')
                log = os.path.join(dh.M, 'pane-dead-live.log')
                open(log, 'w', encoding='utf-8').close()
                self._fake_ssh(0, row, log_path=log)
                r_live = dh.get('/api/terms', self.jar)
                self.assertEqual([s['id'] for s in r_live.json()['sessions']], [remote_sid])
                self.assertIsNone(r_live.json().get('hostError'))
                self.assertEqual(len(self._ssh_calls(log)), 1, f'GET /api/terms must not skip listing after {probe_out!r}')

            # Socket-absent probe failure invalidates cache and backs off /api/terms with hostError=None.
            run_ssh.reset_mock()
            run_ssh.return_value = subprocess.CompletedProcess([], 1, '', f'error connecting to {OLD_SOCK}')
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
            self.assertNotIn(TARGET, ds._TERM_HOST_SOCK_CACHE)
            r_abs = dh.get('/api/terms', self.jar)
            self.assertEqual((r_abs.json().get('sessions'), r_abs.json().get('hostError')), ([], None))
            self.assertEqual(run_ssh.call_count, 1)


    def _make_remote_engine_fixture(self):
        base = tempfile.mkdtemp(prefix='dhb.')
        self.addCleanup(shutil.rmtree, base, True)
        remote_repo, xdg, eng_dir = (os.path.join(base, n) for n in ('remote-repo', 'xdg', 'eng'))
        commit_a, commit_b = 'a' * 40, 'b' * 40
        bin_a = os.path.join(xdg, 'conveyor', 'versions', commit_a, 'bin')
        bin_b = os.path.join(xdg, 'conveyor', 'versions', commit_b, 'bin')
        eng_bin = os.path.join(eng_dir, 'bin')
        for d in (remote_repo, bin_a, bin_b, eng_bin, os.path.join(eng_dir, 'conveyor', 'lib')):
            os.makedirs(d)
        dh.write(os.path.join(eng_dir, 'conveyor', 'conveyor.sh'), '#!/bin/sh\n', mode=0o755)
        shutil.copy2(os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'lib', 'pluginpin.sh'),
                     os.path.join(eng_dir, 'conveyor', 'lib', 'pluginpin.sh'))
        probe_sh = os.path.join(base, 'probe-shell')
        dh.write(probe_sh, '#!/bin/sh\nprintf "%s\\n" "$PATH"\n', mode=0o755)
        base_env = {'HOME': base, 'XDG_DATA_HOME': xdg, 'SHELL': probe_sh, 'PATH': os.environ.get('PATH', '/usr/bin:/bin')}
        return base, remote_repo, eng_dir, eng_bin, commit_a, bin_a, commit_b, bin_b, base_env

    def test_remote_shell_host_prepends_engine_bin_without_local_stat(self):
        # Bug (#3857): remote shell-host sessions did not prepend the remote project's engine install bin/
        # to PATH, or inspected remote records[].main locally.
        base, remote_repo, eng_dir, eng_bin, commit_a, bin_a, commit_b, bin_b, base_env = self._make_remote_engine_fixture()

        def run_cmd(cwd, engine=None, env_override=None):
            cmd = ds._term_host_shell_cmd(cwd, engine)
            return subprocess.run(['/bin/sh', '-c', cmd], env={**base_env, **(env_override or {})},
                                  capture_output=True, text=True, check=False)

        self.assertEqual(run_cmd(remote_repo, eng_dir).stdout.strip().split(':')[0], eng_bin)
        dh.write(os.path.join(remote_repo, '.conveyor', 'project.json'), json.dumps({'plugin': {'commit': commit_a}}))
        self.assertEqual(run_cmd(remote_repo, eng_dir).stdout.strip().split(':')[0], bin_a)
        dh.write(os.path.join(remote_repo, '.conveyor', 'project.json'), json.dumps({'plugin': {'follow': 'main'}}))
        dh.write(os.path.join(remote_repo, '.git', 'conveyor-engine.json'), json.dumps({'commit': commit_b}))
        self.assertEqual(run_cmd(remote_repo, eng_dir).stdout.strip().split(':')[0], bin_b)

        # Malformed, missing-jq, and symlink packs must not fall back to engine/bin.
        dh.write(os.path.join(remote_repo, '.conveyor', 'project.json'), '{bad')
        bad_out = run_cmd(remote_repo, eng_dir).stdout.strip()
        self.assertTrue(bad_out, 'probe shell must run for malformed pack')
        self.assertNotEqual(bad_out.split(':')[0], eng_bin)

        # Bug (E3): a jq-less PATH must still run probe_sh and fail closed even when /opt/homebrew/bin/jq exists.
        no_jq_dir = os.path.join(base, 'no-jq')
        os.makedirs(no_jq_dir)
        dh.write(os.path.join(no_jq_dir, 'jq'), '#!/bin/sh\nexit 127\n', mode=0o755)
        dh.write(os.path.join(remote_repo, '.conveyor', 'project.json'), json.dumps({'plugin': {'commit': commit_a}}))
        no_jq_out = run_cmd(remote_repo, eng_dir, {'PATH': f'{no_jq_dir}:/usr/bin:/bin'}).stdout.strip()
        self.assertTrue(no_jq_out, 'probe shell must run when jq fails')
        self.assertEqual(no_jq_out.split(':')[0], no_jq_dir)

        sym_repo = os.path.join(base, 'sym-repo')
        os.makedirs(os.path.join(sym_repo, '.conveyor'))
        os.symlink(os.path.join(remote_repo, '.conveyor', 'project.json'),
                   os.path.join(sym_repo, '.conveyor', 'project.json'))
        sym_out = run_cmd(sym_repo, eng_dir).stdout.strip()
        self.assertTrue(sym_out, 'probe shell must run for symlink pack')
        self.assertNotEqual(sym_out.split(':')[0], eng_bin)

        # Remote non-existent local path: term_create_host_shell must never stat it locally.
        ghost_cwd = '/nonexistent/remote-only/repo'
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildbox', 'ssh': TARGET, 'main': ghost_cwd, 'records': [{'repo': 'api', 'main': ghost_cwd}],
        }))
        seen_args = []
        # Bug (F1, #4665): shell-host creation must not invoke unstubbed remote browser SSH.
        with mock.patch.object(ds, 'term_host_socket_path', return_value=OLD_SOCK), \
                mock.patch.object(ds, 'term_host_list_sessions', return_value=[]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh',
                                  side_effect=AssertionError('must not invoke unstubbed ssh')), \
                mock.patch.object(ds, 'term_tmux_host_run',
                                  side_effect=lambda t, s, a, **kw: (seen_args.append(a), subprocess.CompletedProcess(a, 0, '1700000000\n', ''))[1]):
            r_host = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, self.jar)
        self.assertEqual(r_host.status, 201, r_host.body)
        self.assertEqual(len(seen_args), 1)
        self.assertIn(ghost_cwd, seen_args[0])
        self.assertIn('pluginpin.sh', seen_args[0][seen_args[0].index(ghost_cwd) + 1])

    def test_remote_shell_host_login_zsh_keeps_engine_bin_first(self):
        # Bug (E2): remote login zsh rewriting PATH via path_helper and ~/.zprofile must still keep engine bin/ first.
        # Bug (E5): macOS /etc/zshrc sets HISTFILE=${ZDOTDIR:-$HOME}/.zsh_history while ZDOTDIR is the temp dir.
        base, remote_repo, eng_dir, _, commit_a, bin_a, _, _, base_env = self._make_remote_engine_fixture()
        dh.write(os.path.join(remote_repo, '.conveyor', 'project.json'), json.dumps({'plugin': {'commit': commit_a}}))
        fake_zsh, fake_brew = os.path.join(base, 'zsh'), os.path.join(base, 'fake-brew', 'bin')
        zdot_tmp, zsh_out = os.path.join(base, 'zdot-tmp'), os.path.join(base, 'zsh.out')
        os.makedirs(fake_brew)
        os.makedirs(zdot_tmp)
        dh.write(fake_zsh, '#!/bin/sh\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zshenv" ] && . "${ZDOTDIR:-$HOME}/.zshenv"\n'
                 'PATH="/usr/local/bin:/usr/bin:/bin:$PATH"\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zprofile" ] && . "${ZDOTDIR:-$HOME}/.zprofile"\n'
                 'HISTFILE="${ZDOTDIR:-$HOME}/.zsh_history"\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zshrc" ] && . "${ZDOTDIR:-$HOME}/.zshrc"\n'
                 '[ -r "${ZDOTDIR:-$HOME}/.zlogin" ] && . "${ZDOTDIR:-$HOME}/.zlogin"\n'
                 f'printf "PATH=%s\\nHISTFILE=%s\\n" "$PATH" "${{HISTFILE-<unset>}}" > "{zsh_out}"\n', mode=0o755)
        dh.write(os.path.join(base, '.zprofile'), f'PATH="{fake_brew}:$PATH"; export PATH\n')
        cmd = ds._term_host_shell_cmd(remote_repo, eng_dir)
        res = subprocess.run(['/bin/sh', '-c', cmd], env={**base_env, 'SHELL': fake_zsh, 'TMPDIR': zdot_tmp},
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        with open(zsh_out, encoding='utf-8') as f:
            kv = dict(line.strip().split('=', 1) for line in f if '=' in line)
        got_zsh_path = kv.get('PATH', '')
        self.assertEqual(got_zsh_path.split(':')[0], bin_a)
        self.assertIn(fake_brew, got_zsh_path.split(':'))
        self.assertEqual(kv.get('HISTFILE'), os.path.join(base, '.zsh_history'))
        self.assertEqual(os.listdir(zdot_tmp), [])


if __name__ == '__main__':
    unittest.main()
