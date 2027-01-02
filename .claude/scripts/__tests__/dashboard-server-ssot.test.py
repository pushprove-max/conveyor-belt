# SPDX-License-Identifier: Apache-2.0
"""SSOT snapshots and POST /control routing and authorization for code audits."""
import importlib
import json
import os
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, PW, F, act, calls, fresh_control


class SsotAuditControls(unittest.TestCase):
    """selfheals.ssot snapshot serialization and POST /control routing, validation, stop enforcement and auth."""
    RUN = '0123456789ab'
    PID = 'duplicate-helper:0123456789abcdef'

    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='ssot-test')[1]

    def ctl(self, body, jar=None, origin=dh.U):
        self.out = dh.post('/control', body, self.ct if jar is None else jar, origin=origin)
        return self.out.status

    def ran(self):
        return dh.read(os.path.join(F, 'conveyor-argv')).split('\0')[:-1]

    def test_ssot_snapshot_serialization_and_malformed_inputs(self):
        # Bug it catches (#3671): healssnap() omitted selfheals.ssot, crashed on missing/malformed ssot files, or
        # kept a dead-PID running ssot-audit as running instead of failed.
        conv = os.path.join(dh.ROOT, 'conveyor')
        if conv not in sys.path:
            sys.path.insert(0, conv)
        heals = importlib.import_module('pylib.snapshot.heals')
        acts_mod = importlib.import_module('pylib.snapshot.acts')
        fake_f = lambda st: types.SimpleNamespace(st=st, cards='', main=st, pack='', healsdefault=None, healsfixre=None, healsfixest=None, o={}, get=lambda _k: None, clock=lambda: 0.0)
        with tempfile.TemporaryDirectory() as st, mock.patch.object(heals, 'areamap', lambda _f: None), mock.patch.object(heals, 'healsmap', lambda _f: None):
            self.assertEqual(heals.healssnap(fake_f(st))['ssot'],
                         {'run': None, 'coverage': None, 'open': [], 'dismissed': [], 'filed': [],
                          'unjudged': [], 'watermarkHeld': False, 'expectedPairs': None, 'decidedPairs': None,
                          'filedCounts': {'Filed': 0, 'Landed': 0, 'Verified': 0, 'Still present': 0, 'Could not verify': 0}})
            cov = {'scannedFiles': 12, 'skipped': {'vendored': 3}, 'candidateGroupsTotal': 4, 'includedGroups': 2, 'truncated': True, 'truncationReason': 'max_groups'}
            store = {'version': 1, 'lastCoverage': cov, 'findings': [
                {'pairId': self.PID, 'status': 'Open', 'scanId': self.RUN, 'summary': 'dup'},
                {'pairId': 'diverged-contract:1111111111111111', 'status': 'Dismissed', 'dismissReason': 'ok'},
                {'pairId': 'wrapper-bypass:2222222222222222', 'status': 'Filed', 'filedIssue': 42},
                {'pairId': 'duplicate-helper:3333333333333333', 'status': 'Verified', 'verifiedSha': 'a' * 40, 'scanId': []},
                'bad-item', {'pairId': 7, 'status': 'Open'},
            ]}
            ta = os.path.join(st, 'testactions')
            dh.write(os.path.join(ta, 'ssot', 'findings.json'), json.dumps(store))
            done_rec = {'id': self.RUN, 'action': 'ssot-audit', 'state': 'done', 'start': '2026-12-17T10:00:00Z',
                        'end': '2026-12-17T10:01:00Z', 'commit': 'a' * 40, 'cards': [{'n': 2, 'pairId': self.PID, 'title': 'T'}], 'filed': {'1': '#42'}}
            dh.write(os.path.join(ta, f'{self.RUN}.json'), json.dumps(done_rec))
            dh.write(os.path.join(ta, 'ffffffffffff.json'), '{broken json')
            snap = heals.healssnap(fake_f(st))['ssot']
            self.assertEqual((snap['run']['id'], snap['run']['state'], snap['coverage'], len(snap['open']), snap['open'][0]['cardN'], len(snap['dismissed']), len(snap['filed'])),
                             (self.RUN, 'done', cov, 1, 2, 1, 2))
            # E3: a running second audit exposes run.coverage=None during pre-scan (not store.lastCoverage), then reads <id>.facts.
            live_id = 'cccccccccccc'
            dh.write(os.path.join(ta, f'{live_id}.json'), json.dumps({'id': live_id, 'action': 'ssot-audit', 'state': 'running', 'start': '2026-12-17T10:30:00Z', 'pid': os.getpid()}))
            pre = heals.healssnap(fake_f(st))['ssot']
            self.assertEqual((pre['run']['id'], pre['run']['coverage'], pre['coverage']), (live_id, None, None))  # The previous scan cannot supply the new denominator.
            cov2 = {'scannedFiles': 18, 'skipped': {}, 'candidateGroupsTotal': 4, 'includedGroups': 4, 'truncated': False, 'truncationReason': None}
            dh.write(os.path.join(ta, 'ssot', f'{live_id}.facts'), json.dumps(cov2))
            self.assertEqual(heals.healssnap(fake_f(st))['ssot']['run']['coverage'], cov2)
            os.remove(os.path.join(ta, f'{live_id}.json'))
            # Dead PID on a running audit normalizes to failed; malformed findings.json yields empty lists cleanly.
            dead = subprocess.Popen(['true'])
            dead.wait()
            dh.write(os.path.join(ta, 'bbbbbbbbbbbb.json'), json.dumps({'id': 'bbbbbbbbbbbb', 'action': 'ssot-audit', 'state': 'running', 'start': '2026-12-17T11:00:00Z', 'pid': dead.pid}))
            dh.write(os.path.join(ta, 'ssot', 'findings.json'), '{not-json')
            bad = heals.healssnap(fake_f(st))['ssot']
            self.assertEqual((bad['run']['id'], bad['run']['state'], bad['run']['reason'], bad['open'], bad['dismissed'], bad['filed']),
                             ('bbbbbbbbbbbb', 'failed', acts_mod.DEAD_RUN, [], [], []))

    def test_ssot_valid_control_routing(self):
        # Bug it catches (#3671, #3694, #3789): valid ssot-* actions or NUL-delimited ssot-file payloads (including
        # --batch, tab-indented edited body, priority, and held/queue flags) refused with 400 or misrouted.
        body_ml = "Line one with 'quotes'\n\tindented()\n## Done when\n- Consolidated"
        cases = (
            (act('ssot-audit'), ['testaction', 'ssot-audit']),
            # Brackets in a route directory must reach the host literally.
            (act('ssot-audit', '--area', 'app/[slug]'), ['testaction', 'ssot-audit', '--area', 'app/[slug]']),
            (act('ssot-audit', '--area', 'conveyor/lib', '--model', 'claude:claude-opus-5-5:high'),
             ['testaction', 'ssot-audit', '--area', 'conveyor/lib', '--model', 'claude:claude-opus-5-5:high']),
            (act('ssot-audit-stop', self.RUN), ['testaction', 'ssot-audit', 'stop', self.RUN]),
            (act('ssot-dismiss', self.PID, '--why', 'Intentional parallel'), ['ssot-audit', 'dismiss', self.PID, '--why', 'Intentional parallel']),
            (act('ssot-restore', self.PID), ['ssot-audit', 'restore', self.PID]),
            (act('ssot-restore', self.PID, '--legacy'), ['ssot-audit', 'restore', self.PID, '--legacy']),
            (act('ssot-file', self.RUN, '--cards', '1,2', '--prio', 'P1', '--held', '--edit', '1', 'Consolidate helpers', body_ml),
             ['ssot-audit', 'file', self.RUN, '--cards', '1,2', '--prio', 'P1', '--held', '--edit', '1', 'Consolidate helpers', body_ml]),
            (act('ssot-file', self.RUN, '--cards', '1,2', '--batch', '--held'),
             ['ssot-audit', 'file', self.RUN, '--cards', '1,2', '--batch', '--held']),
            (act('ssot-file', self.RUN, '--queue', '--prio', 'P3'), ['ssot-audit', 'file', self.RUN, '--queue', '--prio', 'P3']),
        )
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran(), calls().split(' ', 1)[0]), (200, want, f'CONVEYOR_MAIN={HM}'), self.out)

    def test_ssot_invalid_args_and_stop_bypass_refused(self):
        # Bug it catches (#3671, #3694): malformed ssot-* args, duplicate --batch, --batch on pattern-scan-file/suite-plan-file,
        # over-limit title/body, conflicting --held/--queue, bad --prio, or stop bypasses reaching host instead of returning 400.
        bad = [
            act('ssot-audit', '--area', '../etc'), act('ssot-audit', '--area', 'a', '--area', 'b'),
            act('ssot-audit', '--model', 'claude:opus'), act('ssot-audit', '--since', '30d'),
            act('ssot-audit', 'stop', self.RUN), act('ssot-audit-stop'), act('ssot-audit-stop', 'short'),
            act('ssot-audit-stop', 'ZZZZZZZZZZZZ'), act('ssot-audit-stop', self.RUN, 'extra'),
            act('testaction', 'ssot-audit'), act('testaction', 'ssot-audit', 'stop', self.RUN),
            act('ssot-dismiss', 'bad-id', '--why', 'ok'), act('ssot-dismiss', self.PID, '--why', ''),
            act('ssot-dismiss', self.PID, '--why', 'two\nlines'), act('ssot-dismiss', self.PID, '--why', 'x' * 301),
            act('ssot-dismiss', self.PID, '--reason', 'ok'), act('ssot-restore'), act('ssot-restore', 'bad:0123456789abcdef'),
            act('ssot-restore', self.PID, 'extra'), act('ssot-file'), act('ssot-file', 'not-hex'),
            act('ssot-file', self.RUN, '--held', '--queue'), act('ssot-file', self.RUN, '--held', '--held'),
            act('ssot-file', self.RUN, '--cards', '1,2', '--batch', '--batch'),
            act('pattern-scan-file', self.RUN, '--cards', '1,2', '--batch'), act('suite-plan-file', self.RUN, '--cards', '1,2', '--batch'),
            act('ssot-file', self.RUN, '--prio', 'P4'), act('ssot-file', self.RUN, '--prio', 'P1', '--prio', 'P2'),
            act('ssot-file', self.RUN, '--edit', '1', 't' * (dh.ds.TEST_ISSUE_TITLE + 1), 'body'),
            act('ssot-file', self.RUN, '--edit', '1', 'Title', 'b' * (dh.ds.TEST_ISSUE_BODY + 1)),
            act('ssot-file', self.RUN, '--edit', '1', 'Title', 'bad\x1bctrl'), act('ssot-unknown'),
        ]
        for b in bad:
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual((self.ctl(b), calls()), (400, ''), f'{b} -> {self.out!r}')

    def test_full_audit_wave_survives_both_request_limits(self):
        # The pattern scan and file-list limits both cut off valid edits for one full audit wave.
        with mock.patch.object(sys, 'path', [os.path.join(dh.ROOT, 'conveyor', 'tools'), *sys.path]):
            import ssotaudit
        edit = ('€' * dh.ds.TEST_ISSUE_TITLE, '€' * dh.ds.TEST_ISSUE_BODY)
        edits = [x for i in range(1, ssotaudit.MAX_GROUPS + 1) for x in ('--edit', str(i), *edit)]
        wave = act('ssot-file', self.RUN, *edits)
        self.assertLessEqual(len(json.dumps(wave, separators=(',', ':'), ensure_ascii=False).encode()), dh.ds.AUDIT_FILE_BODY)
        fresh_control()
        self.assertEqual(self.ctl(wave), 200, self.out)
        self.assertEqual(self.ran(), ['ssot-audit', 'file', self.RUN, *edits])
        fresh_control()
        self.assertEqual((self.ctl(act('ssot-file', self.RUN, *edits, '--edit', '41', *edit, '--edit', '42', *edit)), calls()), (413, ''))

    def test_ssot_auth_enforcement(self):
        # A missing admin check on even one audit operation lets a member change the host.
        self.assertIsNone(dh.cli_add('quinn', PW))
        member = dh.login(trust=True, label='ssot-member', user='quinn')[1]
        for family, pid in (('ssot', self.PID), ('fallback', 'swallowed-error:0123456789abcdef'), ('guard', 'guard-contradiction:0123456789abcdef')):
            cli = family + '-audit'
            for verb, args, command in (
                ('audit', [], ['testaction', cli]),
                ('audit-stop', [self.RUN], ['testaction', cli, 'stop']),
                ('dismiss', [pid, '--why', 'ok'], [cli, 'dismiss']),
                ('restore', [pid], [cli, 'restore']),
                ('file', [self.RUN], [cli, 'file']),
            ):
                action = f'{family}-{verb}'
                b = act(action, *args)
                with self.subTest(action=action):
                    fresh_control()
                    self.assertEqual((dh.post('/control', b, None).status, calls()), (401, ''))
                    self.assertEqual((self.ctl(b, member), calls()), (403, ''))
                    self.assertIn('only an admin', self.out.text)
                    if family != 'ssot':  # SSOT routing has its own cases above.
                        self.assertEqual(self.ctl(b), 200, self.out)
                        self.assertEqual(self.ran(), command + args)
                    if verb in ('audit', 'audit-stop', 'file'):
                        self.assertEqual(dh.ds.control_timeout(action), dh.ds.LOCK_WAIT + (600 if verb == 'file' else 60))
            fresh_control()
            self.assertEqual((self.ctl(act(family + '-unknown'), member), calls()), (400, ''))
            if family != 'ssot':
                self.assertEqual((self.ctl(act(family + '-restore', self.PID)), calls()), (400, ''))
        fresh_control()
        self.assertEqual((self.ctl(act('ssot-audit'), origin='https://evil.example'), calls()), (403, ''))

    def test_ssot_file_partial_failure_keeps_stdout(self):
        # Bug it catches (E2): on_host() dropped stdout on non-zero ssot-file exit, so partial-failure replies lost filed Card lines.
        stub = os.path.join(HM, 'conveyor', 'conveyor.sh')
        self.addCleanup(dh.control_setup)
        dh.write(stub, "#!/usr/bin/env bash\necho 'Card 2, wave 1: https://github.com/example/sample/issues/95'\n"
                       "echo 'conveyor: card 3 failed' >&2\necho 'conveyor: it and the cards after it were not filed' >&2\nexit 1\n", 0o755)
        fresh_control()
        self.assertEqual(self.ctl(act('ssot-file', self.RUN, '--cards', '2,3')), 409)
        self.assertEqual(self.out.text, 'Card 2, wave 1: https://github.com/example/sample/issues/95\nconveyor: card 3 failed\nconveyor: it and the cards after it were not filed')
        dh.write(stub, "#!/usr/bin/env bash\necho 'conveyor: first' >&2\necho 'conveyor: nothing filed' >&2\nexit 2\n", 0o755)
        fresh_control()
        self.assertEqual((self.ctl(act('ssot-file', self.RUN, '--cards', '2,3')), self.out.text), (409, 'conveyor: nothing filed'))

    def test_audit_preview_endpoint_and_preview_id_control(self):
        # GET /api/audit-preview requires admin, validates options, routes to testaction --preview, and logs no ruling.
        self.assertIsNone(dh.cli_add('alex', PW))
        member = dh.login(trust=True, label='preview-member', user='alex')[1]
        self.assertEqual(dh.get('/api/audit-preview?repo=sample&audit=concurrency', None).status, 401)
        self.assertEqual(dh.get('/api/audit-preview?repo=sample&audit=concurrency', member).status, 403)
        self.assertEqual(dh.get('/api/audit-preview?repo=sample&audit=unknown', self.ct).status, 400)
        self.assertEqual(dh.get('/api/audit-preview?repo=sample&audit=concurrency&bogus=1', self.ct).status, 400)
        self.assertEqual(dh.get('/api/audit-preview?repo=sample&audit=concurrency&area=../etc', self.ct).status, 400)
        stub = os.path.join(HM, 'conveyor', 'conveyor.sh')
        self.addCleanup(dh.control_setup)
        payload = json.dumps({'previewId': self.RUN, 'action': 'concurrency-audit', 'coverage': {'batchCount': 48}})
        dh.write(stub, f"#!/usr/bin/env bash\nprintf '%s\\n' \"$@\" > {os.path.join(HM, 'preview.args')}\nprintf '%s\\n' '{payload}'\n", 0o755)
        res = dh.get('/api/audit-preview?repo=sample&audit=concurrency&area=src&model=claude:claude-sonnet-4-6:medium', self.ct)
        self.assertEqual(res.status, 200, res.text)
        self.assertEqual(json.loads(res.text)['coverage']['batchCount'], 48)
        with open(os.path.join(HM, 'preview.args'), encoding='utf-8') as fh:
            self.assertEqual(fh.read().splitlines(), ['testaction', 'concurrency-audit', '--preview', '--area', 'src', '--model', 'claude:claude-sonnet-4-6:medium'])
        # POST /control accepts --preview-id <12-hex> and rejects invalid/duplicate/--preview flags.
        dh.control_setup()
        fresh_control()
        self.assertEqual(self.ctl(act('concurrency-audit', '--preview-id', self.RUN, '--area', 'src')), 200, self.out)
        self.assertEqual(self.ran(), ['testaction', 'concurrency-audit', '--preview-id', self.RUN, '--area', 'src'])
        for bad_args in (['--preview'], ['--preview-id', 'bad'], ['--preview-id', self.RUN, '--preview-id', self.RUN], ['--preview-id', self.RUN, '--continue', self.RUN]):
            fresh_control()
            self.assertEqual((self.ctl(act('concurrency-audit', *bad_args)), calls()), (400, ''), str(bad_args))


if __name__ == '__main__':
    unittest.main()
