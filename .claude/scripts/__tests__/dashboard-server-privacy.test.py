# SPDX-License-Identifier: Apache-2.0
"""POST /plugin-file privacy hit JSON payload, fail-closed error paths, and permission gate."""
import io
import json
import os
import subprocess
import sys
import unittest
from unittest import mock

import dashboard_handlers as dh


class PluginFilePrivacy(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.jar = dh.login(trust=True, label='board-test')[1]
        dh.ds.drop_reads()
        self.addCleanup(dh.ds.drop_reads)

    @staticmethod
    def note_feed(line):
        notes = os.path.join(dh.TOP, 'plugin-bugs.md')
        dh.write(notes, f'# Plugin problems\n{line}\n')
        bugs = {'panels': {'health': {'data': {'pluginBugs': [{'file': notes, 'repo': 'sample'}]}}}}
        dh.write(os.path.join(dh.OUT, 'data.js'), f'window.DATA = {json.dumps(bugs)};\n')
        return notes

    def test_plugin_file_privacy_422_json_failures_and_auth(self):
        # Bug it catches (#4010): POST /plugin-file must return 422 JSON hits with no terms file line numbers or log
        # leaks, fail closed (500) on unreadable terms or bad check.sh output, and deny unauthenticated callers (401).
        at, hp, tok = '@', '/home', 'sk-' + 'c' * 24
        terms = os.path.join(dh.TOP, 'terms')
        dh.write(terms, 'SecretWord\n')
        line = '- 2026-12-23T15:00:00Z · card c1 · note'
        notes = self.note_feed(line)
        title = 'fix SecretWord'
        body = f'see · alice{at}gmail.com\npath {hp}/alice\nkey {tok}'
        err_buf, gh_ran = io.StringIO(), []
        with mock.patch.object(dh.ds, 'host_file', return_value={'terms': terms}), \
                mock.patch.object(dh.ds, 'plugin_repo', return_value='example/conveyor-belt'), \
                mock.patch.object(dh.ds.subprocess, 'run', wraps=subprocess.run) as run_spy, \
                mock.patch.object(sys, 'stderr', err_buf):
            r = dh.post('/plugin-file', {'file': notes, 'line': line, 'title': title, 'body': body}, self.jar)
            gh_ran.extend(c for c in run_spy.call_args_list if 'gh-write' in c.args[0])
        self.assertEqual((r.status, gh_ran), (422, []), f'unexpected reply: {r.status} {r.text!r}')
        payload = r.json()
        self.assertNotIn('terms file line', r.text)
        for secret in ('SecretWord', f'alice{at}gmail.com', f'{hp}/alice', tok):
            self.assertNotIn(secret, payload['error'])
            self.assertNotIn(secret, err_buf.getvalue())
        self.assertEqual([(h['field'], h['line'], h['text'], h['kind']) for h in payload['hits']], [
            ('title', 1, 'SecretWord', 'private term'),
            ('body', 1, f'alice{at}gmail.com', 'email'),
            ('body', 2, f'{hp}/alice', 'home path'),
            ('body', 3, tok, 'token'),
        ])
        # Verify offsets match the exact substrings in title/body (including BMP middle dot before email).
        for h in payload['hits']:
            field_text = title if h['field'] == 'title' else body
            ln = field_text.split('\n')[h['line'] - 1]
            self.assertEqual(ln[h['start']:h['end']], h['text'], h)
        # Unreadable terms file and malformed check.sh output both fail closed (500), never filing.
        with mock.patch.object(dh.ds, 'host_file', return_value={'terms': os.path.join(dh.TOP, 'missing')}), \
                mock.patch.object(dh.ds, 'plugin_repo', return_value='example/conveyor-belt'):
            self.assertEqual(dh.post('/plugin-file', {'file': notes, 'line': line, 'title': 'ok', 'body': 'ok'}, self.jar).status, 500)
        bad_outputs = (
            subprocess.CompletedProcess([], 1, json.dumps([{'field': '-', 'line': 1, 'start': 0, 'end': 1, 'text': 'x', 'kind': 'unknown'}]), ''),
            subprocess.CompletedProcess([], 0, json.dumps([{'field': '-', 'line': 1, 'start': 0, 'end': 1, 'text': 'x', 'kind': 'email'}]), ''),
            subprocess.CompletedProcess([], 1, 'not json', ''),
        )
        for bad_run in bad_outputs:
            with mock.patch.object(dh.ds, 'host_file', return_value={}), \
                    mock.patch.object(dh.ds, 'plugin_repo', return_value='example/conveyor-belt'), \
                    mock.patch.object(dh.ds._notes.subprocess, 'run', return_value=bad_run):
                self.assertEqual(dh.post('/plugin-file', {'file': notes, 'line': line, 'title': 'ok', 'body': 'ok'}, self.jar).status, 500)
        # Unauthenticated POST and direct note_file() with missing or revoked user return 401 and never scan/leak.
        self.assertEqual(dh.post('/plugin-file', {'file': notes, 'line': line, 'title': title, 'body': body}, None).status, 401)
        codes, h = [], type('H', (), {'authed': lambda _s: None, 'reply': lambda _s, c, _t: codes.append(c)})()
        with mock.patch.object(dh.ds, 'privacy_hits', side_effect=AssertionError('must not scan')):
            dh.ds.Handler.note_file(h, {'title': title, 'body': body}, None)
            dh.ds.Handler.note_file(h, {'title': title, 'body': body}, 'revoked')
        self.assertEqual(codes, [401, 401])

    def _assert_token_and_bad_accepts_refused(self, notes, line, title, body, terms, tok):
        for bad_acc in ([{'field': 'body', 'kind': 'token', 'text': tok}], None, [{'field': 'title', 'kind': 'email'}]):
            dh.LOG.seek(0)
            dh.LOG.truncate(0)
            with mock.patch.object(dh.ds, 'host_file', return_value={'terms': terms}), \
                    mock.patch.object(dh.ds, 'plugin_repo', return_value='example/conveyor-belt'):
                r_bad = dh.post('/plugin-file', {'file': notes, 'line': line, 'title': title, 'body': f'key {tok}', 'accepted': bad_acc}, self.jar)
            self.assertEqual(r_bad.status, 400, f'{bad_acc!r}: {r_bad.status} {r_bad.text}')
            self.assertNotIn(tok, dh.LOG.getvalue())
            self.assertNotIn(tok, r_bad.text)
        codes = []
        h = type('H', (), {'authed': lambda _s: 'tester', 'reply': lambda _s, c, t: codes.append((c, t))})()
        with mock.patch.object(dh.ds, 'privacy_hits', side_effect=AssertionError('must not scan on token accept')):
            dh.ds.Handler.note_file(h, {'title': title, 'body': body, 'accepted': [{'field': 'body', 'kind': 'token', 'text': tok}]}, 'tester')
        self.assertEqual(codes[0][0], 400)
        self.assertIn('token hits cannot be accepted', codes[0][1])

    def test_plugin_file_accept_non_token_new_hit_token_refusal_and_audit(self):
        # Bug it catches (#4010 slice 2): accepting all non-token hits must file via gh-write with PRIVACY_ACCEPT_FILE
        # without editing the terms file, changed text with a new hit must return 422 with the new row, token accepts
        # must be refused (400), and logs/audit lines must hold only per-kind counts with zero matched text.
        at, hp, tok = '@', '/home', 'sk-' + 'e' * 24
        email, email2, home = f'alice{at}gmail.com', f'bob{at}gmail.com', f'{hp}/alice'
        terms = os.path.join(dh.TOP, 'terms')
        dh.write(terms, 'SecretWord\n')
        with open(terms, encoding='utf-8') as tf:
            terms_before = tf.read()
        line = '- 2026-12-23T15:00:00Z · card c1 · note accept'
        notes = self.note_feed(line)
        title = 'fix SecretWord'
        body = f'see {email}\npath {home}\n\n## Done when\n- ok'
        accepted = [
            {'field': 'title', 'kind': 'private term', 'text': 'SecretWord'},
            {'field': 'body', 'kind': 'email', 'text': email},
            {'field': 'body', 'kind': 'home path', 'text': home},
        ]

        # Changed text with a new hit after accepting the earlier rows is blocked (422) and returns the new row.
        body_new = f'{body}\n{email2}'
        with mock.patch.object(dh.ds, 'host_file', return_value={'terms': terms}), \
                mock.patch.object(dh.ds, 'plugin_repo', return_value='example/conveyor-belt'), \
                mock.patch.object(dh.ds, 'board_main', return_value=dh.TOP):
            r_new = dh.post('/plugin-file', {'file': notes, 'line': line, 'title': title, 'body': body_new, 'accepted': accepted}, self.jar)
        self.assertEqual(r_new.status, 422, r_new.text)
        self.assertIn(email2, [h['text'] for h in r_new.json()['hits']])
        self.assertIn('unaccepted hit', r_new.json()['error'])

        # Accepting a token hit or malformed accepted list is refused (400) over HTTP and direct note_file().
        self._assert_token_and_bad_accepts_refused(notes, line, title, body, terms, tok)

        # Accepting all non-token hits passes PRIVACY_ACCEPT_FILE to gh-write, cleans up the file, leaves terms intact,
        # and logs only per-kind counts in stderr.
        seen_accept = {}
        real_run = subprocess.run

        def fake_run(cmd, *args, **kwargs):
            if 'gh-write' in cmd:
                af = kwargs['env']['PRIVACY_ACCEPT_FILE']
                seen_accept['path'] = af
                seen_accept['mode'] = os.stat(af).st_mode & 0o777
                with open(af, encoding='utf-8') as f:
                    seen_accept['data'] = json.load(f)
                return subprocess.CompletedProcess(cmd, 0, 'https://github.com/example/conveyor-belt/issues/42\n', '')
            return real_run(cmd, *args, **kwargs)

        dh.LOG.seek(0)
        dh.LOG.truncate(0)
        with mock.patch.object(dh.ds, 'host_file', return_value={'terms': terms}), \
                mock.patch.object(dh.ds, 'plugin_repo', return_value='example/conveyor-belt'), \
                mock.patch.object(dh.ds, 'board_main', return_value=dh.TOP), \
                mock.patch.object(dh.ds.subprocess, 'run', side_effect=fake_run):
            r_ok = dh.post('/plugin-file', {'file': notes, 'line': line, 'title': title, 'body': body, 'accepted': accepted}, self.jar)
        self.assertEqual(r_ok.status, 200, r_ok.text)
        self.assertEqual(r_ok.text.strip(), 'https://github.com/example/conveyor-belt/issues/42')
        self.assertEqual(seen_accept['mode'], 0o600)
        self.assertEqual(seen_accept['data'], accepted)
        self.assertFalse(os.path.exists(seen_accept['path']), 'temp accept file must be removed')
        with open(terms, encoding='utf-8') as tf:
            self.assertEqual(tf.read(), terms_before, 'terms file must not change')
        audit = dh.LOG.getvalue()
        self.assertIn('accepted privacy hits: email: 1, home path: 1, private term: 1', audit)
        for secret in ('SecretWord', email, home, tok):
            self.assertNotIn(secret, audit)


if __name__ == '__main__':
    unittest.main()
