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
        return {k: v for k, v in got.items() if k in ('submitted', 'cancelled', 'confirmed', 'reason', 'checkError', 'unsure')}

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

    def test_send_again_refuses_a_draft_that_differs_in_white_space(self):
        # Bug (#4760): Send again submitted `a b`, typed in the terminal in place of the stuck `ab`, or `ab` with a
        # no-break space at its end.
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            for draft in ('a b', 'a\nb', 'ab\u00a0'):
                with self.subTest(cli=name, draft=draft):
                    cli = _FakeCli(name, ignore=3)
                    self.assertEqual(self._send(cli, {'text': 'ab'}), STUCK)
                    cli.box = draft
                    self.assertEqual(self._send(cli, self.again), UNCONFIRMED)
                    self.assertEqual((cli.keys(), cli.said, cli.box), (['Enter'] * 3, [], draft))
        # An Enter of Send again that only adds a line to the box did not submit the message: it must not show as sent.
        cli = _FakeCli('claude', ignore=4)
        self.assertEqual(self._send(cli, {'text': 'ab'}), STUCK)
        cli.on_enter = lambda: setattr(cli, 'box', 'ab\n')
        self.assertEqual(self._send(cli, self.again), UNCONFIRMED)

    def test_send_again_after_the_terminal_changed_its_width(self):
        # Bug (#4760): a new width wraps the same draft at other places, and Send again took it for another draft.
        # A replacement draft must not pass because the width changed too.
        text = f'alpha beta  gamma foo-bar-baz eta {"x" * 50} end'
        others = (text.replace('beta  gamma', 'beta gamma'), text.replace('alpha beta', 'alpha\nbeta'),
                  text.replace('foo-bar', 'foo- bar'), f'{text}\u00a0')
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            for before, after, earlier in ((110, 36, ''), (36, 110, 'an earlier draft of the owner ')):
                with self.subTest(cli=name, widths=(before, after), earlier=earlier):
                    cli = _FakeCli(name, ignore=3)
                    cli.cols, cli.box = before, earlier
                    self.assertEqual(self._send(cli, {'text': text}), STUCK)
                    cli.cols = after
                    cli.box = earlier + text
                    unchanged, refused = cli.screen(), 0
                    for other in others:
                        cli.box = earlier + other
                        if cli.screen() != unchanged:  # white space where a row wraps does not show
                            refused += 1
                            self.assertEqual(self._send(cli, self.again), UNCONFIRMED, other)
                    self.assertGreaterEqual(refused, 2)
                    self.assertEqual(len(cli.keys()), 3)
                    cli.box = earlier + text
                    self.assertEqual(self._send(cli, self.again), CONFIRMED)

    def test_send_again_after_a_line_break_that_looks_like_a_wrap(self):
        # Bug (follow-up of #4760): the box read the owner's line break at the end of a nearly full row as a wrap. At a
        # new width, Send again submitted a draft with a space in its place, and refused the unchanged draft.
        line, text = 'a' * 40, 'b' * 20
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            # (the owner's text before the message, that text after an edit)
            for earlier, edited in ((f'{line}\n', f'{line} '), (f'{line} ', f'{line}\n')):
                with self.subTest(cli=name, earlier=earlier):
                    cli = _FakeCli(name, ignore=3)
                    cli.cols, cli.box = 50, earlier
                    self.assertEqual(self._send(cli, {'text': text}), STUCK)
                    # A Send again that stays stuck must not lose what the first send knew.
                    cli.ignore = 3
                    self.assertEqual(self._send(cli, self.again), STUCK)
                    cli.cols, cli.box = 80, edited + text
                    self.assertEqual(self._send(cli, self.again), UNCONFIRMED)
                    cli.box = earlier + text
                    self.assertEqual(cli.said, [])
                    self.assertEqual(self._send(cli, self.again), CONFIRMED)
                    self.assertEqual(cli.said, [earlier + text])

    def test_send_again_at_a_new_width_after_a_wrap_in_the_owners_text(self):
        # Bug (follow-up of #4760): the owner's text before the message had a row that wraps, and Send again refused the
        # unchanged draft at a new width for good. At the first width a line break looks the same there, so a wider
        # screen must ask the owner first: an Enter without that could submit an edited draft.
        line, more, text = 'a' * 40, 'c' * 10, 'b' * 20
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            for earlier, now in ((f'{line} {more} ', f'{line} {more} '), (f'{line}\n{more} ', f'{line} {more} ')):
                with self.subTest(cli=name, earlier=earlier, now=now):
                    cli = _FakeCli(name, ignore=3)
                    cli.cols, cli.box = 50, earlier
                    self.assertEqual(self._send(cli, {'text': text}), STUCK)
                    cli.cols, cli.box = 80, now + text
                    self.assertEqual(self._send(cli, self.again), {**STUCK, 'unsure': True})
                    self.assertEqual(len(cli.keys()), 3, 'no Enter before the owner looked')
                    cli.box = f'{line}\n{more} {text}'  # an edit after that look is refused
                    self.assertEqual(self._send(cli, self.again), UNCONFIRMED)
                    cli.box = now + text
                    self.assertEqual(self._send(cli, self.again), CONFIRMED)
            # Unchanged drafts on a narrower screen, the last two with white space that the wrap hides, or a wrap inside a
            # word: one question, and not a refusal for good.
            for earlier in (f'{line} ', f'{line}\n', f'{line} {more} ', f'{line}  {more} ', f'{line * 2} '):
                with self.subTest(cli=name, narrower=earlier):
                    cli = _FakeCli(name, ignore=3)
                    cli.cols, cli.box = 110, earlier
                    self.assertEqual(self._send(cli, {'text': text}), STUCK)
                    cli.cols = 50
                    self.assertEqual(self._send(cli, self.again), {**STUCK, 'unsure': True})
                    self.assertEqual(self._send(cli, self.again), CONFIRMED)

    def test_send_again_asks_before_a_draft_that_wraps_where_the_old_one_had_a_break(self):
        # Bug (follow-up of #4760): at 50 cells an edit of the line break to a space shows the same rows, and the first
        # Send again submitted the edited draft.
        line, text = 'a' * 40, 'b' * 20
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            with self.subTest(cli=name):
                cli = _FakeCli(name, ignore=3)
                cli.cols, cli.box = 80, f'{line}\n'
                self.assertEqual(self._send(cli, {'text': text}), STUCK)
                cli.cols, cli.box = 50, f'{line} {text}'
                self.assertEqual(self._send(cli, self.again), {**STUCK, 'unsure': True})
                self.assertEqual((len(cli.keys()), cli.said), (3, []), 'no Enter before the owner looked')
                # The question must not lose the line break that the first width showed: back there, the edit shows.
                cli.cols = 80
                self.assertEqual(self._send(cli, self.again), UNCONFIRMED)
                self.assertEqual(cli.said, [])

    def test_send_again_never_asks_about_an_edit_that_shows(self):
        # Bug (follow-up of #4760): with one unclear row end, a space added inside a row got the line-break question, and
        # the second Send again submitted the edited draft. The same happened to an indentation added or removed after a
        # row end that is unclear at both widths.
        line, more, text = 'a' * 40, 'c' * 10, 'b' * 20
        edited, flat, indented = f'a {line[1:]}', f'{line}\n{more * 2} ', f'{line}\n {more * 2} '
        for name in ('claude', 'codex', 'antigravity', 'opencode'):
            for before, after, earlier, now in (
                    (80, 50, f'{line}\n', f'{edited}\n'), (50, 80, f'{line} {more} ', f'{edited} {more} '),
                    (50, 55, flat, indented), (55, 50, flat, indented), (50, 55, indented, flat),
                    # many unclear row ends
                    (110, 50, f'{line} ' * 12, f'{edited} ' + f'{line} ' * 11)):
                with self.subTest(cli=name, widths=(before, after), now=now):
                    cli = _FakeCli(name, ignore=3)
                    cli.cols, cli.box = before, earlier
                    self.assertEqual(self._send(cli, {'text': text}), STUCK)
                    cli.cols, cli.box = after, now + text
                    for _ in range(2):
                        self.assertEqual(self._send(cli, self.again), UNCONFIRMED)
                    self.assertEqual((len(cli.keys()), cli.said), (3, []))

    def test_a_failed_read_before_the_paste_is_reported(self):
        # Bug (follow-up of #4760): the read before the paste hit its time limit, and no answer said so, or only an answer
        # of a send that reached its Enter did.
        late = {'checkError': 'could not read the input box before the paste: ssh did not finish in time'}
        ended = {'submitted': False, 'cancelled': True}

        def other_pane(cli):
            cli.pane = '%2'

        def stop(cli):
            ds._term_chat_io._session_chat_state('ct-1').cancel_event.set()

        for name, at_read, on_enter, want, keys in (
                ('stuck', None, None, STUCK, 3),
                ('pane changed before Enter', other_pane, None, {**ended, 'reason': 'pane-replaced'}, 0),
                ('pane changed after Enter', None, other_pane, {**ended, 'reason': 'pane-replaced'}, 1),
                ('stopped', stop, None, {**ended, 'reason': 'stopped'}, 0)):
            with self.subTest(name):
                cli = _FakeCli('claude', ignore=3)

                def on_read(timeout, cli=cli, at_read=at_read):
                    if not cli.box:
                        if at_read:
                            at_read(cli)
                        raise ds._term_grants._term_refuse('ssh did not finish in time', 504, 'service-unavailable')
                cli.on_read = on_read
                if on_enter:
                    cli.on_enter = lambda cli=cli, on_enter=on_enter: on_enter(cli)
                self.assertEqual(self._send(cli, {'text': 'yes'}), {**want, **late})
                self.assertEqual(len(cli.keys()), keys)
                self.assertEqual(json.loads(dh.lines(dh.AU)[-1]).get('checkError'), late['checkError'])

    def test_presses_enter_once_when_another_enter_could_do_harm(self):
        # Bug (#4760): a second Enter that answers a prompt, or goes to another pane, does what nobody asked.
        # A previous input and a hint in prose must not block the paste as a startup menu.
        cli = _FakeCli('claude')
        cli.full_screen = '❯ hello\nPress enter to confirm.'
        self._send(cli, {'text': 'next'})
        self.assertEqual(cli.count('paste-buffer'), 1)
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

    def test_last_read_cut_short_after_the_last_enter(self):
        # Bug (#4760): the CLI took the message after a read that saw it, and the next read was cut short at the limit.
        # The answer came from the older read: Not sent, for a message that the CLI has.
        late = 'conveyor-term tmux did not finish in time'
        for name, taken, fails, want in (
                ('taken', True, 1, CONFIRMED),
                ('still there', False, 1, STUCK),
                ('not readable', True, 2, {**UNCONFIRMED, 'checkError': late})):
            with self.subTest(name):
                cli, reads = _FakeCli('claude', ignore=3), []

                def on_read(timeout, cli=cli, reads=reads, taken=taken, fails=fails):
                    if len(cli.keys()) < 3:
                        return
                    reads.append(timeout)
                    if len(reads) == 1:
                        return
                    if taken:
                        cli.box = ''
                    if len(reads) <= 1 + fails:
                        threading.Event().wait(timeout)  # the real limit of the call, as the tmux runner keeps it
                        raise ds._term_grants._term_refuse(late, 504, 'service-unavailable')
                cli.on_read = on_read
                self.assertEqual(self._send(cli, {'text': 'yes'}, wait=0.1), want)
                self.assertEqual((cli.keys(), len(reads)), (['Enter'] * 3, 3))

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
                        cancel = ds._term_chat_io._session_chat_state('ct-1').cancel_event
                        stopper.start()
                        cancel.wait(timeout=5)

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

    def _build_host(self, run_hook=lambda reply: None, on_enter=lambda: None):
        """Runs the real remote commands here, with a stub tmux in place of the host's. The second Enter empties the box.
        A read of the box while the file `race` exists waits for a line in the FIFO `resume`. run_hook(reply) runs before
        each call, with the answer function of a call that can press Enter. on_enter() runs while an Enter that the
        server allowed is on its way to the host. Returns (folder, SSH calls)."""
        tmp = tempfile.mkdtemp(prefix='cb.')
        self.addCleanup(shutil.rmtree, tmp)
        cli = _FakeCli('claude')
        dh.write(os.path.join(tmp, 'empty'), cli.screen())
        cli.box = 'my secret text'
        dh.write(os.path.join(tmp, 'held'), cli.screen())
        dh.write(os.path.join(tmp, 'keys'), '')
        os.mkfifo(os.path.join(tmp, 'resume'))
        self.fifo = os.open(os.path.join(tmp, 'resume'), os.O_RDWR)  # open for the whole test, so the line is not lost
        self.addCleanup(os.close, self.fifo)
        stub = os.path.join(tmp, 'tmux')
        dh.write(stub, f'''#!/usr/bin/env bash
cd {tmp} || exit 1
case " $* " in
  *" display-message "*agent_prompt*) printf 'idle\\n' ;;
  *" display-message "*) printf '%s' {shlex.quote(pane_line(cli='claude', command='claude'))} ;;
  *" capture-pane "*) if [ -e race ]; then rm race; read -r -t 5 < resume; fi; cat now ;;
  *" load-buffer "*) cat > /dev/null ;;
  *" paste-buffer "*) cp held now ;;
  *" send-keys "*) echo "${{*: -1}}" >> keys; [ "$(wc -l < keys)" -lt 2 ] || cp empty now ;;
esac
''', mode=0o755)
        calls = []

        def run_here(argv, timeout, label, *, stdin=None, reply=None):
            run_hook(reply)
            before = os.path.getsize(os.path.join(tmp, 'keys'))
            if argv[-1].endswith(' Enter'):
                on_enter()

            def answer(line):
                allowed = reply(line)
                if allowed:
                    on_enter()
                return allowed
            run = ds._control.run_script(['bash', '-c', argv[-1]], 10, stdin=stdin or '', reply=reply and answer,
                                         env={'PATH': os.environ['PATH'], 'CONVEYOR_TERM_TMUX_BIN': stub})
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

    def test_build_host_reports_a_late_first_read_when_the_pane_changes(self):
        # Bug (follow-up of #4760): on a build host, the first read of the box hit its time limit while the owner switched
        # to another pane, and neither the answer nor the audit entry said so.
        tmp, _ = self._build_host()
        ssh = ds._term_host._term_run_isolated_ssh
        run_here, late = ssh.side_effect, []

        def run(argv, timeout, label, **kw):
            if label == 'remote conveyor-term chat input box' and not late:
                late.append(label)
                raise ds._term_grants._term_refuse('ssh did not finish in time', 504, 'service-unavailable')
            done = run_here(argv, timeout, label, **kw)
            if late and ' display-message ' in argv[-1]:
                done.stdout = done.stdout.replace('%1', '%2')
            return done
        ssh.side_effect = run
        res = dh.post('/api/terms/host-ct-1/chat/send', {'text': 'my secret text'}, self.jar)
        self.assertEqual(res.status, 200, res.body)
        for got in (res.json(), json.loads(dh.lines(dh.AU)[-1])):
            self.assertEqual((got['reason'], got.get('checkError')), (
                'pane-replaced', 'could not read the input box before the paste: ssh did not finish in time'))
        self.assertEqual(self._keys(tmp), [])

    def test_build_host_stop_during_the_read_forbids_its_enter(self):
        # Bug (#4760): the SSH call that read the box pressed Enter after Stop cancelled the send, when no other SSH call
        # of Stop had reached the host yet. Here Stop makes none between its cancel and the end of the read.
        stops, sent = [], threading.Event()

        def stop_calls(reply):
            if threading.current_thread() is stopper and cancel[0].is_set():
                sent.wait(timeout=10)
            elif reply and not stopper.ident:
                dh.write(os.path.join(tmp, 'race'), '')
                cancel.append(ds._term_chat_io._session_chat_state('host-ct-1').cancel_event)
                stopper.start()
                resumer.start()

        def resume():
            cancel[0].wait(timeout=5)
            os.write(self.fifo, b'\n')

        cancel = []
        stopper = threading.Thread(target=lambda: stops.append(ds._term_host.term_host_chat_stop('host-ct-1', 'max')))
        resumer = threading.Thread(target=resume)
        tmp, _ = self._build_host(stop_calls)
        res = ds._term_host.term_host_chat_send('host-ct-1', 'max', text='my secret text')
        sent.set()
        resumer.join(timeout=10)
        stopper.join(timeout=10)
        self.assertEqual(self._keys(tmp), ['Enter', 'Escape'])
        self.assertEqual((res['submitted'], res['reason']), (False, 'still-in-box'))
        self.assertEqual([r['cancelledPendingEnter'] for r in stops], [True])

    def _stop_while_an_enter_is_on_its_way(self, number):
        """Stop comes while Enter `number` is between the server and the host. Returns (whether Stop cancelled the send
        before that Enter arrived, the keys)."""
        enters, early, stopper_ready = [], [], threading.Event()

        def run_hook(reply):
            # Stop reads the pane in its first call, and cancels right after it.
            if threading.current_thread() is stopper:
                stopper_ready.set()

        def on_enter():
            enters.append(1)
            if len(enters) == number:
                cancel = ds._term_chat_io._session_chat_state('host-ct-1').cancel_event
                stopper.start()
                self.assertTrue(stopper_ready.wait(timeout=10))
                # A Stop that does not wait cancels here at once. One that waits has no event to show it: hence the limit.
                early.append(cancel.wait(timeout=1))

        stopper = threading.Thread(target=ds._term_host.term_host_chat_stop, args=('host-ct-1', 'max'))
        tmp, _ = self._build_host(run_hook, on_enter)
        ds._term_host.term_host_chat_send('host-ct-1', 'max', text='my secret text')
        stopper.join(timeout=10)
        return early, self._keys(tmp)

    def test_build_host_stop_waits_for_a_first_enter_on_its_way(self):
        # Bug (#4760): Stop cancelled the send, and the Enter that was on its way then arrived at the host.
        early, keys = self._stop_while_an_enter_is_on_its_way(1)
        self.assertEqual((early, keys[0], keys[-1]), ([False], 'Enter', 'Escape'))

    def test_build_host_stop_waits_for_a_retry_on_its_way(self):
        # Bug (#4760): the same for the Enter of a retry, when Stop came after the server's `go` and before the key.
        self.assertEqual(self._stop_while_an_enter_is_on_its_way(2), ([False], ['Enter', 'Enter', 'Escape']))

    def test_a_host_that_never_asks_is_cut_off_at_the_time_limit(self):
        # Bug: a build host that hangs before it asks for the Enter holds the send, and so Stop, for good; or the cleanup
        # of the timeout fails on the closed input.
        reply = mock.Mock()
        with self.assertRaises(subprocess.TimeoutExpired):
            ds._control.run_script(['sleep', '30'], 0.05, stdin='x', reply=reply)
        reply.assert_not_called()


if __name__ == '__main__':
    unittest.main()
