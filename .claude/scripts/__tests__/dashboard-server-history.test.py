# SPDX-License-Identifier: Apache-2.0
"""GET /history's patches and stream ledger-key cache (dashboard_server_history.py and dashboard_server_base.py, run in
dashboard_server.py's namespace, loaded here by dashboard_handlers.py): what a patch carries, singleflight patch
building, and cached ledger_key() reuse and invalidation."""
import builtins
import gzip
import http.client
import io
import json
import os
import re
import shutil
import tempfile
import threading
import time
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

    def test_json_equal_strict_edge_cases(self):
        # Bug it catches: replacing double json.dumps() verification with Python == would miss dict key order,
        # True vs 1, False vs 0, 1 vs 1.0, or -0.0 vs 0.0, sending a patch that changes the serialized JSON.
        eq = dh.ds.json_equal
        self.assertTrue(eq({'a': 1, 'b': 2}, {'a': 1, 'b': 2}))
        self.assertFalse(eq({'a': 1, 'b': 2}, {'b': 2, 'a': 1}), 'different dict key order must not match')
        self.assertFalse(eq(True, 1), 'bool True and int 1 must not match')
        self.assertFalse(eq(False, 0), 'bool False and int 0 must not match')
        self.assertTrue(eq(True, True))
        self.assertFalse(eq(1, 1.0), 'int 1 and float 1.0 must not match')
        self.assertFalse(eq(0, 0.0), 'int 0 and float 0.0 must not match')
        self.assertFalse(eq(-0.0, 0.0), 'signed zero -0.0 and 0.0 must not match')
        self.assertTrue(eq(-0.0, -0.0))
        self.assertTrue(eq(0.0, 0.0))
        self.assertTrue(eq(float('nan'), float('nan')))
        self.assertFalse(eq(float('inf'), float('-inf')))
        self.assertFalse(eq({'p': [{'k': 1, 'm': True}]}, {'p': [{'k': 1, 'm': 1}]}), 'nested bool vs int')
        self.assertFalse(eq({'p': [{'a': 1, 'b': 2}]}, {'p': [{'b': 2, 'a': 1}]}), 'nested dict key order')
        self.assertFalse(eq([1, 2], [2, 1]), 'list order must match')
        self.assertTrue(eq({'p': [{'a': 1, 'b': [None, False, 1.5, -0.0]}]},
                           {'p': [{'a': 1, 'b': [None, False, 1.5, -0.0]}]}))

    def test_history_patch_verifies_strict_equality_without_double_json_dumps(self):
        # Bug it catches: history_patch() serialized got and now['panels'] via json.dumps() on every patch build,
        # allocating two multi-MB strings, or accepted patches that alter key order, bool/int, int/float, or -0.0.
        pad = {'pad': 'z' * 400}
        mismatches = [
            ('key order', {'a': 1, 'b': 2, **pad}, {'b': 2, 'a': 1, **pad}),
            ('bool vs int', {'flag': True, **pad}, {'flag': 1, **pad}),
            ('int vs float', {'n': 1, **pad}, {'n': 1.0, **pad}),
            ('signed zero', {'z': -0.0, **pad}, {'z': 0.0, **pad}),
        ]
        for label, old_p, new_p in mismatches:
            with self.subTest(case=label):
                old_b = json.dumps({'updatedAt': '2026-12-09T00:00:00Z', 'panels': old_p}).encode()
                new_b = json.dumps({'updatedAt': '2026-12-09T00:01:00Z', 'panels': new_p}).encode()
                self.assertIsNone(dh.ds.history_patch(old_b, new_b, 'T1'), f'{label} mismatch must fall back to full copy')

        # Dict-only change: json.dumps is called once for the patch envelope and never on got or now['panels'].
        old_b = json.dumps({'updatedAt': '2026-12-09T00:00:00Z', 'panels': {'keep': 'x' * 400, 'count': 1}}).encode()
        new_b = json.dumps({'updatedAt': '2026-12-09T00:01:00Z', 'panels': {'keep': 'x' * 400, 'count': 2}}).encode()
        with mock.patch.object(dh.ds.json, 'dumps', wraps=json.dumps) as dumps_spy:
            patch_b = dh.ds.history_patch(old_b, new_b, 'T1')
        self.assertIsNotNone(patch_b)
        self.assertEqual(dumps_spy.call_count, 1, 'only the patch envelope is serialized, never got or now[panels]')
        self.assertIn('patch', dumps_spy.call_args.args[0])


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


