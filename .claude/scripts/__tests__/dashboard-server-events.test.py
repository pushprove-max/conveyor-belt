# SPDX-License-Identifier: Apache-2.0
"""Live feed tests (dashboard_server_feed.py Events/Feed and dashboard_server_handler.py Handler.events()):
project-scoped snapshot and incremental panel events, cross-project Rules model names, compact Self-heals summaries,
idle-feed pause and on-demand refresh, reconnect rev monotonicity, and SEND_GAP coalescing."""
import contextlib
import functools
import gzip
import http.client
import io
import json
import math
import os
import queue
import socket
import subprocess
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh


class _IdleCond(threading.Condition):
    """Signal when the feed waits for a follower or its first file."""
    def __init__(self):
        super().__init__()
        self.idle = threading.Event()
        self.first = True

    def wait(self, timeout=None):
        if self.first or timeout is None:
            self.first = False
            self.idle.set()
        return super().wait(timeout)


class _EventStream:
    """In-memory wfile for Handler.events(): queues each SSE frame and closes after `limit` frames."""
    def __init__(self, limit):
        self.limit, self.frames, self.closed = limit, queue.Queue(), threading.Event()
        self._buf, self._head_done, self._sent = bytearray(), False, 0

    def write(self, data):
        if self.closed.is_set():
            raise BrokenPipeError
        self._buf.extend(data)
        return len(data)

    def flush(self):
        if self.closed.is_set():
            raise BrokenPipeError
        if not self._head_done:
            sep = self._buf.find(b'\r\n\r\n')
            if sep < 0:
                return
            self._head_done = True
            del self._buf[:sep + 4]
        while (end := self._buf.find(b'\n\n')) >= 0:
            raw = bytes(self._buf[:end]).decode()
            del self._buf[:end + 2]
            if raw.startswith(':'):
                continue
            ev, body = None, None
            for line in raw.splitlines():
                if line.startswith('event: '):
                    ev = line[7:]
                elif line.startswith('data: '):
                    body = json.loads(line[6:])
            self.frames.put((ev, body))
            self._sent += 1
            if self._sent >= self.limit:
                raise BrokenPipeError


class _JsonSpy:
    """Proxy over json counting loads() and dumps() calls inside dashboard_server's namespace."""
    def __init__(self, mod):
        self._mod, self.loads_count, self.dumps_count = mod, 0, 0

    def loads(self, *a, **k):
        self.loads_count += 1
        return self._mod.loads(*a, **k)

    def dumps(self, *a, **k):
        self.dumps_count += 1
        return self._mod.dumps(*a, **k)

    def __getattr__(self, name):
        return getattr(self._mod, name)


class _ClockProxy:
    """Proxy over time exposing controllable monotonic() and optional wall time() clocks."""
    def __init__(self, mod, now, wall=None):
        self._mod, self._now, self._wall = mod, now, wall

    def monotonic(self):
        return self._now[0]

    def time(self):
        return self._mod.time() if self._wall is None else self._wall[0]

    def __getattr__(self, name):
        return getattr(self._mod, name)


class _GzipSpy:
    """Proxy over gzip counting compress() calls inside dashboard_server's namespace."""
    def __init__(self, mod):
        self._mod, self.compress_count = mod, 0

    def compress(self, *a, **k):
        self.compress_count += 1
        return self._mod.compress(*a, **k)

    def __getattr__(self, name):
        return getattr(self._mod, name)


