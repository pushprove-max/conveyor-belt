# SPDX-License-Identifier: Apache-2.0
"""Handler tests for voice config/transcription API (dashboard_server_voice.py) and Permissions-Policy headers."""
import base64
import datetime
import email.parser
import email.policy
import http.server
import io
import ipaddress
import json
import os
import shutil
import ssl
import stat
import subprocess
import tempfile
import threading
import unittest
import wave
from pathlib import Path
from unittest import mock

import dashboard_handlers as h
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID

VOICE_MOD = h.ds._voice if hasattr(h.ds, '_voice') else __import__('dashboard_server_voice')
PW_MEMBER = 'ana horse battery'


def _make_wav(rate=16000, channels=1, width=2, frames=1600):
    buf = io.BytesIO()
    with wave.open(buf, 'wb') as wf:
        wf.setnchannels(channels)
        wf.setsampwidth(width)
        wf.setframerate(rate)
        wf.writeframes(b'\x00' * (frames * channels * width))
    return buf.getvalue()


def _raw_post(path, raw_bytes, jar=None, origin=h.U, ctype='application/json', host=h.H, extra=()):
    headers = list(h.page(origin, ctype, host)) + list(extra)
    if jar:
        headers.append(('Cookie', jar.header()))
    return h.call('POST', path, raw_bytes, headers)


def _write_local_stub(directory, name, body):
    path = os.path.join(directory, name)
    h.write(path, body, 0o755)
    return path


def _self_signed_cert(tmp_dir):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    subject = issuer = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, '127.0.0.1')])
    now = datetime.datetime.now(datetime.timezone(datetime.timedelta(0)))  # Python 3.9+; ruff 0.17 enables UP017 by default
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(minutes=5))
        .not_valid_after(now + datetime.timedelta(hours=1))
        .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.IPv4Address('127.0.0.1'))]), critical=False)
        .sign(key, hashes.SHA256())
    )
    cert_path = os.path.join(tmp_dir, 'cert.pem')
    key_path = os.path.join(tmp_dir, 'key.pem')
    with open(cert_path, 'wb') as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    with open(key_path, 'wb') as f:
        f.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL, serialization.NoEncryption()))
    return cert_path, key_path


def _parse_multipart(content_type, body):
    raw_msg = f'Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n'.encode() + body
    msg = email.parser.BytesParser(policy=email.policy.default).parsebytes(raw_msg)
    parts = {}
    for part in msg.iter_parts():
        name = part.get_param('name', header='content-disposition')
        parts[name] = {
            'filename': part.get_filename(),
            'ctype': part.get_content_type(),
            'payload': part.get_payload(decode=True),
        }
    return parts


class _StubEndpointServer:
    def __init__(self, use_tls=False, cert_path=None, key_path=None):
        self.requests = []
        self.response = (200, {'Content-Type': 'application/json'}, json.dumps({'text': 'hello endpoint'}).encode('utf-8'))
        self.redirect_to = None
        parent = self

        class _H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                length = int(self.headers.get('Content-Length', '0'))
                body = self.rfile.read(length)
                parent.requests.append({
                    'path': self.path,
                    'content_type': self.headers.get('Content-Type', ''),
                    'auth': self.headers.get('Authorization', ''),
                    'body': body,
                })
                if parent.redirect_to:
                    self.send_response(302)
                    self.send_header('Location', parent.redirect_to)
                    self.send_header('Content-Length', '0')
                    self.end_headers()
                    return
                code, hdrs, out = parent.response
                self.send_response(code)
                for k, v in hdrs.items():
                    self.send_header(k, v)
                self.send_header('Content-Length', str(len(out)))
                self.end_headers()
                self.wfile.write(out)

        self.httpd = http.server.ThreadingHTTPServer(('127.0.0.1', 0), _H)
        self.port = self.httpd.server_address[1]
        self.scheme = 'https' if use_tls else 'http'
        if use_tls:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(cert_path, key_path)
            self.httpd.socket = ctx.wrap_socket(self.httpd.socket, server_side=True)
        self.url = f'{self.scheme}://127.0.0.1:{self.port}/v1/audio/transcriptions'
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *args):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(timeout=5)