class LedgerKeyCache(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix='history-ledger-test.')
        d = os.path.realpath(self.dir)
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.addCleanup(dh.ds.LEDGER_KEYS.pop, d, None)
        self.addCleanup(dh.ds.HISTORY_SENT.pop, d, None)
        self.addCleanup(dh.ds.HISTORY_PATCHES.pop, d, None)
        self.stream = os.path.join(self.dir, 'stream.json')
        self.alive = os.path.join(self.dir, 'stream-alive.json')
        self.cache = os.path.join(self.dir, 'cache')
        os.makedirs(self.cache)

    def write_stream(self, records, replace=True, raw=None):
        data = raw if raw is not None else json.dumps({'stream': {'host': 'devbox'}, 'records': records}).encode()
        if replace:
            tmp = os.path.join(self.dir, '.stream.tmp')
            with open(tmp, 'wb') as f:
                f.write(data)
            os.replace(tmp, self.stream)
        else:
            with open(self.stream, 'wb') as f:
                f.write(data)

    def write_history(self, body, key):
        tmp = os.path.join(self.cache, '.history.tmp')
        with open(tmp, 'wb') as f:
            f.write(body)
        os.replace(tmp, os.path.join(self.cache, 'history.json'))
        with open(os.path.join(self.cache, 'history.key'), 'wb') as f:
            f.write(json.dumps(key).encode())

    def test_repeated_ledger_key_and_conditional_history_reuse_cache_without_reparsing(self):
        # Bug it catches: repeated ledger_key() calls and conditional kept_history() 304 checks re-opened and re-parsed
        # the full stream.json on every request even when the stream file did not change.
        want = [{'repo': 'sample', 'h': 'sum-1', 'day': '2026-12-15'}]
        self.write_stream([{'repo': 'sample', 'snap': {'historySum': 'sum-1', 'day': '2026-12-15'}}])
        body = copy([row(n) for n in range(10, 0, -1)])
        self.write_history(body, want)

        opens = 0
        real_open = builtins.open

        def count_open(path, *a, **kw):
            nonlocal opens
            if os.fspath(path) == self.stream:
                opens += 1
            return real_open(path, *a, **kw)

        with mock.patch.object(builtins, 'open', side_effect=count_open), \
                mock.patch.object(dh.ds.json, 'load', wraps=json.load) as load_spy:
            k1 = dh.ds.ledger_key(self.dir)
            self.assertEqual(k1, want)
            k1[0]['h'] = 'mutated'  # mutating caller copy must not corrupt the cached value
            k2 = dh.ds.ledger_key(self.dir)
            self.assertEqual(k2, want)
            got_body, tag = dh.ds.kept_history(self.dir)
            self.assertEqual(got_body, body)
            self.assertIsNotNone(tag)
            cond_body, cond_tag = dh.ds.kept_history(self.dir, inm=tag)
            self.assertIsNone(cond_body, 'matching ETag returns 304 without reading history body')
            self.assertEqual(cond_tag, tag)
            self.assertEqual(opens, 1, 'unchanged stream.json is opened once across repeated checks')
            self.assertEqual(load_spy.call_count, 1, 'unchanged stream.json is parsed once across repeated checks')

    def test_stream_replacement_modification_and_removal_invalidate_cache_immediately(self):
        # Bug it catches: a stale cached ledger key survived stream.json replacement, in-place modification, invalid
        # replacement, or deletion, returning outdated history metadata or a false 304.
        key1 = [{'repo': 'sample', 'h': 'sum-1', 'day': '2026-12-15'}]
        key2 = [{'repo': 'sample', 'h': 'sum-2', 'day': '2026-12-16'}]
        key3 = [{'repo': 'sample', 'h': 'sum-3-modified', 'day': '2026-12-16'}]
        old_rows = [row(n) for n in range(30, 0, -1)]
        new_rows = [row(31)] + old_rows[:-1] + [row(1, wait=60)]
        old_body, new_body = copy(old_rows), copy(new_rows)

        self.write_stream([{'repo': 'sample', 'snap': {'historySum': 'sum-1', 'day': '2026-12-15'}}])
        self.write_history(old_body, key1)
        got1, tag1 = dh.ds.kept_history(self.dir)
        self.assertEqual(got1, old_body)
        self.assertEqual(dh.ds.history_reply(self.dir, got1, tag1, None), old_body)

        # Atomic stream replacement invalidates cached ledger key immediately.
        self.write_stream([{'repo': 'sample', 'snap': {'historySum': 'sum-2', 'day': '2026-12-16'}}], replace=True)
        self.assertEqual(dh.ds.ledger_key(self.dir), key2)
        self.assertIsNone(dh.ds.kept_history(self.dir, inm=tag1), 'replaced stream invalidates old history ETag')

        # Rebuilt history serves updated metadata and reconstructs the new panels exactly via patch.
        self.write_history(new_body, key2)
        got2, tag2 = dh.ds.kept_history(self.dir, inm=tag1)
        self.assertEqual(got2, new_body)
        self.assertNotEqual(tag2, tag1)
        patch_body = dh.ds.history_reply(self.dir, got2, tag2, tag1)
        patch_doc = json.loads(patch_body)
        self.assertEqual(patch_doc['base'], tag1)
        reconstructed = dh.ds.history_apply(json.loads(old_body)['panels'], patch_doc['patch'])
        self.assertEqual(json.dumps(reconstructed), json.dumps(json.loads(new_body)['panels']))

        # In-place modification changes stat signature and invalidates cache immediately.
        self.write_stream([{'repo': 'sample', 'snap': {'historySum': 'sum-3-modified', 'day': '2026-12-16'}}], replace=False)
        self.assertEqual(dh.ds.ledger_key(self.dir), key3)

        # Replacing with an invalid stream evicts the cached entry and returns None.
        self.write_stream([], raw=b'{broken', replace=True)
        self.assertIsNone(dh.ds.ledger_key(self.dir))
        self.assertNotIn(os.path.realpath(self.dir), dh.ds.LEDGER_KEYS)

        # Repopulating, then removing stream.json evicts the cache immediately.
        self.write_stream([{'repo': 'sample', 'snap': {'historySum': 'sum-2', 'day': '2026-12-16'}}], replace=True)
        self.assertEqual(dh.ds.ledger_key(self.dir), key2)
        os.remove(self.stream)
        self.assertIsNone(dh.ds.ledger_key(self.dir))
        self.assertNotIn(os.path.realpath(self.dir), dh.ds.LEDGER_KEYS)

    def test_stale_stream_never_returns_cached_key(self):
        # Bug it catches: a cached ledger key stayed valid after stream.json and stream-alive.json aged past
        # STREAM_FRESH while stream.json's stat signature stayed unchanged.
        want = [{'repo': 'sample', 'h': 'sum-1', 'day': '2026-12-15'}]
        self.write_stream([{'repo': 'sample', 'snap': {'historySum': 'sum-1', 'day': '2026-12-15'}}])
        old = time.time() - dh.ds.STREAM_FRESH - 10
        os.utime(self.stream, (old, old))
        with open(self.alive, 'w') as f:
            json.dump({'heardAt': None, 'host': 'devbox'}, f)

        with mock.patch.object(dh.ds.json, 'load', wraps=json.load) as load_spy:
            self.assertEqual(dh.ds.ledger_key(self.dir), want)
            self.assertEqual(dh.ds.ledger_key(self.dir), want)
            self.assertEqual(load_spy.call_count, 1, 'quiet live feed reuses cached ledger key')

        os.utime(self.alive, (old, old))
        self.assertIsNone(dh.ds.ledger_key(self.dir), 'stale feed returns None even when cached signature still matches')


