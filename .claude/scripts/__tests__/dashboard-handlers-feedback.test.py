# SPDX-License-Identifier: Apache-2.0
"""Handler tests for POST /api/cards/<card>/feedback (dashboard_server_feedback.py)."""
import json
import os
import subprocess
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

import dashboard_handlers as h

CARD_42 = 'c20250101T000000-sample-42'
CARD_0 = 'c20250101T000000-sample-0'
SHA_A = 'a' * 40
SHA_B = 'b' * 40

# File-level stateful conveyor stub extension for feedback stale/idempotent scenarios (used via wrapper).
FEEDBACK_STUB = r'''#!/usr/bin/env bash
set -euo pipefail
[ "$1" != gh-write ] || { shift; printf '%s\n' "$*" >> "F/gh-writes"; [ ! -e "F/gh-fail-lines" ] || { cat "F/gh-fail-lines" >&2; exit 1; }; exec gh "$@"; }
if [ "$1" = retry ] && [ "${3:-}" = --notes ] && [ "${4:-}" = - ]; then
  printf '%s %s\n' "CONVEYOR_MAIN=$CONVEYOR_MAIN" "$*" >> "F/conveyor-calls"
  printf '%s\n' "$@" > "F/conveyor-args"
  body=$(cat)
  printf '%s' "$body" > "F/conveyor-stdin"
  card=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("card",""))' "$body")
  want=$([ "${5:-}" = --patch ] && printf '%s' "${6:-}" || printf '')
  if [ -e "F/fb-actual-patch" ]; then
    actual=$(cat "F/fb-actual-patch")
    if [ -n "$want" ] && [ -z "$actual" ]; then
      echo "conveyor: stale patch: card $card has no kept patch (expected $want)" >&2
      exit 2
    fi
    if [ -n "$want" ] && [ "$actual" != "$want" ]; then
      echo "conveyor: stale patch: kept patch of card $card changed (expected $want, got $actual)" >&2
      exit 2
    fi
  fi
  if [ -e "F/fb-last-stdin" ] && [ "$(cat "F/fb-last-stdin")" = "$body" ]; then
    echo "conveyor: retry notes already sent for card $card; nothing changed"
    exit 0
  fi
  if [ -e "F/fb-fail-msg" ]; then
    echo "conveyor: $(cat "F/fb-fail-msg")" >&2
    exit 2
  fi
  printf '%s' "$body" > "F/fb-last-stdin"
  echo "retry" >> "F/fb-retries"
  echo "conveyor: issue #$2 can be picked again"
  exit 0
fi
echo "unexpected stub invocation: $*" >&2
exit 2
'''


def _payload(card=CARD_42, *, repo='sample', issue=42, patch=SHA_A, public=False, notes=None):
    obj = {
        'repo': repo,
        'card': card,
        'notes': notes if notes is not None else [{'kind': 'text', 'text': 'Fix edge case'}],
    }
    if issue is not None:
        obj['issue'] = issue
    if patch is not None:
        obj['patch'] = patch
    if public is not None:
        obj['publicComment'] = public
    return obj


def _install_feedback_stub():
    h.control_setup()
    # stub: replaces HM/conveyor/conveyor.sh with a stateful retry --notes - stub (stale patch + idempotent resend).
    h.write(os.path.join(h.HM, 'conveyor', 'conveyor.sh'), FEEDBACK_STUB.replace('"F/', f'"{h.F}/'), 0o755)
    for name in ('fb-actual-patch', 'fb-last-stdin', 'fb-retries', 'fb-fail-msg', 'conveyor-stdin', 'gh-fail-lines'):
        path = Path(h.F, name)
        if path.exists():
            path.unlink()


def _raw_post(path, raw_bytes, jar=None, origin=h.U, ctype=h.J, host=h.H, extra_headers=()):
    headers = list(h.page(origin, ctype, host)) + list(extra_headers)
    if jar:
        headers.append(('Cookie', jar.header()))
    return h.call('POST', path, raw_bytes, headers)


