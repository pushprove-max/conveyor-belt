# SPDX-License-Identifier: Apache-2.0
"""dashboard_stream.py writes stream.json only for a line that changes something; every line replaces the small
stream-alive.json. Bug (issue 2672): every line, beats included, rewrote all of stream.json (16.5 MB), about 24
times a minute on an empty belt, which drained the battery of the machine that runs the Board."""
import importlib.util
import json
import os
import tempfile
import unittest
from unittest import mock

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'dashboard_stream.py')
spec = importlib.util.spec_from_file_location('dashboard_stream', SCRIPT)
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)

START = 1800000000.0  # 2027-01-15T08:00:00Z
SNAP = {'type': 'snapshot', 'snap': {'belt': [{'card': 'c1'}]}}
BEAT = {'type': 'beat'}
LIVE = {'type': 'live', 'cards': {'c1': {'tokens': 5, 'usd': 0.1, 'live': {'action': 'Bash: npm test'}}}}


class Clock:
    """The feed's time module: time() is what the test sets."""
    def __init__(self):
        self.t = START

    def time(self):
        return self.t

    def monotonic(self):
        return self.t


class Alive(unittest.TestCase):
    def setUp(self):
        out = tempfile.TemporaryDirectory()
        self.addCleanup(out.cleanup)
        self.out, self.clock = out.name, Clock()
        patch = mock.patch.object(ds, 'time', self.clock)
        patch.start()
        self.addCleanup(patch.stop)

    def feed(self, recs, host='buildhost'):
        return ds.Feed(self.out, '/nowhere/dashboard.sh', self.out, host, '/h', recs, None)

    def path(self, name):
        return os.path.join(self.out, name)

    def alive(self):
        with open(self.path('stream-alive.json'), 'rb') as f:
            raw = f.read()
        self.assertLess(len(raw), 200, f'the alive file is not under 200 bytes: {raw!r}')
        return json.loads(raw)

    def stat(self, name):
        with open(self.path(name), 'rb') as f:
            return f.read(), os.stat(self.path(name)).st_mtime_ns

    def take(self, f, rec, ev, at):
        self.clock.t = START + at
        f.take(rec, ev)

    def test_a_beat_replaces_only_the_alive_file_and_a_content_line_both(self):
        f = self.feed([('r', '/h')])
        rec = f.recs[0]
        self.take(f, rec, SNAP, 0)
        self.assertEqual(self.alive(), {'heardAt': ds.iso(START), 'host': 'buildhost'})
        # Dated an hour back, so a rewrite in the same clock tick still moves the time.
        os.utime(self.path('stream.json'), ns=(int((START - 3600) * 1e9),) * 2)
        before = self.stat('stream.json')
        for at, ev in ((10, BEAT), (20, {'type': 'clock', 'now': START}), (30, BEAT)):
            self.take(f, rec, ev, at)
            # Bug caught: the beat rewrote stream.json (16.5 MB) only to move its heardAt.
            self.assertEqual(self.stat('stream.json'), before, f"a {ev['type']} line rewrote stream.json")
            self.assertEqual(self.alive()['heardAt'], ds.iso(START + at), f"a {ev['type']} line did not replace stream-alive.json")
        self.take(f, rec, LIVE, 40)
        body, mtime = self.stat('stream.json')
        self.assertNotEqual(mtime, before[1], 'a content line did not replace stream.json')
        self.assertEqual(json.loads(body)['records'][0]['snap']['belt'][0]['live'], {'action': 'Bash: npm test'}, 'stream.json lacks the content line')
        self.assertEqual(self.alive()['heardAt'], ds.iso(START + 40), 'a content line did not replace stream-alive.json')
        # A tick writes only the alive file too (the ticker's write).
        os.utime(self.path('stream.json'), ns=(int((START - 3600) * 1e9),) * 2)
        before = self.stat('stream.json')
        f.write(whole=False)
        self.assertEqual(self.stat('stream.json'), before, 'a tick rewrote stream.json')

    def test_a_stream_that_goes_down_replaces_stream_json(self):
        # Bug it guards: a stream that went down only in the alive file left the page saying Live.
        f = self.feed([('r', '/h')])
        rec = f.recs[0]
        self.take(f, rec, SNAP, 0)
        f.down(rec, 'buildhost: no line in 30 s', False)
        with open(self.path('stream.json')) as fh:
            self.assertFalse(json.load(fh)['stream']['live'], 'stream.json still says live after the stream went down')

    def test_two_records_give_the_oldest_heard_and_none_until_each_is_heard(self):
        # Bug it guards: the alive file named the newest line of any record, so a record whose host went quiet was
        # still taken for live while the other's beats came.
        f = self.feed([('r', '/h'), ('s', '/s')])
        r, s = f.recs
        self.take(f, r, BEAT, 0)
        self.assertEqual(self.alive(), {'heardAt': None, 'host': 'buildhost'}, 'a record never heard from has no time')
        self.take(f, s, BEAT, 5)
        self.take(f, s, BEAT, 15)
        self.assertEqual(self.alive()['heardAt'], ds.iso(START), 'not the oldest of the records\' last lines')

    def test_a_long_or_missing_host_keeps_the_file_under_200_bytes(self):
        # Bug it guards: a long host name, or one in other scripts, grew the alive file past the 200 bytes it is held to.
        for host, want in (('h' * 500, 'h' * 125), ('\U0001F600' * 60, '\U0001F600' * 7), (None, None)):
            f = self.feed([('r', '/h')], host)
            self.take(f, f.recs[0], BEAT, 0)
            self.assertEqual(self.alive()['host'], want, f'host {host!r}')

    # idle.json (issue 2673): the Board's cycle runs every 600 s while it says idle, so it must say so only after
    # IDLE_AFTER s of a live stream with no content line, and stop at the next one.
    def idle(self):
        with open(self.path('idle.json')) as fh:
            return json.load(fh)

    def test_idle_after_300_s_with_no_content_line_and_cleared_by_the_next(self):
        # Bugs caught: no idle flag, so the Board polls every 60 s on an empty belt; a beat taken for content, so the
        # flag is never set; a flag a content line on another record does not clear, so a card change waits 600 s.
        f = self.feed([('r', '/h'), ('s', '/s')])
        r, s = f.recs
        self.take(f, r, SNAP, 0)
        self.take(f, s, SNAP, 0)
        self.take(f, r, BEAT, 299)
        self.assertEqual(self.idle(), {'idle': False, 'since': ds.iso(START)}, 'idle before 300 s with no content line')
        self.clock.t = START + 300
        f.write(whole=False)  # the ticker's write
        self.assertEqual(self.idle(), {'idle': True, 'since': ds.iso(START + 300)}, 'not idle after 300 s with no content line')
        self.take(f, s, BEAT, 310)
        self.assertTrue(self.idle()['idle'], 'a beat cleared idle')
        self.take(f, s, LIVE, 320)
        self.assertEqual(self.idle(), {'idle': False, 'since': ds.iso(START + 320)}, 'the next content line did not clear idle')

    def test_a_stream_that_is_not_live_is_never_idle(self):
        # Bug caught: a stream down for 300 s set idle, and the Board waited 600 s while no card change could reach it.
        f = self.feed([('r', '/h')])
        rec = f.recs[0]
        self.take(f, rec, SNAP, 0)
        self.clock.t = START + 1
        f.down(rec, 'buildhost: no line in 30 s', False)
        self.clock.t = START + 400
        f.write(whole=False)
        self.assertFalse(self.idle()['idle'], 'a stream that is down set idle')


if __name__ == '__main__':
    unittest.main()
