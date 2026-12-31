# SPDX-License-Identifier: Apache-2.0
"""Tests for the managed Tailscale `tailscale nc` isolation probe, TLS verification,
bounded certificate wait loop, process cleanup, and system Tailscale pass-through."""
import json
import os
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
import dashboard_server_remote_probe as probe
from dashboard_handlers import PORT, ds

# An unresolvable .ts.net name under RFC 6761 .invalid / non-existent host.
UNRESOLVABLE_FQDN = 'conveyor-probe.invalid.ts.net'
OTHER_FQDN = 'other-host.invalid.ts.net'
TS_IP = '100.64.10.20'
ORIGIN = f'https://{UNRESOLVABLE_FQDN}'


def _run_openssl(args):
    subprocess.run(['openssl', *args], check=True, capture_output=True, text=True)


def _generate_certs(folder):
    """Create a temporary CA, a leaf cert for UNRESOLVABLE_FQDN, one for OTHER_FQDN, and an untrusted self-signed cert."""
    ca_key = os.path.join(folder, 'ca.key')
    ca_cert = os.path.join(folder, 'ca.pem')
    _run_openssl([
        'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2',
        '-subj', '/CN=Conveyor Test CA',
        '-addext', 'basicConstraints=critical,CA:TRUE',
        '-addext', 'keyUsage=critical,keyCertSign,cRLSign',
        '-keyout', ca_key, '-out', ca_cert,
    ])

    def _make_leaf(name, cn, trusted=True):
        key = os.path.join(folder, f'{name}.key')
        cert = os.path.join(folder, f'{name}.pem')
        ext = os.path.join(folder, f'{name}.ext')
        with open(ext, 'w', encoding='utf-8') as f:
            f.write(f'subjectAltName=DNS:{cn}\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n')
        if not trusted:
            _run_openssl([
                'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2',
                '-subj', f'/CN={cn}', '-addext', f'subjectAltName=DNS:{cn}',
                '-keyout', key, '-out', cert,
            ])
            return cert, key
        csr = os.path.join(folder, f'{name}.csr')
        _run_openssl(['req', '-newkey', 'rsa:2048', '-nodes', '-subj', f'/CN={cn}', '-keyout', key, '-out', csr])
        _run_openssl([
            'x509', '-req', '-days', '2', '-in', csr, '-CA', ca_cert, '-CAkey', ca_key,
            '-CAcreateserial', '-extfile', ext, '-out', cert,
        ])
        return cert, key

    good = _make_leaf('good', UNRESOLVABLE_FQDN, trusted=True)
    wrong = _make_leaf('wrong', OTHER_FQDN, trusted=True)
    untrusted = _make_leaf('untrusted', UNRESOLVABLE_FQDN, trusted=False)
    return ca_cert, good, wrong, untrusted


class _LocalTlsServer:
    """Minimal threaded TCP/TLS server that can drop early connections to simulate pending certs."""

    def __init__(self, cert_path, key_path, status=401, fail_first=0):
        self.status = status
        self.fail_first = fail_first
        self.attempts = 0
        self.requests = []
        self._lock = threading.Lock()
        self._stop = threading.Event()
        self._ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self._ctx.load_cert_chain(certfile=cert_path, keyfile=key_path)
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind(('127.0.0.1', 0))
        self._sock.listen(16)
        self._sock.settimeout(0.2)
        self.port = self._sock.getsockname()[1]
        self._thread = threading.Thread(target=self._serve, daemon=True)
        self._thread.start()

    def _serve(self):
        while not self._stop.is_set():
            try:
                raw, _ = self._sock.accept()
            except TimeoutError:
                continue
            except OSError:
                break
            threading.Thread(target=self._handle, args=(raw,), daemon=True).start()

    def _handle(self, raw):
        with self._lock:
            self.attempts += 1
            attempt_no = self.attempts
            should_fail = attempt_no <= self.fail_first
            status = self.status
        if should_fail:
            try:
                raw.close()
            except OSError:
                pass
            return
        try:
            raw.settimeout(5.0)
            with self._ctx.wrap_socket(raw, server_side=True) as tls:
                data = b''
                while b'\r\n\r\n' not in data and len(data) < 8192:
                    chunk = tls.recv(4096)
                    if not chunk:
                        break
                    data += chunk
                with self._lock:
                    self.requests.append(data.decode('latin-1', errors='replace'))
                body = b'ok' if status == 200 else b'unauthorized'
                reason = 'OK' if status == 200 else 'Unauthorized'
                resp = (
                    f'HTTP/1.1 {status} {reason}\r\n'
                    f'Content-Length: {len(body)}\r\n'
                    f'Connection: close\r\n\r\n'
                ).encode('ascii') + body
                tls.sendall(resp)
        except (OSError, ssl.SSLError):
            pass
        finally:
            try:
                raw.close()
            except OSError:
                pass

    def close(self):
        self._stop.set()
        try:
            self._sock.close()
        except OSError:
            pass
        self._thread.join(timeout=2.0)


