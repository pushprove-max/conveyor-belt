# SPDX-License-Identifier: Apache-2.0
"""POST /control's heals action (dashboard_server_control.py) for the Self-heals tab's Queue again on a row of Moved up
to harm: `heals harm --again <id>` runs `conveyor.sh heals harm --again <id>` (healsharmagain(), lib/healsharmagain.sh),
through dashboard_server.py's handler in this process (dashboard_handlers.py). Each case checks the command the host
would run (the conveyor.sh stub records it), and that a refused request runs nothing. A Self-heals row of the Rules
tab's Models & AI (heals <step> <model> [<effort>] | default) runs `conveyor.sh control heals`. BoardServer holds the
page server's fixes of the Board's self-heals findings."""
import base64
import gzip
import importlib
import io
import json
import math
import os
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, PW, F, act, calls, fresh_control

ID = 'h671e9b63eaad'  # an entry of the self-heals list, as healsadd() names one


class HealsHarmAgain(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def ctl(self, body):
        self.out = dh.ctl(body, self.ct)
        return self.out.status

    def ran(self):
        return dh.read(os.path.join(F, 'conveyor-argv')).split('\0')[:-1]

    def test_again_reaches_its_command(self):
        # Bug it catches: Queue again's `heals harm --again <id>` refused as no entry id (--again is none), so the row's
        # button could never queue its card; heals harm of ids still runs as before.
        for body, want in ((act('heals', 'harm', '--again', ID), ['heals', 'harm', '--again', ID]),
                           (act('heals', 'harm', ID), ['heals', 'harm', ID])):
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran(), calls().split(' ', 1)[0]), (200, want, f'CONVEYOR_MAIN={HM}'),
                                 f'heals_harm_again_accepted: POST /control {body} answered {self.out!r}')

    def test_again_other_shapes_run_nothing(self):
        # One id alone: none, two, a bad id, or --again given twice or after the id is refused (400), and nothing runs.
        for args in (('harm', '--again'), ('harm', '--again', ID, 'h0123456789ab'), ('harm', '--again', 'h-1;id'),
                     ('harm', '--again', '--again', ID), ('harm', ID, '--again')):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), calls()), (400, ''), f'heals_harm_again_refused: POST /control {body} answered {self.out!r}')

    def test_docs_row_check_actions_reach_their_command(self):
        # Bug it catches: a Docs row's "Drop as fixed" and "Keep" (heals fixed|keep <docs id>) refused as no Self-heals
        # id, so a fixed-unchanged Docs row could never leave the list or lose its mark; Drop now stays Self-heals only.
        docs = 'd0123456789ab'
        for args, code, want in ((('fixed', docs, ID), 200, ['heals', 'fixed', docs, ID]),
                                 (('keep', docs), 200, ['heals', 'check', 'keep', docs]), (('drop', docs), 400, '')):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), self.ran() if code == 200 else calls()), (code, want),
                                 f'heals_docs_check_actions: POST /control {body} answered {self.out!r}')

    def test_step_model_runs_control_heals(self):
        # Bug it catches: a Self-heals row of the Rules tab (heals <step> <model> [<effort>] | default) runs
        # `conveyor.sh heals batch ...` or is refused, so the step's model never changes; other shapes run nothing.
        for args in (('check.first', 'gpt-5.5-mini', 'high'), ('fix.second', 'default')):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), calls().split('\n')[0].split(' ', 1)[1]), (200, ' '.join(('control', 'heals') + args)),
                                 f'heals_step_model: POST /control {body} answered {self.out!r}')
        for args in (('check.third', 'm'), ('fix.judge', 'default', 'high'), ('fix.judge', 'm', 'loud'), ('fix.judge',)):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), calls()), (400, ''), f'heals_step_model_refused: POST /control {body} answered {self.out!r}')

    def test_docs_count_reaches_its_command_and_writes_no_ruling(self):
        # Bug it catches (issue 3539): POST /control refused `heals docs <area> --count <docs id>...` or logged a
        # ruling row for it, so the Board's Docs batch sheet could not show its multi-card count.
        docs = 'd0123456789ab'
        for args, want in ((('docs', 'area:docs', '--count', docs), ['heals', 'docs', 'area:docs', '--count', docs]),
                           (('batch', 'area:board', '--count', ID), ['heals', 'batch', 'area:board', '--count', ID])):
            with self.subTest(args=args):
                fresh_control()
                dh.write(dh.RULINGS, '')
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), self.ran(), dh.read(dh.RULINGS)), (200, want, ''),
                                 f'heals_count_accepted: POST /control {body} answered {self.out!r}')
        for args in (('docs', 'area:docs', '--count'), ('docs', 'area:docs', '--count', ID), ('batch', 'area:board', '--count', docs)):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), calls()), (400, ''), f'heals_count_refused: POST /control {body} answered {self.out!r}')


class _Feed:
    """The live feed as part() reads it: data.js as it is now."""
    def __init__(self, data):
        self.data = data
        self.events = None if data is None else dh.ds.Events(data, {})

    def look(self):
        pass

    def wait(self, _version, _timeout):
        return 1, self.data, None, self.events, None


class PartAgain(unittest.TestCase):
    def test_part_says_when_its_snapshot_began_and_when_it_answered(self):
        # Bug it catches (issue 3139): the batch sheet whose filing got no answer read GET /part?tab=heals with no time
        # on it, so a list from before the filing's marks read as "Nothing was filed"; the sheet judges only a snapshot
        # the collector began at or after the Board's X-Answered-At.
        dh.fresh()
        jar = dh.login(trust=True, label='part-test')[1]
        data = {'updatedAt': '2026-12-08T00:00:00Z', 'panels': {}}
        parts = {'declined': {'error': None, 'data': {'heals': []}}}
        with mock.patch.object(dh.ds, 'FEED', [_Feed(data)]), mock.patch.object(dh.ds, 'part_of', lambda p, r, t: parts):
            before = math.floor(time.time())
            r = dh.get('/part?repo=sample&tab=heals', jar)
            after = math.ceil(time.time())
        self.assertEqual((r.status, r.json()), (200, {'panels': parts, 'updatedAt': '2026-12-08T00:00:00Z'}), f'GET /part?repo=sample&tab=heals answered {r!r}')
        at = int(r.headers.get('X-Answered-At') or 0)
        self.assertTrue(before <= at <= after, f'GET /part?repo=sample&tab=heals: X-Answered-At {at} not in [{before}, {after}]')


class _BenchFeed(_Feed):
    """The live feed with a bench part read (bench_tag()), the same at each ask: a check of an arm moves no run."""
    def wait(self, _version, _timeout):
        return 1, self.data, None, None, {'bench': '{"runsKey":"k1"}'}


class _SpyLock:
    """Real Lock that signals an Event when a second thread contends on it."""
    def __init__(self, on_contend):
        self._lock, self._on_contend, self.waits = threading.Lock(), on_contend, 0

    def __enter__(self):
        if not self._lock.acquire(blocking=False):
            self.waits += 1
            self._on_contend.set()
            self._lock.acquire()
        return self

    def __exit__(self, *exc):
        self._lock.release()