class WarmHistoryAndPatchGzip(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix='history-warm-test.')
        d = os.path.realpath(self.dir)
        self.cache = os.path.join(self.dir, 'cache')
        os.makedirs(self.cache)
        self.stream = os.path.join(self.dir, 'stream.json')
        self.copy_path = os.path.join(self.cache, 'history.json')
        self.key_path = os.path.join(self.cache, 'history.key')
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.addCleanup(dh.ds.LEDGER_KEYS.pop, d, None)
        self.addCleanup(dh.ds.HISTORY_SENT.pop, d, None)
        self.addCleanup(dh.ds.HISTORY_PATCHES.pop, d, None)
        self.addCleanup(dh.ds.GZIPPED.pop, self.copy_path, None)
        self.addCleanup(dh.ds.HISTORY_LOCKS.pop, d, None)
        self.addCleanup(dh.ds.HISTORY_DROPS.pop, d, None)

    def write_state(self, body, hsum):
        key = [{'repo': 'sample', 'h': hsum, 'day': '2026-12-16'}]
        stmp = os.path.join(self.dir, '.stream.tmp')
        with open(stmp, 'wb') as f:
            f.write(json.dumps({'stream': {'host': 'devbox'}, 'records': [{'repo': 'sample', 'snap': {'historySum': hsum, 'day': '2026-12-16'}}]}).encode())
        os.replace(stmp, self.stream)
        htmp = os.path.join(self.cache, '.history.tmp')
        with open(htmp, 'wb') as f:
            f.write(body)
        os.replace(htmp, self.copy_path)
        ktmp = os.path.join(self.cache, '.key.tmp')
        with open(ktmp, 'wb') as f:
            f.write(json.dumps(key).encode())
        os.replace(ktmp, self.key_path)

    def get_history(self, headers=()):
        head = [('Host', dh.H)] + list(headers)
        raw = ('GET /history HTTP/1.1\r\n' + ''.join(f'{k}: {v}\r\n' for k, v in head) + '\r\n').encode()
        h = dh.ds.Handler.__new__(dh.ds.Handler)
        h.server, h.client_address, h.directory, h.request = dh.SERVER, ('127.0.0.1', 50000), self.dir, None
        h.rfile, h.wfile, h.close_connection = io.BytesIO(raw), io.BytesIO(), True
        with mock.patch.object(dh.ds.Handler, 'authed', return_value='max'):
            h.handle_one_request()
        r = http.client.HTTPResponse(dh._Sock(h.wfile.getvalue()), method='GET')
        r.begin()
        return dh.Reply(r.status, r.msg, r.read())

    def test_warm_non_304_history_reuses_validated_bytes_without_rereading_or_reparsing(self):
        # Bug it catches: every warm non-304 GET /history re-read cache/history.json from disk and ran json.loads() on
        # the full body even when HISTORY_SENT already held validated bytes for that folder, key hash, and file stat.
        body1 = copy([row(n) for n in range(20, 0, -1)])
        self.write_state(body1, 'sum-1')

        opens = 0
        body_loads = 0
        real_open = builtins.open
        real_loads = json.loads

        def count_open(path, *a, **kw):
            nonlocal opens
            if os.fspath(path) == self.copy_path:
                opens += 1
            return real_open(path, *a, **kw)

        def count_loads(s, *a, **kw):
            nonlocal body_loads
            if isinstance(s, (bytes, bytearray)) and b'"panels"' in s:
                body_loads += 1
            return real_loads(s, *a, **kw)

        with mock.patch.object(builtins, 'open', side_effect=count_open), \
                mock.patch.object(dh.ds.json, 'loads', side_effect=count_loads), \
                mock.patch.object(dh.ds.gzip, 'compress', wraps=gzip.compress) as gz_spy:
            r1 = self.get_history([('Accept-Encoding', 'gzip')])
            self.assertEqual(r1.status, 200)
            self.assertEqual(r1.headers.get('Content-Encoding'), 'gzip')
            self.assertEqual(gzip.decompress(r1.body), body1)
            tag_gz = r1.headers.get('ETag')
            self.assertTrue(tag_gz and tag_gz.endswith('-gz"'))
            self.assertEqual((opens, body_loads, gz_spy.call_count), (1, 1, 1))

            # Warm non-304 gzipped request reuses validated HISTORY_SENT bytes and GZIPPED bytes.
            r2 = self.get_history([('Accept-Encoding', 'gzip')])
            self.assertEqual(r2.status, 200)
            self.assertEqual(r2.headers.get('ETag'), tag_gz)
            self.assertEqual(r2.body, r1.body)
            self.assertEqual((opens, body_loads, gz_spy.call_count), (1, 1, 1),
                             'warm gzipped full reply must not reread history.json, reparse JSON, or recompress')

            # Warm non-304 plain request reuses the same validated bytes with representation-aware ETag.
            r3 = self.get_history()
            self.assertEqual(r3.status, 200)
            self.assertIsNone(r3.headers.get('Content-Encoding'))
            self.assertEqual(r3.body, body1)
            tag_plain = r3.headers.get('ETag')
            self.assertTrue(tag_plain and not tag_plain.endswith('-gz"'))
            self.assertEqual((opens, body_loads), (1, 1), 'warm plain reply must reuse validated bytes without disk read')

            # Conditional 304 still skips reading the file and parsing JSON.
            r4 = self.get_history([('Accept-Encoding', 'gzip'), ('If-None-Match', tag_gz)])
            self.assertEqual(r4.status, 304)
            self.assertEqual(r4.body, b'')
            self.assertEqual((opens, body_loads), (1, 1))

    def test_warm_history_invalidation_on_replace_non_object_json_drop_and_ttl(self):
        # Bug it catches: reusing HISTORY_SENT bytes in kept_history() could serve stale bytes after atomic
        # replacement, non-object JSON replacement, POST /control drop_history_key(), or HISTORY_TTL expiry.
        body1 = copy([row(n) for n in range(20, 0, -1)])
        body2 = copy([row(21)] + [row(n) for n in range(20, 0, -1)])
        self.write_state(body1, 'sum-1')
        r1 = self.get_history([('Accept-Encoding', 'gzip')])
        self.assertEqual(r1.status, 200)
        tag1 = r1.headers.get('ETag')

        # Atomic replacement invalidates the cached copy and serves the new file.
        self.write_state(body2, 'sum-2')
        r2 = self.get_history([('Accept-Encoding', 'gzip')])
        self.assertEqual(r2.status, 200)
        self.assertEqual(gzip.decompress(r2.body), body2)
        self.assertNotEqual(r2.headers.get('ETag'), tag1)

        # Non-object JSON replacement must be refused and not return stale cached bytes.
        self.write_state(b'[1, 2, 3]', 'sum-3')
        self.assertIsNone(dh.ds.kept_history(self.dir, zipped=True))

        # Action invalidation (drop_history_key) clears disk files so kept_history returns None.
        self.write_state(body2, 'sum-2')
        self.assertIsNotNone(dh.ds.kept_history(self.dir, zipped=True))
        dh.ds.drop_history_key(self.dir)
        self.assertIsNone(dh.ds.kept_history(self.dir, zipped=True))

        # TTL mode (no live feed) reuses warm validated bytes while fresh, then refuses after HISTORY_TTL.
        self.write_state(body2, 'sum-2')
        stale = time.time() - dh.ds.STREAM_FRESH - 10
        os.utime(self.stream, (stale, stale))
        got_ttl, tag_ttl = dh.ds.kept_history(self.dir, zipped=True)
        self.assertEqual(got_ttl, body2)
        self.assertIsNotNone(tag_ttl)
        with mock.patch.object(builtins, 'open', side_effect=AssertionError('warm TTL hit must not open history.json')):
            self.assertEqual(dh.ds.kept_history(self.dir, zipped=True), (body2, tag_ttl))
        expired = time.time() - dh.ds.HISTORY_TTL - 10
        os.utime(self.copy_path, (expired, expired))
        self.assertIsNone(dh.ds.kept_history(self.dir, zipped=True), 'expired TTL copy must not be served')

    def test_repeated_gzipped_patches_reuse_cached_bytes_and_evict_with_tag(self):
        # Bug it catches: Handler.history() passed kept=None for patch responses so every tab requesting the same cached
        # patch re-compressed it; storing compressed patches outside HISTORY_PATCHES would leak past tag changes.
        d = os.path.realpath(self.dir)
        rows1 = [row(n) for n in range(30, 0, -1)]
        rows2 = [row(31)] + rows1[:-1] + [row(1, wait=60)]
        rows3 = [row(32)] + rows2
        body1, body2, body3 = copy(rows1), copy(rows2), copy(rows3)

        self.write_state(body1, 'sum-1')
        r1 = self.get_history([('Accept-Encoding', 'gzip')])
        self.assertEqual(r1.status, 200)
        tag1 = r1.headers.get('ETag')

        self.write_state(body2, 'sum-2')
        opens = 0
        real_open = builtins.open

        def count_open(path, *a, **kw):
            nonlocal opens
            if os.fspath(path) == self.copy_path:
                opens += 1
            return real_open(path, *a, **kw)

        patch_headers = [('Accept-Encoding', 'gzip'), ('If-None-Match', tag1), ('X-History-Patch', '2')]
        with mock.patch.object(builtins, 'open', side_effect=count_open), \
                mock.patch.object(dh.ds, 'history_patch', wraps=dh.ds.history_patch) as patch_spy, \
                mock.patch.object(dh.ds.gzip, 'compress', wraps=gzip.compress) as gz_spy:
            p1 = self.get_history(patch_headers)
            self.assertEqual(p1.status, 200)
            self.assertEqual(p1.headers.get('Content-Encoding'), 'gzip')
            tag2 = p1.headers.get('ETag')
            self.assertNotEqual(tag2, tag1)
            doc = json.loads(gzip.decompress(p1.body))
            self.assertEqual(doc['base'], tag1)
            self.assertTrue(dh.ds.json_equal(dh.ds.history_apply(json.loads(body1)['panels'], doc['patch']),
                                             json.loads(body2)['panels']))
            self.assertEqual((opens, patch_spy.call_count, gz_spy.call_count), (1, 1, 1))

            # Repeated gzipped patch requests reuse cached copy, cached patch, and cached gzipped patch bytes.
            p2 = self.get_history(patch_headers)
            p3 = self.get_history(patch_headers)
            self.assertEqual((p2.status, p3.status), (200, 200))
            self.assertEqual(p2.headers.get('Content-Encoding'), 'gzip')
            self.assertEqual(p3.headers.get('Content-Encoding'), 'gzip')
            self.assertEqual(p2.body, p1.body)
            self.assertEqual(p3.body, p1.body)
            self.assertEqual((opens, patch_spy.call_count, gz_spy.call_count), (1, 1, 1),
                             'repeated gzipped patches must not reread history.json, rebuild patch, or recompress')
            self.assertIn(tag1, dh.ds.HISTORY_PATCHES[d][2], 'compressed patch is kept inside HISTORY_PATCHES')
            self.assertEqual([k for k in dh.ds.GZIPPED if self.dir in str(k)], [self.copy_path],
                             'patch compression must not add separate entries to GZIPPED')

        # Advancing to a new copy tag evicts both uncompressed and compressed patches together.
        self.write_state(body3, 'sum-3')
        r3 = self.get_history([('Accept-Encoding', 'gzip')])
        self.assertEqual(r3.status, 200)
        tag3 = r3.headers.get('ETag')
        self.assertNotEqual(tag3, tag2)
        self.assertEqual(dh.ds.HISTORY_PATCHES[d], (tag3, {}, {}),
                         'compressed patch bytes must be evicted alongside uncompressed patches on tag advance')


if __name__ == '__main__':
    unittest.main()
