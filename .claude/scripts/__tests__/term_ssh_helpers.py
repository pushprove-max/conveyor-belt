# SPDX-License-Identifier: Apache-2.0
"""Concurrent terminal state requests against the SSH fixture."""
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds


def assert_shared_poll(case, path, jar, log, hook):
    gate = threading.Barrier(3)

    def poll():
        gate.wait(timeout=5)
        return dh.get(path, jar).json()

    communicate = subprocess.Popen.communicate

    def stall(proc, input=None, timeout=None):
        if proc.args[0] != 'ssh':
            return communicate(proc, input, timeout)
        case.assertIn(b'capture-pane -p -J -t =busy:\n', input)
        case.assertLessEqual(time.monotonic() + timeout, start + 2.1)
        # Leave stdin open so the actual SSH child waits for source-file until the shared deadline.
        proc.wait(timeout=timeout)

    before = len(dh.lines(log))
    with mock.patch.object(ds, 'term_foreman_status_fields') as foreman, ThreadPoolExecutor(3) as pool, \
            mock.patch.object(subprocess.Popen, 'communicate', stall), \
            mock.patch.object(subprocess, 'Popen', wraps=subprocess.Popen) as launches:
        start = time.monotonic()
        replies = [pool.submit(poll) for _ in range(3)]
        for reply in replies:
            case.assertEqual(reply.result(), {'mode': 'local', 'unlocked': True, 'doneSec': 60, 'sessions': [hook]})
        case.assertLess(time.monotonic() - start, 2.25)
        foreman.assert_not_called()
        case.assertEqual(sum(ds.TERM_SERVICE_SCRIPT in c.args[0] for c in launches.call_args_list), 1)
        case.assertEqual(len(dh.lines(log)) - before, 1)
