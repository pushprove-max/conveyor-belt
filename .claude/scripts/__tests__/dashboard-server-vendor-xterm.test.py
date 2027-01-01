# SPDX-License-Identifier: Apache-2.0
"""Vendored xterm.js asset tests (#3754): HTTP serving (MIME types, gzip, representation-specific ETags, 304, HEAD,
and Board auth), vendor manifest SHA-256 integrity verification, and exclusion of vendor/xterm/ from the Board index
startup bundle and CSP."""
import gzip
import hashlib
import os
import re
import unittest
from unittest import mock

import dashboard_handlers as dh

VENDOR_DIR = os.path.join(dh.VIEW, 'vendor', 'xterm')
_ROW_RE = re.compile(r'^\|\s*([^|\s][^|]*?)\s*\|\s*([0-9a-f]{64})\s*\|$')


def _parse_vendor_manifest(text):
    """Parse the '| File | sha256 |' table in vendor/xterm/README.md strictly, rejecting malformed or duplicate rows."""
    lines = text.splitlines()
    entries = {}
    in_table = False
    for idx, raw in enumerate(lines, 1):
        line = raw.strip()
        if not in_table:
            if line == '| File | sha256 |':
                in_table = True
            continue
        if not line:
            break
        if line == '| --- | --- |':
            continue
        m = _ROW_RE.match(line)
        if not m:
            raise ValueError(f'README.md:{idx}: malformed manifest row: {raw!r}')
        rel, digest = m.group(1), m.group(2)
        if rel.startswith('/') or '..' in rel.split('/'):
            raise ValueError(f'README.md:{idx}: unsafe manifest path: {rel!r}')
        if rel in entries:
            raise ValueError(f'README.md:{idx}: duplicate manifest entry: {rel!r}')
        entries[rel] = digest
    if not entries:
        raise ValueError('README.md: missing | File | sha256 | table')
    return entries


