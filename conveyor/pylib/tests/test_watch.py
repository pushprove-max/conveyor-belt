# SPDX-License-Identifier: Apache-2.0
"""watch.Stream (`conveyor.sh watch`): a snapshot line goes only on a change of content, and the refresh comes every
REFRESH seconds while a card is in flight, IDLE_REFRESH while none is (the idle mode: an empty belt sent the whole
snapshot every 30 s). Run by conveyor/unit/unit.sh when pylib/watch.py changes:
PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/watchpoll.py
import fcntl
import json
import os
import queue
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

from pylib import watch
from pylib.tests.watchhelpers import ENV, Base, load, snap


class EngineFolder(Base):
    # Bug they catch: prune() (lib/install.sh) keeps a version that a running process names, and the feed named none. Its
    # folder went, each read failed, and the Board showed the same cards for 33 minutes.
    def test_the_command_line_of_the_feed_names_its_engine_folder(self):
        with tempfile.TemporaryDirectory() as d:
            seen = os.path.join(d, 'python3')
            with open(seen, 'w') as f:
                f.write('#!/bin/bash\nprintf "%s\\n" "$@"\n')
            os.chmod(seen, 0o755)
            here = os.path.realpath(watch.HERE)
            out = subprocess.run(['bash', '-c', '. "$HERE/commands/watch.sh"'], capture_output=True, text=True, check=True, env={
                **os.environ, 'PATH': d + ':' + os.environ['PATH'], 'HERE': here, 'STATE': d + '/s/loop.json', 'CARDS': d, 'MAIN': d,
                'HOST': d, 'PYMOD': 'pass'}).stdout
        self.assertIn(here + '/', out.splitlines(), 'no argument of the feed is its engine folder')

    def test_the_feed_ends_when_its_engine_folder_is_gone_and_not_on_another_failure(self):
        class Ended(Exception):
            pass
        s = self.stream()
        run = subprocess.CompletedProcess([], 127, '', 'No such file or directory')
        for there, ends in ((False, True), (True, False)):
            s.pending = 'refresh'
            with mock.patch.object(watch, 'run_snapshot', return_value=(run, None)), \
                    mock.patch.object(watch, 'kept_key', return_value=None), \
                    mock.patch.object(watch.os.path, 'exists', return_value=there), \
                    mock.patch.object(watch.Out, 'end', side_effect=Ended), \
                    mock.patch.object(s.cond, 'wait_for', side_effect=[None]), \
                    self.assertRaises(Ended if ends else StopIteration):
                s.snapshots()


class ChangeOnly(Base):
    def test_timed_out_issue_read_reports_failure_and_discards_stale_list(self):
        s = self.stream()
        with open(os.path.join(s.github, 'issues'), 'w') as f:
            f.write('[{"number":9}]')
        with mock.patch.object(subprocess, 'run', side_effect=subprocess.TimeoutExpired('github', 60)):
            self.assertTrue(s.read_github())
        self.assertIsNone(s.github_files()['issues'])
        self.assertIn('timed out', self.send.call_args.kwargs['error'])

    def test_shared_folder_listed_once_and_fixed_names_need_no_scan(self):
        poll = watch.Poll()
        poll.add(self.cards, 'cards', lambda n: n.endswith('.live'))
        poll.add(lambda: self.cards + '/.', 'answered', lambda n: n.endswith('.answered'))
        poll.add(self.state, 'state', watch.STATE_FILES)
        for folder, name in [(self.cards, 'a.live'), (self.cards, 'b.answered'), (self.state, 'cards.jsonl')]:
            with open(os.path.join(folder, name), 'w'):
                pass
        with mock.patch.object(os, 'listdir', wraps=os.listdir) as listing:
            self.assertCountEqual(poll.read(), [('cards', 'a.live'), ('answered', 'b.answered'), ('state', 'cards.jsonl')])
            listing.assert_called_once_with(self.cards)
        os.unlink(os.path.join(self.state, 'cards.jsonl'))
        self.assertEqual(poll.read(), [('state', 'cards.jsonl')])

    # Bug it catches: the host sent the whole snapshot (16 MB on a long history) at every refresh, though only its
    # snapshotAt and snapshotAge were new; and a hash that took those in, or that dropped a real change, fails here.
    def test_a_snapshot_new_only_in_its_date_and_age_sends_no_snapshot_line_and_a_changed_card_does(self):
        s, began = self.stream(), time.monotonic()
        s.send_snapshot('start', began, snap('2026-12-01T00:00:00Z', 0.5, ('c1', 'build', False)))
        s.send_snapshot('refresh', began, snap('2026-12-01T00:05:00Z', 2.25, ('c1', 'build', False)))
        self.assertEqual(self.lines(), [('start', ['build'])],
                         f'two snapshots new only in snapshotAt and snapshotAge sent {self.lines()}, not one line')
        s.send_snapshot('record', began, snap('2026-12-01T00:06:00Z', 0.1, ('c1', 'review', False)))
        self.assertEqual(self.lines(), [('start', ['build']), ('record', ['review'])],
                         f'c1 moved from build to review and the lines sent were {self.lines()}')

    # Bug it catches: an unchanged read was dropped whole, so its new snapshotAt never reached the reader: the Board
    # showed a current snapshot as Old after 60 s, and as rebuilding for ever after a lag line. It also catches a
    # lag line counted from the last full snapshot, not the last dated one.
    def test_an_unchanged_read_sends_a_same_line_with_its_new_date(self):
        s, began = self.stream(), time.monotonic()
        s.send_snapshot('start', began, snap('2026-12-01T00:00:00Z', 0, ('c1', 'build', False)))
        s.sent_at -= 600  # the full snapshot was sent 10 minutes ago
        for at in ('2026-12-01T00:05:00Z', '2026-12-01T00:10:00Z'):
            s.send_snapshot('refresh', time.monotonic(), snap(at, 0, ('c1', 'build', False)))
        same = [c.kwargs for c in self.send.call_args_list if c.args == ('same',)]
        self.assertEqual([(k['why'], k['snapshotAt'], 'snap' in k, k['every']) for k in same],
                         [('refresh', '2026-12-01T00:05:00Z', False, watch.REFRESH), ('refresh', '2026-12-01T00:10:00Z', False, watch.REFRESH)],
                         f'two unchanged reads after the first snapshot, c1 in its build, sent the same lines {same}')
        self.assertEqual(s.kept_lag(), 0, 'the lag after a same line read just now, 10 minutes after the full one')

    # Bug it catches: with an empty belt the next read comes only after IDLE_REFRESH, and the reader showed the
    # snapshot as Old a minute after each read. Each snapshot and same line says when the next read comes (every),
    # as refresh_every() says after this read: IDLE_REFRESH once the belt is empty, not the REFRESH of the last belt.
    def test_each_line_names_when_its_next_read_comes(self):
        s = self.stream()
        s.send_snapshot('start', time.monotonic(), snap('2026-12-01T00:00:00Z', 0, ('c1', 'build', False)))
        s.send_snapshot('record', time.monotonic(), snap('2026-12-01T00:01:00Z', 0))
        s.send_snapshot('refresh', time.monotonic(), snap('2026-12-01T00:06:00Z', 0))
        sent = [(c.args[0], c.kwargs['every']) for c in self.send.call_args_list if c.args[0] in ('snapshot', 'same')]
        self.assertEqual(sent, [('snapshot', watch.REFRESH), ('snapshot', watch.IDLE_REFRESH), ('same', watch.IDLE_REFRESH)],
                         f'c1 in its build, then an empty belt read twice: the lines sent were {sent}')
        self.assertNotEqual(watch.REFRESH, watch.IDLE_REFRESH, 'the two intervals must differ for this test to tell them apart')

    # Bug it catches: a hash kept past its stream (on the class or the module) leaves a reader that connects again
    # with no snapshot at all, as the one it would get is the last one the old stream sent.
    def test_the_first_snapshot_of_a_new_stream_is_sent_though_the_last_stream_sent_the_same(self):
        began = time.monotonic()
        self.stream().send_snapshot('start', began, snap('2026-12-01T00:00:00Z', 0, ('c1', 'build', False)))
        self.stream().send_snapshot('start', began, snap('2026-12-01T00:00:00Z', 0, ('c1', 'build', False)))
        self.assertEqual(self.lines(), [('start', ['build'])] * 2, f'a second stream with the same snapshot sent {self.lines()}')

    # Bug it catches: a push changes lastPushAt, a field of the line and not of the snapshot; a hash of the snapshot
    # alone dropped the line, and the Board kept the push's old time.
    def test_a_new_push_time_alone_sends_a_line(self):
        s, began = self.stream(), time.monotonic()
        s.send_snapshot('start', began, snap('2026-12-01T00:00:00Z', 0))
        with open(os.path.join(self.state, 'pushed'), 'w'):
            pass
        s.send_snapshot('record', began, snap('2026-12-01T00:00:00Z', 0))
        self.assertEqual([w for w, _ in self.lines()], ['start', 'record'], f'the pushed file made and the lines sent were {self.lines()}')

    # Bug it catches (#3050): an empty issues list read again after a follow-up closed had a new read time only in
    # issuesread.json; the feed saw no change, asked no github snapshot, and the Board kept the card's old wait. A new
    # readAt of the same open issue is still no change.
    def test_an_empty_issues_list_with_a_new_read_time_is_a_change(self):
        s = self.stream()
        os.makedirs(s.github, exist_ok=True)

        def put(name, text):
            with open(os.path.join(self.state if name == 'issuesread.json' else s.github, name), 'w') as f:
                f.write(text)
        put('issues', '[{"number":9,"readAt":"2026-11-01T00:00:01Z"}]')
        before = s.github_files()
        put('issues', '[{"number":9,"readAt":"2026-11-01T00:00:03Z"}]')
        self.assertEqual(s.github_files(), before, 'a new readAt alone of the same open issue was a change')
        put('issues', '[]')
        put('issuesread.json', '{"readAt":"2026-11-01T00:00:04Z"}\n')
        before = s.github_files()
        put('issuesread.json', '{"readAt":"2026-11-01T00:00:05Z"}\n')
        self.assertNotEqual(s.github_files(), before, 'an empty list read again later was no change')

    # Bug it catches: omitting ci from github_files() prevented the feed watcher from refreshing when remote check state changed.
    def test_ci_feed_change_is_detected_by_github_files(self):
        s = self.stream()
        os.makedirs(s.github, exist_ok=True)
        ci_path = os.path.join(s.github, 'ci')
        with open(ci_path, 'w') as f:
            f.write('{"mode":"on","state":"red","sha":"' + 'a' * 40 + '"}')
        before = s.github_files()
        with open(ci_path, 'w') as f:
            f.write('{"mode":"on","state":"green","sha":"' + 'a' * 40 + '"}')
        self.assertNotEqual(s.github_files(), before, 'ci feed state change was not detected')


class Refresh(Base):
    # Bug it catches: the host read and sent the snapshot every 30 s with an empty belt; and a card in flight must
    # still get its clock-only changes (a step stuck for want of output) every 30 s.
    def test_the_refresh_is_300_s_with_no_card_in_flight_and_30_s_with_one(self):
        s, began = self.stream(), time.monotonic()
        self.assertEqual(s.refresh_every(), 30, 'before any snapshot was sent (no belt known yet)')
        s.send_snapshot('start', began, snap('t', 0))
        self.assertEqual(s.refresh_every(), 300, 'with an empty belt')
        s.send_snapshot('record', began, snap('t', 0, ('c1', 'build', False)))
        self.assertEqual(s.refresh_every(), 30, 'with c1 in its build')
        s.send_snapshot('record', began, snap('t', 0, ('c1', 'push', True)))
        self.assertEqual(s.refresh_every(), 300, 'with c1 landed, waiting for its push only')
        s.send_snapshot('record', began, snap('t', 0, ('c1', 'push', True), ('c2', 'review', False)))
        self.assertEqual(s.refresh_every(), 30, 'with c1 landed and c2 in its review')

    # Bug it catches: a test or an operator that sets the refresh gets it only while a card is in flight.
    def test_conveyor_watch_refresh_sets_both(self):
        load('7')
        send = mock.patch.object(watch.Out, 'send')  # the module was loaded again: its Out is a new class
        send.start()
        self.addCleanup(send.stop)
        s, began = self.stream(), time.monotonic()
        s.send_snapshot('start', began, snap('t', 0))
        self.assertEqual(s.refresh_every(), 7, f'with {ENV}=7 and an empty belt')
        s.send_snapshot('record', began, snap('t', 0, ('c1', 'build', False)))
        self.assertEqual(s.refresh_every(), 7, f'with {ENV}=7 and c1 in its build')


class Stop(BaseException):
    """Ends Stream.run, which loops for ever, from the ask it was waited for."""


class RunAsks(Base):
    # Bug it catches: run() kept its own REFRESH and never asked refresh_every, so a quiet watch with an empty belt
    # still asked for a snapshot every 30 s (or a busy one only every 300 s). The real run() loop runs here, in a
    # thread, to its first refresh: a direct call of refresh_every cannot show that run() waits on it.
    def run_to_refresh(self, belt, to_refresh=True):
        """run() in a thread until its first refresh ask (to_refresh) or its first loop check; then the case is done."""
        s = self.stream()
        s.snapshots = lambda: None  # no snapshot is built: the belt below stands as the last one sent
        s.githubs = s.first_github.set  # GitHub's first answer is in: the stream starts at once
        s.belt, s.models = belt, {}
        asked, refresh, polled, done = [], threading.Event(), threading.Event(), threading.Event()

        def ask(why):
            asked.append(why)
            if why == 'refresh':
                refresh.set()
                raise Stop

        # Bug it catches: with no refresh asked (the regression the cases name), the worker only stopped at a refresh,
        # so it ran on into the next cases with their mocks gone. run() checks its loop at every poll (POLL): there it
        # ends once the case is done, refresh or not.
        check_loop = s.check_loop

        def check(ask_ps):
            polled.set()
            if done.is_set():
                raise Stop
            return check_loop(ask_ps)

        def run():
            try:
                s.run()
            except Stop:
                pass
        s.ask, s.check_loop = ask, check
        t = threading.Thread(target=run, daemon=True)
        t.start()
        got = (refresh if to_refresh else polled).wait(10)
        done.set()
        t.join(10)
        self.assertFalse(t.is_alive(), "run() did not end in 10 s once the case was done: its thread would run on into the next cases")
        return got, asked

    def test_run_asks_the_idle_refresh_with_no_card_in_flight(self):
        with mock.patch.object(watch, 'REFRESH', 600), mock.patch.object(watch, 'IDLE_REFRESH', 0.2):
            got, asked = self.run_to_refresh({})
        self.assertTrue(got, f'an empty belt, IDLE_REFRESH 0.2 s and REFRESH 600 s: run() asked {asked} in 10 s, no refresh')

    def test_run_asks_the_busy_refresh_with_a_card_in_flight(self):
        with mock.patch.object(watch, 'REFRESH', 0.2), mock.patch.object(watch, 'IDLE_REFRESH', 600):
            got, asked = self.run_to_refresh({'c1': {'card': 'c1', 'step': 'build'}})
        self.assertTrue(got, f'c1 in its build, REFRESH 0.2 s and IDLE_REFRESH 600 s: run() asked {asked} in 10 s, no refresh')

    def test_run_ends_once_the_case_is_done_with_no_refresh_asked(self):
        # Bug it catches: the cases above stop the worker at its refresh ask, so a worker that gets none (both refreshes
        # 600 s here) ran on into the next cases; run_to_refresh asserts it ends at its next poll once done is set.
        with mock.patch.object(watch, 'REFRESH', 600), mock.patch.object(watch, 'IDLE_REFRESH', 600):
            got, asked = self.run_to_refresh({}, to_refresh=False)
        self.assertTrue(got, f'run() checked its loop no time in 10 s (asked {asked})')
        self.assertNotIn('refresh', asked, 'a refresh was asked: the case did not show a worker that gets none')


class LoopNow(Base):
    # Bug it catches: a rebuild past its limit sent a lag line with no counts, so the reader kept the last snapshot's
    # health.loop and building as live, and the pane's rebuilding note spun after the card ended (hooks/sources.ts
    # paneNote). The lag line and the loop lines after it carry what loop.json says now (its odd shapes:
    # test_watchloop.py).
    def loop_json(self, text):
        with open(os.path.join(self.state, 'loop.json'), 'w') as f:
            f.write(text)

    def test_a_timed_out_rebuild_s_lag_line_has_loop_json_s_counts_now(self):
        s = self.stream()
        s.loop, s.sent_at, s.pending = True, time.time() - 90, 'refresh'
        self.loop_json('{"pid": 1, "building": 0, "waiting": 0}')  # the card of the last snapshot's building 1 ended

        def timeout(*_):
            raise watch.SnapshotTimeout(['snapshot'], 120)

        def send(kind, **_):
            if kind == 'snapshot':
                raise Stop  # snapshots() loops for ever: it ends at its first line
        self.send.side_effect = send
        with mock.patch.object(watch, 'run_snapshot', timeout), self.assertRaises(Stop):
            s.snapshots()
        self.assertEqual(self.send.call_args.kwargs.get('loopNow'), {'loop': True, 'building': 0, 'waitingCount': 0},
                         f'loop.json {{"building": 0, "waiting": 0}}: the lag line was {self.send.call_args}')

    def test_each_look_at_the_loop_sends_a_loop_line_when_loop_json_s_counts_changed(self):
        s = self.stream()
        s.started, s.loop = True, True
        s.loop_runs = lambda ask_ps: True  # its process runs: no ps
        steps = [('{"pid": 1, "building": 1, "waiting": 0}', [{'loop': True, 'building': 1, 'waitingCount': 0}]),
                 ('{"pid": 1, "building": 1, "waiting": 0}', []),  # unchanged: no line
                 ('{"pid": 1, "building": 0, "waiting": 0}', [{'loop': True, 'building': 0, 'waitingCount': 0}])]  # the card ended
        for text, want in steps:
            self.send.reset_mock()
            self.loop_json(text)
            s.check_loop(False)
            got = [c.kwargs['loopNow'] for c in self.send.call_args_list if c.args == ('loop',)]
            self.assertEqual(got, want, f'loop.json {text}: the loop lines were {got}')

    def test_each_look_at_the_loop_reads_loop_json_once(self):
        # Bug caught (self-heals list): check_loop parsed loop.json in loop_runs for the process and then again in
        # LoopLines.changed for the counts. One look reads it once, and that read still gives the loop line.
        s = self.stream()
        s.started, s.loop, s.loop_pid = True, True, os.getpid()  # the pid ps confirmed: no ps
        self.loop_json(json.dumps({'pid': os.getpid(), 'building': 1, 'waiting': 0}))
        real, opened = open, []

        def spy(path, *a, **k):
            opened.append(path)
            return real(path, *a, **k)
        with mock.patch('builtins.open', spy):
            s.check_loop(False)
        reads = [p for p in opened if str(p).endswith('loop.json')]
        self.assertEqual(len(reads), 1, f'one look at the loop read loop.json {len(reads)} times')
        got = [c.kwargs['loopNow'] for c in self.send.call_args_list if c.args == ('loop',)]
        self.assertEqual(got, [{'loop': True, 'building': 1, 'waitingCount': 0}], f'the loop lines were {got}')

    def test_run_parses_loop_json_once_on_count_change_and_heartbeat(self):
        # Bug caught (self-heals hbf48527ca2d6): Stream.run() parsed loop.json in its file-change branch and again in
        # check_loop(False), and on a heartbeat parsed it again in check_loop(True). Both paths must read it once.
        pid = os.getpid()

        def run_one(mode, beat):
            self.send.reset_mock()
            self.loop_json(json.dumps({'pid': pid, 'started': 's0', 'building': 1, 'waiting': 0}))
            with mock.patch.object(watch, 'started', return_value='s0') as ps:
                s = self.stream()
                s.snapshots = lambda: None
                s.githubs = s.first_github.set
                s.belt, s.models, s.started = {}, {}, True
                asked, reads, step = [], [], [0]
                s.ask = asked.append
                real = watch.read_loop

                def spy(st):
                    reads.append(step[0])
                    return real(st)

                def sleep(_):
                    step[0] += 1
                    if step[0] == 1:
                        if mode == 'change':
                            self.loop_json(json.dumps({'pid': pid, 'started': 's0', 'building': 0, 'waiting': 0}))
                    else:
                        raise Stop

                ps.reset_mock()
                with mock.patch.object(watch, 'read_loop', spy), mock.patch.object(watch.time, 'sleep', sleep), \
                        mock.patch.object(watch, 'BEAT', beat), mock.patch.object(watch, 'REFRESH', 600), \
                        mock.patch.object(watch, 'IDLE_REFRESH', 600), self.assertRaises(Stop):
                    s.run()
            self.assertEqual(len(reads), 1, f'{mode} poll parsed loop.json {len(reads)} times')
            if mode == 'change':
                self.assertIn('record', asked)
                self.assertEqual([c.kwargs['loopNow'] for c in self.send.call_args_list if c.args == ('loop',)],
                                 [{'loop': True, 'building': 0, 'waitingCount': 0}])
            else:
                self.assertTrue(ps.called, 'heartbeat poll must confirm the loop pid with ps')
                self.assertIn(('beat',), [c.args for c in self.send.call_args_list])

        for mode, beat in (('change', 600), ('beat', 0)):
            with self.subTest(mode=mode):
                run_one(mode, beat)

    @staticmethod
    def _emit_free(s):
        """Whether another thread can take s.emit now: only tells whether the lag line can go first."""
        free = []
        def probe():
            if s.emit.acquire(blocking=False):
                s.emit.release()
                free.append(True)
        p = threading.Thread(target=probe)
        p.start()
        p.join()
        return bool(free)

    @staticmethod
    def _run_snapshots(s):
        try:
            s.snapshots()
        except Stop:
            pass

    def test_a_loop_line_read_before_a_timed_out_rebuild_s_lag_line_never_follows_it(self):
        # Self-heals entry h1a290231952f. Bug caught (review): check_loop read loop.json (building 1) before it took
        # emit; a card ended (building 0), the snapshot thread's lag line sent 0, then check_loop sent its older 1,
        # which the reader laid over the Board until the next poll. The real snapshot thread acts between the read and
        # the send: the last count sent must be the newer 0. Waits for the lag line only where emit lets it go first.
        s = self.stream()
        s.started, s.loop, s.loop_pid, s.pending = True, True, os.getpid(), 'refresh'  # the pid ps confirmed: no ps
        reached, lagged, sent, real = threading.Event(), threading.Event(), [], watch.read_loop
        snap_t = threading.Thread(target=self._run_snapshots, args=(s,), daemon=True)
        def send(kind, **kw):
            sent.append((kind, kw.get('loopNow')))
            if kind == 'snapshot':
                lagged.set()
                raise Stop
        def read(state):
            said = real(state)
            if not snap_t.is_alive() and not lagged.is_set():
                self.loop_json(json.dumps({'pid': os.getpid(), 'building': 0, 'waiting': 0}))  # the card ended
                snap_t.start()
                self.assertTrue(reached.wait(5), 'the snapshot thread never reached its lag line')
                if self._emit_free(s):  # emit is not held over the read: the lag line goes now
                    self.assertTrue(lagged.wait(5), 'the lag line never went')
            return said
        s.kept_lag = lambda: (reached.set(), 5)[1]
        self.send.side_effect = send
        self.loop_json(json.dumps({'pid': os.getpid(), 'building': 1, 'waiting': 0}))
        with mock.patch.object(watch, 'run_snapshot', side_effect=watch.SnapshotTimeout(['snapshot'], 120)), \
                mock.patch.object(watch, 'read_loop', read):
            s.check_loop(False)
            snap_t.join(5)
        self.assertFalse(snap_t.is_alive(), f'the snapshot thread did not end; lines {sent}')
        self.assertEqual(sent[-1][1], {'loop': True, 'building': 0, 'waitingCount': 0},
                         f'loop.json building 1, then 0 before the lag line: the lines were {sent}')


# A feed that times a build out while another build holds the lock (snapshot_timed_out), stopped at once as the Board
# stops it: SIGKILL to its process group. It prints the pids of the processes it started (the pending line's waiter).
FEED_KILLED = r'''
import os, signal, subprocess, sys
from pylib import watch
real, pids = subprocess.Popen, []
def spy(*a, **k):
    p = real(*a, **k)
    pids.append(p.pid)
    return p
subprocess.Popen = spy
watch.snapshot_timed_out(sys.argv[1], 77, watch.kept_key(sys.argv[1]), 2.5)
print(*pids, flush=True)
os.killpg(0, signal.SIGKILL)
'''
# The same feed, stopped at once after the pending file is published, before snapshot_timed_out returns.
FEED_KILLED_AT_WRITE = r'''
import os, signal, subprocess, sys
from pylib import watch
from pylib.snapshot import facts
real, write, pids = subprocess.Popen, facts.writeatomic, []
def spy(*a, **k):
    p = real(*a, **k)
    pids.append(p.pid)
    return p
def published(path, text):
    ok = write(path, text)
    if path.endswith('.pending'):
        print(*pids, flush=True)
        os.killpg(0, signal.SIGKILL)
    return ok
subprocess.Popen, facts.writeatomic = spy, published
watch.snapshot_timed_out(sys.argv[1], 77, watch.kept_key(sys.argv[1]), 2.5)
'''


@unittest.skipUnless(hasattr(os, 'pidfd_open'), 'no pidfd: the waiter, not a child of the test, cannot be waited on')
class PendingOutlivesFeed(unittest.TestCase):
    # A real feed process, killed: only a real process group shows what a stop of the feed ends. The wait on the
    # waiter is an event (a pidfd), which macOS does not have for a process that is not this one's child.
    def test_timed_out_build_line_reaches_the_times_after_the_feed_is_stopped(self):
        """Bug caught (self-heals review): the feed's own thread waited for the lock to add the killed build's pending
        line, so a stop of the feed before the build that held the lock let it go left the line pending until another
        build ran. Here the test holds the lock, the feed is killed, then the lock goes: the line must reach
        snapshot.json.times and its pending file must go, with no build after."""
        self.stopped_feed(FEED_KILLED)

    def test_a_stop_just_after_the_pending_file_is_written_leaves_its_waiter(self):
        """Bug caught (self-heals list, E1): the waiter started only after the pending file was written, so a stop of
        the feed between the two left the line pending with no waiter until another build ran."""
        self.stopped_feed(FEED_KILLED_AT_WRITE)

    def stopped_feed(self, script):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = tmp.name
        fd = os.open(os.path.join(d, 'snapshot.json.lock'), os.O_WRONLY | os.O_CREAT)
        held = [True]

        def release():
            if held[0]:
                held[0] = False
                os.close(fd)
        self.addCleanup(release)
        fcntl.flock(fd, fcntl.LOCK_EX)
        conveyor = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        feed = subprocess.run([sys.executable, '-S', '-c', script, d], env=dict(os.environ, PYTHONPATH=conveyor),
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60, start_new_session=True, check=False)
        self.assertEqual(feed.returncode, -signal.SIGKILL, f'the feed was not killed as the Board stops it: {feed.stderr}')
        pids = [int(p) for p in feed.stdout.split()]
        self.assertEqual(len(pids), 1, f'the feed started no one waiter for the pending line: {feed.stdout!r} {feed.stderr}')
        with open(os.path.join(d, 'snapshot.json.times.77.pending'), encoding='utf-8') as f:
            line = f.read()
        release()
        try:
            gone = os.pidfd_open(pids[0])
        except ProcessLookupError:
            gone = None  # it has ended already
        if gone is not None:
            try:
                self.assertTrue(select.select([gone], [], [], 60)[0], 'the waiter did not end within 60 s of the lock going')
            finally:
                os.close(gone)
        self.assertEqual(sorted(os.listdir(d)), ['snapshot.json.lock', 'snapshot.json.times'])
        with open(os.path.join(d, 'snapshot.json.times'), encoding='utf-8') as f:
            self.assertEqual(f.read(), line)


class LiveStaleWait(Base):
    def test_a_stale_wait_s_action_is_not_laid_over_the_belt(self):
        """Bug caught: the live line laid each card's live action over the belt, so the Board's "now:" showed c7
        waiting on c8 after c8 chose (a later waits.us) to wait on c7: the wait the snapshot shows as none (waitof(),
        snapshot/snapbelt.py). c7's action is none; c8's, a wait that holds, stays."""
        s = self.stream()
        s.belt = {c: {'card': c, 'step': 'waiting', 'landed': False, 'done': {'step': 'land'}} for c in ('c7', 'c8')}
        s.models = {}
        t = '2026-11-10T03:44:10Z'
        for c, on, us in (('c7', 'c8', 1762746250100000), ('c8', 'c7', 1762746250500000)):
            with open(os.path.join(self.cards, c + '.live'), 'w', encoding='utf-8') as f:
                f.write(json.dumps({'step': 'land', 'at': t, 'last': t, 'turns': 0, 'waits': {'on': on, 'paths': ['a.txt'], 'us': us},
                                    'action': f'waiting on card {on}'}))
        got = {c: v['live']['action'] for c, v in s.live_cards().items()}
        self.assertEqual(got, {'c7': None, 'c8': 'waiting on card c7'})


class InputAsks(Base):
    # Bug caught (self-heals): the feed watched only its state files, the live records and the test map, so a change to
    # another input (snapinputs() in commands/snapshot-inputs.sh) asked for no snapshot: a suite plan, a
    # suite run's times, the host file (the tmpfs chip), an answered decision, the pack, the release run or the map the
    # project keeps showed only at the next refresh. The real run() loop runs here, in a thread: a direct call cannot
    # show which files its poll watches.
    def test_each_snapshot_input_asks_for_a_snapshot(self):
        host, own = os.path.join(self.main, 'cfg', 'host.json'), os.path.join(self.main, 'own', 'map.json')
        inputs = [('a suite plan', os.path.join(self.state, 'testactions', 'plan.json')),
                  ('an idle update check', os.path.join(self.main, 'conveyor', 'update-check.json')),
                  ('a decline', os.path.join(self.state, 'declined.jsonl')),
                  # Health stayed stale when only the record server fault or dispatch waits changed.
                  ('a record server fault', os.path.join(self.state, 'record.error')),
                  ('a dispatch wait', os.path.join(self.state, 'dispatch.jsonl')),
                  ('a suite run', os.path.join(self.state, 'suiteruns.jsonl')), ('the host file', host),
                  ('an answered decision', os.path.join(self.cards, 'c1.answered')),
                  ('the pack', os.path.join(self.main, '.conveyor', 'project.json')),
                  ('the release run', os.path.join(self.cards, 'release', 'run.json')), ("the project's own map", own),
                  # Bug caught (self-heals): dropped from MAP_FILES, a change to the map Conveyor makes asked for no
                  # snapshot, and Pulse kept the old map until the next refresh.
                  ('the generated map', os.path.join(self.main, '.conveyor', 'test-map.json')),
                  # Bug caught (self-heals h609e8dfa0387): a test map build waiting for a slot writes only
                  # test-map.build.json, which MAP_FILES missed so the Board kept showing the previous build state.
                  ('the waiting map build', os.path.join(self.main, '.conveyor', 'test-map.build.json'))]
        for _, path in inputs:
            os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(os.path.join(self.state, 'snapshot.live.json.map'), 'w', encoding='utf-8') as f:
            f.write(own + '\n')  # the map the kept build read (commands/snapshot.sh KEPTMAP)
        s = watch.Stream(self.state, self.cards, self.main, host)
        self.addCleanup(shutil.rmtree, s.github, True)
        s.snapshots = lambda: None  # no snapshot is built
        s.githubs = s.first_github.set  # GitHub's first answer is in: the stream starts at once
        s.belt, s.models = {}, {}
        asked, done, check_loop = queue.Queue(), threading.Event(), s.check_loop

        def check(ask_ps):
            if done.is_set():
                raise Stop
            return check_loop(ask_ps)

        def run():
            try:
                s.run()
            except Stop:
                pass
        s.ask, s.check_loop = lambda why: asked.put(why), check
        t = threading.Thread(target=run, daemon=True)
        with mock.patch.object(watch, 'REFRESH', 600), mock.patch.object(watch, 'IDLE_REFRESH', 600):
            t.start()
            try:
                self.assertEqual(asked.get(timeout=10), 'start', 'run() did not start its stream')
                for what, path in inputs:
                    with open(path, 'w', encoding='utf-8') as f:
                        f.write('{}\n')
                    try:
                        got = asked.get(timeout=10)
                    except queue.Empty:
                        got = None
                    self.assertEqual(got, 'record', f'{what} written ({path}): run() asked {got!r} in 10 s, not a snapshot')
                # A mode patch must stream, but asking for a build here starts a publication loop.
                with open(os.path.join(self.state, 'snapshot.live.json'), 'w', encoding='utf-8') as f:
                    f.write('{"control":{"mode":"pause"}}\n')
                self.assertEqual(asked.get(timeout=10), 'kept', 'a publication should ask for a read only')
            finally:
                done.set()
                t.join(10)
        self.assertFalse(t.is_alive(), 'run() did not end in 10 s once the case was done')


class StopMidBuild(Base):
    def test_a_stop_during_a_build_removes_its_stage_folder(self):
        """Bug caught (self-heals): Out.end, the feed's SIGTERM handler, removed only the GitHub folder before
        os._exit, which runs no cleanup: each stop of the feed during a build left its conveyor-snapstages folder in
        the temp folder. Here the stop comes as the build starts; the folder must be gone when Out.end returns."""
        seen = {}

        def popen(args, *, env, **_):
            seen['folder'] = os.path.dirname(env['CONVEYOR_SNAPSTAGES'])
            with mock.patch.object(watch.os, '_exit'):  # the end of the process, which would end this test too
                watch.Out.end()
            seen['after'] = os.path.isdir(seen['folder'])
            raise OSError('the feed was stopped')
        with mock.patch.object(watch.subprocess, 'Popen', popen), self.assertRaises(OSError):
            watch.run_snapshot(dict(os.environ), self.state)
        self.assertEqual((bool(seen.get('folder')), seen.get('after')), (True, False),
                         f'the stage folder {seen.get("folder")} after a stop during the build: still there')


class OriginUrl(unittest.TestCase):
    def test_a_github_origin_that_ends_in_a_slash_gives_its_link(self):
        """Self-heals entry hcd1c947548f9. Bug caught: origin() parsed the remote's URL with a regex of its own, so an
        origin of https://github.com/o/r/ gave the Board no repoUrl, though `conveyor.sh cards` (ghslug()) gave one.
        origin() reads only self.main, so it is called on a stand-in with that alone; a URL of another host gives None."""
        with tempfile.TemporaryDirectory() as d:
            subprocess.run(['git', 'init', '-q', d], check=True)
            got = []
            for url in ('https://github.com/o/r/', 'https://gitlab.com/o/r'):
                subprocess.run(['git', '-C', d, 'remote', 'remove', 'origin'], capture_output=True, check=False)
                subprocess.run(['git', '-C', d, 'remote', 'add', 'origin', url], check=True)
                got.append(watch.Stream.origin(mock.Mock(main=d)))
            self.assertEqual(got, ['https://github.com/o/r', None], 'the links of a GitHub origin ending in / and of another host')

    def test_a_configured_ghes_host_gives_its_own_link(self):
        """Bug caught (E2): origin() called ghslug() and prepended https://github.com/, so a GH_HOST remote linked to
        github.com instead of the GHES host."""
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {'GH_HOST': 'ghe.example.com'}):
            subprocess.run(['git', 'init', '-q', d], check=True)
            got = []
            for url in ('git@ghe.example.com:o/r.git', 'https://github.com/o/r/', 'https://other.example.com/o/r'):
                subprocess.run(['git', '-C', d, 'remote', 'remove', 'origin'], capture_output=True, check=False)
                subprocess.run(['git', '-C', d, 'remote', 'add', 'origin', url], check=True)
                got.append(watch.Stream.origin(mock.Mock(main=d)))
            self.assertEqual(got, ['https://ghe.example.com/o/r', 'https://github.com/o/r', None],
                             'the links of a GHES origin, a github.com origin, and an unconfigured host')

    def test_tracker_host_in_pack_gives_its_own_link(self):
        """Bug caught (self-heals h5d649c3231a9): Stream.origin() sourced ghremote.sh without packget, so a pack
        configured with tracker.host alone returned repoUrl None when GH_HOST was unset (and leaked GH_HOST for gitlab)."""
        from pylib.tests import snapfix
        with tempfile.TemporaryDirectory() as d:
            subprocess.run(['git', 'init', '-q', d], check=True)
            subprocess.run(['git', '-C', d, 'remote', 'add', 'origin', 'git@ghe.example.com:o/r.git'], check=True)
            os.makedirs(os.path.join(d, '.conveyor'))
            pack = os.path.join(d, '.conveyor', 'project.json')
            with open(pack, 'w', encoding='utf-8') as f:
                json.dump({**snapfix.PACK, 'tracker': {'type': 'github', 'host': 'ghe.example.com'}}, f)
            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop('GH_HOST', None)
                self.assertEqual(watch.Stream.origin(mock.Mock(main=d)), 'https://ghe.example.com/o/r')
            with mock.patch.dict(os.environ, {'GH_HOST': 'other.example.com'}):
                self.assertEqual(watch.Stream.origin(mock.Mock(main=d)), 'https://ghe.example.com/o/r')
            with open(pack, 'w', encoding='utf-8') as f:
                json.dump({**snapfix.PACK, 'tracker': {'type': 'gitlab', 'host': 'gitlab.example.com', 'repo': 'o/r'}}, f)
            with mock.patch.dict(os.environ, {'GH_HOST': 'ghe.example.com'}):
                self.assertIsNone(watch.Stream.origin(mock.Mock(main=d)))


class LivePrice(Base):
    def test_running_steps_follow_each_snapshots_prices(self):
        # The feed missed project prices on running steps, then kept removed prices until watch restarted.
        s = self.stream()
        models = {'c1': 'example-model-9', 'c2': 'claude-haiku-5-5'}
        snapshot = snap('t', 0, *((c, 'build', False) for c in models))
        for entry in snapshot['belt']:
            entry['done'] = {'step': 'build', 'usd': 0, 'usdKnown': 0}
            card = entry['card']
            with open(os.path.join(self.cards, card + '.live'), 'w') as f:
                json.dump({'step': 'build', 'model': models[card],
                           'usage': {'input': 1000000, 'write': 0, 'write1h': 0, 'read': 0, 'output': 0}}, f)

        def costs(overrides):
            s.send_snapshot('refresh', time.monotonic(), dict(snapshot, prices={'overrides': overrides}))
            self.assertEqual(self.send.call_args.args, ('live',))
            return {c: (v['usd'], v['usdKnown'], v['notPriced']) for c, v in self.send.call_args.kwargs['cards'].items()}

        rate = {'input': 8, 'output': 40, 'cacheRead': 0.4, 'cacheWrite': 10}
        self.assertEqual(costs(dict.fromkeys(models.values(), rate)), {'c1': (8, 8, 0), 'c2': (8, 8, 0)})
        self.assertEqual(costs({}), {'c1': (None, 0, 1), 'c2': (0.1, 0.1, 0)})


class IssuesNowFeed(Base):
    def _write_pack(self):
        from pylib.tests import snapfix
        os.makedirs(os.path.join(self.main, '.conveyor'), exist_ok=True)
        with open(os.path.join(self.main, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
            json.dump(snapfix.PACK, f)

    def _issue(self, num, title=None, labels=()):
        return {
            'number': num,
            'title': f'issue {num}' if title is None else title,
            'body': '',
            'labels': [{'name': lb} for lb in labels],
            'authorAssociation': 'OWNER',
        }

    @staticmethod
    def _stoppable_githubs(s):
        stop_gh = threading.Event()
        real_wait = s.github_wake.wait

        def run_gh():
            try:
                s.githubs()
            except Stop:
                pass

        def wait_gh(timeout=None):
            if stop_gh.is_set():
                raise Stop
            res = real_wait(timeout)
            if stop_gh.is_set():
                raise Stop
            return res

        return threading.Thread(target=run_gh, daemon=True), stop_gh, wait_gh

    def test_issue_added_during_snapshot_build_emits_issuesNow_before_build_ends(self):
        # D1. Bug it catches: a new issue added while a slow snapshot build runs waited until that build (and the next
        # rebuild) finished before reaching the Board.
        self._write_pack()
        s = self.stream()
        s.started = True
        s.issues_now.note_snapshot({'queue': {'order': [{'issue': 1}], 'holding': [], 'waiting': [], 'skipped': []}, 'belt': []})
        with open(os.path.join(s.github, 'issues'), 'w', encoding='utf-8') as f:
            json.dump([self._issue(1)], f)

        build_started = threading.Event()
        release_build = threading.Event()
        emitted = threading.Event()
        added = threading.Event()
        order = []

        def slow_snapshot(*_):
            build_started.set()
            release_build.wait(10)
            order.append('build-end')
            res = snap('2026-12-21T00:00:02Z', 0)
            res['queue'] = {'order': [{'issue': 1}], 'holding': [], 'waiting': [], 'skipped': []}
            return subprocess.CompletedProcess(['snapshot'], 0, json.dumps(res), ''), None

        def record_send(kind, **kw):
            order.append((kind, kw))
            if kind == 'issuesNow':
                emitted.set()

        self.send.side_effect = record_send
        s.pending = 'record'
        snap_t = threading.Thread(target=lambda: self._run_one_snap(s), daemon=True)
        gh_t, stop_gh, wait_gh = self._stoppable_githubs(s)

        def stub_read_github():
            if not build_started.is_set() or added.is_set():
                return False
            added.set()
            with open(os.path.join(s.github, 'issues'), 'w', encoding='utf-8') as f:
                json.dump([self._issue(1), self._issue(42, title='Filed from plan', labels=['P1', 'area:board'])], f)
            return True

        with mock.patch.object(watch, 'run_snapshot', slow_snapshot), \
                mock.patch.object(watch, 'GITHUB_EVERY', 600), \
                mock.patch.object(s.github_wake, 'wait', wait_gh), \
                mock.patch.object(s, 'read_github', stub_read_github):
            snap_t.start()
            self.assertTrue(build_started.wait(5), 'snapshot build never started')
            gh_t.start()
            s.github_wake.set()
            try:
                self.assertTrue(emitted.wait(5), 'issuesNow was not sent before the snapshot build ended')
                self.assertNotIn('build-end', order, 'snapshot build ended before issuesNow was sent')
            finally:
                release_build.set()
                stop_gh.set()
                s.github_wake.set()
                snap_t.join(5)
                gh_t.join(5)
        self.assertFalse(snap_t.is_alive(), 'snapshot thread did not stop')
        self.assertFalse(gh_t.is_alive(), 'githubs thread did not stop')
        issues_lines = [kw['issues'] for item in order if isinstance(item, tuple) and item[0] == 'issuesNow' for kw in (item[1],)]
        self.assertEqual(issues_lines, [[{
            'issue': 42,
            'title': 'Filed from plan',
            'priority': 'P1',
            'areas': ['area:board'],
            'held': False,
            'now': False,
        }]])

    @staticmethod
    def _run_one_snap(s):
        try:
            with mock.patch.object(s.cond, 'wait', side_effect=Stop):
                s.snapshots()
        except Stop:
            pass

    def test_control_release_emits_issuesNow_with_held_false(self):
        # D2. Bug it catches: releasing a held issue in control.json waited for the next snapshot build instead of
        # emitting issuesNow with held false right away.
        self._write_pack()
        s = self.stream()
        s.snapshots = lambda: None
        s.githubs = s.first_github.set
        s.belt, s.models, s.started = {}, {}, True
        s.issues_now.note_snapshot({'queue': {'order': [], 'holding': [{'issue': 7}], 'waiting': [], 'skipped': []}, 'belt': []})
        with open(os.path.join(s.github, 'issues'), 'w', encoding='utf-8') as f:
            json.dump([self._issue(7, title='Held item', labels=['P1'])], f)
        ctl = os.path.join(self.state, 'control.json')
        with open(ctl, 'w', encoding='utf-8') as f:
            json.dump({'held': [7]}, f)

        emitted = threading.Event()
        polled = threading.Event()
        got = []

        def send(kind, **kw):
            if kind == 'issuesNow':
                got.append(kw['issues'])
                emitted.set()

        self.send.side_effect = send
        done, check_loop = threading.Event(), s.check_loop

        def check(ask_ps):
            polled.set()
            if done.is_set():
                raise Stop
            return check_loop(ask_ps)

        def run():
            try:
                s.run()
            except Stop:
                pass

        s.check_loop = check
        t = threading.Thread(target=run, daemon=True)
        with mock.patch.object(watch, 'REFRESH', 600), mock.patch.object(watch, 'IDLE_REFRESH', 600):
            t.start()
            try:
                self.assertTrue(polled.wait(10), 'run() never completed its initial poll')
                with open(ctl, 'w', encoding='utf-8') as f:
                    json.dump({'held': []}, f)
                self.assertTrue(emitted.wait(10), 'releasing #7 in control.json did not emit issuesNow')
            finally:
                done.set()
                t.join(10)
        self.assertFalse(t.is_alive(), 'run() did not stop')
        self.assertEqual(got, [[{
            'issue': 7,
            'title': 'Held item',
            'priority': 'P1',
            'areas': [],
            'held': False,
            'now': False,
        }]])

    def test_loop_wake_triggers_immediate_github_read_without_snapshot_when_unchanged(self):
        # Bug it catches: touching loop.wake after filing waited up to GITHUB_EVERY (60 s) for the next poll, or
        # mistakenly asked for a snapshot build even when the issue list did not change.
        s = self.stream()
        s.snapshots = lambda: None
        s.belt, s.models, s.started = {}, {}, True
        reads = queue.Queue()
        asked = []
        s.ask = asked.append
        done, check_loop = threading.Event(), s.check_loop
        first = threading.Event()
        polled = threading.Event()

        def stub_read_github():
            reads.put(time.monotonic())
            first.set()
            return False

        def check(ask_ps):
            polled.set()
            if done.is_set():
                raise Stop
            return check_loop(ask_ps)

        def run():
            try:
                s.run()
            except Stop:
                pass

        s.read_github = stub_read_github
        s.check_loop = check
        t = threading.Thread(target=run, daemon=True)
        with mock.patch.object(watch, 'GITHUB_EVERY', 600), \
                mock.patch.object(watch, 'REFRESH', 600), \
                mock.patch.object(watch, 'IDLE_REFRESH', 600):
            t.start()
            try:
                self.assertTrue(first.wait(5), 'initial GitHub read never ran')
                self.assertTrue(polled.wait(5), 'run() never completed its initial poll')
                reads.get(timeout=5)
                wake = os.path.join(self.state, 'loop.wake')
                with open(wake, 'w', encoding='utf-8') as f:
                    f.write('')
                try:
                    reads.get(timeout=5)
                except queue.Empty:
                    self.fail('touching loop.wake did not trigger an immediate GitHub read')
                self.assertEqual(asked, [], f'unchanged GitHub read after loop.wake asked for a snapshot: {asked}')
            finally:
                done.set()
                s.github_wake.set()
                t.join(10)
        self.assertFalse(t.is_alive(), 'run() did not stop')

    def test_first_snapshot_emits_issuesNow_for_issue_filed_during_build(self):
        # E3 (1). Bug caught: updating baseline in send_snapshot() without re-comparing left an issue filed during the
        # first build (while baseline was None) invisible until the next whole snapshot build.
        self._write_pack()
        s = self.stream()
        s.started = True
        sent = []
        self.send.side_effect = lambda kind, **kw: sent.append((kind, kw))

        with open(os.path.join(s.github, 'issues'), 'w', encoding='utf-8') as f:
            json.dump([self._issue(1, labels=['P1']), self._issue(42, title='Filed early', labels=['P1'])], f)
        s.send_issues_now()
        self.assertEqual(sent, [], 'no issuesNow before first baseline')

        first = snap('2026-12-21T00:00:01Z', 0)
        first['queue'] = {'order': [{'issue': 1}], 'holding': [], 'waiting': [], 'skipped': []}
        s.send_snapshot('start', time.monotonic(), first)
        self.assertEqual([k for k, _ in sent], ['snapshot', 'live', 'issuesNow'])
        self.assertEqual([x['issue'] for x in sent[-1][1]['issues']], [42])

    def test_snapshot_with_stale_hold_emits_issuesNow_with_held_false(self):
        # E3 (2). Bug caught: holding #7, starting a build that reads that hold, releasing #7 before the build ends
        # (emitting []), then landing the snapshot with #7 held left #7 stuck held with no held:false line.
        self._write_pack()
        s = self.stream()
        s.started = True
        sent = []
        self.send.side_effect = lambda kind, **kw: sent.append((kind, kw))

        ctl = os.path.join(self.state, 'control.json')
        with open(os.path.join(s.github, 'issues'), 'w', encoding='utf-8') as f:
            json.dump([self._issue(7, title='Toggled', labels=['P1'])], f)
        with open(ctl, 'w', encoding='utf-8') as f:
            json.dump({'held': []}, f)
        queued = snap('2026-12-21T00:00:02Z', 0)
        queued['queue'] = {'order': [{'issue': 7}], 'holding': [], 'waiting': [], 'skipped': []}
        s.send_snapshot('record', time.monotonic(), queued)
        sent.clear()

        with open(ctl, 'w', encoding='utf-8') as f:
            json.dump({'held': [7]}, f)
        s.send_issues_now()
        self.assertEqual([(k, [(x['issue'], x['held']) for x in kw['issues']]) for k, kw in sent],
                         [('issuesNow', [(7, True)])])

        build_started, release_build = threading.Event(), threading.Event()

        def mid_hold_snapshot(*_):
            build_started.set()
            release_build.wait(10)
            res = snap('2026-12-21T00:00:03Z', 0)
            res['queue'] = {'order': [], 'holding': [{'issue': 7}], 'waiting': [], 'skipped': []}
            return subprocess.CompletedProcess(['snapshot'], 0, json.dumps(res), ''), None

        sent.clear()
        s.pending = 'control'
        snap_t = threading.Thread(target=lambda: self._run_one_snap(s), daemon=True)
        with mock.patch.object(watch, 'run_snapshot', mid_hold_snapshot):
            snap_t.start()
            try:
                self.assertTrue(build_started.wait(5), 'snapshot build never started')
                with open(ctl, 'w', encoding='utf-8') as f:
                    json.dump({'held': []}, f)
                s.send_issues_now()
                self.assertEqual([(k, kw['issues']) for k, kw in sent], [('issuesNow', [])])
                sent.clear()
            finally:
                release_build.set()
                snap_t.join(5)
        self.assertFalse(snap_t.is_alive(), 'snapshot thread did not stop')
        self.assertEqual([k for k, _ in sent], ['snapshot', 'live', 'issuesNow'])
        self.assertEqual([(x['issue'], x['held']) for x in sent[-1][1]['issues']], [(7, False)])


if __name__ == '__main__':
    unittest.main()
