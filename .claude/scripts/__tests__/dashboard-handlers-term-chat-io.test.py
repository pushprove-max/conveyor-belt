# SPDX-License-Identifier: Apache-2.0
"""Tests for POST /api/terms/:id/chat/send, /chat/stop, and remote chat mutations."""
import hashlib
import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_chat_cli_helpers import _ok_tmux, pane_line

PW2 = 'ana horse battery'
CARD7 = 'blocked-c20261212T063917-alpha-beta-7'
BARE = os.path.join(dh.M, 'bare')


def _ok_ps(stdout):
    return subprocess.CompletedProcess(['ps'], 0, stdout, '')


_SHELL_ONLY_PS = '33049 1234 33049 33049 Ss+ bash\n'
_CLI_NOT_RUNNING_MSG = 'The CLI of this session is not running. Open Term, or start a new session.'


class TerminalChatTransportTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        ds._term_chat_io._CHAT_IO_STATES.clear()

    _pane_line = staticmethod(pane_line)

    def test_chat_send_serializes_stdin_buffers_and_delays(self):
        # Bug (#4513 D3): concurrent sends could collide on one buffer or interleave paste/Enter, or pass text in argv.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)

        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}).status, 401)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}, jar, origin=None).status, 403)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}, ana).status, 403)
        self.assertEqual(dh.post('/api/terms/bad!id/chat/send', {'text': 'hi'}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': '   '}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi', 'extra': 1}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi', 'attachments': ['rel/a.png']}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'a\x00b'}, jar).status, 400)

        meta_out = self._pane_line()
        events = []
        guard = threading.Lock()
        owner_tid = None
        overlap = False
        screen_rev = 0

        def fake_tmux(*args, timeout=10, action='tmux', stdin=None):
            nonlocal owner_tid, overlap, screen_rev
            cmd = args[0] if args else ''
            tid = threading.get_ident()
            with guard:
                events.append((cmd, args, stdin))
                if cmd == 'load-buffer':
                    if owner_tid is not None and owner_tid != tid:
                        overlap = True
                    owner_tid = tid
                elif cmd == 'paste-buffer':
                    screen_rev += 1
                elif cmd == 'send-keys':
                    owner_tid = None
                cur_screen = f'screen-{screen_rev}'
            if cmd == 'display-message':
                return _ok_tmux(meta_out)
            if cmd == 'capture-pane':
                return _ok_tmux(cur_screen)
            return _ok_tmux('')

        results = []

        def worker(body):
            results.append(dh.post('/api/terms/ct-1/chat/send', body, jar))

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux):
            t1 = threading.Thread(target=worker, args=({'text': 'line1\nline2', 'attachments': ['/tmp/a.txt']},))
            t2 = threading.Thread(target=worker, args=({'text': 'second', 'attachments': ['/tmp/shot.png']},))
            t1.start()
            t2.start()
            t1.join(timeout=5)
            t2.join(timeout=5)

        self.assertEqual(len(results), 2)
        self.assertEqual([r.status for r in results], [200, 200])
        self.assertFalse(overlap)
        loads = [(a, s) for c, a, s in events if c == 'load-buffer']
        pastes = [a for c, a, _ in events if c == 'paste-buffer']
        enters = [a for c, a, _ in events if c == 'send-keys']
        self.assertEqual(len(loads), 3)
        self.assertEqual(len(pastes), 3)
        self.assertEqual(len(enters), 2)
        bufs = [a[2] for a, _ in loads]
        self.assertEqual(len(set(bufs)), 3)
        for buf in bufs:
            self.assertRegex(buf, ds._term_chat_io.TERM_CHAT_BUF_RE)
        for (largs, payload), pargs in zip(loads, pastes):
            self.assertEqual(largs, ('load-buffer', '-b', largs[2], '-'))
            self.assertEqual(pargs, ('paste-buffer', '-d', '-b', largs[2], '-p', '-t', '%1'))
            self.assertNotIn(payload, ' '.join(largs))
        payloads = [s for _, s in loads]
        self.assertEqual(set(payloads), {'line1\nline2\n/tmp/a.txt', '/tmp/shot.png ', 'second'})
        self.assertLess(payloads.index('/tmp/shot.png '), payloads.index('second'))
        self.assertTrue(all(e == ('send-keys', '-t', '%1', 'Enter') for e in enters))
        self.assertEqual({r.json()['enterDelayMs'] for r in results}, {80, 300})
        self.assertTrue(all(r.json()['submitted'] is True and r.json()['cancelled'] is False for r in results))

    def test_chat_send_pastes_images_separately_before_text_and_keeps_pdf_inline(self):
        # Bug (#4573 D1/D2): joining image paths into the text paste made CLIs treat images as plain text;
        # each image must be pasted alone with a trailing space before text, while non-images stay in text.
        _, jar = dh.login()
        meta_out = self._pane_line()

        def run_send(body, *, change_screen=True, cap_rc=0):
            events = []
            screen_rev = 0

            def fake_tmux(*args, timeout=10, stdin=None):
                nonlocal screen_rev
                cmd = args[0] if args else ''
                events.append((cmd, args, stdin))
                if cmd == 'display-message':
                    return _ok_tmux(meta_out)
                if cmd == 'paste-buffer' and change_screen:
                    screen_rev += 1
                if cmd == 'capture-pane':
                    if cap_rc != 0:
                        return subprocess.CompletedProcess(['tmux'], cap_rc, '', 'capture failed')
                    return _ok_tmux(f'screen-{screen_rev}')
                return _ok_tmux('')

            with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux):
                res = dh.post('/api/terms/ct-1/chat/send', body, jar)
            return res, events

        def paste_reads(events):
            """The screen reads between pastes. The reads of the input box around Enter keep the styles (-e)."""
            return sum(a == ('capture-pane', '-p', '-J', '-t', '%1') for _, a, _ in events)

        # Two images + text -> 3 pastes (img, img, text), capture-pane between pastes, 1 Enter.
        res, events = run_send({'text': 'describe these', 'attachments': ['/tmp/a.png', '/tmp/b.JPG']})
        self.assertEqual(res.status, 200)
        self.assertEqual((res.json()['submitted'], res.json()['enterDelayMs']), (True, 300))
        loads = [s for c, _, s in events if c == 'load-buffer']
        self.assertEqual(loads, ['/tmp/a.png ', '/tmp/b.JPG ', 'describe these'])
        self.assertEqual([a for c, a, _ in events if c == 'send-keys'], [('send-keys', '-t', '%1', 'Enter')])
        self.assertEqual(len([a for c, a, _ in events if c == 'paste-buffer']), 3)
        self.assertGreaterEqual(paste_reads(events), 3)

        # Mixed image + PDF + text -> image paste first, then text + PDF joined by newline.
        res, events = run_send({'text': 'see all', 'attachments': ['/tmp/a.png', '/tmp/doc.pdf']})
        self.assertEqual(res.status, 200)
        self.assertEqual([s for c, _, s in events if c == 'load-buffer'], ['/tmp/a.png ', 'see all\n/tmp/doc.pdf'])
        self.assertEqual([a for c, a, _ in events if c == 'send-keys'], [('send-keys', '-t', '%1', 'Enter')])

        # Image only -> 1 paste with trailing space, no capture-pane needed, 1 Enter.
        res, events = run_send({'attachments': ['/tmp/only.webp']})
        self.assertEqual(res.status, 200)
        self.assertEqual([s for c, _, s in events if c == 'load-buffer'], ['/tmp/only.webp '])
        self.assertEqual(paste_reads(events), 0)
        self.assertEqual([a for c, a, _ in events if c == 'send-keys'], [('send-keys', '-t', '%1', 'Enter')])

        # PDF only + text -> 1 paste with text and path, 0 capture-pane calls, text delay.
        res, events = run_send({'text': 'read this', 'attachments': ['/tmp/doc.pdf']})
        self.assertEqual(res.status, 200)
        self.assertEqual((res.json()['submitted'], res.json()['enterDelayMs']), (True, 80))
        self.assertEqual([s for c, _, s in events if c == 'load-buffer'], ['read this\n/tmp/doc.pdf'])
        self.assertEqual(paste_reads(events), 0)
        self.assertEqual([a for c, a, _ in events if c == 'send-keys'], [('send-keys', '-t', '%1', 'Enter')])

        # Capture failure stops waiting instead of stalling and still submits the send.
        res, events = run_send({'text': 'still send', 'attachments': ['/tmp/a.png']}, cap_rc=1)
        self.assertEqual(res.status, 200)
        self.assertEqual([s for c, _, s in events if c == 'load-buffer'], ['/tmp/a.png ', 'still send'])
        self.assertEqual(paste_reads(events), 1)
        self.assertEqual([a for c, a, _ in events if c == 'send-keys'], [('send-keys', '-t', '%1', 'Enter')])

        # Unchanged screen continues after the 1 s deadline expires (virtual clock avoids sleeping 1 s).
        ticks = iter([0.0, 0.0, 0.5, 1.0])
        with mock.patch.object(ds._term_chat_io.time, 'monotonic', side_effect=lambda: next(ticks, 1.5)), \
                mock.patch.object(ds._term_chat_io, 'TERM_CHAT_PASTE_POLL_INTERVAL', 0.001):
            res, events = run_send({'text': 'after timeout', 'attachments': ['/tmp/a.png']}, change_screen=False)
        self.assertEqual(res.status, 200)
        self.assertEqual([s for c, _, s in events if c == 'load-buffer'], ['/tmp/a.png ', 'after timeout'])
        self.assertEqual([a for c, a, _ in events if c == 'send-keys'], [('send-keys', '-t', '%1', 'Enter')])

    def test_chat_stop_after_first_image_paste_skips_remaining_pastes_and_enter(self):
        # Bug (#4573 D3): Stop arriving while waiting after the first image paste must abort
        # before the next paste and send no Enter, leaving already-pasted content in the CLI.
        _, jar = dh.login()
        pasted_first = threading.Event()
        events = []

        def fake_tmux(*args, timeout=10, stdin=None):
            events.append((args[0], args, stdin))
            if args[0] == 'display-message':
                return _ok_tmux(self._pane_line())
            if args[0] == 'paste-buffer':
                pasted_first.set()
            if args[0] == 'capture-pane':
                return _ok_tmux('unchanged')
            return _ok_tmux('')

        send_res = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux):
            t = threading.Thread(
                target=lambda: send_res.append(
                    dh.post('/api/terms/ct-1/chat/send',
                            {'text': 'wait', 'attachments': ['/tmp/a.png', '/tmp/b.png']}, jar)
                )
            )
            t.start()
            self.assertTrue(pasted_first.wait(timeout=2))
            stop_r = dh.post('/api/terms/ct-1/chat/stop', {}, jar)
            t.join(timeout=5)

        self.assertEqual(stop_r.status, 200)
        self.assertEqual((stop_r.json()['cancelledPendingEnter'], stop_r.json()['key']), (True, 'Escape'))
        self.assertEqual(send_res[0].status, 200)
        self.assertEqual((send_res[0].json()['submitted'], send_res[0].json()['cancelled'],
                          send_res[0].json()['reason']), (False, True, 'stopped'))
        self.assertEqual([s for c, _, s in events if c == 'load-buffer'], ['/tmp/a.png '])
        self.assertEqual(len([a for c, a, _ in events if c == 'paste-buffer']), 1)
        self.assertEqual([a for c, a, _ in events if c == 'send-keys'], [('send-keys', '-t', '%1', 'Escape')])

    def test_chat_send_refuses_dead_raw_shell_owner_and_changed_pane(self):
        # Bug (#4513 D3): send must refuse dead, raw-shell, foreign-owner, or replaced panes and delete orphaned buffers.
        _, jar = dh.login()
        cases = (
            (self._pane_line(dead='1', pane_pid=''), {'text': 'hi'}, 409, False),
            (self._pane_line(kind='shell-local', cli=''), {'text': 'hi'}, 409, False),
            (self._pane_line(kind='lane-fast', cli='shell-local'), {'text': 'hi'}, 409, False),
            (self._pane_line(command='bash'), {'text': 'hi'}, 409, True),
            (self._pane_line(command='-zsh'), {'text': 'hi'}, 409, True),
            (self._pane_line(owner='other', command='bash'), {'text': 'hi'}, 403, False),
            (self._pane_line(pane='%2', command='bash'), {'text': 'hi', 'paneId': '%1'}, 409, False),
            ('malformed\toutput\n', {'text': 'hi'}, 502, False),
        )
        for out, body, want, expect_ps in cases:
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(out)) as tm, \
                    mock.patch.object(ds._term_chat_io.subprocess, 'run', return_value=_ok_ps(_SHELL_ONLY_PS)) as ps_mock:
                r = dh.post('/api/terms/ct-1/chat/send', body, jar)
                self.assertEqual(r.status, want, (out, body))
                self.assertEqual(tm.call_count, 1)
                self.assertEqual(ps_mock.call_count, 1 if expect_ps else 0, (out, body))
                if expect_ps:
                    self.assertEqual(r.body.decode('utf-8'), _CLI_NOT_RUNNING_MSG)

        # Bug (E1): chat/reply and chat/stop must also refuse raw shell panes inside managed sessions.
        for shell_cmd in ('bash', 'sh', '-zsh'):
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(self._pane_line(command=shell_cmd))) as tm, \
                    mock.patch.object(ds._term_chat_io.subprocess, 'run', return_value=_ok_ps(_SHELL_ONLY_PS)) as ps_mock:
                r_rep = dh.post('/api/terms/ct-1/chat/reply',
                                {'paneId': '%1', 'promptId': 'p1', 'rev': 1, 'action': 'allow_once'}, jar)
                self.assertEqual((r_rep.status, r_rep.body.decode('utf-8')), (409, _CLI_NOT_RUNNING_MSG), shell_cmd)
                r_stp = dh.post('/api/terms/ct-1/chat/stop', {}, jar)
                self.assertEqual((r_stp.status, r_stp.body.decode('utf-8')), (409, _CLI_NOT_RUNNING_MSG), shell_cmd)
                self.assertEqual(tm.call_count, 2)
                self.assertEqual(ps_mock.call_count, 2)

        # Bug (E1): dropping back to a raw shell during the settle delay must suppress Enter.
        shell_inspects = iter([self._pane_line(command='codex'), self._pane_line(command='bash')])
        shell_keys = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(next(shell_inspects)) if a[0] == 'display-message' else (shell_keys.append(a), _ok_tmux(''))[1]
        )), mock.patch.object(ds._term_chat_io.subprocess, 'run', return_value=_ok_ps(_SHELL_ONLY_PS)):
            r_sh = dh.post('/api/terms/ct-sh/chat/send', {'text': 'hi'}, jar)
        self.assertEqual((r_sh.status, r_sh.json()['submitted'], r_sh.json()['reason']), (200, False, 'chat-unsupported'))
        self.assertEqual([k for k in shell_keys if k[0] == 'send-keys'], [])

        # Failed paste cleans up its named tmux buffer.
        calls = []

        def fail_paste(*args, timeout=10, stdin=None):
            calls.append(args)
            if args[0] == 'display-message':
                return _ok_tmux(self._pane_line())
            if args[0] == 'paste-buffer':
                return subprocess.CompletedProcess(['tmux'], 1, '', 'paste failed')
            return _ok_tmux('')

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fail_paste):
            r = dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}, jar)
        self.assertEqual(r.status, 502)
        buf = next(a[2] for a in calls if a[0] == 'load-buffer')
        self.assertIn(('delete-buffer', '-b', buf), calls)

    def test_chat_stop_cancels_pending_enter_and_distinguishes_cli_vs_foreman(self):
        # Bug (#4513 D3): Stop must cancel pending Enter, send one Escape to CLIs, and C-c to Foreman REPL.
        _, jar = dh.login()
        pasted = threading.Event()
        sent_keys = []

        def fake_tmux(*args, timeout=10, stdin=None):
            if args[0] == 'display-message':
                return _ok_tmux(self._pane_line())
            if args[0] == 'paste-buffer':
                pasted.set()
            if args[0] == 'send-keys':
                sent_keys.append(args)
            return _ok_tmux('')

        send_res = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux):
            t = threading.Thread(
                target=lambda: send_res.append(
                    dh.post('/api/terms/ct-1/chat/send', {'text': 'wait', 'attachments': ['/tmp/i.png']}, jar)
                )
            )
            t.start()
            self.assertTrue(pasted.wait(timeout=2))
            stop_r = dh.post('/api/terms/ct-1/chat/stop', {}, jar)
            t.join(timeout=5)

        self.assertEqual(stop_r.status, 200)
        self.assertEqual(stop_r.json()['cancelledPendingEnter'], True)
        self.assertEqual(stop_r.json()['key'], 'Escape')
        self.assertEqual(sent_keys, [('send-keys', '-t', '%1', 'Escape')])
        self.assertEqual(send_res[0].status, 200)
        self.assertEqual((send_res[0].json()['submitted'], send_res[0].json()['cancelled'],
                          send_res[0].json()['reason']), (False, True, 'stopped'))

        # Non-Claude Foreman REPL gets C-c, not Escape.
        fm_out = self._pane_line(kind='foreman', cli='codex', fm_dir='/tmp/fd', fm_cli='codex', fm_sid='fm-codex-1')
        fm_keys = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(fm_out) if a[0] == 'display-message' else (fm_keys.append(a), _ok_tmux(''))[1]
        )):
            r_fm = dh.post('/api/terms/ct-fm/chat/stop', {}, jar)
        self.assertEqual((r_fm.status, r_fm.json()['source'], r_fm.json()['key']), (200, 'foreman', 'C-c'))
        self.assertEqual(fm_keys, [('send-keys', '-t', '%1', 'C-c')])

        # Bug (E2): unauthorized admin or mismatched paneId must NOT cancel another user's pending Enter.
        self.assertIsNone(dh.cli_add('adm2', PW2, admin=True))
        _, adm2 = dh.login(user='adm2', password=PW2)
        pasted = threading.Event()
        unauth_keys = []

        def fake_owned_tmux(*args, timeout=10, stdin=None):
            if args[0] == 'display-message':
                return _ok_tmux(self._pane_line(pane='%1', owner='max'))
            if args[0] == 'paste-buffer':
                pasted.set()
            if args[0] == 'send-keys':
                unauth_keys.append(args)
            return _ok_tmux('')

        owned_res = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_owned_tmux):
            t = threading.Thread(
                target=lambda: owned_res.append(
                    dh.post('/api/terms/ct-1/chat/send', {'text': 'keep', 'attachments': ['/tmp/i.png']}, jar)
                )
            )
            t.start()
            self.assertTrue(pasted.wait(timeout=2))
            bad_owner_stop = dh.post('/api/terms/ct-1/chat/stop', {}, adm2)
            bad_pane_stop = dh.post('/api/terms/ct-1/chat/stop', {'paneId': '%9'}, jar)
            t.join(timeout=5)
        self.assertEqual(bad_owner_stop.status, 403)
        self.assertEqual(bad_pane_stop.status, 409)
        self.assertEqual(owned_res[0].status, 200)
        self.assertEqual((owned_res[0].json()['submitted'], owned_res[0].json()['cancelled']), (True, False))
        self.assertEqual(unauth_keys, [('send-keys', '-t', '%1', 'Enter')])

        # Pane replacement during settle delay suppresses Enter.
        inspects = iter([self._pane_line(pane='%1', agent_sid='s1'), self._pane_line(pane='%2', agent_sid='s2')])
        repl_keys = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(next(inspects)) if a[0] == 'display-message' else (repl_keys.append(a), _ok_tmux(''))[1]
        )):
            r_repl = dh.post('/api/terms/ct-repl/chat/send', {'text': 'hi'}, jar)
        self.assertEqual(r_repl.status, 200)
        self.assertEqual((r_repl.json()['submitted'], r_repl.json()['cancelled'], r_repl.json()['reason']),
                         (False, True, 'pane-replaced'))
        self.assertEqual([k for k in repl_keys if k[0] == 'send-keys'], [])

    def test_chat_mutations_route_remote_host_sessions_through_host_module(self):
        # Bug (#4513 D4, #4515 slice 2): host-* chat send/stop/reply dispatch through dashboard_server_term_host
        # over isolated SSH, and remote reply verifies promptId+rev and runs guarded consume.
        import dashboard_server_term_chat_io as io_mod
        import dashboard_server_term_prompt as tp_mod
        _, jar = dh.login()
        io_mod._CHAT_IO_STATES.clear()
        self.addCleanup(io_mod._CHAT_IO_STATES.clear)
        with mock.patch.object(ds._term_host, 'term_host_chat_send', return_value={
            'ok': True, 'sessionId': 'host-ct-1', 'paneId': '%1', 'submitted': True, 'cancelled': False,
        }) as rem_send, mock.patch.object(ds._term_host, 'term_host_chat_stop', return_value={
            'ok': True, 'sessionId': 'host-ct-1', 'paneId': '%1', 'key': 'Escape', 'cancelledPendingEnter': False,
        }) as rem_stop, mock.patch.object(ds._term_host, 'term_host_chat_reply', return_value={
            'ok': True, 'sessionId': 'host-ct-1', 'paneId': '%1', 'promptId': 'p1', 'rev': 1,
            'action': 'allow_once', 'consumed': True, 'keys': ['1'],
        }) as rem_reply:
            self.assertEqual(dh.post('/api/terms/host-ct-1/chat/send', {'text': 'hi'}, jar).status, 200)
            self.assertEqual(dh.post('/api/terms/host-ct-1/chat/stop', {}, jar).status, 200)
            self.assertEqual(dh.post('/api/terms/host-ct-1/chat/reply',
                                     {'paneId': '%1', 'promptId': 'p1', 'rev': 1, 'action': 'allow_once'}, jar).status, 200)
            rem_send.assert_called_once()
            rem_stop.assert_called_once()
            rem_reply.assert_called_once()

        ssh_calls = []

        def fake_ssh(argv, timeout, label, *, stdin=None):
            ssh_calls.append((argv[-1], stdin))
            if 'display-message' in argv[-1]:
                return _ok_tmux(self._pane_line(pane='%3'))
            return _ok_tmux('')

        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_ssh):
            res = ds._term_host.term_host_chat_send('host-ct-1', 'max', text='alpha\nbeta', attachments=['/tmp/p.txt'])
        self.assertEqual((res['submitted'], res['paneId']), (True, '%3'))
        paste_cmd, paste_stdin = next(c for c in ssh_calls if 'load-buffer' in c[0])
        self.assertEqual(paste_stdin, 'alpha\nbeta\n/tmp/p.txt')
        self.assertNotIn('alpha', paste_cmd)
        self.assertIn('paste-buffer -d -b', paste_cmd)
        self.assertIn('delete-buffer -b', paste_cmd)
        self.assertTrue(any("send-keys -t %3 Enter" in cmd for cmd, _ in ssh_calls))

        # Bug (#4573): remote host send pastes each image alone with a trailing space, waits for screen
        # change via capture-pane, then pastes text and sends one Enter.
        ssh_calls.clear()
        rem_screen_rev = 0

        def fake_img_ssh(argv, timeout, label, *, stdin=None):
            nonlocal rem_screen_rev
            cmd = argv[-1]
            ssh_calls.append((cmd, stdin))
            if 'display-message' in cmd:
                return _ok_tmux(self._pane_line(pane='%3'))
            if 'paste-buffer' in cmd:
                rem_screen_rev += 1
            if 'capture-pane' in cmd:
                return _ok_tmux(f'rem-screen-{rem_screen_rev}')
            return _ok_tmux('')

        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_img_ssh):
            res_img = ds._term_host.term_host_chat_send(
                'host-ct-1', 'max', text='remote text', attachments=['/tmp/r1.png', '/tmp/r2.webp'],
            )
        self.assertEqual((res_img['submitted'], res_img['paneId'], res_img['enterDelayMs']), (True, '%3', 300))
        rem_loads = [s for cmd, s in ssh_calls if 'load-buffer' in cmd]
        self.assertEqual(rem_loads, ['/tmp/r1.png ', '/tmp/r2.webp ', 'remote text'])
        self.assertGreaterEqual(len([cmd for cmd, _ in ssh_calls if 'capture-pane -p -J -t %3' in cmd]), 3)
        self.assertEqual(len([cmd for cmd, _ in ssh_calls if 'send-keys -t %3 Enter' in cmd]), 1)

        # Bug (E3, #4515 slice 2): remote SSH reply must escape ';', validate prompt+rev, and guard-unset option.
        ssh_calls.clear()
        rem_prompt = {
            'id': 'pick:r1', 'rev': 4, 'kind': 'pick', 'cli': 'foreman', 'title': 'Pick',
            'command': '', 'body': 'Why?', 'multiSelect': False, 'allowOther': True,
            'choices': [{'id': '1', 'label': 'Yes', 'description': ''},
                        {'id': '2', 'label': 'No', 'description': ''}],
        }
        rem_pinfo = json.dumps({
            'pmeta': f'waiting\tquestion\t100\t100\tpython3\t4\t{json.dumps(rem_prompt, separators=(",", ":"))}',
            'screen': None, 'now': 105.0, 'kind': 'foreman',
        })

        def fake_reply_ssh(argv, timeout, label, *, stdin=None):
            ssh_calls.append((argv[-1], stdin))
            if 'display-message' in argv[-1]:
                return _ok_tmux(self._pane_line(pane='%3', kind='foreman', cli='codex',
                                                fm_dir='/tmp/fd', fm_cli='codex', fm_sid='fm-1')
                                + tp_mod.TERM_CHAT_PROMPT_SEP + rem_pinfo)
            return _ok_tmux('')

        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_reply_ssh):
            r_rem = ds._term_host.term_host_chat_reply(
                'host-ct-r', 'max', prompt_id='pick:r1', rev=4, action='submit', text=';', pane_id='%3',
            )
        self.assertEqual(r_rem['keys'], ['Tab', ';', 'Enter'])
        self.assertEqual(r_rem['consumed'], True)
        send_cmd = next(cmd for cmd, _ in ssh_calls if 'send-keys' in cmd)
        self.assertIn(r"send-keys -t %3 -l -- '\;'", send_cmd)
        self.assertIn('set-option -p -u -t %3 @conveyor_agent_prompt', send_cmd)
        self.assertIn('pick:r1', send_cmd)

    def test_board_answer_answers_the_same_question_in_the_foremans_picker(self):
        # Bug: a Board answer on a blocked card left the picker of the same question open in the Foreman's session.
        # The other session's picker asks something else, and a Board user with no terminal grant sends no key.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)
        dh.ledgers()
        pickers = [('pick:' + CARD7, 'Which table?', 'sample'), ('pick:' + CARD7, 'Which branch?', 'sample')]
        for who, answer, want in ((jar, 'Try', [('%1', '-l', '--', '1'), ('%1', 'Enter')]),
                                  (jar, 'Mine', [('%1', 'Tab'), ('%1', '-l', '--', 'Mine'), ('%1', 'Enter')]), (ana, 'Stop', [])):
            r, keys = self._board_answer(who, 'Which table?', answer, pickers)
            self.assertEqual((r.status, keys), (200, want), (answer, r.text))
            self.assertNotIn('could not be answered', r.text)
            self.assertEqual(dh.last_row(dh.L)['answer'], answer)

    def test_board_answer_finds_the_picker_of_a_long_question(self):
        # Bug (#4828): the Board compared the first 800 bytes of the card's question with the picker's whole text, or with
        # the text that hooks/term-state.sh cut to fit, so the picker of a long question stayed open.
        # Bug: a Claude session that asked only the start of the question, with the ending of a cut text, got the answer.
        # Now a cut text counts only by the hook's hash of the whole one.
        _, jar = dh.login()
        dh.ledgers()
        head = f'Which table for {CARD7.removeprefix("blocked-")}? '
        question, more = head + 'word ' * 400 + 'end', '…\nThe rest is in Term.'
        cut = {'body': question[:900] + more, 'bodySha': hashlib.sha256(question.encode()).hexdigest()}
        other = cut | {'bodySha': hashlib.sha256((question + 's').encode()).hexdigest()}
        sent = [('%1', 'Enter')]  # Claude's menu opens on the first option
        for name, shown, want in (('whole', question, sent), ('cut', cut, sent), ('only the start', head + more, []),
                                  ('the cut of another question', other, [])):
            with self.subTest(name):
                r, keys = self._board_answer(jar, question, 'Try', [('claude-ask-1', shown, 'sample')])
                self.assertEqual((r.status, keys), (200, want), r.text)

        # Stripping a nonbreaking space on line two left the matching picker waiting.
        question = head.rstrip() + '\n\u00a0' + 'x' * 8001
        cut = {'body': question[:8000-len(more)] + more, 'bodySha': hashlib.sha256(question.encode()).hexdigest()}
        r, keys = self._board_answer(jar, question, 'Try', [('claude-ask-1', cut, 'sample')])
        self.assertEqual((r.status, keys), (200, sent), r.text)

    def _board_answer(self, who, question, answer, pickers, more='', on_host=False):
        """The Board's answer to the project sample's decision CARD7 with that question, and the keys it sent: session n
        shows the picker n of pickers, (prompt id, question, the session's project), in the pane %n: a terminal Foreman's
        for an id "pick:...", else Claude's as hooks/term-state.sh writes it. The projects "first" and "bare", which names
        no ledger, are in sample's Foreman group, and "other" is not. more: other rows of the ledger. on_host: the
        sessions and the checkouts are on a build host, these at /on-host/<project>, where this machine has no file."""
        import dashboard_server_term_prompt as tp_mod
        rows = [{'id': f'host-ct-{n}' if on_host else f'ct-{n}', 'kind': 'foreman', 'repo': p[2], 'agentState': 'waiting', 'chatSupported': True}
                for n, p in enumerate(pickers, 1)]
        keys = []
        where = ({'host': 'buildhost', 'ssh': 'user@buildhost', 'main': '/on-host/engine'} if on_host
                 else {'host': socket.gethostname(), 'main': dh.M})
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            **where, 'foreman': {'groups': [['first', 'sample', 'bare']]},
            'records': [*({'repo': r, 'main': f'/on-host/{r}' if on_host else dh.M, 'ledger': dh.L}
                          for r in ('first', 'sample', 'other')),
                        {'repo': 'bare', 'main': '/on-host/bare' if on_host else BARE}]}))

        def shown(target):
            """The pane line and the prompt line of the session that the tmux words of target name."""
            n = next(n for n, _ in enumerate(pickers, 1) if f'=ct-{n}:' in target)
            pid, asked, _ = pickers[n - 1]
            kind, cli, cmd = ('pick', 'foreman', 'python3') if pid.startswith('pick:') else ('question', 'claude', 'claude')
            pobj = {'id': pid, 'rev': 1, 'kind': kind, 'cli': cli, 'title': 'Card', 'command': '',
                    'multiSelect': False, 'allowOther': True, 'choices': [
                        {'id': '1', 'label': 'Try (Recommended)', 'description': ''}, {'id': '2', 'label': 'Stop', 'description': ''}],
                    **(asked if isinstance(asked, dict) else {'body': asked})}  # a dict: a cut body with its bodySha
            pane = self._pane_line(pane=f'%{n}', kind='foreman', command=cmd, **(
                {'cli': 'claude'} if cli == 'claude' else {'fm_dir': '/tmp/fm', 'fm_cli': 'codex'}))
            return pane, f'waiting\tquestion\t100\t100\t{cmd}\t1\t{json.dumps(pobj)}'

        def fake_tmux(*args, timeout=10, stdin=None):
            if args[0] == 'send-keys':
                keys.append(args[2:])
            return _ok_tmux(''.join(shown(args)) + '\n' if args[0] == 'display-message' else '')

        def fake_host_ssh(argv, timeout, label, *, stdin=None):
            cmd = argv[-1]
            if 'display-message' in cmd:
                pane, prompt = shown(cmd)
                return _ok_tmux(pane + tp_mod.TERM_CHAT_PROMPT_SEP + json.dumps(
                    {'pmeta': prompt, 'screen': None, 'now': 105.0, 'kind': 'foreman'}))
            sent = [tuple(shlex.split(part)[1:]) for part in re.findall(r' send-keys (.*?)(?= && |$)', cmd)]
            keys.extend(sent)
            return _ok_tmux('') if sent else _ok_ps('33049 1 33049 33049 Ss+ python3\n')

        real_run = subprocess.run

        def fake_run(argv, *args, **kw):  # ps alone: the Board also reads the host file by a program
            return _ok_ps('33049 1 33049 33049 Ss+ python3\n') if argv[0] == 'ps' else real_run(argv, *args, **kw)

        ds._term_chat_io._CHAT_IO_STATES.clear()
        dh.write(dh.L, dh.dec(CARD7, dh.ASKED, question) + more)
        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux), \
                mock.patch.object(ds, 'term_list_sessions', return_value=[] if on_host else rows), \
                mock.patch.object(ds._term_host, 'term_host_status_sessions', return_value=(rows if on_host else [], None)), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_host_ssh), \
                mock.patch.object(ds._term_chat_io.subprocess, 'run', side_effect=fake_run):
            return dh.post('/answer', dh.ans(CARD7, answer), who), keys

    def test_board_answer_leaves_another_cards_picker_alone(self):
        # Bug: a Board answer went to each open picker with the same words, so another card took a step the owner never
        # chose: one of another project with the same card ID, one whose terminal picker names its own card though its
        # question names this one too, and one whose ID (…-77) starts with this one's (…-7). A Claude picker, whose prompt
        # id names no card, counts by the card ID in its question. The last picker of each row is the card's own.
        # Bug: with a related card's ID in its question too, the card's own Claude picker stayed open; so it did when a
        # project of the group names no ledger, and when the related card's question only starts with the same text. It
        # stays open only when that card has asked in the same text, also when that question has ended, was asked again
        # after a failed step or in other words, or is in the checkout of a project that names no ledger: the picker can
        # then be that card's old one.
        _, jar = dh.login()
        dh.ledgers()
        self.addCleanup(shutil.rmtree, BARE, ignore_errors=True)
        mine, card = 'pick:' + CARD7, CARD7.removeprefix('blocked-')
        both, one = f'Should {card} wait for {card}7?', f'Which table for {card}?'

        def asks(question, **ended):
            return json.dumps(json.loads(dh.dec(CARD7 + '7', dh.ASKED, question)) | ended) + '\n'

        shut = {'answer': 'Closed', 'answeredAt': dh.ASKED}
        for question, pickers, more in (
                ('Which table?', [(mine, 'other'), (mine + '7', 'sample'), ('claude-ask-1', 'sample'), (mine, 'first')], ''),
                (one, [('claude-ask-1', 'other'), (mine + '7', 'sample'), ('claude-ask-1', 'sample')], ''),
                (one, [('claude-ask-1', 'sample'), (mine, 'sample')], asks(one, **shut)),
                (both, [('claude-ask-1', 'other'), ('claude-ask-1', 'sample')], asks('Which table?')),
                (both, [('claude-ask-1', 'sample')], asks(both + ' (For the next release.)')),
                (both, [('claude-ask-1', 'sample'), (mine, 'sample')], asks(both)),
                (both, [('claude-ask-1', 'sample'), (mine, 'sample')], asks(both, **shut)),
                (both, [('claude-ask-1', 'sample'), (mine, 'sample')], asks(both) + asks('Which table?')),
                (both, [('claude-ask-1', 'sample'), (mine, 'sample')],
                 asks(both) + asks(both, **shut) + asks(both + ' (The answer "Try" failed: no)')),
                (f'Which table for {card}7?', [('claude-ask-1', 'sample'), (mine, 'sample')], '')):
            with self.subTest(question, more=more):
                self._own_picker_alone(jar, question, pickers, more)
        with self.subTest('asked in a project that names no ledger'):
            dh.write(os.path.join(BARE, '.claude', 'metrics', 'decisions.jsonl'), asks(both))
            self._own_picker_alone(jar, both, [('claude-ask-1', 'sample'), (mine, 'sample')], '')

    def test_board_answer_counts_the_questions_on_the_build_host(self):
        # Bug: with a build host, the Board looked for a checkout's ledger on this machine, did not find it and took the
        # card to be the only one that asked: its answer went to the old Claude picker of a card that had asked there.
        # Bug: a ledger in a folder that the host's user cannot search counted as no ledger, with the same end.
        _, jar = dh.login()
        dh.ledgers()
        host, card = os.path.join(dh.M, 'on-host'), CARD7.removeprefix('blocked-')
        both, down = f'Should {card} wait for {card}7?', os.path.join(dh.F, 'ssh-down')
        # stub: dh's ssh, with the host's checkouts at other paths here, so a look at a host path on this machine finds none.
        dh.write(os.path.join(dh.BIN, 'ssh'), dh.SSH_STUB.replace('"F/', f'"{dh.F}/').replace(
            'sh -c', f'cmd=${{@: -1}}; cmd=${{cmd//\\/on-host\\/engine/"{dh.ROOT}"}}; set -- "${{cmd//\\/on-host/"{host}"}}"\nsh -c'), 0o755)
        asked = json.dumps(json.loads(dh.dec(CARD7 + '7', dh.ASKED, both)) | {'answer': 'Closed', 'answeredAt': dh.ASKED}) + '\n'
        with self.subTest('no other card asked'):
            self._own_picker_alone(jar, both, [('claude-ask-1', 'sample')], '', on_host=True)
        for project in ('bare', 'first'):  # a record that names no ledger, and one that names this machine's
            ledger = os.path.join(host, project, '.claude', 'metrics', 'decisions.jsonl')
            with self.subTest('asked on the host', project=project):
                dh.write(ledger, asked)
                self._own_picker_alone(jar, both, [('claude-ask-1', 'sample'), ('pick:' + CARD7, 'sample')], '', on_host=True)
                os.remove(ledger)

        def unchecked(why):
            r, keys = self._board_answer(jar, both, 'Try', [('claude-ask-1', both, 'sample')], on_host=True)
            self.assertEqual((r.status, keys, dh.last_row(dh.L)['answer']), (200, [], 'Try'), r.text)
            self.assertIn('could not be answered: ' + why, r.text)

        ledger = os.path.join(host, 'bare', '.claude', 'metrics', 'decisions.jsonl')
        dh.write(ledger, asked)
        for folder in (os.path.dirname(ledger), os.path.dirname(os.path.dirname(ledger))):
            if os.geteuid() == 0:  # root searches every folder
                break
            with self.subTest('the folder cannot be searched', folder=folder):
                os.chmod(folder, 0o600)
                try:
                    unchecked(f'cannot look in {folder} for the decision ledger')
                finally:
                    os.chmod(folder, 0o700)
        os.remove(ledger)
        with self.subTest('the host does not answer'):
            dh.write(down, '')
            unchecked('buildhost did not answer')

    def _own_picker_alone(self, who, question, pickers, more, on_host=False):
        """A Board answer Try sends keys to the last picker alone, each picker with that question."""
        r, keys = self._board_answer(who, question, 'Try', [(pid, question, repo) for pid, repo in pickers], more, on_host)
        pane, terminal = f'%{len(pickers)}', pickers[-1][0].startswith('pick:')
        self.assertEqual((r.status, keys), (200, [(pane, '-l', '--', '1')] * terminal + [(pane, 'Enter')]), r.text)
        self.assertNotIn('could not be answered', r.text)

    def test_chat_allows_launcher_bash_with_foreground_cli_and_refuses_ended(self):
        # Bug (#4640): research.sh keeps bash as pane_current_command for antigravity (agy) and opencode;
        # send, stop, and reply must succeed when the session's own CLI runs in the foreground group under
        # pane_pid, refuse with the new message when it ended/backgrounded/wrong, and suppress Enter on exit.
        import dashboard_term_state as ts_mod
        _, jar = dh.login()

        def prompt_pair(cli, pane='%4', cmd='bash', pane_pid='33049', rev=2):
            pobj = {
                'id': f'{cli}:q-1', 'rev': rev, 'kind': 'question', 'cli': cli,
                'title': 'Question', 'command': '', 'body': 'Continue?', 'multiSelect': False,
                'allowOther': False, 'choices': [{'id': '1', 'label': 'Yes', 'description': ''}],
            }
            line1 = self._pane_line(pane=pane, kind='lane-research', cli=cli, command=cmd, pane_pid=pane_pid)
            return f'{line1}waiting\tquestion\t100\t100\t{cmd}\t{rev}\t{json.dumps(pobj, separators=(",", ":"))}\n'

        # Local send, stop, and reply succeed for both antigravity (agy) and opencode under bash.
        for cli, binary in (('antigravity', 'agy'), ('opencode', 'opencode')):
            ps_live = f'33049 1234 33049 33049 Ss+ bash\n35277 33049 33049 33049 Sl+ {binary}\n'
            events = []

            def fake_tmux(*args, timeout=10, stdin=None, _cli=cli, _events=events):
                _events.append((args[0], args, stdin))
                if args[0] == 'display-message':
                    if ';' in args:
                        return _ok_tmux(prompt_pair(_cli))
                    return _ok_tmux(self._pane_line(pane='%4', kind='lane-research', cli=_cli, command='bash'))
                if args[0] == 'show-option':
                    return _ok_tmux('')
                return _ok_tmux('')

            with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux), \
                    mock.patch.object(ds._term_chat_io.subprocess, 'run', return_value=_ok_ps(ps_live)) as ps_mock:
                r_send = dh.post(f'/api/terms/ct-{cli}/chat/send', {'text': 'hello'}, jar)
                r_stop = dh.post(f'/api/terms/ct-{cli}/chat/stop', {}, jar)
                r_rep = dh.post(
                    f'/api/terms/ct-{cli}/chat/reply',
                    {'paneId': '%4', 'promptId': f'{cli}:q-1', 'rev': 2, 'action': 'submit', 'choices': ['1']}, jar,
                )
            self.assertEqual((r_send.status, r_send.json()['submitted']), (200, True), cli)
            self.assertEqual((r_stop.status, r_stop.json()['key']), (200, 'Escape'), cli)
            self.assertEqual((r_rep.status, r_rep.json()['consumed']), (200, True), cli)
            self.assertEqual(ps_mock.call_count, 4, cli)  # send pre-check, enter recheck, stop, reply
            self.assertEqual(ps_mock.call_args[0][0], ts_mod.TERM_PANE_PS_ARGV)
            # macOS BSD ps truncates comm= at 79 columns when piped without -ww.
            self.assertIn('-ww', ps_mock.call_args[0][0])

            # Non-shell pane skips ps completely.
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(self._pane_line(cli=cli, command=binary))), \
                    mock.patch.object(ds._term_chat_io.subprocess, 'run') as ps_skip:
                r_direct = dh.post(f'/api/terms/ct-{cli}/chat/send', {'text': 'fast'}, jar)
            self.assertEqual((r_direct.status, r_direct.json()['submitted']), (200, True), cli)
            ps_skip.assert_not_called()

            # Ending between paste and Enter suppresses Enter.
            ps_seq = iter([_ok_ps(ps_live), _ok_ps(_SHELL_ONLY_PS)])
            sent_keys = []
            with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, _cli=cli, _keys=sent_keys, **kw: (
                _ok_tmux(self._pane_line(kind='lane-research', cli=_cli, command='bash'))
                if a[0] == 'display-message' else (_keys.append(a), _ok_tmux(''))[1]
            )), mock.patch.object(ds._term_chat_io.subprocess, 'run', side_effect=lambda *a, _seq=ps_seq, **kw: next(_seq)):
                r_exit = dh.post(f'/api/terms/ct-{cli}-exit/chat/send', {'text': 'late'}, jar)
            self.assertEqual((r_exit.status, r_exit.json()['submitted'], r_exit.json()['cancelled'],
                              r_exit.json()['reason']), (200, False, True, 'chat-unsupported'), cli)
            self.assertEqual([k for k in sent_keys if k[0] == 'send-keys'], [], cli)

        # Refuse backgrounded CLI, zombie CLI, CLI under another pane_pid, and wrong CLI.
        bad_ps_cases = (
            ('ended', _SHELL_ONLY_PS),
            ('backgrounded', '33049 1234 33049 33049 Ss+ bash\n35277 33049 99999 33049 Sl agy\n'),
            ('zombie', '33049 1234 33049 33049 Ss+ bash\n35277 33049 33049 33049 Z+ agy\n'),
            ('other-pane', '33049 1234 33049 33049 Ss+ bash\n88888 1234 88888 88888 Ss+ bash\n88889 88888 88888 88888 Sl+ agy\n'),
            ('wrong-cli', '33049 1234 33049 33049 Ss+ bash\n35277 33049 33049 33049 Sl+ opencode\n'),
        )
        for label, bad_ps in bad_ps_cases:
            tm_calls = []
            with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, _calls=tm_calls, **kw: (
                _calls.append(a[0]), _ok_tmux(self._pane_line(kind='lane-research', cli='antigravity', command='bash'))
            )[1]), mock.patch.object(ds._term_chat_io.subprocess, 'run', return_value=_ok_ps(bad_ps)):
                r_bad = dh.post('/api/terms/ct-bad/chat/send', {'text': 'no'}, jar)
            self.assertEqual((r_bad.status, r_bad.body.decode('utf-8')), (409, _CLI_NOT_RUNNING_MSG), label)
            self.assertEqual(tm_calls, ['display-message'], label)

        # Remote build-host launcher panes use the same check over SSH and skip ps SSH for non-shell panes.
        import dashboard_server_term_prompt as tp_mod
        for cli, binary in (('antigravity', 'agy'), ('opencode', 'opencode')):
            ps_live = f'33049 1234 33049 33049 Ss+ bash\n35277 33049 33049 33049 Sl+ {binary}\n'
            pobj = {
                'id': f'{cli}:r1', 'rev': 3, 'kind': 'question', 'cli': cli,
                'title': 'Pick', 'command': '', 'body': 'Go?', 'multiSelect': False,
                'allowOther': False, 'choices': [{'id': '1', 'label': 'Yes', 'description': ''}],
            }
            rem_pinfo = json.dumps({
                'pmeta': f'waiting\tquestion\t100\t100\tbash\t3\t{json.dumps(pobj, separators=(",", ":"))}',
                'screen': None, 'now': 105.0, 'kind': 'lane-research',
            })
            ssh_ps_count = [0]

            def fake_rem_ssh(argv, timeout, label, *, stdin=None, _cli=cli, _ps=ps_live,
                             _count=ssh_ps_count, _pinfo=rem_pinfo):
                cmd = argv[-1]
                if ' ps -A ' in cmd:
                    # Remote macOS SSH runs ps without a tty; require -ww so long CLI paths are not truncated.
                    self.assertIn(' -ww ', cmd)
                    _count[0] += 1
                    return _ok_ps(_ps)
                if 'display-message' in cmd:
                    pane = self._pane_line(pane='%5', kind='lane-research', cli=_cli, command='bash')
                    if 'printf "\\n\\036\\n"' in cmd:
                        return _ok_tmux(pane + tp_mod.TERM_CHAT_PROMPT_SEP + _pinfo)
                    return _ok_tmux(pane)
                return _ok_tmux('')

            with mock.patch.object(ds._term_host, '_term_require_remote_host',
                                   return_value=('box', 'ops@box.example.com', '', {})), \
                    mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                    mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_rem_ssh):
                r_s = ds._term_host.term_host_chat_send(f'host-ct-{cli}', 'max', text='hi')
                r_st = ds._term_host.term_host_chat_stop(f'host-ct-{cli}', 'max')
                r_rp = ds._term_host.term_host_chat_reply(
                    f'host-ct-{cli}', 'max', prompt_id=f'{cli}:r1', rev=3, action='submit', choices=['1'], pane_id='%5',
                )
            self.assertEqual((r_s['submitted'], r_st['key'], r_rp['consumed']), (True, 'Escape', True), cli)
            self.assertEqual(ssh_ps_count[0], 4, cli)

            # Remote ended CLI refuses with the exact message and pastes nothing.
            rem_cmds = []

            def fake_rem_dead(argv, timeout, label, *, stdin=None, _cli=cli, _cmds=rem_cmds):
                cmd = argv[-1]
                _cmds.append(cmd)
                if ' ps -A ' in cmd:
                    return _ok_ps(_SHELL_ONLY_PS)
                return _ok_tmux(self._pane_line(pane='%5', kind='lane-research', cli=_cli, command='bash'))

            with mock.patch.object(ds._term_host, '_term_require_remote_host',
                                   return_value=('box', 'ops@box.example.com', '', {})), \
                    mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                    mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_rem_dead), \
                    self.assertRaises(ds._auth.Refused) as ctx:
                ds._term_host.term_host_chat_send(f'host-ct-{cli}', 'max', text='no')
            self.assertEqual((ctx.exception.code, str(ctx.exception)), (409, _CLI_NOT_RUNNING_MSG), cli)
            self.assertFalse(any('load-buffer' in c or 'send-keys' in c for c in rem_cmds), cli)

        # Remote non-shell pane does not call ps over SSH.
        non_shell_cmds = []
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=lambda argv, *a, **kw: (
                    non_shell_cmds.append(argv[-1]),
                    _ok_tmux(self._pane_line(pane='%5', kind='lane-research', cli='antigravity', command='agy')
                             if 'display-message' in argv[-1] else ''),
                )[1]):
            self.assertTrue(ds._term_host.term_host_chat_send('host-ct-direct', 'max', text='ok')['submitted'])
        self.assertFalse(any(' ps -A ' in c for c in non_shell_cmds))

        # Shared helper edge cases: job-control shell, macOS path with spaces, codex-* binary, strict errors.
        self.assertTrue(ts_mod.pane_has_foreground_cli(
            100, 'antigravity',
            '100 1 100 200 Ss bash\n200 100 200 200 Sl+ /Applications/My Tool/agy\n',
        ))
        self.assertTrue(ts_mod.pane_has_foreground_cli(
            100, 'codex',
            '100 1 100 100 Ss+ bash\n101 100 100 100 Sl+ node\n102 101 100 100 Sl+ codex-x86_64-un\n',
        ))
        with self.assertRaises(ValueError):
            ts_mod.pane_has_foreground_cli(100, 'antigravity', '   \n')
        with self.assertRaisesRegex(ValueError, 'bad ps row'):
            ts_mod.pane_has_foreground_cli(100, 'antigravity', 'bad ps row\n')

        # ps failure returns 502 instead of falsely reporting that the CLI exited.
        with mock.patch.object(ds, 'term_tmux_run',
                               return_value=_ok_tmux(self._pane_line(kind='lane-research', cli='antigravity', command='bash'))), \
                mock.patch.object(ds._term_chat_io.subprocess, 'run',
                                  return_value=subprocess.CompletedProcess(['ps'], 1, '', 'ps denied')):
            r_err = dh.post('/api/terms/ct-ps-err/chat/send', {'text': 'hi'}, jar)
        self.assertEqual(r_err.status, 502)
        self.assertIn('ps denied', r_err.body.decode('utf-8'))

        # Unparseable ps output returns 502 naming the offending line.
        with mock.patch.object(ds, 'term_tmux_run',
                               return_value=_ok_tmux(self._pane_line(kind='lane-research', cli='antigravity', command='bash'))), \
                mock.patch.object(ds._term_chat_io.subprocess, 'run', return_value=_ok_ps('not-valid-ps\n')):
            r_parse = dh.post('/api/terms/ct-ps-bad/chat/send', {'text': 'hi'}, jar)
        self.assertEqual(r_parse.status, 502)
        self.assertIn('not-valid-ps', r_parse.body.decode('utf-8'))


if __name__ == '__main__':
    unittest.main()
