# SPDX-License-Identifier: Apache-2.0
"""Tests for dashboard_service.sh cli_versions_collect() invoked through dashboard.sh --update:
checkout-mode and installed-mode update(), conveyor.sh clis check --json (no --force or --cached),
6-hour cache expiry triggering upstream lookup, 3600 s failure backoff in $CACHE/cli-versions-failed-at,
outputTail stripping and shared dashboard_clis.py payload ordering, silent timeout rc preservation,
and temp-dir cleanup on SIGTERM."""
import copy
import datetime
import json
import os
import shutil
import signal
import stat
import subprocess
import tempfile
import unittest

SCRIPTS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TAIL_HOST = 'upgraded claude 1.0.0 -> 1.1.0\nAuthorization: Bearer [REDACTED]\n'
TAIL_LOCAL = 'upgraded codex 0.1.0 -> 0.2.0\n'


def _read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def _write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)


def _write_exec(path, body):
    _write(path, body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)


def _has_output_tail(obj):
    if isinstance(obj, dict):
        return 'outputTail' in obj or any(_has_output_tail(v) for v in obj.values())
    if isinstance(obj, list):
        return any(_has_output_tail(v) for v in obj)
    return False


def _status(*, checked_at, claude_ver, codex_ver, opencode_ver, worker, history):
    return {
        'checkedAt': checked_at,
        'pathSource': 'machine-service',
        'effectivePath': '/usr/local/bin:/usr/bin',
        'busyUnknown': False,
        'clis': {
            'claude': {
                'cli': 'claude', 'bin': 'claude', 'path': '/usr/local/bin/claude',
                'version': claude_ver, 'latest': '1.1.0', 'state': 'up-to-date',
                'belowMinimum': False, 'method': 'npm', 'canUpdate': True,
                'busyCards': [], 'busyProcesses': [],
            },
            'codex': {
                'cli': 'codex', 'bin': 'codex', 'path': '/usr/local/bin/codex',
                'version': codex_ver, 'latest': '0.2.0', 'state': 'up-to-date',
                'belowMinimum': False, 'method': 'npm', 'canUpdate': True,
                'busyCards': [], 'busyProcesses': [],
            },
            'opencode': {
                'cli': 'opencode', 'bin': 'opencode',
                'path': '/usr/local/bin/opencode' if opencode_ver else None,
                'version': opencode_ver, 'latest': '2.0.1',
                'state': 'up-to-date' if opencode_ver else 'not-installed',
                'belowMinimum': False, 'method': 'npm', 'canUpdate': opencode_ver is not None,
                'busyCards': [], 'busyProcesses': [],
            },
        },
        'worker': copy.deepcopy(worker),
        'history': copy.deepcopy(history),
    }


def _host_fixture():
    return _status(
        checked_at='2026-12-23T18:05:00Z',
        claude_ver='1.1.0',
        codex_ver='0.2.0',
        opencode_ver='2.0.1',
        worker={
            'jobId': 'cu-host-1', 'cli': 'claude', 'state': 'updating',
            'fromVersion': '1.0.0', 'toVersion': None, 'outputTail': TAIL_HOST,
        },
        history=[{
            'jobId': 'cu-host-0', 'ts': '2026-12-23T17:00:00Z', 'cli': 'claude',
            'fromVersion': '1.0.0', 'toVersion': '1.1.0', 'status': 'done',
            'smokeOk': True, 'outputTail': TAIL_HOST,
        }],
    )


def _local_fixture():
    return _status(
        checked_at='2026-12-23T18:10:00Z',
        claude_ver='1.0.5',
        codex_ver='0.2.0',
        opencode_ver=None,
        worker={
            'jobId': 'cu-local-1', 'cli': 'codex', 'state': 'updating',
            'fromVersion': '0.1.0', 'toVersion': None, 'outputTail': TAIL_LOCAL,
        },
        history=[{
            'jobId': 'cu-local-0', 'ts': '2026-12-23T17:30:00Z', 'cli': 'codex',
            'fromVersion': '0.1.0', 'toVersion': '0.2.0', 'status': 'done',
            'smokeOk': True, 'outputTail': TAIL_LOCAL,
        }],
    )


