# SPDX-License-Identifier: Apache-2.0
"""dashboard_stream.py writes units-feed.json, the feed /units reads: stream.json with each snapshot cut to what /units
draws. Bug (issue 1287): /units read stream.json whole, so the Tests page's history (tests, testActions) in each
snapshot grew the file past the 4 MiB cap /units reads under, and the pane showed no board."""
import importlib.util
import io
import json
import os
import tempfile
import unittest
from unittest import mock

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
         'testSkip': True,
         # Bug: the feed dropped pushedCards, so /units did not find the cards of the open landing pull request that its
         # header counts (prCardsOf() in hooks/sources.ts reads the list).
         'pushedCards': [{'card': 'c1', 'pr': 7}],
         # Bug (#2004, review): the feed dropped control, so /units put a pinned follow-up card to build next after
         # the others. Bug (#2011, review): the feed dropped control's mode and fullTest, so the pane's Actions tab
         # offered no Pause, Resume, Stop now, Push landed or Run full test suite. Of control the feed keeps order and
         # mode, of fullTest command and running: /units reads no more of them (SNAP's start, why and last).
         'control': {'order': ['c9-y', 3], 'mode': 'run'}, 'fullTest': {'command': True, 'running': None},
         # Bug (#2148): the feed dropped release, so the pane's Actions tab showed no Release notes <version> line
         # (and Release without tests read no tag). Of release the feed keeps tag and drafts (SNAP's commits and the
         # rest are the Board's alone).
         'release': {'tag': 'v1.2.0', 'drafts': ['1.2.0', '1.3.0']}}
SNAP = dict(DRAWN, testMap=dict(DRAWN['testMap'], tool='c8', notMapped=[{'file': f'n{i}', 'why': 'z' * 200} for i in range(50)]), recordsNow={'building': 1, 'waitingCount': 3, 'running': 2, 'landed': 1, 'blocked': [{'card': 'c1'}], 'waiting': [], 'started': [{'card': 'c2'}]},
            tests=[{'file': f'f{i}', 'log': 'x' * 1000} for i in range(4200)], testActions=[{'a': 'y' * 1000}] * 300,
            declined=[{'id': 'a', 'by': 'judge', 'time': 't1', 'why': 'long'}, {'id': 'b', 'by': 'owner', 'time': 't2'}], declinedRest=[],
            open={'umbrellas': [{'issue': 2}], 'held': [], 'issues': list(range(500))}, control={'mode': 'run', 'start': 'top', 'order': ['c9-y', 3]},
            fullTest={'command': True, 'why': None, 'running': None, 'last': {'log': 'x' * 1000}},
            release={'tag': 'v1.2.0', 'count': 4, 'commits': [{'sha': 'a' * 40, 'subject': 's'}], 'next': '1.3.0', 'drafts': ['1.2.0', '1.3.0'], 'written': ['1.2.0']})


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
        # costly cards and the 168-hour grid would grow the feed for nothing /units draws. Bug (#2045): the feed dropped
        # the step times and the per-model totals, so /units had no time in each step and no by model.
        win = {'runningHours': 2, 'costly': [{'card': 'c1'}], 'stepSec': {'build': {'p50': 1}}, 'cardUsdLimit': 5,
               'totals': {'cycleSec': {'p50': 60}, 'perLanded': {'byModel': [1]}}, 'buckets': [{'runningHours': 0}],
               'prev': {'cardsPerHour': 1, 'costly': [], 'totals': {'blockRate': 0.1, 'perLanded': {'byModel': [2]}}}}
        cut = {'runningHours': 2, 'stepSec': {'build': {'p50': 1}}, 'cardUsdLimit': 5, 'totals': {'cycleSec': {'p50': 60}, 'perLanded': {'byModel': [1]}},
               'buckets': [{'runningHours': 0}], 'prev': {'cardsPerHour': 1, 'totals': {'blockRate': 0.1, 'perLanded': {'byModel': [2]}}}}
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