class BoardServer(unittest.TestCase):
    """Fixes of the Board's self-heals findings in the page server, each through its real request or caller."""
    def setUp(self):
        dh.fresh()
        self.jar = dh.login(trust=True, label='board-test')[1]
        dh.ds.drop_reads()
        self.addCleanup(dh.ds.drop_reads)

    @staticmethod
    def note_feed(line):
        """Writes a plugin-bugs.md note file with the note line, and a Health feed that lists it; returns its path."""
        notes = os.path.join(dh.TOP, 'plugin-bugs.md')
        dh.write(notes, f'# Plugin problems\n{line}\n')
        bugs = {'panels': {'health': {'data': {'pluginBugs': [{'file': notes, 'repo': 'sample'}]}}}}
        dh.write(os.path.join(dh.OUT, 'data.js'), f'window.DATA = {json.dumps(bugs)};\n')
        return notes

    def test_bench_reply_with_arms_is_read_again(self):
        # Bug it catches: GET /bench kept a reply with arms for BENCH_KEEP. A check moves no run, so bench_tag() stays
        # the same: the polls showed `checking` after the check ended, and a reload hid the result of a check run with
        # `conveyor.sh bench swe arms check` on the build machine (here `ready`, then `failed`).
        states, reads = ['checking', 'ready', 'failed'], []

        def read(_h, *_a, **_k):
            reads.append(1)
            return 200, json.dumps({'arms': [{'name': 'a', 'state': states[len(reads) - 1]}]}).encode()
        with mock.patch.object(dh.ds, 'FEED', [_BenchFeed({'panels': {}})]), mock.patch.object(dh.ds.Handler, 'dash_read', read):
            got = [dh.get('/bench?repo=sample', self.jar).json()['arms'][0]['state'] for _ in range(3)]
        self.assertEqual((got, len(reads)), (['checking', 'ready', 'failed'], 3), 'GET /bench three times: arm states, host reads')

    def test_bench_run_reply_is_kept(self):
        # Bug it catches: a bench_keeps() that keeps nothing would read one run's tasks (no arms) on the host at each
        # ask; the feed's bench part (bench_tag()) follows the run, so its copy is kept.
        reads = []

        def read(_h, *_a, **_k):
            reads.append(1)
            return 200, json.dumps({'tasks': [len(reads)]}).encode()
        with mock.patch.object(dh.ds, 'FEED', [_BenchFeed({'panels': {}})]), mock.patch.object(dh.ds.Handler, 'dash_read', read):
            got = [dh.get('/bench?repo=sample&run=r20261210T100000-1', self.jar).json()['tasks'] for _ in range(2)]
        self.assertEqual((got, len(reads)), ([[1], [1]], 1), 'GET /bench of a run twice: tasks, host reads')

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_pulse_aliases_keep_project_through_login_and_cache_the_static_page(self):
        # Use the shipped page to catch a missing file, a stale title or a surviving old address.
        accept = [('Accept-Encoding', 'gzip')]
        page = dh.read(os.path.join(dh.VIEW, 'pulse.html')).encode()
        direct = dh.get('/pulse.html', self.jar, headers=accept)
        self.assertEqual(direct.status, 200)
        self.assertEqual(gzip.decompress(direct.body), page)
        self.assertIn('<title>Pulse · Conveyor</title>'.encode(), page)
        self.assertIn(b'<span class="title-tag">Pulse</span>', page)
        tag = direct.headers.get('ETag')
        for old in ('/units', '/units/', '/units.html'):
            self.assertEqual(dh.get(old, self.jar).status, 404, old)
        for alias in ('/pulse', '/pulse/'):
            with self.subTest(alias=alias):
                url = alias + '?project=sample'
                login = dh.get(url)
                self.assertEqual(login.status, 302)
                self.assertEqual(login.headers['Location'], '/login?next=' + dh.ds.urllib.parse.quote_plus(url))
                reply = dh.get(url, self.jar, headers=accept)
                self.assertEqual(reply.status, 200)
                self.assertTrue(tag)
                self.assertEqual(reply.headers['Cache-Control'], 'no-cache')
                self.assertEqual(reply.headers['ETag'], tag)
                self.assertEqual(reply.headers['Content-Encoding'], 'gzip')
                self.assertEqual(gzip.decompress(reply.body), page)
                cached = dh.get(url, self.jar, headers=accept + [('If-None-Match', tag)])
                self.assertEqual(cached.status, 304)
                head = dh.get(url, self.jar, method='HEAD')
                self.assertEqual((head.status, head.headers['Content-Length'], head.body), (200, str(len(page)), b''))

    def test_open_json_default_is_gzipped_for_a_gzip_browser(self):
        # Bug it catches: with no open.json yet, its default {openAtStart: true} went as plain JSON to a browser that
        # sent Accept-Encoding: gzip, where every other JSON reply is compressed.
        r = dh.get('/open.json', self.jar, headers=[('Accept-Encoding', 'gzip')])
        zipped = r.headers.get('Content-Encoding') == 'gzip'
        self.assertEqual((r.status, zipped, json.loads(gzip.decompress(r.body) if zipped else r.body)),
                         (200, True, {'openAtStart': True}), f'GET /open.json with Accept-Encoding: gzip answered {r!r}')
        plain = dh.get('/open.json', self.jar)
        self.assertEqual((plain.headers.get('Content-Encoding'), plain.json()), (None, {'openAtStart': True}), f'GET /open.json answered {plain!r}')

    def test_stale_dismiss_keeps_no_note_lock(self):
        # Bug it catches: each File or Dismiss left a lock for its note line in the server's memory until a restart,
        # even for a note no longer in the file (409).
        notes = self.note_feed('- 2026-12-03 a note')
        r = dh.post('/plugin-dismiss', {'file': notes, 'line': '- 2026-12-02 a note gone'}, self.jar)
        held = [k for k in dh.ds.READ_HOLDS if notes in k] + list(getattr(dh.ds, 'NOTE_HOLDS', {}))
        self.assertEqual((r.status, held), (409, []), f'POST /plugin-dismiss of a note not in the file answered {r!r}; holds left: {held}')

    def test_second_file_of_a_note_waits_for_the_first(self):
        # Bug it catches: a second tab's File of a note, sent while the first is still filing it, found the note still
        # there and filed it again (two issues). The first File holds the note's lock; the second waits, then gets 409.
        line = '- 2026-12-03 a note'
        notes = self.note_feed(line)
        filing, arrived, go, filed = threading.Event(), threading.Event(), threading.Event(), []
        real_take = dh.ds.take_hold

        def note_file(_h, _body, _user):
            filed.append(1)
            if len(filed) == 1:
                filing.set()
                go.wait(30)
            else:
                arrived.set()  # with no lock the second File reaches gh here
            return 'https://github.com/example/plugin/issues/1'

        def take_hold(key):
            hold = real_take(key)
            if key[0] == 'note' and hold[1] == 2:
                arrived.set()  # the second File is at the note's lock while the first holds it
            return hold
        statuses, ask = [], {'file': notes, 'line': line, 'title': 'a note', 'body': 'a note'}

        def send():
            statuses.append(dh.post('/plugin-file', ask, self.jar).status)
        threads = []
        with mock.patch.object(dh.ds.Handler, 'note_file', note_file), mock.patch.object(dh.ds, 'take_hold', take_hold):
            # A failed wait still lets the first File go and joins both requests: else they outlive the test in the pool.
            try:
                threads.append(threading.Thread(target=send))
                threads[0].start()
                self.assertTrue(filing.wait(30), 'the first POST /plugin-file never reached gh')
                threads.append(threading.Thread(target=send))
                threads[1].start()
                self.assertTrue(arrived.wait(30), 'the second POST /plugin-file reached neither the lock nor gh')
            finally:
                go.set()
                for t in threads:
                    t.join(30)
        self.assertEqual((sorted(statuses), len(filed)), ([200, 409], 1),
                         f'two POST /plugin-file of {line!r}, the second sent while the first filed: statuses, gh filings')

    def test_feed_replaced_between_stat_and_open_is_read_once(self):
        # Bug it catches: Feed.load() keyed its read by the stat taken before the open, so a data.js replaced between
        # them was saved under the old file's key and read again at the next look, as a new version of the same data.
        d = os.path.join(dh.TOP, 'feed')
        os.makedirs(d)
        feed = dh.ds.Feed(d)
        dh.write(feed.path, 'window.DATA = {"panels": {"a": 1}};\n')
        dh.write(feed.path + '.new', 'window.DATA = {"panels": {"a": 2}};\n')
        real, moved = os.stat, []

        def stat(p, *a, **k):
            st = real(p, *a, **k)
            if p == feed.path and not moved:
                moved.append(os.replace(feed.path + '.new', feed.path))
            return st
        with mock.patch.object(dh.ds.os, 'stat', stat):
            feed.look()
            feed.look()
        self.assertEqual((feed.version, feed.data), (1, {'panels': {'a': 2}}), 'two looks at data.js replaced after the first stat: version, data')

    def test_perf_range_with_a_nul_byte_is_a_400(self):
        # Bug it catches: GET /perf?range=%00 passed the range to Popen, which raised ValueError on the NUL byte: the
        # connection dropped with no reply, where a range dashboard.sh refuses is a 400.
        r = dh.get('/perf?range=%00', self.jar)
        self.assertEqual(r.status, 400, f'GET /perf?range=%00 answered {r!r}')

    def test_two_tuning_reads_share_one_scan(self):
        # Bug it catches: each GET /tuning ran dashboard.sh --tuning again, so two Board pages, or a read just after
        # another, each waited for a whole scan. A POST /control action drops the copy (drop_reads()), as for /perf.
        reads = []

        def read(_h, args, *_a, **_k):
            reads.append(args)
            return 200, json.dumps({'command': 'conveyor.sh tuning --json', 'items': [], 'fine': [], 'n': len(reads)}).encode()
        with mock.patch.object(dh.ds.Handler, 'dash_read', read):
            got = [dh.get('/tuning', self.jar).json()['n'] for _ in range(2)]
            dh.ds.drop_reads()
            got.append(dh.get('/tuning', self.jar).json()['n'])
        self.assertEqual((got, reads), ([1, 1, 2], [['--tuning'], ['--tuning']]), 'GET /tuning twice, then once after a drop: replies, scans run')

    def test_setup_with_an_unreadable_store_is_a_503(self):
        # Bug it catches: POST /setup let change_store()'s PermissionError escape when the login store could not be
        # read, so the browser got a dropped connection and no reason.
        os.chmod(dh.AUTH, 0)
        self.addCleanup(os.chmod, dh.AUTH, 0o600)
        r = dh.post('/setup', {'token': 'x' * 43, 'password': 'a new long password 42'})
        self.assertEqual((r.status, r.text.strip()), (503, 'the login store cannot be read or written: no password was set'),
                         f'POST /setup with a mode-000 store answered {r!r}')

    def test_logout_that_cannot_write_the_store_says_so(self):
        # Bug it catches: a logout whose store could be read but not written (its folder read-only) said the store
        # "cannot be read", which sent the owner to the wrong fault.
        os.chmod(dh.A, 0o500)
        self.addCleanup(os.chmod, dh.A, 0o700)
        r = dh.post('/logout', {}, self.jar)
        self.assertEqual((r.status, r.text.strip()), (503, 'the login store cannot be read or written: no trusted device was removed'),
                         f'POST /logout with the store folder read-only answered {r!r}')

    def test_refused_pattern_scan_names_its_flag(self):
        # Bug it catches: a pattern scan value the server refuses got a bare 400 page, which named neither the flag
        # nor what it takes, so Run scan showed no way to fix it. The reply names the flag and not the value sent.
        dh.control_setup()
        for k, v, rule in (('--diff', '-oHEAD', 'not from -'), ('--area', '../src', '.. or // anywhere'),
                           ('--diff', 'main...HEAD', 'no ...'), ('--model', 'claude:opus', '<cli>:<model>:<effort>')):
            with self.subTest(flag=k, value=v):
                fresh_control()
                r = dh.ctl(act('pattern-scan', k, v), self.jar)
                self.assertEqual((r.status, r.text.startswith(k + ' '), rule in r.text, v in r.text, calls()), (400, True, True, False, ''),
                                 f'POST /control pattern-scan {k} {v!r} answered {r!r}')
        # Bug it catches (self-heals h502a4c24eec1): --why refusal omitted the printable-character rule (said_ok()'s
        # isprintable()), so a one-line reason containing a zero-width joiner was refused without naming the rule.
        for why in ('two\nlines', 'ok \U0001f469\u200d\U0001f4bb'):
            with self.subTest(why=why):
                fresh_control()
                r = dh.ctl(act('pattern-scan-dismiss', '0123456789ab', 'p1', '--why', why), self.jar)
                self.assertEqual((r.status, r.text.startswith('--why '), 'printable' in r.text), (400, True, True),
                                 f'POST /control pattern-scan-dismiss --why {why!r} answered {r!r}')

    def test_cache_control_header_is_not_duplicated(self):
        # Bug it catches (#3545): end_headers() appended Cache-Control: no-cache unconditionally, so /shot and
        # no-store routes emitted two conflicting Cache-Control headers instead of one matching their policy.
        shot_url = f'/shot?repo=sample&card=c20261210T100000-sample-1&file={"a" * 40}.png'
        png = b'\x89PNG\r\n\x1a\n'
        ok_shot = subprocess.CompletedProcess([], 0, base64.b64encode(png).decode(), '')
        with mock.patch.object(dh.ds, 'run_script', return_value=ok_shot):
            shot = dh.get(shot_url, self.jar)
        self.assertEqual((shot.status, shot.body, shot.headers.get_all('Cache-Control'), shot.headers.get('Vary'), shot.headers.get('X-Content-Type-Options')),
                         (200, png, ['private, max-age=3600'], 'Accept-Encoding', 'nosniff'), f'GET {shot_url} answered {shot!r}')

        data = {'updatedAt': '2026-12-08T00:00:00Z', 'panels': {}}
        parts = {'declined': {'error': None, 'data': {'heals': []}}}
        with mock.patch.object(dh.ds, 'FEED', [_Feed(data)]), mock.patch.object(dh.ds, 'part_of', lambda p, r, t: parts):
            part = dh.get('/part?repo=sample&tab=heals', self.jar)
        self.assertEqual((part.status, part.headers.get_all('Cache-Control'), part.headers.get('Vary')),
                         (200, ['no-store'], 'Accept-Encoding'), f'GET /part answered {part!r}')

        with mock.patch.object(dh.ds.Handler, 'dash_read', lambda *_a, **_k: (200, b'{"items":[]}')):
            work = dh.get('/work', self.jar)
        self.assertEqual((work.status, work.headers.get_all('Cache-Control'), work.headers.get('Vary')),
                         (200, ['no-store'], 'Accept-Encoding'), f'GET /work answered {work!r}')

        for path, jar, want, cc in (('/open.json', self.jar, 200, 'no-cache'), ('/me', self.jar, 200, 'no-store'), ('/', None, 302, 'no-cache')):
            with self.subTest(path=path):
                r = dh.get(path, jar)
                self.assertEqual((r.status, r.headers.get_all('Cache-Control'), r.headers.get('Vary')),
                                 (want, [cc], 'Accept-Encoding'), f'GET {path} answered {r!r}')

        # Persistent HTTP/1.1 connection: an explicit Cache-Control on one reply must not suppress no-cache on the next.
        dh.write(os.path.join(dh.OUT, 'keep.txt'), 'ok')
        cookie = self.jar.header()
        raw = (f'GET {shot_url} HTTP/1.1\r\nHost: {dh.H}\r\nCookie: {cookie}\r\n\r\n'
               f'GET /keep.txt HTTP/1.1\r\nHost: {dh.H}\r\nCookie: {cookie}\r\nConnection: close\r\n\r\n').encode()
        h = dh.ds.Handler.__new__(dh.ds.Handler)
        h.server, h.client_address, h.directory, h.request = dh.SERVER, ('127.0.0.1', 50000), dh.OUT, None
        h.rfile, h.wfile, h.close_connection = io.BytesIO(raw), io.BytesIO(), True
        with mock.patch.object(dh.ds, 'run_script', return_value=ok_shot):
            h.handle()
        wire = dh._Sock(h.wfile.getvalue())
        r1 = dh.http.client.HTTPResponse(wire, method='GET')
        r1.begin()
        r1.read()
        r2 = dh.http.client.HTTPResponse(dh._Sock(h.wfile.getvalue()[wire.data.find(b'HTTP/1.1', 1):]), method='GET')
        r2.begin()
        r2.read()
        self.assertEqual((r1.status, r1.msg.get_all('Cache-Control'), r2.status, r2.msg.get_all('Cache-Control')),
                         (200, ['private, max-age=3600'], 200, ['no-cache']), 'two keep-alive replies: /shot then /keep.txt')

    def test_static_file_serving_uses_one_stat_probe(self):
        # Bug it catches (#3545): static file serving probed the same path repeatedly (os.path.isdir, os.stat,
        # os.path.isfile, retired_page, super().send_head) instead of reusing a single stat result.
        payload = b'console.log("conveyor");\n'
        target = os.path.join(dh.OUT, 'probe.js')
        dh.write(target, payload.decode())
        real_stat = os.stat
        seen = []

        def counting_stat(p, *a, **k):
            if isinstance(p, (str, bytes, os.PathLike)):
                sp = os.fspath(p)
                if isinstance(sp, str) and (sp == dh.OUT or sp.startswith(dh.OUT + os.sep)):
                    seen.append(sp)
            return real_stat(p, *a, **k)

        def ask(path, headers=(), method='GET'):
            seen.clear()
            with mock.patch.object(os, 'stat', counting_stat):
                return dh.get(path, self.jar, method=method, headers=headers), list(seen)

        plain, s_plain = ask('/probe.js')
        self.assertEqual((plain.status, plain.body, plain.headers.get('Content-Encoding'), plain.headers.get_all('Cache-Control'),
                          plain.headers.get('Vary'), len(s_plain)),
                         (200, payload, None, ['no-cache'], 'Accept-Encoding', 1), f'plain GET /probe.js stats={s_plain}')
        plain_tag, lm = plain.headers.get('ETag'), plain.headers.get('Last-Modified')
        self.assertTrue(plain_tag and lm)

        gz, s_gz = ask('/probe.js', headers=[('Accept-Encoding', 'gzip')])
        self.assertEqual((gz.status, gzip.decompress(gz.body), gz.headers.get('Content-Encoding'), gz.headers.get_all('Cache-Control'),
                          gz.headers.get('Vary'), len(s_gz)),
                         (200, payload, 'gzip', ['no-cache'], 'Accept-Encoding', 1), f'gzip GET /probe.js stats={s_gz}')
        gz_tag = gz.headers.get('ETag')
        self.assertTrue(gz_tag and gz_tag != plain_tag)

        not_mod_plain, s_304p = ask('/probe.js', headers=[('If-None-Match', plain_tag)])
        self.assertEqual((not_mod_plain.status, not_mod_plain.body, not_mod_plain.headers.get('ETag'),
                          not_mod_plain.headers.get_all('Cache-Control'), len(s_304p)),
                         (304, b'', plain_tag, ['no-cache'], 1), f'304 plain If-None-Match stats={s_304p}')

        not_mod_gz, s_304g = ask('/probe.js', headers=[('Accept-Encoding', 'gzip'), ('If-None-Match', gz_tag)])
        self.assertEqual((not_mod_gz.status, not_mod_gz.body, not_mod_gz.headers.get('ETag'),
                          not_mod_gz.headers.get_all('Cache-Control'), len(s_304g)),
                         (304, b'', gz_tag, ['no-cache'], 1), f'304 gzip If-None-Match stats={s_304g}')

        ims_plain, s_imsp = ask('/probe.js', headers=[('If-Modified-Since', lm)])
        self.assertEqual((ims_plain.status, ims_plain.body, ims_plain.headers.get_all('Cache-Control'), len(s_imsp)),
                         (304, b'', ['no-cache'], 1), f'304 plain If-Modified-Since stats={s_imsp}')

        ims_gz, s_imsg = ask('/probe.js', headers=[('Accept-Encoding', 'gzip'), ('If-Modified-Since', lm)])
        self.assertEqual((ims_gz.status, ims_gz.body, ims_gz.headers.get_all('Cache-Control'), len(s_imsg)),
                         (304, b'', ['no-cache'], 1), f'304 gzip If-Modified-Since stats={s_imsg}')

        head, s_head = ask('/probe.js', method='HEAD')
        self.assertEqual((head.status, head.body, head.headers.get('Content-Length'), len(s_head)),
                         (200, b'', str(len(payload)), 1), f'HEAD /probe.js stats={s_head}')

        # Path confinement stays intact: traversal outside served dir resolves inside OUT and 404s with one stat.
        dh.write(os.path.join(dh.TOP, 'outside.txt'), 'secret')
        esc, s_esc = ask('/../outside.txt')
        self.assertEqual((esc.status, b'secret' in esc.body, len(s_esc)), (404, False, 1), f'traversal GET /../outside.txt stats={s_esc}')

        # Retired page stays 404 even under alternate URL spellings.
        dh.write(os.path.join(dh.OUT, 'account.html'), 'old')
        for retired in ('/account.html', '//account.html', '/./account.html', '/%61ccount.html'):
            self.assertEqual(dh.get(retired, self.jar).status, 404, f'retired page {retired}')

    def test_racing_device_used_skips_noop_store_rewrite(self):
        # Bug it catches (#3546): a racing device_used() whose cooldown is already current inside change_store()
        # still atomically rewrote dashboard-auth.json, while change_store() callbacks returning None must still write.
        dev = dh.device_id('board-test')
        stale_stamp = dh.ds.stamp(time.time() - dh.ds.DEVICE_USED_EVERY - 120)
        replaces, real_replace = [], os.replace

        def count_replace(src, dst):
            if dst == dh.AUTH:
                replaces.append((src, dst))
            return real_replace(src, dst)

        def set_stale(store):
            store['users']['max']['devices'][dev]['used'] = stale_stamp

        with mock.patch.object(dh.ds.os, 'replace', count_replace):
            # A callback returning None still persists its mutation to disk.
            self.assertIsNone(dh.ds.change_store(set_stale))
            self.assertEqual((dh.store()['users']['max']['devices'][dev]['used'], len(replaces)), (stale_stamp, 1))

            paused, go, seen, replies = threading.Event(), threading.Event(), [], []
            real_used = dh.ds.device_used

            def racing_used(name, device, now):
                seen.append(1)
                if len(seen) == 1:
                    paused.set()
                    go.wait(30)
                return real_used(name, device, now)

            t = threading.Thread(target=lambda: replies.append(dh.get('/open.json', self.jar).status))
            with mock.patch.object(dh.ds, 'device_used', racing_used):
                try:
                    t.start()
                    self.assertTrue(paused.wait(30), 'first GET /open.json never reached device_used()')
                    second = dh.get('/open.json', self.jar)
                    self.assertEqual((second.status, len(replaces)), (200, 2), 'second request refreshes used once')
                    st_before = os.stat(dh.AUTH)
                    used_after_second = dh.store()['users']['max']['devices'][dev]['used']
                    self.assertNotEqual(used_after_second, stale_stamp)
                finally:
                    go.set()
                    t.join(30)
            st_after = os.stat(dh.AUTH)
            self.assertEqual((replies, len(replaces), (st_after.st_ino, st_after.st_mtime_ns)),
                             ([200], 2, (st_before.st_ino, st_before.st_mtime_ns)),
                             'racing no-op device_used() must not rewrite dashboard-auth.json')
            # Missing/revoked device inside change_store() also skips rewriting the store file.
            dh.ds.device_used('max', 'missing-device', time.time())
            st_missing = os.stat(dh.AUTH)
            self.assertEqual((len(replaces), (st_missing.st_ino, st_missing.st_mtime_ns)),
                             (2, (st_before.st_ino, st_before.st_mtime_ns)))

    def _race_session(self, first_hook, first_call, second_hook, second_call):
        """Pauses first_call inside first_hook, launches second_call until it waits on LOGIN or enters second_hook,
        releases both, and returns (first_result, second_result, lock_waits, order)."""
        reached, paused, go, order = threading.Event(), threading.Event(), threading.Event(), []
        spy = _SpyLock(reached)
        real_first, real_second = getattr(dh.ds, first_hook), getattr(dh.ds, second_hook)
        out1, out2 = [], []

        def hold(*a, **k):
            order.append(first_hook + '-in')
            paused.set()
            go.wait(30)
            try:
                return real_first(*a, **k)
            finally:
                order.append(first_hook + '-out')

        def trace(*a, **k):
            order.append(second_hook + '-in')
            reached.set()  # wakes the main thread immediately if second_call bypassed LOGIN
            try:
                return real_second(*a, **k)
            finally:
                order.append(second_hook + '-out')

        t1 = threading.Thread(target=lambda: out1.append(first_call()))
        t2 = threading.Thread(target=lambda: out2.append(second_call()))
        with mock.patch.object(dh.ds, 'LOGIN', spy), mock.patch.object(dh.ds, first_hook, hold), \
                mock.patch.object(dh.ds, second_hook, trace):
            try:
                t1.start()
                self.assertTrue(paused.wait(30), f'{first_hook} was never entered')
                t2.start()
                self.assertTrue(reached.wait(30), f'{second_hook} reached neither LOGIN nor {second_hook}')
            finally:
                go.set()
                t1.join(30)
                t2.join(30)
        return out1[0], out2[0], spy.waits, order

    def test_start_and_end_session_serialize_under_login_lock(self):
        # Bug it catches (#3546): POST /logout called end_session() outside LOGIN while POST /login ran start_session()
        # under LOGIN, allowing concurrent login and logout to race SESSIONS and trusted device mutations.
        (login_reply, new_jar), logout_reply, waits, order = self._race_session(
            'start_session', lambda: dh.login(trust=True, label='board-test', send=self.jar),
            'end_session', lambda: dh.post('/logout', {}, self.jar))
        self.assertEqual((login_reply.status, logout_reply.status, waits, order),
                         (200, 200, 1, ['start_session-in', 'start_session-out', 'end_session-in', 'end_session-out']),
                         'POST /logout must wait on LOGIN until POST /login finishes start_session()')
        # Logout after login revokes both the logged-out jar and the session tied to the revoked device.
        self.assertEqual((dh.get('/me', self.jar).status, dh.get('/me', new_jar).status,
                          dh.store()['users']['max']['devices']), (401, 401, {}))

        # Reverse order: POST /login waits on LOGIN while POST /logout is inside end_session().
        jar2 = dh.login(trust=True, label='second')[1]
        logout2, (login2, fresh_jar), waits2, order2 = self._race_session(
            'end_session', lambda: dh.post('/logout', {}, jar2),
            'start_session', lambda: dh.login(trust=True, label='second', send=jar2))
        self.assertEqual((logout2.status, login2.status, waits2, order2),
                         (200, 200, 1, ['end_session-in', 'end_session-out', 'start_session-in', 'start_session-out']),
                         'POST /login must wait on LOGIN until POST /logout finishes end_session()')
        self.assertNotEqual(fresh_jar['pp_device'], jar2['pp_device'])
        self.assertEqual((dh.get('/me', jar2).status, dh.get('/me', fresh_jar).status), (401, 200))

    def test_synchronized_session_preserves_epoch_expiry_and_mfa(self):
        # Bug it catches (#3546): synchronizing login/logout under LOGIN must keep epoch, device expiry, and MFA checks.
        old_session = self.jar.only('pp_session')
        old_epoch = dh.store()['users']['max'].get('epoch')
        # Epoch bump invalidates old sessions and stops stale start_session(); stale session logout drops no new device.
        dh.edit_store(lambda st: dh.ds.bump(st, st['users']['max']))
        kept_jar = dh.login(trust=True, label='kept-dev')[1]
        self.assertEqual(dh.get('/me', old_session).status, 401)
        self.assertEqual(dh.post('/logout', {}, old_session).status, 200)
        self.assertEqual(dh.get('/me', kept_jar).status, 200)
        with dh.ds.LOGIN:
            self.assertIsNone(dh.ds.start_session('max', old_epoch, True, 'stale', time.time(), False))

        # Expired trusted device is rejected and not reused by a new trusted login.
        dev = dh.device_id('kept-dev')
        dh.edit_store(lambda st: st['users']['max']['devices'][dev].update(created=dh.ds.stamp(time.time() - dh.ds.DEVICE_TTL - 60)))
        self.assertEqual(dh.get('/me', kept_jar).status, 401)
        relogin, fresh = dh.login(trust=True, label='re-dev', send=kept_jar)
        self.assertEqual(relogin.status, 200)
        self.assertNotEqual(fresh['pp_device'], kept_jar['pp_device'])

        # MFA enforcement: password step alone returns 202, code step completes under LOGIN, and logout revokes it.
        setup = dh.post('/me', {'action': 'mfa-setup', 'as': dh.as_of(fresh)}, fresh).json()
        code = dh.pyotp.TOTP(setup['secret']).now()
        self.assertEqual(dh.post('/me', {'action': 'mfa-on', 'code': code, 'as': dh.as_of(fresh)}, fresh).status, 200)
        step1, mfa_jar = dh.login(trust=True, label='mfa-dev')
        self.assertEqual((step1.status, 'pp_session' in mfa_jar), (202, False))
        # Password-only start_session() with coded=False is refused once MFA is on.
        cur_epoch = dh.store()['users']['max'].get('epoch')
        with dh.ds.LOGIN:
            self.assertIsNone(dh.ds.start_session('max', cur_epoch, False, '', time.time(), False))
        # Use the step immediately after the one mfa-on consumed, avoiding 30s boundary races.
        taken = dh.store()['users']['max']['totpStep']
        next_code = dh.ds.totp(setup['secret']).generate_otp(taken + 1)
        step2 = dh.code_with(mfa_jar, next_code)
        self.assertEqual((step2.status, dh.get('/me', mfa_jar).status), (200, 200))
        self.assertEqual((dh.post('/logout', {}, mfa_jar).status, dh.get('/me', mfa_jar).status), (200, 401))

    def test_feed_part_revs_only_advance_changed_scopes(self):
        # Bug it catches (#3550 E1): Feed only tracked whole-panel revs, so any live edit to declined.lines or the
        # active project invalidated unchanged declined.heals or unchanged other projects on every SSE panel event.
        d = os.path.join(dh.TOP, 'feed-part-revs')
        os.makedirs(d)
        feed = dh.ds.Feed(d)
        def write_snap(q_s, q_w, cores, line_id, heals_n):
            payload = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {
                'board': {'error': None, 'data': {
                    'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': q_s}],
                    'others': {'widgetshop': {'repo': 'widgetshop', 'queue': [{'issue': q_w}]}},
                }},
                'rules': {'error': None, 'data': {
                    'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'cores': {'slots': cores},
                    'prices': {'overrides': {}, 'names': {}},
                    'others': {'widgetshop': {'repo': 'widgetshop', 'prices': {'overrides': {}, 'names': {}}}},
                }},
                'declined': {'error': None, 'data': {
                    'lines': [{'id': line_id}],
                    'heals': [{'repo': 'sample', 'entries': [{'id': f'e{i}'} for i in range(heals_n)]}],
                }},
            }}
            tmp = feed.path + '.tmp'
            dh.write(tmp, f'window.DATA = {json.dumps(payload)};\n')
            os.replace(tmp, feed.path)
            feed.look()
            return feed.events

        def parse(b):
            return json.loads(b.decode().split('data: ', 1)[1])
        ev1 = write_snap(1, 10, 2, 'l1', 1)
        self.assertEqual(parse(ev1.event('snapshot', 'sample'))['partRevs'],
                         {'board': {'sample': 1, 'widgetshop': 1}, 'rules': {'sample': 1, 'widgetshop': 1}, 'declined': {'heals': 1}})

        # Change only sample's board and declined.lines: widgetshop board and declined.heals partRevs stay at 1.
        ev2 = write_snap(2, 10, 2, 'l2', 1)
        b2 = parse(ev2.event('panel', 'board', 'sample'))
        d2 = parse(ev2.event('panel', 'declined', 'sample'))
        self.assertEqual((b2['rev'], b2['partRevs']), (2, {'sample': 2, 'widgetshop': 1}))
        self.assertEqual((d2['rev'], d2['partRevs']), (2, {'heals': 1}))

        # Change host-level cores on rules and declined.heals: both projects on rules and heals advance.
        ev3 = write_snap(2, 10, 4, 'l2', 2)
        r3 = parse(ev3.event('panel', 'rules', 'sample'))
        d3 = parse(ev3.event('panel', 'declined', 'sample'))
        self.assertEqual((r3['rev'], r3['partRevs']), (2, {'sample': 2, 'widgetshop': 2}))
        self.assertEqual((d3['rev'], d3['partRevs']), (3, {'heals': 2}))

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_startup_bundles_serve_manifest_order_gzip_and_representation_etags(self):
        # Bug it catches (#3630): HTTP Board startup issued 114 separate JS/CSS requests instead of deterministic
        # manifest-derived gzip/ETag bundles, or served shared ETags across plain and gzip representations.
        accept = [('Accept-Encoding', 'gzip')]
        for route in ('/bundle/styles.css', '/bundle/core.js', '/bundle/panels.js'):
            unauth = dh.get(route)
            self.assertEqual((unauth.status, unauth.headers.get('Location')), (302, '/login?next=' + dh.ds.urllib.parse.quote_plus(route)), route)

        root = dh.get('/', self.jar, headers=accept)
        idx = dh.get('/index.html', self.jar, headers=accept)
        self.assertEqual((root.status, idx.status, root.headers.get('Content-Encoding'), root.headers.get('ETag')),
                         (200, 200, 'gzip', idx.headers.get('ETag')))
        html_text = gzip.decompress(root.body).decode('utf-8')
        self.assertIn('<link rel="stylesheet" href="bundle/styles.css" data-fallback="ct-base.css,ct-panels.css,ct-board.css,ct-views.css,ct-floor.css,ct-shell.css">', html_text)
        self.assertIn('<script src="bundle/core.js"></script>\n<script src="bundle/panels.js"></script>\n<script src="boot.js" data-bundles="1" data-init="focus.js,app.js,head.js,panels/index.js,parts/ct-shell-rules.js,parts/ct-notify-rules.js,parts/update-rules.js,parts/update-modal.js,parts/ct-overlays.js,parts/ct-account.js,parts/ct-top.js,terminal-viewport.js,parts/ct-shell-term.js,parts/ct-shell-update.js,parts/ct-shell-alerts.js,parts/ct-notify.js,parts/ct-shell.js"></script>', html_text)
        self.assertNotIn('<link rel="stylesheet" href="ct-base.css">', html_text)
        self.assertNotIn('<script src="app.js"></script>', html_text)
        self.assertEqual(dh.get('/', self.jar, headers=accept + [('If-None-Match', root.headers['ETag'])]).status, 304)

        for route, ctype in (('/bundle/styles.css', 'text/css'), ('/bundle/core.js', 'text/javascript'), ('/bundle/panels.js', 'text/javascript')):
            with self.subTest(route=route):
                plain = dh.get(route, self.jar)
                gz = dh.get(route, self.jar, headers=accept)
                p_tag, g_tag = plain.headers.get('ETag'), gz.headers.get('ETag')
                self.assertEqual((plain.status, plain.headers.get('Content-Type'), plain.headers.get('Content-Encoding'),
                                  plain.headers.get_all('Cache-Control'), plain.headers.get('Vary')),
                                 (200, ctype, None, ['no-cache'], 'Accept-Encoding'))
                self.assertEqual((gz.status, gz.headers.get('Content-Type'), gz.headers.get('Content-Encoding'),
                                  gz.headers.get_all('Cache-Control'), gz.headers.get('Vary')),
                                 (200, ctype, 'gzip', ['no-cache'], 'Accept-Encoding'))
                self.assertTrue(p_tag and g_tag and g_tag == p_tag[:-1] + '-gz"')
                self.assertEqual(gzip.decompress(gz.body), plain.body)
                self.assertEqual(dh.get(route, self.jar, headers=[('If-None-Match', p_tag)]).status, 304)
                self.assertEqual(dh.get(route, self.jar, headers=accept + [('If-None-Match', g_tag)]).status, 304)
                # Representation-specific ETags: a plain ETag must not yield 304 for a gzip request, nor vice versa.
                self.assertEqual(dh.get(route, self.jar, headers=accept + [('If-None-Match', p_tag)]).status, 200)
                self.assertEqual(dh.get(route, self.jar, headers=[('If-None-Match', g_tag)]).status, 200)
                head = dh.get(route, self.jar, method='HEAD')
                self.assertEqual((head.status, head.body, head.headers.get('Content-Length'), head.headers.get('ETag')),
                                 (200, b'', str(len(plain.body)), p_tag))

        # Verify exact manifest order inside each bundle against the shipped files.
        styles_body = dh.get('/bundle/styles.css', self.jar).text
        self.assertEqual(styles_body, '\n'.join(dh.read(os.path.join(dh.VIEW, f)) for f in (
            'ct-base.css', 'ct-panels.css', 'ct-board.css', 'ct-views.css', 'ct-floor.css', 'ct-shell.css')) + '\n')
        core_body = dh.get('/bundle/core.js', self.jar).text
        core_order = [m.group(1) for m in dh.ds.re.finditer(r'^// --- ([^\n]+) ---$', core_body, dh.ds.re.MULTILINE)]
        self.assertEqual(core_order[:17], ['focus.js', 'app.js', 'head.js', 'panels/index.js', 'parts/ct-shell-rules.js', 'parts/ct-notify-rules.js',
                                           'parts/update-rules.js', 'parts/update-modal.js', 'parts/ct-overlays.js', 'parts/ct-account.js', 'parts/ct-top.js',
                                           'terminal-viewport.js', 'parts/ct-shell-term.js', 'parts/ct-shell-update.js', 'parts/ct-shell-alerts.js', 'parts/ct-notify.js', 'parts/ct-shell.js'])
        self.assertEqual(core_order[17:], dh.ds._parse_app_parts(dh.read(os.path.join(dh.VIEW, 'app.js'))))
        self.assertIn('window.__DASH_CORE_OK = true;', core_body)
        panels_body = dh.get('/bundle/panels.js', self.jar).text
        panels_order = [m.group(1) for m in dh.ds.re.finditer(r'^// --- ([^\n]+) ---$', panels_body, dh.ds.re.MULTILINE)]
        man = dh.ds._parse_panels_manifest(dh.read(os.path.join(dh.VIEW, 'panels', 'index.js')))
        self.assertEqual(panels_order, man['parts'] + [f'panels/{pid}.js' for pid in man['panels']])
        self.assertIn('if (window.__DASH_CORE_OK) {', panels_body)
        self.assertIn('} catch (e) {\n  console.error("dashboard bundle: " + "panels/bench.js" + ":", e);\n} finally {\n  window.__DASH_LOADED["panels/bench.js"] = true;\n}', panels_body)
        self.assertEqual(dh.get('/bundle/unknown.js', self.jar).status, 404)

    def _make_bundle_site(self):
        d = os.path.join(dh.TOP, 'bundle-site')
        os.makedirs(os.path.join(d, 'parts'), exist_ok=True)
        os.makedirs(os.path.join(d, 'panels'), exist_ok=True)
        dh.write(os.path.join(d, 'index.html'), '<!doctype html><head>\n<link rel="stylesheet" href="a.css">\n<link rel="stylesheet" href="b.css">\n</head><body>\n<script src="focus.js"></script>\n<script src="app.js"></script>\n<script src="panels/index.js"></script>\n<script src="boot.js"></script>\n</body>\n')
        dh.write(os.path.join(d, 'a.css'), '.a{color:red}')
        dh.write(os.path.join(d, 'b.css'), '.b{color:blue}')
        dh.write(os.path.join(d, 'focus.js'), 'window.F=1;')
        dh.write(os.path.join(d, 'app.js'), "const PARTS = ['parts/app-one.js'];\nwindow.DASH_APP={parts:PARTS};")
        dh.write(os.path.join(d, 'parts/app-one.js'), 'window.A1=1;')
        dh.write(os.path.join(d, 'panels/index.js'), "window.DASH_PANELS = ['alpha', 'beta'];\nwindow.DASH_PARTS = ['parts/p-one.js'];\n")
        dh.write(os.path.join(d, 'parts/p-one.js'), 'window.P1=1;')
        dh.write(os.path.join(d, 'panels/alpha.js'), 'window.ALPHA=1;')
        dh.write(os.path.join(d, 'panels/beta.js'), 'window.BETA=1;')
        dh.write(os.path.join(d, 'boot.js'), '/* boot */')
        return d

    def test_bundle_cache_invalidation_on_edit_reorder_and_304_skips_reads(self):
        # Bug it catches (#3630): editing or reordering a manifest member served a stale bundle ETag/body, or 304 re-read
        # member files from disk instead of checking stats alone.
        d = self._make_bundle_site()
        with mock.patch.object(dh, 'OUT', d):
            p1, c1, s1 = (dh.get(r, self.jar) for r in ('/bundle/panels.js', '/bundle/core.js', '/bundle/styles.css'))
            self.assertEqual((p1.status, c1.status, s1.status), (200, 200, 200))
            self.assertLess(p1.text.index('window.ALPHA=1;'), p1.text.index('window.BETA=1;'))

            # Warm 304 must not read member file bodies from disk.
            reads = []
            real_read = dh.ds._DirReader.read

            def spy_read(self_r, rel):
                reads.append(rel)
                return real_read(self_r, rel)
            with mock.patch.object(dh.ds._DirReader, 'read', spy_read):
                r304 = dh.get('/bundle/panels.js', self.jar, headers=[('If-None-Match', p1.headers['ETag'])])
            self.assertEqual((r304.status, reads), (304, []), '304 must stat only and read zero member bodies')

            # Editing one panel invalidates /bundle/panels.js immediately without invalidating core.js or styles.css.
            alpha = os.path.join(d, 'panels/alpha.js')
            dh.write(alpha, 'window.ALPHA=22;')
            st = os.stat(alpha)
            os.utime(alpha, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000))
            p2 = dh.get('/bundle/panels.js', self.jar, headers=[('If-None-Match', p1.headers['ETag'])])
            self.assertEqual(p2.status, 200)
            self.assertNotEqual(p2.headers['ETag'], p1.headers['ETag'])
            self.assertIn('window.ALPHA=22;', p2.text)
            self.assertEqual(dh.get('/bundle/core.js', self.jar, headers=[('If-None-Match', c1.headers['ETag'])]).status, 304)
            self.assertEqual(dh.get('/bundle/styles.css', self.jar, headers=[('If-None-Match', s1.headers['ETag'])]).status, 304)

            # Reordering panels in panels/index.js invalidates /bundle/panels.js and flips execution order.
            man_path = os.path.join(d, 'panels/index.js')
            dh.write(man_path, "window.DASH_PANELS = ['beta', 'alpha'];\nwindow.DASH_PARTS = ['parts/p-one.js'];\n")
            mst = os.stat(man_path)
            os.utime(man_path, ns=(mst.st_atime_ns, mst.st_mtime_ns + 1_000_000))
            p3 = dh.get('/bundle/panels.js', self.jar, headers=[('If-None-Match', p2.headers['ETag'])])
            self.assertEqual(p3.status, 200)
            self.assertNotEqual(p3.headers['ETag'], p2.headers['ETag'])
            self.assertLess(p3.text.index('window.BETA=1;'), p3.text.index('window.ALPHA=22;'))

            # Gzip responses reuse the shared GZIPPED cache (E1) and server bundle-format edits invalidate bundle and
            # rewritten index.html ETags even when no dashboard file changes (E3).
            idx1 = dh.get('/', self.jar, headers=[('Accept-Encoding', 'gzip')])
            core_gz = dh.get('/bundle/core.js', self.jar, headers=[('Accept-Encoding', 'gzip')])
            self.assertEqual((idx1.status, core_gz.status), (200, 200))
            st_dir = os.stat(d)
            dir_key = (st_dir.st_dev, st_dir.st_ino)
            self.assertIn(('bundle', dir_key, '/bundle/core.js'), dh.ds.GZIPPED)
            self.assertIn(('bundle', dir_key, '/index.html'), dh.ds.GZIPPED)
            with mock.patch.object(dh.ds, 'BUNDLE_FORMAT_REV', dh.ds.BUNDLE_FORMAT_REV + '-next'):
                idx2 = dh.get('/', self.jar, headers=[('Accept-Encoding', 'gzip'), ('If-None-Match', idx1.headers['ETag'])])
                core2 = dh.get('/bundle/core.js', self.jar, headers=[('Accept-Encoding', 'gzip'), ('If-None-Match', core_gz.headers['ETag'])])
                self.assertEqual((idx2.status, core2.status), (200, 200))
                self.assertNotEqual(idx2.headers['ETag'], idx1.headers['ETag'])
                self.assertNotEqual(core2.headers['ETag'], core_gz.headers['ETag'])
        # _bundle_code_stamp() derives BUNDLE_FORMAT_REV from dashboard_server_bundle.py so edits change it on restart.
        code_dir = os.path.join(dh.TOP, 'bundle-code')
        dh.write(os.path.join(code_dir, 'dashboard_server_bundle.py'), '# v1\n')
        with mock.patch.object(dh.ds, 'HERE', code_dir):
            rev1, _ = dh.ds._bundle_code_stamp()
            dh.write(os.path.join(code_dir, 'dashboard_server_bundle.py'), '# v2\n')
            rev2, _ = dh.ds._bundle_code_stamp()
        self.assertNotEqual(rev1, rev2)

    def test_bundle_missing_member_symlink_and_plain_index_fallback(self):
        # Bug it catches (#3630): missing or symlinked bundle members were silently skipped or escaped the served folder
        # instead of returning 404 for individual-file fallback, or non-Board index.html broke under bundle rewriting.
        d = self._make_bundle_site()
        alpha = os.path.join(d, 'panels/alpha.js')
        with mock.patch.object(dh, 'OUT', d):
            os.remove(alpha)
            self.assertEqual(dh.get('/bundle/panels.js', self.jar).status, 404)
            outside = os.path.join(dh.TOP, 'outside-panel.js')
            dh.write(outside, 'window.SECRET=1;')
            os.symlink(outside, alpha)
            self.assertEqual(dh.get('/bundle/panels.js', self.jar).status, 404)
        plain_idx = dh.get('/index.html', self.jar)
        self.assertEqual((plain_idx.status, plain_idx.text), (200, 'page\n'))


