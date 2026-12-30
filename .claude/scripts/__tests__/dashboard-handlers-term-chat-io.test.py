# SPDX-License-Identifier: Apache-2.0
"""Tests for POST /api/terms/:id/chat/send, /chat/stop, and remote chat mutations."""
import json
import subprocess
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds

PW2 = 'ana horse battery'


def _ok_tmux(stdout):
    return subprocess.CompletedProcess(['tmux'], 0, stdout, '')


class TerminalChatTransportTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        ds._term_chat_io._CHAT_IO_STATES.clear()

    def _pane_line(self, *, pane='%1', kind='lane-fast', repo='repo', cli='codex',
                   agent_sid='s1', transcript='', fm_dir='', fm_cli='', fm_sid='',
                   cwd='/tmp/repo', dead='0', owner='max', command='codex'):
        return (
            f'{pane}\t{kind}\t{repo}\t{cli}\t{agent_sid}\t{transcript}\t'
            f'{fm_dir}\t{fm_cli}\t{fm_sid}\t{cwd}\t{dead}\t{owner}\t{command}\n'
        )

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
        active_sends = 0
        max_active = 0

        def fake_tmux(*args, timeout=10, action='tmux', stdin=None):
            nonlocal active_sends, max_active
            cmd = args[0] if args else ''
            with guard:
                events.append((cmd, args, stdin))
                if cmd == 'load-buffer':
                    active_sends += 1
                    max_active = max(max_active, active_sends)
                elif cmd == 'send-keys':
                    active_sends -= 1
            if cmd == 'display-message':
                return _ok_tmux(meta_out)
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
        self.assertEqual(max_active, 1)
        loads = [(a, s) for c, a, s in events if c == 'load-buffer']
        pastes = [a for c, a, _ in events if c == 'paste-buffer']
        enters = [a for c, a, _ in events if c == 'send-keys']
        self.assertEqual(len(loads), 2)
        self.assertEqual(len(pastes), 2)
        self.assertEqual(len(enters), 2)
        bufs = [a[2] for a, _ in loads]
        self.assertEqual(len(set(bufs)), 2)
        for buf in bufs:
            self.assertRegex(buf, ds._term_chat_io.TERM_CHAT_BUF_RE)
        for (largs, payload), pargs in zip(loads, pastes):
            self.assertEqual(largs, ('load-buffer', '-b', largs[2], '-'))
            self.assertEqual(pargs, ('paste-buffer', '-d', '-b', largs[2], '-p', '-t', '%1'))
            self.assertNotIn(payload, ' '.join(largs))
        self.assertEqual({s for _, s in loads}, {'line1\nline2\n/tmp/a.txt', 'second\n/tmp/shot.png'})
        self.assertTrue(all(e == ('send-keys', '-t', '%1', 'Enter') for e in enters))
        self.assertEqual({r.json()['enterDelayMs'] for r in results}, {80, 300})
        self.assertTrue(all(r.json()['submitted'] is True and r.json()['cancelled'] is False for r in results))

    def test_chat_send_refuses_dead_raw_shell_owner_and_changed_pane(self):
        # Bug (#4513 D3): send must refuse dead, raw-shell, foreign-owner, or replaced panes and delete orphaned buffers.
        _, jar = dh.login()
        cases = (
            (self._pane_line(dead='1'), {'text': 'hi'}, 409),
            (self._pane_line(kind='shell-local', cli=''), {'text': 'hi'}, 409),
            (self._pane_line(kind='lane-fast', cli='shell-local'), {'text': 'hi'}, 409),
            (self._pane_line(command='bash'), {'text': 'hi'}, 409),
            (self._pane_line(command='-zsh'), {'text': 'hi'}, 409),
            (self._pane_line(owner='other'), {'text': 'hi'}, 403),
            (self._pane_line(pane='%2'), {'text': 'hi', 'paneId': '%1'}, 409),
            ('malformed\toutput\n', {'text': 'hi'}, 502),
        )
        for out, body, want in cases:
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(out)) as tm:
                r = dh.post('/api/terms/ct-1/chat/send', body, jar)
                self.assertEqual(r.status, want, (out, body))
                self.assertEqual(tm.call_count, 1)

        # Bug (E1): chat/reply and chat/stop must also refuse raw shell panes inside managed sessions.
        for shell_cmd in ('bash', 'sh', '-zsh'):
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(self._pane_line(command=shell_cmd))) as tm:
                r_rep = dh.post('/api/terms/ct-1/chat/reply',
                                {'paneId': '%1', 'promptId': 'p1', 'rev': 1, 'action': 'allow_once'}, jar)
                self.assertEqual(r_rep.status, 409, shell_cmd)
                r_stp = dh.post('/api/terms/ct-1/chat/stop', {}, jar)
                self.assertEqual(r_stp.status, 409, shell_cmd)
                self.assertEqual(tm.call_count, 2)

        # Bug (E1): dropping back to a raw shell during the settle delay must suppress Enter.
        shell_inspects = iter([self._pane_line(command='codex'), self._pane_line(command='bash')])
        shell_keys = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(next(shell_inspects)) if a[0] == 'display-message' else (shell_keys.append(a), _ok_tmux(''))[1]
        )):
            r_sh = dh.post('/api/terms/ct-sh/chat/send', {'text': 'hi'}, jar)
        self.assertEqual((r_sh.status, r_sh.json()['submitted'], r_sh.json()['reason']), (200, False, 'chat-unsupported'))
        self.assertEqual([k for k in shell_keys if k[0] == 'send-keys'], [])

        # Failed paste cleans up its named tmux buffer.
        calls = []

        def fail_paste(*args, stdin=None):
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

        def fake_tmux(*args, stdin=None):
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

        def fake_owned_tmux(*args, stdin=None):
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


if __name__ == '__main__':
    unittest.main()