class SameLine(unittest.TestCase):
    """Bug: watch.py dropped an unchanged read whole, so the Board kept the first snapshotAt of an idle record and
    showed it as Old after 60 s, and a lag line's keptAt stayed (rebuilding) until the content changed. A same line
    gives the new date and clears keptAt; one it cannot read is refused with the line named."""
    T = 1700000000  # a whole second: snapshotAt has no fraction

    def setUp(self):
        out = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__('shutil').rmtree(out, True))
        self.feed = ds.Feed(out, '/nonexistent/dashboard.sh', out, 'h', '/h', [('r', '/m')], 'h')
        self.rec = self.feed.recs[0]

    def take(self, *lines):
        for ev in lines:
            self.feed.take(self.rec, ev)
        return self.feed.doc()

    def first(self):
        return {'type': 'snapshot', 'snap': {'snapshotAt': ds.iso(self.T), 'belt': [{'card': 'c1'}]}, 'took': 0}

    def test_the_proof_a_same_line_after_a_lag_line_dates_the_board_and_ends_rebuilding(self):
        live = {'type': 'live', 'cards': {'c1': {'live': {'action': 'Bash: npm test'}}}}
        lines = [self.first(), live, {'type': 'snapshot', 'lag': 90},
                 {'type': 'same', 'why': 'refresh', 'took': 0.2, 'snapshotAt': ds.iso(self.T + 300)},
                 {'type': 'same', 'why': 'refresh', 'took': 0.2, 'snapshotAt': ds.iso(self.T + 600)}]
        doc = self.take(*lines)
        snap = doc['records'][0]['snap']
        self.assertEqual([snap['snapshotAt'], doc['records'][0]['readAt'], doc['stream']['rebuilding'], self.rec['keptAt']],
                         [ds.iso(self.T + 600), ds.iso(self.T + 600), [], None], f'after the lines {lines}')
        self.assertEqual(snap['belt'][0]['live'], {'action': 'Bash: npm test'}, f'the live fields were lost after the lines {lines}')

    # Bug it catches (#2863): a lag line said only how far behind the board was, and the host's next build removed the
    # timeout it recorded, so Health never said why the snapshot was behind. The lag line's snapshotFailed goes on the
    # board's snapshot, and the next snapshot line, which has none, ends it.
    def test_a_lag_line_s_snapshotFailed_shows_until_the_next_snapshot_line(self):
        sf = {'since': ds.iso(self.T), 'error': 'timed out after 120 s'}
        lag = {'type': 'snapshot', 'lag': 90, 'snapshotFailed': sf}
        doc = self.take(self.first(), lag)
        self.assertEqual([doc['records'][0]['snap'].get('snapshotFailed'), [x['repo'] for x in doc['stream']['rebuilding']]],
                         [sf, ['r']], f'after the line {lag}')
        doc = self.take(self.first())
        self.assertNotIn('snapshotFailed', doc['records'][0]['snap'], f'a snapshot line after {lag} kept its snapshotFailed')

    def test_a_lag_line_whose_snapshotFailed_it_cannot_read_is_refused_with_the_line_named(self):
        ok = {'since': None, 'error': 'timed out after 120 s'}
        for bad in (None, 'timed out', {}, {'error': 'x'}, dict(ok, more=1), dict(ok, error=''), dict(ok, error=5),
                    dict(ok, error='a\nb'), dict(ok, error='x' * 300), dict(ok, since='2026-12-01'), dict(ok, since=5)):
            with self.subTest(bad=bad):
                ev = {'type': 'snapshot', 'lag': 90, 'snapshotFailed': bad}
                doc = self.take(self.first(), ev)
                self.assertIn(f'a lag line it cannot take: {json.dumps(ev, sort_keys=True)[:200]}', doc['stream']['error'], f'after {ev}')
                self.assertNotIn('snapshotFailed', doc['records'][0]['snap'], f'{ev} put a snapshotFailed on the board')

    def test_a_same_line_it_cannot_read_is_refused_with_the_line_named(self):
        for bad in ({'type': 'same'}, {'type': 'same', 'snapshotAt': '2026-12-01'}, {'type': 'same', 'snapshotAt': 5}):
            with self.subTest(bad=bad):
                doc = self.take(self.first(), bad)
                self.assertIn(f'a same line it cannot take: {json.dumps(bad, sort_keys=True)}', doc['stream']['error'], f'after {bad}')
                self.assertEqual(doc['records'][0]['snap']['snapshotAt'], ds.iso(self.T), f'{bad} changed the date')

    # Bug it catches: a lag line kept the last snapshot's health.loop and building as live, so with a snapshot of
    # health.loop true and building 1 the pane's rebuilding note (hooks/sources.ts paneNote) spun after the card
    # ended, and stayed still when one began. Each lag and loop line's loopNow goes over the kept snapshot's counts,
    # as the recordsNow paneNote reads while the snapshot is behind, until a same or snapshot line comes.
    def test_the_proof_a_kept_snapshot_s_counts_are_loop_json_s_after_a_lag_line(self):
        def now(loop, building, waiting=0):
            return {'loop': loop, 'building': building, 'waitingCount': waiting}

        def counts(doc):
            snap = ds.units_doc(doc)['records'][0]['snap']
            return snap['health'].get('loop'), snap.get('recordsNow')
        first = {'type': 'snapshot', 'snap': {'snapshotAt': ds.iso(self.T), 'health': {'loop': True, 'building': 1}}, 'took': 0}
        steps = [({'type': 'loop', 'loopNow': now(True, 0)}, (True, None)),  # not rebuilding: the snapshot's own counts
                 ({'type': 'snapshot', 'lag': 90, 'loopNow': now(True, 0)}, (True, {'building': 0, 'waitingCount': 0})),  # the card ended
                 ({'type': 'loop', 'loopNow': now(True, 2, 1)}, (True, {'building': 2, 'waitingCount': 1})),  # two began, one waits
                 ({'type': 'loop', 'loopNow': now(False, None, None)}, (False, {'building': None, 'waitingCount': None})),
                 ({'type': 'same', 'took': 0, 'snapshotAt': ds.iso(self.T + 300)}, (True, None)),
                 ({'type': 'snapshot', 'lag': 90}, (True, None))]  # a lag line with none: the last ones were before the same line's read
        lines = [first]
        self.take(first)
        for ev, want in steps:
            lines.append(ev)
            self.assertEqual(counts(self.take(ev)), want, f'after the lines {lines}')
        self.take(first, {'type': 'snapshot', 'lag': 90, 'loopNow': now(True, 1)}, first, {'type': 'snapshot', 'lag': 90})
        self.assertEqual(counts(self.feed.doc()), (True, None), 'a snapshot line did not end the loopNow of the lag line before it')

    def test_a_lag_or_loop_line_whose_loopNow_it_cannot_read_is_refused_with_the_line_named(self):
        ok = {'loop': True, 'building': 1, 'waitingCount': 0}
        bads = [None, 'x', {}, {'loop': True, 'building': 1}, dict(ok, more=1), dict(ok, loop=1), dict(ok, loop=None),
                dict(ok, building=-1), dict(ok, building=True), dict(ok, building=1.5), dict(ok, waitingCount=10 ** 6)]
        for ev in [{'type': 'loop'}] + [{'type': t, 'loopNow': b, **({'lag': 90} if t == 'snapshot' else {})} for b in bads for t in ('snapshot', 'loop')]:
            with self.subTest(ev=ev):
                doc = self.take(self.first(), {'type': 'snapshot', 'lag': 90}, ev)
                name = 'lag' if ev['type'] == 'snapshot' else 'loop'
                self.assertIn(f'a {name} line it cannot take: {json.dumps(ev, sort_keys=True)[:200]}', doc['stream']['error'], f'after {ev}')
                self.assertNotIn('recordsNow', doc['records'][0]['snap'], f'{ev} put counts on the board')

    # Bug it catches: the host reads an unchanged project only every `every` seconds (300 with an empty belt), and
    # Health showed the snapshot as Old 60 s after each read. The record's snapshot keeps the last line's every as
    # snapshotEvery, which Health waits for; a value that is not seconds over 0 and under a day is None (a minute).
    def test_each_snapshot_and_same_line_gives_the_snapshot_its_every(self):
        lines = [dict(self.first(), every=30), {'type': 'same', 'took': 0, 'snapshotAt': ds.iso(self.T + 300), 'every': 300}]
        doc = self.take(lines[0])
        self.assertEqual(doc['records'][0]['snap']['snapshotEvery'], 30, f'after the line {lines[0]}')
        doc = self.take(lines[1])
        self.assertEqual(doc['records'][0]['snap']['snapshotEvery'], 300, f'after the lines {lines}')

    def test_an_every_that_is_not_seconds_over_0_and_under_a_day_is_none(self):
        for bad in ({}, {'every': '300'}, {'every': 0}, {'every': -300}, {'every': True}, {'every': 86400}):
            with self.subTest(bad=bad):
                ev = dict({'type': 'same', 'took': 0, 'snapshotAt': ds.iso(self.T + 300)}, **bad)
                doc = self.take(dict(self.first(), every=30), ev)
                self.assertIsNone(doc['records'][0]['snap']['snapshotEvery'], f'after {ev}')
                full = dict(self.first(), **bad)
                doc = self.take(dict(self.first(), every=30), full)
                self.assertIsNone(doc['records'][0]['snap'].get('snapshotEvery'), f'after {full}')

    def test_a_same_line_before_any_snapshot_is_refused(self):
        ev = {'type': 'same', 'snapshotAt': ds.iso(self.T)}
        doc = self.take(ev)
        self.assertEqual(doc['records'], None, f'{ev} made a board with no snapshot')
        self.assertIn('a same line it cannot take', doc['stream']['error'], f'after {ev}')


