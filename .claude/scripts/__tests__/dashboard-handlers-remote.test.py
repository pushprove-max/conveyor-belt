# SPDX-License-Identifier: Apache-2.0
"""Managed Tailscale Serve backend, exact remote-origin allowlisting, uninstall cleanup,
and 8-character QR device pairing API (dashboard_server_remote.py), tested through
dashboard_server.py's handler in this process (dashboard_handlers.py)."""
import hashlib
import json
import os
import re
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import (
    AU,
    AUTH,
    LOG,
    PORT,
    PW,
    ROOT,
    M,
    U,
    ds,
    enable_mfa,
    next_totp,
)

FQDN = 'box.tail1234.ts.net'
ORIGIN_443 = f'https://{FQDN}'
ORIGIN_8443 = f'https://{FQDN}:8443'
TS_BIN = '/usr/local/bin/tailscale'
CROCKFORD_RE = re.compile(r'^[0-9A-HJKMNP-TV-Z]{8}$')
PW2 = 'ana horse battery'


def ts_status_json(state='Running', dns=f'{FQDN}.', magic=True, certs=(FQDN,)):
    return json.dumps({
        'BackendState': state,
        'Self': {'DNSName': dns},
        'CurrentTailnet': {'MagicDNSEnabled': magic},
        'CertDomains': list(certs),
    })


def serve_owned(port=443, host=FQDN, board_port=PORT):
    return {
        'TCP': {str(port): {'HTTPS': True}},
        'Web': {
            f'{host}:{port}': {
                'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{board_port}'}},
            },
        },
    }


def make_ts_runner(status_out=None, serve_out='{}', serve_rc=0, serve_err='', off_rc=0, off_err=''):
    """Build a fake _run_ts callable that records argv and returns deterministic CompletedProcess results."""
    calls = []
    status_text = ts_status_json() if status_out is None else (
        status_out if isinstance(status_out, str) else json.dumps(status_out)
    )
    serve_text = serve_out if isinstance(serve_out, str) else json.dumps(serve_out)

    def _runner(ts_path, args, timeout=15):
        calls.append((ts_path, list(args)))
        if args == ['status', '--json']:
            return subprocess.CompletedProcess([ts_path, *args], 0, status_text, '')
        if args == ['serve', 'status', '--json']:
            return subprocess.CompletedProcess([ts_path, *args], 0, serve_text, '')
        if len(args) == 3 and args[0] == 'serve' and args[1].startswith('--https=') and args[2] == 'off':
            return subprocess.CompletedProcess([ts_path, *args], off_rc, '', off_err)
        if args[:1] == ['serve'] and '--bg' in args:
            return subprocess.CompletedProcess([ts_path, *args], serve_rc, '', serve_err)
        raise AssertionError(f'unexpected tailscale call: {args!r}')

    return _runner, calls


def audit_rows():
    return [json.loads(line) for line in dh.lines(AU)]


def clear_pairing_state():
    ds.clear_pairing()


def write_tailscale_stub(path, serve_status, log_path):
    """Write an executable tailscale stub for uninstall() shell tests."""
    # stub: records tailscale invocations and returns canned serve status JSON without touching a real daemon.
    script = f"""#!/usr/bin/env bash
printf '%s\\n' "$*" >> {json.dumps(log_path)}
if [[ "$*" == "serve status --json" ]]; then
  cat <<'JSON'
{json.dumps(serve_status)}
JSON
  exit 0
fi
if [[ "$1" == "serve" && "$2" == --https=* && "$3" == "off" ]]; then
  exit 0
fi
exit 1
"""
    dh.write(path, script, 0o755)


