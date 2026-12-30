# SPDX-License-Identifier: Apache-2.0
"""Vendored Chat library tests (#4554): HTTP serving (MIME types including font/woff2, gzip for JS/CSS,
representation-specific ETags, 304, HEAD, and Board auth), vendor manifest SHA-256 and SHA-512 integrity checks,
page_files() inclusion of .woff2, and exclusion of vendor/{mermaid,highlight,katex}/ from the Board startup bundle."""
import gzip
import hashlib
import os
import re
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh

VENDOR_ROOT = os.path.join(dh.VIEW, 'vendor')
_ROW_RE = re.compile(r'^\|\s*([^|\s][^|]*?)\s*\|\s*([0-9a-f]{64})\s*\|$')


def _parse_vendor_manifest(readme_path):
    """Parse '| File | sha256 |' strictly, rejecting malformed, unsafe, or duplicate rows."""
    text = dh.read(readme_path)
    entries = {}
    in_table = False
    for idx, raw in enumerate(text.splitlines(), 1):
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
            raise ValueError(f'{readme_path}:{idx}: malformed manifest row: {raw!r}')
        rel, digest = m.group(1), m.group(2)
        if rel.startswith('/') or '..' in rel.split('/'):
            raise ValueError(f'{readme_path}:{idx}: unsafe manifest path: {rel!r}')
        if rel in entries:
            raise ValueError(f'{readme_path}:{idx}: duplicate manifest entry: {rel!r}')
        entries[rel] = digest
    if not entries:
        raise ValueError(f'{readme_path}: missing | File | sha256 | table')
    return entries


