# SPDX-License-Identifier: Apache-2.0
"""GET /tuning (the Health panel's Machine tuning, dashboard_server_handler.py tuning()) through dashboard_server.py's
handler in this process (dashboard_handlers.py), with its scan (dash_read()) stood in for: a plain ask shares the
copy the server keeps, and Check again (fresh=1) scans the machine again."""
import json
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh


class Tuning(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.jar = dh.login(trust=True, label='tuning-test')[1]
        dh.ds.drop_reads()
        self.addCleanup(dh.ds.drop_reads)

    def test_check_again_scans_the_machine_afresh(self):
        # Bug it catches: Check again (fresh=1) got the kept copy, a reading from before the owner changed a setting on
        # the machine, for up to TUNING_KEEP seconds. A plain ask after it shares the new scan; fresh=0 is refused.
        reads = []

        def read(_h, args, *_a, **_k):
            reads.append(args)
            return 200, json.dumps({'command': 'conveyor.sh tuning --json', 'items': [], 'fine': [], 'n': len(reads)}).encode()
        with mock.patch.object(dh.ds.Handler, 'dash_read', read):
            got = [dh.get(p, self.jar).json()['n'] for p in ('/tuning', '/tuning?fresh=1', '/tuning', '/tuning?target=local&fresh=1')]
            bad = dh.get('/tuning?fresh=0', self.jar).status
        self.assertEqual((got, reads, bad), ([1, 2, 2, 3], [['--tuning'], ['--tuning'], ['--tuning', '--local']], 400),
                         'GET /tuning, ?fresh=1, a plain ask, ?target=local&fresh=1, then ?fresh=0: replies, scans run, status')

    def test_check_again_keeps_unrelated_perf_and_other_target_caches(self):
        # Bug it catches (self-heals hed7f16459d1d): GET /tuning?fresh=1 called drop_reads() with no key, clearing
        # fresh /perf and other-target /tuning copies so the next Live Performance poll ran a slow scan again.
        reads = []

        def read(_h, args, *_a, **_k):
            reads.append(list(args))
            return 200, json.dumps({'n': len(reads), 'args': args}).encode()
        with mock.patch.object(dh.ds.Handler, 'dash_read', read):
            p1 = dh.get('/perf?range=5m', self.jar).json()['n']
            l1 = dh.get('/tuning?target=local', self.jar).json()['n']
            h1 = dh.get('/tuning', self.jar).json()['n']
            h2 = dh.get('/tuning?fresh=1', self.jar).json()['n']
            p2 = dh.get('/perf?range=5m', self.jar).json()['n']
            l2 = dh.get('/tuning?target=local', self.jar).json()['n']
        self.assertEqual((p1, p2, l1, l2, h1, h2, reads),
                         (1, 1, 2, 2, 3, 4, [['--perf', '--range', '5m'], ['--tuning', '--local'], ['--tuning'], ['--tuning']]),
                         'Check again on host tuning must rescan only host tuning, keeping /perf and local tuning cached')

    def test_check_again_invalidates_inflight_tuning_without_dropping_inflight_perf(self):
        # Bug it catches (self-heals hed7f16459d1d): per-key drop_reads must still stop an in-flight scan of the same
        # tuning target from caching stale results, while letting a concurrent /perf read keep its result.
        perf_in, perf_go = threading.Event(), threading.Event()
        tun_in, tun_go = threading.Event(), threading.Event()
        perf_n, tun_n = [0], [0]

        def perf_fetch():
            perf_n[0] += 1
            if perf_n[0] == 1:
                perf_in.set()
                perf_go.wait(5)
            return 200, json.dumps({'n': perf_n[0]}).encode()

        def tun_fetch():
            tun_n[0] += 1
            if tun_n[0] == 1:
                tun_in.set()
                tun_go.wait(5)
            return 200, json.dumps({'n': tun_n[0]}).encode()

        tp = threading.Thread(target=dh.ds.kept_read, args=(('perf', '5m', 'host'), None, dh.ds.PERF_LIVE_KEEP, perf_fetch))
        tt = threading.Thread(target=dh.ds.kept_read, args=(('tuning', 'host'), None, dh.ds.TUNING_KEEP, tun_fetch))
        tp.start()
        tt.start()
        try:
            self.assertTrue(perf_in.wait(5) and tun_in.wait(5), 'in-flight perf and tuning scans started')
            dh.ds.drop_reads(('tuning', 'host'))
        finally:
            perf_go.set()
            tun_go.set()
            tp.join(5)
            tt.join(5)
        got_p = dh.ds.kept_read(('perf', '5m', 'host'), None, dh.ds.PERF_LIVE_KEEP, perf_fetch)
        got_t = dh.ds.kept_read(('tuning', 'host'), None, dh.ds.TUNING_KEEP, tun_fetch)
        self.assertEqual((json.loads(got_p[1])['n'], perf_n[0]), (1, 1),
                         'drop_reads(tuning) must not prevent an in-flight /perf scan from caching its result')
        self.assertEqual((json.loads(got_t[1])['n'], tun_n[0]), (2, 2),
                         'drop_reads(tuning) must still stop an in-flight host tuning scan from caching stale results')


if __name__ == '__main__':
    unittest.main()
