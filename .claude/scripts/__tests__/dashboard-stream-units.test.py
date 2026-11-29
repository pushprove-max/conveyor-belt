# SPDX-License-Identifier: Apache-2.0
"""dashboard_stream.py writes units-feed.json, the feed /units reads: stream.json with each snapshot cut to what /units
draws. Bug (issue 1287): /units read stream.json whole, so the Tests page's history (tests, testActions) in each
snapshot grew the file past the 4 MiB cap /units reads under, and the pane showed no board."""
import importlib.util
import json
import os
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'dashboard_stream.py')
spec = importlib.util.spec_from_file_location('dashboard_stream', SCRIPT)
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)

CAP = 4 * 1024 * 1024  # hooks/units.tsx MAX_DATA
DRAWN = {'health': {'state': 'ok'}, 'needsYou': {'waiting': [], 'blocked': []}, 'belt': [{'issue': 1}], 'landed': [], 'landedCount': 0,
         'queue': {'next': [], 'held': {}}, 'cost': {'today': 1}, 'awaitingDeploy': [], 'suites': [], 'snapshotAt': 't',
         # Bug: the feed dropped recordsNow, so /units counted the kept belt's rows against the cap, not loop.json's
         # count now. Of recordsNow the feed keeps building and waitingCount alone: /units reads no more of it (SNAP's
         # lists). Bug (issue 1679): the feed dropped waitingCount, so /units gave the old snapshot's waiting count.
         'recordsNow': {'building': 1, 'waitingCount': 3},
         # Bug (#1651): the feed had no test map, so /units asked the host for it on every fetch, over ssh on a build
         # machine. Of the map the feed keeps its state (mapstate()), not the Tests page's notMapped list.
         'testMap': {'state': 'running', 'done': 3, 'of': 8, 'started': 1700000000},
         # Bug (issue 1923): the feed dropped testSkip, so /units drew the Test column of a project that skips the step.
         'testSkip': True}
SNAP = dict(DRAWN, testMap=dict(DRAWN['testMap'], tool='c8', notMapped=[{'file': f'n{i}', 'why': 'z' * 200} for i in range(50)]), recordsNow={'building': 1, 'waitingCount': 3, 'running': 2, 'landed': 1, 'blocked': [{'card': 'c1'}], 'waiting': [], 'started': [{'card': 'c2'}]},
            tests=[{'file': f'f{i}', 'log': 'x' * 1000} for i in range(4200)], testActions=[{'a': 'y' * 1000}] * 300,
            declined=[{'id': 'a', 'by': 'judge', 'time': 't1', 'why': 'long'}, {'id': 'b', 'by': 'owner', 'time': 't2'}], declinedRest=[],
            open={'umbrellas': [{'issue': 2}], 'held': [], 'issues': list(range(500))})


def read(out, name):
    with open(os.path.join(out, name)) as f:
        return os.path.getsize(f.name), json.load(f)


