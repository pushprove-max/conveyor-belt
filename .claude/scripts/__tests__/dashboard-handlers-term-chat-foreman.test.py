# SPDX-License-Identifier: Apache-2.0
"""Tests for the running model and effort of a Codex or OpenCode Foreman on GET /api/terms/:id/chat."""
import contextlib
import io
import json
import os
import shlex
import subprocess
import sys
import tempfile
import threading
import unittest
from concurrent.futures import Future
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
import dashboard_server_term_host_chat as host_chat
from dashboard_handlers import ds
from pylib.foreman import common, common_claim, step, terminal
from pylib.tests.foreman import common_fixture
from term_chat_page_helpers import _jsonl, _make_opencode_db, _opencode_answer, _running


def _codex_turn(model, effort):
    return {'type': 'turn_context', 'payload': {'model': model, 'effort': effort}}


# A long turn: more records than the first window of the search back.
_CODEX_TALK = [{'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'x{i}'}} for i in range(700)]

# The first lines of a rollout as Codex writes them: the start time and the working folder of its own process.
_CODEX_CHILD = '''
import datetime, json, os, sys
path, sid, turn = sys.argv[1:]
sys.stdin.read()  # the prompt: an end before it is read costs the step's 5 s grace for a stop
os.makedirs(os.path.dirname(path), exist_ok=True)
head = {'id': sid, 'timestamp': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'cwd': os.getcwd()}
with open(path, 'w') as f:
    f.write(json.dumps({'type': 'session_meta', 'payload': head}) + '\\n' + turn + '\\n')
'''


# Put before the build host's script: it writes the path of each file that the script opens to stderr.
_OPEN_HOOK = '''
import os, sys
sys.addaudithook(lambda event, args: event == 'open' and os.write(2, f'{args[0]}\\n'.encode()))
'''


def _rollout_path(fdir, sid):
    return fdir / f'clients/codex/.codex/sessions/2026/12/31/rollout-2026-12-31T23-51-06-{sid}.jsonl'


class TerminalChatForemanModelTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.far_opened = []

    def _foreman_env(self, name, cli, native):
        fdir = self.tmp / name
        fdir.mkdir()
        mark = f'fm-{cli}-1'
        (fdir / 'turns.jsonl').write_text(_jsonl([
            {'seq': 1, 'kind': 'owner', 'turn': 1, 'mark': mark, 'data': {'text': 'hi'}}]), encoding='utf-8')
        (fdir / 'client.json').write_text(json.dumps(
            {'mark': mark, 'cli': cli, 'nativeId': native, 'root': '/tmp/repo'}), encoding='utf-8')
        meta = {'paneId': '%5', 'kind': 'foreman', 'cli': cli, 'agentSessionId': mark,
                'foremanDir': str(fdir), 'foremanCli': cli, 'foremanSession': mark}
        memory = mock.patch.dict(ds._term_chat_norm._CODEX_FOREMAN_RUNNING, clear=True)
        memory.start()
        self.addCleanup(memory.stop)

        def read(**kw):
            return ds._term_chat.read_chat_from_meta('ct-f', dict(meta, **kw.pop('meta', {})), foreman_roots=[str(fdir)], **kw)
        return fdir, read

    def _codex_rollout(self, fdir, sid, recs, **head):
        path = _rollout_path(fdir, sid)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(_jsonl([{'type': 'session_meta', 'payload': {'id': sid, **head}}, *recs]), encoding='utf-8')
        return path

    def _far_codex(self, fdir, opts_json):
        """The bundle's answer in a new process, as on a build host: stdout of the real script with the SSH call left out.
        far_opened gets the name of each rollout that it opens."""
        pane_line = f'%5\tforeman\trepo\tcodex\tfm-codex-1\t\t{fdir}\tcodex\tfm-codex-1\t/tmp\t0'
        run = subprocess.run([sys.executable, '-IS', '-', pane_line, opts_json],
                             input=_OPEN_HOOK + ds._term_chat_norm.remote_script(), capture_output=True, text=True, check=True)
        self.far_opened += [name for name in map(os.path.basename, run.stderr.splitlines()) if name.startswith('rollout-')]
        return run.stdout

    def _far_read(self, fdir, **opts):
        return json.loads(self._far_codex(fdir, json.dumps({'sessionId': 'host-ct-f', 'foremanRoots': [str(fdir)], **opts})))

    @contextlib.contextmanager
    def _build_host(self, fdir, on_call=lambda opts: None):
        """term_host_capture_chat() against _far_codex(). on_call(opts) runs at each SSH call, with what it was sent."""
        trailer = json.dumps({'pmeta': 'idle\t\t100\t100\tcodex\t0\t', 'screen': None, 'now': 105, 'kind': 'foreman'})

        def ssh(argv, *_args, **_kw):
            opts_json = next(a for a in shlex.split(argv[-1]) if a.startswith('{"sessionId"'))
            on_call(json.loads(opts_json))
            return subprocess.CompletedProcess(argv, 0, self._far_codex(fdir, opts_json) + '\n\x1e\n' + trailer, '')

        host = ds._term_host
        with mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[str(fdir)]), \
                mock.patch.object(host, '_term_run_isolated_ssh', side_effect=ssh):
            yield lambda: _running(host.term_host_capture_chat('host-ct-f', tail=True))

    def _open_twice(self, fdir, refused=None):
        """The desktop opens the Chat and, while its SSH call runs, the phone does. The call ends, with `refused` if given,
        only when the phone waits for it or has made its own call. Returns what each got, the count of calls, and the
        time limit of each wait."""
        phone_in, calls, waits, got = threading.Event(), [], [], {}

        class Waited(Future):
            def result(self, timeout=None):
                waits.append(timeout)
                phone_in.set()
                return super().result(timeout)

        def open_as(who):
            try:
                got[who] = open_chat()
            except ds._auth.Refused as exc:
                got[who] = exc

        def on_call(opts):
            calls.append(opts)
            if len(calls) > 1:
                phone_in.set()
                return
            phone.start()
            self.assertTrue(phone_in.wait(10), 'the second open did not start')
            if refused:
                raise refused

        phone = threading.Thread(target=open_as, args=('phone',), daemon=True)
        with self._build_host(fdir, on_call) as open_chat, mock.patch.object(host_chat, 'Future', Waited):
            open_as('desktop')
            phone.join(30)
        return got.get('desktop'), got.get('phone'), len(calls), waits

    def test_opencode_foreman_running_model_comes_only_from_its_own_conversation(self):
        # Bug (#4761): a read of the newest answer in the database would show the model of another conversation.
        fdir, read = self._foreman_env('fm-oc', 'opencode', 'ses_own')
        db_path = fdir / 'clients/opencode/data/opencode/opencode.db'
        db_path.parent.mkdir(parents=True)
        _make_opencode_db(db_path, 'ses_own', 0)
        _opencode_answer(db_path, 'ses_other', 2, 'other/model-9', 'max')
        page = read(tail=True)
        self.assertEqual(_running(page), (None, None))
        _opencode_answer(db_path, 'ses_own', 1, 'own/model-1', 'low')
        page = read(cursor=page['cursor'])
        self.assertEqual(_running(page), ('own/model-1', 'low'))
        _opencode_answer(db_path, 'ses_own', 3, 'own/model-2', 'high')
        _opencode_answer(db_path, 'ses_other', 4, 'other/model-9', 'max')
        self.assertEqual(_running(read(cursor=page['cursor'])), ('own/model-2', 'high'))
        # client.json of another pane's Foreman names a conversation this pane may not read.
        self.assertEqual(_running(read(tail=True, meta={'foremanSession': 'fm-opencode-2'})), (None, None))

    def test_codex_foreman_opened_late_in_a_long_turn_recovers_the_effort_once(self):
        # Bug (#4761): the latest turn_context was outside the tail window, so Chat showed no effort for the whole turn.
        sid = '01a2cf96-5a0c-7b80-9f5b-e8213dbfbee4'
        fdir, read = self._foreman_env('fm-cx', 'codex', sid)
        turn, talk = _codex_turn, _CODEX_TALK
        path = self._codex_rollout(fdir, sid, [turn('gpt-6.1-sol', 'low'), turn('gpt-6.2-sol', 'medium'), *talk])

        def append(*recs):
            with open(path, 'a', encoding='utf-8') as f:
                f.write(_jsonl(recs))

        norm = ds._term_chat_norm
        with mock.patch.object(norm, '_read_jsonl_lines_before', wraps=norm._read_jsonl_lines_before) as back:
            page = read(tail=True)
            self.assertEqual(_running(page), ('gpt-6.2-sol', 'medium'))
            self.assertGreater(back.call_count, 1, 'the turn_context must be outside the first window')
            # An unchanged file is not read again: a second open gets the pair from memory, a poll has no news.
            back.reset_mock()
            self.assertEqual(_running(read(tail=True)), ('gpt-6.2-sol', 'medium'))
            self.assertEqual(_running(read(cursor=page['cursor'])), (None, None))
            self.assertEqual(back.call_count, 0)
            # The turn goes on: only the new part is read, not the 700 records before it.
            append(talk[0])
            page = read(cursor=page['cursor'])
            self.assertEqual((_running(page), back.call_count), (('gpt-6.2-sol', 'medium'), 1))
        append(turn('gpt-6.3-astra', 'high'), talk[0])
        self.assertEqual(_running(read(cursor=page['cursor'])), ('gpt-6.3-astra', 'high'))

        # A build host answers in a new process: after a restart of the Board, the cursor alone carries what was read.
        append(*talk)
        page = self._far_read(fdir, tail=True)
        self.assertEqual(_running(page), ('gpt-6.3-astra', 'high'))
        append(talk[0])
        page = self._far_read(fdir, cursor=page['cursor'])
        self.assertEqual((_running(page), page['reset']), ((None, None), False))
        append(turn('gpt-6.2-sol', 'low'))
        self.assertEqual(_running(self._far_read(fdir, cursor=page['cursor'])), ('gpt-6.2-sol', 'low'))

    def test_codex_foreman_first_long_turn_shows_its_own_model_before_the_id_is_saved(self):
        # Bug (#4761): client.json gets the conversation ID only when the first step ends, so Chat showed nothing until then.
        fdir, read = self._foreman_env('fm-first', 'codex', None)
        os.utime(fdir / 'client.json', (1_700_000_000, 1_700_000_000))  # 2023-11-14T22:13:20Z
        # Another conversation that is still written after the save, as at a takeover, is not this pane's.
        self._codex_rollout(fdir, '01a2cf96-0000-7b80-9f5b-e8213dbfbee4', [_codex_turn('other-9', 'max')],
                            timestamp='2023-11-14T22:13:19.000Z')
        self.assertEqual(_running(read(tail=True)), (None, None))
        sid = '01a2cf96-5a0c-7b80-9f5b-e8213dbfbee4'
        self._codex_rollout(fdir, sid, [_codex_turn('gpt-6.2-sol', 'medium'), *_CODEX_TALK],
                            timestamp='2023-11-14T22:13:27.000Z', cwd='/tmp/fm-codex-1.a1b2')
        self.assertEqual(_running(read(tail=True)), ('gpt-6.2-sol', 'medium'))

    def _waits_after_takeovers(self, fdir, read, opened):
        """Six former Foremen wrote to their rollouts after the last takeover. `opened` gets the name of each rollout
        that read() opens."""
        os.utime(fdir / 'client.json', (1_700_000_000, 1_700_000_000))  # 2023-11-14T22:13:20Z
        former = [self._codex_rollout(fdir, f'01a2cf96-000{i}-7b80-9f5b-e8213dbfbee4', [_codex_turn('other-9', 'max')],
                                      timestamp='2023-11-14T22:13:19.000Z').name for i in range(6)]
        page = read(tail=True)
        self.assertEqual((_running(page), sorted(opened)), ((None, None), former))
        opened.clear()
        for _ in range(2):
            page = read(cursor=page['cursor'])
            self.assertEqual((page['reset'], _running(page), opened), (False, (None, None), []))
        own = self._codex_rollout(fdir, '01a2cf96-5a0c-7b80-9f5b-e8213dbfbee4', [_codex_turn('gpt-6.2-sol', 'medium')],
                                  timestamp='2023-11-14T22:13:27.000Z', cwd='/tmp/fm-codex-1.a1b2')
        self.assertEqual(_running(read(cursor=page['cursor'])), ('gpt-6.2-sol', 'medium'))
        self.assertEqual(set(opened), {own.name})

    def test_codex_foreman_waiting_after_takeovers_opens_each_former_rollout_once(self):
        # Bug (#4761): nothing kept the refusals, or only four of them, so each poll opened an unchanged rollout again.
        fdir, read = self._foreman_env('fm-wait', 'codex', None)
        norm, opened = ds._term_chat_norm, []
        real = norm.open_validated_regular

        def spy(path, *args, **kw):
            if os.path.basename(path).startswith('rollout-'):
                opened.append(os.path.basename(path))
            return real(path, *args, **kw)

        with mock.patch.object(norm, 'open_validated_regular', spy):
            self._waits_after_takeovers(fdir, read, opened)

    def test_build_host_codex_foreman_waiting_after_takeovers_opens_each_former_rollout_once(self):
        # Bug (#4761): the same on a build host, where each poll is a new process and only the cursor can keep the refusals.
        fdir, _ = self._foreman_env('fm-wait-far', 'codex', None)
        self._waits_after_takeovers(fdir, lambda **kw: self._far_read(fdir, **kw), self.far_opened)

    def test_build_host_codex_foreman_reopened_does_not_search_an_unchanged_rollout_again(self):
        # Bug (#4761): each SSH read is a new process with no memory, so each reload of the Board searched back again.
        sid = '01a2cf96-5a0c-7b80-9f5b-e8213dbfbee4'
        fdir, _ = self._foreman_env('fm-far', 'codex', sid)
        path = self._codex_rollout(fdir, sid, [_codex_turn('gpt-6.2-sol', 'medium'), *_CODEX_TALK])
        with self._build_host(fdir) as open_chat:
            self.assertEqual(open_chat(), ('gpt-6.2-sol', 'medium'))
            # Another model of the same length, with the size and time of the file kept: only a second search can see it.
            st = os.stat(path)
            with open(path, 'r+b') as f:
                raw = f.read().replace(b'gpt-6.2-sol', b'gpt-9.9-sol')
                f.seek(0)
                f.write(raw)
            os.utime(path, ns=(st.st_atime_ns, st.st_mtime_ns))
            self.assertEqual(open_chat(), ('gpt-6.2-sol', 'medium'))
            with open(path, 'a', encoding='utf-8') as f:
                f.write(_jsonl([_codex_turn('gpt-6.3-astra', 'high')]))
            self.assertEqual(open_chat(), ('gpt-6.3-astra', 'high'))

    def test_build_host_codex_foreman_opened_twice_at_once_is_searched_once(self):
        # Bug (#4761): a phone's open that came before the desktop's SSH answer read an empty memory and searched again.
        sid = '01a2cf96-5a0c-7b80-9f5b-e8213dbfbee4'
        fdir, _ = self._foreman_env('fm-twice', 'codex', sid)
        self._codex_rollout(fdir, sid, [_codex_turn('gpt-6.2-sol', 'medium'), *_CODEX_TALK])
        desktop, phone, calls, waits = self._open_twice(fdir)
        self.assertEqual((desktop, phone), (('gpt-6.2-sol', 'medium'), ('gpt-6.2-sol', 'medium')))
        # A wait with a limit ends before a slow socket probe and read do, and the phone then searches too.
        self.assertEqual((calls, waits), (1, [None]))

    def test_build_host_chat_open_that_fails_ends_the_open_that_waits_and_the_next_one_reads(self):
        # Bug: a failed open that stays the one to wait for hangs the phone, or gives its old error to each later open.
        fdir, _ = self._foreman_env('fm-fail', 'codex', None)
        refused = ds._auth.Refused('the build host does not answer', 502)
        desktop, phone, calls, _ = self._open_twice(fdir, refused)
        self.assertEqual((desktop, phone, calls), (refused, refused, 1))
        with self._build_host(fdir) as open_chat:
            self.assertEqual(open_chat(), (None, None))


class TerminalChatForemanTakeoverTests(common_fixture.Base):
    """Two Foremen with the real claim, each in its own 'process': the globals of common_claim that hold its lock."""

    def setUp(self):
        super().setUp()
        dh.fresh()
        os.environ.update(CLAUDE_CONFIG_DIR=self.t, CODEX_HOME=self.t, XDG_STATE_HOME=self.t, XDG_DATA_HOME=self.t)
        os.environ.pop('CONVEYOR_INTERACTIVE_CLI', None)
        for patch in (mock.patch.dict(ds._term_chat_norm._CODEX_FOREMAN_RUNNING, clear=True),
                      mock.patch.object(step.client, 'scratch_root', return_value=self.t)):
            patch.start()
            self.addCleanup(patch.stop)

    @contextlib.contextmanager
    def _process(self, lock):
        with mock.patch.multiple(common_claim, **lock):
            yield
            lock.update({name: getattr(common_claim, name) for name in lock})

    def _claim(self, observed):
        """A new Foreman takes the role from `observed` and saves client.json, as `foreman --cli codex` does."""
        lock = {'_terminal_fd': None, 'terminal_sid': ''}
        claim = common_claim.terminal_claim('codex', observed)

        def end():
            with self._process(lock):
                claim.__exit__(None, None, None)

        with self._process(lock):
            mark = claim.__enter__()
            self.addCleanup(end)
            record = {'mark': mark, 'cli': 'codex', 'nativeId': None, 'root': self.t}
            self.assertEqual(common.locked(terminal._save, record, None), 0)
        return lock, mark

    def _turn(self, lock, sid, model, during_check=lambda: None):
        """step.turn() of that Foreman with _CODEX_CHILD as its Codex. during_check() runs in its version check."""
        def inspect(_argv, cwd, env):
            during_check()
            return {'authenticated': True, 'deny_all': True, 'tools': [], 'cwd': cwd, 'env': env}

        path = _rollout_path(Path(common.FD), sid)
        driver = mock.Mock(cli='codex', inspect=mock.Mock(side_effect=inspect))
        driver.argv.return_value = [sys.executable, '-IS', '-c', _CODEX_CHILD, str(path), sid, json.dumps(_codex_turn(model, 'max'))]
        driver.events.return_value = []  # no answer: the turn ends with its conversation ID not saved, as while it runs
        with self._process(lock), contextlib.redirect_stderr(io.StringIO()):
            self.assertIsNone(step.turn(driver, 'prompt', mock.Mock(return_value=None)))
        driver.inspect.assert_called_once()
        self.assertTrue(path.exists(), 'Codex did not start')

    def _read(self, mark):
        meta = {'paneId': '%5', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': mark,
                'foremanDir': common.FD, 'foremanCli': 'codex', 'foremanSession': mark}
        return _running(ds._term_chat.read_chat_from_meta('ct-f', meta, foreman_roots=[common.FD], tail=True))

    def test_codex_foreman_after_a_takeover_never_shows_the_model_of_the_former_foreman(self):
        # Bug (#4761): the former Foreman passed its holder check, the takeover saved client.json during its version check,
        # and its Codex started after that. Chat took the later start time as proof that the rollout was the new Foreman's.
        former, former_mark = self._claim('')
        new = []
        self._turn(former, '01a2cf96-9999-7b80-9f5b-e8213dbfbee4', 'other-9',
                   during_check=lambda: new.extend(self._claim(former_mark)))
        lock, mark = new
        self.assertEqual(common.marked(), mark)
        self.assertEqual(self._read(mark), (None, None))
        # The new Foreman's rollout sorts before the former one's: Chat must look past the newest.
        self._turn(lock, '01a2cf96-5a0c-7b80-9f5b-e8213dbfbee4', 'gpt-6.2-sol')
        self.assertEqual(self._read(mark), ('gpt-6.2-sol', 'max'))


if __name__ == '__main__':
    unittest.main()
