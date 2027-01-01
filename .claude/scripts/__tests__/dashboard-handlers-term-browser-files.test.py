# SPDX-License-Identifier: Apache-2.0
"""Tests for binary-safe browser downloads (GET /api/terms/<id>/browser/download/<dlId>, #4668)."""
import base64
import json
import os
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from fixture_dir import fixture_dir


def _unlock_local(jar):
    return dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)


class BrowserFilesHandlerTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, self.jar = dh.login()
        self.assertEqual(_unlock_local(self.jar).status, 200)

    def test_download_requires_auth_and_terminal_grant(self):
        # Bug (#4668): browser download route served files without Board login or terminal grant.
        unauth = dh.get('/api/terms/ct-111122223333/browser/download/dl-1')
        self.assertEqual(unauth.status, 401)
        dh.call('POST', '/api/terms/lock', {}, dh.page(), self.jar, self.jar)
        with mock.patch.object(ds._term_grants, 'term_check_grant', return_value=None):
            locked = dh.get('/api/terms/ct-111122223333/browser/download/dl-1', self.jar)
        self.assertEqual(locked.status, 403)

    def test_download_serves_arbitrary_binary_and_rejects_traversal_untracked_and_incomplete(self):
        # Bug (#4668): download route blocked binary files with 415, allowed traversal/symlinks/untracked IDs,
        # or served incomplete downloads without attachment/nosniff headers.
        dl_dir = fixture_dir(self.addCleanup, 'cbdl.', 24)
        payload = bytes(range(256)) + b'\x00\xffBIN-PDF'
        bin_path = os.path.join(dl_dir, 'firmware.bin')
        with open(bin_path, 'wb') as f:
            f.write(payload)
        outside = os.path.join(os.path.dirname(dl_dir), 'secret.bin')
        with open(outside, 'wb') as f:
            f.write(b'secret')
        self.addCleanup(lambda: os.path.exists(outside) and os.unlink(outside))
        sym_path = os.path.join(dl_dir, 'link.bin')
        os.symlink(outside, sym_path)

        entries = [
            {'guid': 'dl-ok', 'suggestedFilename': 'firmware.bin', 'state': 'completed', 'receivedBytes': len(payload), 'totalBytes': len(payload)},
            {'guid': 'dl-inc', 'suggestedFilename': 'firmware.bin', 'state': 'inProgress', 'receivedBytes': 10, 'totalBytes': len(payload)},
            {'guid': 'dl-sym', 'suggestedFilename': 'link.bin', 'state': 'completed', 'receivedBytes': 6, 'totalBytes': 6},
            {'guid': 'dl-trav', 'suggestedFilename': '../secret.bin', 'state': 'completed', 'receivedBytes': 6, 'totalBytes': 6},
        ]
        mods = ds._term_browser_files
        info = {'port': 20999, 'downloadDir': dl_dir}
        # A code update must not hide a completed download before the dock reopens.
        with mock.patch.object(mods._term_browser._cb_slots, 'check_private_socket', return_value=True), \
                mock.patch.object(mods._term_browser._cb_relay, '_health', return_value='old'), \
                mock.patch.object(mods._term_browser._cb_relay, '_unix_req', return_value=(200, info)), \
                mock.patch.object(mods, '_fetch_local_downloads', return_value=entries):
            ok = dh.get('/api/terms/ct-111122223333/browser/download/dl-ok', self.jar)
            self.assertEqual(ok.status, 200, ok.text)
            self.assertEqual(ok.body, payload)
            self.assertEqual(ok.headers.get('Content-Type'), 'application/octet-stream')
            self.assertEqual(ok.headers.get('X-Content-Type-Options'), 'nosniff')
            self.assertIn('attachment', ok.headers.get('Content-Disposition', ''))
            self.assertIn('firmware.bin', ok.headers.get('Content-Disposition', ''))

            missing = dh.get('/api/terms/ct-111122223333/browser/download/dl-nope', self.jar)
            self.assertEqual(missing.status, 404)

            incomplete = dh.get('/api/terms/ct-111122223333/browser/download/dl-inc', self.jar)
            self.assertEqual(incomplete.status, 409)

            sym = dh.get('/api/terms/ct-111122223333/browser/download/dl-sym', self.jar)
            self.assertEqual(sym.status, 403)

            # Single-segment traversal IDs are rejected with 400.
            bad_id = dh.get('/api/terms/ct-111122223333/browser/download/..', self.jar)
            self.assertEqual(bad_id.status, 400)
            pct_id = dh.get('/api/terms/ct-111122223333/browser/download/%2e%2e', self.jar)
            self.assertEqual(pct_id.status, 400)

            # Traversal in suggestedFilename resolves basename inside dl_dir (not ../secret.bin).
            trav = dh.get('/api/terms/ct-111122223333/browser/download/dl-trav', self.jar)
            self.assertEqual(trav.status, 404)

    def test_download_remote_ssh_returns_binary_attachment(self):
        # Bug (#4668): remote host-* browser download failed to relay binary bytes over isolated SSH.
        payload = b'\x89PNG\r\n\x1a\n\x00\x01\x02remote'
        b64 = base64.b64encode(payload).decode('ascii')
        fake_stdout = f'OK {json.dumps({"filename": "shot.png", "size": len(payload)})}\n{b64}'
        fake_run = subprocess.CompletedProcess(['ssh'], 0, fake_stdout, '')
        mods = ds._term_browser_files
        target_info = ('ct-111122223333', 'builder@example.com', '/repo', '/eng', 'acme-app', '/tmp/s.sock')
        with mock.patch.object(mods._term_browser_host, 'resolve_remote_relay_target', return_value=target_info), \
                mock.patch.object(mods._term_host, '_term_run_isolated_ssh', return_value=fake_run) as ssh_mock:
            r = dh.get('/api/terms/host-ct-111122223333/browser/download/dl-rem?repo=acme-app', self.jar)
        self.assertEqual(r.status, 200, r.text)
        self.assertEqual(r.body, payload)
        self.assertEqual(r.headers.get('X-Content-Type-Options'), 'nosniff')
        self.assertIn('attachment; filename="shot.png"', r.headers.get('Content-Disposition', ''))
        ssh_mock.assert_called_once()

    def test_safe_attachment_header_escapes_ctrl_quotes_and_utf8(self):
        # Bug (#4668): unsanitized filenames injected headers or corrupted UTF-8 attachment names.
        hdr = ds._term_browser_files.safe_attachment_header('dir/inv"oice\r\n.pdf')
        self.assertNotIn('\r', hdr)
        self.assertNotIn('\n', hdr)
        self.assertIn('attachment; filename="inv_oice.pdf"', hdr)
        utf8_hdr = ds._term_browser_files.safe_attachment_header('résumé.pdf')
        self.assertIn("filename*=UTF-8''r%C3%A9sum%C3%A9.pdf", utf8_hdr)


if __name__ == '__main__':
    unittest.main()