class UnitsFeed(unittest.TestCase):
    def test_a_snapshot_with_a_4_mb_tests_part_gives_a_feed_under_the_cap_with_what_the_pane_draws(self):
        with tempfile.TemporaryDirectory() as out:
            feed = ds.Feed(out, '/nonexistent/dashboard.sh', out, 'h', '/h', [('r', '/m')], 'h')
            feed._write({'host': 'h', 'records': [{'repo': 'r', 'snap': SNAP, 'readAt': 'now'}], 'stream': {'live': True}})
            whole_size, whole = read(out, 'stream.json')
            size, units = read(out, 'units-feed.json')
            self.assertGreater(whole_size, CAP, 'the fixture is not over the cap, so it proves nothing')
            self.assertEqual(whole['records'][0]['snap']['tests'], SNAP['tests'], 'the Board lost its tests part')
            self.assertLess(size, CAP, 'the units feed is over the cap /units reads under')
            self.assertEqual(units['records'][0], {'repo': 'r', 'readAt': 'now', 'snap': dict(
                DRAWN, declined=[{'id': 'a', 'by': 'judge', 'time': 't1'}], declinedRest=[], open={'umbrellas': [{'issue': 2}], 'held': []})},
                'the units feed record is not the drawn parts alone')
            self.assertEqual(units['stream'], {'live': True}, 'the units feed lost the stream state')

    def test_a_feed_with_no_record_is_written_as_it_is(self):
        # changed() writes records [] and a record not read yet is null: units_doc must pass both through.
        with tempfile.TemporaryDirectory() as out:
            feed = ds.Feed(out, '/nonexistent/dashboard.sh', out, 'h', '/h', [('r', '/m')], 'h')
            for records in ([], None):
                feed._write({'host': 'h', 'records': records, 'stream': {'live': False}})
                self.assertEqual(read(out, 'units-feed.json')[1]['records'], records, f'records {records!r} changed in the units feed')

    def test_the_feed_keeps_the_three_parts_of_metrics_the_metrics_lines_draw_and_drops_the_rest(self):
        # Bug (#1774): the feed dropped metrics, so /units drew no METRICS lines from the Board's feed; kept whole, its
        # costly cards, step times, per-model totals and the 168-hour grid would grow the feed for nothing /units draws.
        win = {'runningHours': 2, 'costly': [{'card': 'c1'}], 'stepSec': {'build': {'p50': 1}}, 'cardUsdLimit': 5,
               'totals': {'cycleSec': {'p50': 60}, 'perLanded': {'byModel': [1]}}, 'buckets': [{'runningHours': 0}],
               'prev': {'cardsPerHour': 1, 'totals': {'blockRate': 0.1, 'perLanded': {'byModel': [2]}}}}
        cut = {'runningHours': 2, 'cardUsdLimit': 5, 'totals': {'cycleSec': {'p50': 60}}, 'buckets': [{'runningHours': 0}],
               'prev': {'cardsPerHour': 1, 'totals': {'blockRate': 0.1}}}
        metrics = {'today': {'cards': 1}, 'week': {'cards': 9}, 'slots': [1], 'projection': {'queueEmptyHours': 3},
                   'rates': {'h24': win, 'd7': dict(win, hours=168), 'heat': [{'day': 'd', 'hour': 0}]}}
        got = ds.units_snap(dict(DRAWN, metrics=metrics))['metrics']
        self.assertEqual(got, {'projection': {'queueEmptyHours': 3}, 'rates': {'h24': cut, 'd7': dict(cut, hours=168)}},
                         f'metrics {metrics!r} was not cut to rates.h24, rates.d7 and projection')
        # Odd data: an engine with no rates, rates or a window of another shape, or metrics that is not an object.
        for m, want in (({'week': {}}, {}), ({'rates': [1], 'projection': None}, {'projection': None}),
                        ({'rates': {'h24': 3}}, {'rates': {'h24': 3}}), ({'rates': {}}, {'rates': {}})):
            self.assertEqual(ds.units_snap(dict(DRAWN, metrics=m))['metrics'], want, f'metrics {m!r} was cut wrong')
        self.assertNotIn('metrics', ds.units_snap(dict(DRAWN, metrics=[1])), 'metrics [1] was kept')


class FeedMachine(unittest.TestCase):
    """Bug (issue 1667): the feed named its host alone, so /units could not tell a build machine reached at another ssh
    target under the same host name, and took that machine's test map for the session's project at the same path."""

    def test_the_feed_names_the_ssh_target_its_snapshots_come_from_and_none_on_one_machine(self):
        with tempfile.TemporaryDirectory() as out:
            for target in ('owner@oven', None):
                d = ds.Feed(out, '/nonexistent/dashboard.sh', out, 'lab', '/h', [('r', '/m')], target).doc()
                self.assertEqual([d['host'], d['ssh'], d['local']], ['lab', target, target is None], f'a feed with ssh target {target!r} gave {d!r}')


class LiveGap(unittest.TestCase):
    """Bug (#1585 review): a live line laid a running step's dollars over a belt card but not its known dollars and its
    gap, so /units showed the snapshot's "$0.00 + 1 step not priced" for the whole of a priced fix after such a step."""

    def test_a_live_line_gives_the_card_its_known_dollars_and_gap(self):
        snap = {'belt': [{'card': 'c1', 'usd': None, 'usdKnown': 0, 'notPriced': 1, 'estimate': False}]}
        over = {'c1': {'tokens': {'claude': 1000000, 'codex': 0}, 'usd': None, 'usdKnown': 2, 'notPriced': 1, 'reading': True, 'atEnd': False, 'live': {}}}
        b = ds.Feed.merged({'snap': snap, 'overlay': over})['belt'][0]
        self.assertEqual([b['usd'], b['usdKnown'], b['notPriced']], [None, 2, 1], f'the live line {over!r} over the belt {snap!r} gave {b!r}')