def _write_nc_stub(path, target_port, call_log, pid_log=None, hang=False, fail_stderr=None):
    """Create an executable stand-in tailscale CLI whose `nc` tunnels stdin/stdout to 127.0.0.1:target_port."""
    # stub: acts as `tailscale --socket=... nc <ip> <port>` forwarding to a local TLS test server without a daemon.
    script = f"""#!{sys.executable}
import os, select, signal, socket, sys, time

args = sys.argv[1:]
with open({call_log!r}, 'a', encoding='utf-8') as f:
    f.write(' '.join(args) + '\\n')

if 'nc' in args:
    if {pid_log!r}:
        with open({pid_log!r}, 'a', encoding='utf-8') as f:
            f.write(str(os.getpid()) + '\\n')
    if {fail_stderr!r}:
        sys.stderr.write({fail_stderr!r} + '\\n')
        sys.stderr.flush()
        sys.exit(1)
    if {hang!r}:
        signal.signal(signal.SIGTERM, signal.SIG_DFL)
        while True:
            time.sleep(0.5)
    s = socket.create_connection(('127.0.0.1', {int(target_port)}), timeout=5)
    in_fd = sys.stdin.fileno()
    out_fd = sys.stdout.fileno()
    s_fd = s.fileno()
    os.set_blocking(in_fd, False)
    os.set_blocking(out_fd, False)
    os.set_blocking(s_fd, False)
    to_sock = bytearray()
    to_out = bytearray()
    in_eof = False
    s_eof = False
    s_shut = False
    while not (s_eof and not to_out) and not (in_eof and s_eof and not to_sock and not to_out):
        rl = ([] if in_eof else [in_fd]) + ([] if s_eof else [s_fd])
        wl = ([s_fd] if to_sock else []) + ([out_fd] if to_out else [])
        r, w, _ = select.select(rl, wl, [], 0.1)
        if in_fd in r:
            try:
                c = os.read(in_fd, 16384)
                if c:
                    to_sock.extend(c)
                else:
                    in_eof = True
            except BlockingIOError:
                pass
            except OSError:
                in_eof = True
        if s_fd in r:
            try:
                c = os.read(s_fd, 16384)
                if c:
                    to_out.extend(c)
                else:
                    s_eof = True
            except BlockingIOError:
                pass
            except OSError:
                s_eof = True
        if s_fd in w and to_sock:
            try:
                n = os.write(s_fd, to_sock)
                del to_sock[:n]
            except BlockingIOError:
                pass
            except OSError:
                s_eof = True
                to_sock.clear()
        if out_fd in w and to_out:
            try:
                n = os.write(out_fd, to_out)
                del to_out[:n]
            except BlockingIOError:
                pass
            except OSError:
                break
        if in_eof and not to_sock and not s_shut:
            s_shut = True
            try:
                s.shutdown(socket.SHUT_WR)
            except OSError:
                pass
    s.close()
    sys.exit(0)
sys.exit(1)
"""
    dh.write(path, script, 0o755)


def _ts_status(fqdn=UNRESOLVABLE_FQDN, ips=(TS_IP,)):
    return json.dumps({
        'BackendState': 'Running',
        'Self': {'DNSName': f'{fqdn}.', 'TailscaleIPs': list(ips)},
        'CurrentTailnet': {'MagicDNSEnabled': True},
        'CertDomains': [fqdn],
    })


