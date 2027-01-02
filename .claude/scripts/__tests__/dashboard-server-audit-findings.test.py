# SPDX-License-Identifier: Apache-2.0
"""Board reads of stored Code Audit pages."""
import json
import os
import sys
import unittest
from unittest import mock
from urllib.parse import urlencode

import dashboard_handlers as dh
import dashboard_server_control as control

sys.path.insert(0, os.path.join(dh.ROOT, 'conveyor'))
from pylib.snapshot.heals import auditpart

sys.path.pop(0)


class Findings(unittest.TestCase):
    def test_ties_hidden_matches_and_cross_project_detail(self):
        dh.fresh()
        jar = dh.login(trust=True, label='board-test')[1]
        acts = os.path.join(dh.M, 'conveyor', 'state', 'testactions')
        path = os.path.join(acts, 'ssot', 'findings.json')
        counts = {'Open': 205, 'Filed': 105, 'Dismissed': 105}
        rows = []
        for status, count in counts.items():
            for _ in range(count):
                rows.append({'pairId': f'duplicate-helper:{len(rows):016x}', 'writtenAt': dh.ASKED, 'status': status,
                             'condition': 'Diverged', 'canonical': {'quote': 'a' * 1300}, 'card': {'body': 'b' * 3500}})
        hit = rows[204]
        hit['canonical']['quote'] += 'needle'
        hit['corroboration'] = {'mode': 'skeptic', 'verdict': 'disputed', 'by': 'review', 'note': 'check', 'counterQuote': 'c' * 1500}
        dh.write(path, json.dumps({'findings': rows}))
        snapshot = auditpart(acts, [], 'ssot')
        self.assertTrue(snapshot['findingsRev'])
        self.assertEqual([len(snapshot[k.lower()]) for k in counts], [200, 100, 100])
        self.assertNotIn('needle', json.dumps(snapshot))
        self.assertNotIn('b' * 3001, json.dumps(snapshot))

        def get(**params):
            q = {'repo': 'sample', 'audit': 'ssot', 'status': 'open'}
            q.update(params)
            return dh.get('/api/audit-findings?' + urlencode(q), jar)

        route = ('here', None, dh.ROOT, {'sample': dh.M, 'other': dh.T})
        with mock.patch.object(control, 'conveyor_host', return_value=route):
            self.assertEqual(dh.get('/api/audit-findings').status, 401)
            # A cached panel must not hide a published wave or return another scanner's action.
            for audit, action in [('ssot', 'ssot-audit'), ('patterns', 'pattern-scan')]:
                ident = 'abcdef123456'
                dh.write(os.path.join(acts, ident + '.json'), json.dumps({
                    'id': ident, 'action': action, 'state': 'running', 'batch': 2, 'activeWindow': 3}))
                result = get(status='progress', audit=audit, id=ident)
                self.assertEqual(result.status, 200, result.body[:300])
                run = result.json()['run']
                self.assertEqual(run['batch' if audit == 'ssot' else 'activeWindow'], 2 if audit == 'ssot' else 3)
                self.assertEqual(get(status='progress', audit='deadcode', id=ident).status, 409)
            # #4968 E4: status=progress returns all filed marks beyond the 200-entry snapshot cap.
            many_id = 'fedcba654321'
            many_filed = {str(i): f'c{i}' for i in range(1, 206)}
            many_rec = {'id': many_id, 'action': 'ssot-audit', 'state': 'done', 'filed': many_filed}
            dh.write(os.path.join(acts, many_id + '.json'), json.dumps(many_rec))
            capped = auditpart(acts, [many_rec], 'ssot')['run']
            self.assertEqual(len(capped['filed']), 200)
            self.assertEqual(capped['filedTotal'], 205)
            live_prog = get(status='progress', audit='ssot', id=many_id)
            self.assertEqual(live_prog.status, 200, live_prog.body[:300])
            live_run = live_prog.json()['run']
            self.assertEqual(len(live_run['filed']), 205)
            self.assertEqual(live_run['filed']['201'], 'c201')
            self.assertEqual(live_run['filed']['205'], 'c205')
            self.assertNotIn('filedTotal', live_run)
            for status, count in counts.items():
                seen = []
                for n in range(1, (count + 49) // 50 + 1):
                    response = get(page=n, status=status.lower())
                    self.assertEqual(response.status, 200, response.body[:300])
                    part = response.json()
                    self.assertEqual(part['revision'], snapshot['findingsRev'])
                    self.assertEqual(part['total'], count)
                    self.assertLessEqual(len(part['rows']), 50)
                    seen.extend(x['pairId'] for x in part['rows'])
                self.assertEqual(seen, [x['pairId'] for x in rows if x['status'] == status])
            args = {'page': 5, 'q': 'needle', 'condition': 'Diverged'}
            self.assertEqual(get(**args, disputed='hide').json()['total'], 0)
            found = get(**args).json()
            self.assertEqual((found['page'], found['total']), (1, 1))
            preview, = found['rows']
            self.assertTrue(preview['previewCut'])
            detail = {'id': hit['pairId'], 'version': preview['version']}
            self.assertEqual(get(**detail).json()['finding'], hit)
            dh.write(path.replace(dh.M, dh.T), json.dumps({'findings': [hit]}))
            self.assertEqual(get(**detail, repo='other').status, 409)
            for bad in [{'page': '0'}, {'page': '1.5'}, {'page': 1, 'audit': '../ssot'}, {'page': 1, 'status': 'all'},
                        {'page': 1, 'condition': 'Unknown'}, {'page': 1, 'resource': 'CPU'}, {'page': 1, 'path': path}, {'id': '../x', 'version': 'a' * 64}]:
                self.assertEqual(get(**bad).status, 400, bad)
            self.assertEqual(get(page=1, repo='missing').status, 404)
            dh.write(path, json.dumps({'findings': rows[:1]}))
            self.assertEqual(get(**detail).status, 409)
            self.assertEqual(get(page=5).json()['page'], 1)

        # Run the actual SSH payload with a host-only checkout and a minimal non-interactive PATH.
        run = control.run_script

        def remote(argv, timeout, stdin):
            self.assertEqual(argv[0], 'ssh')
            self.assertIn('p_path', argv[-1])
            return run(['bash', '-c', argv[-1].replace('/remote/project', dh.M)], timeout, stdin=stdin)

        with mock.patch.object(control, 'conveyor_host', return_value=('build', 'build', dh.ROOT, {'sample': '/remote/project'})), \
                mock.patch.object(control, 'run_script', remote), mock.patch.dict(os.environ, PATH='/usr/bin:/bin'):
            self.assertEqual(get(page=1).json()['rows'][0]['pairId'], rows[0]['pairId'])

    def test_filed_counts_across_pages_cap_and_verification_update(self):
        """Bug caught (#4957): snapshot and paginated API omitted full per-status counts in Filed & Landed,
        letting landed fixes look verified or letting counts drift across pages or empty rescans."""
        dh.fresh()
        jar = dh.login(trust=True, label='board-test')[1]
        acts = os.path.join(dh.M, 'conveyor', 'state', 'testactions')
        path = os.path.join(acts, 'deadcode', 'findings.json')
        landed_sha = '1' * 40
        verified_sha = '2' * 40
        rows = [
            {'pairId': f'unreferenced-symbol:{i:016x}', 'status': 'Landed', 'condition': 'Unreferenced',
             'landedSha': landed_sha, 'landedAt': dh.ASKED, 'site': {'quote': 'q' * 1200}}
            for i in range(66)
        ]
        dh.write(path, json.dumps({'findings': rows}))
        snap1 = auditpart(acts, [], 'deadcode')
        expected66 = {'Filed': 0, 'Landed': 66, 'Verified': 0, 'Still present': 0, 'Could not verify': 0}
        self.assertEqual(snap1['filedCounts'], expected66)
        self.assertTrue(snap1['findingsRev'])

        def get(**params):
            q = {'repo': 'sample', 'audit': 'deadcode', 'status': 'filed'}
            q.update(params)
            return dh.get('/api/audit-findings?' + urlencode(q), jar)

        route = ('here', None, dh.ROOT, {'sample': dh.M})
        with mock.patch.object(control, 'conveyor_host', return_value=route):
            p1 = get(page=1).json()
            p2 = get(page=2).json()
            self.assertEqual((len(p1['rows']), len(p2['rows'])), (50, 16))
            self.assertEqual(p1['filedCounts'], expected66)
            self.assertEqual(p2['filedCounts'], expected66)
            self.assertEqual(p1['revision'], snap1['findingsRev'])
            self.assertEqual(p2['revision'], snap1['findingsRev'])
            # An empty new scan record with no findings does not change verification counts.
            dh.write(os.path.join(acts, 'abcdef012345.json'), json.dumps({
                'id': 'abcdef012345', 'action': 'deadcode-audit', 'state': 'done', 'findings': []}))
            self.assertEqual(auditpart(acts, [{'id': 'abcdef012345', 'action': 'deadcode-audit', 'state': 'done'}],
                                       'deadcode')['filedCounts'], expected66)
            # Mixed statuses beyond the 100-row cap keep exact full counts, and a later verification update shows its revision/reason.
            extra_statuses = ['Filed'] * 10 + ['Landed'] * 10 + ['Verified'] * 10 + ['Still present'] * 5 + ['Could not verify'] * 4
            for idx, st in enumerate(extra_statuses):
                rows.append({'pairId': f'orphan-module:{idx:016x}', 'status': st, 'condition': 'Unreferenced',
                             'landedSha': landed_sha, 'landedAt': dh.ASKED})
            rows[0].update({'status': 'Verified', 'verifiedSha': verified_sha, 'verifiedAt': dh.ASKED,
                            'verifyReason': 'symbol is no longer detected'})
            dh.write(path, json.dumps({'findings': rows}))
            expected_mixed = {'Filed': 10, 'Landed': 75, 'Verified': 11, 'Still present': 5, 'Could not verify': 4}
            snap_mixed = auditpart(acts, [], 'deadcode')
            self.assertEqual((len(snap_mixed['filed']), snap_mixed['filedTotal']), (100, 105))
            self.assertEqual(snap_mixed['filedCounts'], expected_mixed)
            mp1 = get(page=1).json()
            mp3 = get(page=3).json()
            self.assertEqual(mp1['filedCounts'], expected_mixed)
            self.assertEqual(mp3['filedCounts'], expected_mixed)
            self.assertNotEqual(mp1['revision'], snap1['findingsRev'])
            detail = get(id=rows[0]['pairId'], version=next(r['version'] for r in mp1['rows'] + get(page=2).json()['rows'] + mp3['rows']
                                                            if r['pairId'] == rows[0]['pairId'])).json()['finding']
            self.assertEqual((detail['status'], detail['verifiedSha'], detail['verifyReason']),
                             ('Verified', verified_sha, 'symbol is no longer detected'))

    def test_open_priority_across_pages_filters_and_historical_order(self):
        """Bug caught (#4971): auditpage.py sorted open findings by recency before slicing pages, putting four
        newer P3 Exact copy findings ahead of an older P1 Diverged finding and burying urgent rows past page 1."""
        dh.fresh()
        jar = dh.login(trust=True, label='board-test')[1]
        acts = os.path.join(dh.M, 'conveyor', 'state', 'testactions')
        ssot_path = os.path.join(acts, 'ssot', 'findings.json')
        perf_path = os.path.join(acts, 'perf', 'findings.json')
        old_at = '2026-12-01T00:00:00Z'
        new_at = '2026-12-09T00:00:00Z'
        p1_id = 'diverged-contract:0000000000000001'
        p3_ids = [f'duplicate-helper:{i:016x}' for i in range(1, 5)]
        small = [
            {'pairId': pid, 'status': 'Open', 'condition': 'Exact copy', 'writtenAt': new_at,
             'canonical': {'quote': 'a' * 1300}}
            for pid in p3_ids
        ] + [
            {'pairId': p1_id, 'status': 'Open', 'condition': 'Diverged', 'writtenAt': old_at},
            # Historical rows keep chronological order: newer P3 stays ahead of older P1.
            {'pairId': 'duplicate-helper:00000000000000aa', 'status': 'Filed', 'condition': 'Exact copy', 'writtenAt': new_at},
            {'pairId': 'diverged-contract:00000000000000bb', 'status': 'Filed', 'condition': 'Diverged', 'writtenAt': old_at},
            {'pairId': 'duplicate-helper:00000000000000cc', 'status': 'Dismissed', 'condition': 'Exact copy', 'writtenAt': new_at},
            {'pairId': 'diverged-contract:00000000000000dd', 'status': 'Dismissed', 'condition': 'Diverged', 'writtenAt': old_at},
        ]
        dh.write(ssot_path, json.dumps({'findings': small}))
        snap = auditpart(acts, [], 'ssot')
        self.assertTrue(snap['findingsRev'])

        def get(**params):
            q = {'repo': 'sample', 'audit': 'ssot', 'status': 'open', 'page': 1}
            q.update(params)
            return dh.get('/api/audit-findings?' + urlencode(q), jar)

        route = ('here', None, dh.ROOT, {'sample': dh.M})
        with mock.patch.object(control, 'conveyor_host', return_value=route):
            p1 = get().json()
            self.assertEqual(p1['revision'], snap['findingsRev'])
            self.assertEqual([r['pairId'] for r in p1['rows']], [p1_id, *p3_ids])
            self.assertEqual([r['pairId'] for r in snap['open']], [p1_id, *p3_ids])
            filt = get(condition='Exact copy').json()
            self.assertEqual([r['pairId'] for r in filt['rows']], p3_ids)
            self.assertEqual([r['pairId'] for r in get(status='filed').json()['rows']],
                             ['duplicate-helper:00000000000000aa', 'diverged-contract:00000000000000bb'])
            self.assertEqual([r['pairId'] for r in get(status='dismissed').json()['rows']],
                             ['duplicate-helper:00000000000000cc', 'diverged-contract:00000000000000dd'])

            # >50 open rows: oldest P1 appears on page 1, and paging covers every ID once.
            big = [
                {'pairId': f'duplicate-helper:{i:016x}', 'status': 'Open', 'condition': 'Exact copy', 'writtenAt': new_at}
                for i in range(52)
            ] + [
                {'pairId': 'wrapper-bypass:0000000000000002', 'status': 'Open', 'condition': 'Bypass', 'writtenAt': old_at},
                {'pairId': 'wrapper-bypass:0000000000000001', 'status': 'Open', 'condition': 'Bypass', 'writtenAt': new_at},
                {'pairId': p1_id, 'status': 'Open', 'condition': 'Diverged', 'writtenAt': old_at,
                 'canonical': {'quote': 'a' * 1300}},
            ]
            dh.write(ssot_path, json.dumps({'findings': big}))
            big_snap = auditpart(acts, [], 'ssot')
            page1 = get(page=1).json()
            page2 = get(page=2).json()
            self.assertEqual(page1['revision'], big_snap['findingsRev'])
            self.assertEqual(page2['revision'], big_snap['findingsRev'])
            self.assertEqual([r['pairId'] for r in page1['rows'][:3]],
                             [p1_id, 'wrapper-bypass:0000000000000001', 'wrapper-bypass:0000000000000002'])
            seen = [r['pairId'] for r in page1['rows'] + page2['rows']]
            self.assertEqual(len(seen), 55)
            self.assertEqual(len(set(seen)), 55)
            self.assertEqual(set(seen), {r['pairId'] for r in big})

            # Perf: fresh hot promotes older Large input to P1; after expiry, paging rejects stale revision (409).
            hot_id = 'late-limit:0000000000000002'
            repeated_ids = [f'quadratic-lookup:{i:016x}' for i in range(1, 51)]
            perf_base = [
                {'pairId': pid, 'status': 'Open', 'condition': 'Repeated work', 'writtenAt': new_at}
                for pid in repeated_ids
            ]
            fresh_hot = {'pairId': hot_id, 'status': 'Open', 'condition': 'Large input', 'writtenAt': old_at,
                         'measured': {'state': 'hot', 'text': '500 ms CPU', 'freshUntil': '2099-01-01T00:00:00Z'}}
            dh.write(perf_path, json.dumps({'findings': [*perf_base, fresh_hot]}))
            perf_p1 = get(audit='perf', page=1).json()
            self.assertEqual(perf_p1['rows'][0]['pairId'], hot_id)
            self.assertEqual(len(perf_p1['rows']), 50)
            self.assertEqual(get(audit='perf', page=1, revision='bad').status, 400)
            # Simulate the profile expiring between page 1 and page 2 without sleeping.
            expired_hot = {**fresh_hot, 'measured': {**fresh_hot['measured'], 'freshUntil': '2020-01-01T00:00:00Z'}}
            dh.write(perf_path, json.dumps({'findings': [*perf_base, expired_hot]}))
            stale = get(audit='perf', page=2, revision=perf_p1['revision'])
            self.assertEqual(stale.status, 409)
            self.assertIn('Audit results changed', stale.text)
            reloaded_p1 = get(audit='perf', page=1).json()
            reloaded_p2 = get(audit='perf', page=2, revision=reloaded_p1['revision']).json()
            self.assertEqual([r['pairId'] for r in reloaded_p1['rows']], repeated_ids)
            self.assertEqual([r['pairId'] for r in reloaded_p2['rows']], [hot_id])


if __name__ == '__main__':
    unittest.main()
