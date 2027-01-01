# SPDX-License-Identifier: Apache-2.0
"""Read-only terminal file route tests (GET /api/terms/<id>/file?path=<path>, #3865)."""
import base64
import errno
import os
import socket
import subprocess
import tempfile
import unittest
import urllib.parse
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import H, ds
from term_tmux_helpers import TmuxTestCase

PW2 = 'ana horse battery'
WANT_CSP = (
    "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
    "img-src data: blob:; font-src data:; connect-src 'none'; form-action 'none'; "
    "frame-ancestors 'self'; sandbox allow-scripts"
)


class TerminalFileRoute(TmuxTestCase):
    def setUp(self):
        dh.fresh()

    def _get_file(self, sid, path, jar=None, *, host=H):
        qs = f'?path={urllib.parse.quote(path, safe="")}' if path is not None else ''
        return dh.call('GET', f'/api/terms/{sid}/file{qs}', b'', [('Host', host)], jar)

    def test_file_route_serves_types_and_sandbox_csp(self):
        # Bug (#3865, D1): GET /api/terms/<id>/file dropped or mislabeled .html/.md/.svg/.png/.pdf/unknown files
        # or omitted the opaque-origin sandbox CSP or X-Content-Type-Options: nosniff.
        _, jar = dh.login()
        sid = 'ct-file001'
        ok_tmux = subprocess.CompletedProcess([], 0, '', '')
        with tempfile.TemporaryDirectory() as d, mock.patch.object(ds, 'term_tmux_run', return_value=ok_tmux):
            files = {
                'index.html': b'<!doctype html><script>1</script>',
                'note.htm': b'<p>hi</p>',
                'report.md': b'# Report\n',
                'pic.svg': b'<svg xmlns="http://www.w3.org/2000/svg"></svg>',
                'img.png': b'\x89PNG\r\n\x1a\n',
                'doc.pdf': b'%PDF-1.4\n',
                'plain.xyz': b'utf8 text',
                'blob.xyz': b'\xff\xfe\x00\x01',
            }
            for name, content in files.items():
                with open(os.path.join(d, name), 'wb') as f:
                    f.write(content)
            r_html = self._get_file(sid, os.path.join(d, 'index.html'), jar)
            self.assertEqual(r_html.status, 200)
            self.assertTrue(r_html.headers.get('Content-Type', '').startswith('text/html'))
            self.assertEqual(r_html.headers.get('Content-Security-Policy'), WANT_CSP)
            self.assertEqual(r_html.headers.get('X-Content-Type-Options'), 'nosniff')
            self.assertEqual(r_html.headers.get('Referrer-Policy'), 'no-referrer')
            self.assertEqual(r_html.body, files['index.html'])

            r_htm = self._get_file(sid, os.path.join(d, 'note.htm'), jar)
            self.assertEqual((r_htm.status, r_htm.headers.get('Content-Security-Policy')), (200, WANT_CSP))

            r_md = self._get_file(sid, os.path.join(d, 'report.md'), jar)
            self.assertEqual(r_md.status, 200)
            self.assertEqual(r_md.headers.get('Content-Type'), 'text/plain; charset=utf-8')
            self.assertEqual(r_md.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")
            self.assertEqual(r_md.headers.get('X-Content-Type-Options'), 'nosniff')
            self.assertEqual(r_md.body, files['report.md'])

            r_svg = self._get_file(sid, os.path.join(d, 'pic.svg'), jar)
            self.assertEqual((r_svg.status, r_svg.headers.get('Content-Type')), (200, 'image/svg+xml'))
            self.assertEqual(r_svg.headers.get('Content-Security-Policy'), WANT_CSP)

            r_png = self._get_file(sid, os.path.join(d, 'img.png'), jar)
            self.assertEqual((r_png.status, r_png.headers.get('Content-Type')), (200, 'image/png'))
            self.assertEqual(r_png.body, files['img.png'])

            r_pdf = self._get_file(sid, os.path.join(d, 'doc.pdf'), jar)
            self.assertEqual((r_pdf.status, r_pdf.headers.get('Content-Type')), (200, 'application/pdf'))

            r_utf8 = self._get_file(sid, os.path.join(d, 'plain.xyz'), jar)
            self.assertEqual((r_utf8.status, r_utf8.headers.get('Content-Type')), (200, 'text/plain; charset=utf-8'))

            r_bin = self._get_file(sid, os.path.join(d, 'blob.xyz'), jar)
            self.assertEqual(r_bin.status, 415)
            self.assertEqual(r_bin.headers.get('X-Content-Type-Options'), 'nosniff')
            self.assertEqual(r_bin.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")

    def test_file_route_outside_symlink_and_fs_errors(self):
        # Bug (#3865, D2): GET /api/terms/<id>/file blocked files outside D or symlinks, served folders/unreadable
        # files, missed 404/413 status codes, or omitted nosniff on error responses.
        _, jar = dh.login()
        sid = 'ct-file002'
        ok_tmux = subprocess.CompletedProcess([], 0, '', '')
        with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as outside:
            ext_file = os.path.join(outside, 'outside.txt')
            with open(ext_file, 'wb') as f:
                f.write(b'outside ok')
            sym_path = os.path.join(d, 'link.txt')
            os.symlink(ext_file, sym_path)
            broken_sym = os.path.join(d, 'broken.txt')
            os.symlink(os.path.join(outside, 'nope.txt'), broken_sym)
            secret = os.path.join(d, 'secret.txt')
            with open(secret, 'wb') as f:
                f.write(b'secret')
            os.chmod(secret, 0o000)
            big = os.path.join(d, 'big.txt')
            with open(big, 'wb') as f:
                f.write(b'a' * 11)
            try:
                with mock.patch.object(ds, 'term_tmux_run', return_value=ok_tmux):
                    # Outside D directly and via symlink in D return 200.
                    r_ext = self._get_file(sid, ext_file, jar)
                    self.assertEqual((r_ext.status, r_ext.body), (200, b'outside ok'))
                    r_sym = self._get_file(sid, sym_path, jar)
                    self.assertEqual((r_sym.status, r_sym.body), (200, b'outside ok'))
                    # Folder -> 403, missing/broken symlink -> 404.
                    r_dir = self._get_file(sid, d, jar)
                    self.assertEqual((r_dir.status, r_dir.headers.get('X-Content-Type-Options')), (403, 'nosniff'))
                    self.assertEqual(r_dir.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")
                    r_miss = self._get_file(sid, os.path.join(d, 'gone.txt'), jar)
                    self.assertEqual((r_miss.status, r_miss.headers.get('X-Content-Type-Options')), (404, 'nosniff'))
                    self.assertEqual(r_miss.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")
                    self.assertEqual(self._get_file(sid, broken_sym, jar).status, 404)
                    # Unreadable file -> 403 (mock EACCES when running as root).
                    if os.geteuid() == 0:
                        with mock.patch.object(os, 'open', side_effect=PermissionError(errno.EACCES, 'denied')):
                            r_unr = self._get_file(sid, secret, jar)
                    else:
                        r_unr = self._get_file(sid, secret, jar)
                    self.assertEqual(r_unr.status, 403)
                    # Over 25 MiB limit -> 413 with X-File-Size (patch TERM_FILE_MAX_BYTES to avoid allocating 25 MiB).
                    with mock.patch.object(ds, 'TERM_FILE_MAX_BYTES', 10):
                        r_big = self._get_file(sid, big, jar)
                    self.assertEqual((r_big.status, r_big.headers.get('X-Content-Type-Options')), (413, 'nosniff'))
                    self.assertEqual(r_big.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")
                    self.assertIn('25 MiB', r_big.text)
                    self.assertEqual(r_big.headers.get('X-File-Size'), '11')
            finally:
                os.chmod(secret, 0o600)

    def test_file_route_refuses_unauth_non_admin_and_bad_queries(self):
        # Bug (#3865): GET /api/terms/<id>/file allowed unauthenticated/non-admin callers, missing sessions,
        # or malformed/empty/NUL/extra query parameters.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)
        sid = 'ct-file003'
        ok_tmux = subprocess.CompletedProcess([], 0, '', '')
        missing_tmux = subprocess.CompletedProcess([], 1, '', "can't find session: ct-missing")
        with mock.patch.object(ds, 'term_tmux_run', return_value=ok_tmux):
            self.assertEqual(self._get_file(sid, '/tmp/a.txt', None).status, 401)
            self.assertEqual(self._get_file(sid, '/tmp/a.txt', ana).status, 403)
            self.assertEqual(self._get_file(sid, None, jar).status, 400)
            self.assertEqual(self._get_file(sid, '', jar).status, 400)
            self.assertEqual(dh.call('GET', f'/api/terms/{sid}/file?path=/tmp/a&extra=1',
                                     b'', [('Host', H)], jar).status, 400)
            self.assertEqual(self._get_file(sid, '/tmp/a\x00b', jar).status, 400)
        with mock.patch.object(ds, 'term_tmux_run', return_value=missing_tmux):
            self.assertEqual(self._get_file('ct-missing', '/tmp/a.txt', jar).status, 404)

    def test_relative_files_use_the_pane_folder_instead_of_the_board_folder(self):
        _, jar = dh.login()
        # The worktree TMPDIR can exceed the Unix socket path limit.
        with mock.patch.object(tempfile, 'tempdir', '/tmp'):
            root, sock, _, _ = self._start_tmux_fixture()
        pane = os.path.join(root, 'pane folder')
        dh.write(os.path.join(pane, 'reports/a.md'), 'pane')
        dh.write(os.path.join(root, 'reports/a.md'), 'home')
        sid = 'ct-file004'
        run = ds.term_tmux_run('new-session', '-d', '-s', sid, '-c', pane, 'cat')
        self.assertEqual(run.returncode, 0, run.stderr)
        path = 'reports/a.md'
        with mock.patch.object(ds, 'term_check_grant', return_value=None):
            self.assertEqual(self._get_file(sid, path, jar).status, 403)
        # Bug: Chat could not tell which file a path opens, so it called a file with the same path ending the mockup.
        os.symlink(pane, os.path.join(root, 'linked'))
        real = urllib.parse.quote(os.path.realpath(os.path.join(pane, path)))
        for asked in (path, os.path.join(root, 'linked', path)):
            got = self._get_file(sid, asked, jar)
            self.assertEqual((got.body, got.headers.get('X-File-Path')), (b'pane', real), asked)
        missing= self._get_file(sid, 'reports/missing.md', jar)
        self.assertEqual((missing.status, missing.body), (404, b'File not found.'))
        with mock.patch.dict(os.environ, HOME=root):
            self.assertEqual(self._get_file(sid, '~/reports/a.md', jar).body, b'home')

        # Execute the SSH payload so a local resolution or a second SSH call fails.
        target = 'user@build-box'

        def remote(argv, timeout):
            self.assertEqual((argv[0], argv[-2]), ('ssh', target))
            return subprocess.run(['sh', '-c', argv[-1]], cwd=root, timeout=timeout, check=False,
                                  capture_output=True, text=True, env=dict(os.environ, HOME=root))

        with (
            mock.patch.dict(ds._term_host._TERM_HOST_SOCK_CACHE, {target: sock}),
            mock.patch.object(ds._control, 'conveyor_host', return_value=('build-box', target, '/srv/eng', {})),
            mock.patch.object(ds._control, 'run_script', side_effect=remote) as ssh,
        ):
            got = self._get_file('host-' + sid, path, jar)
            self.assertEqual((got.body, got.headers.get('X-File-Path')), (b'pane', real))
            ssh.assert_called_once()
            self.assertEqual(self._get_file('host-' + sid, '~/reports/a.md', jar).body, b'home')

    def test_file_route_remote_session_reads_over_ssh(self):
        # Bug (#3865): remote host-* sessions failed to read files over isolated SSH, mis-parsed ERR/OK replies,
        # or skipped caching the remote socket path.
        _, jar = dh.login()
        sid = 'host-ct-rem1'
        sock = '/tmp/ct-1000/tmux.sock'
        html_b64 = base64.b64encode(b'<h1>remote</h1>').decode('ascii')
        host_info = ('build-box', 'user@build-box', '/srv/eng', {'api': '/srv/api'})
        cold_ok = subprocess.CompletedProcess([], 0, f'{sock}\nOK "/srv/api/r.html"\n{html_b64}', '')
        cached_err_403 = subprocess.CompletedProcess([], 0, 'ERR 403 Path is a folder, not a file.\n', '')
        cached_err_404 = subprocess.CompletedProcess([], 0, 'ERR 404 File not found.\n', '')
        cached_err_413 = subprocess.CompletedProcess([], 0, 'ERR 413 File is too large (max 25 MiB).|99999999\n', '')
        cached_bad = subprocess.CompletedProcess([], 0, 'garbage\n', '')
        saved_cache = dict(ds._term_host._TERM_HOST_SOCK_CACHE)
        try:
            ds._term_host._TERM_HOST_SOCK_CACHE.pop('user@build-box', None)
            with (
                mock.patch.object(ds._control, 'conveyor_host', return_value=host_info),
                mock.patch.object(ds._control, 'run_script',
                                  side_effect=[cold_ok, cached_err_403, cached_err_404,
                                               cached_err_413, cached_bad]) as run_mock,
            ):
                r_ok = self._get_file(sid, '/srv/api/r.html', jar)
                self.assertEqual(r_ok.status, 200)
                self.assertEqual(r_ok.body, b'<h1>remote</h1>')
                self.assertEqual(r_ok.headers.get('Content-Security-Policy'), ds.TERM_FILE_SANDBOX_CSP)
                self.assertEqual(r_ok.headers.get('X-Content-Type-Options'), 'nosniff')
                self.assertEqual(ds._term_host._TERM_HOST_SOCK_CACHE.get('user@build-box'), sock)
                argv = run_mock.call_args_list[0].args[0]
                self.assertEqual(argv[0], 'ssh')
                self.assertIn('ControlMaster=no', argv)
                self.assertEqual(self._get_file(sid, '/srv/api', jar).status, 403)
                self.assertEqual(self._get_file(sid, '/srv/api/missing', jar).status, 404)
                self.assertEqual(self._get_file(sid, '/srv/api/huge', jar).status, 413)
                self.assertEqual(self._get_file(sid, '/srv/api/bad', jar).status, 502)
            # Also execute the real remote reader snippet against a local temp directory.
            with tempfile.TemporaryDirectory() as d:
                fp = os.path.join(d, 'r.txt')
                with open(fp, 'wb') as f:
                    f.write(b'hello remote')
                ok_out = subprocess.run(['python3', '-c', ds._term_file._TERM_FILE_REMOTE_PY, fp, '1024'],
                                        capture_output=True, text=True, check=True).stdout
                real, data = ds._term_file._term_file_parse_remote_output(ok_out, 1024)
                self.assertEqual((real, data), (os.path.realpath(fp), b'hello remote'))
                dir_out = subprocess.run(['python3', '-c', ds._term_file._TERM_FILE_REMOTE_PY, d, '1024'],
                                         capture_output=True, text=True, check=True).stdout
                with self.assertRaises(ds.Refused) as ctx:
                    ds._term_file._term_file_parse_remote_output(dir_out, 1024)
                self.assertEqual(ctx.exception.code, 403)
        finally:
            ds._term_host._TERM_HOST_SOCK_CACHE.clear()
            ds._term_host._TERM_HOST_SOCK_CACHE.update(saved_cache)

    def test_local_sessions_carry_hostname_for_file_links(self):
        # Bug (E1, #3865): local sessions from GET /api/terms and POST /api/terms omitted host,
        # so file://<machine name>/... OSC 8 links (such as ls --hyperlink=always) did not open.
        _, jar = dh.login()
        listed_out = (
            'ct-loc1\t1700000000\t0\tshell-local\tapi\tmax\tapi shell\t\t/tmp/s\t0\t\t\n'
            'ct-loc2\t1700000001\t1\tlane-research\tapi\tmax\tapi research\tclaude\t/tmp/s\t0\t\tauto\n'
        )
        remote_session = {'id': 'host-ct-rem1', 'kind': 'shell-host', 'host': 'build-box'}
        tmux_list = subprocess.CompletedProcess([], 0, listed_out, '')
        tmux_empty = subprocess.CompletedProcess([], 0, '', '')
        tmux_new = subprocess.CompletedProcess([], 0, '1700000002\n', '')
        tmux_sock = subprocess.CompletedProcess([], 0, '/tmp/ct.sock\n', '')
        with (
            tempfile.TemporaryDirectory() as repo_dir,
            mock.patch.object(socket, 'gethostname', return_value='dev-box.example'),
            mock.patch.object(ds._term_host, 'term_host_status_sessions', return_value=([remote_session], None)),
            mock.patch.object(ds._control, 'conveyor_host',
                              return_value=('dev-box.example', None, repo_dir, {'api': repo_dir})),
        ):
            with mock.patch.object(ds, 'term_tmux_run', return_value=tmux_list):
                r_list = dh.get('/api/terms', jar)
            self.assertEqual(r_list.status, 200)
            by_id = {s['id']: s for s in r_list.json()['sessions']}
            self.assertEqual(by_id['ct-loc1']['host'], 'dev-box.example')
            self.assertEqual(by_id['ct-loc2']['host'], 'dev-box.example')
            self.assertEqual(by_id['host-ct-rem1']['host'], 'build-box')

            with mock.patch.object(ds, 'term_tmux_run', side_effect=[tmux_empty, tmux_new, tmux_sock]):
                r_new = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'api'}, jar)
            self.assertEqual(r_new.status, 201, r_new.body)
            self.assertEqual(r_new.json()['host'], 'dev-box.example')

    def test_file_route_line_param_renders_escaped_sandboxed_html_and_rejects_bad_line(self):
        # Bug (#4502): ?line=<n> failed to render an HTML-escaped line-numbered view under TERM_FILE_SANDBOX_CSP,
        # altered raw text/plain responses when line was omitted, or accepted invalid line numbers.
        _, jar = dh.login()
        sid = 'ct-file005'
        ok_tmux = subprocess.CompletedProcess([], 0, '', '')
        with tempfile.TemporaryDirectory() as d, mock.patch.object(ds, 'term_tmux_run', return_value=ok_tmux):
            fp = os.path.join(d, 'sample.js')
            with open(fp, 'wb') as f:
                f.write(b'const a = 1;\n<script>alert(1)</script>\nconst c = 3;\n')
            qpath = urllib.parse.quote(fp, safe='')
            r_raw = dh.call('GET', f'/api/terms/{sid}/file?path={qpath}', b'', [('Host', H)], jar)
            self.assertEqual(r_raw.status, 200)
            self.assertEqual(r_raw.headers.get('Content-Type'), 'text/plain; charset=utf-8')
            self.assertEqual(r_raw.body, b'const a = 1;\n<script>alert(1)</script>\nconst c = 3;\n')

            r_html = dh.call('GET', f'/api/terms/{sid}/file?path={qpath}&line=2', b'', [('Host', H)], jar)
            self.assertEqual(r_html.status, 200)
            self.assertEqual(r_html.headers.get('Content-Type'), 'text/html; charset=utf-8')
            self.assertEqual(r_html.headers.get('Content-Security-Policy'), WANT_CSP)
            self.assertEqual(r_html.headers.get('Referrer-Policy'), 'no-referrer')
            body = r_html.body.decode('utf-8')
            self.assertIn('<span id="L2" class="ln hit">', body)
            self.assertIn('&lt;script&gt;alert(1)&lt;/script&gt;', body)
            self.assertNotIn('<script>alert(1)</script>', body)

            # A line link used to render the mockup instead of showing its escaped source.
            for ext in ('html', 'htm', 'svg'):
                path = os.path.join(d, 'sample.' + ext)
                tag = b'svg' if ext == 'svg' else b'html'
                source = b'<' + tag + b'>\n<link><script>alert(1)</script>\n</' + tag + b'>'
                with open(path, 'wb') as f:
                    f.write(source)
                url = f'/api/terms/{sid}/file?path=' + urllib.parse.quote(path, safe='')
                raw = dh.call('GET', url, b'', [('Host', H)], jar)
                self.assertEqual(raw.status, 200)
                self.assertEqual(raw.headers.get('Content-Type'), 'image/svg+xml' if ext == 'svg' else 'text/html; charset=utf-8')
                self.assertEqual(raw.headers.get('Content-Security-Policy'), WANT_CSP)
                self.assertEqual(raw.body, source)
                view = dh.call('GET', url + '&line=2', b'', [('Host', H)], jar)
                self.assertEqual(view.status, 200)
                self.assertEqual(view.headers.get('Content-Type'), 'text/html; charset=utf-8')
                self.assertEqual(view.headers.get('Content-Security-Policy'), WANT_CSP)
                self.assertIn(b'<span id="L2" class="ln hit">', view.body)
                self.assertIn(b'&lt;link&gt;&lt;script&gt;alert(1)&lt;/script&gt;', view.body)
                self.assertNotIn(b'<link>', view.body)
                self.assertNotIn(b'<script>alert(1)</script>', view.body)

            for bad in ('0', '-1', 'abc', '1&line=2', '99999999', '9' * 4301, '0' * 4301 + '1'):
                r_bad = dh.call('GET', f'/api/terms/{sid}/file?path={qpath}&line={bad}', b'', [('Host', H)], jar)
                self.assertEqual(r_bad.status, 400, bad[:24])

    def test_file_route_video_audio_range_and_unified_25mib_limit(self):
        # Bug (#4549 D6/D7): video/audio returned 415 without byte ranges (needed by iOS),
        # and image paste / file display / upload limits disagreed (10 / 20 / 25 MiB).
        self.assertEqual(ds.TERM_MEDIA_MAX_BYTES, 25 * 1024 * 1024)
        self.assertEqual(ds.TERM_FILE_MAX_BYTES, ds.TERM_MEDIA_MAX_BYTES)
        self.assertEqual(ds.TERM_IMAGE_BODY, ds.TERM_MEDIA_MAX_BYTES)
        self.assertEqual(ds.TERM_UPLOAD_BODY, ds.TERM_MEDIA_MAX_BYTES)

        _, jar = dh.login()
        sid = 'ct-media01'
        ok_tmux = subprocess.CompletedProcess([], 0, '', '')
        payload = b'0123456789abcdef'
        expected_types = {
            'clip.mp4': 'video/mp4',
            'clip.webm': 'video/webm',
            'clip.mov': 'video/quicktime',
            'sound.mp3': 'audio/mpeg',
            'sound.m4a': 'audio/mp4',
            'sound.wav': 'audio/wav',
            'sound.ogg': 'audio/ogg',
        }
        with tempfile.TemporaryDirectory() as d, mock.patch.object(ds, 'term_tmux_run', return_value=ok_tmux):
            for name, ctype in expected_types.items():
                fp = os.path.join(d, name)
                with open(fp, 'wb') as f:
                    f.write(payload)
                r = self._get_file(sid, fp, jar)
                self.assertEqual((r.status, r.headers.get('Content-Type')), (200, ctype))
                self.assertEqual(r.headers.get('Accept-Ranges'), 'bytes')
                self.assertEqual(r.body, payload)

            mp4 = os.path.join(d, 'clip.mp4')
            qmp4 = urllib.parse.quote(mp4, safe='')
            # Range with Accept-Encoding: gzip must return raw 206 bytes without gzip corruption.
            r_rng = dh.call('GET', f'/api/terms/{sid}/file?path={qmp4}', b'',
                            [('Host', H), ('Range', 'bytes=2-5'), ('Accept-Encoding', 'gzip')], jar)
            self.assertEqual(r_rng.status, 206)
            self.assertEqual(r_rng.headers.get('Content-Range'), 'bytes 2-5/16')
            self.assertIsNone(r_rng.headers.get('Content-Encoding'))
            self.assertEqual(r_rng.body, b'2345')

            r_open = dh.call('GET', f'/api/terms/{sid}/file?path={qmp4}', b'',
                             [('Host', H), ('Range', 'bytes=12-')], jar)
            self.assertEqual((r_open.status, r_open.headers.get('Content-Range'), r_open.body),
                             (206, 'bytes 12-15/16', b'cdef'))

            r_suf = dh.call('GET', f'/api/terms/{sid}/file?path={qmp4}', b'',
                            [('Host', H), ('Range', 'bytes=-4')], jar)
            self.assertEqual((r_suf.status, r_suf.headers.get('Content-Range'), r_suf.body),
                             (206, 'bytes 12-15/16', b'cdef'))

            r_bad = dh.call('GET', f'/api/terms/{sid}/file?path={qmp4}', b'',
                            [('Host', H), ('Range', 'bytes=99-100')], jar)
            self.assertEqual((r_bad.status, r_bad.headers.get('Content-Range')), (416, 'bytes */16'))


if __name__ == '__main__':
    unittest.main()