class SnapshotModelNames(unittest.TestCase):
    def test_snapshot_keeps_each_projects_model_names(self):
        # Bug it catches: the snapshot event left out other projects' Rules part (others empty), so the Belt named a
        # card of project b by the shown project a's pack; it keeps each project's names (modelNames) for modelName.
        rules = {'repo': 'a', 'repos': ['a', 'b'], 'prices': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}, 'rates': {}},
                 'others': {'b': {'repo': 'b', 'prices': {'overrides': {'m1': {'name': 'Beta'}}, 'names': None}}}}
        data = {'updatedAt': '2026-12-08T00:00:00Z', 'panels': {'rules': {'error': None, 'data': rules}}}
        body = dh.ds.Events(data, {'rules': 1}).event('snapshot', 'a').decode()
        got = json.loads(body.split('data: ', 1)[1])['panels']['rules']['data']
        want = {'a': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}}, 'b': {'overrides': {'m1': {'name': 'Beta'}}, 'names': None}}
        self.assertEqual((got['others'], got.get('modelNames')), ({}, want), f'snapshot of project a: rules data {got!r}')

    def test_snapshot_sends_heals_summary_and_omits_heals_list(self):
        # Bug it catches (#3549): shown_only() stripped heals without attaching a compact active-entry summary, forcing
        # non-Self-heals tabs to eagerly fetch GET /part?tab=heals on startup just to paint the badge.
        heals = [
            {'repo': 'sample', 'entries': [{'id': 'a1'}, {'id': 'a2'}],
             'docs': {'entries': [{'id': 'd1'}]}, 'dropped': [{'id': 'x1'}]},
            {'repo': 'widgetshop', 'entries': [{'id': 'b1'}, None]},
            {'repo': 'emptyrepo', 'entries': []},
        ]
        data = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {
            'board': {'error': None, 'data': {'repo': 'sample', 'repos': ['sample', 'widgetshop', 'emptyrepo'], 'others': {}}},
            'declined': {'error': None, 'data': {'lines': [{'id': 'l1'}], 'rest': [], 'heals': heals}},
        }}
        for repo in ('sample', 'widgetshop'):
            body = dh.ds.Events(data, {'board': 1, 'declined': 1}).event('snapshot', repo).decode()
            got = json.loads(body.split('data: ', 1)[1])['panels']['declined']['data']
            self.assertNotIn('heals', got, f'snapshot of {repo} must omit full heals list')
            self.assertEqual(got['lines'], [{'id': 'l1'}])
            self.assertEqual(got.get('healsSummary'), {'active': 3, 'byRepo': {'sample': 2, 'widgetshop': 1, 'emptyrepo': 0}},
                             f'snapshot of {repo}: healsSummary {got!r}')
        # Full heals list stays intact for GET /part?tab=heals.
        part = dh.ds.part_of(data['panels'], 'sample', 'heals')
        self.assertEqual(part['declined']['data']['heals'], heals)
        # Empty heals list still carries a zero summary; missing heals list carries no fabricated summary.
        empty_data = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {'declined': {'error': None, 'data': {'lines': [], 'heals': []}}}}
        empty_got = json.loads(dh.ds.Events(empty_data, {'declined': 1}).event('snapshot', None).decode().split('data: ', 1)[1])['panels']['declined']['data']
        self.assertEqual(empty_got, {'lines': [], 'healsSummary': {'active': 0, 'byRepo': {}}})
        no_heals = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {'declined': {'error': None, 'data': {'lines': []}}}}
        no_heals_got = json.loads(dh.ds.Events(no_heals, {'declined': 1}).event('snapshot', None).decode().split('data: ', 1)[1])['panels']['declined']['data']
        self.assertNotIn('healsSummary', no_heals_got)

    def test_panel_event_scopes_project_parts_model_names_and_heals_summary(self):
        # Bug it catches (#3550): Events.event('panel', ...) sent untrimmed others on PROJECT_PARTS and full heals
        # (including dropped/docs) on declined instead of applying the same scoping as snapshot events.
        heals = [
            {'repo': 'sample', 'entries': [{'id': 'a1'}], 'docs': {'entries': [{'id': 'd1'}]}, 'dropped': [{'id': 'x1'}]},
            {'repo': 'widgetshop', 'entries': [{'id': 'b1'}], 'dropped': []},
        ]
        board = {'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': 1}],
                 'open': {'split': {'queued': 3, 'you': 1, 'labelOrRule': 2}},
                 'others': {'widgetshop': {'repo': 'widgetshop', 'queue': [{'issue': 2}],
                                           'open': {'split': {'queued': 4, 'you': 0, 'labelOrRule': 1}}}}}
        rules = {'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'cores': {'slots': 2},
                 'prices': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}},
                 'others': {'widgetshop': {'repo': 'widgetshop', 'prices': {'overrides': {'m1': {'name': 'Beta'}}, 'names': {}}}}}
        data = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {
            'board': {'error': None, 'data': board},
            'rules': {'error': None, 'data': rules},
            'declined': {'error': None, 'data': {'lines': [{'id': 'l1'}], 'heals': heals}},
            'tests': {'error': 'boom', 'data': None},
        }}
        ev = dh.ds.Events(data, {'board': 2, 'rules': 3, 'declined': 4, 'tests': 5})

        def parse(b):
            return json.loads(b.decode().split('data: ', 1)[1])

        b_w = parse(ev.event('panel', 'board', 'widgetshop'))
        b_s = parse(ev.event('panel', 'board', 'sample'))
        b_g = parse(ev.event('panel', 'board', 'ghost'))
        want_splits = {'sample': {'queued': 3, 'you': 1, 'labelOrRule': 2},
                       'widgetshop': {'queued': 4, 'you': 0, 'labelOrRule': 1}}
        self.assertEqual((b_w['id'], b_w['rev'], b_w['part']['data']),
                         ('board', 2, {'repo': 'widgetshop', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': 2}],
                                       'open': {'split': {'queued': 4, 'you': 0, 'labelOrRule': 1}},
                                       'others': {}, 'openSplits': want_splits}))
        self.assertEqual((b_s['part']['data']['repo'], b_s['part']['data']['others'], b_s['part']['data']['openSplits']),
                         ('sample', {}, want_splits))
        self.assertEqual((b_g['part']['data']['repo'], b_g['part']['data']['others'], b_g['part']['data']['openSplits']),
                         ('sample', {}, want_splits))
        # Missing open.split for a project still records an empty split entry so head.js shows a dash instead of a partial sum.
        missing_split = {'updatedAt': 't', 'panels': {'board': {'error': None, 'data': {
            'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'open': {'split': {'queued': 2, 'you': 1, 'labelOrRule': 0}},
            'others': {'widgetshop': {'repo': 'widgetshop'}},
        }}}}
        ms_got = parse(dh.ds.Events(missing_split, {'board': 1}).event('panel', 'board', 'sample'))['part']['data']
        self.assertEqual(ms_got['openSplits'], {'sample': {'queued': 2, 'you': 1, 'labelOrRule': 0}, 'widgetshop': {}})
        r_w = parse(ev.event('panel', 'rules', 'widgetshop'))['part']['data']
        self.assertEqual((r_w['repo'], r_w['others'], r_w['cores']), ('widgetshop', {}, {'slots': 2}))
        self.assertEqual(r_w['modelNames'], {
            'sample': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}},
            'widgetshop': {'overrides': {'m1': {'name': 'Beta'}}, 'names': {}},
        })
        dec = parse(ev.event('panel', 'declined', 'widgetshop'))['part']['data']
        self.assertNotIn('heals', dec)
        self.assertEqual(dec, {'lines': [{'id': 'l1'}], 'healsSummary': {'active': 2, 'byRepo': {'sample': 1, 'widgetshop': 1}}})
        self.assertEqual(parse(ev.event('panel', 'tests', 'widgetshop'))['part'], {'error': 'boom', 'data': None})
        # Odd data: empty heals yields zero summary, missing heals omits healsSummary.
        empty_dec = parse(dh.ds.Events({'updatedAt': 't', 'panels': {'declined': {'error': None, 'data': {'lines': [], 'heals': []}}}},
                                       {'declined': 1}).event('panel', 'declined', 'sample'))['part']['data']
        self.assertEqual(empty_dec, {'lines': [], 'healsSummary': {'active': 0, 'byRepo': {}}})
        no_heals = parse(dh.ds.Events({'updatedAt': 't', 'panels': {'declined': {'error': None, 'data': {'lines': []}}}},
                                      {'declined': 1}).event('panel', 'declined', 'sample'))['part']['data']
        self.assertNotIn('healsSummary', no_heals)