class Pipe(io.BytesIO):
    """A stream's stdin that keeps what was written to it once it is closed."""
    def close(self):
        self.sent = self.getvalue()
        super().close()

    def getvalue(self):
        return self.sent if self.closed else super().getvalue()


class Broken(io.BytesIO):
    """A stream's stdin whose far end has gone."""
    def write(self, b):
        raise BrokenPipeError('the stream ended')


class HostClock(unittest.TestCase):
    """Bug: the feed dated a snapshot by the host's snapshotAt as it was, while a control's X-Answered-At is the Board's
    clock. With the build machine 2 s ahead, a snapshot of the old order begun before a pin was dated at or after the
    pin's answer, and the Board and Rules parts dropped the pin. Now each ssh stream starts with the host's clock
    (CLOCK), and snapshotAt is moved by the most the host can be ahead (clock_ahead()), whatever the line's delay.
    Bug: that most was counted from the ssh start, so a slow start dated fresh snapshots before a pin. It is now counted
    from the feed's answer to the stream's hello line."""
    T = 1700000000  # a whole second: the pin's change, by the Board's clock
    ASKED = T - 100  # the feed answered the stream's hello then, by the Board's clock; the host read its clock 0.3 s later

    def answer(self, feed, at, stdin):
        """Feed.answer() to the stream's hello or last clock line at `at` (the Board's clock), on `stdin`."""
        real = ds.time.time
        ds.time.time = lambda: at
        try:
            feed.answer(feed.recs[0], stdin)
        finally:
            ds.time.time = real
        return stdin

    def clock(self, feed, at, arrives):
        """Feed.take() of the host's clock line {at}, come at `arrives` (the Board's clock)."""
        real = ds.time.time
        ds.time.time = lambda: arrives
        try:
            feed.take(feed.recs[0], {'type': 'clock', 'at': at})
        finally:
            ds.time.time = real

    def bare(self):
        """A feed of one ssh stream that has answered nothing yet."""
        out = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__('shutil').rmtree(out, True))
        return ds.Feed(out, '/nonexistent/dashboard.sh', out, 'h', '/h', [('r', '/m')], 'user@h')

    def feed(self, skew, clock_lines, asked=ASKED, read_after=0.3):
        """A feed of one ssh stream whose hello was answered at `asked`, given the host's clock line(s) for a host `skew`
        seconds ahead, read `read_after` s after the answer."""
        feed = self.bare()
        self.answer(feed, asked, io.BytesIO())
        for ev in clock_lines(int(asked + read_after + skew)):
            feed.take(feed.recs[0], ev)
        return feed

    def read(self, feed, snapshot_at, took, arrives):
        real = ds.time.time
        ds.time.time = lambda: arrives
        try:
            feed.take(feed.recs[0], {'type': 'snapshot', 'snap': {'snapshotAt': ds.iso(snapshot_at)}, 'took': took})
        finally:
            ds.time.time = real
        return feed.recs[0]['readAt']

    def test_proof_an_old_snapshot_from_a_host_2s_ahead_is_dated_before_the_pin(self):
        # The finding's proof: the snapshot of the old order began at T - 0.5 here, T + 1.5 on the host (snapshotAt
        # T + 1); the pin's answer is T + 1 (this clock rounded up). It comes late, 3.05 s after, with took 1.
        feed = self.feed(2, lambda at: [{'type': 'clock', 'at': at}])
        answered = self.T + 1
        for arrives in (self.T + 1.05, self.T + 4.05, self.T + 60):
            read = self.read(feed, self.T + 1, 1, arrives)
            self.assertLess(read, answered, f'host 2 s ahead, snapshotAt T + 1, took 1, came at T + {arrives - self.T}: readAt T + {read - self.T}, answer T + 1')

    def test_a_fresh_snapshot_from_a_host_30s_ahead_is_dated_after_the_pin(self):
        # Bug the move must not bring: a snapshot begun 8.5 s after the pin (snapshotAt T + 38) dated before its answer
        # (T + 1) would keep the pinned order over a newer one that snapshot shows.
        feed = self.feed(30, lambda at: [{'type': 'clock', 'at': at}])
        read = self.read(feed, self.T + 38, 1, self.T + 9.6)
        self.assertGreaterEqual(read, self.T + 1, f'host 30 s ahead, snapshotAt T + 38: readAt T + {read - self.T}, before the answer at T + 1')
        self.assertGreater(read, self.T + 8.5 - 2.5, 'the snapshot was dated more than 2.5 s before it began')

    def test_a_host_behind_is_moved_forward(self):
        # A host 30 s behind dated a snapshot begun after the pin 30 s before it: the pin stayed for the whole hold.
        feed = self.feed(-30, lambda at: [{'type': 'clock', 'at': at}])
        read = self.read(feed, self.T - 22, 1, self.T + 9.6)
        self.assertGreaterEqual(read, self.T + 1, f'host 30 s behind, snapshotAt T - 22: readAt T + {read - self.T}')

    def test_a_second_clock_line_for_one_answer_counts_nothing(self):
        # Bug this guards: a second line for the same answer taken as a clock read after that answer. It is a day
        # behind, not ahead: the feed keeps the least bound (min), so only a line below the first shows it was counted.
        feed = self.feed(2, lambda at: [{'type': 'clock', 'at': at}, {'type': 'clock', 'at': at - 86400}])
        self.assertEqual(feed.recs[0]['clocks'], 1, 'the second line for one answer is not counted')
        self.assertEqual(feed.recs[0]['ahead'], int(self.ASKED + 2.3) + 1 - self.ASKED)

    def test_a_clock_line_that_is_not_whole_seconds_moves_nothing(self):
        for bad in ({'type': 'clock'}, {'type': 'clock', 'at': 'x'}, {'type': 'clock', 'at': 1.5e9}, {'type': 'clock', 'at': True},
                    {'type': 'clock', 'at': -5}, {'type': 'clock', 'at': 10 ** 12}, {'type': 'clock', 'at': None}):
            feed = self.feed(2, lambda at, bad=bad: [bad])
            self.assertIsNone(feed.recs[0]['ahead'], f'clock line {bad!r} was taken')
            self.assertEqual(self.read(feed, self.T + 1, 1, self.T + 4), self.T + 1, f'clock line {bad!r} moved the snapshot')

    def test_with_no_ssh_start_nothing_is_moved(self):
        # One machine: no ssh, no hello answered, one clock.
        self.assertIsNone(ds.clock_ahead({'type': 'clock', 'at': self.T}, None))

    def test_proof_a_slow_ssh_start_does_not_date_a_fresh_snapshot_before_the_pin(self):
        # The finding's proof, clocks in sync: ssh started at T - 11 (11:59:50) and took 3.1 s, so the hello came and was
        # answered at T - 7.9; the host read its clock at T - 7.8 (11:59:53.200). The pin's answer is T (12:00:01). A
        # snapshot begun at T + 2.5 (snapshotAt T + 2) holds the other tab's move. Bug: the bound counted from the ssh
        # start, `ahead` was 4 and that snapshot was dated T - 2, before the pin, so the pin hid the newer order.
        feed = self.feed(0, lambda at: [{'type': 'clock', 'at': at}], asked=self.T - 7.9, read_after=0.1)
        self.assertAlmostEqual(feed.recs[0]['ahead'], 0.9, places=3, msg='a host in sync, read 0.1 s after the answer')
        read = self.read(feed, self.T + 2, 1, self.T + 3.6)
        self.assertGreaterEqual(read, self.T, f'ssh start 3.1 s, snapshot begun T + 2.5: readAt T + {read - self.T}, before the answer at T')

    def test_proof_a_slow_answer_does_not_date_a_fresh_snapshot_before_the_pin(self):
        # The finding's proof, clocks in sync: the Board answered the hello at T - 9.1 (11:59:51.900) and the host read
        # its clock at T - 7.8 (11:59:53.200), its line here at T - 7.75. The pin's answer is T (12:00:01); a snapshot
        # begun at T + 2.5 (snapshotAt T + 2) holds the other tab's move. Bug: that one reading gave `ahead` 2.1 and the
        # snapshot was dated T - 0.1, before the pin. Now a round trip over CLOCK_TRIP asks again; the next reading
        # (answered T - 7.75, read T - 7.65, here T - 7.6) gives `ahead` 0.75, and stdin ends.
        stdin = Pipe()
        feed = self.bare()
        self.answer(feed, self.T - 9.1, stdin)
        self.clock(feed, int(self.T - 7.8), self.T - 7.75)
        self.answer(feed, self.T - 7.75, stdin)
        self.assertEqual((stdin.getvalue(), stdin.closed), (b'\n\n', False), 'a reading 1.35 s after its answer was not asked again')
        self.clock(feed, int(self.T - 7.65), self.T - 7.6)
        self.answer(feed, self.T - 7.6, stdin)
        self.assertEqual((stdin.getvalue(), stdin.closed), (b'\n\n', True), 'a reading 0.15 s after its answer did not end the clock')
        self.assertAlmostEqual(feed.recs[0]['ahead'], 0.75, places=3, msg='the least bound of the two readings')
        read = self.read(feed, self.T + 2, 1, self.T + 3.6)
        self.assertGreaterEqual(read, self.T, f'answer 1.3 s late, snapshot begun T + 2.5: readAt T + {read - self.T}, before the answer at T')

    def test_every_slow_reading_is_asked_at_most_clock_tries_times_and_the_least_bound_stands(self):
        # Bug this guards: a host whose every reading comes back late kept the stream from starting (stdin never ended),
        # or a later, looser bound took the place of a tighter one, dating fresh snapshots earlier.
        stdin = Pipe()
        feed = self.bare()
        self.answer(feed, self.ASKED, stdin)
        bounds = []
        for i, late in enumerate((3.0, 1.2, 2.0, 4.0, 1.5)):  # s from each answer to the host's read; here 0.05 s later
            asked = feed.recs[0]['asked']
            self.clock(feed, int(asked + late), asked + late + 0.05)
            bounds.append(int(asked + late) + 1 - asked)
            self.answer(feed, asked + late + 0.05, stdin)
            self.assertEqual(stdin.closed, i == ds.CLOCK_TRIES - 1, f'reading {i + 1} of {ds.CLOCK_TRIES}, {late} s late: stdin closed {stdin.closed}')
        self.assertEqual(stdin.getvalue(), b'\n' * ds.CLOCK_TRIES, 'the feed did not answer exactly CLOCK_TRIES times')
        self.assertAlmostEqual(feed.recs[0]['ahead'], min(bounds), places=6, msg=f'readings {bounds}: not the least')

    def test_only_one_answer_waits_and_a_failed_answer_moves_nothing(self):
        # Bug this guards: a second hello, or an answer that never reached the host, moving the time the clock is read
        # after, so the bound would no longer hold.
        stdin = Pipe()
        feed = self.bare()
        self.answer(feed, self.ASKED + 50, stdin)
        self.assertEqual((stdin.getvalue(), feed.recs[0]['asked']), (b'\n', self.ASKED + 50), 'the hello was not answered')
        self.answer(feed, self.ASKED + 60, stdin)
        self.assertEqual((stdin.getvalue(), feed.recs[0]['asked']), (b'\n', self.ASKED + 50),
                         'a second hello before the clock line moved the time the clock is read after')
        for stdin, why in ((None, 'a hello with no stdin (one machine)'), (Broken(), 'an answer that could not be written')):
            feed = self.bare()
            self.answer(feed, self.ASKED, stdin)
            if stdin is not None:
                self.assertTrue(stdin.closed, f'after {why}, stdin was not ended')
            self.assertIsNone(feed.recs[0]['asked'], f'{why} was taken as answered')
            feed.take(feed.recs[0], {'type': 'clock', 'at': int(self.ASKED)})
            self.assertIsNone(feed.recs[0]['ahead'], f'after {why}, a clock line moved the snapshots')

    def test_follow_answers_the_hello_on_the_ssh_stdin_before_the_host_reads_its_clock(self):
        # Runs one real stream of Feed.follow() through an ssh stub that runs the host's command in a real shell with
        # the stream's own stdin: only the real pipes show that follow() opens ssh's stdin for the answer and read()
        # sends it. Bug: with stdin from /dev/null the host read no answer, `asked` stayed unset and nothing was moved.
        class Stop(Exception):
            pass
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, 'date'), 'w') as f:
                f.write('#!/bin/sh\n[ "$1" = +%s ] && echo 1700000123\n')
            # stub: ssh runs its last argument, the host's command, here, with the stdin follow() gave it
            with open(os.path.join(d, 'ssh'), 'w') as f:
                f.write('#!/usr/bin/env bash\nexec bash -c "${@: -1}"\n')
            for name in ('date', 'ssh'):
                os.chmod(os.path.join(d, name), 0o755)
            feed = self.feed(0, lambda at: [])
            # Stop: the stream ended (no engine at /h) and follow() waits to open it again.
            with mock.patch.dict(os.environ, PATH=d + os.pathsep + os.environ['PATH']), \
                    mock.patch.object(ds, 'DEAD', 10), mock.patch.object(ds.time, 'sleep', side_effect=Stop), \
                    self.assertRaises(Stop):
                feed.follow(feed.recs[0])
        rec = feed.recs[0]
        self.assertIsNotNone(rec['asked'], f'follow() with ssh target {feed.target!r} did not answer the hello on its stdin')
        self.assertEqual(rec['ahead'], 1700000123 + 1 - rec['asked'], 'the clock line was not taken after the answer')

    def test_read_answers_again_after_a_slow_clock_line(self):
        # Bug this guards: read() answered the hello only, not a clock line, so after a slow reading the host waited on
        # stdin for a second answer until the feed ended the stream as quiet. The lines come through a real pipe into
        # read(); the Board's clock moves 2 s at each reading of it, so each round trip is over CLOCK_TRIP.
        r, w = os.pipe()
        stdin, now = Pipe(), iter(range(self.T, self.T + 1000, 2))
        p = mock.Mock(stdout=os.fdopen(r, 'rb'), stdin=stdin)
        self.addCleanup(p.stdout.close)
        with os.fdopen(w, 'wb') as f:
            f.write(b'{"type":"hello"}\n{"type":"clock","at":%d}\n' % self.T)
        feed = self.bare()
        with mock.patch.object(ds.time, 'time', lambda: next(now)):
            feed.read(feed.recs[0], p)
        sent = stdin.getvalue()
        self.assertEqual((sent, feed.recs[0]['asks']), (b'\n\n', 2), f'lines hello, clock at T: read() sent {sent!r} to stdin')

    def test_the_clock_line_is_one_json_line_of_the_host_s_date(self):
        # The text the host runs: its `date +%s`, as the one line take() reads, once for each answer (two here), and
        # the watch once stdin ends.
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, 'date'), 'w') as f:
                f.write('#!/bin/sh\n[ "$1" = +%s ] && echo 1700000123\n')
            os.chmod(os.path.join(d, 'date'), 0o755)
            run = __import__('subprocess').run(['bash', '-c', ds.CLOCK + 'echo next'], capture_output=True, text=True, input='\n\n',
                                               env=dict(os.environ, PATH=d + os.pathsep + os.environ['PATH']))
        self.assertEqual(run.stdout.splitlines(), ['{"type":"hello"}'] + ['{"type":"clock","at":1700000123}'] * 2 + ['next'],
                         f'CLOCK {ds.CLOCK!r} printed {run.stdout!r}')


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
