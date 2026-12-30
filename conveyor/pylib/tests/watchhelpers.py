# SPDX-License-Identifier: Apache-2.0
"""Isolated feed state and snapshots for the watch tests."""
import importlib
import os
import shutil
import tempfile
import unittest
from unittest import mock

from pylib import watch

ENV = 'CONVEYOR_WATCH_REFRESH'


def load(value):
    """watch imported again with CONVEYOR_WATCH_REFRESH=<value> (None: unset); the env is put back as it was."""
    old = os.environ.pop(ENV, None)
    try:
        if value is not None:
            os.environ[ENV] = value
        return importlib.reload(watch)
    finally:
        os.environ.pop(ENV, None)
        if old is not None:
            os.environ[ENV] = old


def snap(at, age, *cards):
    """A snapshot as `conveyor.sh snapshot` prints it, its belt each (card, step, landed)."""
    return {'snapshotAt': at, 'snapshotAge': age, 'health': {'models': {}},
            'belt': [{'card': c, 'step': step, 'landed': landed, 'done': {}} for c, step, landed in cards]}


class Base(unittest.TestCase):
    def setUp(self):
        load(None)
        self.addCleanup(importlib.reload, watch)  # the module as the env has it, for the next test
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state, self.cards, self.main = (os.path.join(tmp.name, n) for n in ('state', 'cards', 'main'))
        for d in (self.state, self.cards, self.main):
            os.makedirs(d)
        cache = mock.patch.dict(os.environ, XDG_CACHE_HOME=self.main, XDG_DATA_HOME=self.main)
        cache.start()
        self.addCleanup(cache.stop)
        send = mock.patch.object(watch.Out, 'send')
        self.send = send.start()
        self.addCleanup(send.stop)

    def stream(self):
        s = watch.Stream(self.state, self.cards, self.main)
        self.addCleanup(shutil.rmtree, s.github, True)
        return s

    def lines(self):
        """The snapshot lines sent: (why, the card steps of its belt)."""
        return [(c.kwargs['why'], [b['step'] for b in c.kwargs['snap']['belt']])
                for c in self.send.call_args_list if c.args == ('snapshot',)]
