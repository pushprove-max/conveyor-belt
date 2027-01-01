# SPDX-License-Identifier: Apache-2.0
"""Isolated build-host SSH terminal launcher tests (dashboard_server_term_host.py):
- Poll-only multiplexing and isolated attach invariants (ControlMaster=no, ControlPath=none, EscapeChar=none,
  StrictHostKeyChecking=accept-new, no ForwardAgent=no / ClearAllForwardings=yes overrides, and -tt on attach).
- ssh_mux_clear() and polling failures/timeouts leave interactive SSH terminal connections untouched.
- Remote shell-host create/list/history/kill, hostError surfacing, no session limit, and
  disconnect/reap leaving the remote conveyor-term tmux session alive for reconnect.
- Single-machine installs with no remote SSH target omit shell-host targets and refuse shell-host requests."""
import json
import os
import shlex
import shutil
import socket
import subprocess
import threading
import time
import types
import unittest
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from fixture_dir import fixture_dir
from term_ssh_helpers import assert_shared_poll

REAL_TMUX = shutil.which('tmux')
REQUIRED_SSH_OPTS = (
    'BatchMode=yes',
    'ConnectTimeout=5',
    'ServerAliveInterval=15',
    'ServerAliveCountMax=3',
    'ControlMaster=no',
    'ControlPath=none',
    'EscapeChar=none',
    'StrictHostKeyChecking=accept-new',
)
FORBIDDEN_SSH_OPTS = (
    'ForwardAgent=no',
    'ClearAllForwardings=yes',
    'StrictHostKeyChecking=yes',
)


def _opt_pairs(argv):
    return [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == '-o']


def _unlock_local(jar):
    return dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)