class FeedEvents(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.jar = dh.login(trust=True, label='events-test')[1]
        dh.ds.drop_reads()
        self.addCleanup(dh.ds.drop_reads)

    def _start_feed(self, name, initial=None):
        """Creates a Feed with an _IdleCond in a fresh subdir, starts its background thread, and registers cleanup."""
        d = os.path.join(dh.TOP, name)
        os.makedirs(d)
        feed = dh.ds.Feed(d)
        if initial is not None:
            self._replace_data(feed, initial)
        cond = _IdleCond()
        feed.cond = cond
        runner = threading.Thread(target=feed.run, daemon=True)
        runner.start()
        self.addCleanup(lambda: (feed.stop(), runner.join(5)))
        self.assertTrue(cond.idle.wait(5), 'Feed.run() did not enter idle wait with zero followers')
        return feed, cond

    @staticmethod
    def _replace_data(feed, raw):
        tmp = feed.path + '.tmp'
        dh.write(tmp, raw)
        os.replace(tmp, feed.path)

    def _open_events(self, feed, limit, path='/events'):
        """Runs a real Handler.events() request in a background thread and returns (stream, thread)."""
        stream = _EventStream(limit)
        raw = f'GET {path} HTTP/1.1\r\nHost: {dh.H}\r\nCookie: {self.jar.header()}\r\n\r\n'.encode()
        h = dh.ds.Handler.__new__(dh.ds.Handler)
        h.server, h.client_address, h.directory, h.request = dh.SERVER, ('127.0.0.1', 50000), dh.OUT, None
        h.rfile, h.wfile, h.close_connection = io.BytesIO(raw), stream, True
        t = threading.Thread(target=h.handle_one_request, daemon=True)
        t.start()

        def close():
            stream.closed.set()
            with feed.cond:
                feed.version += 1
                feed.cond.notify_all()
            t.join(5)

        self.addCleanup(close)
        return stream, t

    def test_socket_rejects_foreign_pages_and_matches_events_even_for_large_snapshots(self):
        # A different feed path could bypass login or leak another project's panels on upgrade.
        feed = dh.ds.Feed(dh.OUT)
        versions = []
        for stamp, value in enumerate((1, 2, 2)):
            panel = {'data': {'repo': 'one', 'others': {'two': {'repo': 'two', 'value': value}}}}
            data = {'updatedAt': stamp, 'panels': {'board': panel, 'large': 'x' * 65536}}
            self._replace_data(feed, 'window.DATA = ' + json.dumps(data) + ';\n')
            feed.look()
            versions.append(feed.wait(None, 0))
        with mock.patch.object(dh.ds, 'FEED', [feed]):
            self.assertEqual(dh.feed_socket(None).status, 401)
            self.assertEqual(dh.feed_socket(self.jar, origin='https://example.com').status, 403)
            self.assertEqual(dh.feed_socket(self.jar, host='example.com').status, 403)
            with mock.patch.object(feed, 'wait', side_effect=[*versions, BrokenPipeError]):
                old = dh.get('/events?repo=two', self.jar)
            with mock.patch.object(feed, 'wait', side_effect=[*versions, BrokenPipeError]):
                new = dh.feed_socket(self.jar, '/ws/feed?repo=two')
        self.assertEqual(old.status, 200)
        self.assertEqual(new.status, 101)
        self.assertEqual(new.headers['Sec-WebSocket-Accept'], 's3pPLMBiTxaQ9kYGzzhZRbK+xOo=')
        expected = []
        for frame in old.text.strip().split('\n\n'):
            event, body = frame.splitlines()
            expected.append([event.removeprefix('event: '), json.loads(body.removeprefix('data: '))])
        self.assertEqual([kind for kind, _ in expected], ['snapshot', 'panel', 'updated'])
        self.assertEqual([json.loads(msg) for msg in dh.feed_messages(new)], expected)
        self.assertEqual(feed.followers, 0)

    def test_socket_close_releases_follower_after_ping_without_waiting_for_failed_write(self):
        feed = dh.ds.Feed(dh.OUT)
        server, client = socket.socketpair()
        with server, client, mock.patch.object(dh.ds, 'FEED', [feed]):
            headers = ''.join(f'{k}: {v}\r\n' for k, v in dh.feed_headers())
            client.sendall(f'GET /ws/feed HTTP/1.1\r\n{headers}Cookie: {self.jar.header()}\r\n\r\n'.encode())
            wait = feed.wait

            def wake(version, timeout):
                if version is not None:
                    client.sendall(next(frames))
                return wait(version, 0)

            # Masked Ping ("x") and Close at successive feed wakeups.
            frames = iter([b'\x89\x81abcd\x19', b'\x88\x80abcd'])
            feed.wait = wake
            dh.ds.Handler(server, ('127.0.0.1', 50000), dh.SERVER, directory=dh.OUT)
            server.close()
            with client.makefile('rb') as reader:
                response = reader.read()
            self.assertIn(b'\x8a\x01x', response)
            self.assertTrue(response.endswith(b'\x88\x00'))
            self.assertEqual(feed.followers, 0)

    def test_idle_feed_skips_background_parsing_and_refreshes_on_demand(self):
        # Bug it catches (#3548): Feed.run() parsed and serialized data.js in the background even with zero SSE
        # followers; idle updates must not parse, while GET /part, bench_tag(), and GET /events refresh synchronously
        # and keep last-good data on invalid input.
        def snap(v, runs_key):
            return 'window.DATA = ' + json.dumps({
                'updatedAt': f'2026-12-16T00:00:0{v}Z',
                'panels': {'bench': {'error': None, 'data': {
                    'repo': 'sample', 'repos': ['sample'], 'others': {}, 'runsKey': runs_key, 'v': v,
                }}},
            }) + ';\n'

        spy = _JsonSpy(json)
        with mock.patch.object(dh.ds, 'json', spy):
            feed, cond = self._start_feed('feed-idle', initial=snap(0, 'k0'))
            with mock.patch.object(dh.ds, 'FEED', [feed]):
                # After startup a feed without Self-heals sources sleeps until asked.
                initial = (spy.loads_count, spy.dumps_count)
                self._replace_data(feed, snap(1, 'k1'))
                self._replace_data(feed, snap(2, 'k2'))
                self.assertEqual((spy.loads_count, spy.dumps_count, feed.version), (*initial, 1),
                                 'zero-follower updates must not trigger background Feed parsing or serialization')

                # Direct GET /part synchronously refreshes to the newest snapshot and leaves Feed.run() idle.
                cond.idle.clear()
                r = dh.get('/part?repo=sample&tab=bench', self.jar)
                self.assertEqual((r.status, r.json()['panels']['bench']['data']['v'], feed.version), (200, 2, 2))
                self.assertTrue(cond.idle.wait(5), 'Feed.run() did not stay idle after GET /part refresh')

                # Another update while still idle is not parsed in the background; bench_tag() refreshes it on demand.
                before_bench = (spy.loads_count, spy.dumps_count)
                self._replace_data(feed, snap(3, 'k3'))
                self.assertEqual((spy.loads_count, spy.dumps_count, feed.version), (*before_bench, 2))
                cond.idle.clear()
                tag = dh.ds.bench_tag()
                self.assertEqual((json.loads(tag)['data']['runsKey'], feed.version), ('k3', 3))
                self.assertTrue(cond.idle.wait(5), 'Feed.run() did not stay idle after bench_tag() refresh')

                # Invalid data.js while idle is skipped in the background and retains last-good data for /part and /events.
                before_bad = (spy.loads_count, spy.dumps_count)
                self._replace_data(feed, 'window.DATA = {broken')
                self.assertEqual((spy.loads_count, spy.dumps_count, feed.version), (*before_bad, 3))
                r_bad = dh.get('/part?repo=sample&tab=bench', self.jar)
                self.assertEqual((r_bad.status, r_bad.json()['panels']['bench']['data']['v']), (200, 3))

                cond.idle.clear()
                s1, t1 = self._open_events(feed, limit=1)
                ev1, body1 = s1.frames.get(timeout=5)
                t1.join(5)
                self.assertEqual((ev1, body1['panels']['bench']['data']['v'], body1['revs'], body1['revsRun']),
                                 ('snapshot', 3, {'bench': 3}, feed.revs_run))
                self.assertTrue(cond.idle.wait(5), 'Feed.run() did not return to idle after SSE follower disconnected')

                # Repairing data.js while idle skips background parsing; subscribing parses it once and refreshes.
                before_ok = (spy.loads_count, spy.dumps_count)
                self._replace_data(feed, snap(4, 'k4'))
                self.assertEqual((spy.loads_count, spy.dumps_count, feed.version), (*before_ok, 3))
                cond.idle.clear()
                s2, t2 = self._open_events(feed, limit=1)
                ev2, body2 = s2.frames.get(timeout=5)
                t2.join(5)
                self.assertEqual((ev2, body2['panels']['bench']['data']['v'], body2['revs'], body2['revsRun']),
                                 ('snapshot', 4, {'bench': 4}, feed.revs_run))
                self.assertTrue(cond.idle.wait(5), 'Feed.run() did not return to idle after second SSE follower left')
                self.assertEqual(spy.loads_count - before_ok[0], 1, 'subscribe + woken run() must parse data.js once')

    def test_feed_reconnect_preserves_revs_revs_run_and_held_panel_timing(self):
        # Bug it catches (#3548): reconnecting SSE followers after an idle pause must keep revsRun, advance panel revs
        # monotonically across disappearance and return, hold fast updates for SEND_GAP and release the newest data,
        # and still enforce MAX_FOLLOWERS.
        now = [100.0]
        clock = _ClockProxy(time, now)
        with mock.patch.object(dh.ds, 'time', clock):
            feed, cond = self._start_feed('feed-revs')
            with mock.patch.object(dh.ds, 'FEED', [feed]):
                self._replace_data(feed, 'window.DATA = {"updatedAt":"t1","panels":{"a":1,"b":1}};\n')
                s1, t1 = self._open_events(feed, limit=2)
                ev1, snap1 = s1.frames.get(timeout=5)
                self.assertEqual((ev1, snap1['panels'], snap1['revs']), ('snapshot', {'a': 1, 'b': 1}, {'a': 1, 'b': 1}))
                run_id = snap1['revsRun']
                self.assertEqual(run_id, feed.revs_run)

                # While follower 1 is connected, panel `a` disappears; Feed.run() delivers the update and then idles
                # once follower 1 disconnects.
                cond.idle.clear()
                self._replace_data(feed, 'window.DATA = {"updatedAt":"t2","panels":{"b":1}};\n')
                self.assertEqual(s1.frames.get(timeout=5), ('updated', {'updatedAt': 't2'}))
                t1.join(5)
                self.assertEqual(feed.followers, 0)
                self.assertTrue(cond.idle.wait(5), 'Feed.run() did not idle after follower 1 disconnected')

                # While idle, panel `a` returns with its original value; nothing parses until follower 2 subscribes,
                # and when it does `a` gets rev 2 (never reusing rev 1) under the same revsRun.
                self._replace_data(feed, 'window.DATA = {"updatedAt":"t3","panels":{"a":1,"b":1}};\n')
                self.assertEqual(feed.version, 2)
                now[0] = 102.0
                s2, t2 = self._open_events(feed, limit=4)
                ev2, snap2 = s2.frames.get(timeout=5)
                self.assertEqual((ev2, snap2['panels'], snap2['revs'], snap2['revsRun']),
                                 ('snapshot', {'a': 1, 'b': 1}, {'a': 2, 'b': 1}, run_id))

                # MAX_FOLLOWERS cap still refuses excess SSE connections with 503.
                with mock.patch.object(dh.ds, 'MAX_FOLLOWERS', 1):
                    cap = dh.get('/events', self.jar)
                self.assertEqual((cap.status, feed.followers), (503, 1))

                # Two updates within SEND_GAP hold panel `a`, then release only its newest value once SEND_GAP passes.
                now[0] = 102.2
                self._replace_data(feed, 'window.DATA = {"updatedAt":"t4","panels":{"a":2,"b":1}};\n')
                self.assertEqual(s2.frames.get(timeout=5), ('updated', {'updatedAt': 't4'}))

                now[0] = 102.5
                self._replace_data(feed, 'window.DATA = {"updatedAt":"t5","panels":{"a":3,"b":1}};\n')
                self.assertEqual(s2.frames.get(timeout=5), ('updated', {'updatedAt': 't5'}))

                now[0] = 103.0
                self.assertEqual(s2.frames.get(timeout=5),
                                 ('panel', {'id': 'a', 'part': 3, 'rev': 4, 'updatedAt': 't5'}))
                t2.join(5)
                self.assertEqual(feed.followers, 0)

    def test_events_stream_scopes_incremental_panel_events_per_client_repo(self):
        # Bug it catches (#3550): Handler.events() sent incremental panel events without the follower's active ?repo=,
        # leaking other projects' parts and full Self-heals history over SSE.
        def snap(at, q_s, q_w, w_model, h_n):
            payload = {'updatedAt': at, 'panels': {
                'board': {'error': None, 'data': {
                    'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': q_s}],
                    'others': {'widgetshop': {'repo': 'widgetshop', 'queue': [{'issue': q_w}]}},
                }},
                'rules': {'error': None, 'data': {
                    'repo': 'sample', 'repos': ['sample', 'widgetshop'],
                    'prices': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}},
                    'others': {'widgetshop': {'repo': 'widgetshop', 'prices': {'overrides': {'m1': {'name': w_model}}, 'names': {}}}},
                }},
                'declined': {'error': None, 'data': {
                    'lines': [{'id': f'l{h_n}'}],
                    'heals': [{'repo': 'sample', 'entries': [{'id': f'e{i}'} for i in range(h_n)], 'dropped': [{'id': 'old'}]}],
                }},
            }}
            return f'window.DATA = {json.dumps(payload)};\n'

        now = [200.0]
        with mock.patch.object(dh.ds, 'time', _ClockProxy(time, now)):
            feed, _cond = self._start_feed('feed-scoped')
            with mock.patch.object(dh.ds, 'FEED', [feed]):
                self._replace_data(feed, snap('t1', 1, 10, 'Beta', 1))
                s1, t1 = self._open_events(feed, limit=4, path='/events?repo=sample')
                s2, t2 = self._open_events(feed, limit=4, path='/events?repo=widgetshop')
                self.assertEqual(s1.frames.get(timeout=5)[0], 'snapshot')
                self.assertEqual(s2.frames.get(timeout=5)[0], 'snapshot')
                now[0] = 202.0
                self._replace_data(feed, snap('t2', 2, 20, 'Beta Two', 2))
                got1 = {b['id']: b['part']['data'] for _e, b in (s1.frames.get(timeout=5) for _ in range(3))}
                got2 = {b['id']: b['part']['data'] for _e, b in (s2.frames.get(timeout=5) for _ in range(3))}
                t1.join(5)
                t2.join(5)
                self.assertEqual((got1['board']['repo'], got1['board']['queue'], got1['board']['others']), ('sample', [{'issue': 2}], {}))
                self.assertEqual((got2['board']['repo'], got2['board']['queue'], got2['board']['others']), ('widgetshop', [{'issue': 20}], {}))
                self.assertEqual((got1['rules']['repo'], got1['rules']['others'], got1['rules']['modelNames']['widgetshop']['overrides']['m1']['name']),
                                 ('sample', {}, 'Beta Two'))
                self.assertEqual((got2['rules']['repo'], got2['rules']['others'], got2['rules']['modelNames']['sample']['overrides']['m1']['name']),
                                 ('widgetshop', {}, 'Alpha'))
                for g in (got1, got2):
                    self.assertNotIn('heals', g['declined'])
                    self.assertEqual(g['declined']['healsSummary'], {'active': 2, 'byRepo': {'sample': 2}})

    def test_remote_part_uses_host_checkout_and_tags_test_failures(self):
        # Only the real dashboard.sh handoff checks quoting and panel projection for a remote-only main.
        remote = os.path.join(dh.M, 'not here')
        with mock.patch.object(dh, 'HM', os.path.join(dh.M, 'engine')):
            dh.host_file([{'repo': 'sample', 'main': remote, 'ledger': dh.L}])
            dh.write(os.path.join(dh.BIN, 'ssh'), dh.SSH_STUB.replace('"F/', f'"{dh.F}/'), 0o755)
            data = {'tests': {'files': [{'file': 'a.test.sh', 'failures': [{'issue': 7, 'tailId': 'a' * 64}]}]}}
            dh.write(os.path.join(dh.HM, 'conveyor', 'conveyor.sh'),
                     f'test "$*" = "snapshot --part tests" || exit 2\necho \'{json.dumps(data)}\'\n', 0o755)
            meta = json.dumps({'repo': 'sample', 'repoUrl': 'https://example.com/project'})
            part = dh.ds._feed.fetch_part(dh.OUT, 'sample', 'tests', meta)
            self.assertIn(f"CONVEYOR_MAIN='{remote}'", dh.read(os.path.join(dh.F, 'ssh-calls')))
            self.assertEqual(part['tests']['files'][0]['failures'][0]['url'], 'https://example.com/project/issues/7')

    def test_standalone_snapshot_merges_remote_lists_without_a_part_server(self):
        # The export crosses Node, dashboard.sh and remote snapshot projection before either renderer reads it.
        with mock.patch.object(dh, 'HM', os.path.join(dh.M, 'engine')):
            dh.host_file([{'repo': 'sample', 'main': os.path.join(dh.M, 'remote only'), 'ledger': dh.L}])
            dh.write(os.path.join(dh.BIN, 'ssh'), dh.SSH_STUB.replace('"F/', f'"{dh.F}/'), 0o755)
            full = {'tests': {'files': [{'file': 'a.test.sh'}]}, 'selfheals': {'entries': [{'id': 'h1'}]}}
            dh.write(os.path.join(dh.HM, 'conveyor', 'conveyor.sh'),
                     f'test "$*" = snapshot || exit 2\necho \'{json.dumps(full)}\'\n', 0o755)
            panels = {'tests': {'data': {'repo': 'sample', 'testsRev': 't', 'tests': None}},
                      'declined': {'data': {'healParts': [{'repo': 'sample', 'rev': 'h'}]}}}
            path = os.path.join(dh.OUT, 'data.js')
            dh.write(path, 'window.DASH = ' + json.dumps({'panels': panels}) + ';\n')
            js = "import {snapshot} from './mockup-diff.mjs'; console.log(snapshot(process.argv[1]))"
            raw = subprocess.check_output(['node', '--input-type=module', '-e', js, path], cwd=dh.SCRIPTS,
                                          env=dict(os.environ, CONVEYOR_DASHBOARD_DIR=dh.OUT), text=True)
            out = json.loads(raw.strip().removeprefix('window.DASH = ').removesuffix(';'))['panels']
            self.assertEqual(out['tests']['data']['tests']['files'][0]['file'], 'a.test.sh')
            self.assertEqual(out['declined']['data']['heals'][0]['entries'][0]['id'], 'h1')
            self.assertNotIn('testsRev', out['tests']['data'])
            self.assertNotIn('healParts', out['declined']['data'])

    def _wait_heals(self, feed, count):
        with feed.cond:
            self.assertTrue(feed.cond.wait_for(lambda: feed.heals_build >= count, 5))

    def test_heals_first_open_never_waits_for_a_changed_project_even_after_restart(self):
        directory = os.path.join(dh.TOP, 'heals')
        os.makedirs(directory)
        sources = [{'repo': repo, 'rev': 'a', 'readAt': '2026-12-17T00:00:01Z'} for repo in ('sample', 'other')]
        panels = {'board': {'data': {'repo': 'sample', 'repos': ['sample', 'other']}},
                  'declined': {'data': {'healParts': sources}}}
        calls = []
        entered = {x['repo']: threading.Event() for x in sources}
        release = threading.Event()

        def fetch(directory, repo, tab, arg):
            rev = json.loads(arg)['rev']
            calls.append((repo, rev))
            entered[repo].set()
            if not release.wait(5):
                raise ValueError('GET waited for the build machine')
            return {'repo': repo, 'entries': [{'id': rev, 'finding': 'x' * 800000}]}

        # A direct helper call misses HTTP serialization and the first disk read after a server restart.
        def get():
            with contextlib.closing(http.client.HTTPConnection(*server.server_address, timeout=3)) as conn:
                start = time.monotonic()
                conn.request('GET', '/part?repo=sample&tab=heals', headers={'Cookie': self.jar.header()})
                response = conn.getresponse()
                body = response.read()
                elapsed = time.monotonic() - start
            if response.status == 202:
                return None
            self.assertEqual(response.status, 200, body[:100])
            self.assertLess(elapsed, 0.5)
            self.assertGreaterEqual(len(body), 1600000)
            print(f'Self-heals {len(body)} bytes, {elapsed:.4f} s')
            return json.loads(body)['panels']['declined']['data']['heals']

        for rev in ('b', 'c'):
            feed = dh.ds.Feed(directory)
            if rev == 'c':
                sources[0].update(rev=rev, readAt='2026-12-17T00:00:03Z')
            self._replace_data(feed, json.dumps({'panels': panels}))
            with mock.patch.object(dh.ds, 'FEED', [feed]), mock.patch.object(dh.ds._feed, 'fetch_part', fetch), \
                    dh.ds.Server(('127.0.0.1', 0), functools.partial(dh.ds.Handler, directory=directory)) as server:
                listener = threading.Thread(target=server.serve_forever, args=(0.01,))
                runner = threading.Thread(target=feed.run)
                listener.start()
                runner.start()
                try:
                    if rev == 'b':
                        self.assertTrue(entered['other'].wait(3) and entered['sample'].wait(3))
                        self.assertIsNone(get())
                        release.set()
                        self._wait_heals(feed, 2)
                        release.clear()
                        entered['sample'].clear()
                        sources[0].update(rev=rev, readAt='2026-12-17T00:00:02Z')
                        self._replace_data(feed, json.dumps({'panels': panels}))
                    self.assertTrue(entered['sample'].wait(3))
                    old = get()
                    self.assertEqual([r['entries'][0]['id'] for r in old], ['a' if rev == 'b' else 'b', 'a'])
                    self.assertNotEqual(old[0]['readAt'], sources[0]['readAt'])
                    before = feed.scope_ranks['declined', 'heals']
                    release.set()
                    self._wait_heals(feed, 3 if rev == 'b' else 1)
                    self.assertGreater(feed.scope_ranks['declined', 'heals'], before)
                    self.assertEqual(get()[0]['entries'][0]['id'], rev)
                finally:
                    release.set()
                    feed.stop()
                    runner.join(5)
                    server.shutdown()
                    listener.join(5)
                    release.clear()
                    entered['sample'].clear()
        self.assertCountEqual(calls, [('sample', 'a'), ('other', 'a'), ('sample', 'b'), ('sample', 'c')])

    def test_partial_heals_reports_missing_project_and_dates_kept_rows_after_failure(self):
        feed, _ = self._start_feed('partial-heals')
        sources = [{'repo': r, 'rev': 'a'} for r in ('sample', 'other')]
        panels = {'board': {'data': {'repo': 'sample', 'repos': ['sample', 'other']}},
                  'declined': {'data': {'healParts': sources}}}
        path = '/part?repo=other&tab=heals'
        release = threading.Event()

        def fetch(directory, repo, tab, arg):
            if repo == 'other':
                if not release.wait(5):
                    raise ValueError('GET waited for the missing project')
                raise ValueError('other offline')
            if json.loads(arg)['rev'] == 'b':
                raise ValueError('sample offline')
            return {'repo': repo, 'entries': [{'id': 'old'}]}

        with mock.patch.object(dh.ds, 'FEED', [feed]), mock.patch.object(dh.ds._feed, 'fetch_part', fetch):
            self._replace_data(feed, json.dumps({'panels': panels}))
            feed.look()
            try:
                self._wait_heals(feed, 1)
                partial = dh.get(path, self.jar)
                data = partial.json()['panels']['declined']['data']
                self.assertEqual(data['healsMissing'], [{'repo': 'other', 'error': None}])
                self.assertEqual(data['heals'][0]['repo'], 'sample')
                started = time.time()
                cached = dh.get(path, self.jar, headers=[('If-None-Match', partial.headers['ETag'])])
                self.assertEqual(cached.status, 304)
                self.assertGreater(int(cached.headers['X-Answered-At']), started)
            finally:
                release.set()
            self._wait_heals(feed, 2)
            sources[0]['rev'] = 'b'
            self._replace_data(feed, json.dumps({'panels': panels}))
            feed.look()
            self._wait_heals(feed, 3)
            started = time.time()
            failed = dh.get(path, self.jar)
            self.assertEqual(failed.status, 200)
            self.assertGreater(int(failed.headers['X-Answered-At']), started)
            self.assertIn('sample offline', failed.json()['refreshError'])
            self.assertIn('other offline', failed.json()['panels']['declined']['data']['healsMissing'][0]['error'])

    def test_compact_feed_builds_missing_parts_once_and_never_inlines_output(self):
        panels = {'tests': {'data': {'repo': 'sample', 'repos': ['sample'], 'testsRev': 'r1', 'tests': None}},
                  'declined': {'data': {'healParts': [{'repo': 'sample', 'rev': 'h1'}],
                                        'healsSummary': {'active': 1, 'byRepo': {'sample': 1}}}}}
        feed, _ = self._start_feed('compact')

        def fetch(directory, repo, tab, arg):
            if tab == 'output':
                return {'text': 'action output'}
            if tab == 'heals':
                return {'repo': repo, 'entries': [{'id': 'a'}]}
            return {'repo': repo, 'tests': {'files': []}, 'testActions': {'actions': []}, 'testMap': {}}

        path = '/part?repo=sample&tab='
        with mock.patch.object(dh.ds, 'FEED', [feed]), mock.patch.object(dh.ds._feed, 'fetch_part', side_effect=fetch) as build:
            self._replace_data(feed, json.dumps({'panels': panels}))
            feed.look()
            self._wait_heals(feed, 1)
            version = feed.version
            self.assertEqual(dh.get(path + 'tests', self.jar).status, 202)
            self.assertGreater(feed.wait(version, 5)[0], version)
            first = dh.get(path + 'tests', self.jar)
            self.assertEqual(first.json()['panels']['tests']['data']['tests']['files'], [])
            self.assertEqual(dh.get(path + 'tests', self.jar).body, first.body)
            self.assertEqual(dh.get(path + 'tests', self.jar, headers=[('If-None-Match', first.headers['ETag'])]).status, 304)
            self.assertEqual(build.call_count, 2)  # Self-heals warmed before the first GET.
            heals = dh.get(path + 'heals', self.jar)
            self.assertEqual(heals.json()['panels']['declined']['data']['heals'][0]['entries'], [{'id': 'a'}])
            # A batch retry must see a later host read even when no entry changed.
            now = '2026-12-17T00:00:02Z'
            panels['declined']['data']['healParts'][0]['readAt'] = now
            self._replace_data(feed, 'window.DATA = ' + json.dumps({'panels': panels}) + ';\n')
            again = dh.get(path + 'heals', self.jar, headers=[('If-None-Match', heals.headers['ETag'])])
            self.assertEqual(again.status, 200)
            self.assertNotEqual(again.headers['ETag'], heals.headers['ETag'])
            self.assertEqual(again.json()['panels']['declined']['data']['heals'][0]['readAt'], now)
            # An open page needs the same confirmation as a reload without fetching the entries again.
            event = feed.events.event('panel', 'declined').decode()
            compact = json.loads(event.split('data: ', 1)[1])['part']['data']
            self.assertEqual(compact['healParts'][0]['readAt'], now)
            self.assertEqual(dh.get(path + 'tests&output=aaaaaaaaaaaa', self.jar).json()['text'], 'action output')
            self.assertEqual(dh.get(path + 'tests&output=../bad', self.jar).status, 400)
            self.assertEqual(build.call_count, 3)

    def test_restart_serves_old_tests_during_one_build_without_blocking_heals_or_other_projects(self):
        panels = {'tests': {'data': {'repo': 'sample', 'repos': ['sample', 'other'], 'testsRev': 'a',
                                    'others': {'other': {'repo': 'other', 'testsRev': 'a'}}}},
                  'declined': {'data': {'healParts': [{'repo': 'sample', 'rev': 'h'}]}}}
        feed, _ = self._start_feed('kept')
        entered, release = threading.Event(), threading.Event()
        builds = []

        def fetch(directory, repo, tab, arg):
            if tab == 'heals':
                return {'repo': repo, 'entries': []}
            rev = json.loads(arg)['rev']
            builds.append((repo, rev))
            if rev == 'b':
                entered.set()
                if not release.wait(5):
                    raise ValueError('request waited for the Tests build')
            return {'repo': repo, 'tests': {'files': [rev]}, 'testActions': None, 'testMap': None}

        path = '/part?repo=sample&tab=tests'
        wall = [time.time()]
        feeds = [feed]
        with mock.patch.object(dh.ds, 'FEED', feeds), mock.patch.object(dh.ds._feed, 'fetch_part', fetch), \
                mock.patch.object(dh.ds._feed, 'time', _ClockProxy(time, [0], wall)):
            self._replace_data(feed, json.dumps({'panels': panels}))
            feed.look()
            self._wait_heals(feed, 1)
            version = feed.version
            self.assertEqual(dh.get(path, self.jar).status, 202)
            self.assertGreater(feed.wait(version, 5)[0], version)
            feeds[0] = feed = dh.ds.Feed(os.path.dirname(feed.path))
            panels['tests']['data']['testsRev'] = 'b'
            self._replace_data(feed, json.dumps({'panels': panels}))
            wall[0] += 59
            old = dh.get(path, self.jar)
            self.assertEqual(old.json()['panels']['tests']['data']['tests']['files'], ['a'])
            # A browser revalidating current rows after the revision changes needs the new delay on the 304.
            cached = dh.get(path, self.jar, headers=[('If-None-Match', old.headers['ETag'])])
            self.assertEqual(cached.status, 304)
            self.assertEqual(cached.headers['Retry-After'], old.headers['Retry-After'])
            self.assertEqual(builds, [('sample', 'a')])
            stream, _ = self._open_events(feed, limit=3)
            _, snap = stream.frames.get(timeout=5)
            wall[0] += 2
            try:
                self.assertEqual(dh.get(path, self.jar).body, old.body)
                self.assertTrue(entered.wait(5))
                self.assertEqual(dh.get(path, self.jar).body, old.body)
                self.assertEqual(dh.get('/part?repo=sample&tab=heals', self.jar).status, 200)
                self.assertEqual(dh.get('/part?repo=other&tab=tests', self.jar).status, 202)
                _, other = stream.frames.get(timeout=5)
                self.assertEqual(other['partRevs']['sample'], snap['partRevs']['tests']['sample'])
                self.assertFalse(release.is_set())
            finally:
                release.set()
            kind, event = stream.frames.get(timeout=5)
            self.assertEqual((kind, event['id']), ('panel', 'tests'))
            self.assertGreater(event['partRevs']['sample'], other['partRevs']['sample'])
            new = dh.get(path, self.jar, headers=[('If-None-Match', old.headers['ETag'])])
            self.assertEqual(new.json()['panels']['tests']['data']['tests']['files'], ['b'])
            self.assertEqual(builds, [('sample', 'a'), ('sample', 'b'), ('other', 'a')])

    def test_tests_timeout_keeps_rows_and_schedules_retry_even_on_a_cold_read(self):
        data = {'repo': 'sample', 'repos': ['sample'], 'testsRev': 'a'}
        feed, _ = self._start_feed('timeout')
        path = '/part?repo=sample&tab=tests'
        wall = [time.time()]
        timeout = subprocess.TimeoutExpired('dashboard.sh', 90)
        rows = {'repo': 'sample', 'tests': {'files': ['old']}, 'testActions': None, 'testMap': None}
        with mock.patch.object(dh.ds, 'FEED', [feed]), mock.patch.object(dh.ds._feed, 'fetch_part', side_effect=[timeout, rows, timeout]), \
                mock.patch.object(dh.ds._feed, 'time', _ClockProxy(time, [0], wall)):
            def build():
                self._replace_data(feed, json.dumps({'panels': {'tests': {'data': data}}}))
                feed.look()
                version = feed.version
                dh.get(path, self.jar)
                self.assertGreater(feed.wait(version, 5)[0], version)

            build()
            cold = dh.get(path, self.jar)
            self.assertEqual(cold.status, 502)
            wall[0] += int(cold.headers['Retry-After'])
            build()
            old = dh.get(path, self.jar)
            data['testsRev'] = 'b'
            wall[0] += 61
            build()
            kept = dh.get(path, self.jar, headers=[('If-None-Match', old.headers['ETag'])])
            self.assertEqual(kept.status, 200)
            self.assertEqual(kept.json()['panels'], old.json()['panels'])
            self.assertIn('timed out', kept.json()['refreshError'])
            self.assertGreaterEqual(int(kept.headers['Retry-After']), 60)

    def test_part_tab_board_returns_only_board_while_overview_keeps_board_and_rules(self):
        # Bug it catches (#3626): /pulse had to ask for GET /part?tab=overview (board + rules) and discard rules;
        # tab=board must return only board (even when rules lacks the project) without changing tab=overview.
        def snap(include_widget_rules):
            rules_others = {'widgetshop': {'repo': 'widgetshop', 'prices': {'names': {}}}} if include_widget_rules else {}
            payload = {'updatedAt': '2026-12-17T00:00:00Z', 'panels': {
                'board': {'error': None, 'data': {
                    'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': 1}],
                    'others': {'widgetshop': {'repo': 'widgetshop', 'queue': [{'issue': 42}]}},
                }},
                'rules': {'error': None, 'data': {
                    'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'prices': {'names': {}},
                    'others': rules_others,
                }},
            }}
            return f'window.DATA = {json.dumps(payload)};\n'

        feed, _cond = self._start_feed('feed-part-board', initial=snap(True))
        with mock.patch.object(dh.ds, 'FEED', [feed]):
            r_board = dh.get('/part?repo=widgetshop&tab=board', self.jar)
            self.assertEqual(r_board.status, 200)
            self.assertEqual(list(r_board.json()['panels'].keys()), ['board'])
            self.assertEqual(r_board.json()['panels']['board']['data'], {
                'repo': 'widgetshop', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': 42}], 'others': {},
            })

            r_over = dh.get('/part?repo=widgetshop&tab=overview', self.jar)
            self.assertEqual(r_over.status, 200)
            self.assertEqual(sorted(r_over.json()['panels'].keys()), ['board', 'rules'])

            # Missing project still returns 404 for tab=board.
            self.assertEqual(dh.get('/part?repo=ghost&tab=board', self.jar).status, 404)

            # Even when rules lacks widgetshop, tab=board succeeds while tab=overview still returns 404.
            self._replace_data(feed, snap(False))
            self.assertEqual(dh.get('/part?repo=widgetshop&tab=board', self.jar).status, 200)
            self.assertEqual(dh.get('/part?repo=widgetshop&tab=overview', self.jar).status, 404)

    @staticmethod
    def _part_snap(at, issue):
        payload = {'updatedAt': at, 'panels': {
            'board': {'error': None, 'data': {
                'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': 1}],
                'others': {'widgetshop': {'repo': 'widgetshop', 'queue': [{'issue': issue}]}},
            }},
            'rules': {'error': None, 'data': {
                'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'prices': {'names': {}},
                'others': {'widgetshop': {'repo': 'widgetshop', 'prices': {'names': {}}}},
            }},
        }}
        return f'window.DATA = {json.dumps(payload)};\n'

    @staticmethod
    def _want_part(at, issue, tabs):
        panels = {}
        if 'board' in tabs:
            panels['board'] = {'error': None, 'data': {
                'repo': 'widgetshop', 'queue': [{'issue': issue}], 'repos': ['sample', 'widgetshop'], 'others': {},
            }}
        if 'rules' in tabs:
            panels['rules'] = {'error': None, 'data': {
                'repo': 'widgetshop', 'prices': {'names': {}}, 'repos': ['sample', 'widgetshop'], 'others': {},
            }}
        return json.dumps({'panels': panels, 'updatedAt': at}, separators=(',', ':')).encode()

    def test_part_caches_compact_plain_and_gzip_per_feed_version(self):
        # Bug it catches (#3648): json_reply() and GET /part emitted spaced JSON and re-ran part_of() and
        # gzip.compress() on every request; repeated plain and gzip requests on the same feed version must reuse
        # compact cached bytes with fresh X-Answered-At and Cache-Control: no-store, and evict when data.js advances.
        me = dh.get('/me', self.jar)
        self.assertEqual((me.status, me.body), (200, json.dumps(me.json(), separators=(',', ':')).encode()),
                         'json_reply() must emit compact JSON without spaces')

        t0 = math.floor(time.time())
        wall, gz_spy, part_calls = [t0], _GzipSpy(gzip), []
        real_part_of = dh.ds.part_of

        def counted_part_of(panels, repo, tab):
            part_calls.append((repo, tab))
            return real_part_of(panels, repo, tab)

        accept_gz = [('Accept-Encoding', 'gzip')]
        feed, _cond = self._start_feed('feed-part-cache', initial=self._part_snap('2026-12-17T00:00:01Z', 42))
        with (mock.patch.object(dh.ds, 'FEED', [feed]),
              mock.patch.object(dh.ds, 'part_of', counted_part_of),
              mock.patch.object(dh.ds, 'gzip', gz_spy),
              mock.patch.object(dh.ds, 'time', _ClockProxy(time, [100.0], wall))):
            want_v1 = self._want_part('2026-12-17T00:00:01Z', 42, ('board',))

            # Plain request 1 populates plain cache; plain request 2 reuses it with a fresh X-Answered-At.
            p1 = dh.get('/part?repo=widgetshop&tab=board', self.jar)
            self.assertEqual((p1.status, p1.body, p1.headers.get('Content-Encoding'),
                              p1.headers.get_all('Cache-Control'), p1.headers.get('X-Answered-At')),
                             (200, want_v1, None, ['no-store'], str(t0)))
            wall[0] = t0 + 1
            p2 = dh.get('/part?repo=widgetshop&tab=board', self.jar)
            self.assertEqual((p2.status, p2.body, p2.headers.get_all('Cache-Control'), p2.headers.get('X-Answered-At')),
                             (200, want_v1, ['no-store'], str(t0 + 1)))
            self.assertEqual((len(part_calls), gz_spy.compress_count), (1, 0))

            # Gzip request 1 reuses cached plain bytes and compresses once; gzip request 2 reuses cached gzip bytes.
            wall[0] = t0 + 2
            g1 = dh.get('/part?repo=widgetshop&tab=board', self.jar, headers=accept_gz)
            self.assertEqual((g1.status, g1.headers.get('Content-Encoding'), gzip.decompress(g1.body),
                              g1.headers.get_all('Cache-Control'), g1.headers.get('X-Answered-At')),
                             (200, 'gzip', want_v1, ['no-store'], str(t0 + 2)))
            wall[0] = t0 + 3
            g2 = dh.get('/part?repo=widgetshop&tab=board', self.jar, headers=accept_gz)
            self.assertEqual((g2.status, g2.headers.get('Content-Encoding'), g2.body,
                              g2.headers.get_all('Cache-Control'), g2.headers.get('X-Answered-At')),
                             (200, 'gzip', g1.body, ['no-store'], str(t0 + 3)))
            self.assertEqual((len(part_calls), gz_spy.compress_count), (1, 1))

            # Advancing data.js replaces Events and evicts prior cached plain/gzip bytes automatically.
            old_events = feed.events
            self._replace_data(feed, self._part_snap('2026-12-17T00:00:02Z', 99))
            want_v2 = self._want_part('2026-12-17T00:00:02Z', 99, ('board',))
            wall[0] = t0 + 4
            p3 = dh.get('/part?repo=widgetshop&tab=board', self.jar)
            g3 = dh.get('/part?repo=widgetshop&tab=board', self.jar, headers=accept_gz)
            g4 = dh.get('/part?repo=widgetshop&tab=board', self.jar, headers=accept_gz)
            self.assertIsNot(feed.events, old_events)
            self.assertEqual((p3.status, p3.body, g3.status, gzip.decompress(g3.body), g4.body),
                             (200, want_v2, 200, want_v2, g3.body))
            self.assertEqual((len(part_calls), gz_spy.compress_count), (2, 2))

    def test_part_cache_gzip_first_and_never_caches_404(self):
        # Bug it catches (#3648): a gzip-first GET /part must share its compact plain bytes with later plain requests,
        # while auth checks stay enforced and failed 404 lookups are never stored in Events.parts.
        gz_spy, part_calls = _GzipSpy(gzip), []
        real_part_of = dh.ds.part_of

        def counted_part_of(panels, repo, tab):
            part_calls.append((repo, tab))
            return real_part_of(panels, repo, tab)

        feed, _cond = self._start_feed('feed-part-miss', initial=self._part_snap('2026-12-17T00:00:01Z', 42))
        with (mock.patch.object(dh.ds, 'FEED', [feed]),
              mock.patch.object(dh.ds, 'part_of', counted_part_of),
              mock.patch.object(dh.ds, 'gzip', gz_spy)):
            want_over = self._want_part('2026-12-17T00:00:01Z', 42, ('board', 'rules'))
            go = dh.get('/part?repo=widgetshop&tab=overview', self.jar, headers=[('Accept-Encoding', 'gzip')])
            po = dh.get('/part?repo=widgetshop&tab=overview', self.jar)
            self.assertEqual((go.status, gzip.decompress(go.body), po.status, po.body), (200, want_over, 200, want_over))
            self.assertEqual((len(part_calls), gz_spy.compress_count), (1, 1))

            self.assertEqual(dh.get('/part?repo=widgetshop&tab=overview').status, 401)
            self.assertEqual(dh.get('/part?repo=ghost&tab=board', self.jar).status, 404)
            self.assertEqual(dh.get('/part?repo=ghost&tab=board', self.jar).status, 404)
            self.assertEqual(len(part_calls), 3)
            self.assertFalse(any(k[0] == 'ghost' for k in feed.events.parts))

    def test_part_cache_serializes_concurrent_requests_for_same_key(self):
        # Bug it catches (#3648): concurrent GET /part requests for the same (repo, tab) on a cold feed version must
        # contend on Events.part_lock so part_of() and gzip.compress() run once instead of racing.
        raw = 'window.DATA = ' + json.dumps({
            'updatedAt': '2026-12-17T00:00:01Z',
            'panels': {'board': {'error': None, 'data': {'repo': 'sample', 'repos': ['sample'], 'others': {}}}},
        }) + ';\n'
        feed, _cond = self._start_feed('feed-part-race', initial=raw)
        feed.look()
        ev = feed.events
        entered, contended, release = threading.Event(), threading.Event(), threading.Event()
        real_lock, real_part_of = ev.part_lock, dh.ds.part_of
        gz_spy, part_calls, results = _GzipSpy(gzip), [], []

        class _ContendLock:
            def __enter__(self):
                if not real_lock.acquire(blocking=False):
                    contended.set()
                    real_lock.acquire()
                return self

            def __exit__(self, *exc):
                real_lock.release()

        def slow_part_of(panels, repo, tab):
            part_calls.append((repo, tab))
            entered.set()
            release.wait(10)
            return real_part_of(panels, repo, tab)

        ev.part_lock = _ContendLock()

        def worker():
            results.append(dh.get('/part?repo=sample&tab=board', self.jar, headers=[('Accept-Encoding', 'gzip')]))

        with (mock.patch.object(dh.ds, 'FEED', [feed]),
              mock.patch.object(dh.ds, 'part_of', slow_part_of),
              mock.patch.object(dh.ds, 'gzip', gz_spy)):
            t1, t2 = threading.Thread(target=worker), threading.Thread(target=worker)
            try:
                t1.start()
                self.assertTrue(entered.wait(10), 'first GET /part never entered part_of()')
                t2.start()
                self.assertTrue(contended.wait(10), 'second GET /part never contended on part_lock')
            finally:
                release.set()
                t1.join(10)
                t2.join(10)
        self.assertEqual((len(results), [r.status for r in results], results[0].body == results[1].body,
                          len(part_calls), gz_spy.compress_count),
                         (2, [200, 200], True, 1, 1))


if __name__ == '__main__':
    unittest.main()
