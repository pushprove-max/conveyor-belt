# SPDX-License-Identifier: Apache-2.0
"""Terminal file upload tests (POST /api/terms/<id>/upload)."""
import base64
import http.client
import io
import json
import os
import re
import socket
import stat
import subprocess
import tempfile
import threading
import time
import types
import unittest
import urllib.parse
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import H, U, ds
from fixture_dir import fixture_dir

PW2 = 'ana horse battery'
OCTET = 'application/octet-stream'
BASENAME_RE = re.compile(r'^[0-9]{8}T[0-9]{6}Z-[0-9]+-[A-Za-z0-9._-]+$')


def _raw_post(path, headers, body=b'', *, jar=None, client='127.0.0.1', conn=None, rfile=None):
    """Send raw HTTP/1.1 POST bytes through ds.Handler so tests control duplicate/missing headers and timeouts."""
    head = list(headers)
    if jar:
        head.append(('Cookie', jar.header()))
    raw = (f'POST {path} HTTP/1.1\r\n' + ''.join(f'{k}: {v}\r\n' for k, v in head) + '\r\n').encode('latin-1') + body
    h = ds.Handler.__new__(ds.Handler)
    h.server, h.client_address, h.directory, h.request = dh.SERVER, (client, 50000), dh.OUT, conn
    if conn is not None:
        h.connection = conn
    h.rfile = io.BytesIO(raw) if rfile is None else rfile
    h.wfile, h.close_connection = io.BytesIO(), False
    h.handle_one_request()
    resp = http.client.HTTPResponse(dh._Sock(h.wfile.getvalue()), method='POST')
    resp.begin()
    return dh.Reply(resp.status, resp.msg, resp.read()), h.close_connection


def _upload_headers(name, length, *, ctype=OCTET, origin=U, host=H, extra=()):
    head = [('Host', host), ('Content-Type', ctype), ('Content-Length', str(length))]
    if origin is not None:
        head.append(('Origin', origin))
    if name is not None:
        head.append(('X-File-Name', name))
    head.extend(extra)
    return head


def _audits():
    if not os.path.exists(dh.AU):
        return []
    with open(dh.AU, encoding='utf-8') as f:
        return [json.loads(line) for line in f if line.strip()]


def _last_upload_audit():
    rows = [r for r in _audits() if r.get('action') == 'term-upload']
    return rows[-1] if rows else None


def _make_session(sid, *, kind='shell-local', owner='max', cli=None, dead=False):
    s = {'id': sid, 'kind': kind, 'repo': 'api', 'owner': owner, 'dead': dead}
    if cli is not None:
        s['cli'] = cli
    return s


class _SlowRfile(io.BytesIO):
    """Stream wrapper that yields request headers and then a separate (e.g. truncated) body stream."""

    def __init__(self, header_bytes, body_bytes):
        super().__init__(header_bytes)
        self._body = io.BytesIO(body_bytes)
        self._headers_done = False

    def readline(self, size=-1):
        line = super().readline(size)
        if line in (b'\r\n', b'\n'):
            self._headers_done = True
        return line

    def read1(self, size=-1):
        if not self._headers_done:
            return super().read1(size)
        return self._body.read1(size)


class _TrickleRaw(io.RawIOBase):
    """Raw stream yielding HTTP headers first, then 1 byte per socket read while advancing a fake clock."""

    def __init__(self, header_bytes, body_len, clock, step):
        self._hdr = header_bytes
        self._hdr_sent = False
        self._left = body_len
        self._clock = clock
        self._step = step

    def readable(self):
        return True

    def readinto(self, b):
        if not self._hdr_sent:
            self._hdr_sent = True
            n = len(self._hdr)
            b[:n] = self._hdr
            return n
        if self._left <= 0:
            return 0
        self._left -= 1
        self._clock[0] += self._step
        b[0] = ord('x')
        return 1