class SsotAuditControls(unittest.TestCase):
    """selfheals.ssot snapshot serialization and POST /control routing, validation, stop enforcement and auth."""
    RUN = '0123456789ab'
    PID = 'duplicate-helper:0123456789abcdef'

    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='ssot-test')[1]

    def ctl(self, body, jar=None, origin=dh.U):
        self.out = dh.post('/control', body, self.ct if jar is None else jar, origin=origin)
        return self.out.status

    def ran(self):
        return dh.read(os.path.join(F, 'conveyor-argv')).split('\0')[:-1]

    def test_ssot_snapshot_serialization_and_malformed_inputs(self):
        # Bug it catches (#3671): healssnap() omitted selfheals.ssot, crashed on missing/malformed ssot files, or
        # kept a dead-PID running ssot-audit as running instead of failed.
        conv = os.path.join(dh.ROOT, 'conveyor')
        if conv not in sys.path:
            sys.path.insert(0, conv)
        heals = importlib.import_module('pylib.snapshot.heals')
        acts_mod = importlib.import_module('pylib.snapshot.acts')
        fake_f = lambda st: types.SimpleNamespace(st=st, cards='', main=st, pack='', healsdefault=None, healsfixre=None, healsfixest=None, o={}, get=lambda _k: None, clock=lambda: 0.0)
        with tempfile.TemporaryDirectory() as st, mock.patch.object(heals, 'areamap', lambda _f: None), mock.patch.object(heals, 'healsmap', lambda _f: None):
            self.assertEqual(heals.healssnap(fake_f(st))['ssot'], {'run': None, 'coverage': None, 'open': [], 'dismissed': [], 'filed': []})
            cov = {'scannedFiles': 12, 'skipped': {'vendored': 3}, 'candidateGroupsTotal': 4, 'includedGroups': 2, 'truncated': True, 'truncationReason': 'max_groups'}
            store = {'version': 1, 'lastCoverage': cov, 'findings': [
                {'pairId': self.PID, 'status': 'Open', 'scanId': self.RUN, 'summary': 'dup'},
                {'pairId': 'diverged-contract:1111111111111111', 'status': 'Dismissed', 'dismissReason': 'ok'},
                {'pairId': 'wrapper-bypass:2222222222222222', 'status': 'Filed', 'filedIssue': 42},
                {'pairId': 'duplicate-helper:3333333333333333', 'status': 'Verified', 'verifiedSha': 'a' * 40, 'scanId': []},
                'bad-item', {'pairId': 7, 'status': 'Open'},
            ]}
            ta = os.path.join(st, 'testactions')
            dh.write(os.path.join(ta, 'ssot', 'findings.json'), json.dumps(store))
            done_rec = {'id': self.RUN, 'action': 'ssot-audit', 'state': 'done', 'start': '2026-12-17T10:00:00Z',
                        'end': '2026-12-17T10:01:00Z', 'commit': 'a' * 40, 'cards': [{'n': 2, 'pairId': self.PID, 'title': 'T'}], 'filed': {'1': '#42'}}
            dh.write(os.path.join(ta, f'{self.RUN}.json'), json.dumps(done_rec))
            dh.write(os.path.join(ta, 'ffffffffffff.json'), '{broken json')
            snap = heals.healssnap(fake_f(st))['ssot']
            self.assertEqual((snap['run']['id'], snap['run']['state'], snap['coverage'], len(snap['open']), snap['open'][0]['cardN'], len(snap['dismissed']), len(snap['filed'])),
                             (self.RUN, 'done', cov, 1, 2, 1, 2))
            # E3: a running second audit exposes run.coverage=None during pre-scan (not store.lastCoverage), then reads <id>.facts.
            live_id = 'cccccccccccc'
            dh.write(os.path.join(ta, f'{live_id}.json'), json.dumps({'id': live_id, 'action': 'ssot-audit', 'state': 'running', 'start': '2026-12-17T10:30:00Z', 'pid': os.getpid()}))
            pre = heals.healssnap(fake_f(st))['ssot']
            self.assertEqual((pre['run']['id'], pre['run']['coverage'], pre['coverage']), (live_id, None, cov))
            cov2 = {'scannedFiles': 18, 'skipped': {}, 'candidateGroupsTotal': 4, 'includedGroups': 4, 'truncated': False, 'truncationReason': None}
            dh.write(os.path.join(ta, 'ssot', f'{live_id}.facts'), json.dumps(cov2))
            self.assertEqual(heals.healssnap(fake_f(st))['ssot']['run']['coverage'], cov2)
            os.remove(os.path.join(ta, f'{live_id}.json'))
            # Dead PID on a running audit normalizes to failed; malformed findings.json yields empty lists cleanly.
            dead = subprocess.Popen(['true'])
            dead.wait()
            dh.write(os.path.join(ta, 'bbbbbbbbbbbb.json'), json.dumps({'id': 'bbbbbbbbbbbb', 'action': 'ssot-audit', 'state': 'running', 'start': '2026-12-17T11:00:00Z', 'pid': dead.pid}))
            dh.write(os.path.join(ta, 'ssot', 'findings.json'), '{not-json')
            bad = heals.healssnap(fake_f(st))['ssot']
            self.assertEqual((bad['run']['id'], bad['run']['state'], bad['run']['reason'], bad['open'], bad['dismissed'], bad['filed']),
                             ('bbbbbbbbbbbb', 'failed', acts_mod.DEAD_RUN, [], [], []))

    def test_ssot_valid_control_routing(self):
        # Bug it catches (#3671, #3694, #3789): valid ssot-* actions or NUL-delimited ssot-file payloads (including
        # --batch, tab-indented edited body, priority, and held/queue flags) refused with 400 or misrouted.
        body_ml = "Line one with 'quotes'\n\tindented()\n## Done when\n- Consolidated"
        cases = (
            (act('ssot-audit'), ['testaction', 'ssot-audit']),
            (act('ssot-audit', '--area', 'conveyor/lib', '--model', 'claude:claude-opus-5-5:high'),
             ['testaction', 'ssot-audit', '--area', 'conveyor/lib', '--model', 'claude:claude-opus-5-5:high']),
            (act('ssot-audit-stop', self.RUN), ['testaction', 'ssot-audit', 'stop', self.RUN]),
            (act('ssot-dismiss', self.PID, '--why', 'Intentional parallel'), ['ssot-audit', 'dismiss', self.PID, '--why', 'Intentional parallel']),
            (act('ssot-restore', self.PID), ['ssot-audit', 'restore', self.PID]),
            (act('ssot-file', self.RUN, '--cards', '1,2', '--prio', 'P1', '--held', '--edit', '1', 'Consolidate helpers', body_ml),
             ['ssot-audit', 'file', self.RUN, '--cards', '1,2', '--prio', 'P1', '--held', '--edit', '1', 'Consolidate helpers', body_ml]),
            (act('ssot-file', self.RUN, '--cards', '1,2', '--batch', '--held'),
             ['ssot-audit', 'file', self.RUN, '--cards', '1,2', '--batch', '--held']),
            (act('ssot-file', self.RUN, '--queue', '--prio', 'P3'), ['ssot-audit', 'file', self.RUN, '--queue', '--prio', 'P3']),
        )
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran(), calls().split(' ', 1)[0]), (200, want, f'CONVEYOR_MAIN={HM}'), self.out)

    def test_ssot_invalid_args_and_stop_bypass_refused(self):
        # Bug it catches (#3671, #3694): malformed ssot-* args, duplicate --batch, --batch on pattern-scan-file/suite-plan-file,
        # over-limit title/body, conflicting --held/--queue, bad --prio, or stop bypasses reaching host instead of returning 400.
        bad = [
            act('ssot-audit', '--area', '../etc'), act('ssot-audit', '--area', 'a', '--area', 'b'),
            act('ssot-audit', '--model', 'claude:opus'), act('ssot-audit', '--since', '30d'),
            act('ssot-audit', 'stop', self.RUN), act('ssot-audit-stop'), act('ssot-audit-stop', 'short'),
            act('ssot-audit-stop', 'ZZZZZZZZZZZZ'), act('ssot-audit-stop', self.RUN, 'extra'),
            act('testaction', 'ssot-audit'), act('testaction', 'ssot-audit', 'stop', self.RUN),
            act('ssot-dismiss', 'bad-id', '--why', 'ok'), act('ssot-dismiss', self.PID, '--why', ''),
            act('ssot-dismiss', self.PID, '--why', 'two\nlines'), act('ssot-dismiss', self.PID, '--why', 'x' * 301),
            act('ssot-dismiss', self.PID, '--reason', 'ok'), act('ssot-restore'), act('ssot-restore', 'bad:0123456789abcdef'),
            act('ssot-restore', self.PID, 'extra'), act('ssot-file'), act('ssot-file', 'not-hex'),
            act('ssot-file', self.RUN, '--held', '--queue'), act('ssot-file', self.RUN, '--held', '--held'),
            act('ssot-file', self.RUN, '--cards', '1,2', '--batch', '--batch'),
            act('pattern-scan-file', self.RUN, '--cards', '1,2', '--batch'), act('suite-plan-file', self.RUN, '--cards', '1,2', '--batch'),
            act('ssot-file', self.RUN, '--prio', 'P4'), act('ssot-file', self.RUN, '--prio', 'P1', '--prio', 'P2'),
            act('ssot-file', self.RUN, '--edit', '1', 't' * (dh.ds.TEST_ISSUE_TITLE + 1), 'body'),
            act('ssot-file', self.RUN, '--edit', '1', 'Title', 'b' * (dh.ds.TEST_ISSUE_BODY + 1)),
            act('ssot-file', self.RUN, '--edit', '1', 'Title', 'bad\x1bctrl'), act('ssot-unknown'),
        ]
        for b in bad:
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual((self.ctl(b), calls()), (400, ''), f'{b} -> {self.out!r}')
        # Payload over SSOT_FILE_BODY (each edit within title/body char limits) refused with 413.
        edits = [x for i in range(1, 18) for x in ('--edit', str(i), '€' * 200, '€' * 2500)]
        over = act('ssot-file', self.RUN, *edits)
        self.assertGreater(len(json.dumps(over, separators=(',', ':'), ensure_ascii=False).encode()), dh.ds.SSOT_FILE_BODY)
        fresh_control()
        self.assertEqual((self.ctl(over), calls()), (413, ''), self.out)

    def test_ssot_auth_enforcement(self):
        # Bug it catches (#3671): unauthenticated (401), non-admin member (403), or cross-origin (403) callers running
        # any ssot-* control action.
        self.assertIsNone(dh.cli_add('quinn', PW))
        member = dh.login(trust=True, label='ssot-member', user='quinn')[1]
        bodies = (act('ssot-audit'), act('ssot-audit-stop', self.RUN), act('ssot-dismiss', self.PID, '--why', 'ok'),
                  act('ssot-restore', self.PID), act('ssot-file', self.RUN))
        for b in bodies:
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual((dh.post('/control', b, None).status, calls()), (401, ''), b)
                self.assertEqual((self.ctl(b, member), calls()), (403, ''), b)
                self.assertIn('only an admin', self.out.text)
        fresh_control()
        self.assertEqual((self.ctl(act('ssot-audit'), origin='https://evil.example'), calls()), (403, ''))

    def test_ssot_file_partial_failure_keeps_stdout(self):
        # Bug it catches (E2): on_host() dropped stdout on non-zero ssot-file exit, so partial-failure replies lost filed Card lines.
        stub = os.path.join(HM, 'conveyor', 'conveyor.sh')
        self.addCleanup(dh.control_setup)
        dh.write(stub, "#!/usr/bin/env bash\necho 'Card 2, wave 1: https://github.com/example/sample/issues/95'\n"
                       "echo 'conveyor: card 3 failed' >&2\necho 'conveyor: it and the cards after it were not filed' >&2\nexit 1\n", 0o755)
        fresh_control()
        self.assertEqual(self.ctl(act('ssot-file', self.RUN, '--cards', '2,3')), 409)
        self.assertEqual(self.out.text, 'Card 2, wave 1: https://github.com/example/sample/issues/95\nconveyor: card 3 failed\nconveyor: it and the cards after it were not filed')
        dh.write(stub, "#!/usr/bin/env bash\necho 'conveyor: first' >&2\necho 'conveyor: nothing filed' >&2\nexit 2\n", 0o755)
        fresh_control()
        self.assertEqual((self.ctl(act('ssot-file', self.RUN, '--cards', '2,3')), self.out.text), (409, 'conveyor: nothing filed'))


if __name__ == '__main__':
    unittest.main()
