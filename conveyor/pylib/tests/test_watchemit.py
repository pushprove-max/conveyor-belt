# SPDX-License-Identifier: Apache-2.0
"""watch.Stream (`conveyor.sh watch`): a loop line and a timed-out rebuild's lag line both carry loop.json's counts
(loopNow), and the reader lays the last one over the Board until the next poll; so the lines go out in the order of
their reads. Run by conveyor/unit/unit.sh when pylib/watch.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/watch.py
import json
import os
import shutil
import tempfile
import threading
import unittest
from unittest import mock

from pylib import watch


class Stop(BaseException):
    """Ends Stream.snapshots, which loops for ever, at its lag line."""


class LagOrder(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state, cards, main = (os.path.join(tmp.name, n) for n in ('state', 'cards', 'main'))
        for d in (self.state, cards, main):
            os.makedirs(d)
        send = mock.patch.object(watch.Out, 'send', self.send)
        send.start()
        self.addCleanup(send.stop)
        self.s = watch.Stream(self.state, cards, main)
        self.addCleanup(shutil.rmtree, self.s.github, True)
        self.s.kept_lag = self.kept_lag
        self.reached, self.lagged, self.sent, self.real = threading.Event(), threading.Event(), [], watch.read_loop
        self.snap = threading.Thread(target=self.snapshots, daemon=True)

    def loop_json(self, building):
        with open(os.path.join(self.state, 'loop.json'), 'w') as f:
            json.dump({'pid': os.getpid(), 'building': building, 'waiting': 0}, f)

    # ---- the snapshot thread, timed out with a kept snapshot: its lag line, which ends it ----
    def snapshots(self):
        try:
            self.s.snapshots()
        except Stop:
            pass

    def kept_lag(self):
        self.reached.set()  # the snapshot thread is about to take emit for its lag line
        return 5

    def send(self, kind, **kw):
        self.sent.append((kind, kw.get('loopNow')))
        if kind == 'snapshot':
            self.lagged.set()
            raise Stop

    def emit_free(self):
        """Whether another thread can take emit now: the probe only tells whether the lag line can go first."""
        free = []

        def probe():
            if self.s.emit.acquire(blocking=False):
                self.s.emit.release()
                free.append(True)
        p = threading.Thread(target=probe)
        p.start()
        p.join()
        return bool(free)

    def read(self, state):
        """check_loop's read of loop.json (building 1); then the card ends and the snapshot thread acts."""
        said = self.real(state)
        if not self.snap.is_alive() and not self.lagged.is_set():
            self.loop_json(0)  # the card ended
            self.snap.start()
            self.assertTrue(self.reached.wait(5), 'the snapshot thread never reached its lag line')
            if self.emit_free():  # emit is not held over the read: the lag line goes now
                self.assertTrue(self.lagged.wait(5), 'the lag line never went')
        return said

    def test_a_loop_line_read_before_a_timed_out_rebuild_s_lag_line_never_follows_it(self):
        # Bug caught (review): check_loop read loop.json (building 1) before it took emit; a card ended (building 0),
        # the snapshot thread's lag line sent 0, then check_loop sent its older 1, which the reader laid over the
        # Board until the next poll. The real snapshot thread acts between the read and the send: the last count
        # sent must be the newer 0. The case waits for the lag line only where emit lets it go first, never on a timer.
        s = self.s
        s.started, s.loop, s.loop_pid, s.pending = True, True, os.getpid(), 'refresh'  # the pid ps confirmed: no ps
        self.loop_json(1)

        def timeout(*_):
            raise watch.SnapshotTimeout(['snapshot'], 120)
        with mock.patch.object(watch, 'run_snapshot', timeout), mock.patch.object(watch, 'read_loop', self.read):
            s.check_loop(False)
            self.snap.join(5)
        self.assertFalse(self.snap.is_alive(), f'the snapshot thread did not end; lines {self.sent}')
        self.assertEqual(self.sent[-1][1], {'loop': True, 'building': 0, 'waitingCount': 0},
                         f'loop.json building 1, then 0 before the lag line: the lines were {self.sent}')


if __name__ == '__main__':
    unittest.main()