class _FakeConn:
    def __init__(self, timeout=30.0):
        self.timeout = timeout
        self.seen = []

    def gettimeout(self):
        return self.timeout

    def settimeout(self, val):
        self.seen.append(val)
        self.timeout = val


class TerminalUploadRoute(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _upload(self, sid, name, data, jar, *, ctype=OCTET, origin=U, host=H, extra=()):
        return _raw_post(f'/api/terms/{sid}/upload',
                         _upload_headers(name, len(data), ctype=ctype, origin=origin, host=host, extra=extra),
                         data, jar=jar)

    def test_saves_varied_file_types_privately_with_metadata_only_audit(self):
        # Bug (#4034, D1): upload rejected non-image formats, set loose modes, broke basename invariant, or leaked
        # filenames/paths/contents into the term-upload audit record.
        _, jar = dh.login()
        sid = 'ct-up001'
        sessions = [_make_session(sid)]
        samples = [
            ('data.CSV', b'a,b\n1,2\n', 'data.csv'),
            ('meta.json', b'{"ok":true}', 'meta.json'),
            ('report.pdf', b'%PDF-1.4\n', 'report.pdf'),
            ('sheet.xlsx', b'PK\x03\x04xlsx', 'sheet.xlsx'),
            ('doc.docx', b'PK\x03\x04docx', 'doc.docx'),
            ('pic.png', b'\x89PNG\r\n\x1a\n', 'pic.png'),
            ('archive.zip', b'PK\x03\x04zip', 'archive.zip'),
            ('store.sqlite', b'SQLite format 3\x00', 'store.sqlite'),
            ('note-utf16.txt', 'hello'.encode('utf-16'), 'note-utf16.txt'),
            ('Makefile', b'all:\n\techo ok\n', 'Makefile'),
        ]
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            for raw_name, payload, want_name in samples:
                r, _ = self._upload(sid, raw_name, payload, jar)
                self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), (raw_name, r))
                body = r.json()
                self.assertEqual(set(body), {'path', 'name', 'bytes'})
                self.assertEqual(body['name'], want_name)
                self.assertEqual(body['bytes'], len(payload))
                path = body['path']
                expected_dir = os.path.join(tmp, 'conveyor-term-uploads', sid)
                self.assertEqual(os.path.dirname(path), expected_dir)
                self.assertRegex(os.path.basename(path), BASENAME_RE)
                self.assertEqual(stat.S_IMODE(os.stat(os.path.join(tmp, 'conveyor-term-uploads')).st_mode), 0o700)
                self.assertEqual(stat.S_IMODE(os.stat(expected_dir).st_mode), 0o700)
                self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)
                with open(path, 'rb') as f:
                    self.assertEqual(f.read(), payload)
                audit = _last_upload_audit()
                self.assertEqual(audit['result'], 'ok')
                self.assertEqual(audit['sessionId'], sid)
                self.assertEqual(audit['bytes'], len(payload))
                for k in ('name', 'filename', 'path', 'content'):
                    self.assertNotIn(k, audit)

    def test_filename_injection_folding_and_validation(self):
        # Bug (#4034, D1): shell metacharacters survived in extensions or malformed X-File-Name values passed.
        _, jar = dh.login()
        sid = 'ct-up002'
        sessions = [_make_session(sid)]
        folded = [
            ('notes.$(id)', 'notes.-id'),
            ('a.csv;reboot', 'a.csv-reboot'),
            (urllib.parse.quote('`whoami`.txt'), 'whoami.txt'),
            (urllib.parse.quote('a"b\'c.csv;rm -rf'), 'a-b-c.csv-rm-rf'),
            (urllib.parse.quote('C:\\Users\\demo\\my report (1).PDF'), 'my-report-1.pdf'),
            (urllib.parse.quote('r\u00e9sum\u00e9.pdf'), 'r-sum.pdf'),
            ('$$$', 'file'),
            ('a' * 90 + '.xlsx', 'a' * 64 + '.xlsx'),
        ]
        bad_names = [
            None,
            '',
            '.',
            '..',
            'dir/',
            urllib.parse.quote('a"b\'c.csv;rm -rf /'),
            'dir%2F..',
            '%2e%2e',
            'bad%ZZ.txt',
            'bad%2',
            '%ff.txt',
            'a%00b.txt',
            'a%0ab.txt',
            'a' * (ds.TERM_UPLOAD_HEADER_MAX + 1),
        ]
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            for raw_name, want_name in folded:
                r, _ = self._upload(sid, raw_name, b'ok', jar)
                self.assertEqual(r.status, 200, (raw_name, r))
                self.assertEqual(r.json()['name'], want_name)
                self.assertRegex(os.path.basename(r.json()['path']), BASENAME_RE)
            for bad in bad_names:
                r, closed = self._upload(sid, bad, b'ok', jar)
                self.assertEqual((r.status, r.headers.get('Cache-Control'), closed), (400, 'no-store', True), (bad, r))
                audit = _last_upload_audit()
                self.assertEqual(audit['result'], 'refused')
                for k in ('name', 'filename', 'path', 'content'):
                    self.assertNotIn(k, audit)
                if isinstance(bad, str) and len(bad) >= 3:
                    self.assertNotIn(bad, json.dumps(audit))
            # Duplicate X-File-Name header -> 400.
            r_dup, closed = _raw_post(f'/api/terms/{sid}/upload',
                                      _upload_headers('a.txt', 2, extra=[('X-File-Name', 'b.txt')]), b'ok', jar=jar)
            self.assertEqual((r_dup.status, closed), (400, True))
            # Raw non-ASCII byte in header -> 400.
            r_na, closed = _raw_post(f'/api/terms/{sid}/upload',
                                     _upload_headers('caf\xe9.txt', 2), b'ok', jar=jar)
            self.assertEqual((r_na.status, closed), (400, True))

    def test_auth_origin_grant_owner_foreman_remote_dead_and_missing(self):
        # Bug (#4034, #4513 D4): upload enforces auth/CSRF/grant/ownership/dead checks and allows supported Foremen.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)
        sessions = [
            _make_session('ct-own-max', owner='max'),
            _make_session('ct-own-other', owner='other'),
            _make_session('ct-own-local', owner=ds.LOCAL),
            _make_session('ct-own-none', owner=None),
            _make_session('ct-fc-claude', kind='foreman', cli='claude'),
            _make_session('ct-fc-codex', kind='foreman', cli='codex'),
            _make_session('ct-fc-opencode', kind='foreman', cli='opencode'),
            _make_session('ct-fc-agy', kind='foreman', cli='antigravity'),
            _make_session('ct-fc-unknown', kind='foreman', cli='unknown'),
            _make_session('ct-dead', dead=True),
            _make_session('ct-rem-kind', kind='shell-host'),
        ]
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            # 401 unauthenticated and 403 missing/evil Origin return no-store and close unread body.
            r401, c401 = self._upload('ct-own-max', 'a.txt', b'x', None)
            self.assertEqual((r401.status, r401.headers.get('Cache-Control'), c401), (401, 'no-store', True))
            r403, c403 = self._upload('ct-own-max', 'a.txt', b'x', jar, origin=None)
            self.assertEqual((r403.status, r403.headers.get('Cache-Control'), c403), (403, 'no-store', True))
            self.assertEqual(_last_upload_audit()['reason'], 'own-origin')
            # Non-admin member refused by grant (403).
            r_mem, c_mem = self._upload('ct-own-max', 'a.txt', b'x', ana)
            self.assertEqual((r_mem.status, r_mem.headers.get('Cache-Control'), c_mem), (403, 'no-store', True))
            # Ownership: other user refused (403); unowned and LOCAL allowed (200); LOCAL actor allowed (200).
            self.assertEqual(self._upload('ct-own-other', 'a.txt', b'x', jar)[0].status, 403)
            self.assertEqual(self._upload('ct-own-local', 'a.txt', b'x', jar)[0].status, 200)
            self.assertEqual(self._upload('ct-own-none', 'a.txt', b'x', jar)[0].status, 200)
            local_grant = ({'mode': 'local', 'enabled': True}, {'user': ds.LOCAL, 'mode': 'local'})
            with mock.patch.object(ds._term_grants, 'term_require_grant', return_value=local_grant):
                self.assertEqual(self._upload('ct-own-other', 'a.txt', b'x', jar)[0].status, 200)
            # Foreman: claude, codex, opencode, and antigravity allowed (200); unknown cli refused (409).
            for fm_sid in ('ct-fc-claude', 'ct-fc-codex', 'ct-fc-opencode', 'ct-fc-agy'):
                self.assertEqual(self._upload(fm_sid, 'a.txt', b'x', jar)[0].status, 200, fm_sid)
            r_unknown, _ = self._upload('ct-fc-unknown', 'a.txt', b'x', jar)
            self.assertEqual((r_unknown.status, r_unknown.headers.get('Cache-Control')), (409, 'no-store'))
            # Invalid remote ID, shell-host without a host- prefix, dead or missing session.
            self.assertEqual(self._upload('host-', 'a.txt', b'x', jar)[0].status, 400)
            self.assertEqual(self._upload('ct-rem-kind', 'a.txt', b'x', jar)[0].status, 409)
            self.assertEqual(self._upload('ct-dead', 'a.txt', b'x', jar)[0].status, 409)
            self.assertEqual(self._upload('ct-missing', 'a.txt', b'x', jar)[0].status, 404)
            # Invalid session id refused (400) without putting raw id in audit.
            r_bad_sid, _ = self._upload('bad!id', 'a.txt', b'x', jar)
            self.assertEqual(r_bad_sid.status, 400)
            self.assertNotIn('sessionId', _last_upload_audit())

    def test_post_read_grant_recheck_refuses_revoked_session(self):
        # Bug (#4034, D2): grant revoked while uploading a body still wrote the file to disk.
        _, jar = dh.login()
        sid = 'ct-up-recheck'
        sessions = [_make_session(sid)]
        ok_grant = ({'mode': 'local', 'enabled': True}, {'user': 'max', 'mode': 'local'})
        revoked = ds._term_grants._term_refuse('terminal access is locked: unlock terminals first', 403, 'grant-required')
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions), \
                mock.patch.object(ds._term_grants, 'term_require_grant', side_effect=[ok_grant, revoked]):
            r, _ = self._upload(sid, 'a.txt', b'secret', jar)
            self.assertEqual((r.status, r.headers.get('Cache-Control')), (403, 'no-store'))
            self.assertFalse(os.path.exists(os.path.join(tmp, 'conveyor-term-uploads')))
            self.assertEqual(_last_upload_audit()['reason'], 'grant-required')

    def test_header_and_body_validation_and_timeout(self):
        # Bug (#4034, D2): malformed Content-Type/Length/Transfer-Encoding/Content-Encoding or stalled/incomplete
        # bodies were accepted or hung without returning 400/408/413/415.
        _, jar = dh.login()
        sid = 'ct-up-hdr'
        sessions = [_make_session(sid)]
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            # 415 wrong Content-Type, 400 duplicate Content-Type.
            self.assertEqual(self._upload(sid, 'a.txt', b'x', jar, ctype='text/plain')[0].status, 415)
            r_dup_ct, _ = _raw_post(f'/api/terms/{sid}/upload',
                                    _upload_headers('a.txt', 1, extra=[('Content-Type', OCTET)]), b'x', jar=jar)
            self.assertEqual(r_dup_ct.status, 400)
            # 400 Transfer-Encoding and unsupported/duplicate Content-Encoding; identity allowed.
            self.assertEqual(self._upload(sid, 'a.txt', b'x', jar, extra=[('Transfer-Encoding', 'chunked')])[0].status, 400)
            self.assertEqual(self._upload(sid, 'a.txt', b'x', jar, extra=[('Content-Encoding', 'gzip')])[0].status, 400)
            self.assertEqual(self._upload(sid, 'a.txt', b'x', jar,
                                          extra=[('Content-Encoding', 'identity'), ('Content-Encoding', 'identity')])[0].status, 400)
            self.assertEqual(self._upload(sid, 'a.txt', b'x', jar, extra=[('Content-Encoding', 'identity')])[0].status, 200)
            # 400 missing/duplicate/invalid/empty Content-Length; 413 over 25 MiB (patched cap).
            base = [('Host', H), ('Origin', U), ('Content-Type', OCTET), ('X-File-Name', 'a.txt')]
            self.assertEqual(_raw_post(f'/api/terms/{sid}/upload', base, b'x', jar=jar)[0].status, 400)
            r_dup_cl, c_dup_cl = _raw_post(f'/api/terms/{sid}/upload',
                                           base + [('Content-Length', '0'), ('Content-Length', '5')], b'hello', jar=jar)
            self.assertEqual((r_dup_cl.status, c_dup_cl), (400, True))
            self.assertEqual(_raw_post(f'/api/terms/{sid}/upload', base + [('Content-Length', 'abc')], b'', jar=jar)[0].status, 400)
            self.assertEqual(_raw_post(f'/api/terms/{sid}/upload', base + [('Content-Length', '0')], b'', jar=jar)[0].status, 400)
            self.assertEqual(_raw_post(f'/api/terms/{sid}/upload',
                                       base + [('Content-Length', '9' * 25)], b'', jar=jar)[0].status, 413)
            with mock.patch.object(ds, 'TERM_UPLOAD_BODY', 4):
                self.assertEqual(self._upload(sid, 'a.txt', b'12345', jar)[0].status, 413)
            # Incomplete body -> 400.
            hdr = (f'POST /api/terms/{sid}/upload HTTP/1.1\r\n'
                   + ''.join(f'{k}: {v}\r\n' for k, v in _upload_headers('a.txt', 10) + [('Cookie', jar.header())])
                   + '\r\n').encode('latin-1')
            r_inc, _ = _raw_post(f'/api/terms/{sid}/upload', [], rfile=_SlowRfile(hdr, b'short'))
            self.assertEqual(r_inc.status, 400)
            # Read timeout (E1): a trickling client sending 1 byte every 20 s without timing out a single recv
            # still hits the 60 s total deadline (read1, not BufferedReader.read) and restores socket timeout.
            conn = _FakeConn(timeout=30.0)
            clock = [0.0]
            trickle_hdr = (f'POST /api/terms/{sid}/upload HTTP/1.1\r\n'
                           + ''.join(f'{k}: {v}\r\n' for k, v in _upload_headers('a.txt', 100) + [('Cookie', jar.header())])
                           + '\r\n').encode('latin-1')
            trickle_rfile = io.BufferedReader(_TrickleRaw(trickle_hdr, 100, clock, 20.0))
            with mock.patch.object(ds._term_upload.time, 'monotonic', side_effect=lambda: clock[0]):
                r_to, _ = _raw_post(f'/api/terms/{sid}/upload', [], conn=conn, rfile=trickle_rfile)
            self.assertEqual((r_to.status, r_to.headers.get('Cache-Control')), (408, 'no-store'))
            self.assertEqual(conn.timeout, 30.0)
            self.assertEqual(conn.seen, [60.0, 40.0, 20.0, 30.0])

    def test_dir_fd_safety_and_unlink_on_write_error(self):
        # Bug (#4034, D1): symlinked root/session dir or foreign owner was accepted, or write errors left partial files.
        _, jar = dh.login()
        sid = 'ct-up-safe'
        sessions = [_make_session(sid)]
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as other, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            # Symlinked root dir -> 500.
            root = os.path.join(tmp, 'conveyor-term-uploads')
            os.symlink(other, root)
            self.assertEqual(self._upload(sid, 'a.txt', b'hi', jar)[0].status, 500)
            os.unlink(root)
            # Symlinked session dir -> 500.
            os.mkdir(root, 0o700)
            os.symlink(other, os.path.join(root, sid))
            self.assertEqual(self._upload(sid, 'a.txt', b'hi', jar)[0].status, 500)
            os.unlink(os.path.join(root, sid))
            # Foreign uid on directory -> 500.
            fake_st = types.SimpleNamespace(st_mode=stat.S_IFDIR | 0o700, st_uid=os.getuid() + 1)
            with mock.patch.object(os, 'fstat', return_value=fake_st):
                self.assertEqual(self._upload(sid, 'a.txt', b'hi', jar)[0].status, 500)
            # Write error unlinks created temp file so no partial file remains.
            real_fdopen = os.fdopen

            class _BoomWriter:
                def __init__(self, f):
                    self._f = f

                def __enter__(self):
                    return self

                def __exit__(self, *exc):
                    self._f.close()

                def write(self, _data):
                    raise OSError('disk full')

                def flush(self):
                    pass

            def _fdopen(fd, mode, *a, **kw):
                f = real_fdopen(fd, mode, *a, **kw)
                return _BoomWriter(f) if mode == 'wb' else f

            with mock.patch.object(os, 'fdopen', side_effect=_fdopen):
                r_err, _ = self._upload(sid, 'a.txt', b'partial', jar)
            self.assertEqual(r_err.status, 500)
            self.assertEqual(os.listdir(os.path.join(root, sid)), [])

    def test_atomic_publish_hides_partial_file_until_complete(self):
        # Bug (#4034, E4): writing directly under the final basename exposed truncated files before write completed.
        _, jar = dh.login()
        sid = 'ct-up-atom'
        sessions = [_make_session(sid)]
        real_fdopen = os.fdopen
        seen_during_write = []
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            sess_dir = os.path.join(tmp, 'conveyor-term-uploads', sid)

            class _SpyWriter:
                def __init__(self, f):
                    self._f = f

                def __enter__(self):
                    return self

                def __exit__(self, *exc):
                    return self._f.__exit__(*exc)

                def write(self, data):
                    seen_during_write.append(os.listdir(sess_dir))
                    return self._f.write(data)

                def flush(self):
                    return self._f.flush()

            def _fdopen(fd, mode, *a, **kw):
                f = real_fdopen(fd, mode, *a, **kw)
                return _SpyWriter(f) if mode == 'wb' else f

            with mock.patch.object(os, 'fdopen', side_effect=_fdopen):
                r, _ = self._upload(sid, 'report.csv', b'a,b\n1,2\n', jar)
            self.assertEqual(r.status, 200, r)
            final_name = os.path.basename(r.json()['path'])
            self.assertEqual(len(seen_during_write), 1)
            self.assertEqual(len(seen_during_write[0]), 1)
            self.assertTrue(seen_during_write[0][0].startswith('.tmp-'))
            self.assertIsNone(BASENAME_RE.fullmatch(seen_during_write[0][0]))
            self.assertEqual(os.listdir(sess_dir), [final_name])
            with open(r.json()['path'], 'rb') as f:
                self.assertEqual(f.read(), b'a,b\n1,2\n')

    def test_pruning_and_quotas_prefer_dead_sessions_over_active(self):
        # Bug (#4034, D1/E2): 24h prune deleted live-session files under quota, kept stale dead-session files, or
        # evicted active-session files before dead/gone ones when over quota.
        _, jar = dh.login()
        sid_active = 'ct-up-act'
        sid_other_act = 'ct-up-other'
        sid_dead = 'ct-up-dead'
        sessions = [_make_session(sid_active), _make_session(sid_other_act)]
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            root = os.path.join(tmp, 'conveyor-term-uploads')
            now = time.time()
            dead_dir = os.path.join(root, sid_dead)
            other_dir = os.path.join(root, sid_other_act)
            os.makedirs(dead_dir, mode=0o700)
            os.makedirs(other_dir, mode=0o700)
            stale = os.path.join(dead_dir, 'stale.txt')
            dead_fresh = os.path.join(dead_dir, 'dead-fresh.txt')
            active_stale = os.path.join(other_dir, 'active-stale.txt')
            active_fresh = os.path.join(other_dir, 'active-fresh.txt')
            for fp, payload, age in (
                (stale, b'x' * 10, 86401),
                (dead_fresh, b'd' * 40, 100),
                (active_stale, b's' * 10, 86401),
                (active_fresh, b'a' * 40, 200),
            ):
                with open(fp, 'wb') as f:
                    f.write(payload)
                os.utime(fp, (now - age, now - age))
            # Under quota: stale dead-session file is pruned, while 24h+ live-session file stays.
            r_small, _ = self._upload(sid_active, 'tiny.bin', b't', jar)
            self.assertEqual(r_small.status, 200, r_small)
            self.assertFalse(os.path.exists(stale))
            self.assertTrue(os.path.exists(dead_fresh))
            self.assertTrue(os.path.exists(active_stale))
            self.assertTrue(os.path.exists(active_fresh))
            with mock.patch.object(ds, 'TERM_UPLOAD_SESSION_QUOTA', 50), \
                    mock.patch.object(ds, 'TERM_UPLOAD_TOTAL_QUOTA', 80):
                # 1 (tiny) + 29 + 40 (dead) + 10 (active_stale) + 40 (active_fresh) > 80: evict dead_fresh first.
                r, _ = self._upload(sid_active, 'new.bin', b'n' * 29, jar)
                self.assertEqual(r.status, 200, r)
                self.assertFalse(os.path.exists(dead_fresh))
                self.assertFalse(os.path.exists(dead_dir))
                self.assertTrue(os.path.exists(active_stale))
                self.assertTrue(os.path.exists(active_fresh))
                # Upload exceeding per-session quota even when empty -> 507.
                r_big, _ = self._upload(sid_active, 'huge.bin', b'h' * 51, jar)
                self.assertEqual((r_big.status, r_big.headers.get('Cache-Control')), (507, 'no-store'))

    def test_concurrency_slot_returns_503_and_releases_on_error(self):
        # Bug (#4034, D2): concurrent uploads exceeded limit or leaked semaphore slots on error exits.
        _, jar = dh.login()
        sid = 'ct-up-sem'
        sessions = [_make_session(sid)]
        sem = threading.BoundedSemaphore(ds.TERM_UPLOAD_MAX_CONCURRENT)
        for _ in range(ds.TERM_UPLOAD_MAX_CONCURRENT):
            self.assertTrue(sem.acquire(blocking=False))
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions), \
                mock.patch.object(ds._term_upload, '_TERM_UPLOAD_SEM', sem):
            r_busy, c_busy = self._upload(sid, 'a.txt', b'x', jar)
            self.assertEqual((r_busy.status, r_busy.headers.get('Cache-Control'), c_busy), (503, 'no-store', True))
            # Release one slot, trigger a 404 inside the guarded section, then verify the slot is freed again.
            sem.release()
            self.assertEqual(self._upload('ct-missing', 'a.txt', b'x', jar)[0].status, 404)
            self.assertEqual(self._upload(sid, 'a.txt', b'ok', jar)[0].status, 200)
        for _ in range(ds.TERM_UPLOAD_MAX_CONCURRENT - 1):
            sem.release()

    def test_remote_cold_warm_integrity_owner_dead_quota_and_no_replay(self):
        # Execute the SSH payload so a tmux read stealing stdin or a partial publication fails here.
        _, jar = dh.login()
        target = 'build.example.com'
        payload = b'\x00\xfftest'
        cache = ds._TERM_HOST_SOCK_CACHE
        tmp = fixture_dir(self.addCleanup, 'upload-', 93)
        with socket.socket(socket.AF_UNIX) as listener, \
                mock.patch.object(ds, 'conveyor_host', return_value=('build', target, '/remote', {})), \
                mock.patch.object(ds, '_TERM_UPLOAD_REMOTE_TEMP', tmp), mock.patch.dict(cache, {}, clear=True), \
                mock.patch.object(ds, 'run_script') as ssh:
            sock = os.path.join(tmp, 'tmux.sock')
            listener.bind(sock)
            tmux = os.path.join(tmp, 'tmux')
            dh.write(tmux, """#!/bin/sh
if read -r line || [ -n "$line" ]; then exit 9; fi
case "$*" in
  *'list-panes -a'*) printf 'ct-one\\t0\\n' ;;
  *'list-panes -s -t =ct-one'*'@conveyor_owner'*'@conveyor_kind'*'@conveyor_cli'*) printf '%s\\n' "$PANES" ;;
  *) echo "can't find session" >&2; exit 1 ;;
esac
""", mode=0o700)
            env = dict(os.environ, CONVEYOR_TERM_SOCKET=sock, CONVEYOR_TERM_TMUX_BIN=tmux,
                       PANES='ct-one\t1\t\tshell-host\t\nct-one\t0\t\tshell-host\t')
            root = Path(tmp, ds.TERM_UPLOAD_DIRNAME)
            session = root / 'ct-one'
            wire = None

            def transfer(argv, timeout, *, stdin):
                self.assertEqual((argv[:2], argv[-2], timeout), (['ssh', '-T'], target, 30))
                self.assertIn('ControlPath=none', argv)
                # zsh expands bare =targets before tmux sees them, unlike sh below.
                self.assertNotIn('list-panes -s -t =', argv[-1])
                self.assertEqual(base64.b64decode(stdin, validate=True), payload)
                return subprocess.run(['sh', '-c', argv[-1]], input=wire or stdin, capture_output=True,
                                      text=True, env=env, timeout=timeout, check=False)

            def post(status, sid='host-ct-one'):
                ssh.reset_mock()
                result, _ = self._upload(sid, 'data.bin', payload, jar)
                ssh.assert_called_once()
                self.assertEqual((result.status, result.headers.get('Cache-Control')), (status, 'no-store'), result)
                return result.json() if status == 200 else result.text

            ssh.side_effect = transfer
            path = Path(post(200)['path'])
            self.assertEqual((cache[target], path.parent, path.read_bytes()), (sock, session, payload))
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            env['CONVEYOR_TERM_SOCKET'] = '/stale'
            env['PANES'] = 'ct-one\t0\t\t\t'  # External shells have no managed session options.
            self.assertNotEqual(post(200)['path'], str(path))
            before = list(session.iterdir())
            for wire in ('AA==', 'AAAAAAAA', '!!!'):
                post(502)
            wire = None
            with mock.patch.object(ds, 'TERM_UPLOAD_SESSION_QUOTA', 5):
                post(507)
            for pane, status in (
                ('1\t\tshell-host\t', 409),
                ('0\tother\tshell-host\t', 403),
                # A host- prefix must not turn a managed session into a shell.
                ('0\t\tforeman\tcodex', 409),
                ('0\t\tlane-fast\t', 409),
                ('0\t\t\tcodex', 409),
            ):
                env['PANES'] = 'ct-one\t' + pane
                post(status)
            self.assertEqual(post(404, 'host-missing'), 'terminal session not found: host-missing')
            self.assertCountEqual(session.iterdir(), before)
            bad = 'OK ' + json.dumps(str(root / 'another' / path.name))
            ssh.side_effect = [subprocess.CompletedProcess([], 0, bad, '')]
            post(502)
            ssh.side_effect = subprocess.TimeoutExpired('ssh', 30)
            post(504)
            self.assertEqual(cache[target], sock)
            ssh.side_effect = transfer
            os.unlink(sock)
            post(503)
            self.assertNotIn(target, cache)

if __name__ == '__main__':
    unittest.main()