class VendorChatLibs(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.ds.GZIPPED.clear()
        self.jar = dh.login(trust=True, label='chat-vendor-test')[1]

    def tearDown(self):
        dh.ds.GZIPPED.clear()

    def test_vendor_chat_manifests_hashes_and_metadata(self):
        # Bug it catches (#4554): a vendored Mermaid, highlight.js, or KaTeX file could be corrupted,
        # replaced, omitted from its README manifest, or lack recorded npm SHA-512 integrity metadata.
        specs = {
            'mermaid': {'LICENSE', 'mermaid.min.js'},
            'highlight': {'LICENSE', 'highlight.min.js'},
            'katex': {'LICENSE', 'katex.min.js', 'katex.min.css', 'fonts/KaTeX_Main-Regular.woff2'},
        }
        for name, required in specs.items():
            with self.subTest(vendor=name):
                vdir = os.path.join(VENDOR_ROOT, name)
                readme_path = os.path.join(vdir, 'README.md')
                self.assertTrue(os.path.isfile(readme_path), f'missing vendor/{name}/README.md')
                readme = dh.read(readme_path)
                sha512s = re.findall(r'sha512-[A-Za-z0-9+/]+={0,2}', readme)
                self.assertEqual(len(sha512s), 1, f'vendor/{name}/README.md must record npm SHA-512 integrity')

                manifest = _parse_vendor_manifest(readme_path)
                self.assertTrue(required.issubset(manifest.keys()), f'vendor/{name} missing required files')

                actual = set()
                for root, _, files in os.walk(vdir):
                    for fname in files:
                        rel = os.path.relpath(os.path.join(root, fname), vdir).replace(os.sep, '/')
                        if rel == 'README.md':
                            continue
                        actual.add(rel)
                self.assertEqual(set(manifest.keys()), actual,
                                 f'every file in vendor/{name}/ (except README.md) must match manifest')

                for rel, want_sha in sorted(manifest.items()):
                    with open(os.path.join(vdir, rel), 'rb') as f:
                        got_sha = hashlib.sha256(f.read()).hexdigest()
                    self.assertEqual(got_sha, want_sha, f'SHA-256 mismatch for vendor/{name}/{rel}')

                # KaTeX carries woff2 fonts only (no .ttf or .woff).
                if name == 'katex':
                    self.assertFalse(any(p.endswith(('.ttf', '.woff')) for p in actual),
                                     'vendor/katex must keep only woff2 fonts')

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_vendor_chat_assets_serving_mime_gzip_and_auth(self):
        # Bug it catches (#4554): KaTeX woff2 fonts served with wrong MIME type, or Chat vendor assets
        # bypassing Board auth, gzip, ETag, or 304/HEAD handling.
        assets = (
            ('/vendor/mermaid/mermaid.min.js', 'mermaid/mermaid.min.js', 'text/javascript', True),
            ('/vendor/highlight/highlight.min.js', 'highlight/highlight.min.js', 'text/javascript', True),
            ('/vendor/katex/katex.min.js', 'katex/katex.min.js', 'text/javascript', True),
            ('/vendor/katex/katex.min.css', 'katex/katex.min.css', 'text/css', True),
            ('/vendor/katex/fonts/KaTeX_Main-Regular.woff2', 'katex/fonts/KaTeX_Main-Regular.woff2', 'font/woff2', False),
        )
        accept_gz = [('Accept-Encoding', 'gzip')]

        for route, rel, want_type, expect_gz in assets:
            with self.subTest(route=route):
                unauth = dh.get(route)
                self.assertEqual(
                    (unauth.status, unauth.headers.get('Location')),
                    (302, '/login?next=' + dh.ds.urllib.parse.quote_plus(route)),
                )
                with open(os.path.join(VENDOR_ROOT, rel), 'rb') as f:
                    raw = f.read()

                plain = dh.get(route, self.jar)
                self.assertEqual(plain.status, 200)
                self.assertEqual(plain.headers.get('Content-Type'), want_type)
                self.assertIsNone(plain.headers.get('Content-Encoding'))
                self.assertEqual(plain.body, raw)
                p_tag = plain.headers.get('ETag')
                self.assertEqual(dh.get(route, self.jar, headers=[('If-None-Match', p_tag)]).status, 304)

                gz = dh.get(route, self.jar, headers=accept_gz)
                self.assertEqual(gz.status, 200)
                self.assertEqual(gz.headers.get('Content-Type'), want_type)
                if expect_gz:
                    self.assertEqual(gz.headers.get('Content-Encoding'), 'gzip')
                    self.assertEqual(gzip.decompress(gz.body), raw)
                    self.assertLess(len(gz.body), len(raw))
                else:
                    # woff2 is already compressed; server must serve it as-is.
                    self.assertIsNone(gz.headers.get('Content-Encoding'))
                    self.assertEqual(gz.body, raw)

                head = dh.get(route, self.jar, method='HEAD')
                self.assertEqual(
                    (head.status, head.headers.get('Content-Type'), head.body, head.headers.get('Content-Length')),
                    (200, want_type, b'', str(len(raw))),
                )

    def test_page_files_includes_woff2_fonts(self):
        # Bug it catches (#4554): copy_view/prune_view omit .woff2 fonts so deployed Boards miss KaTeX fonts.
        service_sh = os.path.join(os.path.dirname(dh.VIEW), 'scripts', 'dashboard_service.sh')
        proc = subprocess.run(
            ['bash', '-c', '. "$1" && (cd "$2" && page_files .)', '_', service_sh, dh.VIEW],
            check=True, capture_output=True, text=True,
        )
        listed = set(proc.stdout.splitlines())
        self.assertIn('vendor/katex/fonts/KaTeX_Main-Regular.woff2', listed)
        self.assertIn('vendor/katex/katex.min.css', listed)
        self.assertIn('vendor/mermaid/mermaid.min.js', listed)
        self.assertIn('vendor/highlight/highlight.min.js', listed)
        self.assertIn('terminal-chat-draw.js', listed)

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_vendor_chat_excluded_from_index_startup_bundle(self):
        # Bug it catches (#4554): bundling Chat diagram/code/math vendor assets into the main Board startup bundle.
        for route in ('/', '/index.html', '/bundle/styles.css', '/bundle/core.js', '/bundle/panels.js'):
            reply = dh.get(route, self.jar)
            self.assertEqual(reply.status, 200, f'GET {route} failed: {reply.status}')
            for banned in ('vendor/mermaid', 'vendor/highlight', 'vendor/katex'):
                self.assertNotIn(banned, reply.text, f'{route} must not reference {banned}')


if __name__ == '__main__':
    unittest.main()