class VendorXterm(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.ds.GZIPPED.clear()
        self.jar = dh.login(trust=True, label='xterm-test')[1]

    def tearDown(self):
        dh.ds.GZIPPED.clear()

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_xterm_assets_serving_mime_gzip_etag_and_auth(self):
        # Bug it catches (#3754): vendored xterm.js/css assets served without proper MIME types, gzip,
        # representation-specific ETags, 304/HEAD handling, or Board authentication.
        assets = (
            ('/vendor/xterm/xterm.js', 'xterm.js', 'text/javascript'),
            ('/vendor/xterm/addon-fit.js', 'addon-fit.js', 'text/javascript'),
            ('/vendor/xterm/addon-search.js', 'addon-search.js', 'text/javascript'),
            ('/vendor/xterm/addon-web-links.js', 'addon-web-links.js', 'text/javascript'),
            ('/vendor/xterm/addon-image.js', 'addon-image.js', 'text/javascript'),
            ('/vendor/xterm/addon-ligatures.js', 'addon-ligatures.js', 'text/javascript'),
            ('/vendor/xterm/addon-progress.js', 'addon-progress.js', 'text/javascript'),
            ('/vendor/xterm/addon-unicode11.js', 'addon-unicode11.js', 'text/javascript'),
            ('/vendor/xterm/addon-program-status.js', 'addon-program-status.js', 'text/javascript'),
            ('/vendor/xterm/addon-webgl.js', 'addon-webgl.js', 'text/javascript'),
            ('/vendor/xterm/xterm.css', 'xterm.css', 'text/css'),
        )
        accept_gz = [('Accept-Encoding', 'gzip')]

        for route, filename, want_type in assets:
            with self.subTest(route=route):
                unauth = dh.get(route)
                self.assertEqual(
                    (unauth.status, unauth.headers.get('Location')),
                    (302, '/login?next=' + dh.ds.urllib.parse.quote_plus(route)),
                    f'unauthenticated GET {route} must redirect to login',
                )
                with open(os.path.join(VENDOR_DIR, filename), 'rb') as f:
                    raw_bytes = f.read()

                plain = dh.get(route, self.jar)
                gz = dh.get(route, self.jar, headers=accept_gz)
                p_tag, g_tag = plain.headers.get('ETag'), gz.headers.get('ETag')

                self.assertEqual(
                    (plain.status, plain.headers.get('Content-Type'), plain.headers.get('Content-Encoding'),
                     plain.headers.get_all('Cache-Control'), plain.headers.get('Vary')),
                    (200, want_type, None, ['no-cache'], 'Accept-Encoding'),
                )
                self.assertEqual(plain.body, raw_bytes)
                self.assertEqual(
                    (gz.status, gz.headers.get('Content-Type'), gz.headers.get('Content-Encoding'),
                     gz.headers.get_all('Cache-Control'), gz.headers.get('Vary')),
                    (200, want_type, 'gzip', ['no-cache'], 'Accept-Encoding'),
                )
                self.assertTrue(p_tag and g_tag and g_tag == p_tag[:-1] + '-gz"', f'ETags mismatch: {p_tag!r} vs {g_tag!r}')
                self.assertEqual(gzip.decompress(gz.body), raw_bytes)
                self.assertLess(len(gz.body), len(raw_bytes))

                self.assertEqual(dh.get(route, self.jar, headers=[('If-None-Match', p_tag)]).status, 304)
                self.assertEqual(dh.get(route, self.jar, headers=accept_gz + [('If-None-Match', g_tag)]).status, 304)
                self.assertEqual(dh.get(route, self.jar, headers=accept_gz + [('If-None-Match', p_tag)]).status, 200)
                self.assertEqual(dh.get(route, self.jar, headers=[('If-None-Match', g_tag)]).status, 200)

                head_gz = dh.get(route, self.jar, method='HEAD', headers=accept_gz)
                self.assertEqual(
                    (head_gz.status, head_gz.headers.get('Content-Type'), head_gz.headers.get('Content-Encoding'),
                     head_gz.body, head_gz.headers.get('Content-Length'), head_gz.headers.get('ETag')),
                    (200, want_type, 'gzip', b'', str(len(gz.body)), g_tag),
                )

    def test_vendor_xterm_manifest_hashes_and_metadata(self):
        # Bug it catches (#3754): a vendored file under .claude/dashboard/vendor/xterm/ could be corrupted, replaced,
        # left unlisted, or lack recorded npm SHA-512 integrity metadata without failing verification.
        readme_path = os.path.join(VENDOR_DIR, 'README.md')
        self.assertTrue(os.path.isfile(readme_path), 'missing vendor/xterm/README.md integrity manifest')
        readme = dh.read(readme_path)

        sha512s = re.findall(r'sha512-[A-Za-z0-9+/]+={0,2}', readme)
        self.assertEqual(len(sha512s), 10, 'README.md must record SHA-512 integrity for all 10 npm packages')

        manifest = _parse_vendor_manifest(readme)
        required = {
            'LICENSE',
            'xterm.js',
            'xterm.css',
            'addon-fit.js',
            'addon-image.js',
            'addon-ligatures.js',
            'addon-ligatures.js.LICENSE.txt',
            'addon-program-status.js',
            'addon-progress.js',
            'addon-search.js',
            'addon-web-links.js',
            'addon-unicode11.js',
            'addon-webgl.js',
        }
        self.assertTrue(required.issubset(manifest.keys()))

        actual_files = set()
        for root, _, files in os.walk(VENDOR_DIR):
            for name in files:
                rel = os.path.relpath(os.path.join(root, name), VENDOR_DIR).replace(os.sep, '/')
                if rel == 'README.md':
                    continue
                actual_files.add(rel)

        self.assertEqual(set(manifest.keys()), actual_files,
                         'every file in vendor/xterm/ (except README.md) must match the manifest table exactly')

        for rel, want_sha in sorted(manifest.items()):
            with open(os.path.join(VENDOR_DIR, rel), 'rb') as f:
                data = f.read()
            got_sha = hashlib.sha256(data).hexdigest()
            self.assertEqual(got_sha, want_sha, f'SHA-256 mismatch for vendor/xterm/{rel}')

        self.assertFalse(os.path.exists(os.path.join(dh.VIEW, 'vendor', 'ghostty')),
                         'old vendor/ghostty directory must be removed')

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_vendor_xterm_excluded_from_index_startup_bundle(self):
        # Bug it catches (#3754): bundling vendor/xterm/ into the main Board index startup bundle would ship
        # terminal assets on every Board page load or leak wasm-unsafe-eval into index.html's CSP.
        for route in ('/', '/index.html', '/bundle/styles.css', '/bundle/core.js', '/bundle/panels.js'):
            reply = dh.get(route, self.jar)
            self.assertEqual(reply.status, 200, f'GET {route} failed: {reply.status}')
            startup = reply.text
            if route == '/bundle/core.js':
                # OpenCode sign-in loads these URLs only when it opens a terminal.
                loader = re.search(r'^  function loadXtermAssets\(\) \{.*?^  \}$', startup, re.MULTILINE | re.DOTALL)
                if loader:
                    body = re.sub(r'/vendor/xterm/(?:xterm\.css|xterm\.js|addon-fit\.js)(?=["\'])', '', loader[0])
                    startup = startup[:loader.start()] + body + startup[loader.end():]
            self.assertNotIn('vendor/xterm', startup, f'{route} must not load vendor/xterm at startup')
            self.assertNotIn('vendor/ghostty', reply.text, f'{route} must not reference vendor/ghostty')
            self.assertNotIn('ghostty-web', reply.text, f'{route} must not include ghostty-web')
            if route in ('/', '/index.html'):
                self.assertNotIn('wasm-unsafe-eval', reply.text, f'{route} must not allow wasm-unsafe-eval')

        idx_man = dh.ds._parse_index_manifest(dh.read(os.path.join(dh.VIEW, 'index.html')))
        app_parts = dh.ds._parse_app_parts(dh.read(os.path.join(dh.VIEW, 'app.js')))
        panels_man = dh.ds._parse_panels_manifest(dh.read(os.path.join(dh.VIEW, 'panels', 'index.js')))
        all_members = idx_man['css'] + idx_man['init'] + app_parts + panels_man['parts'] + panels_man['panels']
        self.assertEqual([m for m in all_members if 'xterm' in m or 'ghostty' in m or m.startswith('vendor/')], [])


if __name__ == '__main__':
    unittest.main()