class ClisCollector(unittest.TestCase):
    """Tests for dashboard_service.sh cli_versions_collect() invoked through dashboard.sh --update."""

    _DASH_SCRIPTS = (
        'dashboard.sh', 'dashboard_clis.py', 'dashboard_panels.sh', 'dashboard_panels_history.sh',
        'dashboard_service.sh', 'dashboard_ssh.sh', 'hostfile.sh',
    )
    _COPIED_LIBS = ('ghremote.sh', 'heals.sh', 'hostlocal.sh', 'portable.sh')
    _NOW = 1798050000  # 2026-12-23T18:20:00Z

    def _copy_board(self, root):
        scr_dst = os.path.join(root, '.claude', 'scripts')
        lib_dst = os.path.join(root, 'conveyor', 'lib')
        os.makedirs(scr_dst, exist_ok=True)
        os.makedirs(lib_dst, exist_ok=True)
        for name in self._DASH_SCRIPTS:
            shutil.copy2(os.path.join(SCRIPTS, name), os.path.join(scr_dst, name))
        repo_root = os.path.dirname(os.path.dirname(SCRIPTS))
        for name in self._COPIED_LIBS:
            shutil.copy2(os.path.join(repo_root, 'conveyor', 'lib', name), os.path.join(lib_dst, name))

    def _init_git_repo(self, path):
        os.makedirs(path, exist_ok=True)
        for args in (
            ['init', '-q', '-b', 'main', path],
            ['-C', path, 'config', 'user.name', 'test'],
            ['-C', path, 'config', 'user.email', 'test@example.com'],
        ):
            subprocess.run(['git', *args], check=True)
        _write(os.path.join(path, 'a.txt'), 'base\n')
        subprocess.run(['git', '-C', path, 'add', '.'], check=True)
        subprocess.run(['git', '-C', path, 'commit', '-qm', 'base'], check=True)

    def _setup_fixture(self):
        td = tempfile.mkdtemp(prefix='clis-collector-')
        self.addCleanup(shutil.rmtree, td, True)
        self.td = td
        self.home = os.path.join(td, 'home')
        self.xdg_cfg = os.path.join(td, 'xdg-cfg')
        self.xdg_cache = os.path.join(td, 'xdg-cache')
        self.out = os.path.join(td, 'out')
        self.cache = os.path.join(self.out, 'cache')
        self.bin = os.path.join(td, 'bin')
        self.proj = os.path.join(td, 'proj')
        self.inst = os.path.join(td, 'versions', 'a' * 40)
        self.conv_log = os.path.join(td, 'conv.log')
        self.ssh_log = os.path.join(td, 'ssh.log')
        self.fixture_json = os.path.join(td, 'host-clis.json')
        for p in (self.home, os.path.join(self.xdg_cfg, 'conveyor'), self.xdg_cache, self.cache, self.bin):
            os.makedirs(p, exist_ok=True)
        self._init_git_repo(self.proj)
        origin = os.path.join(td, 'origin.git')
        subprocess.run(['git', 'clone', '-q', '--bare', self.proj, origin], check=True)
        subprocess.run(['git', '-C', self.proj, 'remote', 'add', 'origin', origin], check=True)
        subprocess.run(['git', '-C', self.proj, 'fetch', '-q', 'origin'], check=True)
        os.makedirs(os.path.join(self.proj, '.claude', 'dashboard'), exist_ok=True)
        self._copy_board(self.proj)
        self._copy_board(self.inst)
        # stub: deterministic date +%s for 3600 s backoff assertions without wall-clock sleeps.
        real_date = shutil.which('date')
        _write_exec(
            os.path.join(self.bin, 'date'),
            f'#!/usr/bin/env bash\nif [ "${{1:-}}" = "+%s" ] && [ -n "${{CV_NOW:-}}" ]; then '
            f'printf "%s\\n" "$CV_NOW"; exit 0; fi\nexec "{real_date}" "$@"\n',
        )
        # stub: fake conveyor.sh recording exact args and serving fixture JSON for clis check / self-update.
        conv_body = f'''#!/usr/bin/env bash
printf '%s\\n' "$*" >> "{self.conv_log}"
case "${{1:-}} ${{2:-}}" in
  "clis check")
    [ "${{CV_RC:-0}}" -eq 0 ] || {{ [ -n "${{CV_QUIET:-}}" ] || echo "clis check boom" >&2; exit "$CV_RC"; }}
    cat "{self.fixture_json}" ;;
  "self-update status")
    printf '%s\\n' '{{"running":{{"version":"1.0.0","commit":"{"a" * 40}"}},"policy":{{"mode":"off","channel":"releases","when":"idle","windowUtc":"03:00-05:00"}},"projects":[]}}' ;;
  "self-update check")
    printf '%s\\n' '{{"checkedAt":"2026-12-23T18:00:00Z","channel":"releases","latest":null,"error":null}}' ;;
  *) exit 99 ;;
esac
'''
        for root in (self.proj, self.inst):
            _write_exec(os.path.join(root, 'conveyor', 'conveyor.sh'), conv_body)
        _write(os.path.join(self.xdg_cfg, 'conveyor', 'host.json'), '{}\n')
        _write(self.fixture_json, json.dumps(_host_fixture()))

    def _run_env(self, now=None, extra_env=None):
        env = dict(os.environ)
        env.pop('CONVEYOR_HOOK_FIRE_LOG', None)
        env.pop('XDG_DATA_HOME', None)
        env.update({
            'HOME': self.home, 'XDG_CONFIG_HOME': self.xdg_cfg, 'XDG_CACHE_HOME': self.xdg_cache,
            'PATH': f'{self.bin}:{env.get("PATH", "")}', 'CONVEYOR_HOST_OS': 'Linux',
            'CONVEYOR_MAIN': self.proj, 'CONVEYOR_DASHBOARD_DIR': self.out,
            'CV_NOW': str(self._NOW if now is None else now),
        })
        if extra_env:
            env.update(extra_env)
        return env

    def _run_update(self, root, now=None, extra_env=None):
        if os.path.exists(self.conv_log):
            os.remove(self.conv_log)
        if os.path.exists(self.ssh_log):
            os.remove(self.ssh_log)
        script = os.path.join(root, '.claude', 'scripts', 'dashboard.sh')
        return subprocess.run(
            ['bash', script, '--update'], env=self._run_env(now, extra_env),
            capture_output=True, text=True, timeout=60, check=False,
        )

    def _read_lines(self, path):
        if not os.path.exists(path):
            return []
        return _read(path).splitlines()

    def test_checkout_and_installed_update_invoke_clis_check_and_strip_output_tail(self):
        # Bug caught: cli_versions_collect() missing from either checkout-mode or installed-mode update(),
        # passing --force or --cached, leaking outputTail into $OUT/cli-versions.json, or leaving temp files.
        self._setup_fixture()
        cv_path = os.path.join(self.out, 'cli-versions.json')
        for mode, root, expect_self_upd in (('checkout', self.proj, False), ('installed', self.inst, True)):
            if os.path.exists(cv_path):
                os.remove(cv_path)
            res = self._run_update(root)
            self.assertEqual(res.returncode, 0, f'{mode}: {res.stderr}')
            calls = self._read_lines(self.conv_log)
            self.assertIn('clis check --json', calls, f'{mode}: {calls}')
            for c in calls:
                if c.startswith('clis '):
                    self.assertNotIn('--force', c)
                    self.assertNotIn('--cached', c)
            has_self_upd = any(c.startswith('self-update ') for c in calls)
            self.assertEqual(has_self_upd, expect_self_upd, f'{mode}: {calls}')
            saved = json.loads(_read(cv_path))
            self.assertFalse(saved['twoMachine'])
            self.assertIsNone(saved['local'])
            self.assertEqual(saved['host']['clis']['claude']['version'], '1.1.0')
            self.assertEqual(saved['history'][0]['machine'], 'host')
            self.assertFalse(_has_output_tail(saved), f'{mode}: outputTail leaked: {saved}')
            leftovers = [n for n in os.listdir(self.out) if n.startswith(('.run.', '.cli-ver'))]
            self.assertEqual(leftovers, [], f'{mode}: leftover temp files: {leftovers}')

    def test_symlink_cli_versions_is_refused(self):
        # Bug caught: cli_versions_collect() following or overwriting a symlinked $OUT/cli-versions.json.
        self._setup_fixture()
        target = os.path.join(self.td, 'keep.json')
        _write(target, '{"keep":true}\n')
        cv_path = os.path.join(self.out, 'cli-versions.json')
        os.symlink(target, cv_path)
        res = self._run_update(self.proj)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('refusing symlink', res.stderr)
        self.assertTrue(os.path.islink(cv_path))
        self.assertEqual(_read(target), '{"keep":true}\n')
        self.assertEqual(self._read_lines(self.conv_log), [])

    def test_two_machine_ssh_uses_portable_path_and_partial_local_failure_backs_off(self):
        # Bug caught: remote SSH clis check omitting portable.sh/p_path, skipping local probe, miscomputing
        # drift/history, leaking outputTail, or clobbering cli-versions.json on partial local failure.
        self._setup_fixture()
        _write(
            os.path.join(self.xdg_cfg, 'conveyor', 'host.json'),
            json.dumps({'host': 'buildbox', 'main': '/remote/main', 'ssh': 'user@buildbox'}),
        )
        host_json = os.path.join(self.td, 'remote-host.json')
        _write(host_json, json.dumps(_host_fixture()))
        _write(self.fixture_json, json.dumps(_local_fixture()))
        # stub: fake ssh logging remote command and returning host fixture without network access.
        _write_exec(os.path.join(self.bin, 'ssh'),
                    f'#!/usr/bin/env bash\nprintf "%s\\n" "${{@: -1}}" >> "{self.ssh_log}"\ncat "{host_json}"\n')
        res = self._run_update(self.proj)
        self.assertEqual(res.returncode, 0, res.stderr)
        ssh_cmds = self._read_lines(self.ssh_log)
        self.assertEqual(len(ssh_cmds), 1)
        for token in ('/remote/main/conveyor/lib/portable.sh', 'p_path', 'clis check --json'):
            self.assertIn(token, ssh_cmds[0])
        for banned in ('--force', '--cached'):
            self.assertNotIn(banned, ssh_cmds[0])
        self.assertIn('clis check --json', self._read_lines(self.conv_log))

        cv_path = os.path.join(self.out, 'cli-versions.json')
        saved = json.loads(_read(cv_path))
        self.assertTrue(saved['twoMachine'])
        self.assertEqual(saved['checkedAt'], '2026-12-23T18:10:00Z')
        self.assertEqual([e['machine'] for e in saved['history']], ['local', 'host'])
        self.assertEqual(saved['drift']['clis']['claude'], {'host': '1.1.0', 'local': '1.0.5'})
        self.assertFalse(_has_output_tail(saved))

        # Partial local failure keeps prior cli-versions.json and writes 3600 s backoff stamp.
        prev = _read(cv_path)
        res2 = self._run_update(self.proj, now=self._NOW + 10, extra_env={'CV_RC': '1'})
        self.assertEqual(res2.returncode, 0, res2.stderr)
        self.assertEqual(_read(cv_path), prev)
        stamp = os.path.join(self.cache, 'cli-versions-failed-at')
        self.assertEqual(_read(stamp).strip(), str(self._NOW + 10))

    def test_expired_six_hour_cache_triggers_upstream_lookup(self):
        # Bug caught: double 6-hour gate in dashboard_service.sh suppressing conveyor.sh clis check --json
        # after the engine's 21600 s cache in $XDG_CACHE_HOME/conveyor/cli-versions.json expires.
        self._setup_fixture()
        real_root = os.path.dirname(os.path.dirname(SCRIPTS))
        curl_log = os.path.join(self.td, 'curl.log')
        # stub: fake curl serving npm metadata so the real clis check --json performs an offline lookup.
        _write_exec(os.path.join(self.bin, 'curl'),
                    f'#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "{curl_log}"\nprintf \'{{"version":"2.1.340"}}\\n\'\n')
        # stub: fake claude binary detected by real req_state/cu_check inside conveyor.sh.
        _write_exec(os.path.join(self.bin, 'claude'),
                    '#!/usr/bin/env bash\n[ "${1:-}" = "--version" ] && { echo "2.1.334 (Claude Code)"; exit 0; }\n'
                    'echo "-p --output-format --resume"\n')
        eng_cache = os.path.join(self.xdg_cache, 'conveyor', 'cli-versions.json')
        now_epoch = int(datetime.datetime.now(datetime.UTC).timestamp())
        expired_ts = datetime.datetime.fromtimestamp(now_epoch - 21601, datetime.UTC).strftime('%Y-%m-%dT%H:%M:%SZ')
        _write(eng_cache, json.dumps({
            'checkedAt': expired_ts,
            'entries': {'claude': {'latest': '2.1.330', 'source': 'npm', 'error': None}},
        }))
        # Seed a fresh Board-side cli-versions.json to prove cli_versions_collect() has no second 6h gate.
        cv_path = os.path.join(self.out, 'cli-versions.json')
        _write(cv_path, json.dumps({'twoMachine': False, 'checkedAt': '2099-01-01T00:00:00Z', 'host': _host_fixture(), 'local': None}))
        # Point proj/conveyor at the real engine so clis check --json exercises the real 21600 s TTL.
        shutil.rmtree(os.path.join(self.proj, 'conveyor'))
        os.symlink(os.path.join(real_root, 'conveyor'), os.path.join(self.proj, 'conveyor'))
        res = self._run_update(self.proj, now=now_epoch)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(self._read_lines(curl_log), 'expired 6h cache did not trigger upstream curl lookup')
        saved = json.loads(_read(cv_path))
        self.assertEqual(saved['host']['clis']['claude']['latest'], '2.1.340')
        self.assertFalse(saved['host']['cacheHit'])
        # Only the complete handoff catches a collected update that never reaches the view or its next poll.
        # Isolate dashboard_handlers' Board virtualenv and process-wide server fixture from the collector.
        subprocess.run(['python3', os.path.join(SCRIPTS, '__tests__', 'dashboard_clis_chain.py'), cv_path],
                       check=True, timeout=30)

    def test_failure_backoff_3600s_future_stamp_and_invalid_json(self):
        # Bug caught: missing/short 3600 s backoff in $CACHE/cli-versions-failed-at, failing to retry or clear
        # at 3600 s, blocking on a future stamp, or clobbering cli-versions.json on malformed JSON.
        self._setup_fixture()
        cv_path = os.path.join(self.out, 'cli-versions.json')
        stamp = os.path.join(self.cache, 'cli-versions-failed-at')
        _write(cv_path, '{"sentinel":"prev"}\n')

        # 1. Failure writes backoff stamp and preserves prior file.
        res = self._run_update(self.proj, now=self._NOW, extra_env={'CV_RC': '1'})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(_read(stamp).strip(), str(self._NOW))
        self.assertEqual(_read(cv_path), '{"sentinel":"prev"}\n')

        # 2. At +3599 s: still backed off, conveyor.sh clis check is not called.
        res = self._run_update(self.proj, now=self._NOW + 3599)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self._read_lines(self.conv_log), [])

        # 3. At +3600 s: retries, succeeds, clears stamp, and writes new file.
        res = self._run_update(self.proj, now=self._NOW + 3600)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('clis check --json', self._read_lines(self.conv_log))
        self.assertFalse(os.path.exists(stamp))
        good = _read(cv_path)
        self.assertEqual(json.loads(good)['host']['clis']['claude']['version'], '1.1.0')

        # 4. Future stamp is treated as expired, retries, and clears stamp.
        _write(stamp, f'{self._NOW + 9999}\n')
        res = self._run_update(self.proj, now=self._NOW)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('clis check --json', self._read_lines(self.conv_log))
        self.assertFalse(os.path.exists(stamp))

        # 5. Malformed JSON (exit 0, clis not an object) preserves prior file and stamps backoff.
        _write(self.fixture_json, '{"clis": []}\n')
        res = self._run_update(self.proj, now=self._NOW + 5)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(_read(cv_path), good)
        self.assertEqual(_read(stamp).strip(), str(self._NOW + 5))

    def test_equal_history_ts_matches_server_order_and_timeout_logs_reason(self):
        # E1: collector and GET /api/clis must share dashboard_clis.py so equal-ts history keeps host before local.
        # E2: failed onhost exit 124 (silent timeout) on host or local must preserve rc so hostwhy logs "no answer in".
        self._setup_fixture()
        _write(
            os.path.join(self.xdg_cfg, 'conveyor', 'host.json'),
            json.dumps({'host': 'buildbox', 'main': '/remote/main', 'ssh': 'user@buildbox'}),
        )
        same_ts = '2026-12-23T17:45:00Z'
        host_fx = _host_fixture()
        local_fx = _local_fixture()
        host_fx['history'][0]['ts'] = same_ts
        local_fx['history'][0]['ts'] = same_ts
        host_json = os.path.join(self.td, 'remote-host.json')
        _write(host_json, json.dumps(host_fx))
        _write(self.fixture_json, json.dumps(local_fx))
        # stub: fake ssh supporting silent exit 124 timeout simulation without waiting SSH_LIMIT.
        _write_exec(
            os.path.join(self.bin, 'ssh'),
            f'#!/usr/bin/env bash\n[ "${{SSH_RC:-0}}" -eq 0 ] || exit "$SSH_RC"\ncat "{host_json}"\n',
        )
        res = self._run_update(self.proj, now=self._NOW)
        self.assertEqual(res.returncode, 0, res.stderr)
        saved = json.loads(_read(os.path.join(self.out, 'cli-versions.json')))
        self.assertEqual([e['machine'] for e in saved['history']], ['host', 'local'])
        self.assertFalse(_has_output_tail(saved))

        # Silent timeout (exit 124) on host must log "no answer in 60 s", not an empty reason.
        res_ht = self._run_update(self.proj, now=self._NOW + 3700, extra_env={'SSH_RC': '124'})
        self.assertEqual(res_ht.returncode, 0, res_ht.stderr)
        self.assertIn('cli versions check failed on buildbox: no answer in 60 s', res_ht.stderr)

        # Silent timeout (exit 124) on local must log "no answer in 60 s", not an empty reason.
        res_lt = self._run_update(self.proj, now=self._NOW + 7400, extra_env={'CV_RC': '124', 'CV_QUIET': '1'})
        self.assertEqual(res_lt.returncode, 0, res_lt.stderr)
        self.assertIn('cli versions check failed on local: no answer in 60 s', res_lt.stderr)

    def test_term_during_check_removes_temp_dir(self):
        # E3: stopping dashboard.sh --update with SIGTERM while onhost waits must delete its temp folder via cleanup().
        self._setup_fixture()
        _write(
            os.path.join(self.xdg_cfg, 'conveyor', 'host.json'),
            json.dumps({'host': 'buildbox', 'main': '/remote/main', 'ssh': 'user@buildbox'}),
        )
        ready = os.path.join(self.td, 'ssh-ready.fifo')
        gate = os.path.join(self.td, 'ssh-gate.fifo')
        os.mkfifo(ready)
        os.mkfifo(gate)
        # stub: publish own pid over FIFO then block on gate FIFO; GNU timeout runs ssh in its own pgid so the test
        # signals both dashboard.sh and ssh like systemd cgroup shutdown.
        _write_exec(
            os.path.join(self.bin, 'ssh'),
            f'#!/usr/bin/env bash\nprintf "%s\\n" "$$" > "{ready}"\nexec cat "{gate}"\n',
        )
        script = os.path.join(self.proj, '.claude', 'scripts', 'dashboard.sh')
        proc = subprocess.Popen(
            ['bash', script, '--update'], env=self._run_env(),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True,
        )
        ssh_pid = None
        try:
            with open(ready, encoding='utf-8') as f:
                ssh_pid = int(f.readline().strip())
            os.killpg(proc.pid, signal.SIGTERM)
            os.kill(ssh_pid, signal.SIGTERM)
            _out, err = proc.communicate(timeout=10)
        finally:
            if ssh_pid is not None:
                try:
                    os.kill(ssh_pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.communicate(timeout=5)
            try:
                fd = os.open(gate, os.O_WRONLY | os.O_NONBLOCK)
                os.close(fd)
            except OSError:
                pass
        self.assertEqual(proc.returncode, 143, f'expected TERM exit 143, got {proc.returncode}: {err}')
        self.assertNotIn('cli versions check failed', err)
        leftovers = [n for n in os.listdir(self.out) if n.startswith(('.run.', '.cli-ver'))]
        self.assertEqual(leftovers, [], f'leftover temp dirs after SIGTERM: {leftovers}')


if __name__ == '__main__':
    unittest.main()
