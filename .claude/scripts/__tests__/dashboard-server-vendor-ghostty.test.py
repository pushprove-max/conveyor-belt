# SPDX-License-Identifier: Apache-2.0
"""Vendored ghostty-web WASM asset tests (#3706): .wasm HTTP serving (Content-Type: application/wasm, gzip,
representation-specific ETags, 304, HEAD, and Board auth), vendor manifest SHA-256 integrity verification, and
exclusion of vendor/ghostty/ from the Board index startup bundle and main Board CSP."""
import gzip
import hashlib
import os
import re
import unittest
from unittest import mock

import dashboard_handlers as dh

VENDOR_DIR = os.path.join(dh.VIEW, 'vendor', 'ghostty')
WASM_MAGIC = b'\x00asm\x01\x00\x00\x00'
_ROW_RE = re.compile(r'^\|\s*([^|\s][^|]*?)\s*\|\s*([0-9a-f]{64})\s*\|$')


def _parse_vendor_manifest(text):
    """Parse the '| File | sha256 |' table in vendor/ghostty/README.md strictly, rejecting malformed or duplicate rows."""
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


class VendorGhostty(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.ds.GZIPPED.clear()
        self.jar = dh.login(trust=True, label='ghostty-test')[1]

    def tearDown(self):
        dh.ds.GZIPPED.clear()

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_wasm_serving_mime_gzip_etag_and_auth(self):
        # Bug it catches (#3706): .wasm lacked application/wasm MIME mapping and GZIP_TYPES membership, breaking
        # WebAssembly.instantiateStreaming() or serving uncompressed WASM without representation-specific ETags or auth.
        wasm_route = '/vendor/ghostty/ghostty-vt.wasm'
        js_route = '/vendor/ghostty/ghostty-web.js'
        for route in (wasm_route, js_route):
            unauth = dh.get(route)
            self.assertEqual(
                (unauth.status, unauth.headers.get('Location')),
                (302, '/login?next=' + dh.ds.urllib.parse.quote_plus(route)),
                f'unauthenticated GET {route} must redirect to login',
            )

        wasm_path = os.path.join(VENDOR_DIR, 'ghostty-vt.wasm')
        with open(wasm_path, 'rb') as f:
            wasm_bytes = f.read()

        accept_gz = [('Accept-Encoding', 'gzip')]
        plain = dh.get(wasm_route, self.jar)
        gz = dh.get(wasm_route, self.jar, headers=accept_gz)
        p_tag, g_tag = plain.headers.get('ETag'), gz.headers.get('ETag')

        self.assertEqual(
            (plain.status, plain.headers.get('Content-Type'), plain.headers.get('Content-Encoding'),
             plain.headers.get_all('Cache-Control'), plain.headers.get('Vary')),
            (200, 'application/wasm', None, ['no-cache'], 'Accept-Encoding'),
        )
        self.assertEqual(plain.body, wasm_bytes)
        self.assertEqual(
            (gz.status, gz.headers.get('Content-Type'), gz.headers.get('Content-Encoding'),
             gz.headers.get_all('Cache-Control'), gz.headers.get('Vary')),
            (200, 'application/wasm', 'gzip', ['no-cache'], 'Accept-Encoding'),
        )
        self.assertTrue(p_tag and g_tag and g_tag == p_tag[:-1] + '-gz"', f'ETags mismatch: {p_tag!r} vs {g_tag!r}')
        self.assertEqual(gzip.decompress(gz.body), wasm_bytes)
        self.assertLess(len(gz.body), len(wasm_bytes))
        self.assertIn(wasm_path, dh.ds.GZIPPED)

        # Conditional 304 matches representation-specific ETags and rejects cross-representation ETags.
        self.assertEqual(dh.get(wasm_route, self.jar, headers=[('If-None-Match', p_tag)]).status, 304)
        self.assertEqual(dh.get(wasm_route, self.jar, headers=accept_gz + [('If-None-Match', g_tag)]).status, 304)
        self.assertEqual(dh.get(wasm_route, self.jar, headers=accept_gz + [('If-None-Match', p_tag)]).status, 200)
        self.assertEqual(dh.get(wasm_route, self.jar, headers=[('If-None-Match', g_tag)]).status, 200)

        head_plain = dh.get(wasm_route, self.jar, method='HEAD')
        self.assertEqual(
            (head_plain.status, head_plain.headers.get('Content-Type'), head_plain.body,
             head_plain.headers.get('Content-Length'), head_plain.headers.get('ETag')),
            (200, 'application/wasm', b'', str(len(wasm_bytes)), p_tag),
        )
        head_gz = dh.get(wasm_route, self.jar, method='HEAD', headers=accept_gz)
        self.assertEqual(
            (head_gz.status, head_gz.headers.get('Content-Type'), head_gz.headers.get('Content-Encoding'),
             head_gz.body, head_gz.headers.get('Content-Length'), head_gz.headers.get('ETag')),
            (200, 'application/wasm', 'gzip', b'', str(len(gz.body)), g_tag),
        )

        js_gz = dh.get(js_route, self.jar, headers=accept_gz)
        with open(os.path.join(VENDOR_DIR, 'ghostty-web.js'), 'rb') as f:
            js_bytes = f.read()
        self.assertEqual((js_gz.status, js_gz.headers.get('Content-Type'), js_gz.headers.get('Content-Encoding')),
                         (200, 'text/javascript', 'gzip'))
        self.assertEqual(gzip.decompress(js_gz.body), js_bytes)

    def test_vendor_ghostty_manifest_hashes_and_metadata(self):
        # Bug it catches (#3706): a vendored file under .claude/dashboard/vendor/ghostty/ could be corrupted, replaced,
        # left unlisted, or lack recorded supply-chain metadata without failing integrity verification.
        readme_path = os.path.join(VENDOR_DIR, 'README.md')
        self.assertTrue(os.path.isfile(readme_path), 'missing vendor/ghostty/README.md integrity manifest')
        readme = dh.read(readme_path)

        # Verify supply-chain metadata: npm tarball SHA-512, Ghostty commit, Zig toolchain version, rebuild instructions.
        self.assertRegex(readme, r'sha512-[A-Za-z0-9+/]+={0,2}')
        self.assertRegex(readme, r'(?i)ghostty commit[^\n]*`[0-9a-f]{40}`')
        self.assertRegex(readme, r'(?i)zig toolchain[^\n]*`[0-9]+\.[0-9]+\.[0-9]+`')
        self.assertIn('./scripts/build-wasm.sh', readme)
        self.assertIn('bun run build', readme)

        manifest = _parse_vendor_manifest(readme)
        self.assertTrue({'LICENSE', 'ghostty-web.js', 'ghostty-vt.wasm'}.issubset(manifest.keys()))

        actual_files = set()
        for root, _, files in os.walk(VENDOR_DIR):
            for name in files:
                rel = os.path.relpath(os.path.join(root, name), VENDOR_DIR).replace(os.sep, '/')
                if rel == 'README.md':
                    continue
                actual_files.add(rel)

        self.assertEqual(set(manifest.keys()), actual_files,
                         'every file in vendor/ghostty/ (except README.md) must match the manifest table exactly')

        for rel, want_sha in sorted(manifest.items()):
            full_path = os.path.join(VENDOR_DIR, rel)
            with open(full_path, 'rb') as f:
                data = f.read()
            got_sha = hashlib.sha256(data).hexdigest()
            self.assertEqual(got_sha, want_sha, f'SHA-256 mismatch for vendor/ghostty/{rel}')
            if rel.endswith('.wasm'):
                self.assertTrue(data.startswith(WASM_MAGIC), f'vendor/ghostty/{rel} lacks WebAssembly magic header')

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_vendor_ghostty_excluded_from_index_startup_bundle(self):
        # Bug it catches (#3706): bundling vendor/ghostty/ into the main Board index startup bundle or altering index CSP
        # would ship terminal WASM/JS on every Board page load or weaken the main Board HTML CSP.
        for route in ('/', '/index.html', '/bundle/styles.css', '/bundle/core.js', '/bundle/panels.js'):
            reply = dh.get(route, self.jar)
            self.assertEqual(reply.status, 200, f'GET {route} failed: {reply.status}')
            self.assertNotIn('vendor/ghostty', reply.text, f'{route} must not reference vendor/ghostty')
            self.assertNotIn('ghostty-web', reply.text, f'{route} must not include ghostty-web')
            self.assertNotIn('ghostty-vt.wasm', reply.text, f'{route} must not reference ghostty-vt.wasm')
            if route in ('/', '/index.html'):
                self.assertNotIn('wasm-unsafe-eval', reply.text, f'{route} must not alter main Board CSP')

        idx_man = dh.ds._parse_index_manifest(dh.read(os.path.join(dh.VIEW, 'index.html')))
        app_parts = dh.ds._parse_app_parts(dh.read(os.path.join(dh.VIEW, 'app.js')))
        panels_man = dh.ds._parse_panels_manifest(dh.read(os.path.join(dh.VIEW, 'panels', 'index.js')))
        all_members = idx_man['css'] + idx_man['init'] + app_parts + panels_man['parts'] + panels_man['panels']
        self.assertEqual([m for m in all_members if 'ghostty' in m or m.startswith('vendor/')], [])


if __name__ == '__main__':
    unittest.main()
