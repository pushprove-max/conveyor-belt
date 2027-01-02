# SPDX-License-Identifier: Apache-2.0
"""Tests for remote childDone trailers, unbounded signatures, and stdin framing on terminal Chat."""
import json
import os
import shlex
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_chat_page_helpers import _jsonl


class TerminalChatChildDoneTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def _run_remote_bg(self, rows, bg, target):
        on_bg, on_trailer, _, apply_bg = ds._term_state.make_remote_bg_handler(bg, target)
        step = on_bg(rows)
        argv = ds._term_host.term_ssh_argv(target, "python3 -IS - ''", poll=True)
        if step[0] == 'chk':
            chk = ds._term_host._term_run_isolated_ssh(argv, 2, 'bg', stdin=step[1].decode('utf-8'))
            payload = step[2](chk.stdout)
        else:
            payload = step[1]
        if payload is not None:
            on_trailer(ds._term_host._term_run_isolated_ssh(argv, 2, 'bg', stdin=payload.decode('utf-8')).stdout)
        apply_bg(rows)

    def test_remote_child_done_unbounded_trailer_and_stdin(self):
        # Bugs (#4954 E1/E2/E3): capping childDone at 256 reopens older child logs in long sessions;
        # embedding childDone inside chat_raw pushes a capped 4 MiB page over the SSH reader limit;
        # passing update_background opts on argv exceeds Linux's 131,072-byte argument limit.
        import dashboard_server_term_chat_tasks as chat_tasks

        home = Path(self.tmp) / 'rem-e123'
        ag_root = home / '.gemini' / 'antigravity-cli'
        log_path = ag_root / 'brain' / 's-many' / '.system_generated' / 'logs' / 'transcript.jsonl'
        child_dir = ag_root / 'brain' / 'c-shared' / '.system_generated' / 'logs'
        log_path.parent.mkdir(parents=True)
        child_dir.mkdir(parents=True)
        child_path = child_dir / 'transcript.jsonl'
        child_path.write_text(_jsonl([{'step_index': 1, 'type': 'PLANNER_RESPONSE', 'content': 'done'}]), encoding='utf-8')
        recs = []
        for i in range(257):
            aid = f'{i:08x}-1111-2222-3333-444444444444'
            cid = f'c-{i}'
            recs.append({'step_index': i * 3 + 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:00Z',
                         'tool_calls': [{'id': cid, 'name': 'invoke_subagent', 'args': {'Role': json.dumps('Worker')}}]})
            recs.append({'step_index': i * 3 + 2, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2027-01-01T10:00:01Z',
                         'content': f'Created the following subagent: {json.dumps({"conversationId": aid, "role": "Worker", "logAbsoluteUri": child_path.as_uri()})}'})
            recs.append({'step_index': i * 3 + 3, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:10Z',
                         'content': f'<SYSTEM_MESSAGE>\n[Message] timestamp=2027-01-01T10:00:10Z sender={aid} priority=MESSAGE_PRIORITY_HIGH content=Done.\n</SYSTEM_MESSAGE>'})
        log_path.write_text(_jsonl(recs), encoding='utf-8')
        hook = "import os,sys\nsys.addaudithook(lambda e,a: e=='open' and os.write(2,f'{a[0]}\\n'.encode()))\n"
        pane = f'%9\tlane-fast\trepo\tantigravity\ts-many\t{log_path}\t\t\t\t/tmp\t0'
        trailer = json.dumps({'pmeta': 'idle\t\t100\t100\tantigravity\t0\t', 'screen': None, 'now': 105, 'kind': 'lane-fast'})
        env, opened, seen_cmds = dict(os.environ, HOME=str(home)), [], []

        def run_remote(argv, *_args, **_kw):
            seen_cmds.append(argv[-1])
            parts = shlex.split(argv[-1])
            opts_raw = [a for a in parts if a.startswith('{"')]
            is_bg = not opts_raw
            run = subprocess.run([sys.executable, '-IS', '-', '' if is_bg else pane, *opts_raw],
                                 input=hook + _kw['stdin'], capture_output=True, text=True, check=True, env=env)
            opened.append(run.stderr.splitlines())
            return subprocess.CompletedProcess(argv, 0, run.stdout if is_bg else run.stdout + '\n\x1e\n' + trailer, '')

        host = ds._term_host
        bg_meta = {'kind': 'lane-fast', 'repo': 'repo', 'cli': 'antigravity', 'agentSessionId': 's-many', 'transcriptPath': str(log_path)}
        with mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(host, '_term_run_isolated_ssh', side_effect=run_remote):
            rows = [{'id': 'host-ct-many'}]
            self._run_remote_bg(rows, {'host-ct-many': bg_meta}, 'ops@box.example.com')
            self.assertEqual(len(chat_tasks.child_done_entry('host-ct-many')), 257)
            self.assertIn('c-shared', opened[-1])
            self._run_remote_bg(rows, {'host-ct-many': bg_meta}, 'ops@box.example.com')
            self.assertNotIn('c-shared', opened[-1])
            host.term_host_capture_chat('host-ct-many', tail=True)
            self.assertNotIn('childDone', seen_cmds[-1])
            self.assertNotIn('c-shared', opened[-1])

        # E2: Exact 4 MiB page succeeds with a childDone trailer; +1 byte or bad/oversized trailer fails 502.
        lim = ds._term_host.TERM_HISTORY_MAX_BYTES
        prefix = '{"events":[],"pad":"'
        suffix = '"}'
        exact = prefix + ('a' * (lim - len(prefix) - len(suffix))) + suffix
        self.assertEqual(len(exact.encode('utf-8')), lim)
        ok_reply = subprocess.CompletedProcess(
            ['ssh'], 0, exact + chat_tasks.CHILD_DONE_SEP + '["0123456789abcdef"]\n\x1e\n' + trailer, '')
        over_reply = subprocess.CompletedProcess(
            ['ssh'], 0, exact + ' ' + chat_tasks.CHILD_DONE_SEP + '["0123456789abcdef"]\n\x1e\n' + trailer, '')
        bad_done_reply = subprocess.CompletedProcess(
            ['ssh'], 0, '{"events":[]}' + chat_tasks.CHILD_DONE_SEP + 'not-json\n\x1e\n' + trailer, '')
        over_done_reply = subprocess.CompletedProcess(
            ['ssh'], 0, '{"events":[]}' + chat_tasks.CHILD_DONE_SEP + '[' + ('"' + '0' * 16 + '",') * (lim // 19 + 2) + ']\n\x1e\n' + trailer, '')
        with mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]):
            with mock.patch.object(host, '_term_run_isolated_ssh', return_value=ok_reply):
                page = host.term_host_capture_chat('host-ct-cap', tail=True)
                self.assertEqual(len(page['pad']), lim - len(prefix) - len(suffix))
                self.assertEqual(chat_tasks.child_done_entry('host-ct-cap'), ['0123456789abcdef'])
            for bad in (over_reply, bad_done_reply, over_done_reply):
                with mock.patch.object(host, '_term_run_isolated_ssh', return_value=bad), \
                        self.assertRaises(ds._auth.Refused) as ctx:
                    host.term_host_capture_chat('host-ct-cap', tail=True)
                self.assertEqual(ctx.exception.code, 502)

        # E3: 27 sessions x 256 signatures (>131,072 bytes) stay off argv in the production SSH batch.
        many_bg = {f'host-ct-b{i}': {'kind': 'lane-fast', 'repo': 'repo', 'cli': 'antigravity',
                                     'agentSessionId': f'sb-{i}', 'transcriptPath': str(log_path)}
                   for i in range(27)}
        many_sigs = {sid: [f'{i:016x}' for i in range(256)] for sid in many_bg}
        many_rows = [{'id': sid, 'dead': False} for sid in many_bg]
        tmux_stub = self.tmp / 'fake-tmux'
        tmux_stub.write_text(
            f'#!{sys.executable}\n'
            'import sys, time\n'
            'a = sys.argv[1:]\n'
            'm = a[a.index("display-message") + 2]\n'
            'sys.stdout.write(f"\\n{m}\\n\\n{int(time.time())}\\n{m}end\\n")\n'
            'sys.stdout.flush()\n'
            'sys.stdin.read()\n',
            encoding='utf-8',
        )
        tmux_stub.chmod(0o755)
        seen_bg_cmds = []
        seen_payloads = []
        real_remote_script = ds._term_chat_norm.remote_script

        def spy_remote_script(**kwargs):
            script = real_remote_script(**kwargs)
            seen_payloads.append(script)
            return script

        def capture_ssh(target, cmd, *, tty=False, poll=False):
            host._term_ssh_build_argv(target, cmd, tty=tty)
            seen_bg_cmds.append(cmd)
            return ['sh', '-c', cmd]

        def fake_rows(_stdout, _t, _h, sock, _panes, background):
            background.update(many_bg)
            return [dict(r) for r in many_rows], sock

        batch_env = {'HOME': str(home), 'CONVEYOR_TERM_TMUX_BIN': str(tmux_stub)}
        with mock.patch.dict(os.environ, batch_env), \
                mock.patch.dict(chat_tasks._remote_child_done, many_sigs, clear=True), \
                mock.patch.dict(chat_tasks._remote_task_cache, clear=True), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(ds._term_chat_norm, 'remote_script', side_effect=spy_remote_script), \
                mock.patch.object(host, 'term_ssh_argv', side_effect=capture_ssh), \
                mock.patch.object(host, '_term_host_rows', side_effect=fake_rows):
            got_rows = host.term_host_list_sessions('ops@box.example.com', 'box', '/tmp/ct.sock')
        self.assertEqual(len(seen_bg_cmds), 1)
        self.assertLess(len(seen_bg_cmds[0].encode('utf-8')), 131072)
        self.assertNotIn('childDone', seen_bg_cmds[0])
        self.assertNotIn(f'{255:016x}', seen_bg_cmds[0])
        self.assertEqual(len(seen_payloads), 1)
        self.assertGreater(len(seen_payloads[0].encode('utf-8')), 131072)
        self.assertEqual(len(got_rows), 27)
        self.assertTrue(all('agentBackgroundError' not in r for r in got_rows))

    def test_4954_f1_remote_chat_and_session_list_skip_done_agy_child(self):
        # Bug (#4954 F1): remote Chat and update_background() spawn fresh Python processes,
        # losing child_done and reopening completed Antigravity child logs on every refresh.
        import dashboard_server_term_chat_tasks as chat_tasks

        home = self.tmp / 'rem-home'
        ag_root = home / '.gemini' / 'antigravity-cli'
        log_path = ag_root / 'brain' / 's-rem' / '.system_generated' / 'logs' / 'transcript.jsonl'
        child_path = ag_root / 'brain' / 'c-rem' / '.system_generated' / 'logs' / 'transcript.jsonl'
        log_path.parent.mkdir(parents=True)
        child_path.parent.mkdir(parents=True)
        child_path.write_text(_jsonl([{'step_index': 1, 'type': 'PLANNER_RESPONSE', 'content': 'done'}]), encoding='utf-8')
        aid = 'bbbbbbbb-1111-2222-3333-444444444444'
        end_msg = {'step_index': 3, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:10Z',
                   'content': f'<SYSTEM_MESSAGE>\n[Message] timestamp=2027-01-01T10:00:10Z sender={aid} priority=MESSAGE_PRIORITY_HIGH content=Done.\n</SYSTEM_MESSAGE>'}
        recs = [
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:00Z',
             'tool_calls': [{'id': 'c-sub', 'name': 'invoke_subagent', 'args': {'Role': json.dumps('Checker')}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2027-01-01T10:00:01Z',
             'content': f'Created the following subagent: {json.dumps({"conversationId": aid, "role": "Checker", "logAbsoluteUri": child_path.as_uri()})}'},
            end_msg,
        ]
        log_path.write_text(_jsonl(recs), encoding='utf-8')
        hook = "import os,sys\nsys.addaudithook(lambda e,a: e=='open' and os.write(2,f'{a[0]}\\n'.encode()))\n"
        pane = f'%9\tlane-fast\trepo\tantigravity\ts-rem\t{log_path}\t\t\t\t/tmp\t0'
        trailer = json.dumps({'pmeta': 'idle\t\t100\t100\tantigravity\t0\t', 'screen': None, 'now': 105, 'kind': 'lane-fast'})
        env, opened = dict(os.environ, HOME=str(home)), []

        def run_remote(argv, *_args, **_kw):
            parts = shlex.split(argv[-1])
            opts_raw = [a for a in parts if a.startswith('{"')]
            is_bg = not opts_raw
            run = subprocess.run([sys.executable, '-IS', '-', '' if is_bg else pane, *opts_raw],
                                 input=hook + _kw['stdin'], capture_output=True, text=True, check=True, env=env)
            opened.append(run.stderr.splitlines())
            return subprocess.CompletedProcess(argv, 0, run.stdout if is_bg else run.stdout + '\n\x1e\n' + trailer, '')

        host = ds._term_host
        bg_meta = {'kind': 'lane-fast', 'repo': 'repo', 'cli': 'antigravity', 'agentSessionId': 's-rem', 'transcriptPath': str(log_path)}
        with mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(host, '_term_run_isolated_ssh', side_effect=run_remote):
            rows = [{'id': 'host-ct-rem'}]
            self._run_remote_bg(rows, {'host-ct-rem': bg_meta}, 'ops@box.example.com')
            self.assertNotIn('agentBackground', rows[0])
            self.assertIn('c-rem', opened[-1])
            self._run_remote_bg(rows, {'host-ct-rem': bg_meta}, 'ops@box.example.com')
            self.assertNotIn('c-rem', opened[-1])
            page = host.term_host_capture_chat('host-ct-rem', tail=True)
            self.assertEqual(page['background'], [])
            self.assertNotIn('childDone', page)
            self.assertNotIn('c-rem', opened[-1])
            host.term_host_capture_chat('host-ct-rem', tail=True)
            self.assertNotIn('c-rem', opened[-1])
            recs.append({'step_index': 4, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:20Z',
                         'tool_calls': [{'id': 'c-msg', 'name': 'send_message', 'args': {'Recipient': json.dumps(aid), 'Message': json.dumps('more')}}]})
            recs.append({'step_index': 5, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:30Z',
                         'content': end_msg['content'].replace('10:00:10Z', '10:00:30Z')})
            log_path.write_text(_jsonl(recs), encoding='utf-8')
            child_path.write_text(_jsonl([{'step_index': 2, 'type': 'PLANNER_RESPONSE', 'content': '',
                                           'tool_calls': [{'id': 'ch-2', 'name': 'run_command', 'args': {'CommandLine': json.dumps('ls')}}]}]), encoding='utf-8')
            resumed = host.term_host_capture_chat('host-ct-rem', tail=True)
            self.assertIn('c-rem', opened[-1])
            self.assertEqual([t['id'] for t in resumed['background']], ['tool:c-msg'])
            self.assertIsNone(chat_tasks.child_done_entry('host-ct-rem'))
        # Invalid childDone payloads from a remote host fail closed instead of being ignored.
        bad_bg = subprocess.CompletedProcess(
            ['ssh'], 0, json.dumps({'counts': {'host-ct-rem': 0}, 'childDone': {'host-ct-rem': ['bad']}, 'taskCache': {}}), '')
        bad_chat = subprocess.CompletedProcess(
            ['ssh'], 0, json.dumps({'events': []}) + chat_tasks.CHILD_DONE_SEP + '["bad"]\n\x1e\n' + trailer, '')
        with mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]):
            with mock.patch.dict(chat_tasks._remote_task_cache, clear=True), \
                    mock.patch.object(host, '_term_run_isolated_ssh', return_value=bad_bg):
                bad_rows = [{'id': 'host-ct-rem'}]
                self._run_remote_bg(bad_rows, {'host-ct-rem': bg_meta}, 'ops@box.example.com')
                self.assertIn('invalid remote background task counts', bad_rows[0]['agentBackgroundError'])
            with mock.patch.object(host, '_term_run_isolated_ssh', return_value=bad_chat), \
                    self.assertRaises(ds._auth.Refused):
                host.term_host_capture_chat('host-ct-rem', tail=True)


if __name__ == '__main__':
    unittest.main()
