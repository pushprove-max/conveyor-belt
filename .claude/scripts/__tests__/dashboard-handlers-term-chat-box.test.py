# SPDX-License-Identifier: Apache-2.0
"""Tests for the check of a CLI's input box after POST /api/terms/:id/chat/send, here and on a build host."""
import json
import os
import shlex
import shutil
import subprocess
import tempfile
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_chat_cli_helpers import OPENCODE_HINT, PROMPT_SCREENS, _FakeCli, pane_line

CONFIRMED = {'submitted': True, 'cancelled': False, 'confirmed': True}
UNCONFIRMED = {**CONFIRMED, 'confirmed': False}
STUCK = {'submitted': False, 'cancelled': False, 'reason': 'still-in-box'}
SEND = '/api/terms/ct-1/chat/send'


class TerminalChatBoxTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        ds._term_chat_io._CHAT_IO_STATES.clear()
        _, self.jar = dh.login()

    def _with(self, cli, wait=0.02):
        """Patches: tmux calls go to the fake CLI, with a short wait for the text to leave the box."""
        for name, value in (('TERM_CHAT_ENTER_WAIT_MAX', wait), ('TERM_CHAT_PASTE_POLL_INTERVAL', 0.005)):
            patch = mock.patch.object(ds._term_chat_io, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        return mock.patch.object(ds, 'term_tmux_run', side_effect=cli)

    def _send(self, cli, body, **kw):
        """POST /chat/send to the fake CLI. Returns the answer's fields; self.again is the body of a Send again."""
        with self._with(cli, **kw):
            res = dh.post(SEND, body, self.jar)
        self.assertEqual(res.status, 200, res.body)
        got = res.json()
        if 'boxId' in got:
            self.again = {**body, 'paneId': got['paneId'], 'boxId': got['boxId']}
        return {k: v for k, v in got.items() if k in ('submitted', 'cancelled', 'confirmed', 'reason', 'checkError')}

    def test_presses_enter_again_while_the_text_is_in_the_box(self):
        # Bug (#4760): an Enter that the CLI did not act on was reported as sent, and the text stayed in its input box.
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            for text, folds in (('yes', False), ('one\ntwo', False), ('\n'.join(map(str, range(8))), True)):
                with self.subTest(cli=name, text=text):
                    cli = _FakeCli(name, ignore=1, folds=folds)
                    self.assertEqual(self._send(cli, {'text': text}), CONFIRMED)
                    self.assertEqual((cli.keys(), cli.count('paste-buffer'), cli.said), (['Enter'] * 2, 1, [text]))
            with self.subTest(cli=name, case='each Enter ignored, then Send again'):
                cli = _FakeCli(name, ignore=3)
                self.assertEqual(self._send(cli, {'text': 'yes'}), STUCK)
                self.assertEqual(cli.keys(), ['Enter'] * 3)
                # Send again sends Enter alone: the text is in the conversation one time, pasted one time.
                self.assertEqual(self._send(cli, self.again), CONFIRMED)
                self.assertEqual((cli.keys(), cli.count('paste-buffer'), cli.said), (['Enter'] * 4, 1, ['yes']))
                # The box is empty now: one more Send again sends nothing.
                self.assertEqual(self._send(cli, self.again), UNCONFIRMED)
                self.assertEqual(len(cli.keys()), 4)

    def test_opencode_message_in_the_words_of_the_empty_box(self):
        # Bug (#4760): a typed message that starts like OpenCode's hint was read as an empty box, so nothing said that it
        # was not sent.
        for text in ('Ask anything…', OPENCODE_HINT):
            cli = _FakeCli('opencode', ignore=3)
            self.assertEqual(self._send(cli, {'text': text}), STUCK, text)
            self.assertEqual(cli.keys(), ['Enter'] * 3, text)
            # The hint comes back when the CLI takes the message, and does not count as the message.
            self.assertEqual(self._send(cli, self.again), CONFIRMED, text)

    def test_send_again_goes_only_to_the_box_that_held_the_message(self):
        # Bug (#4760): Send again submitted another draft that ends in the same words, or one in another pane.
        cli = _FakeCli('claude', ignore=3)
        self.assertEqual(self._send(cli, {'text': 'yes'}), STUCK)
        cli.box = 'I said yes'
        self.assertEqual(self._send(cli, self.again), UNCONFIRMED)
        cli.box, cli.pane = 'yes', '%2'
        with self._with(cli):
            self.assertEqual(dh.post(SEND, self.again, self.jar).status, 409)
            # A Send again that does not name its box and pane is refused.
            for wrong in ({'boxId': ''}, {'boxId': 1}, {'paneId': None}):
                self.assertEqual(dh.post(SEND, {**self.again, **wrong}, self.jar).status, 400, wrong)
        self.assertEqual(cli.keys(), ['Enter'] * 3)

    def test_presses_enter_once_when_another_enter_could_do_harm(self):
        # Bug (#4760): a second Enter that answers a prompt, or goes to another pane, does what nobody asked.
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            cli = _FakeCli(name)
            cli.said = ['yes']  # the same words above the box
            self.assertEqual(self._send(cli, {'text': 'yes'}), CONFIRMED, name)
            self.assertEqual(cli.keys(), ['Enter'], name)
        for name, screen in PROMPT_SCREENS.items():
            cli = _FakeCli(name, ignore=3)
            self._send(cli, {'text': 'yes'})
            cli.full_screen = screen
            self.assertEqual(self._send(cli, self.again), {**STUCK, 'reason': 'box-not-readable'}, name)
            self.assertEqual(cli.keys(), ['Enter'] * 3, name)
            cli = _FakeCli(name)
            cli.on_enter = lambda cli=cli, screen=screen: setattr(cli, 'full_screen', screen)
            self.assertEqual(self._send(cli, {'text': 'yes'}), UNCONFIRMED, name)
            self.assertEqual(cli.keys(), ['Enter'], name)

        # A question that the CLI's hook reported, with the box still on the screen.
        cli = _FakeCli('claude', ignore=3)
        question = {'id': 'q-1', 'rev': 1, 'kind': 'question', 'cli': 'claude', 'title': 'Q', 'command': '', 'body': 'Go?',
                    'multiSelect': False, 'allowOther': False, 'choices': [{'id': '1', 'label': 'Yes', 'description': ''}]}
        cli.prompt = f'waiting\tquestion\t100\t100\tclaude\t1\t{json.dumps(question)}'
        self.assertEqual(self._send(cli, {'text': 'yes'}), STUCK)
        self.assertEqual(cli.keys(), ['Enter'])

        cli = _FakeCli('claude', ignore=3)
        cli.on_enter = lambda: setattr(cli, 'pane', '%2')
        self.assertEqual(self._send(cli, {'text': 'yes'}), {'submitted': False, 'cancelled': True, 'reason': 'pane-replaced'})
        self.assertEqual(cli.keys(), ['Enter'])

    def test_a_read_that_fails_or_stalls(self):
        # The screen cannot be read after Enter: not a failed send, as the owner would paste the text again.
        cli = _FakeCli('claude')
        broken = subprocess.CompletedProcess(['tmux'], 1, '', 'no pane')
        got = self._send(lambda *a, **kw: broken if a[0] == 'capture-pane' else cli(*a, **kw), {'text': 'yes'})
        self.assertEqual(got, {**UNCONFIRMED, 'checkError': 'could not read the terminal screen: no pane'})

        # Bug (#4760): a read that stalled went on for 10 s, past the limit of the wait. Cut short at the limit, it must
        # not hide that the read before it saw the text in the box.
        cli, limits = _FakeCli('claude', ignore=1), []

        def stall(timeout):
            if cli.keys() != ['Enter'] or cli.calls[-2][0] == 'display-message':
                return  # the read before the first Enter, and the read of the second one
            limits.append(timeout)
            if len(limits) > 1:
                threading.Event().wait(min(timeout, 1))
                raise ds._term_grants._term_refuse('conveyor-term tmux did not finish in time', 504, 'service-unavailable')
        cli.on_read = stall
        self.assertEqual(self._send(cli, {'text': 'yes'}, wait=0.2), CONFIRMED)
        self.assertEqual(cli.keys(), ['Enter'] * 2)
        self.assertEqual(len(limits), 2)
        self.assertTrue(limits[1] < limits[0] <= 0.2, limits)

    def test_stop_ends_the_extra_enters(self):
        # Bug (#4760): a Stop while the server waits, or while it reads the box for one more Enter, came too late for it.
        for name, wait in (('wait', 10), ('read', 0.02)):
            with self.subTest(stop_during=name):
                cli, entered, sent, stops = _FakeCli('claude', ignore=3), threading.Event(), [], []

                def stop(stops=stops):
                    stops.append(dh.post('/api/terms/ct-1/chat/stop', {}, self.jar).json()['cancelledPendingEnter'])

                stopper = threading.Thread(target=stop)

                def on_read(timeout, cli=cli, stopper=stopper):
                    # Right after the check before one more Enter: this read and that Enter are one step.
                    if cli.calls[-2][0] == 'display-message' and ';' in cli.calls[-2]:
                        stopper.start()
                        cli.stop_marked.wait(timeout=5)

                if name == 'read':
                    cli.on_read = on_read
                cli.on_enter = entered.set
                with self._with(cli, wait=wait):
                    sender = threading.Thread(target=lambda sent=sent: sent.append(dh.post(SEND, {'text': 'yes'}, self.jar).json()))
                    sender.start()
                    self.assertTrue(entered.wait(timeout=5))
                    if name == 'wait':
                        stopper.start()
                    sender.join(timeout=10)
                    stopper.join(timeout=10)
                self.assertEqual(([r['reason'] for r in sent], stops, cli.keys()), (['still-in-box'], [True], ['Enter', 'Escape']))

    def _build_host(self, run_hook=lambda stdin: None):
        """Runs the real remote commands here, with a stub tmux in place of the host's. The second Enter empties the box.
        A read of the box while the file `race` exists waits for the mark of Stop. Returns (folder, SSH calls)."""
        tmp = tempfile.mkdtemp(prefix='cb.')
        self.addCleanup(shutil.rmtree, tmp)
        cli = _FakeCli('claude')
        dh.write(os.path.join(tmp, 'empty'), cli.screen())
        cli.box = 'my secret text'
        dh.write(os.path.join(tmp, 'held'), cli.screen())
        dh.write(os.path.join(tmp, 'keys'), '')
        os.mkfifo(os.path.join(tmp, 'marked'))
        fifo = os.open(os.path.join(tmp, 'marked'), os.O_RDWR)  # open for the whole test, so the mark is not lost
        self.addCleanup(os.close, fifo)
        stub = os.path.join(tmp, 'tmux')
        dh.write(stub, f'''#!/usr/bin/env bash
cd {tmp} || exit 1
case " $* " in
  *" if-shell "*) cond=${{*: -2:1}}; cond=${{cond##*,}}
    [ "$(cat stop 2>/dev/null)" = "${{cond%\\}}}}" ] || "$0" x ${{*: -1}} ;;
  *" set-option "*) echo "${{*: -1}}" > stop; echo > marked ;;
  *" display-message "*agent_prompt*) printf 'idle\\n' ;;
  *" display-message "*) printf '%s' {shlex.quote(pane_line(cli='claude', command='claude'))} ;;
  *" capture-pane "*) if [ -e race ]; then rm race; read -r -t 5 < marked; fi; cat now ;;
  *" load-buffer "*) cat > /dev/null ;;
  *" paste-buffer "*) cp held now ;;
  *" send-keys "*) echo "${{*: -1}}" >> keys; [ "$(wc -l < keys)" -lt 2 ] || cp empty now ;;
esac
''', mode=0o755)
        calls = []

        def run_here(argv, timeout, label, *, stdin=None):
            run_hook(stdin)
            before = os.path.getsize(os.path.join(tmp, 'keys'))
            run = subprocess.run(['bash', '-c', argv[-1]], input=stdin or '', capture_output=True, text=True, timeout=10,
                                 check=False, env={'PATH': os.environ['PATH'], 'CONVEYOR_TERM_TMUX_BIN': stub})
            calls.append((argv[-1], timeout, os.path.getsize(os.path.join(tmp, 'keys')) != before))
            return run

        for obj, name, kw in (
                (ds._term_host, '_term_require_remote_host', {'return_value': ('box', 'ops@box.example.com', '', {})}),
                (ds._term_host, 'term_host_socket_path', {'return_value': '/tmp/ct.sock'}),
                (ds._term_host, '_term_run_isolated_ssh', {'side_effect': run_here}),
                (ds._term_chat_io, 'TERM_CHAT_ENTER_WAIT_MAX', {'new': 0.01})):
            patch = mock.patch.object(obj, name, **kw)
            patch.start()
            self.addCleanup(patch.stop)
        return tmp, calls

    def _keys(self, tmp):
        with open(os.path.join(tmp, 'keys'), encoding='utf-8') as f:
            return f.read().split()

    def test_build_host_reads_the_box_and_presses_enter_in_one_call(self):
        # Bug (#4760): on a build host, an Enter sent in a later SSH call than the read can answer a prompt that opened
        # between the two.
        tmp, calls = self._build_host()
        res = ds._term_host.term_host_chat_send('host-ct-1', 'max', text='my secret text')
        self.assertEqual((res['submitted'], res.get('confirmed')), (True, True), res)
        self.assertEqual(self._keys(tmp), ['Enter', 'Enter'])
        boxes = [(timeout, sent) for cmd, timeout, sent in calls if 'python3 -IS -' in cmd and 'agent_prompt' not in cmd]
        self.assertEqual([sent for _, sent in boxes].count(True), 1, 'the second Enter goes out in the call that read the box')
        self.assertTrue(all(timeout <= 0.01 for timeout, sent in boxes if not sent), 'a read stops at the limit of the wait')
        self.assertFalse(any('secret' in cmd for cmd, _, _ in calls), 'the text must not show in a process list')

    def test_build_host_stop_during_the_read_forbids_its_enter(self):
        # Bug (#4760): the SSH call that read the box pressed Enter after Stop cancelled the send.
        stops = []
        stopper = threading.Thread(target=lambda: stops.append(ds._term_host.term_host_chat_stop('host-ct-1', 'max')))

        def stop_at_press(stdin):
            # The last argument of _print_look() is the id of the send when the call can press Enter.
            if stdin and '_print_look(' in stdin and not stdin.endswith(", '')\n") and not stopper.ident:
                dh.write(os.path.join(tmp, 'race'), '')
                stopper.start()

        tmp, _ = self._build_host(stop_at_press)
        res = ds._term_host.term_host_chat_send('host-ct-1', 'max', text='my secret text')
        stopper.join(timeout=10)
        self.assertEqual((res['submitted'], res['reason']), (False, 'still-in-box'))
        self.assertEqual([r['cancelledPendingEnter'] for r in stops], [True])
        self.assertEqual(self._keys(tmp), ['Enter', 'Escape'])


if __name__ == '__main__':
    unittest.main()