def _make_ctrl_runner(status_text=None):
    calls = []
    st = _ts_status() if status_text is None else status_text

    def _runner(ts_path, args, timeout=15):
        calls.append((ts_path, list(args)))
        clean = [a for a in args if not a.startswith('--socket=')]
        if clean == ['status', '--json']:
            return subprocess.CompletedProcess([ts_path, *args], 0, st, '')
        if clean == ['serve', 'status', '--json']:
            return subprocess.CompletedProcess([ts_path, *args], 0, '{}', '')
        if len(clean) == 3 and clean[0] == 'serve' and clean[1].startswith('--https=') and clean[2] == 'off':
            return subprocess.CompletedProcess([ts_path, *args], 0, '', '')
        if clean[:1] == ['serve'] and '--bg' in clean:
            return subprocess.CompletedProcess([ts_path, *args], 0, '', '')
        raise AssertionError(f'unexpected tailscale call: {args!r}')

    return _runner, calls


def _pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    stat_path = f'/proc/{pid}/stat'
    if os.path.exists(stat_path):
        try:
            with open(stat_path, encoding='utf-8') as f:
                parts = f.read().split()
            if len(parts) > 2 and parts[2] == 'Z':
                return False
        except OSError:
            pass
    return True


class ManagedTailscaleNcProbe(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._cert_dir = tempfile.TemporaryDirectory(prefix='ts-probe-certs-')
        cls.ca_cert, cls.good_pair, cls.wrong_pair, cls.untrusted_pair = _generate_certs(cls._cert_dir.name)

    @classmethod
    def tearDownClass(cls):
        cls._cert_dir.cleanup()

    def setUp(self):
        dh.fresh()
        ds.clear_pairing()
        self.adm = dh.login(label='admin-probe')[1]
        self.tmp = tempfile.TemporaryDirectory(prefix='ts-probe-run-')
        self.addCleanup(self.tmp.cleanup)
        self.sock = os.path.join(self.tmp.name, 'tailscaled.sock')
        self.base_args = [f'--socket={self.sock}']
        self.ts_stub = os.path.join(self.tmp.name, 'tailscale')
        self.call_log = os.path.join(self.tmp.name, 'calls.log')
        self.pid_log = os.path.join(self.tmp.name, 'pids.log')

    def tearDown(self):
        ds.clear_pairing()

    def _run_enable(self, runner, *, managed=True):
        target = (self.ts_stub, self.base_args, True) if managed else (self.ts_stub, [], False)
        with mock.patch.dict(os.environ, {'SSL_CERT_FILE': self.ca_cert}), \
                mock.patch.object(ds._remote, 'find_tailscale', return_value=self.ts_stub), \
                mock.patch.object(ds._remote, '_tailscale_target', return_value=target), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
            return dh.post('/api/remote', {'action': 'enable'}, self.adm)

    def test_managed_nc_probe_401_saves_and_200_turns_serve_off_for_unresolvable_name(self):
        # Bug: managed userspace Tailscale probes host DNS instead of `tailscale nc`, failing with Errno 8.
        with self.assertRaises(socket.gaierror):
            socket.getaddrinfo(UNRESOLVABLE_FQDN, 443)

        srv = _LocalTlsServer(*self.good_pair, status=401)
        self.addCleanup(srv.close)
        _write_nc_stub(self.ts_stub, srv.port, self.call_log)

        runner, _ = _make_ctrl_runner()
        r401 = self._run_enable(runner, managed=True)
        self.assertEqual(r401.status, 200, repr(r401))
        self.assertEqual(dh.store().get('remote'), {'origin': ORIGIN, 'port': 443})
        logged = dh.read(self.call_log)
        self.assertIn(f'--socket={self.sock} nc {TS_IP} 443', logged)
        self.assertTrue(srv.requests, 'TLS server must receive the forged-Host request via nc')
        req_text = srv.requests[0]
        self.assertIn('GET /me HTTP/1.1', req_text)
        self.assertIn(f'Host: localhost:{PORT}', req_text)
        self.assertIn('Connection: X-Forwarded-Host, X-Forwarded-For', req_text)

        # 200 from the TLS server turns Serve off and clears/refuses saving remote.
        srv.status = 200
        dh.edit_store(lambda st: st.pop('remote', None))
        runner2, calls2 = _make_ctrl_runner()
        r200 = self._run_enable(runner2, managed=True)
        self.assertEqual(r200.status, 502, repr(r200))
        self.assertTrue(any('off' in a and '--https=443' in a for _, a in calls2), repr(calls2))
        self.assertNotIn('remote', dh.store())

    def test_managed_nc_probe_rejects_wrong_name_and_untrusted_cert(self):
        # Bug: TLS verification skipped or disabled, or bad certificates retried for 2 minutes instead of failing immediately.
        for label, pair, expected_msg in (
            ('wrong-hostname', self.wrong_pair, probe.WRONG_HOST_MSG),
            ('untrusted-self-signed', self.untrusted_pair, probe.UNTRUSTED_CERT_MSG),
        ):
            with self.subTest(label):
                srv = _LocalTlsServer(*pair, status=401)
                self.addCleanup(srv.close)
                stub = os.path.join(self.tmp.name, f'ts-{label}')
                log = os.path.join(self.tmp.name, f'log-{label}')
                _write_nc_stub(stub, srv.port, log)
                runner, calls = _make_ctrl_runner()
                with mock.patch.dict(os.environ, {'SSL_CERT_FILE': self.ca_cert}), \
                        mock.patch.object(ds._remote, 'find_tailscale', return_value=stub), \
                        mock.patch.object(ds._remote, '_tailscale_target', return_value=(stub, self.base_args, True)), \
                        mock.patch.object(ds._remote, '_run_ts', side_effect=runner):
                    r = dh.post('/api/remote', {'action': 'enable'}, self.adm)
                self.assertEqual(r.status, 502, repr(r))
                self.assertEqual(r.json()['error'], expected_msg)
                self.assertEqual(srv.attempts, 1, 'bad certificate must fail immediately without retrying')
                self.assertTrue(any('off' in a and '--https=443' in a for _, a in calls), repr(calls))
                self.assertNotIn('remote', dh.store())

    def test_cert_wait_retries_and_enables_on_third_try_without_second_press(self):
        # Bug: first transient cert-not-ready handshake failures abort Turn on remote access instead of retrying.
        inst = ds._remote_install
        srv = _LocalTlsServer(*self.good_pair, status=401, fail_first=2)
        self.addCleanup(srv.close)
        _write_nc_stub(self.ts_stub, srv.port, self.call_log)

        # Button flow (POST /api/remote).
        runner, _ = _make_ctrl_runner()
        with mock.patch.object(probe, 'CERT_RETRY_SECONDS', 0.05):
            r = self._run_enable(runner, managed=True)
        self.assertEqual(r.status, 200, repr(r))
        self.assertEqual(srv.attempts, 3)
        self.assertEqual(dh.store().get('remote'), {'origin': ORIGIN, 'port': 443})

        # Job flow (_step_enable_serve): updates detail to "Getting the certificate from Tailscale".
        dh.edit_store(lambda st: st.pop('remote', None))
        srv.attempts = 0
        srv.fail_first = 2
        details = []
        orig_update = inst._update_job

        def _capture_update(**fields):
            if 'detail' in fields:
                details.append(fields['detail'])
            return orig_update(**fields)

        runner2, _ = _make_ctrl_runner()
        self.addCleanup(lambda: os.path.exists(inst.ts_job_path()) and os.remove(inst.ts_job_path()))
        with mock.patch.dict(os.environ, {'SSL_CERT_FILE': self.ca_cert}), \
                mock.patch.object(probe, 'CERT_RETRY_SECONDS', 0.05), \
                mock.patch.object(inst, 'ts_socket_path', return_value=self.sock), \
                mock.patch.object(inst, '_update_job', side_effect=_capture_update), \
                mock.patch.object(inst, '_run_cancellable', return_value=(0, '', '')), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner2):
            inst._CANCEL_EVENT.clear()
            inst._STOP_EVENT.clear()
            inst._step_enable_serve(self.ts_stub, PORT, 'max')
        self.assertEqual(srv.attempts, 3)
        self.assertIn(probe.CERT_WAIT_DETAIL, details)
        self.assertEqual(dh.store().get('remote'), {'origin': ORIGIN, 'port': 443})
        self.assertEqual(inst.read_job().get('status'), 'connected')

    def test_timeout_and_nc_error_turn_serve_off_and_leave_no_nc_process(self):
        # Bug: timeout leaves Serve on, leaks `nc` child processes, or exposes raw errno/command lines.
        _write_nc_stub(self.ts_stub, 1, self.call_log, pid_log=self.pid_log, hang=True)
        runner, calls = _make_ctrl_runner()
        with mock.patch.object(probe, 'CERT_RETRY_SECONDS', 0.05), \
                mock.patch.object(probe, 'CERT_WAIT_SECONDS', 0.35), \
                mock.patch.object(ds._remote, 'PROBE_TIMEOUT', 0.2):
            r = self._run_enable(runner, managed=True)
        self.assertEqual(r.status, 502, repr(r))
        err = r.json()['error']
        self.assertEqual(err, probe.CERT_TIMEOUT_MSG)
        for bad in ('Errno', '--socket', 'nc ', 'tailscale nc', 'exit '):
            self.assertNotIn(bad, err)
        self.assertTrue(any('off' in a and '--https=443' in a for _, a in calls), repr(calls))
        self.assertNotIn('remote', dh.store())
        pids = [int(ln) for ln in dh.read(self.pid_log).splitlines() if ln.strip()]
        self.assertTrue(pids, 'stand-in nc must have run')
        for pid in pids:
            self.assertFalse(_pid_alive(pid), f'nc process {pid} was left running after timeout')

        # Non-zero `nc` exit (connection refused) fails immediately with plain words and turns Serve off.
        stub_ref = os.path.join(self.tmp.name, 'ts-refused')
        _write_nc_stub(stub_ref, 1, self.call_log, fail_stderr='dial tcp 100.64.10.20:443: connect: connection refused')
        runner2, calls2 = _make_ctrl_runner()
        with mock.patch.dict(os.environ, {'SSL_CERT_FILE': self.ca_cert}), \
                mock.patch.object(ds._remote, 'find_tailscale', return_value=stub_ref), \
                mock.patch.object(ds._remote, '_tailscale_target', return_value=(stub_ref, self.base_args, True)), \
                mock.patch.object(ds._remote, '_run_ts', side_effect=runner2):
            r_ref = dh.post('/api/remote', {'action': 'enable'}, self.adm)
        self.assertEqual(r_ref.status, 502, repr(r_ref))
        self.assertEqual(r_ref.json()['error'], probe.CONN_REFUSED_MSG)
        self.assertTrue(any('off' in a and '--https=443' in a for _, a in calls2), repr(calls2))

        # Missing TailscaleIPs fails cleanly without falling back to host DNS.
        runner3, calls3 = _make_ctrl_runner(status_text=_ts_status(ips=()))
        r_noip = self._run_enable(runner3, managed=True)
        self.assertEqual(r_noip.status, 502, repr(r_noip))
        self.assertEqual(r_noip.json()['error'], probe.MISSING_IP_MSG)
        self.assertTrue(any('off' in a and '--https=443' in a for _, a in calls3), repr(calls3))

    def test_system_tailscale_never_calls_nc(self):
        # Bug: system Tailscale path accidentally spawns `tailscale nc` or alters 202 pending behavior.
        _write_nc_stub(self.ts_stub, 1, self.call_log)
        runner, _ = _make_ctrl_runner()
        with mock.patch.object(ds._remote.http.client, 'HTTPSConnection', side_effect=OSError('network down')), \
                mock.patch.object(ds._remote.ssl, 'create_default_context', return_value=object()):
            r = self._run_enable(runner, managed=False)
        self.assertEqual(r.status, 202, repr(r))
        self.assertTrue(r.json()['pending'])
        self.assertFalse(os.path.exists(self.call_log), 'system Tailscale must not invoke nc')

    def test_pick_tailscale_ip_and_error_classification(self):
        # Bug: invalid or flag-like TailscaleIPs passed to nc, or fatal errors misclassified as cert-pending.
        self.assertEqual(probe.pick_tailscale_ip({'TailscaleIPs': ['fd7a::1', TS_IP]}, {}), TS_IP)
        self.assertEqual(probe.pick_tailscale_ip({'TailscaleIPs': ['fd7a::1']}, {}), 'fd7a::1')
        self.assertEqual(probe.pick_tailscale_ip({}, {'TailscaleIPs': [TS_IP]}), TS_IP)
        self.assertIsNone(probe.pick_tailscale_ip({'TailscaleIPs': ['--flag', 'not-an-ip']}, {}))
        self.assertTrue(probe.is_cert_pending_reason(probe.CERT_PENDING_MSG))
        for fatal in (probe.WRONG_HOST_MSG, probe.UNTRUSTED_CERT_MSG, probe.MISSING_IP_MSG,
                      probe.CONN_REFUSED_MSG, probe.CONN_TIMEOUT_MSG, probe.CONN_FAILED_MSG, probe.READ_FAILED_MSG):
            self.assertFalse(probe.is_cert_pending_reason(fatal), fatal)


if __name__ == '__main__':
    unittest.main()
