# SPDX-License-Identifier: Apache-2.0
"""A short card used to start and land unseen while watch rebuilt a snapshot."""
# noCache: true - measures the poller's elapsed time to both feed files.
import importlib
import json
import subprocess
import threading
import time
from pathlib import Path
from queue import Queue
from unittest import mock

from pylib import watch
from pylib.tests.watchhelpers import Base, snap


class Stop(Exception):
    pass


class BeltFeed(Base):
    def setUp(self):
        super().setUp()
        ds = importlib.import_module('dashboard_stream')
        self.feed = ds.Feed(self.main, self.main, self.main, 'host', self.main, [('sample', self.main)], None)
        self.writes = Queue()
        self.send.side_effect = self.receive

    def receive(self, kind, **fields):
        self.feed.take(self.feed.recs[0], dict(type=kind, at=watch.iso(), **fields))
        if kind in ('belt', 'snapshot'):
            self.writes.put((kind, time.monotonic()))

    def append(self, *lines):
        began = time.monotonic()
        with (Path(self.state) / 'cards.jsonl').open('a') as f:
            for line in lines:
                print(json.dumps({'card': 'short', 'issue': 7, 'time': watch.iso(), **line}), file=f)
        return began

    def board(self):
        return json.loads((Path(self.main) / 'stream.json').read_text())['records'][0]['snap']

    def test_pick_preserves_push_and_wait_actions_and_leaves_queue(self):
        # Unrelated rows lost their push or live action. The picked items still counted in Queue.
        # Bug caught: picked issue-less cards lacked name (and dropped testFile/noIssue/branch on replay),
        # so the Board showed "branch" and Pulse missed main-red fix cards until the next snapshot.
        s = self.stream()
        initial = snap(watch.iso(), 0, ('push', 'push', True), ('wait', 'waiting', False), ('proof', 'proof', False))
        initial['belt'][1]['name'] = 'Main is red (111111111111)'
        initial['queue'] = {'next': [{'issue': 7}, {'issue': 8}], 'order': [{'issue': 7}],
                            'cards': [{'pins': ['local']}, {'card': 'other'}], 'red': [{'sha': 'abc'}]}
        s.send_snapshot('start', time.monotonic(), initial)
        live = {'live': {'action': 'waiting on card', 'step': 'landing'}, 'usd': 3, 'tokens': 4}
        self.receive('live', cards={'wait': live, 'proof': live})
        self.append({'step': 'picked'}, {'step': 'start', 'of': 'split'},
                    {'step': 'picked', 'issue': 0, 'card': 'fix', 'mainRed': 'abc'},
                    {'step': 'picked', 'issue': 0, 'card': 'tf', 'testFile': 'a.test.sh'},
                    {'step': 'picked', 'issue': 0, 'card': 'ni', 'noIssue': 'Self-heals batch'},
                    {'step': 'picked', 'issue': 0, 'card': 'br', 'branch': 'feat/x'},
                    {'step': 'picked', 'issue': 0, 'card': 'hand', 'entry': 'local'},
                    {'step': 'start', 'issue': 0, 'card': 'hand', 'of': 'file'})
        s.running.poll([('state', 'cards.jsonl')], watch.Out.send, 0)
        board = self.board()
        rows = {b['card']: b for b in board['belt']}
        self.assertEqual(rows['push'], initial['belt'][0])
        for name in ('wait', 'proof'):
            self.assertEqual({k: rows[name][k] for k in live}, live)
        self.assertEqual([rows[k]['step'] for k in ('short', 'hand')], ['brief', 'brief'])
        self.assertEqual([rows[k].get('name') for k in ('wait', 'fix', 'tf', 'ni', 'br', 'short')],
                         ['Main is red (111111111111)', 'Main is red (abc)', 'Tests page: a.test.sh',
                          'Self-heals batch', 'Branch: feat/x', None])
        self.assertEqual(board['queue'], {'next': [{'issue': 8}], 'order': [], 'cards': [{'card': 'other'}], 'red': []})
        # Replay through during must also keep testFile/noIssue/branch so _name() runs on reset().
        s.running.begin()
        self.append({'step': 'picked', 'issue': 0, 'card': 'rep', 'testFile': 'b.test.sh'})
        s.running.poll([('state', 'cards.jsonl')], watch.Out.send, 0)
        s.send_snapshot('control', time.monotonic(), initial)
        replay = {b['card']: b for b in self.board()['belt']}
        self.assertEqual(replay['wait'].get('name'), 'Main is red (111111111111)')
        self.assertEqual(replay['rep'].get('name'), 'Tests page: b.test.sh')

    def test_reconnect_holds_incomplete_belt_then_replays_changes_over_stale_read(self):
        # Only Stream.run can expose a partial belt to a connected reader before the first snapshot.
        s = self.stream()
        before = snap(watch.iso(), 0, ('old', 'build', False), ('ending', 'build', False))
        self.receive('snapshot', snap=before)
        self.writes.get_nowait()
        held, release, finished = threading.Event(), threading.Event(), threading.Event()
        snapshots = s.snapshots

        def build(*_):
            if held.is_set():
                raise Stop
            held.set()
            self.assertTrue(release.wait(5))
            return subprocess.CompletedProcess([], 0, json.dumps(before)), None

        def serve():
            try:
                snapshots()
            except Stop:
                pass
            finally:
                finished.set()

        def steps():
            self.assertTrue(held.wait(3))
            self.append({'card': 'ending', 'step': 'landed'}, {'step': 'picked'})
            yield
            self.assertEqual([b['card'] for b in self.board()['belt']], ['old', 'ending'])
            release.set()
            self.assertEqual(self.writes.get(timeout=3)[0], 'snapshot')
            self.assertEqual([b['card'] for b in self.board()['belt']], ['old', 'short'])
            self.append({'step': 'start', 'of': 'review'})
            yield
            self.assertEqual([b['step'] for b in self.board()['belt']], ['build', 'review'])
            raise Stop

        s.snapshots = serve
        s.githubs = s.first_github.set
        s.first_github.set()
        ticks = steps()
        with mock.patch.object(watch, 'run_snapshot', build), mock.patch.object(watch.time, 'sleep', lambda _: next(ticks)):
            try:
                with self.assertRaises(Stop):
                    s.run()
            finally:
                release.set()
                s.ask('record')
                self.assertTrue(finished.wait(5))

    def test_result_cannot_advance_build_or_erase_snapshot_track_on_replay(self):
        s = self.stream()
        at = watch.iso()
        s.send_snapshot('start', time.monotonic(), snap(at, 0))
        self.append({'step': 'picked'}, {'step': 'start', 'of': 'build', 'time': at})
        changes = [('state', 'cards.jsonl')]
        s.running.poll(changes, watch.Out.send, 0)
        s.running.begin()
        self.append({'step': 'build', 'time': watch.iso(time.time() + 1)})
        s.running.poll(changes, watch.Out.send, 0)
        live = self.board()['belt'][0]
        current = snap(at, 0, ('short', 'build', False))
        current['belt'][0].update(stepAt=at, track={'label': 'Build'})
        s.send_snapshot('control', time.monotonic(), current)
        self.assertEqual((live['step'], live['stepAt']), ('build', at))
        self.assertEqual(self.board()['belt'][0]['track'], {'label': 'Build'})

    def test_same_read_cannot_erase_a_pick_or_lose_its_next_step(self):
        # A reread of the kept snapshot can finish before the new build.
        s = self.stream()
        empty = snap(watch.iso(), 0)
        log = Path(self.state) / 'cards.jsonl'
        changes = [('state', log.name)]
        s.send_snapshot('start', time.monotonic(), empty)
        pick = {'card': 'new', 'issue': 3, 'step': 'picked', 'time': watch.iso()}
        log.write_text(json.dumps(pick))
        s.running.poll(changes, watch.Out.send, 0)
        self.assertEqual(self.feed.doc()['records'][0]['snap']['belt'], [])
        with log.open('a') as f:
            print(file=f)
        s.running.poll(changes, watch.Out.send, 0)
        s.send_snapshot('control', time.monotonic(), empty)
        self.assertEqual([r['card'] for r in self.feed.doc()['records'][0]['snap']['belt']], ['new'])
        with log.open('a') as f:
            print(json.dumps(dict(pick, step='brief')), file=f)
        s.running.poll(changes, watch.Out.send, 0)
        self.assertEqual([r['step'] for r in self.feed.doc()['records'][0]['snap']['belt']], ['build'])

    def test_short_card_reaches_both_files_during_rebuild(self):
        # Only the real poll and reader together show whether a held rebuild delays either file.
        s = self.stream()
        held, release, done = threading.Event(), threading.Event(), threading.Event()
        replacement = snap(watch.iso(), 0, ('other', 'review', False))
        replacement['belt'][0].update(live=None, track={'label': 'Review'})

        def build(*_):
            if held.is_set():
                raise Stop
            held.set()
            if not release.wait(12):
                raise AssertionError('snapshot never released')
            return subprocess.CompletedProcess([], 0, json.dumps(replacement)), None

        def serve(run):
            try:
                run()
            except Stop:
                pass

        def check(_):
            if done.is_set():
                raise Stop

        def read(kind):
            got, when = self.writes.get(timeout=3)
            self.assertEqual(got, kind)
            belts = []
            for name in ('stream.json', 'units-feed.json'):
                data = json.loads((Path(self.main) / name).read_text())
                belts.append(data['records'][0]['snap']['belt'])
            self.assertEqual(*belts)
            return when, belts[0]

        initial = snap(watch.iso(), 0, ('existing', 'build', False))
        initial['belt'][0].update(track={'label': 'Build'}, usd=2)
        s.send_snapshot('start', time.monotonic(), initial)
        read('snapshot')
        s.githubs = s.first_github.set
        s.check_loop = check
        worker = threading.Thread(target=serve, args=(s.snapshots,))
        s.snapshots = worker.start
        thread = threading.Thread(target=serve, args=(s.run,))
        with mock.patch.object(watch, 'run_snapshot', build):
            thread.start()
            try:
                self.assertTrue(held.wait(3))
                start = self.append({'card': 'existing', 'step': 'start', 'of': 'review'},
                               {'step': 'picked', 'title': 'Short fix', 'cardKind': 'issue', 'lane': 2})
                picked, rows = read('belt')
                self.assertLess(picked - start, 3)
                existing = rows.pop(0)
                self.assertEqual((existing['step'], existing['track'], existing['usd']), ('review', None, 2))
                self.assertEqual([(c['card'], c['issue'], c['title'], c['cardKind'], c['lane'], c['step']) for c in rows],
                                 [('short', 7, 'Short fix', 'issue', 2, 'brief')])
                self.assertEqual(rows[0]['pickedAt'], rows[0]['stepAt'])
                self.assertNotIn('usd', rows[0])
                self.append({'card': 'existing', 'step': 'blocked'}, {'step': 'start', 'of': 'build'},
                       {'step': 'build'}, {'step': 'start', 'of': 'test'})
                moved, rows = read('belt')
                self.assertGreaterEqual(moved - picked, 1)
                self.assertEqual(rows[0]['step'], 'tests')
                start = self.append({'step': 'landed'})
                landed, rows = read('belt')
                self.assertLess(landed - start, 3)
                self.assertEqual(rows, [])
                release.set()
                self.assertEqual(read('snapshot')[1], replacement['belt'])
            finally:
                done.set()
                release.set()
                s.ask('record')
                thread.join(4)
                worker.join(4)
                self.assertFalse(thread.is_alive())
                self.assertFalse(worker.is_alive())
