# SPDX-License-Identifier: Apache-2.0
"""Unit tests for _TermWsPump in dashboard_server_term_ws.py (split from dashboard-term-ws.test.py):
- Backpressure stall_since reset and zero-progress ACK handling.
- Off-pump local pane-dead probe execution and cross-reconnect probe deduplication.
- WebSocket initial winsize parsing and optional TIOCSWINSZ in _term_spawn_attach.
- Binary BytesMessage / JSON ping grant checks, ping flood cap, closing ignore, and 30s keepalive.
- Close code 1007, _handle_close_event PTY close and double-close guard."""
import errno
import json
import socket
import threading
import time
import unittest
from unittest import mock

import term_ws_helpers as twh
from dashboard_handlers import ds

try:
    import wsproto
    import wsproto.events as ws_events
    import wsproto.utilities as ws_utils
except ImportError:
    raise SystemExit("FAIL: the Board's virtualenv lacks wsproto or h11: run /conveyor-belt:setup") from None

WS_PROTO = 'conveyor-term-v1'
TICKET_PREFIX = 'conveyor-ticket-'
KIB = 1024


class TermWsPumpUnitTests(unittest.TestCase):
    def _new_pump(self, sid, sock=None):
        return twh.make_pump(self, sid, ws_proto=WS_PROTO, ticket_prefix=TICKET_PREFIX,
                             wsproto_mod=wsproto, ws_events=ws_events, ws_utils=ws_utils, sock=sock)

    def test_socket_error_close_audits_error_duration_and_unsent_bytes(self):
        # Bug: socket-error discarded the exception and bytes still in the current send chunk.
        sock = mock.Mock()
        sock.send.side_effect = BrokenPipeError()
        with mock.patch.object(ds.time, 'monotonic', return_value=10) as clock:
            pump, slot, _, _ = self._new_pump('ct-0123456789ab', sock=sock)
            pump.ws_out.extend(b'x' * (pump.chunk_size + 7))
            clock.return_value = 12.5
            pump._flush_ws()
        handler = mock.Mock()
        ds._term_ws_cleanup(handler, 'user', {'user': 'user', 'mode': 'local'}, slot.session_id,
                            -1, mock.Mock(), slot, pump.close_reason)
        handler._term_audit.assert_called_once_with(
            'term-ws-close', 'user', 'user', result='ok', mode='local', sessionId=slot.session_id,
            reason='socket-error', error='BrokenPipeError', durationMs=2500, queuedBytes=pump.chunk_size + 7)

    def test_backpressure_stall_since_resets_on_progress_and_detaches_when_stalled(self):
        # Bug: stall_since was never reset on ACK lowering unacked_bytes or sock.send succeeding while paused,
        # detaching slow-but-draining clients at 30s; no-op ACKs when unacked_bytes == 0 must not extend the timer.
        sid = 'ct-0123456789ab'
        clock = [0.0]
        sent_once = [False]

        class _SlowSendSock:
            def send(self, buf):
                if sent_once[0]:
                    raise BlockingIOError()
                sent_once[0] = True
                return min(len(buf), 16 * KIB)

        with mock.patch.object(ds.time, 'monotonic', side_effect=lambda: clock[0]):
            pump, _, cli_ws, _ = self._new_pump(sid, sock=_SlowSendSock())
            pump.next_dead_check = None
            pump.next_recheck = 999.0
            pump.unacked_bytes = 256 * KIB
            pump._update_backpressure()
            self.assertTrue(pump.pty_paused)
            self.assertEqual(pump.stall_since, 0.0)

            # Partial ACK lowering unacked_bytes (still > 64 KiB) keeps paused and resets stall_since.
            clock[0] = 20.0
            pump._handle_control(json.dumps({'type': 'ack', 'bytes': 64 * KIB}))
            self.assertTrue(pump.pty_paused)
            self.assertEqual(pump.unacked_bytes, 192 * KIB)
            self.assertEqual(pump.stall_since, 20.0)

            # Past 30s from initial pause: must still be open because ACK made forward progress at 20s.
            clock[0] = 35.0
            pump._check_timers(35.0)
            self.assertFalse(pump.closing)

            # Successful partial sock.send while paused above low water resets stall_since again.
            pump.ws_out.extend(b'A' * (32 * KIB))
            clock[0] = 45.0
            pump._flush_ws()
            self.assertEqual(len(pump.ws_inflight), 16 * KIB)
            self.assertTrue(pump.pty_paused)
            self.assertEqual(pump.stall_since, 45.0)
            pump.ws_out.clear()
            pump.ws_inflight = b''

            clock[0] = 60.0
            pump._check_timers(60.0)
            self.assertFalse(pump.closing)

            # No progress for 30s after last send: must detach with 1013 / backpressure-stall.
            clock[0] = 75.0
            pump._check_timers(75.0)
            self.assertTrue(pump.closing)
            self.assertEqual(pump.close_reason, 'backpressure-stall')
            cli_ws.receive_data(bytes(pump.ws_out))
            evs = list(cli_ws.events())
            self.assertEqual(len(evs), 1)
            self.assertEqual((type(evs[0]), evs[0].code), (ws_events.CloseConnection, 1013))

    def test_zero_progress_ack_does_not_reset_stall_since(self):
        # Bug: an ACK frame arriving while unacked_bytes == 0 (paused by queued >= max_ws_out) could reset
        # stall_since without actually draining bytes, keeping a wedged client attached indefinitely.
        sid = 'ct-0123456789ab'
        clock = [100.0]
        with mock.patch.object(ds.time, 'monotonic', side_effect=lambda: clock[0]):
            pump, _, _, _ = self._new_pump(sid)
            pump.next_dead_check = None
            pump.next_recheck = 999.0
            pump.ws_out.extend(b'Z' * pump.max_ws_out)
            pump._update_backpressure()
            self.assertTrue(pump.pty_paused)
            self.assertEqual(pump.stall_since, 100.0)
            clock[0] = 120.0
            pump._handle_control(json.dumps({'type': 'ack', 'bytes': 1024}))
            self.assertEqual(pump.stall_since, 100.0)
            clock[0] = 130.0
            pump._check_timers(130.0)
            self.assertTrue(pump.closing)
            self.assertEqual(pump.close_reason, 'backpressure-stall')

    def test_local_pane_dead_probe_runs_off_pump_thread(self):
        # Bug: local _check_pane_dead ran synchronously on the PTY pump thread, blocking I/O.
        sid = 'ct-0123456789ab'
        pump, _, cli_ws, _ = self._new_pump(sid)
        started = threading.Event()
        release = threading.Event()
        calls = 0

        def slow_probe(target):
            nonlocal calls
            calls += 1
            self.assertEqual(target, sid)
            started.set()
            release.wait(timeout=5)
            return (True, 5)

        self.addCleanup(release.set)
        with mock.patch.object(pump, '_grant_ok', return_value=True), \
                mock.patch.object(ds, 'term_pane_dead_status', side_effect=slow_probe):
            # Must return before release is set (non-blocking) and must not start a second concurrent probe.
            pump._check_timers(pump.next_dead_check)
            self.assertTrue(started.wait(timeout=5), 'background local probe did not start')
            self.assertFalse(pump.closing)
            pump._check_timers(pump.next_dead_check)
            self.assertEqual(calls, 1)

            release.set()
            self.assertIsNotNone(pump._dead_probe_thread)
            pump._dead_probe_thread.join(timeout=5)
            self.assertFalse(pump._dead_probe_thread.is_alive())
            pump._check_timers(time.monotonic())

        self.assertTrue(pump.closing)
        self.assertEqual(pump.close_reason, 'pane-dead')
        cli_ws.receive_data(bytes(pump.ws_out))
        evs = list(cli_ws.events())
        self.assertEqual(len(evs), 2)
        self.assertEqual((type(evs[0]), json.loads(evs[0].data)), (ws_events.TextMessage, {'type': 'exited', 'exitStatus': 5}))
        self.assertEqual((type(evs[1]), evs[1].code), (ws_events.CloseConnection, 1000))

    def test_parse_ws_size_and_spawn_attach_optional_dims(self):
        # Bug: invalid query shapes (unicode digits, huge digit strings, missing pair) must be refused,
        # boundary values 1..500 and 1..200 must pass, and omitting dims must skip TIOCSWINSZ.
        self.assertEqual(ds._term_parse_ws_query(''), (None, None, False))
        self.assertEqual(ds._term_parse_ws_query('cols=1&rows=1'), (1, 1, False))
        self.assertEqual(ds._term_parse_ws_query('cols=500&rows=200'), (500, 200, False))
        for bad in (
            'cols=0&rows=1', 'cols=501&rows=1', 'cols=1&rows=0', 'cols=1&rows=201',
            'cols=80', 'rows=24', 'cols=80&rows=24&x=1', 'cols=80&rows=24&rows=25',
            'cols=80&rows=24&', 'cols=%D9%A8%D9%A0&rows=24', f'cols={"9" * 5000}&rows=24',
        ):
            self.assertIsNone(ds._term_parse_ws_query(bad), f'expected None for {bad[:40]!r}')

        fake_proc = mock.Mock(pid=12345)
        fake_proc.poll.return_value = 0
        with mock.patch.object(ds.os, 'openpty', return_value=(10, 11)), \
                mock.patch.object(ds.os, 'close'), \
                mock.patch.object(ds.os, 'set_blocking'), \
                mock.patch.object(ds, '_term_set_winsize') as m_ws, \
                mock.patch.object(ds.subprocess, 'Popen', return_value=fake_proc) as m_popen:
            master_fd, proc = ds._term_spawn_attach('ct-0123456789ab', attach_argv=['true'])
        self.assertEqual((master_fd, proc), (10, fake_proc))
        m_ws.assert_not_called()
        m_popen.assert_called_once()

        order = []
        with mock.patch.object(ds.os, 'openpty', return_value=(10, 11)), \
                mock.patch.object(ds.os, 'close'), \
                mock.patch.object(ds.os, 'set_blocking'), \
                mock.patch.object(ds, '_term_set_winsize', side_effect=lambda *a: order.append(('ws', a))), \
                mock.patch.object(ds.subprocess, 'Popen', side_effect=lambda *a, **kw: (order.append(('popen',)), fake_proc)[1]):
            ds._term_spawn_attach('ct-0123456789ab', attach_argv=['true'], cols=90, rows=30)
        self.assertEqual(order, [('ws', (10, 90, 30)), ('popen',)])

        # Bug (#4503, #4546): passive=1 query accepted mixed dims/extras, omitted -f ignore-size,
        # skipped initial tmux TIOCSWINSZ, or allowed client resize frames to mutate the passive PTY.
        self.assertEqual(ds._term_parse_ws_query(''), (None, None, False))
        self.assertEqual(ds._term_parse_ws_query('passive=1'), (None, None, True))
        self.assertEqual(ds._term_parse_ws_query('cols=80&rows=24'), (80, 24, False))
        for bad in ('passive=0', 'passive=true', 'passive=1&cols=80&rows=24', 'passive=1&passive=1', 'passive=1&x=1'):
            self.assertIsNone(ds._term_parse_ws_query(bad), f'expected None for {bad!r}')
        with self.assertRaises(ValueError):
            ds._term_spawn_attach('ct-0123456789ab', passive=True)
        with mock.patch.object(ds.os, 'openpty', return_value=(10, 11)), \
                mock.patch.object(ds.os, 'close'), \
                mock.patch.object(ds.os, 'set_blocking'), \
                mock.patch.object(ds, '_term_set_winsize') as m_ws_p, \
                mock.patch.object(ds.subprocess, 'Popen', return_value=fake_proc) as m_popen_p:
            ds._term_spawn_attach('ct-0123456789ab', cols=135, rows=46, passive=True)
        m_ws_p.assert_called_once_with(10, 135, 46)
        argv = m_popen_p.call_args[0][0]
        self.assertEqual(argv[-5:], ['attach-session', '-f', 'ignore-size', '-t', '=ct-0123456789ab'])
        pump, _, _, _ = self._new_pump('ct-0123456789ab')
        pump.passive = True
        with mock.patch.object(ds, '_term_set_winsize') as m_pump_ws:
            pump._handle_control('{"type":"resize","cols":46,"rows":20}')
        m_pump_ws.assert_not_called()

    def test_bytes_message_and_json_ping_enforce_grant(self):
        # Bug (#3762): binary BytesMessage frames and JSON ping bypassed _grant_ok(), letting revoked grants
        # inject PTY bytes or request pong replies.
        sid = 'ct-0123456789ab'
        pump, _, cli_ws, _ = self._new_pump(sid)
        with mock.patch.object(pump, '_grant_ok', return_value=False):
            pump._feed_ws_bytes(cli_ws.send(ws_events.BytesMessage(data=b'secret')))
        self.assertEqual(bytes(pump.pty_in), b'')
        self.assertTrue(pump.closing)
        self.assertEqual(pump.close_reason, 'grant-revoked')
        cli_ws.receive_data(bytes(pump.ws_out))
        evs = list(cli_ws.events())
        self.assertEqual((type(evs[-1]), evs[-1].code), (ws_events.CloseConnection, 1008))

        pump2, _, cli_ws2, _ = self._new_pump(sid)
        with mock.patch.object(pump2, '_grant_ok', return_value=False):
            pump2._handle_control('{"type":"ping"}')
        self.assertTrue(pump2.closing)
        self.assertEqual(pump2.close_reason, 'grant-revoked')
        cli_ws2.receive_data(bytes(pump2.ws_out))
        evs2 = list(cli_ws2.events())
        self.assertEqual([(type(e), getattr(e, 'code', None)) for e in evs2], [(ws_events.CloseConnection, 1008)])

    def test_ping_flood_cap_closing_ignore_and_keepalive(self):
        # Bug (#3762): ping/pong replies ignored max_ws_out, WS Ping ran while closing, and no 30s keepalive fired.
        sid = 'ct-0123456789ab'
        clock = [0.0]
        with mock.patch.object(ds.time, 'monotonic', side_effect=lambda: clock[0]):
            pump, _, cli_ws, _ = self._new_pump(sid)
            pump.max_ws_out = 64
            pump.ws_out.extend(b'x' * 55)
            with mock.patch.object(pump, '_grant_ok', return_value=True):
                for _ in range(10):
                    pump._handle_control('{"type":"ping"}')
                    pump._feed_ws_bytes(cli_ws.send(ws_events.Ping(payload=b'0123456789')))
            self.assertLessEqual(len(pump.ws_out), pump.max_ws_out)

            # WS Ping received after closing must be ignored without appending a Pong.
            pump.closing = True
            before = len(pump.ws_out)
            pump._feed_ws_bytes(cli_ws.send(ws_events.Ping(payload=b'late')))
            self.assertEqual(len(pump.ws_out), before)

            # Server keepalive sends a WS Ping every 30 s when idle and open.
            pump2, _, cli_ws2, _ = self._new_pump(sid)
            pump2.next_dead_check = None
            pump2.next_recheck = 999.0
            self.assertEqual(pump2._select_timeout(), 30.0)
            clock[0] = 29.9
            pump2._check_timers(29.9)
            self.assertEqual(bytes(pump2.ws_out), b'')
            clock[0] = 30.0
            pump2._check_timers(30.0)
            cli_ws2.receive_data(bytes(pump2.ws_out))
            self.assertTrue(any(isinstance(e, ws_events.Ping) for e in cli_ws2.events()))

    def test_close_code_1007_close_pty_and_double_close(self):
        # Bug (#3762): _handle_control sent 1003 instead of 1007, _handle_close_event skipped _close_pty(),
        # and _feed_ws_bytes double-closed on CloseConnection event_hint.
        sid = 'ct-0123456789ab'
        pump, _, cli_ws, _ = self._new_pump(sid)
        pump._handle_control('{bad-json')
        cli_ws.receive_data(bytes(pump.ws_out))
        evs = list(cli_ws.events())
        self.assertEqual((type(evs[0]), evs[0].code), (ws_events.CloseConnection, 1007))

        pump2, _, cli_ws2, _ = self._new_pump(sid)
        self.assertTrue(pump2.pty_open)
        pump2._feed_ws_bytes(cli_ws2.send(ws_events.CloseConnection(code=1000)))
        self.assertTrue(pump2.closing)
        self.assertFalse(pump2.pty_open)
        self.assertEqual(pump2.close_reason, 'client-closed')

        pump3, _, _, _ = self._new_pump(sid)
        hint = ws_events.CloseConnection(code=1002, reason='hint')
        sent_events = []

        def record_send(ev):
            sent_events.append(ev)
            if sum(isinstance(x, ws_events.CloseConnection) for x in sent_events) > 1:
                raise ws_utils.LocalProtocolError('double close')
            return b'c'

        with mock.patch.object(pump3.ws, 'receive_data',
                               side_effect=ws_utils.RemoteProtocolError('bad', event_hint=hint)), \
                mock.patch.object(pump3.ws, 'send', side_effect=record_send):
            pump3._feed_ws_bytes(b'\x00')
        self.assertEqual(sent_events, [hint])
        self.assertTrue(pump3.closing)
        self.assertFalse(pump3.pty_open)
        self.assertEqual(pump3.close_reason, 'ws-protocol-error')

    def test_dead_probe_deduplicated_across_reconnects(self):
        # Bug (#3762): per-pump _dead_probe_inflight allowed hung SSH probes to spawn unbounded daemon threads
        # across disconnects/reconnects to the same session_id.
        sid = 'host-ct-deadprobe01'
        pump1, _, _, _ = self._new_pump(sid)
        pump2, _, _, _ = self._new_pump(sid)
        started = threading.Event()
        release = threading.Event()
        calls = 0

        def slow_probe(target):
            nonlocal calls
            calls += 1
            started.set()
            release.wait(timeout=5)
            return (False, None)

        self.addCleanup(release.set)
        with mock.patch.object(ds, 'term_pane_dead_status', side_effect=slow_probe):
            pump1._check_pane_dead(pump1.next_dead_check)
            self.assertTrue(started.wait(timeout=5))
            prev_next = pump2.next_dead_check
            pump2._check_pane_dead(prev_next)
            self.assertEqual(calls, 1)
            self.assertIsNone(pump2._dead_probe_thread)
            self.assertGreater(pump2.next_dead_check, prev_next)
            release.set()
            pump1._dead_probe_thread.join(timeout=5)
            pump2._check_pane_dead(pump2.next_dead_check)
            self.assertIsNotNone(pump2._dead_probe_thread)
            pump2._dead_probe_thread.join(timeout=5)
            self.assertEqual(calls, 2)

    def test_shutdown_triggers_1012_clamps_deadline_refuses_new_slots_and_bounds_stalled(self):
        # Bug (#3764 slice 2): _TermAttachment/_TermWsPump lacked a server-restart shutdown signal (1012),
        # so SIGTERM could not wake active pumps to send 1012, clamp already-closing deadlines, refuse new
        # slots during shutdown, or bound stalled clients within the 2s exit budget.
        self.addCleanup(setattr, ds, 'TERM_WS_SHUTTING_DOWN', False)
        self.addCleanup(lambda: ds.TERM_ATTACHMENTS.clear())

        sid = 'ct-0123456789ab'
        pump, slot, cli_ws, _ = self._new_pump(sid)
        with ds.TERM_ATTACH_LOCK:
            ds.TERM_ATTACHMENTS.add(slot)
        deadline = time.monotonic() + 1.0
        slots = ds.term_ws_begin_shutdown(deadline)
        self.assertIn(slot, slots)
        self.assertTrue(ds.TERM_WS_SHUTTING_DOWN)
        self.assertTrue(slot.shutdown.is_set())
        self.assertEqual(slot.shutdown_deadline, deadline)

        pump._begin_shutdown_close()
        self.assertTrue(pump.closing)
        self.assertEqual(pump.close_reason, 'server-restart')
        self.assertLessEqual(pump.close_deadline, deadline)
        cli_ws.receive_data(bytes(pump.ws_out))
        evs = list(cli_ws.events())
        self.assertEqual(len(evs), 1)
        self.assertEqual((type(evs[0]), evs[0].code, evs[0].reason),
                         (ws_events.CloseConnection, 1012, 'service restart'))

        # A pump that is already closing with a longer deadline must be clamped to shutdown_deadline.
        pump2, slot2, _, _ = self._new_pump('ct-abcdef012345')
        pump2.closing = True
        pump2.close_deadline = time.monotonic() + 30.0
        slot2.trigger_shutdown(time.monotonic() + 0.2)
        pump2._begin_shutdown_close()
        self.assertAlmostEqual(pump2.close_deadline, slot2.shutdown_deadline)

        # A new upgrade arriving during shutdown must be refused with 503 before HTTP 101.
        handler = mock.Mock()
        self.assertIsNone(ds._term_ws_acquire_slot(handler, 'max', 'max', 'ct-newslot00001'))
        handler.reply.assert_called_once()
        self.assertEqual(handler.reply.call_args[0][0], 503)

        # A stalled client waiting on TLS write must exit at shutdown_deadline without blocking past it.
        class _WantReadSock:
            def fileno(self):
                return sock_fd

            def send(self, _buf):
                raise ds.ssl.SSLWantReadError('stalled tls write')

            def recv(self, _n):
                raise BlockingIOError()

        pump3, slot3, _, raw_sock = self._new_pump('ct-stalled00001')
        sock_fd = raw_sock.fileno()
        pump3.sock = _WantReadSock()
        pump3.sock_write_want_read = True
        pump3.next_dead_check = None
        pump3.next_recheck = time.monotonic() + 999.0
        slot3.trigger_shutdown(time.monotonic() + 0.15)
        t0 = time.monotonic()
        reason = pump3.run(b'')
        elapsed = time.monotonic() - t0
        self.assertEqual(reason, 'server-restart')
        self.assertLess(elapsed, 0.8)

    def _drain_socket(self, sock):
        chunks = []
        while True:
            try:
                chunk = sock.recv(4096)
            except OSError:
                break
            if not chunk:
                break
            chunks.append(chunk)
        return b''.join(chunks)

    def test_remote_dead_probe_wakes_selector_before_recheck(self):
        # Bug (self-heals hfcaa0a6be7f3): _run_dead_probe set _dead_probe_done without calling slot.wake(),
        # leaving a quiet dead remote pane Connected in sel.select() until next_recheck / next_dead_check.
        sid = 'host-ct-wakeprobe01'
        my_srv, my_cli = socket.socketpair()
        my_srv.setblocking(False)
        my_cli.settimeout(2.0)
        pump, slot, cli_ws, _ = self._new_pump(sid, sock=my_srv)
        pump.recheck_interval = 30.0
        now = time.monotonic()
        pump.next_recheck = now + 30.0
        pump.next_keepalive = now + 30.0
        pump.next_dead_check = now

        started, release, in_select = threading.Event(), threading.Event(), threading.Event()
        select_timeouts, result = [], []
        real_select = pump.sel.select

        def spy_select(timeout=None):
            select_timeouts.append(timeout)
            in_select.set()
            return real_select(timeout)

        def slow_probe(target):
            self.assertEqual(target, sid)
            started.set()
            release.wait(timeout=5.0)
            return (True, 9)

        pump_thread = threading.Thread(target=lambda: result.append(pump.run(b'')),
                                       name='test-term-ws-pump', daemon=True)
        raw = b''
        try:
            with mock.patch.object(pump.sel, 'select', side_effect=spy_select), \
                    mock.patch.object(ds, 'term_pane_dead_status', side_effect=slow_probe):
                pump_thread.start()
                self.assertTrue(started.wait(timeout=5.0), 'remote dead probe did not start')
                self.assertTrue(in_select.wait(timeout=5.0), 'pump did not enter sel.select()')
                self.assertGreater(select_timeouts[0], 10.0, 'sel.select() was not waiting for recheck interval')
                release.set()
                # Without slot.wake(), sel.select() stays blocked for ~30 s until next_recheck/next_dead_check.
                pump_thread.join(timeout=2.0)
                self.assertFalse(pump_thread.is_alive(), 'dead probe did not wake sel.select() before recheck')
        finally:
            release.set()
            slot.trigger_shutdown(time.monotonic() + 1.0)
            if pump_thread.ident is not None:
                pump_thread.join(timeout=5.0)
            if pump._dead_probe_thread is not None:
                pump._dead_probe_thread.join(timeout=5.0)
            slot.close_wake_pipe()
            my_srv.close()
            raw = self._drain_socket(my_cli)
            my_cli.close()

        self.assertEqual(result, ['pane-dead'])
        cli_ws.receive_data(raw)
        evs = list(cli_ws.events())
        self.assertEqual(len(evs), 2)
        self.assertEqual((type(evs[0]), json.loads(evs[0].data)),
                         (ws_events.TextMessage, {'type': 'exited', 'exitStatus': 9}))
        self.assertEqual((type(evs[1]), evs[1].code), (ws_events.CloseConnection, 1000))

    @staticmethod
    def _fake_pty_read(steps, asked=None):
        def fake_read(_fd, n):
            if asked is not None:
                asked.append(n)
            item = steps.pop(0)
            if isinstance(item, BaseException):
                raise item
            return item[:n]
        return fake_read

    def test_read_pty_coalesces_bursts_and_stops_on_wouldblock(self):
        # Bug (#3847): single os.read() per selector turn split bursty PTY output into multiple small WS frames.
        for label, stop_err in (
            ('BlockingIOError', BlockingIOError('empty')),
            ('EAGAIN', OSError(errno.EAGAIN, 'try again')),
            ('EWOULDBLOCK', OSError(errno.EWOULDBLOCK, 'would block')),
        ):
            with self.subTest(stop=label):
                pump, _, cli_ws, _ = self._new_pump('ct-coalesce0001')
                pump.chunk_size = 64
                asked = []
                steps = [b'ab', b'cde', b'fghi', stop_err]

                with mock.patch.object(ds.os, 'read', side_effect=self._fake_pty_read(steps, asked)):
                    pump._read_pty()

                self.assertEqual(asked, [64, 62, 59, 55])
                self.assertEqual(pump.unacked_bytes, 9)
                self.assertTrue(pump.pty_open)
                self.assertFalse(pump.closing)
                cli_ws.receive_data(bytes(pump.ws_out))
                evs = list(cli_ws.events())
                self.assertEqual([(type(e), e.data) for e in evs], [(ws_events.BytesMessage, b'abcdefghi')])

        # Immediate EAGAIN with no bytes ready must emit nothing and leave the PTY open.
        pump_empty, _, _, _ = self._new_pump('ct-coalesce0002')
        with mock.patch.object(ds.os, 'read', side_effect=BlockingIOError('empty')):
            pump_empty._read_pty()
        self.assertEqual((bytes(pump_empty.ws_out), pump_empty.unacked_bytes, pump_empty.pty_open, pump_empty.closing),
                         (b'', 0, True, False))

    def test_read_pty_caps_coalesced_frame_at_chunk_size(self):
        # Bug (#3847): coalescing past chunk_size would exceed the 16 KiB WS binary frame limit and starve timers.
        pump, _, cli_ws, _ = self._new_pump('ct-chunkcap0001')
        pump.chunk_size = 10
        asked = []
        steps = [b'0123', b'4567', b'89', b'tail', BlockingIOError('empty')]

        with mock.patch.object(ds.os, 'read', side_effect=self._fake_pty_read(steps, asked)):
            pump._read_pty()
            self.assertEqual(asked, [10, 6, 2])
            self.assertEqual(pump.unacked_bytes, 10)
            self.assertTrue(pump.pty_open)
            self.assertFalse(pump.closing)

            pump._read_pty()

        self.assertEqual(asked, [10, 6, 2, 10, 6])
        self.assertEqual(pump.unacked_bytes, 14)
        cli_ws.receive_data(bytes(pump.ws_out))
        evs = list(cli_ws.events())
        self.assertEqual([(type(e), e.data) for e in evs],
                         [(ws_events.BytesMessage, b'0123456789'), (ws_events.BytesMessage, b'tail')])

    def test_read_pty_emits_trailing_bytes_before_eof_or_error_close(self):
        # Bug (#3847): closing on EOF/EIO/EBADF before flushing accumulated bytes would drop trailing PTY output
        # or emit BytesMessage after CloseConnection (invalid WS frame order).
        for label, term_item in (
            ('EOF', b''),
            ('EIO', OSError(errno.EIO, 'input/output error')),
            ('EBADF', OSError(errno.EBADF, 'bad fd')),
        ):
            with self.subTest(end=label):
                pump, _, cli_ws, _ = self._new_pump('ct-trailing0001')
                pump.chunk_size = 64
                steps = [b'last-', b'bytes', term_item]

                with mock.patch.object(ds.os, 'read', side_effect=self._fake_pty_read(steps)):
                    pump._read_pty()

                self.assertFalse(pump.pty_open)
                self.assertTrue(pump.closing)
                self.assertEqual(pump.close_reason, 'pty-eof')
                self.assertEqual(pump.unacked_bytes, 10)
                cli_ws.receive_data(bytes(pump.ws_out))
                evs = list(cli_ws.events())
                self.assertEqual(len(evs), 2)
                self.assertEqual((type(evs[0]), evs[0].data), (ws_events.BytesMessage, b'last-bytes'))
                self.assertEqual((type(evs[1]), evs[1].code), (ws_events.CloseConnection, 1000))

            with self.subTest(immediate=label):
                pump2, _, cli_ws2, _ = self._new_pump('ct-trailing0002')
                if isinstance(term_item, BaseException):
                    cm = mock.patch.object(ds.os, 'read', side_effect=term_item)
                else:
                    cm = mock.patch.object(ds.os, 'read', return_value=term_item)
                with cm:
                    pump2._read_pty()
                self.assertFalse(pump2.pty_open)
                self.assertTrue(pump2.closing)
                self.assertEqual(pump2.close_reason, 'pty-eof')
                self.assertEqual(pump2.unacked_bytes, 0)
                cli_ws2.receive_data(bytes(pump2.ws_out))
                evs2 = list(cli_ws2.events())
                self.assertEqual([(type(e), e.code) for e in evs2], [(ws_events.CloseConnection, 1000)])

    def test_passive_window_size_parser_sync_and_fatal_error(self):
        # Bug (#4546 D1/D2): passive window-size parsing missed status rows or accepted bad shapes,
        # pump failed to emit initial/updated size frames or call TIOCSWINSZ on resize, or failed to
        # emit an error frame and close when initial size could not be read.
        self.assertEqual(ds._term_parse_window_size('135\t45\ton\n'), (135, 46))
        self.assertEqual(ds._term_parse_window_size('135\t45\t1\n'), (135, 46))
        self.assertEqual(ds._term_parse_window_size('135\t45\t2\n'), (135, 47))
        self.assertEqual(ds._term_parse_window_size('135\t45\toff\n'), (135, 45))
        self.assertEqual(ds._term_parse_window_size('135\t45\t0\n'), (135, 45))
        for bad in ('', '135\t45\n', '135\t45\ton\nextra\n', '0\t45\ton\n', '135\t0\ton\n',
                    '135\t45\t6\n', '135\t45\tweird\n', '501\t45\ton\n', '135\t200\ton\n'):
            self.assertIsNone(ds._term_parse_window_size(bad), f'expected None for {bad!r}')

        panes_out = '0\t\t1\t0\t90\t30\ton\n0\t\t1\t1\t135\t45\t2\n0\t\t0\t1\t80\t24\t2\n'
        self.assertEqual(ds._term_parse_passive_status(panes_out), ((False, None), (135, 47)))
        self.assertEqual(ds._term_parse_passive_status('0\t\t1\t1\t135\t45\tbad\n'), ((False, None), None))
        self.assertEqual(ds._term_parse_passive_status('0\t\t1\t1\t135\t45\n'), (None, None))

        class _CapSock:
            def __init__(self):
                self.sent = bytearray()

            def send(self, buf):
                self.sent.extend(buf)
                return len(buf)

        cap_sock = _CapSock()
        pump, _, cli_ws, _ = self._new_pump('ct-passivesz01', sock=cap_sock)
        pump.passive = True
        pump.pty_size = (135, 46)
        pump._pump_start(b'')
        first_bytes = bytes(cap_sock.sent) + bytes(pump.ws_out)
        cap_sock.sent.clear()
        pump.ws_out.clear()
        with mock.patch.object(ds, '_term_set_winsize') as m_ws:
            pump._apply_pane_dead((False, None), time.monotonic(), size=(120, 41))
        m_ws.assert_called_once_with(pump.master_fd, 120, 41)
        self.assertEqual(pump.pty_size, (120, 41))
        cli_ws.receive_data(first_bytes + bytes(pump.ws_out))
        msgs = [json.loads(e.data) for e in cli_ws.events() if isinstance(e, ws_events.TextMessage)]
        self.assertEqual(msgs, [
            {'type': 'size', 'cols': 135, 'rows': 46},
            {'type': 'size', 'cols': 120, 'rows': 41},
        ])

        err_sock = _CapSock()
        err_pump, _, err_cli_ws, _ = self._new_pump('ct-passivesz02', sock=err_sock)
        err_pump.passive = True
        err_pump.pty_open = False
        err_pump.fatal_error = 'Could not read terminal window size.'
        err_pump._pump_start(b'')
        err_cli_ws.receive_data(bytes(err_sock.sent) + bytes(err_pump.ws_out))
        evs = list(err_cli_ws.events())
        self.assertEqual(json.loads(evs[0].data), {'type': 'error', 'message': 'Could not read terminal window size.'})
        self.assertEqual((type(evs[1]), evs[1].code), (ws_events.CloseConnection, 1011))

    def test_copy_mode_control_allowlist_idle_tracking_stop_and_grant(self):
        # Bug (#4550 slice 1): idle WS made copy-mode calls, tracking kept polling after copy mode ended
        # or mouse-mode programs showed ↓ Latest, or revoked grants bypassed _require_grant on exitCopyMode.
        self.assertEqual(ds._term_parse_control_msg('{"type":"copyModeTrack"}'), ('copyModeTrack', None))
        self.assertEqual(ds._term_parse_control_msg('{"type":"exitCopyMode"}'), ('exitCopyMode', None))
        for bad in ('{"type":"copyModeTrack","extra":1}', '{"type":"exitCopyMode","x":true}'):
            self.assertEqual(ds._term_parse_control_msg(bad)[0], None)

        self.assertEqual(ds._term_parse_copy_mode_status('copy-mode\t0\n'), (True, False))
        self.assertEqual(ds._term_parse_copy_mode_status('\t1\n'), (False, True))
        self.assertEqual(ds._term_parse_copy_mode_status('tree-mode\t0\n'), (False, False))
        for bad_out in ('', 'copy-mode\n', 'copy-mode\t2\n', 'copy-mode\t0\nextra\n'):
            self.assertIsNone(ds._term_parse_copy_mode_status(bad_out), f'expected None for {bad_out!r}')

        def drain_msgs(pump, cli_ws):
            raw = bytes(pump.ws_out)
            pump.ws_out.clear()
            if not raw:
                return []
            cli_ws.receive_data(raw)
            return [json.loads(e.data) for e in cli_ws.events() if isinstance(e, ws_events.TextMessage)]

        # 1. Idle pump makes zero copy-mode calls.
        sid = 'ct-copymode001'
        pump, _, cli_ws, _ = self._new_pump(sid)
        with mock.patch.object(pump, '_grant_ok', return_value=True), \
                mock.patch.object(ds._term, 'term_copy_mode_status', side_effect=AssertionError('idle call')):
            pump._check_timers(time.monotonic() + 10.0)
        self.assertIsNone(pump.next_copy_check)

        # 2. Revoked grant closes 1008 on both copyModeTrack and exitCopyMode without touching tmux.
        for frame in ('{"type":"copyModeTrack"}', '{"type":"exitCopyMode"}'):
            gp, _, gws, _ = self._new_pump(sid)
            with mock.patch.object(gp, '_grant_ok', return_value=False), \
                    mock.patch.object(ds._term, 'term_exit_copy_mode', side_effect=AssertionError('no tmux')), \
                    mock.patch.object(ds._term, 'term_copy_mode_status', side_effect=AssertionError('no tmux')):
                gp._handle_control(frame)
            self.assertTrue(gp.closing)
            self.assertEqual(gp.close_reason, 'grant-revoked')
            gws.receive_data(bytes(gp.ws_out))
            self.assertEqual(next(iter(gws.events())).code, 1008)

        # 3. Swipe enters copy mode -> emits true; leaving by another means -> emits false and stops tracking.
        with mock.patch.object(pump, '_grant_ok', return_value=True):
            pump._handle_control('{"type":"copyModeTrack"}')
        self.assertTrue(pump._copy_track_active)
        self.assertIsNotNone(pump.next_copy_check)
        pump._apply_copy_probe((True, False), False, 1.0)
        self.assertEqual(drain_msgs(pump, cli_ws), [{'type': 'copyMode', 'inMode': True}])
        self.assertTrue(pump._copy_track_active)
        pump._apply_copy_probe((False, False), False, 1.5)
        self.assertEqual(drain_msgs(pump, cli_ws), [{'type': 'copyMode', 'inMode': False}])
        self.assertFalse(pump._copy_track_active)
        self.assertIsNone(pump.next_copy_check)

        # 4. Program with mouse_any_flag=1 stops tracking immediately with no copyMode:true frame.
        pump._start_copy_mode_track(2.0)
        pump._apply_copy_probe((False, True), False, 2.2)
        self.assertEqual(drain_msgs(pump, cli_ws), [])
        self.assertFalse(pump._copy_track_active)
        self.assertIsNone(pump.next_copy_check)

        # 5. exitCopyMode bumps generation so a stale in-flight read probe cannot resurrect copyMode:true.
        pump._apply_copy_probe((True, False), False, 3.0)
        self.assertEqual(drain_msgs(pump, cli_ws), [{'type': 'copyMode', 'inMode': True}])
        stale_gen = pump._copy_probe_gen
        released = threading.Event()
        with mock.patch.object(pump, '_grant_ok', return_value=True), \
                mock.patch.object(ds._term, 'term_exit_copy_mode', side_effect=lambda _: (released.set(), (False, False))[1]):
            pump._handle_control('{"type":"exitCopyMode"}')
            self.assertTrue(released.wait(timeout=2.0))
            pump._copy_exit_thread.join(timeout=2.0)
        with mock.patch.object(ds._term, 'term_copy_mode_status', return_value=(True, False)) as m_stale:
            pump._run_copy_probe(stale_gen, False)
        m_stale.assert_called_once_with(sid)
        pump._check_copy_mode(3.1)
        self.assertEqual(drain_msgs(pump, cli_ws), [{'type': 'copyMode', 'inMode': False}])
        self.assertFalse(pump._copy_mode)
        self.assertFalse(pump._copy_track_active)
        self.assertIsNone(pump.next_copy_check)

    def test_large_user_input_paste_and_8kib_control_caps(self):
        # Bug (#3756 D5): 8 KiB text cap closed large userInput pastes with 1009; resize/ack/ping stay capped at 8 KiB.
        sid = 'ct-0123456789ab'
        for payload, want_len in (('a' * ds.TERM_WS_MAX_PTY_IN, ds.TERM_WS_MAX_PTY_IN),
                                  ('\x1b' * ds.TERM_WS_MAX_PTY_IN, ds.TERM_WS_MAX_PTY_IN)):
            pump, _, cli_ws, _ = self._new_pump(sid)
            with mock.patch.object(pump, '_grant_ok', return_value=True):
                pump._feed_ws_bytes(cli_ws.send(ws_events.TextMessage(
                    data=json.dumps({'type': 'userInput', 'data': payload}))))
            self.assertFalse(pump.closing)
            self.assertEqual(len(pump.pty_in), want_len)

        # Decoded userInput over TERM_WS_MAX_PTY_IN closes 1013 (overflow), not 1009.
        pump, _, cli_ws, _ = self._new_pump(sid)
        with mock.patch.object(pump, '_grant_ok', return_value=True):
            pump._feed_ws_bytes(cli_ws.send(ws_events.TextMessage(
                data=json.dumps({'type': 'userInput', 'data': 'b' * (ds.TERM_WS_MAX_PTY_IN + 1)}))))
        self.assertTrue(pump.closing)
        self.assertEqual(pump.close_reason, 'input-overflow')
        cli_ws.receive_data(bytes(pump.ws_out))
        self.assertEqual(next(iter(cli_ws.events())).code, 1013)

        pad = ' ' * (ds.TERM_WS_MAX_CONTROL_MSG + 1)
        for bad in (json.dumps({'type': 'resize', 'cols': 80, 'rows': 24}) + pad,
                    json.dumps({'type': 'ack', 'bytes': 16}) + pad,
                    json.dumps({'type': 'ping'}) + pad,
                    'x' * (ds.TERM_WS_MAX_CONTROL_MSG + 1),
                    json.dumps({'type': 'userInput', 'data': 'z' * (ds.TERM_WS_MAX_PTY_IN * 6 + 100)})):
            pump, _, cli_ws, _ = self._new_pump(sid)
            pump._feed_ws_bytes(cli_ws.send(ws_events.TextMessage(data=bad)))
            self.assertTrue(pump.closing)
            self.assertEqual(pump.close_reason, 'control-too-large')
            cli_ws.receive_data(bytes(pump.ws_out))
            self.assertEqual(next(iter(cli_ws.events())).code, 1009)

    def test_binary_frame_runs_immediate_grant_check(self):
        # Bug (#3756): BytesMessage skipped immediate _grant_ok(), queueing PTY input after grant revocation.
        sid = 'ct-0123456789ab'
        pump, _, cli_ws, _ = self._new_pump(sid)
        with mock.patch.object(pump, '_grant_ok', return_value=False) as m_grant:
            pump._feed_ws_bytes(cli_ws.send(ws_events.BytesMessage(data=b'secret-input')))
        m_grant.assert_called_once()
        self.assertTrue(pump.closing)
        self.assertEqual(pump.close_reason, 'grant-revoked')
        self.assertEqual(bytes(pump.pty_in), b'')
        cli_ws.receive_data(bytes(pump.ws_out))
        self.assertEqual(next(iter(cli_ws.events())).code, 1008)


if __name__ == '__main__':
    unittest.main()