class RemoteServeAndPairing(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        clear_pairing_state()
        self.adm = dh.login(label='admin-remote')[1]

    def tearDown(self):
        clear_pairing_state()

    def _enable_remote(self, port=443, serve_out='{}'):
        runner, calls = make_ts_runner(serve_out=serve_out)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner), \
                mock.patch.object(ds._remote, '_probe_isolation', return_value=('status', 401)):
            r = dh.post('/api/remote', {'action': 'enable', 'allowPort8443': port == 8443}, self.adm)
        self.assertEqual(r.status, 200, repr(r))
        return r.json(), calls

    # --- CLI discovery & status parsing ---

    def test_status_requires_admin_and_discovers_fallback_paths(self):
        # Bug: GET /api/remote exposes tailnet DNS/serve topology to logged-out users or members, or misses fallback install paths.
        self.assertEqual(dh.get('/api/remote', None).status, 401)
        add = dh.post('/users', {'action': 'add', 'user': 'ana', 'role': 'member', 'as': dh.as_of(self.adm)}, self.adm)
        self.assertEqual(add.status, 200, repr(add))
        self.assertEqual(dh.post('/setup', {'token': add.json()['link'][len('/setup#'):], 'password': PW2}).status, 200)
        mem = dh.login(user='ana', password=PW2)[1]
        self.assertEqual(dh.get('/api/remote', mem).status, 403)

        # Fallback path discovery checks /usr/local/bin, /opt/homebrew/bin, and macOS app bundle when not in PATH.
        mac_path = '/Applications/Tailscale.app/Contents/MacOS/Tailscale'
        with mock.patch.object(ds._remote_install.shutil, 'which', return_value=None), \
                mock.patch.object(ds._remote.os.path, 'isfile', side_effect=lambda p: p == mac_path), \
                mock.patch.object(ds._remote.os, 'access', return_value=True):
            self.assertEqual(ds.find_tailscale(), mac_path)

        # Missing CLI reports installed: false cleanly.
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=None):
            r = dh.get('/api/remote', self.adm)
        self.assertEqual(r.status, 200)
        self.assertFalse(r.json()['installed'])
        self.assertFalse(r.json()['ready'])

    def test_status_parses_readiness_foreground_conflicts_funnel_and_tcp_forward(self):
        # Bug: status parser ignores trailing dot on DNSName, misses Foreground serve maps, or hides Funnel/raw --tcp forwards.
        serve_map = {
            'TCP': {'443': {'HTTPS': True}, '9000': {'TCPForward': f'127.0.0.1:{PORT}'}},
            'Web': {f'{FQDN}:443': {'Handlers': {'/': {'Proxy': 'http://127.0.0.1:3000'}}}},
            'AllowFunnel': {f'{FQDN}:443': True},
            'Foreground': {
                'fg-1': {
                    'TCP': {'8443': {'HTTPS': True}},
                    'Web': {f'{FQDN}:8443': {'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{PORT}'}}}},
                },
            },
        }
        runner, _ = make_ts_runner(
            status_out=ts_status_json(state='Running', dns=f' {FQDN.upper()}. ', magic=True, certs=(f'{FQDN}.',)),
            serve_out=serve_map,
        )
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            data = dh.get('/api/remote', self.adm).json()

        self.assertTrue(data['ready'])
        self.assertEqual(data['fqdn'], FQDN)
        self.assertTrue(data['magicDns'])
        self.assertTrue(data['certReady'])
        self.assertTrue(data['funnelActive'])
        self.assertTrue(data['tcpForwardAlert'])
        self.assertEqual(data['ports']['443']['status'], 'funnel')
        # Foreground handler is never treated as our managed --bg owned port.
        self.assertEqual(data['ports']['8443']['status'], 'conflict')
        self.assertIsNone(data['ownedPort'])

    def test_status_surfaces_serve_and_status_errors_without_hiding(self):
        # Bug: failed or invalid JSON from tailscale status/serve is silently defaulted to ready/free.
        def _bad(ts_path, args, timeout=15):
            if args == ['status', '--json']:
                return subprocess.CompletedProcess([ts_path, *args], 1, '', 'daemon stopped')
            return subprocess.CompletedProcess([ts_path, *args], 0, 'not-json', '')

        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=_bad):
            data = dh.get('/api/remote', self.adm).json()
        self.assertFalse(data['ready'])
        self.assertIn('daemon stopped', data['statusError'])
        self.assertIn('invalid JSON', data['serveError'])

    # --- Managed Serve enable/disable & forged-Host probe ---

    def test_enable_busy_443_requires_opt_in_8443_and_refuses_both_busy(self):
        # Bug: enable overwrites an occupied 443 handler, calls serve reset, or switches to 8443 without allowPort8443.
        busy_443 = {
            'TCP': {'443': {'HTTPS': True}},
            'Web': {f'{FQDN}:443': {'Handlers': {'/': {'Proxy': 'http://127.0.0.1:3000'}}}},
        }
        runner, calls = make_ts_runner(serve_out=busy_443)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            r409 = dh.post('/api/remote', {'action': 'enable'}, self.adm)
        self.assertEqual((r409.status, r409.json().get('portConflict')), (409, 443))
        self.assertFalse(any('--bg' in a or 'reset' in a for _, a in calls))

        # Opt-in allowPort8443 selects :8443 and saves remote origin with :8443.
        runner, calls = make_ts_runner(serve_out=busy_443)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner), \
                mock.patch.object(ds._remote, '_probe_isolation', return_value=('status', 401)):
            r200 = dh.post('/api/remote', {'action': 'enable', 'allowPort8443': True}, self.adm)
        self.assertEqual(r200.status, 200, repr(r200))
        self.assertEqual((r200.json()['origin'], r200.json()['port']), (ORIGIN_8443, 8443))
        self.assertIn((TS_BIN, ['serve', '--bg', '--yes', '--https=8443', f'https+insecure://127.0.0.1:{PORT}']), calls)
        self.assertEqual(dh.store().get('remote'), {'origin': ORIGIN_8443, 'port': 8443})

        # Both 443 and 8443 busy -> 409, never path prefixes or serve reset.
        both_busy = {
            'TCP': {'443': {'HTTPS': True}, '8443': {'HTTPS': True}},
            'Web': {
                f'{FQDN}:443': {'Handlers': {'/': {'Proxy': 'http://127.0.0.1:3000'}}},
                f'{FQDN}:8443': {'Handlers': {'/': {'Proxy': 'http://127.0.0.1:3001'}}},
            },
        }
        runner, calls = make_ts_runner(serve_out=both_busy)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            rboth = dh.post('/api/remote', {'action': 'enable', 'allowPort8443': True}, self.adm)
        self.assertEqual(rboth.status, 409)
        self.assertFalse(any('--bg' in a or 'reset' in a for _, a in calls))

    def test_enable_operator_denial_returns_command_hint(self):
        # Bug: Linux operator denial returns a generic error instead of permissionRequired + set --operator hint.
        runner, _ = make_ts_runner(serve_rc=1, serve_err='Access denied: serve config denied')
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner), \
                mock.patch.object(ds._remote.sys, 'platform', 'linux'):
            r = dh.post('/api/remote', {'action': 'enable'}, self.adm)
        self.assertEqual(r.status, 403)
        self.assertTrue(r.json()['permissionRequired'])
        self.assertIn('sudo tailscale set --operator=$USER', r.json()['command'])
        self.assertNotIn('remote', dh.store())

    def test_enable_forged_host_probe_saves_only_on_401_and_disables_on_200(self):
        # Bug: remote.origin is saved when forged-Host /me returns 200 (broken proxy isolation) or during TLS wait.
        seen = {}

        class _FakeConn:
            def __init__(self, host, port, timeout=None, context=None):
                seen['target'] = (host, port)
                seen['headers'] = []

            def putrequest(self, method, path, skip_host=False, skip_accept_encoding=False):
                seen['req'] = (method, path, skip_host)

            def putheader(self, k, v):
                seen['headers'].append((k, v))

            def endheaders(self):
                pass

            def getresponse(self):
                return mock.Mock(status=seen['status'], read=lambda: b'')

            def close(self):
                pass

        # 200 -> turns Serve off, refuses with 502, does NOT save remote.
        seen['status'] = 200
        runner, calls = make_ts_runner(serve_out='{}')
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner), \
                mock.patch.object(ds._remote.http.client, 'HTTPSConnection', _FakeConn), \
                mock.patch.object(ds._remote.ssl, 'create_default_context', return_value=object()):
            r200 = dh.post('/api/remote', {'action': 'enable'}, self.adm)
        self.assertEqual(r200.status, 502)
        self.assertEqual(seen['target'], (FQDN, 443))
        self.assertEqual(seen['req'], ('GET', '/me', True))
        self.assertIn(('Host', f'localhost:{PORT}'), seen['headers'])
        self.assertIn(('Connection', 'X-Forwarded-Host, X-Forwarded-For'), seen['headers'])
        self.assertIn((TS_BIN, ['serve', '--https=443', 'off']), calls)
        self.assertNotIn('remote', dh.store())

        # Network/TLS wait -> pending: true, does NOT save remote.
        runner, _ = make_ts_runner(serve_out='{}')
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner), \
                mock.patch.object(ds._remote, '_probe_isolation', return_value=('error', 'TLS handshake timeout')):
            rpend = dh.post('/api/remote', {'action': 'enable'}, self.adm)
        self.assertEqual(rpend.status, 202)
        self.assertTrue(rpend.json()['pending'])
        self.assertNotIn('remote', dh.store())

        # 401 -> saves remote: {origin, port}.
        seen['status'] = 401
        runner, _ = make_ts_runner(serve_out='{}')
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner), \
                mock.patch.object(ds._remote.http.client, 'HTTPSConnection', _FakeConn), \
                mock.patch.object(ds._remote.ssl, 'create_default_context', return_value=object()):
            rok = dh.post('/api/remote', {'action': 'enable'}, self.adm)
        self.assertEqual(rok.status, 200)
        self.assertEqual(dh.store().get('remote'), {'origin': ORIGIN_443, 'port': 443})

    def test_disable_checks_ownership_clears_remote_and_voids_pairing(self):
        # Bug: disable turns off another handler's port or leaves saved remote / live pairing codes behind.
        self._enable_remote(port=443)
        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            pr = dh.post('/api/remote/pair', {}, self.adm)
        self.assertEqual(pr.status, 200, repr(pr))
        self.assertEqual(len(ds.PAIR_PENDING), 1)

        # When another handler owns 443, disable does NOT call serve off, but still clears remote and voids codes.
        other = {
            'TCP': {'443': {'HTTPS': True}},
            'Web': {f'{FQDN}:443': {'Handlers': {'/': {'Proxy': 'http://127.0.0.1:9999'}}}},
        }
        runner, calls = make_ts_runner(serve_out=other)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            r = dh.post('/api/remote', {'action': 'disable'}, self.adm)
        self.assertEqual(r.status, 200)
        self.assertFalse(any('off' in a for _, a in calls))
        self.assertNotIn('remote', dh.store())
        self.assertEqual(len(ds.PAIR_PENDING), 0)

        # When our Board owns 443, disable calls `tailscale serve --https=443 off`.
        self._enable_remote(port=443)
        runner, calls = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            r = dh.post('/api/remote', {'action': 'disable'}, self.adm)
        self.assertEqual(r.status, 200)
        self.assertIn((TS_BIN, ['serve', '--https=443', 'off']), calls)
        self.assertNotIn('remote', dh.store())

    def test_disable_turns_off_all_owned_ports_after_switch(self):
        # Bug: _remote_disable() checks only saved['port'], leaving an orphaned Board-owned :8443 active after switching to :443.
        self._enable_remote(port=443)
        both_owned = {
            'TCP': {'443': {'HTTPS': True}, '8443': {'HTTPS': True}},
            'Web': {
                f'{FQDN}:443': {'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{PORT}'}}},
                f'{FQDN}:8443': {'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{PORT}'}}},
            },
        }
        runner, calls = make_ts_runner(serve_out=both_owned)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            r = dh.post('/api/remote', {'action': 'disable'}, self.adm)
        self.assertEqual(r.status, 200, repr(r))
        self.assertEqual(r.json()['turnedOff'], [443, 8443])
        self.assertIn((TS_BIN, ['serve', '--https=443', 'off']), calls)
        self.assertIn((TS_BIN, ['serve', '--https=8443', 'off']), calls)
        self.assertNotIn('remote', dh.store())

        # An unrelated handler on 8443 is never touched.
        self._enable_remote(port=443)
        mixed = {
            'TCP': {'443': {'HTTPS': True}, '8443': {'HTTPS': True}},
            'Web': {
                f'{FQDN}:443': {'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{PORT}'}}},
                f'{FQDN}:8443': {'Handlers': {'/': {'Proxy': 'http://127.0.0.1:9999'}}},
            },
        }
        runner, calls = make_ts_runner(serve_out=mixed)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            r2 = dh.post('/api/remote', {'action': 'disable'}, self.adm)
        self.assertEqual(r2.status, 200, repr(r2))
        self.assertEqual(r2.json()['turnedOff'], [443])
        self.assertNotIn((TS_BIN, ['serve', '--https=8443', 'off']), calls)

    # --- Origin allowlist ---

    def test_remote_origin_allowlisted_on_own_origin_term_ws_feed_and_push(self):
        # Bug: saved port-443 remote.origin rejected on own_origin_ok, _term_local_host_ok, writes, /ws/feed, /ws/term, or push.
        self.assertFalse(ds.own_origin_ok(ORIGIN_443, FQDN, PORT))
        self._enable_remote(port=443)

        self.assertTrue(ds.own_origin_ok(ORIGIN_443, FQDN, PORT))
        self.assertFalse(ds.own_origin_ok(f'{ORIGIN_443}:443', f'{FQDN}:443', PORT))
        self.assertFalse(ds.own_origin_ok('https://evil.ts.net', 'evil.ts.net', PORT))
        self.assertFalse(ds.own_origin_ok('https://evil.example.com', FQDN, PORT))

        local_state = {'origin': None}
        self.assertTrue(ds._term_local_host_ok(local_state, host=FQDN, server_port=PORT, origin=ORIGIN_443, require_origin=True))
        self.assertFalse(ds._term_local_host_ok(local_state, host=f'{FQDN}:443', server_port=PORT, origin=f'{ORIGIN_443}:443', require_origin=True))
        self.assertFalse(ds._term_local_host_ok({'origin': U}, host=FQDN, server_port=PORT, origin=ORIGIN_443, require_origin=True))

        # Write route (POST /open-at-start) and Web Push route accept saved remote.origin.
        rw = dh.post('/open-at-start', {'openAtStart': True}, self.adm, origin=ORIGIN_443, host=FQDN)
        self.assertEqual(rw.status, 200, repr(rw))
        rp = dh.post('/api/push/unsubscribe', {'endpoint': 'https://bad.example.com'}, self.adm, origin=ORIGIN_443, host=FQDN)
        self.assertEqual(rp.status, 400, f'expected 400 (past own_page), got {rp!r}')

        # /ws/feed accepts exact remote.origin and rejects wrong Origin.
        feed = mock.Mock()
        feed.follow.return_value = True
        feed.wait.return_value = (1, {'panels': {}}, {}, mock.Mock(event=lambda *a: b''), {})
        with mock.patch.object(ds._feed, 'FEED', [feed]), \
                mock.patch.object(ds._feed, 'open_stream', side_effect=lambda h, ws: (h.reply(200, 'ok'), False)[1]):
            rf = dh.feed_socket(self.adm, origin=ORIGIN_443, host=FQDN)
        self.assertEqual((rf.status, rf.text), (200, 'ok'))

        # Local-mode admin terminal ticket succeeds for exact remote.origin.
        rt = dh.call('POST', '/api/terms/ticket', {'sessionId': 'term-1'},
                     dh.page(origin=ORIGIN_443, host=FQDN), self.adm, client='192.0.2.10')
        self.assertEqual(rt.status, 200, repr(rt))

    # --- Uninstall cleanup & RESTART_FILES ---

    def test_restart_files_and_uninstall_ownership_checked_serve_off(self):
        # Bug: dashboard_server_remote.py omitted from RESTART_FILES or uninstall() skips/over-deletes Tailscale Serve.
        svc = os.path.join(ROOT, '.claude', 'scripts', 'dashboard_service.sh')
        listed = subprocess.run(
            ['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
            check=True, capture_output=True, text=True,
        ).stdout.splitlines()
        self.assertIn('.claude/scripts/dashboard_server_remote.py', listed)
        self.assertIn('.claude/scripts/dashboard_server_remote_pair.py', listed)

        for label, serve_cfg, expect_ports in (
            ('owned', serve_owned(443, board_port=PORT), (443,)),
            ('other-handler', {'TCP': {'443': {'HTTPS': True}}, 'Web': {f'{FQDN}:443': {'Handlers': {'/': {'Proxy': 'http://127.0.0.1:9999'}}}}}, ()),
            ('switched-ports', {
                'TCP': {'443': {'HTTPS': True}, '8443': {'HTTPS': True}},
                'Web': {
                    f'{FQDN}:443': {'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{PORT}'}}},
                    f'{FQDN}:8443': {'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{PORT}'}}},
                },
            }, (443, 8443)),
        ):
            with self.subTest(label):
                ts_stub = os.path.join(M, f'ts-{label}')
                ts_log = os.path.join(M, f'ts-{label}.log')
                if os.path.exists(ts_log):
                    os.remove(ts_log)
                write_tailscale_stub(ts_stub, serve_cfg, ts_log)
                dh.edit_store(lambda st: st.update(remote={'origin': ORIGIN_443, 'port': 443}))
                env = dict(
                    os.environ,
                    CONVEYOR_DASHBOARD_AUTH=AUTH,
                    CONVEYOR_DASHBOARD_PORT=str(PORT),
                    BOARD_PY=os.sys.executable,
                    PATH=f'{M}:{os.environ["PATH"]}',
                )
                # Put stub on PATH as `tailscale`.
                bin_dir = os.path.join(M, f'bin-{label}')
                os.makedirs(bin_dir, exist_ok=True)
                os.replace(ts_stub, os.path.join(bin_dir, 'tailscale'))
                env['PATH'] = f'{bin_dir}:{os.environ["PATH"]}'
                subprocess.run(
                    [
                        'bash',
                        '-c',
                        'HERE="$1"; source "$1/dashboard_service.sh"; host_os() { echo Linux; }; systemctl() { :; }; uninstall',
                        '_',
                        os.path.join(ROOT, '.claude', 'scripts'),
                    ],
                    env=env, check=True, capture_output=True, text=True,
                )
                logged = dh.read(ts_log)
                for p in (443, 8443):
                    self.assertEqual(f'serve --https={p} off' in logged, p in expect_ports, f'{label} port {p}: {logged!r}')
                self.assertNotIn('remote', dh.store())

        # Bug (E7): uninstall / _clear_remote_record parsed dashboard-auth.json with plain json.load(), turning off
        # the saved endpoint and rewriting a damaged store containing NaN.
        raw_damaged = (json.dumps({'remote': {'origin': ORIGIN_443, 'port': 443}})[:-1] + ',"extra":NaN}').encode()
        with open(AUTH, 'wb') as f:
            f.write(raw_damaged)
        ts_log = os.path.join(M, 'ts-owned.log')
        os.remove(ts_log) if os.path.exists(ts_log) else None
        env = dict(os.environ, CONVEYOR_DASHBOARD_AUTH=AUTH, CONVEYOR_DASHBOARD_PORT=str(PORT),
                   PATH=f'{os.path.join(M, "bin-owned")}:{os.environ["PATH"]}')
        res = subprocess.run([os.sys.executable, os.path.join(ROOT, '.claude', 'scripts', 'dashboard_server_remote.py'),
                              'serve-off', '--port', str(PORT)], env=env, capture_output=True, text=True, check=False)
        self.assertEqual((res.returncode, AUTH in res.stderr, os.path.exists(ts_log)), (1, True, False),
                         f'serve-off on damaged store: rc={res.returncode} stderr={res.stderr!r}')
        err = ds._remote_install._clear_remote_record(AUTH)
        self.assertTrue(err and AUTH in err, f'_clear_remote_record returned {err!r}')
        with open(AUTH, 'rb') as f:
            self.assertEqual(f.read(), raw_damaged, 'uninstall helpers left damaged store bytes unchanged')

    # --- Pairing API ---

    def test_pair_refused_when_remote_off_or_funnel_or_tcp_alert(self):
        # Bug: pairing codes issued when remote HTTPS is disabled or while Funnel / raw --tcp forward is active.
        self.assertEqual(dh.post('/api/remote/pair', {}, self.adm).status, 409)
        self._enable_remote(port=443)

        funnel = {**serve_owned(443), 'AllowFunnel': {f'{FQDN}:443': True}}
        runner, _ = make_ts_runner(serve_out=funnel)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            rf = dh.post('/api/remote/pair', {}, self.adm)
        self.assertEqual(rf.status, 409)
        self.assertTrue(rf.json()['funnelActive'])

        tcp_fwd = {**serve_owned(443), 'TCP': {'443': {'HTTPS': True}, '9000': {'TCPForward': f'127.0.0.1:{PORT}'}}}
        runner, _ = make_ts_runner(serve_out=tcp_fwd)
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            rt = dh.post('/api/remote/pair', {}, self.adm)
        self.assertEqual(rt.status, 409)
        self.assertTrue(rt.json()['tcpForwardAlert'])

    def test_pair_create_redeem_cookies_segno_single_use_and_audit(self):
        # Bug: pairing exposes plaintext code in memory/audit, returns invalid QR matrix, skips trust cookies, or allows reuse.
        self._enable_remote(port=443)
        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            r = dh.post('/api/remote/pair', {}, self.adm)
            self.assertEqual(r.status, 200, repr(r))
            d1 = r.json()
            # Issuing a second code for the same user replaces the first (1 live per user).
            r2 = dh.post('/api/remote/pair', {}, self.adm)
            self.assertEqual(r2.status, 200, repr(r2))
            d = r2.json()

        code = d['code']
        self.assertRegex(code, CROCKFORD_RE)
        self.assertEqual(d['url'], f'{ORIGIN_443}/login?pair=1#pair={code}')
        self.assertEqual((d['user'], d['role'], d['terminalsAllowed']), ('max', 'admin', True))
        qr = d['qr']
        self.assertEqual(qr['size'], len(qr['matrix']))
        self.assertGreater(qr['size'], 0)
        self.assertEqual(len(ds.PAIR_PENDING), 1)
        code_sha = hashlib.sha256(code.encode()).hexdigest()
        self.assertIn(code_sha, ds.PAIR_PENDING)
        self.assertNotIn(code, json.dumps(ds.PAIR_PENDING))

        # ?pair=1 bypasses authenticated /login redirect; bare /login still redirects to /.
        self.assertEqual(dh.get('/login', self.adm).status, 302)
        self.assertEqual(dh.get('/login?pair=1', self.adm).status, 200)

        # Replaced first code fails; valid code redeems once with trusted pp_device (1y Lax) + pp_session (12h Strict).
        self.assertEqual(dh.post('/login', {'pair': d1['code'], 'label': 'Old'}, origin=ORIGIN_443, host=FQDN).status, 401)
        phone = dh.Jar()
        rr = dh.post('/login', {'pair': code, 'label': 'Phone'}, origin=ORIGIN_443, host=FQDN, save=phone)
        self.assertEqual(rr.status, 200, repr(rr))
        cookies = rr.headers.get_all('Set-Cookie') or []
        dev_c = next(c for c in cookies if c.startswith('pp_device='))
        ses_c = next(c for c in cookies if c.startswith('pp_session='))
        self.assertIn('SameSite=Lax', dev_c)
        self.assertIn(f'max-age={ds.DEVICE_TTL}', dev_c)
        self.assertIn('SameSite=Strict', ses_c)
        self.assertIn(f'max-age={ds.SESSION_TTL}', ses_c)
        self.assertEqual(dh.get('/me', phone).json()['user'], 'max')
        # Single-use: reusing the same code fails.
        self.assertEqual(dh.post('/login', {'pair': code, 'label': 'Replay'}, origin=ORIGIN_443, host=FQDN).status, 401)
        # Never leak the code in audit or server logs.
        actions = [row['action'] for row in audit_rows()]
        self.assertIn('pair-issue', actions)
        self.assertIn('pair-redeem', actions)
        self.assertNotIn(code, dh.read(AU) + LOG.getvalue())

    def test_pair_zero_user_create_admin_and_multiple_user_as_user(self):
        # Bug: 0-user pairing fails or leaves a stray setup token, or LOCAL with multiple users skips asUser picker.
        dh.write(AUTH, json.dumps({'noLoginHere': True, 'remote': {'origin': ORIGIN_443, 'port': 443}, 'users': {}, 'setups': {}}))
        dh.restart()
        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            # Missing createAdmin when 0 users exist -> 409.
            self.assertEqual(dh.post('/api/remote/pair', {}, None).status, 409)
            # Inline createAdmin creates first admin with no stray setup token.
            r = dh.post('/api/remote/pair', {'createAdmin': {'user': 'owner', 'password': PW}}, None)
            self.assertEqual(r.status, 200, repr(r))
            self.assertEqual(r.json()['user'], 'owner')
            st = dh.store()
            self.assertEqual(list(st['users']), ['owner'])
            self.assertEqual(st['setups'], {})

            # Add second user -> LOCAL must pass asUser.
            dh.edit_store(lambda s: (ds.user_action(s, 'add', 'ana', 'member'), ds.set_hash(s, s['users']['ana'], PW2)))
            self.assertEqual(dh.post('/api/remote/pair', {}, None).status, 409)
            ra = dh.post('/api/remote/pair', {'asUser': 'ana'}, None)
            self.assertEqual(ra.status, 200, repr(ra))
            self.assertEqual((ra.json()['user'], ra.json()['role'], ra.json()['terminalsAllowed']), ('ana', 'member', False))

    def test_pair_mfa_enforcement_and_five_try_wipe_independent_of_locked(self):
        # Bug: MFA user pairs without fresh code, or 5 wrong pair codes mutate LOCKED / fail to wipe live codes.
        secret, _, _ = enable_mfa('max', PW)
        self._enable_remote(port=443)
        self.adm = dh.login(user='max', password=PW)[1]
        if self.adm.get('pp_mfa'):
            c, t_l = next_totp('max', secret)
            with mock.patch.object(ds._remote_pair.time, 'time', return_value=t_l):
                r_mfa = dh.code_with(self.adm, c)
            self.assertEqual(r_mfa.status, 200, repr(r_mfa))

        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            rmiss = dh.post('/api/remote/pair', {}, self.adm)
            self.assertEqual((rmiss.status, rmiss.json().get('mfaRequired')), (401, True))
            rwrong = dh.post('/api/remote/pair', {'code': '000000'}, self.adm)
            self.assertEqual(rwrong.status, 401)
            code, t_ok = next_totp('max', secret)
            with mock.patch.object(ds._remote_pair.time, 'time', return_value=t_ok):
                rok = dh.post('/api/remote/pair', {'code': code}, self.adm)
        self.assertEqual(rok.status, 200, repr(rok))
        pair_code = rok.json()['code']
        entry = next(iter(ds.PAIR_PENDING.values()))
        self.assertTrue(entry['coded'])

        # 5 wrong tries wipe all live codes without touching global LOCKED or FAILS.
        for i in range(4):
            self.assertEqual(dh.post('/login', {'pair': 'ZZZZZZZZ', 'label': f'Bad{i}'}, origin=ORIGIN_443, host=FQDN).status, 401)
            self.assertEqual(len(ds.PAIR_PENDING), 1)
        r5 = dh.post('/login', {'pair': 'ZZZZZZZZ', 'label': 'Bad4'}, origin=ORIGIN_443, host=FQDN)
        self.assertEqual(r5.status, 401)
        self.assertEqual(len(ds.PAIR_PENDING), 0)
        self.assertEqual(ds.LOCKED[0], 0.0)
        self.assertEqual(ds.FAILS, [])
        self.assertIn('pair-wipe', [row['action'] for row in audit_rows()])
        # Even the previously valid code is gone.
        self.assertEqual(dh.post('/login', {'pair': pair_code, 'label': 'Late'}, origin=ORIGIN_443, host=FQDN).status, 401)

    def test_pair_mfa_cooldown_locks_after_five_wrong_codes(self):
        # Bug: _verify_pair_mfa() checks POST /api/remote/pair MFA codes with no failure counter, cooldown, or lockout.
        secret, _, _ = enable_mfa('max', PW)
        self._enable_remote(port=443)
        self.adm = dh.login(user='max', password=PW)[1]
        if self.adm.get('pp_mfa'):
            c, t_l = next_totp('max', secret)
            with mock.patch.object(ds._remote_pair.time, 'time', return_value=t_l):
                self.assertEqual(dh.code_with(self.adm, c).status, 200)

        code, t0 = next_totp('max', secret)
        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            with mock.patch.object(ds._remote_pair.time, 'time', return_value=t0):
                for _ in range(5):
                    r = dh.post('/api/remote/pair', {'code': '000000'}, self.adm)
                    self.assertEqual(r.status, 401, repr(r))
            # Sixth attempt during the 60s cooldown is refused with 429 even with a valid TOTP code.
            with mock.patch.object(ds._remote_pair.time, 'time', return_value=t0 + 1):
                rlock = dh.post('/api/remote/pair', {'code': code}, self.adm)
            self.assertEqual(rlock.status, 429, repr(rlock))
            self.assertEqual(ds.LOCKED[0], 0.0)
            self.assertEqual(ds.FAILS, [])
            self.assertEqual(len(ds.PAIR_PENDING), 0)
            # After cooldown expires, a fresh valid TOTP code succeeds and clears TERM_MFA_FAILS.
            code_after, t_after = next_totp('max', secret, now=t0 + 60)
            with mock.patch.object(ds._remote_pair.time, 'time', return_value=t_after):
                rok = dh.post('/api/remote/pair', {'code': code_after}, self.adm)
            self.assertEqual(rok.status, 200, repr(rok))
            self.assertNotIn('max', ds.TERM_MFA_FAILS)

    def test_pair_as_user_restricted_to_local(self):
        # Bug: logged-in admin (not LOCAL) supplies asUser to mint a pairing code for another user without MFA.
        self._enable_remote(port=443)
        dh.edit_store(lambda s: (
            s.update(noLoginHere=True),
            ds.user_action(s, 'add', 'ana', 'member'),
            ds.set_hash(s, s['users']['ana'], PW2),
        ))
        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            self.assertEqual(dh.post('/api/remote/pair', {'asUser': 'ana'}, self.adm).status, 403)
            self.assertEqual(dh.post('/api/remote/pair', {'asUser': 'max'}, self.adm).status, 403)
            self.assertEqual(len(ds.PAIR_PENDING), 0)
            r_local = dh.post('/api/remote/pair', {'asUser': 'ana'}, None)
            self.assertEqual(r_local.status, 200, repr(r_local))
            self.assertEqual(r_local.json()['user'], 'ana')

    def test_pair_refuses_users_without_password(self):
        # Bug: _resolve_pair_target() issues pairing codes for users with no password (added before /setup or reset).
        self._enable_remote(port=443)
        dh.edit_store(lambda s: s.update(noLoginHere=True))
        add = dh.post('/users', {'action': 'add', 'user': 'ana', 'role': 'member', 'as': dh.as_of(self.adm)}, self.adm)
        self.assertEqual(add.status, 200, repr(add))
        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            self.assertEqual(dh.post('/api/remote/pair', {'asUser': 'ana'}, None).status, 409)
            self.assertEqual(len(ds.PAIR_PENDING), 0)
            # Reset max and remove ana so max is sole user with no password: both asUser and sole-user paths refuse.
            dh.edit_store(lambda s: (ds.user_action(s, 'reset', 'max'), ds.user_action(s, 'remove', 'ana')))
            self.assertEqual(dh.post('/api/remote/pair', {'asUser': 'max'}, None).status, 409)
            self.assertEqual(dh.post('/api/remote/pair', {}, None).status, 409)
            self.assertEqual(len(ds.PAIR_PENDING), 0)

    def test_pair_terminals_allowed_requires_matching_term_origin(self):
        # Bug: handle_pair_create() reports terminalsAllowed: true when dashboard-term.json is pinned to another origin.
        self._enable_remote(port=443)
        runner, _ = make_ts_runner(serve_out=serve_owned(443))
        # local mode pinned to a different loopback origin (U != ORIGIN_443) -> terminalsAllowed must be False.
        r_pin = dh.post('/api/terms/policy', {'mode': 'local', 'owner': 'max', 'origin': U}, self.adm)
        self.assertEqual(r_pin.status, 200, repr(r_pin))
        with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            rm = dh.post('/api/remote/pair', {}, self.adm)
        self.assertEqual(rm.status, 200, repr(rm))
        self.assertFalse(rm.json()['terminalsAllowed'])

        # admin-mfa pinned to another origin -> False; pinned to the saved Tailscale origin -> True.
        secret, _, _ = enable_mfa('max', PW)
        self.adm = dh.login(user='max', password=PW)[1]
        if self.adm.get('pp_mfa'):
            c, t_l = next_totp('max', secret)
            with mock.patch.object(ds._remote_pair.time, 'time', return_value=t_l):
                self.assertEqual(dh.code_with(self.adm, c).status, 200)
        for pinned_origin, want in (('https://other.tail1234.ts.net', False), (ORIGIN_443, True)):
            c_pol, t_pol = next_totp('max', secret)
            with mock.patch.object(ds._term_policy.time, 'time', return_value=t_pol):
                rp = dh.post('/api/terms/policy', {'mode': 'admin-mfa', 'origin': pinned_origin, 'code': c_pol}, self.adm)
            self.assertEqual(rp.status, 200, repr(rp))
            c_pair, t_pair = next_totp('max', secret, now=t_pol + 30)
            with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                    mock.patch.object(ds._remote, '_run_ts', side_effect=runner), \
                    mock.patch.object(ds._remote_pair.time, 'time', return_value=t_pair):
                r_pair = dh.post('/api/remote/pair', {'code': c_pair}, self.adm)
            self.assertEqual(r_pair.status, 200, repr(r_pair))
            self.assertIs(r_pair.json()['terminalsAllowed'], want, pinned_origin)

    def test_pair_invalidation_triggers_and_delete(self):
        # Bug: pending pairing code survives cancel, logout, origin change, epoch bump, or MFA change.
        self._enable_remote(port=443)
        runner, _ = make_ts_runner(serve_out=serve_owned(443))

        def issue():
            with mock.patch.object(ds._remote, 'find_tailscale', return_value=TS_BIN), \
                    mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
                r = dh.post('/api/remote/pair', {}, self.adm)
            self.assertEqual(r.status, 200, repr(r))
            return r.json()['code']

        # DELETE /api/remote/pair cancels active code.
        c = issue()
        rd = dh.call('DELETE', '/api/remote/pair', headers=dh.page(), jar=self.adm)
        self.assertEqual((rd.status, rd.json()['cancelled']), (200, 1))
        self.assertEqual(len(ds.PAIR_PENDING), 0)
        self.assertEqual(dh.post('/login', {'pair': c, 'label': 'P'}, origin=ORIGIN_443, host=FQDN).status, 401)

        # Logout clears caller's pending code.
        c = issue()
        self.assertEqual(dh.post('/logout', {}, self.adm).status, 200)
        self.assertEqual(len(ds.PAIR_PENDING), 0)
        self.adm = dh.login(label='admin-again')[1]

        # Origin change invalidates pending code.
        c = issue()
        dh.edit_store(lambda st: st.update(remote={'origin': ORIGIN_8443, 'port': 8443}))
        self.assertEqual(len(ds.PAIR_PENDING), 0)
        dh.edit_store(lambda st: st.update(remote={'origin': ORIGIN_443, 'port': 443}))

        # Epoch change invalidates pending code.
        c = issue()
        dh.edit_store(lambda st: ds.bump(st, st['users']['max']))
        self.assertEqual(len(ds.PAIR_PENDING), 0)
        self.adm = dh.login(label='admin-epoch')[1]

        # MFA change invalidates pending code.
        c = issue()
        dh.edit_store(lambda st: st['users']['max'].update(mfa=True, totp='fake-encrypted'))
        self.assertEqual(len(ds.PAIR_PENDING), 0)
        self.assertEqual(dh.post('/login', {'pair': c, 'label': 'P'}, origin=ORIGIN_443, host=FQDN).status, 401)

    def test_line_limits(self):
        # Bug: dashboard_server_pages.py or dashboard_server_handler.py grows past the 1000-line lint limit.
        for name in ('dashboard_server_pages.py', 'dashboard_server_handler.py', 'dashboard_server_auth.py',
                     'dashboard_server_remote.py', 'dashboard_server_remote_install.py',
                     'dashboard_server_remote_signin.py', 'dashboard_server_remote_peer.py', 'dashboard_server_remote_probe.py'):
            path = os.path.join(ROOT, '.claude', 'scripts', name)
            with open(path, encoding='utf-8') as f:
                count = sum(1 for _ in f)
            self.assertLessEqual(count, 1000, f'{name} has {count} lines (limit 1000)')

    # --- Managed install, cancel, remove, SHA-256 verification ---

    def _clean_managed(self):
        inst = ds._remote_install
        inst._CANCEL_EVENT.clear()
        with inst._JOB_LOCK:
            inst._ACTIVE_THREAD = None
            inst._ACTIVE_PROC = None
        for p in (inst.ts_job_path(), inst.launchd_plist_path(), inst.systemd_unit_path()):
            if os.path.exists(p):
                os.remove(p)
        import shutil
        shutil.rmtree(inst.ts_root(), ignore_errors=True)

    def test_install_four_steps_persists_state_joins_job_and_filters_auth_url(self):
        # Bug: one-click install skips a step, drops reload state, spawns duplicate jobs, or shows/logs non-login.tailscale.com AuthURL.
        import threading
        import time
        inst = ds._remote_install
        self._clean_managed()
        self.addCleanup(self._clean_managed)

        fake_bin = os.path.join(M, 'fake-brew-bin')
        os.makedirs(fake_bin, exist_ok=True)
        fake_brew = os.path.join(fake_bin, 'brew')
        fake_ts = os.path.join(fake_bin, 'tailscale')
        fake_tsd = os.path.join(fake_bin, 'tailscaled')
        fake_ts_log = os.path.join(M, 'fake-ts-up.log')
        for p in (fake_brew, fake_tsd):
            dh.write(p, '#!/bin/sh\nexit 0\n', 0o755)
        bad_url = 'https://evil.example.com/a/phish'
        dh.write(
            fake_ts,
            f'#!/bin/sh\nprintf "%s\\n" "$*" >> {json.dumps(fake_ts_log)}\n'
            f'printf \'{{"AuthURL":"{bad_url}"}}\\n\'\nexit 0\n',
            0o755,
        )
        fake_home = os.path.join(M, 'fake-home')
        os.makedirs(fake_home, exist_ok=True)
        # Non-admin refused; missing own_page refused.
        self.assertEqual(dh.post('/api/remote/install', {}, dh.Jar()).status, 401)

        signed_in = threading.Event()
        calls = []
        good_url = 'https://login.tailscale.com/a/valid12345'

        def fake_run_cancel(argv, timeout, env=None):
            calls.append(list(argv))
            if argv[0] == fake_brew and argv[1:4] == ['install', '--formula', 'tailscale']:
                return 0, 'ok', ''
            if argv[0] == fake_brew and argv[1:3] == ['--prefix', 'tailscale']:
                return 0, M, ''
            if argv[0] == 'launchctl':
                if argv[1] == 'bootstrap':
                    dh.write(inst.ts_socket_path(), '', 0o600)
                return 0, '', ''
            if argv[0] == fake_ts and 'up' in argv:
                return 0, json.dumps({'AuthURL': bad_url}), ''
            if argv[0] == fake_ts and 'status' in argv:
                return 0, ts_status_json(), ''
            if argv[0] == fake_ts and 'serve' in argv and '--bg' in argv:
                return 0, '', ''
            return 0, '', ''

        def fake_run_ts(ts_path, args, timeout=15):
            calls.append([ts_path, *args])
            if 'status' in args and 'serve' not in args:
                if not signed_in.is_set():
                    return subprocess.CompletedProcess([ts_path, *args], 0, json.dumps({
                        'BackendState': 'NeedsLogin', 'AuthURL': bad_url,
                    }), '')
                return subprocess.CompletedProcess([ts_path, *args], 0, ts_status_json(), '')
            if 'serve' in args and 'status' in args:
                return subprocess.CompletedProcess([ts_path, *args], 0, '{}', '')
            if 'serve' in args and '--bg' in args:
                return subprocess.CompletedProcess([ts_path, *args], 0, '', '')
            raise AssertionError(f'unexpected call: {args!r}')

        import tempfile
        short_dir = tempfile.mkdtemp(prefix='cts-', dir='/tmp')
        short_sock = os.path.join(short_dir, 'ts.sock')
        self.addCleanup(lambda: __import__('shutil').rmtree(short_dir, ignore_errors=True))
        with mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': 'Darwin', 'HOME': fake_home, 'PATH': '/usr/bin:/bin'}), \
                mock.patch.object(inst, 'ts_socket_path', return_value=short_sock), \
                mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                mock.patch.object(inst, 'find_brew', return_value=fake_brew), \
                mock.patch.object(inst, '_run_cancellable', side_effect=fake_run_cancel), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=fake_run_ts), \
                mock.patch.object(ds._remote, '_probe_isolation', return_value=('status', 401)), \
                mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                mock.patch.object(ds._remote, 'TAILSCALE_PATHS', ()):
            r1 = dh.post('/api/remote/install', {'action': 'start'}, self.adm)
            self.assertEqual(r1.status, 202, repr(r1))
            r_join = dh.post('/api/remote/install', {'action': 'start'}, self.adm)
            self.assertEqual(r_join.status, 202, repr(r_join))
            # Wait until waiting-signin (step 3).
            for _ in range(80):
                st = dh.get('/api/remote', self.adm).json()
                if (st.get('install') or {}).get('status') == 'waiting-signin':
                    break
                time.sleep(0.05)
            st3 = dh.get('/api/remote', self.adm).json()
            self.assertEqual(st3['install']['status'], 'waiting-signin', repr(st3))
            self.assertEqual(st3['install']['step'], 3)
            self.assertIsNone(st3['install']['authUrl'], 'non-login.tailscale.com AuthURL must be dropped')
            # Valid login.tailscale.com URL replaces any old value and persists across fresh read.
            inst._update_job(authUrl=good_url)
            self.assertEqual(dh.get('/api/remote', self.adm).json()['install']['authUrl'], good_url)
            # Never pass --cask, --ssh, --advertise-routes, or --advertise-exit-node.
            for argv in calls:
                self.assertNotIn('--cask', argv)
                self.assertNotIn('--ssh', argv)
                self.assertNotIn('--advertise-routes', argv)
                self.assertNotIn('--advertise-exit-node', argv)
            signed_in.set()
            for _ in range(80):
                st = dh.get('/api/remote', self.adm).json()
                if (st.get('install') or {}).get('status') == 'connected':
                    break
                time.sleep(0.05)
            done = dh.get('/api/remote', self.adm).json()
            self.assertEqual(done['install']['status'], 'connected', repr(done))
            self.assertEqual(done['enabled'], True)
            self.assertEqual(done['origin'], ORIGIN_443)
            # Every tailscale invocation used the managed socket.
            sock_flag = f'--socket={inst.ts_socket_path()}'
            ts_calls = [c for c in calls if c[0] == fake_ts]
            self.assertTrue(ts_calls and all(sock_flag in c for c in ts_calls), repr(ts_calls))
            self.assertTrue(os.path.exists(fake_ts_log) and sock_flag in dh.read(fake_ts_log), dh.read(fake_ts_log))
            # AuthURL never written to audit log.
            self.assertNotIn(good_url, dh.read(AU) if os.path.exists(AU) else '')
            # Mode 0700 on state dir.
            self.assertEqual(os.stat(inst.ts_state_dir()).st_mode & 0o777, 0o700)
            # E1: enabling via /api/remote clears stale needs-action state in tailscale-install.json.
            inst._update_job(status='needs-action', step=4, reason='port-busy', portConflict=443)
            en = dh.post('/api/remote', {'action': 'enable', 'allowPort8443': False}, self.adm)
            self.assertEqual(en.status, 200, repr(en))
            j_after = dh.get('/api/remote', self.adm).json()['install']
            self.assertEqual(j_after['status'], 'connected')
            self.assertIsNone(j_after['reason'])
            self.assertIsNone(j_after['portConflict'])
            # Remove cleans up service, state dir, brew formula, and remote config.
            rm = dh.post('/api/remote/remove', {}, self.adm)
            self.assertEqual(rm.status, 200, repr(rm))
            self.assertTrue(rm.json().get('removed'))
            self.assertFalse(os.path.exists(inst.launchd_plist_path()))
            self.assertFalse(os.path.exists(inst.ts_state_dir()))
            self.assertNotIn('remote', dh.store())

    def test_system_tailscale_never_runs_brew_or_creates_service(self):
        # Bug: existing system Tailscale triggers Homebrew install or creates a second launchd/systemd service.
        inst = ds._remote_install
        self._clean_managed()
        self.addCleanup(self._clean_managed)
        brew_mock = mock.MagicMock(return_value='/opt/homebrew/bin/brew')
        with mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': 'Darwin'}), \
                mock.patch.object(inst, 'find_brew', brew_mock), \
                mock.patch.object(inst, 'find_system_tailscale', return_value=TS_BIN), \
                mock.patch.object(inst, '_run_cancellable', side_effect=AssertionError('must not run brew/service')):
            r = dh.post('/api/remote/install', {'action': 'start'}, self.adm)
            self.assertEqual(r.status, 409, repr(r))
            self.assertFalse(os.path.exists(inst.service_file_path()))

    def test_cancel_leaves_no_service_or_state_dir(self):
        # Bug: Cancel during install leaves behind the user service file or state folder.
        inst = ds._remote_install
        self._clean_managed()
        self.addCleanup(self._clean_managed)
        fake_home = os.path.join(M, 'cancel-home')
        os.makedirs(fake_home, exist_ok=True)
        with mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': 'Darwin', 'HOME': fake_home}):
            os.makedirs(inst.ts_state_dir(), mode=0o700, exist_ok=True)
            dh.write(inst.ts_socket_path(), '', 0o600)
            dh.write(inst.launchd_plist_path(), '<plist/>', 0o644)
            with mock.patch('subprocess.run', return_value=subprocess.CompletedProcess([], 0, '', '')):
                r = dh.post('/api/remote/install/cancel', {}, self.adm)
            self.assertEqual(r.status, 200, repr(r))
            self.assertFalse(os.path.exists(inst.launchd_plist_path()))
            self.assertFalse(os.path.exists(inst.ts_state_dir()))
            self.assertFalse(os.path.exists(inst.ts_socket_path()))

    def test_linux_archive_wrong_sha256_refused_and_nothing_installed(self):
        # Bug: Linux static archive install proceeds when SHA-256 checksum does not match published digest.
        inst = ds._remote_install
        self._clean_managed()
        self.addCleanup(self._clean_managed)
        fake_meta = json.dumps({'Version': '1.80.0', 'Tarballs': {'amd64': 'tailscale_1.80.0_amd64.tgz'}}).encode()
        fake_tgz = b'not-a-valid-tarball-with-wrong-hash'
        wrong_sha = ('0' * 64).encode()

        def fake_fetch(url, timeout=120):
            if url == inst.STABLE_META_URL:
                return fake_meta
            if url.endswith('.sha256'):
                return wrong_sha
            return fake_tgz

        with mock.patch.object(inst.platform, 'machine', return_value='x86_64'), \
                mock.patch.object(inst, '_fetch_bytes', side_effect=fake_fetch), \
                self.assertRaisesRegex(RuntimeError, 'SHA-256 mismatch'):
            inst._install_linux_static()
        self.assertFalse(os.path.exists(os.path.join(inst.ts_bin_dir(), 'tailscale')))
        self.assertFalse(os.path.exists(os.path.join(inst.ts_bin_dir(), 'tailscaled')))


if __name__ == '__main__':
    unittest.main()