class RemoteHostSshTerminals(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _short_dir(self, prefix):
        return fixture_dir(self.addCleanup, prefix, 24)

    def _start_remote_tmux(self):
        """Start an isolated 0700 tmux server acting as the remote build host's conveyor-term service."""
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        sock_dir = self._short_dir('cth.')
        sock = os.path.join(sock_dir, 'tmux.sock')
        cfg = os.path.join(sock_dir, 'term.conf')
        dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\n', mode=0o600)
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        res = subprocess.run([REAL_TMUX, '-S', sock, '-f', cfg, 'start-server'],
                             env=env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'tmux start-server failed: {res.stderr!r}')
        self.addCleanup(
            lambda: subprocess.run([REAL_TMUX, '-N', '-S', sock, 'kill-server'],
                                   env=env, capture_output=True, check=False)
        )
        return sock_dir, sock, env

    def _write_remote_host(self, records, *, target='ops@buildbox.example.com', host='buildbox'):
        data = {'host': host, 'ssh': target, 'main': records[0]['main'], 'records': records}
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(data))

    def _write_default_local_host(self):
        local_repo = os.path.join(dh.M, 'project-repo')
        os.makedirs(local_repo, exist_ok=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({'host': short_host, 'main': local_repo}))
        return local_repo

    def _install_ssh_stub(self, log_path, *, remote_sock=None, mode_file=None):
        # Local ssh stub executes remote commands against the isolated tmux fixture and records exact argv/mux ops.
        stub = f'''#!/usr/bin/env python3
import json, os, subprocess, sys
log_path = {log_path!r}
mode_file = {mode_file!r}
remote_sock = {remote_sock!r}
argv = sys.argv[1:]
opts = []
tty = False
ctrl_op = None
i = 0
while i < len(argv):
    a = argv[i]
    if a == '-tt':
        tty = True
        i += 1
    elif a == '-o' and i + 1 < len(argv):
        opts.append(argv[i + 1])
        i += 2
    elif a == '-O' and i + 1 < len(argv):
        ctrl_op = argv[i + 1]
        i += 2
    elif a == '--':
        i += 1
        break
    else:
        break
rest = argv[i:]
target = rest[0] if rest else ''
cmd = ' '.join(rest[1:]) if len(rest) > 1 else ''
with open(log_path, 'a', encoding='utf-8') as f:
    f.write(json.dumps({{'argv': argv, 'opts': opts, 'tty': tty, 'op': ctrl_op, 'target': target, 'cmd': cmd}}) + '\\n')
cp = next((o[len('ControlPath='):] for o in opts if o.startswith('ControlPath=')), '')
sk = cp.replace('%C', 'sock') if cp and cp != 'none' else ''
if ctrl_op == 'check':
    sys.exit(0 if sk and os.path.exists(sk) else 1)
if ctrl_op == 'exit':
    if sk and os.path.exists(sk):
        os.unlink(sk)
    sys.exit(0)
if mode_file and os.path.exists(mode_file):
    mode = open(mode_file, encoding='utf-8').read().strip()
    if mode == 'fail255':
        sys.stderr.write('ssh: connect to host failed\\n')
        sys.exit(255)
    if mode == 'absent':
        sys.stderr.write('conveyor-term: tmux socket absent: ' + (remote_sock or '') + '\\n')
        sys.exit(1)
env = dict(os.environ)
env.pop('TMUX', None)
if remote_sock:
    env['CONVEYOR_TERM_SOCKET'] = remote_sock
sys.exit(subprocess.call(['sh', '-c', cmd], env=env))
'''
        dh.write(os.path.join(dh.BIN, 'ssh'), stub, mode=0o755)

    def _enroll_and_unlock(self):
        # GET /api/terms probes the local socket as well as the remote one.
        if len(os.fsencode(os.environ['CONVEYOR_TERM_SOCKET_DIR'] + '/tmux.sock')) >= 104:
            local = self._short_dir('local.')
            patch = mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=local)
            patch.start()
            self.addCleanup(patch.stop)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(_unlock_local(jar).status, 200)
        return jar

    def test_remote_ssh_argv_sets_all_isolation_options_and_rejects_bad_inputs(self):
        # Bug: remote terminal SSH commands omitting ControlMaster=no, ControlPath=none, EscapeChar=none,
        # StrictHostKeyChecking=accept-new, or -tt on attach, forcing ForwardAgent=no / ClearAllForwardings=yes /
        # StrictHostKeyChecking=yes against user ~/.ssh/config, or accepting unsafe targets/socket paths.
        sock = '/run/user/1000/conveyor-term/tmux.sock'
        ctl_argv = ds.term_ssh_tmux_argv('ops@buildbox.example.com', sock, ['list-sessions'], tty=False)
        att_argv = ds.term_ssh_tmux_argv('ops@buildbox.example.com', sock, ['attach-session', '-t', '=ct-1'], tty=True)

        self.assertEqual(ctl_argv[0], 'ssh')
        self.assertNotIn('-tt', ctl_argv)
        self.assertEqual(att_argv[:2], ['ssh', '-tt'])
        for label, argv in (('control', ctl_argv), ('attach', att_argv)):
            opts = _opt_pairs(argv)
            for want in REQUIRED_SSH_OPTS:
                self.assertIn(want, opts, f'{label} argv missing {want}: {argv!r}')
            for bad in FORBIDDEN_SSH_OPTS:
                self.assertNotIn(bad, opts, f'{label} argv must not force {bad}: {argv!r}')
            self.assertEqual(argv[-3], '--')
            self.assertEqual(argv[-2], 'ops@buildbox.example.com')
        self.assertTrue(att_argv[-1].endswith(f'exec "$t" -N -S {sock} attach-session -t =ct-1'))
        self.assertTrue(ctl_argv[-1].endswith(f'exec "$t" -N -S {sock} list-sessions'))

        for bad_target in ('', '-oProxyCommand=id', 'user@host;id', 'user host', '../bad'):
            with self.assertRaises(ValueError, msg=f'should reject target {bad_target!r}'):
                ds.term_ssh_argv(bad_target, 'true')
        for bad_sock in ('', 'relative/tmux.sock', '/tmp/a/../tmux.sock', '/tmp/dir/', '/tmp/a b/tmux.sock', '/tmp/$x'):
            with self.assertRaises(ValueError, msg=f'should reject socket {bad_sock!r}'):
                ds.term_ssh_tmux_argv('ops@buildbox.example.com', bad_sock, ['list-sessions'])

        # Remote attachCommand wraps a single-quoted tmux -N -S ... attach-session -t '=<sid>' inside ssh -tt.
        remote_cmd = ds.term_host_attach_command('ops@buildbox.example.com', sock, 'ct-0123456789ab')
        self.assertIsNotNone(remote_cmd)
        self.assertIn('ssh -tt', remote_cmd)
        self.assertIn('ControlMaster=no', remote_cmd)
        self.assertIn("attach-session -t '=ct-0123456789ab'", remote_cmd.replace("'\"'\"'", "'"))
        self.assertIsNone(ds.term_host_attach_command('ops@buildbox.example.com;id', sock, 'ct-1'))
        self.assertIsNone(ds.term_host_attach_command('ops@buildbox.example.com', '/tmp/$bad', 'ct-1'))
        self.assertIsNone(ds.term_host_attach_command('ops@buildbox.example.com', sock, '../bad'))

    def test_ssh_mux_clear_and_polling_failures_leave_interactive_terminal_untouched(self):
        # Bug: polling exit 255 or TimeoutExpired calling ssh_mux_clear() tore down an interactive SSH terminal
        # connection or issued -O check/-O exit against an isolated ControlPath=none session.
        base = self._short_dir('dmx.')
        cache = os.path.join(base, 'c')
        sockd = os.path.join(cache, 'conveyor', 'board-ssh')
        os.makedirs(sockd, mode=0o700)
        mux_sock = Path(sockd, 'sock')
        mux_sock.write_text('broken')
        log_path = os.path.join(base, 'ssh.jsonl')
        self._install_ssh_stub(log_path)

        # Direct call with isolated terminal argv: ssh_mux_clear() must be a complete no-op.
        term_argv = ds.term_ssh_tmux_argv(
            'ops@buildbox.example.com', '/run/user/1000/conveyor-term/tmux.sock',
            ['attach-session', '-t', '=ct-1'], tty=True,
        )
        ds.ssh_mux_clear(term_argv, probe=False)
        ds.ssh_mux_clear(term_argv, probe=True)
        self.assertEqual(dh.lines(log_path), [], 'ssh_mux_clear must never run ssh on ControlPath=none argv')
        self.assertTrue(mux_sock.exists(), 'polling mux socket must remain untouched when term argv is passed')

        # Start an independent interactive SSH terminal process (isolated ControlMaster=no, ControlPath=none)
        # while a polling call fails with exit 255 and triggers ssh_mux_clear() on the shared ControlMaster socket.
        inter_argv = ds.term_ssh_argv('ops@buildbox.example.com', 'sleep 30', tty=True)
        inter_proc = subprocess.Popen(inter_argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                      stderr=subprocess.DEVNULL, start_new_session=True)
        self.addCleanup(lambda: (inter_proc.poll() is None and inter_proc.kill(), inter_proc.wait()))

        with mock.patch.dict(os.environ, {'XDG_CACHE_HOME': cache}):
            poll_argv = ds.host_argv('ops@buildbox.example.com', 'exit 255')
            self.assertIn(f'ControlPath={sockd}/%C', _opt_pairs(poll_argv))
            ds.run_script(poll_argv, 5)
            # Polling failure evicted the polling ControlMaster socket via -O exit.
            self.assertFalse(mux_sock.exists(), 'broken polling ControlMaster socket must be evicted')
            # The isolated interactive SSH terminal process is still alive.
            self.assertIsNone(inter_proc.poll(), 'polling ssh_mux_clear must not terminate interactive SSH terminal')

        rows = [json.loads(line) for line in dh.lines(log_path)]
        ops = [r['op'] for r in rows if r['op']]
        self.assertEqual(ops, ['exit'], f'expected only polling -O exit, got {rows!r}')
        inter_rows = [r for r in rows if r['tty']]
        self.assertEqual(len(inter_rows), 1)
        for want in REQUIRED_SSH_OPTS:
            self.assertIn(want, inter_rows[0]['opts'])

    def _assert_poll_isolation(self, log_path):
        rows = [json.loads(line) for line in dh.lines(log_path)]
        self.assertTrue(rows)
        for row in rows:
            expected = set(REQUIRED_SSH_OPTS)
            if ' list-sessions ' in row['cmd'] or ' list-panes ' in row['cmd']:
                expected.difference_update({'ControlMaster=no', 'ControlPath=none'})
                path = ds.ssh_mux_dir(terminal_poll=True)
                self.assertNotEqual(path, ds.ssh_mux_dir())
                expected.update({'ControlMaster=auto', 'ControlPersist=60', f'ControlPath={path}/%C'})
                self.assertNotIn('ControlMaster=no', row['opts'])
                self.assertNotIn('ControlPath=none', row['opts'])
            for want in expected:
                self.assertIn(want, row['opts'], f'SSH call lacked {want}: {row!r}')
            for bad in FORBIDDEN_SSH_OPTS:
                self.assertNotIn(bad, row['opts'], f'SSH call must not force {bad}: {row!r}')

    def test_shared_state_bounds_slow_ssh_and_keeps_remote_hooks_and_last_prompt(self):
        base, sock, env = self._start_remote_tmux()
        log = os.path.join(base, 'ssh.jsonl')
        self._install_ssh_stub(log, remote_sock=sock)
        self._write_remote_host([{'repo': 'api', 'main': base}])
        jar = self._enroll_and_unlock()
        target = 'ops@buildbox.example.com'
        path = '/api/terms?state=1'
        tmux = [REAL_TMUX, '-N', '-S', sock]
        subprocess.run([*tmux, 'new-session', '-d', '-s', 'busy', 'sh', '-c',
                        'echo "Allow once"; tmux wait-for -S ready; read answer', ';',
                        'set-option', '-t', '=busy:', '@conveyor_agent_state', 'working', ';',
                        'set-option', '-t', '=busy:', '@conveyor_agent_detail', 'auth', ';',
                        'set-option', '-t', '=busy:', '@conveyor_agent_at', '100'], env=env, check=True)
        subprocess.run([*tmux, 'wait-for', 'ready'], env=env, timeout=5, check=True)
        hook = {'id': 'host-busy', 'label': 'busy', 'dead': False, 'agentState': 'working', 'agentDetail': 'auth',
                'agentUpdatedAt': ds.stamp(100), 'agentSource': 'hook'}

        with mock.patch.object(ds, '_STATE_CACHE', {}) as cache, mock.patch.object(
                ds._term_state, 'time', wraps=time) as clock:
            clock.time.return_value = time.time() + 10
            self.assertEqual(dh.get(path, jar).json(), {'mode': 'local', 'unlocked': True, 'doneSec': 60, 'sessions': [hook]})  # Cold socket.
            cache.clear()
            waiting = dict(hook, agentState='waiting', agentSource='pane', agentDetail='permission',
                           agentUpdatedAt=ds.stamp(clock.time()), waitingSince=ds.stamp(clock.time()))
            self.assertEqual(dh.get(path, jar).json(), {'mode': 'local', 'unlocked': True, 'doneSec': 60, 'sessions': [waiting]})
            clock.time.return_value += 10
            cache.pop('expires')
            with mock.patch.dict(ds._TERM_HOST_PROBE_BACKOFF, {target: (1, time.monotonic() + 30, ds._TERM_HOST_PROBE_ONLY)}):
                self.assertEqual(dh.get(path, jar).json(), {'mode': 'local', 'unlocked': True, 'doneSec': 60, 'sessions': [hook]})
            cache.pop('expires')
            assert_shared_poll(self, path, jar, log, hook)
            row, = ds.term_host_list_sessions(target, 'buildbox')
            self.assertEqual({k: row[k] for k in waiting}, waiting)
            # A timeout before the SSH list arrives must neither block the full list nor restart the wait.
            read = ds._term_state._term_read_lists

            def slow_list(proc, marker, deadline):
                return read(proc, marker, 0 if proc.args[0] == 'ssh' else deadline)

            cache.pop('expires')
            with mock.patch.object(ds._term_state, '_term_read_lists', slow_list):
                # An unmarked empty list makes the rail treat every remote session as ended.
                partial = dh.get(path, jar).json()
                self.assertEqual(partial['sessions'], [])
                self.assertIn('timed out', partial['hostError'])
            self.assertEqual(dh.get('/api/terms', jar).json()['sessions'][0]['agentUpdatedAt'], waiting['agentUpdatedAt'])
            cache.pop('expires')
            self.assertEqual(dh.get(path, jar).json(), {'mode': 'local', 'unlocked': True, 'doneSec': 60, 'sessions': [waiting]})
            with mock.patch.object(ds, '_term_batch_state') as batch:
                self.assertEqual(dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, jar).status, 201)
                self._write_default_local_host()
                with mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=base):
                    local = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
                    self.assertEqual(local.status, 201, local.text)
                batch.assert_not_called()

    def test_remote_shell_host_create_list_history_and_kill(self):
        # Bug: shell-host create/list/history/kill failing over isolated SSH, losing host- prefixing,
        # or omitting dashboard_server_term_host.py from RESTART_FILES.
        _, remote_sock, _ = self._start_remote_tmux()
        base = self._short_dir('dhr.')
        log_path = os.path.join(base, 'ssh.jsonl')
        remote_cwd = os.path.join(base, 'remote-api')
        os.makedirs(remote_cwd)
        self._install_ssh_stub(log_path, remote_sock=remote_sock)
        self._write_remote_host([{'repo': 'api', 'main': remote_cwd}])
        jar = self._enroll_and_unlock()

        # GET /api/terms exposes shell-host target when remote SSH target is configured.
        r_init = dh.get('/api/terms', jar)
        self.assertEqual(r_init.status, 200)
        self.assertIn({'kind': 'shell-host', 'repo': 'api', 'label': 'api (buildbox shell)'}, r_init.json()['targets'])

        # Body validation rejects extra keys or unknown repos.
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api', 'cli': 'claude'}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api', 'cwd': '/tmp'}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'unknown'}, jar).status, 409)

        # Create, list, and capture history for the remote session.
        r1 = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, jar)
        self.assertEqual((r1.status, r1.headers.get('Cache-Control')), (201, 'no-store'))
        s1 = r1.json()
        self.assertRegex(s1['id'], r'^host-ct-[0-9a-f]{12}$')
        self.assertEqual((s1['kind'], s1['repo'], s1['host'], s1['owner']), ('shell-host', 'api', 'buildbox', 'max'))
        # Bug (#4776): the start answer of a build-host shell had no chatSupported, while its list row has it false.
        self.assertIs(s1.get('chatSupported'), False)
        self.assertEqual([(s['id'], s['chatSupported']) for s in dh.get('/api/terms', jar).json()['sessions']], [(s1['id'], False)])
        r_hist = dh.get(f'/api/terms/{s1["id"]}/history', jar)
        self.assertEqual(r_hist.status, 200)
        self.assertIn('lines', r_hist.json())

        # There is no limit on remote sessions either: 9 more start, and the first one is still there.
        for _ in range(9):
            r_last = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, jar)
            self.assertEqual(r_last.status, 201)
        remote_ids = [s['id'] for s in dh.get('/api/terms', jar).json()['sessions']]
        self.assertEqual(len(remote_ids), 10)
        self.assertIn(s1['id'], remote_ids)

        # Kill ends an active remote session and returns 404 on repeat kill.
        s_last = r_last.json()
        r_kill = dh.post('/api/terms/kill', {'sessionId': s_last['id']}, jar)
        self.assertEqual((r_kill.status, r_kill.json()), (200, {'killed': True, 'sessionId': s_last['id']}))
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': s_last['id']}, jar).status, 404)
        self._assert_poll_isolation(log_path)
        # The initial list already resolved the socket. Create and kill must not probe again.
        self.assertEqual(sum('CONVEYOR_TERM_SOCKET' in json.loads(line)['cmd'] for line in dh.lines(log_path)), 1)

        # RESTART_FILES includes dashboard_server_term_host.py.
        svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('.claude/scripts/dashboard_server_term_host.py', set(res.stdout.splitlines()))

    def test_remote_attach_disconnect_keeps_tmux_alive_and_surfaces_host_error(self):
        # Bug: disconnecting an interactive SSH attach child killed the remote conveyor-term tmux session instead
        # of leaving it alive for reconnect, or GET /api/terms silently hid SSH failures (exit 255).
        _, remote_sock, env = self._start_remote_tmux()
        base = self._short_dir('dha.')
        log_path = os.path.join(base, 'ssh.jsonl')
        mode_file = os.path.join(base, 'mode')
        remote_cwd = os.path.join(base, 'remote-api')
        os.makedirs(remote_cwd)
        self._install_ssh_stub(log_path, remote_sock=remote_sock, mode_file=mode_file)
        self._write_remote_host([{'repo': 'api', 'main': remote_cwd}])
        jar = self._enroll_and_unlock()

        s1 = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, jar).json()
        raw_sid = s1['id'][len(ds.TERM_HOST_SESSION_PREFIX):]

        # Attach via isolated ssh -tt, disconnect/reap child, and verify remote tmux session survives for reconnect.
        before = len(dh.lines(log_path))
        attach_argv = ds.term_host_check_session(s1['id'])
        self.assertEqual(len(dh.lines(log_path)), before + 1, 'warm attach only needs has-session')
        self.assertEqual(attach_argv[:2], ['ssh', '-tt'])
        for want in REQUIRED_SSH_OPTS:
            self.assertIn(want, _opt_pairs(attach_argv))
        self.assertEqual(attach_argv[-3], '--')
        self.assertTrue(
            attach_argv[-1].endswith(
                f'exec "$t" {shlex.join(["-N", "-S", remote_sock, "attach-session", "-t", f"={raw_sid}"])}'
            )
        )

        master_fd, proc = ds._term_spawn_attach(s1['id'], attach_argv=attach_argv)
        try:
            ds._term_reap_attach(proc)
        finally:
            os.close(master_fd)
        chk = subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'has-session', '-t', f'={raw_sid}'],
                             env=env, capture_output=True, text=True, check=False)
        self.assertEqual(chk.returncode, 0, 'SSH disconnect must leave the remote conveyor-term tmux session alive')
        self.assertEqual(ds.term_host_check_session(s1['id']), attach_argv)
        want_p = f'exec "$t" {shlex.join(["-N", "-S", remote_sock, "attach-session", "-f", "ignore-size", "-t", f"={raw_sid}"])}'
        self.assertTrue(ds.term_host_check_session(s1['id'], passive=True)[-1].endswith(want_p))

        # Remote SSH failure (exit 255) surfaces as hostError on GET /api/terms and logs to stderr.
        dh.write(mode_file, 'fail255')
        r_err = dh.get('/api/terms', jar)
        self.assertEqual(r_err.status, 200)
        self.assertIn('buildbox', r_err.json().get('hostError', ''))
        self.assertIn('term_host_status_sessions failed', dh.LOG.getvalue())
        dh.write(mode_file, 'absent')
        with self.assertRaises(ds.Refused):
            ds.term_host_check_session(s1['id'])
        self.assertNotIn('ops@buildbox.example.com', ds._TERM_HOST_SOCK_CACHE)
        self._assert_poll_isolation(log_path)

    def test_shell_host_refused_and_hidden_on_single_machine_install(self):
        # Bug: single-machine installs with no remote ssh target exposing shell-host targets or allowing shell-host
        # creation/kill/history/attach instead of refusing cleanly.
        self._write_default_local_host()
        jar = self._enroll_and_unlock()

        r_get = dh.get('/api/terms', jar)
        self.assertEqual(r_get.status, 200)
        targets = r_get.json()['targets']
        self.assertEqual(targets, [{'kind': 'shell-local', 'repo': 'project', 'label': 'project shell'}])
        self.assertFalse(any(t.get('kind') == 'shell-host' for t in targets))

        r_create = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'project'}, jar)
        self.assertEqual(r_create.status, 409)
        self.assertIn('shell-local', r_create.text)
        self.assertIn('conveyor/host.json', r_create.text)

        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': 'host-ct-0123456789ab'}, jar).status, 409)
        self.assertEqual(dh.get('/api/terms/host-ct-0123456789ab/history', jar).status, 409)
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_host_check_session('host-ct-0123456789ab')
        self.assertEqual(ctx.exception.code, 409)

    def test_remote_pane_dead_probe_runs_off_pump_thread_without_stalling(self):
        # Bug (E1): _TermWsPump._check_timers called term_host_pane_dead_status synchronously on the pump thread,
        # stalling remote PTY output and typing for two SSH handshakes (up to 4 s) on every 5 s recheck.
        remote_sid = 'host-ct-0123456789ab'
        s_srv, s_cli = socket.socketpair()
        s_srv.setblocking(False)
        r_fd, w_fd = os.pipe()
        os.set_blocking(r_fd, False)
        os.set_blocking(w_fd, False)
        self.addCleanup(lambda: (s_srv.close(), s_cli.close(), os.close(r_fd), os.close(w_fd)))

        sent = []
        ws = types.SimpleNamespace(send=lambda ev: (sent.append(ev), b'x')[1])
        ws_events = types.SimpleNamespace(
            BytesMessage=lambda data: ('bytes', data),
            TextMessage=lambda data: ('text', data),
            CloseConnection=lambda code, reason='': ('close', code, reason),
        )
        ws_utils = types.SimpleNamespace(LocalProtocolError=RuntimeError)
        pump = ds._TermWsPump(s_srv, r_fd, ws, ws_events, ws_utils,
                              cookies='', peer_ip='127.0.0.1',
                              host='127.0.0.1', server_port=8443, origin='https://127.0.0.1:8443',
                              session_id=remote_sid)
        self.addCleanup(pump.sel.close)

        started = threading.Event()
        release = threading.Event()
        calls = 0

        def slow_probe(sid):
            nonlocal calls
            calls += 1
            self.assertEqual(sid, remote_sid)
            started.set()
            release.wait(timeout=5)
            return (True, 3)

        self.addCleanup(release.set)
        with mock.patch.object(pump, '_grant_ok', return_value=True), \
                mock.patch.object(ds, 'term_pane_dead_status', side_effect=slow_probe):
            # Must return before release is set (non-blocking), and must not start a second concurrent probe.
            pump._check_timers(pump.next_dead_check)
            self.assertTrue(started.wait(timeout=5), 'background remote probe did not start')
            self.assertFalse(pump.closing)
            pump._check_timers(pump.next_dead_check)
            self.assertEqual(calls, 1)

            release.set()
            pump._dead_probe_thread.join(timeout=5)
            self.assertFalse(pump._dead_probe_thread.is_alive())
            pump._check_timers(time.monotonic())

        self.assertTrue(pump.closing)
        self.assertEqual(pump.close_reason, 'pane-dead')
        self.assertEqual(sent, [
            ('text', '{"type":"exited","exitStatus":3}'),
            ('close', 1000, 'session exited'),
        ])

    def test_remote_pane_dead_caches_socket_single_call_and_timeout(self):
        # Bug (#3756): term_host_pane_dead_status ran two SSH handshakes (socket probe + display-message)
        # on every 5s check with timeout=2 < ConnectTimeout=5 and never cached remote_sock per target.
        _, remote_sock, env = self._start_remote_tmux()
        base = self._short_dir('dhp.')
        log_path = os.path.join(base, 'ssh.jsonl')
        remote_cwd = os.path.join(base, 'remote-api')
        os.makedirs(remote_cwd)
        self._install_ssh_stub(log_path, remote_sock=remote_sock)
        self._write_remote_host([{'repo': 'api', 'main': remote_cwd}])
        jar = self._enroll_and_unlock()

        s1 = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, jar).json()
        raw_sid = s1['id'][len(ds.TERM_HOST_SESSION_PREFIX):]
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'set-option', '-t', f'={raw_sid}:',
                        'remain-on-exit', 'on'], env=env, capture_output=True, check=True)
        dh.write(log_path, '')

        timeouts = []
        real_run_script = ds.run_script

        def spy_run_script(argv, timeout):
            timeouts.append(timeout)
            return real_run_script(argv, timeout)

        # Cold probe: 1 combined SSH call with timeout >= ConnectTimeout (5s), returns alive (False, None).
        ds._TERM_HOST_SOCK_CACHE.clear()  # Creation now warms the socket cache.
        with mock.patch.object(ds, 'run_script', side_effect=spy_run_script):
            self.assertEqual(ds.term_host_pane_dead_status(s1['id']), (False, None))
        rows = [json.loads(line) for line in dh.lines(log_path)]
        self.assertEqual(len(rows), 1, f'cold probe should make 1 SSH call, got {rows!r}')
        self.assertEqual(len(timeouts), 1)
        self.assertGreaterEqual(timeouts[0], 5, f'probe timeout {timeouts[0]} < ConnectTimeout=5')

        # Warm probe: 1 SSH call reusing cached remote_sock without re-running the socket probe script.
        dh.write(log_path, '')
        timeouts.clear()
        with mock.patch.object(ds, 'run_script', side_effect=spy_run_script):
            self.assertEqual(ds.term_host_pane_dead_status(s1['id']), (False, None))
        rows = [json.loads(line) for line in dh.lines(log_path)]
        self.assertEqual(len(rows), 1, f'warm probe should make 1 SSH call, got {rows!r}')
        self.assertEqual(len(timeouts), 1)
        self.assertGreaterEqual(timeouts[0], 5, f'warm probe timeout {timeouts[0]} < ConnectTimeout=5')
        self.assertNotIn('CONVEYOR_TERM_SOCKET', rows[0]['cmd'], 'warm probe should skip socket discovery script')
        self.assertIn(remote_sock, rows[0]['cmd'])

        # Wait briefly via tmux command for pane exit, then confirm warm probe reports (True, 7) in 1 call.
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'respawn-pane', '-k', '-t', f'={raw_sid}:',
                        'sh -c "exit 7"'], env=env, capture_output=True, check=True)
        deadline = time.monotonic() + 5.0
        dead_res = None
        while time.monotonic() < deadline:
            dead_res = ds.term_host_pane_dead_status(s1['id'])
            if dead_res == (True, 7):
                break
            time.sleep(0.05)  # real tmux child exit transition
        self.assertEqual(dead_res, (True, 7))
        self._assert_poll_isolation(log_path)

    def test_remote_pane_dead_keeps_cache_and_backs_off_on_non_absent_errors(self):
        # Bug (#3756): transient SSH/timeout/session/tmux errors invalidated cached remote_sock or retried
        # every 5s with no exponential backoff.
        remote_sid = 'host-ct-0123456789ab'
        remote_cwd = os.path.join(dh.M, 'remote-api')
        os.makedirs(remote_cwd)
        self._write_remote_host([{'repo': 'api', 'main': remote_cwd}])
        sock = '/run/user/1000/conveyor-term/tmux.sock'
        now = [100.0]

        with mock.patch('time.monotonic', side_effect=lambda: now[0]), \
                mock.patch.object(ds, '_term_run_isolated_ssh') as run_ssh:
            run_ssh.return_value = subprocess.CompletedProcess([], 0, f'{sock}\n0\t\t1\t1\n', '')
            self.assertEqual(ds.term_host_pane_dead_status(remote_sid), (False, None))
            self.assertEqual(run_ssh.call_count, 1)
            self.assertGreaterEqual(run_ssh.call_args.args[1], 5)
            self.assertIn('CONVEYOR_TERM_SOCKET', run_ssh.call_args.args[0][-1])

            non_absent = (
                (subprocess.CompletedProcess([], 255, '', 'ssh: connect to host failed'), 5.0),
                (ds._term_refuse('timed out', 504, 'service-unavailable'), 10.0),
                (subprocess.CompletedProcess([], 1, '', "can't find session: ct-0123456789ab"), 20.0),
                (subprocess.CompletedProcess([], 127, '', 'bash: line 1: tmux: command not found'), 40.0),
            )
            for outcome, wait_s in non_absent:
                run_ssh.reset_mock()
                run_ssh.side_effect = outcome if isinstance(outcome, Exception) else None
                run_ssh.return_value = None if isinstance(outcome, Exception) else outcome
                self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
                self.assertEqual(run_ssh.call_count, 1)
                self.assertNotIn('CONVEYOR_TERM_SOCKET', run_ssh.call_args.args[0][-1],
                                 f'non-absent error invalidated cached socket: {outcome!r}')
                now[0] += wait_s - 0.5
                self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
                self.assertEqual(run_ssh.call_count, 1, f'expected backoff for {wait_s}s after {outcome!r}')
                now[0] += 0.6

            # Recovery clears backoff (next failure waits base 5s, not 80s) while keeping cached sock.
            run_ssh.reset_mock()
            run_ssh.side_effect = None
            run_ssh.return_value = subprocess.CompletedProcess([], 0, '0\t\t1\t1\n', '')
            self.assertEqual(ds.term_host_pane_dead_status(remote_sid), (False, None))
            self.assertNotIn('CONVEYOR_TERM_SOCKET', run_ssh.call_args.args[0][-1])

            run_ssh.reset_mock()
            run_ssh.return_value = subprocess.CompletedProcess([], 255, '', 'ssh: connect to host failed')
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
            now[0] += 4.5
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
            self.assertEqual(run_ssh.call_count, 1)
            now[0] += 0.6
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
            self.assertEqual(run_ssh.call_count, 2, 'recovery should have reset backoff to base 5s')

    def test_remote_pane_dead_invalidates_cache_on_socket_absent_error(self):
        # Bug (#3756): socket-absent errors left a stale remote_sock cached forever instead of re-probing.
        remote_sid = 'host-ct-0123456789ab'
        remote_cwd = os.path.join(dh.M, 'remote-api')
        os.makedirs(remote_cwd)
        self._write_remote_host([{'repo': 'api', 'main': remote_cwd}])
        old_sock = '/run/user/1000/conveyor-term/tmux.sock'
        new_sock = '/run/user/1000/conveyor-term-new/tmux.sock'
        now = [100.0]

        with mock.patch('time.monotonic', side_effect=lambda: now[0]), \
                mock.patch.object(ds, '_term_run_isolated_ssh') as run_ssh:
            run_ssh.return_value = subprocess.CompletedProcess([], 0, f'{old_sock}\n0\t\t1\t1\n', '')
            self.assertEqual(ds.term_host_pane_dead_status(remote_sid), (False, None))

            # Socket-absent error invalidates cached sock and applies base backoff (5s).
            run_ssh.reset_mock()
            run_ssh.return_value = subprocess.CompletedProcess(
                [], 1, '', f'error connecting to {old_sock} (No such file or directory)'
            )
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
            self.assertEqual(run_ssh.call_count, 1)
            now[0] += 4.5
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
            self.assertEqual(run_ssh.call_count, 1)

            # After 5s backoff, cold combined probe re-discovers and caches the new socket path.
            now[0] += 0.6
            run_ssh.reset_mock()
            run_ssh.return_value = subprocess.CompletedProcess([], 0, f'{new_sock}\n1\t9\t1\t1\n', '')
            self.assertEqual(ds.term_host_pane_dead_status(remote_sid), (True, 9))
            self.assertIn('CONVEYOR_TERM_SOCKET', run_ssh.call_args.args[0][-1],
                          'socket-absent error should have invalidated cached socket')

            run_ssh.reset_mock()
            run_ssh.return_value = subprocess.CompletedProcess([], 0, '1\t9\t1\t1\n', '')
            self.assertEqual(ds.term_host_pane_dead_status(remote_sid), (True, 9))
            self.assertIn(new_sock, run_ssh.call_args.args[0][-1])
            self.assertNotIn('CONVEYOR_TERM_SOCKET', run_ssh.call_args.args[0][-1])

    def test_remote_socket_probe_macos_long_home_fallback(self):
        # Bug (#3761, E2): remote socket probe omitted the macOS >= 104-byte sun_path fallback to /tmp/ct-<uid>.
        stub_bin = self._short_dir('drp.')
        fb_dir = fixture_dir(self.addCleanup, 'ct-', 0)
        fake_uid = fb_dir.removeprefix('/tmp/ct-')
        sock_path = os.path.join(fb_dir, 'tmux.sock')
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            srv.bind(sock_path)
            dh.write(os.path.join(stub_bin, 'uname'), '#!/bin/sh\nprintf "Darwin\\n"\n', mode=0o755)
            dh.write(os.path.join(stub_bin, 'id'), f'#!/bin/sh\nprintf "{fake_uid}\\n"\n', mode=0o755)
            base_env = {
                k: v for k, v in os.environ.items()
                if k not in ('CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_SOCKET_DIR', 'XDG_RUNTIME_DIR', 'RUNTIME_DIRECTORY')
            }
            base_env['PATH'] = f"{stub_bin}:{base_env.get('PATH', '')}"

            def run_probe(home):
                env = dict(base_env, HOME=home)
                return subprocess.run(['sh', '-c', ds._TERM_REMOTE_SOCK_PROBE_SCRIPT],
                                      env=env, capture_output=True, text=True, check=False)

            # 64-byte HOME (and trailing slash) -> 103 bytes, stays at default path (fails missing default dir).
            home64 = '/' + 'a' * 63
            for h in (home64, home64 + '/'):
                res = run_probe(h)
                self.assertEqual(res.returncode, 1)
                self.assertIn(f'{home64}/Library/Caches/conveyor-term', res.stderr)
                self.assertNotIn(fb_dir, res.stderr)

            # 65-byte HOME and multibyte UTF-8 HOME (>= 104 bytes) -> /tmp/ct-<uid>/tmux.sock.
            home65 = '/' + 'a' * 64
            home_utf8 = '/' + 'a' * 61 + 'éé'
            for h in (home65, home_utf8):
                res = run_probe(h)
                self.assertEqual(res.returncode, 0, f'probe failed for {h!r}: {res.stderr!r}')
                self.assertEqual(res.stdout.strip(), sock_path)
        finally:
            srv.close()

    def test_remote_missing_tmux_command_not_found(self):
        # Bug (#3756): _TERM_TMUX_ABSENT matched 'tmux not found' (local wrapper) but missed remote shell
        # 'command not found', turning missing remote tmux into 502 tmux-failed instead of 503 service-unavailable.
        missing = subprocess.CompletedProcess([], 127, '', 'bash: line 1: tmux: command not found\n')
        with self.assertRaises(ds.Refused) as ctx:
            ds._term_host_check_rc(missing, None, 'ops@buildbox.example.com', 'fallback')
        self.assertEqual(ctx.exception.code, 503)
        self.assertEqual(ctx.exception.reason, 'service-unavailable')

        with mock.patch.object(ds, 'term_tmux_host_run', return_value=missing):
            self.assertEqual(
                ds.term_host_list_sessions('ops@buildbox.example.com', 'buildbox',
                                           remote_sock='/run/user/1000/conveyor-term/tmux.sock',
                                           require_service=False),
                [],
            )
            with self.assertRaises(ds.Refused) as ctx2:
                ds.term_host_list_sessions('ops@buildbox.example.com', 'buildbox',
                                           remote_sock='/run/user/1000/conveyor-term/tmux.sock',
                                           require_service=True)
            self.assertEqual(ctx2.exception.code, 503)
            self.assertEqual(ctx2.exception.reason, 'service-unavailable')

    def test_remote_history_single_ssh_call_caches_socket_and_joins_wraps(self):
        # Bug (#3760): term_host_capture_history made 3 separate SSH handshakes (socket probe, display-message,
        # capture-pane), never used _TERM_HOST_SOCK_CACHE, and omitted -J so wrapped lines split.
        _, remote_sock, env = self._start_remote_tmux()
        base = self._short_dir('dhh.')
        log_path = os.path.join(base, 'ssh.jsonl')
        remote_cwd = os.path.join(base, 'remote-api')
        os.makedirs(remote_cwd)
        self._install_ssh_stub(log_path, remote_sock=remote_sock)
        self._write_remote_host([{'repo': 'api', 'main': remote_cwd}])
        jar = self._enroll_and_unlock()

        raw_sid = 'ct-0123456789ab'
        remote_sid = f'{ds.TERM_HOST_SESSION_PREFIX}{raw_sid}'
        wrapped = 'R' * 40
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'new-session', '-d', '-x', '20', '-y', '5',
                        '-s', raw_sid, '-c', remote_cwd], env=env, capture_output=True, check=True)
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'wait-for', '-L', 'rwrap-done'],
                       env=env, capture_output=True, check=True)
        cmd = (f'printf "{wrapped}\\n\\n\\n\\n\\n\\n\\n"; '
               f'{shlex.quote(REAL_TMUX)} -N -S {shlex.quote(remote_sock)} wait-for -U rwrap-done')
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'send-keys', '-t', f'={raw_sid}:', cmd, 'Enter'],
                       env=env, capture_output=True, check=True)
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'wait-for', '-L', 'rwrap-done'],
                       env=env, capture_output=True, check=True, timeout=5)
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'wait-for', '-U', 'rwrap-done'],
                       env=env, capture_output=True, check=True)

        # Cold cache: 1 combined SSH call probes socket, reads metadata, joins wrapped line with -J, and caches sock.
        dh.write(log_path, '')
        r_cold = dh.get(f'/api/terms/{remote_sid}/history', jar)
        self.assertEqual(r_cold.status, 200)
        cold_data = r_cold.json()
        self.assertIn(wrapped, cold_data['lines'])
        self.assertGreater(cold_data['historySize'], 0)
        self.assertFalse(cold_data['alternateOn'])
        cold_rows = [json.loads(line) for line in dh.lines(log_path)]
        self.assertEqual(len(cold_rows), 1, f'cold remote history should use 1 SSH call, got {cold_rows!r}')
        self.assertIn('CONVEYOR_TERM_SOCKET', cold_rows[0]['cmd'])
        self.assertIn('-J', cold_rows[0]['cmd'])
        self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get('ops@buildbox.example.com'), remote_sock)

        # Warm cache: 1 SSH call reusing cached remote_sock without running the socket probe script.
        dh.write(log_path, '')
        r_warm = dh.get(f'/api/terms/{remote_sid}/history', jar)
        self.assertEqual(r_warm.status, 200)
        self.assertIn(wrapped, r_warm.json()['lines'])
        warm_rows = [json.loads(line) for line in dh.lines(log_path)]
        self.assertEqual(len(warm_rows), 1, f'warm remote history should use 1 SSH call, got {warm_rows!r}')
        self.assertNotIn('CONVEYOR_TERM_SOCKET', warm_rows[0]['cmd'])
        self.assertIn(remote_sock, warm_rows[0]['cmd'])
        self._assert_poll_isolation(log_path)

    def test_remote_history_cache_invalidation_cap_and_decode_error(self):
        # Bug (#3760): remote history did not invalidate cached remote_sock on socket-absent errors,
        # placed no 4 MiB byte cap on output, or let UnicodeDecodeError escape _term_run_isolated_ssh.
        remote_cwd = os.path.join(dh.M, 'remote-api')
        os.makedirs(remote_cwd)
        self._write_remote_host([{'repo': 'api', 'main': remote_cwd}])
        jar = self._enroll_and_unlock()
        target = 'ops@buildbox.example.com'
        remote_sock = '/run/user/1000/conveyor-term/tmux.sock'
        remote_sid = f'{ds.TERM_HOST_SESSION_PREFIX}ct-0123456789ab'
        ds._TERM_HOST_SOCK_CACHE[target] = remote_sock

        with mock.patch.object(ds, '_term_run_isolated_ssh') as run_ssh:
            run_ssh.return_value = subprocess.CompletedProcess([], 255, '', 'ssh: connect to host failed')
            r_ssh_err = dh.get(f'/api/terms/{remote_sid}/history', jar)
            self.assertEqual(r_ssh_err.status, 502)
            self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get(target), remote_sock)

            run_ssh.return_value = subprocess.CompletedProcess(
                [], 1, '', f'error connecting to {remote_sock} (No such file or directory)'
            )
            r_absent = dh.get(f'/api/terms/{remote_sid}/history', jar)
            self.assertEqual(r_absent.status, 503)
            self.assertNotIn(target, ds._TERM_HOST_SOCK_CACHE)

            big = ''.join(f'r-{i:04d}-' + ('z' * 5000) + '\n' for i in range(950))
            run_ssh.return_value = subprocess.CompletedProcess([], 0, f'{remote_sock}\n950\t0\t0\n{big}', '')
            r_cap = dh.get(f'/api/terms/{remote_sid}/history', jar)
            self.assertEqual(r_cap.status, 200)
            cap_data = r_cap.json()
            self.assertTrue(cap_data.get('truncated'))
            self.assertEqual((cap_data['historySize'], cap_data['alternateOn']), (950, False))
            self.assertNotIn('r-0000-', cap_data['lines'][0])
            self.assertTrue(cap_data['lines'][-1].startswith('r-0949-'))
            self.assertLessEqual(len(r_cap.text.encode('utf-8')), 4 * 1024 * 1024)
            self.assertEqual(ds._TERM_HOST_SOCK_CACHE.get(target), remote_sock)

        # Defensive UnicodeDecodeError handling in _term_run_isolated_ssh maps to 502 tmux-failed.
        with (mock.patch.object(ds, 'run_script', side_effect=UnicodeDecodeError('utf-8', b'\xff', 0, 1, 'bad')),
              self.assertRaises(ds.Refused) as ctx):
            ds._term_run_isolated_ssh(['ssh', target, 'true'], 5, 'remote conveyor-term history')
        self.assertEqual((ctx.exception.code, ctx.exception.reason), (502, 'tmux-failed'))

    def test_remote_ssh_argv_double_dash_and_attach_command_flags(self):
        # Bug (#3767): term_ssh_argv omitted `--` before target, and user-facing attachCommand baked
        # BatchMode=yes and EscapeChar=none into the interactive SSH command.
        sock = '/run/user/1000/conveyor-term/tmux.sock'
        target = 'ops@buildbox.example.com'
        ctl_argv = ds.term_ssh_argv(target, 'true', tty=False)
        self.assertEqual(ctl_argv[-3:], ['--', target, 'true'])
        att_argv = ds.term_ssh_tmux_argv(target, sock, ['attach-session', '-t', '=ct-1'], tty=True)
        self.assertEqual(att_argv[-3], '--')
        self.assertEqual(att_argv[-2], target)

        remote_cmd = ds.term_host_attach_command(target, sock, 'ct-0123456789ab')
        self.assertIsNotNone(remote_cmd)
        tokens = shlex.split(remote_cmd)
        self.assertEqual(tokens[:2], ['ssh', '-tt'])
        self.assertEqual(tokens[-3], '--')
        self.assertEqual(tokens[-2], target)
        opts = _opt_pairs(tokens)
        self.assertIn('ControlMaster=no', opts)
        self.assertIn('ControlPath=none', opts)
        self.assertNotIn('BatchMode=yes', opts)
        self.assertNotIn('EscapeChar=none', opts)
        for bad in FORBIDDEN_SSH_OPTS:
            self.assertNotIn(bad, opts)

    def test_remote_tmux_resolve_env_and_homebrew_fallbacks(self):
        # Bug (#3767): remote SSH tmux commands called bare `tmux` with no CONVEYOR_TERM_TMUX_BIN,
        # /opt/homebrew/bin/tmux, or /usr/local/bin/tmux fallback when Homebrew is off non-interactive PATH.
        sock = '/run/user/1000/conveyor-term/tmux.sock'
        argv = ds.term_ssh_tmux_argv('ops@buildbox.example.com', sock, ['list-sessions'])
        script = argv[-1]
        self.assertIn('CONVEYOR_TERM_TMUX_BIN', script)
        self.assertIn('/opt/homebrew/bin/tmux', script)
        self.assertIn('/usr/local/bin/tmux', script)
        self.assertLess(script.index('/opt/homebrew/bin/tmux'), script.index('/usr/local/bin/tmux'))

        d = self._short_dir('dtm.')
        env_bin = os.path.join(d, 'env-tmux')
        path_dir = os.path.join(d, 'pathbin')
        os.makedirs(path_dir)
        path_bin = os.path.join(path_dir, 'tmux')
        brew_bin = os.path.join(d, 'brew-tmux')
        local_bin = os.path.join(d, 'local-tmux')
        no_exec = os.path.join(d, 'noexec-tmux')
        for label, p, mode in (
            ('env', env_bin, 0o755),
            ('path', path_bin, 0o755),
            ('brew', brew_bin, 0o755),
            ('local', local_bin, 0o755),
            ('noexec', no_exec, 0o644),
        ):
            dh.write(p, f'#!/bin/sh\nprintf "{label}:%s\\n" "$*"\n', mode=mode)

        sys_path = os.environ.get('PATH', '')
        minimal_env = {'HOME': d, 'PATH': '/nonexistent'}
        # CONVEYOR_TERM_TMUX_BIN overrides PATH and Homebrew fallbacks.
        res = subprocess.run(['/bin/sh', '-c', script], env={**minimal_env, 'PATH': f'{path_dir}:{sys_path}',
                                                             'CONVEYOR_TERM_TMUX_BIN': env_bin},
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout.strip(), f'env:-N -S {sock} list-sessions')

        # Invalid or non-executable CONVEYOR_TERM_TMUX_BIN fails closed without falling back to PATH.
        for bad_bin, want_err in (
            ('relative/tmux', 'unsafe path'),
            ('/tmp/../tmux', 'unsafe path'),
            (no_exec, 'not executable'),
        ):
            res_bad = subprocess.run(['/bin/sh', '-c', script],
                                     env={**minimal_env, 'PATH': f'{path_dir}:{sys_path}',
                                          'CONVEYOR_TERM_TMUX_BIN': bad_bin},
                                     capture_output=True, text=True, check=False)
            self.assertEqual(res_bad.returncode, 1, f'expected rc=1 for {bad_bin!r}: {res_bad.stderr!r}')
            self.assertIn(want_err, res_bad.stderr)

        # PATH lookup runs when CONVEYOR_TERM_TMUX_BIN is unset.
        res_path = subprocess.run(['/bin/sh', '-c', script],
                                  env={**minimal_env, 'PATH': path_dir, 'CONVEYOR_TERM_TMUX_BIN': ''},
                                  capture_output=True, text=True, check=False)
        self.assertEqual(res_path.returncode, 0, res_path.stderr)
        self.assertEqual(res_path.stdout.strip(), f'path:-N -S {sock} list-sessions')

        # Execute the Homebrew/usr-local fallback loop using writable temp stand-ins for the two system paths.
        fb_script = (script
                     .replace('/opt/homebrew/bin/tmux', brew_bin)
                     .replace('/usr/local/bin/tmux', local_bin))
        res_brew = subprocess.run(['/bin/sh', '-c', fb_script], env=minimal_env,
                                  capture_output=True, text=True, check=False)
        self.assertEqual(res_brew.returncode, 0, res_brew.stderr)
        self.assertEqual(res_brew.stdout.strip(), f'brew:-N -S {sock} list-sessions')

        os.chmod(brew_bin, 0o644)
        res_local = subprocess.run(['/bin/sh', '-c', fb_script], env=minimal_env,
                                   capture_output=True, text=True, check=False)
        self.assertEqual(res_local.returncode, 0, res_local.stderr)
        self.assertEqual(res_local.stdout.strip(), f'local:-N -S {sock} list-sessions')

        # When nothing is found, exits 127 with a message mapped to 503 service-unavailable.
        os.chmod(local_bin, 0o644)
        res_miss = subprocess.run(['/bin/sh', '-c', fb_script], env=minimal_env,
                                  capture_output=True, text=True, check=False)
        self.assertEqual(res_miss.returncode, 127)
        with self.assertRaises(ds.Refused) as ctx:
            ds._term_host_check_rc(res_miss, None, 'ops@buildbox.example.com', 'fallback')
        self.assertEqual((ctx.exception.code, ctx.exception.reason), (503, 'service-unavailable'))

        # Cold socket+tmux helper also resolves tmux via the fallback snippet.
        cold_script = ds._term_host_sock_tmux_script(['list-sessions'])
        self.assertIn('CONVEYOR_TERM_TMUX_BIN', cold_script)
        self.assertIn('/opt/homebrew/bin/tmux', cold_script)
        self.assertIn('/usr/local/bin/tmux', cold_script)

    def test_remote_socket_probe_socket_dir_runtime_dir_and_safety(self):
        # Bug (#3767): remote socket probe ignored CONVEYOR_TERM_SOCKET_DIR and RUNTIME_DIRECTORY
        # and did not strip trailing slashes on XDG_RUNTIME_DIR or reject unsafe relative/.. paths.
        base = self._short_dir('dsd.')
        stub_bin = os.path.join(base, 'bin')
        sock_dir = os.path.join(base, 'sdir')
        rt_dir = os.path.join(base, 'rdir')
        rt_second = os.path.join(base, 'rdir2')
        xdg_base = os.path.join(base, 'xdg')
        xdg_ct = os.path.join(xdg_base, 'conveyor-term')
        for p in (stub_bin, sock_dir, rt_dir, rt_second, xdg_ct):
            os.makedirs(p, mode=0o700)
        dh.write(os.path.join(stub_bin, 'uname'), '#!/bin/sh\nprintf "Linux\\n"\n', mode=0o755)

        socks = {}
        servers = []
        for name, d in (('sdir', sock_dir), ('rdir', rt_dir), ('xdg', xdg_ct)):
            sp = os.path.join(d, 'tmux.sock')
            srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            srv.bind(sp)
            servers.append(srv)
            socks[name] = sp
        self.addCleanup(lambda: [s.close() for s in servers])

        clean_env = {
            k: v for k, v in os.environ.items()
            if k not in ('CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_SOCKET_DIR', 'XDG_RUNTIME_DIR', 'RUNTIME_DIRECTORY')
        }
        clean_env['PATH'] = f"{stub_bin}:{clean_env.get('PATH', '')}"

        def probe(**extra):
            return subprocess.run(['sh', '-c', ds._TERM_REMOTE_SOCK_PROBE_SCRIPT],
                                  env={**clean_env, **extra}, capture_output=True, text=True, check=False)

        # CONVEYOR_TERM_SOCKET_DIR strips trailing slashes and beats XDG_RUNTIME_DIR and RUNTIME_DIRECTORY.
        r1 = probe(CONVEYOR_TERM_SOCKET_DIR=f'{sock_dir}///', XDG_RUNTIME_DIR=xdg_base, RUNTIME_DIRECTORY=rt_dir)
        self.assertEqual((r1.returncode, r1.stdout.strip()), (0, socks['sdir']), r1.stderr)

        # CONVEYOR_TERM_SOCKET still beats CONVEYOR_TERM_SOCKET_DIR.
        r2 = probe(CONVEYOR_TERM_SOCKET=socks['rdir'], CONVEYOR_TERM_SOCKET_DIR=sock_dir)
        self.assertEqual((r2.returncode, r2.stdout.strip()), (0, socks['rdir']), r2.stderr)

        # RUNTIME_DIRECTORY uses first colon segment and strips trailing slashes when XDG_RUNTIME_DIR is unset.
        r3 = probe(RUNTIME_DIRECTORY=f'{rt_dir}//:{rt_second}')
        self.assertEqual((r3.returncode, r3.stdout.strip()), (0, socks['rdir']), r3.stderr)

        # XDG_RUNTIME_DIR strips trailing slashes and beats RUNTIME_DIRECTORY.
        r4 = probe(XDG_RUNTIME_DIR=f'{xdg_base}//', RUNTIME_DIRECTORY=rt_dir)
        self.assertEqual((r4.returncode, r4.stdout.strip()), (0, socks['xdg']), r4.stderr)

        # Unsafe relative or traversal paths are rejected.
        for bad_var, bad_val in (
            ('CONVEYOR_TERM_SOCKET_DIR', 'relative/dir'),
            ('CONVEYOR_TERM_SOCKET_DIR', '/tmp/../etc'),
            ('RUNTIME_DIRECTORY', 'relative/dir'),
            ('RUNTIME_DIRECTORY', '/tmp/../etc:/ok'),
            ('CONVEYOR_TERM_SOCKET', 'relative/tmux.sock'),
        ):
            r_bad = probe(**{bad_var: bad_val})
            self.assertEqual(r_bad.returncode, 1, f'expected rc=1 for {bad_var}={bad_val!r}: {r_bad.stdout!r}')
            self.assertIn('unsafe path', r_bad.stderr)


if __name__ == '__main__':
    unittest.main()
