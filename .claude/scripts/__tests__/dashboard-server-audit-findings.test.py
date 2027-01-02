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


if __name__ == '__main__':
    unittest.main()
