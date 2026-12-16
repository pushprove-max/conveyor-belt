# SPDX-License-Identifier: Apache-2.0
"""GET /history's patches and stream ledger-key cache (dashboard_server_history.py and dashboard_server_base.py, run in
dashboard_server.py's namespace, loaded here by dashboard_handlers.py): what a patch carries, singleflight patch
building, and cached ledger_key() reuse and invalidation."""
import builtins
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


if __name__ == '__main__':
    unittest.main()