class ReadAt(unittest.TestCase):
    """Bug (R14): a snapshot's readAt was the line's arrival less its took, so a line that came late over ssh was dated
    after the start of the snapshot it holds, and a release reply between the two read as older than that snapshot."""
    T = 1700000000  # a whole second: snapshotAt has no fraction

    def take(self, snap, took, arrives):
        with tempfile.TemporaryDirectory() as out:
            feed = ds.Feed(out, '/nonexistent/dashboard.sh', out, 'h', '/h', [('r', '/m')], 'h')
            real = ds.time.time
            ds.time.time = lambda: arrives
            try:
                feed.take(feed.recs[0], {'type': 'snapshot', 'snap': snap, 'took': took})
            finally:
                ds.time.time = real
            return feed.recs[0]['readAt']

    def test_a_snapshot_is_dated_by_its_own_snapshotAt_whatever_the_line_s_delay(self):
        at = ds.iso(self.T)
        self.assertEqual(self.take({'snapshotAt': at}, 0.15, self.T + 0.25), self.T, 'a line 250 ms late was dated after its snapshotAt')

    def test_a_snapshot_with_no_usable_snapshotAt_is_dated_by_arrival_less_took(self):
        for snap in ({}, {'snapshotAt': 'x'}, {'snapshotAt': ds.iso(self.T + 60)}):
            self.assertAlmostEqual(self.take(snap, 0.15, self.T + 0.25), self.T + 0.10, msg=f'snap {snap!r} was not dated by took')


SNAP_LINE = {'type': 'snapshot', 'snap': {'snapshotAt': 'x'}, 'took': 0}  # a line of the host's stream (watch.py)
ERR_LINE = {'type': 'error', 'error': 'the snapshot failed: x'}


class Rebuilding(unittest.TestCase):
    """Issue 1933: watch.py sends a snapshot that timed out as a snapshot line with lag and no snap. Bug it catches: the
    timeout was an error line, so the feed went not live and /units said "the live stream is down" of a feed that was
    up. Now the record stays live, and stream.json and units-feed.json list it in stream.rebuilding with its lag,
    counted on to each write."""
    T = 1700000000

    def run_lines(self, lines, recs=(('r', '/m'),), at=None):
        """The two files after the lines, each {'type', ...} given to its record by index, at time T + 10 (or at)."""
        with tempfile.TemporaryDirectory() as out:
            feed = ds.Feed(out, '/nonexistent/dashboard.sh', out, 'h', '/h', list(recs), 'h')
            real = ds.time.time
            ds.time.time = lambda: self.T
            try:
                for i, ev in lines:
                    feed.take(feed.recs[i], ev)
                ds.time.time = lambda: at or self.T + 10
                feed.write()
            finally:
                ds.time.time = real
            docs = []
            for name in ('stream.json', 'units-feed.json'):
                with open(os.path.join(out, name)) as f:
                    docs.append(json.load(f))
            return docs

    def test_a_timed_out_snapshot_keeps_the_record_live_with_its_lag_in_both_files(self):
        lines = [(0, SNAP_LINE), (0, ERR_LINE), (0, {'type': 'snapshot', 'why': 'record', 'lag': 300})]
        for doc in self.run_lines(lines):
            s = doc['stream']
            self.assertTrue(s['live'], f'after the lines {lines}, the stream was not live: {s}')
            self.assertIsNone(s['error'], f'after the lines {lines}, the stream has an error: {s}')
            self.assertEqual(s['rebuilding'], [{'repo': 'r', 'lag': 310}], f'after the lines {lines}, 10 s later')
            self.assertEqual(doc['records'][0]['snap'], {'snapshotAt': 'x'}, f'after the lines {lines}, the last snapshot was not kept')

    def test_of_two_records_only_the_one_rebuilding_is_listed_and_a_new_snapshot_ends_it(self):
        recs = (('a', '/a'), ('b', '/b'))
        lines = [(0, SNAP_LINE), (1, SNAP_LINE), (0, {'type': 'snapshot', 'lag': 90}), (1, {'type': 'snapshot', 'lag': 5}), (1, SNAP_LINE)]
        s = self.run_lines(lines, recs)[0]['stream']
        self.assertEqual((s['live'], s['rebuilding']), (True, [{'repo': 'a', 'lag': 100}]), f'after the lines {lines}')

    def test_a_lag_that_is_not_a_number_of_0_or_more_is_not_taken(self):
        for lag in (None, -1, '300', True, float('nan'), float('inf')):
            ev = {'type': 'snapshot', 'lag': lag} if lag is not None else {'type': 'snapshot'}
            lines = [(0, SNAP_LINE), (0, ERR_LINE), (0, ev)]
            s = self.run_lines(lines)[0]['stream']
            self.assertEqual((s['live'], s['rebuilding']), (False, []), f'after the lines {lines}, the stream was taken as live')

    def test_a_timeout_before_any_snapshot_is_not_live(self):
        lines = [(0, {'type': 'snapshot', 'lag': 300})]
        doc = self.run_lines(lines)[0]
        self.assertEqual((doc['records'], doc['stream']['live'], doc['stream']['rebuilding']), (None, False, []), f'after the lines {lines}')
        self.assertIn('the first snapshot is still being built', doc['stream']['error'], f'after the lines {lines}')


if __name__ == '__main__':
    unittest.main()