class CardFeedbackApi(unittest.TestCase):
    def setUp(self):
        h.fresh()
        _install_feedback_stub()
        self.folder = Path(h.F)
        _, self.jar = h.login()

    def test_requires_auth_own_page_and_same_role_as_retry(self):
        # Bug it catches: POST /api/cards/<card>/feedback bypassing auth, own_page() CSRF/Origin/Host/CT checks,
        # logout races, or retry's role gate.
        url = f'/api/cards/{CARD_42}/feedback'
        body = _payload()

        # Unauthenticated -> 401.
        r = h.post(url, body, jar=None)
        self.assertEqual(r.status, 401, r)

        # own_page() failures -> 403.
        for label, kwargs in [
            ('wrong-origin', {'origin': 'https://evil.example'}),
            ('no-origin', {'origin': None}),
            ('wrong-host', {'host': 'evil.example:8443'}),
            ('wrong-ctype', {'ctype': 'text/plain'}),
        ]:
            with self.subTest(own_page=label):
                r = h.post(url, body, jar=self.jar, **kwargs)
                self.assertEqual(r.status, 403, r)

        # No host calls or rulings from rejected requests.
        self.assertFalse(h.calls())
        self.assertFalse(h.lines(h.RULINGS))

        # Logout race between initial authed() and post-read authed() -> 401 with no host call.
        with patch.object(h.ds.Handler, 'authed', side_effect=['max', None]):
            r = h.ctl(body, self.jar, path=url)
        self.assertEqual(r.status, 401, r)
        self.assertFalse(h.calls())

        # Same role as retry: member is allowed when _admin_required('retry', ...) returns None.
        self.assertIsNone(h.cli_add('alice', h.PW, admin=False))
        _, member_jar = h.login(user='alice')
        r = h.ctl(body, member_jar, path=url)
        self.assertEqual(r.status, 200, r)

        # When _admin_required refuses 'retry', the feedback route must return 403 without calling the host.
        h.fresh_control()
        calls = []

        def deny_retry(action, args, user):
            calls.append((action, args, user))
            return 'only an admin retries' if action == 'retry' else None

        with patch.object(h.ds.Handler, '_admin_required', side_effect=deny_retry):
            r = h.ctl(body, member_jar, path=url)
        self.assertEqual(r.status, 403, r)
        self.assertEqual(calls, [('retry', ['42'], 'alice')])
        self.assertFalse(h.calls())

    def test_rejects_invalid_oversized_and_mismatched_payloads(self):
        # Bug it catches: malformed, oversized, non-allowlisted, or mismatched card/issue payloads reaching retry.
        url = f'/api/cards/{CARD_42}/feedback'

        # Route shape / invalid card id (including leading-zero and over-9-digit issue suffixes).
        self.assertEqual(h.ctl(_payload(), self.jar, path='/api/cards/not-a-card/feedback').status, 400)
        self.assertEqual(h.ctl(_payload(), self.jar, path=f'/api/cards/{CARD_42}/other').status, 404)
        for label, bad_card, bad_issue in [
            ('double-zero', 'c20250101T000000-sample-00', 0),
            ('leading-zero', 'c20250101T000000-sample-042', 42),
            ('over-9-digits', 'c20250101T000000-sample-1000000000', 1000000000),
        ]:
            with self.subTest(bad_card=label):
                r = h.ctl(_payload(card=bad_card, issue=bad_issue, patch=''), self.jar, path=f'/api/cards/{bad_card}/feedback')
                self.assertEqual(r.status, 400, (label, r))
                self.assertIn('invalid card id', r.body.decode('utf-8', 'replace'))
                # _parse_feedback called directly must enforce the same target rule.
                with self.assertRaises(h.ds._FeedbackError) as err:
                    h.ds._parse_feedback(bad_card, json.dumps(_payload(card=bad_card, issue=bad_issue, patch='')).encode())
                self.assertEqual(err.exception.code, 400)

        # Invalid JSON, non-object, NaN, NUL byte.
        for label, raw in [
            ('empty', b''),
            ('bad-json', b'{nope'),
            ('array', b'[]'),
            ('nan', b'{"repo":"sample","card":"' + CARD_42.encode() + b'","notes":[{"kind":"text","text":"hi"}],"x":NaN}'),
            ('nul', b'{"repo":"sample","card":"' + CARD_42.encode() + b'","notes":[{"kind":"text","text":"a\x00b"}]}'),
            ('bad-utf8', b'\xff\xfe'),
        ]:
            with self.subTest(raw=label):
                r = _raw_post(url, raw, jar=self.jar)
                self.assertEqual(r.status, 400, r)

        # Invalid fields and mismatched card/issue identities.
        bad_cases = [
            ('extra-key', {**_payload(), 'extra': 1}),
            ('missing-repo', {k: v for k, v in _payload().items() if k != 'repo'}),
            ('bad-repo', _payload(repo='bad/repo')),
            ('missing-card', {k: v for k, v in _payload().items() if k != 'card'}),
            ('card-mismatch', _payload(card='c20250101T000000-sample-99', issue=42)),
            ('issue-mismatch', _payload(issue=99)),
            ('issue-zero-for-42', _payload(issue=0)),
            ('issue-none-for-42', {**_payload(), 'issue': None}),
            ('issue-string', _payload(issue='42')),
            ('issue-bool', _payload(issue=True)),
            ('issue-42-for-0', _payload(card=CARD_0, issue=42, patch='')),
            ('public-nonbool', _payload(public='true')),
            ('public-int', _payload(public=1)),
            ('public-on-issue-0', _payload(card=CARD_0, issue=0, patch='', public=True)),
            ('bad-patch-short', _payload(patch='abc123')),
            ('bad-patch-upper', _payload(patch='A' * 40)),
            ('empty-notes', _payload(notes=[])),
            ('bad-kind', _payload(notes=[{'kind': 'emoji', 'text': 'hi'}])),
            ('extra-note-field', _payload(notes=[{'kind': 'text', 'text': 'hi', 'path': 'a.py'}])),
            ('bad-side', _payload(notes=[{'kind': 'diff', 'path': 'a.py', 'line': 1, 'side': 'top', 'text': 'x'}])),
            ('end-before-start', _payload(notes=[{'kind': 'diff', 'path': 'a.py', 'line': 5, 'endLine': 2, 'text': 'x'}])),
            ('diff-without-patch', _payload(patch='', notes=[{'kind': 'diff', 'path': 'a.py', 'line': 1, 'text': 'x'}])),
            ('pin-without-patch', _payload(patch='', notes=[{'kind': 'pin', 'file': 's.png', 'x': 1, 'y': 2, 'text': 'x'}])),
            ('box-without-patch', _payload(patch='', notes=[{'kind': 'box', 'file': 's.png', 'x': 1, 'y': 2, 'w': 3, 'h': 4, 'text': 'x'}])),
            ('too-many-notes', _payload(notes=[{'kind': 'text', 'text': f'n{i}'} for i in range(101)])),
            ('note-text-too-long', _payload(notes=[{'kind': 'text', 'text': 'x' * 4001}])),
        ]
        for label, body in bad_cases:
            with self.subTest(bad=label):
                target_url = f'/api/cards/{CARD_0}/feedback' if label in ('issue-42-for-0', 'public-on-issue-0') else url
                r = h.ctl(body, self.jar, path=target_url)
                self.assertEqual(r.status, 400, (label, r))

        # Oversized HTTP body (> MAX_FEEDBACK_BODY = 65536) -> 413.
        oversized = json.dumps(_payload(notes=[{'kind': 'text', 'text': 'a' * 1000}] * 66)).encode()
        self.assertGreater(len(oversized), h.ds.MAX_FEEDBACK_BODY)
        self.assertEqual(_raw_post(url, oversized, jar=self.jar).status, 413)

        # Missing/non-digit Content-Length -> 413.
        r = h.call('POST', url, b'{}', h.page() + [('Cookie', self.jar.header()), ('Content-Length', 'abc')])
        self.assertEqual(r.status, 413, r)

        # Unknown repo not in host.json -> 409 without host call.
        self.assertEqual(h.ctl(_payload(repo='missing'), self.jar, path=url).status, 409)

        self.assertFalse(h.calls())
        self.assertFalse((self.folder / 'gh-writes').exists())
        self.assertFalse(h.lines(h.RULINGS))

    def test_private_notes_route_to_stdin_without_public_comment_by_default(self):
        # Bug it catches: private notes leaked into gh issue comments, CLI argv, or the ruling log, or issue-0 cards
        # sent target "0" instead of the full card id.
        notes = [
            {'kind': 'diff', 'path': 'app.py', 'line': 10, 'endLine': 12, 'side': 'new', 'text': "Use helper\nKeep $(echo x) literal"},
            {'kind': 'pin', 'file': 'shot.png', 'x': 12.5, 'y': 20, 'text': 'Shift right'},
            {'kind': 'box', 'file': 'shot.png', 'x': 1, 'y': 2, 'w': 30, 'h': 40, 'text': 'Fix clip'},
            {'kind': 'text', 'text': 'One more note'},
        ]
        r = h.ctl(_payload(notes=notes), self.jar, path=f'/api/cards/{CARD_42}/feedback')
        self.assertEqual(r.status, 200, r)
        data = r.json()
        self.assertTrue(data['ok'])
        self.assertEqual(data['card'], CARD_42)
        self.assertEqual(data['issue'], 42)
        self.assertEqual(data['target'], '42')
        self.assertEqual(data['patch'], SHA_A)
        self.assertFalse(data['publicComment'])
        self.assertFalse(data['commentPosted'])
        self.assertFalse(data['idempotent'])
        self.assertGreater(int(r.headers['X-Answered-At']), 0)

        self.assertEqual(h.lines(self.folder / 'conveyor-args'), ['retry', '42', '--notes', '-', '--patch', SHA_A])
        sent = json.loads(h.read(self.folder / 'conveyor-stdin'))
        self.assertEqual(sent, {'card': CARD_42, 'patch': SHA_A, 'notes': notes})
        self.assertFalse((self.folder / 'gh-writes').exists())

        # Ruling log stores metadata only, never private note text.
        row = h.last_row(h.RULINGS)
        self.assertIn(CARD_42, row['question'])
        self.assertNotIn('Use helper', row['question'])
        self.assertNotIn('Shift right', row['question'])
        self.assertEqual(row['repo'], 'sample')

        # Text-only note without patch omits --patch; issue-0 card routes full card id as target.
        h.fresh_control()
        (self.folder / 'fb-last-stdin').unlink()
        r0 = h.ctl(_payload(card=CARD_0, issue=0, patch='', notes=[{'kind': 'text', 'text': 'Retry split'}]),
                   self.jar, path=f'/api/cards/{CARD_0}/feedback')
        self.assertEqual(r0.status, 200, r0)
        self.assertEqual(r0.json()['target'], CARD_0)
        self.assertEqual(h.lines(self.folder / 'conveyor-args'), ['retry', CARD_0, '--notes', '-'])
        self.assertEqual(json.loads(h.read(self.folder / 'conveyor-stdin')),
                         {'card': CARD_0, 'notes': [{'kind': 'text', 'text': 'Retry split'}]})
        self.assertFalse((self.folder / 'gh-writes').exists())

    def test_public_comment_opt_in_posts_summary_and_reports_comment_failure(self):
        # Bug it catches: opt-in publicComment failed to post via gh-write or silently swallowed gh-write errors
        # after retry succeeded.
        notes = [{'kind': 'diff', 'path': 'ui.js', 'line': 4, 'side': 'new', 'text': 'Align button'}]
        r = h.ctl(_payload(notes=notes, public=True), self.jar, path=f'/api/cards/{CARD_42}/feedback')
        self.assertEqual(r.status, 200, r)
        data = r.json()
        self.assertTrue(data['publicComment'])
        self.assertTrue(data['commentPosted'])
        self.assertFalse(data['idempotent'])
        self.assertEqual(h.lines(self.folder / 'conveyor-args'), ['retry', '42', '--notes', '-', '--patch', SHA_A])
        gh_argv = h.read(self.folder / 'gh-argv').split('\0')
        self.assertEqual(gh_argv[:4], ['issue', 'comment', '42', '--body'])
        self.assertIn(CARD_42, gh_argv[4])
        self.assertIn('> [diff ui.js:4 (new)] Align button', gh_argv[4])

        # If gh-write fails after retry succeeded, report 502 with retried=True, commentPosted=False,
        # preserving gh-write's error reason in both the response and the ruling log.
        h.fresh_control()
        (self.folder / 'fb-last-stdin').unlink()
        (self.folder / 'gh-fails').touch()
        r_fail = h.ctl(_payload(notes=notes, public=True), self.jar, path=f'/api/cards/{CARD_42}/feedback')
        self.assertEqual(r_fail.status, 502, r_fail)
        fd = r_fail.json()
        self.assertFalse(fd['ok'])
        self.assertTrue(fd['retried'])
        self.assertFalse(fd['commentPosted'])
        self.assertIn('feedback retry succeeded, but posting the public comment failed', fd['error'])
        self.assertIn('GraphQL: Resource not accessible by integration (closeIssue)', fd['error'])
        self.assertEqual(h.last_row(h.RULINGS)['answer'], fd['error'])
        self.assertGreater(int(r_fail.headers['X-Answered-At']), 0)

        # Multi-line gh-write stderr (for example a privacy check refusal) must keep every line, not only the last.
        h.fresh_control()
        (self.folder / 'fb-last-stdin').unlink()
        h.write(str(self.folder / 'gh-fail-lines'), 'privacy check refused comment\nfound blocked token on line 2\n')
        r_multi = h.ctl(_payload(notes=notes, public=True), self.jar, path=f'/api/cards/{CARD_42}/feedback')
        (self.folder / 'gh-fail-lines').unlink()
        self.assertEqual(r_multi.status, 502, r_multi)
        md = r_multi.json()
        self.assertIn('privacy check refused comment', md['error'])
        self.assertIn('found blocked token on line 2', md['error'])
        self.assertEqual(h.last_row(h.RULINGS)['answer'], md['error'])

    def test_stale_patch_returns_409_without_retry_or_public_comment(self):
        # Bug it catches: changed or removed kept patch failed to return 409 {stale: true, currentPatch}, started a
        # retry, or posted a public comment before retry refused.
        url = f'/api/cards/{CARD_42}/feedback'
        notes = [{'kind': 'diff', 'path': 'app.py', 'line': 1, 'side': 'new', 'text': 'Update'}]

        # Changed kept patch -> 409 with currentPatch = SHA_B.
        h.write(str(self.folder / 'fb-actual-patch'), SHA_B)
        r = h.ctl(_payload(patch=SHA_A, notes=notes, public=True), self.jar, path=url)
        self.assertEqual(r.status, 409, r)
        self.assertEqual(r.json()['stale'], True)
        self.assertEqual(r.json()['currentPatch'], SHA_B)
        self.assertFalse((self.folder / 'fb-retries').exists())
        self.assertFalse((self.folder / 'gh-writes').exists())

        # Missing kept patch -> 409 with currentPatch = "".
        h.fresh_control()
        h.write(str(self.folder / 'fb-actual-patch'), '')
        r_miss = h.ctl(_payload(patch=SHA_A, notes=notes, public=True), self.jar, path=url)
        self.assertEqual(r_miss.status, 409, r_miss)
        self.assertEqual(r_miss.json()['stale'], True)
        self.assertEqual(r_miss.json()['currentPatch'], '')
        self.assertFalse((self.folder / 'fb-retries').exists())
        self.assertFalse((self.folder / 'gh-writes').exists())

    def test_identical_resend_succeeds_without_another_retry_or_comment(self):
        # Bug it catches: resending the same feedback started a second retry or posted a duplicate public comment.
        url = f'/api/cards/{CARD_42}/feedback'
        body = _payload(notes=[{'kind': 'diff', 'path': 'app.py', 'line': 3, 'text': 'Fix typo'}], public=True)

        r1 = h.ctl(body, self.jar, path=url)
        self.assertEqual(r1.status, 200, r1)
        self.assertFalse(r1.json()['idempotent'])
        self.assertTrue(r1.json()['commentPosted'])
        self.assertEqual(len(h.lines(self.folder / 'fb-retries')), 1)
        gh_writes_after_r1 = h.read(self.folder / 'gh-writes')
        self.assertEqual(gh_writes_after_r1.count('issue comment 42 --body '), 1)

        r2 = h.ctl(body, self.jar, path=url)
        self.assertEqual(r2.status, 200, r2)
        self.assertTrue(r2.json()['ok'])
        self.assertTrue(r2.json()['idempotent'])
        self.assertFalse(r2.json()['commentPosted'])
        self.assertEqual(len(h.lines(self.folder / 'fb-retries')), 1)
        self.assertEqual(h.read(self.folder / 'gh-writes'), gh_writes_after_r1)

    def test_host_transport_errors_and_retrynotes_regex_parity(self):
        # Bug it catches: host.json/ssh/timeout errors returned wrong HTTP status, or stale-patch regex drifted from
        # conveyor/pylib/retrynotes.py error text.
        url = f'/api/cards/{CARD_42}/feedback'
        body = _payload()

        (self.folder / 'ssh-down').touch()
        self.assertEqual(h.ctl(body, self.jar, path=url).status, 502)
        (self.folder / 'ssh-down').unlink()

        with patch.object(h.ds, 'run_script', side_effect=subprocess.TimeoutExpired(['ssh'], 1)):
            self.assertEqual(h.ctl(body, self.jar, path=url).status, 504)
        with patch.object(h.ds, 'run_script', side_effect=OSError('no bash')):
            self.assertEqual(h.ctl(body, self.jar, path=url).status, 500)
        with patch.object(h.ds, 'conveyor_host', side_effect=ValueError('bad host.json')):
            self.assertEqual(h.post(url, body, self.jar).status, 503)

        # Verify parser matches exact error strings raised by conveyor/pylib/retrynotes.py.
        conveyor_dir = os.path.join(h.ROOT, 'conveyor')
        with patch.object(sys, 'path', [conveyor_dir, *sys.path]):
            from pylib import retrynotes as rn
        with self.assertRaises(ValueError) as changed:
            rn._check_patch_match(CARD_42, SHA_A, SHA_B, [{'kind': 'text', 'text': 'x'}])
        with self.assertRaises(ValueError) as missing:
            rn._check_patch_match(CARD_42, SHA_A, '', [{'kind': 'text', 'text': 'x'}])
        self.assertEqual(h.ds._stale_patch_of(f'conveyor: {changed.exception}\n'), (SHA_B, f'conveyor: {changed.exception}'))
        self.assertEqual(h.ds._stale_patch_of(f'conveyor: {missing.exception}\n'), ('', f'conveyor: {missing.exception}'))
        self.assertIsNone(h.ds._stale_patch_of('conveyor: unrelated refusal\n'))
        retrynotes_sh = Path(h.ROOT, 'conveyor', 'lib', 'retrynotes.sh').read_text(encoding='utf-8')
        self.assertIn(f'echo "{h.ds.IDEM_PREFIX}$c{h.ds.IDEM_SUFFIX}"', retrynotes_sh)


if __name__ == '__main__':
    unittest.main()
