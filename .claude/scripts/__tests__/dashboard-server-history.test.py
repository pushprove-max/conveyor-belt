# SPDX-License-Identifier: Apache-2.0
"""GET /history's patches (dashboard_server_history.py, run in dashboard_server.py's namespace, loaded here by
dashboard_handlers.py): what a patch carries, and that one patch of a pair of copies is made once."""
import json
import os
import re
import tempfile
import threading
import types
import unittest
from unittest import mock

import dashboard_handlers as dh


def copy(rows):
    """The body of a history copy whose Metrics panel lists rows."""
    return json.dumps({'updatedAt': '2026-12-09T00:00:00Z', 'panels': {'metrics': {'cards': rows}}}).encode()


def row(n, wait=0):
    return {'card': f'card-{n:03}', 'status': 'blocked' if n == 1 else 'landed', 'waitMaxSec': wait, 'note': 'x' * 40}


class Patch(unittest.TestCase):
    def test_a_change_at_both_ends_sends_only_the_changed_rows(self):
        # Bug it catches: the list patch was one head/tail splice, so a new first row (a card landed) and a changed last
        # row (the oldest blocked card waited longer) resent each unchanged row between them: the whole list.
        old = [row(n) for n in range(30, 0, -1)]
        new = [row(31)] + old[:-1] + [row(1, wait=60)]
        body = dh.ds.history_patch(copy(old), copy(new), 'T1')
        self.assertIsNotNone(body, 'a patch smaller than the whole copy is made')
        text = body.decode()
        sent = sorted(int(n) for n in re.findall(r'"card":"card-(\d+)"', text))
        self.assertEqual(sent, [1, 31], f'only the new row and the changed row are sent: {text}')
        got = dh.ds.history_apply(json.loads(copy(old))['panels'], json.loads(text)['patch'])
        self.assertEqual(json.dumps(got), json.dumps(json.loads(copy(new))['panels']), 'the patch gives the new copy')


class OneBuild(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix='history-test.')
        d = os.path.realpath(self.dir)
        self.addCleanup(os.rmdir, self.dir)
        self.addCleanup(dh.ds.HISTORY_SENT.pop, d, None)
        self.addCleanup(dh.ds.HISTORY_PATCHES.pop, d, None)

    def test_two_reads_of_one_pair_build_the_patch_once(self):
        # Bug it catches: history_reply let go of its lock before it built a patch, so two tabs that read with the same
        # saved tag at once both missed the kept patch and each parsed and dumped both whole copies.
        old, new = copy([row(n) for n in range(30, 0, -1)]), copy([row(31)] + [row(n) for n in range(30, 0, -1)])
        self.assertEqual(dh.ds.history_reply(self.dir, old, 'T1', None), old, 'the first copy is sent whole')
        real, builds, go, there = dh.ds.history_patch, [], threading.Event(), threading.Event()

        def build(*a):
            builds.append(a)
            if len(builds) == 1:
                first.set()
                go.wait(10)
            else:
                there.set()  # a second build: the fault
            return real(*a)

        class Waits(threading.Event):
            def wait(self, timeout=None):
                there.set()  # the second read waits for the first read's patch
                return super().wait(timeout)

        first, got = threading.Event(), []
        spy = types.SimpleNamespace(Event=Waits, Lock=threading.Lock)
        with mock.patch.object(dh.ds, 'history_patch', build), mock.patch.object(dh.ds, 'threading', spy):
            reads = [threading.Thread(target=lambda: got.append(dh.ds.history_reply(self.dir, new, 'T2', 'T1'))) for _ in range(2)]
            reads[0].start()
            self.assertTrue(first.wait(10), 'the first read builds the patch')
            reads[1].start()
            self.assertTrue(there.wait(10), 'the second read waits or builds')
            go.set()
            for t in reads:
                t.join(10)
        self.assertEqual([t.is_alive() for t in reads], [False, False], 'both reads end')
        self.assertEqual(len(builds), 1, 'the patch of the pair T1 -> T2 is built once')
        self.assertEqual(len(got), 2)
        self.assertEqual(got[0], got[1], 'both reads get the same reply')
        self.assertIn(b'"base":"T1"', got[0], 'the reply is the patch')


if __name__ == '__main__':
    unittest.main()