class VoiceApiTest(unittest.TestCase):
    def setUp(self):
        h.fresh()
        _, self.admin = h.login()
        self.assertIsNone(h.cli_add('ana', PW_MEMBER, admin=False))
        _, self.member = h.login(user='ana', password=PW_MEMBER)
        self.tmp = tempfile.TemporaryDirectory(prefix='conveyor-voice-test-')
        self.addCleanup(self.tmp.cleanup)
        self.cfg_path = VOICE_MOD.config_path()

    def test_config_auth_masking_modes_and_fail_closed(self):
        # Bug it catches: /api/voice/config exposing raw API keys, letting non-admins or cross-origin callers write,
        # skipping logout rechecks, writing non-0600 files, or silently falling back to browser on corrupt/symlinked config.
        self.assertEqual(h.get('/api/voice/config', None).status, 401)
        r = h.get('/api/voice/config', self.member)
        self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), r)
        self.assertEqual(r.json()['engine'], 'browser')
        self.assertFalse(r.json()['configured'])

        # Non-admin write -> 403; own_page() failures -> 403; unauthed write -> 401.
        self.assertEqual(h.post('/api/voice/config', {'engine': 'browser'}, None).status, 401)
        self.assertEqual(h.post('/api/voice/config', {'engine': 'browser'}, self.member).status, 403)
        for label, kw in [('origin', {'origin': 'https://evil.example'}), ('host', {'host': 'evil.example:8443'}), ('ctype', {'ctype': 'text/plain'})]:
            with self.subTest(own_page=label):
                self.assertEqual(h.post('/api/voice/config', {'engine': 'browser'}, self.admin, **kw).status, 403)

        # Logout mid-body recheck -> 401.
        orig_json_body = h.ds.Handler.json_body

        def drop_session(handler_self, limit):
            out = orig_json_body(handler_self, limit)
            h.ds.SESSIONS.clear()
            return out

        with mock.patch.object(h.ds.Handler, 'json_body', drop_session):
            self.assertEqual(h.post('/api/voice/config', {'engine': 'browser'}, self.admin).status, 401)
        _, self.admin = h.login()
        _, self.member = h.login(user='ana', password=PW_MEMBER)

        # Validation rejects disallowed CLI, missing CLI, non-loopback HTTP, URL creds/fragment, bad language, unknown keys.
        stub_dir = os.path.join(self.tmp.name, 'bin')
        os.makedirs(stub_dir, mode=0o755)
        bad_payloads = [
            {'engine': 'invalid'},
            {'engine': 'browser', 'extra': 1},
            {'engine': 'browser', 'language': 'en;rm -rf /'},
            {'engine': 'local', 'localCmd': ''},
            {'engine': 'local', 'localCmd': 'bash'},
            {'engine': 'local', 'localCmd': 'whisper-cli'},
            {'engine': 'local', 'localCmd': '/tmp/\x85/whisper-cli'},
            {'engine': 'browser', 'localModel': 'base\x9bmodel'},
            {'engine': 'endpoint', 'endpointUrl': ''},
            {'engine': 'endpoint', 'endpointUrl': 'http://api.example.com/v1/audio/transcriptions'},
            {'engine': 'endpoint', 'endpointUrl': 'https://user:pass@api.example.com/v1/audio/transcriptions'},
            {'engine': 'endpoint', 'endpointUrl': 'https://api.example.com/v1/audio/transcriptions#frag'},
            {'engine': 'endpoint', 'endpointUrl': 'https://api.example.com/v1/\x85audio/transcriptions'},
            {'engine': 'endpoint', 'endpointUrl': 'https://api.example.com/v1/audio/transcriptions', 'apiKey': 'bad\nkey'},
            {'engine': 'endpoint', 'endpointUrl': 'https://api.example.com/v1/audio/transcriptions', 'apiKey': 'bad\x9bkey'},
        ]
        with mock.patch.dict(os.environ, {'PATH': stub_dir}):
            for payload in bad_payloads:
                with self.subTest(payload=payload):
                    r_bad = h.post('/api/voice/config', payload, self.admin)
                    self.assertEqual(r_bad.status, 400, r_bad)
                    if 'extra' in payload:
                        self.assertEqual(r_bad.json()['error'], 'unknown field(s): extra')

        # Save local mode with executable stub on PATH.
        cli = _write_local_stub(stub_dir, 'whisper-cli', '#!/usr/bin/env bash\necho ok\n')
        with mock.patch.dict(os.environ, {'PATH': stub_dir + os.pathsep + os.environ.get('PATH', '')}):
            r = h.post('/api/voice/config', {'engine': 'local', 'localCmd': cli, 'language': 'en'}, self.admin)
            self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), r)
            self.assertEqual(r.json()['engine'], 'local')
            self.assertTrue(r.json()['localAvailable'])
        self.assertEqual(stat.S_IMODE(os.stat(self.cfg_path).st_mode), 0o600)

        # Save endpoint mode with raw apiKey -> encrypted at rest, never echoed in GET/POST or disk.
        secret = 'sk-test-voice-secret-9876543210'
        r = h.post('/api/voice/config', {
            'engine': 'endpoint',
            'endpointUrl': 'https://api.example.com/v1/audio/transcriptions',
            'model': 'whisper-1',
            'apiKey': secret,
            'language': 'en-US',
        }, self.admin)
        self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), r)
        self.assertNotIn(secret, r.text)
        self.assertTrue(r.json()['hasApiKey'])
        self.assertEqual(r.json()['apiKeyMasked'], '****')
        raw_disk = Path(self.cfg_path).read_text(encoding='utf-8')
        self.assertNotIn(secret, raw_disk)
        self.assertTrue(json.loads(raw_disk)['encryptedKey'])

        g = h.get('/api/voice/config', self.member)
        self.assertEqual((g.status, g.headers.get('Cache-Control')), (200, 'no-store'), g)
        self.assertNotIn(secret, g.text)
        self.assertNotIn('encryptedKey', g.json())
        self.assertEqual(g.json()['apiKeyMasked'], '****')

        # Omitting apiKey keeps encryptedKey; empty apiKey clears it.
        r2 = h.post('/api/voice/config', {'engine': 'endpoint', 'endpointUrl': 'https://api.example.com/v1/audio/transcriptions'}, self.admin)
        self.assertTrue(r2.json()['hasApiKey'])
        r3 = h.post('/api/voice/config', {'engine': 'endpoint', 'endpointUrl': 'https://api.example.com/v1/audio/transcriptions', 'apiKey': ''}, self.admin)
        self.assertFalse(r3.json()['hasApiKey'])

        # apiKeyRef sets reference name without leaking env value.
        with mock.patch.dict(os.environ, {'VOICE_TEST_KEY': 'env-secret-value'}):
            r4 = h.post('/api/voice/config', {
                'engine': 'endpoint',
                'endpointUrl': 'http://127.0.0.1:9999/v1/audio/transcriptions',
                'apiKeyRef': 'VOICE_TEST_KEY',
            }, self.admin)
            self.assertEqual(r4.status, 200, r4)
            self.assertNotIn('env-secret-value', r4.text)
            self.assertEqual(r4.json()['apiKeyRef'], 'VOICE_TEST_KEY')
            self.assertTrue(r4.json()['hasApiKey'])

        # Browser mode rejects /api/voice/transcribe with 409 (no silent fallback).
        self.assertEqual(h.post('/api/voice/config', {'engine': 'browser'}, self.admin).status, 200)
        wav_b64 = base64.b64encode(_make_wav()).decode('ascii')
        tr = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
        self.assertEqual((tr.status, tr.headers.get('Cache-Control')), (409, 'no-store'), tr)

        # Corrupt JSON fails closed with 500 instead of silently defaulting to browser.
        Path(self.cfg_path).write_text('{bad json', encoding='utf-8')
        self.assertEqual(h.get('/api/voice/config', self.admin).status, 500)

        # Symlinked config fails closed with 500.
        target = os.path.join(self.tmp.name, 'target.json')
        Path(target).write_text(json.dumps({'engine': 'browser'}), encoding='utf-8')
        os.unlink(self.cfg_path)
        os.symlink(target, self.cfg_path)
        self.assertEqual(h.get('/api/voice/config', self.admin).status, 500)

    def test_transcribe_validation_and_bounds(self):
        # Bug it catches: /api/voice/transcribe accepting unauthenticated/cross-origin requests, bad MIME types,
        # non-16kHz/stereo/8-bit/truncated/empty/>120s WAV payloads, or oversized bodies.
        wav = _make_wav()
        wav_b64 = base64.b64encode(wav).decode('ascii')

        self.assertEqual(h.post('/api/voice/transcribe', {'audio': wav_b64}, None).status, 401)
        self.assertEqual(h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member, origin='https://evil.example').status, 403)
        self.assertEqual(_raw_post('/api/voice/transcribe', wav, self.member, ctype='audio/mpeg').status, 415)
        self.assertEqual(h.post('/api/voice/transcribe', {'audio': wav_b64, 'mime': 'audio/mpeg'}, self.member).status, 415)
        self.assertEqual(h.post('/api/voice/transcribe', {'audio': '!!!not-b64!!!'}, self.member).status, 400)
        self.assertEqual(h.post('/api/voice/transcribe', {'audio': base64.b64encode(b'not a wav').decode()}, self.member).status, 400)
        r_extra = h.post('/api/voice/transcribe', {'audio': wav_b64, 'extra': 1}, self.member)
        self.assertEqual(r_extra.status, 400, r_extra)
        self.assertEqual(r_extra.json()['error'], 'unknown field(s): extra')

        # Wrong sample rate, channels, width, empty frames, truncated data, >120 s duration.
        bad_wavs = [
            ('8khz', _make_wav(rate=8000), 400),
            ('stereo', _make_wav(channels=2), 400),
            ('8bit', _make_wav(width=1), 400),
            ('empty-frames', _make_wav(frames=0), 400),
            ('truncated', _make_wav(frames=1600)[:-10], 400),
            ('too-long', _make_wav(frames=16000 * 121), 413),
        ]
        for label, bad, want in bad_wavs:
            with self.subTest(wav=label):
                r = _raw_post('/api/voice/transcribe', bad, self.member, ctype='audio/wav')
                self.assertEqual(r.status, want, f'{label}: {r}')

        # Oversized Content-Length -> 413 without reading huge payload.
        r = h.call('POST', '/api/voice/transcribe', b'', list(h.page(h.U, 'audio/wav', h.H)) + [
            ('Cookie', self.member.header()),
            ('Content-Length', str(VOICE_MOD.MAX_WAV_BYTES + 1)),
        ])
        self.assertEqual(r.status, 413, r)

        # Logout mid-body recheck -> 401.
        orig_read = VOICE_MOD._read_transcribe_request

        def drop_after_read(handler_self):
            out = orig_read(handler_self)
            h.ds.SESSIONS.clear()
            return out

        with mock.patch.object(VOICE_MOD, '_read_transcribe_request', drop_after_read):
            self.assertEqual(h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member).status, 401)

    def test_transcribe_local_offline_cleanup_busy_and_timeout(self):
        # Bug it catches: local transcriber missing HF_HUB_OFFLINE=1, leaking 0600 temp WAV files on success/failure,
        # allowing concurrent local jobs instead of returning 429, or missing 90 s timeout handling.
        stub_dir = os.path.join(self.tmp.name, 'bin')
        os.makedirs(stub_dir, mode=0o755)
        rec_file = os.path.join(self.tmp.name, 'record.json')
        stub = _write_local_stub(stub_dir, 'whisper-cli', f'''#!/usr/bin/env python3
import json, os, stat, sys
wav = sys.argv[sys.argv.index('-f') + 1]
with open({rec_file!r}, 'w') as f:
    json.dump({{'argv': sys.argv, 'wav': wav, 'mode': stat.S_IMODE(os.stat(wav).st_mode), 'offline': os.environ.get('HF_HUB_OFFLINE')}}, f)
if os.environ.get('VOICE_STUB_FAIL') == '1':
    print('boom', file=sys.stderr)
    sys.exit(2)
print('local transcript text')
''')
        self.assertEqual(h.post('/api/voice/config', {'engine': 'local', 'localCmd': stub, 'language': 'en'}, self.admin).status, 200)
        wav = _make_wav()
        wav_b64 = base64.b64encode(wav).decode('ascii')

        # Success path: HF_HUB_OFFLINE=1 even when parent env says 0, 0600 temp file deleted afterward.
        with mock.patch.dict(os.environ, {'HF_HUB_OFFLINE': '0', 'VOICE_STUB_FAIL': '0'}):
            r = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
        self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), r)
        self.assertEqual(r.json(), {'text': 'local transcript text'})
        rec = json.loads(Path(rec_file).read_text(encoding='utf-8'))
        self.assertEqual(rec['offline'], '1')
        self.assertEqual(rec['mode'], 0o600)
        self.assertEqual(rec['argv'][1:4], ['-nt', '-f', rec['wav']])
        self.assertEqual(rec['argv'][4:6], ['-l', 'en'])
        self.assertFalse(os.path.exists(rec['wav']))
        self.assertFalse(os.path.exists(os.path.dirname(rec['wav'])))

        # Failure path: temp WAV still cleaned up, returns 502 with no fallback.
        with mock.patch.dict(os.environ, {'VOICE_STUB_FAIL': '1'}):
            r_fail = _raw_post('/api/voice/transcribe', wav, self.member, ctype='audio/wav')
        self.assertEqual((r_fail.status, r_fail.headers.get('Cache-Control')), (502, 'no-store'), r_fail)
        rec_fail = json.loads(Path(rec_file).read_text(encoding='utf-8'))
        self.assertFalse(os.path.exists(rec_fail['wav']))

        # mlx_whisper sidecar .txt output path.
        mlx_stub = _write_local_stub(stub_dir, 'mlx_whisper', '''#!/usr/bin/env python3
import os, sys
out_dir = sys.argv[sys.argv.index('--output-dir') + 1]
with open(os.path.join(out_dir, 'audio.txt'), 'w') as f:
    f.write('mlx sidecar text\\n')
''')
        self.assertEqual(h.post('/api/voice/config', {'engine': 'local', 'localCmd': mlx_stub}, self.admin).status, 200)
        r_mlx = _raw_post('/api/voice/transcribe', wav, self.member, ctype='audio/wav')
        self.assertEqual(r_mlx.status, 200, r_mlx)
        self.assertEqual(r_mlx.json(), {'text': 'mlx sidecar text'})

        # Single in-flight lock returns 429 when busy.
        acquired = VOICE_MOD._LOCAL_JOB_LOCK.acquire(blocking=False)
        self.assertTrue(acquired)
        try:
            r_busy = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
            self.assertEqual((r_busy.status, r_busy.headers.get('Cache-Control')), (429, 'no-store'), r_busy)
        finally:
            VOICE_MOD._LOCAL_JOB_LOCK.release()

        # Timeout returns 504.
        with mock.patch.object(VOICE_MOD.subprocess, 'run', side_effect=subprocess.TimeoutExpired(cmd=[mlx_stub], timeout=90)):
            r_to = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
        self.assertEqual((r_to.status, r_to.headers.get('Cache-Control')), (504, 'no-store'), r_to)

    def test_transcribe_endpoint_https_multipart_and_no_redirects(self):
        # Bug it catches: endpoint engine skipping TLS verification, following redirects, sending malformed multipart,
        # omitting model/language/Bearer key, silently falling back on missing apiKeyRef, or dropping no-store.
        cert_path, key_path = _self_signed_cert(self.tmp.name)
        test_ctx = ssl.create_default_context(cafile=cert_path)
        wav = _make_wav()
        wav_b64 = base64.b64encode(wav).decode('ascii')

        with _StubEndpointServer(use_tls=True, cert_path=cert_path, key_path=key_path) as srv:
            r_cfg = h.post('/api/voice/config', {
                'engine': 'endpoint',
                'endpointUrl': srv.url,
                'model': 'whisper-1',
                'apiKey': 'sk-endpoint-secret',
                'language': 'en',
            }, self.admin)
            self.assertEqual(r_cfg.status, 200, r_cfg)

            with mock.patch.object(VOICE_MOD, '_ssl_context', return_value=test_ctx):
                r = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
            self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), r)
            self.assertEqual(r.json(), {'text': 'hello endpoint'})
            self.assertEqual(len(srv.requests), 1)
            req = srv.requests[0]
            self.assertEqual(req['auth'], 'Bearer sk-endpoint-secret')
            parts = _parse_multipart(req['content_type'], req['body'])
            self.assertEqual(parts['file']['filename'], 'audio.wav')
            self.assertEqual(parts['file']['ctype'], 'audio/wav')
            self.assertEqual(parts['file']['payload'], wav)
            self.assertEqual(parts['model']['payload'], b'whisper-1')
            self.assertEqual(parts['language']['payload'], b'en')

            # Unverified cert is refused when using default SSL context (proves TLS verification is on).
            r_tls = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
            self.assertEqual(r_tls.status, 502, r_tls)

            # Redirects are refused (never followed).
            srv.redirect_to = 'http://127.0.0.1:1/steal'
            with mock.patch.object(VOICE_MOD, '_ssl_context', return_value=test_ctx):
                r_redir = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
            self.assertEqual(r_redir.status, 502, r_redir)
            self.assertIn('redirect', r_redir.json()['error'].lower())

            # Invalid JSON response -> 502.
            srv.redirect_to = None
            srv.response = (200, {'Content-Type': 'application/json'}, b'{"wrong": 1}')
            with mock.patch.object(VOICE_MOD, '_ssl_context', return_value=test_ctx):
                r_bad = h.post('/api/voice/transcribe', {'audio': wav_b64}, self.member)
            self.assertEqual(r_bad.status, 502, r_bad)

        # Loopback HTTP works without an API key; missing apiKeyRef fails with 503.
        with _StubEndpointServer(use_tls=False) as http_srv:
            self.assertEqual(h.post('/api/voice/config', {
                'engine': 'endpoint',
                'endpointUrl': http_srv.url,
                'apiKey': '',
            }, self.admin).status, 200)
            r_http = _raw_post('/api/voice/transcribe', wav, self.member, ctype='audio/wav')
            self.assertEqual((r_http.status, r_http.json()), (200, {'text': 'hello endpoint'}), r_http)
            self.assertEqual(http_srv.requests[0]['auth'], '')

            self.assertEqual(h.post('/api/voice/config', {
                'engine': 'endpoint',
                'endpointUrl': http_srv.url,
                'apiKeyRef': 'MISSING_VOICE_ENV_KEY',
            }, self.admin).status, 200)
            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop('MISSING_VOICE_ENV_KEY', None)
                r_miss = _raw_post('/api/voice/transcribe', wav, self.member, ctype='audio/wav')
            self.assertEqual(r_miss.status, 503, r_miss)

            # C1 control character in apiKeyRef env value is rejected via _tracker._has_ctrl.
            with mock.patch.dict(os.environ, {'MISSING_VOICE_ENV_KEY': 'sk-\x85bad'}):
                r_ctrl = _raw_post('/api/voice/transcribe', wav, self.member, ctype='audio/wav')
            self.assertEqual(r_ctrl.status, 500, r_ctrl)
            self.assertIn('control characters', r_ctrl.json()['error'])

    def test_permissions_policy_headers_and_restart_files(self):
        # Bug it catches: Board or /terminal pages omitting Permissions-Policy: microphone=(self), Plan mockup
        # previews allowing microphone access, or RESTART_FILES omitting dashboard_server_voice.py.
        out = Path(h.OUT)
        shutil.copy(Path(h.VIEW) / 'terminal.html', out / 'terminal.html')
        for route in ('/', '/index.html', '/terminal', '/terminal/', '/terminal.html'):
            with self.subTest(route=route):
                r = h.get(route, self.admin)
                self.assertEqual(r.status, 200, f'{route}: {r}')
                self.assertEqual(r.headers.get_all('Permissions-Policy'), ['microphone=(self)'], route)

        req = object.__new__(h.ds.Handler)
        req.command = 'GET'
        req.path = '/plan/mockup'
        req.headers = h.ds.http.client.HTTPMessage()
        req.request_version = 'HTTP/1.1'
        req.requestline = 'GET /plan/mockup HTTP/1.1'
        req.client_address = ('127.0.0.1', 12345)
        req.wfile = io.BytesIO()
        req.mockup_reply('<p>hi</p>', source=True)
        raw = req.wfile.getvalue().decode('utf-8')
        self.assertIn('Permissions-Policy: microphone=()\r\n', raw)

        svc = os.path.join(h.SCRIPTS, 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=True)
        self.assertIn('.claude/scripts/dashboard_server_voice.py', res.stdout.splitlines())


if __name__ == '__main__':
    unittest.main()
